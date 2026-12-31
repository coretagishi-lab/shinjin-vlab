-- 払い出しの変更と、振込の安全対策（2027-01-01 田岸さん決定）
--   ・下限 3万円 → 1,000円、振込手数料は一律250円、月末締め・翌月5日払い
--   ・受け取り口座がまだの人の分は、振込の予定を作らずに残高としてためておく（登録したら、まとめて1回で振り込む）
--   ・返金・チャージバックがあったら、その支払いで贈られたギフトの取り分を自動で外す
--   ・二重に振り込まないための印（claimed_at）と、やり直しの回数（attempt）
update app_config set value = (value::jsonb || '{"min_yen": 1000, "fee_yen": 250, "fee_pct": 0, "pay_day": 5, "run_day": 1}'::jsonb)::text where key = 'payout_settings';

alter table public.gift_sends add column if not exists void_coins integer not null default 0;
alter table public.creator_payouts add column if not exists attempt integer not null default 0;
alter table public.creator_payouts add column if not exists claimed_at timestamptz;

-- 取り分から外した記録（運営だけが見る）。already_paid＝もう振り込んだあとだったので外せていない分
create table if not exists public.gift_share_voids (
  id bigserial primary key,
  send_id bigint not null references public.gift_sends(id),
  lot_id bigint,
  channel_id text not null,
  coins integer not null check (coins > 0),
  yen numeric not null,
  reason text,
  stripe_ref text,
  state text not null check (state in ('removed', 'already_paid')),
  created_at timestamptz not null default now()
);
create index if not exists gift_share_voids_send on public.gift_share_voids(send_id);
alter table public.gift_share_voids enable row level security;
revoke all on public.gift_share_voids from anon, authenticated;

-- 振込の予定の金額を計算し直す（まだ送っていないものだけ）。下限を下回ったら予定を取りやめて、残高に戻す
create or replace function public.payout_recalc(p_id bigint) returns void language plpgsql security definer set search_path = public as $f$
declare s jsonb; mn numeric; fee numeric; fpct numeric; g numeric; f numeric;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 1000); fee := coalesce((s->>'fee_yen')::numeric, 250); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  perform 1 from creator_payouts where id = p_id and status = 'pending' and stripe_transfer_id is null for update;
  if not found then return; end if;
  select floor(coalesce(sum(creator_share), 0)) into g from gift_sends where payout_id = p_id and status <> 'refunded';
  if g < mn then
    update gift_sends set payout_id = null where payout_id = p_id;
    update creator_payouts set status = 'canceled', gross = g, fee = 0, net = 0, error = '返金などで下限を下回ったため、残高に戻しました' where id = p_id;
  else
    f := fee + ceil(g * fpct);
    update creator_payouts set gross = g, fee = f, net = g - f where id = p_id;
  end if;
end $f$;

-- 返金・チャージバックのとき、その支払いのコインで贈られたギフトの取り分を外す（新しいギフトから順に）
--   p_coins＝回収できなかった（もう贈られていた）購入コインの数、p_full＝全額の返金か（全額なら、おまけのコインで贈った分も外す）
create or replace function public.gift_void_shares(p_pi text, p_coins integer, p_full boolean, p_reason text, p_ref text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare r record; g gift_sends; p creator_payouts; lft integer := greatest(0, coalesce(p_coins, 0)); take integer; st text; ids bigint[] := '{}'; pid bigint; removed integer := 0; paid integer := 0;
begin
  for r in select x.send_id, x.lot_id, x.bonus, x.used - coalesce((select sum(v.coins) from gift_share_voids v where v.send_id = x.send_id and v.lot_id = x.lot_id), 0) as used
             from (select l.gift_send_id as send_id, l.lot_id, w.bonus, -sum(l.amount) as used
                     from wallet_ledger l join wallet_lots w on w.id = l.lot_id
                    where w.payment_intent = p_pi and l.gift_send_id is not null and l.kind in ('gift', 'refund')
                    group by 1, 2, 3) x
            order by x.send_id desc, x.lot_id loop
    take := case when r.bonus then case when p_full then r.used else 0 end else least(lft, r.used) end;
    continue when take <= 0;
    -- 振込の処理と同時に動いても食い違わないように、先に振込の予定、そのあとギフトの順で押さえる
    p := null;
    select payout_id into pid from gift_sends where id = r.send_id;
    if pid is not null then select * into p from creator_payouts where id = pid for update; end if;
    select * into g from gift_sends where id = r.send_id for update;
    continue when g.status = 'refunded';
    if pid is null or (p.status = 'pending' and p.stripe_transfer_id is null and p.claimed_at is null) then
      st := 'removed'; removed := removed + take;
      update gift_sends set void_coins = least(price, void_coins + take),
             creator_share = round((price - least(price, void_coins + take)) * creator_rate, 2),
             platform_share = yen - round((price - least(price, void_coins + take)) * creator_rate, 2)
       where id = g.id;
      if pid is not null and not pid = any(ids) then ids := ids || pid; end if;
    else st := 'already_paid'; paid := paid + take; end if;
    insert into gift_share_voids(send_id, lot_id, channel_id, coins, yen, reason, stripe_ref, state)
      values (g.id, r.lot_id, g.channel_id, take, round(take * g.creator_rate, 2), p_reason, p_ref, st);
    if not r.bonus then lft := lft - take; end if;
  end loop;
  foreach pid in array ids loop perform payout_recalc(pid); end loop;
  return jsonb_build_object('removed', removed, 'already_paid', paid);
end $f$;

-- コインの回収（前と同じ）＋最後に取り分を外す
create or replace function public.wallet_clawback(p_pi text, p_coins integer, p_reason text, p_stripe_ref text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare lot wallet_lots; need int; take int; got int := 0; l record; unrec int; done int; bl record; vd jsonb;
begin
  select * into lot from wallet_lots where payment_intent = p_pi and not bonus order by id limit 1;
  if not found then return jsonb_build_object('error', 'no_lot'); end if;
  perform pg_advisory_xact_lock(hashtext(lot.user_id::text));
  if exists (select 1 from wallet_clawbacks where stripe_ref = p_stripe_ref and reason = p_reason) then return jsonb_build_object('ok', true, 'dup', true); end if;
  for bl in select id, remaining from wallet_lots where payment_intent = p_pi and bonus and remaining > 0 for update loop
    update wallet_lots set remaining = 0 where id = bl.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, note) values (lot.user_id, 'bonus_void', -bl.remaining, bl.id, '支払いの' || p_reason || 'のため、初回ボーナスを取り消し');
  end loop;
  select coalesce(sum(coins_due), 0) into done from wallet_clawbacks where payment_intent = p_pi;
  need := greatest(0, least(p_coins, lot.amount) - done);
  if need = 0 then return jsonb_build_object('ok', true, 'due', 0); end if;
  for l in select id, remaining from wallet_lots where user_id = lot.user_id and remaining > 0 and not bonus order by (id = lot.id) desc, expires_at, id for update loop
    exit when need - got <= 0;
    take := least(need - got, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, note) values (lot.user_id, 'clawback', -take, l.id, p_reason);
    got := got + take;
  end loop;
  unrec := need - got;
  if unrec > 0 then
    insert into wallet_debts(user_id, coins) values (lot.user_id, unrec)
      on conflict (user_id) do update set coins = wallet_debts.coins + excluded.coins, updated_at = now();
  end if;
  insert into wallet_clawbacks(user_id, lot_id, payment_intent, stripe_ref, reason, coins_due, coins_recovered, coins_unrecovered)
    values (lot.user_id, lot.id, p_pi, p_stripe_ref, p_reason, need, got, unrec);
  vd := gift_void_shares(p_pi, unrec, done + need >= lot.amount, p_reason, p_stripe_ref);
  return jsonb_build_object('ok', true, 'due', need, 'recovered', got, 'unrecovered', unrec, 'share', vd);
end $function$;

-- 月末締め：受け取り口座が使える人だけ、振込の予定を作る。口座がまだの人の分はそのまま残高にたまる（消えない）
create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; noacct int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 1000); fee := coalesce((s->>'fee_yen')::numeric, 250); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  -- まだ終わっていない月は締めない（手で動かすときの押し間違い防止）
  if mend > now() then return jsonb_build_object('error', 'month_not_over', 'month', m); end if;
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す（取り分 ＝ 獲得コイン数 × 割合。取り消し分は除く）
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round((price - void_coins) * rr, 2), platform_share = yen - round((price - void_coins) * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select x.channel_id, x.gross, coalesce(c.registered, false) and coalesce(a.payouts_enabled, false) as ready
             from (select channel_id, sum(creator_share) gross from gift_sends where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id) x
             left join channels c on c.id = x.channel_id left join connect_accounts a on a.channel_id = x.channel_id loop
    pid := null; g := floor(r.gross);
    if g < mn then carried := carried + 1; continue; end if;
    if not r.ready then noacct := noacct + 1; continue; end if;
    insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee + ceil(g * fpct), g - fee - ceil(g * fpct))
      on conflict (channel_id, period_month) do nothing returning id into pid;
    if pid is not null then
      update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
      made := made + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'no_account', noacct, 'recalculated', redone);
end $function$;

-- 振込を始める前に「いま処理中」の印を付ける。印が付けられた1つだけが進める（同時に2回押しても、2つ目は何もしない）
create or replace function public.payout_claim(p_id bigint, p_retry boolean default false)
returns setof public.creator_payouts language sql security definer set search_path = public as $f$
  update creator_payouts set claimed_at = now(),
         attempt = attempt + case when status = 'failed' then 1 else 0 end,
         stripe_payout_id = case when status = 'failed' then null else stripe_payout_id end,
         status = case when status = 'failed' then case when stripe_transfer_id is null then 'pending' else 'transferred' end else status end,
         error = null
   where id = p_id and (claimed_at is null or claimed_at < now() - interval '10 minutes')
     and ((status in ('pending', 'transferred') and stripe_payout_id is null) or (p_retry and status = 'failed'))
  returning *;
$f$;

revoke all on function public.payout_recalc(bigint), public.gift_void_shares(text, integer, boolean, text, text), public.wallet_clawback(text, integer, text, text),
  public.payout_close(date), public.payout_claim(bigint, boolean) from public, anon, authenticated;
grant execute on function public.payout_recalc(bigint), public.gift_void_shares(text, integer, boolean, text, text), public.wallet_clawback(text, integer, text, text),
  public.payout_close(date), public.payout_claim(bigint, boolean) to service_role;

-- 毎日0:40（日本時間）に earn 関数の payout_cron を呼ぶ：1〜5日は締めと振込、ほかの日は振込の結果の確認だけ
select cron.schedule('vbui-payout', '40 15 * * *', $c$select net.http_post(url := 'https://sgmzyhvhwbqyudayboes.supabase.co/functions/v1/earn', headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-token', (select value from public.app_config where key = 'cron_token')), body := '{"action":"payout_cron"}'::jsonb, timeout_milliseconds := 120000)$c$);

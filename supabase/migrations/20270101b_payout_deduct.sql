-- 振り込んだあとに取り消された取引（カード会社の取り消し・返金）の取り分を、次の報酬から差し引く（2027-01-01 田岸さん決定）
alter table public.gift_share_voids add column if not exists settled_payout_id bigint references public.creator_payouts(id);
alter table public.creator_payouts add column if not exists deduct numeric not null default 0;
create index if not exists gift_share_voids_ch on public.gift_share_voids(channel_id);

create or replace function public.payout_recalc(p_id bigint) returns void language plpgsql security definer set search_path = public as $f$
declare s jsonb; mn numeric; fee numeric; fpct numeric; g numeric; f numeric; tot numeric; ded numeric;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 1000); fee := coalesce((s->>'fee_yen')::numeric, 250); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  perform 1 from creator_payouts where id = p_id and status = 'pending' and stripe_transfer_id is null for update;
  if not found then return; end if;
  select floor(coalesce(sum(creator_share), 0)) into tot from gift_sends where payout_id = p_id and status <> 'refunded';
  -- 前に振り込んだ分のうち、あとから取り消された取引の取り分を差し引く
  select coalesce(sum(yen), 0) into ded from gift_share_voids where settled_payout_id = p_id;
  ded := ceil(ded); g := tot - ded;
  if g < mn then
    update gift_sends set payout_id = null where payout_id = p_id;
    update gift_share_voids set settled_payout_id = null where settled_payout_id = p_id;
    update creator_payouts set status = 'canceled', gross = tot, deduct = 0, fee = 0, net = 0, error = '返金などで下限を下回ったため、残高に戻しました' where id = p_id;
  else
    f := fee + ceil(g * fpct);
    update creator_payouts set gross = tot, deduct = ded, fee = f, net = g - f where id = p_id;
  end if;
end $f$;

create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; noacct int := 0; g numeric; rr numeric; redone int := 0; debt numeric; dids bigint[];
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
    -- もう振り込んだあとに取り消された取引の取り分（まだ差し引いていないもの）を引く。足りない月は、引ける月まで繰り越す
    select coalesce(sum(v.yen), 0), coalesce(array_agg(v.id), '{}') into debt, dids from gift_share_voids v
     where v.channel_id = r.channel_id and v.state = 'already_paid' and v.settled_payout_id is null;
    pid := null; g := floor(r.gross) - ceil(debt);
    if g < mn then carried := carried + 1; continue; end if;
    if not r.ready then noacct := noacct + 1; continue; end if;
    insert into creator_payouts(channel_id, period_month, gross, deduct, fee, net) values (r.channel_id, m, floor(r.gross), ceil(debt), fee + ceil(g * fpct), g - fee - ceil(g * fpct))
      on conflict (channel_id, period_month) do nothing returning id into pid;
    if pid is not null then
      update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
      update gift_share_voids set settled_payout_id = pid where id = any(dids) and settled_payout_id is null;
      perform payout_recalc(pid);   -- 締めの途中で取り消しが入っても、合計が必ず合うように計算し直す
      made := made + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'no_account', noacct, 'recalculated', redone);
end $function$;

revoke all on function public.payout_recalc(bigint), public.payout_close(date) from public, anon, authenticated;
grant execute on function public.payout_recalc(bigint), public.payout_close(date) to service_role;

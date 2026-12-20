-- 2026-12-21 コイン価格改定（本人決定・ふわ指示書「Vぶい コイン価格改定 指示書」）
-- ・¥500＝214コイン（1コイン 約2.34円）。旧：¥500＝330コイン
-- ・購入パック12段階：50／100／200／500／700／1,000／1,500／3,000／5,000／10,000／30,000／50,000コイン
--   値段は「コイン数×500÷214」を円単位に四捨五入（Stripeの最低決済額50円のため、10コインのパックは作らない）
-- ・初回チャージボーナス：50コインのパックを買うと＋50（1アカウント1回まで・1枚のカード1回まで。期限なしのオファー）
--   ボーナスで入ったコイン（ボーナスコイン）は購入したコインと分けて持つ：有効期限30日・払い戻しの対象外・先に使われる・
--   その支払いが返金／チャージバックになったら、使っていない分は取り消す。配信者への還元は購入コインと同じ（見た目も同じ）
-- ・配信者の取り分は今まで通り「獲得コイン×70%／85%（＋招待ボーナス）」を1コイン＝1円で計算（変えない）
-- ・購入したコインの有効期限は今まで通り6か月のまま（指示書は「期限なし」だが、資金決済法の確認が要るため「要確認」で保留）
-- 何回流しても同じ結果になる

-- 1) 値段の設定（packs は円、pack_coins は円→コイン、first_bonus は円→ボーナスコイン）
update app_config set value = (value::jsonb
  || jsonb_build_object(
    'packs', jsonb_build_array(117, 234, 467, 1168, 1636, 2336, 3505, 7009, 11682, 23364, 70093, 116822),
    'pack_coins', jsonb_build_object('117', 50, '234', 100, '467', 200, '1168', 500, '1636', 700, '2336', 1000, '3505', 1500,
                                     '7009', 3000, '11682', 5000, '23364', 10000, '70093', 30000, '116822', 50000),
    'yen_num', 250, 'yen_den', 107, 'yen_per_coin', 2.3364485981,
    'first_bonus', jsonb_build_object('117', 50),
    'bonus_days', 30))::text
where key = 'gift_settings';

-- 2) ボーナスコインの印・ギフトに使ったボーナスコインの数・初回ボーナスを受け取った記録
alter table wallet_lots add column if not exists bonus boolean not null default false;
alter table gift_sends add column if not exists bonus_coins integer not null default 0;
create table if not exists first_bonus_claims (
  user_id uuid primary key,
  card_fp text unique,                 -- Stripeのカードの指紋（同じカードなら別のアカウントでも同じ値）
  payment_intent text,
  coins integer not null,
  created_at timestamptz not null default now()
);
alter table first_bonus_claims enable row level security;   -- 読み書きはサーバー（service_role）だけ

-- 3) 初回ボーナスを入れる（同じアカウント・同じカードは1回だけ。返金で取り消すため、支払い（payment_intent）と結びつけておく）
create or replace function public.wallet_bonus(p_user uuid, p_coins integer, p_pi text, p_fp text, p_days integer default 30)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare lid bigint;
begin
  if coalesce(p_coins, 0) <= 0 then return jsonb_build_object('ok', false, 'reason', 'no_bonus'); end if;
  perform pg_advisory_xact_lock(hashtext('first_bonus'));
  if exists (select 1 from first_bonus_claims where user_id = p_user) then return jsonb_build_object('ok', false, 'reason', 'account_used'); end if;
  if p_fp is not null and exists (select 1 from first_bonus_claims where card_fp = p_fp) then return jsonb_build_object('ok', false, 'reason', 'card_used'); end if;
  if p_pi is not null and exists (select 1 from wallet_clawbacks where payment_intent = p_pi) then return jsonb_build_object('ok', false, 'reason', 'refunded'); end if;
  insert into first_bonus_claims(user_id, card_fp, payment_intent, coins) values (p_user, p_fp, p_pi, p_coins);
  insert into wallet_lots(user_id, amount, remaining, source, ref, yen, expires_at, payment_intent, bonus)
    values (p_user, p_coins, p_coins, 'bonus', 'bonus:' || coalesce(p_pi, gen_random_uuid()::text), 0, now() + make_interval(days => greatest(coalesce(p_days, 30), 1)), p_pi, true)
    returning id into lid;
  insert into wallet_ledger(user_id, kind, amount, lot_id, note) values (p_user, 'bonus', p_coins, lid, '初回チャージボーナス');
  return jsonb_build_object('ok', true, 'lot_id', lid);
end $function$;
revoke all on function public.wallet_bonus(uuid, integer, text, text, integer) from public, anon, authenticated;

-- 4) ギフトを贈る：ボーナスコインから先に使う。売上（yen）は購入コインの分だけで数える（配信者の取り分は今まで通り）
CREATE OR REPLACE FUNCTION public.gift_spend(p_user uuid, p_channel text, p_stream text, p_gift text, p_nick text, p_qty integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g gift_catalog; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; need integer; l record; take integer; sid bigint; last gift_sends; cmb integer; tot integer; yen numeric; share numeric; bused integer := 0; y2 numeric;
begin
  select * into g from gift_catalog where id = p_gift and active; if not found then return jsonb_build_object('error','no_gift'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / g.price);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',g.price); end if;
  tot := g.price * n;
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = g.id and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo)
    values (p_user, p_channel, p_stream, g.id, n, g.price, tot, yen, share, yen - share, rate, p_nick, cmb)
    returning id into sid;
  need := tot;
  for l in select id, remaining, bonus from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by bonus desc, expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, g.name || ' ×' || n);
    if l.bonus then bused := bused + take; end if;
    need := need - take;
  end loop;
  if bused > 0 then
    y2 := round((tot - bused) * ynum / yden, 2);
    update gift_sends set bonus_coins = bused, yen = y2, platform_share = y2 - share where id = sid;
  end if;
  return jsonb_build_object('ok', true, 'send_id', sid, 'qty', n, 'combo', cmb, 'balance', bal - tot, 'gift', to_jsonb(g));
end $function$;

-- 5) 着せ替えを贈る：ギフトと同じく、ボーナスコインから先に使う
CREATE OR REPLACE FUNCTION public.dress_spend(p_user uuid, p_channel text, p_stream text, p_slug text, p_nick text, p_qty integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it dressup_items; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; tot integer; need integer; l record; take integer; sid bigint;
  last gift_sends; cmb integer; before integer; gold_at integer; yen numeric; share numeric; bused integer := 0; y2 numeric;
begin
  select * into it from dressup_items where slug = p_slug and enabled; if not found then return jsonb_build_object('error','not_ready'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));
  perform pg_advisory_xact_lock(hashtext(p_channel || ':' || p_slug));
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce((value::jsonb->>'gold_at')::int, 100) into gold_at from app_config where key = 'dress_settings'; gold_at := coalesce(gold_at, 100);
  select coalesce(sum(qty),0) into before from dressup_owned where channel_id = p_channel and slug = it.slug;
  if before >= gold_at then return jsonb_build_object('error','complete','total',before); end if;
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / it.price, gold_at - before);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',it.price); end if;
  tot := it.price * n;
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = 'dress:' || it.slug and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo, status, shown_at)
    values (p_user, p_channel, p_stream, 'dress:' || it.slug, n, it.price, tot, yen, share, yen - share, rate, p_nick, cmb, 'shown', now())
    returning id into sid;
  need := tot;
  for l in select id, remaining, bonus from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by bonus desc, expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, '着せ替え：' || it.name || ' ×' || n);
    if l.bonus then bused := bused + take; end if;
    need := need - take;
  end loop;
  if bused > 0 then
    y2 := round((tot - bused) * ynum / yden, 2);
    update gift_sends set bonus_coins = bused, yen = y2, platform_share = y2 - share where id = sid;
  end if;
  insert into dressup_owned(channel_id, slug, from_user, from_nick, gift_send_id, qty) values (p_channel, it.slug, p_user, p_nick, sid, n);
  return jsonb_build_object('ok', true, 'balance', bal - tot, 'qty', n, 'combo', cmb, 'total', before + n, 'gold', before + n >= gold_at, 'send_id', sid,
    'item', jsonb_build_object('slug', it.slug, 'name', it.name, 'thumb_url', it.thumb_url, 'gold_thumb_url', it.gold_thumb_url));
end $function$;

-- 6) 返金・チャージバック：その支払いの初回ボーナスで使っていない分を取り消す。購入コインの回収にボーナスコインは使わない
CREATE OR REPLACE FUNCTION public.wallet_clawback(p_pi text, p_coins integer, p_reason text, p_stripe_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lot wallet_lots; need int; take int; got int := 0; l record; unrec int; done int; bl record;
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
  return jsonb_build_object('ok', true, 'due', need, 'recovered', got, 'unrecovered', unrec);
end $function$;

-- 確認（1行）：新しい値段・ボーナスの設定・関数が入ったか
select (value::jsonb->'pack_coins'->>'117') = '50' and (value::jsonb->'first_bonus'->>'117') = '50' as price_ok,
  exists (select 1 from information_schema.columns where table_name = 'wallet_lots' and column_name = 'bonus') as bonus_col_ok,
  exists (select 1 from pg_proc where proname = 'wallet_bonus') as bonus_fn_ok
from app_config where key = 'gift_settings';

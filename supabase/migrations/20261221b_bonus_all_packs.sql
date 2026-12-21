-- 2026-12-21 ボーナスコインを全パックに（本人決定・ふわ指示書「Vぶい ボーナスコイン追加指示」）
-- ・初回ボーナス：全12パックに付ける（1アカウント1回・1枚のカード1回・期限なしのオファー）。50コインが一番お得に見える数
-- ・2回目以降のまとめ買いボーナス：500コイン以上のパックに常に付ける（初回ボーナスを受け取った支払いには付けない＝重複なし）
-- ・どちらもボーナスコイン（30日・先に使う・払い戻し対象外・返金／チャージバックで未使用分を取り消し）。配信者への還元は購入コインと同じ
-- ・数は設定（app_config の gift_settings の first_bonus／bulk_bonus：円→ボーナスコイン）で変えられる。キャンペーンで増やすときもここを変えるだけ
-- 何回流しても同じ結果になる
update app_config set value = (value::jsonb
  || jsonb_build_object(
    'first_bonus', jsonb_build_object('117', 50, '234', 67, '467', 103, '1168', 187, '1636', 233, '2336', 307, '3505', 419,
                                      '7009', 719, '11682', 1049, '23364', 1787, '70093', 4471, '116822', 6487),
    'bulk_bonus', jsonb_build_object('1168', 23, '1636', 37, '2336', 57, '3505', 89, '7009', 187, '11682', 317,
                                     '23364', 647, '70093', 1997, '116822', 3400)))::text
where key = 'gift_settings';

-- まとめ買いボーナスを入れる（同じ支払いには1回だけ。返金で取り消すため支払い（payment_intent）と結びつける）
create or replace function public.wallet_bonus_bulk(p_user uuid, p_coins integer, p_pi text, p_days integer default 30)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare lid bigint; r text;
begin
  if coalesce(p_coins, 0) <= 0 or p_pi is null then return jsonb_build_object('ok', false, 'reason', 'no_bonus'); end if;
  r := 'bulk:' || p_pi;
  perform pg_advisory_xact_lock(hashtext(r));
  if exists (select 1 from wallet_lots where ref = r) then return jsonb_build_object('ok', true, 'dup', true); end if;
  if exists (select 1 from wallet_clawbacks where payment_intent = p_pi) then return jsonb_build_object('ok', false, 'reason', 'refunded'); end if;
  insert into wallet_lots(user_id, amount, remaining, source, ref, yen, expires_at, payment_intent, bonus)
    values (p_user, p_coins, p_coins, 'bonus_bulk', r, 0, now() + make_interval(days => greatest(coalesce(p_days, 30), 1)), p_pi, true)
    returning id into lid;
  insert into wallet_ledger(user_id, kind, amount, lot_id, note) values (p_user, 'bonus', p_coins, lid, 'まとめ買いボーナス');
  return jsonb_build_object('ok', true, 'lot_id', lid);
end $function$;
revoke all on function public.wallet_bonus_bulk(uuid, integer, text, integer) from public, anon, authenticated;

-- 確認（1行）：全部 true なら成功
select (value::jsonb->'first_bonus'->>'116822') = '6487' as first_ok,
  (value::jsonb->'bulk_bonus'->>'116822') = '3400' as bulk_ok,
  exists (select 1 from pg_proc where proname = 'wallet_bonus_bulk') as fn_ok
from app_config where key = 'gift_settings';

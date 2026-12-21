-- 2026-12-21 初回ボーナスが付かなかった件の直し（本番だけで起きていた）
-- 原因：ボーナスを入れる関数（wallet_bonus・wallet_bonus_bulk）を、サーバー（service_role）が呼べる設定になっていなかった
-- 1) サーバーから呼べるようにする
grant execute on function public.wallet_bonus(uuid, integer, text, text, integer) to service_role;
grant execute on function public.wallet_bonus_bulk(uuid, integer, text, integer) to service_role;

-- 2) 今日（価格改定後）の購入で、まだ初回ボーナスを受け取っていない人に、付くはずだった初回ボーナスを入れる
--    何回流しても二重には入らない（受け取り済みなら wallet_bonus が断る）
select l.id as lot_id, l.yen, public.wallet_bonus(l.user_id, (s.v->'first_bonus'->>(l.yen::text))::int, l.payment_intent, null,
         coalesce((s.v->>'bonus_days')::int, 30)) as result
  from wallet_lots l, (select value::jsonb v from app_config where key = 'gift_settings') s
 where l.source = 'stripe' and not l.bonus and l.created_at >= '2026-12-21'
   and (s.v->'first_bonus'->>(l.yen::text)) is not null
   and not exists (select 1 from first_bonus_claims c where c.user_id = l.user_id)
 order by l.id;

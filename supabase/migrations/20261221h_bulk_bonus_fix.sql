-- 2026-12-21 2回目以降の「まとめ買いボーナス」が付かなかった件の直し（本番・テストの両方で流す）
-- 原因：コインの入れ物の種類に「bonus_bulk」を入れてよい設定がなかった
-- 何回流しても同じ結果になる（二重には入らない）
alter table public.wallet_lots drop constraint if exists wallet_lots_source_check;
alter table public.wallet_lots add constraint wallet_lots_source_check check (source = any (array['stripe', 'test', 'bonus', 'bonus_bulk']));

-- 今日の購入で、初回ボーナスが付いていない支払いに、付くはずだったまとめ買いボーナスを入れる
select l.id as lot_id, l.yen, public.wallet_bonus_bulk(l.user_id, (s.v->'bulk_bonus'->>(l.yen::text))::int, l.payment_intent,
         coalesce((s.v->>'bonus_days')::int, 30)) as result
  from wallet_lots l, (select value::jsonb v from app_config where key = 'gift_settings') s
 where l.source = 'stripe' and not l.bonus and l.created_at >= '2026-12-21' and l.payment_intent is not null
   and (s.v->'bulk_bonus'->>(l.yen::text)) is not null
   and not exists (select 1 from wallet_lots b where b.payment_intent = l.payment_intent and b.bonus)
 order by l.id;

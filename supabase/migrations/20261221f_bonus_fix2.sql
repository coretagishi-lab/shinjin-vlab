-- 2026-12-21 初回ボーナスが付かない件の直し（その2・本番とテストの両方で流す）
-- 原因：コインの記録の表に「ボーナス」という種類を入れてよい設定がなかった（その1の権限の直しも含む）
-- 何回流しても同じ結果になる。最後に、今日付かなかった初回ボーナスを入れる

-- 1) コインの入れ物：種類に「bonus」を足す
alter table public.wallet_lots drop constraint if exists wallet_lots_source_check;
alter table public.wallet_lots add constraint wallet_lots_source_check check (source = any (array['stripe', 'test', 'bonus']));

-- 2) コインの出入りの記録：種類に「bonus」「bonus_void（ボーナスの取り消し）」を足す
alter table public.wallet_ledger drop constraint if exists wallet_ledger_kind_check;
alter table public.wallet_ledger add constraint wallet_ledger_kind_check
  check (kind = any (array['charge', 'gift', 'expire', 'adjust', 'refund', 'clawback', 'debt_repay', 'bonus', 'bonus_void']));

-- 3) ボーナスを入れる関数を、サーバーから呼べるようにする
grant execute on function public.wallet_bonus(uuid, integer, text, text, integer) to service_role;
grant execute on function public.wallet_bonus_bulk(uuid, integer, text, integer) to service_role;

-- 4) 今日（価格改定後）の購入で、まだ初回ボーナスを受け取っていない人に、付くはずだった分を入れる
select l.id as lot_id, l.yen, public.wallet_bonus(l.user_id, (s.v->'first_bonus'->>(l.yen::text))::int, l.payment_intent, null,
         coalesce((s.v->>'bonus_days')::int, 30)) as result
  from wallet_lots l, (select value::jsonb v from app_config where key = 'gift_settings') s
 where l.source = 'stripe' and not l.bonus and l.created_at >= '2026-12-21'
   and (s.v->'first_bonus'->>(l.yen::text)) is not null
   and not exists (select 1 from first_bonus_claims c where c.user_id = l.user_id)
 order by l.id;

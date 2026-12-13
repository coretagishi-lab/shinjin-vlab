-- サイトへのアクセスとVぶいの中の動きを追えるようにする（2026-12-14 田岸さん「裏でVVの動きやアクセスを追えるように」）
--   events に「おまけの情報（meta）」を足す：どこから来たか（参照元のドメインだけ）・入口・スマホかPCか・初めての端末か など
--   個人を特定する情報（メール・名前・IPアドレス・URLの全文）は入れない
alter table public.events add column if not exists meta jsonb;
alter table public.events drop constraint if exists events_meta_small;
alter table public.events add constraint events_meta_small check (meta is null or pg_column_size(meta) <= 1500);
alter table public.events drop constraint if exists events_kind_short;
alter table public.events add constraint events_kind_short check (char_length(kind) <= 40) not valid;
create index if not exists events_created_idx on public.events (created_at);
-- 誰でも「書き込み」だけはできる（今まで通り）。それ以外の強い権限は外す（データは消さない）
revoke truncate, trigger, references on public.events from anon, authenticated;

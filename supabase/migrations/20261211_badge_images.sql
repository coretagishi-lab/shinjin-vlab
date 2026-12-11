-- バッジの絵（スタンプ）。ふわさんのデザインが届いたら、ここにURLを入れる（無いあいだは仮のスタンプを出す）
alter table public.badge_defs add column if not exists image_url text;

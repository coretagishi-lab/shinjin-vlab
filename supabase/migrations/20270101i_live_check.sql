-- 配信チェック（2027-01-01・まずテスト用データベースだけ）：Vぶいのソースが映っているか／いちばん上に置いた日
alter table public.overlay_status add column if not exists shown boolean, add column if not exists top_at timestamptz;

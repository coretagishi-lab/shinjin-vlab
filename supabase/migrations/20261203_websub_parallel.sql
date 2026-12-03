-- 2026-12-03 WebSub（プッシュ通知）で配信中を見つける仕組み：並行稼働用（本番に適用済み。記録用）
create table if not exists public.websub_subs (
  channel_id text primary key, state text not null default 'pending', lease_until timestamptz, lease_seconds int,
  requested_at timestamptz, verified_at timestamptz, fail_count int not null default 0, last_error text);
create table if not exists public.websub_queue (
  id bigserial primary key, video_id text not null, channel_id text, deleted boolean not null default false,
  received_at timestamptz not null default now(), processed_at timestamptz);
create index if not exists websub_queue_open on public.websub_queue (received_at) where processed_at is null;
create table if not exists public.websub_detect (
  video_id text primary key, channel_id text, first_push_at timestamptz, status text, scheduled_start_at timestamptz,
  actual_start_at timestamptz, actual_end_at timestamptz, live_found_at timestamptz, ended_found_at timestamptz,
  next_check_at timestamptz, checks int not null default 0, updated_at timestamptz not null default now());
create index if not exists websub_detect_next on public.websub_detect (next_check_at) where next_check_at is not null;
create table if not exists public.stream_live_seen (video_id text primary key, channel_id text, seen_at timestamptz not null default now());
alter table public.websub_subs enable row level security;
alter table public.websub_queue enable row level security;
alter table public.websub_detect enable row level security;
alter table public.stream_live_seen enable row level security;
create or replace function public.stream_live_seen_add() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'live' and (tg_op = 'INSERT' or old.status is distinct from 'live') then
    insert into public.stream_live_seen (video_id, channel_id) values (new.id, new.channel_id) on conflict do nothing;
  end if;
  return new;
end $$;
create or replace trigger stream_live_seen_add after insert or update of status on public.streams for each row execute function public.stream_live_seen_add();
create or replace function public.websub_counts() returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object('pending', count(*) filter (where state = 'pending'), 'active', count(*) filter (where state = 'active'), 'failed', count(*) filter (where state = 'failed')) from public.websub_subs; $$;
revoke all on function public.websub_counts() from public, anon, authenticated;
grant execute on function public.websub_counts() to service_role;
-- app_config: websub_secret（ランダム）、websub_settings {"batch_min":5,"subscribe_per_run":300,"lease_seconds":432000,"live_check_min":10,"upcoming_check_min":10,"upcoming_max_hours":2}
-- cron: vtuber-websub-subscribe（10分ごと）、vtuber-websub-process（5分ごと）

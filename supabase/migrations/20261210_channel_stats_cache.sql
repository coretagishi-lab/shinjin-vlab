-- 名鑑（channel_list）の読み込みが重く、混んでいると3秒の制限を超えて失敗していた（2026-12-10 iPadで「配信中0」）
--   原因：開くたびに配信3万件以上を数え直していた（約1.6秒）。配信回数・合計時間・最高視聴者数を表に置いて、5分ごとに数え直す
create table if not exists public.channel_stats_cache (
  channel_id text primary key,
  stream_count bigint not null default 0,
  total_stream_sec bigint not null default 0,
  best_peak_viewers integer,
  updated_at timestamptz not null default now()
);
alter table public.channel_stats_cache enable row level security;
revoke all on public.channel_stats_cache from anon, authenticated;

create or replace function public.refresh_channel_stats_cache() returns void
language sql security definer set search_path = public as $$
  insert into channel_stats_cache (channel_id, stream_count, total_stream_sec, best_peak_viewers, updated_at)
  select channel_id, stream_count, total_stream_sec, best_peak_viewers, now() from channel_stats
  on conflict (channel_id) do update set stream_count = excluded.stream_count, total_stream_sec = excluded.total_stream_sec,
    best_peak_viewers = excluded.best_peak_viewers, updated_at = excluded.updated_at;
$$;
revoke all on function public.refresh_channel_stats_cache() from public, anon, authenticated;
select public.refresh_channel_stats_cache();

create or replace view public.channel_list as
 SELECT c.id,
    COALESCE(NULLIF(c.custom_title, ''::text), c.title) AS title,
    c.handle,
    COALESCE(c.custom_icon_url, c.thumbnail_url) AS thumbnail_url,
    c.subscriber_count,
    c.subscriber_hidden,
    c.channel_created_at,
    c.first_stream_at,
    c.status,
    COALESCE(NULLIF(c.custom_bio, ''::text), c.description) AS description,
    COALESCE(s.stream_count, 0::bigint) AS stream_count,
    COALESCE(s.total_stream_sec, 0::bigint) AS total_stream_sec,
    s.best_peak_viewers,
    COALESCE(v.viewers_month, 0::bigint) AS viewers_month,
    c.created_at AS listed_at,
    c.x_handle,
    c.registered,
    c.collab_open,
    c.collab_genres
   FROM channels c
     LEFT JOIN channel_stats_cache s ON s.channel_id = c.id
     LEFT JOIN channel_month_views v ON v.channel_id = c.id
  WHERE c.status = ANY (ARRAY['active'::text, 'graduated'::text]);

select cron.schedule('vtuber-channel-stats-cache', '*/5 * * * *', 'select public.refresh_channel_stats_cache()');

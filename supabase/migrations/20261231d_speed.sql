-- サイトが重い件（2026-12-31 田岸さん）
-- 1) 人が来るたびに計算していた「登録者の伸び」「今月の見られた数」を、先に計算しておく（見るときは読むだけ）
-- 2) 5分ごとの配信の集計は、変わったチャンネルだけ書きかえる
-- 3) 視聴時間の記録（watch_log）が、連番の許可がなく一度も入っていなかったのを直す
-- 4) コメント・ギフトのアイコン：本人登録のライバーは、チャンネルのアイコンを使う（Googleの頭文字アイコンになっていた）

-- 1) 先に計算しておく表（画面からは、いままでと同じ channel_gain30 / channel_month_views を通して読む）
create table if not exists public.channel_gain_cache (channel_id text primary key, gain integer, days bigint);
create table if not exists public.channel_month_cache (channel_id text primary key, viewers_month bigint, impressions_month bigint, clicks_month bigint);
alter table public.channel_gain_cache enable row level security;
alter table public.channel_month_cache enable row level security;
revoke all on public.channel_gain_cache, public.channel_month_cache from anon, authenticated;

create or replace function public.refresh_channel_gain_cache() returns void language sql security definer set search_path = public as $f$
  insert into channel_gain_cache (channel_id, gain, days)
  select channel_id, (array_agg(subscriber_count order by day desc))[1] - (array_agg(subscriber_count order by day))[1], count(*)
    from channel_daily where day >= (now() at time zone 'Asia/Tokyo')::date - 30 and subscriber_count is not null group by channel_id
  on conflict (channel_id) do update set gain = excluded.gain, days = excluded.days
   where (channel_gain_cache.gain, channel_gain_cache.days) is distinct from (excluded.gain, excluded.days);
$f$;

create or replace function public.refresh_channel_month_cache() returns void language sql security definer set search_path = public as $f$
  with n as (
    select channel_id, count(distinct session_id) filter (where kind in ('page_view', 'dwell', 'impression')) as v,
           count(*) filter (where kind = 'impression') as i, count(*) filter (where kind in ('click_watch', 'click_subscribe')) as k
      from events where created_at >= date_trunc('month', now() at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo' and channel_id is not null group by channel_id
  ), a as (   -- 今月まだ見られていないチャンネルは0（月が変わったら0に戻る）
    select channel_id, v, i, k from n union all select c.channel_id, 0, 0, 0 from channel_month_cache c where not exists (select 1 from n where n.channel_id = c.channel_id)
  )
  insert into channel_month_cache (channel_id, viewers_month, impressions_month, clicks_month) select channel_id, v, i, k from a
  on conflict (channel_id) do update set viewers_month = excluded.viewers_month, impressions_month = excluded.impressions_month, clicks_month = excluded.clicks_month
   where (channel_month_cache.viewers_month, channel_month_cache.impressions_month, channel_month_cache.clicks_month) is distinct from (excluded.viewers_month, excluded.impressions_month, excluded.clicks_month);
$f$;
revoke all on function public.refresh_channel_gain_cache(), public.refresh_channel_month_cache() from public, anon, authenticated;
select public.refresh_channel_gain_cache(), public.refresh_channel_month_cache();

create or replace view public.channel_gain30 with (security_invoker = false) as select channel_id, gain, days from public.channel_gain_cache;
create or replace view public.channel_month_views as select channel_id, viewers_month, impressions_month, clicks_month from public.channel_month_cache;

-- いつ計算し直すかは、下の 5) にまとめた

-- 2) 変わったチャンネルだけ書きかえる
create or replace function public.refresh_channel_stats_cache() returns void language sql security definer set search_path = public as $f$
  insert into channel_stats_cache (channel_id, stream_count, total_stream_sec, best_peak_viewers, updated_at)
  select channel_id, stream_count, total_stream_sec, best_peak_viewers, now() from channel_stats
  on conflict (channel_id) do update set stream_count = excluded.stream_count, total_stream_sec = excluded.total_stream_sec,
    best_peak_viewers = excluded.best_peak_viewers, updated_at = excluded.updated_at
   where (channel_stats_cache.stream_count, channel_stats_cache.total_stream_sec, channel_stats_cache.best_peak_viewers)
     is distinct from (excluded.stream_count, excluded.total_stream_sec, excluded.best_peak_viewers);
$f$;

-- 3) 視聴時間の記録
grant usage on sequence public.watch_log_id_seq to anon, authenticated;

-- 4) コメント・ギフトのアイコン：自分で選んだアイコン → 本人登録のチャンネルのアイコン → Googleのアイコン
create or replace function public.vbui_comment_avatar_fill() returns trigger language plpgsql security definer set search_path = public, auth as $f$
begin
  if new.avatar_url is null and new.user_id is not null and coalesce(new.kind, 'comment') in ('comment', 'gift', 'rescue') then
    select coalesce(nullif(p.avatar_url, ''),
                    (select coalesce(nullif(c.custom_icon_url, ''), c.thumbnail_url) from channels c where c.owner_user_id = u.id and c.registered order by c.registered_at limit 1),
                    u.raw_user_meta_data->>'avatar_url', u.raw_user_meta_data->>'picture')
      into new.avatar_url
      from auth.users u left join public.profiles p on p.user_id = u.id
     where u.id = new.user_id;
  end if;
  return new;
end $f$;

-- 5) 統計は1日1回（毎朝4時40分）にする（2026-12-31 田岸さん「1日1回、これくらい増えたとわかればいい」）
--    前は、配信回数・合計時間・最高同接の集計を5分ごとに全員分やり直していて、裏で動く処理の中でいちばん重かった
create or replace function public.refresh_daily_caches() returns void language plpgsql security definer set search_path = public as $f$
begin
  perform refresh_channel_stats_cache(); perform refresh_channel_gain_cache(); perform refresh_channel_month_cache();
end $f$;
-- 新しく入ったチャンネルだけは、朝を待たずに1時間ごとに数を入れる（まだ数がない人だけなので軽い）
create or replace function public.fill_channel_stats_cache() returns void language sql security definer set search_path = public as $f$
  insert into channel_stats_cache (channel_id, stream_count, total_stream_sec, best_peak_viewers, updated_at)
  select c.id, x.n, x.sec, x.pk, now()
    from channels c cross join lateral (
      select count(*) filter (where ok) n, coalesce(sum(least(extract(epoch from coalesce(s.actual_end_at, now()) - s.actual_start_at), 86400)) filter (where ok), 0)::bigint sec, max(s.peak_viewers) pk
        from (select *, actual_start_at is not null and ((status = 'ended' and actual_end_at is not null) or status = 'live') ok from streams where channel_id = c.id) s) x
   where not exists (select 1 from channel_stats_cache k where k.channel_id = c.id)
  on conflict (channel_id) do nothing;
$f$;
revoke all on function public.refresh_daily_caches(), public.fill_channel_stats_cache() from public, anon, authenticated;
select cron.schedule('vtuber-daily-cache', '40 19 * * *', 'select public.refresh_daily_caches()');
select cron.schedule('vtuber-stats-new', '7 * * * *', 'select public.fill_channel_stats_cache()');
select cron.unschedule(jobid) from cron.job where jobname = 'vtuber-channel-stats-cache';

-- 6) ギフトの帯は合図（broadcast）で届くようにしたので、データベースの見張りをやめる（だれかが開いている間ずっと1秒に10回調べていた）
do $d$ begin
  if exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'gift_ticker') then
    alter publication supabase_realtime drop table public.gift_ticker;
  end if;
end $d$;

select 'speed ready' as ok;

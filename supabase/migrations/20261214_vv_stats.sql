-- Vぶいのアクセス・行動の統計（2026-12-14）
-- 1) events.kind の古い許可リスト（page_view など6種類だけ）のせいで、12/14 に足した visit・tab・login などが
--    すべて弾かれて記録されていなかった → 英小文字と _ の名前なら何でも入るようにする
alter table public.events drop constraint if exists events_kind_check;
do $$ begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.events'::regclass and conname = 'events_kind_fmt') then
    alter table public.events add constraint events_kind_fmt check (kind ~ '^[a-z][a-z0-9_]{1,39}$');
  end if;
end $$;
create index if not exists events_kind_created_idx on public.events (kind, created_at);

-- 2) 統計：運営・テストアカウントの端末（meta.st = 1 を一度でも送った端末）は丸ごと外す
create or replace function public.vv_stats(p_days int default 7) returns jsonb
language sql stable security definer set search_path = public as $$
with staff as (
  select distinct session_id from events where meta->>'st' = '1'
), ev as (
  select e.*, coalesce(e.meta->>'v', e.session_id || ':' || to_char(e.created_at at time zone 'Asia/Tokyo', 'YYYYMMDD')) as vid,
         (e.created_at at time zone 'Asia/Tokyo')::date as d
  from events e
  where e.created_at >= now() - make_interval(days => greatest(1, least(p_days, 90)))
    and e.session_id is not null and e.session_id not in (select session_id from staff)
), vis as (   -- 1回の訪問ごと
  select vid, min(session_id) as dev, min(created_at) as t0, max(created_at) as t1, min(d) as d,
         bool_or(kind = 'visit' and meta->>'first' in ('1', 'true')) as first,
         max(case when kind = 'leave' then (meta->>'sec')::int end) as leave_sec,
         count(*) filter (where kind not in ('visit', 'leave', 'err', 'impression')) as acts,
         bool_or(kind = 'page_view') as card, bool_or(kind in ('click_watch', 'watch_open')) as watch,
         bool_or(kind = 'ov' and meta->>'id' = 'join') as join_open, bool_or(kind in ('signup', 'login')) as login,
         bool_or(kind = 'oshi_add') as oshi, bool_or(kind = 'charge') as charge, bool_or(kind = 'gift') as gift,
         bool_or(kind = 'comment') as comment, bool_or(kind in ('dm_req', 'dm_send')) as dm,
         bool_or(kind = 'tab' and meta->>'t' = 'discover') as t_discover, bool_or(kind = 'tab' and meta->>'t' = 'dir') as t_dir,
         bool_or(kind = 'tab' and meta->>'t' = 'msg') as t_msg, bool_or(kind = 'tab' and meta->>'t' = 'my') as t_my
  from ev group by vid
  having bool_or(kind = 'visit')
), vis2 as (
  select *, greatest(coalesce(leave_sec, 0), extract(epoch from t1 - t0)::int) as sec from vis
), firstv as (   -- 端末ごと・日ごとの最初の訪問（どこから来たかを数える）
  select distinct on (session_id, d) session_id, d, meta from ev where kind = 'visit' order by session_id, d, created_at
), lastleave as (   -- 訪問ごとの最後の「離れた」記録 ＝ 離脱した場所
  select distinct on (vid) vid, meta from ev where kind = 'leave' order by vid, created_at desc
)
select jsonb_build_object(
  'days', p_days,
  'at', now(),
  'note', '運営・テストアカウントの端末は除外。訪問＝開いてから30分以上はなれるまで。直帰＝何も操作せずに離れた訪問',
  'total', (select jsonb_build_object(
      'visitors', count(distinct dev), 'visits', count(*), 'new_devices', count(*) filter (where first),
      'bounce_pct', round(100.0 * count(*) filter (where acts = 0) / nullif(count(*), 0), 1),
      'median_sec', percentile_cont(0.5) within group (order by sec),
      'returning_devices', (select count(*) from (select dev from vis2 group by dev having count(distinct d) >= 2) x)
    ) from vis2),
  'daily', (select coalesce(jsonb_agg(x order by x.d), '[]') from (
      select d, count(distinct dev) as visitors, count(*) as visits, count(*) filter (where first) as new,
             round(100.0 * count(*) filter (where acts = 0) / nullif(count(*), 0)) as bounce_pct,
             percentile_cont(0.5) within group (order by sec) as median_sec
      from vis2 group by d) x),
  'sources', (select coalesce(jsonb_agg(x), '[]') from (select coalesce(nullif(meta->>'ref', ''), 'direct') as ref, count(*) as n from firstv group by 1 order by 2 desc limit 15) x),
  'utm', (select coalesce(jsonb_agg(x), '[]') from (select meta->>'src' as src, count(*) as n from firstv where meta->>'src' is not null group by 1 order by 2 desc limit 10) x),
  'landing', (select coalesce(jsonb_agg(x), '[]') from (select coalesce(meta->>'land', '?') as land, count(*) as n from firstv group by 1 order by 2 desc) x),
  'device', (select coalesce(jsonb_agg(x), '[]') from (select coalesce(meta->>'dev', '?') as dev, count(*) filter (where meta->>'pwa' in ('1', 'true')) as pwa, count(*) as n from firstv group by 1 order by 3 desc) x),
  'funnel', (select jsonb_build_object(
      'visits', count(*), 'card', count(*) filter (where card), 'watch', count(*) filter (where watch),
      'join_open', count(*) filter (where join_open), 'login', count(*) filter (where login), 'oshi', count(*) filter (where oshi),
      'comment', count(*) filter (where comment), 'charge', count(*) filter (where charge), 'gift', count(*) filter (where gift), 'dm', count(*) filter (where dm),
      'tab_discover', count(*) filter (where t_discover), 'tab_dir', count(*) filter (where t_dir), 'tab_msg', count(*) filter (where t_msg), 'tab_my', count(*) filter (where t_my)
    ) from vis2),
  'exits', (select coalesce(jsonb_agg(x), '[]') from (
      select case when l.meta->>'w' = '1' then 'watch' when l.meta->>'ov' is not null then 'ov:' || (l.meta->>'ov') when l.meta->>'card' = '1' then 'card' else 'tab:' || coalesce(l.meta->>'t', '?') end as place,
             count(*) as n, round(avg(case when v.acts = 0 then 1 else 0 end) * 100) as bounce_pct
      from lastleave l join vis2 v using (vid) group by 1 order by 2 desc limit 15) x),
  'scroll', (select coalesce(jsonb_agg(x), '[]') from (
      select meta->>'from' as tab, count(*) as n, percentile_cont(0.5) within group (order by (meta->>'sd')::int) as median_pct,
             percentile_cont(0.5) within group (order by (meta->>'sec')::int) as median_sec
      from ev where kind = 'tab' and meta ? 'from' group by 1 order by 2 desc) x),
  'tabs', (select coalesce(jsonb_agg(x), '[]') from (select meta->>'t' as tab, count(*) as n from ev where kind = 'tab' group by 1 order by 2 desc) x),
  'overlays', (select coalesce(jsonb_agg(x), '[]') from (select meta->>'id' as id, count(*) as n from ev where kind = 'ov' group by 1 order by 2 desc limit 15) x),
  'actions', (select coalesce(jsonb_agg(x), '[]') from (select kind, coalesce(meta->>'k', '') as k, count(*) as n from ev where kind in ('seg', 'mode', 'sort', 'search', 'push_on', 'share_card') group by 1, 2 order by 3 desc limit 20) x),
  'top_cards', (select coalesce(jsonb_agg(x), '[]') from (select c.title, count(*) as n, count(distinct ev.session_id) as devs from ev join channels c on c.id = ev.channel_id where ev.kind = 'page_view' and ev.vid in (select vid from vis2) group by 1 order by 2 desc limit 10) x),
  'top_watch', (select coalesce(jsonb_agg(x), '[]') from (select c.title, count(*) as n, count(distinct ev.session_id) as devs from ev join channels c on c.id = ev.channel_id where ev.kind in ('click_watch', 'watch_open') and ev.vid in (select vid from vis2) group by 1 order by 2 desc limit 10) x),
  'watch_sec', (select jsonb_build_object('n', count(*), 'median', percentile_cont(0.5) within group (order by (meta->>'sec')::int)) from ev where kind = 'watch_close'),
  'hours', (select coalesce(jsonb_agg(x order by x.h), '[]') from (select extract(hour from created_at at time zone 'Asia/Tokyo')::int as h, count(*) as n from ev where kind = 'visit' group by 1) x),
  'errors', (select coalesce(jsonb_agg(x), '[]') from (select meta->>'m' as m, meta->>'at' as at, count(*) as n from ev where kind = 'err' group by 1, 2 order by 3 desc limit 8) x)
);
$$;
revoke all on function public.vv_stats(int) from public, anon, authenticated;
grant execute on function public.vv_stats(int) to service_role;

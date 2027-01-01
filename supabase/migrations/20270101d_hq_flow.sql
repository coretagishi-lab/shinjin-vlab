-- 運営レポート：本サイトに来た人の経路と、LPからの流れ（2027-01-01 田岸さん）
--   主役は「本サイト（Vぶい本体）に来た端末」。内訳は、期間内で最初に来たときの経路で1台1つに分ける（足すと全体になる）
--   「LPから」は、同じ端末が24時間以内にLPを見ていたときだけ。LPの印（utm_source=lp_…）がついたリンクがXに直接貼られていることがあるので、印だけでは数えない
create or replace function public.hq_flow(p_days integer default 30, p_excl_test boolean default true)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare res jsonb;
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then raise exception 'not_admin'; end if;
  p_days := case when p_days = -1 then -1 else greatest(1, least(coalesce(p_days, 30), 365)) end;
  with
  prm as (
    select ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else p_days - 1 end) as d0,
           ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else 0 end) as d1
  ),
  days as (select generate_series((select d0 from prm), (select d1 from prm), interval '1 day')::date as d),
  staff as (select distinct session_id from events where p_excl_test and (meta ->> 'st') = '1' and session_id is not null),
  ev as materialized (
    select (created_at at time zone 'Asia/Tokyo')::date as d, session_id as vid, kind, created_at as at,
           coalesce(meta ->> 'land', '') as land, lower(coalesce(meta ->> 'ref', '')) as ref, lower(coalesce(meta ->> 'src', '')) as src,
           (kind in ('lp_click', 'lp_heat') or coalesce(meta ->> 'land', '') like 'lp\_%' or coalesce(meta ->> 't', '') like 'lp\_%') as is_lp
      from events
     where session_id is not null and session_id not in (select session_id from staff)
       and created_at >= ((select d0 from prm)::timestamp at time zone 'Asia/Tokyo') - interval '1 day'
       and created_at < (((select d1 from prm) + 1)::timestamp at time zone 'Asia/Tokyo')
  ),
  lpv as (select vid, at, d, land from ev where kind = 'visit' and is_lp),
  mainv as (select * from ev where not is_lp and d >= (select d0 from prm)),
  mu as (select vid, min(at) as at from mainv group by vid),
  -- 訪問ごとの経路。ログインの画面から戻ったとき・30分以上たって戻ってきたときは、経路がわからないので使わない
  hit as (
    select m.vid, m.at, m.d,
           case when exists (select 1 from lpv l where l.vid = m.vid and l.at <= m.at and l.at > m.at - interval '24 hours') then 'lp'
                when m.ref ~ '^(accounts|myaccount)\.google\.' or m.land = 'return' then null
                when m.ref ~ '(^|\.)mail\.' then 'other'
                when m.ref ~ '(^|\.)(google|yahoo|bing|duckduckgo|ecosia|baidu|naver)\.' or m.ref like '%googlequicksearchbox%' then 'search'
                when m.ref in ('t.co', 'x.com', 'twitter.com', 'mobile.twitter.com') or m.ref like 'com.twitter.%' or m.src in ('x', 'twitter') then 'x'
                when m.ref ~ '(^|\.)(youtube\.com|youtu\.be)$' then 'youtube'
                when m.ref in ('', 'direct') then 'direct'
                else 'other' end as ch
      from mainv m where m.kind = 'visit'
  ),
  -- その端末が期間内で最初に来たときの経路。LPを通って来たことがある端末は、いつもLPに数える（LPの「本サイトへ進んだ」と合うように）
  ft as (select distinct on (vid) vid, ch from hit where ch is not null order by vid, at),
  chan as (select mu.vid, case when mu.vid in (select vid from hit where ch = 'lp') then 'lp' else coalesce(ft.ch, 'direct') end as ch from mu left join ft on ft.vid = mu.vid),
  lpp as (select l.vid, min(l.at) as at from lpv l where l.d >= (select d0 from prm) group by l.vid),
  thr as (select distinct h.vid from hit h where h.ch = 'lp' and h.vid in (select vid from lpp))
  select jsonb_build_object(
    'main', (select count(*) from mu),
    'ch', (select jsonb_object_agg(ch, n) from (select ch, count(*) n from chan group by ch) t),
    'search_ever', (select count(distinct vid) from hit where ch = 'search'),
    'search_by', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select case when ref like '%google%' then 'Google' when ref like '%yahoo%' then 'Yahoo!' when ref like '%bing%' then 'Bing' else 'そのほか' end k, count(distinct m.vid) n
                    from mainv m join hit h on h.vid = m.vid and h.at = m.at where h.ch = 'search' group by 1) t),
    'lp', (select count(*) from lpp),
    'lp_to', (select count(*) from thr),
    'lp_by', (select jsonb_agg(jsonb_build_object('k', x.land, 'n', x.n, 'to', x.t) order by x.n desc) from (
                select l.land, count(distinct l.vid) n, count(distinct l.vid) filter (where exists (select 1 from hit h where h.vid = l.vid and h.at >= l.at and h.at < l.at + interval '24 hours')) t
                  from lpv l where l.d >= (select d0 from prm) group by l.land) x),
    'daily', (select jsonb_agg(jsonb_build_object('d', dd.d, 'main', coalesce(a.n, 0), 'search', coalesce(b.s, 0), 'x', coalesce(b.x, 0), 'lp_to', coalesce(b.l, 0), 'lp', coalesce(c.n, 0)) order by dd.d)
                from days dd
                left join (select d, count(distinct vid) n from mainv group by d) a on a.d = dd.d
                left join (select d, count(distinct vid) filter (where ch = 'search') s, count(distinct vid) filter (where ch = 'x') x, count(distinct vid) filter (where ch = 'lp') l from hit group by d) b on b.d = dd.d
                left join (select d, count(distinct vid) n from lpv group by d) c on c.d = dd.d)
  ) into res;
  return res;
end $function$;
revoke all on function public.hq_flow(integer, boolean) from public, anon;
grant execute on function public.hq_flow(integer, boolean) to authenticated;

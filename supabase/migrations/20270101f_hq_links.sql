CREATE OR REPLACE FUNCTION public.hq_links(p_days integer DEFAULT 30, p_excl_test boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
-- 運営レポート：どのリンクから何人来たか（2027-01-01 田岸さん）。Xなど外のサイトから来た訪問を、アドレスの印（utm）ごとに数える
declare res jsonb;
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then raise exception 'not_admin'; end if;
  p_days := case when p_days = -1 then -1 else greatest(1, least(coalesce(p_days, 30), 365)) end;
  with
  prm as (
    select (((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else p_days - 1 end)::timestamp at time zone 'Asia/Tokyo') as t0,
           (((now() at time zone 'Asia/Tokyo')::date + case when p_days = -1 then 0 else 1 end)::timestamp at time zone 'Asia/Tokyo') as t1
  ),
  staff as (select distinct session_id from events where p_excl_test and (meta ->> 'st') = '1' and session_id is not null),
  v as materialized (
    select session_id as vid, created_at as at, lower(coalesce(meta ->> 'ref', '')) as ref,
           case when meta ->> 'land' like 'lp\_%' then 'lp' else 'main' end as pg,
           coalesce(meta ->> 'src', '') as src, coalesce(meta ->> 'med', '') as med, coalesce(meta ->> 'cmp', '') as cmp, coalesce(meta ->> 'cnt', '') as cnt,
           coalesce(meta ->> 'ad', '') as ad, coalesce(meta ->> 'rp', '') as rp
      from events, prm
     where kind = 'visit' and session_id is not null and created_at >= prm.t0 and created_at < prm.t1 and session_id not in (select session_id from staff)
  ),
  x as (select * from v where ref in ('t.co', 'x.com', 'twitter.com', 'mobile.twitter.com') or ref like 'com.twitter.%'),
  rg as (select session_id as vid, max(created_at) as at from events where kind in ('signup', 'vt_reg') and session_id in (select vid from x) group by 1)
  select jsonb_build_object(
    'links', (select jsonb_agg(to_jsonb(t) order by t.n desc) from (
       select x.pg, x.src, x.med, x.cmp, x.cnt, x.ad, count(distinct x.vid) n, count(distinct x.vid) filter (where rg.at >= x.at) reg,
              to_char(min(x.at) at time zone 'Asia/Tokyo', 'MM/DD HH24:MI') as first, to_char(max(x.at) at time zone 'Asia/Tokyo', 'MM/DD HH24:MI') as last
         from x left join rg on rg.vid = x.vid group by 1, 2, 3, 4, 5, 6 order by 7 desc limit 30) t),
    'posts', (select jsonb_agg(to_jsonb(t) order by t.n desc) from (select rp, count(distinct vid) n from x where rp <> '' group by 1 order by 2 desc limit 20) t),
    'hours', (select jsonb_agg(jsonb_build_object('h', h, 'n', n) order by h) from (select extract(hour from at at time zone 'Asia/Tokyo')::int h, count(distinct vid) n from x group by 1) t)
  ) into res;
  return res;
end $function$;
revoke all on function public.hq_links(integer, boolean) from public, anon;
grant execute on function public.hq_links(integer, boolean) to authenticated;

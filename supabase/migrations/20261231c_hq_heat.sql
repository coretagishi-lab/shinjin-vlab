-- 運営レポート：LPのヒートマップ（2026-12-31 田岸さん依頼）
-- events の kind=lp_heat（js/lp-heat.js が送る）を集計して返す。運営だけが呼べる・読み取りだけ。
-- だれでも events に書けるので、形が正しい記録だけを使い、1台の端末が大きな数を入れても偏りすぎないようにする。
create or replace function public.hq_heat(p_days int default 30, p_excl_test boolean default true, p_page text default 'lp_vtuber')
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
declare res jsonb;
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then
    raise exception 'not_admin';
  end if;
  p_days := case when p_days = -1 then -1 else greatest(1, least(coalesce(p_days, 30), 365)) end;
  with prm as (
    select ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else p_days - 1 end)::timestamp at time zone 'Asia/Tokyo' as t0,
           ((now() at time zone 'Asia/Tokyo')::date + case when p_days = -1 then 0 else 1 end)::timestamp at time zone 'Asia/Tokyo' as t1
  ),
  raw as materialized (
    select session_id as vid, meta ->> 'lay' as lay, meta ->> 'ver' as ver, meta ->> 'taps' as taps, meta ->> 't' as t, (meta ->> 'r')::int as r, created_at
      from events, prm
     where kind = 'lp_heat' and created_at >= prm.t0 and created_at < prm.t1 and session_id is not null
       and meta ->> 'p' = p_page and meta ->> 'lay' in ('sp', 'pc') and meta ->> 'ver' ~ '^[a-z0-9]{1,12}$'
       and meta ->> 'taps' ~ '^([0-9]{1,2},[0-9]{1,4},[0-9]{1,4};)*$'
       and meta ->> 't' ~ '^[0-9]{1,3}(,[0-9]{1,3})*$' and meta ->> 'r' ~ '^[0-9]{1,3}$'
       and not (p_excl_test and exists (select 1 from events s where s.session_id = events.session_id and s.meta ->> 'st' = '1'))
  ),
  grp as (select lay, ver, count(distinct vid) as n, max(created_at) as at from raw group by 1, 2),
  tp as (   -- 押された場所：横2%・縦1%のマス。1台が同じマスを何度押しても5回まで
    select lay, ver, b, x, y, sum(least(c, 5))::int as c from (
      select r.lay, r.ver, r.vid, split_part(k, ',', 1)::int as b, least(split_part(k, ',', 2)::int, 1000) / 20 * 20 as x, least(split_part(k, ',', 3)::int, 1000) / 10 * 10 as y, count(*) as c
        from raw r, unnest(string_to_array(rtrim(r.taps, ';'), ';')) k where r.taps <> '' group by 1, 2, 3, 4, 5, 6) q
     group by 1, 2, 3, 4, 5
  ),
  tm as (   -- 見た時間：1台につき1か所5分まで
    select lay, ver, i, round(sum(least(s, 300))::numeric, 0) as s from (
      select r.lay, r.ver, r.vid, u.i, sum(u.v::int) as s from raw r, unnest(string_to_array(r.t, ',')) with ordinality u(v, i) group by 1, 2, 3, 4) q
     group by 1, 2, 3
  ),
  rc as (select lay, ver, r, count(*) as c from (select lay, ver, vid, max(r) as r from raw group by 1, 2, 3) q group by 1, 2, 3)
  select jsonb_build_object('at', now(), 'page', p_page, 'maps', coalesce((select jsonb_agg(jsonb_build_object(
    'lay', g.lay, 'ver', g.ver, 'n', g.n, 'at', g.at,
    'taps', coalesce((select jsonb_agg(jsonb_build_array(b, x, y, c)) from tp where tp.lay = g.lay and tp.ver = g.ver), '[]'::jsonb),
    'sec', coalesce((select jsonb_agg(s order by i) from tm where tm.lay = g.lay and tm.ver = g.ver), '[]'::jsonb),
    'reach', coalesce((select jsonb_agg(jsonb_build_array(r, c) order by r) from rc where rc.lay = g.lay and rc.ver = g.ver), '[]'::jsonb)
  ) order by g.at desc) from grp g), '[]'::jsonb)) into res;
  return res;
end $fn$;
revoke all on function public.hq_heat(int, boolean, text) from public, anon;
grant execute on function public.hq_heat(int, boolean, text) to authenticated;
select 'hq_heat ready' as ok;

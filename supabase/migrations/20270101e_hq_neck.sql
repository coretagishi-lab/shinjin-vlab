create or replace function public.hq_neck(p_days integer default 30, p_excl_test boolean default true)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
-- 運営レポート：初めて来た人が、登録までのどこで減っているか（2027-01-01 田岸さん）
--   1台を1人として、来た→何か押した→登録の画面を開いた→同意してGoogleへ→ログインできた→登録完了。先の段階に進んだ人は、前の段階にも入れる
--   アプリの中のブラウザ（Xなど）の記録は 2027-01-01 13:30 から。それより前は「Xのリンクからスマホで来た」をアプリの中とみなす
declare res jsonb; cut constant timestamptz := '2027-01-01 13:30+09';
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then raise exception 'not_admin'; end if;
  p_days := case when p_days = -1 then -1 else greatest(1, least(coalesce(p_days, 30), 365)) end;
  with
  prm as (
    select ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else p_days - 1 end) as d0,
           ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else 0 end) as d1
  ),
  days as (select generate_series((select d0 from prm), (select d1 from prm), interval '1 day')::date as d),
  ev as materialized (
    select session_id as vid, kind, created_at as at, meta,
           (kind in ('lp_click', 'lp_heat') or coalesce(meta ->> 'land', '') like 'lp\_%' or coalesce(meta ->> 't', '') like 'lp\_%') as is_lp
      from events
     where session_id is not null and created_at < (((select d1 from prm) + 1)::timestamp at time zone 'Asia/Tokyo')
       and not (p_excl_test and session_id in (select session_id from events where (meta ->> 'st') = '1' and session_id is not null))
  ),
  -- 期間の中で、本サイトに初めて来た端末
  nw as (select vid, min(at) as at from ev where not is_lp group by vid having min(at) >= ((select d0 from prm)::timestamp at time zone 'Asia/Tokyo')),
  m as materialized (select e.* from ev e join nw on nw.vid = e.vid where not e.is_lp),
  fv as (select distinct on (vid) vid, at, lower(coalesce(meta ->> 'ref', '')) as ref, lower(coalesce(meta ->> 'src', '')) as src, meta ->> 'dev' as dev, meta ->> 'app' as app from m where kind = 'visit' order by vid, at),
  who as (
    select nw.vid, (nw.at at time zone 'Asia/Tokyo')::date as d,
           case when fv.app is not null or (fv.at < cut and fv.dev = 'phone' and fv.ref = 't.co') then 'app'
                when fv.dev in ('phone', 'tablet') then 'phone' when fv.dev = 'pc' then 'pc' else 'none' end as pl,
           case when exists (select 1 from ev l where l.vid = nw.vid and l.is_lp and l.kind = 'visit' and l.at <= nw.at + interval '1 minute' and l.at > nw.at - interval '24 hours') then 'lp'
                when fv.ref ~ '^(accounts|myaccount)\.google\.' or fv.ref ~ '(^|\.)mail\.' then 'direct'
                when fv.ref ~ '(^|\.)(google|yahoo|bing|duckduckgo|ecosia|baidu|naver)\.' then 'search'
                when fv.ref in ('t.co', 'x.com', 'twitter.com', 'mobile.twitter.com') or fv.ref like 'com.twitter.%' or fv.src in ('x', 'twitter') or fv.app = 'x' then 'x'
                when coalesce(fv.ref, '') in ('', 'direct') then 'direct' else 'other' end as ch
      from nw left join fv on fv.vid = nw.vid
  ),
  fl as (
    select vid,
           bool_or(kind not in ('visit', 'leave', 'impression', 'dwell', 'err', 'auth_back', 'claim_ng', 'watch_close')) as act,
           bool_or(kind in ('terms_agree', 'auth_go') or (kind = 'ov' and meta ->> 'id' in ('join', 'vtAgree'))) as form,
           bool_or(kind in ('terms_agree', 'auth_go')) as goo,
           bool_or(kind in ('login', 'signup', 'vt_reg') or (kind = 'auth_back' and meta ->> 'ok' = '1')) as lg,
           bool_or(kind in ('signup', 'vt_reg')) as reg, bool_or(kind = 'vt_reg') as vt,
           bool_or(kind = 'terms_agree' and meta ->> 'role' = 'vtuber' or kind = 'auth_go' and meta ->> 'r' = 'vtuber') as gv,
           max(case when kind = 'leave' and (meta ->> 'sec') ~ '^[0-9.]{1,8}$' then (meta ->> 'sec')::numeric end) as sec
      from m group by vid
  ),
  st as (
    select w.*, f.sec, f.vt, f.gv, f.reg as s6, (f.lg or f.reg) as s5, (f.goo or f.lg or f.reg) as s4, (f.form or f.goo or f.lg or f.reg) as s3, (f.act or f.form or f.goo or f.lg or f.reg) as s2
      from who w join fl f on f.vid = w.vid
  ),
  agg as (
    select g, k, count(*) n1, count(*) filter (where s2) n2, count(*) filter (where s3) n3, count(*) filter (where s4) n4, count(*) filter (where s5) n5, count(*) filter (where s6) n6
      from (select 'all' g, 'all' k, st.* from st union all select 'pl', pl, st.* from st union all select 'ch', ch, st.* from st) q group by g, k
  ),
  lastlv as (select distinct on (m.vid) m.vid, coalesce(m.meta ->> 'ov', '') as ov, coalesce(m.meta ->> 't', '') as t, case when (m.meta ->> 'w') = '1' then 1 else 0 end as w
               from m join st on st.vid = m.vid and not st.s5 where m.kind = 'leave' order by m.vid, m.at desc),
  fst as (select distinct on (vid) vid, case when kind = 'ov' then 'ov:' || coalesce(meta ->> 'id', '') when kind = 'tab' then 'tab:' || coalesce(meta ->> 't', '') else kind end as k
            from m where kind not in ('visit', 'leave', 'impression', 'dwell', 'err', 'auth_back', 'claim_ng', 'watch_close') order by vid, at)
  select jsonb_build_object(
    'steps', (select jsonb_agg(jsonb_build_object('g', g, 'k', k, 'n', jsonb_build_array(n1, n2, n3, n4, n5, n6)) order by g, n1 desc) from agg),
    'daily', (select jsonb_agg(jsonb_build_object('d', dd.d, 'n1', coalesce(x.a, 0), 'n4', coalesce(x.b, 0), 'n6', coalesce(x.c, 0)) order by dd.d)
                from days dd left join (select d, count(*) a, count(*) filter (where s4) b, count(*) filter (where s6) c from st group by d) x on x.d = dd.d),
    -- 何も押さずに帰った人が、いた時間
    'idle', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by o) from (
               select case when sec is null then '記録なし（すぐ閉じた人が多い）' when sec < 3 then '3秒より短い' when sec < 10 then '3〜10秒' when sec < 30 then '10〜30秒' when sec < 60 then '30〜60秒' else '1分以上' end k,
                      min(coalesce(sec, -1)) o, count(*) n from st where not s2 group by 1) t),
    'first', (select jsonb_agg(jsonb_build_object('k', k, 'n', n, 'reg', r) order by n desc) from (select f.k, count(*) n, count(*) filter (where st.s6) r from fst f join st on st.vid = f.vid group by 1 order by 2 desc limit 12) t),
    'left', (select jsonb_agg(jsonb_build_object('ov', ov, 't', t, 'w', w, 'n', n) order by n desc) from (select ov, t, w, count(*) n from lastlv group by 1, 2, 3 order by 4 desc limit 12) t),
    'role', (select jsonb_build_object('vt', count(*) filter (where gv), 'vt_ok', count(*) filter (where gv and vt), 'li', count(*) filter (where not gv), 'li_ok', count(*) filter (where not gv and s6)) from st where s4),
    'auth', (select jsonb_agg(jsonb_build_object('k', k, 'go', g, 'ok', o, 'ng', x) order by g desc) from (
               select coalesce(meta ->> 'app', 'web') k, count(*) filter (where kind = 'auth_go') g, count(*) filter (where kind = 'auth_back' and meta ->> 'ok' = '1') o, count(*) filter (where kind = 'auth_back' and meta ->> 'ok' = '0') x
                 from ev where kind in ('auth_go', 'auth_back') and at >= ((select d0 from prm)::timestamp at time zone 'Asia/Tokyo') group by 1) t),
    'claim_ng', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'e', '') k, count(distinct vid) n from ev where kind = 'claim_ng' and at >= ((select d0 from prm)::timestamp at time zone 'Asia/Tokyo') group by 1) t)
  ) into res;
  return res;
end $function$;
revoke all on function public.hq_neck(integer, boolean) from public, anon;
grant execute on function public.hq_neck(integer, boolean) to authenticated;

-- 運営レポート：本人登録しているライバーの一覧（2027-01-02 田岸さん）
--   ふわがXで声をかけるとき「登録ずみ」「登録ずみ＋OBS連携ずみ」を見分けるため。読み取りだけ・YouTubeのAPIは使わない。開いたときの最新
--   XのIDは、本人がVぶいに入れたもの（own）→ なければ、チャンネルの説明文・自己紹介に貼ってあるXのリンク（desc）
create or replace function public.hq_regs(p_days int default 30, p_excl_test boolean default true)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare res jsonb;
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then raise exception 'not_admin'; end if;
  select jsonb_build_object('at', now(), 'list', coalesce(jsonb_agg(to_jsonb(t) order by t.reg desc nulls last), '[]'::jsonb)) into res from (
    select c.id, c.title, c.handle, coalesce(nullif(c.x_handle, ''), d.h) as x,
           case when nullif(c.x_handle, '') is not null then 'own' when d.h is not null then 'desc' end as xs,
           c.registered_at as reg, o.first_seen as obs, case when o.first_seen is not null then o.last_seen end as obs_last
      from channels c
      left join overlay_status o on o.channel_id = c.id
      left join lateral (
        select h from (values
          (1, substring(c.custom_bio from '(?i)(?:twitter|[^a-z0-9.-]x|^x)\.com/@?([A-Za-z0-9_]{2,15})(?![A-Za-z0-9_])')),
          (2, substring(c.description from '(?i)(?:twitter|[^a-z0-9.-]x|^x)\.com/@?([A-Za-z0-9_]{2,15})(?![A-Za-z0-9_])'))) v(n, h)
         where h is not null and lower(h) not in ('intent', 'share', 'home', 'search', 'hashtag', 'i') order by n limit 1) d on true
     where c.registered
       and not (p_excl_test and c.owner_user_id in (select id from auth.users where lower(email) in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com', 'haziwoodjapan@gmail.com', 'drivers.collection.jp@gmail.com', 'garana.mame@gmail.com')))
  ) t;
  return res;
end $function$;
revoke all on function public.hq_regs(int, boolean) from public, anon;
grant execute on function public.hq_regs(int, boolean) to authenticated;

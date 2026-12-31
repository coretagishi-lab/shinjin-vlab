-- 運営レポート：「OBSを追加した人」を正しく数える（2026-12-31 田岸さん依頼）
-- これまでは OBS用のURLを作っただけの人も「済」に入っていた。OBSから実際に合図が来た人だけを数える。
-- 1) overlay_status に「初めてつながった時刻」first_seen を足し、最初の合図のときに自動で入れる
-- 2) hq_report を差し替え（20261221j からの変更は OBS の数え方だけ）

alter table public.overlay_status add column if not exists first_seen timestamptz;

create or replace function public.overlay_first_seen() returns trigger language plpgsql set search_path = public as $t$
begin
  if new.first_seen is null then new.first_seen := new.last_seen; end if;
  return new;
end $t$;
create or replace trigger overlay_first_seen before insert or update on public.overlay_status
  for each row execute function public.overlay_first_seen();

-- これまでの分：わかる範囲でいちばん早い時刻（最後の合図・最初のVV配信の早いほう）を入れる
update public.overlay_status o
   set first_seen = least(o.last_seen, (select min(v.first_seen) from public.vv_streams v where v.channel_id = o.channel_id),
         -- 2026-12-31 18:46 の時点で、もうつながっていた4チャンネル（あとで貼っても日付がずれないように）
         case when o.channel_id in ('UC55fW6dkjErrUlJ9TZj44Sg', 'UCACn3AyDIGMuxnQsTtn81ug', 'UCYBtCJR1-ZWcphvbWu_LCyA', 'UC2W0EtMH8tRYZw2DATdcFfg')
              then timestamptz '2026-12-31 18:46:00+09' end)
 where o.last_seen is not null and (o.first_seen is null or o.first_seen >= o.last_seen);

create or replace function public.hq_report(p_days int default 30, p_excl_test boolean default true)
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
declare
  res jsonb;
begin
  if coalesce(auth.jwt() ->> 'email', '') not in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') then
    raise exception 'not_admin';
  end if;
  -- 期間：1＝今日だけ、-1＝昨日だけ（日本時間の0時で切り替え）、7〜365＝今日までの日数（2026-12-26 田岸さん）
  p_days := case when p_days = -1 then -1 else greatest(1, least(coalesce(p_days, 30), 365)) end;

  with
  -- ── 基準 ─────────────────────────────────────────────
  prm as (
    select ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else p_days - 1 end) as d0,
           ((now() at time zone 'Asia/Tokyo')::date - case when p_days = -1 then 1 else 0 end) as d1
  ),
  tu as (   -- テスト用アカウント
    select id from auth.users
     where p_excl_test and lower(email) in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com', 'haziwoodjapan@gmail.com', 'drivers.collection.jp@gmail.com', 'garana.mame@gmail.com')
  ),
  tc as (select id from channels where owner_user_id in (select id from tu)),
  days as (select generate_series((select d0 from prm), (select d1 from prm), interval '1 day')::date as d),

  -- ── アクセス：端末ごとのID＝session_id（ブラウザに保存）、1回の訪問ごとのID＝meta.v（30分はなれたら新しい訪問）
  --    運営・テスト用アカウントでログインしたことのある端末（meta.st=1）は、テストを外すときに外す
  staff as (select distinct session_id from events where p_excl_test and (meta ->> 'st') = '1'),
  ev as (
    select (created_at at time zone 'Asia/Tokyo')::date as d, session_id as vid, coalesce(meta ->> 'v', id::text) as visit, kind, meta, created_at
      from events where session_id is not null and session_id not in (select session_id from staff)
  ),
  vfirst as (select vid, min(d) as fd from ev where vid is not null group by vid),
  a_day as (
    select e.d,
           count(distinct e.vid) as uv,
           count(distinct e.vid) filter (where f.fd = e.d) as new_uv,
           count(distinct e.visit) filter (where e.kind not in ('impression')) as visits,
           count(*) filter (where e.kind in ('tab', 'page_view')) as views,
           count(*) filter (where e.kind = 'watch_open') as watch_open,
           coalesce(sum((e.meta ->> 'sec')::numeric) filter (where e.kind = 'watch_close' and (e.meta ->> 'sec') ~ '^[0-9.]+$'), 0)::bigint as watch_sec,
           count(*) filter (where e.kind = 'click_watch') as click_watch,
           count(*) filter (where e.kind = 'rescue_join') as hero_join,
           count(*) filter (where e.kind = 'login') as logins
      from ev e left join vfirst f on f.vid = e.vid
     group by e.d
  ),

  -- ── 登録 ───────────────────────────────────────────
  lis as (select user_id, created_at, (created_at at time zone 'Asia/Tokyo')::date as d from profiles where user_id not in (select id from tu)),
  liv as (
    select c.id, c.title, coalesce(c.custom_icon_url, c.thumbnail_url) as icon, c.subscriber_count, c.subscriber_hidden, c.owner_user_id,
           c.registered_at, (c.registered_at at time zone 'Asia/Tokyo')::date as d
      from channels c where c.registered and c.id not in (select id from tc)
  ),

  -- ── VV（OBSに演出画面をつないで配信） ─────────────────
  vvs as (
    select v.stream_id, v.channel_id, v.first_seen, (v.first_seen at time zone 'Asia/Tokyo')::date as d,
           s.actual_start_at, s.actual_end_at, s.peak_viewers, s.view_count
      from vv_streams v join streams s on s.id = v.stream_id
     where v.channel_id not in (select id from tc)
  ),
  sv as (select user_id, channel_id, stream_id, at, (at at time zone 'Asia/Tokyo')::date as d from stream_visits where user_id not in (select id from tu)),

  -- ── お金 ───────────────────────────────────────────
  gs as (
    select g.*, (g.created_at at time zone 'Asia/Tokyo')::date as d from gift_sends g
     where g.status <> 'refunded' and g.user_id not in (select id from tu) and g.channel_id not in (select id from tc)
  ),
  buy as (
    select l.*, (l.created_at at time zone 'Asia/Tokyo')::date as d from wallet_lots l
     where l.user_id not in (select id from tu)
  ),
  vbc as (
    select kind, user_id, channel_id, (created_at at time zone 'Asia/Tokyo')::date as d from vbui_comments
     where coalesce(hidden, false) = false and coalesce(user_id, '00000000-0000-0000-0000-000000000000'::uuid) not in (select id from tu)
  ),

  -- ── 毎日の推移 ───────────────────────────────────────
  daily as (
    select jsonb_agg(jsonb_build_object(
      'd', dd.d,
      'uv', coalesce(a.uv, 0), 'new_uv', coalesce(a.new_uv, 0), 'logins', coalesce(a.logins, 0),
      'visits', coalesce(a.visits, 0), 'views', coalesce(a.views, 0),
      'watch_open', coalesce(a.watch_open, 0), 'watch_min', round(coalesce(a.watch_sec, 0) / 60.0), 'click_watch', coalesce(a.click_watch, 0),
      'hero_join', coalesce(a.hero_join, 0),
      'new_lis', (select count(*) from lis where lis.d = dd.d),
      'tot_lis', (select count(*) from lis where lis.d <= dd.d),
      'new_liv', (select count(*) from liv where liv.d = dd.d),
      'tot_liv', (select count(*) from liv where liv.d <= dd.d),
      -- OBSを追加した人＝OBSのVぶい画面から一度でも合図が来た人（URLを作っただけの人は数えない・2026-12-31）
      'new_obs', (select count(*) from liv join overlay_status os on os.channel_id = liv.id where (os.first_seen at time zone 'Asia/Tokyo')::date = dd.d),
      'tot_obs', (select count(*) from liv join overlay_status os on os.channel_id = liv.id where (os.first_seen at time zone 'Asia/Tokyo')::date <= dd.d),
      'tot_acct', (select count(*) from liv join connect_accounts ca on ca.channel_id = liv.id where ca.payouts_enabled and (ca.updated_at at time zone 'Asia/Tokyo')::date <= dd.d),
      'vv_streams', (select count(*) from vvs where vvs.d = dd.d),
      'vv_livers', (select count(distinct channel_id) from vvs where vvs.d = dd.d),
      'vv_viewers', (select count(distinct user_id) from sv where sv.d = dd.d),
      'gifts', (select coalesce(sum(qty), 0) from gs where gs.d = dd.d),
      'gift_coins', (select coalesce(sum(price), 0) from gs where gs.d = dd.d),
      'gift_users', (select count(distinct user_id) from gs where gs.d = dd.d),
      'gift_livers', (select count(distinct channel_id) from gs where gs.d = dd.d),
      'buy_yen', (select coalesce(sum(yen), 0) from buy where buy.d = dd.d and source = 'stripe'),
      'buy_n', (select count(*) from buy where buy.d = dd.d and source = 'stripe'),
      'buyers', (select count(distinct user_id) from buy where buy.d = dd.d and source = 'stripe'),
      'bonus_coins', (select coalesce(sum(amount), 0) from buy where buy.d = dd.d and bonus),
      'comments', (select count(*) from vbc where vbc.d = dd.d and kind = 'comment'),
      'sos', (select count(*) from rescue_calls r where (r.created_at at time zone 'Asia/Tokyo')::date = dd.d and r.channel_id not in (select id from tc)),
      'oshi', (select count(*) from oshi o where (o.since at time zone 'Asia/Tokyo')::date = dd.d and o.user_id not in (select id from tu)),
      'api', (select coalesce(sum(units), 0) from api_usage u where u.day = dd.d)
    ) order by dd.d) as j
    from days dd left join a_day a on a.d = dd.d
  ),

  -- ── ライバーの段階（登録 → OBS連携 → VV配信 → 口座 → ギフト） ──
  liv_x as (
    select liv.*,
           os.last_seen as obs_seen,
           os.first_seen as obs_at,
           k.created_at as obs_key_at,
           (select count(*) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity')) as vv_n,
           (select count(*) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity') and vvs.first_seen > now() - interval '7 days') as vv_7,
           (select count(*) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity') and vvs.first_seen > now() - interval '30 days') as vv_30,
           (select max(first_seen) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity')) as vv_last,
           (select min(first_seen) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity')) as vv_first,
           (select count(distinct date_trunc('week', first_seen at time zone 'Asia/Tokyo')) from vvs where vvs.channel_id = liv.id and vvs.first_seen >= coalesce(liv.registered_at, '-infinity')) as vv_weeks,
           ca.details_submitted as acct_sub, ca.payouts_enabled as acct_ok,
           (select coalesce(sum(qty), 0) from gs where gs.channel_id = liv.id) as gifts_n,
           (select coalesce(sum(price), 0) from gs where gs.channel_id = liv.id) as gift_coins,
           (select count(distinct user_id) from gs where gs.channel_id = liv.id) as gifters,
           (select count(distinct user_id) from sv where sv.channel_id = liv.id) as vv_viewers,
           (select count(*) from oshi o where o.channel_id = liv.id and o.user_id not in (select id from tu)) as oshi_n,
           (select count(*) from rescue_calls r where r.channel_id = liv.id) as sos_n,
           exists (select 1 from referrals rf where rf.referred_channel_id = liv.id) as referred
      from liv
      left join overlay_status os on os.channel_id = liv.id
      left join overlay_keys k on k.channel_id = liv.id
      left join connect_accounts ca on ca.channel_id = liv.id
  ),
  funnel as (
    select jsonb_build_object(
      'reg', count(*),
      'obs_key', count(*) filter (where obs_key_at is not null or obs_seen is not null),
      'obs', count(*) filter (where obs_seen is not null),
      'obs_now', count(*) filter (where obs_seen > now() - interval '2 minutes'),
      'vv1', count(*) filter (where vv_n >= 1),
      'vv3', count(*) filter (where vv_n >= 3),
      'vv7d', count(*) filter (where vv_7 >= 1),
      'vv30d', count(*) filter (where vv_30 >= 1),
      'acct_sub', count(*) filter (where acct_sub),
      'acct_ok', count(*) filter (where acct_ok),
      'gift1', count(*) filter (where gifts_n >= 1),
      'referred', count(*) filter (where referred),
      'days_to_vv', round(avg(extract(epoch from (vv_first - registered_at)) / 86400.0) filter (where vv_first is not null)::numeric, 1)
    ) as j from liv_x
  ),
  livers as (
    select jsonb_agg(jsonb_build_object(
      'id', id, 'title', title, 'icon', icon, 'subs', case when subscriber_hidden then null else subscriber_count end,
      'reg', registered_at, 'obs', obs_seen, 'obs_at', obs_at, 'obs_key', obs_key_at, 'vv_n', vv_n, 'vv_7', vv_7, 'vv_30', vv_30, 'vv_last', vv_last, 'vv_weeks', vv_weeks,
      'acct', case when acct_ok then 'ok' when acct_sub then 'sub' when acct_sub is not null then 'start' else null end,
      'gifts', gifts_n, 'coins', gift_coins, 'gifters', gifters, 'viewers', vv_viewers, 'oshi', oshi_n, 'sos', sos_n, 'referred', referred
    ) order by vv_30 desc, gift_coins desc, registered_at desc) as j from liv_x
  ),
  -- 登録した週ごとに、その後の各週でVV配信した人の割合（定着）
  liv_coh as (
    select date_trunc('week', liv.registered_at at time zone 'Asia/Tokyo')::date as wk, liv.id, liv.registered_at,
           floor(extract(epoch from (now() - liv.registered_at)) / 604800)::int as age_w
      from liv where liv.registered_at is not null
  ),
  liv_act as (
    select distinct c.id, floor(extract(epoch from (v.first_seen - c.registered_at)) / 604800)::int as w
      from liv_coh c join vvs v on v.channel_id = c.id and v.first_seen >= c.registered_at
  ),
  liv_cohort as (
    select jsonb_agg(x order by x ->> 'wk') as j from (
      select jsonb_build_object('wk', c.wk, 'n', count(distinct c.id), 'age', max(c.age_w),
             'act', (select jsonb_agg((select count(distinct a.id) from liv_act a where a.w = w.i and a.id in (select id from liv_coh c2 where c2.wk = c.wk))) from generate_series(0, 11) w(i))) as x
        from liv_coh c group by c.wk
    ) t
  ),

  -- ── リスナーの継続（ログインしている人）：見た（VV経由で配信を開いた）・コメント・ギフトのどれかをした日を「動いた日」 ──
  lact as (
    select user_id, d from sv
    union select user_id, d from vbc where user_id is not null
    union select user_id, d from gs
  ),
  lact2 as (select a.user_id, a.d from lact a join lis on lis.user_id = a.user_id),
  listeners as (
    select jsonb_build_object(
      'total', (select count(*) from lis),
      'act7', (select count(distinct user_id) from lact2 where d > (select d1 from prm) - 7 and d <= (select d1 from prm)),
      'act30', (select count(distinct user_id) from lact2 where d > (select d1 from prm) - 30 and d <= (select d1 from prm)),
      'ever', (select count(distinct user_id) from lact2),
      'days2', (select count(*) from (select user_id from lact2 group by user_id having count(distinct d) >= 2) t),
      'days5', (select count(*) from (select user_id from lact2 group by user_id having count(distinct d) >= 5) t),
      'avg_days', (select round(avg(n), 1) from (select count(distinct d) as n from lact2 group by user_id) t),
      'viewers', (select count(distinct user_id) from sv where user_id in (select user_id from lis)),
      'buyers', (select count(distinct user_id) from buy where source = 'stripe'),
      'gifters', (select count(distinct user_id) from gs),
      'oshi', (select count(distinct user_id) from oshi where user_id in (select user_id from lis)),
      'push', (select count(distinct user_id) from push_subs where user_id in (select user_id from lis)),
      'commenters', (select count(distinct user_id) from vbc where kind = 'comment' and user_id in (select user_id from lis)),
      'buy_yen', (select coalesce(sum(yen), 0) from buy where source = 'stripe'),
      'gift_coins', (select coalesce(sum(price), 0) from gs)
    ) as j
  ),
  lis_coh as (
    select date_trunc('week', created_at at time zone 'Asia/Tokyo')::date as wk, user_id, created_at,
           floor(extract(epoch from (now() - created_at)) / 604800)::int as age_w from lis
  ),
  lis_act as (
    select distinct c.user_id, floor(((a.d - (c.created_at at time zone 'Asia/Tokyo')::date)) / 7.0)::int as w
      from lis_coh c join lact2 a on a.user_id = c.user_id
  ),
  lis_cohort as (
    select jsonb_agg(x order by x ->> 'wk') as j from (
      select jsonb_build_object('wk', c.wk, 'n', count(distinct c.user_id), 'age', max(c.age_w),
             'act', (select jsonb_agg((select count(distinct a.user_id) from lis_act a where a.w = w.i and a.user_id in (select user_id from lis_coh c2 where c2.wk = c.wk))) from generate_series(0, 11) w(i))) as x
        from lis_coh c group by c.wk
    ) t
  ),
  -- ログインしていない人も含めた、端末ごとの「また来た」（初めて来た週ごと）
  v_coh as (select vid, date_trunc('week', fd)::date as wk, fd, ((select d1 from prm) - fd) / 7 as age_w from vfirst),
  v_act as (select distinct e.vid, ((e.d - c.fd) / 7) as w from ev e join v_coh c on c.vid = e.vid),
  v_cohort as (
    select jsonb_agg(x order by x ->> 'wk') as j from (
      select jsonb_build_object('wk', c.wk, 'n', count(*), 'age', max(c.age_w),
             'act', (select jsonb_agg((select count(distinct a.vid) from v_act a join v_coh c2 on c2.vid = a.vid where c2.wk = c.wk and a.w = w.i)) from generate_series(0, 11) w(i))) as x
        from v_coh c where c.wk >= (select d0 from prm) - 84 group by c.wk
    ) t
  ),

  -- ── どこから来たか（期間内の訪問） ──────────────────────
  vis as (select * from ev where kind = 'visit' and d between (select d0 from prm) and (select d1 from prm)),
  acq as (
    select jsonb_build_object(
      'ref', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'ref', '不明') k, count(*) n from vis group by 1) t),
      'src', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'src', '') || coalesce(' / ' || (meta ->> 'med'), '') k, count(*) n from vis where meta ? 'src' group by 1) t),
      'land', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'land', '不明') k, count(*) n from vis group by 1) t),
      'dev', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'dev', '不明') k, count(*) n from vis group by 1) t),
      'pwa', (select count(*) from vis where (meta ->> 'pwa') = 'true'),
      'all', (select count(*) from vis),
      'tabs', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 't', '不明') k, count(*) n from ev where kind = 'tab' and d between (select d0 from prm) and (select d1 from prm) group by 1) t),
      'leave', (select jsonb_agg(jsonb_build_object('k', k, 'n', n, 'sec', s) order by n desc) from (select coalesce(meta ->> 't', '不明') k, count(*) n, round(avg((meta ->> 'sec')::numeric) filter (where (meta ->> 'sec') ~ '^[0-9.]+$')) s from ev where kind = 'leave' and d between (select d0 from prm) and (select d1 from prm) group by 1) t)
    ) as j
  ),

  -- ── ギフトの中身（期間内） ───────────────────────────
  gsp as (select * from gs where d between (select d0 from prm) and (select d1 from prm)),
  gift as (
    select jsonb_build_object(
      'by_gift', (select jsonb_agg(jsonb_build_object('id', t.gift_id, 'name', coalesce(gc.name, t.gift_id), 'icon', gc.icon, 'tier', gc.tier, 'n', t.n, 'coins', t.c) order by t.c desc)
                    from (select gift_id, sum(qty) n, sum(price) c from gsp group by 1) t left join gift_catalog gc on gc.id = t.gift_id),
      'by_liver', (select jsonb_agg(jsonb_build_object('id', t.channel_id, 'title', ch.title, 'n', t.n, 'coins', t.c, 'users', t.u) order by t.c desc)
                    from (select channel_id, sum(qty) n, sum(price) c, count(distinct user_id) u from gsp group by 1) t left join channels ch on ch.id = t.channel_id),
      'by_user', (select jsonb_agg(jsonb_build_object('nick', t.nick, 'n', t.n, 'coins', t.c, 'livers', t.l) order by t.c desc)
                    from (select user_id, max(nickname) nick, sum(qty) n, sum(price) c, count(distinct channel_id) l from gsp group by 1 order by 4 desc limit 30) t),
      'by_hour', (select jsonb_agg(jsonb_build_object('h', h, 'coins', c) order by h) from (select extract(hour from created_at at time zone 'Asia/Tokyo')::int h, sum(price) c from gsp group by 1) t),
      'packs', (select jsonb_agg(jsonb_build_object('yen', yen, 'n', n) order by yen) from (select yen, count(*) n from buy where source = 'stripe' and d between (select d0 from prm) and (select d1 from prm) group by 1) t),
      'repeat_buyers', (select count(*) from (select user_id from buy where source = 'stripe' group by 1 having count(*) >= 2) t),
      'coins_left', (select coalesce(sum(remaining), 0) from buy where expires_at > now()),
      'payouts', (select jsonb_agg(jsonb_build_object('m', period_month, 'n', n, 'gross', g, 'net', nt, 'paid', p) order by period_month)
                    from (select period_month, count(*) n, sum(gross) g, sum(net) nt, count(*) filter (where status = 'paid') p from creator_payouts where channel_id not in (select id from tc) group by 1) t)
    ) as j
  ),

  -- ── VTuber向けLP（/vtuber/・2026-12-22）：来た人 → ボタン → Vぶい本体へ → 規約同意 → 登録 → 本人登録 ──
  lpv as (select distinct vid from ev where kind = 'visit' and meta ->> 'land' = 'lp_vtuber' and d between (select d0 from prm) and (select d1 from prm)),
  lpto as (select distinct vid from ev where kind = 'visit' and meta ->> 'src' = 'lp_vtuber' and d between (select d0 from prm) and (select d1 from prm)),
  lp as (
    select jsonb_build_object(
      'visitors', (select count(*) from lpv),
      'visits', (select count(distinct visit) from ev where kind = 'visit' and meta ->> 'land' = 'lp_vtuber' and d between (select d0 from prm) and (select d1 from prm)),
      'clicked', (select count(distinct vid) from ev where kind = 'lp_click' and d between (select d0 from prm) and (select d1 from prm)),
      'clicks', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select meta ->> 'k' k, count(*) n from ev where kind = 'lp_click' and d between (select d0 from prm) and (select d1 from prm) group by 1) t),
      'to_vv', (select count(*) from lpto),
      'to_vv_by', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'med', '不明') k, count(distinct vid) n from ev where kind = 'visit' and meta ->> 'src' = 'lp_vtuber' and d between (select d0 from prm) and (select d1 from prm) group by 1) t),
      'agree_vt', (select count(distinct e.vid) from ev e where e.vid in (select vid from lpv) and e.kind = 'terms_agree' and e.meta ->> 'role' = 'vtuber'),
      'signup', (select count(distinct e.vid) from ev e where e.vid in (select vid from lpv) and e.kind = 'signup'),
      'vt_reg', (select count(distinct e.vid) from ev e where e.vid in (select vid from lpv) and e.kind = 'vt_reg'),
      'avg_sec', (select round(avg((meta ->> 'sec')::numeric)) from ev where kind = 'leave' and meta ->> 't' = 'lp_vtuber' and (meta ->> 'sec') ~ '^[0-9.]+$' and d between (select d0 from prm) and (select d1 from prm)),
      'avg_scroll', (select round(avg((meta ->> 'scroll')::numeric)) from ev where kind = 'leave' and meta ->> 't' = 'lp_vtuber' and (meta ->> 'scroll') ~ '^[0-9.]+$' and d between (select d0 from prm) and (select d1 from prm)),
      'ref', (select jsonb_agg(jsonb_build_object('k', k, 'n', n) order by n desc) from (select coalesce(meta ->> 'ref', '不明') k, count(*) n from ev where kind = 'visit' and meta ->> 'land' = 'lp_vtuber' and d between (select d0 from prm) and (select d1 from prm) group by 1) t),
      'daily', (select jsonb_agg(jsonb_build_object('d', dd.d,
                  'visitors', (select count(distinct vid) from ev where kind = 'visit' and meta ->> 'land' = 'lp_vtuber' and ev.d = dd.d),
                  'to_vv', (select count(distinct vid) from ev where kind = 'visit' and meta ->> 'src' = 'lp_vtuber' and ev.d = dd.d)) order by dd.d) from days dd)
    ) as j
  )
  select jsonb_build_object(
    'at', now(), 'days', p_days, 'from', (select d0 from prm), 'to', (select d1 from prm), 'excl_test', p_excl_test,
    'daily', (select j from daily),
    'funnel', (select j from funnel),
    'livers', coalesce((select j from livers), '[]'::jsonb),
    'liv_cohort', coalesce((select j from liv_cohort), '[]'::jsonb),
    'listeners', (select j from listeners),
    'lis_cohort', coalesce((select j from lis_cohort), '[]'::jsonb),
    'v_cohort', coalesce((select j from v_cohort), '[]'::jsonb),
    'acq', (select j from acq),
    'gift', (select j from gift),
    'lp', (select j from lp)
  ) into res;
  return res;
end $fn$;

revoke all on function public.hq_report(int, boolean) from public, anon;
grant execute on function public.hq_report(int, boolean) to authenticated;

select 'hq_report ready' as ok;

-- 2026-12-21 バッジの直し（田岸さん指示）
-- ・「通しテスト参加」（test_run1）バッジはなくす：テスト役の4アカウントに配るのをやめ、配った分と名前の前の設定からも外す
-- ・「VVで初配信」などのVV配信バッジは、本人登録したあとにVVをつないで配信し、終わった配信だけで数える
--   （チャンネルの前の持ち主のころの記録で、まだ配信していないのにもらえてしまっていた）
-- 何回流しても同じ結果になる
-- 本人登録したあとに、VVをつないで配信し、その配信が終わったものだけを数える
create or replace function public.vv_count_after_reg(p_user uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select count(*) from vv_streams v
    join channels c on c.id = v.channel_id
    join streams s on s.id = v.stream_id
   where c.owner_user_id = p_user
     and v.first_seen >= coalesce(c.registered_at, '-infinity'::timestamptz)
     and s.actual_end_at is not null
$$;
revoke all on function public.vv_count_after_reg(uuid) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.badges_refresh()
 RETURNS SETOF text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare u uuid := auth.uid(); em text; m jsonb; mine text[];
begin
  if u is null then return; end if;
  perform badge_gift_defs_sync();
  select lower(email) into em from auth.users where id = u;
  select array_agg(id) into mine from channels where owner_user_id = u;
  m := jsonb_build_object(
    'oshi',     (select count(*) from oshi where user_id = u),
    'comments', (select count(*) from vbui_comments where user_id = u and kind = 'comment'),
    'gifts_n',  (select coalesce(sum(qty), 0) from gift_sends where user_id = u and status <> 'refunded'),
    'coins',    (select coalesce(sum(price), 0) from gift_sends where user_id = u and status <> 'refunded'),
    'hero',     (select count(*) from vbui_comments where user_id = u and kind = 'rescue' and rescue_id is not null),
    'streak',   (select coalesce(max(public.user_streak(u, ch)), 0) from (select distinct channel_id as ch from stream_visits where user_id = u) x),
    'kosan',    (select coalesce(max(c), 0) from (select count(*) c from stream_visits where user_id = u group by channel_id) x),
    'top_gifter', (select count(*) from (select user_id, rank() over (partition by channel_id order by sum(price) desc) r
                     from gift_sends where status <> 'refunded' and created_at > now() - interval '30 days' group by channel_id, user_id) t where t.user_id = u and t.r = 1)
  ) || coalesce((select jsonb_object_agg('gift:' || gift_id, s) from (select gift_id, sum(qty) s from gift_sends where user_id = u and status <> 'refunded' group by gift_id) x), '{}'::jsonb);
  if mine is not null then
    m := m || jsonb_build_object(
      'vt_join',   1,
      'vt_obs',    (select count(*) from overlay_status where channel_id = any(mine) and last_seen is not null),
      'vt_vv',     public.vv_count_after_reg(u),   -- 本人登録したあとの、終わった配信だけ
      'vt_sos',    (select count(*) from rescue_calls where channel_id = any(mine)),
      'vt_gift_n', (select count(*) from gift_sends where channel_id = any(mine) and status <> 'refunded'),
      'vt_coins',  (select coalesce(sum(price), 0) from gift_sends where channel_id = any(mine) and status <> 'refunded'),
      'vt_collab', (select count(*) from collab_requests where (from_channel = any(mine) or to_channel = any(mine)) and status = 'accepted'),
      'vt_ref',    (select count(*) from referrals r where r.referrer_channel_id = any(mine)
                      and exists (select 1 from vv_streams v where v.channel_id = r.referred_channel_id and v.first_seen >= r.created_at)));
  end if;
  insert into user_badges (user_id, badge)
    select u, d.id from badge_defs d where d.metric is not null and coalesce((m->>d.metric)::numeric, 0) >= d.threshold
  on conflict do nothing;
  if em = any (array['sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com', 'haziwoodjapan@gmail.com', 'drivers.collection.jp@gmail.com']) then
    insert into user_badges (user_id, badge) values (u, 'founder') on conflict do nothing;
    update profiles set badge_pick = array['founder'] where user_id = u and coalesce(cardinality(badge_pick), 0) = 0;
  end if;
  return query select badge from user_badges where user_id = u order by earned_at;
end $function$;

-- 「通しテスト参加」バッジを外す
update profiles set badge_pick = array_remove(badge_pick, 'test_run1') where 'test_run1' = any (badge_pick);
delete from user_badges where badge = 'test_run1';
delete from badge_defs where id = 'test_run1';

-- 本人登録の前の配信でもらってしまった「VV配信」バッジを外す
with bad as (
  select ub.user_id, ub.badge from user_badges ub join badge_defs d on d.id = ub.badge
   where d.metric = 'vt_vv'
     and public.vv_count_after_reg(ub.user_id) < d.threshold)
, del as (delete from user_badges ub using bad where ub.user_id = bad.user_id and ub.badge = bad.badge returning ub.user_id, ub.badge)
update profiles p set badge_pick = array_remove(p.badge_pick, del.badge) from del where p.user_id = del.user_id;

-- 確認（1行）：両方 0 なら成功
select (select count(*) from user_badges where badge = 'test_run1') as test_run1_left,
  (select count(*) from user_badges ub join badge_defs d on d.id = ub.badge where d.metric = 'vt_vv'
     and public.vv_count_after_reg(ub.user_id) < d.threshold) as vv_wrong_left;

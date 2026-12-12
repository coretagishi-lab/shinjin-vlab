-- バッジを約110種類に増やす（2026-12-12 田岸さん）
--   ・バッジごとに「何を数えるか（metric）」と「何回で もらえるか（threshold）」を持たせ、数え直しは1つの仕組みで行う
--   ・古参：同じ子の配信に通った回数（合計）で 5〜1000回、名前がどんどん格上げ（1000回は「古の古参」）
--   ・ギフト：ギフトごとに贈った個数。安いギフトは100・1000個、高いギフト（tier=large）は1・10・50・100・500・1000個で、豪華なデザイン（grade=lux）
--   ・ギフトの種類が増えたら、バッジも自動で増える
-- 既存のデータは消さない（もらったバッジ・選んだバッジはそのまま。名前の変更は streak_30 のみ）

alter table public.badge_defs add column if not exists metric text;
alter table public.badge_defs add column if not exists threshold numeric;
alter table public.badge_defs add column if not exists grade text not null default 'normal';
alter table public.badge_defs add column if not exists gift_id text;

insert into public.badge_defs (id, name, icon, descr, who, sort, metric, threshold) values
  -- 推し
  ('oshi_1',  'はじめての推し', '💗', '推しリストに1人登録する', 'listener', 100, 'oshi', 1),
  ('oshi_3',  '推しがいっぱい', '💞', '推しリストに3人登録する', 'listener', 101, 'oshi', 3),
  ('oshi_10', '推し箱',         '💝', '推しリストに10人登録する', 'listener', 102, 'oshi', 10),
  -- コメント
  ('comment_1',    'はじめのひとこと', '💬', 'Vぶいからはじめてコメントする', 'listener', 200, 'comments', 1),
  ('comment_10',   'おしゃべり見習い', '🗨️', 'コメントを10回する', 'listener', 201, 'comments', 10),
  ('comment_100',  'おしゃべり名人',   '🗯️', 'コメントを100回する', 'listener', 202, 'comments', 100),
  ('comment_500',  'コメントの鬼',     '📣', 'コメントを500回する', 'listener', 203, 'comments', 500),
  ('comment_1000', 'コメント王',       '👄', 'コメントを1,000回する', 'listener', 204, 'comments', 1000),
  ('comment_5000', 'コメントの神',     '🎙️', 'コメントを5,000回する', 'listener', 205, 'comments', 5000),
  -- ギフト（合計の個数・コイン）
  ('gift_1',    'はじめての贈りもの', '🎁', 'はじめてギフトを贈る', 'listener', 300, 'gifts_n', 1),
  ('gift_10',   '贈りもの上手',       '🎀', 'ギフトを合計10個贈る', 'listener', 301, 'gifts_n', 10),
  ('gift_100',  'サンタさん',         '🎅', 'ギフトを合計100個贈る', 'listener', 302, 'gifts_n', 100),
  ('gift_1000', 'ギフトマスター',     '🏆', 'ギフトを合計1,000個贈る', 'listener', 303, 'gifts_n', 1000),
  ('coins_10000',   '太っ腹',     '💎', 'ギフトで合計10,000コイン贈る', 'listener', 310, 'coins', 10000),
  ('coins_50000',   '大盤振る舞い', '💰', 'ギフトで合計50,000コイン贈る', 'listener', 311, 'coins', 50000),
  ('coins_100000',  'パトロン',   '🏦', 'ギフトで合計10万コイン贈る', 'listener', 312, 'coins', 100000),
  ('coins_500000',  '大パトロン', '👑', 'ギフトで合計50万コイン贈る', 'listener', 313, 'coins', 500000),
  ('coins_1000000', '石油王',     '🛢️', 'ギフトで合計100万コイン贈る', 'listener', 314, 'coins', 1000000),
  ('top_gifter',    'いちばんの応援者', '👑', '推しの30日ギフトランキングで1位になる', 'listener', 320, 'top_gifter', 1),
  -- ヒーロー（SOSに駆けつけた回数）
  ('hero_1',   'ヒーロー',       '🦸', 'SOSに駆けつける', 'listener', 400, 'hero', 1),
  ('hero_5',   '頼れるヒーロー', '🛡️', 'SOSに5回駆けつける', 'listener', 401, 'hero', 5),
  ('hero_10',  '伝説のヒーロー', '🦸‍♂️', 'SOSに10回駆けつける', 'listener', 402, 'hero', 10),
  ('hero_30',  'スーパーヒーロー', '⚡', 'SOSに30回駆けつける', 'listener', 403, 'hero', 30),
  ('hero_100', '守護神',         '🌟', 'SOSに100回駆けつける', 'listener', 404, 'hero', 100),
  -- 連続視聴（同じ子の配信に続けて来た回数）
  ('streak_5',   '皆勤のきざし', '🔥', '同じ子の配信に5回続けて来る', 'listener', 500, 'streak', 5),
  ('streak_10',  '皆勤賞',       '🌟', '同じ子の配信に10回続けて来る', 'listener', 501, 'streak', 10),
  ('streak_30',  '不動の皆勤',   '🏯', '同じ子の配信に30回続けて来る', 'listener', 502, 'streak', 30),
  ('streak_50',  '鉄壁の皆勤',   '🧱', '同じ子の配信に50回続けて来る', 'listener', 503, 'streak', 50),
  ('streak_100', '皆勤の帝王',   '🗿', '同じ子の配信に100回続けて来る', 'listener', 504, 'streak', 100),
  -- 古参（同じ子の配信に通った回数の合計）
  ('kosan_5',    '新米リスナー', '🌱', '同じ子の配信に合計5回通う', 'listener', 600, 'kosan', 5),
  ('kosan_10',   '常連さん',     '☕', '同じ子の配信に合計10回通う', 'listener', 601, 'kosan', 10),
  ('kosan_30',   '古参',         '🎖️', '同じ子の配信に合計30回通う', 'listener', 602, 'kosan', 30),
  ('kosan_50',   '熱血古参',     '🔥', '同じ子の配信に合計50回通う', 'listener', 603, 'kosan', 50),
  ('kosan_100',  'ボンバー古参', '💥', '同じ子の配信に合計100回通う', 'listener', 604, 'kosan', 100),
  ('kosan_150',  '鋼の古参',     '⚙️', '同じ子の配信に合計150回通う', 'listener', 605, 'kosan', 150),
  ('kosan_200',  '銀河古参',     '🌌', '同じ子の配信に合計200回通う', 'listener', 606, 'kosan', 200),
  ('kosan_300',  '伝説の古参',   '🐉', '同じ子の配信に合計300回通う', 'listener', 607, 'kosan', 300),
  ('kosan_500',  '神話の古参',   '⛩️', '同じ子の配信に合計500回通う', 'listener', 608, 'kosan', 500),
  ('kosan_1000', '古の古参',     '📜', '同じ子の配信に合計1,000回通う', 'listener', 609, 'kosan', 1000),
  -- VTuber
  ('vt_join',       'Vぶいデビュー',   '🎙', 'Vtuber登録する', 'vtuber', 100, 'vt_join', 1),
  ('vt_obs',        'OBSつながった',   '📺', 'OBS連携をする', 'vtuber', 110, 'vt_obs', 1),
  ('vt_vv_1',       'VVで初配信',     '📡', 'OBSにVVをつないで配信する', 'vtuber', 120, 'vt_vv', 1),
  ('vt_vv_10',      'VV常連',         '🛰️', 'VVをつないで10回配信する', 'vtuber', 121, 'vt_vv', 10),
  ('vt_vv_50',      'VVの顔',         '🌠', 'VVをつないで50回配信する', 'vtuber', 122, 'vt_vv', 50),
  ('vt_vv_100',     'VVの主',         '🏰', 'VVをつないで100回配信する', 'vtuber', 123, 'vt_vv', 100),
  ('vt_sos',        'はじめてのSOS',   '🆘', 'SOSでファンを呼ぶ', 'vtuber', 130, 'vt_sos', 1),
  ('vt_sos_10',     'SOSの使い手',     '📯', 'SOSを10回使う', 'vtuber', 131, 'vt_sos', 10),
  ('vt_sos_50',     '集合の達人',     '🚩', 'SOSを50回使う', 'vtuber', 132, 'vt_sos', 50),
  ('vt_gift_1',     'はじめてのギフト', '🎁', 'はじめてギフトが届く', 'vtuber', 140, 'vt_gift_n', 1),
  ('vt_coins_10000',  '人気者',       '💎', 'ギフトを合計10,000コイン受け取る', 'vtuber', 141, 'vt_coins', 10000),
  ('vt_coins_100000', '大人気',       '🌈', 'ギフトを合計10万コイン受け取る', 'vtuber', 142, 'vt_coins', 100000),
  ('vt_coins_1000000','スター',       '⭐', 'ギフトを合計100万コイン受け取る', 'vtuber', 143, 'vt_coins', 1000000),
  ('vt_collab',     'コラボ成立',     '🤝', 'コラボ申請がOKになる', 'vtuber', 150, 'vt_collab', 1),
  ('vt_collab_5',   'コラボ名人',     '🫂', 'コラボを5回成立させる', 'vtuber', 151, 'vt_collab', 5),
  ('vt_ref_1',      'はじめての紹介', '📨', '紹介した人がVVで初配信する', 'vtuber', 160, 'vt_ref', 1),
  ('vt_ref_5',      '紹介上手',       '💌', '紹介が5人成立する', 'vtuber', 161, 'vt_ref', 5),
  ('vt_ref_10',     'スカウトマン',   '🕵️', '紹介が10人成立する', 'vtuber', 162, 'vt_ref', 10),
  -- 特別
  ('test_run1', '通しテスト参加',   '🧪', 'Vぶいの通しテストに参加した', 'special', 10, null, null),
  ('founder',   'Vぶい創設メンバー', '🏅', 'Vぶいを一緒に作った4人だけのバッジ', 'special', 20, null, null)
on conflict (id) do update set name = excluded.name, icon = excluded.icon, descr = excluded.descr, who = excluded.who,
  sort = excluded.sort, metric = excluded.metric, threshold = excluded.threshold;

-- ギフトごとのバッジ：ギフト一覧から作る（安いもの：100・1000個／高いもの：1・10・50・100・500・1000個・豪華デザイン）
create or replace function public.badge_gift_defs_sync() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  insert into badge_defs (id, name, icon, descr, who, sort, metric, threshold, grade, gift_id)
  select 'g_' || g.id || '_' || t.n,
         g.name || ' ' || to_char(t.n, 'FM999,999') || '個',
         coalesce(case when g.icon ~ '^https?://' then null else g.icon end, '🎁'),
         g.name || 'を合計' || to_char(t.n, 'FM999,999') || '個贈る',
         'listener', 1000 + g.sort * 10 + t.k, 'gift:' || g.id, t.n,
         case when g.tier = 'large' then 'lux' else 'normal' end, g.id
    from gift_catalog g
    join lateral (select * from unnest(case when g.tier = 'large' then array[1,10,50,100,500,1000] else array[100,1000] end) with ordinality as x(n, k)) t on true
   where g.active
  on conflict (id) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.badge_gift_defs_sync() from public, anon, authenticated;
select public.badge_gift_defs_sync();

-- 数え直し：数えた値（metric）が threshold 以上のバッジを全部付ける
create or replace function public.badges_refresh() returns setof text
language plpgsql security definer set search_path = public, auth as $$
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
      'vt_vv',     (select count(*) from vv_streams where channel_id = any(mine)),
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
    insert into user_badges (user_id, badge) values (u, 'test_run1'), (u, 'founder') on conflict do nothing;
    update profiles set badge_pick = array['founder', 'test_run1'] where user_id = u and coalesce(cardinality(badge_pick), 0) = 0;
  end if;
  return query select badge from user_badges where user_id = u order by earned_at;
end $$;
revoke all on function public.badges_refresh() from public, anon;
grant execute on function public.badges_refresh() to authenticated;

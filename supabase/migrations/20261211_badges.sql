-- バッジ・ミッション・連続視聴（2026-12-11 通しテスト1回目の声）
--   ・小さなミッションを達成するとバッジがもらえる（演出なし。マイページの一覧に静かに増える）
--   ・バッジは3つまで選んで、名前の前に出せる（OBS・わんコメ・視聴画面のコメントに出る）
--   ・その子の配信に何回続けて来ているか（連続視聴）を、名前の前に🔥数字で出す
--   ・通しテストの4アカウントには特別なバッジ（リセットしても、ログインし直せばまた付く）
-- 既存のデータは消さない・書き換えない（新しい表と列を足すだけ）

create table if not exists public.badge_defs (
  id text primary key,
  name text not null,
  icon text not null,
  descr text not null default '',
  who text not null default 'listener' check (who in ('listener', 'vtuber', 'special')),
  sort int not null default 0
);
create table if not exists public.user_badges (
  user_id uuid not null references auth.users(id) on delete cascade,
  badge text not null references public.badge_defs(id),
  earned_at timestamptz not null default now(),
  primary key (user_id, badge)
);
-- 配信に来た記録（ログインして配信を1分見た・コメントした・ギフトを贈った）
create table if not exists public.stream_visits (
  user_id uuid not null references auth.users(id) on delete cascade,
  stream_id text not null,
  channel_id text not null,
  at timestamptz not null default now(),
  primary key (user_id, stream_id)
);
create index if not exists stream_visits_user_ch on public.stream_visits (user_id, channel_id);
alter table public.profiles add column if not exists badge_pick text[] not null default '{}';

alter table public.badge_defs enable row level security;
alter table public.user_badges enable row level security;
alter table public.stream_visits enable row level security;
drop policy if exists "badge_defs read" on public.badge_defs;
create policy "badge_defs read" on public.badge_defs for select using (true);
drop policy if exists "own badges" on public.user_badges;
create policy "own badges" on public.user_badges for select to authenticated using (user_id = auth.uid());
drop policy if exists "own visits read" on public.stream_visits;
create policy "own visits read" on public.stream_visits for select to authenticated using (user_id = auth.uid());
drop policy if exists "own visits add" on public.stream_visits;
create policy "own visits add" on public.stream_visits for insert to authenticated with check (user_id = auth.uid());
grant select on public.badge_defs to anon, authenticated;
grant select on public.user_badges to authenticated;
grant select, insert on public.stream_visits to authenticated;

insert into public.badge_defs (id, name, icon, descr, who, sort) values
  ('oshi_1',      'はじめての推し',     '💗', '推しリストに1人登録する',                 'listener', 10),
  ('comment_1',   'はじめのひとこと',   '💬', 'Vぶいからはじめてコメントする',           'listener', 20),
  ('comment_100', 'おしゃべり名人',     '🗨️', 'Vぶいからコメントを100回する',            'listener', 21),
  ('gift_1',      'はじめての贈りもの', '🎁', 'はじめてギフトを贈る',                    'listener', 30),
  ('coins_10000', '太っ腹',             '💎', 'ギフトで合計10,000コイン贈る',            'listener', 31),
  ('top_gifter',  'いちばんの応援者',   '👑', '推しの30日ギフトランキングで1位になる',   'listener', 32),
  ('hero_1',      'ヒーロー',           '🦸', 'SOSに駆けつける',                         'listener', 40),
  ('hero_10',     '伝説のヒーロー',     '🦸‍♂️', 'SOSに10回駆けつける',                     'listener', 41),
  ('streak_5',    '皆勤のきざし',       '🔥', '同じ子の配信に5回続けて来る',             'listener', 50),
  ('streak_10',   '常連さん',           '🌟', '同じ子の配信に10回続けて来る',            'listener', 51),
  ('streak_30',   '最古参',             '🏯', '同じ子の配信に30回続けて来る',            'listener', 52),
  ('vt_join',     'Vぶいデビュー',       '🎙', 'Vtuber登録する',                          'vtuber',   10),
  ('vt_obs',      'OBSつながった',       '📺', 'OBS連携をする',                           'vtuber',   20),
  ('vt_sos',      'はじめてのSOS',       '🆘', 'SOSでファンを呼ぶ',                       'vtuber',   30),
  ('vt_gift_1',   'はじめてのギフト',   '🎁', 'はじめてギフトが届く',                    'vtuber',   40),
  ('vt_coins_10000', '人気者',          '💎', 'ギフトを合計10,000コイン受け取る',        'vtuber',   41),
  ('vt_collab',   'コラボ成立',         '🤝', 'コラボ申請がOKになる',                    'vtuber',   50),
  ('test_run1',   '通しテスト参加',     '🧪', 'Vぶいの通しテストに参加した',             'special',  10),
  ('founder',     'Vぶい創設メンバー',   '🏅', 'Vぶいを一緒に作った4人だけのバッジ',       'special',  20)
on conflict (id) do update set name = excluded.name, icon = excluded.icon, descr = excluded.descr, who = excluded.who, sort = excluded.sort;

-- 連続視聴：その子の最近の配信を新しい順に見て、続けて来ている回数
create or replace function public.user_streak(p_user uuid, p_channel text) returns int
language sql stable security definer set search_path = public as $$
  with s as (
    select st.id, row_number() over (order by st.actual_start_at desc) as rn,
           exists (select 1 from public.stream_visits v where v.user_id = p_user and v.stream_id = st.id) as seen
      from (select id, actual_start_at from public.streams
             where channel_id = p_channel and status in ('live', 'ended') and actual_start_at is not null
             order by actual_start_at desc limit 200) st
  )
  select coalesce((select min(rn) from s where not seen) - 1, (select count(*) from s))::int;
$$;
revoke all on function public.user_streak(uuid, text) from public, anon, authenticated;

-- バッジを数え直して、もらえる分を付ける（マイページを開いたときに呼ぶ）。自分の分だけ
create or replace function public.badges_refresh() returns setof text
language plpgsql security definer set search_path = public, auth as $$
declare
  u uuid := auth.uid(); em text; n_cm int; n_gift int; coins bigint; n_hero int; n_oshi int; best int; mine text[]; got text[] := '{}';
begin
  if u is null then return; end if;
  select lower(email) into em from auth.users where id = u;
  select count(*) into n_cm from vbui_comments where user_id = u and kind = 'comment';
  select count(*), coalesce(sum(price), 0) into n_gift, coins from gift_sends where user_id = u and status <> 'refunded';
  select count(*) into n_hero from vbui_comments where user_id = u and kind = 'rescue' and rescue_id is not null;
  select count(*) into n_oshi from oshi where user_id = u;
  select coalesce(max(public.user_streak(u, ch)), 0) into best from (select distinct channel_id as ch from stream_visits where user_id = u) x;
  if n_oshi >= 1 then got := array_append(got, 'oshi_1'); end if;
  if n_cm >= 1 then got := array_append(got, 'comment_1'); end if;
  if n_cm >= 100 then got := array_append(got, 'comment_100'); end if;
  if n_gift >= 1 then got := array_append(got, 'gift_1'); end if;
  if coins >= 10000 then got := array_append(got, 'coins_10000'); end if;
  if n_hero >= 1 then got := array_append(got, 'hero_1'); end if;
  if n_hero >= 10 then got := array_append(got, 'hero_10'); end if;
  if best >= 5 then got := array_append(got, 'streak_5'); end if;
  if best >= 10 then got := array_append(got, 'streak_10'); end if;
  if best >= 30 then got := array_append(got, 'streak_30'); end if;
  if exists (select 1 from (select user_id, rank() over (partition by channel_id order by sum(price) desc) r
                              from gift_sends where status <> 'refunded' and created_at > now() - interval '30 days'
                             group by channel_id, user_id) t where t.user_id = u and t.r = 1) then got := array_append(got, 'top_gifter'); end if;
  select array_agg(id) into mine from channels where owner_user_id = u;
  if mine is not null then
    got := array_append(got, 'vt_join');
    if exists (select 1 from overlay_status where channel_id = any(mine) and last_seen is not null) then got := array_append(got, 'vt_obs'); end if;
    if exists (select 1 from rescue_calls where channel_id = any(mine)) then got := array_append(got, 'vt_sos'); end if;
    if exists (select 1 from gift_sends where channel_id = any(mine) and status <> 'refunded') then got := array_append(got, 'vt_gift_1'); end if;
    if (select coalesce(sum(price), 0) from gift_sends where channel_id = any(mine) and status <> 'refunded') >= 10000 then got := array_append(got, 'vt_coins_10000'); end if;
    if exists (select 1 from collab_requests where (from_channel = any(mine) or to_channel = any(mine)) and status = 'accepted') then got := array_append(got, 'vt_collab'); end if;
  end if;
  -- 通しテストの4アカウント：特別なバッジ。選んでいるバッジが無ければ、最初から名前の前に出す
  if em = any (array['sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com', 'haziwoodjapan@gmail.com', 'drivers.collection.jp@gmail.com']) then
    got := got || array['test_run1', 'founder'];
    update profiles set badge_pick = array['founder', 'test_run1'] where user_id = u and coalesce(cardinality(badge_pick), 0) = 0;
  end if;
  insert into user_badges (user_id, badge) select u, b from unnest(got) b on conflict do nothing;
  return query select badge from user_badges where user_id = u order by earned_at;
end $$;
revoke all on function public.badges_refresh() from public, anon;
grant execute on function public.badges_refresh() to authenticated;

-- いまの連続視聴（マイページの推しリストに出す）。自分の分だけ
create or replace function public.my_streaks() returns table (channel_id text, streak int)
language sql stable security definer set search_path = public as $$
  select x.ch, public.user_streak(auth.uid(), x.ch) from (select distinct channel_id as ch from stream_visits where user_id = auth.uid()) x;
$$;
revoke all on function public.my_streaks() from public, anon;
grant execute on function public.my_streaks() to authenticated;

-- コメント・ギフト・救援が入るとき：配信に来た記録を付け、名前の前に「選んだバッジ＋🔥連続視聴」を付ける
create or replace function public.vbui_comment_badges() returns trigger
language plpgsql security definer set search_path = public as $$
declare st int; icons text;
begin
  if new.user_id is null or coalesce(new.kind, 'comment') not in ('comment', 'gift', 'rescue') then return new; end if;
  if new.stream_id is not null then
    insert into stream_visits (user_id, stream_id, channel_id) values (new.user_id, new.stream_id, new.channel_id) on conflict do nothing;
  end if;
  st := public.user_streak(new.user_id, new.channel_id);
  select string_agg(d.icon, '' order by array_position(p.badge_pick, d.id)) into icons
    from profiles p join badge_defs d on d.id = any (p.badge_pick)
    join user_badges ub on ub.user_id = p.user_id and ub.badge = d.id
   where p.user_id = new.user_id;
  new.nickname := left(concat_ws(' ', nullif(coalesce(icons, '') || case when st >= 2 then '🔥' || st else '' end, ''), new.nickname), 40);
  return new;
end $$;
revoke all on function public.vbui_comment_badges() from public, anon, authenticated;
drop trigger if exists vbui_comment_badges on public.vbui_comments;
create trigger vbui_comment_badges before insert on public.vbui_comments
  for each row execute function public.vbui_comment_badges();

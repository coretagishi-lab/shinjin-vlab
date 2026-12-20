-- テスト用データベース（vtuber-lab-test）を本番とそろえる（2026-12-20 Claude 作成・第2版）
-- 本番で 12/10 以降に入れた変更を、入れた順番に1つずつ実行する。1つが失敗しても他は進み、最後に結果の一覧が出る
set check_function_bodies = off;
create table if not exists public._sync_log (n serial, step text, result text, at timestamptz default now());
truncate public._sync_log;

-- ===== 20261210_test_reset_accounts.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 通しテスト用：指定したアカウント（とその人が本人登録したチャンネル）を「まっさら」に戻す（2026-12-10 田岸さん指示）
--   p_dry = true（初期値）のときは数えるだけで何も消さない。運営（サーバー）だけが呼べる
create or replace function public.test_reset_accounts(p_emails text[], p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid[]; c text[]; r jsonb;
begin
  select coalesce(array_agg(id), '{}') into u from auth.users where lower(email) in (select lower(x) from unnest(p_emails) x);
  select coalesce(array_agg(id), '{}') into c from channels where owner_user_id = any(u);
  r := jsonb_build_object(
    'users', (select coalesce(jsonb_agg(email), '[]') from auth.users where id = any(u)),
    'channels', (select coalesce(jsonb_agg(title), '[]') from channels where id = any(c)),
    'gift_sends', (select count(*) from gift_sends where user_id = any(u) or channel_id = any(c)),
    'wallet_lots', (select count(*) from wallet_lots where user_id = any(u)),
    'coins', (select coalesce(sum(remaining), 0) from wallet_lots where user_id = any(u)),
    'comments', (select count(*) from vbui_comments where user_id = any(u) or channel_id = any(c)),
    'rescue_calls', (select count(*) from rescue_calls where channel_id = any(c)),
    'oshi', (select count(*) from oshi where user_id = any(u)));
  if p_dry then return r || '{"dry": true}'; end if;
  delete from gift_ticker where channel_id = any(c);
  delete from gift_sends where user_id = any(u) or channel_id = any(c);
  delete from creator_payouts where channel_id = any(c);
  delete from wallet_debts where user_id = any(u);
  delete from wallet_clawbacks where user_id = any(u);
  delete from wallet_ledger where user_id = any(u);
  delete from wallet_lots where user_id = any(u);
  delete from stripe_customers where user_id = any(u);
  delete from vbui_comments where user_id = any(u) or channel_id = any(c);
  delete from rescue_calls where channel_id = any(c);
  delete from dressup_equip where channel_id = any(c);
  delete from dressup_owned where channel_id = any(c) or from_user = any(u);
  delete from collab_requests where from_channel = any(c) or to_channel = any(c);
  delete from referrals where referred_channel_id = any(c) or referrer_channel_id = any(c);
  delete from referral_codes where channel_id = any(c);
  delete from connect_accounts where channel_id = any(c) or owner_user_id = any(u);
  delete from channel_mod where channel_id = any(c);
  delete from channel_bans where channel_id = any(c) or user_id = any(u);
  delete from overlay_status where channel_id = any(c);
  delete from overlay_keys where channel_id = any(c);
  delete from push_subs where user_id = any(u);
  update channels set owner_user_id = null, registered = false, registered_at = null, collab_open = false, collab_genres = null,
    custom_title = null, custom_bio = null, custom_icon_url = null, banner_url = null where id = any(c);
  delete from auth.users where id = any(u);   -- プロフィール・推しリストも一緒に消える。次にGoogleでログインすると新規登録になる
  return r || '{"done": true}';
end $$;
revoke all on function public.test_reset_accounts(text[], boolean) from public, anon, authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261210_test_reset_accounts.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261210_test_reset_accounts.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261210_channel_stats_cache.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 名鑑（channel_list）の読み込みが重く、混んでいると3秒の制限を超えて失敗していた（2026-12-10 iPadで「配信中0」）
--   原因：開くたびに配信3万件以上を数え直していた（約1.6秒）。配信回数・合計時間・最高視聴者数を表に置いて、5分ごとに数え直す
create table if not exists public.channel_stats_cache (
  channel_id text primary key,
  stream_count bigint not null default 0,
  total_stream_sec bigint not null default 0,
  best_peak_viewers integer,
  updated_at timestamptz not null default now()
);
alter table public.channel_stats_cache enable row level security;
revoke all on public.channel_stats_cache from anon, authenticated;

create or replace function public.refresh_channel_stats_cache() returns void
language sql security definer set search_path = public as $$
  insert into channel_stats_cache (channel_id, stream_count, total_stream_sec, best_peak_viewers, updated_at)
  select channel_id, stream_count, total_stream_sec, best_peak_viewers, now() from channel_stats
  on conflict (channel_id) do update set stream_count = excluded.stream_count, total_stream_sec = excluded.total_stream_sec,
    best_peak_viewers = excluded.best_peak_viewers, updated_at = excluded.updated_at;
$$;
revoke all on function public.refresh_channel_stats_cache() from public, anon, authenticated;
select public.refresh_channel_stats_cache();

create or replace view public.channel_list as
 SELECT c.id,
    COALESCE(NULLIF(c.custom_title, ''::text), c.title) AS title,
    c.handle,
    COALESCE(c.custom_icon_url, c.thumbnail_url) AS thumbnail_url,
    c.subscriber_count,
    c.subscriber_hidden,
    c.channel_created_at,
    c.first_stream_at,
    c.status,
    COALESCE(NULLIF(c.custom_bio, ''::text), c.description) AS description,
    COALESCE(s.stream_count, 0::bigint) AS stream_count,
    COALESCE(s.total_stream_sec, 0::bigint) AS total_stream_sec,
    s.best_peak_viewers,
    COALESCE(v.viewers_month, 0::bigint) AS viewers_month,
    c.created_at AS listed_at,
    c.x_handle,
    c.registered,
    c.collab_open,
    c.collab_genres
   FROM channels c
     LEFT JOIN channel_stats_cache s ON s.channel_id = c.id
     LEFT JOIN channel_month_views v ON v.channel_id = c.id
  WHERE c.status = ANY (ARRAY['active'::text, 'graduated'::text]);

select cron.schedule('vtuber-channel-stats-cache', '*/5 * * * *', 'select public.refresh_channel_stats_cache()');
$vvmig$;
  insert into public._sync_log (step, result) values ('20261210_channel_stats_cache.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261210_channel_stats_cache.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261211_restore_grants_and_avatar.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 1) アカウント移行のときに消えていた「誰でも読める」許可を戻す（2026-12-11 本番に適用済み）
--    これがないと演出画面がギフトの一覧を読めず、全部「🎁ギフト」になり豪華演出も出ない
grant select on public.gift_catalog  to anon, authenticated;
grant select on public.gift_ticker   to anon, authenticated;
grant select on public.dressup_items to anon, authenticated;
grant insert on public.watch_log     to anon, authenticated;

-- 2) コメント・ギフト・救援のアイコンが空なら、Googleのアイコンを入れる
--    （わんコメで全員Vぶいのロゴになっていた件）
create or replace function public.vbui_comment_avatar_fill() returns trigger
language plpgsql security definer set search_path = public, auth as $$
begin
  if new.avatar_url is null and new.user_id is not null and coalesce(new.kind, 'comment') in ('comment', 'gift', 'rescue') then
    select coalesce(nullif(p.avatar_url, ''), u.raw_user_meta_data->>'avatar_url', u.raw_user_meta_data->>'picture')
      into new.avatar_url
      from auth.users u left join public.profiles p on p.user_id = u.id
     where u.id = new.user_id;
  end if;
  return new;
end $$;
revoke all on function public.vbui_comment_avatar_fill() from public, anon, authenticated;
drop trigger if exists vbui_comment_avatar_fill on public.vbui_comments;
create trigger vbui_comment_avatar_fill before insert on public.vbui_comments
  for each row execute function public.vbui_comment_avatar_fill();
$vvmig$;
  insert into public._sync_log (step, result) values ('20261211_restore_grants_and_avatar.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261211_restore_grants_and_avatar.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261211_badges.sql =====
do $vvwrap$ begin
  execute $vvmig$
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
$vvmig$;
  insert into public._sync_log (step, result) values ('20261211_badges.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261211_badges.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261211_referral_v2.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 紹介制度の作り直し（2026-12-11 田岸さんの仕様）
--   ここでの「%」は、獲得コインの額面（1コインの金額）に対して、配信者に届く割合（＝画面に出す報酬の目安）
--   ・ベース：約70%（登録者1,000人超えで約85%）＝今まで通り（内部の還元率 50%／60%）
--   ・紹介コードで登録した人：登録（紹介の記録）から2か月、+5%
--   ・自分が紹介したVTuber 1人につき +1%（その月に紹介した人数・上限 +10%・毎月リセット）
--   ・その月に10人紹介したら さらに +5%（紹介コードの +5% とは重ならない＝どちらか一方）
--   ・ボーナスの合計は +15% まで、報酬の目安は100%まで
--   ・その月の最後に決まった割合を、その月に届いたギフト全部に当てる（月末の締めで計算し直す）。月の途中は暫定
--   ・数えるのは、紹介された人がVtuber登録を終えたとき（referrals に入ったとき）。自分自身・同じ持ち主・同じ受け取り口座は数えない
-- 既存のデータは、この変更を入れた時点では書き換えない（月末の締めのときに、締める月の分だけ計算し直す）

-- 額面1コインあたり、還元率1に対して配信者に届く割合（1コインの金額 ×（1 − 決済手数料率））
create or replace function public.reward_factor() returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1) / coalesce((s->>'yen_den')::numeric, 1) * (1 - coalesce((s->>'card_fee')::numeric, 0.036))
    from (select value::jsonb s from app_config where key = 'gift_settings') x;
$$;

-- その月（日本時間）の紹介ボーナス。p_at を含む月で数える
create or replace function public.referral_bonus(p_channel text, p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ms timestamptz; me timestamptz; inv int; code_until timestamptz; code_on boolean; invite_pts numeric; extra numeric; total numeric; owner uuid; acct text;
begin
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo';
  me := (date_trunc('month', p_at at time zone 'Asia/Tokyo') + interval '1 month') at time zone 'Asia/Tokyo';
  select owner_user_id into owner from channels where id = p_channel;
  select stripe_account_id into acct from connect_accounts where channel_id = p_channel;
  -- その月に紹介した人数（自分の別チャンネル・同じ受け取り口座は数えない）
  select count(*) into inv from referrals r
    join channels c on c.id = r.referred_channel_id
    left join connect_accounts ca on ca.channel_id = r.referred_channel_id
   where r.referrer_channel_id = p_channel and r.created_at >= ms and r.created_at < me
     and c.owner_user_id is distinct from owner and (acct is null or ca.stripe_account_id is distinct from acct);
  -- 紹介コードで登録した人：紹介の記録から2か月。月の途中で終わる月も、その月はまるごと対象
  select r.created_at + interval '2 months' into code_until from referrals r where r.referred_channel_id = p_channel and r.created_at < me;
  code_on := code_until is not null and code_until > ms
    and exists (select 1 from channels where id = p_channel and registered_at >= timestamptz '2026-12-11 00:00+09');   -- それより前に登録していた人は対象外
  invite_pts := least(inv, 10) * 0.01;
  extra := case when code_on or inv >= 10 then 0.05 else 0 end;
  total := least(invite_pts + extra, 0.15);
  return jsonb_build_object('month_start', ms, 'invites', inv, 'invite_pts', invite_pts, 'code_on', code_on, 'code_until', code_until,
    'ten_bonus', inv >= 10, 'extra_pts', extra, 'total_pts', total);
end $$;

-- 還元率（内部の率）：ベース → 報酬の目安にボーナスを足す（100%まで）→ 内部の率に戻す。運営が決めた率があれば高いほう
create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ov numeric; k numeric; pts numeric;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'creator_rate')::numeric, 0.5);
  big := coalesce((s->>'creator_rate_big')::numeric, 0.6);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  select subscriber_count into subs from channels where id = p_channel;
  if subs is not null and subs > th then base := greatest(base, big); end if;
  k := nullif(reward_factor(), 0);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  if k is not null and pts > 0 then base := least(base * k + pts, 1) / k; end if;
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $$;

-- 収益画面に出す紹介の状況
create or replace function public.referral_status(p_channel text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare total int; b jsonb; k numeric; r numeric; base_rate numeric; s jsonb; subs bigint;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  k := coalesce(nullif(reward_factor(), 0), 1);
  r := creator_rate_for(p_channel, now());
  select value::jsonb into s from app_config where key = 'gift_settings';
  select subscriber_count into subs from channels where id = p_channel;
  base_rate := case when subs is not null and subs > coalesce((s->>'creator_big_subs')::int, 1000) then coalesce((s->>'creator_rate_big')::numeric, 0.6) else coalesce((s->>'creator_rate')::numeric, 0.5) end;
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', floor(least(r * k, 1) * 100), 'pct_base', floor(base_rate * k * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $$;

-- 月末の締め：締める月の分は、その月の最後に決まった割合で取り分を計算し直してから、払い出しにまとめる
create or replace function public.payout_close(p_month date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s jsonb; gs jsonb; mn numeric; fee numeric; cfee numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  select value::jsonb into gs from app_config where key = 'gift_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0);
  cfee := coalesce((gs->>'card_fee')::numeric, 0.036);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round(yen * (1 - cfee) * rr, 2), platform_share = yen - round(yen * (1 - cfee) * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select channel_id, sum(creator_share) gross from gift_sends
           where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id loop
    pid := null; g := floor(r.gross);
    if g >= mn then
      insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee, g - fee)
        on conflict (channel_id, period_month) do nothing returning id into pid;
      if pid is not null then
        update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
        made := made + 1;
      end if;
    else carried := carried + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'recalculated', redone);
end $$;

revoke all on function public.reward_factor() from public, anon, authenticated;
revoke all on function public.referral_bonus(text, timestamptz) from public, anon, authenticated;
revoke all on function public.payout_close(date) from public, anon, authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261211_referral_v2.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261211_referral_v2.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261211_badge_images.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- バッジの絵（スタンプ）。ふわさんのデザインが届いたら、ここにURLを入れる（無いあいだは仮のスタンプを出す）
alter table public.badge_defs add column if not exists image_url text;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261211_badge_images.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261211_badge_images.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261211_referral_v3_rules.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 紹介特典の境界条件（2026-12-11 本人決定）
--  決定1：ベースの割合は「前の月の月末時点の登録者数」で、その月まるごと固定する
--         月末で1,000人を超えていれば翌月から60%（表示 約85%）。月の途中で超えても、その月は今まで通り
--         ただし 2026-12-11 時点で既に1,000人を超えていた人は、12月から60%のまま（2026-12-01 決定）
--         紹介ボーナスの「月末に決まった割合をその月のギフト全部に当てる」は紹介ボーナス分だけ
--  決定2：紹介が成立するのは、紹介された人が「OBSにVVをつないだ状態で配信した」とき（登録だけでは数えない）
--         判定：配信中（streams が live）に、そのチャンネルのOBS演出画面がつながっていた（overlay_status の連絡が来た）
--         つなぐ前に配信して、つないだ後に配信していない場合は成立しない（厳しい方）
--         成立した月に1人として数える。紹介コードの+5%（2か月）は今まで通り「紹介コードの記録（登録）から」
-- 既存のデータは消さない・書き換えない

-- 月末時点の登録者数は channel_daily（毎日の記録）から読む。12/11時点で1,000人超えの人の記録
create table if not exists public.base_grandfather (channel_id text primary key, subs int, at timestamptz not null default now());
alter table public.base_grandfather enable row level security;
insert into public.base_grandfather (channel_id, subs)
  select channel_id, subscriber_count from public.channel_daily where day = date '2026-12-11' and subscriber_count > 1000
  on conflict do nothing;

-- VVをつないだ状態での配信の記録（1配信1行）
create table if not exists public.vv_streams (
  stream_id text primary key,
  channel_id text not null,
  first_seen timestamptz not null default now()
);
create index if not exists vv_streams_ch on public.vv_streams (channel_id, first_seen);
alter table public.vv_streams enable row level security;

-- OBS演出画面から連絡が来るたびに：いま配信中なら「VVをつないだ配信」として記録
create or replace function public.vv_stream_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.last_seen is not null and new.last_seen > now() - interval '2 minutes' then
    insert into vv_streams (stream_id, channel_id)
      select s.id, s.channel_id from streams s where s.channel_id = new.channel_id and s.status = 'live'
      on conflict do nothing;
  end if;
  return new;
end $$;
revoke all on function public.vv_stream_mark() from public, anon, authenticated;
drop trigger if exists vv_stream_mark on public.overlay_status;
create trigger vv_stream_mark after insert or update of last_seen on public.overlay_status
  for each row execute function public.vv_stream_mark();
-- いま配信中でつながっている分を、念のため記録しておく
insert into public.vv_streams (stream_id, channel_id)
  select s.id, s.channel_id from public.streams s join public.overlay_status o on o.channel_id = s.channel_id
   where s.status = 'live' and o.last_seen > now() - interval '2 minutes'
  on conflict do nothing;

-- ベースの割合（内部の率）：p_at の月のベース
create or replace function public.base_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ms date; prev_end date;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'creator_rate')::numeric, 0.5);
  big := coalesce((s->>'creator_rate_big')::numeric, 0.6);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo')::date;
  prev_end := ms - 1;
  -- 2026年12月：12/11時点で既に1,000人を超えていた人は60%
  if ms = date '2026-12-01' and exists (select 1 from base_grandfather where channel_id = p_channel) then return greatest(base, big); end if;
  -- 前の月の月末（以前で一番新しい記録）の登録者数
  select subscriber_count into subs from channel_daily where channel_id = p_channel and day <= prev_end order by day desc limit 1;
  if subs is not null and subs > th then return greatest(base, big); end if;
  return base;
end $$;

-- その月の紹介ボーナス（成立月で数える）
create or replace function public.referral_bonus(p_channel text, p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ms timestamptz; me timestamptz; inv int; waiting int; code_until timestamptz; code_on boolean; invite_pts numeric; extra numeric; total numeric; owner uuid; acct text;
begin
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo';
  me := (date_trunc('month', p_at at time zone 'Asia/Tokyo') + interval '1 month') at time zone 'Asia/Tokyo';
  select owner_user_id into owner from channels where id = p_channel;
  select stripe_account_id into acct from connect_accounts where channel_id = p_channel;
  -- 成立した時点＝紹介の記録のあと、VVをつないで初めて配信した時点
  with r as (
    select r.referred_channel_id, (select min(v.first_seen) from vv_streams v where v.channel_id = r.referred_channel_id and v.first_seen >= r.created_at) as done_at
      from referrals r
      join channels c on c.id = r.referred_channel_id
      left join connect_accounts ca on ca.channel_id = r.referred_channel_id
     where r.referrer_channel_id = p_channel
       and c.owner_user_id is distinct from owner and (acct is null or ca.stripe_account_id is distinct from acct)
  )
  select count(*) filter (where done_at >= ms and done_at < me), count(*) filter (where done_at is null) into inv, waiting from r;
  select r.created_at + interval '2 months' into code_until from referrals r where r.referred_channel_id = p_channel and r.created_at < me;
  code_on := code_until is not null and code_until > ms
    and exists (select 1 from channels where id = p_channel and registered_at >= timestamptz '2026-12-11 00:00+09');
  invite_pts := least(inv, 10) * 0.01;
  extra := case when code_on or inv >= 10 then 0.05 else 0 end;
  total := least(invite_pts + extra, 0.15);
  return jsonb_build_object('month_start', ms, 'invites', inv, 'waiting', waiting, 'invite_pts', invite_pts, 'code_on', code_on, 'code_until', code_until,
    'ten_bonus', inv >= 10, 'extra_pts', extra, 'total_pts', total);
end $$;

create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare base numeric; ov numeric; k numeric; pts numeric;
begin
  base := base_rate_for(p_channel, p_at);
  k := nullif(reward_factor(), 0);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  if k is not null and pts > 0 then base := least(base * k + pts, 1) / k; end if;
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $$;

create or replace function public.referral_status(p_channel text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare total int; b jsonb; k numeric; r numeric; br numeric;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  k := coalesce(nullif(reward_factor(), 0), 1);
  r := creator_rate_for(p_channel, now());
  br := base_rate_for(p_channel, now());
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', floor(least(r * k, 1) * 100), 'pct_base', floor(br * k * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $$;

revoke all on function public.base_rate_for(text, timestamptz) from public, anon, authenticated;
revoke all on function public.referral_bonus(text, timestamptz) from public, anon, authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261211_referral_v3_rules.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261211_referral_v3_rules.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261212_badges_100.sql =====
do $vvwrap$ begin
  execute $vvmig$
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
$vvmig$;
  insert into public._sync_log (step, result) values ('20261212_badges_100.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261212_badges_100.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261212_comment_badge_images.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- コメントに「選んだバッジ（ID）」「連続視聴の回数」「飾りなしの名前」を一緒に記録する（2026-12-12）
--   OBSの演出画面・視聴画面では、名前の前のバッジを絵文字ではなくスタンプの絵で出すため
--   わんコメには今まで通り、絵文字つきの名前（nickname）を送る
-- 既存のデータは消さない・書き換えない（列を足すだけ）
alter table public.vbui_comments add column if not exists badges text[];
alter table public.vbui_comments add column if not exists streak int;
alter table public.vbui_comments add column if not exists plain_nick text;

create or replace function public.vbui_comment_badges() returns trigger
language plpgsql security definer set search_path = public as $$
declare st int; icons text; ids text[];
begin
  if new.user_id is null or coalesce(new.kind, 'comment') not in ('comment', 'gift', 'rescue') then return new; end if;
  if new.stream_id is not null then
    insert into stream_visits (user_id, stream_id, channel_id) values (new.user_id, new.stream_id, new.channel_id) on conflict do nothing;
  end if;
  st := public.user_streak(new.user_id, new.channel_id);
  select string_agg(d.icon, '' order by array_position(p.badge_pick, d.id)),
         array_agg(d.id order by array_position(p.badge_pick, d.id))
    into icons, ids
    from profiles p join badge_defs d on d.id = any (p.badge_pick)
    join user_badges ub on ub.user_id = p.user_id and ub.badge = d.id
   where p.user_id = new.user_id;
  new.plain_nick := new.nickname;
  new.badges := ids;
  new.streak := st;
  new.nickname := left(concat_ws(' ', nullif(coalesce(icons, '') || case when st >= 2 then '🔥' || st else '' end, ''), new.nickname), 40);
  return new;
end $$;
revoke all on function public.vbui_comment_badges() from public, anon, authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261212_comment_badge_images.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261212_comment_badge_images.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261214_events_meta.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- サイトへのアクセスとVぶいの中の動きを追えるようにする（2026-12-14 田岸さん「裏でVVの動きやアクセスを追えるように」）
--   events に「おまけの情報（meta）」を足す：どこから来たか（参照元のドメインだけ）・入口・スマホかPCか・初めての端末か など
--   個人を特定する情報（メール・名前・IPアドレス・URLの全文）は入れない
alter table public.events add column if not exists meta jsonb;
alter table public.events drop constraint if exists events_meta_small;
alter table public.events add constraint events_meta_small check (meta is null or pg_column_size(meta) <= 1500);
alter table public.events drop constraint if exists events_kind_short;
alter table public.events add constraint events_kind_short check (char_length(kind) <= 40) not valid;
create index if not exists events_created_idx on public.events (created_at);
-- 誰でも「書き込み」だけはできる（今まで通り）。それ以外の強い権限は外す（データは消さない）
revoke truncate, trigger, references on public.events from anon, authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261214_events_meta.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261214_events_meta.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261214_dm_collab.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- メッセージ（DM）とコラボ募集の強化（2026-12-14 田岸さん・ふわさん案）
--   ・DMは「電気通信事業の届出」が受理されるまで公開しない：app_config の dm_enabled が 'true' になるまでは運営だけが使える
--   ・既読は付けない（自分が読んだ位置は自分だけが見られる dm_reads にだけ持つ。相手には一切返さない）
--   ・ブロックできる。ブロックした相手からは何も届かない（相手には知らせない）
--   ・受け取る相手を選べる：全員から（all）／VTuberからだけ（vtuber）／受け取らない（none）。VTuberが none にするとコラボ相手の一覧にも出ない
--   ・最初の1通が「リクエスト」。相手が返信したらやりとりが始まる（承認ボタンは無い）。返信が来るまでは、送った側はそれ以上送れない（迷惑防止）
--   ・コラボ申請は、定型文の最初の1通として届く（via='collab'）。コラボ申請が成立した場合も自動でフレンドになる
--   ・テーブルは誰からも直接読めない。読み書きはすべて下の関数を通す（本人の分だけ）

-- ---- 設定 ----
alter table public.profiles add column if not exists dm_accept text not null default 'all';
alter table public.profiles drop constraint if exists profiles_dm_accept_chk;
alter table public.profiles add constraint profiles_dm_accept_chk check (dm_accept in ('all', 'vtuber', 'none'));
-- VTuberの受け取り設定とコラボの「期限つき募集」は、一覧に出すためにチャンネル側にも持つ（誰でも読める）
alter table public.channels add column if not exists contact_accept text not null default 'all';
alter table public.channels drop constraint if exists channels_contact_accept_chk;
alter table public.channels add constraint channels_contact_accept_chk check (contact_accept in ('all', 'vtuber', 'none'));
alter table public.channels add column if not exists collab_until timestamptz;   -- 「今夜OK」「今週OK」の期限
alter table public.channels add column if not exists collab_note text;           -- ひとこと（40文字まで）
alter table public.channels drop constraint if exists channels_collab_note_len;
alter table public.channels add constraint channels_collab_note_len check (collab_note is null or char_length(collab_note) <= 40);

-- ---- テーブル ----
create table if not exists public.dm_links (          -- フレンド・リクエスト（a < b の1行で1組）
  a uuid not null references auth.users(id) on delete cascade,
  b uuid not null references auth.users(id) on delete cascade,
  requested_by uuid not null,
  status text not null default 'pending' check (status in ('pending', 'accepted')),
  message text check (message is null or char_length(message) <= 200),
  via text,                                            -- 'collab'（コラボ成立）など、どこからつながったか
  created_at timestamptz not null default now(),
  accepted_at timestamptz,
  primary key (a, b),
  check (a < b)
);
create table if not exists public.dm_messages (
  id bigint generated always as identity primary key,
  a uuid not null, b uuid not null,                    -- 組（a < b）
  sender uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists dm_messages_pair_idx on public.dm_messages (a, b, id);
create index if not exists dm_messages_sender_idx on public.dm_messages (sender, created_at);
create table if not exists public.dm_blocks (
  user_id uuid not null references auth.users(id) on delete cascade,
  blocked uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, blocked)
);
create table if not exists public.dm_reads (            -- 自分がどこまで読んだか（自分だけのもの・相手には返さない）
  user_id uuid not null references auth.users(id) on delete cascade,
  peer uuid not null,
  last_id bigint not null default 0,
  primary key (user_id, peer)
);
create table if not exists public.dm_reports (          -- 通報：通報された1通だけ、運営が見られる
  id bigint generated always as identity primary key,
  reporter uuid not null references auth.users(id) on delete cascade,
  message_id bigint not null,
  reason text check (reason is null or char_length(reason) <= 200),
  body_copy text, sender uuid,
  created_at timestamptz not null default now(),
  unique (reporter, message_id)
);
alter table public.dm_links enable row level security;
alter table public.dm_messages enable row level security;
alter table public.dm_blocks enable row level security;
alter table public.dm_reads enable row level security;
alter table public.dm_reports enable row level security;
revoke all on public.dm_links, public.dm_messages, public.dm_blocks, public.dm_reads, public.dm_reports from anon, authenticated;

-- ---- 共通 ----
create or replace function public.dm_is_admin() returns boolean language sql stable security definer set search_path = public, auth as $$
  select coalesce((select lower(email) in ('sinjin.vtuber.lab@gmail.com', 'core.tagishi@gmail.com') from auth.users where id = auth.uid()), false)
$$;
create or replace function public.dm_enabled() returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select value = 'true' from app_config where key = 'dm_enabled'), false) or public.dm_is_admin()
$$;
create or replace function public.dm_is_vtuber(p uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from channels where owner_user_id = p and registered)
$$;
create or replace function public.dm_blocked(x uuid, y uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from dm_blocks where (user_id = x and blocked = y) or (user_id = y and blocked = x))
$$;
-- 相手の見え方：ニックネーム・アイコン、VTuberならチャンネル名とアイコン
create or replace function public.dm_who(p uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('uid', p, 'nick', coalesce(pr.nickname, 'リスナー'), 'avatar', pr.avatar_url,
    'channel', (select jsonb_build_object('id', c.id, 'title', coalesce(c.custom_title, c.title), 'thumb', coalesce(c.custom_icon_url, c.thumbnail_url)) from channels c where c.owner_user_id = p and c.registered order by c.registered_at limit 1))
  from (select 1) x left join profiles pr on pr.user_id = p
$$;

-- ---- リクエストを送る（相手の受け取り設定・ブロック・1日の上限を確かめる） ----
create or replace function public.dm_request(p_to uuid, p_msg text, p_via text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid; y uuid; l dm_links; acc text; n int; t text := left(btrim(coalesce(p_msg, '')), 1000); r dm_messages;
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  if p_to is null or p_to = me then return jsonb_build_object('error', 'bad_target'); end if;
  if t = '' then return jsonb_build_object('error', 'empty'); end if;
  if not exists (select 1 from profiles where user_id = me) then return jsonb_build_object('error', 'no_profile'); end if;
  if dm_blocked(me, p_to) then return jsonb_build_object('error', 'closed'); end if;   -- ブロックは「受け付けていません」と同じに見せる
  select dm_accept into acc from profiles where user_id = p_to;
  if acc is null then return jsonb_build_object('error', 'bad_target'); end if;
  x := least(me, p_to); y := greatest(me, p_to);
  select * into l from dm_links where a = x and b = y;
  if found then
    if l.status = 'pending' and l.requested_by = me then return jsonb_build_object('ok', true, 'already', 'pending'); end if;
    return dm_send(p_to, t);   -- もうフレンド、または相手から来ていた → ふつうに送る（相手からのリクエストへの返信になる）
  end if;
  if acc = 'none' or (acc = 'vtuber' and not dm_is_vtuber(me)) then return jsonb_build_object('error', 'closed'); end if;
  select count(*) into n from dm_links where requested_by = me and created_at > now() - interval '1 day';
  if n >= 20 then return jsonb_build_object('error', 'too_many'); end if;
  insert into dm_links (a, b, requested_by, message, via) values (x, y, me, left(t, 200), nullif(left(coalesce(p_via, ''), 20), ''));
  insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
  insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
  return jsonb_build_object('ok', true, 'sent', true, 'id', r.id);
end $$;
-- チャンネルあてに送る（カード・コラボから）
create or replace function public.dm_request_channel(p_channel text, p_msg text, p_via text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare o uuid;
begin
  select owner_user_id into o from channels where id = p_channel and registered;
  if o is null then return jsonb_build_object('error', 'not_registered'); end if;
  return dm_request(o, p_msg, p_via);
end $$;

-- ---- リクエストに答える（断っても相手には知らせない） ----
create or replace function public.dm_respond(p_from uuid, p_accept boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid := least(auth.uid(), p_from); y uuid := greatest(auth.uid(), p_from);
begin
  if me is null or not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  if p_accept then
    update dm_links set status = 'accepted', accepted_at = now() where a = x and b = y and status = 'pending' and requested_by = p_from;
  else
    delete from dm_links where a = x and b = y and status = 'pending' and requested_by = p_from;
  end if;
  return jsonb_build_object('ok', found);
end $$;
-- フレンドをやめる・自分が出したリクエストを取り消す
create or replace function public.dm_unlink(p_peer uuid) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  delete from dm_links where a = least(auth.uid(), p_peer) and b = greatest(auth.uid(), p_peer)
    and (status = 'accepted' or requested_by = auth.uid());
  return jsonb_build_object('ok', found);
end $$;

-- ---- 送る（フレンドだけ・1秒に1通・1日500通まで） ----
create or replace function public.dm_send(p_to uuid, p_body text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid := least(auth.uid(), p_to); y uuid := greatest(auth.uid(), p_to); t text := btrim(coalesce(p_body, '')); r dm_messages; l dm_links;
begin
  if me is null or not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  if t = '' then return jsonb_build_object('error', 'empty'); end if;
  if char_length(t) > 1000 then return jsonb_build_object('error', 'too_long'); end if;
  select * into l from dm_links where a = x and b = y;
  if not found or dm_blocked(me, p_to) then return jsonb_build_object('error', 'not_friend'); end if;
  if l.status = 'pending' then
    if l.requested_by = me then return jsonb_build_object('error', 'wait_reply'); end if;   -- 相手の返信を待つ（1通だけ）
    update dm_links set status = 'accepted', accepted_at = now() where a = x and b = y;   -- 返信したら、やりとりが始まる
  end if;
  if exists (select 1 from dm_messages where sender = me and created_at > now() - interval '1 second') then return jsonb_build_object('error', 'too_fast'); end if;
  if (select count(*) from dm_messages where sender = me and created_at > now() - interval '1 day') >= 500 then return jsonb_build_object('error', 'too_many'); end if;
  insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
  insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
  return jsonb_build_object('ok', true, 'id', r.id, 'created_at', r.created_at);
end $$;

-- ---- 一覧（フレンド・届いたリクエスト・出したリクエスト） ----
create or replace function public.dm_list() returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null or not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  return jsonb_build_object('ok', true, 'accept', (select dm_accept from profiles where user_id = me),
    'friends', coalesce((select jsonb_agg(f order by f->>'last_at' desc nulls last) from (
      select dm_who(o) || jsonb_build_object('since', l.accepted_at, 'via', l.via,
        'last_body', (select left(m.body, 60) from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'last_at', (select m.created_at from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'last_mine', (select m.sender = me from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'unread', (select count(*) from dm_messages m where m.a = l.a and m.b = l.b and m.sender <> me and m.id > coalesce((select last_id from dm_reads where user_id = me and peer = o), 0))) f
      from dm_links l, lateral (select case when l.a = me then l.b else l.a end o) z
      where (l.a = me or l.b = me) and l.status = 'accepted' and not dm_blocked(me, o)) q), '[]'::jsonb),
    'incoming', coalesce((select jsonb_agg(dm_who(l.requested_by) || jsonb_build_object('message', l.message, 'at', l.created_at, 'via', l.via,
        'unread', (select count(*) from dm_messages m where m.a = l.a and m.b = l.b and m.sender <> me and m.id > coalesce((select last_id from dm_reads where user_id = me and peer = l.requested_by), 0))) order by l.created_at desc)
      from dm_links l where (l.a = me or l.b = me) and l.status = 'pending' and l.requested_by <> me and not dm_blocked(me, l.requested_by)), '[]'::jsonb),
    'outgoing', coalesce((select jsonb_agg(dm_who(case when l.a = me then l.b else l.a end) || jsonb_build_object('message', l.message, 'at', l.created_at, 'via', l.via,
        'channel_to', (select c.id from channels c where c.owner_user_id = case when l.a = me then l.b else l.a end and c.registered limit 1)) order by l.created_at desc)
      from dm_links l where (l.a = me or l.b = me) and l.status = 'pending' and l.requested_by = me), '[]'::jsonb),
    'blocked', coalesce((select jsonb_agg(dm_who(blocked)) from dm_blocks where user_id = me), '[]'::jsonb));
end $$;

-- ---- やりとりを読む（読んだ位置は自分にだけ記録。相手には返さない） ----
create or replace function public.dm_thread(p_peer uuid, p_after bigint default 0, p_before bigint default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid := least(auth.uid(), p_peer); y uuid := greatest(auth.uid(), p_peer); rows jsonb; mx bigint; l dm_links;
begin
  if me is null or not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  select * into l from dm_links where a = x and b = y;
  if not found or dm_blocked(me, p_peer) then return jsonb_build_object('error', 'not_friend'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'mine', sender = me, 'body', body, 'at', created_at) order by id), '[]'::jsonb), max(id) into rows, mx
    from (select * from dm_messages where a = x and b = y and id > coalesce(p_after, 0) and (p_before is null or id < p_before) order by id desc limit 50) m;
  if mx is not null then
    insert into dm_reads (user_id, peer, last_id) values (me, p_peer, mx) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
  end if;
  return jsonb_build_object('ok', true, 'peer', dm_who(p_peer), 'items', rows, 'via', l.via,
    'state', case when l.status = 'accepted' then 'friend' when l.requested_by = me then 'sent' else 'received' end);
end $$;

-- ---- 下のタブの数字：読んでいないメッセージ＋届いたリクエスト ----
create or replace function public.dm_unread() returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null or not dm_enabled() then return jsonb_build_object('on', false); end if;
  return jsonb_build_object('on', true,
    'messages', (select count(*) from dm_messages m join dm_links l on l.a = m.a and l.b = m.b
      where (m.a = me or m.b = me) and m.sender <> me and not dm_blocked(me, m.sender)
        and m.id > coalesce((select last_id from dm_reads where user_id = me and peer = m.sender), 0)),
    'requests', (select count(*) from dm_links l where (l.a = me or l.b = me) and l.status = 'pending' and l.requested_by <> me and not dm_blocked(me, l.requested_by)));
end $$;

-- ---- ブロック（フレンドとリクエストも外す。相手には知らせない） ----
create or replace function public.dm_block(p_peer uuid, p_on boolean default true) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if p_peer = me then return jsonb_build_object('error', 'bad_target'); end if;
  if p_on then
    insert into dm_blocks (user_id, blocked) values (me, p_peer) on conflict do nothing;
    delete from dm_links where a = least(me, p_peer) and b = greatest(me, p_peer);
  else
    delete from dm_blocks where user_id = me and blocked = p_peer;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---- 通報（自分あてに届いた1通だけ。運営はその1通だけ見られる） ----
create or replace function public.dm_report(p_message bigint, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m dm_messages;
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  select * into m from dm_messages where id = p_message and (a = me or b = me) and sender <> me;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  insert into dm_reports (reporter, message_id, reason, body_copy, sender) values (me, m.id, nullif(left(btrim(coalesce(p_reason, '')), 200), ''), m.body, m.sender)
    on conflict (reporter, message_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;

-- ---- 受け取る相手の設定（VTuberは自分のチャンネルにも同じ設定を写す） ----
create or replace function public.dm_set_accept(p_accept text) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if p_accept not in ('all', 'vtuber', 'none') then return jsonb_build_object('error', 'bad_value'); end if;
  update profiles set dm_accept = p_accept where user_id = auth.uid();
  update channels set contact_accept = p_accept where owner_user_id = auth.uid();
  return jsonb_build_object('ok', true, 'accept', p_accept);
end $$;

-- ---- コラボの「今夜OK」「今週OK」（本人のチャンネルだけ） ----
create or replace function public.collab_flash(p_channel text, p_kind text, p_note text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare until_at timestamptz; jst timestamp := (now() at time zone 'Asia/Tokyo');
begin
  if not exists (select 1 from channels where id = p_channel and owner_user_id = auth.uid() and registered) then return jsonb_build_object('error', 'not_owner'); end if;
  until_at := case p_kind
    when 'tonight' then ((date_trunc('day', jst - interval '5 hours') + interval '29 hours') at time zone 'Asia/Tokyo')        -- その日の朝5時まで
    when 'week' then ((date_trunc('week', jst - interval '5 hours') + interval '7 days 5 hours') at time zone 'Asia/Tokyo')    -- 次の月曜の朝5時まで
    else null end;
  update channels set collab_until = until_at, collab_note = case when until_at is null then null else nullif(left(btrim(coalesce(p_note, '')), 40), '') end,
    collab_open = case when until_at is null then collab_open else true end
    where id = p_channel;
  return jsonb_build_object('ok', true, 'until', until_at);
end $$;

-- ---- コラボ申請が成立したら、2人を自動でフレンドに ----
create or replace function public.collab_to_friend() returns trigger language plpgsql security definer set search_path = public as $$
declare u1 uuid; u2 uuid;
begin
  if new.status = 'accepted' and (old.status is distinct from 'accepted') then
    select owner_user_id into u1 from channels where id = new.from_channel;
    select owner_user_id into u2 from channels where id = new.to_channel;
    if u1 is not null and u2 is not null and u1 <> u2 and not dm_blocked(u1, u2) then
      insert into dm_links (a, b, requested_by, status, accepted_at, via, message) values (least(u1, u2), greatest(u1, u2), u1, 'accepted', now(), 'collab', left(new.message, 200))
        on conflict (a, b) do update set status = 'accepted', accepted_at = coalesce(dm_links.accepted_at, now()), via = coalesce(dm_links.via, 'collab');
    end if;
  end if;
  return new;
end $$;
drop trigger if exists collab_to_friend on public.collab_requests;
create trigger collab_to_friend after update of status on public.collab_requests for each row execute function public.collab_to_friend();

-- 呼べるのはログインした人だけ（中で本人かどうかを確かめる）。dm_enabled は誰でも
revoke all on function public.dm_request(uuid, text, text), public.dm_request_channel(text, text, text), public.dm_respond(uuid, boolean), public.dm_unlink(uuid),
  public.dm_send(uuid, text), public.dm_list(), public.dm_thread(uuid, bigint, bigint), public.dm_unread(), public.dm_block(uuid, boolean),
  public.dm_report(bigint, text), public.dm_set_accept(text), public.collab_flash(text, text, text) from public, anon;
grant execute on function public.dm_request(uuid, text, text), public.dm_request_channel(text, text, text), public.dm_respond(uuid, boolean), public.dm_unlink(uuid),
  public.dm_send(uuid, text), public.dm_list(), public.dm_thread(uuid, bigint, bigint), public.dm_unread(), public.dm_block(uuid, boolean),
  public.dm_report(bigint, text), public.dm_set_accept(text), public.collab_flash(text, text, text) to authenticated;
revoke all on function public.dm_who(uuid), public.dm_blocked(uuid, uuid), public.dm_is_vtuber(uuid), public.dm_is_admin(), public.collab_to_friend() from public, anon, authenticated;
grant execute on function public.dm_enabled() to anon, authenticated;
insert into public.app_config (key, value) values ('dm_enabled', 'false') on conflict (key) do nothing;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261214_dm_collab.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261214_dm_collab.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261214_vv_stats.sql =====
do $vvwrap$ begin
  execute $vvmig$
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
$vvmig$;
  insert into public._sync_log (step, result) values ('20261214_vv_stats.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261214_vv_stats.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261215_perf.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 重くならないための見直し（2026-12-15）
-- 1) 行ごとのアクセス制御で auth.uid() を毎行呼んでいたのを、1回だけ呼ぶ形に（中身の条件は同じ）
alter policy own_oshi on public.oshi using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
alter policy own_profile on public.profiles using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
alter policy "own visits add" on public.stream_visits with check (user_id = (select auth.uid()));
alter policy "own visits read" on public.stream_visits using (user_id = (select auth.uid()));
alter policy "own badges" on public.user_badges using (user_id = (select auth.uid()));
alter policy "anyone can log watch" on public.watch_log with check ((user_id is null) or (user_id = (select auth.uid())));
-- 2) 相手側から引くときに使う列に索引（メッセージ・推し・救援・コラボ申請）
create index if not exists dm_links_b_idx on public.dm_links (b);
create index if not exists dm_blocks_blocked_idx on public.dm_blocks (blocked);
create index if not exists oshi_channel_idx on public.oshi (channel_id);
create index if not exists rescue_calls_channel_idx on public.rescue_calls (channel_id);
create index if not exists collab_requests_to_channel_idx on public.collab_requests (to_channel);
create index if not exists user_badges_badge_idx on public.user_badges (badge);
$vvmig$;
  insert into public._sync_log (step, result) values ('20261215_perf.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261215_perf.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261215_dm_more.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- メッセージを、コラボ申請以外からも送れるように（2026-12-15 田岸さん）
--  ・コメントの名前／ギフトランキングの名前から、リスナーどうしでも送れる
--  ・最初の1通はかならずリクエスト。承認されるまでは1通だけ（これまでどおり）
--  ・例外：自分から1通送って返事待ちのときに「コラボ申請」したら、2通目として届け、相手のリクエスト一覧のいちばん上に出す
--  ・フレンドにコラボ申請しても、定型文のメッセージが届く
--  ・VTuberのマイの「コラボ申請」に、届いた申請（だれから・いつ）を出す
--  ・本人登録したら、コラボ募集はオンから始まる

-- ランキングなどから送るための、公開してよい目印（ユーザーIDそのものは出さない）
alter table public.profiles add column if not exists dm_key text;
update public.profiles set dm_key = substr(md5(random()::text || clock_timestamp()::text || user_id::text), 1, 12) where dm_key is null;
alter table public.profiles alter column dm_key set default substr(md5(random()::text || clock_timestamp()::text), 1, 12);
create unique index if not exists profiles_dm_key on public.profiles (dm_key);

-- コラボ申請の記録（いちばん新しい申請をだれがいつ送ったか）
alter table public.dm_links add column if not exists collab_by uuid;
alter table public.dm_links add column if not exists collab_at timestamptz;
alter table public.dm_links add column if not exists collab_msg text;

create or replace function public.dm_request(p_to uuid, p_msg text, p_via text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid; y uuid; l dm_links; acc text; n int; t text := left(btrim(coalesce(p_msg, '')), 1000); r dm_messages; res jsonb;
  co boolean := coalesce(p_via, '') = 'collab';
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  if p_to is null or p_to = me then return jsonb_build_object('error', 'bad_target'); end if;
  if t = '' then return jsonb_build_object('error', 'empty'); end if;
  if not exists (select 1 from profiles where user_id = me) then return jsonb_build_object('error', 'no_profile'); end if;
  if dm_blocked(me, p_to) then return jsonb_build_object('error', 'closed'); end if;
  select dm_accept into acc from profiles where user_id = p_to;
  if acc is null then return jsonb_build_object('error', 'bad_target'); end if;
  x := least(me, p_to); y := greatest(me, p_to);
  select * into l from dm_links where a = x and b = y;
  if found then
    if l.status = 'pending' and l.requested_by = me then
      if not co then return jsonb_build_object('ok', true, 'already', 'pending'); end if;
      -- 返事待ちのところへコラボ申請：2通目として届け、相手のリクエスト一覧のいちばん上へ
      if l.collab_by = me and l.collab_at > now() - interval '1 day' then return jsonb_build_object('ok', true, 'already', 'collab'); end if;
      insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
      update dm_links set message = left(t, 200), via = 'collab', created_at = now(), collab_by = me, collab_at = now(), collab_msg = left(t, 200) where a = x and b = y;
      insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
      return jsonb_build_object('ok', true, 'sent', true, 'id', r.id);
    end if;
    res := dm_send(p_to, t);   -- もうフレンド、または相手から来ていた → ふつうに送る（相手からのリクエストへの返信になる）
    if co and coalesce((res->>'ok')::boolean, false) then
      update dm_links set collab_by = me, collab_at = now(), collab_msg = left(t, 200) where a = x and b = y;
    end if;
    return res;
  end if;
  if acc = 'none' or (acc = 'vtuber' and not dm_is_vtuber(me)) then return jsonb_build_object('error', 'closed'); end if;
  select count(*) into n from dm_links where requested_by = me and created_at > now() - interval '1 day';
  if n >= 20 then return jsonb_build_object('error', 'too_many'); end if;
  insert into dm_links (a, b, requested_by, message, via, collab_by, collab_at, collab_msg)
    values (x, y, me, left(t, 200), nullif(left(coalesce(p_via, ''), 20), ''), case when co then me end, case when co then now() end, case when co then left(t, 200) end);
  insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
  insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
  return jsonb_build_object('ok', true, 'sent', true, 'id', r.id);
end $$;

-- コメントの名前から送る（コメントのIDで相手を決める。ユーザーIDは画面に出さない）
create or replace function public.dm_request_comment(p_comment bigint, p_msg text) returns jsonb language plpgsql security definer set search_path = public as $$
declare o uuid;
begin
  select user_id into o from vbui_comments where id = p_comment;
  if o is null then return jsonb_build_object('error', 'bad_target'); end if;
  return dm_request(o, p_msg, null);
end $$;
-- ギフトランキングの名前から送る（公開してよい目印 dm_key で相手を決める）
create or replace function public.dm_request_key(p_key text, p_msg text) returns jsonb language plpgsql security definer set search_path = public as $$
declare o uuid;
begin
  select user_id into o from profiles where dm_key = p_key;
  if o is null then return jsonb_build_object('error', 'bad_target'); end if;
  return dm_request(o, p_msg, null);
end $$;
-- 自分のコメント・自分のランキングかどうか（自分には「メッセージを送る」を出さない）
create or replace function public.dm_my_key() returns text language sql stable security definer set search_path = public as $$
  select dm_key from profiles where user_id = auth.uid();
$$;
revoke all on function public.dm_request_comment(bigint, text) from public, anon;
revoke all on function public.dm_request_key(text, text) from public, anon;
revoke all on function public.dm_my_key() from public, anon;
grant execute on function public.dm_request_comment(bigint, text) to authenticated;
grant execute on function public.dm_request_key(text, text) to authenticated;
grant execute on function public.dm_my_key() to authenticated;

-- 届いたコラボ申請の一覧を、メッセージの一覧と一緒に返す
create or replace function public.dm_list() returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null or not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  return jsonb_build_object('ok', true, 'accept', (select dm_accept from profiles where user_id = me),
    'friends', coalesce((select jsonb_agg(f order by f->>'last_at' desc nulls last) from (
      select dm_who(o) || jsonb_build_object('since', l.accepted_at, 'via', l.via,
        'last_body', (select left(m.body, 60) from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'last_at', (select m.created_at from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'last_mine', (select m.sender = me from dm_messages m where m.a = l.a and m.b = l.b order by m.id desc limit 1),
        'unread', (select count(*) from dm_messages m where m.a = l.a and m.b = l.b and m.sender <> me and m.id > coalesce((select last_id from dm_reads where user_id = me and peer = o), 0))) f
      from dm_links l, lateral (select case when l.a = me then l.b else l.a end o) z
      where (l.a = me or l.b = me) and l.status = 'accepted' and not dm_blocked(me, o)) q), '[]'::jsonb),
    'incoming', coalesce((select jsonb_agg(dm_who(l.requested_by) || jsonb_build_object('message', l.message, 'at', l.created_at, 'via', l.via,
        'unread', (select count(*) from dm_messages m where m.a = l.a and m.b = l.b and m.sender <> me and m.id > coalesce((select last_id from dm_reads where user_id = me and peer = l.requested_by), 0))) order by l.created_at desc)
      from dm_links l where (l.a = me or l.b = me) and l.status = 'pending' and l.requested_by <> me and not dm_blocked(me, l.requested_by)), '[]'::jsonb),
    'outgoing', coalesce((select jsonb_agg(dm_who(case when l.a = me then l.b else l.a end) || jsonb_build_object('message', l.message, 'at', l.created_at, 'via', l.via,
        'channel_to', (select c.id from channels c where c.owner_user_id = case when l.a = me then l.b else l.a end and c.registered limit 1)) order by l.created_at desc)
      from dm_links l where (l.a = me or l.b = me) and l.status = 'pending' and l.requested_by = me), '[]'::jsonb),
    'collabs', coalesce((select jsonb_agg(dm_who(l.collab_by) || jsonb_build_object('message', l.collab_msg, 'at', l.collab_at, 'state', l.status) order by l.collab_at desc)
      from dm_links l where (l.a = me or l.b = me) and l.collab_by is not null and l.collab_by <> me and l.collab_at > now() - interval '30 days' and not dm_blocked(me, l.collab_by)), '[]'::jsonb),
    'blocked', coalesce((select jsonb_agg(dm_who(blocked)) from dm_blocks where user_id = me), '[]'::jsonb));
end $$;

-- ギフトランキングに、メッセージを送るための目印（dm_key）を付ける
create or replace function public.gift_ranking(p_channel text, p_stream text, p_days integer default 30) returns jsonb language sql stable security definer set search_path = public as $$
  with b as (select user_id, nickname, price, stream_id, created_at from gift_sends where channel_id = p_channel and status <> 'refunded' and created_at > now() - make_interval(days => p_days)),
  agg as (select b.user_id, (array_agg(nickname order by created_at desc))[1] nick,
            sum(price) filter (where stream_id = p_stream) s, sum(price) t, (select dm_key from profiles p where p.user_id = b.user_id) k from b group by b.user_id)
  select jsonb_build_object(
    'stream', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', s, 'k', k) order by s desc) from (select * from agg where s > 0 order by s desc limit 10) x), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', t, 'k', k) order by t desc) from (select * from agg order by t desc limit 10) y), '[]'::jsonb)) $$;

-- 本人登録したら、コラボ募集はオンから始める（あとで設定からオフにできる）
create or replace function public.collab_on_register() returns trigger language plpgsql as $$
begin
  if new.registered and not coalesce(old.registered, false) then new.collab_open := true; end if;
  return new;
end $$;
drop trigger if exists channels_collab_on_register on public.channels;
create trigger channels_collab_on_register before update of registered on public.channels for each row execute function public.collab_on_register();
$vvmig$;
  insert into public._sync_log (step, result) values ('20261215_dm_more.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261215_dm_more.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261215b_collab_once.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- コラボ申請は相手1人につき1回きりにする（2026-12-15 田岸さん決定。前は1日1回）
alter table public.dm_links add column if not exists collab_from uuid[] not null default '{}';
update public.dm_links set collab_from = array[collab_by] where collab_by is not null and collab_from = '{}';

create or replace function public.dm_request(p_to uuid, p_msg text, p_via text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); x uuid; y uuid; l dm_links; acc text; n int; t text := left(btrim(coalesce(p_msg, '')), 1000); r dm_messages; res jsonb;
  co boolean := coalesce(p_via, '') = 'collab';
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if not dm_enabled() then return jsonb_build_object('error', 'not_open'); end if;
  if p_to is null or p_to = me then return jsonb_build_object('error', 'bad_target'); end if;
  if t = '' then return jsonb_build_object('error', 'empty'); end if;
  if not exists (select 1 from profiles where user_id = me) then return jsonb_build_object('error', 'no_profile'); end if;
  if dm_blocked(me, p_to) then return jsonb_build_object('error', 'closed'); end if;
  select dm_accept into acc from profiles where user_id = p_to;
  if acc is null then return jsonb_build_object('error', 'bad_target'); end if;
  x := least(me, p_to); y := greatest(me, p_to);
  select * into l from dm_links where a = x and b = y;
  if found then
    -- コラボ申請は相手1人につき1回きり（2026-12-15 田岸さん決定）
    if co and me = any(l.collab_from) then return jsonb_build_object('ok', true, 'already', 'collab'); end if;
    if l.status = 'pending' and l.requested_by = me then
      if not co then return jsonb_build_object('ok', true, 'already', 'pending'); end if;
      -- 返事待ちのところへコラボ申請：2通目として届け、相手のリクエスト一覧のいちばん上へ
      insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
      update dm_links set message = left(t, 200), via = 'collab', created_at = now(), collab_by = me, collab_at = now(), collab_msg = left(t, 200), collab_from = array_append(collab_from, me) where a = x and b = y;
      insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
      return jsonb_build_object('ok', true, 'sent', true, 'id', r.id);
    end if;
    res := dm_send(p_to, t);   -- もうフレンド、または相手から来ていた → ふつうに送る（相手からのリクエストへの返信になる）
    if co and coalesce((res->>'ok')::boolean, false) then
      update dm_links set collab_by = me, collab_at = now(), collab_msg = left(t, 200), collab_from = array_append(collab_from, me) where a = x and b = y;
    end if;
    return res;
  end if;
  if acc = 'none' or (acc = 'vtuber' and not dm_is_vtuber(me)) then return jsonb_build_object('error', 'closed'); end if;
  select count(*) into n from dm_links where requested_by = me and created_at > now() - interval '1 day';
  if n >= 20 then return jsonb_build_object('error', 'too_many'); end if;
  insert into dm_links (a, b, requested_by, message, via, collab_by, collab_at, collab_msg, collab_from)
    values (x, y, me, left(t, 200), nullif(left(coalesce(p_via, ''), 20), ''), case when co then me end, case when co then now() end, case when co then left(t, 200) end, case when co then array[me] else '{}'::uuid[] end);
  insert into dm_messages (a, b, sender, body) values (x, y, me, t) returning * into r;
  insert into dm_reads (user_id, peer, last_id) values (me, p_to, r.id) on conflict (user_id, peer) do update set last_id = greatest(dm_reads.last_id, excluded.last_id);
  return jsonb_build_object('ok', true, 'sent', true, 'id', r.id);
end $$;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261215b_collab_once.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261215b_collab_once.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261215c_japanese_only.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 名鑑は日本語で活動するライバーだけにする（2026-12-15 田岸さん「日本語だけでいい」）
-- 判定：ひらがな（「の」を除く）が1文字も無く、かつ「ハングル」「中国語でよく使う字・言い回し」「英字だけ（カナも漢字も無い）」のどれか。
--       説明文と配信タイトルが合わせて10文字未満のときは判定しない（名前だけでは決めない）。本人登録したライバーは対象外。
create or replace function public.vv_non_japanese(p_title text, p_body text, p_latin boolean default true) returns boolean language sql immutable as $$
  select length(regexp_replace(coalesce(p_body, ''), '\s', '', 'g')) >= 10
     and regexp_replace(coalesce(p_title, '') || ' ' || coalesce(p_body, ''), 'の', '', 'g') !~ '[ぁ-ゖ]'
     and (
       (coalesce(p_title, '') || ' ' || coalesce(p_body, '')) ~ '[가-힣]'
       or (coalesce(p_title, '') || ' ' || coalesce(p_body, '')) ~ '(們|们|這|这|嗎|吗|吧|呢|啊|喔|哦|嘅|冇|唔|说|說|沒|没|跟|麼|么|啦|歡|欢|頻道|频道|直播|遊戲|游戏|讓|让|运|我是|你好|台灣|台湾|台v|香港|中文|開台|請|请)'
       or p_latin and regexp_replace(coalesce(p_title, '') || ' ' || coalesce(p_body, ''), '#\S+', '', 'g') !~ '[ァ-ヺ一-龥]'   -- ハッシュタグを除いてカナも漢字も無い（英語など）
     );
$$;

create or replace function public.vv_channel_lang_check(p_channel text) returns boolean language plpgsql security definer set search_path = public as $$
declare c channels; b text;
begin
  select * into c from channels where id = p_channel;
  if not found or c.registered or c.status <> 'active' then return false; end if;
  select coalesce(c.description, '') || ' ' || coalesce(string_agg(s.title, ' '), '') into b
    from (select title from streams where channel_id = p_channel order by actual_start_at desc nulls last limit 10) s;
  if vv_non_japanese(c.title, b) then update channels set status = 'removed', updated_at = now() where id = p_channel; return true; end if;
  return false;
end $$;
revoke all on function public.vv_channel_lang_check(text) from public, anon, authenticated;

-- 新しく見つかった配信・チャンネルにも同じ判定をかける
create or replace function public.vv_lang_from_stream() returns trigger language plpgsql security definer set search_path = public as $$
begin perform vv_channel_lang_check(new.channel_id); return new; end $$;
drop trigger if exists streams_lang_check on public.streams;
create trigger streams_lang_check after insert on public.streams for each row execute function public.vv_lang_from_stream();

create or replace function public.vv_lang_from_channel() returns trigger language plpgsql as $$
begin
  if not coalesce(new.registered, false) and new.status = 'active' and public.vv_non_japanese(new.title, new.description, false) then new.status := 'removed'; end if;   -- 説明文だけのときは英語だけでは外さない（配信タイトルが来てから判定）
  return new;
end $$;
drop trigger if exists channels_lang_check on public.channels;
create trigger channels_lang_check before insert or update of title, description on public.channels for each row execute function public.vv_lang_from_channel();

-- いま載っている分
select count(*) filter (where public.vv_channel_lang_check(id)) from public.channels where status = 'active' and not registered;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261215c_japanese_only.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261215c_japanese_only.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261215d_terms_agree.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 新しく登録するときの「利用規約に同意する」のチェックを記録する（2026-12-15 田岸さん）
-- 利用規約には配信者向け利用条件も含まれる。リスナーもVTuberも同じ同意。
alter table public.profiles add column if not exists terms_agreed_at timestamptz;
create or replace function public.terms_agree() returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  update profiles set terms_agreed_at = coalesce(terms_agreed_at, now()) where user_id = auth.uid();
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'profile', n > 0);
end $$;
revoke all on function public.terms_agree() from public, anon;
grant execute on function public.terms_agree() to authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261215d_terms_agree.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261215d_terms_agree.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261216_utm_detail.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 流入元の細かい集計（utm_source×utm_medium×utm_campaign）を足す（2026-12-16 ふわ案・田岸さんから受け取り）
-- 既存の sources（ref）・utm（src）はそのまま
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
  'utm_detail', (select coalesce(jsonb_agg(x), '[]') from (select meta->>'src' as src, meta->>'med' as med, meta->>'cmp' as cmp, count(*) as n from firstv where meta->>'src' is not null group by 1, 2, 3 order by 4 desc limit 20) x),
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
$vvmig$;
  insert into public._sync_log (step, result) values ('20261216_utm_detail.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261216_utm_detail.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261216_reward_by_coins.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 配信者の取り分を「獲得Vコイン数 × 70%（1,000人超えは85%）＋招待ボーナス」の円にする（2026-12-16 田岸さん決定）
--   これまで：獲得コイン ×（1コインの金額 約1.515円）×（1 − 決済手数料3.6%）× 還元率50% → 計算すると約73%
--   これから：獲得コイン × 70%（1コイン＝1円として計算）。案内している「約70%」とぴったり同じにする
--   creator_rate（gift_sends に記録する割合）は「獲得コイン数に対する割合」になる（0.70 など）
--   この時点で、未払いのギフトと払い出しの記録は0件・配信者ごとの特別な割合も0件（確認済み）

update app_config set value = (value::jsonb || '{"reward_rate": 0.70, "reward_rate_big": 0.85}'::jsonb)::text where key = 'gift_settings';

-- ベースの割合（獲得コイン数に対して）：70%、前の月の月末に登録者1,000人超えなら85%
create or replace function public.base_rate_for(p_channel text, p_at timestamptz default now())
returns numeric language plpgsql stable security definer set search_path to 'public' as $function$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ms date; prev_end date;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'reward_rate')::numeric, 0.70);
  big := coalesce((s->>'reward_rate_big')::numeric, 0.85);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo')::date;
  prev_end := ms - 1;
  -- 2026年12月：12/11時点で既に1,000人を超えていた人は85%
  if ms = date '2026-12-01' and exists (select 1 from base_grandfather where channel_id = p_channel) then return greatest(base, big); end if;
  -- 前の月の月末（以前で一番新しい記録）の登録者数
  select subscriber_count into subs from channel_daily where channel_id = p_channel and day <= prev_end order by day desc limit 1;
  if subs is not null and subs > th then return greatest(base, big); end if;
  return base;
end $function$;

-- その時点の割合：ベース＋招待ボーナス（最大100%）。運営が配信者ごとに決めた割合があれば高いほう
create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now())
returns numeric language plpgsql stable security definer set search_path to 'public' as $function$
declare base numeric; ov numeric; pts numeric;
begin
  base := base_rate_for(p_channel, p_at);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  base := least(base + pts, 1);
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $function$;

create or replace function public.referral_status(p_channel text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare total int; b jsonb; r numeric; br numeric;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  r := creator_rate_for(p_channel, now());
  br := base_rate_for(p_channel, now());
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', round(least(r, 1) * 100), 'pct_base', round(br * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $function$;

create or replace function public.gift_spend(p_user uuid, p_channel text, p_stream text, p_gift text, p_nick text, p_qty integer default 1)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare g gift_catalog; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; need integer; l record; take integer; sid bigint; last gift_sends; cmb integer; tot integer; yen numeric; share numeric;
begin
  select * into g from gift_catalog where id = p_gift and active; if not found then return jsonb_build_object('error','no_gift'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));          -- 同じ人の同時送信を一列に（残高の取り合いを防ぐ）
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / g.price);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',g.price); end if;
  tot := g.price * n;
  -- 取り分 ＝ 獲得コイン数 × 割合（円）。yen はコインの売上の目安（運営の記録用）
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = g.id and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo)
    values (p_user, p_channel, p_stream, g.id, n, g.price, tot, yen, share, yen - share, rate, p_nick, cmb)
    returning id into sid;
  need := tot;
  for l in select id, remaining from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, g.name || ' ×' || n);
    need := need - take;
  end loop;
  return jsonb_build_object('ok', true, 'send_id', sid, 'qty', n, 'combo', cmb, 'balance', bal - tot, 'gift', to_jsonb(g));
end $function$;

create or replace function public.dress_spend(p_user uuid, p_channel text, p_stream text, p_slug text, p_nick text, p_qty integer default 1)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare it dressup_items; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; tot integer; need integer; l record; take integer; sid bigint;
  last gift_sends; cmb integer; before integer; gold_at integer; yen numeric; share numeric;
begin
  select * into it from dressup_items where slug = p_slug and enabled; if not found then return jsonb_build_object('error','not_ready'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));
  perform pg_advisory_xact_lock(hashtext(p_channel || ':' || p_slug));
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce((value::jsonb->>'gold_at')::int, 100) into gold_at from app_config where key = 'dress_settings'; gold_at := coalesce(gold_at, 100);
  select coalesce(sum(qty),0) into before from dressup_owned where channel_id = p_channel and slug = it.slug;
  if before >= gold_at then return jsonb_build_object('error','complete','total',before); end if;
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / it.price, gold_at - before);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',it.price); end if;
  tot := it.price * n;
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = 'dress:' || it.slug and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo, status, shown_at)
    values (p_user, p_channel, p_stream, 'dress:' || it.slug, n, it.price, tot, yen, share, yen - share, rate, p_nick, cmb, 'shown', now())
    returning id into sid;
  need := tot;
  for l in select id, remaining from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, '着せ替え：' || it.name || ' ×' || n);
    need := need - take;
  end loop;
  insert into dressup_owned(channel_id, slug, from_user, from_nick, gift_send_id, qty) values (p_channel, it.slug, p_user, p_nick, sid, n);
  return jsonb_build_object('ok', true, 'balance', bal - tot, 'qty', n, 'combo', cmb, 'total', before + n, 'gold', before + n >= gold_at, 'send_id', sid,
    'item', jsonb_build_object('slug', it.slug, 'name', it.name, 'thumb_url', it.thumb_url, 'gold_thumb_url', it.gold_thumb_url));
end $function$;

create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す（取り分 ＝ 獲得コイン数 × 割合）
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round(price * rr, 2), platform_share = yen - round(price * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select channel_id, sum(creator_share) gross from gift_sends
           where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id loop
    pid := null; g := floor(r.gross);
    if g >= mn then
      insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee, g - fee)
        on conflict (channel_id, period_month) do nothing returning id into pid;
      if pid is not null then
        update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
        made := made + 1;
      end if;
    else carried := carried + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'recalculated', redone);
end $function$;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261216_reward_by_coins.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261216_reward_by_coins.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261216b_payout_fee.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 振込手数料は配信者の負担（2026-12-16 田岸さん決定）：1回の振込につき 250円＋振込額の0.25%（決済代行Stripeの入金手数料と同じ）を還元金から差し引く
update app_config set value = (value::jsonb || '{"fee_yen": 250, "fee_pct": 0.0025}'::jsonb)::text where key = 'payout_settings';

create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す（取り分 ＝ 獲得コイン数 × 割合）
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round(price * rr, 2), platform_share = yen - round(price * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select channel_id, sum(creator_share) gross from gift_sends
           where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id loop
    pid := null; g := floor(r.gross);
    if g >= mn then
      insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee + ceil(g * fpct), g - fee - ceil(g * fpct))
        on conflict (channel_id, period_month) do nothing returning id into pid;
      if pid is not null then
        update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
        made := made + 1;
      end if;
    else carried := carried + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'recalculated', redone);
end $function$;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261216b_payout_fee.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261216b_payout_fee.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261216c_speedup_streams.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-16 17:15 ごろ、配信開始と定期処理が重なって読み込みが時間切れ（statement timeout）になった件の対策（適用済み）
create index if not exists streams_updated_idx on public.streams (updated_at);
create index if not exists streams_channel_start_idx on public.streams (channel_id, actual_start_at);
create or replace function public.refresh_first_streams()
returns void language plpgsql security definer set search_path to 'public' as $function$
declare ids text[];
begin
  select array_agg(distinct channel_id) into ids from public.streams where updated_at > now() - interval '2 hours' and actual_start_at is not null;
  if ids is null then return; end if;
  update public.channels c set first_stream_at = f.first_at
    from (select channel_id, min(actual_start_at) as first_at from public.streams where channel_id = any(ids) and actual_start_at is not null group by channel_id) f
   where f.channel_id = c.id and c.first_stream_at is distinct from f.first_at;
  update public.streams s set is_first_stream = (s.actual_start_at = c.first_stream_at)
    from public.channels c where c.id = s.channel_id and s.channel_id = any(ids) and s.actual_start_at is not null
     and s.is_first_stream is distinct from (s.actual_start_at = c.first_stream_at);
end $function$;
select cron.alter_job((select jobid from cron.job where jobname = 'vtuber-channel-stats-cache'), schedule := '2-59/5 * * * *');
$vvmig$;
  insert into public._sync_log (step, result) values ('20261216c_speedup_streams.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261216c_speedup_streams.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261216d_rank_hide_official.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-16 田岸さん指示：名鑑の「今月のギフト」ランキングに、運営のVぶい【公式】チャンネルを出さない（テストで受けたギフトがあるため）
CREATE OR REPLACE FUNCTION public.gift_month_rank()
 RETURNS TABLE(channel_id text, coins bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select g.channel_id, sum(g.price)::bigint
  from gift_sends g
  where g.status <> 'refunded'
    and g.channel_id <> 'UCb1mQUGY3CHz_fGHYwBpXsQ'
    and g.created_at >= (date_trunc('month', now() at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo')
  group by g.channel_id
  having sum(g.price) > 0
$function$;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261216d_rank_hide_official.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261216d_rank_hide_official.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261220a_gift_prices_sizes.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-18 14:50 本人決定：ギフト全47件の価格並び替え／14:53 小・中・大・特大の棲み分け
-- size＝運営側の分類（小<380・中380〜900・大900超〜9,998・特大9,999以上）。tier（演出の出し方）はこれまで通り使う
alter table gift_catalog add column if not exists size text;
update gift_catalog g set price = v.p, sort = v.s, updated_at = now() from (values
  ('clap',10,10),('heart',10,20),
  ('black-feather',50,30),('heart-balloon',50,40),('lame-ribbon',50,50),
  ('cupcake',100,60),('star-wand',100,70),('teacup',100,80),('blue-flame',100,90),
  ('bubbles',200,120),('flower-crown',200,130),('heart-shower',200,140),('sakura',200,150),('star-fall',200,160),
  ('ribbon',270,170),('bouquet',270,180),
  ('macaron-tower',380,190),('moon-mobile',380,200),('rainbow-bridge',380,210),('thunder-spark',380,220),
  ('star',600,230),
  ('blue-butterfly',680,240),('ferris-wheel',680,250),
  ('goldfish',730,260),('nap-cat',730,270),('penguin',730,280),('teapot',730,290),
  ('aurora',860,300),('merry-go-round',860,310),
  ('moon-swing',900,320),('rose-bouquet',900,330),
  ('catfamily',1230,400),('cake',2100,500),('meteor',9999,600),('unicorn',21000,800),('galaxy',38000,900),('castle',54000,950)
) as v(id,p,s) where g.id = v.id;
update gift_catalog set size = case when price < 380 then 'small' when price <= 900 then 'mid' when price < 9999 then 'large' else 'xl' end;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261220a_gift_prices_sizes.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261220a_gift_prices_sizes.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261220b_rank_month.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-16 田岸さん：配信画面のギフトランキング「30日間」→「月間」。毎月1日（日本時間）でリセット
CREATE OR REPLACE FUNCTION public.gift_ranking(p_channel text, p_stream text, p_days integer DEFAULT 30)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  with b as (select user_id, nickname, price, stream_id, created_at from gift_sends where channel_id = p_channel and status <> 'refunded'
               and created_at >= (date_trunc('month', now() at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo')),
  agg as (select b.user_id, (array_agg(nickname order by created_at desc))[1] nick,
            sum(price) filter (where stream_id = p_stream) s, sum(price) t, (select dm_key from profiles p where p.user_id = b.user_id) k from b group by b.user_id)
  select jsonb_build_object(
    'stream', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', s, 'k', k) order by s desc) from (select * from agg where s > 0 order by s desc limit 10) x), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', t, 'k', k) order by t desc) from (select * from agg order by t desc limit 10) y), '[]'::jsonb)) $function$;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261220b_rank_month.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261220b_rank_month.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261220c_new_gifts_mid_videos.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-18〜20 本人決定：新ギフト10件の登録（最終価格）と、中ギフト15件の動画を4分の1用（5秒）に切り替え
-- 先に 20261220a_gift_prices_sizes.sql（size列）を適用してから実行する
insert into gift_catalog (id, name, price, tier, size, effect, icon, sort, active, video_url, updated_at) values
  ('rainbow',        'レインボー',           999,   'large', 'large', 'video', '🌈', 340, true, 'https://vvbuibui.com/fx/gifts/rainbow.stack.mp4?v=1', now()),
  ('chess',          'チェス',               999,   'large', 'large', 'video', '♟️', 350, true, 'https://vvbuibui.com/fx/gifts/chess.stack.mp4?v=1', now()),
  ('buki-collection','武器コレクション',     999,   'large', 'large', 'video', '🔫', 360, true, 'https://vvbuibui.com/fx/gifts/buki-collection.stack.mp4?v=1', now()),
  ('sniper',         'スナイパー',           999,   'large', 'large', 'video', '🎯', 370, true, 'https://vvbuibui.com/fx/gifts/sniper.stack.mp4?v=1', now()),
  ('sushi',          '寿司',                 999,   'large', 'large', 'video', '🍣', 380, true, 'https://vvbuibui.com/fx/gifts/sushi.stack.mp4?v=1', now()),
  ('winner',         'winner',               1500,  'large', 'large', 'video', '🏆', 410, true, 'https://vvbuibui.com/fx/gifts/winner.stack.mp4?v=1', now()),
  ('ninki-haishin',  '人気配信',             1500,  'large', 'large', 'video', '📈', 420, true, 'https://vvbuibui.com/fx/gifts/ninki-haishin.stack.mp4?v=1', now()),
  ('wine-kanpai',    'ワインで乾杯',         1500,  'large', 'large', 'video', '🍷', 430, true, 'https://vvbuibui.com/fx/gifts/wine-kanpai.stack.mp4?v=1', now()),
  ('galaxy-rocket',  'ギャラクシーロケット', 8500,  'large', 'large', 'video', '🚀', 550, true, 'https://vvbuibui.com/fx/gifts/galaxy-rocket.stack.mp4?v=1', now()),
  ('special-cake',   'スペシャルケーキ',     12000, 'large', 'xl',    'video', '🍰', 700, true, 'https://vvbuibui.com/fx/gifts/special-cake.stack.mp4?v=1', now())
on conflict (id) do update set name=excluded.name, price=excluded.price, tier=excluded.tier, size=excluded.size, effect=excluded.effect, icon=excluded.icon, sort=excluded.sort, active=excluded.active, video_url=excluded.video_url, updated_at=now();
update gift_catalog set video_url = 'https://vvbuibui.com/fx/gifts/' || id || '.q.stack.mp4?v=1', effect = 'video', updated_at = now()
  where id in ('macaron-tower','moon-mobile','rainbow-bridge','thunder-spark','star','blue-butterfly','ferris-wheel','goldfish','nap-cat','penguin','teapot','aurora','merry-go-round','moon-swing','rose-bouquet');
$vvmig$;
  insert into public._sync_log (step, result) values ('20261220c_new_gifts_mid_videos.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261220c_new_gifts_mid_videos.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== 20261220d_dm_target.sql =====
do $vvwrap$ begin
  execute $vvmig$
-- 2026-12-16 田岸さん：メッセージボタンの動きを全体でそろえる
--   まだやりとりなし → 最初の1通を書く／承認待ち（自分が送った）→「承認されてから2通目が送れます」／フレンド・相手から届いている → その人とのメッセージ画面へ
create or replace function public.dm_target(p_comment bigint default null, p_key text default null, p_channel text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); o uuid; l dm_links;
begin
  if me is null then return jsonb_build_object('error', 'not_logged_in'); end if;
  if p_comment is not null then select user_id into o from vbui_comments where id = p_comment;
  elsif p_key is not null then select user_id into o from profiles where dm_key = p_key;
  elsif p_channel is not null then select owner_user_id into o from channels where id = p_channel; end if;
  if o is null then return jsonb_build_object('error', 'bad_target'); end if;
  if o = me then return jsonb_build_object('ok', true, 'state', 'self'); end if;
  select * into l from dm_links where a = least(me, o) and b = greatest(me, o);
  return jsonb_build_object('ok', true, 'uid', o, 'state',
    case when not found then 'none' when l.status = 'accepted' then 'friend' when l.requested_by = me then 'sent' else 'received' end);
end $$;
revoke all on function public.dm_target(bigint, text, text) from public, anon;
grant execute on function public.dm_target(bigint, text, text) to authenticated;
$vvmig$;
  insert into public._sync_log (step, result) values ('20261220d_dm_target.sql', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('20261220d_dm_target.sql', 'エラー：' || sqlerrm);
end $vvwrap$;

-- ===== ふわのギフト一覧シートの取り込み =====
do $vvwrap$ begin
  execute $vvmig$
-- ===== テストサイト用：ふわが編集するギフト一覧（Googleスプレッドシート）を1分ごとに取り込む =====
-- シート：https://docs.google.com/spreadsheets/d/1vGlxqXWnDd1ciJpmdf4BYTo-kO2Aslr9y4Zjyv6j31M/edit （「リンクを知っている全員が閲覧可」にしておく）
-- 列：id, 名前, 価格, 分類, 演出の出し方, 演出の種類, アイコン, 並び順, 公開/非公開, 動画URL（1行目は見出し。カンマ「,」は使わない）
create table if not exists public.gift_sheet_sync (id int primary key default 1, url text, req bigint, last_ok timestamptz, last_msg text);
insert into public.gift_sheet_sync (id, url) values (1, 'https://docs.google.com/spreadsheets/d/1vGlxqXWnDd1ciJpmdf4BYTo-kO2Aslr9y4Zjyv6j31M/export?format=csv') on conflict (id) do nothing;
alter table public.gift_sheet_sync enable row level security;
create or replace function public.gift_sheet_pull() returns void language plpgsql security definer set search_path = public, net as $gsp$
declare st public.gift_sheet_sync; r record; line text; f text[]; n int := 0; i int; nxt text;
begin
  select * into st from public.gift_sheet_sync where id = 1;
  nxt := 'https://docs.google.com/spreadsheets/d/1vGlxqXWnDd1ciJpmdf4BYTo-kO2Aslr9y4Zjyv6j31M/export?format=csv';
  if st.req is not null then
    select status_code, content, headers into r from net._http_response where id = st.req;
    if found and r.status_code in (301, 302, 303, 307, 308) then
      nxt := coalesce(r.headers->>'Location', r.headers->>'location', nxt);   -- Googleは別のURLに案内することがある（次の回にそちらを読む）
    elsif found and r.status_code = 200 and r.content is not null then
      i := 0;
      foreach line in array regexp_split_to_array(replace(r.content, E'\r', ''), E'\n') loop
        i := i + 1; if i = 1 or btrim(line) = '' then continue; end if;
        f := string_to_array(line, ',');
        for k in 1 .. coalesce(array_length(f, 1), 0) loop f[k] := btrim(btrim(f[k]), '"'); end loop;
        if coalesce(array_length(f, 1), 0) < 9 or coalesce(f[1], '') !~ '^[A-Za-z0-9_-]+$' or coalesce(f[3], '') !~ '^[0-9]+$' then continue; end if;
        insert into public.gift_catalog (id, name, price, size, tier, effect, icon, sort, active, video_url, updated_at)
          values (f[1], f[2], f[3]::int, nullif(f[4], ''), coalesce(nullif(f[5], ''), 'large'), nullif(f[6], ''), nullif(f[7], ''),
                  case when coalesce(f[8], '') ~ '^[0-9]+$' then f[8]::int else 999 end, coalesce(f[9], '') <> '非公開', nullif(f[10], ''), now())
          on conflict (id) do update set name = excluded.name, price = excluded.price, size = excluded.size, tier = excluded.tier, effect = excluded.effect,
            icon = excluded.icon, sort = excluded.sort, active = excluded.active, video_url = excluded.video_url, updated_at = now();
        n := n + 1;
      end loop;
      update public.gift_sheet_sync set last_ok = now(), last_msg = n || '件を取り込みました' where id = 1;
    elsif found then
      update public.gift_sheet_sync set last_msg = 'シートを読めませんでした（' || coalesce(r.status_code::text, '?') || '）。共有が「リンクを知っている全員」になっているか確認' where id = 1;
    end if;
  end if;
  update public.gift_sheet_sync set url = nxt, req = net.http_get(nxt) where id = 1;
end $gsp$;
revoke all on function public.gift_sheet_pull() from public, anon, authenticated;
select cron.unschedule(jobid) from cron.job where jobname = 'gift-sheet-pull';
select cron.schedule('gift-sheet-pull', '* * * * *', 'select public.gift_sheet_pull()');
$vvmig$;
  insert into public._sync_log (step, result) values ('ふわのギフト一覧シートの取り込み', 'OK');
exception when others then
  insert into public._sync_log (step, result) values ('ふわのギフト一覧シートの取り込み', 'エラー：' || sqlerrm);
end $vvwrap$;

select step, result from public._sync_log order by n;
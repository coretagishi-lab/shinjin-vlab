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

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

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

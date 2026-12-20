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

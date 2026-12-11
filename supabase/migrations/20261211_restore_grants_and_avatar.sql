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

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

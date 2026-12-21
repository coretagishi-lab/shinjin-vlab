-- 2026-12-21 連続視聴（🔥の置き換え）のルール変更（本人決定・ふわ指示書「Vぶい 連続視聴バッジ」）
-- ・1配信につき1カウント（同じ配信を何回開いても1回）。「視聴」の判定は今まで通り（配信中の視聴画面を60秒以上開く・コメント・ギフト・救援 → stream_visits）
-- ・次の配信は、見なくても連続は途切れない（カウントも進まない・見過ごしにも数えない）
--     ① 30分以内の配信 ② 非公開など、Vぶいで「配信中／終了」が確認できない配信 ③ Vぶいをつないでいない配信
--     ※ 配信中で、まだ終わっていない配信も数えない（長さが決まってから判定する）
-- ・それ以外の配信を見過ごしても、連続2回までは途切れない（カウントは進まない）。3回続けて見過ごしたら0に戻る
-- ・1000に達したらカンスト：それ以上は増えず、見過ごしても1000のまま
-- ・今までの記録は、残っている視聴記録から新しいルールで数え直す（新しいルールの方がゆるいので、今より減ることはない）
-- 何回流しても同じ結果になる
create or replace function public.user_streak(p_user uuid, p_channel text)
returns integer language plpgsql stable security definer set search_path to 'public' as $function$
declare first_at timestamptz; r record; n int := 0; miss int := 0;
begin
  select min(at) into first_at from stream_visits where user_id = p_user and channel_id = p_channel;
  if first_at is null then return 0; end if;
  for r in
    select st.status, st.actual_start_at, st.actual_end_at,
           exists (select 1 from stream_visits v where v.user_id = p_user and v.stream_id = st.id) as seen,
           exists (select 1 from vv_streams w where w.stream_id = st.id) as vv
      from streams st
     where st.channel_id = p_channel and st.status in ('live', 'ended') and st.actual_start_at is not null
       and st.actual_start_at >= first_at - interval '24 hours'
     order by st.actual_start_at
  loop
    if r.seen then n := least(n + 1, 1000); miss := 0; continue; end if;
    if n >= 1000 then continue; end if;                                    -- カンスト：もう減らない
    if r.status <> 'ended' or r.actual_end_at is null or not r.vv           -- 配信中・長さ不明・Vぶいをつないでいない
       or r.actual_end_at - r.actual_start_at <= interval '30 minutes' then continue; end if;   -- 30分以内
    miss := miss + 1;
    if miss >= 3 then n := 0; miss := 0; end if;                           -- 3回続けて見過ごしたら0から
  end loop;
  return n;
end $function$;

-- コメントの名前に「🔥数字」を埋め込むのをやめる（連続視聴はバッジの絵で出す。数字は streak の欄で今まで通り渡す）
CREATE OR REPLACE FUNCTION public.vbui_comment_badges()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  new.nickname := left(concat_ws(' ', nullif(coalesce(icons, ''), ''), new.nickname), 40);
  return new;
end $function$;

-- 確認（1行）：関数が入っていれば true
select exists (select 1 from pg_proc where proname = 'user_streak' and prosrc like '%miss%') as streak_ok;

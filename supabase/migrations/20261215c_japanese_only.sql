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

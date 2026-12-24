-- 本人登録したVtuberに、公式アカウント（Vブイ【公式】＝sinjin.vtuber.lab）からウェルカムメッセージを送る（2026-12-24 田岸さん）
-- ・本人登録（channels.registered が true になり、owner_user_id が入った）ときに1回だけ送る（同じ人には二度送らない）
-- ・公式アカウント自身には送らない
-- ・このSQLを実行した時点で、すでに本人登録している人（れむこさんなど）にも1回送る
-- ・メッセージ画面では、公式とつながった（承認済み）状態で届くので、そのまま返信できる

create table if not exists public.dm_welcome_sent (
  user_id uuid primary key references auth.users(id) on delete cascade,
  sent_at timestamptz not null default now()
);
alter table public.dm_welcome_sent enable row level security;

create or replace function public.vt_welcome_send(p_user uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare
  official uuid;
  body text := $msg$Vぶいへの登録、ありがとうございます！🎉

Vぶいは、デビューしたての新人Vtuberだけが集まる配信サイトです！
有名な配信者に埋もれずに、新人の配信を探しているリスナーさんに見つけてもらいやすくなります！
そして、登録者0人でも、配信中にリスナーさんからギフトを受け取れます！

「売れる前に、諦めさせない！」を合言葉に、新人Vtuberさんの活動を応援しています✨

まずはこの2つがおすすめです
① OBSにVぶいをつなぐ（5分ほど）
配信を始めると、ホームの上の方に優先して並びます！
リスナーさんに見つけてもらいやすくなります！

② Vぶいのことをリスナーさんに伝える
Vぶいのギフトやコメントは、Vぶいから見ているリスナーさんだけが送れます！
ぜひ配信で「Vぶいから見てね！」と伝えてみてください✨

使い方でわからないことがあれば、いつでもこのメッセージから相談してください！

Vぶい公式$msg$;
  lo uuid; hi uuid;
begin
  select id into official from auth.users where lower(email) = 'sinjin.vtuber.lab@gmail.com';
  if official is null or p_user is null or p_user = official then return false; end if;
  insert into dm_welcome_sent (user_id) values (p_user) on conflict do nothing;
  if not found then return false; end if;   -- もう送ってある
  lo := least(official, p_user); hi := greatest(official, p_user);
  insert into dm_links (a, b, requested_by, status, via, accepted_at)
    values (lo, hi, official, 'accepted', 'welcome', now())
    on conflict (a, b) do update set status = 'accepted', accepted_at = coalesce(dm_links.accepted_at, now());
  insert into dm_messages (a, b, sender, body) values (lo, hi, official, body);
  return true;
end $$;
revoke all on function public.vt_welcome_send(uuid) from public, anon, authenticated;

create or replace function public.vt_welcome_on_register() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.registered and new.owner_user_id is not null
     and (tg_op = 'INSERT' or old.registered is distinct from new.registered or old.owner_user_id is distinct from new.owner_user_id) then
    begin
      perform vt_welcome_send(new.owner_user_id);
    exception when others then
      raise warning 'vt_welcome_send failed: %', sqlerrm;   -- メッセージが送れなくても、本人登録は止めない
    end;
  end if;
  return new;
end $$;

drop trigger if exists channels_vt_welcome on public.channels;
create trigger channels_vt_welcome after insert or update of registered, owner_user_id on public.channels
  for each row execute function public.vt_welcome_on_register();

-- すでに本人登録している人にも1回だけ送る
select c.title, public.vt_welcome_send(c.owner_user_id) as sent
  from (select distinct on (owner_user_id) owner_user_id, title from public.channels where registered and owner_user_id is not null order by owner_user_id, registered_at) c;

-- スカウト管理（2026-12-27 田岸さん）
--   スカウト兼マネージャーが、自分が声をかけたVtuberの進み具合（声かけ → 返事 → 本人登録 → OBS連携 → VVで配信）を追うためのもの。
--   画面は Vぶいのサイトとは別の場所（coretagishi-lab/vv-scout）。運営レポートと同じく、Vぶいのサイトには絶対にくっつけない。
--   テーブルはどれも直接は読み書きできない（RLSで全部しめる）。下の関数だけが、許可リストに入っているメールの人のときに動く。
--   段階：
--     手で切り替える … cand（候補）→ contact（声かけ中）→ reply（返事あり）／ no（見送り）
--     自動で決まる   … reg（本人登録）→ obs（OBS連携済み）→ vv（VVで配信）  ※ channels / overlay_status / vv_streams から
--   声かけ中・返事ありのまま14日動きがない（本人登録もしていない）ときは「期限切れ」として、ほかのマネージャーも担当にできる。

create table if not exists public.scout_managers (
  email text primary key,                       -- Googleのメール（小文字）
  name text not null,                           -- 画面に出す名前
  is_admin boolean not null default false,      -- マネージャーの追加・担当の付け替えができる
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.scout_targets (
  channel_id text primary key references public.channels(id) on delete cascade,
  manager_email text references public.scout_managers(email),
  stage text not null default 'cand' check (stage in ('cand', 'contact', 'reply', 'no')),
  stage_at timestamptz not null default now(),  -- 最後に段階・担当が動いた時刻（14日の期限はここから数える）
  claimed_at timestamptz,
  updated_at timestamptz not null default now()
);
create table if not exists public.scout_notes (
  id bigserial primary key,
  channel_id text not null references public.channels(id) on delete cascade,
  author_email text not null,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists scout_notes_ch on public.scout_notes (channel_id, created_at desc);
alter table public.scout_managers enable row level security;
alter table public.scout_targets enable row level security;
alter table public.scout_notes enable row level security;
revoke all on public.scout_managers, public.scout_targets, public.scout_notes from anon, authenticated;

-- 最初のマネージャー（運営）。あとから足すときは画面の「マネージャー」から（運営だけ）
insert into public.scout_managers (email, name, is_admin) values
  ('garana.mame@gmail.com', '田岸', true),
  ('sinjin.vtuber.lab@gmail.com', 'Vぶい運営', true),
  ('core.tagishi@gmail.com', 'ふわ', true)
on conflict (email) do nothing;

-- 呼んだ人が許可リストにいるか（いなければ止める）
create or replace function public.scout_whoami()
returns public.scout_managers language plpgsql stable security definer set search_path = public as $$
declare m public.scout_managers;
begin
  select * into m from scout_managers where email = lower(coalesce(auth.jwt() ->> 'email', '')) and active;
  if m.email is null then raise exception 'not_manager'; end if;
  return m;
end $$;

-- 一覧：名鑑のVtuber全員（卒業・削除は除く）＋担当・段階・自動の進み具合
create or replace function public.scout_list()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami(); res jsonb;
begin
  select jsonb_build_object(
    'me', jsonb_build_object('email', me.email, 'name', me.name, 'admin', me.is_admin),
    'managers', (select jsonb_agg(jsonb_build_object('email', email, 'name', name, 'admin', is_admin, 'active', active) order by created_at) from scout_managers),
    'rows', (select jsonb_agg(r order by r ->> 'debut' desc nulls last) from (
      select jsonb_build_object(
        'id', c.id, 'title', c.title, 'handle', c.handle, 'icon', coalesce(c.custom_icon_url, c.thumbnail_url),
        'subs', case when c.subscriber_hidden then null else c.subscriber_count end,
        'debut', c.first_stream_at, 'x', coalesce(c.x_handle, c.x_url),
        'reg_at', c.registered_at,
        'obs_at', (select last_seen from overlay_status o where o.channel_id = c.id and c.registered_at is not null),
        'vv_n', (select count(*) from vv_streams v where v.channel_id = c.id and v.first_seen >= coalesce(c.registered_at, 'infinity')),
        'vv_last', (select max(first_seen) from vv_streams v where v.channel_id = c.id and v.first_seen >= coalesce(c.registered_at, 'infinity')),
        'mgr', t.manager_email, 'stage', t.stage, 'stage_at', t.stage_at,
        'expired', (t.manager_email is not null and t.stage in ('contact', 'reply') and c.registered_at is null and t.stage_at < now() - interval '14 days'),
        'notes', (select count(*) from scout_notes n where n.channel_id = c.id)
      ) r
      from channels c left join scout_targets t on t.channel_id = c.id
      where c.status = 'active'
    ) x)
  ) into res;
  return res;
end $$;

-- 担当にする／段階を変える。
--   担当がいない・自分・期限切れなら誰でも担当にできる。ほかの人が担当中なら運営だけが付け替えられる
create or replace function public.scout_set(p_channel text, p_stage text default null, p_manager text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami(); t public.scout_targets; reg timestamptz; who text;
begin
  if p_stage is not null and p_stage not in ('cand', 'contact', 'reply', 'no') then raise exception 'bad_stage'; end if;
  if not exists (select 1 from channels where id = p_channel) then raise exception 'no_channel'; end if;
  select registered_at into reg from channels where id = p_channel;
  select * into t from scout_targets where channel_id = p_channel for update;
  who := coalesce(lower(nullif(p_manager, '')), me.email);
  if who <> me.email and not me.is_admin then raise exception 'not_admin'; end if;
  if not exists (select 1 from scout_managers where email = who and active) then raise exception 'no_manager'; end if;
  if t.manager_email is not null and t.manager_email <> me.email and not me.is_admin
     and not (t.stage in ('contact', 'reply') and reg is null and t.stage_at < now() - interval '14 days') then
    raise exception 'taken';
  end if;
  insert into scout_targets as s (channel_id, manager_email, stage, stage_at, claimed_at, updated_at)
  values (p_channel, who, coalesce(p_stage, 'contact'), now(), now(), now())
  on conflict (channel_id) do update set
    manager_email = excluded.manager_email,
    stage = coalesce(p_stage, s.stage),
    stage_at = now(),
    claimed_at = case when s.manager_email is distinct from excluded.manager_email then now() else s.claimed_at end,
    updated_at = now();
  if t.manager_email is distinct from who then
    insert into scout_notes (channel_id, author_email, body)
    values (p_channel, me.email, '担当：' || coalesce((select name from scout_managers where email = t.manager_email), 'なし') || ' → ' || (select name from scout_managers where email = who));
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 担当を外す（自分の担当か、運営）
create or replace function public.scout_release(p_channel text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami(); t public.scout_targets;
begin
  select * into t from scout_targets where channel_id = p_channel for update;
  if t.channel_id is null then return jsonb_build_object('ok', true); end if;
  if t.manager_email <> me.email and not me.is_admin then raise exception 'not_yours'; end if;
  update scout_targets set manager_email = null, stage = 'cand', stage_at = now(), updated_at = now() where channel_id = p_channel;
  insert into scout_notes (channel_id, author_email, body) values (p_channel, me.email, '担当を外しました');
  return jsonb_build_object('ok', true);
end $$;

-- メモ（経過の記録）：読むのはマネージャー全員、書いた人の名前つき
create or replace function public.scout_notes_of(p_channel text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'at', n.created_at, 'body', n.body, 'by', coalesce(m.name, n.author_email), 'mine', n.author_email = me.email) order by n.created_at desc)
    from scout_notes n left join scout_managers m on m.email = n.author_email where n.channel_id = p_channel), '[]'::jsonb);
end $$;
create or replace function public.scout_note_add(p_channel text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami();
begin
  if char_length(trim(coalesce(p_body, ''))) = 0 then raise exception 'empty'; end if;
  insert into scout_notes (channel_id, author_email, body) values (p_channel, me.email, left(trim(p_body), 1000));
  -- 担当している人がメモを書いたら「動きあり」として14日の期限を延ばす
  update scout_targets set stage_at = now(), updated_at = now() where channel_id = p_channel and manager_email = me.email;
  return jsonb_build_object('ok', true);
end $$;

-- マネージャーの追加・停止（運営だけ）
create or replace function public.scout_manager_save(p_email text, p_name text, p_active boolean default true, p_admin boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me public.scout_managers := scout_whoami();
begin
  if not me.is_admin then raise exception 'not_admin'; end if;
  if coalesce(p_email, '') !~ '^[^@\s]+@[^@\s]+$' or char_length(trim(coalesce(p_name, ''))) = 0 then raise exception 'bad_input'; end if;
  if lower(p_email) = me.email and (not p_active or not p_admin) then raise exception 'self'; end if;
  insert into scout_managers (email, name, active, is_admin) values (lower(trim(p_email)), left(trim(p_name), 30), p_active, p_admin)
  on conflict (email) do update set name = excluded.name, active = excluded.active, is_admin = excluded.is_admin;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.scout_whoami(), public.scout_list(), public.scout_set(text, text, text), public.scout_release(text),
  public.scout_notes_of(text), public.scout_note_add(text, text), public.scout_manager_save(text, text, boolean, boolean) from public, anon;
grant execute on function public.scout_list(), public.scout_set(text, text, text), public.scout_release(text),
  public.scout_notes_of(text), public.scout_note_add(text, text), public.scout_manager_save(text, text, boolean, boolean) to authenticated;

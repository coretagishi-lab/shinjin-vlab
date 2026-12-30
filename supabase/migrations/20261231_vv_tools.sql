-- 配信の道具（週間予定表・カウントダウン・お品書き・お知らせ）の設定（2026-12-31 田岸さん。まずテスト用データベースだけに入れた。本番はまだ）
--   ・テーブルは直接は読み書きできない。OBS連携のカギ（overlay_keys.key）を知っている人だけが、下の2つの関数で使える
--     （カギは本人登録したライバーだけが overlay 関数から受け取れる。OBSの演出画面と同じ考え方）
--   ・保存すると、OBSに入れた道具の画面（tools.html）へすぐ知らせる（topic は tool:カギ:道具）
create table if not exists public.vv_tools (
  channel_id text not null references public.channels(id) on delete cascade,
  tool text not null check (tool in ('week', 'timer', 'menu', 'telop')),
  cfg jsonb not null default '{}'::jsonb,
  seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (channel_id, tool)
);
alter table public.vv_tools enable row level security;
revoke all on public.vv_tools from anon, authenticated;

create or replace function public.tool_get(p_key text, p_tool text default null, p_obs boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ch text;
begin
  select channel_id into ch from overlay_keys where key = p_key and coalesce(p_key, '') <> '';
  if ch is null then return jsonb_build_object('error', 'bad_key'); end if;
  if p_obs and p_tool is not null then
    update vv_tools set seen_at = now() where channel_id = ch and tool = p_tool and (seen_at is null or seen_at < now() - interval '50 seconds');
  end if;
  return jsonb_build_object('ok', true, 'now', now(), 'tools', coalesce((select jsonb_object_agg(tool, jsonb_build_object('cfg', cfg, 'seen_at', seen_at, 'updated_at', updated_at)) from vv_tools where channel_id = ch and (p_tool is null or tool = p_tool)), '{}'::jsonb));
end $$;

create or replace function public.tool_save(p_key text, p_tool text, p_cfg jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ch text;
begin
  select channel_id into ch from overlay_keys where key = p_key and coalesce(p_key, '') <> '';
  if ch is null then return jsonb_build_object('error', 'bad_key'); end if;
  if p_tool is null or p_tool not in ('week', 'timer', 'menu', 'telop') then return jsonb_build_object('error', 'bad_tool'); end if;
  if jsonb_typeof(p_cfg) is distinct from 'object' or length(p_cfg::text) > 8000 then return jsonb_build_object('error', 'bad_cfg'); end if;
  insert into vv_tools (channel_id, tool, cfg) values (ch, p_tool, p_cfg)
    on conflict (channel_id, tool) do update set cfg = excluded.cfg, updated_at = now();
  begin
    perform realtime.send(p_cfg, 'cfg', 'tool:' || p_key || ':' || p_tool, false);
  exception when others then
    raise warning 'tool_save notify failed: %', sqlerrm;
  end;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.tool_get(text, text, boolean), public.tool_save(text, text, jsonb) from public;
grant execute on function public.tool_get(text, text, boolean), public.tool_save(text, text, jsonb) to anon, authenticated;

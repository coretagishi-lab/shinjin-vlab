-- 紹介特典の境界条件（2026-12-11 本人決定）
--  決定1：ベースの割合は「前の月の月末時点の登録者数」で、その月まるごと固定する
--         月末で1,000人を超えていれば翌月から60%（表示 約85%）。月の途中で超えても、その月は今まで通り
--         ただし 2026-12-11 時点で既に1,000人を超えていた人は、12月から60%のまま（2026-12-01 決定）
--         紹介ボーナスの「月末に決まった割合をその月のギフト全部に当てる」は紹介ボーナス分だけ
--  決定2：紹介が成立するのは、紹介された人が「OBSにVVをつないだ状態で配信した」とき（登録だけでは数えない）
--         判定：配信中（streams が live）に、そのチャンネルのOBS演出画面がつながっていた（overlay_status の連絡が来た）
--         つなぐ前に配信して、つないだ後に配信していない場合は成立しない（厳しい方）
--         成立した月に1人として数える。紹介コードの+5%（2か月）は今まで通り「紹介コードの記録（登録）から」
-- 既存のデータは消さない・書き換えない

-- 月末時点の登録者数は channel_daily（毎日の記録）から読む。12/11時点で1,000人超えの人の記録
create table if not exists public.base_grandfather (channel_id text primary key, subs int, at timestamptz not null default now());
alter table public.base_grandfather enable row level security;
insert into public.base_grandfather (channel_id, subs)
  select channel_id, subscriber_count from public.channel_daily where day = date '2026-12-11' and subscriber_count > 1000
  on conflict do nothing;

-- VVをつないだ状態での配信の記録（1配信1行）
create table if not exists public.vv_streams (
  stream_id text primary key,
  channel_id text not null,
  first_seen timestamptz not null default now()
);
create index if not exists vv_streams_ch on public.vv_streams (channel_id, first_seen);
alter table public.vv_streams enable row level security;

-- OBS演出画面から連絡が来るたびに：いま配信中なら「VVをつないだ配信」として記録
create or replace function public.vv_stream_mark() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.last_seen is not null and new.last_seen > now() - interval '2 minutes' then
    insert into vv_streams (stream_id, channel_id)
      select s.id, s.channel_id from streams s where s.channel_id = new.channel_id and s.status = 'live'
      on conflict do nothing;
  end if;
  return new;
end $$;
revoke all on function public.vv_stream_mark() from public, anon, authenticated;
drop trigger if exists vv_stream_mark on public.overlay_status;
create trigger vv_stream_mark after insert or update of last_seen on public.overlay_status
  for each row execute function public.vv_stream_mark();
-- いま配信中でつながっている分を、念のため記録しておく
insert into public.vv_streams (stream_id, channel_id)
  select s.id, s.channel_id from public.streams s join public.overlay_status o on o.channel_id = s.channel_id
   where s.status = 'live' and o.last_seen > now() - interval '2 minutes'
  on conflict do nothing;

-- ベースの割合（内部の率）：p_at の月のベース
create or replace function public.base_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ms date; prev_end date;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'creator_rate')::numeric, 0.5);
  big := coalesce((s->>'creator_rate_big')::numeric, 0.6);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo')::date;
  prev_end := ms - 1;
  -- 2026年12月：12/11時点で既に1,000人を超えていた人は60%
  if ms = date '2026-12-01' and exists (select 1 from base_grandfather where channel_id = p_channel) then return greatest(base, big); end if;
  -- 前の月の月末（以前で一番新しい記録）の登録者数
  select subscriber_count into subs from channel_daily where channel_id = p_channel and day <= prev_end order by day desc limit 1;
  if subs is not null and subs > th then return greatest(base, big); end if;
  return base;
end $$;

-- その月の紹介ボーナス（成立月で数える）
create or replace function public.referral_bonus(p_channel text, p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ms timestamptz; me timestamptz; inv int; waiting int; code_until timestamptz; code_on boolean; invite_pts numeric; extra numeric; total numeric; owner uuid; acct text;
begin
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo';
  me := (date_trunc('month', p_at at time zone 'Asia/Tokyo') + interval '1 month') at time zone 'Asia/Tokyo';
  select owner_user_id into owner from channels where id = p_channel;
  select stripe_account_id into acct from connect_accounts where channel_id = p_channel;
  -- 成立した時点＝紹介の記録のあと、VVをつないで初めて配信した時点
  with r as (
    select r.referred_channel_id, (select min(v.first_seen) from vv_streams v where v.channel_id = r.referred_channel_id and v.first_seen >= r.created_at) as done_at
      from referrals r
      join channels c on c.id = r.referred_channel_id
      left join connect_accounts ca on ca.channel_id = r.referred_channel_id
     where r.referrer_channel_id = p_channel
       and c.owner_user_id is distinct from owner and (acct is null or ca.stripe_account_id is distinct from acct)
  )
  select count(*) filter (where done_at >= ms and done_at < me), count(*) filter (where done_at is null) into inv, waiting from r;
  select r.created_at + interval '2 months' into code_until from referrals r where r.referred_channel_id = p_channel and r.created_at < me;
  code_on := code_until is not null and code_until > ms
    and exists (select 1 from channels where id = p_channel and registered_at >= timestamptz '2026-12-11 00:00+09');
  invite_pts := least(inv, 10) * 0.01;
  extra := case when code_on or inv >= 10 then 0.05 else 0 end;
  total := least(invite_pts + extra, 0.15);
  return jsonb_build_object('month_start', ms, 'invites', inv, 'waiting', waiting, 'invite_pts', invite_pts, 'code_on', code_on, 'code_until', code_until,
    'ten_bonus', inv >= 10, 'extra_pts', extra, 'total_pts', total);
end $$;

create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare base numeric; ov numeric; k numeric; pts numeric;
begin
  base := base_rate_for(p_channel, p_at);
  k := nullif(reward_factor(), 0);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  if k is not null and pts > 0 then base := least(base * k + pts, 1) / k; end if;
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $$;

create or replace function public.referral_status(p_channel text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare total int; b jsonb; k numeric; r numeric; br numeric;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  k := coalesce(nullif(reward_factor(), 0), 1);
  r := creator_rate_for(p_channel, now());
  br := base_rate_for(p_channel, now());
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', floor(least(r * k, 1) * 100), 'pct_base', floor(br * k * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $$;

revoke all on function public.base_rate_for(text, timestamptz) from public, anon, authenticated;
revoke all on function public.referral_bonus(text, timestamptz) from public, anon, authenticated;

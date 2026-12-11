-- 紹介制度の作り直し（2026-12-11 田岸さんの仕様）
--   ここでの「%」は、獲得コインの額面（1コインの金額）に対して、配信者に届く割合（＝画面に出す報酬の目安）
--   ・ベース：約70%（登録者1,000人超えで約85%）＝今まで通り（内部の還元率 50%／60%）
--   ・紹介コードで登録した人：登録（紹介の記録）から2か月、+5%
--   ・自分が紹介したVTuber 1人につき +1%（その月に紹介した人数・上限 +10%・毎月リセット）
--   ・その月に10人紹介したら さらに +5%（紹介コードの +5% とは重ならない＝どちらか一方）
--   ・ボーナスの合計は +15% まで、報酬の目安は100%まで
--   ・その月の最後に決まった割合を、その月に届いたギフト全部に当てる（月末の締めで計算し直す）。月の途中は暫定
--   ・数えるのは、紹介された人がVtuber登録を終えたとき（referrals に入ったとき）。自分自身・同じ持ち主・同じ受け取り口座は数えない
-- 既存のデータは、この変更を入れた時点では書き換えない（月末の締めのときに、締める月の分だけ計算し直す）

-- 額面1コインあたり、還元率1に対して配信者に届く割合（1コインの金額 ×（1 − 決済手数料率））
create or replace function public.reward_factor() returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1) / coalesce((s->>'yen_den')::numeric, 1) * (1 - coalesce((s->>'card_fee')::numeric, 0.036))
    from (select value::jsonb s from app_config where key = 'gift_settings') x;
$$;

-- その月（日本時間）の紹介ボーナス。p_at を含む月で数える
create or replace function public.referral_bonus(p_channel text, p_at timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare ms timestamptz; me timestamptz; inv int; code_until timestamptz; code_on boolean; invite_pts numeric; extra numeric; total numeric; owner uuid; acct text;
begin
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo';
  me := (date_trunc('month', p_at at time zone 'Asia/Tokyo') + interval '1 month') at time zone 'Asia/Tokyo';
  select owner_user_id into owner from channels where id = p_channel;
  select stripe_account_id into acct from connect_accounts where channel_id = p_channel;
  -- その月に紹介した人数（自分の別チャンネル・同じ受け取り口座は数えない）
  select count(*) into inv from referrals r
    join channels c on c.id = r.referred_channel_id
    left join connect_accounts ca on ca.channel_id = r.referred_channel_id
   where r.referrer_channel_id = p_channel and r.created_at >= ms and r.created_at < me
     and c.owner_user_id is distinct from owner and (acct is null or ca.stripe_account_id is distinct from acct);
  -- 紹介コードで登録した人：紹介の記録から2か月。月の途中で終わる月も、その月はまるごと対象
  select r.created_at + interval '2 months' into code_until from referrals r where r.referred_channel_id = p_channel and r.created_at < me;
  code_on := code_until is not null and code_until > ms
    and exists (select 1 from channels where id = p_channel and registered_at >= timestamptz '2026-12-11 00:00+09');   -- それより前に登録していた人は対象外
  invite_pts := least(inv, 10) * 0.01;
  extra := case when code_on or inv >= 10 then 0.05 else 0 end;
  total := least(invite_pts + extra, 0.15);
  return jsonb_build_object('month_start', ms, 'invites', inv, 'invite_pts', invite_pts, 'code_on', code_on, 'code_until', code_until,
    'ten_bonus', inv >= 10, 'extra_pts', extra, 'total_pts', total);
end $$;

-- 還元率（内部の率）：ベース → 報酬の目安にボーナスを足す（100%まで）→ 内部の率に戻す。運営が決めた率があれば高いほう
create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now()) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ov numeric; k numeric; pts numeric;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'creator_rate')::numeric, 0.5);
  big := coalesce((s->>'creator_rate_big')::numeric, 0.6);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  select subscriber_count into subs from channels where id = p_channel;
  if subs is not null and subs > th then base := greatest(base, big); end if;
  k := nullif(reward_factor(), 0);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  if k is not null and pts > 0 then base := least(base * k + pts, 1) / k; end if;
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $$;

-- 収益画面に出す紹介の状況
create or replace function public.referral_status(p_channel text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare total int; b jsonb; k numeric; r numeric; base_rate numeric; s jsonb; subs bigint;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  k := coalesce(nullif(reward_factor(), 0), 1);
  r := creator_rate_for(p_channel, now());
  select value::jsonb into s from app_config where key = 'gift_settings';
  select subscriber_count into subs from channels where id = p_channel;
  base_rate := case when subs is not null and subs > coalesce((s->>'creator_big_subs')::int, 1000) then coalesce((s->>'creator_rate_big')::numeric, 0.6) else coalesce((s->>'creator_rate')::numeric, 0.5) end;
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', floor(least(r * k, 1) * 100), 'pct_base', floor(base_rate * k * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $$;

-- 月末の締め：締める月の分は、その月の最後に決まった割合で取り分を計算し直してから、払い出しにまとめる
create or replace function public.payout_close(p_month date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s jsonb; gs jsonb; mn numeric; fee numeric; cfee numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  select value::jsonb into gs from app_config where key = 'gift_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0);
  cfee := coalesce((gs->>'card_fee')::numeric, 0.036);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round(yen * (1 - cfee) * rr, 2), platform_share = yen - round(yen * (1 - cfee) * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select channel_id, sum(creator_share) gross from gift_sends
           where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id loop
    pid := null; g := floor(r.gross);
    if g >= mn then
      insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee, g - fee)
        on conflict (channel_id, period_month) do nothing returning id into pid;
      if pid is not null then
        update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
        made := made + 1;
      end if;
    else carried := carried + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'recalculated', redone);
end $$;

revoke all on function public.reward_factor() from public, anon, authenticated;
revoke all on function public.referral_bonus(text, timestamptz) from public, anon, authenticated;
revoke all on function public.payout_close(date) from public, anon, authenticated;

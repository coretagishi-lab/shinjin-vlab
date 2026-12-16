-- 配信者の取り分を「獲得Vコイン数 × 70%（1,000人超えは85%）＋招待ボーナス」の円にする（2026-12-16 田岸さん決定）
--   これまで：獲得コイン ×（1コインの金額 約1.515円）×（1 − 決済手数料3.6%）× 還元率50% → 計算すると約73%
--   これから：獲得コイン × 70%（1コイン＝1円として計算）。案内している「約70%」とぴったり同じにする
--   creator_rate（gift_sends に記録する割合）は「獲得コイン数に対する割合」になる（0.70 など）
--   この時点で、未払いのギフトと払い出しの記録は0件・配信者ごとの特別な割合も0件（確認済み）

update app_config set value = (value::jsonb || '{"reward_rate": 0.70, "reward_rate_big": 0.85}'::jsonb)::text where key = 'gift_settings';

-- ベースの割合（獲得コイン数に対して）：70%、前の月の月末に登録者1,000人超えなら85%
create or replace function public.base_rate_for(p_channel text, p_at timestamptz default now())
returns numeric language plpgsql stable security definer set search_path to 'public' as $function$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ms date; prev_end date;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'reward_rate')::numeric, 0.70);
  big := coalesce((s->>'reward_rate_big')::numeric, 0.85);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo')::date;
  prev_end := ms - 1;
  -- 2026年12月：12/11時点で既に1,000人を超えていた人は85%
  if ms = date '2026-12-01' and exists (select 1 from base_grandfather where channel_id = p_channel) then return greatest(base, big); end if;
  -- 前の月の月末（以前で一番新しい記録）の登録者数
  select subscriber_count into subs from channel_daily where channel_id = p_channel and day <= prev_end order by day desc limit 1;
  if subs is not null and subs > th then return greatest(base, big); end if;
  return base;
end $function$;

-- その時点の割合：ベース＋招待ボーナス（最大100%）。運営が配信者ごとに決めた割合があれば高いほう
create or replace function public.creator_rate_for(p_channel text, p_at timestamptz default now())
returns numeric language plpgsql stable security definer set search_path to 'public' as $function$
declare base numeric; ov numeric; pts numeric;
begin
  base := base_rate_for(p_channel, p_at);
  pts := coalesce((referral_bonus(p_channel, p_at)->>'total_pts')::numeric, 0);
  base := least(base + pts, 1);
  select base_rate into ov from creator_rate_overrides where channel_id = p_channel;
  return round(greatest(base, coalesce(ov, 0)), 6);
end $function$;

create or replace function public.referral_status(p_channel text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare total int; b jsonb; r numeric; br numeric;
begin
  select count(*) into total from referrals where referrer_channel_id = p_channel;
  b := referral_bonus(p_channel, now());
  r := creator_rate_for(p_channel, now());
  br := base_rate_for(p_channel, now());
  return jsonb_build_object('rate_now', r, 'rate_next_month', r, 'referred_total', total, 'referred_effective', total,
    'pct_now', round(least(r, 1) * 100), 'pct_base', round(br * 100), 'bonus', b, 'next_tier', null, 'tiers', null);
end $function$;

create or replace function public.gift_spend(p_user uuid, p_channel text, p_stream text, p_gift text, p_nick text, p_qty integer default 1)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare g gift_catalog; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; need integer; l record; take integer; sid bigint; last gift_sends; cmb integer; tot integer; yen numeric; share numeric;
begin
  select * into g from gift_catalog where id = p_gift and active; if not found then return jsonb_build_object('error','no_gift'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));          -- 同じ人の同時送信を一列に（残高の取り合いを防ぐ）
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / g.price);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',g.price); end if;
  tot := g.price * n;
  -- 取り分 ＝ 獲得コイン数 × 割合（円）。yen はコインの売上の目安（運営の記録用）
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = g.id and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo)
    values (p_user, p_channel, p_stream, g.id, n, g.price, tot, yen, share, yen - share, rate, p_nick, cmb)
    returning id into sid;
  need := tot;
  for l in select id, remaining from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, g.name || ' ×' || n);
    need := need - take;
  end loop;
  return jsonb_build_object('ok', true, 'send_id', sid, 'qty', n, 'combo', cmb, 'balance', bal - tot, 'gift', to_jsonb(g));
end $function$;

create or replace function public.dress_spend(p_user uuid, p_channel text, p_stream text, p_slug text, p_nick text, p_qty integer default 1)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare it dressup_items; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; tot integer; need integer; l record; take integer; sid bigint;
  last gift_sends; cmb integer; before integer; gold_at integer; yen numeric; share numeric;
begin
  select * into it from dressup_items where slug = p_slug and enabled; if not found then return jsonb_build_object('error','not_ready'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));
  perform pg_advisory_xact_lock(hashtext(p_channel || ':' || p_slug));
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce((value::jsonb->>'gold_at')::int, 100) into gold_at from app_config where key = 'dress_settings'; gold_at := coalesce(gold_at, 100);
  select coalesce(sum(qty),0) into before from dressup_owned where channel_id = p_channel and slug = it.slug;
  if before >= gold_at then return jsonb_build_object('error','complete','total',before); end if;
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / it.price, gold_at - before);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',it.price); end if;
  tot := it.price * n;
  yen := round(tot * ynum / yden, 2); share := round(tot * rate, 2);
  select * into last from gift_sends where user_id = p_user and channel_id = p_channel and gift_id = 'dress:' || it.slug and status <> 'refunded' order by created_at desc limit 1;
  cmb := case when last.id is not null and last.created_at > now() - interval '3.5 seconds' then last.combo + n else n end;
  insert into gift_sends(user_id, channel_id, stream_id, gift_id, qty, unit_price, price, yen, creator_share, platform_share, creator_rate, nickname, combo, status, shown_at)
    values (p_user, p_channel, p_stream, 'dress:' || it.slug, n, it.price, tot, yen, share, yen - share, rate, p_nick, cmb, 'shown', now())
    returning id into sid;
  need := tot;
  for l in select id, remaining from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0 order by expires_at, id for update loop
    exit when need <= 0;
    take := least(need, l.remaining);
    update wallet_lots set remaining = remaining - take where id = l.id;
    insert into wallet_ledger(user_id, kind, amount, lot_id, gift_send_id, note) values (p_user, 'gift', -take, l.id, sid, '着せ替え：' || it.name || ' ×' || n);
    need := need - take;
  end loop;
  insert into dressup_owned(channel_id, slug, from_user, from_nick, gift_send_id, qty) values (p_channel, it.slug, p_user, p_nick, sid, n);
  return jsonb_build_object('ok', true, 'balance', bal - tot, 'qty', n, 'combo', cmb, 'total', before + n, 'gold', before + n >= gold_at, 'send_id', sid,
    'item', jsonb_build_object('slug', it.slug, 'name', it.name, 'thumb_url', it.thumb_url, 'gold_thumb_url', it.gold_thumb_url));
end $function$;

create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す（取り分 ＝ 獲得コイン数 × 割合）
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round(price * rr, 2), platform_share = yen - round(price * rr, 2)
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
end $function$;

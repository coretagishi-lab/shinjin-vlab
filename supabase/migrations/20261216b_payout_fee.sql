-- 振込手数料は配信者の負担（2026-12-16 田岸さん決定）：1回の振込につき 250円＋振込額の0.25%（決済代行Stripeの入金手数料と同じ）を還元金から差し引く
update app_config set value = (value::jsonb || '{"fee_yen": 250, "fee_pct": 0.0025}'::jsonb)::text where key = 'payout_settings';

create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0); fpct := coalesce((s->>'fee_pct')::numeric, 0);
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
      insert into creator_payouts(channel_id, period_month, gross, fee, net) values (r.channel_id, m, g, fee + ceil(g * fpct), g - fee - ceil(g * fpct))
        on conflict (channel_id, period_month) do nothing returning id into pid;
      if pid is not null then
        update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
        made := made + 1;
      end if;
    else carried := carried + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'recalculated', redone);
end $function$;

-- 本番（sgmzyhvhwbqyudayboes）で動いている、お金まわりの関数の「いまの中身」をそのまま写したもの（2026-12-20 本番から取得）
-- テスト用データベースに入れて、本番とまったく同じにするためのもの。本番には入れなくてよい（もう同じ中身）
CREATE OR REPLACE FUNCTION public.base_rate_for(p_channel text, p_at timestamp with time zone DEFAULT now())
 RETURNS numeric LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare s jsonb; base numeric; big numeric; th int; subs bigint; ms date; prev_end date;
begin
  select value::jsonb into s from app_config where key = 'gift_settings';
  base := coalesce((s->>'reward_rate')::numeric, 0.70);
  big := coalesce((s->>'reward_rate_big')::numeric, 0.85);
  th := coalesce((s->>'creator_big_subs')::int, 1000);
  ms := date_trunc('month', p_at at time zone 'Asia/Tokyo')::date;
  prev_end := ms - 1;
  if ms = date '2026-12-01' and exists (select 1 from base_grandfather where channel_id = p_channel) then return greatest(base, big); end if;
  select subscriber_count into subs from channel_daily where channel_id = p_channel and day <= prev_end order by day desc limit 1;
  if subs is not null and subs > th then return greatest(base, big); end if;
  return base;
end $function$;

CREATE OR REPLACE FUNCTION public.gift_spend(p_user uuid, p_channel text, p_stream text, p_gift text, p_nick text, p_qty integer DEFAULT 1)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare g gift_catalog; s jsonb; rate numeric; ynum numeric; yden numeric; bal integer; n integer; need integer; l record; take integer; sid bigint; last gift_sends; cmb integer; tot integer; yen numeric; share numeric;
begin
  select * into g from gift_catalog where id = p_gift and active; if not found then return jsonb_build_object('error','no_gift'); end if;
  perform pg_advisory_xact_lock(hashtext(p_user::text));
  select value::jsonb into s from app_config where key = 'gift_settings';
  rate := creator_rate_for(p_channel);
  if exists (select 1 from wallet_debts where user_id = p_user and coins > 0) then return jsonb_build_object('error','debt'); end if;
  ynum := coalesce((s->>'yen_num')::numeric, (s->>'yen_per_coin')::numeric, 1); yden := coalesce((s->>'yen_den')::numeric, 1);
  select coalesce(sum(remaining),0) into bal from wallet_lots where user_id = p_user and expires_at > now() and remaining > 0;
  n := least(greatest(coalesce(p_qty,1),1), 500, bal / g.price);
  if n <= 0 then return jsonb_build_object('error','short','balance',bal,'price',g.price); end if;
  tot := g.price * n;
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

CREATE OR REPLACE FUNCTION public.gift_ticker_add()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
begin
  -- 本課金で、演出が出た（確定した）1,000コイン以上のギフトだけ。返金になったもの・お試しはここに来ない
  if new.status = 'shown' and old.status is distinct from 'shown'
     and coalesce(new.unit_price, 0) >= 1000 and new.gift_id not like 'dress:%' then
    insert into gift_ticker (send_id, nickname, channel_id, channel_title, stream_id, gift_id, gift_name, unit_price, qty)
    select new.id, coalesce(nullif(new.nickname, ''), 'リスナー'), new.channel_id,
           (select coalesce(nullif(c.custom_title, ''), c.title) from channels c where c.id = new.channel_id),
           new.stream_id, new.gift_id,
           (select g.name from gift_catalog g where g.id = new.gift_id),
           new.unit_price, coalesce(new.qty, 1)
    on conflict (send_id) do nothing;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.payout_close(p_month date DEFAULT NULL::date)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; g numeric; rr numeric; redone int := 0;
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 30000); fee := coalesce((s->>'fee_yen')::numeric, 0); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  perform pg_advisory_xact_lock(hashtext('payout_close'));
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

-- 本番とテストの中身が同じかの確認用：この関数の指紋（md5）を表示する
select p.proname, left(md5(pg_get_functiondef(p.oid)), 6) as fingerprint from pg_proc p join pg_namespace s on s.oid = p.pronamespace
 where s.nspname = 'public' and p.proname in ('base_rate_for', 'gift_spend', 'gift_ticker_add', 'payout_close', 'creator_rate_for', 'wallet_credit', 'wallet_clawback', 'gift_refund') order by 1;

-- 振り込んだあとに取り消された分は、当面は運営が負担する（ライバーの報酬からは引かない）。2027-01-01 田岸さん決定
create or replace function public.payout_close(p_month date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare s jsonb; mn numeric; fee numeric; fpct numeric; m date; mend timestamptz; r record; pid bigint; made int := 0; carried int := 0; noacct int := 0; g numeric; rr numeric; redone int := 0; debt numeric; dids bigint[];
begin
  select value::jsonb into s from app_config where key = 'payout_settings';
  mn := coalesce((s->>'min_yen')::numeric, 1000); fee := coalesce((s->>'fee_yen')::numeric, 250); fpct := coalesce((s->>'fee_pct')::numeric, 0);
  m := coalesce(p_month, (date_trunc('month', now() at time zone 'Asia/Tokyo') - interval '1 month')::date);
  mend := (m + interval '1 month') at time zone 'Asia/Tokyo';
  -- まだ終わっていない月は締めない（手で動かすときの押し間違い防止）
  if mend > now() then return jsonb_build_object('error', 'month_not_over', 'month', m); end if;
  perform pg_advisory_xact_lock(hashtext('payout_close'));
  -- まだ払っていないギフトを「チャンネル×月」ごとに、その月の最後の割合で計算し直す（取り分 ＝ 獲得コイン数 × 割合。取り消し分は除く）
  for r in select channel_id, date_trunc('month', created_at at time zone 'Asia/Tokyo') as mon from gift_sends
            where payout_id is null and status <> 'refunded' and created_at < mend group by 1, 2 loop
    rr := creator_rate_for(r.channel_id, ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') - interval '1 second');
    update gift_sends set creator_rate = rr, creator_share = round((price - void_coins) * rr, 2), platform_share = yen - round((price - void_coins) * rr, 2)
     where channel_id = r.channel_id and payout_id is null and status <> 'refunded'
       and created_at >= (r.mon at time zone 'Asia/Tokyo') and created_at < ((r.mon + interval '1 month') at time zone 'Asia/Tokyo') and created_at < mend;
    redone := redone + 1;
  end loop;
  for r in select x.channel_id, x.gross, coalesce(c.registered, false) and coalesce(a.payouts_enabled, false) as ready
             from (select channel_id, sum(creator_share) gross from gift_sends where payout_id is null and status <> 'refunded' and created_at < mend group by channel_id) x
             left join channels c on c.id = x.channel_id left join connect_accounts a on a.channel_id = x.channel_id loop
    -- もう振り込んだあとに取り消された取引の取り分（まだ差し引いていないもの）を引く。足りない月は、引ける月まで繰り越す
    -- 2027-01-01 田岸さん：当面は運営が負担する。payout_settings の deduct_from（開始の日時）が入っていなければ、何も引かない
    select coalesce(sum(v.yen), 0), coalesce(array_agg(v.id), '{}') into debt, dids from gift_share_voids v
     where v.channel_id = r.channel_id and v.state = 'already_paid' and v.settled_payout_id is null
       and v.created_at >= coalesce((s->>'deduct_from')::timestamptz, 'infinity'::timestamptz);
    pid := null; g := floor(r.gross) - ceil(debt);
    if g < mn then carried := carried + 1; continue; end if;
    if not r.ready then noacct := noacct + 1; continue; end if;
    insert into creator_payouts(channel_id, period_month, gross, deduct, fee, net) values (r.channel_id, m, floor(r.gross), ceil(debt), fee + ceil(g * fpct), g - fee - ceil(g * fpct))
      on conflict (channel_id, period_month) do nothing returning id into pid;
    if pid is not null then
      update gift_sends set payout_id = pid where channel_id = r.channel_id and payout_id is null and status <> 'refunded' and created_at < mend;
      update gift_share_voids set settled_payout_id = pid where id = any(dids) and settled_payout_id is null;
      perform payout_recalc(pid);   -- 締めの途中で取り消しが入っても、合計が必ず合うように計算し直す
      made := made + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'month', m, 'created', made, 'carried', carried, 'no_account', noacct, 'recalculated', redone);
end $function$;

revoke all on function public.payout_close(date) from public, anon, authenticated;
grant execute on function public.payout_close(date) to service_role;

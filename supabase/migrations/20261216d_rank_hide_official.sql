-- 2026-12-16 田岸さん指示：名鑑の「今月のギフト」ランキングに、運営のVぶい【公式】チャンネルを出さない（テストで受けたギフトがあるため）
CREATE OR REPLACE FUNCTION public.gift_month_rank()
 RETURNS TABLE(channel_id text, coins bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select g.channel_id, sum(g.price)::bigint
  from gift_sends g
  where g.status <> 'refunded'
    and g.channel_id <> 'UCb1mQUGY3CHz_fGHYwBpXsQ'
    and g.created_at >= (date_trunc('month', now() at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo')
  group by g.channel_id
  having sum(g.price) > 0
$function$;

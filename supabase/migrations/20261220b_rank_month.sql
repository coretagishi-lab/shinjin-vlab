-- 2026-12-16 田岸さん：配信画面のギフトランキング「30日間」→「月間」。毎月1日（日本時間）でリセット
CREATE OR REPLACE FUNCTION public.gift_ranking(p_channel text, p_stream text, p_days integer DEFAULT 30)
 RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  with b as (select user_id, nickname, price, stream_id, created_at from gift_sends where channel_id = p_channel and status <> 'refunded'
               and created_at >= (date_trunc('month', now() at time zone 'Asia/Tokyo') at time zone 'Asia/Tokyo')),
  agg as (select b.user_id, (array_agg(nickname order by created_at desc))[1] nick,
            sum(price) filter (where stream_id = p_stream) s, sum(price) t, (select dm_key from profiles p where p.user_id = b.user_id) k from b group by b.user_id)
  select jsonb_build_object(
    'stream', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', s, 'k', k) order by s desc) from (select * from agg where s > 0 order by s desc limit 10) x), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('nick', nick, 'total', t, 'k', k) order by t desc) from (select * from agg order by t desc limit 10) y), '[]'::jsonb)) $function$;

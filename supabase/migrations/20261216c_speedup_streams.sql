-- 2026-12-16 17:15 ごろ、配信開始と定期処理が重なって読み込みが時間切れ（statement timeout）になった件の対策（適用済み）
create index if not exists streams_updated_idx on public.streams (updated_at);
create index if not exists streams_channel_start_idx on public.streams (channel_id, actual_start_at);
create or replace function public.refresh_first_streams()
returns void language plpgsql security definer set search_path to 'public' as $function$
declare ids text[];
begin
  select array_agg(distinct channel_id) into ids from public.streams where updated_at > now() - interval '2 hours' and actual_start_at is not null;
  if ids is null then return; end if;
  update public.channels c set first_stream_at = f.first_at
    from (select channel_id, min(actual_start_at) as first_at from public.streams where channel_id = any(ids) and actual_start_at is not null group by channel_id) f
   where f.channel_id = c.id and c.first_stream_at is distinct from f.first_at;
  update public.streams s set is_first_stream = (s.actual_start_at = c.first_stream_at)
    from public.channels c where c.id = s.channel_id and s.channel_id = any(ids) and s.actual_start_at is not null
     and s.is_first_stream is distinct from (s.actual_start_at = c.first_stream_at);
end $function$;
select cron.alter_job((select jobid from cron.job where jobname = 'vtuber-channel-stats-cache'), schedule := '2-59/5 * * * *');

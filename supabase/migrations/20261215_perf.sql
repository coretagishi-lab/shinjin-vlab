-- 重くならないための見直し（2026-12-15）
-- 1) 行ごとのアクセス制御で auth.uid() を毎行呼んでいたのを、1回だけ呼ぶ形に（中身の条件は同じ）
alter policy own_oshi on public.oshi using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
alter policy own_profile on public.profiles using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
alter policy "own visits add" on public.stream_visits with check (user_id = (select auth.uid()));
alter policy "own visits read" on public.stream_visits using (user_id = (select auth.uid()));
alter policy "own badges" on public.user_badges using (user_id = (select auth.uid()));
alter policy "anyone can log watch" on public.watch_log with check ((user_id is null) or (user_id = (select auth.uid())));
-- 2) 相手側から引くときに使う列に索引（メッセージ・推し・救援・コラボ申請）
create index if not exists dm_links_b_idx on public.dm_links (b);
create index if not exists dm_blocks_blocked_idx on public.dm_blocks (blocked);
create index if not exists oshi_channel_idx on public.oshi (channel_id);
create index if not exists rescue_calls_channel_idx on public.rescue_calls (channel_id);
create index if not exists collab_requests_to_channel_idx on public.collab_requests (to_channel);
create index if not exists user_badges_badge_idx on public.user_badges (badge);

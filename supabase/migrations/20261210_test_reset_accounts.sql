-- 通しテスト用：指定したアカウント（とその人が本人登録したチャンネル）を「まっさら」に戻す（2026-12-10 田岸さん指示）
--   p_dry = true（初期値）のときは数えるだけで何も消さない。運営（サーバー）だけが呼べる
create or replace function public.test_reset_accounts(p_emails text[], p_dry boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid[]; c text[]; r jsonb;
begin
  select coalesce(array_agg(id), '{}') into u from auth.users where lower(email) in (select lower(x) from unnest(p_emails) x);
  select coalesce(array_agg(id), '{}') into c from channels where owner_user_id = any(u);
  r := jsonb_build_object(
    'users', (select coalesce(jsonb_agg(email), '[]') from auth.users where id = any(u)),
    'channels', (select coalesce(jsonb_agg(title), '[]') from channels where id = any(c)),
    'gift_sends', (select count(*) from gift_sends where user_id = any(u) or channel_id = any(c)),
    'wallet_lots', (select count(*) from wallet_lots where user_id = any(u)),
    'coins', (select coalesce(sum(remaining), 0) from wallet_lots where user_id = any(u)),
    'comments', (select count(*) from vbui_comments where user_id = any(u) or channel_id = any(c)),
    'rescue_calls', (select count(*) from rescue_calls where channel_id = any(c)),
    'oshi', (select count(*) from oshi where user_id = any(u)));
  if p_dry then return r || '{"dry": true}'; end if;
  delete from gift_ticker where channel_id = any(c);
  delete from gift_sends where user_id = any(u) or channel_id = any(c);
  delete from creator_payouts where channel_id = any(c);
  delete from wallet_debts where user_id = any(u);
  delete from wallet_clawbacks where user_id = any(u);
  delete from wallet_ledger where user_id = any(u);
  delete from wallet_lots where user_id = any(u);
  delete from stripe_customers where user_id = any(u);
  delete from vbui_comments where user_id = any(u) or channel_id = any(c);
  delete from rescue_calls where channel_id = any(c);
  delete from dressup_equip where channel_id = any(c);
  delete from dressup_owned where channel_id = any(c) or from_user = any(u);
  delete from collab_requests where from_channel = any(c) or to_channel = any(c);
  delete from referrals where referred_channel_id = any(c) or referrer_channel_id = any(c);
  delete from referral_codes where channel_id = any(c);
  delete from connect_accounts where channel_id = any(c) or owner_user_id = any(u);
  delete from channel_mod where channel_id = any(c);
  delete from channel_bans where channel_id = any(c) or user_id = any(u);
  delete from overlay_status where channel_id = any(c);
  delete from overlay_keys where channel_id = any(c);
  delete from push_subs where user_id = any(u);
  update channels set owner_user_id = null, registered = false, registered_at = null, collab_open = false, collab_genres = null,
    custom_title = null, custom_bio = null, custom_icon_url = null, banner_url = null where id = any(c);
  delete from auth.users where id = any(u);   -- プロフィール・推しリストも一緒に消える。次にGoogleでログインすると新規登録になる
  return r || '{"done": true}';
end $$;
revoke all on function public.test_reset_accounts(text[], boolean) from public, anon, authenticated;

-- 2026-12-21 テスト用リセットで、初回ボーナスを受け取った記録（first_bonus_claims）も消すようにする
-- 最後に haziwoodjapan@gmail.com を1つリセットする（田岸さん依頼：初回ボーナスをもう一度試すため）
-- アカウントごと消える。もう一度Googleでログインすると、新しい人として始まる
CREATE OR REPLACE FUNCTION public.test_reset_accounts(p_emails text[], p_dry boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    'bonus_claims', (select count(*) from first_bonus_claims where user_id = any(u)),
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
  delete from first_bonus_claims where user_id = any(u);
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
  delete from auth.users where id = any(u);
  return r || '{"done": true}';
end $function$;
revoke all on function public.test_reset_accounts(text[], boolean) from public, anon, authenticated;

-- haziwoodjapan@gmail.com をリセット（結果に "done": true が出れば完了）
select public.test_reset_accounts(array['haziwoodjapan@gmail.com'], false);

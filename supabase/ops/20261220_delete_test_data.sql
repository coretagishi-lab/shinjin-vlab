-- 2026-12-16・12-20 田岸さん了承：本番から通しテストのデータだけを消す（アカウント・推し・ふつうのコメント・公式チャンネルは残す）
begin;
create temp table tu on commit drop as select id from auth.users where email in ('sinjin.vtuber.lab@gmail.com','core.tagishi@gmail.com','haziwoodjapan@gmail.com','drivers.collection.jp@gmail.com');
delete from gift_ticker where channel_id='UCb1mQUGY3CHz_fGHYwBpXsQ';
delete from gift_sends where user_id in (select id from tu) or channel_id='UCb1mQUGY3CHz_fGHYwBpXsQ';
delete from vbui_comments where kind='gift' and user_id in (select id from tu);
delete from wallet_debts where user_id in (select id from tu);
delete from wallet_clawbacks where user_id in (select id from tu);
delete from wallet_ledger where user_id in (select id from tu);
delete from wallet_lots where user_id in (select id from tu);
delete from stripe_customers where user_id in (select id from tu);
delete from creator_payouts where channel_id='UCb1mQUGY3CHz_fGHYwBpXsQ';
delete from connect_accounts where channel_id='UCb1mQUGY3CHz_fGHYwBpXsQ';
delete from referrals where referred_channel_id in ('UCb1mQUGY3CHz_fGHYwBpXsQ','UC_TEST_REFERRAL_DUMMY01') or referrer_channel_id in ('UCb1mQUGY3CHz_fGHYwBpXsQ','UC_TEST_REFERRAL_DUMMY01');
delete from referral_codes where channel_id='UC_TEST_REFERRAL_DUMMY01';
delete from channels where id='UC_TEST_REFERRAL_DUMMY01';
commit;

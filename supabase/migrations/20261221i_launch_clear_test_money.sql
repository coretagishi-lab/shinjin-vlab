-- 2026-12-21 本番の決済を始める前に、テストで入ったコイン・ギフトの記録を本番から消す（田岸さん決定・本番だけで流す）
-- いま本番にあるコイン・ギフトは、すべてテスト決済（本物のお金は動いていない）のもの
-- 消すもの：コイン（wallet_lots）・コインの出入り（wallet_ledger）・借り（wallet_debts）・取り消し（wallet_clawbacks）
--           初回ボーナスの受け取り記録（first_bonus_claims）・テスト用のStripeのお客さま番号（stripe_customers）
--           ギフトの記録（gift_sends）・上に流れる帯（gift_ticker）・払い出し（creator_payouts）
-- 残すもの：アカウント・推し・コメント・バッジなど、お金以外のもの
-- ※ テスト用データベースでは流さないこと（テストサイトのテストはそのまま続けられる）

-- 消す前の件数（確認用）
select (select count(*) from wallet_lots) as lots, (select coalesce(sum(remaining), 0) from wallet_lots) as coins_left,
  (select count(*) from gift_sends) as gift_sends, (select count(*) from creator_payouts) as payouts;

delete from gift_ticker;
delete from wallet_debts;
delete from wallet_clawbacks;
delete from wallet_ledger;
delete from gift_sends;
delete from creator_payouts;
delete from wallet_lots;
delete from first_bonus_claims;
delete from stripe_customers;

-- 確認（すべて 0 なら完了）
select (select count(*) from wallet_lots) as lots, (select count(*) from wallet_ledger) as ledger, (select count(*) from gift_sends) as gift_sends,
  (select count(*) from creator_payouts) as payouts, (select count(*) from stripe_customers) as customers, (select count(*) from first_bonus_claims) as claims;

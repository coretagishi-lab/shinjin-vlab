-- 2026-12-18〜20 本人決定：新ギフト10件の登録（最終価格）と、中ギフト15件の動画を4分の1用（5秒）に切り替え
-- 先に 20261220a_gift_prices_sizes.sql（size列）を適用してから実行する
insert into gift_catalog (id, name, price, tier, size, effect, icon, sort, active, video_url, updated_at) values
  ('rainbow',        'レインボー',           999,   'large', 'large', 'video', '🌈', 340, true, 'https://vvbuibui.com/fx/gifts/rainbow.stack.mp4?v=1', now()),
  ('chess',          'チェス',               999,   'large', 'large', 'video', '♟️', 350, true, 'https://vvbuibui.com/fx/gifts/chess.stack.mp4?v=1', now()),
  ('buki-collection','武器コレクション',     999,   'large', 'large', 'video', '🔫', 360, true, 'https://vvbuibui.com/fx/gifts/buki-collection.stack.mp4?v=1', now()),
  ('sniper',         'スナイパー',           999,   'large', 'large', 'video', '🎯', 370, true, 'https://vvbuibui.com/fx/gifts/sniper.stack.mp4?v=1', now()),
  ('sushi',          '寿司',                 999,   'large', 'large', 'video', '🍣', 380, true, 'https://vvbuibui.com/fx/gifts/sushi.stack.mp4?v=1', now()),
  ('winner',         'winner',               1500,  'large', 'large', 'video', '🏆', 410, true, 'https://vvbuibui.com/fx/gifts/winner.stack.mp4?v=1', now()),
  ('ninki-haishin',  '人気配信',             1500,  'large', 'large', 'video', '📈', 420, true, 'https://vvbuibui.com/fx/gifts/ninki-haishin.stack.mp4?v=1', now()),
  ('wine-kanpai',    'ワインで乾杯',         1500,  'large', 'large', 'video', '🍷', 430, true, 'https://vvbuibui.com/fx/gifts/wine-kanpai.stack.mp4?v=1', now()),
  ('galaxy-rocket',  'ギャラクシーロケット', 8500,  'large', 'large', 'video', '🚀', 550, true, 'https://vvbuibui.com/fx/gifts/galaxy-rocket.stack.mp4?v=1', now()),
  ('special-cake',   'スペシャルケーキ',     12000, 'large', 'xl',    'video', '🍰', 700, true, 'https://vvbuibui.com/fx/gifts/special-cake.stack.mp4?v=1', now())
on conflict (id) do update set name=excluded.name, price=excluded.price, tier=excluded.tier, size=excluded.size, effect=excluded.effect, icon=excluded.icon, sort=excluded.sort, active=excluded.active, video_url=excluded.video_url, updated_at=now();
update gift_catalog set video_url = 'https://vvbuibui.com/fx/gifts/' || id || '.q.stack.mp4?v=1', effect = 'video', updated_at = now()
  where id in ('macaron-tower','moon-mobile','rainbow-bridge','thunder-spark','star','blue-butterfly','ferris-wheel','goldfish','nap-cat','penguin','teapot','aurora','merry-go-round','moon-swing','rose-bouquet');

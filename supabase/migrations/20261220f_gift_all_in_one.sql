-- 2026-12-20 ギフトまわりの一括SQL（価格並び替え a → 新ギフト登録・中ギフト動画 c → ギフト一新 e の順）
-- c は新ギフトのアイコンを仮の絵文字で入れるため、e より後に c だけ流すとアイコンが絵文字に戻る（ふわの校閲で判明）。
-- この1本を上から全部流せば、必ず e が最後になる。何回流しても同じ結果になる（追加はすべて「あれば上書き」）。
-- 本番では 2026-12-20 に a→c→e の順で実行済み（47件すべて新しいアイコンに切り替わっていることを確認済み）。
begin;

-- ===== a：価格の並び替え・大きさの分類 =====
-- 2026-12-18 14:50 本人決定：ギフト全47件の価格並び替え／14:53 小・中・大・特大の棲み分け
-- size＝運営側の分類（小<380・中380〜900・大900超〜9,998・特大9,999以上）。tier（演出の出し方）はこれまで通り使う
alter table gift_catalog add column if not exists size text;
update gift_catalog g set price = v.p, sort = v.s, updated_at = now() from (values
  ('clap',10,10),('heart',10,20),
  ('black-feather',50,30),('heart-balloon',50,40),('lame-ribbon',50,50),
  ('cupcake',100,60),('star-wand',100,70),('teacup',100,80),('blue-flame',100,90),
  ('bubbles',200,120),('flower-crown',200,130),('heart-shower',200,140),('sakura',200,150),('star-fall',200,160),
  ('ribbon',270,170),('bouquet',270,180),
  ('macaron-tower',380,190),('moon-mobile',380,200),('rainbow-bridge',380,210),('thunder-spark',380,220),
  ('star',600,230),
  ('blue-butterfly',680,240),('ferris-wheel',680,250),
  ('goldfish',730,260),('nap-cat',730,270),('penguin',730,280),('teapot',730,290),
  ('aurora',860,300),('merry-go-round',860,310),
  ('moon-swing',900,320),('rose-bouquet',900,330),
  ('catfamily',1230,400),('cake',2100,500),('meteor',9999,600),('unicorn',21000,800),('galaxy',38000,900),('castle',54000,950)
) as v(id,p,s) where g.id = v.id;
update gift_catalog set size = case when price < 380 then 'small' when price <= 900 then 'mid' when price < 9999 then 'large' else 'xl' end;

-- ===== c：新ギフト10件の登録・中ギフト15件の動画切り替え =====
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

-- ===== e：ギフト一新（アイコン47件・絵文字風の素材5件・4分の1の3DCG 11件） =====
-- 2026-12-20 ギフト一新（ふわ制作・本人確定）
-- ・アイコン全47件：価格帯で豪華さに差をつけた版（fx/gifts/icons/<id>.png）
-- ・拍手〜ラメリボン（10〜50コイン）5件：絵文字風の素材（fx/gifts/materials/<id>.png）を今までと同じ出方で（effect = material）
-- ・いちごカップケーキ〜花束（100〜270コイン）11件：3DCGエフェクトを画面の4分の1で（effect = video_q、動画は fx/gifts/<id>.r.stack.mp4）
-- ・ポチ袋は対象外
update gift_catalog set icon = 'https://vvbuibui.com/fx/gifts/icons/' || id || '.png?v=1', updated_at = now()
  where id in ('aurora','black-feather','blue-butterfly','blue-flame','bouquet','bubbles','buki-collection','cake','castle','catfamily','chess','clap','cupcake','ferris-wheel','flower-crown','galaxy','galaxy-rocket','goldfish','heart','heart-balloon','heart-shower','lame-ribbon','macaron-tower','merry-go-round','meteor','moon-mobile','moon-swing','nap-cat','ninki-haishin','penguin','rainbow','rainbow-bridge','ribbon','rose-bouquet','sakura','sniper','special-cake','star','star-fall','star-wand','sushi','teacup','teapot','thunder-spark','unicorn','wine-kanpai','winner');
update gift_catalog set effect = 'material', updated_at = now()
  where id in ('clap','heart','black-feather','heart-balloon','lame-ribbon');
update gift_catalog set effect = 'video_q', video_url = 'https://vvbuibui.com/fx/gifts/' || id || '.r.stack.mp4?v=1', updated_at = now()
  where id in ('cupcake','star-wand','teacup','blue-flame','bubbles','flower-crown','heart-shower','sakura','star-fall','ribbon','bouquet');

commit;

-- ===== 確認（実行後にこの結果が1行出ます。全部そろっていれば ok が true） =====
select count(*) as 件数,
  count(*) filter (where icon like 'https://vvbuibui.com/fx/gifts/icons/%') as 新アイコン,
  count(*) filter (where effect = 'material') as 絵文字風の素材,
  count(*) filter (where effect = 'video_q') as 四分の一の動画,
  (count(*) = 47 and count(*) filter (where icon like 'https://vvbuibui.com/fx/gifts/icons/%') = 47
    and count(*) filter (where effect = 'material') = 5 and count(*) filter (where effect = 'video_q') = 11) as ok,
  string_agg(id, ', ') filter (where icon not like 'https://vvbuibui.com/fx/gifts/icons/%') as まだ絵文字のギフト
from gift_catalog where active;

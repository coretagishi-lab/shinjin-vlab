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

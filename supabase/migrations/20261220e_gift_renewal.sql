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
select id, name, price, effect, right(icon, 30) as icon, right(coalesce(video_url, ''), 30) as video from gift_catalog where active order by sort;

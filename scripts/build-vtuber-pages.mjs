// Vぶいに本人登録したVTuberの「検索に出るページ」を作る（2026-12-12 田岸さん）
//   ・VTuberの名前でネット検索したとき、Vぶいのページも出るようにするため
//   ・1人1ページ：https://vvbuibui.com/v/<チャンネルID>/
//   ・sitemap.xml の印（vtubers:start〜end）のあいだも作り直す
//   ・登録をやめた人のページは消す（このスクリプトが作ったページだけ）
// GitHub Actions（.github/workflows/vtuber-pages.yml）が1時間ごとに動かす。手元では DATA_FILE=データ.json で試せる
import fs from "node:fs";
import path from "node:path";

const SB_URL = "https://sgmzyhvhwbqyudayboes.supabase.co";
const SB_KEY = "sb_publishable_igtK18JrLPQCoKbF0U03Gg_o8fKrApc"; // 公開用のキー（index.html と同じ）
const SITE = "https://vvbuibui.com";
const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const OUT = path.join(ROOT, "v");
const MARK = "<!-- このページは scripts/build-vtuber-pages.mjs が自動で作っています -->";

async function get(q) {
  const r = await fetch(`${SB_URL}/rest/v1/${q}`, { headers: { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}` } });
  if (!r.ok) throw new Error(`${q} ${r.status} ${await r.text()}`);
  return r.json();
}
async function load() {
  if (process.env.DATA_FILE) return JSON.parse(fs.readFileSync(process.env.DATA_FILE, "utf8"));
  const cols = "id,title,custom_title,handle,description,custom_bio,thumbnail_url,custom_icon_url,banner_url,subscriber_count,subscriber_hidden,first_stream_at,channel_created_at,x_url,x_handle,collab_open,collab_genres,registered_at,updated_at,status";
  const channels = await get(`channels?select=${cols}&registered=is.true&owner_user_id=not.is.null&status=eq.active&order=registered_at.asc`);
  let streams = [];
  if (channels.length) {
    const ids = channels.map((c) => `"${c.id}"`).join(",");
    streams = await get(`streams?select=id,channel_id,title,status,actual_start_at,scheduled_start_at&channel_id=in.(${encodeURIComponent(ids)})&status=in.(live,ended,upcoming)&order=actual_start_at.desc.nullslast&limit=${channels.length * 20}`);
  }
  return { channels, streams };
}

const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const oneLine = (s, n) => { const t = String(s ?? "").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n - 1) + "…" : t; };
const ymd = (d) => { if (!d) return ""; const t = new Date(Date.parse(d) + 9 * 3600e3); return `${t.getUTCFullYear()}年${t.getUTCMonth() + 1}月${t.getUTCDate()}日`; };
const safeUrl = (u) => (/^https:\/\/[^\s"'<>]+$/.test(String(u || "")) ? u : null);
const validId = (id) => /^UC[A-Za-z0-9_-]{22}$/.test(id);

function xUrl(c) {
  if (safeUrl(c.x_url)) return c.x_url;
  const h = String(c.x_handle || "").replace(/^@/, "");
  return /^[A-Za-z0-9_]{1,15}$/.test(h) ? `https://x.com/${h}` : null;
}

function page(c, streams) {
  const name = c.custom_title || c.title || "VTuber";
  const bio = c.custom_bio || c.description || "";
  const icon = safeUrl(c.custom_icon_url) || safeUrl(c.thumbnail_url);
  const h = String(c.handle || "").replace(/^@/, "").trim();
  const yt = h && !/[\s"'<>\/?#]/.test(h) ? `https://www.youtube.com/@${encodeURIComponent(h)}` : `https://www.youtube.com/channel/${c.id}`;
  const x = xUrl(c);
  const url = `${SITE}/v/${c.id}/`;
  const app = `${SITE}/?c=${encodeURIComponent(c.id)}`;
  const genres = (c.collab_genres || []).filter(Boolean).slice(0, 8);
  const debut = c.first_stream_at || c.channel_created_at;
  const subs = !c.subscriber_hidden && c.subscriber_count != null ? Number(c.subscriber_count) : null;
  const desc = oneLine(`${name}（VTuber）のプロフィール。${bio ? oneLine(bio, 90) + " " : ""}配信中のお知らせ・救援・ギフトはVぶいで。`, 140);
  const recent = streams.filter((s) => s.title).slice(0, 5);
  const ld = {
    "@context": "https://schema.org",
    "@type": "ProfilePage",
    url,
    name: `${name}｜Vぶい`,
    dateModified: c.updated_at || undefined,
    mainEntity: { "@type": "Person", name, ...(c.handle ? { alternateName: c.handle } : {}), ...(icon ? { image: icon } : {}), ...(bio ? { description: oneLine(bio, 300) } : {}), url, sameAs: [yt, x].filter(Boolean) },
    isPartOf: { "@type": "WebSite", name: "Vぶい", url: `${SITE}/` },
  };
  return `<!doctype html>
${MARK}
<html lang="ja">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${esc(name)}（VTuber）｜Vぶい</title>
<link rel="canonical" href="${esc(url)}">
<meta name="description" content="${esc(desc)}">
<meta property="og:type" content="profile">
<meta property="og:site_name" content="Vぶい">
<meta property="og:title" content="${esc(name)}（VTuber）｜Vぶい">
<meta property="og:description" content="${esc(desc)}">
<meta property="og:url" content="${esc(url)}">
${icon ? `<meta property="og:image" content="${esc(icon)}">\n` : ""}<meta name="twitter:card" content="summary">
<link rel="icon" href="/icon-192.png">
<script type="application/ld+json">${JSON.stringify(ld).replace(/</g, "\\u003c")}</script>
<style>
:root{--bg:#F5F5F8;--surface:#fff;--ink:#1D1A2B;--muted:#6B6880;--line:#E4E2EC;--accent:#ff5fa8;--link:#C2410C;color-scheme:light}
@media (prefers-color-scheme:dark){:root{--bg:#0F0E15;--surface:#1A1824;--ink:#F1EFF7;--muted:#9C98AE;--line:#2C2939;--link:#FFC24A;color-scheme:dark}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.8 "Hiragino Sans","Noto Sans JP",system-ui,sans-serif;-webkit-text-size-adjust:100%}
main{max-width:640px;margin:0 auto;padding-block:20px 64px;padding-left:max(16px,env(safe-area-inset-left,0px));padding-right:max(16px,env(safe-area-inset-right,0px))}
header{margin-bottom:16px}header img{height:34px;width:auto}
.pf{background:var(--surface);border:1px solid var(--line);border-radius:18px;padding:20px;text-align:center}
.av{display:block;margin:0 auto;width:112px;height:112px;border-radius:50%;object-fit:cover;border:3px solid var(--accent);background:var(--line)}
h1{font-size:23px;line-height:1.4;margin:10px 0 2px;overflow-wrap:anywhere}
.sub{color:var(--muted);font-size:13px;margin:0 0 12px}
.stats{display:flex;justify-content:center;gap:18px;flex-wrap:wrap;font-size:13px;color:var(--muted);margin:0 0 12px}.stats b{color:var(--ink);font-size:16px;display:block}
.bio{text-align:left;white-space:pre-wrap;overflow-wrap:anywhere;margin:0 0 12px}
.tags{display:flex;gap:6px;flex-wrap:wrap;justify-content:center;margin:0 0 14px;padding:0;list-style:none}.tags li{background:var(--bg);border:1px solid var(--line);border-radius:999px;padding:2px 10px;font-size:12.5px;margin:0}
.cta{display:block;background:var(--accent);color:#fff;font-weight:800;text-decoration:none;border-radius:999px;padding:13px 16px;margin:6px 0}
.links{display:flex;gap:8px;justify-content:center;flex-wrap:wrap}.links a{color:var(--ink);border:1px solid var(--line);border-radius:999px;padding:7px 14px;text-decoration:none;font-size:13.5px;font-weight:700}
h2{font-size:16px;margin:24px 0 8px}
.st{list-style:none;padding:0;margin:0}.st li{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:10px 12px;margin:0 0 8px;font-size:14px;overflow-wrap:anywhere}.st time{display:block;color:var(--muted);font-size:12px}
.about{color:var(--muted);font-size:13px;margin-top:24px}
a{color:var(--link)}
footer{margin-top:28px;color:var(--muted);font-size:12.5px;display:flex;gap:14px;flex-wrap:wrap}
</style>
</head>
<body>
<main>
<header><a href="/"><img src="/logo.png" alt="Vぶい（Vブイ・VV）"></a></header>
<article class="pf">
${icon ? `<img class="av" src="${esc(icon)}" alt="${esc(name)}のアイコン" width="112" height="112">` : ""}
<h1>${esc(name)}</h1>
<p class="sub">VTuber${c.handle ? `・${esc(c.handle.startsWith("@") ? c.handle : "@" + c.handle)}` : ""}・Vぶい本人登録済み</p>
<div class="stats">${subs != null ? `<span><b>${subs.toLocaleString("ja-JP")}人</b>チャンネル登録者</span>` : ""}${debut ? `<span><b>${ymd(debut)}</b>${c.first_stream_at ? "初配信" : "チャンネル開設"}</span>` : ""}</div>
${bio ? `<p class="bio">${esc(oneLine(bio, 600))}</p>` : ""}
${genres.length ? `<ul class="tags">${genres.map((g) => `<li>${esc(g)}</li>`).join("")}</ul>` : ""}
<a class="cta" href="${esc(app)}">Vぶいで${esc(name)}を応援する</a>
<div class="links"><a href="${esc(yt)}" rel="noopener">YouTube</a>${x ? `<a href="${esc(x)}" rel="noopener">X</a>` : ""}</div>
</article>
${recent.length ? `<h2>最近の配信</h2><ul class="st">${recent.map((s) => `<li><time>${ymd(s.actual_start_at || s.scheduled_start_at)}${s.status === "live" ? "・配信中" : s.status === "upcoming" ? "・配信予定" : ""}</time><a href="https://www.youtube.com/watch?v=${encodeURIComponent(s.id)}" rel="noopener">${esc(s.title)}</a></li>`).join("")}</ul>` : ""}
<p class="about">Vぶい（Vブイ・VV）は、デビューしたての新人VTuberを見つけて応援できる場所です。配信中のお知らせ・救援・ギフトで${esc(name)}を応援できます。</p>
<footer><a href="/">Vぶいのトップ</a><a href="/for-listener.html">Vぶいの楽しみ方</a><a href="/for-vtuber.html">VTuberのかたへ</a></footer>
</main>
</body>
</html>
`;
}

const { channels, streams } = await load();
// Vぶい公式（運営のテスト用チャンネル）は作らない：「Vブイ」で検索したときにトップページと取り合わないように（2026-12-14）
const SKIP = new Set(["UCb1mQUGY3CHz_fGHYwBpXsQ"]);
const list = channels.filter((c) => validId(c.id) && !SKIP.has(c.id));
fs.mkdirSync(OUT, { recursive: true });
const keep = new Set();
for (const c of list) {
  const dir = path.join(OUT, c.id); fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "index.html"), page(c, streams.filter((s) => s.channel_id === c.id)));
  keep.add(c.id);
}
// 登録をやめた人のページを消す（このスクリプトが作ったものだけ）
for (const d of fs.readdirSync(OUT)) {
  const f = path.join(OUT, d, "index.html");
  if (!keep.has(d) && fs.existsSync(f) && fs.readFileSync(f, "utf8").includes(MARK)) fs.rmSync(path.join(OUT, d), { recursive: true });
}
// sitemap.xml の印のあいだを作り直す
const smPath = path.join(ROOT, "sitemap.xml");
let sm = fs.readFileSync(smPath, "utf8");
const S = "  <!-- vtubers:start -->", E = "  <!-- vtubers:end -->";
if (!sm.includes(S)) sm = sm.replace("</urlset>", `${S}\n${E}\n</urlset>`);
const rows = list.map((c) => `  <url><loc>${SITE}/v/${c.id}/</loc>${c.updated_at ? `<lastmod>${String(c.updated_at).slice(0, 10)}</lastmod>` : ""}<changefreq>daily</changefreq><priority>0.8</priority></url>`).join("\n");
sm = sm.replace(new RegExp(`${S}[\\s\\S]*?${E}`), `${S}\n${rows ? rows + "\n" : ""}${E}`);
fs.writeFileSync(smPath, sm);
console.log(`VTuberのページ ${list.length}件`);

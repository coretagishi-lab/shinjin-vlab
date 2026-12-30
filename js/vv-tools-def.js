// 配信の道具の定義と描き方。OBSに入れる画面（tools.html）と、マイ画面の設定（js/vv-tools.js）の両方で使う（2026-12-31）
window.VVT = (() => {
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const DOW = ["月", "火", "水", "木", "金", "土", "日"];
  const COLORS = {
    sakura: { l: "さくら", bg: "#FFF7FA", head: "#E4508A", on: "#FFFFFF", ink: "#4A2436", sub: "#8F6076", line: "#F6D3E0", now: "#FFE0EC" },
    sora: { l: "そら", bg: "#F5FBFF", head: "#2479BE", on: "#FFFFFF", ink: "#17354D", sub: "#55758D", line: "#CFE5F4", now: "#DCF0FF" },
    milk: { l: "ミルク", bg: "#FFFCF3", head: "#7A5136", on: "#FFFFFF", ink: "#46301F", sub: "#806A58", line: "#EBDFCB", now: "#FBEBCB" },
    yoru: { l: "よる", bg: "#1D1B31", head: "#F5C84B", on: "#2A2208", ink: "#F6F3FF", sub: "#B5AFD0", line: "#393557", now: "#3A3462" },
  };
  // 日本時間の「今日」と、その週の月曜日
  const jst = (t = Date.now()) => new Date(t + 9 * 3600e3);
  function week(next) {
    const n = jst(), dow = (n.getUTCDay() + 6) % 7, mon = Date.UTC(n.getUTCFullYear(), n.getUTCMonth(), n.getUTCDate() - dow + (next ? 7 : 0));
    return { today: next ? -1 : dow, days: DOW.map((d, i) => { const x = new Date(mon + i * 864e5); return { d, md: `${x.getUTCMonth() + 1}/${x.getUTCDate()}` }; }) };
  }
  const mmss = (s) => { s = Math.max(0, Math.ceil(s)); const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60); return (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(s % 60).padStart(2, "0"); };
  const lines = (s, n) => String(s || "").split("\n").map((x) => x.trim()).filter(Boolean).slice(0, n);

  // w・h＝OBSに入れるときの大きさ（1920×1080の画面が基準）／pos＝最初に置く場所
  const TOOLS = {
    week: {
      name: "週間予定表", w: 640, h: 588, pos: [60, 246],
      short: "1週間の配信予定を画面に出せます。",
      about: ["今日の予定に自動で色がつきます。日付も毎週自動で変わります。", "Xにそのまま貼れる予定表の画像も作れます。"],
      def: { on: true, color: "sakura", title: "今週の配信予定", days: DOW.map(() => ({ t: "", x: "" })), next: false, mark: true },
      sample: { days: [{ t: "21:00", x: "雑談" }, { t: "", x: "" }, { t: "21:00", x: "ゲーム実況" }, { t: "", x: "" }, { t: "22:00", x: "歌枠" }, { t: "20:00", x: "初見さん歓迎の雑談" }, { t: "", x: "" }] },
      html(c) { const w = week(c.next);
        return `<div class="vt-box"><div class="vt-h">${esc(c.title)}</div><div class="vt-wk">${w.days.map((d, i) => { const r = c.days?.[i] || {}, off = !r.x && !r.t;
          return `<div class="vt-d${i === w.today ? " now" : ""}${off ? " off" : ""}"><b>${d.d}</b><i>${d.md}</i><em>${esc(r.t)}</em><span>${off ? "おやすみ" : esc(r.x)}</span></div>`; }).join("")}</div></div>`; },
    },
    timer: {
      name: "カウントダウン", w: 560, h: 236, pos: [680, 780],
      short: "配信開始までの残り時間を出せます。",
      about: ["待機画面に置いて使います。分数を決めて「スタート」を押すだけです。", "0になると、決めた文に変わります。"],
      def: { on: true, color: "sakura", title: "配信開始まで", min: 10, end: "まもなく始まります", end_at: null },
      sample: {},
      html(c, now) { const s = c.end_at ? (c.end_at - now) / 1000 : c.min * 60, done = c.end_at && s <= 0;
        return `<div class="vt-box vt-tm"><div class="vt-h">${esc(c.title)}</div><div class="vt-n${done ? " done" : ""}">${done ? esc(c.end) : mmss(s)}</div></div>`; },
    },
    menu: {
      name: "今日のお品書き", w: 520, h: 0, pos: [1340, 60],
      short: "今日やることを並べて、今どこかを見せられます。",
      about: ["途中から来た人にも、今なにをしているかが伝わります。", "「次へ」はスマホからも押せます。"],
      def: { on: true, color: "sakura", title: "今日のお品書き", items: "あいさつ\n雑談\nゲーム\nお知らせ", idx: 0 },
      sample: { idx: 1 },
      size: (c) => ({ w: 520, h: 92 + Math.max(1, lines(c.items, 8).length) * 62 + 12 }), maxh: 600,
      html(c) { return `<div class="vt-box"><div class="vt-h">${esc(c.title)}</div><div class="vt-mn">${lines(c.items, 8).map((x, i) => `<div class="${i < c.idx ? "past" : i === +c.idx ? "now" : ""}"><b>${i + 1}</b><span>${esc(x)}</span></div>`).join("")}</div></div>`; },
    },
    telop: {
      name: "お知らせの帯", w: 1160, h: 84, pos: [380, 964],
      short: "お知らせを順番に切り替えて出せます。",
      about: ["1行に1つずつ書くと、上から順番に出ます。", "XのIDや、チャンネル登録のお願いに使えます。"],
      def: { on: true, color: "sakura", label: "お知らせ", items: "チャンネル登録してもらえると、とてもうれしいです\nコメントは全部読んでいます。気軽に話しかけてください", sec: 8 },
      sample: {},
      html(c, now) { const L = lines(c.items, 6), i = L.length ? Math.floor(now / 1000 / Math.max(3, +c.sec || 8)) % L.length : 0;
        return `<div class="vt-tl"><b>${esc(c.label)}</b><span data-i="${i}">${esc(L[i] || "")}</span></div>`; },
    },
  };
  const norm = (id, cfg) => { const c = { ...TOOLS[id].def, ...(cfg || {}) }; if (!COLORS[c.color]) c.color = "sakura"; return c; };
  const sizeOf = (id, c) => (TOOLS[id].size ? TOOLS[id].size(c) : { w: TOOLS[id].w, h: TOOLS[id].h });
  const obsSize = (id) => ({ w: TOOLS[id].w, h: TOOLS[id].maxh || TOOLS[id].h });
  const FONT = `"Zen Maru Gothic","Hiragino Maru Gothic ProN","Hiragino Sans","Yu Gothic",sans-serif`;
  const CSS = `
.vt{text-align:left;font-family:${FONT};color:var(--ink);line-height:1.35;box-sizing:border-box;transition:opacity .4s}
.vt *{box-sizing:border-box;font-style:normal}
.vt.hide{opacity:0}
.vt-box{height:100%;background:var(--bg);border:3px solid var(--head);border-radius:22px;overflow:hidden;display:flex;flex-direction:column}
.vt-h{background:var(--head);color:var(--on);font-weight:900;font-size:30px;padding:15px 24px 17px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;flex:none}
.vt-wk{flex:1;display:grid;grid-template-rows:repeat(7,1fr)}
.vt-d{display:grid;grid-template-columns:34px 66px 82px minmax(0,1fr);align-items:center;gap:8px;padding:0 22px;border-top:2px solid var(--line);font-size:26px}
.vt-d:first-child{border-top:0}
.vt-d b{font-weight:900}.vt-d i{font-size:21px;color:var(--sub);font-weight:500}.vt-d em{font-weight:700;font-variant-numeric:tabular-nums;font-size:24px}
.vt-d span,.vt-mn span{font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.vt-d.off em,.vt-d.off span{color:var(--sub);font-weight:500;font-size:22px}
.vt-d.now,.vt-mn .now{background:var(--now)}
.vt-tm{text-align:center}.vt-tm .vt-h{padding:10px 24px 12px;font-size:28px}
.vt-n{flex:1;display:grid;place-items:center;font-weight:900;font-size:112px;line-height:1;font-variant-numeric:tabular-nums;padding:0 20px 8px}
.vt-n.done{font-size:46px}
.vt-mn{flex:1;padding:6px 0}
.vt-mn div{display:flex;align-items:center;gap:16px;height:62px;padding:0 22px;font-size:27px}
.vt-mn b{flex:none;width:36px;height:36px;border-radius:50%;display:grid;place-items:center;font-size:20px;font-weight:900;border:2.5px solid var(--head);color:var(--ink)}
.vt-mn .now b{background:var(--head);color:var(--on)}
.vt-mn .past{color:var(--sub)}.vt-mn .past span{text-decoration:line-through;font-weight:500}.vt-mn .past b{border-color:var(--line);color:var(--sub)}
.vt-tl{height:100%;display:flex;align-items:stretch;background:var(--bg);border:3px solid var(--head);border-radius:18px;overflow:hidden}
.vt-tl b{flex:none;display:grid;place-items:center;background:var(--head);color:var(--on);font-weight:900;font-size:27px;padding:0 26px}
.vt-tl span{flex:1;min-width:0;display:block;line-height:76px;font-size:29px;font-weight:700;padding:0 26px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.vt-tl span.in{animation:vtin .45s ease both}
@keyframes vtin{from{opacity:0;transform:translateY(16px)}to{opacity:1;transform:none}}
@media (prefers-reduced-motion:reduce){.vt-tl span.in{animation:none}}`;
  function addCss() { if (document.getElementById("vtcss")) return; const s = document.createElement("style"); s.id = "vtcss"; s.textContent = CSS; document.head.appendChild(s);
    const l = document.createElement("link"); l.rel = "stylesheet"; l.href = "https://fonts.googleapis.com/css2?family=Zen+Maru+Gothic:wght@500;700;900&display=swap"; document.head.appendChild(l); }
  // el の中に描く。width を渡すと、その幅に縮めて描く
  function draw(el, id, cfg, { width, now = Date.now() } = {}) {
    const c = norm(id, cfg), z = sizeOf(id, c), p = COLORS[c.color], h = TOOLS[id].html(c, now);
    let r = el.firstElementChild; if (!r || !r.classList.contains("vt")) { el.innerHTML = `<div class="vt"></div>`; r = el.firstElementChild; }
    const k = width ? width / z.w : 1;
    r.style.cssText = `--bg:${p.bg};--head:${p.head};--on:${p.on};--ink:${p.ink};--sub:${p.sub};--line:${p.line};--now:${p.now};width:${z.w}px;height:${z.h}px;transform-origin:0 0;transform:scale(${k})`;
    if (width) { el.style.width = width + "px"; el.style.height = Math.ceil(z.h * k) + "px"; }
    if (r._h !== h) { const old = r.querySelector("[data-i]")?.dataset.i; r.innerHTML = h; r._h = h; const s = r.querySelector("[data-i]"); if (s && old !== undefined && old !== s.dataset.i) s.classList.add("in"); }
    r.classList.toggle("hide", c.on === false && !width);
  }
  return { TOOLS, COLORS, DOW, FONT, norm, sizeOf, obsSize, week, lines, addCss, draw, esc };
})();

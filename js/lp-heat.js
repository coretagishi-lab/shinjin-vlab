// LPのヒートマップ（2026-12-31 田岸さん依頼）：どこを押したか・どこを長く見たか・どこまで見たかを記録する
//   ・位置は「区画（header / .hero / section / footer）の何番目の、横・縦の何‰か」で持つ。画面の幅がちがっても重ねられる
//   ・名前や入力した文字は取らない。1回の送信は1つの events（kind=lp_heat）。meta は1,500バイトまでなので文字列に詰める
//   ・運営レポート（vv-hq）は ?heat=1 で LP を枠の中に開き、ここから区画の位置を受け取って重ねる（そのときは何も記録しない）
//   ・区画の並びが変わると ver が変わり、前の記録とは混ざらない
(() => {
  const N = 6;   // 1区画を縦に何等分して「見た時間」を数えるか（hq_heat と vv-hq も同じ数）
  const blocks = [...document.querySelectorAll("header, .hero, section, footer")].filter((b) => !b.parentElement.closest("header, .hero, section, footer"));
  let hash = 5381; for (const c of blocks.map((b) => b.tagName + "." + b.className).join("|")) hash = ((hash * 33) ^ c.charCodeAt(0)) >>> 0;
  const ver = hash.toString(36);

  if (new URLSearchParams(location.search).has("heat")) {   // 運営レポートの下敷き
    if (window.parent === window) return;
    const st = document.createElement("style"); st.textContent = "html,body{overflow:hidden!important}.dock{display:none!important}*{animation:none!important;transition:none!important}"; document.head.append(st);
    const tell = () => parent.postMessage({ lpHeat: 1, ver, n: N, h: Math.ceil(document.body.getBoundingClientRect().height), blocks: blocks.map((b) => { const r = b.getBoundingClientRect(); return { x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height, t: (b.querySelector("h1,h2,h3")?.textContent || (b.tagName === "HEADER" ? "いちばん上のロゴ" : b.tagName === "FOOTER" ? "いちばん下のリンク" : "")).replace(/\s+/g, " ").trim().slice(0, 40) }; }) }, "*");
    tell(); addEventListener("load", tell); document.fonts?.ready.then(tell); new ResizeObserver(tell).observe(document.body);
    return;
  }

  const o = window.LPH; if (!o) return;   // 記録しない場所（vvbuibui.com 以外）では動かない
  let taps = [], total = 0, reach = 0, last = Date.now(), sent = false;
  let t = new Array(blocks.length * N).fill(0);
  const lay = innerWidth >= 900 ? "pc" : "sp";
  const alive = () => { last = Date.now(); };
  ["scroll", "pointerdown", "pointermove", "keydown"].forEach((k) => addEventListener(k, alive, { passive: true }));
  const look = (count) => {
    if (document.visibilityState !== "visible") return;
    const active = count && Date.now() - last < 60e3;   // 1分なにもしていなければ、開きっぱなしとみなして数えない
    blocks.forEach((b, i) => { const r = b.getBoundingClientRect(); if (r.height < 1) return;
      for (let s = 0; s < N; s++) { const top = r.top + (r.height * s) / N, mid = top + r.height / N / 2;
        if (top < innerHeight) reach = Math.max(reach, i * N + s);
        if (active && mid >= 0 && mid <= innerHeight) t[i * N + s]++; } });
  };
  look(false); setInterval(() => look(true), 1000);
  let wait = 0; addEventListener("scroll", () => { if (!wait) wait = setTimeout(() => { wait = 0; look(false); }, 150); }, { passive: true });
  addEventListener("click", (e) => {
    if (!e.isTrusted || total >= 120 || (!e.clientX && !e.clientY)) return;
    const i = blocks.findIndex((b) => b.contains(e.target)); if (i < 0) return;
    const r = blocks[i].getBoundingClientRect(), p = (v) => Math.max(0, Math.min(1000, Math.round(v * 1000)));
    total++; taps.push(`${i},${p((e.clientX - r.left) / r.width)},${p((e.clientY - r.top) / r.height)};`); if (taps.length >= 40) flush();
  }, true);
  function flush() {
    if (sent && !taps.length && !t.some(Boolean)) return;
    o.log("lp_heat", { p: o.p, ver, lay, taps: taps.join(""), t: t.map((x) => Math.min(x, 999)).join(","), r: reach });
    sent = true; taps = []; t = t.map(() => 0);
  }
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") flush(); });
  addEventListener("pagehide", flush);
})();

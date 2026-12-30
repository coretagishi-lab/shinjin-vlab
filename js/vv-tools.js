// 「配信の道具」の小さい別ウィンドウ（tools-window.html）の中身（2026-12-31 田岸さん。いまはテストサイトだけ）
//  上：OBSに入っている道具（配信中の操作は、開いてすぐ押せる）／下：追加できる道具
window.VVTools = (() => {
  const { TOOLS, COLORS, DOW, esc } = VVT, MAIN = "Vぶい（コメント・演出）", srcName = (id) => "Vぶい：" + TOOLS[id].name;
  let X = null, ROOT = null, DATA = {}, skew = 0, loadedFor = null, openId = null, saveT = 0, failed = false;
  const rpc = async (fn, body) => { const r = await fetch(`${X.SB_URL}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: X.SB_KEY, "Content-Type": "application/json" }, body: JSON.stringify(body) }); const d = await r.json(); if (!r.ok || d?.error) throw new Error(d?.error || d?.message || r.status); return d; };
  const now = () => Date.now() + skew;
  const cfgOf = (id) => VVT.norm(id, DATA[id]?.cfg), inObs = (id) => { const s = DATA[id]?.seen_at; return !!s && now() - Date.parse(s) < 150e3; };
  const shown = (id) => (DATA[id] ? cfgOf(id) : VVT.norm(id, TOOLS[id].sample));
  const $$ = (s, e = document) => [...e.querySelectorAll(s)];

  const CSS = `
.vtl>p{margin:6px 0 0;font-size:12.5px;color:var(--muted);line-height:1.6}
.vtl h2{font-size:13px;margin:16px 0 8px;color:var(--muted)}
.vtl-c{background:var(--surface);border:1px solid var(--line);border-radius:14px;padding:10px;margin-bottom:8px;display:grid;grid-template-columns:104px minmax(0,1fr);gap:4px 12px;align-items:center}
.vtl-s{height:78px;background:#4B5A78;border-radius:9px;display:grid;place-items:center;overflow:hidden;border:0;padding:0;width:100%;cursor:pointer}
.vtl-b b{font-size:14.5px}.vtl-b p{margin:2px 0 0;font-size:12.5px;line-height:1.5;color:var(--muted)}
.vtl-r{display:flex;gap:8px;grid-column:1/-1;margin-top:4px}
.vtl button.v{flex:1;min-height:44px;border-radius:12px;border:1.5px solid var(--line);background:var(--surface);color:var(--ink);font:inherit;font-weight:700;font-size:13px;cursor:pointer;padding:6px 8px}
.vtd button.v{min-height:44px;border-radius:12px;border:1.5px solid var(--line);background:var(--surface);color:var(--ink);font:inherit;font-weight:700;font-size:13.5px;cursor:pointer;padding:8px 14px}
.vtl button.v.p,.vtd button.v.p{background:var(--accent);border-color:var(--accent);color:var(--accent-ink)}
.vtl button.v:disabled,.vtd button.v:disabled{opacity:.55}
.vtl-on{margin:0 0 8px;font-size:12px;font-weight:700;color:var(--ok)}
.vtd{text-align:left;font-size:14px;line-height:1.7}
.vtd h3{margin:0;font-size:18px;flex:1}.vtd h4{margin:20px 0 8px;font-size:14px}
.vtd-t{display:flex;align-items:center;gap:10px;margin-bottom:12px}
.vtd-s{background:#4B5A78;border-radius:14px;display:grid;place-items:center;padding:16px 0;overflow:hidden}
.vtd ul{margin:12px 0 14px;padding-left:20px;font-size:13.5px}
.vtd .vbs{display:flex;flex-wrap:wrap;gap:8px}
.vtd label{display:block;font-size:12.5px;font-weight:700;color:var(--muted);margin-top:12px}
.vtd input:not([type=checkbox]):not([type=radio]),.vtd textarea{width:100%;box-sizing:border-box;border:1px solid var(--line);background:var(--bg);color:var(--ink);border-radius:10px;padding:10px;font:inherit;font-size:16px;margin-top:4px;min-height:44px}
.vtd textarea{min-height:120px;line-height:1.7}
.vtd-w{display:grid;grid-template-columns:52px 96px minmax(0,1fr);gap:6px 8px;align-items:center}.vtd-w span{font-weight:700;font-size:13px}
.vtd .vck{display:flex;align-items:center;gap:8px;color:var(--ink);min-height:44px;font-size:13.5px}.vtd .vck input{width:20px;height:20px}
.vtd .vcl button{display:flex;align-items:center;gap:7px}.vtd .vcl i{width:18px;height:18px;border-radius:50%;border:1px solid var(--line)}
.vtd .vcl button[aria-pressed=true]{border-color:var(--ink);box-shadow:inset 0 0 0 1px var(--ink)}
.vtd .vres{background:var(--chip);border-radius:12px;padding:10px 12px;font-size:13.5px;margin:12px 0}
.vtd ol{padding-left:20px;margin:8px 0;font-size:13.5px}.vtd ol li{margin:8px 0}
.vtd .vsv{font-size:12px;color:var(--muted);min-height:20px;margin:6px 0 0}`;

  // ── OBS（ツール→WebSocketサーバー）との会話。index.html の obsAdd とは別に持つ（本番の動きに影響させないため） ──
  let PW = "";
  const pwGet = () => PW || X.store.get("obsPwLocal", "") || "";
  function obs(work) {
    return new Promise((ok, ng) => {
      let ws; try { ws = new WebSocket("ws://127.0.0.1:4455"); } catch { return ng(new Error("connect")); }
      const pend = new Map(); let n = 0, open = false;
      const end = (f, v) => { clearTimeout(T); try { ws.close(); } catch {} f(v); }, T = setTimeout(() => end(ng, new Error("timeout")), 12000);
      const req = (requestType, requestData = {}) => new Promise((r) => { const requestId = "t" + ++n; pend.set(requestId, r); ws.send(JSON.stringify({ op: 6, d: { requestType, requestId, requestData } })); });
      const sha = async (s) => btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)))));
      ws.onerror = () => end(ng, new Error("connect")); ws.onclose = (e) => end(ng, new Error(e.code === 4009 ? "auth" : open ? "closed" : "connect"));
      ws.onmessage = async (ev) => { const m = JSON.parse(ev.data);
        if (m.op === 0) { const d = { rpcVersion: 1 }, a = m.d.authentication; if (a) { const pw = pwGet(); if (!pw) return end(ng, new Error("need_pw")); d.authentication = await sha((await sha(pw + a.salt)) + a.challenge); } ws.send(JSON.stringify({ op: 1, d })); }
        else if (m.op === 2) { open = true; try { end(ok, await work(async (t, d) => { const r = await req(t, d); return { ok: !!r.requestStatus?.result, why: r.requestStatus?.comment, ...(r.responseData || {}) }; })); } catch (e) { end(ng, e); } }
        else if (m.op === 7) { pend.get(m.d.requestId)?.(m.d); pend.delete(m.d.requestId); } };
    });
  }
  const addToObs = (id) => obs(async (req) => {
    const sc = await req("GetCurrentProgramScene"), sceneName = sc.currentProgramSceneName || sc.sceneName, v = await req("GetVideoSettings"), W = v.baseWidth || 1920, H = v.baseHeight || 1080, k = Math.min(W / 1920, H / 1080);
    const z = VVT.obsSize(id), inputName = srcName(id), base = { reroute_audio: false, shutdown: false, restart_when_active: false, fps_custom: true, fps: 30 };
    const inputSettings = { ...base, url: X.toolUrl(X.key, id), width: z.w, height: z.h };
    let r = await req("CreateInput", { sceneName, inputName, inputKind: "browser_source", inputSettings, sceneItemEnabled: true }), sid = r.sceneItemId, again = false;
    if (!r.ok) { again = true; const s = await req("SetInputSettings", { inputName, inputSettings, overlay: true }); if (!s.ok) throw new Error(r.why || "create");
      sid = (await req("GetSceneItemId", { sceneName, sourceName: inputName })).sceneItemId;
      if (!sid) { sid = (await req("CreateSceneItem", { sceneName, sourceName: inputName, sceneItemEnabled: true })).sceneItemId; again = false; } }
    if (sid && !again) await req("SetSceneItemTransform", { sceneName, sceneItemId: sid, sceneItemTransform: { positionX: Math.round(TOOLS[id].pos[0] * (W / 1920)), positionY: Math.round(TOOLS[id].pos[1] * (H / 1080)), scaleX: k, scaleY: k } });
    if (sid) await req("SetSceneItemEnabled", { sceneName, sceneItemId: sid, sceneItemEnabled: true });
    // ギフトとコメントの演出画面：まだ入っていなければ一緒に入れる。いつも道具より手前に置く
    const list = (await req("GetInputList")).inputs || []; let main = false;
    if (!list.some((i) => i.inputName === MAIN)) { const m = await req("CreateInput", { sceneName, inputName: MAIN, inputKind: "browser_source", inputSettings: { ...base, url: X.overlayUrl(X.key), width: W, height: H }, sceneItemEnabled: true }); main = m.ok; if (m.sceneItemId) await req("SetSceneItemLocked", { sceneName, sceneItemId: m.sceneItemId, sceneItemLocked: true }); }
    else { const mid = (await req("GetSceneItemId", { sceneName, sourceName: MAIN })).sceneItemId, all = (await req("GetSceneItemList", { sceneName })).sceneItems || []; if (mid && all.length) await req("SetSceneItemIndex", { sceneName, sceneItemId: mid, sceneItemIndex: all.length - 1 }); }
    if (again) await req("PressInputPropertiesButton", { inputName, propertyName: "refreshnocache" });
    return { again, main };
  });
  const WHY = { need_pw: "OBSのパスワードを入れてください。", auth: "パスワードが違うようです。もう一度コピーして貼り付けてください。", connect: "OBSにつながりませんでした。OBSを起動して、下の2番のチェックが入っているか見てください。", timeout: "OBSから返事がありませんでした。Chromeに「許可する」の確認が出ていないか見てください。", closed: "OBSとの接続が切れました。もう一度押してください。" };

  // ── 保存（押した瞬間・書いて少したったら） ──
  async function save(id, patch, quiet) {
    const cfg = { ...cfgOf(id), ...patch }; DATA[id] = { ...(DATA[id] || {}), cfg }; paint();
    try { await rpc("tool_save", { p_key: X.key, p_tool: id, p_cfg: cfg }); note("保存しました"); return true; }
    catch (e) { console.error(e); note("保存できませんでした。通信を確かめてください"); if (!quiet) X.toast("保存できませんでした"); return false; }
  }
  const note = (t) => { const e = document.querySelector("#vtool .vsv"); if (e) e.textContent = t; };

  // ── 見た目 ──
  function paint() {
    $$("[data-vtp]").forEach((e) => { if (!e.isConnected || !e.parentElement.clientWidth) return; const id = e.dataset.vtp, c = shown(id), z = VVT.sizeOf(id, c), p = e.parentElement, big = "big" in e.dataset;
      VVT.draw(e, id, c, { width: Math.floor(Math.min((p.clientWidth - (big ? 28 : 12)), big ? 420 : 1e4, ((big ? 260 : 66) * z.w) / z.h)), now: now() }); e.style.opacity = DATA[id] && c.on === false ? .4 : 1; });
  }
  const btns = (id) => (inObs(id) ? `<button class="v" data-vt="show" data-id="${id}">${cfgOf(id).on === false ? "画面に出す" : "画面から隠す"}</button>` : `<button class="v p" data-vt="add" data-id="${id}">OBSに追加</button>`);
  // 開いてすぐ押せる操作（配信中に使うもの）
  function quick(id) {
    const c = cfgOf(id), b = (a, t, p) => `<button class="v${p ? " p" : ""}" data-vt="${a}" data-id="${id}">${t}</button>`;
    return (id === "menu" ? b("prev", "1つ戻る") + b("next", "次へ", 1) : id === "timer" ? (c.end_at ? b("stop", "止める") + b("start", "やり直す") : b("start", "スタート", 1)) : "") + b("show", c.on === false ? "画面に出す" : "隠す") + b("open", "設定");
  }
  function cards() {
    if (!ROOT?.isConnected) return;
    const ids = Object.keys(TOOLS), on = ids.filter(inObs), off = ids.filter((i) => !inObs(i));
    const card = (id, body, row) => `<div class="vtl-c"><button class="vtl-s" data-vt="open" data-id="${id}" aria-label="${TOOLS[id].name}の説明と設定"><div data-vtp="${id}"></div></button><div class="vtl-b"><b>${TOOLS[id].name}</b>${body}</div><div class="vtl-r">${row}</div></div>`;
    ROOT.innerHTML = (X.sample ? `<p>見本のライバーとして試せます。</p>` : "") + (failed ? `<p>道具を読み込めませんでした。</p><div class="vtl-r"><button class="v" data-vt="reload">もう一度読み込む</button></div>`
      : `${on.length ? `<h2>OBSに入っている道具</h2>${on.map((id) => card(id, cfgOf(id).on === false ? `<p>いまは画面から隠しています</p>` : "", quick(id))).join("")}` : ""}
      ${off.length ? `<h2>追加できる道具（無料）</h2>${off.map((id) => card(id, `<p>${TOOLS[id].short}</p>`, `<button class="v" data-vt="open" data-id="${id}">説明と設定</button>${btns(id)}`)).join("")}` : ""}`);
    paint();
  }
  const field = (id, k, l, a = "") => `<label>${l}<input data-vf="${k}" value="${esc(cfgOf(id)[k])}" maxlength="24" autocomplete="off" ${a}></label>`;
  function form(id) {
    const c = cfgOf(id);
    if (id === "week") return field(id, "title", "見出し") + `<label>予定（空の日は「おやすみ」になります）</label><div class="vtd-w">${DOW.map((d, i) => `<span>${d}曜</span><input data-vday="${i}" data-k="t" value="${esc(c.days[i]?.t)}" maxlength="7" placeholder="21:00" aria-label="${d}曜の時間"><input data-vday="${i}" data-k="x" value="${esc(c.days[i]?.x)}" maxlength="24" placeholder="雑談" aria-label="${d}曜の内容">`).join("")}</div>
      <label class="vck"><input type="checkbox" data-vc="next" ${c.next ? "checked" : ""}>来週の日付にする</label>`;
    if (id === "timer") return `<div class="vbs"><button class="v p" data-vt="start">スタート</button><button class="v" data-vt="stop">止めて最初に戻す</button></div>` + field(id, "min", "何分にするか（1〜180）", `type="number" min="1" max="180" inputmode="numeric"`) + field(id, "title", "見出し") + field(id, "end", "0になったときの文");
    if (id === "menu") return `<div class="vbs"><button class="v p" data-vt="next">次へ</button><button class="v" data-vt="prev">1つ戻る</button><button class="v" data-vt="first">最初から</button></div>` + field(id, "title", "見出し") + `<label>やること（1行に1つ・8つまで）<textarea data-vf="items" maxlength="260">${esc(c.items)}</textarea></label>`;
    return field(id, "label", "左の見出し") + `<label>お知らせ（1行に1つ・6つまで）<textarea data-vf="items" maxlength="400">${esc(c.items)}</textarea></label>` + field(id, "sec", "何秒ごとに切り替えるか（3〜60）", `type="number" min="3" max="60" inputmode="numeric"`);
  }
  const obsRow = (id) => (inObs(id) ? `<p class="vtl-on">OBSに入っています。場所と大きさは、OBSの画面でドラッグして変えられます。</p><div class="vbs">${btns(id)}<button class="v" data-vt="add" data-id="${id}">入れ直す</button><button class="v" data-vt="remove" data-id="${id}">OBSから消す</button></div>` : `<div class="vbs">${btns(id)}</div>`);
  function open(id, msg = "") {
    openId = id; const T = TOOLS[id], c = cfgOf(id);
    X.overlay("vtool", `<div class="vtd"><div class="vtd-t"><h3>${T.name}</h3><button class="v" data-vt="close">閉じる</button></div><div class="vtd-s"><div data-vtp="${id}" data-big></div></div>
      <ul>${T.about.map((a) => `<li>${a}</li>`).join("")}</ul><div class="vres" ${msg ? "" : "hidden"}>${msg}</div><div data-obsrow>${obsRow(id)}</div>
      <h4>${id === "timer" || id === "menu" ? "操作と設定" : "設定"}</h4>${form(id)}
      <label>色</label><div class="vbs vcl">${Object.entries(COLORS).map(([k, v]) => `<button class="v" data-vt="color" data-v="${k}" aria-pressed="${c.color === k}"><i style="background:${v.head}"></i>${v.l}</button>`).join("")}</div>
      ${id === "week" ? `<h4>Xに貼る画像</h4><label class="vck"><input type="checkbox" data-vc="mark" ${c.mark ? "checked" : ""}>すみに「Vぶいで作成」と入れる</label><div class="vbs"><button class="v" data-vt="image">予定表の画像を作る</button></div>` : ""}
      <p class="vsv" role="status"></p></div>`);
    requestAnimationFrame(paint);
  }
  function wizard(id, why) {
    openId = null;
    X.overlay("vtool", `<div class="vtd"><div class="vtd-t"><h3>OBSとつなぐ</h3><button class="v" data-vt="close">閉じる</button></div>
      <div class="vres">${X.mobile ? "スマホからはOBSに追加できません。OBSが入っているパソコンで、この画面を開いてください。" : WHY[why] || "追加できませんでした（" + esc(why) + "）。"}</div>
      ${X.mobile ? "" : `<ol><li>OBSを起動する</li><li>OBSの上のメニュー「ツール」→「WebSocketサーバー設定」を開き、「WebSocketサーバーを有効にする」にチェックを入れて「適用」を押す</li><li>「接続情報を表示」を押して、「サーバーパスワード」の「コピー」を押す</li><li>下に貼り付けて「つないで追加する」を押す。Chromeに確認が出たら「許可する」を押す</li></ol>
      <label>サーバーパスワード<input type="text" id="vtpw" class="pwmask" autocomplete="off" autocapitalize="off" spellcheck="false" data-1p-ignore data-lpignore="true"></label>
      <label class="vck"><input type="checkbox" id="vtpwk">このパソコンで覚えておく（次から入れなくてすみます）</label>
      <p class="vsv">パスワードは、Vぶいには送りません。</p><div class="vbs"><button class="v p" data-vt="connect" data-id="${id}">つないで追加する</button></div>`}</div>`);
  }
  async function add(id, b) {
    if (X.mobile) return wizard(id, "mobile");
    const lab = b.textContent; b.disabled = true; b.textContent = "OBSに入れています…";
    try {
      if (!(await save(id, { on: true }))) return;
      const r = await addToObs(id); DATA[id].seen_at = new Date(now()).toISOString(); cards();
      open(id, `${r.again ? "OBSに入れ直しました。" : "OBSに追加しました。"}${r.main ? "<br>ギフトとコメントを出すための透明な画面も、一緒に追加しました。" : ""}${id === "week" && !cfgOf(id).days.some((d) => d.x || d.t) ? "<br>下の「予定」に書くと、配信画面に出ます。" : ""}`);
    } catch (e) { console.error(e); wizard(id, e.message); }
    finally { b.disabled = false; if (b.isConnected) b.textContent = lab; }
  }
  // Xに貼る予定表（1600×900）
  async function image() {
    const c = cfgOf("week"), p = COLORS[c.color], w = VVT.week(c.next), F = VVT.FONT;
    try { await Promise.all(["500 30px", "700 30px", "900 30px"].map((f) => document.fonts.load(`${f} "Zen Maru Gothic"`, c.title + "月火水木金土日おやすみ" + c.days.map((d) => d.x).join("")))); } catch {}
    const cv = document.createElement("canvas"); cv.width = 1600; cv.height = 900; const g = cv.getContext("2d");
    const t = (s, x, y, f, col, max, al = "left") => { g.font = `${f} ${F}`; g.fillStyle = col; g.textAlign = al; s = String(s || ""); if (max && g.measureText(s).width > max) { while (s && g.measureText(s + "…").width > max) s = [...s].slice(0, -1).join(""); s += "…"; } g.fillText(s, x, y); };
    g.fillStyle = p.head; g.fillRect(0, 0, 1600, 900); g.fillStyle = p.bg; g.beginPath(); g.roundRect(36, 150, 1528, 714, 30); g.fill(); g.textBaseline = "middle";
    t(c.title, 64, 82, "900 62px", p.on, 860); if (X.name) t(X.name, 1536, 84, "700 36px", p.on, 560, "right");
    const y0 = 160, rh = c.mark ? 95 : 99;
    w.days.forEach((d, i) => { const r = c.days[i] || {}, y = y0 + rh * i, m = y + rh / 2, off = !r.x && !r.t; if (i) { g.fillStyle = p.line; g.fillRect(64, y, 1472, 2); }
      t(d.d, 84, m, "900 44px", p.ink); t(d.md, 160, m, "500 34px", p.sub); if (r.t) t(r.t, 300, m, "700 42px", p.ink, 170); t(off ? "おやすみ" : r.x, 490, m, off ? "500 36px" : "700 44px", off ? p.sub : p.ink, 1030); });
    if (c.mark) t("Vぶいで作成", 1536, 845, "500 22px", p.sub, 0, "right");
    const blob = await new Promise((r) => cv.toBlob(r, "image/png")), file = new File([blob], "yotei.png", { type: "image/png" });
    if (X.mobile && navigator.canShare?.({ files: [file] })) { try { await navigator.share({ files: [file] }); return; } catch (e) { if (e.name === "AbortError") return; } }
    const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = "yotei.png"; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 5000); X.toast("画像を保存しました");
  }

  document.addEventListener("click", async (e) => {
    const b = e.target.closest("[data-vt]"); if (!b || !X) return; const a = b.dataset.vt, id = b.dataset.id || openId;
    if (a === "open") return open(id); if (a === "close") { flush(); openId = null; return X.closeOv("vtool"); } if (a === "reload") return load();
    if (a === "add") { flush(); return add(id, b); }
    if (a === "connect") { PW = document.getElementById("vtpw").value.trim(); X.store.set("obsPwLocal", document.getElementById("vtpwk").checked ? PW : ""); return add(id, b); }
    if (a === "remove") { if (!confirm(`OBSから「${srcName(id)}」を消しますか？（書いた内容は残ります）`)) return;
      try { const r = await obs((req) => req("RemoveInput", { inputName: srcName(id) })); if (!r.ok) throw new Error(r.why); DATA[id].seen_at = null; cards(); open(id, "OBSから消しました。"); } catch (er) { WHY[er.message] ? wizard(id, er.message) : X.toast("OBSに見つかりませんでした。OBSの「ソース」から消してください"); } return; }
    if (a === "image") return image();
    flush(); const c = cfgOf(id), n = VVT.lines(c.items, 8).length, P = { show: () => ({ on: c.on === false }), color: () => ({ color: b.dataset.v }), start: () => ({ end_at: Math.round(now() + c.min * 60e3), on: true }), stop: () => ({ end_at: null }), next: () => ({ idx: Math.min(n, +c.idx + 1) }), prev: () => ({ idx: Math.max(0, +c.idx - 1) }), first: () => ({ idx: 0 }) }[a];
    if (!P) return; await save(id, P());
    if (a === "color") $$("#vtool .vcl button").forEach((x) => x.setAttribute("aria-pressed", String(x === b)));
    if (["show", "start", "stop"].includes(a)) { cards(); const o = document.querySelector("#vtool [data-obsrow]"); if (o && openId === id) o.innerHTML = obsRow(id); }
  });
  // 書いている途中の内容を集める
  function pending() {
    const box = document.querySelector("#vtool .vtd"); if (!box || !openId) return {}; const p = {}, c = cfgOf(openId);
    $$("[data-vf]", box).forEach((i) => { const k = i.dataset.vf; p[k] = k === "min" ? Math.min(180, Math.max(1, parseInt(i.value) || 10)) : k === "sec" ? Math.min(60, Math.max(3, parseInt(i.value) || 8)) : i.value; });
    $$("[data-vc]", box).forEach((i) => { p[i.dataset.vc] = i.checked; });
    if (openId === "week") { p.days = c.days.map((d) => ({ ...d })); $$("[data-vday]", box).forEach((i) => { p.days[+i.dataset.vday][i.dataset.k] = i.value.trim(); }); }
    return p;
  }
  function flush() { if (!saveT) return; clearTimeout(saveT); saveT = 0; const id = openId; if (id) save(id, pending(), true); }
  document.addEventListener("input", (e) => { if (!e.target.closest?.("#vtool .vtd") || !openId || !e.target.matches("[data-vf],[data-vc],[data-vday]")) return;
    DATA[openId] = { ...(DATA[openId] || {}), cfg: { ...cfgOf(openId), ...pending() } }; paint(); note("書いています…"); clearTimeout(saveT); saveT = setTimeout(flush, 700); });
  addEventListener("pagehide", flush); addEventListener("resize", () => paint());
  setInterval(() => { if (ROOT?.isConnected && !document.hidden) paint(); }, 500);

  async function load() {
    const k = X.key; if (!k) return;
    try { const d = await rpc("tool_get", { p_key: k }); if (X.key !== k) return; skew = Date.parse(d.now) - Date.now();
      const keep = openId && saveT ? DATA[openId] : null, before = JSON.stringify(Object.keys(TOOLS).map((i) => [inObs(i), cfgOf(i).on]));
      DATA = d.tools || {}; if (keep) DATA[openId] = { ...(DATA[openId] || {}), cfg: keep.cfg };
      const first = loadedFor !== k || failed; loadedFor = k; failed = false; if (first || before !== JSON.stringify(Object.keys(TOOLS).map((i) => [inObs(i), cfgOf(i).on]))) cards(); else paint();
    } catch (e) { console.error(e); if (loadedFor !== k) { failed = true; cards(); } }
  }
  setInterval(() => { if (ROOT?.isConnected && !document.hidden) load(); }, 30e3);
  function mount(el, x) {
    if (!document.getElementById("vtlcss")) { VVT.addCss(); const s = document.createElement("style"); s.id = "vtlcss"; s.textContent = CSS; document.head.appendChild(s); }
    const nw = X?.key !== x.key; X = x; ROOT = el; el.className = "vtl"; if (nw) { DATA = {}; loadedFor = null; } cards(); if (loadedFor !== x.key) load();
  }
  return { mount };
})();

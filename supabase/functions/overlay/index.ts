import { createClient } from "npm:@supabase/supabase-js@2";

// OBS連携：配信者のOBSに入れる演出画面（overlay.html）と、Vぶいのコメントをつなぐ
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",   // 送る前の「聞いてもいいですか」の通信を、毎回しないようにする（2026-12-31）
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, URL0 = Deno.env.get("SUPABASE_URL")!;
const sb = createClient(URL0, SERVICE);
const LIVE_SEC = 90; // この秒数以内に演出画面から連絡があれば「つながっている」
const RESCUE_WINDOW_MIN = 30; // 救援から何分以内に来た人を「駆けつけた」とみなすか
const newKey = () => { const a = new Uint8Array(18); crypto.getRandomValues(a); return btoa(String.fromCharCode(...a)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, ""); };
const clean = (s: unknown, n: number) => String(s ?? "").replace(/[\r\n\t]/g, " ").replace(/[<>]/g, "").trim().slice(0, n);
const pick = (v: unknown, ok: string[], d: string) => (ok.includes(String(v)) ? String(v) : d);
function cleanSettings(s: any) {
  s = s || {};
  return {
    pos: pick(s.pos, ["bl", "br", "tl", "tr"], "bl"),
    size: pick(s.size, ["s", "m", "l"], "m"),
    show: pick(s.show, ["auto", "on", "off"], "auto"),
    side: pick(s.side, ["l", "r"], "r"),
    hero: s.hero === false ? false : true,
    peek: s.peek === false ? false : true,   // 静かな時間の「覗き演出」（初期は出す）
    oc: pick(s.oc, ["", "yes", "no"], ""),
    mpos: pick(s.mpos, ["tl", "tr", "bl", "br"], "br"),   // 中ギフトを出す角（2026-12-18 本人決定）
  };
}

async function userOf(req: Request) {
  const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!jwt) return null;
  let { data, error } = await sb.auth.getUser(jwt);
  // ログインの確かめが混んで失敗したときは、1回だけやり直す（前は「ログインしていない」扱いになって、コメントが送れなかった・2027-01-02）
  if (!data?.user && error && ![401, 403].includes(Number((error as any).status))) ({ data, error } = await sb.auth.getUser(jwt));
  return data?.user ?? null;
}
async function ownChannel(uid: string, ch: string) {
  const { data } = await sb.from("channels").select("id,title").eq("id", ch).eq("owner_user_id", uid).maybeSingle();
  return data;
}
async function connected(ch: string) {
  const { data: st } = await sb.from("overlay_status").select("last_seen").eq("channel_id", ch).maybeSingle();
  return !!st?.last_seen && Date.parse(st.last_seen) > Date.now() - LIVE_SEC * 1000;
}
const YT_KEY = Deno.env.get("YOUTUBE_API_KEY") ?? "";
const LIVE_CHECK_SEC = 60;
async function yt(path: string, params: Record<string, string>) {
  const u = new URL(`https://www.googleapis.com/youtube/v3/${path}`);
  for (const [k, v] of Object.entries(params)) u.searchParams.set(k, v);
  u.searchParams.set("key", YT_KEY);
  const r = await fetch(u); const j = await r.json();
  if (!r.ok) throw new Error(`${path} ${r.status} ${j?.error?.message ?? ""}`);
  return j;
}
async function liveCheck(ch: string) {
  if (!YT_KEY) return;
  const p = await yt("playlistItems", { part: "contentDetails", playlistId: "UU" + ch.slice(2), maxResults: "5" });
  sb.rpc("api_use", { p: "overlay", n: 1 }).then(() => {}, () => {});   // YouTubeの利用枠の記録
  let ids = (p.items ?? []).map((it: any) => it.contentDetails?.videoId).filter(Boolean);
  if (!ids.length) return;
  const { data: known } = await sb.from("streams").select("id,status,peak_viewers").in("id", ids);
  const done = new Set((known ?? []).filter((k) => k.status === "ended" || k.status === "none").map((k) => k.id));
  const peakOf = new Map((known ?? []).map((k: any) => [k.id, k.peak_viewers ?? 0]));
  ids = ids.filter((id: string) => !done.has(id));
  if (!ids.length) return;
  const v = await yt("videos", { part: "snippet,liveStreamingDetails,status,player", maxWidth: "360", id: ids.join(",") });
  sb.rpc("api_use", { p: "overlay", n: 1 }).then(() => {}, () => {});
  const now = new Date().toISOString();
  const rows = (v.items ?? []).filter((it: any) => it.snippet?.channelId === ch).map((it: any) => {
    const ld = it.liveStreamingDetails, lbc = it.snippet?.liveBroadcastContent;
    let status = "none";
    if (ld) status = ld.actualEndTime ? "ended" : ld.actualStartTime ? "live" : lbc === "upcoming" ? "upcoming" : "ended";
    const viewers = ld?.concurrentViewers != null ? Number(ld.concurrentViewers) : null;
    const ew = Number(it.player?.embedWidth ?? 0), eh = Number(it.player?.embedHeight ?? 0);
    return { id: it.id, channel_id: ch, title: it.snippet.title, thumbnail_url: it.snippet.thumbnails?.high?.url ?? it.snippet.thumbnails?.default?.url ?? null, status,
      scheduled_start_at: ld?.scheduledStartTime ?? null, actual_start_at: ld?.actualStartTime ?? null, actual_end_at: ld?.actualEndTime ?? null,
      last_viewers: viewers, peak_viewers: Math.max(peakOf.get(it.id) ?? 0, viewers ?? 0) || null, embeddable: it.status?.embeddable !== false,
      is_vertical: ew > 0 && eh > ew, chat_enabled: ld && (status === "live" || status === "upcoming") ? !!ld.activeLiveChatId : true, updated_at: now };
  });
  if (rows.length) await sb.from("streams").upsert(rows, { onConflict: "id" });
}
// 「埋め込みオフ」の配信だけを、その1本だけ確かめ直す（利用枠は1。liveCheck は2）（2027-01-01）
const SAMPLE = "UC_TEST_SAMPLE_LIVER01";   // テスト用データベースの見本のライバー。YouTubeの代わりに、枠のタイトル（yt:on / yt:off）を見る
async function embedCheck(ch: string, id: string) {
  const now = new Date().toISOString();
  if (ch === SAMPLE) { const { data: s } = await sb.from("streams").select("title").eq("id", id).maybeSingle(); await sb.from("streams").update({ embeddable: s?.title === "yt:on", updated_at: now }).eq("id", id); return; }
  if (!YT_KEY) return;
  const v = await yt("videos", { part: "liveStreamingDetails,status", id });
  sb.rpc("api_use", { p: "overlay", n: 1 }).then(() => {}, () => {});
  const it = v.items?.[0]; if (!it) return;
  const end = it.liveStreamingDetails?.actualEndTime ?? null;
  await sb.from("streams").update({ embeddable: it.status?.embeddable !== false, ...(end ? { status: "ended", actual_end_at: end } : {}), updated_at: now }).eq("id", id);
}
// 配信チェック：ライバーの画面に出す ✅ / ⚠️ のもと。データベースを見るだけ（YouTubeには聞かない）
async function checkState(ch: string) {
  const [{ data: st }, lr, { data: k }] = await Promise.all([
    sb.from("overlay_status").select("last_seen,onecomme,shown,top_at,live_checked_at").eq("channel_id", ch).maybeSingle(),
    liveRow(ch), sb.from("overlay_keys").select("settings").eq("channel_id", ch).maybeSingle(),
  ]);
  return { ok: true, connected: !!st?.last_seen && Date.parse(st.last_seen) > Date.now() - LIVE_SEC * 1000, ever: !!st?.last_seen, onecomme: !!st?.onecomme, shown: st?.shown ?? null, top_at: st?.top_at ?? null, checked_at: st?.live_checked_at ?? null,
    oc: cleanSettings(k?.settings).oc, live: lr ? { id: lr.id, embeddable: lr.embeddable !== false, at: lr.actual_start_at } : null };
}
// 演出画面のURLの鍵：1回のギフトごとに読まないよう、30秒だけ覚えておく
const OKEY = new Map<string, { at: number; key: string }>();
async function ovlKey(ch: string) {
  const c = OKEY.get(ch); if (c && Date.now() - c.at < 30e3) return c.key;
  const { data: k } = await sb.from("overlay_keys").select("key").eq("channel_id", ch).maybeSingle();
  if (OKEY.size > 2000) OKEY.clear(); if (k?.key) OKEY.set(ch, { at: Date.now(), key: k.key }); else OKEY.delete(ch);
  return k?.key || "";
}
async function notify(ch: string, event: string, payload: Record<string, unknown>) {
  try {
    const key = await ovlKey(ch); if (!key) return;
    // 視聴画面には「新しいのが来たよ」の合図だけ送る（中身は feed で受け取る。合図を偽物が送っても、読みに来るだけで何も出ない）
    const last = event === "items" ? Math.max(0, ...((payload.items as any[]) || []).map((x) => Number(x?.id) || 0)) : 0;
    const messages: any[] = [{ topic: `ovl:${key}`, event, payload, private: false }];
    if (last) messages.push({ topic: `vvfeed:${ch}`, event: "new", payload: { id: last }, private: false });
    const r = await fetch(`${URL0}/realtime/v1/api/broadcast`, { method: "POST", headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, "Content-Type": "application/json" },
      body: JSON.stringify({ messages }) });
    if (!r.ok) console.log("notify", r.status, await r.text());
  } catch (e) { console.log("notify", String(e)); }
}
const COLS = "id,nickname,avatar_url,body,kind,created_at,badges,streak,plain_nick";   // badges・streak・plain_nick：名前の前のバッジをスタンプの絵で出すため（2026-12-12）
// ---- 荒らし対策：出入り禁止（ユーザー・端末・IP）とNGワード ----
const IP_BAN_DAYS = 30;
function ipOf(req: Request) { return (req.headers.get("x-forwarded-for") || req.headers.get("cf-connecting-ip") || "").split(",")[0].trim(); }
async function ipHash(req: Request) {
  const ip = ipOf(req); if (!ip) return null;
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("vbui-ip:" + SERVICE.slice(-24) + ":" + ip));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("").slice(0, 40);
}
const devOf = (v: unknown) => { const d = String(v ?? ""); return /^[A-Za-z0-9_-]{16,64}$/.test(d) ? d : null; };
async function bannedChannels(uid: string | null, dev: string | null, ip: string | null, ch?: string) {
  const ors = [uid ? `user_id.eq.${uid}` : "", dev ? `device_id.eq.${dev}` : "", ip ? `and(ip_hash.eq.${ip},ip_until.gt.${new Date().toISOString()})` : ""].filter(Boolean);
  if (!ors.length) return [];
  let q = sb.from("channel_bans").select("channel_id").or(ors.join(","));
  if (ch) q = q.eq("channel_id", ch);
  const { data } = await q.limit(500);
  return [...new Set((data || []).map((r: any) => r.channel_id))];
}
const norm = (s: string) => s.normalize("NFKC").toLowerCase().replace(/[ァ-ヶ]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60)).replace(/[\s\p{P}\p{S}]/gu, "");
async function ngHit(ch: string, text: string) {
  const { data } = await sb.from("channel_mod").select("ng_words").eq("channel_id", ch).maybeSingle();
  const t = norm(text);
  return (data?.ng_words || []).find((w: string) => { const n = norm(w); return n && t.includes(n); }) || null;
}
// いま配信中の枠（埋め込みが許可されているかも）
async function liveRow(ch: string) {
  const { data: lv } = await sb.from("streams").select("id,embeddable,actual_start_at").eq("channel_id", ch).eq("status", "live").limit(1);
  return lv?.[0] || null;
}
async function liveStream(ch: string) {
  const { data: lv } = await sb.from("streams").select("id").eq("channel_id", ch).eq("status", "live").limit(1);
  return lv?.[0]?.id || null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));

    if (body.action === "poll") {
      const { data: k } = await sb.from("overlay_keys").select("channel_id,settings,settings_at").eq("key", String(body.key || "")).maybeSingle();
      if (!k) return j({ error: "bad_key" }, 403);
      const patch: Record<string, unknown> = { channel_id: k.channel_id, last_seen: new Date().toISOString(), updated_at: new Date().toISOString() };
      if (typeof body.onecomme === "boolean") patch.onecomme = body.onecomme;
      if (Number.isInteger(body.ack)) patch.last_test_ack = body.ack;
      if (typeof body.shown === "boolean") patch.shown = body.shown;   // Vぶいのソースが、いま映している画面に出ているか
      // 2026-12-31：1回の連絡でデータベースを順番に5回読んでいたのを、同時に3つにまとめた
      const after = Number.isInteger(body.after) ? body.after : 0;
      const [{ data: prevSt }, lr, { data: items }] = await Promise.all([
        sb.from("overlay_status").upsert(patch).select("live_checked_at").maybeSingle(),   // 「つながっている」の記録（live_checked_at は変えずに、今の値を受け取る）
        liveRow(k.channel_id),
        after ? sb.from("vbui_comments").select(COLS).eq("channel_id", k.channel_id).eq("hidden", false).gt("id", after).gte("created_at", new Date(Date.now() - 10 * 60e3).toISOString()).order("id", { ascending: true }).limit(50)
              : sb.from("vbui_comments").select("id").eq("channel_id", k.channel_id).order("id", { ascending: false }).limit(1),
      ]);
      // OBSで配信を始めてから5分間は、10秒ごとに確かめる（Vぶいのホームに早く出すため。2026-12-21）
      // 配信中なのに「埋め込み不可」のままの枠は、ライバーさんが埋め込みをオンにしたらすぐ分かるように20秒ごとに確かめ直す（2026-12-21）
      const noEmb = !!lr && lr.embeddable === false;
      const ss = Number(body.streaming_since) || 0, fresh = ss > 0 && Date.now() - ss < 5 * 60e3 && !lr;
      // OBSが配信していない間（OBSを開いているだけ）は5分ごと。新しい演出画面（OBSの中）からの連絡のときだけ（YouTubeの利用枠の節約。2026-12-21）
      const idle = body.obs === true && !ss;
      //   始まって10分までは20秒ごと（実際はOBSからの連絡が30秒ごと）、そのあとは10分ごと。直した人は「直したので確認する」を押すとすぐ確かめる（2027-01-01）
      const noEmbNew = noEmb && Date.now() - Date.parse(lr.actual_start_at || "") < 10 * 60e3;
      const gap = fresh ? 10 : noEmb ? (noEmbNew ? 20 : 600) : idle ? 300 : LIVE_CHECK_SEC;
      const needCheck = !prevSt?.live_checked_at || Date.parse(prevSt.live_checked_at) < Date.now() - gap * 1000;
      if (needCheck && (!lr || noEmb)) { try { await sb.from("overlay_status").update({ live_checked_at: new Date().toISOString() }).eq("channel_id", k.channel_id); if (noEmb) await embedCheck(k.channel_id, lr.id); else await liveCheck(k.channel_id); } catch (e) { console.log("liveCheck", String(e)); } }
      const settings = cleanSettings(k.settings), settings_at = k.settings_at || null;
      if (!after) return j({ ok: true, channel_id: k.channel_id, last: (items as any)?.[0]?.id || 0, items: [], settings, settings_at });
      const last = items?.length ? items[items.length - 1].id : after;
      return j({ ok: true, channel_id: k.channel_id, last, items: items || [], settings, settings_at });
    }

    if (body.action === "status") {
      const ids = (Array.isArray(body.channel_ids) ? body.channel_ids : [body.channel_id]).filter(Boolean).slice(0, 200);
      const { data } = await sb.from("overlay_status").select("channel_id,last_seen,onecomme,last_test_ack").in("channel_id", ids);
      const t = Date.now() - LIVE_SEC * 1000;
      return j({ ok: true, status: (data || []).map((s) => ({ ...s, connected: !!s.last_seen && Date.parse(s.last_seen) > t })) });
    }

    const user = await userOf(req);

    // 配信チェック（2027-01-01）：本人、またはOBSのカギを持っている人だけ。recheck＝「直したので確認する」を押したときだけYouTubeに1回聞く（10秒に1回まで）
    if (body.action === "check") {
      let ch = "";
      if (body.key) { const { data: k } = await sb.from("overlay_keys").select("channel_id").eq("key", String(body.key)).maybeSingle(); ch = k?.channel_id || ""; }
      else if (user) ch = (await ownChannel(user.id, String(body.channel_id || "")))?.id || "";
      if (!ch) return j({ error: "not_owner" }, 403);
      if (body.top === true) await sb.from("overlay_status").update({ top_at: new Date().toISOString() }).eq("channel_id", ch);
      if (ch === SAMPLE && body.sim) {
        const at = new Date().toISOString(), id = "TESTLIVE001";
        if (body.sim === "start") await sb.from("streams").upsert({ id, channel_id: ch, title: "yt:off", status: "live", embeddable: false, actual_start_at: at, actual_end_at: null, updated_at: at });
        else if (body.sim === "yt_on") await sb.from("streams").update({ title: "yt:on" }).eq("id", id);
        else if (body.sim === "end") await sb.from("streams").update({ status: "ended", actual_end_at: at, updated_at: at }).eq("id", id);
        else if (body.sim === "obs") await sb.from("overlay_status").upsert({ channel_id: ch, last_seen: at, updated_at: at, shown: true });
        else if (body.sim === "reset") { await sb.from("streams").delete().eq("id", id); await sb.from("overlay_status").upsert({ channel_id: ch, last_seen: null, shown: null, top_at: null, live_checked_at: null, updated_at: at }); }
      }
      let asked = false, wait = false;
      if (body.recheck === true) {
        const { data: st } = await sb.from("overlay_status").select("live_checked_at").eq("channel_id", ch).maybeSingle();
        if (st?.live_checked_at && Date.now() - Date.parse(st.live_checked_at) < 10e3) wait = true;
        else {
          await sb.from("overlay_status").upsert({ channel_id: ch, live_checked_at: new Date().toISOString(), updated_at: new Date().toISOString() });
          const lr = await liveRow(ch); asked = true;
          try { if (lr) await embedCheck(ch, lr.id); else await liveCheck(ch); } catch (e) { asked = false; console.log("recheck", String(e)); }
        }
      }
      return j({ ...(await checkState(ch)), asked, wait });
    }

    // 誰でも：自分が出入り禁止になっているチャンネル
    if (body.action === "banned") {
      return j({ ok: true, channels: await bannedChannels(user?.id || null, devOf(body.device), await ipHash(req)) });
    }
    if (!user) return j({ error: "not_logged_in" }, 401);

    if (body.action === "mod_get") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const since = new Date(Date.now() - 6 * 3600e3).toISOString();
      const [{ data: cm }, { data: bans }, { data: md }] = await Promise.all([
        sb.from("vbui_comments").select("id,user_id,nickname,avatar_url,body,created_at,hidden,hide_reason").eq("channel_id", ch.id).in("kind", ["comment", "rescue"]).gte("created_at", since).order("id", { ascending: false }).limit(100),
        sb.from("channel_bans").select("id,user_id,nickname,body_sample,created_at").eq("channel_id", ch.id).order("id", { ascending: false }).limit(200),
        sb.from("channel_mod").select("ng_words").eq("channel_id", ch.id).maybeSingle(),
      ]);
      const banned = new Set((bans || []).map((b: any) => b.user_id).filter(Boolean));
      return j({ ok: true, comments: (cm || []).map((c: any) => ({ id: c.id, nickname: c.nickname, avatar_url: c.avatar_url, body: c.body, created_at: c.created_at, hidden: c.hidden, hide_reason: c.hide_reason, banned: banned.has(c.user_id), mine: c.user_id === user.id })),
        bans: (bans || []).map((b: any) => ({ id: b.id, nickname: b.nickname, body_sample: b.body_sample, created_at: b.created_at })), ng_words: md?.ng_words || [] });
    }
    if (body.action === "ng_set") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const words = [...new Set((Array.isArray(body.words) ? body.words : []).map((w: unknown) => clean(w, 30)).filter(Boolean))].slice(0, 200);
      await sb.from("channel_mod").upsert({ channel_id: ch.id, ng_words: words, updated_at: new Date().toISOString() });
      return j({ ok: true, ng_words: words });
    }
    if (body.action === "ban") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const { data: c } = await sb.from("vbui_comments").select("id,user_id,ip_hash,device_id,nickname,body").eq("id", Number(body.comment_id)).eq("channel_id", ch.id).maybeSingle();
      if (!c) return j({ error: "not_found" }, 404);
      if (c.user_id === user.id) return j({ error: "self" }, 400);
      const { data: dup } = await sb.from("channel_bans").select("id").eq("channel_id", ch.id).eq("user_id", c.user_id).limit(1);
      if (!dup?.length) await sb.from("channel_bans").insert({ channel_id: ch.id, user_id: c.user_id, ip_hash: c.ip_hash, device_id: c.device_id, nickname: c.nickname, body_sample: clean(c.body, 100), comment_id: c.id, ip_until: c.ip_hash ? new Date(Date.now() + IP_BAN_DAYS * 864e5).toISOString() : null });
      const { data: gone } = await sb.from("vbui_comments").update({ hidden: true, hide_reason: "ban" }).eq("channel_id", ch.id).eq("user_id", c.user_id).gte("created_at", new Date(Date.now() - 6 * 3600e3).toISOString()).select("id");
      await notify(ch.id, "remove", { ids: (gone || []).map((g: any) => g.id) });
      return j({ ok: true });
    }
    if (body.action === "unban") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      await sb.from("channel_bans").delete().eq("id", Number(body.ban_id)).eq("channel_id", ch.id);
      return j({ ok: true });
    }

    if (body.action === "key") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const { data: k } = await sb.from("overlay_keys").select("key,settings").eq("channel_id", ch.id).maybeSingle();
      if (k && !body.reset) return j({ ok: true, key: k.key, settings: cleanSettings(k.settings) });
      const key = newKey();
      if (k) await sb.from("overlay_keys").update({ key, created_at: new Date().toISOString() }).eq("channel_id", ch.id);
      else await sb.from("overlay_keys").insert({ channel_id: ch.id, key, created_at: new Date().toISOString() });
      return j({ ok: true, key, settings: cleanSettings(k?.settings) });
    }

    if (body.action === "settings") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const settings = cleanSettings(body.settings);
      const { data: k } = await sb.from("overlay_keys").select("channel_id").eq("channel_id", ch.id).maybeSingle();
      if (!k) await sb.from("overlay_keys").insert({ channel_id: ch.id, key: newKey(), settings, settings_at: new Date().toISOString() });
      else await sb.from("overlay_keys").update({ settings, settings_at: new Date().toISOString() }).eq("channel_id", ch.id);
      await notify(ch.id, "settings", { settings, settings_at: new Date().toISOString() });
      return j({ ok: true, settings });
    }

    if (body.action === "reset") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      await sb.from("overlay_status").delete().eq("channel_id", ch.id);
      await sb.from("overlay_keys").update({ settings: {}, settings_at: new Date().toISOString() }).eq("channel_id", ch.id);
      await notify(ch.id, "settings", { settings: cleanSettings({}), settings_at: new Date().toISOString() });
      return j({ ok: true, settings: cleanSettings({}) });
    }

    if (body.action === "layout") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const rows = [
        { channel_id: ch.id, user_id: user.id, nickname: "ねこまる", body: "はじめまして！（見本のコメントです）", kind: "sample" },
        { channel_id: ch.id, user_id: user.id, nickname: "しろくま", body: "こんばんは〜（見本のコメントです）", kind: "sample" },
        { channel_id: ch.id, user_id: user.id, nickname: "見本のリスナー", body: "救援に駆けつけました！（見本）", kind: "rescue" },
      ];
      const { data: ins, error } = await sb.from("vbui_comments").insert(rows).select(COLS);
      if (error) return j({ error: "db", detail: error.message }, 500);
      await notify(ch.id, "items", { items: (ins || []).sort((a: any, b: any) => a.id - b.id) });
      return j({ ok: true });
    }

    if (body.action === "test") {
      const ch = await ownChannel(user.id, body.channel_id); if (!ch) return j({ error: "not_owner" }, 403);
      const kind = body.hero ? "rescue" : "test";
      const { data: p } = await sb.from("profiles").select("nickname,avatar_url").eq("user_id", user.id).maybeSingle();
      const row0 = kind === "rescue"
        ? { channel_id: ch.id, user_id: user.id, nickname: "テストのリスナー", avatar_url: p?.avatar_url || null, body: "救援に駆けつけました！（テスト）", kind }
        : { channel_id: ch.id, user_id: user.id, nickname: "Vぶい", body: "Vぶいの接続テストです。この表示が出ていれば設定完了！", kind };
      const { data: row } = await sb.from("vbui_comments").insert(row0).select(COLS).single();
      if (row) await notify(ch.id, "items", { items: [row] });
      return j({ ok: true, test_id: row?.id });
    }

    if (body.action === "arrive") {
      const ch = String(body.channel_id || "");
      const { data: p } = await sb.from("profiles").select("nickname,avatar_url").eq("user_id", user.id).maybeSingle();
      if (!p) return j({ error: "no_profile" }, 400);
      const { data: rc } = await sb.from("rescue_calls").select("id,created_at").eq("channel_id", ch).gte("created_at", new Date(Date.now() - RESCUE_WINDOW_MIN * 60e3).toISOString()).order("id", { ascending: false }).limit(1);
      if (!rc?.length) return j({ error: "no_rescue" }, 400);
      if (await ownChannel(user.id, ch)) return j({ error: "self" }, 400);   // 配信者本人は、自分のSOSにはヒーローとして登場しない
      if ((await bannedChannels(user.id, devOf(body.device), await ipHash(req), ch)).length) return j({ error: "banned" }, 403);
      if (!(await connected(ch))) return j({ error: "not_connected" }, 400);
      const sid = await liveStream(ch); if (!sid) return j({ error: "not_live" }, 400);
      const { data: dup } = await sb.from("vbui_comments").select("id").eq("rescue_id", rc[0].id).eq("user_id", user.id).limit(1);
      if (dup?.length) return j({ ok: true, already: true });
      const { data: row, error } = await sb.from("vbui_comments").insert({ channel_id: ch, stream_id: sid, user_id: user.id, rescue_id: rc[0].id, nickname: clean(p.nickname, 20) || "リスナー", avatar_url: p.avatar_url, body: "救援に駆けつけました！", kind: "rescue" }).select(COLS).single();
      if (error) return j({ error: "db", detail: error.message }, 500);
      await notify(ch, "items", { items: [row] });
      return j({ ok: true, id: row.id });
    }

    if (body.action === "comment") {
      const text = clean(body.body, 100); if (!text) return j({ error: "empty" }, 400);
      // 送る前の確かめは、順番待ちにせず同時に聞く（2026-12-31 早く届けるため）
      const ip = await ipHash(req), dev = devOf(body.device);
      // 画面が自動で送り直した分：1回目がじつは届いていたら、増やさずに「送れた」と返す（2027-01-02）
      if (body.retry === true) { const { data: d } = await sb.from("vbui_comments").select("id").eq("channel_id", body.channel_id).eq("user_id", user.id).eq("kind", "comment").eq("body", text).gte("created_at", new Date(Date.now() - 45e3).toISOString()).order("id", { ascending: false }).limit(1); if (d?.[0]) return j({ ok: true, id: d[0].id }); }
      const [{ data: p }, conn, sid, { data: recent }, banned, ng] = await Promise.all([
        sb.from("profiles").select("nickname,avatar_url").eq("user_id", user.id).maybeSingle(),
        connected(body.channel_id), liveStream(body.channel_id),
        sb.from("vbui_comments").select("id").eq("user_id", user.id).eq("kind", "comment").gte("created_at", new Date(Date.now() - 4000).toISOString()).limit(1),
        bannedChannels(user.id, dev, ip, body.channel_id), ngHit(body.channel_id, text),
      ]);
      if (!p) return j({ error: "no_profile" }, 400);
      if (!conn) return j({ error: "not_connected" }, 400);
      if (!sid) return j({ error: "not_live" }, 400);
      if (recent?.length) return j({ error: "too_fast" }, 429);
      if (banned.length) return j({ error: "banned" }, 403);
      const { data: row, error } = await sb.from("vbui_comments").insert({ channel_id: body.channel_id, stream_id: sid, user_id: user.id, nickname: clean(p.nickname, 20) || "リスナー", avatar_url: p.avatar_url, body: text, ip_hash: ip, device_id: dev, hidden: !!ng, hide_reason: ng ? "ng" : null }).select(COLS).single();
      if (error) return j({ error: "db", detail: error.message }, 500);
      // NGワード入りは、送った本人には「送れた」と見せるが、配信画面には出さない
      if (!ng) { const n = notify(body.channel_id, "items", { items: [row] }); if ((globalThis as any).EdgeRuntime?.waitUntil) (globalThis as any).EdgeRuntime.waitUntil(n); else await n; }   // 配信画面へ流すのは待たずに、先に「送れた」を返す
      return j({ ok: true, id: row.id });
    }
    return j({ error: "bad_action" }, 400);
  } catch (e) {
    console.log("server error", String(e));
    return j({ error: "server", detail: String(e) }, 500);
  }
});

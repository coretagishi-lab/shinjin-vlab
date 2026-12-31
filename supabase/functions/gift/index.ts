import { createClient } from "npm:@supabase/supabase-js@2";

// ギフトとチャージ（残高）。演出はOBSの演出画面（overlay.html）に「gift」として届ける
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, stripe-signature",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",   // 送る前の「聞いてもいいですか」の通信を、毎回しないようにする（2026-12-31）
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, URL0 = Deno.env.get("SUPABASE_URL")!;
const sb = createClient(URL0, SERVICE);
const STRIPE_KEY = Deno.env.get("STRIPE_SECRET_KEY") ?? "";
// 決済の鍵の使い分け（2026-12-10 通しテスト）：
//   テスト役のアカウントだけ、Stripeのテスト用の鍵（本物のお金は動かない・テスト用カード 4242… で払える）
//   それ以外の人は本番の鍵（sk_live / rk_live）があるときだけ払える。無ければ「準備中」
const TESTERS = ["sinjin.vtuber.lab@gmail.com", "core.tagishi@gmail.com", "haziwoodjapan@gmail.com", "drivers.collection.jp@gmail.com"];
const isTestKey = (k: string) => /^(sk|rk)_test_/.test(k), isLiveKey = (k: string) => /^(sk|rk)_live_/.test(k);
const KEY_TEST = Deno.env.get("STRIPE_TEST_SECRET_KEY") || (isTestKey(STRIPE_KEY) ? STRIPE_KEY : "");
const KEY_LIVE = Deno.env.get("STRIPE_LIVE_SECRET_KEY") || (isLiveKey(STRIPE_KEY) ? STRIPE_KEY : "");
const isTester = (user: any) => !!user && TESTERS.includes(String(user.email || "").toLowerCase());
// 決済の鍵（2026-12-20 田岸さん決定）：
//   テスト用データベース（テストサイト）＝全員テスト決済
//   本番＝一般の人は本物の決済。テスト役の4アカウントだけテスト決済（本物のお金は動かない）
//   ただしテスト役が本番で送れるギフトは、Vブイ【公式】チャンネルあてだけ（本物のライバーに取り分が出ないように・下の send で止める）
const IS_TEST_DB = (Deno.env.get("SUPABASE_URL") || "").includes("mlsgbbgbrwseqswtypzr");
const OFFICIAL_CH = "UCb1mQUGY3CHz_fGHYwBpXsQ";
// 2026-12-21 本番の決済を開始（田岸さん決定）：本番は全員（テスト役の4アカウントも）本物の決済。テスト決済はテスト用データベース（テストサイト）だけ
const keyFor = (_user: any) => (IS_TEST_DB ? KEY_TEST : KEY_LIVE);
const testerLock = (_user: any, _ch: string) => false;
// Webhookの署名シークレット：Vぶい自身のイベント用と、連結アカウント（Connect）のイベント用（テスト用・本番用とも同じURLで受ける）
const STRIPE_WHS = [Deno.env.get("STRIPE_WEBHOOK_SECRET"), Deno.env.get("STRIPE_CONNECT_WEBHOOK_SECRET"), Deno.env.get("STRIPE_LIVE_WEBHOOK_SECRET"), Deno.env.get("STRIPE_LIVE_CONNECT_WEBHOOK_SECRET")].filter((x): x is string => !!x);
const SITE = "https://vvbuibui.com/";
const ID_CHECK_YEN = 500000;   // 1か月の合計がこれを超えたら、購入のたびに本人確認
const ADMINS = ["sinjin.vtuber.lab@gmail.com", "core.tagishi@gmail.com"];
const LIVE_SEC = 90;
const COLS = "id,nickname,avatar_url,body,kind,created_at,badges,streak,plain_nick";   // badges・streak・plain_nick は 20261212_comment_badge_images.sql のあとで使える
// 決済のあと「見ていた配信」に戻すための印（配信のIDだけ。形が合わないものは付けない）
const backQ = (b: any) => (/^[A-Za-z0-9_-]{1,40}$/.test(String(b?.back || "")) ? `&w=${b.back}` : "");

// ---- ランダムギフト（チンチロ・ルーレット） ----
//   結果はサーバーで決める（暗号学的に安全な乱数）。演出画面は決まった結果を見せるだけで、だれも結果を変えられない
//   当たりでもコインが戻ったり増えたりすることは絶対にない（演出と記録だけ）
const RANDOM_GIFTS = new Set(["chinchiro", "roulette"]);
function rnd(n: number) { const lim = 256 - (256 % n), b = new Uint8Array(1); do crypto.getRandomValues(b); while (b[0] >= lim); return b[0] % n; }   // 0〜n-1（偏りなし）
// チンチロ（かんたんルール・一投勝負）：3つとも同じ目＝当たり、1のゾロ目（ピンゾロ）＝大当たり、それ以外＝はずれ
//   確率：当たり 6/216（約2.8%、36回に1回）、うち大当たり 1/216
function yakuOf(d: number[]) { return d[0] === d[1] && d[1] === d[2] ? (d[0] === 1 ? "pin" : "z" + d[0]) : "hazure"; }
function rollChinchiro() { const d = [rnd(6) + 1, rnd(6) + 1, rnd(6) + 1]; return { dice: d, rolls: [d.join("")], yaku: yakuOf(d) }; }
const randomResult = (gid: string): any => (gid === "roulette" ? { seg: rnd(8) } : rollChinchiro());
// 演出画面に渡す形（コメントの本文に入れる）：ルーレット「r3」、チンチロ「254~hazure」「555~z5」「111~pin」
const resultCode = (gid: string, r: any) => (gid === "roulette" ? `r${r.seg}` : `${r.rolls.join("_")}~${r.yaku}`);

// ギフトの設定はめったに変わらないので、1分だけ覚えておく（前は、コメントの受け取り1回ごとに読んでいた）
let SET: { at: number; v: any } | null = null;
async function settings() { if (SET && Date.now() - SET.at < 60e3) return SET.v; const v = await settingsRead(); SET = { at: Date.now(), v }; return v; }
async function settingsRead() {
  const { data } = await sb.from("app_config").select("value").eq("key", "gift_settings").maybeSingle();
  const s = data?.value ? JSON.parse(data.value) : {};
  return { coin: s.coin || "Vコイン", yen_per_coin: Number(s.yen_per_coin || 1), packs: (s.packs || [500, 1000, 3000]).map(Number), pack_coins: (s.pack_coins || {}) as Record<string, number>,
    creator_rate: Number(s.creator_rate ?? 0.3), expire_months: Number(s.expire_months || 6), combo_sec: Number(s.combo_sec || 10),
    first_bonus: (s.first_bonus || {}) as Record<string, number>, bulk_bonus: (s.bulk_bonus || {}) as Record<string, number>, bonus_days: Number(s.bonus_days || 30) };
}
// チャージパックごとの付与コイン（2026-12-21から ¥500＝214コインの割合。パックは50〜50,000コインの12段階）
const coinsFor = (st: any, yen: number) => Number(st.pack_coins?.[String(yen)]) || Math.floor(yen / st.yen_per_coin);
// 初回チャージボーナス（2026-12-21）：そのパックのボーナスコイン数（今は50コインのパックだけ＋50）。1アカウント1回・1枚のカード1回
const bonusFor = (st: any, yen: number) => Math.max(0, Math.floor(Number(st.first_bonus?.[String(yen)]) || 0));
// 2回目以降のまとめ買いボーナス（2026-12-21：500コイン以上のパック。初回ボーナスを受け取った支払いには付けない）
const bulkFor = (st: any, yen: number) => Math.max(0, Math.floor(Number(st.bulk_bonus?.[String(yen)]) || 0));
async function bonusUsed(uid: string) { const { data } = await sb.from("first_bonus_claims").select("user_id").eq("user_id", uid).maybeSingle(); return !!data; }
// 支払いに使ったカードの指紋（同じカードなら別のアカウントでも同じ値。初回ボーナスを1枚のカード1回にするため）
async function cardFp(pi: string, live: boolean) {
  const key = live ? KEY_LIVE : KEY_TEST; if (!pi || !key) return null;
  try { const p = await stripe(`payment_intents/${pi}`, { "expand[]": "latest_charge" }, { method: "GET", key }); return p?.latest_charge?.payment_method_details?.card?.fingerprint || null; }
  catch (e) { console.log("cardFp", String(e)); return null; }
}
async function userOf(req: Request) {
  const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!jwt) return null; const { data } = await sb.auth.getUser(jwt); return data.user;
}
async function refundsOf(uid: string) {
  const { data } = await sb.from("gift_sends").select("id,gift_id,price,refunded_at").eq("user_id", uid).eq("status", "refunded").gte("refunded_at", new Date(Date.now() - 864e5).toISOString()).order("refunded_at", { ascending: false }).limit(10);
  return data || [];
}
async function balanceOf(uid: string) {
  const { data } = await sb.from("wallet_lots").select("remaining,expires_at,bonus").eq("user_id", uid).gt("remaining", 0).gt("expires_at", new Date().toISOString()).order("expires_at");
  const total = (data || []).reduce((a: number, r: any) => a + r.remaining, 0);
  const bl = (data || []).filter((r: any) => r.bonus), bonus = bl.reduce((a: number, r: any) => a + r.remaining, 0);   // ボーナスコイン（先に使われる・30日で期限切れ）
  return { balance: total, next_expire: data?.[0] ? { at: data[0].expires_at, amount: data[0].remaining } : null,
    bonus: bonus ? { amount: bonus, expires_at: bl[0].expires_at } : null };
}
// 演出画面がいまつながっているか（つながっていないとギフトは送れない）
async function connected(ch: string) {
  const { data } = await sb.from("overlay_status").select("last_seen").eq("channel_id", ch).maybeSingle();
  return !!data?.last_seen && Date.parse(data.last_seen) > Date.now() - LIVE_SEC * 1000;
}
async function liveStream(ch: string) {
  const { data } = await sb.from("streams").select("id").eq("channel_id", ch).eq("status", "live").limit(1);
  return data?.[0]?.id || null;
}
// 配信が終わったかをYouTubeで確かめて、終わっていたら記録する（同じ配信は30秒に1回まで・1回1単位）
const YT_KEY = Deno.env.get("YOUTUBE_API_KEY") ?? "";
const END_AT = new Map<string, number>();
async function endCheck(sid: string) {
  if (!YT_KEY || Date.now() - (END_AT.get(sid) || 0) < 30e3) return;
  END_AT.set(sid, Date.now()); if (END_AT.size > 500) END_AT.clear();
  try {
    const r = await fetch(`https://www.googleapis.com/youtube/v3/videos?part=liveStreamingDetails&id=${encodeURIComponent(sid)}&key=${YT_KEY}`);
    if (!r.ok) return;
    const it = (await r.json()).items?.[0], ld = it?.liveStreamingDetails;
    if (!it || ld?.actualEndTime) await sb.from("streams").update({ status: it ? "ended" : "none", actual_end_at: ld?.actualEndTime ?? null, updated_at: new Date().toISOString() }).eq("id", sid).eq("status", "live");
  } catch (e) { console.log("endCheck", String(e)); }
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
    await fetch(`${URL0}/realtime/v1/api/broadcast`, { method: "POST", headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, "Content-Type": "application/json" },
      body: JSON.stringify({ messages }) });
  } catch (e) { console.log("notify", String(e)); }
}
// ---- 視聴画面のコメントの受け取り（feed）を軽くする（2026-12-31） ----
//   同じ配信を100人が見ていても、データベースを読むのは1回で済むように、チャンネルごとに少しの間だけ覚えておく
//   live＝配信中か（8秒）、items＝直近10分のコメント（1.5秒。合図で「○番まで来ている」と分かったときは、すぐ読み直す）
type Feed = { liveAt: number; sid: string | null; liveP?: Promise<void>; at: number; items: any[]; max: number; itP?: Promise<void> };
const FEED = new Map<string, Feed>();
function feedOf(ch: string) { let f = FEED.get(ch); if (!f) { if (FEED.size > 1000) FEED.clear(); f = { liveAt: 0, sid: null, at: 0, items: [], max: 0 }; FEED.set(ch, f); } return f; }
async function feedLive(ch: string) {
  const f = feedOf(ch);
  if (Date.now() - f.liveAt > 8e3) await (f.liveP ||= (async () => {
    try { let sid = await liveStream(ch); if (sid && Date.now() - (END_AT.get(sid) || 0) >= 30e3) { await endCheck(sid); sid = await liveStream(ch); } if (sid !== f.sid) { f.at = 0; f.items = []; } f.sid = sid; f.liveAt = Date.now(); } finally { f.liveP = undefined; }
  })());
  return f;
}
async function feedItems(ch: string, f: Feed, want: number) {
  const old = Date.now() - f.at;
  if (old > 1500 || (want > f.max && old > 250)) await (f.itP ||= (async () => {
    try {
      const { data, error } = await sb.from("vbui_comments").select(COLS + ",stream_id,hidden").eq("channel_id", ch).gte("created_at", new Date(Date.now() - 10 * 60e3).toISOString()).order("id", { ascending: false }).limit(200);
      if (error) throw new Error(error.message);
      f.items = (data || []).filter((r: any) => r.stream_id === f.sid && !r.hidden && ["comment", "gift", "rescue"].includes(r.kind)).map(({ stream_id: _s, hidden: _h, ...r }: any) => r).reverse();
      f.max = Number((data as any)?.[0]?.id) || f.max; f.at = Date.now();
    } finally { f.itP = undefined; }
  })());
  return f.items;
}
// 着せ替え：装着中のアイテム（位置・大きさ・動画つき）
async function dressState(ch: string) {
  const { data: eq } = await sb.from("dressup_equip").select("slot,slug,dx,dy,scale").eq("channel_id", ch);
  if (!eq?.length) return [];
  const slugs = eq.map((e: any) => e.slug);
  const { data: items } = await sb.from("dressup_items").select("slug,name,stack_url,gold_stack_url,enabled").in("slug", slugs);
  const { data: own } = await sb.from("dressup_owned").select("slug,qty").eq("channel_id", ch).in("slug", slugs);
  const cnt: Record<string, number> = {}; (own || []).forEach((o: any) => (cnt[o.slug] = (cnt[o.slug] || 0) + (o.qty || 1)));
  const ds = await dressSettings();
  const m = new Map((items || []).map((i: any) => [i.slug, i]));
  return eq.map((e: any) => ({ ...e, ...(m.get(e.slug) || {}), count: cnt[e.slug] || 0, gold: (cnt[e.slug] || 0) >= ds.gold_at })).filter((e: any) => e.enabled && e.stack_url);
}
async function dressSettings() {
  const { data } = await sb.from("app_config").select("value").eq("key", "dress_settings").maybeSingle();
  const s = data?.value ? JSON.parse(data.value) : {};
  return { gold_at: Number(s.gold_at || 100), present_normal: s.present_normal || null, present_normal_open: Number(s.present_normal_open || 1.6), present_gold: s.present_gold || null, present_gold_open: Number(s.present_gold_open || 3) };
}
// Stripe API（フォーム形式）。idem を渡すと同じ処理を2回しない。key はその人に使う鍵（テスト役はテスト用の鍵）
async function stripe(path: string, params: Record<string, string> = {}, o: { method?: string; idem?: string; account?: string; key?: string } = {}) {
  const h: Record<string, string> = { Authorization: `Bearer ${o.key ?? STRIPE_KEY}`, "Content-Type": "application/x-www-form-urlencoded" };
  if (o.idem) h["Idempotency-Key"] = o.idem; if (o.account) h["Stripe-Account"] = o.account;
  const m = o.method || "POST", q = new URLSearchParams(params).toString();
  const r = await fetch(`https://api.stripe.com/v1/${path}${m === "GET" && q ? "?" + q : ""}`, { method: m, headers: h, body: m === "GET" ? undefined : q });
  const d = await r.json(); if (!r.ok) throw new Error(d?.error?.message || `stripe ${r.status}`); return d;
}
// リスナーのStripe上の「お客さま」（カードを保存して次回ワンタップにするため）
async function customerOf(user: any, key: string) {
  const { data } = await sb.from("stripe_customers").select("customer_id").eq("user_id", user.id).maybeSingle();
  if (data?.customer_id) return data.customer_id;
  const c = await stripe("customers", { ...(user.email ? { email: user.email } : {}), "metadata[user_id]": user.id }, { idem: `cust-${user.id}`, key });
  await sb.from("stripe_customers").upsert({ user_id: user.id, customer_id: c.id });
  return c.id;
}
async function savedCard(customer: string, key: string) {
  const l = await stripe("payment_methods", { customer, type: "card", limit: "1" }, { method: "GET", key });
  return l.data?.[0] || null;
}
// Stripeの「本当にStripeから来た知らせか」を確かめる（登録されている署名シークレットのどれかで合えばOK）
async function stripeVerify(payload: string, header: string) {
  const parts = Object.fromEntries(header.split(",").map((p) => p.split("=")));
  const t = parts.t, v1 = header.split(",").filter((p) => p.startsWith("v1=")).map((p) => p.slice(3));
  if (!t || !v1.length || Math.abs(Date.now() / 1000 - Number(t)) > 300) return false;
  for (const secret of STRIPE_WHS) {
    const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${t}.${payload}`));
    const hex = [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
    if (v1.includes(hex)) return true;
  }
  return false;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    // Stripeからの知らせ（署名を確かめてから処理する。同じ知らせは1回しか処理しない）
    const sigHeader = req.headers.get("stripe-signature");
    if (sigHeader) {
      const raw = await req.text();
      if (!STRIPE_WHS.length || !(await stripeVerify(raw, sigHeader))) return j({ error: "bad_signature" }, 400);
      const ev = JSON.parse(raw);
      const { data: seen } = await sb.from("stripe_events").select("id").eq("id", ev.id).maybeSingle();
      if (seen) return j({ received: true, dup: true });
      const o = ev.data?.object || {}; let note = "";
      const credit = async (uid: string, coins: number, ref: string, yen: number, pi: string | null) => {
        const { data, error } = await sb.rpc("wallet_credit", { p_user: uid, p_amount: coins, p_source: "stripe", p_ref: ref, p_yen: yen, p_pi: pi });
        if (error) throw new Error(error.message); note = JSON.stringify(data);
      };
      // テストの知らせ（livemode=false）は、テスト役のアカウントの分だけコインを入れる（本番の利用者にテストのお金で入らないように）
      const okMode = async (uid: string) => {
        if (ev.livemode || IS_TEST_DB) return true;   // 本物の支払い／テスト用データベース
        note = "本番でテストの支払いの知らせが来たが、本番は本物の決済だけなので付与しない（" + uid + "）"; return false;
      };
      // ① チャージ：支払いが「確定」したときだけ、サーバー側でコインを入れる（コンビニ・銀行振込は入金確定の知らせが来るまで入れない）
      // 初回チャージボーナス：支払いが確定してコインを入れたあとに、同じアカウント・同じカードでまだ受け取っていなければ入れる
      //   初回ボーナスが付かなかったとき（アカウントやカードで受け取り済み）は、そのパックのまとめ買いボーナスを入れる（重複はしない）
      const bonus = async (uid: string, coins: number, pi: string | null, bulk = 0) => {
        const days = (await settings()).bonus_days;
        let got = false;
        if (coins > 0) {
          const fp = pi ? await cardFp(pi, !!ev.livemode) : null;
          const { data } = await sb.rpc("wallet_bonus", { p_user: uid, p_coins: coins, p_pi: pi, p_fp: fp, p_days: days });
          got = !!data?.ok; note += " first:" + JSON.stringify(data);
        }
        if (!got && bulk > 0 && pi) { const { data } = await sb.rpc("wallet_bonus_bulk", { p_user: uid, p_coins: bulk, p_pi: pi, p_days: days }); note += " bulk:" + JSON.stringify(data); }
      };
      if (ev.type === "checkout.session.completed" || ev.type === "checkout.session.async_payment_succeeded") {
        if (o.payment_status === "paid" && o.metadata?.user_id && Number(o.metadata?.coins) > 0) { if (await okMode(o.metadata.user_id)) { await credit(o.metadata.user_id, Number(o.metadata.coins), o.id, Number(o.amount_total || 0), o.payment_intent || null); await bonus(o.metadata.user_id, Number(o.metadata.bonus || 0), o.payment_intent || null, Number(o.metadata.bulk || 0)); } }
        else note = "未確定のため付与しない：" + (o.payment_status || "");
      }
      // ② ワンタップのチャージ（保存したカード）
      if (ev.type === "payment_intent.succeeded" && o.metadata?.kind === "quick" && o.metadata?.user_id && Number(o.metadata?.coins) > 0)
        { if (await okMode(o.metadata.user_id)) { await credit(o.metadata.user_id, Number(o.metadata.coins), o.id, Number(o.amount_received || o.amount || 0), o.id); await bonus(o.metadata.user_id, Number(o.metadata.bonus || 0), o.id, Number(o.metadata.bulk || 0)); } }
      // ③ 返金：返金された割合ぶんのコインを回収（使ってしまった分は借りとして記録し、次のチャージから差し引く）
      if (ev.type === "charge.refunded" && o.payment_intent) {
        const { data: lot } = await sb.from("wallet_lots").select("amount,yen").eq("payment_intent", o.payment_intent).eq("bonus", false).order("id").limit(1).maybeSingle();
        if (lot) { const due = Math.ceil(lot.amount * Number(o.amount_refunded || 0) / Math.max(1, Number(o.amount || lot.yen || 1)));
          const { data } = await sb.rpc("wallet_clawback", { p_pi: o.payment_intent, p_coins: due, p_reason: "返金", p_stripe_ref: `${o.id}:${o.amount_refunded}` }); note = JSON.stringify(data); }
        else note = "コインの束が見つからない";
      }
      // ④ チャージバック（カード会社への異議）：その支払いのコインを全部回収
      if (ev.type === "charge.dispute.created" && o.payment_intent) {
        const { data: lot } = await sb.from("wallet_lots").select("amount").eq("payment_intent", o.payment_intent).eq("bonus", false).order("id").limit(1).maybeSingle();
        if (lot) { const { data } = await sb.rpc("wallet_clawback", { p_pi: o.payment_intent, p_coins: lot.amount, p_reason: "チャージバック", p_stripe_ref: o.id }); note = JSON.stringify(data); }
        else note = "コインの束が見つからない";
      }
      if (ev.type === "charge.dispute.closed") note = `チャージバックの結果：${o.status}（勝った場合も自動では戻さない。運営が確認）`;
      // ⑤ 配信者の口座登録の状態（Connect）
      if (ev.type === "account.updated" && o.id) {
        await sb.from("connect_accounts").update({ details_submitted: !!o.details_submitted, payouts_enabled: !!o.payouts_enabled, updated_at: new Date().toISOString() }).eq("stripe_account_id", o.id);
      }
      // ⑥ 配信者の口座への振込の結果（Connect）
      if (["payout.paid", "payout.failed", "payout.canceled"].includes(ev.type) && ev.account) {
        const v = ev.type === "payout.paid" ? { status: "paid", paid_at: new Date().toISOString(), error: null } : { status: "failed", error: o.failure_message || o.failure_code || "振込に失敗しました" };
        const { data: hit } = await sb.from("creator_payouts").update(v).eq("stripe_payout_id", o.id).select("id");
        // 番号を保存する前に知らせが先に着いたときは、振込に付けた印で探す
        if (!hit?.length && Number(o.metadata?.payout_id) > 0) await sb.from("creator_payouts").update({ ...v, stripe_payout_id: o.id }).eq("id", Number(o.metadata.payout_id)).is("stripe_payout_id", null);
      }
      await sb.from("stripe_events").upsert({ id: ev.id, type: ev.type, note: note.slice(0, 500) });
      return j({ received: true });
    }

    const body = await req.json().catch(() => ({}));

    // 演出画面から：「出ました」「出せませんでした（あふれた・古い）」の知らせ。出せなかった分はすぐ返金
    if (body.action === "shown") {
      const { data: k } = await sb.from("overlay_keys").select("channel_id").eq("key", String(body.key || "")).maybeSingle();
      if (!k?.channel_id) return j({ error: "bad_key" }, 403);
      const ids = (a: unknown) => (Array.isArray(a) ? a : []).map(Number).filter((n) => Number.isFinite(n)).slice(0, 100);
      const shown = ids(body.shown), dropped = ids(body.dropped);
      let n = 0, refunded = 0;
      if (shown.length) { const { data } = await sb.rpc("gift_shown", { p_channel: k.channel_id, p_comments: shown }); n = data || 0; }
      // 上の帯に出る大きいギフト（30,000コイン以上）が確定したら、見ている人みんなに合図する（中身は gift_ticker から読む）
      if (n) {
        const { data: tk } = await sb.from("gift_ticker").select("id").eq("channel_id", k.channel_id).gte("unit_price", 30000).gte("created_at", new Date(Date.now() - 60e3).toISOString()).order("id", { ascending: false }).limit(1);
        if (tk?.length) await fetch(`${URL0}/realtime/v1/api/broadcast`, { method: "POST", headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, "Content-Type": "application/json" }, body: JSON.stringify({ messages: [{ topic: "vvticker", event: "new", payload: { id: tk[0].id }, private: false }] }) }).then((r) => r.body?.cancel(), () => {});
      }
      if (dropped.length) {
        const { data: rows } = await sb.from("gift_sends").select("id").eq("channel_id", k.channel_id).eq("status", "sent").in("comment_id", dropped);
        for (const r of rows || []) { const { data } = await sb.rpc("gift_refund", { p_send: r.id, p_reason: String(body.reason || "演出画面で出せなかった").slice(0, 60) }); if (data) refunded++; }
      }
      return j({ ok: true, shown: n, refunded });
    }

    // 確認用：ランダムギフトの結果をたくさん作って、偏りと判定を確かめる（計算だけ。コインも記録も動かない）
    if (body.action === "random_sim") {
      const gid = body.gift_id === "roulette" ? "roulette" : "chinchiro", n = Math.min(20000, Math.max(1, Math.floor(Number(body.n) || 10000)));
      const yaku: Record<string, number> = {}, face = [0, 0, 0, 0, 0, 0], seg = Array(8).fill(0); let bad = 0, rethrow = 0;
      for (let i = 0; i < n; i++) {
        const r = randomResult(gid);
        if (gid === "roulette") { seg[r.seg]++; continue; }
        yaku[r.yaku] = (yaku[r.yaku] || 0) + 1; r.dice.forEach((x: number) => face[x - 1]++);
        if (r.rolls.length !== 1) rethrow++;                                            // 振り直しはない
        const z = r.dice[0] === r.dice[1] && r.dice[1] === r.dice[2];                    // 検算：ゾロ目＝当たり、111＝大当たり、それ以外＝はずれ
        if (r.yaku !== (z ? (r.dice[0] === 1 ? "pin" : "z" + r.dice[0]) : "hazure") || r.rolls[0] !== r.dice.join("")) bad++;
      }
      return j({ ok: true, gift_id: gid, n, yaku, face, seg, bad, rethrow });
    }

    // ---- 着せ替え：OBSの演出画面から、いま装着中のアイテムを聞く ----
    if (body.action === "dress_state") {
      const { data: k } = await sb.from("overlay_keys").select("channel_id").eq("key", String(body.key || "")).maybeSingle();
      if (!k?.channel_id) return j({ error: "bad_key" }, 403);
      return j({ ok: true, equip: await dressState(k.channel_id) });
    }
    // だれでも：着せ替えアイテムの一覧（一覧に出すものだけ）
    if (body.action === "dress_catalog") {
      const { data } = await sb.from("dressup_items").select("slug,name,slot,genre,price,enabled,thumb_url,gold_thumb_url,sort").eq("listed", true).eq("variant", "2d").order("sort");
      // 配信者を指定されたら、その配信者に届いている個数も返す（100個で金・それ以上は贈れない）
      const counts: Record<string, number> = {};
      if (body.channel_id) { const { data: own } = await sb.from("dressup_owned").select("slug,qty").eq("channel_id", String(body.channel_id)); (own || []).forEach((o: any) => (counts[o.slug] = (counts[o.slug] || 0) + (o.qty || 1))); }
      return j({ ok: true, items: data || [], settings: await dressSettings(), counts });
    }

    // だれでも：視聴画面に重ねる「Vぶいから送られたコメント」。ついでに配信が終わっていないかYouTubeで確かめる（1配信30秒に1回まで）
    if (body.action === "feed") {
      const ch = String(body.channel_id || ""); if (!ch) return j({ error: "bad_channel" }, 400);
      const f = await feedLive(ch), after = Number.isInteger(body.after) ? body.after : 0;
      if (!f.sid) return j({ ok: true, live: false, last: after, items: [] });
      if (!after) { const { data: mx } = await sb.from("vbui_comments").select("id").eq("channel_id", ch).order("id", { ascending: false }).limit(1); return j({ ok: true, live: true, last: mx?.[0]?.id || 0, items: [] }); }
      const items = (await feedItems(ch, f, Number.isInteger(body.want) ? body.want : 0)).filter((r: any) => r.id > after).slice(0, 30);
      return j({ ok: true, live: true, last: items.length ? items[items.length - 1].id : after, items });
    }

    const st = await settings();

    // だれでも：ギフト一覧と設定（決済できるかは、見ている人ごと。テスト役はテスト決済）
    if (body.action === "catalog") {
      const { data } = await sb.from("gift_catalog").select("id,name,price,tier,effect,icon,sort,video_url").eq("active", true).order("sort");
      const viewer = await userOf(req).catch(() => null);
      return j({ ok: true, gifts: data || [], coin: st.coin, packs: st.packs, pack_coins: Object.fromEntries(st.packs.map((y: number) => [String(y), coinsFor(st, y)])), yen_per_coin: st.yen_per_coin, expire_months: st.expire_months,
        first_bonus: Object.fromEntries(st.packs.filter((y: number) => bonusFor(st, y) > 0).map((y: number) => [String(y), bonusFor(st, y)])),
        bulk_bonus: Object.fromEntries(st.packs.filter((y: number) => bulkFor(st, y) > 0).map((y: number) => [String(y), bulkFor(st, y)])), bonus_days: st.bonus_days,
        stripe: !!keyFor(viewer), test_pay: IS_TEST_DB && !!KEY_TEST });
    }

    // だれでも：ギフトランキング（この配信／30日）
    if (body.action === "ranking") {
      const ch = String(body.channel_id || ""); if (!ch) return j({ error: "bad_channel" }, 400);
      const sid = String(body.stream_id || "") || (await liveStream(ch)) || "";
      const { data } = await sb.rpc("gift_ranking", { p_channel: ch, p_stream: sid, p_days: 30 });
      return j({ ok: true, ...(data || { stream: [], days: [] }) });
    }

    const user = await userOf(req);
    if (!user) return j({ error: "not_logged_in" }, 401);
    const KEY = keyFor(user);

    if (body.action === "wallet") return j({ ok: true, ...(await balanceOf(user.id)), refunds: await refundsOf(user.id), coin: st.coin, first_bonus_ok: !(await bonusUsed(user.id)) });

    // 1アカウントの今月（日本時間）の課金の合計が50万円を超えていたら、そのあとの購入のたびにカード会社の本人確認を求める（2027-01-01 田岸さん決定）
    //   合計はカードをまたいで数える。超える瞬間の購入（48万円のときの5万円など）は求めない
    const overLimit = async () => {
      const n = new Date(Date.now() + 9 * 3600e3), from = new Date(Date.UTC(n.getUTCFullYear(), n.getUTCMonth(), 1) - 9 * 3600e3).toISOString();
      const { data, error } = await sb.from("wallet_lots").select("yen").eq("user_id", user.id).eq("bonus", false).gte("created_at", from).limit(5000);
      if (error) { console.log("overLimit", error.message); return false; }
      return (data || []).reduce((a, r) => a + Number(r.yen || 0), 0) > ID_CHECK_YEN;
    };

    // チャージ：Stripeの支払いページを作る（終わったら／やめたら、見ていた配信に戻る）
    if (body.action === "checkout") {
      const yen = Number(body.yen);
      if (!st.packs.includes(yen)) return j({ error: "bad_pack" }, 400);
      if (!KEY) return j({ error: "stripe_not_ready" }, 400);
      const coins = coinsFor(st, yen), back = backQ(body), bo = bonusFor(st, yen) && !(await bonusUsed(user.id)) ? bonusFor(st, yen) : 0, bk = bulkFor(st, yen);
      const f = new URLSearchParams({
        mode: "payment", "line_items[0][quantity]": "1", "line_items[0][price_data][currency]": "jpy", "line_items[0][price_data][unit_amount]": String(yen),
        "line_items[0][price_data][product_data][name]": `${st.coin} ${coins.toLocaleString("ja-JP")}${bo ? `（初回ボーナス＋${bo}）` : bk ? `（まとめ買いボーナス＋${bk}）` : ""}`, "line_items[0][price_data][product_data][description]": `有効期限：購入から${st.expire_months}か月`,
        success_url: `${SITE}?charged=1${back}`, cancel_url: `${SITE}?charged=0${back}`, client_reference_id: user.id, "metadata[user_id]": user.id, "metadata[coins]": String(coins), "metadata[bonus]": String(bo), "metadata[bulk]": String(bk),
        "payment_intent_data[metadata][user_id]": user.id, locale: "ja",
        "custom_text[submit][message]": "購入後のキャンセル・払い戻しはできません。",
      });
      if (await overLimit()) {
        f.set("payment_method_options[card][request_three_d_secure]", "challenge");
        f.set("custom_text[submit][message]", "今月のお支払いが50万円を超えているため、カード会社の本人確認があります。購入後のキャンセル・払い戻しはできません。");
      }
      // 次回からワンタップにするため、お客さまに紐づけてカードを保存する（カード番号はStripeだけが持つ）
      try { f.set("customer", await customerOf(user, KEY)); f.set("payment_intent_data[setup_future_usage]", "on_session"); }
      catch (e) { console.log("customer", String(e)); if (user.email) f.set("customer_email", user.email); }
      const r = await fetch("https://api.stripe.com/v1/checkout/sessions", { method: "POST", headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/x-www-form-urlencoded" }, body: f });
      const s = await r.json();
      if (!r.ok) { console.log("stripe", s?.error?.message); return j({ error: "stripe_error" }, 502); }
      return j({ ok: true, url: s.url });
    }
    // 保存したカードがあるか（ワンタップのボタンを出すため）
    if (body.action === "card") {
      if (!KEY) return j({ ok: true, card: null });
      const { data } = await sb.from("stripe_customers").select("customer_id").eq("user_id", user.id).maybeSingle();
      if (!data?.customer_id) return j({ ok: true, card: null });
      const pm = await savedCard(data.customer_id, KEY).catch(() => null);
      return j({ ok: true, card: pm ? { brand: pm.card?.brand, last4: pm.card?.last4 } : null });
    }
    // ワンタップでチャージ（保存したカード）。コインはStripeから「支払い成功」の知らせが来たときにだけ入る
    //   （支払い方法の種類はダッシュボードで管理。payment_method_types は今のStripeでは使えない）
    if (body.action === "quick_charge") {
      const yen = Number(body.yen);
      if (!st.packs.includes(yen)) return j({ error: "bad_pack" }, 400);
      if (!KEY) return j({ error: "stripe_not_ready" }, 400);
      const cus = await customerOf(user, KEY), pm = await savedCard(cus, KEY);
      if (!pm) return j({ error: "no_card" }, 400);
      const coins = coinsFor(st, yen), bo = bonusFor(st, yen) && !(await bonusUsed(user.id)) ? bonusFor(st, yen) : 0, bk = bulkFor(st, yen), check = await overLimit();
      try {
        const pi = await stripe("payment_intents", { amount: String(yen), currency: "jpy", customer: cus, payment_method: pm.id, confirm: "true",
          use_stripe_sdk: "false", return_url: `${SITE}?charged=1${backQ(body)}`, "metadata[user_id]": user.id, "metadata[coins]": String(coins), "metadata[bonus]": String(bo), "metadata[bulk]": String(bk), "metadata[kind]": "quick", ...(check ? { "payment_method_options[card][request_three_d_secure]": "challenge" } : {}),
          description: `${st.coin} ${coins}` }, { idem: `quick-${user.id}-${String(body.nonce || "").slice(0, 40) || crypto.randomUUID()}`, key: KEY });
        if (pi.status === "succeeded" || pi.status === "processing") return j({ ok: true, status: pi.status });
        if (pi.status === "requires_action" && pi.next_action?.redirect_to_url?.url) return j({ ok: true, status: "redirect", check, url: pi.next_action.redirect_to_url.url });   // カード会社の本人確認（3Dセキュア）
        return j({ error: "need_checkout", status: pi.status }, 400);
      } catch (e) { console.log("quick", String(e)); return j({ error: "card_declined", detail: String(e).slice(0, 120) }, 400); }
    }

    // 運営だけ：お試し用のチャージ（Stripeを使わずに残高を入れる）
    if (body.action === "test_charge") {
      if (!ADMINS.includes(user.email || "")) return j({ error: "not_admin" }, 403);
      const to = body.user_id || user.id, amt = Math.min(100000, Math.max(1, Number(body.amount) || 1000));
      await sb.rpc("wallet_credit", { p_user: to, p_amount: amt, p_source: "test", p_ref: null, p_yen: 0 });
      return j({ ok: true, ...(await balanceOf(to)) });
    }

    // ---- 着せ替え：贈る（ふつうのギフトと同じくコインを使う。運営のお試しモードだけはコインなしで記録） ----
    if (body.action === "dress_send") {
      const ch = String(body.channel_id || ""), slug = String(body.slug || "");
      if (testerLock(user, ch) && !body.demo) return j({ error: "test_only_official" }, 403);
      const { data: c } = await sb.from("channels").select("id").eq("id", ch).maybeSingle(); if (!c) return j({ error: "bad_channel" }, 400);
      const { data: ban } = await sb.from("channel_bans").select("id").eq("channel_id", ch).eq("user_id", user.id).limit(1);
      if (ban?.length) return j({ error: "banned" }, 403);
      const { data: p } = await sb.from("profiles").select("nickname").eq("user_id", user.id).maybeSingle();
      const nick = String(p?.nickname || "リスナー").slice(0, 20);
      const qty = Math.min(500, Math.max(1, Math.floor(Number(body.qty) || 1)));
      let r: any;
      if (body.demo && ADMINS.includes(user.email || "")) {          // 運営のお試し：コインは端末の中だけ。贈った記録は残す
        const { data: it } = await sb.from("dressup_items").select("slug,name,thumb_url,gold_thumb_url,enabled").eq("slug", slug).maybeSingle();
        if (!it?.enabled) return j({ error: "not_ready" }, 400);
        const ds = await dressSettings();
        const { data: own } = await sb.from("dressup_owned").select("qty").eq("channel_id", ch).eq("slug", slug);
        const before = (own || []).reduce((a: number, o: any) => a + (o.qty || 1), 0);
        if (before >= ds.gold_at) return j({ error: "complete", total: before }, 400);
        const q = Math.min(qty, ds.gold_at - before);
        await sb.from("dressup_owned").insert({ channel_id: ch, slug: it.slug, from_user: user.id, from_nick: nick, qty: q });
        const cmb = Math.max(q, Number(body.combo) || q);
        r = { ok: true, item: it, balance: null, qty: q, combo: cmb, total: before + q, gold: before + q >= ds.gold_at };
      } else {
        const { data, error } = await sb.rpc("dress_spend", { p_user: user.id, p_channel: ch, p_stream: await liveStream(ch), p_slug: slug, p_nick: nick, p_qty: qty });
        if (error) return j({ error: "db", detail: error.message }, 500);
        if (data?.error) return j(data, 400);
        r = data;
      }
      await notify(ch, "dress_gift", { nick, slug: r.item.slug, name: r.item.name, thumb_url: r.item.thumb_url, gold_thumb_url: r.item.gold_thumb_url, combo: r.combo, qty: r.qty, total: r.total, gold: r.gold });
      return j({ ok: true, item: r.item, balance: r.balance, qty: r.qty, combo: r.combo, total: r.total, gold: r.gold });
    }
    // ---- 着せ替え：クローゼット（配信者本人か運営だけ） ----
    if (body.action === "closet" || body.action === "equip") {
      const ch = String(body.channel_id || "");
      const { data: c } = await sb.from("channels").select("id,owner_user_id").eq("id", ch).maybeSingle();
      if (!c || (c.owner_user_id !== user.id && !ADMINS.includes(user.email || ""))) return j({ error: "not_owner" }, 403);
      if (body.action === "equip") {
        const slot = String(body.slot || ""); if (!["head", "hand", "back"].includes(slot)) return j({ error: "bad_slot" }, 400);
        if (!body.slug) await sb.from("dressup_equip").delete().eq("channel_id", ch).eq("slot", slot);
        else {
          const { data: own } = await sb.from("dressup_owned").select("id").eq("channel_id", ch).eq("slug", String(body.slug)).limit(1);
          const { data: it } = await sb.from("dressup_items").select("slot,enabled").eq("slug", String(body.slug)).maybeSingle();
          if (!own?.length || !it?.enabled || it.slot !== slot) return j({ error: "not_owned" }, 400);
          const num = (v: unknown, lo: number, hi: number, d: number) => { const n = Number(v); return Number.isFinite(n) ? Math.min(hi, Math.max(lo, n)) : d; };
          await sb.from("dressup_equip").upsert({ channel_id: ch, slot, slug: String(body.slug), dx: num(body.dx, -0.5, 0.5, 0), dy: num(body.dy, -0.5, 0.5, 0), scale: num(body.scale, 0.3, 3, 1), updated_at: new Date().toISOString() });
        }
        await notify(ch, "dress", { equip: await dressState(ch) });
      }
      const { data: owned } = await sb.from("dressup_owned").select("slug,from_nick,qty,created_at").eq("channel_id", ch).order("created_at", { ascending: false }).limit(500);
      const { data: items } = await sb.from("dressup_items").select("slug,name,slot,genre,listed,variant,sort,thumb_url,gold_thumb_url,enabled").order("sort");
      return j({ ok: true, owned: owned || [], items: items || [], equip: await dressState(ch), gold_at: (await dressSettings()).gold_at });
    }

    // ギフトを送る
    if (body.action === "send") {
      const ch = String(body.channel_id || ""), gid = String(body.gift_id || "");
      if (testerLock(user, ch)) return j({ error: "test_only_official" }, 403);
      // 送る前の確かめは、順番待ちにせず同時に聞く（2026-12-31 早く届けるため）
      const [conn, sid, { data: ban }, { data: p }, { count: recent }] = await Promise.all([
        connected(ch), liveStream(ch),
        sb.from("channel_bans").select("id").eq("channel_id", ch).eq("user_id", user.id).limit(1),
        sb.from("profiles").select("nickname,avatar_url").eq("user_id", user.id).maybeSingle(),
        sb.from("gift_sends").select("id", { count: "exact", head: true }).eq("user_id", user.id).gte("created_at", new Date(Date.now() - 10e3).toISOString()),
      ]);
      if (!conn) return j({ error: "not_connected" }, 400);   // 演出が出ないときは送れない
      if (!sid) return j({ error: "not_live" }, 400);
      if (ban?.length) return j({ error: "banned" }, 403);
      if (!p) return j({ error: "no_profile" }, 400);
      const nick = String(p.nickname || "リスナー").slice(0, 20);
      // 連打は画面側で数件ずつまとめて送ってくる。まとめ送りが10秒に60回を超えたら少し待ってもらう（残高は減らさない）
      if ((recent || 0) >= 60) return j({ error: "too_fast" }, 429);
      const qty = Math.min(500, Math.max(1, Math.floor(Number(body.qty) || 1)));
      const random = RANDOM_GIFTS.has(gid);
      // 1回ぶん送る。ランダムギフトは、ここで結果を決めて記録し、演出画面には決まった結果だけを渡す
      const once = async (q: number): Promise<any> => {
        const { data: r, error } = await sb.rpc("gift_spend", { p_user: user.id, p_channel: ch, p_stream: sid, p_gift: gid, p_nick: nick, p_qty: q });
        if (error) return { err: { error: "db", detail: error.message }, code: 500 };
        if (r?.error) return { err: r, code: 400 };
        const res = random ? randomResult(gid) : null;
        if (res) await sb.from("gift_sends").update({ result: res }).eq("id", r.send_id);   // 出目3個と結果（当たり／大当たり／はずれ）を記録
        // 3秒以内の続きはコンボ（×N）。数はデータベースで数える（ランダムギフトは1回ずつ演出するのでコンボなし）
        const combo = res ? 1 : Number(r.combo) || r.qty;
        const { data: row } = await sb.from("vbui_comments").insert({ channel_id: ch, stream_id: sid, user_id: user.id, nickname: nick, avatar_url: p.avatar_url,
          body: `gift:${r.gift.id}:${combo}:${r.qty}${res ? ":" + resultCode(gid, res) : ""}`, kind: "gift" }).select(COLS).single();
        if (row) { await sb.from("gift_sends").update({ comment_id: row.id }).eq("id", r.send_id); await notify(ch, "items", { items: [row] }); }
        else await sb.rpc("gift_refund", { p_send: r.send_id, p_reason: "演出画面に送れなかった" });   // 届けられなかったらその場で返金
        return { r, row, combo };
      };
      if (random) {   // ランダムギフト：まとめて押されても1回ずつ（一度に20回まで）
        let first: any = null, sent = 0;
        for (let i = 0; i < Math.min(qty, 20); i++) { const o = await once(1); if (o.err) { if (!first) return j(o.err, o.code); break; } first ||= o; if (o.row) sent++; }
        return j({ ok: true, balance: (await balanceOf(user.id)).balance, combo: sent, qty: sent, gift: first.r.gift, refunded: sent === 0 });
      }
      const o = await once(qty); if (o.err) return j(o.err, o.code);
      const { r, row, combo } = o;
      return j({ ok: true, balance: row ? r.balance : r.balance + r.gift.price * r.qty, combo, qty: row ? r.qty : 0, gift: r.gift, send_id: r.send_id, refunded: !row });
    }
    return j({ error: "bad_action" }, 400);
  } catch (e) {
    console.log("gift error", String(e));
    return j({ error: "server" }, 500);
  }
});

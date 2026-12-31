import { createClient } from "npm:@supabase/supabase-js@2";

// 配信者の収益・紹介・口座登録（Stripe Connect）・払い出し
//   口座番号や本人確認情報はStripeのページで入力してもらい、Vぶいでは持たない
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, URL0 = Deno.env.get("SUPABASE_URL")!;
const sb = createClient(URL0, SERVICE);
// 2026-12-20 ローンチ：本番のデータベースでは本番の鍵（STRIPE_LIVE_SECRET_KEY）があればそれを使う。テスト用データベースはテストの鍵
const IS_TEST_DB = (Deno.env.get("SUPABASE_URL") || "").includes("mlsgbbgbrwseqswtypzr");
const STRIPE_KEY = (!IS_TEST_DB && Deno.env.get("STRIPE_LIVE_SECRET_KEY")) || Deno.env.get("STRIPE_SECRET_KEY") || "";
const SITE = "https://vvbuibui.com/";
const ADMINS = ["sinjin.vtuber.lab@gmail.com", "core.tagishi@gmail.com"];
// 招待コードを入れられるのは、本人登録から7日以内（2026-12-16 田岸さん：30日→7日）
const REF_DAYS = 7;

async function stripe(path: string, params: Record<string, string> = {}, o: { method?: string; idem?: string; account?: string; version?: string } = {}) {
  if (!STRIPE_KEY) throw new Error("stripe_not_ready");
  const h: Record<string, string> = { Authorization: `Bearer ${STRIPE_KEY}`, "Content-Type": "application/x-www-form-urlencoded" };
  if (o.idem) h["Idempotency-Key"] = o.idem; if (o.account) h["Stripe-Account"] = o.account; if (o.version) h["Stripe-Version"] = o.version;
  const m = o.method || "POST", q = new URLSearchParams(params).toString();
  const r = await fetch(`https://api.stripe.com/v1/${path}${m === "GET" && q ? "?" + q : ""}`, { method: m, headers: h, body: m === "GET" ? undefined : q });
  const d = await r.json();
  // sure＝Stripeがはっきり断った（何も起きていない）とわかる失敗。通信の失敗やStripe側の不調は、起きたかどうかわからないので false
  if (!r.ok) throw Object.assign(new Error(d?.error?.message || `stripe ${r.status}`), { sure: r.status >= 400 && r.status < 500 && r.status !== 409 && r.status !== 429, code: d?.error?.code });
  return d;
}
const cfg = async (key: string) => { const { data } = await sb.from("app_config").select("value").eq("key", key).maybeSingle(); return data?.value ? JSON.parse(data.value) : {}; };
// 紹介コード：8文字（読み間違えやすい字は使わない）
const newCode = () => { const A = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; const b = crypto.getRandomValues(new Uint8Array(8)); return [...b].map((x) => A[x % A.length]).join(""); };
async function codeOf(ch: string) {
  const { data } = await sb.from("referral_codes").select("code").eq("channel_id", ch).maybeSingle();
  if (data?.code) return data.code;
  for (let i = 0; i < 5; i++) { const code = newCode(); const { error } = await sb.from("referral_codes").insert({ channel_id: ch, code }); if (!error) return code; }
  return null;
}
// 日本時間の今月1日0時
const jstMonthStart = () => { const n = new Date(Date.now() + 9 * 3600e3); n.setUTCDate(1); n.setUTCHours(0, 0, 0, 0); return new Date(n.getTime() - 9 * 3600e3).toISOString(); };
const jstDay = (iso: string) => new Date(Date.parse(iso) + 9 * 3600e3).toISOString().slice(0, 10);
// 口座登録の質問を減らすため、先に入れておく内容（個人・チャンネルのURL・何の売上か）。2026-12-11 テストの声
const prefill = (ch: string) => ({
  business_type: "individual",
  "business_profile[url]": `https://www.youtube.com/channel/${ch}`,
  "business_profile[product_description]": "YouTubeでのVTuber配信活動。視聴者からVぶい（vvbuibui.com）経由で届くギフトの報酬を受け取ります。",
  "business_profile[mcc]": "7929",
});

// ===== 振込（2027-01-01 作り直し） =====
//   流れ：creator_payouts（月末締めで作る）→ Vぶい → 配信者のStripe口座（transfer）→ 銀行口座（payout）
//   二重に出さないための決まり
//     ① payout_claim で「処理中」の印が取れたものだけ進める（2回押しても1つだけ）
//     ② Stripeに出す前に、同じ番号（payout_id）のものがもう出ていないかをStripeに聞く。あればそれを使う
//        （Stripeの二重防止キーは24時間で消えるので、それだけには頼らない）
//     ③ 銀行への振込をもう出したものは、出し直さずに結果を聞く。やり直すのは「失敗」とはっきりしたものだけ
type P = { id: number; channel_id: string; net: number; status: string; stripe_transfer_id: string | null; stripe_payout_id: string | null; attempt: number };
const now = () => new Date().toISOString();
const setP = async (id: number, v: Record<string, unknown>) => { const { error } = await sb.from("creator_payouts").update(v).eq("id", id); if (error) throw new Error("db:" + error.message); };
const acctOf = async (ch: string) => (await sb.from("connect_accounts").select("stripe_account_id,payouts_enabled").eq("channel_id", ch).maybeSingle()).data;
const DEAD = ["failed", "canceled"];
const failWhy = (o: any) => o?.failure_message || o?.failure_code || (o?.status === "canceled" ? "振込が取り消されました" : "振込に失敗しました");

async function bankState(p: P, account: string, po: any) {
  if (po.status === "paid") { await setP(p.id, { status: "paid", paid_at: now(), stripe_payout_id: po.id, claimed_at: null, error: null }); return "paid"; }
  if (DEAD.includes(po.status)) { await setP(p.id, { status: "failed", stripe_payout_id: po.id, claimed_at: null, error: String(failWhy(po)).slice(0, 300) }); return "failed"; }
  await setP(p.id, { status: "transferred", stripe_payout_id: po.id, claimed_at: null, error: null }); return "sent";
}
async function sendOne(id: number, retry = false) {
  const { data: got, error: ce } = await sb.rpc("payout_claim", { p_id: id, p_retry: retry }); if (ce) throw new Error("db:" + ce.message);
  const p = (got || [])[0] as P | undefined; if (!p) return { id, skip: "処理中か、もう出しています" };
  try {
    const acct = await acctOf(p.channel_id);
    if (!acct?.payouts_enabled) { await setP(p.id, { claimed_at: null }); return { id, skip: "口座未登録" }; }
    const amount = String(Math.floor(Number(p.net))), group = `payout-${p.id}`, account = acct.stripe_account_id;
    if (!(Number(amount) > 0)) { await setP(p.id, { claimed_at: null, error: "金額が0円以下です" }); return { id, error: "金額が0円以下です" }; }
    let tr = p.stripe_transfer_id;
    if (!tr) {
      const l = await stripe("transfers", { transfer_group: group, limit: "10" }, { method: "GET" });
      const t = (l.data || []).find((x: any) => !x.reversed) || await stripe("transfers", { amount, currency: "jpy", destination: account, transfer_group: group, "metadata[payout_id]": String(p.id) }, { idem: `${group}-transfer-${p.attempt}` });
      tr = t.id; await setP(p.id, { status: "transferred", stripe_transfer_id: tr, transferred_at: now() });
    }
    // この番号の振込がもう出ていないか（失敗・取り消しは除く）
    const pl = await stripe("payouts", { limit: "100" }, { method: "GET", account });
    const po = (pl.data || []).find((x: any) => String(x.metadata?.payout_id || "") === String(p.id) && !DEAD.includes(x.status))
      || await stripe("payouts", { amount, currency: "jpy", "metadata[payout_id]": String(p.id) }, { idem: `${group}-bank-${p.attempt}`, account });
    return { id, ok: true, state: await bankState(p, account, po) };
  } catch (e) {
    const er = e as any, msg = String(er?.message || e).slice(0, 300);
    // はっきり断られたときだけ番号を進める（次は新しいキーで出せる）。起きたかわからないときは同じキーのまま、印は10分後に外れる
    await sb.from("creator_payouts").update(er?.sure ? { error: msg, claimed_at: null, attempt: p.attempt + 1 } : { error: msg }).eq("id", p.id);
    return { id, error: msg };
  }
}
// 出した振込の結果をStripeに聞く（知らせが届かなかったときの用心）
async function syncPayouts() {
  const { data } = await sb.from("creator_payouts").select("id,channel_id,net,status,stripe_transfer_id,stripe_payout_id,attempt").eq("status", "transferred").not("stripe_payout_id", "is", null).limit(200);
  for (const p of (data || []) as P[]) try {
    const a = await acctOf(p.channel_id); if (!a) continue;
    await bankState(p, a.stripe_account_id, await stripe(`payouts/${p.stripe_payout_id}`, {}, { method: "GET", account: a.stripe_account_id }));
  } catch (e) { console.log("sync", p.id, String(e)); }
}
// 下限に届いていて口座がまだ使えない人の状態を、Stripeに聞き直す（登録したばかりの人を取りこぼさない）
async function refreshAccounts() {
  const { data } = await sb.from("connect_accounts").select("channel_id,stripe_account_id").eq("payouts_enabled", false).limit(200);
  for (const c of data || []) try {
    const a = await stripe(`accounts/${c.stripe_account_id}`, {}, { method: "GET" });
    await sb.from("connect_accounts").update({ details_submitted: !!a.details_submitted, payouts_enabled: !!a.payouts_enabled, updated_at: now() }).eq("channel_id", c.channel_id);
  } catch (e) { console.log("acct", String(e)); }
}
const waiting = async () => ((await sb.from("creator_payouts").select("id,channel_id,net,status,stripe_transfer_id,stripe_payout_id,attempt").in("status", ["pending", "transferred"]).is("stripe_payout_id", null).order("id")).data || []) as P[];
const available = async () => { const b = await stripe("balance", {}, { method: "GET" }); return Number((b.available || []).find((x: any) => x.currency === "jpy")?.amount || 0); };
// まとめて振り込む。残高が足りないときは、1件も出さずに止める（一部の人だけ届くのを防ぐ）
async function runAll(expect?: { n: number; total: number }) {
  const ready: P[] = [], skipped: unknown[] = [];
  for (const p of await waiting()) { if ((await acctOf(p.channel_id))?.payouts_enabled) ready.push(p); else skipped.push({ id: p.id, skip: "口座未登録" }); }
  const total = ready.reduce((a, p) => a + Math.floor(Number(p.net)), 0), need = ready.filter((p) => !p.stripe_transfer_id).reduce((a, p) => a + Math.floor(Number(p.net)), 0);
  if (expect && (expect.n !== ready.length || expect.total !== total)) return { error: "changed", n: ready.length, total };
  if (!ready.length) return { ok: true, n: 0, total: 0, results: skipped };
  const have = await available(); if (have < need) return { error: "short", need, have, n: ready.length, total };
  const results: unknown[] = [...skipped]; for (const p of ready) results.push(await sendOne(p.id));
  return { ok: true, n: ready.length, total, results };
}
const saveCfg = async (v: Record<string, unknown>) => { const s = await cfg("payout_settings"); await sb.from("app_config").update({ value: JSON.stringify({ ...s, ...v }) }).eq("key", "payout_settings"); };
// 2回目からは自動：1回でも銀行への振込が「完了」していて、止めていなければ自動
const autoOn = async (s: any) => { const { count } = await sb.from("creator_payouts").select("id", { count: "exact", head: true }).eq("status", "paid"); return (count || 0) > 0 && !s.auto_stop; };
// 配信者にこれから払う分の合計（まだStripe口座へ移していないもの）
async function owed() {
  let a = 0;
  for (let i = 0; i < 100; i++) { const { data } = await sb.from("gift_sends").select("creator_share").neq("status", "refunded").is("payout_id", null).order("id").range(i * 1000, i * 1000 + 999); for (const r of data || []) a += Number(r.creator_share || 0); if ((data || []).length < 1000) break; }
  for (const p of await waiting()) if (!p.stripe_transfer_id) a += Number(p.net);
  return Math.ceil(a);
}
// 振り込んだあとに取り消された取引の取り分のうち、まだ差し引いていない額。当面は運営が負担するので、deduct_from が入るまでは0（2027-01-01 田岸さん）
const debtOf = async (ch: string) => { const { deduct_from: df } = await cfg("payout_settings"); if (!df) return 0; const { data } = await sb.from("gift_share_voids").select("yen").eq("channel_id", ch).eq("state", "already_paid").is("settled_payout_id", null).gte("created_at", df); return Math.ceil((data || []).reduce((a, r) => a + Number(r.yen || 0), 0)); };
const BV = "2025-09-30.clover";
const payoutPlan = async () => { try { return (await stripe("balance_settings", {}, { method: "GET", version: BV }))?.payments?.payouts || null; } catch (e) { return { error: String((e as any)?.message || e).slice(0, 200) }; } };
// 運営の売上が自動で引き出されても、配信者に払う分はStripeに残るようにする
const keepFor = (n: number) => stripe("balance_settings", { "payments[payouts][minimum_balance_by_currency][jpy]": String(n) }, { version: BV });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    // ---- 毎日0:40の自動処理（定期処理の合言葉が合うときだけ） ----
    const ct = req.headers.get("x-cron-token");
    if (ct) {
      const { data: okc } = await sb.rpc("check_cron_token", { t: ct }); if (!okc) return j({ error: "forbidden" }, 403);
      const b0 = await req.json().catch(() => ({})); if (b0.action !== "payout_cron") return j({ error: "bad_action" }, 400);
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      const s = await cfg("payout_settings"), day = Number(jstDay(now()).slice(8, 10)), log: Record<string, unknown> = { at: now(), day };
      await syncPayouts();
      if (day <= 5) {
        await refreshAccounts();
        log.close = (await sb.rpc("payout_close", { p_month: null })).data;
        log.run = (await autoOn(s)) ? await runAll() : { manual: true, waiting: (await waiting()).length };
      }
      if (s.keep) try { const n = await owed(), pl: any = await payoutPlan(); if (Number(pl?.minimum_balance_by_currency?.jpy || 0) !== n) await keepFor(n); log.keep = n; } catch (e) { log.keep_error = String(e).slice(0, 200); }
      await sb.from("app_config").upsert({ key: "payout_last", value: JSON.stringify(log).slice(0, 8000) });
      return j({ ok: true, ...log });
    }
    const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: { user } } = await sb.auth.getUser(jwt);
    if (!user) return j({ error: "not_logged_in" }, 401);
    const admin = ADMINS.includes(user.email || "");
    const body = await req.json().catch(() => ({}));
    // 自分のチャンネルか（運営は全部見られる）
    const ownCh = async (ch: string) => {
      const { data: c } = await sb.from("channels").select("id,title,owner_user_id").eq("id", ch).maybeSingle();
      return c && (c.owner_user_id === user.id || admin) ? c : null;
    };

    // ---- 紹介：チャンネルに紹介コードを結びつける ----
    //   ・紹介リンクから来た人は、本人登録のときに自動で呼ばれる（channel_id なし＝登録したばかりの自分のチャンネル全部）
    //   ・収益画面でコードを手入力したとき（channel_id あり＝そのチャンネルだけ。結果を細かく返す）
    //   ※ 2026-12-01から、紹介は人数の記録だけ（還元率には反映しない）
    if (body.action === "referral_claim") {
      const code = String(body.code || "").toUpperCase().replace(/[^A-Z0-9]/g, "").slice(0, 16);
      const one = !!body.channel_id;
      const { data: rc } = await sb.from("referral_codes").select("channel_id").eq("code", code).maybeSingle();
      if (!rc) return j({ error: "bad_code" }, 400);
      const { data: rch } = await sb.from("channels").select("owner_user_id").eq("id", rc.channel_id).maybeSingle();
      if (rch?.owner_user_id === user.id) return j({ error: "own_code" }, 400);          // 自分のコードは使えない
      let q = sb.from("channels").select("id,registered_at").eq("owner_user_id", user.id).eq("registered", true);
      if (one) q = q.eq("id", String(body.channel_id));
      const { data: mine } = await q;
      const recent = (mine || []).filter((c) => c.id !== rc.channel_id && c.registered_at && Date.parse(c.registered_at) > Date.now() - REF_DAYS * 864e5);
      if (one && !recent.length) return j({ error: (mine || []).length ? "too_late" : "not_owner" }, 400);
      const res: { id: string; ok: boolean; error?: string }[] = [];
      for (const c of recent) {
        // おたがいに紹介しあうのはできない
        const { data: mu } = await sb.from("referrals").select("referred_channel_id").eq("referred_channel_id", rc.channel_id).eq("referrer_channel_id", c.id).maybeSingle();
        if (mu) { res.push({ id: c.id, ok: false, error: "mutual" }); continue; }
        const { error } = await sb.from("referrals").insert({ referred_channel_id: c.id, referrer_channel_id: rc.channel_id, code });
        res.push({ id: c.id, ok: !error, ...(error ? { error: "already" } : {}) });
      }
      if (one && !res[0]?.ok) return j({ error: res[0]?.error || "already" }, 400);
      if (one) { const { data: t } = await sb.from("channels").select("title").eq("id", rc.channel_id).maybeSingle(); return j({ ok: true, referrer: t?.title || "" }); }
      return j({ ok: true, results: res });
    }

    // ---- 収益ページ（配信者本人と運営だけ） ----
    if (body.action === "earnings") {
      const c = await ownCh(String(body.channel_id || "")); if (!c) return j({ error: "not_owner" }, 403);
      const ps = await cfg("payout_settings");
      // 配信者には「獲得Vコイン数 × 還元率」だけを見せる（コインの円換算や決済手数料は返さない・2026-12-16）
      const { data: rows } = await sb.from("gift_sends").select("id,created_at,gift_id,qty,price,void_coins,creator_rate,creator_share,status,payout_id,nickname,user_id")
        .eq("channel_id", c.id).neq("status", "refunded").order("created_at", { ascending: false }).limit(300);
      const ids = [...new Set((rows || []).map((r) => r.gift_id))];
      const { data: cat } = await sb.from("gift_catalog").select("id,name,icon").in("id", ids.length ? ids : ["-"]);
      const nm = new Map((cat || []).map((g) => [g.id, g]));
      // 誰からのギフトか（名前をタップでメッセージを送れるように、メッセージ用の鍵も返す。2026-12-16 田岸さん）
      const uids = [...new Set((rows || []).map((r: any) => r.user_id).filter(Boolean))];
      const { data: profs } = uids.length ? await sb.from("profiles").select("user_id,dm_key").in("user_id", uids) : { data: [] as any[] };
      const keyOf = new Map((profs || []).map((p: any) => [p.user_id, p.dm_key]));
      const { data: unpaidRows } = await sb.from("gift_sends").select("creator_share").eq("channel_id", c.id).neq("status", "refunded").is("payout_id", null);
      const debt = await debtOf(c.id), unpaid = Math.max(0, Math.floor((unpaidRows || []).reduce((a, r) => a + Number(r.creator_share || 0), 0)) - debt);
      // なくなった取引（カード会社の取り消し・返金）。だれの支払いかは返さない
      const { data: vr } = await sb.from("gift_share_voids").select("send_id,coins,yen,reason,state,settled_payout_id,created_at").eq("channel_id", c.id).order("id", { ascending: false }).limit(30);
      const vs = [...new Set((vr || []).map((v) => v.send_id))];
      const { data: vg } = vs.length ? await sb.from("gift_sends").select("id,created_at").in("id", vs) : { data: [] as any[] }; const vat = new Map((vg || []).map((g: any) => [g.id, g.created_at]));
      const voids = (vr || []).filter((v) => v.state === "removed" || v.settled_payout_id || (ps.deduct_from && v.created_at >= ps.deduct_from)).map((v) => ({ at: v.created_at, gift_at: vat.get(v.send_id) || null, coins: v.coins, yen: Number(v.yen), card: v.reason === "チャージバック", state: v.state === "removed" ? "before" : v.settled_payout_id ? "done" : "next" }));
      // 今月の獲得コイン（日ごと）：円ではなくコインの数で見せる
      const { data: mrows } = await sb.from("gift_sends").select("created_at,price,void_coins").eq("channel_id", c.id).neq("status", "refunded").gte("created_at", jstMonthStart()).limit(20000);
      const dm = new Map<string, { coins: number; n: number }>(); let month_coins = 0;
      for (const r of mrows || []) { const d = jstDay(r.created_at), v = dm.get(d) || { coins: 0, n: 0 }; const cn = Number(r.price || 0) - Number(r.void_coins || 0); v.coins += cn; v.n++; dm.set(d, v); month_coins += cn; }
      const daily = [...dm].sort((a, b) => b[0].localeCompare(a[0])).map(([d, v]) => ({ d, ...v }));
      const { data: payouts } = await sb.from("creator_payouts").select("id,period_month,gross,deduct,fee,net,status,created_at,transferred_at,paid_at").eq("channel_id", c.id).neq("status", "canceled").order("period_month", { ascending: false }).limit(24);
      const { data: ref } = await sb.rpc("referral_status", { p_channel: c.id });
      const { data: acct } = await sb.from("connect_accounts").select("details_submitted,payouts_enabled").eq("channel_id", c.id).maybeSingle();
      // このチャンネルを紹介してくれた人（いれば）と、紹介コードを入れられる期限
      const { data: rb } = await sb.from("referrals").select("referrer_channel_id").eq("referred_channel_id", c.id).maybeSingle();
      let referred_by: { title: string } | null = null;
      if (rb) { const { data: rr } = await sb.from("channels").select("title").eq("id", rb.referrer_channel_id).maybeSingle(); referred_by = { title: rr?.title || "" }; }
      const { data: reg } = await sb.from("channels").select("registered_at").eq("id", c.id).maybeSingle();
      const enter_until = reg?.registered_at ? new Date(Date.parse(reg.registered_at) + REF_DAYS * 864e5).toISOString() : null;
      const can_enter = !referred_by && !!enter_until && Date.parse(enter_until) > Date.now();
      return j({ ok: true, channel: { id: c.id, title: c.title }, unpaid, debt, voids, month_coins, daily, min_yen: ps.min_yen ?? 1000, fee_yen: ps.fee_yen ?? 250, pay_day: ps.pay_day ?? 5,
        referral: { ...(ref || {}), code: await codeOf(c.id), link: `${SITE}?ref=`, referred_by, can_enter, enter_until },
        account: acct || null, stripe: !!STRIPE_KEY, payouts: payouts || [],
        items: (rows || []).map((r) => ({ at: r.created_at, gift: r.gift_id.startsWith("dress:") ? "着せ替え" : nm.get(r.gift_id)?.name || r.gift_id, icon: nm.get(r.gift_id)?.icon || "🎁",
          qty: r.qty, coins: r.price - (r.void_coins || 0), ...(r.void_coins ? { void: true } : {}), rate: Number(r.creator_rate), share: Number(r.creator_share), paid: !!r.payout_id,
          from: r.nickname || "リスナー", k: keyOf.get(r.user_id) || null })) });
    }

    // ---- 口座登録のおすすめ：未払いの残高があるのに、受け取り口座がまだのチャンネル（自分の分だけ） ----
    if (body.action === "pay_nudge") {
      const ps = await cfg("payout_settings"), { data: mine } = await sb.from("channels").select("id").eq("owner_user_id", user.id).eq("registered", true).limit(20);
      const out: { id: string; unpaid: number; started: boolean }[] = [];
      for (const c of mine || []) {
        const { data: a } = await sb.from("connect_accounts").select("payouts_enabled").eq("channel_id", c.id).maybeSingle(); if (a?.payouts_enabled) continue;
        const { data: g } = await sb.from("gift_sends").select("creator_share").eq("channel_id", c.id).neq("status", "refunded").is("payout_id", null).limit(1000);
        const unpaid = Math.floor((g || []).reduce((x, r) => x + Number(r.creator_share || 0), 0)) - await debtOf(c.id); if (unpaid > 0) out.push({ id: c.id, unpaid, started: !!a });
      }
      return j({ ok: true, min_yen: ps.min_yen ?? 1000, pay_day: ps.pay_day ?? 5, list: out });
    }

    // ---- 口座登録・変更：StripeのページへのURLを作る ----
    if (body.action === "connect_onboard") {
      const c = await ownCh(String(body.channel_id || "")); if (!c) return j({ error: "not_owner" }, 403);
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      let { data: acct } = await sb.from("connect_accounts").select("stripe_account_id,details_submitted").eq("channel_id", c.id).maybeSingle();
      if (!acct) {
        const base = { type: "express", country: "JP", ...(user.email ? { email: user.email } : {}),
          "capabilities[transfers][requested]": "true", "settings[payouts][schedule][interval]": "manual",   // 振込はVぶいが毎月5日払いで行う
          "metadata[channel_id]": c.id, "metadata[user_id]": user.id };
        // 先入れ付きで作る。Stripeに断られたら、先入れなしで作り直す（登録できなくなるのを防ぐ）。同じ人の二重作成を防ぐキーに user.id を入れる（テストで作り直したときに古い口座が返ってこないように）
        const a = await stripe("accounts", { ...base, ...prefill(c.id) }, { idem: `acct4-${c.id}-${user.id}` })
          .catch((e) => { console.log("prefill create", String(e)); return stripe("accounts", base, { idem: `acct5-${c.id}-${user.id}` }); });
        await sb.from("connect_accounts").insert({ channel_id: c.id, owner_user_id: user.id, stripe_account_id: a.id });
        acct = { stripe_account_id: a.id, details_submitted: false };
      } else if (!acct.details_submitted) {
        // 登録の途中の人にも、あとから先入れ（入っていない項目だけStripeが聞く）
        try { await stripe(`accounts/${acct.stripe_account_id}`, prefill(c.id)); } catch (e) { console.log("prefill", String(e)); }
      }
      // 口座登録はSafariなど外のブラウザで開くので、戻り先は「アプリに戻ってください」の案内ページ（2026-12-16）
      const lk = { account: acct.stripe_account_id, type: "account_onboarding", refresh_url: `${SITE}payout-done.html?s=refresh`, return_url: `${SITE}payout-done.html?s=done` };
      const link = await stripe("account_links", { ...lk, "collection_options[fields]": "currently_due" }).catch(() => stripe("account_links", lk));
      return j({ ok: true, url: link.url });
    }
    // 口座登録の状態を取り直す（Stripeのページから戻ってきたとき）
    if (body.action === "connect_refresh") {
      const c = await ownCh(String(body.channel_id || "")); if (!c) return j({ error: "not_owner" }, 403);
      const { data: acct } = await sb.from("connect_accounts").select("stripe_account_id").eq("channel_id", c.id).maybeSingle();
      if (!acct || !STRIPE_KEY) return j({ ok: true, account: null });
      const a = await stripe(`accounts/${acct.stripe_account_id}`, {}, { method: "GET" });
      const v = { details_submitted: !!a.details_submitted, payouts_enabled: !!a.payouts_enabled, updated_at: new Date().toISOString() };
      await sb.from("connect_accounts").update(v).eq("channel_id", c.id);
      return j({ ok: true, account: v });
    }

    // ===== ここから運営だけ =====
    if (!admin) return j({ error: "bad_action" }, 400);

    // 状況まとめ（払い出し待ち・回収できなかったコインなど）
    if (body.action === "admin_overview") {
      const { data: pend } = await sb.from("creator_payouts").select("id,channel_id,period_month,net,status,error").in("status", ["pending", "transferred", "failed"]).order("id");
      const { data: claw } = await sb.from("wallet_clawbacks").select("user_id,reason,coins_due,coins_recovered,coins_unrecovered,created_at").gt("coins_unrecovered", 0).order("id", { ascending: false }).limit(100);
      const { data: debts } = await sb.from("wallet_debts").select("user_id,coins").gt("coins", 0);
      return j({ ok: true, payouts: pend || [], clawbacks_unrecovered: claw || [], debts: debts || [], stripe: !!STRIPE_KEY });
    }
    // 月末締めを手で動かす（ふだんは毎月1日に自動）
    if (body.action === "payout_close") {
      const { data, error } = await sb.rpc("payout_close", { p_month: body.month || null });
      return error ? j({ error: error.message }, 500) : j(data);
    }
    // 振込の画面（運営レポート）に出す情報
    if (body.action === "payout_board") {
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      await syncPayouts();
      const s = await cfg("payout_settings");
      const { data: rows } = await sb.from("creator_payouts").select("id,channel_id,period_month,gross,deduct,fee,net,status,error,attempt,stripe_transfer_id,stripe_payout_id,claimed_at,transferred_at,paid_at").neq("status", "canceled").order("id", { ascending: false }).limit(200);
      const { data: ac } = await sb.from("connect_accounts").select("channel_id,details_submitted,payouts_enabled").limit(5000); const am = new Map((ac || []).map((a) => [a.channel_id, a]));
      // 口座がまだの人の残高
      const pool = new Map<string, number>();
      for (let i = 0; i < 100; i++) { const { data } = await sb.from("gift_sends").select("channel_id,creator_share").neq("status", "refunded").is("payout_id", null).order("id").range(i * 1000, i * 1000 + 999); for (const r of data || []) pool.set(r.channel_id, (pool.get(r.channel_id) || 0) + Number(r.creator_share || 0)); if ((data || []).length < 1000) break; }
      // 支払いの取り消し（運営に知らせる）と、振り込んだあとだったので運営が負担した額
      const { data: cb } = await sb.from("wallet_clawbacks").select("reason,payment_intent,coins_due,created_at").order("id", { ascending: false }).limit(20);
      const pis = [...new Set((cb || []).map((c) => c.payment_intent).filter(Boolean))];
      const { data: cl } = pis.length ? await sb.from("wallet_lots").select("payment_intent,yen,amount").in("payment_intent", pis).eq("bonus", false) : { data: [] as any[] }; const lm = new Map((cl || []).map((l: any) => [l.payment_intent, l]));
      const cancels = (cb || []).map((c) => { const l: any = lm.get(c.payment_intent); return { at: c.created_at, card: c.reason === "チャージバック", yen: l ? Math.round(l.yen * c.coins_due / Math.max(1, l.amount)) : null }; });
      const { data: bd } = await sb.from("gift_share_voids").select("yen").eq("state", "already_paid").is("settled_payout_id", null).limit(5000);
      const burden = Math.ceil((bd || []).reduce((a, r) => a + Number(r.yen || 0), 0));
      const { data: de } = !s.deduct_from ? { data: [] as any[] } : await sb.from("gift_share_voids").select("channel_id,yen").eq("state", "already_paid").is("settled_payout_id", null).gte("created_at", s.deduct_from).limit(1000); for (const r of de || []) pool.set(r.channel_id, (pool.get(r.channel_id) || 0) - Number(r.yen));
      const { data: vo } = await sb.from("gift_share_voids").select("channel_id,coins,yen,reason,state,settled_payout_id,created_at").order("id", { ascending: false }).limit(50);
      const ids = [...new Set([...(rows || []).map((r) => r.channel_id), ...pool.keys(), ...(vo || []).map((v) => v.channel_id)])], nm = new Map<string, string>(), reg = new Set<string>();
      for (let i = 0; i < ids.length; i += 100) { const { data } = await sb.from("channels").select("id,title,registered").in("id", ids.slice(i, i + 100)); for (const c of data || []) { nm.set(c.id, c.title); if (c.registered) reg.add(c.id); } }
      const T = (id: string) => nm.get(id) || id, live = (id: string) => !!am.get(id)?.payouts_enabled;
      const list = (rows || []).map((r) => ({ id: r.id, month: r.period_month, title: T(r.channel_id), gross: Number(r.gross), deduct: Number(r.deduct || 0), fee: Number(r.fee), net: Number(r.net), status: r.status, sent: !!r.stripe_payout_id, moved: !!r.stripe_transfer_id, busy: !!r.claimed_at, account: live(r.channel_id), error: r.error, at: r.paid_at || r.transferred_at }));
      const ready = list.filter((r) => ["pending", "transferred"].includes(r.status) && !r.sent && r.account), sum = (a: any[]) => a.reduce((x, r) => x + Math.floor(r.net), 0);
      const have = await available().catch(() => null), last = await cfg("payout_last");
      return j({ ok: true, list, ready: { n: ready.length, total: sum(ready), need: sum(ready.filter((r) => !r.moved)) }, have, owed: await owed(), plan: await payoutPlan(), keep: !!s.keep,
        auto: await autoOn(s), auto_stop: !!s.auto_stop, cancels, burden, deduct_from: s.deduct_from || null, first_done: list.some((r) => r.status === "paid"), min_yen: s.min_yen ?? 1000, pay_day: s.pay_day ?? 5, last,
        pool: [...pool].filter(([, y]) => Math.floor(y) > 0).map(([id, y]) => ({ title: T(id), yen: Math.floor(y), registered: reg.has(id), account: live(id) ? "ok" : am.get(id)?.details_submitted ? "sub" : am.has(id) ? "start" : null })).sort((a, b) => b.yen - a.yen).slice(0, 200),
        voids: (vo || []).map((v) => ({ ...v, title: T(v.channel_id), channel_id: undefined })) });
    }
    // まとめて振り込む：画面で見た件数・金額と同じときだけ進める（見たあとに変わっていたら止まる）
    if (body.action === "payout_run") {
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      if (!Number.isInteger(body.n) || !Number.isInteger(body.total)) return j({ error: "need_confirm" }, 400);
      return j(await runAll({ n: body.n, total: body.total }));
    }
    // 失敗した振込のやり直し（1件ずつ）
    if (body.action === "payout_retry") { if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400); return j({ ok: true, result: await sendOne(Number(body.id), true) }); }
    // 自動の振込を止める・再開する
    if (body.action === "payout_auto") { await saveCfg({ auto_stop: !body.on }); return j({ ok: true }); }
    // 配信者に払う分を、運営の引き出しから取り分けておく（毎日、金額を合わせ直す）
    if (body.action === "payout_keep") {
      const n = body.on ? await owed() : 0; await keepFor(n); await saveCfg({ keep: !!body.on }); return j({ ok: true, keep: n });
    }
    // Vぶい（プラットフォーム）自身の売上の振込を「毎週金曜日」にする
    if (body.action === "platform_payout_weekly") {
      try {
        const r = await stripe("balance_settings", { "payments[payouts][schedule][interval]": "weekly", "payments[payouts][schedule][weekly_payout_days][0]": "friday" }, { version: "2025-07-30.basil" });
        return j({ ok: true, schedule: r?.payments?.payouts?.schedule });
      } catch (e) { return j({ error: String(e), hint: "Stripeのダッシュボード（設定 → 入金・振込）から「毎週・金曜日」に変更してください" }, 400); }
    }
    // 配信者ごとの還元率（事務所所属なら50%など）
    if (body.action === "set_rate") {
      const rate = Number(body.rate);
      if (!(rate >= 0 && rate <= 0.9)) return j({ error: "bad_rate" }, 400);
      if (body.clear) await sb.from("creator_rate_overrides").delete().eq("channel_id", String(body.channel_id));
      else await sb.from("creator_rate_overrides").upsert({ channel_id: String(body.channel_id), base_rate: rate, note: String(body.note || "").slice(0, 100), updated_at: new Date().toISOString() });
      return j({ ok: true });
    }
    return j({ error: "bad_action" }, 400);
  } catch (e) {
    console.log("earn error", String(e));
    return j({ error: String(e).includes("stripe_not_ready") ? "stripe_not_ready" : "server" }, 500);
  }
});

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
  const d = await r.json(); if (!r.ok) throw new Error(d?.error?.message || `stripe ${r.status}`); return d;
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

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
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
      const { data: rows } = await sb.from("gift_sends").select("id,created_at,gift_id,qty,price,creator_rate,creator_share,status,payout_id,nickname,user_id")
        .eq("channel_id", c.id).neq("status", "refunded").order("created_at", { ascending: false }).limit(300);
      const ids = [...new Set((rows || []).map((r) => r.gift_id))];
      const { data: cat } = await sb.from("gift_catalog").select("id,name,icon").in("id", ids.length ? ids : ["-"]);
      const nm = new Map((cat || []).map((g) => [g.id, g]));
      // 誰からのギフトか（名前をタップでメッセージを送れるように、メッセージ用の鍵も返す。2026-12-16 田岸さん）
      const uids = [...new Set((rows || []).map((r: any) => r.user_id).filter(Boolean))];
      const { data: profs } = uids.length ? await sb.from("profiles").select("user_id,dm_key").in("user_id", uids) : { data: [] as any[] };
      const keyOf = new Map((profs || []).map((p: any) => [p.user_id, p.dm_key]));
      const { data: unpaidRows } = await sb.from("gift_sends").select("creator_share").eq("channel_id", c.id).neq("status", "refunded").is("payout_id", null);
      const unpaid = (unpaidRows || []).reduce((a, r) => a + Number(r.creator_share || 0), 0);
      // 今月の獲得コイン（日ごと）：円ではなくコインの数で見せる
      const { data: mrows } = await sb.from("gift_sends").select("created_at,price").eq("channel_id", c.id).neq("status", "refunded").gte("created_at", jstMonthStart()).limit(20000);
      const dm = new Map<string, { coins: number; n: number }>(); let month_coins = 0;
      for (const r of mrows || []) { const d = jstDay(r.created_at), v = dm.get(d) || { coins: 0, n: 0 }; v.coins += Number(r.price || 0); v.n++; dm.set(d, v); month_coins += Number(r.price || 0); }
      const daily = [...dm].sort((a, b) => b[0].localeCompare(a[0])).map(([d, v]) => ({ d, ...v }));
      const { data: payouts } = await sb.from("creator_payouts").select("id,period_month,gross,fee,net,status,created_at,transferred_at,paid_at,error").eq("channel_id", c.id).order("period_month", { ascending: false }).limit(24);
      const { data: ref } = await sb.rpc("referral_status", { p_channel: c.id });
      const { data: acct } = await sb.from("connect_accounts").select("details_submitted,payouts_enabled").eq("channel_id", c.id).maybeSingle();
      // このチャンネルを紹介してくれた人（いれば）と、紹介コードを入れられる期限
      const { data: rb } = await sb.from("referrals").select("referrer_channel_id").eq("referred_channel_id", c.id).maybeSingle();
      let referred_by: { title: string } | null = null;
      if (rb) { const { data: rr } = await sb.from("channels").select("title").eq("id", rb.referrer_channel_id).maybeSingle(); referred_by = { title: rr?.title || "" }; }
      const { data: reg } = await sb.from("channels").select("registered_at").eq("id", c.id).maybeSingle();
      const enter_until = reg?.registered_at ? new Date(Date.parse(reg.registered_at) + REF_DAYS * 864e5).toISOString() : null;
      const can_enter = !referred_by && !!enter_until && Date.parse(enter_until) > Date.now();
      return j({ ok: true, channel: { id: c.id, title: c.title }, unpaid, month_coins, daily, min_yen: ps.min_yen ?? 30000, fee_yen: ps.fee_yen ?? 0, pay_day: ps.pay_day ?? 25,
        referral: { ...(ref || {}), code: await codeOf(c.id), link: `${SITE}?ref=`, referred_by, can_enter, enter_until },
        account: acct || null, stripe: !!STRIPE_KEY, payouts: payouts || [],
        items: (rows || []).map((r) => ({ at: r.created_at, gift: r.gift_id.startsWith("dress:") ? "着せ替え" : nm.get(r.gift_id)?.name || r.gift_id, icon: nm.get(r.gift_id)?.icon || "🎁",
          qty: r.qty, coins: r.price, rate: Number(r.creator_rate), share: Number(r.creator_share), paid: !!r.payout_id,
          from: r.nickname || "リスナー", k: keyOf.get(r.user_id) || null })) });
    }

    // ---- 口座登録・変更：StripeのページへのURLを作る ----
    if (body.action === "connect_onboard") {
      const c = await ownCh(String(body.channel_id || "")); if (!c) return j({ error: "not_owner" }, 403);
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      let { data: acct } = await sb.from("connect_accounts").select("stripe_account_id,details_submitted").eq("channel_id", c.id).maybeSingle();
      if (!acct) {
        const base = { type: "express", country: "JP", ...(user.email ? { email: user.email } : {}),
          "capabilities[transfers][requested]": "true", "settings[payouts][schedule][interval]": "manual",   // 振込はVぶいが毎月25日着で行う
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
    // 払い出しを実行（初回は手動）：Vぶい → 配信者のStripe口座へ移し、そこから銀行口座へ振り込む
    if (body.action === "payout_run") {
      if (!STRIPE_KEY) return j({ error: "stripe_not_ready" }, 400);
      const { data: list } = await sb.from("creator_payouts").select("id,channel_id,net,status,stripe_transfer_id").in("status", ["pending", "transferred"]).order("id");
      const out: unknown[] = [];
      for (const p of list || []) {
        const { data: acct } = await sb.from("connect_accounts").select("stripe_account_id,payouts_enabled").eq("channel_id", p.channel_id).maybeSingle();
        if (!acct?.payouts_enabled) { out.push({ id: p.id, skip: "口座未登録" }); continue; }
        const amount = String(Math.floor(Number(p.net)));
        try {
          let tr = p.stripe_transfer_id;
          if (!tr) {
            const t = await stripe("transfers", { amount, currency: "jpy", destination: acct.stripe_account_id, transfer_group: `payout-${p.id}`, "metadata[payout_id]": String(p.id) }, { idem: `payout-${p.id}-transfer` });
            tr = t.id;
            await sb.from("creator_payouts").update({ status: "transferred", stripe_transfer_id: tr, transferred_at: new Date().toISOString(), error: null }).eq("id", p.id);
          }
          const po = await stripe("payouts", { amount, currency: "jpy", "metadata[payout_id]": String(p.id) }, { idem: `payout-${p.id}-bank`, account: acct.stripe_account_id });
          await sb.from("creator_payouts").update({ stripe_payout_id: po.id }).eq("id", p.id);
          out.push({ id: p.id, ok: true, transfer: tr, payout: po.id });
        } catch (e) {
          await sb.from("creator_payouts").update({ error: String(e).slice(0, 300) }).eq("id", p.id);
          out.push({ id: p.id, error: String(e).slice(0, 200) });
        }
      }
      return j({ ok: true, results: out });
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

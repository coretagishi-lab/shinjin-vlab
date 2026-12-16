import { createClient } from "npm:@supabase/supabase-js@2";

// 招待コードが本当にあるかだけを返す（登録前・ログイン前の同意画面から使う。2026-12-16 田岸さん）
//   返すのは「ある／ない」だけ。誰のコードかは返さない
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));
    const code = String(body.code || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
    if (code.length !== 8) return j({ ok: false, error: "length" });
    const { data } = await sb.from("referral_codes").select("code").eq("code", code).maybeSingle();
    return j({ ok: !!data });
  } catch (e) {
    console.log("refcheck error", String(e));
    return j({ ok: false, error: "server" }, 500);
  }
});

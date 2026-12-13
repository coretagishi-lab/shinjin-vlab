import { createClient } from "npm:@supabase/supabase-js@2";

// 視聴画面の「Vぶい」コメント欄：いま配信中の枠で、これまでにVぶいから届いたコメント・ギフト・救援をさかのぼって返す（2026-12-14）
//   新しく届く分は、今まで通り gift 関数の feed（4秒ごと）で受け取る
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const COLS = "id,nickname,avatar_url,body,kind,created_at,badges,streak,plain_nick";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));
    const ch = String(body.channel_id || "");
    if (!/^UC[A-Za-z0-9_-]{22}$/.test(ch)) return j({ error: "bad_channel" }, 400);
    const { data: lv } = await sb.from("streams").select("id").eq("channel_id", ch).eq("status", "live").limit(1);
    const sid = lv?.[0]?.id;
    if (!sid) return j({ ok: true, live: false, items: [], last: 0 });
    const limit = Math.min(200, Math.max(1, Number(body.limit) || 100));
    const { data, error } = await sb.from("vbui_comments").select(COLS).eq("channel_id", ch).eq("stream_id", sid).eq("hidden", false)
      .in("kind", ["comment", "gift", "rescue"]).order("id", { ascending: false }).limit(limit);
    if (error) return j({ error: "db" }, 500);
    const items = (data || []).reverse();
    return j({ ok: true, live: true, items, last: items.length ? items[items.length - 1].id : 0 });
  } catch (e) {
    console.log("vfeed error", String(e));
    return j({ error: "server" }, 500);
  }
});

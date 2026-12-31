import { createClient } from "npm:@supabase/supabase-js@2";

// 配信開始のお知らせ（2026-12-31 田岸さん）：VぶいをOBSにつないだライバーが配信を始めたら、ここに1件増える
//   ふわが1分おきに見に来て、新しい「配信ID」があれば田岸さんにリンクつきで知らせる
//   元データは vv_streams（配信中に、演出画面がOBSでつながっていた配信。1配信1行・開始から30秒〜1分で入る）
//   サイトに出ている公開の情報だけを返す（掲載していないチャンネルは出さない。登録者1,000人超の graduated は掲載中なので出す）
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const HOURS = 24;
const jst = (t: string | null) => (t ? new Date(Date.parse(t) + 9 * 3600e3).toISOString().slice(0, 16).replace("T", " ") : "不明");
const one = (s: unknown, n: number) => [...String(s ?? "").replace(/\s+/g, " ").trim()].slice(0, n).join("");
const head = { "Cache-Control": "no-store", "Access-Control-Allow-Origin": "*" };

Deno.serve(async (req) => {
  try {
    const { data: vs, error } = await sb.from("vv_streams").select("stream_id,channel_id,first_seen").gte("first_seen", new Date(Date.now() - HOURS * 3600e3).toISOString()).order("first_seen", { ascending: false }).limit(50);
    if (error) throw new Error(error.message);
    const sids = (vs || []).map((v) => v.stream_id), cids = [...new Set((vs || []).map((v) => v.channel_id))];
    const [st, ch] = sids.length
      ? await Promise.all([sb.from("streams").select("id,title,status,actual_start_at").in("id", sids), sb.from("channels").select("id,title,custom_title,status").in("id", cids)])
      : [{ data: [], error: null }, { data: [], error: null }];
    if (st.error || ch.error) throw new Error(st.error?.message || ch.error?.message);
    const S = new Map((st.data || []).map((s) => [s.id, s])), C = new Map((ch.data || []).map((c) => [c.id, c]));
    const items = (vs || []).flatMap((v) => {
      const s = S.get(v.stream_id), c = C.get(v.channel_id);
      if (!s || !c || !["active", "graduated"].includes(c.status)) return [];
      return [{ id: v.stream_id, live: s.status === "live", name: one(c.custom_title || c.title, 60), title: one(s.title, 100), start: jst(s.actual_start_at || v.first_seen),
        vbui: `https://vvbuibui.com/?w=${encodeURIComponent(v.stream_id)}`, youtube: `https://www.youtube.com/watch?v=${encodeURIComponent(v.stream_id)}` }];
    });
    if (new URL(req.url).searchParams.get("format") === "json") return new Response(JSON.stringify({ at: new Date().toISOString(), items }), { headers: { ...head, "Content-Type": "application/json; charset=utf-8" } });
    const text = [`Vぶい 配信開始のお知らせ（VぶいをOBSにつないだライバー・直近${HOURS}時間・新しい順）`, `確認した時刻：${jst(new Date().toISOString())}（日本時間）`, `件数：${items.length}`,
      ...items.map((i) => ["", "----", `配信ID：${i.id}`, `状態：${i.live ? "配信中" : "終了"}`, `ライバー：${i.name}`, `配信タイトル：${i.title}`, `開始：${i.start}`, `Vぶいで見る：${i.vbui}`, `YouTube：${i.youtube}`].join("\n"))].join("\n");
    return new Response(text + "\n", { headers: { ...head, "Content-Type": "text/plain; charset=utf-8" } });
  } catch (e) {
    console.log("livefeed error", String(e));
    return new Response("お知らせを読み込めませんでした。1分後にもう一度確認してください。\n", { status: 500, headers: { ...head, "Content-Type": "text/plain; charset=utf-8" } });
  }
});

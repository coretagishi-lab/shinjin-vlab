import { createClient } from "npm:@supabase/supabase-js@2";

// サイトを開いた人の読み込み用の「控え」（2026-12-31）：名鑑と配信一覧を1つのファイル（snap/list.gz。2.7MBあるので圧縮して置く）にして置いておく
//   前は、開いた人全員がデータベースから名鑑を丸ごと読んでいた。いまは控えを読み、控えのあとで変わった配信だけデータベースに聞く
//   画面が「控えが20分より古い」と気づいたときに呼ぶ。だれが何回呼んでも、作り直すのは19分に1回まで
//   入れるのは、もともとだれでも見られる公開の項目だけ。列は index.html の CH_COLS・ST_COLS とそろえる
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type", "Access-Control-Allow-Methods": "GET, POST, OPTIONS", "Access-Control-Max-Age": "86400" };
const j = (b: unknown) => new Response(JSON.stringify(b), { headers: { ...cors, "Content-Type": "application/json" } });
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const CH_COLS = "id,title,handle,thumbnail_url,subscriber_count,subscriber_hidden,channel_created_at,first_stream_at,status,stream_count,total_stream_sec,best_peak_viewers,viewers_month,listed_at,x_handle,registered,collab_open,collab_genres";
const ST_COLS = "id,channel_id,title,thumbnail_url,status,scheduled_start_at,actual_start_at,actual_end_at,peak_viewers,last_viewers,is_first_stream,embeddable,is_vertical,chat_enabled,updated_at";
const EVERY = 19 * 60e3;   // 2027-01-02：作り直しのときにデータベースが重くなるので、9分→19分（変わった配信は別に聞いているので、見え方は同じ）
let made = 0, busy: Promise<any> | null = null;

async function page(q: () => any, max: number) {
  const out: any[] = [];
  for (let p = 0; p < max; p++) { const { data, error } = await q().range(p * 1000, p * 1000 + 999); if (error) throw new Error(error.message); out.push(...(data ?? [])); if ((data ?? []).length < 1000) break; }
  return out;
}
async function make() {
  const t = Date.now();
  const { data: ls } = await sb.storage.from("snap").list("", { search: "list.gz", limit: 1 });
  const at = Date.parse((ls?.[0] as any)?.updated_at || "") || 0;
  if (t - at < EVERY) { made = at; return { ok: true, fresh: true }; }
  const CH = await page(() => sb.from("channel_list").select(CH_COLS).order("listed_at", { ascending: true }).order("id", { ascending: true }), 20);
  const live = await page(() => sb.from("streams").select(ST_COLS).eq("status", "live").order("id"), 3);
  const rest = await page(() => sb.from("streams").select(ST_COLS).neq("status", "none").order("updated_at", { ascending: false }).order("id"), 3);
  if (CH.length < 100 || !rest.length) throw new Error("few rows " + CH.length + "/" + rest.length);   // 読めていないのに空の控えを置かない
  const m = new Map(rest.map((x: any) => [x.id, x])); for (const x of live) m.set(x.id, x);
  let wm = ""; for (const x of rest) if (x.updated_at > wm) wm = x.updated_at;
  const raw = new Blob([JSON.stringify({ t, wm, CH, ST: [...m.values()] })]);
  const file = new Blob([await new Response(raw.stream().pipeThrough(new CompressionStream("gzip"))).arrayBuffer()], { type: "application/octet-stream" });
  const put = () => sb.storage.from("snap").upload("list.gz", file, { contentType: "application/octet-stream", cacheControl: "60", upsert: true });
  let { error } = await put();
  if (error) { await sb.storage.createBucket("snap", { public: true }); ({ error } = await put()); }
  if (error) throw new Error(error.message);
  made = t;
  return { ok: true, ch: CH.length, st: m.size, kb: Math.round(file.size / 1024), raw_kb: Math.round(raw.size / 1024), ms: Date.now() - t };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (Date.now() - made < EVERY) return j({ ok: true, fresh: true });
  try { return j(await (busy ||= make().finally(() => { busy = null; }))); }
  catch (e) { console.log("snap error", String(e)); return j({ ok: false }); }
});

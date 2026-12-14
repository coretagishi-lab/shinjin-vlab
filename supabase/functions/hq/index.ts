import { createClient } from "npm:@supabase/supabase-js@2";

// Vぶい HQ（分析）：運営だけが見られる分析用のデータを返す。アーカイブの再生数の取り込みもここ
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const ADMINS = ["sinjin.vtuber.lab@gmail.com", "core.tagishi@gmail.com"];
const YT_KEY = Deno.env.get("YOUTUBE_API_KEY") ?? "";

async function all(table: string, cols: string, f?: (q: any) => any) {
  const out: any[] = [];
  for (let from = 0; ; from += 1000) {
    let q = sb.from(table).select(cols).range(from, from + 999);
    if (f) q = f(q);
    const { data, error } = await q;
    if (error) throw new Error(table + " " + error.message);
    out.push(...(data || []));
    if (!data || data.length < 1000) break;
  }
  return out;
}

// アーカイブの再生数・高評価・コメント数を取り込む（videos.list は50本で1単位なので軽い）
async function backfill(limit: number) {
  if (!YT_KEY) return { error: "no_key" };
  const now = Date.now();
  const { data: a } = await sb.from("streams").select("id").not("actual_end_at", "is", null).is("stats_at", null).order("actual_end_at", { ascending: false }).limit(limit);
  const { data: b } = await sb.from("streams").select("id").gte("actual_end_at", new Date(now - 8 * 864e5).toISOString()).lt("stats_at", new Date(now - 20 * 3600e3).toISOString()).limit(limit);
  const ids = [...new Set([...(a || []), ...(b || [])].map((r: any) => r.id))].slice(0, limit);
  let units = 0, set = 0;
  for (let i = 0; i < ids.length; i += 50) {
    const chunk = ids.slice(i, i + 50);
    const u = new URL("https://www.googleapis.com/youtube/v3/videos");
    u.searchParams.set("part", "statistics"); u.searchParams.set("id", chunk.join(",")); u.searchParams.set("key", YT_KEY);
    const r = await fetch(u); const v = await r.json(); units++;
    if (!r.ok) return { error: "yt", detail: v?.error?.message, units, set };
    const got = new Map((v.items || []).map((it: any) => [it.id, it.statistics || {}]));
    const rows = chunk.map((id) => { const s: any = got.get(id); return s ? { id, view_count: s.viewCount != null ? Number(s.viewCount) : null, like_count: s.likeCount != null ? Number(s.likeCount) : null, comment_count: s.commentCount != null ? Number(s.commentCount) : null } : { id }; });
    const { data: n, error } = await sb.rpc("hq_set_stats", { rows });
    if (error) return { error: "db", detail: error.message, units, set };
    set += n || 0;
  }
  await sb.rpc("api_use", { p: "hq_stats", n: units });
  return { ok: true, units, set, queued: ids.length };
}

// 1日の終わりに、今日の登録者の記録がまだないチャンネルだけ取りに行く（50件で1単位）
async function fillDaily() {
  if (!YT_KEY) return { error: "no_key" };
  const day = new Date(Date.now() + 9 * 3600e3).toISOString().slice(0, 10);
  const chans = await all("channels", "id", (q) => q.in("status", ["active", "graduated"]));
  const have = new Set((await all("channel_daily", "channel_id", (q) => q.eq("day", day))).map((r: any) => r.channel_id));
  const miss = chans.map((c: any) => c.id).filter((id: string) => !have.has(id));
  let units = 0, saved = 0, hidden = 0;
  for (let i = 0; i < miss.length; i += 50) {
    const chunk = miss.slice(i, i + 50);
    const u = new URL("https://www.googleapis.com/youtube/v3/channels");
    u.searchParams.set("part", "statistics"); u.searchParams.set("id", chunk.join(",")); u.searchParams.set("maxResults", "50"); u.searchParams.set("key", YT_KEY);
    const r = await fetch(u); const v = await r.json(); units++;
    if (!r.ok) { console.log("fillDaily", v?.error?.message); continue; }  // 1回失敗しても全体は止めない
    const rows = (v.items || []).map((ch: any) => { const h = !!ch.statistics?.hiddenSubscriberCount; if (h) hidden++;
      return { channel_id: ch.id, day, subscriber_count: h ? null : Number(ch.statistics?.subscriberCount ?? 0), view_count: Number(ch.statistics?.viewCount ?? 0), video_count: Number(ch.statistics?.videoCount ?? 0) }; });
    if (rows.length) { const { error } = await sb.from("channel_daily").upsert(rows, { onConflict: "channel_id,day" }); if (!error) saved += rows.length; else console.log("fillDaily db", error.message); }
  }
  await sb.rpc("api_use", { p: "daily_fill", n: units });
  return { ok: true, day, channels: chans.length, missing: miss.length, saved, hidden, units };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const body = await req.json().catch(() => ({}));

    // 定期実行（cron）：アーカイブの数字を取り込む
    if (body.action === "backfill") {
      const { data: c } = await sb.from("app_config").select("value").eq("key", "cron_token").maybeSingle();
      if (!c?.value || req.headers.get("x-cron-token") !== c.value) return j({ error: "forbidden" }, 403);
      return j(await backfill(Math.min(Number(body.limit) || 1000, 3000)));
    }
    if (body.action === "fill_daily") {
      const { data: c } = await sb.from("app_config").select("value").eq("key", "cron_token").maybeSingle();
      if (!c?.value || req.headers.get("x-cron-token") !== c.value) return j({ error: "forbidden" }, 403);
      return j(await fillDaily());
    }

    // 運営だけ：分析用のデータ一式
    const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: u } = jwt ? await sb.auth.getUser(jwt) : { data: { user: null } };
    if (!u?.user || !ADMINS.includes(u.user.email || "")) return j({ error: "not_admin" }, 403);

    if (body.action === "data") {
      const [channels, streams, daily, events, oshi, vbc] = await Promise.all([
        all("channels", "id,title,thumbnail_url,custom_icon_url,subscriber_count,subscriber_hidden,first_stream_at,channel_created_at,registered,status,created_at", (q) => q.neq("status", "removed")),
        all("streams", "id,channel_id,title,status,scheduled_start_at,actual_start_at,actual_end_at,peak_viewers,last_viewers,view_count,like_count,comment_count,is_first_stream,is_vertical", (q) => q.not("actual_start_at", "is", null)),
        all("channel_daily", "channel_id,day,subscriber_count,view_count"),
        all("events", "channel_id,kind,session_id,created_at,meta", (q) => q.gte("created_at", new Date(Date.now() - 45 * 864e5).toISOString())),   // 直近45日だけ（増えても重くならないように）
        all("oshi", "channel_id,is_top"),
        all("vbui_comments", "channel_id,kind,created_at,hidden", (q) => q.in("kind", ["comment", "rescue"])),
      ]);
      const { data: listen } = await sb.rpc("hq_listen");
      // アクセス・動きのページ用（2026-12-14）：登録した日と、ギフトの記録（日時・金額・状態だけ）
      const [signups, gifts] = await Promise.all([
        all("profiles", "created_at").catch(() => []),
        all("gift_sends", "created_at,yen,status,qty").catch(() => []),
      ]);
      return j({ ok: true, at: new Date().toISOString(), channels, streams, daily, events, oshi, vbc, listen: listen || {}, signups, gifts });
    }
    // 行動の統計（どこから来て・どこで離れて・何をしたか）。集計はデータベースの vv_stats で（2026-12-14）
    if (body.action === "stats") {
      const days = Math.max(1, Math.min(Number(body.days) || 7, 90));
      const { data, error } = await sb.rpc("vv_stats", { p_days: days });
      if (error) return j({ error: "db", detail: error.message }, 500);
      return j({ ok: true, stats: data });
    }
    return j({ error: "bad_action" }, 400);
  } catch (e) {
    console.log("hq error", String(e));
    return j({ error: "server", detail: String(e) }, 500);
  }
});

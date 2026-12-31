import { createClient } from "npm:@supabase/supabase-js@2";

// WebSub（プッシュ通知）で配信中を見つける仕組み（2026-12-03 着手）
//  GET  ：ハブからの確認（自分が申請したトピックか確かめて hub.challenge を返す）
//  POST ：ハブからの通知（hub.secret の署名を確かめ、動画とチャンネルを待ち行列に入れて即200）
//  POST {action:"subscribe"} ：購読の申請・更新（cron）
//  POST {action:"process"}   ：たまった通知を videos.list でまとめて確認（cron）
//  2026-12-05 切り替え：確認した配信中・予約・終了を表示用の streams にも入れる（今のしくみと両方で見つける）
const URL0 = Deno.env.get("SUPABASE_URL")!;
const sb = createClient(URL0, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const KEY = Deno.env.get("YOUTUBE_API_KEY") ?? "";
const HUB = "https://pubsubhubbub.appspot.com/subscribe";
const CALLBACK = `${URL0}/functions/v1/websub`;
const TOPIC = (id: string) => `https://www.youtube.com/xml/feeds/videos.xml?channel_id=${id}`;
const topicId = (t: string) => { try { const u = new URL(t); return u.origin + u.pathname === "https://www.youtube.com/xml/feeds/videos.xml" ? u.searchParams.get("channel_id") : null; } catch { return null; } };

let UNITS = 0, SECRET = "";
async function logUse() {
  if (!UNITS) return; const n = UNITS; UNITS = 0;
  const hh = new Date(Date.now() + 9 * 3600e3).toISOString().slice(11, 13);
  try { await sb.rpc("api_use", { p: "websub", n }); await sb.rpc("api_use", { p: `websub:${hh}`, n }); } catch (_) { /* 記録に失敗しても本体は止めない */ }
}
async function cfg(key: string) { const { data } = await sb.from("app_config").select("value").eq("key", key).maybeSingle(); return data?.value ?? null; }
async function settings() {
  const s = JSON.parse((await cfg("websub_settings")) || "{}");
  return { batch_min: Number(s.batch_min ?? 5), per_run: Number(s.subscribe_per_run ?? 300), lease: Number(s.lease_seconds ?? 432000),
    live_min: Number(s.live_check_min ?? 10), up_min: Number(s.upcoming_check_min ?? 10), up_max_h: Number(s.upcoming_max_hours ?? 2) };
}
async function hmacHex(alg: "SHA-1" | "SHA-256", secret: string, body: Uint8Array) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: alg }, false, ["sign"]);
  return [...new Uint8Array(await crypto.subtle.sign("HMAC", k, body))].map((b) => b.toString(16).padStart(2, "0")).join("");
}
const txt = (b: string, s = 200) => new Response(b, { status: s, headers: { "Content-Type": "text/plain" } });

// ---- 購読の申請・更新 ----
async function subscribe() {
  const st = await settings(), secret = (await cfg("websub_secret")) || "";
  if (!secret) return { error: "no_secret" };
  const now = Date.now(), iso = new Date(now).toISOString();
  // 申請から1時間たっても確認が来ないものは「失敗」
  await sb.from("websub_subs").update({ state: "failed", last_error: "確認が来なかった" }).eq("state", "pending").lt("requested_at", new Date(now - 3600e3).toISOString());
  // サーバーは1回に1,000件までしか返さないので、ページを分けて全部取る
  const all = async (q: () => any) => { const out: any[] = []; for (let p = 0; p < 20; p++) { const { data, error } = await q().range(p * 1000, p * 1000 + 999); if (error) throw error; out.push(...(data ?? [])); if ((data ?? []).length < 1000) break; } return out; };
  const chans = await all(() => sb.from("channels").select("id").in("status", ["active", "graduated"]).order("id"));
  const subs = await all(() => sb.from("websub_subs").select("channel_id,state,lease_until,lease_seconds,requested_at,fail_count").order("channel_id"));
  const m = new Map((subs ?? []).map((s: any) => [s.channel_id, s]));
  const due: string[] = [];
  for (const c of chans ?? []) {
    const s: any = m.get(c.id);
    if (!s) { due.push(c.id); continue; }
    if (s.state === "failed" && Date.parse(s.requested_at ?? "1970-01-01T00:00:00Z") < now - Math.min(24, 2 ** Math.min(s.fail_count, 5)) * 3600e3) { due.push(c.id); continue; }   // 失敗は間をあけて再試行
    if (s.state === "active" && s.lease_until && Date.parse(s.lease_until) - now < (s.lease_seconds || st.lease) * 500) due.push(c.id);   // 残りが半分を切ったら再購読
  }
  const pick = due.slice(0, st.per_run);
  let sent = 0, bad = 0;
  for (let i = 0; i < pick.length; i += 10) {
    await Promise.all(pick.slice(i, i + 10).map(async (id) => {
      const f = new URLSearchParams({ "hub.callback": CALLBACK, "hub.topic": TOPIC(id), "hub.mode": "subscribe", "hub.verify": "async", "hub.lease_seconds": String(st.lease), "hub.secret": secret });
      try {
        const r = await fetch(HUB, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: f });
        const t = r.ok ? "" : (await r.text()).slice(0, 200);
        const old: any = m.get(id);
        if (r.status === 202 || r.status === 204) { sent++; await sb.from("websub_subs").upsert({ channel_id: id, state: old?.state === "active" ? "active" : "pending", requested_at: iso, last_error: null, fail_count: old?.fail_count ?? 0 }); }
        else { bad++; await sb.from("websub_subs").upsert({ channel_id: id, state: "failed", requested_at: iso, last_error: `ハブ ${r.status} ${t}`, fail_count: (old?.fail_count ?? 0) + 1 }); }
      } catch (e) { bad++; await sb.from("websub_subs").upsert({ channel_id: id, state: "failed", requested_at: iso, last_error: String(e).slice(0, 200), fail_count: ((m.get(id) as any)?.fail_count ?? 0) + 1 }); }
    }));
  }
  const { data: cnt } = await sb.rpc("websub_counts");
  return { ok: true, due: due.length, sent, bad, counts: cnt };
}

async function yt(ids: string[]) {
  const u = new URL("https://www.googleapis.com/youtube/v3/videos");
  u.searchParams.set("part", "snippet,liveStreamingDetails,status,player"); u.searchParams.set("maxWidth", "360"); u.searchParams.set("id", ids.join(",")); u.searchParams.set("key", KEY);
  const r = await fetch(u); UNITS += 1; const j = await r.json();
  if (!r.ok) throw new Error(`videos ${r.status} ${j?.error?.message ?? ""}`);
  return j.items ?? [];
}

// ---- たまった通知の確認 ＋ 予約・配信中の追跡 ----
async function processQueue() {
  const st = await settings(), now = Date.now(), iso = new Date(now).toISOString();
  // 1) 通知：いちばん古い未処理が batch_min 分たっていたら、未処理を全部まとめて確認
  const { data: oldest } = await sb.from("websub_queue").select("received_at").is("processed_at", null).order("received_at").limit(1);
  let pushed: any[] = [];
  if (oldest?.length && Date.parse(oldest[0].received_at) <= now - st.batch_min * 60e3) {
    const { data } = await sb.from("websub_queue").select("id,video_id,channel_id,deleted,received_at").is("processed_at", null).order("received_at").limit(2000);
    pushed = data ?? [];
  }
  const firstPush = new Map<string, any>();
  for (const q of pushed) if (!q.deleted && !firstPush.has(q.video_id)) firstPush.set(q.video_id, q);
  // 2) 追跡：予約（予定時刻を過ぎたもの、上限2時間まで）と配信中（終了チェック）
  const { data: track } = await sb.from("websub_detect").select("video_id").lte("next_check_at", iso).limit(1000);
  const ids = [...new Set([...firstPush.keys(), ...(track ?? []).map((t: any) => t.video_id)])];
  const prev = new Map<string, any>();
  for (let i = 0; i < ids.length; i += 300) { const { data } = await sb.from("websub_detect").select("*").in("video_id", ids.slice(i, i + 300)); for (const r of data ?? []) prev.set(r.video_id, r); }
  const rows: any[] = [], streamRows: any[] = []; let live = 0, upcoming = 0;
  for (let i = 0; i < ids.length; i += 50) {
    const items = await yt(ids.slice(i, i + 50)); const got = new Set<string>();
    for (const it of items) {
      got.add(it.id);
      const ld = it.liveStreamingDetails, p = prev.get(it.id), q = firstPush.get(it.id);
      if (!ld && !p) continue;   // 配信ではないふつうの動画は記録しない
      const status = !ld ? "none" : ld.actualEndTime ? "ended" : ld.actualStartTime ? "live" : it.snippet?.liveBroadcastContent === "upcoming" ? "upcoming" : "ended";
      let next: string | null = null;
      if (status === "live") { live++; next = new Date(now + st.live_min * 60e3).toISOString(); }
      if (status === "upcoming") {
        upcoming++;
        const sch = ld?.scheduledStartTime ? Date.parse(ld.scheduledStartTime) : now;
        if (now < sch) next = new Date(sch).toISOString();                                   // 予定時刻まではAPIを使わない
        else if (now < sch + st.up_max_h * 3600e3) next = new Date(now + st.up_min * 60e3).toISOString();   // 過ぎたら10分ごと・上限2時間
      }
      rows.push({ video_id: it.id, channel_id: it.snippet?.channelId ?? p?.channel_id ?? q?.channel_id ?? null,
        first_push_at: p?.first_push_at ?? q?.received_at ?? null, status,
        scheduled_start_at: ld?.scheduledStartTime ?? null, actual_start_at: ld?.actualStartTime ?? null, actual_end_at: ld?.actualEndTime ?? null,
        live_found_at: p?.live_found_at ?? (status === "live" ? iso : null),
        ended_found_at: p?.ended_found_at ?? (status === "ended" ? iso : null),
        next_check_at: next, checks: (p?.checks ?? 0) + 1, updated_at: iso });
      if (ld && status !== "none") {
        const viewers = ld.concurrentViewers != null ? Number(ld.concurrentViewers) : null;
        const ew = Number(it.player?.embedWidth ?? 0), eh = Number(it.player?.embedHeight ?? 0);
        streamRows.push({ id: it.id, channel_id: it.snippet?.channelId ?? null, title: it.snippet?.title ?? "", thumbnail_url: it.snippet?.thumbnails?.high?.url ?? it.snippet?.thumbnails?.default?.url ?? null,
          status, scheduled_start_at: ld.scheduledStartTime ?? null, actual_start_at: ld.actualStartTime ?? null, actual_end_at: ld.actualEndTime ?? null,
          last_viewers: viewers, peak_viewers: viewers, embeddable: it.status?.embeddable !== false, is_vertical: ew > 0 && eh > ew,
          chat_enabled: status === "live" || status === "upcoming" ? !!ld.activeLiveChatId : true, updated_at: iso });
      }
    }
    for (const id of ids.slice(i, i + 50)) if (!got.has(id) && prev.has(id)) rows.push({ ...prev.get(id), status: "none", next_check_at: null, checks: (prev.get(id).checks ?? 0) + 1, updated_at: iso });
  }
  if (rows.length) { const { error } = await sb.from("websub_detect").upsert(rows, { onConflict: "video_id" }); if (error) throw error; }
  // 2026-12-05 切り替え（本人了承）：見つけた配信中・予約・終了を、表示に使う streams にも反映する（名鑑の子だけ）
  const st2 = streamRows.filter((r) => r.channel_id);
  let toStreams = 0;
  if (st2.length) {
    const chs = [...new Set(st2.map((r) => r.channel_id))];
    const { data: okc } = await sb.from("channels").select("id").in("id", chs).in("status", ["active", "graduated"]);
    const ok = new Set((okc ?? []).map((c: any) => c.id));
    const keep = st2.filter((r) => ok.has(r.channel_id));
    if (keep.length) {
      const { data: pv } = await sb.from("streams").select("id,peak_viewers").in("id", keep.map((r) => r.id));
      const peak = new Map((pv ?? []).map((x: any) => [x.id, x.peak_viewers ?? 0]));
      for (const r of keep) r.peak_viewers = Math.max(Number(peak.get(r.id) ?? 0), Number(r.last_viewers ?? 0)) || null;
      const { error } = await sb.from("streams").upsert(keep, { onConflict: "id" }); if (error) throw error;
      toStreams = keep.length;
      if (keep.some((r) => r.status === "live" || r.status === "ended")) await sb.rpc("refresh_first_streams");
    }
  }
  if (pushed.length) for (let i = 0; i < pushed.length; i += 500) await sb.from("websub_queue").update({ processed_at: iso }).in("id", pushed.slice(i, i + 500).map((q) => q.id));
  return { ok: true, pushes: pushed.length, videos_checked: ids.length, saved: rows.length, to_streams: toStreams, live, upcoming };
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  try {
    // ---- ハブからの確認 ----
    if (req.method === "GET") {
      const mode = url.searchParams.get("hub.mode"), topic = url.searchParams.get("hub.topic") || "", ch = url.searchParams.get("hub.challenge") || "";
      const id = topicId(topic);
      if (!id || !ch) return txt("bad request", 400);
      const { data: s } = await sb.from("websub_subs").select("channel_id,state").eq("channel_id", id).maybeSingle();
      if (mode === "subscribe") {
        if (!s) return txt("not requested", 404);
        const lease = Number(url.searchParams.get("hub.lease_seconds") || 0) || 432000;
        await sb.from("websub_subs").update({ state: "active", verified_at: new Date().toISOString(), lease_seconds: lease, lease_until: new Date(Date.now() + lease * 1000).toISOString(), last_error: null, fail_count: 0 }).eq("channel_id", id);
        return txt(ch);
      }
      if (mode === "unsubscribe") return s && s.state !== "removed" ? txt("not requested", 404) : txt(ch);
      if (mode === "denied") { if (s) await sb.from("websub_subs").update({ state: "failed", last_error: "ハブに断られた：" + (url.searchParams.get("hub.reason") || "") }).eq("channel_id", id); return txt("ok"); }
      return txt("bad request", 400);
    }
    if (req.method !== "POST") return txt("method", 405);
    const raw = new Uint8Array(await req.arrayBuffer());
    const sig = req.headers.get("x-hub-signature") || "";
    // ---- cron（JSON・合言葉つき） ----
    if (!sig && (req.headers.get("content-type") || "").includes("application/json")) {
      const body = JSON.parse(new TextDecoder().decode(raw) || "{}");
      const { data: ok } = await sb.rpc("check_cron_token", { t: req.headers.get("x-cron-token") ?? "" });
      if (!ok) return txt("forbidden", 403);
      UNITS = 0;
      try {
        const out = body.action === "subscribe" ? await subscribe() : body.action === "process" ? await processQueue() : { error: "bad_action" };
        await logUse(); return Response.json(out);
      } catch (e) { await logUse(); return Response.json({ ok: false, error: String(e) }, { status: 500 }); }
    }
    // ---- ハブからの通知（署名を確かめる。合わなければ中身は捨てるが、ハブには200を返す） ----
    const secret = SECRET ||= (await cfg("websub_secret")) || "";   // 通知のたびに読まない（2026-12-31）
    const [alg, hex] = sig.split("=");
    const want = alg === "sha1" ? await hmacHex("SHA-1", secret, raw) : alg === "sha256" ? await hmacHex("SHA-256", secret, raw) : "";
    if (!secret || !hex || want !== hex.toLowerCase()) { console.log("websub bad signature"); return txt("ok"); }
    const x = new TextDecoder().decode(raw), rows: any[] = [];
    for (const m of x.matchAll(/<entry>([\s\S]*?)<\/entry>/g)) {
      const v = m[1].match(/<yt:videoId>([^<]+)<\/yt:videoId>/)?.[1], c = m[1].match(/<yt:channelId>([^<]+)<\/yt:channelId>/)?.[1];
      if (v) rows.push({ video_id: v, channel_id: c ?? null });
    }
    for (const m of x.matchAll(/<at:deleted-entry[^>]*ref="yt:video:([^"]+)"/g)) rows.push({ video_id: m[1], deleted: true });
    if (rows.length) await sb.from("websub_queue").insert(rows);
    return txt("ok");
  } catch (e) {
    console.log("websub error", String(e));
    return txt("ok");   // ハブには失敗を返さない（再送の嵐を避ける）。記録はログに残す
  }
});

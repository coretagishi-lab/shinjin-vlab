import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const j = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });
const cleanGenres = (a: unknown) => [...new Set((Array.isArray(a) ? a : []).map((g) => String(g ?? "").replace(/[\r\n\t<>]/g, "").trim().slice(0, 8)).filter(Boolean))].slice(0, 5);
const RESCUE_MIN = 10;
const BIO_MAX = 1000;   // プロフィール（トレカの裏）の文字数の上限（2026-12-16 田岸さん：300文字から増やす）
const jstDayStart = () => { const n = new Date(Date.now() + 9 * 3600e3); n.setUTCHours(0, 0, 0, 0); return new Date(n.getTime() - 9 * 3600e3).toISOString(); };

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, URL0 = Deno.env.get("SUPABASE_URL")!;
    const sb = createClient(URL0, SERVICE);
    const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: { user } } = await sb.auth.getUser(jwt);
    if (!user) return j({ error: "not_logged_in" }, 401);
    const body = await req.json().catch(() => ({}));
    const sel = "id,title,custom_title,thumbnail_url,custom_icon_url,custom_bio,description,status,registered,collab_open,collab_genres,x_handle,subscriber_count,first_stream_at";
    const pushUsers = async (user_ids: string[], payload: unknown) => {
      try { await fetch(`${URL0}/functions/v1/push`, { method: "POST", headers: { Authorization: `Bearer ${SERVICE}`, "Content-Type": "application/json" }, body: JSON.stringify({ action: "users", user_ids, payload }) }); } catch (e) { console.log("push users failed", String(e)); }
    };
    const myIds = async () => ((await sb.from("channels").select("id").eq("owner_user_id", user.id)).data || []).map((r) => r.id);
    const ensureProfile = async (name: string) => {
      const { data: p } = await sb.from("profiles").select("user_id").eq("user_id", user.id).maybeSingle();
      if (!p) await sb.from("profiles").insert({ user_id: user.id, nickname: (name || "VTuber").slice(0, 20), role: "vtuber" });
      else await sb.from("profiles").update({ role: "vtuber" }).eq("user_id", user.id);
    };

    if (body.action === "claim") {
      if (!body.provider_token) { console.log("claim: no_token"); return j({ error: "no_token" }, 400); }
      const r = await fetch("https://www.googleapis.com/youtube/v3/channels?part=snippet,statistics&mine=true", { headers: { Authorization: `Bearer ${body.provider_token}` } });
      const d = await r.json();
      if (!r.ok) {
        const reason = d?.error?.errors?.[0]?.reason || d?.error?.status || "";
        console.log("claim: youtube error", r.status, reason, d?.error?.message);
        return j({ error: r.status === 403 && /insufficient|PERMISSION/i.test(reason + (d?.error?.message || "")) ? "no_scope" : "youtube", detail: d?.error?.message }, 400);
      }
      const items = d.items || [];
      if (!items.length) { console.log("claim: no_channel"); return j({ error: "no_channel" }, 400); }
      const results = [];
      for (const it of items) {
        const { data: ch } = await sb.from("channels").select("id,status,owner_user_id").eq("id", it.id).maybeSingle();
        if (ch?.owner_user_id && ch.owner_user_id !== user.id) { results.push({ id: it.id, title: it.snippet?.title, result: "taken" }); continue; }
        const now = new Date().toISOString();
        const s = it.statistics || {};
        const fresh = {
          title: it.snippet?.title || "(no title)", handle: it.snippet?.customUrl || null,
          description: it.snippet?.description || null,
          thumbnail_url: it.snippet?.thumbnails?.high?.url || it.snippet?.thumbnails?.default?.url || null,
          subscriber_count: s.hiddenSubscriberCount ? null : Number(s.subscriberCount || 0),
          subscriber_hidden: !!s.hiddenSubscriberCount, video_count: Number(s.videoCount || 0), view_count: Number(s.viewCount || 0),
        };
        if (ch) {
          await sb.from("channels").update({ ...fresh, registered: true, owner_user_id: user.id, registered_at: now }).eq("id", it.id);
          results.push({ id: it.id, title: it.snippet?.title, result: ch.status === "removed" ? "hidden" : "ok" });
        } else {
          const { error } = await sb.from("channels").insert({
            id: it.id, ...fresh, channel_created_at: it.snippet?.publishedAt || null,
            discovered_via: "self_register", status: "active", registered: true, owner_user_id: user.id, registered_at: now,
          });
          if (error) console.log("claim: insert error", error.message);
          results.push({ id: it.id, title: it.snippet?.title, result: error ? "error" : "added" });
        }
      }
      await ensureProfile(items[0]?.snippet?.title);
      const { data: mine } = await sb.from("channels").select(sel).eq("owner_user_id", user.id);
      return j({ results, mine: mine || [] });
    }

    if (body.action === "mine") {
      const { data: mine } = await sb.from("channels").select(sel).eq("owner_user_id", user.id);
      const ids = (mine || []).map((m) => m.id);
      const { data: sos } = ids.length ? await sb.from("rescue_calls").select("channel_id,created_at,expires_at").in("channel_id", ids).gte("created_at", jstDayStart()) : { data: [] };
      const { count } = ids.length ? await sb.from("collab_requests").select("id", { count: "exact", head: true }).in("to_channel", ids).eq("status", "pending") : { count: 0 };
      return j({ mine: mine || [], sos_today: sos || [], collab_pending: count || 0 });
    }

    if (body.action === "sos") {
      const { data: ch } = await sb.from("channels").select("id,title").eq("id", body.channel_id).eq("owner_user_id", user.id).maybeSingle();
      if (!ch) return j({ error: "not_owner" }, 403);
      const { data: used } = await sb.from("rescue_calls").select("id").eq("channel_id", ch.id).gte("created_at", jstDayStart()).limit(1);
      if (used?.length) return j({ error: "used_today" }, 400);
      const { data: st } = await sb.from("streams").select("id").eq("channel_id", ch.id).eq("status", "live").order("actual_start_at", { ascending: false }).limit(1);
      if (!st?.length) return j({ error: "not_live" }, 400);
      const msg = typeof body.message === "string" ? body.message.trim().slice(0, 40) : null;
      const { data: row, error } = await sb.from("rescue_calls").insert({ channel_id: ch.id, stream_id: st[0].id, message: msg || null, expires_at: new Date(Date.now() + RESCUE_MIN * 60e3).toISOString() }).select().single();
      if (error) return j({ error: "server", detail: error.message }, 500);
      let push = null;
      try {
        const r = await fetch(`${URL0}/functions/v1/push`, { method: "POST", headers: { Authorization: `Bearer ${SERVICE}`, "Content-Type": "application/json" }, body: JSON.stringify({ action: "rescue", channel_id: ch.id, stream_id: st[0].id, title: ch.title, message: msg, rescue_id: row.id }) });
        push = await r.json();
      } catch (e) { console.log("push call failed", String(e)); }
      return j({ ok: true, rescue: row, push });
    }

    if (body.action === "collab_send") {
      const mine = await myIds();
      if (!mine.includes(body.from_channel)) return j({ error: "not_owner" }, 403);
      if (body.from_channel === body.to_channel) return j({ error: "self" }, 400);
      const { data: to } = await sb.from("channels").select("id,title,registered,collab_open,owner_user_id").eq("id", body.to_channel).maybeSingle();
      if (!to?.registered || !to.collab_open || !to.owner_user_id) return j({ error: "not_open" }, 400);
      const { count: today } = await sb.from("collab_requests").select("id", { count: "exact", head: true }).eq("from_channel", body.from_channel).gte("created_at", jstDayStart());
      if ((today || 0) >= 10) return j({ error: "too_many" }, 400);
      const { data: prev } = await sb.from("collab_requests").select("id,status").eq("from_channel", body.from_channel).eq("to_channel", body.to_channel).in("status", ["pending", "accepted"]).limit(1);
      if (prev?.length) return j({ error: prev[0].status === "accepted" ? "already_ok" : "already" }, 400);
      const msg = typeof body.message === "string" ? body.message.trim().slice(0, 200) : null;
      const { error } = await sb.from("collab_requests").insert({ from_channel: body.from_channel, to_channel: body.to_channel, message: msg || null });
      if (error) return j({ error: "already" }, 400);
      const { data: from } = await sb.from("channels").select("title").eq("id", body.from_channel).maybeSingle();
      await pushUsers([to.owner_user_id], { title: `🤝 ${from?.title || "新人VTuber"}さんからコラボ申請が届きました`, body: msg || "マイページで確認してください", url: "/?tab=my&role=vtuber", tag: `collab-${body.from_channel}` });
      return j({ ok: true });
    }

    if (body.action === "collab_list") {
      const mine = await myIds();
      if (!mine.length) return j({ incoming: [], outgoing: [] });
      const cs = "id,title,thumbnail_url,x_handle,collab_genres,first_stream_at,subscriber_count,subscriber_hidden";
      const { data: inc } = await sb.from("collab_requests").select("*").in("to_channel", mine).order("created_at", { ascending: false }).limit(100);
      const { data: out } = await sb.from("collab_requests").select("*").in("from_channel", mine).order("created_at", { ascending: false }).limit(100);
      const other = [...new Set([...(inc || []).map((r) => r.from_channel), ...(out || []).map((r) => r.to_channel), ...mine])];
      const { data: chs } = await sb.from("channels").select(cs).in("id", other);
      const by = new Map((chs || []).map((c) => [c.id, c]));
      const view = (c: Record<string, unknown> | undefined, ok: boolean) => c ? { ...c, x_handle: ok ? c.x_handle : null } : null;
      return j({
        incoming: (inc || []).map((r) => ({ ...r, from: view(by.get(r.from_channel), r.status === "accepted"), to: by.get(r.to_channel) })),
        outgoing: (out || []).map((r) => ({ ...r, to: view(by.get(r.to_channel), r.status === "accepted"), from: by.get(r.from_channel) })),
      });
    }

    if (body.action === "collab_respond") {
      const mine = await myIds();
      const { data: r } = await sb.from("collab_requests").select("*").eq("id", body.id).maybeSingle();
      if (!r || !mine.includes(r.to_channel)) return j({ error: "not_owner" }, 403);
      if (r.status !== "pending") return j({ error: "done" }, 400);
      const status = body.accept ? "accepted" : "declined";
      await sb.from("collab_requests").update({ status, responded_at: new Date().toISOString() }).eq("id", r.id);
      if (body.accept) {
        const { data: f } = await sb.from("channels").select("owner_user_id").eq("id", r.from_channel).maybeSingle();
        const { data: t } = await sb.from("channels").select("title").eq("id", r.to_channel).maybeSingle();
        if (f?.owner_user_id) await pushUsers([f.owner_user_id], { title: `🎉 ${t?.title || ""}さんがコラボOKしてくれました！`, body: "マイページからXで連絡を取りましょう", url: "/?tab=my&role=vtuber", tag: `collab-ok-${r.id}` });
      }
      return j({ ok: true, status });
    }

    if (body.action === "update") {
      const { data: ch } = await sb.from("channels").select("id").eq("id", body.channel_id).eq("owner_user_id", user.id).maybeSingle();
      if (!ch) return j({ error: "not_owner" }, 403);
      const patch: Record<string, unknown> = {};
      if (typeof body.collab_open === "boolean") patch.collab_open = body.collab_open;
      if (Array.isArray(body.collab_genres)) patch.collab_genres = cleanGenres(body.collab_genres);
      if (typeof body.custom_title === "string") patch.custom_title = body.custom_title.replace(/[\r\n\t<>]/g, "").trim().slice(0, 20) || null;
      if (typeof body.custom_bio === "string") patch.custom_bio = body.custom_bio.replace(/\r/g, "").trim().slice(0, BIO_MAX) || null;
      if (body.custom_icon_url === null) patch.custom_icon_url = null;
      else if (typeof body.custom_icon_url === "string") {
        const base = `${URL0}/storage/v1/object/public/avatars/${user.id}/`;
        if (body.custom_icon_url.startsWith(base)) patch.custom_icon_url = body.custom_icon_url.slice(0, 400);
      }
      // XのIDは、画面からは送らなくなった（2026-12-16：コラボの連絡はVV内のメッセージに）。送られてきたときだけ更新する
      if (typeof body.x_handle === "string") {
        const h = body.x_handle.trim().replace(/^@/, "").replace(/^https?:\/\/(x|twitter)\.com\//i, "");
        patch.x_handle = /^[A-Za-z0-9_]{1,15}$/.test(h) ? h : null;
      }
      await sb.from("channels").update(patch).eq("id", ch.id);
      const { data: mine } = await sb.from("channels").select(sel).eq("owner_user_id", user.id);
      return j({ mine: mine || [] });
    }

    if (body.action === "unregister") {
      await sb.from("channels").update({ registered: false, owner_user_id: null, collab_open: false }).eq("id", body.channel_id).eq("owner_user_id", user.id);
      return j({ ok: true });
    }
    return j({ error: "bad_action" }, 400);
  } catch (e) {
    console.log("server error", String(e));
    return j({ error: "server", detail: String(e) }, 500);
  }
});

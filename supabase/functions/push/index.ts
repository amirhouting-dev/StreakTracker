// Streak push alerts. Deploy as an Edge Function named "push" with "Verify JWT" turned off.
import * as webpush from "jsr:@negrel/webpush@0.3";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const APP = "https://amirhouting-dev.github.io/StreakTracker/";
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "content-type, apikey, authorization", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const H = { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" };

async function db(path: string, init: RequestInit = {}) {
  const r = await fetch(`${URL_}/rest/v1/${path}`, { ...init, headers: { ...H, ...(init.headers || {}) } });
  if (!r.ok) throw new Error(`${path}: ${r.status} ${await r.text()}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}
const b64u = (u: Uint8Array) => btoa(String.fromCharCode(...u)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

let server: webpush.ApplicationServer | null = null;
let pub = "";
async function app() {
  if (server) return server;
  let row = (await db("push_keys?id=eq.1&select=*"))[0];
  if (!row) {
    const k = await webpush.generateVapidKeys({ extractable: true });
    const s = await webpush.ApplicationServer.new({ contactInformation: APP, vapidKeys: k });
    await db("push_keys", { method: "POST", headers: { Prefer: "resolution=ignore-duplicates" },
      body: JSON.stringify({ id: 1, pub: b64u(await s.getVapidPublicKeyRaw()), priv: await webpush.exportVapidKeys(k) }) });
    row = (await db("push_keys?id=eq.1&select=*"))[0];
  }
  server = await webpush.ApplicationServer.new({ contactInformation: APP, vapidKeys: await webpush.importVapidKeys(row.priv, { extractable: true }) });
  pub = row.pub;
  return server;
}

async function send(id: string, sub: webpush.PushSubscription, msg: Record<string, unknown>) {
  try {
    await (await app()).subscribe(sub).pushTextMessage(JSON.stringify(msg), { ttl: 6 * 3600, urgency: webpush.Urgency.High });
    return true;
  } catch (e) {
    if (e instanceof webpush.PushMessageError && e.isGone()) await db(`push_subs?id=eq.${id}`, { method: "DELETE" });
    else console.error("push failed", String(e));
    return false;
  }
}

const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const body = await req.json().catch(() => ({}));
  if (body.type === "init") { await app(); return json({ pub }); }

  const hook = (await db("push_hook?id=eq.1&select=secret"))[0]?.secret;
  if (!hook || req.headers.get("x-hook") !== hook) return json({ error: "forbidden" }, 403);

  if (body.type === "cron") {
    const due = await db("rpc/push_due", { method: "POST", body: "{}" });
    let n = 0;
    for (const d of due) {
      const s = d.streak || 0, h = d.habit || "your habit";
      const msg = s > 0
        ? { title: `🔥 Your ${s}-day streak ends at midnight!`, body: `Sparky here: log ${h} today to keep it alive.` }
        : { title: "Sparky misses you 🥺", body: `Today is a great day to start a ${h} streak.` };
      if (await send(d.id, d.sub, { ...msg, tag: "remind" })) n++;
      await db(`push_subs?id=eq.${d.id}`, { method: "PATCH", body: JSON.stringify({ last_sent: d.today }) });
    }
    return json({ sent: n, due: due.length });
  }

  if ((body.type === "reaction" || body.type === "nudge") && /^[0-9a-f-]{36}$/.test(body.to || "")) {
    const from = String(body.from || "A friend").slice(0, 24);
    const msg = body.type === "nudge"
      ? { title: `👋 ${from} nudged you`, body: "Your group is waiting. Log today and keep your streak!", tag: "nudge", url: "#friends" }
      : { title: `${from} sent you ${["🔥", "💪", "👏"].includes(body.emoji) ? body.emoji : "🔥"}`, body: "Keep that streak going!", tag: "rx", url: "#friends" };
    const subs = await db(`push_subs?entry_id=eq.${body.to}&select=id,sub`);
    let n = 0;
    for (const s of subs) if (await send(s.id, s.sub, msg)) n++;
    return json({ sent: n });
  }
  if (body.type === "chat" && Array.isArray(body.to)) {
    const ids = body.to.filter((x: unknown) => typeof x === "string" && /^[0-9a-f-]{36}$/.test(x)).slice(0, 50);
    if (!ids.length) return json({ sent: 0 });
    const msg = { title: `💬 ${String(body.from || "A friend").slice(0, 24)}`, body: String(body.text || "").slice(0, 120), tag: "chat", url: "#friends" };
    const subs = await db(`push_subs?entry_id=in.(${ids.join(",")})&select=id,sub`);
    let n = 0;
    for (const s of subs) if (await send(s.id, s.sub, msg)) n++;
    return json({ sent: n });
  }
  return json({ error: "unknown" }, 400);
});

// The same relay as ../relay.py, on Cloudflare, so a drive doesn't hang on a laptop's
// internet. Same rules: it can't read the messages, and it keeps nothing.
//   npx wrangler login && npx wrangler deploy
import { DurableObject } from "cloudflare:workers";

const ROOM = 8, FRAME = 27, MAX_PHONES = 200, MAX_ROOMS = 11, MAX_IN_ROOM = 12, PER_SECOND = 30;
const hex = (b) => [...b].map((x) => x.toString(16).padStart(2, "0")).join("");

export default {
  async fetch(req, env) {
    const { pathname } = new URL(req.url);
    if (pathname !== "/v2v" && pathname !== "/health") return new Response("not here\n", { status: 404 });
    // One hub, near India, for everybody. Split by room if this ever gets busy.
    return env.HUB.get(env.HUB.idFromName("hub"), { locationHint: "apac" }).fetch(req);
  },
};

export class Hub extends DurableObject {
  allowance = new WeakMap();

  constructor(ctx, env) {
    super(ctx, env);
    // Keeps idle phones connected without waking this up.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(req) {
    const phones = this.ctx.getWebSockets();
    if (new URL(req.url).pathname === "/health") {
      return Response.json({ ok: true, phones: phones.length }, { headers: { "cache-control": "no-store" } });
    }
    if (req.headers.get("upgrade") !== "websocket") return new Response("websocket only\n", { status: 426 });
    if (phones.length >= MAX_PHONES) return new Response("full\n", { status: 503 });
    const { 0: theirs, 1: mine } = new WebSocketPair();
    this.ctx.acceptWebSocket(mine);
    mine.serializeAttachment([]);
    return new Response(null, { status: 101, webSocket: theirs });
  }

  tooFast(ws) {
    const now = Date.now(), a = this.allowance.get(ws) ?? { left: PER_SECOND, at: now };
    a.left = Math.min(PER_SECOND, a.left + ((now - a.at) / 1000) * PER_SECOND) - 1;
    a.at = now;
    this.allowance.set(ws, a);
    if (a.left < 0) a.left = 0;
    return a.left <= 0;
  }

  webSocketMessage(ws, m) {
    if (this.tooFast(ws)) return;
    const others = this.ctx.getWebSockets().filter((o) => o !== ws);
    const rooms = (o) => o.deserializeAttachment() ?? [];
    if (typeof m === "string") {
      if (m.length > 1024) return;
      let want;
      try { want = JSON.parse(m).rooms; } catch { return; }
      if (!Array.isArray(want)) return;
      want = [...new Set(want.slice(0, MAX_ROOMS).filter((r) => typeof r === "string" && /^[0-9a-f]{16}$/.test(r)))];
      const had = rooms(ws);
      ws.serializeAttachment(want.filter((r) => had.includes(r) || others.filter((o) => rooms(o).includes(r)).length < MAX_IN_ROOM));
      return;
    }
    if (m.byteLength !== ROOM + FRAME) return;
    const room = hex(new Uint8Array(m, 0, ROOM));
    if (!rooms(ws).includes(room)) return;
    for (const o of others) {
      if (rooms(o).includes(room)) try { o.send(m); } catch { /* on its way out */ }
    }
  }

  webSocketClose(ws) { try { ws.close(); } catch { /* gone */ } }
  webSocketError(ws) { try { ws.close(); } catch { /* gone */ } }
}

// Tsubasa's sync relay (iPhone plan M7; design in docs/iphone-design.md §13).
//
// One Durable Object per room. A room is named by HKDF(secret, "room") and written with a token
// HKDF(secret, "token"); the secret itself (and the key the blobs are sealed with) never leaves
// the devices. The relay keeps an append-only list of sealed blobs with a sequence number each and
// tells connected devices when there's something new. It can't read anything it stores.
//
//   POST /v1/<room>/push    {"device", "blobs": [..]}            → {"seq"}      (Bearer token)
//   GET  /v1/<room>/pull?after=n                                  → {"items": [{"seq", "device", "blob"}], "last", "more"}
//   GET  /v1/<room>/live    WebSocket: the server sends {"seq": n} when blobs arrive
//   POST /v1/<room>/forget  drops the room (every device's data on the relay)
//
// The first push sets the room's token (its SHA-256 is kept); afterwards every call needs it.

import { DurableObject } from "cloudflare:workers";

export interface Env {
  ROOMS: DurableObjectNamespace<Room>;
}

const MAX_BLOB = 256 * 1024; // one message
const MAX_ROOM = 20 * 1024 * 1024; // a room's blobs in all
const MAX_ITEMS = 200; // per pull
const PUSHES_PER_MINUTE = 120;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const m = url.pathname.match(/^\/v1\/([0-9a-f]{32})\/(push|pull|live|forget)$/);
    if (!m) return url.pathname === "/" ? new Response("Tsubasa sync relay\n") : json({ error: "not found" }, 404);
    const stub = env.ROOMS.get(env.ROOMS.idFromName(m[1]));
    return stub.fetch(request);
  },
};

async function sha256(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export class Room extends DurableObject<Env> {
  sql: SqlStorage;
  pushes: number[] = [];

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS blobs (seq INTEGER PRIMARY KEY AUTOINCREMENT, device TEXT NOT NULL, blob TEXT NOT NULL, at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    `);
  }

  private meta(key: string): string | undefined {
    const r = this.sql.exec("SELECT value FROM meta WHERE key = ?", key).toArray()[0];
    return r ? String(r.value) : undefined;
  }

  /** The token is right (or, on a room's first push, becomes the room's). */
  private async allowed(request: Request, claim: boolean): Promise<boolean> {
    const auth = request.headers.get("authorization") ?? "";
    const token = auth.startsWith("Bearer ") ? auth.slice(7) : new URL(request.url).searchParams.get("token") ?? "";
    if (!/^[0-9a-f]{64}$/.test(token)) return false;
    const hash = await sha256(token);
    const have = this.meta("token");
    if (have) return have === hash;
    if (!claim) return false;
    this.sql.exec("INSERT INTO meta (key, value) VALUES ('token', ?)", hash);
    return true;
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const what = url.pathname.split("/").pop();
    if (what === "push" && request.method === "POST") return this.push(request);
    if (what === "pull" && request.method === "GET") return this.pull(request, url);
    if (what === "live") return this.live(request);
    if (what === "forget" && request.method === "POST") return this.forget(request);
    return json({ error: "not found" }, 404);
  }

  private async push(request: Request): Promise<Response> {
    if (!(await this.allowed(request, true))) return json({ error: "not allowed" }, 403);
    const now = Date.now();
    this.pushes = this.pushes.filter((t) => now - t < 60_000);
    if (this.pushes.length >= PUSHES_PER_MINUTE) return json({ error: "slow down" }, 429);
    this.pushes.push(now);
    let body: { device?: unknown; blobs?: unknown };
    try {
      body = await request.json();
    } catch {
      return json({ error: "bad body" }, 400);
    }
    const device = typeof body.device === "string" ? body.device.slice(0, 64) : "";
    const blobs = Array.isArray(body.blobs) ? body.blobs.filter((b): b is string => typeof b === "string") : [];
    if (!device || blobs.length === 0) return json({ error: "nothing to push" }, 400);
    if (blobs.some((b) => b.length > MAX_BLOB)) return json({ error: "too big" }, 413);
    const size = Number(this.sql.exec("SELECT COALESCE(SUM(LENGTH(blob)), 0) AS n FROM blobs").one().n);
    if (size + blobs.reduce((a, b) => a + b.length, 0) > MAX_ROOM) return json({ error: "room full" }, 507);
    let seq = 0;
    for (const b of blobs) {
      seq = Number(this.sql.exec("INSERT INTO blobs (device, blob, at) VALUES (?, ?, ?) RETURNING seq", device, b, now).one().seq);
    }
    // Everyone listening: there's something new.
    for (const ws of this.ctx.getWebSockets()) {
      try {
        ws.send(JSON.stringify({ seq, device }));
      } catch {}
    }
    return json({ seq });
  }

  private async pull(request: Request, url: URL): Promise<Response> {
    if (!(await this.allowed(request, false))) return json({ error: "not allowed" }, 403);
    const after = Math.max(0, Number(url.searchParams.get("after") ?? 0) || 0);
    const items = this.sql
      .exec("SELECT seq, device, blob FROM blobs WHERE seq > ? ORDER BY seq LIMIT ?", after, MAX_ITEMS + 1)
      .toArray()
      .map((r) => ({ seq: Number(r.seq), device: String(r.device), blob: String(r.blob) }));
    const more = items.length > MAX_ITEMS;
    if (more) items.pop();
    const last = Number(this.sql.exec("SELECT COALESCE(MAX(seq), 0) AS n FROM blobs").one().n);
    return json({ items, last, more });
  }

  private async live(request: Request): Promise<Response> {
    if (request.headers.get("upgrade") !== "websocket") return json({ error: "a WebSocket" }, 426);
    if (!(await this.allowed(request, false))) return json({ error: "not allowed" }, 403);
    const pair = new WebSocketPair();
    // Hibernatable: the room sleeps while nobody writes, and costs nothing.
    this.ctx.acceptWebSocket(pair[1]);
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer) {
    if (message === "ping") ws.send("pong");
  }

  async webSocketClose(ws: WebSocket, code: number) {
    try {
      ws.close(code, "bye");
    } catch {}
  }

  private async forget(request: Request): Promise<Response> {
    if (!(await this.allowed(request, false))) return json({ error: "not allowed" }, 403);
    this.sql.exec("DELETE FROM blobs; DELETE FROM meta;");
    for (const ws of this.ctx.getWebSockets()) ws.close(1000, "forgotten");
    return json({ ok: true });
  }
}

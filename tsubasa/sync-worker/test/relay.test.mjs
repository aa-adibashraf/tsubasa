// Checks a running relay (npm run dev): push, pull, the token, the live socket.
// Usage: node test/relay.test.mjs [http://localhost:8787]
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const base = process.argv[2] ?? "http://localhost:8787";
const room = randomBytes(16).toString("hex");
const token = randomBytes(32).toString("hex");
const at = (p) => `${base}/v1/${room}/${p}`;
const auth = (t = token) => ({ authorization: `Bearer ${t}`, "content-type": "application/json" });

const pushed = await fetch(at("push"), { method: "POST", headers: auth(), body: JSON.stringify({ device: "a", blobs: ["b1", "b2"] }) });
assert.equal(pushed.status, 200);
assert.equal((await pushed.json()).seq, 2);

const stranger = await fetch(at("push"), { method: "POST", headers: auth(randomBytes(32).toString("hex")), body: JSON.stringify({ device: "x", blobs: ["evil"] }) });
assert.equal(stranger.status, 403, "another token can't write");
assert.equal((await fetch(at("pull?after=0"), { headers: auth(randomBytes(32).toString("hex")) })).status, 403, "or read");

// Live: a socket hears the next push.
const ws = new WebSocket(at("live").replace(/^http/, "ws") + `?token=${token}`);
await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = no; });
const heard = new Promise((ok) => { ws.onmessage = (e) => ok(JSON.parse(e.data)); });
await fetch(at("push"), { method: "POST", headers: auth(), body: JSON.stringify({ device: "b", blobs: ["b3"] }) });
assert.deepEqual(await heard, { seq: 3, device: "b" });
ws.close();

const pulled = await (await fetch(at("pull?after=1"), { headers: auth() })).json();
assert.deepEqual(pulled.items.map((i) => [i.seq, i.device, i.blob]), [[2, "a", "b2"], [3, "b", "b3"]]);
assert.equal(pulled.last, 3);

assert.equal((await fetch(at("forget"), { method: "POST", headers: auth() })).status, 200);
console.log("relay ok");

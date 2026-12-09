# Tsubasa sync relay

A Cloudflare Worker with one Durable Object per room. Devices push sealed blobs, pull them by
sequence number and hear about new ones on a WebSocket. It never sees a key: rooms are named by
`HKDF(secret, "room")`, writes need `HKDF(secret, "token")` (the room keeps its SHA-256), and every
blob is XChaCha20-Poly1305 under `HKDF(secret, "key")`, sealed in `tsubasa-core` (`syncops.rs`).

Free tier is plenty for personal use (a heavy day is a few hundred requests).

    npm install
    npm run dev                       # local relay on http://127.0.0.1:8787
    npm test -- http://127.0.0.1:8787 # push, pull, the token, the live socket
    npx wrangler login && npm run deploy

Then on each device: Settings › Sync › the Worker's address; Turn On Sync on one, scan its QR (or
type its code) on the others.

Limits: 256 KB a message, 20 MB a room, 120 pushes a minute. `POST /v1/<room>/forget` drops a room.

Trying it without a second phone: `cargo run -p tsubasa-core --example sync_peer` plays a second
device with its own store (`code`, `seed`, `message`, `receive`, `pages`, `close`).

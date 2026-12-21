import { fromHex, proofOk, tokenHash } from "./pow.ts";
import { clientIp, LEGACY_TTL_MS, MAX_WIRE, RELAY_TTL_MS, type Store } from "./store.ts";

const JSON_HEADERS = { "content-type": "application/json; charset=utf-8" };

export async function handle(request: Request, store: Store, powBits: number): Promise<Response> {
  const url = new URL(request.url);
  const parts = url.pathname.split("/").filter(Boolean);
  try {
    if (request.method === "GET" && (parts.length === 0 || (parts[0] === "v1" && parts[1] === "health"))) {
      return json({ ok: true, service: "luar" }, 200);
    }
    if (parts[0] !== "v1" || parts[1] !== "mailboxes") return json({ error: "not_found" }, 404);

    if (request.method === "POST" && parts.length === 2) {
      return create(request, store, powBits);
    }
    const id = parts[2] ?? "";
    if (!/^[0-9a-f]{32}$/.test(id)) return json({ error: "not_found" }, 404);

    if (request.method === "PUT" && parts[3] === "envelopes" && parts.length === 4) {
      return put(request, store, id);
    }
    if (request.method === "GET" && parts[3] === "envelopes" && parts.length === 4) {
      return list(request, store, id, url);
    }
    if (request.method === "POST" && parts[3] === "envelopes" && parts[5] === "ack" && parts.length === 6) {
      return ack(request, store, id, Number(parts[4]));
    }
    if (parts[3] === "presence" && parts.length === 4) {
      if (request.method === "POST") return stamp(request, store, id);
      if (request.method === "GET") return presence(request, store, id);
    }
    if (parts[3] === "receipts" && parts.length === 4) {
      if (request.method === "GET") return receipts(request, store, id);
      if (request.method === "POST") return forget(request, store, id);
    }
    if (parts[3] === "saw" && parts.length === 4) {
      if (request.method === "POST") return setSaw(request, store, id);
      if (request.method === "GET") return getSaw(request, store, id);
    }
    if (parts[3] === "gone" && parts.length === 4) {
      if (request.method === "POST") return setGone(request, store, id);
      if (request.method === "GET") return getGone(request, store, id);
    }
    if (request.method === "POST" && parts[3] === "withdraw" && parts.length === 4) {
      return withdraw(request, store, id);
    }
    if (request.method === "POST" && parts[3] === "poll" && parts.length === 4) {
      return poll(request, store, id);
    }
    return json({ error: "not_found" }, 404);
  } finally {
    /* The caller closes the store. */
  }
}

async function create(request: Request, store: Store, powBits: number): Promise<Response> {
  if (!(await store.allow(`create:${clientIp(request)}`, 20, 60 * 60 * 1000))) {
    return json({ error: "rate" }, 429);
  }
  const body = await readJson(request);
  if (!body) return json({ error: "size" }, 400);
  const id = fromHex(String(body.mailbox_id ?? ""));
  const readHash = fromHex(String(body.read_hash ?? ""));
  const writeHash = fromHex(String(body.write_hash ?? ""));
  const nonce = BigInt(String(body.nonce ?? "0"));
  if (!id || id.length !== 16 || !readHash || readHash.length !== 32 || !writeHash || writeHash.length !== 32) {
    return json({ error: "pow" }, 400);
  }
  if (!proofOk(id, nonce, powBits)) return json({ error: "pow" }, 400);
  const result = await store.createMailbox({ id: toHex(id), readHash, writeHash });
  if (result === "conflict") return json({ error: "conflict" }, 409);
  return json({ ok: true }, result === "created" ? 201 : 200);
}

async function put(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`put:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const body = await readJson(request);
  if (!body || typeof body.wire !== "string") return json({ error: "size" }, 400);
  const wire = Buffer.from(body.wire, "base64");
  if (wire.length === 0 || wire.length > MAX_WIRE) return json({ error: "size" }, 413);
  const sizeClass = Number(body.size_class);
  const ttl = request.headers.get("x-luar-relay") === "outbox" ? RELAY_TTL_MS : LEGACY_TTL_MS;
  const seq = await store.put(id, token, new Uint8Array(wire), sizeClass, ttl);
  if (seq === "auth") return json({ error: "auth" }, 401);
  if (seq === "quota") return json({ error: "quota" }, 413);
  if (seq === "size") return json({ error: "size" }, 400);
  return json({ ok: true, seq, expires_at: Date.now() + ttl }, 200);
}

async function stamp(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`presence:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.stamp(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ ok: true }, 200);
}

async function presence(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`get:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.presence(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json(result, 200);
}

async function setSaw(request: Request, store: Store, id: string): Promise<Response> {
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const body = await readJson(request);
  const cursor = Number(body?.cursor);
  if (!Number.isFinite(cursor) || cursor < 0 || cursor > Number.MAX_SAFE_INTEGER) return json({ error: "size" }, 400);
  const result = await store.setSaw(id, token, cursor);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ ok: true }, 200);
}

async function setGone(request: Request, store: Store, id: string): Promise<Response> {
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.setGone(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ ok: true }, 200);
}

async function getGone(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`get:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.getGone(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ gone: result }, 200);
}

async function withdraw(request: Request, store: Store, id: string): Promise<Response> {
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const body = await readJson(request);
  const digest = typeof body?.digest === "string" ? body.digest : "";
  const result = await store.withdraw(id, token, digest);
  if (result === "auth") return json({ error: "auth" }, 401);
  if (result === "kept") return json({ error: "kept" }, 409);
  return json({ ok: true }, 200);
}

async function getSaw(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`get:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.getSaw(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ cursor: result }, 200);
}

async function receipts(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`get:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const result = await store.receipts(id, token);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ digests: result }, 200);
}

async function forget(request: Request, store: Store, id: string): Promise<Response> {
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const body = await readJson(request);
  const digests = Array.isArray(body?.digests) ? body.digests.filter((item): item is string => typeof item === "string") : [];
  const result = await store.forgetReceipts(id, token, digests);
  if (result === "auth") return json({ error: "auth" }, 401);
  return json({ ok: true }, 200);
}

async function list(request: Request, store: Store, id: string, url: URL): Promise<Response> {
  if (!(await store.allow(`get:${id}`, 120, 60_000))) return json({ error: "rate" }, 429);
  const token = bearer(request);
  if (!token) return json({ error: "auth" }, 401);
  const after = Number(url.searchParams.get("after") ?? "0");
  const rows = await store.list(id, token, Number.isFinite(after) ? after : 0);
  if (rows === "auth") return json({ error: "auth" }, 401);
  return json({
    envelopes: rows.map((row) => ({
      seq: row.seq,
      size_class: row.sizeClass,
      wire: Buffer.from(row.wire).toString("base64"),
    })),
  }, 200);
}

async function ack(request: Request, store: Store, id: string, seq: number): Promise<Response> {
  const token = bearer(request);
  if (!token || !Number.isInteger(seq)) return json({ error: "auth" }, 401);
  const result = await store.ack(id, token, seq);
  if (result === "auth") return json({ error: "auth" }, 401);
  if (result === "missing") return json({ ok: true }, 200);
  return json({ ok: true }, 200);
}

async function poll(request: Request, store: Store, id: string): Promise<Response> {
  if (!(await store.allow(`poll:${id}`, 180, 60_000))) return json({ error: "rate" }, 429);
  const writeToken = bearer(request);
  if (!writeToken) return json({ error: "auth" }, 401);
  const body = await readJson(request);
  if (!body) return json({ error: "size" }, 400);
  const inbox = String(body.inbox ?? "");
  if (!/^[0-9a-f]{32}$/.test(inbox)) return json({ error: "auth" }, 401);
  const readToken = fromHex(String(body.read_token ?? ""));
  if (!readToken || readToken.length !== 32) return json({ error: "auth" }, 401);
  if ((await store.getGone(inbox, readToken)) === "auth") return json({ error: "auth" }, 401);
  if ((await store.stamp(id, writeToken)) === "auth") return json({ error: "auth" }, 401);

  const putsIn = Array.isArray(body.puts) ? body.puts.slice(0, 20) : [];
  const puts: Array<{ ok: boolean; seq?: number; expires_at?: number; error?: string }> = [];
  for (const item of putsIn) {
    const record = item && typeof item === "object" ? (item as { wire?: unknown; size_class?: unknown }) : {};
    const wireText = typeof record.wire === "string" ? record.wire : "";
    const wire = Buffer.from(wireText, "base64");
    const sizeClass = Number(record.size_class);
    if (wire.length === 0 || wire.length > MAX_WIRE) {
      puts.push({ ok: false, error: "size" });
      continue;
    }
    // An open chat retries the same note about once a second.
    if (!(await store.allow(`put:${id}`, 120, 60_000))) {
      puts.push({ ok: false, error: "rate" });
      continue;
    }
    const seq = await store.put(id, writeToken, new Uint8Array(wire), sizeClass, RELAY_TTL_MS);
    if (seq === "auth") return json({ error: "auth" }, 401);
    if (typeof seq !== "number") {
      puts.push({ ok: false, error: seq });
      continue;
    }
    puts.push({ ok: true, seq, expires_at: Date.now() + RELAY_TTL_MS });
  }

  const forgets = Array.isArray(body.forget) ? body.forget.filter((item): item is string => typeof item === "string").slice(0, 20) : [];
  if (forgets.length > 0 && (await store.forgetReceipts(id, writeToken, forgets)) === "auth") {
    return json({ error: "auth" }, 401);
  }

  const acked: number[] = [];
  const ackList = Array.isArray(body.acks) ? body.acks.slice(0, 40) : [];
  for (const seq of ackList) {
    if (typeof seq !== "number" || !Number.isInteger(seq) || seq < 0) continue;
    const result = await store.ack(inbox, readToken, seq);
    if (result === "auth") return json({ error: "auth" }, 401);
    acked.push(seq);
  }

  const after = Number(body.after ?? 0);
  const rows = await store.list(inbox, readToken, Number.isFinite(after) && after > 0 ? after : 0);
  if (rows === "auth") return json({ error: "auth" }, 401);
  const receipts = await store.receipts(id, writeToken);
  if (receipts === "auth") return json({ error: "auth" }, 401);

  let sawPosted = false;
  if (body.saw !== null && body.saw !== undefined) {
    const cursor = Number(body.saw);
    if (Number.isFinite(cursor) && cursor >= 0 && cursor <= Number.MAX_SAFE_INTEGER) {
      if ((await store.setSaw(inbox, readToken, cursor)) === "auth") return json({ error: "auth" }, 401);
      sawPosted = true;
    }
  }
  const saw = await store.getSaw(id, writeToken);
  if (saw === "auth") return json({ error: "auth" }, 401);
  const gone = await store.getGone(inbox, readToken);
  if (gone === "auth") return json({ error: "auth" }, 401);
  const here = await store.presence(inbox, readToken);
  if (here === "auth") return json({ error: "auth" }, 401);

  return json({
    puts,
    acked,
    envelopes: rows.map((row) => ({
      seq: row.seq,
      size_class: row.sizeClass,
      wire: Buffer.from(row.wire).toString("base64"),
    })),
    receipts,
    saw,
    saw_posted: sawPosted,
    gone,
    fresh: here.fresh,
    seen_at: here.seen_at,
  }, 200);
}

function bearer(request: Request): Uint8Array | null {
  const header = request.headers.get("Authorization") ?? "";
  const match = /^Bearer ([0-9a-fA-F]+)$/.exec(header);
  if (!match) return null;
  const token = fromHex(match[1] ?? "");
  if (!token || token.length !== 32) return null;
  const hashed = tokenHash(token);
  if (hashed.length !== 32) return null;
  return token;
}

async function readJson(request: Request): Promise<Record<string, unknown> | null> {
  const declared = Number(request.headers.get("content-length") ?? "0");
  if (declared > 6_000_000) return null;
  try {
    const body = await request.json();
    if (!body || typeof body !== "object" || Array.isArray(body)) return null;
    return body as Record<string, unknown>;
  } catch {
    return null;
  }
}

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

function toHex(bytes: Uint8Array): string {
  return [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

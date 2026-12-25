import assert from "node:assert/strict";
import test from "node:test";
import { blake3 } from "@noble/hashes/blake3";
import { handle } from "../src/http.ts";
import { leadingZeroBits, powHash, toHex, tokenHash } from "../src/pow.ts";
import { assembleChunks, LEGACY_TTL_MS, MemoryStore, RELAY_TTL_MS } from "../src/store.ts";

function solve(id: Uint8Array, bits: number): bigint {
  let nonce = 0n;
  while (nonce < 2_000_000n) {
    if (leadingZeroBits(powHash(id, nonce)) >= bits) return nonce;
    nonce += 1n;
  }
  throw new Error("pow");
}

async function call(store: MemoryStore, method: string, path: string, body?: unknown, token?: Uint8Array, extra?: Record<string, string>) {
  const headers = new Headers(extra);
  if (body !== undefined) headers.set("content-type", "application/json");
  if (token) headers.set("authorization", `Bearer ${toHex(token)}`);
  const request = new Request(`https://luar.test${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const response = await handle(request, store, 8);
  const text = await response.text();
  return { status: response.status, body: text ? JSON.parse(text) : {} };
}

test("a missing chunk is not a delivered envelope", () => {
  const one = new Uint8Array([1, 2, 3]);
  const two = new Uint8Array([4, 5]);
  const full = assembleChunks(2, [
    { i: 1, data: two },
    { i: 0, data: one },
  ]);
  assert.deepEqual(full, new Uint8Array([1, 2, 3, 4, 5]));
  assert.equal(assembleChunks(2, [{ i: 0, data: one }]), null);
  assert.equal(assembleChunks(2, [{ i: 0, data: one }, { i: 1, data: new Uint8Array() }]), null);
});

test("health answers without a mailbox", async () => {
  const response = await call(new MemoryStore(), "GET", "/v1/health");
  assert.equal(response.status, 200);
  assert.equal(response.body.ok, true);
});

test("a note is stored once, read with the read token, and deleted on ack", async () => {
  const store = new MemoryStore();
  const id = new Uint8Array(16);
  id[0] = 7;
  const read = new Uint8Array(32).fill(1);
  const write = new Uint8Array(32).fill(2);
  const created = await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  assert.equal(created.status, 201);

  const again = await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  assert.equal(again.status, 200);

  const wire = Buffer.from("hello-envelope").toString("base64");
  const put = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  assert.equal(put.status, 200);
  const retry = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  assert.equal(retry.body.seq, put.body.seq);

  const denied = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, write);
  assert.equal(denied.status, 401);

  const listed = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(listed.status, 200);
  assert.equal(listed.body.envelopes.length, 1);
  assert.equal(listed.body.envelopes[0].wire, wire);

  const acked = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/envelopes/${put.body.seq}/ack`, {}, read);
  assert.equal(acked.status, 200);
  const empty = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(empty.body.envelopes.length, 0);
});

test("a relay copy lasts seven days, then the same bytes can be stored again", async () => {
  const store = new MemoryStore();
  let clock = 1_700_000_000_000;
  store.now = () => clock;
  const id = new Uint8Array(16);
  id[0] = 9;
  const read = new Uint8Array(32).fill(3);
  const write = new Uint8Array(32).fill(4);
  const created = await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  assert.equal(created.status, 201);
  const wire = Buffer.from("again-later").toString("base64");
  const put = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write, { "x-luar-relay": "outbox" });
  assert.equal(put.status, 200);
  assert.ok(put.body.expires_at > Date.now() + 6 * 24 * 60 * 60 * 1000);
  assert.ok(put.body.expires_at < Date.now() + 8 * 24 * 60 * 60 * 1000);
  assert.equal(RELAY_TTL_MS, 7 * 24 * 60 * 60 * 1000);

  clock += RELAY_TTL_MS + 1;
  const listed = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(listed.body.envelopes.length, 0);
  const again = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write, { "x-luar-relay": "outbox" });
  assert.notEqual(again.body.seq, put.body.seq);
});

test("a phone that cannot resend still gets thirty days", async () => {
  const store = new MemoryStore();
  let clock = 1_700_000_000_000;
  store.now = () => clock;
  const id = new Uint8Array(16);
  id[0] = 15;
  const read = new Uint8Array(32).fill(9);
  const write = new Uint8Array(32).fill(10);
  await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  const wire = Buffer.from("legacy-copy").toString("base64");
  const put = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  assert.ok(put.body.expires_at > Date.now() + 29 * 24 * 60 * 60 * 1000);
  clock += RELAY_TTL_MS + 1;
  const still = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(still.body.envelopes.length, 1);
  clock += LEGACY_TTL_MS;
  const gone = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(gone.body.envelopes.length, 0);
});

test("an ack leaves a receipt the writer can read once", async () => {
  const store = new MemoryStore();
  const id = new Uint8Array(16);
  id[0] = 11;
  const read = new Uint8Array(32).fill(5);
  const write = new Uint8Array(32).fill(6);
  await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  const raw = new Uint8Array(Buffer.from("hello-envelope"));
  const wire = Buffer.from(raw).toString("base64");
  const digest = toHex(tokenHash(raw));
  const put = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  const acked = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/envelopes/${put.body.seq}/ack`, {}, read);
  assert.equal(acked.status, 200);
  const hidden = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/receipts`, undefined, read);
  assert.equal(hidden.status, 401);
  const listed = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/receipts`, undefined, write);
  assert.deepEqual(listed.body.digests, [digest]);
  const forgot = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/receipts`, { digests: [digest] }, write);
  assert.equal(forgot.status, 200);
  const empty = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/receipts`, undefined, write);
  assert.deepEqual(empty.body.digests, []);
});

test("presence is a stamp the reader can see for the relay week", async () => {
  const store = new MemoryStore();
  let clock = 1_700_000_000_000;
  store.now = () => clock;
  const id = new Uint8Array(16);
  id[0] = 13;
  const read = new Uint8Array(32).fill(7);
  const write = new Uint8Array(32).fill(8);
  await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  const denied = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/presence`, undefined, write);
  assert.equal(denied.status, 401);
  const stamped = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/presence`, {}, write);
  assert.equal(stamped.status, 200);
  const fresh = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/presence`, undefined, read);
  assert.equal(fresh.body.fresh, true);
  assert.equal(fresh.body.seen_at, clock);
  clock += RELAY_TTL_MS + 1;
  const stale = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/presence`, undefined, read);
  assert.equal(stale.body.fresh, false);
});

test("opening a chat publishes how far the reader got, and the writer can read it", async () => {
  const store = new MemoryStore();
  const id = new Uint8Array(16);
  id[0] = 19;
  const read = new Uint8Array(32).fill(3);
  const write = new Uint8Array(32).fill(4);
  await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  const denied = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/saw`, { cursor: 160 }, write);
  assert.equal(denied.status, 401);
  const posted = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/saw`, { cursor: 160 }, read);
  assert.equal(posted.status, 200);
  const older = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/saw`, { cursor: 40 }, read);
  assert.equal(older.status, 200);
  const hidden = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/saw`, undefined, read);
  assert.equal(hidden.status, 401);
  const seen = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/saw`, undefined, write);
  assert.equal(seen.body.cursor, 160);
});

test("deleting a chat is a flag, and a note can be withdrawn before it is acked", async () => {
  const store = new MemoryStore();
  const id = new Uint8Array(16);
  id[0] = 21;
  const read = new Uint8Array(32).fill(5);
  const write = new Uint8Array(32).fill(6);
  await call(store, "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(blake3(read)),
    write_hash: toHex(blake3(write)),
    nonce: solve(id, 8).toString(),
  });
  const denied = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/gone`, {}, read);
  assert.equal(denied.status, 401);
  const posted = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/gone`, {}, write);
  assert.equal(posted.status, 200);
  const hidden = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/gone`, undefined, write);
  assert.equal(hidden.status, 401);
  const seen = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/gone`, undefined, read);
  assert.equal(seen.body.gone, true);

  const raw = Buffer.from("pull-this-back");
  const digest = toHex(tokenHash(raw));
  const wire = raw.toString("base64");
  const put = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  assert.equal(put.status, 200);
  const refused = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/withdraw`, { digest }, read);
  assert.equal(refused.status, 401);
  const pulled = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/withdraw`, { digest }, write);
  assert.equal(pulled.status, 200);
  const empty = await call(store, "GET", `/v1/mailboxes/${toHex(id)}/envelopes?after=0`, undefined, read);
  assert.equal(empty.body.envelopes.length, 0);

  const again = await call(store, "PUT", `/v1/mailboxes/${toHex(id)}/envelopes`, { wire, size_class: 32 }, write);
  await call(store, "POST", `/v1/mailboxes/${toHex(id)}/envelopes/${again.body.seq}/ack`, {}, read);
  const kept = await call(store, "POST", `/v1/mailboxes/${toHex(id)}/withdraw`, { digest }, write);
  assert.equal(kept.status, 409);
  assert.equal(kept.body.error, "kept");
});

test("one poll puts, reads, and acks across the two mailboxes", async () => {
  const store = new MemoryStore();
  const out = new Uint8Array(16);
  out[0] = 3;
  const inn = new Uint8Array(16);
  inn[0] = 4;
  const outRead = new Uint8Array(32).fill(3);
  const outWrite = new Uint8Array(32).fill(4);
  const inRead = new Uint8Array(32).fill(5);
  const inWrite = new Uint8Array(32).fill(6);
  for (const [id, read, write] of [
    [out, outRead, outWrite],
    [inn, inRead, inWrite],
  ] as const) {
    const created = await call(store, "POST", "/v1/mailboxes", {
      mailbox_id: toHex(id),
      read_hash: toHex(blake3(read)),
      write_hash: toHex(blake3(write)),
      nonce: solve(id, 8).toString(),
    });
    assert.equal(created.status, 201);
  }
  const raw = Buffer.from("one-poll");
  const wire = raw.toString("base64");
  const sent = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(out)}/poll`,
    { inbox: toHex(inn), read_token: toHex(inRead), puts: [{ wire, size_class: 32 }], after: 0, acks: [], saw: 40 },
    outWrite,
  );
  assert.equal(sent.status, 200);
  assert.equal(sent.body.puts[0].ok, true);
  assert.equal(sent.body.saw_posted, true);
  const seq = sent.body.puts[0].seq;

  const got = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(inn)}/poll`,
    { inbox: toHex(out), read_token: toHex(outRead), puts: [], after: 0, acks: [] },
    inWrite,
  );
  assert.equal(got.status, 200);
  assert.equal(got.body.envelopes.length, 1);
  assert.equal(got.body.envelopes[0].wire, wire);
  assert.equal(got.body.saw, 40);
  assert.equal(got.body.fresh, true);
  assert.equal(got.body.seen_at > 0, true);

  const acked = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(inn)}/poll`,
    { inbox: toHex(out), read_token: toHex(outRead), puts: [], after: 0, acks: [seq] },
    inWrite,
  );
  assert.equal(acked.status, 200);
  assert.deepEqual(acked.body.acked, [seq]);
  assert.equal(acked.body.envelopes.length, 0);

  const receipt = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(out)}/poll`,
    { inbox: toHex(inn), read_token: toHex(inRead), puts: [], after: 0, acks: [], forget: [] },
    outWrite,
  );
  assert.equal(receipt.status, 200);
  assert.equal(receipt.body.receipts.length, 1);
  assert.equal(receipt.body.receipts[0], toHex(tokenHash(raw)));

  const forgotten = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(out)}/poll`,
    { inbox: toHex(inn), read_token: toHex(inRead), puts: [], forget: receipt.body.receipts },
    outWrite,
  );
  assert.equal(forgotten.status, 200);
  assert.equal(forgotten.body.receipts.length, 0);

  const denied = await call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(out)}/poll`,
    { inbox: toHex(inn), read_token: toHex(outRead), puts: [] },
    outWrite,
  );
  assert.equal(denied.status, 401);
});

test("a waiting poll returns when the other phone marks the chat seen", async () => {
  const store = new MemoryStore();
  const out = new Uint8Array(16);
  out[0] = 7;
  const inn = new Uint8Array(16);
  inn[0] = 8;
  const outRead = new Uint8Array(32).fill(7);
  const outWrite = new Uint8Array(32).fill(8);
  const inRead = new Uint8Array(32).fill(9);
  const inWrite = new Uint8Array(32).fill(10);
  for (const [id, read, write] of [
    [out, outRead, outWrite],
    [inn, inRead, inWrite],
  ] as const) {
    const created = await call(store, "POST", "/v1/mailboxes", {
      mailbox_id: toHex(id),
      read_hash: toHex(blake3(read)),
      write_hash: toHex(blake3(write)),
      nonce: solve(id, 8).toString(),
    });
    assert.equal(created.status, 201);
  }
  const started = Date.now();
  const pending = call(
    store,
    "POST",
    `/v1/mailboxes/${toHex(out)}/poll`,
    { inbox: toHex(inn), read_token: toHex(inRead), puts: [], after: 0, acks: [], wait_ms: 2000 },
    outWrite,
  );
  await new Promise((resolve) => setTimeout(resolve, 80));
  await store.raiseSaw(toHex(out), 90);
  const seen = await pending;
  assert.equal(seen.status, 200);
  assert.equal(seen.body.saw, 90);
  assert.equal(Date.now() - started < 1500, true);
});

test("a nonce that is not a number is a bad request, not a dead mailbox", async () => {
  const id = new Uint8Array(16);
  const response = await call(new MemoryStore(), "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(new Uint8Array(32)),
    write_hash: toHex(new Uint8Array(32)),
    nonce: "nope",
  });
  assert.equal(response.status, 400);
  assert.equal(response.body.error, "pow");
});

test("a bad proof is refused", async () => {
  const id = new Uint8Array(16);
  const response = await call(new MemoryStore(), "POST", "/v1/mailboxes", {
    mailbox_id: toHex(id),
    read_hash: toHex(new Uint8Array(32)),
    write_hash: toHex(new Uint8Array(32)),
    nonce: "0",
  });
  assert.equal(response.status, 400);
  assert.equal(response.body.error, "pow");
});

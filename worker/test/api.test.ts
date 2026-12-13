import assert from "node:assert/strict";
import test from "node:test";
import { blake3 } from "@noble/hashes/blake3";
import { handle } from "../src/http.ts";
import { leadingZeroBits, powHash, toHex } from "../src/pow.ts";
import { MemoryStore } from "../src/store.ts";

function solve(id: Uint8Array, bits: number): bigint {
  let nonce = 0n;
  while (nonce < 2_000_000n) {
    if (leadingZeroBits(powHash(id, nonce)) >= bits) return nonce;
    nonce += 1n;
  }
  throw new Error("pow");
}

async function call(store: MemoryStore, method: string, path: string, body?: unknown, token?: Uint8Array) {
  const headers = new Headers();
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

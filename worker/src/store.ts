import { Binary, MongoClient, type MongoClientOptions } from "mongodb";
import { hashesEqual, ipKey, tokenHash } from "./pow.ts";

export const QUOTA = 50 * 1024 * 1024;
export const MAX_WIRE = 4 * 1024 * 1024;
export const CHUNK = 400_000;
export const RELAY_TTL_MS = 7 * 24 * 60 * 60 * 1000;
export const LEGACY_TTL_MS = 30 * 24 * 60 * 60 * 1000;

export interface EnvelopeRow {
  seq: number;
  wire: Uint8Array;
  sizeClass: number;
}

export interface BoxSnap {
  id: string;
  readHash: Uint8Array;
  writeHash: Uint8Array;
  seenAt: number;
  saw: number;
  gone: boolean;
}

export interface MailboxInput {
  id: string;
  readHash: Uint8Array;
  writeHash: Uint8Array;
}

export interface Store {
  createMailbox(input: MailboxInput): Promise<"created" | "same" | "conflict">;
  put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "auth" | "quota" | "size">;
  list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth">;
  ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing">;
  stamp(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth">;
  presence(mailbox: string, readToken: Uint8Array): Promise<{ fresh: boolean; seen_at: number } | "auth">;
  receipts(mailbox: string, writeToken: Uint8Array): Promise<string[] | "auth">;
  forgetReceipts(mailbox: string, writeToken: Uint8Array, digests: string[]): Promise<"ok" | "auth">;
  setSaw(mailbox: string, readToken: Uint8Array, cursor: number): Promise<"ok" | "auth">;
  getSaw(mailbox: string, writeToken: Uint8Array): Promise<number | "auth">;
  setGone(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth">;
  getGone(mailbox: string, readToken: Uint8Array): Promise<boolean | "auth">;
  withdraw(mailbox: string, writeToken: Uint8Array, digest: string): Promise<"ok" | "auth" | "kept">;
  allow(key: string, limit: number, windowMs: number): Promise<boolean>;
  loadBoxes(ids: string[]): Promise<BoxSnap[]>;
  markSeen(mailbox: string): Promise<void>;
  raiseSaw(mailbox: string, cursor: number): Promise<void>;
  putFresh(mailbox: string, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "quota" | "size">;
  listFresh(mailbox: string, after: number): Promise<EnvelopeRow[]>;
  receiptsFresh(mailbox: string): Promise<string[]>;
  ackMany(mailbox: string, readToken: Uint8Array, seqs: number[]): Promise<number[] | "auth">;
  close(): Promise<void>;
}

interface MemRow {
  digest: string;
  sizeClass: number;
  wire: Uint8Array;
  expiresAt: number;
}

interface MemBox {
  readHash: Uint8Array;
  writeHash: Uint8Array;
  used: number;
  seq: number;
  seenAt: number;
  rows: Map<number, MemRow>;
  byDigest: Map<string, number>;
  receipts: Map<string, number>;
  saw: number;
  gone: boolean;
}

export class MemoryStore implements Store {
  private boxes = new Map<string, MemBox>();
  private limits = new Map<string, { count: number; reset: number }>();
  now: () => number = () => Date.now();

  async createMailbox(input: MailboxInput): Promise<"created" | "same" | "conflict"> {
    const existing = this.boxes.get(input.id);
    if (existing) {
      return hashesEqual(existing.readHash, input.readHash) && hashesEqual(existing.writeHash, input.writeHash) ? "same" : "conflict";
    }
    this.boxes.set(input.id, {
      readHash: input.readHash,
      writeHash: input.writeHash,
      used: 0,
      seq: 0,
      seenAt: 0,
      rows: new Map(),
      byDigest: new Map(),
      receipts: new Map(),
      saw: 0,
      gone: false,
    });
    return "created";
  }

  private reap(box: MemBox): void {
    const now = this.now();
    for (const [seq, row] of box.rows) {
      if (row.expiresAt > now) continue;
      box.rows.delete(seq);
      box.byDigest.delete(row.digest);
      box.used = Math.max(0, box.used - row.sizeClass);
    }
    for (const [digest, expiresAt] of box.receipts) {
      if (expiresAt <= now) box.receipts.delete(digest);
    }
  }

  async loadBoxes(ids: string[]): Promise<BoxSnap[]> {
    const out: BoxSnap[] = [];
    for (const id of ids) {
      const box = this.boxes.get(id);
      if (!box) continue;
      out.push({ id, readHash: box.readHash, writeHash: box.writeHash, seenAt: box.seenAt, saw: box.saw, gone: box.gone });
    }
    return out;
  }

  async markSeen(mailbox: string): Promise<void> {
    const box = this.boxes.get(mailbox);
    if (box) box.seenAt = this.now();
  }

  async raiseSaw(mailbox: string, cursor: number): Promise<void> {
    const box = this.boxes.get(mailbox);
    if (box && Number.isFinite(cursor) && cursor > box.saw) box.saw = Math.floor(cursor);
  }

  async putFresh(mailbox: string, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "quota" | "size"> {
    const box = this.boxes.get(mailbox);
    if (!box) return "quota";
    if (!validClass(sizeClass, wire.length)) return "size";
    this.reap(box);
    return this.insert(box, wire, sizeClass, ttlMs);
  }

  async listFresh(mailbox: string, after: number): Promise<EnvelopeRow[]> {
    const box = this.boxes.get(mailbox);
    if (!box) return [];
    this.reap(box);
    void after;
    // Live rows stay listed until ack. A cursor that already passed a seq
    // still sees that envelope, so a skipped note can be accepted.
    return [...box.rows.entries()]
      .sort((a, b) => a[0] - b[0])
      .slice(0, 20)
      .map(([seq, row]) => ({ seq, wire: row.wire, sizeClass: row.sizeClass }));
  }

  async receiptsFresh(mailbox: string): Promise<string[]> {
    const box = this.boxes.get(mailbox);
    if (!box) return [];
    this.reap(box);
    return [...box.receipts.entries()].sort((a, b) => a[1] - b[1]).slice(0, 20).map(([digest]) => digest);
  }

  async ackMany(mailbox: string, readToken: Uint8Array, seqs: number[]): Promise<number[] | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    const unique = [...new Set(seqs.filter((seq) => Number.isInteger(seq) && seq >= 0))].slice(0, 40);
    for (const seq of unique) await this.ack(mailbox, readToken, seq);
    return unique;
  }

  async put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "auth" | "quota" | "size"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    if (!validClass(sizeClass, wire.length)) return "size";
    this.reap(box);
    return this.insert(box, wire, sizeClass, ttlMs);
  }

  private insert(box: MemBox, wire: Uint8Array, sizeClass: number, ttlMs: number): number | "quota" | "size" {
    const digest = digestOf(wire);
    const prior = box.byDigest.get(digest);
    if (prior !== undefined) return prior;
    if (box.used + sizeClass > QUOTA) return "quota";
    box.seq += 1;
    const ttl = ttlMs === RELAY_TTL_MS ? RELAY_TTL_MS : LEGACY_TTL_MS;
    box.rows.set(box.seq, { digest, sizeClass, wire, expiresAt: this.now() + ttl });
    box.byDigest.set(digest, box.seq);
    box.used += sizeClass;
    return box.seq;
  }

  async list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    this.reap(box);
    return [...box.rows.entries()]
      .filter(([seq]) => seq > after)
      .sort((a, b) => a[0] - b[0])
      .slice(0, 20)
      .map(([seq, row]) => ({ seq, wire: row.wire, sizeClass: row.sizeClass }));
  }

  async ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    this.reap(box);
    const row = box.rows.get(seq);
    if (!row) return "missing";
    box.receipts.set(row.digest, this.now() + RELAY_TTL_MS);
    box.rows.delete(seq);
    box.byDigest.delete(row.digest);
    box.used = Math.max(0, box.used - row.sizeClass);
    return "ok";
  }

  async stamp(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    box.seenAt = this.now();
    return "ok";
  }

  async presence(mailbox: string, readToken: Uint8Array): Promise<{ fresh: boolean; seen_at: number } | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    const age = this.now() - box.seenAt;
    return { fresh: box.seenAt > 0 && age >= 0 && age <= RELAY_TTL_MS, seen_at: box.seenAt };
  }

  async receipts(mailbox: string, writeToken: Uint8Array): Promise<string[] | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    this.reap(box);
    return [...box.receipts.entries()].sort((a, b) => a[1] - b[1]).slice(0, 20).map(([digest]) => digest);
  }

  async forgetReceipts(mailbox: string, writeToken: Uint8Array, digests: string[]): Promise<"ok" | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    for (const digest of digests.slice(0, 20)) box.receipts.delete(digest);
    return "ok";
  }

  async setSaw(mailbox: string, readToken: Uint8Array, cursor: number): Promise<"ok" | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    if (Number.isFinite(cursor) && cursor > box.saw) box.saw = Math.floor(cursor);
    return "ok";
  }

  async getSaw(mailbox: string, writeToken: Uint8Array): Promise<number | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    return box.saw;
  }

  async setGone(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    box.gone = true;
    return "ok";
  }

  async getGone(mailbox: string, readToken: Uint8Array): Promise<boolean | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    return box.gone;
  }

  async withdraw(mailbox: string, writeToken: Uint8Array, digest: string): Promise<"ok" | "auth" | "kept"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    this.reap(box);
    if (box.receipts.has(digest)) return "kept";
    const seq = box.byDigest.get(digest);
    if (seq === undefined) return "ok";
    const row = box.rows.get(seq);
    box.rows.delete(seq);
    box.byDigest.delete(digest);
    if (row) box.used = Math.max(0, box.used - row.sizeClass);
    return "ok";
  }

  async allow(key: string, limit: number, windowMs: number): Promise<boolean> {
    const now = Date.now();
    const row = this.limits.get(key);
    if (!row || row.reset <= now) {
      this.limits.set(key, { count: 1, reset: now + windowMs });
      return true;
    }
    if (row.count >= limit) return false;
    row.count += 1;
    return true;
  }

  async close(): Promise<void> {}
}

export function validClass(sizeClass: number, wireLen: number): boolean {
  if (!Number.isInteger(sizeClass) || sizeClass < wireLen || sizeClass > MAX_WIRE) return false;
  return sizeClass > 0 && (sizeClass & (sizeClass - 1)) === 0;
}

function digestOf(wire: Uint8Array): string {
  return Buffer.from(tokenHash(wire)).toString("hex");
}

export interface Env {
  MONGO_USER?: string;
  MONGO_PASS?: string;
  MONGO_HOST?: string;
  POW_BITS?: string;
}

const HOST = /^[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?)+$/i;

export function mongoHost(raw: string): string {
  const trimmed = raw.trim();
  const at = trimmed.lastIndexOf("@");
  const tail = at >= 0 ? trimmed.slice(at + 1) : trimmed.replace(/^mongodb(?:\+srv)?:\/\//i, "");
  const host = (tail.split("/")[0] ?? "").split("?")[0]?.trim() ?? "";
  if (!HOST.test(host)) throw new Error("MONGO_HOST is not a cluster host");
  return host;
}

export function mongoUri(user: string, pass: string, hostRaw: string): string {
  const host = mongoHost(hostRaw);
  const username = user.trim();
  if (!username) throw new Error("MONGO_USER is empty");
  return `mongodb+srv://${encodeURIComponent(username)}:${encodeURIComponent(pass)}@${host}/luar?retryWrites=true&w=majority&appName=luar`;
}

export function safeError(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error);
  return message.replace(/mongodb(?:\+srv)?:\/\/\S+/gi, "mongodb://***").slice(0, 300);
}

interface MailboxDoc {
  _id: string;
  readHash: Binary;
  writeHash: Binary;
  used: number;
  createdAt?: Date;
  seenAt?: Date;
  saw?: number;
  gone?: boolean;
}

interface ReceiptDoc {
  mailboxId: string;
  digest: string;
  at: Date;
  expiresAt: Date;
}

interface EnvelopeDoc {
  mailboxId: string;
  seq: number;
  digest: string;
  sizeClass: number;
  chunkCount: number;
  wire: Binary | null;
  createdAt?: Date;
  expiresAt?: Date;
}

interface CounterDoc {
  _id: string;
  seq: number;
}

interface ChunkDoc {
  mailboxId: string;
  seq: number;
  i: number;
  data: Binary;
  expiresAt?: Date;
}

interface LimitDoc {
  _id: string;
  count: number;
  reset: number;
}

// Survives a reconnect inside one isolate. The indexes are already in place.
let indexesKnown = false;

export class MongoStore implements Store {
  private client: MongoClient | null = null;
  private ready: Promise<void> | null = null;
  private touched = 0;
  private env: Env;

  constructor(env: Env) {
    this.env = env;
  }

  private async db() {
    // Keep the socket while the isolate is warm. Closing it after one idle
    // second made every poll open Mongo again, and that wait sat on the phone.
    // A frozen isolate leaves a dead socket; the next command fails and the
    // caller drops this store so the following poll opens a live connection.
    if (!this.client) {
      const user = this.env.MONGO_USER ?? "";
      const pass = this.env.MONGO_PASS ?? "";
      const host = this.env.MONGO_HOST ?? "";
      this.client = new MongoClient(mongoUri(user, pass, host), {
        maxPoolSize: 1,
        minPoolSize: 1,
        serverSelectionTimeoutMS: 8_000,
        connectTimeoutMS: 8_000,
        socketTimeoutMS: 20_000,
        appName: "luar",
        tls: true,
      } as unknown as MongoClientOptions);
      await this.client.connect();
    }
    this.touched = Date.now();
    const database = this.client.db("luar");
    if (!this.ready) {
      this.ready = this.ensureIndexes(database).catch((error) => {
        this.ready = null;
        throw error;
      });
    }
    await this.ready;
    return database;
  }

  // The indexes already exist after the first deploy. Checking that is one
  // round trip; creating all seven of them again made every poll miss the
  // phone's wait.
  private async ensureIndexes(database: ReturnType<MongoClient["db"]>): Promise<void> {
    if (indexesKnown) return;
    const existing = await database.collection("envelopes").indexes();
    if (existing.some((index) => index.name === "mailboxId_1_seq_1")) {
      indexesKnown = true;
      return;
    }
    await database.collection("envelopes").createIndex({ mailboxId: 1, seq: 1 }, { unique: true });
    await database.collection("envelopes").createIndex({ mailboxId: 1, digest: 1 }, { unique: true });
    await database.collection("envelopes").createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0 });
    await database.collection("chunks").createIndex({ mailboxId: 1, seq: 1, i: 1 }, { unique: true });
    await database.collection("chunks").createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0 });
    await database.collection("receipts").createIndex({ mailboxId: 1, digest: 1 }, { unique: true });
    await database.collection("receipts").createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0 });
    indexesKnown = true;
  }

  async createMailbox(input: MailboxInput): Promise<"created" | "same" | "conflict"> {
    const db = await this.db();
    const boxes = db.collection<MailboxDoc>("mailboxes");
    const existing = await boxes.findOne({ _id: input.id });
    if (existing) {
      const same = hashesEqual(bytesOf(existing.readHash), input.readHash) && hashesEqual(bytesOf(existing.writeHash), input.writeHash);
      return same ? "same" : "conflict";
    }
    try {
      await boxes.insertOne({
        _id: input.id,
        readHash: new Binary(input.readHash),
        writeHash: new Binary(input.writeHash),
        used: 0,
        createdAt: new Date(),
      });
      return "created";
    } catch (error) {
      const again = await boxes.findOne({ _id: input.id });
      if (!again) throw error;
      const same = hashesEqual(bytesOf(again.readHash), input.readHash) && hashesEqual(bytesOf(again.writeHash), input.writeHash);
      return same ? "same" : "conflict";
    }
  }

  async loadBoxes(ids: string[]): Promise<BoxSnap[]> {
    const db = await this.db();
    const rows = await db.collection<MailboxDoc>("mailboxes").find({ _id: { $in: ids } }).toArray();
    return rows.map((box) => ({
      id: box._id,
      readHash: bytesOf(box.readHash),
      writeHash: bytesOf(box.writeHash),
      seenAt: box.seenAt?.getTime() ?? 0,
      saw: box.saw ?? 0,
      gone: box.gone === true,
    }));
  }

  async markSeen(mailbox: string): Promise<void> {
    const db = await this.db();
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $set: { seenAt: new Date() } });
  }

  async raiseSaw(mailbox: string, cursor: number): Promise<void> {
    const db = await this.db();
    const next = Number.isFinite(cursor) && cursor > 0 ? Math.floor(cursor) : 0;
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $max: { saw: next } });
  }

  async putFresh(mailbox: string, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "quota" | "size"> {
    if (!validClass(sizeClass, wire.length)) return "size";
    const db = await this.db();
    return this.insert(db, mailbox, wire, sizeClass, ttlMs);
  }

  async put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "auth" | "quota" | "size"> {
    if (!validClass(sizeClass, wire.length)) return "size";
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    return this.insert(db, mailbox, wire, sizeClass, ttlMs);
  }

  private async insert(db: ReturnType<MongoClient["db"]>, mailbox: string, wire: Uint8Array, sizeClass: number, ttlMs: number): Promise<number | "quota" | "size"> {
    const digest = digestOf(wire);
    const envelopes = db.collection<EnvelopeDoc>("envelopes");
    const prior = await envelopes.findOne({ mailboxId: mailbox, digest });
    if (prior && (prior.expiresAt?.getTime() ?? 0) > Date.now()) {
      await this.finishChunks(db, mailbox, prior.seq as number, wire, (prior.chunkCount as number) ?? 0, prior.expiresAt ?? new Date(Date.now() + RELAY_TTL_MS));
      return prior.seq as number;
    }
    if (prior) {
      await envelopes.deleteOne({ mailboxId: mailbox, seq: prior.seq });
      await db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq: prior.seq });
    }
    if (!(await this.reserve(db, mailbox, sizeClass))) return "quota";
    const counter = await db.collection<CounterDoc>("counters").findOneAndUpdate(
      { _id: mailbox },
      { $inc: { seq: 1 } },
      { upsert: true, returnDocument: "after" },
    );
    const seq = (counter?.seq as number) ?? 1;
    const ttl = ttlMs === RELAY_TTL_MS ? RELAY_TTL_MS : LEGACY_TTL_MS;
    const expiresAt = new Date(Date.now() + ttl);
    const chunkCount = chunkCountOf(wire.length);
    try {
      // Chunks land first. A list that sees the envelope can then read a full wire.
      if (chunkCount > 0) await this.finishChunks(db, mailbox, seq, wire, chunkCount, expiresAt);
      await envelopes.insertOne({
        mailboxId: mailbox,
        seq,
        digest,
        sizeClass,
        chunkCount,
        wire: chunkCount === 0 ? new Binary(wire) : null,
        createdAt: new Date(),
        expiresAt,
      });
    } catch {
      await db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq });
      await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $inc: { used: -sizeClass } });
      const winner = await envelopes.findOne({ mailboxId: mailbox, digest });
      if (winner) return winner.seq as number;
      throw new Error("envelope insert failed");
    }
    return seq;
  }

  private async finishChunks(
    db: ReturnType<MongoClient["db"]>,
    mailbox: string,
    seq: number,
    wire: Uint8Array,
    chunkCount: number,
    expiresAt: Date,
  ): Promise<void> {
    if (chunkCount <= 0) return;
    const chunks = db.collection<ChunkDoc>("chunks");
    const have = await chunks.find({ mailboxId: mailbox, seq }).project({ i: 1 }).toArray();
    const seen = new Set(have.map((row) => row.i as number));
    const missing = [];
    for (let i = 0; i < chunkCount; i += 1) {
      if (seen.has(i)) continue;
      missing.push({
        mailboxId: mailbox,
        seq,
        i,
        data: new Binary(wire.subarray(i * CHUNK, Math.min(wire.length, (i + 1) * CHUNK))),
        expiresAt,
      });
    }
    if (missing.length > 0) await chunks.insertMany(missing);
  }

  private async reserve(db: ReturnType<MongoClient["db"]>, mailbox: string, sizeClass: number): Promise<boolean> {
    const boxes = db.collection<MailboxDoc>("mailboxes");
    const taken = await boxes.findOneAndUpdate(
      { _id: mailbox, used: { $lte: QUOTA - sizeClass } },
      { $inc: { used: sizeClass } },
    );
    if (taken) return true;
    const rows = await db.collection<EnvelopeDoc>("envelopes").find({ mailboxId: mailbox, expiresAt: { $gt: new Date() } }).project({ sizeClass: 1 }).toArray();
    const used = rows.reduce((sum, row) => sum + ((row.sizeClass as number) ?? 0), 0);
    await boxes.updateOne({ _id: mailbox }, { $set: { used } });
    const again = await boxes.findOneAndUpdate(
      { _id: mailbox, used: { $lte: QUOTA - sizeClass } },
      { $inc: { used: sizeClass } },
    );
    return again != null;
  }

  async listFresh(mailbox: string, after: number): Promise<EnvelopeRow[]> {
    const db = await this.db();
    void after;
    // Live rows stay listed until ack. A cursor that already passed a seq
    // still sees that envelope, so a skipped note can be accepted.
    const rows = await db.collection<EnvelopeDoc>("envelopes").find({ mailboxId: mailbox, expiresAt: { $gt: new Date() } }).sort({ seq: 1 }).limit(20).toArray();
    return this.wires(db, mailbox, rows);
  }

  async list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    return this.listFresh(mailbox, after);
  }

  private async wires(db: ReturnType<MongoClient["db"]>, mailbox: string, rows: EnvelopeDoc[]): Promise<EnvelopeRow[]> {
    const out: EnvelopeRow[] = [];
    for (const row of rows) {
      let wire: Uint8Array | null;
      if ((row.chunkCount as number) > 0) {
        const chunks = await db.collection<ChunkDoc>("chunks").find({ mailboxId: mailbox, seq: row.seq }).sort({ i: 1 }).toArray();
        wire = assembleChunks(
          row.chunkCount as number,
          chunks.map((chunk) => ({ i: chunk.i as number, data: bytesOf(chunk.data) })),
        );
      } else {
        const bytes = bytesOf(row.wire);
        wire = bytes.length > 0 ? bytes : null;
      }
      // Stop at the first unfinished envelope. Later seqs stay behind it, and
      // the phone keeps its cursor, so the live note is listed again.
      if (!wire) break;
      out.push({ seq: row.seq as number, wire, sizeClass: row.sizeClass as number });
    }
    return out;
  }

  async ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    // One delete wins. The loser sees no document and must not touch the quota.
    const row = await db.collection<EnvelopeDoc>("envelopes").findOneAndDelete({ mailboxId: mailbox, seq });
    if (!row) return "missing";
    const expiresAt = new Date(Date.now() + RELAY_TTL_MS);
    await db.collection<ReceiptDoc>("receipts").updateOne(
      { mailboxId: mailbox, digest: row.digest },
      { $set: { at: new Date(), expiresAt } },
      { upsert: true },
    );
    await db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq });
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $inc: { used: -row.sizeClass } });
    return "ok";
  }

  async stamp(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $set: { seenAt: new Date() } });
    return "ok";
  }

  async presence(mailbox: string, readToken: Uint8Array): Promise<{ fresh: boolean; seen_at: number } | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    const seenAt = box.seenAt?.getTime() ?? 0;
    const age = Date.now() - seenAt;
    return { fresh: seenAt > 0 && age >= 0 && age <= RELAY_TTL_MS, seen_at: seenAt };
  }

  async receiptsFresh(mailbox: string): Promise<string[]> {
    const db = await this.db();
    const rows = await db.collection<ReceiptDoc>("receipts").find({ mailboxId: mailbox, expiresAt: { $gt: new Date() } }).sort({ at: 1 }).limit(20).toArray();
    return rows.map((row) => row.digest);
  }

  async receipts(mailbox: string, writeToken: Uint8Array): Promise<string[] | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    return this.receiptsFresh(mailbox);
  }

  async ackMany(mailbox: string, readToken: Uint8Array, seqs: number[]): Promise<number[] | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    const unique = [...new Set(seqs.filter((seq) => Number.isInteger(seq) && seq >= 0))].slice(0, 40);
    const removed = await Promise.all(unique.map((seq) => db.collection<EnvelopeDoc>("envelopes").findOneAndDelete({ mailboxId: mailbox, seq })));
    const rows = removed.filter((row): row is NonNullable<typeof row> => row != null);
    if (rows.length > 0) {
      const expiresAt = new Date(Date.now() + RELAY_TTL_MS);
      const spent = rows.reduce((sum, row) => sum + ((row.sizeClass as number) ?? 0), 0);
      await Promise.all([
        db.collection<ReceiptDoc>("receipts").bulkWrite(
          rows.map((row) => ({
            updateOne: {
              filter: { mailboxId: mailbox, digest: row.digest },
              update: { $set: { at: new Date(), expiresAt } },
              upsert: true,
            },
          })),
        ),
        db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq: { $in: rows.map((row) => row.seq) } }),
        db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $inc: { used: -spent } }),
      ]);
    }
    return unique;
  }

  async forgetReceipts(mailbox: string, writeToken: Uint8Array, digests: string[]): Promise<"ok" | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    const ids = digests.filter((digest) => /^[0-9a-f]{64}$/.test(digest)).slice(0, 20);
    if (ids.length > 0) {
      await db.collection<ReceiptDoc>("receipts").deleteMany({ mailboxId: mailbox, digest: { $in: ids } });
    }
    return "ok";
  }

  async setSaw(mailbox: string, readToken: Uint8Array, cursor: number): Promise<"ok" | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    const next = Number.isFinite(cursor) && cursor > 0 ? Math.floor(cursor) : 0;
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $max: { saw: next } });
    return "ok";
  }

  async getSaw(mailbox: string, writeToken: Uint8Array): Promise<number | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    return box.saw ?? 0;
  }

  async setGone(mailbox: string, writeToken: Uint8Array): Promise<"ok" | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $set: { gone: true } });
    return "ok";
  }

  async getGone(mailbox: string, readToken: Uint8Array): Promise<boolean | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    return box.gone === true;
  }

  async withdraw(mailbox: string, writeToken: Uint8Array, digest: string): Promise<"ok" | "auth" | "kept"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    if (!/^[0-9a-f]{64}$/.test(digest)) return "ok";
    const receipt = await db.collection<ReceiptDoc>("receipts").findOne({ mailboxId: mailbox, digest, expiresAt: { $gt: new Date() } });
    if (receipt) return "kept";
    const row = await db.collection<EnvelopeDoc>("envelopes").findOneAndDelete({ mailboxId: mailbox, digest });
    if (!row) return "ok";
    await db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq: row.seq });
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $inc: { used: -row.sizeClass } });
    return "ok";
  }

  async allow(key: string, limit: number, windowMs: number): Promise<boolean> {
    const db = await this.db();
    const now = Date.now();
    const row = await db.collection<LimitDoc>("limits").findOne({ _id: key });
    if (!row || row.reset <= now) {
      await db.collection<LimitDoc>("limits").updateOne({ _id: key }, { $set: { count: 1, reset: now + windowMs } }, { upsert: true });
      return true;
    }
    if (row.count >= limit) return false;
    await db.collection<LimitDoc>("limits").updateOne({ _id: key }, { $inc: { count: 1 } });
    return true;
  }

  async close(): Promise<void> {
    await this.client?.close().catch(() => undefined);
    this.client = null;
  }
}

export function chunkCountOf(len: number): number {
  return len > CHUNK ? Math.ceil(len / CHUNK) : 0;
}

/// Full wire, or null while any chunk is missing. A short or empty answer
/// must not look like a delivered envelope.
export function assembleChunks(chunkCount: number, chunks: { i: number; data: Uint8Array }[]): Uint8Array | null {
  if (!Number.isInteger(chunkCount) || chunkCount <= 0) return null;
  if (chunks.length !== chunkCount) return null;
  const parts: Uint8Array[] = [];
  for (let i = 0; i < chunkCount; i += 1) {
    const chunk = chunks.find((row) => row.i === i);
    if (!chunk || chunk.data.length === 0) return null;
    parts.push(chunk.data);
  }
  const total = parts.reduce((sum, part) => sum + part.length, 0);
  const wire = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    wire.set(part, offset);
    offset += part.length;
  }
  return wire;
}

function bytesOf(value: unknown): Uint8Array {
  if (value instanceof Binary) {
    const view = value.buffer;
    return new Uint8Array(view.buffer, view.byteOffset, value.length());
  }
  if (value instanceof Uint8Array) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  if (Buffer.isBuffer(value)) return new Uint8Array(value.buffer, value.byteOffset, value.length);
  return new Uint8Array();
}

export function clientIp(request: Request): string {
  return ipKey(request.headers.get("CF-Connecting-IP") ?? "local");
}

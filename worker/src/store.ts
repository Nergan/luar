import { Binary, MongoClient, type MongoClientOptions } from "mongodb";
import { hashesEqual, ipKey, tokenHash } from "./pow.ts";

export const QUOTA = 50 * 1024 * 1024;
export const MAX_WIRE = 4 * 1024 * 1024;
const CHUNK = 400_000;
const TTL_MS = 30 * 24 * 60 * 60 * 1000;

export interface EnvelopeRow {
  seq: number;
  wire: Uint8Array;
  sizeClass: number;
}

export interface MailboxInput {
  id: string;
  readHash: Uint8Array;
  writeHash: Uint8Array;
}

export interface Store {
  createMailbox(input: MailboxInput): Promise<"created" | "same" | "conflict">;
  put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number): Promise<number | "auth" | "quota" | "size">;
  list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth">;
  ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing">;
  allow(key: string, limit: number, windowMs: number): Promise<boolean>;
  close(): Promise<void>;
}

interface MemBox {
  readHash: Uint8Array;
  writeHash: Uint8Array;
  used: number;
  seq: number;
  rows: Map<number, { digest: string; sizeClass: number; wire: Uint8Array }>;
  byDigest: Map<string, number>;
}

export class MemoryStore implements Store {
  private boxes = new Map<string, MemBox>();
  private limits = new Map<string, { count: number; reset: number }>();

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
      rows: new Map(),
      byDigest: new Map(),
    });
    return "created";
  }

  async put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number): Promise<number | "auth" | "quota" | "size"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.writeHash, tokenHash(writeToken))) return "auth";
    if (!validClass(sizeClass, wire.length)) return "size";
    const digest = digestOf(wire);
    const prior = box.byDigest.get(digest);
    if (prior !== undefined) return prior;
    if (box.used + sizeClass > QUOTA) return "quota";
    box.seq += 1;
    box.rows.set(box.seq, { digest, sizeClass, wire });
    box.byDigest.set(digest, box.seq);
    box.used += sizeClass;
    return box.seq;
  }

  async list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    return [...box.rows.entries()]
      .filter(([seq]) => seq > after)
      .sort((a, b) => a[0] - b[0])
      .slice(0, 20)
      .map(([seq, row]) => ({ seq, wire: row.wire, sizeClass: row.sizeClass }));
  }

  async ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing"> {
    const box = this.boxes.get(mailbox);
    if (!box || !hashesEqual(box.readHash, tokenHash(readToken))) return "auth";
    const row = box.rows.get(seq);
    if (!row) return "missing";
    box.rows.delete(seq);
    box.byDigest.delete(row.digest);
    box.used = Math.max(0, box.used - row.sizeClass);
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
}

interface LimitDoc {
  _id: string;
  count: number;
  reset: number;
}

export class MongoStore implements Store {
  private client: MongoClient | null = null;
  private ready: Promise<void> | null = null;
  private env: Env;

  constructor(env: Env) {
    this.env = env;
  }

  private async db() {
    if (!this.client) {
      const user = this.env.MONGO_USER ?? "";
      const pass = this.env.MONGO_PASS ?? "";
      const host = this.env.MONGO_HOST ?? "";
      this.client = new MongoClient(mongoUri(user, pass, host), {
        maxPoolSize: 1,
        minPoolSize: 0,
        serverSelectionTimeoutMS: 8_000,
        connectTimeoutMS: 8_000,
        socketTimeoutMS: 20_000,
        appName: "luar",
        tls: true,
      } as unknown as MongoClientOptions);
      await this.client.connect();
    }
    const database = this.client.db("luar");
    if (!this.ready) {
      this.ready = (async () => {
        await database.collection("envelopes").createIndex({ mailboxId: 1, seq: 1 }, { unique: true });
        await database.collection("envelopes").createIndex({ mailboxId: 1, digest: 1 }, { unique: true });
        await database.collection("envelopes").createIndex({ expiresAt: 1 }, { expireAfterSeconds: 0 });
        await database.collection("chunks").createIndex({ mailboxId: 1, seq: 1, i: 1 }, { unique: true });
      })().catch((error) => {
        this.ready = null;
        throw error;
      });
    }
    await this.ready;
    return database;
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

  async put(mailbox: string, writeToken: Uint8Array, wire: Uint8Array, sizeClass: number): Promise<number | "auth" | "quota" | "size"> {
    if (!validClass(sizeClass, wire.length)) return "size";
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.writeHash), tokenHash(writeToken))) return "auth";
    const digest = digestOf(wire);
    const envelopes = db.collection<EnvelopeDoc>("envelopes");
    const prior = await envelopes.findOne({ mailboxId: mailbox, digest });
    if (prior) return prior.seq as number;
    if ((box.used as number) + sizeClass > QUOTA) return "quota";
    const counter = await db.collection<CounterDoc>("counters").findOneAndUpdate(
      { _id: mailbox },
      { $inc: { seq: 1 } },
      { upsert: true, returnDocument: "after" },
    );
    const seq = (counter?.seq as number) ?? 1;
    const expiresAt = new Date(Date.now() + TTL_MS);
    const chunkCount = wire.length > CHUNK ? Math.ceil(wire.length / CHUNK) : 0;
    try {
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
      const winner = await envelopes.findOne({ mailboxId: mailbox, digest });
      if (winner) return winner.seq as number;
      throw new Error("envelope insert failed");
    }
    if (chunkCount > 0) {
      const chunks = [];
      for (let i = 0; i < chunkCount; i += 1) {
        chunks.push({
          mailboxId: mailbox,
          seq,
          i,
          data: new Binary(wire.subarray(i * CHUNK, Math.min(wire.length, (i + 1) * CHUNK))),
        });
      }
      await db.collection<ChunkDoc>("chunks").insertMany(chunks);
    }
    await db.collection<MailboxDoc>("mailboxes").updateOne({ _id: mailbox }, { $inc: { used: sizeClass } });
    return seq;
  }

  async list(mailbox: string, readToken: Uint8Array, after: number): Promise<EnvelopeRow[] | "auth"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    const rows = await db.collection<EnvelopeDoc>("envelopes").find({ mailboxId: mailbox, seq: { $gt: after } }).sort({ seq: 1 }).limit(20).toArray();
    const out: EnvelopeRow[] = [];
    for (const row of rows) {
      let wire: Uint8Array;
      if ((row.chunkCount as number) > 0) {
        const chunks = await db.collection<ChunkDoc>("chunks").find({ mailboxId: mailbox, seq: row.seq }).sort({ i: 1 }).toArray();
        const parts = chunks.map((chunk) => bytesOf(chunk.data));
        const total = parts.reduce((sum, part) => sum + part.length, 0);
        wire = new Uint8Array(total);
        let offset = 0;
        for (const part of parts) {
          wire.set(part, offset);
          offset += part.length;
        }
      } else {
        wire = bytesOf(row.wire);
      }
      out.push({ seq: row.seq as number, wire, sizeClass: row.sizeClass as number });
    }
    return out;
  }

  async ack(mailbox: string, readToken: Uint8Array, seq: number): Promise<"ok" | "auth" | "missing"> {
    const db = await this.db();
    const box = await db.collection<MailboxDoc>("mailboxes").findOne({ _id: mailbox });
    if (!box || !hashesEqual(bytesOf(box.readHash), tokenHash(readToken))) return "auth";
    const row = await db.collection<EnvelopeDoc>("envelopes").findOne({ mailboxId: mailbox, seq });
    if (!row) return "missing";
    await db.collection<EnvelopeDoc>("envelopes").deleteOne({ mailboxId: mailbox, seq });
    await db.collection<ChunkDoc>("chunks").deleteMany({ mailboxId: mailbox, seq });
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

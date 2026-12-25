import { DurableObject, type DurableObjectState } from "cloudflare:workers";
import { handle } from "./http.ts";
import { MongoStore, safeError, type Env } from "./store.ts";

export interface MailboxEnv extends Env {
  MAILBOX: DurableObjectNamespace<MailboxRoom>;
}

// The Mongo socket lives on this object. A plain Worker cannot reuse it
// across requests, and opening a new one on every poll costs more than a second.
export class MailboxRoom extends DurableObject<MailboxEnv> {
  private store: MongoStore;

  constructor(ctx: DurableObjectState, env: MailboxEnv) {
    super(ctx, env);
    this.store = new MongoStore(env);
  }

  async fetch(request: Request): Promise<Response> {
    try {
      const bits = Number(this.env.POW_BITS ?? "16");
      return await handle(request, this.store, Number.isFinite(bits) ? bits : 16);
    } catch (error) {
      console.error(safeError(error));
      await this.store.close().catch(() => undefined);
      return Response.json({ error: "unavailable" }, { status: 503 });
    }
  }
}

function isHealth(request: Request): boolean {
  const url = new URL(request.url);
  const parts = url.pathname.split("/").filter(Boolean);
  return request.method === "GET" && (parts.length === 0 || (parts[0] === "v1" && parts[1] === "health"));
}

export default {
  async fetch(request: Request, env: MailboxEnv): Promise<Response> {
    if (isHealth(request)) return Response.json({ ok: true, service: "luar" });
    if (!env.MONGO_USER || !env.MONGO_PASS || !env.MONGO_HOST || !env.MAILBOX) {
      return Response.json({ error: "unavailable" }, { status: 503 });
    }
    const stub = env.MAILBOX.get(env.MAILBOX.idFromName("luar"));
    return stub.fetch(request);
  },
};

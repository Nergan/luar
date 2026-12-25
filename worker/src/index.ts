import { handle } from "./http.ts";
import { MongoStore, safeError, type Env } from "./store.ts";

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (!env.MONGO_USER || !env.MONGO_PASS || !env.MONGO_HOST) {
      return Response.json({ error: "unavailable" }, { status: 503 });
    }
    // A Mongo socket belongs to the request that opened it. A later poll that
    // reused the same client hung until Cloudflare canceled the request, and
    // the note stayed on the phone.
    const store = new MongoStore(env);
    try {
      const bits = Number(env.POW_BITS ?? "16");
      return await handle(request, store, Number.isFinite(bits) ? bits : 16);
    } catch (error) {
      console.error(safeError(error));
      return Response.json({ error: "unavailable" }, { status: 503 });
    } finally {
      await store.close().catch(() => undefined);
    }
  },
};

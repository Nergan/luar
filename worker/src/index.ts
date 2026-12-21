import { handle } from "./http.ts";
import { MongoStore, safeError, type Env } from "./store.ts";

// One isolate keeps the Mongo connection. Opening it on every poll took longer
// than the phone is willing to wait, so the note never left this phone.
let shared: MongoStore | null = null;

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (!env.MONGO_USER || !env.MONGO_PASS || !env.MONGO_HOST) {
      return Response.json({ error: "unavailable" }, { status: 503 });
    }
    if (!shared) shared = new MongoStore(env);
    const store = shared;
    try {
      const bits = Number(env.POW_BITS ?? "16");
      return await handle(request, store, Number.isFinite(bits) ? bits : 16);
    } catch (error) {
      console.error(safeError(error));
      shared = null;
      await store.close().catch(() => undefined);
      return Response.json({ error: "unavailable" }, { status: 503 });
    }
  },
};

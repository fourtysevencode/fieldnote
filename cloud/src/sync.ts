import { isID, isObject } from "./sync-model.ts";
import type { MutationResult } from "./sync-model.ts";
import { SyncHistoryExpired } from "./store.ts";
import type { NoteStore } from "./store.ts";

const maxBatch = 6;
const maxRequestBytes = 8 * 1024 * 1024;
const headers = { "Cache-Control": "no-store" };

function json(value: unknown, status = 200): Response {
  return Response.json(value, { status, headers });
}

function parseCursor(raw: string | null): number | null {
  if (raw === null || !/^\d+$/.test(raw)) return null;
  const value = Number(raw);
  return Number.isSafeInteger(value) ? value : null;
}

class PayloadTooLarge extends Error {}

async function readBody(request: Request): Promise<unknown> {
  if (Number(request.headers.get("Content-Length")) > maxRequestBytes) throw new PayloadTooLarge();
  const reader = request.body?.getReader();
  if (!reader) throw new SyntaxError("Missing request body.");
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let bytesRead = 0;
  let text = "";
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    bytesRead += value.length;
    if (bytesRead > maxRequestBytes) {
      await reader.cancel();
      throw new PayloadTooLarge();
    }
    text += decoder.decode(value, { stream: true });
  }
  return JSON.parse(text + decoder.decode());
}

export async function handleSync(request: Request, store: NoteStore): Promise<Response> {
  const url = new URL(request.url);
  if (url.pathname === "/api/v1/sync/snapshot") {
    if (request.method !== "GET") return methodNotAllowed("GET");
    const after = url.searchParams.get("after") ?? "";
    const [kind, id, extra] = after.split(":");
    const suppliedCursor = url.searchParams.get("cursor");
    const cursor = parseCursor(suppliedCursor);
    if ((suppliedCursor !== null && cursor === null) ||
        (after !== "" && ((kind !== "channel" && kind !== "server") || !isID(id) || extra !== undefined ||
          cursor === null))) {
      return json({ error: "Invalid snapshot cursor." }, 400);
    }
    return json(await store.snapshot(after.toLowerCase(), cursor ?? undefined));
  }

  if (url.pathname !== "/api/v1/sync") return json({ error: "Not found." }, 404);
  if (request.method === "GET") {
    const cursor = parseCursor(url.searchParams.get("cursor") ?? "0");
    if (cursor === null) return json({ error: "Invalid sync cursor." }, 400);
    try {
      return json(await store.changes(cursor));
    } catch (error) {
      if (error instanceof SyncHistoryExpired) {
        return json({ error: "Sync history expired.", code: "reset_required" }, 410);
      }
      throw error;
    }
  }
  if (request.method !== "POST") return methodNotAllowed("GET, POST");

  let body: unknown;
  try {
    body = await readBody(request);
  } catch (error) {
    if (error instanceof PayloadTooLarge) return json({ error: "Sync request is too large." }, 413);
    return json({ error: "Expected a UTF-8 JSON request." }, 400);
  }
  if (!isObject(body) || !Array.isArray(body.mutations) || body.mutations.length === 0 ||
      body.mutations.length > maxBatch ||
      body.mutations.some((mutation) => !isObject(mutation) || !isID(mutation.mutationId))) {
    return json({ error: `Send one to ${maxBatch} mutations with unique request IDs.` }, 400);
  }
  const results: MutationResult[] = [];
  for (const mutation of body.mutations) results.push(await store.apply(mutation));
  return json({ results });
}

function methodNotAllowed(allow: string): Response {
  return Response.json({ error: "Method not allowed." }, {
    status: 405,
    headers: { ...headers, Allow: allow },
  });
}

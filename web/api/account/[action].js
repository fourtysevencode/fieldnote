const methods = {
  login: "GET",
  callback: "GET",
  session: "GET",
  revoke: "POST",
  access: "POST",
  logout: "POST",
};

export function workerOrigin(value) {
  if (!value) return null;
  const url = new URL(value);
  const local = ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);
  if ((url.protocol !== "https:" && !(url.protocol === "http:" && local)) ||
      url.username || url.password || url.pathname !== "/" || url.search || url.hash) {
    throw new Error("Invalid Fieldnote Worker origin");
  }
  return url.origin;
}

function failure(response, status, message) {
  response.statusCode = status;
  response.setHeader("Content-Type", "application/json; charset=utf-8");
  response.end(JSON.stringify({ error: message }));
}

async function readBody(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    const bytes = Buffer.from(chunk);
    size += bytes.length;
    if (size > 8192) return null;
    chunks.push(bytes);
  }
  return Buffer.concat(chunks);
}

export default async function accountProxy(request, response) {
  response.setHeader("Cache-Control", "no-store");
  response.setHeader("Referrer-Policy", "no-referrer");
  const url = new URL(request.url, "https://fieldnote.invalid");
  const action = /^\/api\/account\/(login|callback|session|revoke|access|logout)$/.exec(url.pathname)?.[1];
  if (!action) return failure(response, 404, "Unknown account route");
  if (request.method !== methods[action]) {
    response.setHeader("Allow", methods[action]);
    return failure(response, 405, "Method not allowed");
  }

  try {
    const origin = workerOrigin(process.env.FIELDNOTE_WORKER_ORIGIN);
    if (!origin) return failure(response, 503, "Fieldnote accounts are unavailable");
    const target = new URL(`/account/${action}`, origin);
    if (action === "callback") {
      for (const key of ["code", "state", "error"]) {
        const value = url.searchParams.get(key);
        if (value !== null) target.searchParams.set(key, value);
      }
    }

    const headers = new Headers({ Accept: "application/json" });
    for (const key of ["cookie", "origin", "content-type"]) {
      if (typeof request.headers[key] === "string") headers.set(key, request.headers[key]);
    }
    let body;
    if (request.method === "POST") {
      if (request.body !== undefined) {
        // Vercel may pre-parse JSON bodies before dispatching a Node function.
        body = typeof request.body === "string" || Buffer.isBuffer(request.body)
          ? request.body : JSON.stringify(request.body);
      } else {
        body = await readBody(request);
      }
      if (body === null || (body !== undefined && Buffer.byteLength(body) > 8192)) {
        return failure(response, 413, "Account request is too large");
      }
    }

    const upstream = await fetch(target, {
      method: request.method,
      headers,
      body,
      redirect: "manual",
      signal: AbortSignal.timeout(10_000),
    });
    const location = upstream.headers.get("location");
    const cookies = upstream.headers.getSetCookie();
    const contentType = upstream.headers.get("content-type");
    if (location) response.setHeader("Location", location);
    if (cookies.length) response.setHeader("Set-Cookie", cookies);
    if (contentType?.startsWith("application/json")) {
      response.setHeader("Content-Type", "application/json; charset=utf-8");
    } else if (contentType) {
      response.setHeader("Content-Type", "text/plain; charset=utf-8");
    }
    if (action === "session" && upstream.ok) {
      const publicOrigin = request.headers.host === "fieldnote.ronakbuilds.tech" &&
        origin === "https://fieldnote-cloud.rxx4u.workers.dev" ? "https://fieldnote.ronakbuilds.tech" : origin;
      response.setHeader("X-Fieldnote-MCP-URL", new URL("/mcp", publicOrigin).href);
    }
    response.statusCode = upstream.status;
    response.end(upstream.body ? Buffer.from(await upstream.arrayBuffer()) : undefined);
  } catch {
    return failure(response, 502, "Fieldnote accounts are unavailable");
  }
}

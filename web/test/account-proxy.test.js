import { createServer } from "node:http";
import { once } from "node:events";
import { test } from "node:test";
import assert from "node:assert/strict";
import proxy, { workerOrigin } from "../api/account/[action].js";

async function listen(handler) {
  const server = createServer(handler).listen(0, "127.0.0.1");
  await once(server, "listening");
  return { server, url: `http://127.0.0.1:${server.address().port}` };
}

test("accepts a configured HTTPS origin and permits loopback for local development", () => {
  assert.equal(workerOrigin("https://fieldnote.example/"), "https://fieldnote.example");
  assert.equal(workerOrigin("http://127.0.0.1:8787"), "http://127.0.0.1:8787");
  for (const invalid of ["http://fieldnote.example", "https://fieldnote.example/path", "https://person@fieldnote.example"]) {
    assert.throws(() => workerOrigin(invalid));
  }
});

test("forwards the account protocol and restricts the reverse proxy to account actions", async (t) => {
  const received = [];
  const worker = await listen(async (request, response) => {
    const body = [];
    for await (const chunk of request) body.push(chunk);
    received.push({ url: request.url, headers: request.headers, body: Buffer.concat(body).toString() });
    if (request.url.startsWith("/account/callback")) {
      response.writeHead(302, {
        Location: "https://fieldnote.example/account",
        "Set-Cookie": ["session=synthetic; Path=/; HttpOnly", "state=; Max-Age=0; Path=/"],
      });
      response.end();
      return;
    }
    if (request.url === "/account/revoke") {
      response.writeHead(204).end();
      return;
    }
    response.writeHead(200, { "Content-Type": "application/json" });
    response.end(JSON.stringify({ account: { id: "synthetic" }, grants: [] }));
  });
  const site = await listen(proxy);
  const previous = process.env.FIELDNOTE_WORKER_ORIGIN;
  process.env.FIELDNOTE_WORKER_ORIGIN = worker.url;
  t.after(() => {
    site.server.close();
    worker.server.close();
    if (previous === undefined) delete process.env.FIELDNOTE_WORKER_ORIGIN;
    else process.env.FIELDNOTE_WORKER_ORIGIN = previous;
  });
  const prefix = `${site.url}/api/account`;

  const callback = await fetch(`${prefix}/callback?state=synthetic&code=example&url=ignored`, {
    redirect: "manual",
    headers: { Cookie: "state=synthetic" },
  });
  assert.equal(callback.status, 302);
  assert.equal(callback.headers.get("location"), "https://fieldnote.example/account");
  assert.equal(callback.headers.getSetCookie().length, 2);
  assert.equal(received[0].url, "/account/callback?code=example&state=synthetic");
  assert.equal(received[0].headers.cookie, "state=synthetic");

  const session = await fetch(`${prefix}/session?upstream=ignored`);
  assert.equal(session.headers.get("X-Fieldnote-MCP-URL"), `${worker.url}/mcp`);
  assert.equal(session.headers.get("Cache-Control"), "no-store");
  assert.equal((await session.json()).account.id, "synthetic");

  const revoked = await fetch(`${prefix}/revoke`, {
    method: "POST",
    headers: { Origin: "https://fieldnote.example", "Content-Type": "application/json" },
    body: JSON.stringify({ id: "synthetic" }),
  });
  assert.equal(revoked.status, 204);
  assert.equal(received[2].headers.origin, "https://fieldnote.example");
  assert.deepEqual(JSON.parse(received[2].body), { id: "synthetic" });

  assert.equal((await fetch(`${prefix}/revoke`)).status, 405);
  assert.equal((await fetch(`${prefix}/mcp`)).status, 404);
  assert.equal(received.length, 3);
});

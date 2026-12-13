import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";
import { after, before, test } from "node:test";
import { convertV4MiniflareOptions, Miniflare } from "miniflare";
import { AuthStore, digest, randomToken } from "../src/auth-store.ts";
import { grantDuration, mcpScope, mcpWriteScope, nativeRedirect, syncScope } from "../src/environment.ts";
import type { Env } from "../src/environment.ts";
import { NoteStore } from "../src/store.ts";
import { applyMigrations } from "./migrations.ts";

const origin = "http://127.0.0.1:8787";
const frontend = "https://fieldnote.example";
const callback = "https://mcp-client.example/oauth/callback";
let simulator: Miniflare;
let env: Env;
let store: AuthStore;
const bootstrapToken = randomToken();

before(async () => {
  const entry = fileURLToPath(new URL("./worker-harness.ts", import.meta.url));
  const bundle = await build({
    entryPoints: [entry], bundle: true, write: false, format: "esm", target: "es2024",
    external: ["cloudflare:*"], conditions: ["workerd", "worker", "browser"],
  });
  simulator = new Miniflare(convertV4MiniflareOptions({
    name: "fieldnote-oauth",
    modules: true,
    script: bundle.outputFiles[0].text,
    d1Databases: ["DB"],
    kvNamespaces: ["OAUTH_KV"],
    compatibilityDate: "2026-12-09",
    compatibilityFlags: ["global_fetch_strictly_public"],
    bindings: {
      WORKER_ORIGIN: origin, FRONTEND_ORIGIN: frontend, GOOGLE_CLIENT_ID: "test-google-client",
      GOOGLE_CLIENT_SECRET: "test-google-secret", NATIVE_BOOTSTRAP_TOKEN: bootstrapToken,
      GOOGLE_CALENDAR_KEY: "8".repeat(64),
    },
  }));
  env = {
    DB: await simulator.getD1Database("DB") as unknown as D1Database,
    OAUTH_KV: await simulator.getKVNamespace("OAUTH_KV") as unknown as KVNamespace,
    WORKER_ORIGIN: origin,
    FRONTEND_ORIGIN: frontend,
    GOOGLE_CLIENT_ID: "test-google-client",
    GOOGLE_CLIENT_SECRET: "test-google-secret",
    NATIVE_BOOTSTRAP_TOKEN: bootstrapToken,
  };
  await applyMigrations(env.DB);
  store = new AuthStore(env.DB);
});

after(async () => simulator?.dispose());

async function call(path: string, init?: RequestInit): Promise<Response> {
  const options = { ...init, redirect: "manual" } as Parameters<Miniflare["dispatchFetch"]>[1];
  return await simulator.dispatchFetch(`${origin}${path}`, options) as unknown as Response;
}

async function issueToken(userId: string, clientId: string, redirectUri: string, scope: string, resource: string, grantId?: string) {
  const verifier = randomToken();
  const params = {
    client_id: clientId, redirect_uri: redirectUri, resource, scope, response_type: "code",
    code_challenge: await digest(verifier), code_challenge_method: "S256", state: randomToken(),
  };
  const start = await call("/__test/code", {
    method: "POST", body: JSON.stringify({ params, userId, scope: [scope], grantId }),
  });
  assert.equal(start.status, 200, await start.clone().text());
  const completion = await start.json<{ redirectTo: string }>();
  const code = new URL(completion.redirectTo).searchParams.get("code");
  assert.ok(code);
  const exchangeParams = {
    grant_type: "authorization_code", code, client_id: clientId, redirect_uri: redirectUri,
    resource, code_verifier: verifier,
  };
  const response = await call("/oauth/token", { method: "POST", body: new URLSearchParams(exchangeParams) });
  assert.equal(response.status, 200, await response.clone().text());
  return response.json<{ access_token: string; refresh_token: string }>();
}

async function createNote(account: string, title: string, body: string, trashed = false) {
  const id = randomUUID();
  const created = new Date().toISOString();
  const change = await new NoteStore(env.DB, account).apply({
    mutationId: randomUUID(), id, kind: "channel", baseRevision: 0,
    fields: { title, body, trashed, created, updated: created, tags: ["test"], pinned: false, folderID: null },
  });
  assert.equal(change.status, "applied", JSON.stringify(change));
  return id;
}

async function mcp(token: string, method: string, params?: unknown) {
  return call("/mcp", {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", Authorization: `Bearer ${token}` },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
}

test("the Worker advertises its canonical MCP resource and challenges unauthenticated clients", async () => {
  const unauthorized = await call("/mcp", { method: "POST" });
  assert.equal(unauthorized.status, 401);
  assert.match(unauthorized.headers.get("WWW-Authenticate") ?? "", /oauth-protected-resource\/mcp/);
  const metadata = await call("/.well-known/oauth-protected-resource/mcp");
  assert.equal(metadata.status, 200);
  const exposed = await metadata.json<{ resource: string }>();
  assert.equal(exposed.resource, `${origin}/mcp`);
  const authorization = await call("/.well-known/oauth-authorization-server");
  assert.equal(authorization.status, 200);
  const provider = await authorization.json<{ token_endpoint: string; client_id_metadata_document_supported: boolean }>();
  assert.equal(provider.token_endpoint, `${origin}/oauth/token`);
  assert.equal(provider.client_id_metadata_document_supported, true);
});

test("the branded MCP resource discovers the existing issuer and accepts only its own tokens", async () => {
  const path = "/mcp/branded";
  const resource = `${frontend}/mcp`;
  const challenge = await call(path, { method: "POST" });
  assert.equal(challenge.status, 401);
  assert.match(challenge.headers.get("WWW-Authenticate") ?? "", /resource_metadata="http:\/\/127\.0\.0\.1:8787\/mcp\/branded\/metadata"/);
  const metadata = await call(`${path}/metadata`);
  assert.equal(metadata.status, 200);
  assert.deepEqual(await metadata.json(), {
    resource, authorization_servers: [origin], scopes_supported: [mcpScope], bearer_methods_supported: ["header"],
  });
  const identity = await store.upsertAccount("branded-mcp-account", null, "Branded");
  assert.ok(identity);
  const id = await createNote(identity.id, "Branded channel", "Synthetic");
  const grantId = randomUUID();
  await store.createGrant(identity.id, {
    id: grantId, clientName: "Branded MCP test", channels: [id],
    expiresAt: Date.now() + grantDuration * 1000, writeExpiresAt: null,
  });
  const registered = await call("/__test/client", {
    method: "POST", body: JSON.stringify({ clientName: "Branded MCP test", redirectUri: callback }),
  });
  const { clientId } = await registered.json<{ clientId: string }>();
  const consent = await call(`/authorize?${new URLSearchParams({
    client_id: clientId, redirect_uri: callback, resource, response_type: "code",
    scope: mcpScope, code_challenge: await digest(randomToken()), code_challenge_method: "S256",
  })}`);
  assert.equal(consent.status, 200, await consent.clone().text());
  assert.match(await consent.text(), /Continue with Google/);

  const branded = await issueToken(identity.id, clientId, callback, mcpScope, resource, grantId);
  const legacy = await issueToken(identity.id, clientId, callback, mcpScope, `${origin}/mcp`, grantId);
  const brandedCall = (token: string) => call(path, {
    method: "POST",
    headers: {
      "Content-Type": "application/json", Accept: "application/json, text/event-stream",
      Authorization: `Bearer ${token}`,
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
  });
  const tools = await brandedCall(branded.access_token);
  assert.equal(tools.status, 200, await tools.clone().text());
  assert.match(await tools.text(), /fieldnote_read_channel/);
  assert.equal((await brandedCall(legacy.access_token)).status, 401);
  assert.equal((await mcp(branded.access_token, "tools/list")).status, 401);
  assert.equal((await mcp(legacy.access_token, "tools/list")).status, 200);
  await store.revokeGrant(identity.id, grantId);
  assert.equal((await brandedCall(branded.access_token)).status, 401);
});

test("native account and sync work with a PKCE token and reject it at MCP", async () => {
  const identity = await store.upsertAccount("native-account", "native@example.test", "Native");
  assert.ok(identity);
  const provision = await call("/internal/native-client", {
    method: "POST", headers: { Authorization: `Bearer ${env.NATIVE_BOOTSTRAP_TOKEN}` },
  });
  assert.equal(provision.status, 200);
  const { clientId } = await provision.json<{ clientId: string }>();
  const launched = await call(`/authorize?${new URLSearchParams({
    client_id: clientId, redirect_uri: nativeRedirect, resource: `${origin}/api/v1`,
    scope: syncScope, response_type: "code", code_challenge: await digest(randomToken()), code_challenge_method: "S256",
  })}`);
  assert.equal(launched.status, 200, await launched.clone().text());
  assert.equal(launched.headers.get("Referrer-Policy"), "strict-origin");
  assert.match(await launched.text(), /Continue with Google/);

  const tokens = await issueToken(identity.id, clientId, nativeRedirect, syncScope, `${origin}/api/v1`);
  const headers = { Authorization: `Bearer ${tokens.access_token}` };
  const result = await call("/api/v1/account", { headers });
  assert.equal(result.status, 200);
  assert.deepEqual(await result.json(), { id: identity.id, label: "native@example.test" });
  const sync = await call("/api/v1/sync?cursor=0", { headers });
  assert.equal(sync.status, 200, await sync.clone().text());
  const snapshot = await call("/api/v1/sync/snapshot", { headers });
  assert.equal(snapshot.status, 200, await snapshot.clone().text());
  assert.equal((await mcp(tokens.access_token, "tools/list")).status, 401);
  const revoked = await call("/oauth/token", { method: "POST", body: new URLSearchParams({
    token: tokens.refresh_token, token_type_hint: "refresh_token", client_id: clientId,
  }) });
  assert.equal(revoked.status, 200);
  assert.equal((await call("/api/v1/account", { headers })).status, 401);
});

test("direct Calendar consent is opt-in, native-account scoped and single use", async () => {
  const user = await store.upsertAccount("calendar-test", "calendar@example.test", "Calendar test");
  const other = await store.upsertAccount("calendar-other-test", null, "Other account");
  assert.ok(user && other);
  const provision = await call("/internal/native-client", {
    method: "POST", headers: { Authorization: `Bearer ${env.NATIVE_BOOTSTRAP_TOKEN}` },
  });
  assert.equal(provision.status, 200);
  const { clientId } = await provision.json<{ clientId: string }>();
  const token = await issueToken(user.id, clientId, nativeRedirect, syncScope, `${origin}/api/v1`);
  const second = await issueToken(other.id, clientId, nativeRedirect, syncScope, `${origin}/api/v1`);
  const path = "/api/v1/google-calendar/";
  const headers = { Authorization: `Bearer ${token.access_token}` };
  assert.equal((await call(path + "status")).status, 401);
  assert.deepEqual(await (await call(path + "status", { headers })).json(), { connected: false });
  assert.equal((await call(path + "calendars", { headers })).status, 403);
  assert.equal((await call(path + "connect?state=no", { method: "POST", headers })).status, 400);
  const clientState = randomToken();
  const start = await call(path + `connect?state=${clientState}`, { method: "POST", headers });
  assert.equal(start.status, 200);
  const approval = new URL((await start.json<{ url: string }>()).url);
  assert.equal(approval.origin, "https://accounts.google.com");
  assert.equal(approval.searchParams.get("access_type"), "offline");
  assert.equal(approval.searchParams.get("code_challenge_method"), "S256");
  assert.equal(approval.searchParams.get("login_hint"), user.email);
  assert.deepEqual(approval.searchParams.get("scope")?.split(" "), [
    "openid", "https://www.googleapis.com/auth/calendar.calendarlist.readonly", "https://www.googleapis.com/auth/calendar.events",
  ]);
  const denial = `/oauth/google/callback?error=access_denied&state=${approval.searchParams.get("state")}`;
  const redirect = await call(denial);
  assert.equal(redirect.status, 303);
  assert.equal(redirect.headers.get("Location"), `fieldnote:/calendar/connected?state=${clientState}&result=denied`);
  assert.equal((await call(denial)).status, 400);
  await env.DB.prepare("INSERT INTO google_calendar_connections VALUES (?, ?)").bind(user.id, "test-placeholder").run();
  const signedIn = await call(path + "status", { headers });
  assert.deepEqual(await signedIn.json(), { connected: true });
  const separate = await call(path + "status", { headers: { Authorization: `Bearer ${second.access_token}` } });
  assert.deepEqual(await separate.json(), { connected: false });
  assert.deepEqual(await (await call(path + "disconnect", { method: "POST", headers })).json(), { connected: false });
  assert.deepEqual(await (await call(path + "status", { headers })).json(), { connected: false });
});

test("hosted MCP keeps tool discovery stable while scope, write access, and revocation take effect", async () => {
  const account = await store.upsertAccount("mcp-account", null, "Account");
  const other = await store.upsertAccount("other-account", null, "Other");
  assert.ok(account && other);
  const shared = await createNote(account.id, "Shared", "Shared Markdown 📓");
  const hidden = await createNote(account.id, "Private", "private");
  const trash = await createNote(account.id, "Trash", "trashed", true);
  const unrelated = await createNote(other.id, "Other account", "unrelated account");
  const grantId = randomUUID();
  await store.createGrant(account.id, {
    id: grantId, clientName: "Test client", channels: [shared, trash, unrelated],
    expiresAt: Date.now() + grantDuration * 1000, writeExpiresAt: null,
  });
  const registration = await call("/__test/client", {
    method: "POST", body: JSON.stringify({ clientName: "Test client", redirectUri: callback }),
  });
  assert.equal(registration.status, 200, await registration.clone().text());
  const client = await registration.json<{ clientId: string }>();
  const { access_token } = await issueToken(account.id, client.clientId, callback, mcpScope, `${origin}/mcp`, grantId);

  assert.equal((await call("/api/v1/account", { headers: { Authorization: `Bearer ${access_token}` } })).status, 401);
  assert.equal((await mcp(access_token, "initialize", {
    protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "test", version: "1" },
  })).status, 200);
  async function discoveredTools() {
    const response = await mcp(access_token, "tools/list");
    assert.equal(response.status, 200, await response.clone().text());
    return (await response.json<{ result: { tools: { name: string; securitySchemes: unknown }[] } }>()).result.tools;
  }
  async function editChannel(id: string, revision: string) {
    const response = await mcp(access_token, "tools/call", {
      name: "fieldnote_update_channel", arguments: { channel_id: id, expected_revision: revision, markdown: "Edited" },
    });
    return response.json<{ result: { isError?: boolean; content: { text: string }[] } }>();
  }
  const available = await discoveredTools();
  assert.deepEqual(available.map(tool => tool.name).sort(), [
    "fieldnote_create_channel", "fieldnote_create_server", "fieldnote_delete_server", "fieldnote_list_channels", "fieldnote_list_servers",
    "fieldnote_read_channel", "fieldnote_restore_channel", "fieldnote_search_channels", "fieldnote_trash_channel",
    "fieldnote_update_channel", "fieldnote_update_server",
  ]);
  assert.deepEqual(available[0].securitySchemes, [{ type: "oauth2", scopes: [mcpScope] }]);
  const initiallyDenied = await editChannel(shared, "1");
  assert.equal(initiallyDenied.result.isError, true);
  assert.match(initiallyDenied.result.content[0].text, /no current edit permission/);
  const list = await mcp(access_token, "tools/call", { name: "fieldnote_list_channels", arguments: {} });
  const listBody = await list.text();
  assert.match(listBody, /Shared/);
  assert.doesNotMatch(listBody, /Private|Trash|Other account/);
  const read = await mcp(access_token, "tools/call", {
    name: "fieldnote_read_channel", arguments: { channel_id: shared },
  });
  assert.match(await read.text(), /Shared Markdown 📓/);
  for (const channel_id of [hidden, trash, unrelated]) {
    const rejected = await mcp(access_token, "tools/call", {
      name: "fieldnote_read_channel", arguments: { channel_id },
    });
    assert.match(await rejected.text(), /Channel is unavailable/);
  }
  const session = await store.createSession(account.id, 600);
  const revokeHeaders = { "Content-Type": "application/json", Cookie: `__Host-fieldnote_session=${session}` };
  const updateAccess = (cookie: string, originHeader: string, changes: object) => call("/account/access", {
    method: "POST",
    headers: { ...revokeHeaders, Cookie: `__Host-fieldnote_session=${cookie}`, Origin: originHeader },
    body: JSON.stringify({ id: grantId, ...changes }),
  });
  const allWrite = { scope: "all", mode: "write", channels: [], duration: "day" };
  assert.equal((await updateAccess(session, "https://evil.example", allWrite)).status, 403);
  assert.equal((await updateAccess(await store.createSession(other.id, 600), frontend, allWrite)).status, 404);
  assert.equal((await updateAccess(session, frontend, { ...allWrite, scope: "selected", channels: [unrelated] })).status, 400);
  assert.equal((await updateAccess(session, frontend, allWrite)).status, 204);
  assert.deepEqual(await discoveredTools(), available);
  const newlySynced = await createNote(account.id, "Future channel", "Original");
  const edit = await editChannel(newlySynced, "1");
  assert.match(edit.result.content[0].text, /"revision":"2"/);
  assert.equal((await new NoteStore(env.DB, account.id).get("channel", newlySynced))?.value?.body, "Edited");
  async function invoke(name: string, args: Record<string, unknown> = {}) {
    const response = await mcp(access_token, "tools/call", { name, arguments: args });
    assert.equal(response.status, 200, await response.clone().text());
    return (await response.json<{ result: {
      isError?: boolean; content: { text: string }[];
      structuredContent?: { channel?: { id: string; revision: string }; server?: { id: string; revision: string } };
    } }>()).result;
  }
  const newChannel = { title: "# Coastal notes", markdown: "- [ ] Pack a rain jacket" };
  const newServer = { name: "Outdoors", icon: "leaf.fill" };
  assert.match((await invoke("fieldnote_create_channel", newChannel)).content[0].text, /no current library management permission/);
  assert.match((await invoke("fieldnote_create_server", newServer)).content[0].text, /no current library management permission/);
  assert.match((await invoke("fieldnote_delete_server", { server_id: randomUUID(), expected_revision: "1" }))
    .content[0].text, /no current library management permission/);
  assert.match((await invoke("fieldnote_update_channel", { channel_id: newlySynced, expected_revision: "2", pinned: true }))
    .content[0].text, /no current library management permission/);
  assert.equal((await updateAccess(session, frontend, {
    ...allWrite, scope: "selected", channels: [shared], manageLibrary: true,
  })).status, 400);
  assert.equal((await updateAccess(session, frontend, { ...allWrite, manageLibrary: true })).status, 204);
  assert.deepEqual(await discoveredTools(), available);
  const opened = (await invoke("fieldnote_create_server", newServer)).structuredContent?.server;
  assert.ok(opened);
  assert.equal(opened.revision, "1");
  const foreignID = randomUUID();
  const createdElsewhere = await new NoteStore(env.DB, other.id).apply({
    mutationId: randomUUID(), kind: "server", id: foreignID, baseRevision: 0,
    fields: { name: "Other account server", icon: null, color: 0 },
  });
  assert.equal(createdElsewhere.status, "applied");
  const inaccessible = await invoke("fieldnote_create_channel", { ...newChannel, server_id: foreignID });
  assert.equal(inaccessible.isError, true);
  const created = (await invoke("fieldnote_create_channel", { ...newChannel, server_id: opened.id })).structuredContent?.channel;
  assert.ok(created);
  const notes = new NoteStore(env.DB, account.id);
  assert.equal((await notes.get("channel", created.id))?.value?.title, "Coastal-notes");
  assert.equal((await notes.get("channel", created.id))?.value?.folderID, opened.id);
  // A broad, pre-existing grant still requires explicit journal permissions.
  const diary = randomUUID();
  const entry = { title: "Sunday", markdown: "Morning pages", journal_date: "2026-12-13", server_id: diary };
  assert.equal((await notes.apply({
    mutationId: randomUUID(), kind: "server", id: diary, baseRevision: 0,
    fields: { name: "Journal", icon: "book.closed.fill", color: 0 },
  })).status, "applied");
  assert.equal((await invoke("fieldnote_create_channel", entry)).isError, true);
  assert.equal((await notes.apply({
    mutationId: randomUUID(), kind: "server", id: diary, baseRevision: 1, fields: { journalMCPCreation: true },
  })).status, "applied");
  const journal = (await invoke("fieldnote_create_channel", entry)).structuredContent?.channel;
  assert.ok(journal);
  assert.match((await invoke("fieldnote_list_channels", { journal_date: entry.journal_date })).content[0].text, /Morning pages/);
  const revokeJournal = await notes.apply({
    mutationId: randomUUID(), kind: "channel", id: journal.id, baseRevision: 1, fields: { journalMCP: false },
  });
  assert.equal(revokeJournal.status, "applied");
  assert.doesNotMatch((await invoke("fieldnote_list_channels")).content[0].text, /Morning pages/);
  assert.doesNotMatch((await invoke("fieldnote_search_channels", { query: "Morning" })).content[0].text, /Morning pages/);
  assert.equal((await invoke("fieldnote_read_channel", { channel_id: journal.id })).isError, true);
  assert.equal((await editChannel(journal.id, "2")).result.isError, true);
  assert.equal((await notes.apply({
    mutationId: randomUUID(), kind: "channel", id: journal.id, baseRevision: 2, fields: { body: "stale write" },
  }, { grantId })).status, "invalid");
  assert.equal((await notes.get("channel", journal.id))?.value?.body, entry.markdown);
  const servers = (await invoke("fieldnote_list_servers")).content[0].text;
  assert.match(servers, /Outdoors/);
  assert.doesNotMatch(servers, /Other account server/);
  const renamed = await invoke("fieldnote_update_server", {
    server_id: opened.id, expected_revision: opened.revision, name: "Outside",
  });
  assert.equal(renamed.structuredContent?.server?.revision, "2");
  const staleServer = await invoke("fieldnote_update_server", {
    server_id: opened.id, expected_revision: opened.revision, name: "Stale",
  });
  assert.equal(staleServer.isError, true);
  assert.equal((await notes.get("server", opened.id))?.value?.name, "Outside");
  assert.match((await invoke("fieldnote_delete_server", { server_id: opened.id, expected_revision: "2" }))
    .content[0].text, /Move the server’s channels/);
  const moved = await invoke("fieldnote_update_channel", {
    channel_id: created.id, expected_revision: created.revision, server_id: "", pinned: true, tags: ["Ready"],
  });
  assert.equal(moved.structuredContent?.channel?.revision, "2");
  const movedRecord = (await notes.get("channel", created.id))?.value;
  assert.equal(movedRecord?.folderID, null);
  assert.equal(movedRecord?.pinned, true);
  assert.deepEqual(movedRecord?.tags, ["Ready"]);
  const staleDeletion = await invoke("fieldnote_delete_server", { server_id: opened.id, expected_revision: "1" });
  assert.equal(staleDeletion.isError, true);
  const deleted = await invoke("fieldnote_delete_server", { server_id: opened.id, expected_revision: "2" });
  assert.equal(deleted.isError, undefined);
  assert.match(deleted.content[0].text, /"deleted":true/);
  assert.equal((await notes.get("server", opened.id))?.value, null);
  assert.equal((await notes.get("channel", created.id))?.value?.body, newChannel.markdown);
  const trashing = await invoke("fieldnote_trash_channel", { channel_id: created.id, expected_revision: "2" });
  assert.equal(trashing.structuredContent?.channel?.revision, "3");
  assert.doesNotMatch((await invoke("fieldnote_list_channels")).content[0].text, /Coastal-notes/);
  assert.match((await invoke("fieldnote_list_channels", { include_trashed: true })).content[0].text, /Coastal-notes/);
  const restored = await invoke("fieldnote_restore_channel", { channel_id: created.id, expected_revision: "3" });
  assert.equal(restored.structuredContent?.channel?.revision, "4");
  assert.equal((await notes.get("channel", created.id))?.value?.trashed, false);
  const originalDeadline = (await store.grant(account.id, grantId))?.writeExpiresAt;
  assert.ok(originalDeadline && originalDeadline > Date.now());
  const retainDeadline = { scope: "selected", mode: "write", channels: [shared], duration: "keep" };
  assert.equal((await updateAccess(session, frontend, retainDeadline)).status, 204);
  const narrowedGrant = await store.grant(account.id, grantId);
  assert.equal(narrowedGrant?.writeExpiresAt, originalDeadline);
  assert.deepEqual(narrowedGrant?.channels, [shared]);
  assert.equal(narrowedGrant?.manageLibrary, false);
  assert.equal((await invoke("fieldnote_create_channel", newChannel)).isError, true);
  assert.equal((await updateAccess(session, frontend, { scope: "selected", mode: "read", channels: [shared] })).status, 204);
  assert.equal((await updateAccess(session, frontend, retainDeadline)).status, 409);
  assert.deepEqual(await discoveredTools(), available);
  const downgraded = await editChannel(shared, "1");
  assert.equal(downgraded.result.isError, true);
  assert.match(downgraded.result.content[0].text, /no current edit permission/);
  assert.equal((await new NoteStore(env.DB, account.id).get("channel", shared))?.value?.body, "Shared Markdown 📓");
  const narrowed = await mcp(access_token, "tools/call", {
    name: "fieldnote_read_channel", arguments: { channel_id: newlySynced },
  });
  assert.match(await narrowed.text(), /Channel is unavailable/);

  const incorrectOrigin = await call("/account/revoke", {
    method: "POST", headers: { ...revokeHeaders, Origin: "https://evil.example" }, body: JSON.stringify({ id: grantId }),
  });
  assert.equal(incorrectOrigin.status, 403);
  const revoke = await call("/account/revoke", {
    method: "POST", headers: { ...revokeHeaders, Origin: frontend }, body: JSON.stringify({ id: grantId }),
  });
  assert.equal(revoke.status, 204);
  assert.equal((await mcp(access_token, "tools/list")).status, 401);
});

test("selected-channel edit consent allows Markdown changes and respects write expiry", async () => {
  const account = await store.upsertAccount("mcp-edit-account", null, "Owner");
  assert.ok(account);
  const shared = await createNote(account.id, "Shared edit", "Read 📓 before");
  const hidden = await createNote(account.id, "Private edit", "Do not touch");
  const registration = await call("/__test/client", {
    method: "POST", body: JSON.stringify({ clientName: "Edit test", redirectUri: callback }),
  });
  assert.equal(registration.status, 200);
  const { clientId } = await registration.json<{ clientId: string }>();
  const verifier = randomToken();
  const resource = `${origin}/mcp`;
  const params = {
    client_id: clientId, redirect_uri: callback, resource, scope: mcpScope, response_type: "code",
    code_challenge: await digest(verifier), code_challenge_method: "S256", state: randomToken(),
  };
  // Begin from the account identity already verified by the upstream Google login.
  const prepare = await call("/__test/share", {
    method: "POST", body: JSON.stringify({ params, accountId: account.id, ids: [shared, hidden] }),
  });
  assert.equal(prepare.status, 200);
  const { state } = await prepare.json<{ state: string }>();
  const consent = await call("/authorize/share", {
    method: "POST", headers: { Origin: origin, Cookie: `__Host-fieldnote_share=${state}` },
    body: new URLSearchParams({ state, channel: shared, decision: "allow", channel_scope: "selected", access: "write", write_duration: "hour" }),
  });
  assert.equal(consent.status, 303, await consent.clone().text());
  const code = new URL(consent.headers.get("Location")!).searchParams.get("code");
  assert.ok(code);
  const exchange = await call("/oauth/token", {
    method: "POST", body: new URLSearchParams({
      grant_type: "authorization_code", code, client_id: clientId, redirect_uri: callback,
      resource, code_verifier: verifier,
    }),
  });
  assert.equal(exchange.status, 200, await exchange.clone().text());
  const { access_token, scope } = await exchange.json<{ access_token: string; scope: string }>();
  assert.ok(scope.split(" ").includes(mcpWriteScope));
  const tools = await mcp(access_token, "tools/list");
  assert.match(await tools.text(), /fieldnote_update_channel/);
  const editing = { channel_id: shared, expected_revision: "1", find: "before", replace: "after" };
  const write = await mcp(access_token, "tools/call", { name: "fieldnote_update_channel", arguments: editing });
  assert.match(await write.text(), /"revision":"2"/);
  const stored = await new NoteStore(env.DB, account.id).get("channel", shared);
  assert.equal(stored?.value?.body, "Read 📓 after");
  const feed = await new NoteStore(env.DB, account.id).changes(0);
  assert.deepEqual(feed.changes.at(-1)?.bodyPatch, { start: 10, deleteCount: 6, insert: "after" });
  const stale = await mcp(access_token, "tools/call", { name: "fieldnote_update_channel", arguments: editing });
  assert.match(await stale.text(), /This channel changed/);
  const forbidden = await mcp(access_token, "tools/call", {
    name: "fieldnote_update_channel", arguments: { channel_id: hidden, expected_revision: "1", markdown: "No" },
  });
  assert.match(await forbidden.text(), /unavailable/);

  await env.DB.prepare("UPDATE auth_mcp_grants SET write_expires_at = 0 WHERE account_id = ?").bind(account.id).run();
  const expiredTools = await mcp(access_token, "tools/list");
  assert.match(await expiredTools.text(), /fieldnote_update_channel/);
  const expiredEdit = await mcp(access_token, "tools/call", {
    name: "fieldnote_update_channel", arguments: { ...editing, expected_revision: "2" },
  });
  assert.match(await expiredEdit.text(), /no current edit permission/);
  const stillReadable = await mcp(access_token, "tools/call", {
    name: "fieldnote_read_channel", arguments: { channel_id: shared },
  });
  assert.match(await stillReadable.text(), /Read 📓 after/);
});

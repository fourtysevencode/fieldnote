import { AuthStore } from "./auth-store.ts";
import { noStore, publicOrigin } from "./environment.ts";
import type { Env } from "./environment.ts";
import { exchangeGoogleCode, googleAuthorizationURL, startGoogleFlow } from "./google-auth.ts";
import type { GoogleFlow } from "./google-auth.ts";

const connectionPurpose = "google-calendar";
const state = /^[A-Za-z0-9_-]{43}$/;
const eventID = /^[a-f0-9]{32}$/;
const googleAPI = "https://www.googleapis.com/calendar/v3/";
const eventFields = "id,summary,start,htmlLink,status";

interface ConnectionFlow extends GoogleFlow {
  accountId: string;
  clientState: string;
}

function reply(data: unknown, status = 200): Response {
  return Response.json(data, { status, headers: noStore });
}

function error(message: string, status: number): Response {
  return reply({ message }, status);
}

function secret(env: Env): Promise<CryptoKey> | undefined {
  if (!env.GOOGLE_CALENDAR_KEY?.match(/^[0-9a-f]{64}$/i)) return;
  const bytes = Uint8Array.from(env.GOOGLE_CALENDAR_KEY.match(/../g)!, byte => Number.parseInt(byte, 16));
  return crypto.subtle.importKey("raw", bytes, "AES-GCM", false, ["encrypt", "decrypt"]);
}

async function seal(key: CryptoKey, accountId: string, value: string): Promise<string> {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const encoder = new TextEncoder();
  const ciphertext = new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: encoder.encode(accountId) }, key, encoder.encode(value),
  ));
  return btoa(String.fromCharCode(...iv, ...ciphertext));
}

async function unseal(key: CryptoKey, accountId: string, value: string): Promise<string> {
  const bytes = Uint8Array.from(atob(value), char => char.charCodeAt(0));
  const data = await crypto.subtle.decrypt({
    name: "AES-GCM", iv: bytes.slice(0, 12), additionalData: new TextEncoder().encode(accountId),
  }, key, bytes.slice(12));
  return new TextDecoder().decode(data);
}

function callback(env: Env): string {
  return publicOrigin(env.WORKER_ORIGIN) + "/oauth/google/callback";
}

export async function finishCalendarConnection(request: Request, env: Env, store: AuthStore): Promise<Response> {
  const fromGoogle = new URL(request.url);
  const token = fromGoogle.searchParams.get("state")?.slice("calendar.".length) ?? "";
  const flow = state.test(token) ? await store.finishFlow<ConnectionFlow>(connectionPurpose, token) : null;
  if (!flow) return error("This Calendar authorization expired. Start again in Fieldnote.", 400);
  const back = new URL("fieldnote:/calendar/connected");
  back.searchParams.set("state", flow.clientState);
  let result = "denied";
  const code = fromGoogle.searchParams.get("code");
  if (code && !fromGoogle.searchParams.has("error")) {
    try {
      const key = await secret(env);
      if (!key) throw new Error("Missing encryption key");
      const identity = await exchangeGoogleCode(env, flow, callback(env), code, true);
      const subject = await env.DB.prepare("SELECT google_subject FROM auth_accounts WHERE id = ?")
        .bind(flow.accountId).first<string>("google_subject");
      if (subject !== identity.subject) {
        result = "account_mismatch";
      } else if (!identity.calendarRefresh) {
        result = "missing_permission";
      } else {
        await env.DB.prepare(`
          INSERT INTO google_calendar_connections (account_id, sealed_refresh_token) VALUES (?, ?)
          ON CONFLICT (account_id) DO UPDATE SET sealed_refresh_token = excluded.sealed_refresh_token
        `).bind(flow.accountId, await seal(key, flow.accountId, identity.calendarRefresh)).run();
        result = "connected";
      }
    } catch {
      result = "unavailable";
    }
  }
  back.searchParams.set("result", result);
  return new Response(null, { status: 303, headers: { ...noStore, Location: back.href, "Referrer-Policy": "no-referrer" } });
}

function segment(value: string | null): string | undefined {
  if (!value || value.length > 1024 || value === "." || value === "..") return;
  return encodeURIComponent(value);
}

async function refreshGoogleAccess(env: Env, refresh: string): Promise<{ token?: string; expired?: boolean }> {
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    redirect: "error",
    body: new URLSearchParams({
      client_id: env.GOOGLE_CLIENT_ID, client_secret: env.GOOGLE_CLIENT_SECRET, refresh_token: refresh,
      grant_type: "refresh_token",
    }),
  });
  const data = await response.json() as { access_token?: string; error?: string };
  return { token: response.ok && typeof data.access_token === "string" ? data.access_token : undefined,
    expired: data.error === "invalid_grant" };
}

async function googleJSON(url: URL, token: string, body?: object): Promise<Response> {
  const upstream = await fetch(url, {
    method: body ? "POST" : "GET",
    redirect: "error",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!upstream.ok) {
    if (upstream.status === 404) return error("This calendar or event is no longer available.", 404);
    if (upstream.status === 409) return error("An event with this reminder ID already exists.", 409);
    if (upstream.status === 403) {
      return error("Google denied Calendar access. Check the calendar permissions and that the Calendar API is enabled.", 403);
    }
    return error("Google Calendar is temporarily unavailable.", 502);
  }
  return reply(await upstream.json());
}

export async function handleGoogleCalendar(request: Request, env: Env, store: AuthStore, accountId: string): Promise<Response> {
  const url = new URL(request.url);
  const action = url.pathname.slice("/api/v1/google-calendar/".length);
  const method = request.method;
  const key = await secret(env);
  if (!key) return error("Direct Google Calendar is unavailable on this server.", 503);
  const connection = env.DB.prepare("SELECT sealed_refresh_token FROM google_calendar_connections WHERE account_id = ?");
  const disconnect = env.DB.prepare("DELETE FROM google_calendar_connections WHERE account_id = ?");
  if (action === "status" && method === "GET") {
    return reply({ connected: !!await connection.bind(accountId).first() });
  }
  if (action === "connect" && method === "POST") {
    const clientState = url.searchParams.get("state") ?? "";
    if (!state.test(clientState)) return error("Invalid Calendar authorization request.", 400);
    const account = await store.account(accountId);
    if (!account) return error("Account not found.", 404);
    const flow = { ...startGoogleFlow(), accountId, clientState };
    const token = await store.startFlow(connectionPurpose, flow);
    return reply({ url: await googleAuthorizationURL(env, flow, callback(env), "calendar." + token, account.email ?? "") });
  }
  if (action === "disconnect" && method === "POST") {
    await disconnect.bind(accountId).run();
    return reply({ connected: false });
  }

  const calendar = segment(url.searchParams.get("calendar"));
  const event = segment(url.searchParams.get("event"));
  const list = action === "calendars" && method === "GET";
  const listingEvents = action === "events" && method === "GET" && calendar;
  const readingEvent = action === "event" && method === "GET" && calendar && event;
  const insertingEvent = action === "event" && method === "POST" && calendar;
  if (!list && !listingEvents && !readingEvent && !insertingEvent) return error("Unknown Calendar request.", 404);

  const stored = await connection.bind(accountId).first<string>("sealed_refresh_token");
  if (!stored) return error("Connect Google Calendar in Fieldnote to continue.", 403);
  const access = await refreshGoogleAccess(env, await unseal(key, accountId, stored));
  if (access.expired) {
    await env.DB.prepare("DELETE FROM google_calendar_connections WHERE account_id = ? AND sealed_refresh_token = ?")
      .bind(accountId, stored).run();
    return error("Google Calendar access expired. Reconnect it in Fieldnote.", 403);
  }
  if (!access.token) return error("Google Calendar is temporarily unavailable.", 502);

  if (list) {
    const api = new URL("users/me/calendarList", googleAPI);
    api.search = new URLSearchParams({ maxResults: "250", minAccessRole: "reader", fields:
      "nextPageToken,items(id,summary,summaryOverride,accessRole,primary)" }).toString();
    const page = url.searchParams.get("page");
    if (page && page.length <= 1024) api.searchParams.set("pageToken", page);
    return googleJSON(api, access.token);
  }
  const path = `calendars/${calendar}/events`;
  if (listingEvents) {
    const start = new Date(url.searchParams.get("from") ?? "");
    const end = new Date(url.searchParams.get("to") ?? "");
    const interval = end.getTime() - start.getTime();
    if (!(interval > 0 && interval <= 32 * 86400 * 1000)) return error("Choose a valid calendar date range.", 400);
    const api = new URL(path, googleAPI);
    api.search = new URLSearchParams({ timeMin: start.toISOString(), timeMax: end.toISOString(),
      maxResults: "250", singleEvents: "true", orderBy: "startTime", fields: `nextPageToken,items(${eventFields})` }).toString();
    const page = url.searchParams.get("page");
    if (page && page.length <= 1024) api.searchParams.set("pageToken", page);
    return googleJSON(api, access.token);
  }

  const api = new URL(readingEvent ? `${path}/${event}` : path, googleAPI);
  api.searchParams.set("fields", eventFields);
  if (readingEvent) return googleJSON(api, access.token);
  if (Number(request.headers.get("Content-Length")) > 8192) return error("Invalid reminder.", 400);
  const body = (await request.text()).slice(0, 8193);
  if (body.length > 8192) return error("Invalid reminder.", 400);
  let data: unknown;
  try { data = JSON.parse(body); }
  catch { return error("Invalid reminder.", 400); }
  if (!data || typeof data !== "object" || !("id" in data) || typeof data.id !== "string" || !eventID.test(data.id) ||
      !("title" in data) || typeof data.title !== "string" || !data.title.trim() || data.title.length > 1000 ||
      !("start" in data) || typeof data.start !== "string") return error("Invalid reminder.", 400);
  const start = new Date(data.start);
  const end = new Date(start.getTime() + 15 * 60 * 1000);
  if (!Number.isFinite(end.getTime())) return error("Invalid reminder date.", 400);
  return googleJSON(api, access.token, {
    id: data.id, summary: data.title, start: { dateTime: start.toISOString() }, end: { dateTime: end.toISOString() },
  });
}

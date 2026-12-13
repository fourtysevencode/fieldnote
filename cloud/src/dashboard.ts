import { allChannels, AuthStore } from "./auth-store.ts";
import { cookie, readCookie, redirect } from "./browser.ts";
import { noStore, publicOrigin, unauthenticated, writeDuration } from "./environment.ts";
import type { Env } from "./environment.ts";
import { exchangeGoogleCode, googleAuthorizationURL, startGoogleFlow } from "./google-auth.ts";
import type { GoogleFlow } from "./google-auth.ts";

import { NoteStore } from "./store.ts";
import { isID } from "./sync-model.ts";

const loginCookie = "__Host-fieldnote_login";
const sessionCookie = "__Host-fieldnote_session";
const sessionLifetime = 7 * 24 * 60 * 60;
const flowPurpose = "dashboard-login";

export async function dashboard(request: Request, env: Env, store: AuthStore): Promise<Response> {
  const url = new URL(request.url);
  const frontend = publicOrigin(env.FRONTEND_ORIGIN);
  const callback = `${frontend}/api/account/callback`;
  const page = `${frontend}/account`;
  const session = readCookie(request, sessionCookie);

  if (request.method === "GET" && url.pathname === "/account/login") {
    try {
      const flow = startGoogleFlow();
      const state = await store.startFlow(flowPurpose, flow);
      const target = await googleAuthorizationURL(env, flow, callback, state);
      return redirect(target, new Headers({ "Set-Cookie": cookie(loginCookie, state, 600) }));
    } catch {
      return redirect(`${page}?error=signin`);
    }
  }

  if (request.method === "GET" && url.pathname === "/account/callback") {
    const headers = new Headers();
    const state = readCookie(request, loginCookie);
    if (!state || state !== url.searchParams.get("state")) return redirect(`${page}?error=signin`);
    headers.append("Set-Cookie", cookie(loginCookie, "", 0));
    try {
      const code = url.searchParams.get("code");
      const flow = await store.finishFlow<GoogleFlow>(flowPurpose, state);
      if (!code || !flow || url.searchParams.has("error")) return redirect(`${page}?error=signin`, headers);
      const identity = await exchangeGoogleCode(env, flow, callback, code);
      const account = await store.upsertAccount(identity.subject, identity.email, identity.name);
      if (!account) throw new Error("Account could not be created");
      const token = await store.createSession(account.id, sessionLifetime);
      if (session) await store.endSession(session);
      headers.append("Set-Cookie", cookie(sessionCookie, token, sessionLifetime));
      return redirect(page, headers);
    } catch {
      return redirect(`${page}?error=signin`, headers);
    }
  }

  if (request.method === "GET" && url.pathname === "/account/session") {
    const account = session && await store.session(session);
    if (!account) return unauthenticated();
    const now = Date.now();
    const grants = (await store.grants(account.id)).map(grant => ({
      ...grant, mode: grant.writeExpiresAt && grant.writeExpiresAt > now ? "edit" : "read",
    }));
    const notes = new NoteStore(env.DB, account.id);
    const channels = [];
    for (let after = "";;) {
      const batch = await notes.labels(100, after);
      channels.push(...batch);
      if (batch.length < 100) break;
      after = batch[batch.length - 1].id;
    }
    return Response.json({ account, grants, channels }, { headers: noStore });
  }

  if (request.method === "POST" && ["/account/logout", "/account/revoke", "/account/access"].includes(url.pathname)) {
    if (request.headers.get("Origin") !== frontend) return new Response(null, { status: 403, headers: noStore });
    const account = session && await store.session(session);
    if (!account) return unauthenticated();
    if (url.pathname === "/account/logout") {
      await store.endSession(session);
      return new Response(null, {
        status: 204, headers: { ...noStore, "Set-Cookie": cookie(sessionCookie, "", 0) },
      });
    }
    const type = request.headers.get("Content-Type")?.split(";")[0].trim();
    if (type !== "application/json") return new Response(null, { status: 415, headers: noStore });
    let payload: { id?: unknown; mode?: unknown; scope?: unknown; channels?: unknown; duration?: unknown; manageLibrary?: unknown };
    try {
      payload = await request.json();
    } catch {
      return new Response(null, { status: 400, headers: noStore });
    }
    const id = payload?.id;
    if (typeof id !== "string" || !/^[0-9a-f-]{36}$/.test(id)) {
      return new Response(null, { status: 400, headers: noStore });
    }
    if (url.pathname === "/account/access") {
      const { mode, scope, channels, duration, manageLibrary } = payload;
      const seconds = writeDuration(duration);
      if ((mode !== "read" && mode !== "write") || (scope !== "all" && scope !== "selected") ||
          (mode === "write" && duration !== "keep" && seconds === undefined) || !Array.isArray(channels) || channels.length > 100) {
        return new Response(null, { status: 400, headers: noStore });
      }
      if ((manageLibrary !== undefined && typeof manageLibrary !== "boolean") ||
          (manageLibrary === true && (mode !== "write" || scope !== "all"))) {
        return new Response(null, { status: 400, headers: noStore });
      }
      const notes = new NoteStore(env.DB, account.id);
      const selected = [...new Set(channels)];
      if (scope === "selected") {
        if (!selected.length || selected.some(id => typeof id !== "string" || !isID(id))) {
          return new Response(null, { status: 400, headers: noStore });
        }
        const allowed = await notes.list("channel", 100, "", { channelIds: selected, nonTrash: true, summaryOnly: true, mcpOnly: true });
        if (allowed.length !== selected.length) return new Response(null, { status: 400, headers: noStore });
      }
      const deadline = mode === "write" ? (duration === "keep" ? "keep" : Date.now() + seconds! * 1000) : null;
      const changed = await store.changeGrant(account.id, id, scope === "all" ? [allChannels] : selected, deadline, manageLibrary === true);
      return new Response(null, { status: changed ? 204 : deadline === "keep" ? 409 : 404, headers: noStore });
    }
    await store.revokeGrant(account.id, id);
    return new Response(null, { status: 204, headers: noStore });
  }

  return new Response(null, { status: 404, headers: noStore });
}

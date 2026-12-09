import { AuthStore } from "./auth-store.ts";
import { cookie, readCookie, redirect } from "./browser.ts";
import { noStore, publicOrigin, unauthenticated } from "./environment.ts";
import type { Env } from "./environment.ts";
import { exchangeGoogleCode, googleAuthorizationURL, startGoogleFlow } from "./google-auth.ts";
import type { GoogleFlow } from "./google-auth.ts";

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
    return Response.json({ account, grants }, { headers: noStore });
  }

  if (request.method === "POST" && ["/account/logout", "/account/revoke"].includes(url.pathname)) {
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
    let id;
    try {
      const payload = await request.json<{ id?: unknown }>();
      id = payload?.id;
    } catch {
      return new Response(null, { status: 400, headers: noStore });
    }
    if (typeof id !== "string" || !/^[0-9a-f-]{36}$/.test(id)) {
      return new Response(null, { status: 400, headers: noStore });
    }
    await store.revokeGrant(account.id, id);
    return new Response(null, { status: 204, headers: noStore });
  }

  return new Response(null, { status: 404, headers: noStore });
}

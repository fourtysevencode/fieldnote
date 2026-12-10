import { AuthorizationError, authorizationErrorRedirect } from "@cloudflare/workers-oauth-provider";
import type { AuthRequest, OAuthHelpers } from "@cloudflare/workers-oauth-provider";
import { allChannels, AuthStore } from "./auth-store.ts";
import type { Account, Grant } from "./auth-store.ts";
import { cookie, escapeHTML as html, readCookie, redirect } from "./browser.ts";
import { grantDuration, hostedMCPResources, mcpScope, mcpWriteScope, nativeRedirect, noStore, publicOrigin, syncScope, writeDuration } from "./environment.ts";
import type { Env } from "./environment.ts";
import { exchangeGoogleCode, googleAuthorizationURL, startGoogleFlow } from "./google-auth.ts";
import type { GoogleFlow } from "./google-auth.ts";
import { NoteStore } from "./store.ts";

export interface TokenProps {
  accountId: string;
  grantId?: string;
}

interface ShareApproval {
  account: Account;
  request: AuthRequest;
  ids: string[];
}

const approvalCookie = "__Host-fieldnote_share";
const approvalPurpose = "mcp-consent";
const consentLimit = 100;

function redirectDestination(auth: AuthRequest): string | null {
  if (auth.redirectUri === nativeRedirect) return "fieldnote:";
  const url = new URL(auth.redirectUri);
  if (url.protocol !== "https:" || !/^[a-z0-9.-]+$/.test(url.hostname) || url.username || url.password) return null;
  return url.origin;
}

function page(
  title: string, content: string, headers = new Headers(), status = 200, formDestinations: (string | null)[] = [],
): Response {
  headers.set("Cache-Control", "no-store");
  headers.set("Content-Type", "text/html; charset=utf-8");
  const formAction = ["'self'", ...formDestinations.filter(Boolean)].join(" ");
  headers.set("Content-Security-Policy", `default-src 'none'; style-src 'unsafe-inline'; form-action ${formAction}; frame-ancestors 'none'; base-uri 'none'`);
  headers.set("X-Frame-Options", "DENY");
  headers.set("X-Content-Type-Options", "nosniff");
  headers.set("Referrer-Policy", "strict-origin");
  return new Response(`<!doctype html><html lang="en"><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1"><title>${html(title)} · Fieldnote</title>
    <style>
    :root{color-scheme:dark;background:#14151a;color:#f4f2ed;font:16px/1.5 system-ui,sans-serif}
    main{max-width:35rem;margin:10vh auto;padding:1.5rem}
    p{color:#d2d0ce}form{margin-top:1.5rem}button{font:inherit;cursor:pointer;padding:.55rem .9rem;
    margin:.5rem .45rem .5rem 0;border-radius:.4rem;border:1px solid #aeadba;background:#30323c;color:#fff}
    button[value=allow]{background:#dcefb0;color:#14151a;border-color:#dcefb0}fieldset{margin:.75rem 0;
    border:1px solid #777787;padding:.75rem 1rem}label{display:block;overflow-wrap:anywhere;padding:.3rem 0}
    input{accent-color:#dcefb0}h1,p{overflow-wrap:anywhere}a{color:#dcefb0}
    </style><main><h1>${html(title)}</h1>${content}</main></html>`, { status, headers });
}

async function allowedScopes(auth: AuthRequest, env: Env, store: AuthStore): Promise<string[] | null> {
  const origin = publicOrigin(env.WORKER_ORIGIN);
  if (auth.codeChallengeMethod !== "S256" || !auth.codeChallenge) return null;
  if (auth.resource === `${origin}/api/v1`) {
    const native = await store.nativeClient();
    return native === auth.clientId && auth.redirectUri === nativeRedirect
      && auth.scope.length === 1 && auth.scope[0] === syncScope ? [syncScope] : null;
  }
  if (auth.resource && hostedMCPResources(origin, publicOrigin(env.FRONTEND_ORIGIN)).includes(auth.resource)
       && auth.redirectUri.startsWith("https://") && redirectDestination(auth)
       && auth.scope.every(scope => scope === mcpScope || scope === mcpWriteScope || scope === "offline_access")) {
    return auth.scope.includes("offline_access") ? [mcpScope, "offline_access"] : [mcpScope];
  }
  return null;
}

async function showApproval(
  env: Env, store: AuthStore, oauth: OAuthHelpers, input: Omit<ShareApproval, "ids">, headers: Headers,
  message?: string,
): Promise<Response> {
  const client = await oauth.describeConsent(input.request);
  const options = await new NoteStore(env.DB, input.account.id).labels(consentLimit);
  const state = await store.startFlow(approvalPurpose, { ...input, ids: options.map(option => option.id) });
  headers.append("Set-Cookie", cookie(approvalCookie, state, 600));
  const clientName = html(client.clientName);
  const domain = client.clientDomain ? ` (${html(client.clientDomain)})` : "";
  const label = html(input.account.email ?? input.account.name ?? "your Fieldnote account");
  const controls = options.map(option => `
    <label><input type="checkbox" value="${html(option.id)}" name="channel"> ${html(option.title)}</label>`).join("");
  const cap = options.length === consentLimit ? "<p>Showing up to 100 synced channels.</p>" : "";
  return page("Share channels", `
    <p>Signed in as ${label}.</p>
    <p>${clientName}${domain} can access synced Markdown for up to 30 days, including while your Mac is closed.
    You can revoke access from your Fieldnote account. The callback is ${html(client.redirectHost)}.</p>
    ${message ? `<p role="alert">${html(message)}</p>` : ""}
    <form method="post" action="/authorize/share">
      <input type="hidden" name="state" value="${state}">
      <label>Access <select name="access">
        <option value="write">Read and write</option><option value="read">Read only</option>
      </select></label>
      <label>Write access expires <select name="write_duration">
        <option value="connection">When this connection ends</option>
        <option value="day">After 24 hours</option><option value="hour">After one hour</option>
      </select></label>
      <label>Channels <select name="channel_scope">
        <option value="all">All channels, including future channels</option><option value="selected">Specific channels</option>
      </select></label>
      <label><input type="checkbox" name="manage_library" value="yes">
        Allow this app to create and manage servers and channels, including moving channels to and from Trash.
        Requires Read and write access to all channels.
      </label>
      <details><summary>Choose specific channels</summary>
        <fieldset><legend>Channels to share when Specific channels is selected</legend>
          ${controls || "<p>Sync a channel from the Mac to select it here.</p>"}
        </fieldset>${cap}
      </details>
      <button name="decision" value="allow">Grant access</button>
      <button name="decision" value="deny">Cancel</button>
    </form>`, headers, 200, [redirectDestination(input.request)]);
}

export async function authorize(request: Request, env: Env, oauth: OAuthHelpers, store: AuthStore): Promise<Response> {
  try {
    const url = new URL(request.url);
    const origin = publicOrigin(env.WORKER_ORIGIN);
    const callback = `${origin}/oauth/google/callback`;

    if (request.method === "GET" && url.pathname === "/authorize") {
      const auth = await oauth.parseAuthRequest(request);
      if (!await allowedScopes(auth, env, store)) {
        return redirect(authorizationErrorRedirect(auth, "invalid_scope"));
      }
      const client = await oauth.describeConsent(auth);
      const consent = await oauth.beginConsent(auth);
      const purpose = auth.resource?.endsWith("/api/v1")
        ? "Sign in to sync your notes from this Mac." : "Sign in to choose which synced channels to share.";
      const clientName = html(client.clientName);
      const domain = client.clientDomain ? ` · ${html(client.clientDomain)}` : "";
      return page("Connect to Fieldnote", `<p>${clientName}${domain}</p>
        <p>${purpose} The callback is ${html(client.redirectHost)}.</p>
        <form method="post" action="/authorize">
          <input type="hidden" name="handle" value="${html(consent.handle)}">
          <button name="decision" value="allow">Continue with Google</button>
          <button name="decision" value="deny">Cancel</button>
        </form>`, consent.headers, 200, ["https://accounts.google.com", redirectDestination(auth)]);
    }

    if (request.method === "POST" && url.pathname === "/authorize") {
      if (request.headers.get("Origin") !== origin) return new Response(null, { status: 403, headers: noStore });
      const form = await request.formData();
      const handle = String(form.get("handle") ?? "");
      if (form.get("decision") !== "allow") {
        const denied = await oauth.denyConsent(request, handle);
        return new Response(null, { status: 303, headers: denied.headers });
      }
      const approved = await oauth.approveConsent(request, handle);
      const flow = startGoogleFlow();
      const upstream = await oauth.beginUpstream(approved.request, { data: flow, headers: approved.headers });
      return redirect(await googleAuthorizationURL(env, flow, callback, upstream.state), upstream.headers);
    }

    if (request.method === "GET" && url.pathname === "/oauth/google/callback") {
      const upstream = await oauth.finishUpstream<GoogleFlow>(request);
      const code = url.searchParams.get("code");
      const scopes = await allowedScopes(upstream.request, env, store);
      if (!code || !upstream.data || !scopes || url.searchParams.has("error")) {
        return redirect(authorizationErrorRedirect(upstream.request, "access_denied"), upstream.headers);
      }
      const identity = await exchangeGoogleCode(env, upstream.data, callback, code);
      const account = await store.upsertAccount(identity.subject, identity.email, identity.name);
      if (!account) throw new Error("Account could not be created");
      if (scopes.includes(syncScope)) {
        const complete = await oauth.completeAuthorization({
          request: upstream.request, userId: account.id, scope: scopes,
          props: { accountId: account.id } satisfies TokenProps, metadata: {}, revokeExistingGrants: false,
        });
        return redirect(complete.redirectTo, upstream.headers);
      }
      return showApproval(env, store, oauth, { account, request: upstream.request }, upstream.headers);
    }

    if (request.method === "POST" && url.pathname === "/authorize/share") {
      if (request.headers.get("Origin") !== origin) return new Response(null, { status: 403, headers: noStore });
      const form = await request.formData();
      const token = readCookie(request, approvalCookie);
      const headers = new Headers({ "Set-Cookie": cookie(approvalCookie, "", 0) });
      const approval = token && form.get("state") === token && await store.finishFlow<ShareApproval>(approvalPurpose, token);
      if (!approval) return page("Sharing request expired", "<p>Reconnect Fieldnote in your client to try again.</p>", headers, 400);
      if (form.get("decision") !== "allow") {
        return redirect(authorizationErrorRedirect(approval.request, "access_denied"), headers);
      }
      const mode = form.get("channel_scope");
      const access = form.get("access");
      const duration = writeDuration(form.get("write_duration"));
      if ((mode !== "all" && mode !== "selected") || (access !== "write" && access !== "read") || (access === "write" && duration === undefined)) {
        return showApproval(env, store, oauth, approval, headers, "Choose a channel scope and access level.");
      }
      const manageLibrary = form.get("manage_library") === "yes";
      if (manageLibrary && (mode !== "all" || access !== "write")) {
        return showApproval(env, store, oauth, approval, headers, "Library management requires Read and write access to all channels.");
      }
      const selected = [...new Set(form.getAll("channel"))];
      if (mode === "selected" && (selected.length === 0 ||
          selected.some(id => typeof id !== "string" || !approval.ids.includes(id)))) {
        return showApproval(env, store, oauth, approval, headers, "Select at least one available channel.");
      }
      const scopes = await allowedScopes(approval.request, env, store);
      if (!scopes?.includes(mcpScope)) return redirect(authorizationErrorRedirect(approval.request, "invalid_scope"), headers);
      const client = await oauth.describeConsent(approval.request);
      const now = Date.now();
      const allowEdits = access === "write";
      if (allowEdits) scopes.push(mcpWriteScope);
      const grant: Grant = {
        id: crypto.randomUUID(), clientName: client.clientName,
        channels: mode === "all" ? [allChannels] : selected as string[],
        expiresAt: now + grantDuration * 1000,
        writeExpiresAt: allowEdits ? now + duration! * 1000 : null,
        manageLibrary,
      };
      await store.createGrant(approval.account.id, grant);
      try {
        const complete = await oauth.completeAuthorization({
          request: approval.request, userId: approval.account.id, scope: scopes,
          props: { accountId: approval.account.id, grantId: grant.id } satisfies TokenProps,
          metadata: {}, revokeExistingGrants: false,
        });
        return redirect(complete.redirectTo, headers);
      } catch (error) {
        await store.revokeGrant(approval.account.id, grant.id);
        throw error;
      }
    }

    return new Response(null, { status: 404, headers: noStore });
  } catch (error) {
    if (error instanceof AuthorizationError) {
      if (error.redirectUri) {
        return redirect(authorizationErrorRedirect({
          redirectUri: error.redirectUri, state: error.state, issuer: error.issuer,
        }, error.code, error.description));
      }
      return page("Connection unavailable", `<p>${html(error.description)}</p>`, new Headers(), 400);
    }
    return page("Connection unavailable", "<p>Reconnect Fieldnote from your client to try again.</p>", new Headers(), 503);
  }
}

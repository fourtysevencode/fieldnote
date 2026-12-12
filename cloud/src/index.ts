import { OAuthAuthorizationServer, OAuthError, OAuthResourceServer, insufficientScope } from "@cloudflare/workers-oauth-provider";
import { AuthStore, digest } from "./auth-store.ts";
import type { Grant } from "./auth-store.ts";
import { authorize } from "./authorization.ts";
import type { TokenProps } from "./authorization.ts";
import { dashboard } from "./dashboard.ts";
import { grantDuration, hostedMCPResources, mcpScope, mcpWriteScope, nativeRedirect, noStore, publicOrigin, syncScope } from "./environment.ts";
import type { Env } from "./environment.ts";
import { finishCalendarConnection, handleGoogleCalendar } from "./google-calendar.ts";
import { handleMCP } from "./mcp.ts";
import { NoteStore } from "./store.ts";
import { handleSync } from "./sync.ts";

export function buildAuthorizationServer(origin: string, frontend: string) {
  const mcpResources = hostedMCPResources(origin, frontend);
  return new OAuthAuthorizationServer<Env>({
    issuer: origin,
    resources: [`${origin}/api/v1`, ...mcpResources],
    defaultResource: `${origin}/mcp`,
    scopesSupported: [syncScope, mcpScope, mcpWriteScope, "offline_access"],
    accessTokenTTL: 15 * 60,
    refreshTokenTTL: grantDuration,
    clientIdMetadataDocumentEnabled: true,
    allowPrivateUseRedirectUris: true,
    async tokenExchangeCallback({ env, resource, props, userId }) {
      const token = props as TokenProps;
      const store = new AuthStore(env.DB);
      if (mcpResources.includes(resource) && (!token.grantId || !await store.grant(userId, token.grantId))) {
        throw new OAuthError("invalid_grant", { description: "This Fieldnote connection expired or was revoked." });
      }
    },
  });
}

const notFound = () => new Response(null, { status: 404, headers: noStore });
const metadataPath = "/.well-known/oauth-protected-resource/mcp";
const brandedPath = "/mcp/branded";
const brandedMetadataPath = "/mcp/branded/metadata";

async function validBootstrap(request: Request, env: Env): Promise<boolean> {
  const secret = env.NATIVE_BOOTSTRAP_TOKEN;
  const authorization = request.headers.get("Authorization") ?? "";
  if (!secret || secret.length < 32 || !authorization.startsWith("Bearer ")) return false;
  const [wanted, supplied] = await Promise.all([digest(secret), digest(authorization.slice(7))]);
  let difference = 0;
  for (let index = 0; index < wanted.length; index++) {
    difference |= wanted.charCodeAt(index) ^ supplied.charCodeAt(index);
  }
  return difference === 0;
}

export default {
  async fetch(request: Request, env: Env, context: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    try {
      const origin = publicOrigin(env.WORKER_ORIGIN);
      if (url.origin !== origin) return notFound();
      const frontend = publicOrigin(env.FRONTEND_ORIGIN);
      const auth = buildAuthorizationServer(origin, frontend);
      const store = new AuthStore(env.DB);

      if (url.pathname === "/health" && request.method === "GET") {
        return Response.json({ ok: true }, { headers: noStore });
      }
      if (url.pathname.startsWith("/account/")) return await dashboard(request, env, store);
      if (url.pathname === "/oauth/google/callback" && url.searchParams.get("state")?.startsWith("calendar.")) {
        return await finishCalendarConnection(request, env, store);
      }
      if (["/authorize", "/authorize/share", "/oauth/google/callback"].includes(url.pathname)) {
        return await authorize(request, env, auth.getOAuthApi(env), store);
      }
      if (url.pathname === "/internal/native-client" && request.method === "POST") {
        if (!await validBootstrap(request, env)) return notFound();
        let clientId = await store.nativeClient();
        if (!clientId) {
          const helpers = auth.getOAuthApi(env);
          const client = await helpers.createClient({
            clientName: "Fieldnote for macOS", redirectUris: [nativeRedirect], tokenEndpointAuthMethod: "none",
          });
          clientId = await store.registerNativeClient(client.clientId);
          if (client.clientId !== clientId) await helpers.deleteClient(client.clientId);
        }
        return Response.json({ clientId }, { headers: noStore });
      }

      const branded = frontend !== origin && [brandedPath, brandedMetadataPath].includes(url.pathname);
      if (url.pathname === "/mcp" || (branded && url.pathname === brandedPath)) {
        const source = request.headers.get("Origin");
        if (source && ![branded ? frontend : origin, "https://chatgpt.com", "https://chat.openai.com"].includes(source)) {
          return new Response(null, { status: 403, headers: noStore });
        }
      }
      if (branded || url.pathname === "/mcp" || [
        "/.well-known/oauth-protected-resource", metadataPath,
      ].includes(url.pathname)) {
        const resourceOrigin = branded ? frontend : origin;
        const resource = new OAuthResourceServer<Env, TokenProps & { grant: Grant }>({
          resourceMetadata: { resource: `${resourceOrigin}/mcp`, authorization_servers: [origin] },
          requiredScopes: [mcpScope],
          validateToken: () => async (audience, token) => {
            const validated = await auth.validateToken<TokenProps>(audience, token, env);
            const grantId = validated?.props.grantId;
            if (!validated || validated.userId !== validated.props.accountId || !grantId) return null;
            const grant = await store.grant(validated.userId, grantId);
            return grant ? { ...validated, props: { ...validated.props, grant } } : null;
          },
          handler: {
            async fetch(req, env, context) {
              if (!context.auth.scope.includes(mcpScope)) return insufficientScope(context.auth, [mcpScope]);
              return handleMCP(req, new NoteStore(env.DB, context.props.accountId), context.props.grant, context.auth.scope);
            },
          },
        });
        if (!branded) return await resource.fetch(request, env, context);

        // Vercel forwards /mcp here. Keep the public URL as the OAuth resource identity.
        const target = new URL(url.pathname === brandedPath ? "/mcp" : metadataPath, frontend);
        const result = await resource.fetch(new Request(target, request), env, context);
        const challenge = result.headers.get("WWW-Authenticate");
        if (!challenge) return result;
        // Vercel reserves /.well-known. MCP clients discover metadata from this challenge.
        const response = new Response(result.body, result);
        response.headers.set("WWW-Authenticate", challenge.replace(
          `${frontend}${metadataPath}`, `${origin}${brandedMetadataPath}`,
        ));
        return response;
      }
      if (url.pathname === "/api/v1" || url.pathname.startsWith("/api/v1/")
          || url.pathname === "/.well-known/oauth-protected-resource/api/v1") {
        const resource = new OAuthResourceServer<Env, TokenProps>({
          resourceMetadata: { resource: `${origin}/api/v1`, authorization_servers: [origin] },
          requiredScopes: [syncScope],
          validateToken: () => (audience, token) => auth.validateToken<TokenProps>(audience, token, env),
          handler: {
            async fetch(req, env, context) {
              if (!context.auth.scope.includes(syncScope)) return insufficientScope(context.auth, [syncScope]);
              const accountId = context.props.accountId;
              if (accountId !== context.auth.userId) return notFound();
              if (new URL(req.url).pathname.startsWith("/api/v1/google-calendar/")) {
                return handleGoogleCalendar(req, env, store, accountId);
              }
              if (new URL(req.url).pathname === "/api/v1/account" && req.method === "GET") {
                const account = await store.account(accountId);
                if (!account) return notFound();
                return Response.json({ id: account.id, label: account.email ?? account.name ?? "Fieldnote account" }, { headers: noStore });
              }
              return handleSync(req, new NoteStore(env.DB, accountId));
            },
          },
        });
        return await resource.fetch(request, env, context);
      }
      return await auth.fetch(request, env, context);
    } catch {
      return Response.json({ error: "Fieldnote is temporarily unavailable." }, { status: 503, headers: noStore });
    }
  },

  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    await new AuthStore(env.DB).cleanup();
  },
} satisfies ExportedHandler<Env>;

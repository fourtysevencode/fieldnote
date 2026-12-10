import worker, { buildAuthorizationServer } from "../src/index.ts";
import { AuthStore } from "../src/auth-store.ts";
import type { Env } from "../src/environment.ts";

export default {
  async fetch(request: Request, env: Env, context: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    const oauth = buildAuthorizationServer(env.WORKER_ORIGIN, env.FRONTEND_ORIGIN).getOAuthApi(env);
    if (request.method === "POST" && url.pathname === "/__test/client") {
      const { clientName, redirectUri } = await request.json<{ clientName: string; redirectUri: string }>();
      return Response.json(await oauth.createClient({ clientName, redirectUris: [redirectUri], tokenEndpointAuthMethod: "none" }));
    }
    if (request.method === "POST" && url.pathname === "/__test/share") {
      const { params, accountId, ids } = await request.json<{
        params: Record<string, string>; accountId: string; ids: string[];
      }>();
      const authorization = await oauth.parseAuthRequest(new Request(`${env.WORKER_ORIGIN}/authorize?${new URLSearchParams(params)}`));
      const store = new AuthStore(env.DB);
      const account = await store.account(accountId);
      return Response.json({ state: await store.startFlow("mcp-consent", { request: authorization, account, ids }) });
    }
    if (request.method === "POST" && url.pathname === "/__test/code") {
      const { params, userId, scope, grantId } = await request.json<{
        params: Record<string, string>; userId: string; scope: string[]; grantId?: string;
      }>();
      const authorization = await oauth.parseAuthRequest(new Request(`${env.WORKER_ORIGIN}/authorize?${new URLSearchParams(params)}`));
      return Response.json(await oauth.completeAuthorization({
        request: authorization, userId, scope, metadata: {}, props: { accountId: userId, grantId },
      }));
    }
    return worker.fetch(request, env, context);
  },
};

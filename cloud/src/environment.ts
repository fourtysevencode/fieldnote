export interface Env {
  DB: D1Database;
  OAUTH_KV: KVNamespace;
  WORKER_ORIGIN: string;
  FRONTEND_ORIGIN: string;
  GOOGLE_CLIENT_ID: string;
  GOOGLE_CLIENT_SECRET: string;
  GOOGLE_CALENDAR_KEY?: string;
  NATIVE_BOOTSTRAP_TOKEN?: string;
}

export function publicOrigin(value: string): string {
  const url = new URL(value);
  const local = url.protocol === "http:" && ["127.0.0.1", "localhost", "[::1]"].includes(url.hostname);
  if ((!local && url.protocol !== "https:") || url.href !== url.origin + "/") {
    throw new Error("Expected a public HTTPS origin");
  }
  return url.origin;
}

export function hostedMCPResources(origin: string, frontend: string): string[] {
  return origin === frontend ? [`${origin}/mcp`] : [`${origin}/mcp`, `${frontend}/mcp`];
}

export const nativeRedirect = "fieldnote:/oauth/callback";
export const syncScope = "sync";
export const mcpScope = "mcp:read";
export const mcpWriteScope = "mcp:write";
export const grantDuration = 30 * 24 * 60 * 60;
const writeDurations = { hour: 3600, day: 86400, connection: grantDuration };
export function writeDuration(value: unknown): number | undefined {
  return typeof value === "string" && Object.hasOwn(writeDurations, value)
    ? writeDurations[value as keyof typeof writeDurations] : undefined;
}
export const unauthenticated = () => new Response(null, { status: 401, headers: { "Cache-Control": "no-store" } });
export const noStore = { "Cache-Control": "no-store" };

import { createRemoteJWKSet, jwtVerify } from "jose";
import { digest, randomToken } from "./auth-store.ts";
import type { Env } from "./environment.ts";

export interface GoogleFlow {
  verifier: string;
  nonce: string;
}

const issuer = "https://accounts.google.com";
const keys = createRemoteJWKSet(new URL("https://www.googleapis.com/oauth2/v3/certs"));

export function startGoogleFlow(): GoogleFlow {
  return { verifier: randomToken(), nonce: randomToken() };
}

export async function googleAuthorizationURL(
  env: Env, flow: GoogleFlow, redirectUri: string, state: string,
): Promise<string> {
  if (!env.GOOGLE_CLIENT_ID || !env.GOOGLE_CLIENT_SECRET) throw new Error("Google sign-in is unavailable");
  const url = new URL("/o/oauth2/v2/auth", issuer);
  url.search = new URLSearchParams({
    client_id: env.GOOGLE_CLIENT_ID,
    redirect_uri: redirectUri,
    response_type: "code",
    scope: "openid email profile",
    code_challenge_method: "S256",
    code_challenge: await digest(flow.verifier),
    state,
    nonce: flow.nonce,
  }).toString();
  return url.href;
}

export async function exchangeGoogleCode(env: Env, flow: GoogleFlow, redirectUri: string, code: string) {
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: env.GOOGLE_CLIENT_ID,
      client_secret: env.GOOGLE_CLIENT_SECRET,
      redirect_uri: redirectUri,
      grant_type: "authorization_code",
      code_verifier: flow.verifier,
      code,
    }),
  });
  if (!response.ok) throw new Error("Google sign-in failed");
  const tokens: { id_token?: string } = await response.json();
  if (typeof tokens.id_token !== "string") throw new Error("Google identity was unavailable");
  const { payload } = await jwtVerify(tokens.id_token, keys, {
    issuer: [issuer, "accounts.google.com"],
    audience: env.GOOGLE_CLIENT_ID,
    algorithms: ["RS256"],
    requiredClaims: ["sub", "exp", "nonce"],
  });
  if (!payload.sub || payload.nonce !== flow.nonce) throw new Error("Google identity was invalid");
  return {
    subject: payload.sub,
    email: payload.email_verified === true && typeof payload.email === "string" ? payload.email : null,
    name: typeof payload.name === "string" ? payload.name : null,
  };
}

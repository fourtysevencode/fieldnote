export function cookie(name: string, token: string, maxAge: number): string {
  return `${name}=${token}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=${maxAge}`;
}

export function readCookie(request: Request, name: string): string {
  const entry = request.headers.get("Cookie")
    ?.split(";").map(part => part.trim()).find(part => part.startsWith(`${name}=`));
  const token = entry?.slice(name.length + 1) ?? "";
  return /^[A-Za-z0-9_-]{43}$/.test(token) ? token : "";
}

export function redirect(url: string, headers = new Headers()): Response {
  headers.set("Cache-Control", "no-store");
  headers.set("Referrer-Policy", "no-referrer");
  headers.set("Location", url);
  return new Response(null, { status: 303, headers });
}

export function escapeHTML(value: string): string {
  return value.replace(/[&<>"']/g, char => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  })[char]!);
}

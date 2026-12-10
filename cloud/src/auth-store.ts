export interface Account {
  id: string;
  email: string | null;
  name: string | null;
}

export const allChannels = "*";

export interface Grant {
  id: string;
  clientName: string;
  channels: string[];
  expiresAt: number;
  writeExpiresAt: number | null;
  manageLibrary?: boolean;
}

interface GrantRow {
  id: string;
  client_name: string;
  channel_ids: string;
  expires_at: number;
  write_expires_at: number | null;
  manage_library: number;
}

function grantFromRow(row: GrantRow): Grant {
  return {
    id: row.id,
    clientName: row.client_name,
    channels: JSON.parse(row.channel_ids) as string[],
    expiresAt: row.expires_at,
    writeExpiresAt: row.write_expires_at,
    manageLibrary: row.manage_library === 1,
  };
}

export function randomToken(): string {
  return encode(new Uint8Array(crypto.getRandomValues(new Uint8Array(32))));
}

function encode(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

export async function digest(value: string): Promise<string> {
  return encode(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
}

export class AuthStore {
  readonly db: D1Database;

  constructor(db: D1Database) {
    this.db = db;
  }

  upsertAccount(subject: string, email: string | null, name: string | null): Promise<Account | null> {
    return this.db.prepare(`
      INSERT INTO auth_accounts (id, google_subject, email, name) VALUES (?, ?, ?, ?)
      ON CONFLICT (google_subject) DO UPDATE SET email = excluded.email, name = excluded.name
      RETURNING id, email, name
    `).bind(crypto.randomUUID(), subject, email, name).first<Account>();
  }

  account(id: string): Promise<Account | null> {
    return this.db.prepare("SELECT id, email, name FROM auth_accounts WHERE id = ?").bind(id).first<Account>();
  }

  async startFlow(purpose: string, payload: unknown): Promise<string> {
    const token = randomToken();
    await this.db.prepare("INSERT INTO auth_browser_flows VALUES (?, ?, ?, ?)").bind(
      await digest(token), purpose, JSON.stringify(payload), Date.now() + 10 * 60 * 1000,
    ).run();
    return token;
  }

  async finishFlow<T>(purpose: string, token: string): Promise<T | null> {
    const payload = await this.db.prepare(`
      DELETE FROM auth_browser_flows WHERE token_hash = ? AND purpose = ? AND expires_at > ?
      RETURNING payload
    `).bind(await digest(token), purpose, Date.now()).first<string>("payload");
    return payload === null ? null : JSON.parse(payload) as T;
  }

  async createSession(accountId: string, duration: number): Promise<string> {
    const token = randomToken();
    await this.db.prepare("INSERT INTO auth_browser_sessions VALUES (?, ?, ?)").bind(
      await digest(token), accountId, Date.now() + duration * 1000,
    ).run();
    return token;
  }

  async session(token: string): Promise<Account | null> {
    return this.db.prepare(`
      SELECT a.id, a.email, a.name FROM auth_browser_sessions s
      JOIN auth_accounts a ON a.id = s.account_id
      WHERE s.token_hash = ? AND s.expires_at > ?
    `).bind(await digest(token), Date.now()).first<Account>();
  }

  async endSession(token: string): Promise<void> {
    await this.db.prepare("DELETE FROM auth_browser_sessions WHERE token_hash = ?").bind(await digest(token)).run();
  }

  async createGrant(accountId: string, grant: Grant): Promise<void> {
    await this.db.prepare(`
      INSERT INTO auth_mcp_grants (id, account_id, client_name, channel_ids, expires_at, write_expires_at, manage_library)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    `).bind(grant.id, accountId, grant.clientName, JSON.stringify(grant.channels), grant.expiresAt, grant.writeExpiresAt, grant.manageLibrary ? 1 : 0).run();
  }

  async grants(accountId: string): Promise<Grant[]> {
    const rows = await this.db.prepare(`
      SELECT id, client_name, channel_ids, expires_at, write_expires_at, manage_library FROM auth_mcp_grants
      WHERE account_id = ? AND expires_at > ? ORDER BY expires_at DESC
    `).bind(accountId, Date.now()).all<GrantRow>();
    return rows.results.map(grantFromRow);
  }

  async grant(accountId: string, id: string): Promise<Grant | null> {
    const row = await this.db.prepare(`
      SELECT id, client_name, channel_ids, expires_at, write_expires_at, manage_library FROM auth_mcp_grants
      WHERE account_id = ? AND id = ? AND expires_at > ?
    `).bind(accountId, id, Date.now()).first<GrantRow>();
    return row ? grantFromRow(row) : null;
  }

  async changeGrant(
    accountId: string, id: string, channels: string[], writeExpiresAt: number | "keep" | null, manageLibrary: boolean,
  ): Promise<boolean> {
    const now = Date.now();
    const updated = await this.db.prepare(`
      UPDATE auth_mcp_grants SET channel_ids = ?1,
        write_expires_at = CASE WHEN ?2 = 'keep' THEN write_expires_at ELSE min(?2, expires_at) END,
        manage_library = ?6
      WHERE account_id = ?3 AND id = ?4 AND expires_at > ?5
        AND (?2 IS NOT 'keep' OR write_expires_at > ?5)
      RETURNING id
    `).bind(JSON.stringify(channels), writeExpiresAt, accountId, id, now, manageLibrary ? 1 : 0).first<string>("id");
    return updated !== null;
  }

  async revokeGrant(accountId: string, id: string): Promise<void> {
    await this.db.prepare("DELETE FROM auth_mcp_grants WHERE account_id = ? AND id = ?").bind(accountId, id).run();
  }

  nativeClient(): Promise<string | null> {
    return this.db.prepare("SELECT client_id FROM auth_native_client WHERE slot = 1").first<string>("client_id");
  }

  async registerNativeClient(id: string): Promise<string | null> {
    await this.db.prepare("INSERT INTO auth_native_client VALUES (1, ?) ON CONFLICT (slot) DO NOTHING").bind(id).run();
    return this.nativeClient();
  }

  async cleanup(): Promise<void> {
    const now = Date.now();
    await this.db.batch([
      this.db.prepare("DELETE FROM auth_browser_flows WHERE expires_at <= ?").bind(now),
      this.db.prepare("DELETE FROM auth_browser_sessions WHERE expires_at <= ?").bind(now),
      this.db.prepare("DELETE FROM auth_mcp_grants WHERE expires_at <= ?").bind(now),
    ]);
  }
}

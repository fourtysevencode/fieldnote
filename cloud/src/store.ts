import { calculateMutation, invalid, parseMutation, SyncError } from "./sync-model.ts";
import type { Kind, MutationResult, SyncChange, SyncDelta, SyncMutation, SyncRecord } from "./sync-model.ts";

interface RecordRow {
  sequence: number;
  record_id: string;
  kind: Kind;
  revision: number;
  payload: string | null;
}

interface ChangeRow extends Omit<RecordRow, "payload"> {
  delta: string;
}

interface ReceiptRow {
  request_hash: string | null;
  authorized: number;
  applied_sequence: number | null;
  applied_revision: number | null;
  applied_delta: string | null;
  conflict_sequence: number | null;
  conflict_revision: number | null;
  conflict_payload: string | null;
  current_sequence: number | null;
  current_revision: number | null;
  current_payload: string | null;
  floor: number;
}

interface ListOptions {
  nonTrash?: boolean;
  channelIds?: string[];
  folderID?: string | null;
  query?: string;
  summaryOnly?: boolean;
  mcpOnly?: boolean;
  journalDay?: string;
  offset?: number;
}

const pageSize = 10;
const encoder = new TextEncoder();
export class SyncHistoryExpired extends Error {}

function record<K extends Kind>(row: RecordRow): SyncRecord<K> {
  return {
    sequence: row.sequence,
    id: row.record_id,
    kind: row.kind as K,
    revision: row.revision,
    value: row.payload === null ? null : JSON.parse(row.payload),
  };
}

function event(row: ChangeRow): SyncChange {
  return {
    sequence: row.sequence,
    id: row.record_id,
    kind: row.kind,
    revision: row.revision,
    ...JSON.parse(row.delta) as SyncDelta,
  };
}

async function requestHash(value: unknown): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(JSON.stringify(value)));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function activeWriteGrant(parameter: "?5" | "?6" | "?8", management: boolean): string {
  const scope = management
    ? "allowed.value = '*' AND grant.manage_library = 1"
    : "(allowed.value = '*' OR lower(allowed.value) = ?4)";
  return `EXISTS (
    SELECT 1 FROM auth_mcp_grants AS grant, json_each(grant.channel_ids) AS allowed
    WHERE grant.account_id = ?1 AND grant.id = ${parameter}
      AND grant.expires_at > unixepoch('subsec') * 1000
      AND grant.write_expires_at > unixepoch('subsec') * 1000
      AND ${scope}
  )`;
}

// Apply before search and pagination, including when a grant covers all future channels.
const visibleToMCP = "(json_extract(payload, '$.journalDay') IS NULL OR json_extract(payload, '$.journalMCP') = 1)";

function writeTarget(mutation: SyncMutation, destination: "?6" | "?7" | "?9"): string {
  const trashState = mutation.fields?.trashed === false ? 1 : 0;
  const record = mutation.baseRevision === 0 ? "1" : `EXISTS (
    SELECT 1 FROM sync_records WHERE account_id = ?1 AND kind = ?3 AND id = ?4
      AND payload IS NOT NULL
      ${mutation.kind === "channel" ? `AND json_extract(payload, '$.trashed') = ${trashState} AND ${visibleToMCP}` : ""}
  )`;
  const emptyServer = mutation.deleted ? ` AND NOT EXISTS (
    SELECT 1 FROM sync_records WHERE account_id = ?1 AND kind = 'channel' AND payload IS NOT NULL
      AND json_extract(payload, '$.folderID') = ?4
  )` : "";
  const journal = mutation.fields?.journalDay !== undefined;
  return `${record}${emptyServer} AND (${journal ? "0" : `${destination} IS NULL`} OR EXISTS (
    SELECT 1 FROM sync_records WHERE account_id = ?1 AND kind = 'server' AND id = ${destination} AND payload IS NOT NULL
      ${journal ? "AND json_extract(payload, '$.journalMCPCreation') = 1" : ""}
  ))`;
}

export class NoteStore {
  private readonly db: D1Database;
  private readonly accountId: string;

  constructor(db: D1Database, accountId: string) {
    this.db = db;
    this.accountId = accountId;
  }

  async get<K extends Kind>(kind: K, id: string): Promise<SyncRecord<K> | null> {
    const row = await this.db.prepare(`
      SELECT sequence, id AS record_id, kind, revision, payload
      FROM sync_records WHERE account_id = ?1 AND kind = ?2 AND id = ?3
    `).bind(this.accountId, kind, id.toLowerCase()).first<RecordRow>();
    return row ? record(row) : null;
  }

  async list<K extends Kind>(kind: K, limit = 20, afterId = "", options: ListOptions = {}): Promise<SyncRecord<K>[]> {
    const channelIds = options.channelIds?.map((id) => id.toLowerCase());
    const terms = options.query?.trim().split(/\s+/).filter(Boolean) ?? [];
    const { results } = await this.db.prepare(`
      SELECT sequence, id AS record_id, kind, revision,
        CASE WHEN ?8 = 1 AND kind = 'channel'
          THEN json_set(payload, '$.body', substr(json_extract(payload, '$.body'), 1, 500))
          ELSE payload END AS payload
      FROM sync_records
      WHERE account_id = ?1 AND kind = ?2 AND id > ?3 AND payload IS NOT NULL
        AND (?12 = 0 OR ${visibleToMCP})
        AND (?13 IS NULL OR json_extract(payload, '$.journalDay') = ?13)
        AND (?4 = 0 OR json_extract(payload, '$.trashed') = 0)
        AND (?5 IS NULL OR id IN (SELECT value FROM json_each(?5)))
        AND (?9 = 0 OR json_extract(payload, '$.folderID') IS ?10)
        AND NOT EXISTS (
          SELECT 1 FROM json_each(?6) AS term
          WHERE instr(lower(coalesce(json_extract(payload, '$.title'), '')), lower(term.value)) = 0
            AND instr(lower(coalesce(json_extract(payload, '$.body'), '')), lower(term.value)) = 0
            AND NOT EXISTS (
              SELECT 1 FROM json_each(payload, '$.tags') AS tag
              WHERE instr(lower(tag.value), lower(term.value)) > 0
            )
        )
      ORDER BY id LIMIT ?7 OFFSET ?11
    `).bind(this.accountId, kind, afterId.toLowerCase(), options.nonTrash ? 1 : 0,
      channelIds ? JSON.stringify(channelIds) : null, JSON.stringify(terms),
      Math.max(1, Math.min(101, limit)), options.summaryOnly ? 1 : 0,
      options.folderID === undefined ? 0 : 1, options.folderID?.toLowerCase() ?? null,
      options.offset ?? 0, options.mcpOnly ? 1 : 0, options.journalDay ?? null).all<RecordRow>();
    return results.map((row) => record(row));
  }

  async labels(limit = 100, afterId = ""): Promise<{ id: string; title: string }[]> {
    const { results } = await this.db.prepare(`
      SELECT id, json_extract(payload, '$.title') AS title
      FROM sync_records
      WHERE account_id = ?1 AND kind = 'channel' AND id > ?2
        AND payload IS NOT NULL AND json_extract(payload, '$.trashed') = 0 AND ${visibleToMCP}
      ORDER BY id LIMIT ?3
    `).bind(this.accountId, afterId.toLowerCase(),
      Math.max(1, Math.min(100, limit))).all<{ id: string; title: string }>();
    return results;
  }

  async changes(cursor: number): Promise<{ cursor: number; hasMore: boolean; changes: SyncChange[] }> {
    const { results } = await this.db.prepare(`
      SELECT floor, sequence, record_id, kind, revision, delta
      FROM (SELECT coalesce((SELECT floor FROM sync_retention WHERE account_id = ?1), 0) AS floor)
      LEFT JOIN sync_changes ON account_id = ?1 AND sequence > ?2 AND ?2 >= floor
      ORDER BY sequence LIMIT ?3
    `).bind(this.accountId, cursor, pageSize + 1).all<ChangeRow & { floor: number }>();
    if (results[0] && cursor < results[0].floor) throw new SyncHistoryExpired();
    const rows = results.filter((row) => row.sequence !== null);
    const changes = rows.slice(0, pageSize).map(event);
    return { cursor: changes.at(-1)?.sequence ?? cursor, hasMore: rows.length > pageSize, changes };
  }

  async snapshot(after: string, cursor?: number): Promise<{
    cursor: number; nextAfter: string | null; records: SyncRecord[];
  }> {
    // Save the high-water mark before listing. Replaying after it picks up intervening writes.
    // A record newer than the high-water mark can already be present and must not be replayed twice.
    const highWater = cursor ?? await this.db.prepare(`
      SELECT COALESCE(MAX(sequence), 0) AS cursor FROM sync_changes WHERE account_id = ?
    `).bind(this.accountId).first<number>("cursor") ?? 0;
    const [kind = "", id = ""] = after.split(":");
    const { results } = await this.db.prepare(`
      SELECT sequence, id AS record_id, kind, revision, payload
      FROM sync_records
      WHERE account_id = ?1
        AND (kind, id) > (?2, ?3)
      ORDER BY kind, id LIMIT ?4
    `).bind(this.accountId, kind, id, pageSize + 1).all<RecordRow>();
    const records = results.slice(0, pageSize).map((row) => record(row));
    const last = records.at(-1);
    const nextAfter = results.length > pageSize && last ? `${last.kind}:${last.id}` : null;
    return { cursor: highWater, nextAfter, records };
  }

  async apply(input: unknown, guard?: { grantId: string }): Promise<MutationResult> {
    try {
      const mutation = parseMutation(input);
      const { mutationId, kind, id, baseRevision } = mutation;
      if (guard && ((mutation.deleted && (kind !== "server" || baseRevision === 0)) ||
                    (baseRevision === 0 && mutation.fields?.trashed === true))) {
        throw new SyncError("This change is outside the MCP edit permission.");
      }
      if (guard && (mutation.fields?.journalMCPCreation !== undefined ||
          (baseRevision !== 0 && Object.keys(mutation.fields ?? {}).some(field => field.startsWith("journal"))))) {
        throw new SyncError("MCP cannot change journal permissions or dates.");
      }
      const management = kind === "server" || baseRevision === 0 ||
        Object.keys(mutation.fields ?? {}).some(field => field !== "body" && field !== "updated");
      const folderID = mutation.fields?.folderID;
      const writeBindings = guard ? [guard.grantId, typeof folderID === "string" ? folderID.toLowerCase() : null] : [];
      const existing = await this.get(kind, id);
      const next = calculateMutation(mutation, existing);
      const delta = next ? JSON.stringify(next.delta) : null;
      if (delta && encoder.encode(delta).length > 1536 * 1024) {
        throw new SyncError("The encoded change is too large to sync.");
      }
      const digest = await requestHash(mutation);

      // D1 batches commit atomically. Recheck the base inside the transaction so a competing
      // device or MCP write cannot invalidate the snapshot used to construct the patch.
      const batch = await this.db.batch<ReceiptRow>([
        this.db.prepare(`
          INSERT INTO sync_changes (account_id, sequence, mutation_id, kind, record_id, revision, delta, deleted)
          SELECT ?1, COALESCE((SELECT MAX(sequence) FROM sync_changes WHERE account_id = ?1), 0) + 1,
            ?2, ?3, ?4, ?5 + 1, ?6, ?7
          WHERE ?6 IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM sync_receipts WHERE account_id = ?1 AND mutation_id = ?2)
            AND COALESCE((SELECT revision FROM sync_records WHERE account_id = ?1 AND kind = ?3 AND id = ?4), 0) = ?5
            AND (${guard ? `${activeWriteGrant("?8", management)} AND ${writeTarget(mutation, "?9")}` : "1"})
        `).bind(this.accountId, mutationId, kind, id, baseRevision, delta, mutation.deleted ? 1 : 0,
          ...writeBindings),
        this.db.prepare(`
          INSERT INTO sync_records (account_id, kind, id, sequence, revision, payload)
          SELECT account_id, kind, record_id, sequence, revision, ?3
          FROM sync_changes WHERE account_id = ?1 AND mutation_id = ?2
            AND NOT EXISTS (SELECT 1 FROM sync_receipts WHERE account_id = ?1 AND mutation_id = ?2)
          ON CONFLICT (account_id, kind, id) DO UPDATE SET
            sequence = excluded.sequence, revision = excluded.revision, payload = excluded.payload
        `).bind(this.accountId, mutationId, next?.payload ?? null),
        this.db.prepare(`
          INSERT OR IGNORE INTO sync_receipts (account_id, mutation_id, request_hash, applied_sequence,
            conflict_sequence, conflict_revision, conflict_payload)
          SELECT ?1, ?2, ?5, change.sequence,
            CASE WHEN change.sequence IS NULL THEN current.sequence END,
            CASE WHEN change.sequence IS NULL THEN current.revision END,
            CASE WHEN change.sequence IS NULL THEN current.payload END
          FROM (SELECT 1)
          LEFT JOIN sync_changes AS change ON change.account_id = ?1 AND change.mutation_id = ?2
          LEFT JOIN sync_records AS current ON current.account_id = ?1 AND current.kind = ?3 AND current.id = ?4
          WHERE change.sequence IS NOT NULL OR (${guard ? `${activeWriteGrant("?6", management)} AND ${writeTarget(mutation, "?7")}` : "1"})
        `).bind(this.accountId, mutationId, kind, id, digest, ...writeBindings),
        this.db.prepare(`
          SELECT receipt.request_hash, receipt.applied_sequence, change.revision AS applied_revision,
            change.delta AS applied_delta, receipt.conflict_sequence, receipt.conflict_revision, receipt.conflict_payload,
            current.sequence AS current_sequence, current.revision AS current_revision, current.payload AS current_payload,
            coalesce(retention.floor, 0) AS floor, (${guard ? `${activeWriteGrant("?5", management)}
              AND (receipt.applied_sequence IS NOT NULL OR (${writeTarget(mutation, "?6")}))` : "1"}) AS authorized
          FROM (SELECT 1)
          LEFT JOIN sync_receipts AS receipt ON receipt.account_id = ?1 AND receipt.mutation_id = ?2
          LEFT JOIN sync_changes AS change ON change.account_id = receipt.account_id
            AND change.sequence = receipt.applied_sequence
          LEFT JOIN sync_records AS current ON current.account_id = ?1 AND current.kind = ?3 AND current.id = ?4
          LEFT JOIN sync_retention AS retention ON retention.account_id = ?1
        `).bind(this.accountId, mutationId, kind, id, ...writeBindings),
      ]);

      const receipt = batch[3]?.results[0];
      if (!receipt) throw new Error("Sync receipt missing after commit.");
      if (!receipt.authorized) throw new SyncError("The current MCP grant does not authorize this change or its destination.");
      if (receipt.request_hash === null) throw new Error("Sync receipt missing after commit.");
      if (receipt.request_hash !== digest) throw new SyncError("Mutation UUID already used with another payload.");

      if (receipt.applied_sequence !== null && receipt.applied_revision !== null && receipt.applied_delta !== null) {
        return { mutationId, status: "applied", change: event({
          sequence: receipt.applied_sequence, record_id: id, kind, revision: receipt.applied_revision,
          delta: receipt.applied_delta,
        }) };
      }

      // The receipt still prevents duplicate effects after its historical payload expires.
      // Send the latest canonical record so the client can resume from a known base.
      const current = receipt.current_sequence === null || receipt.current_revision === null ? null : record({
        sequence: receipt.current_sequence,
        record_id: id,
        kind,
        revision: receipt.current_revision,
        payload: receipt.current_payload,
      });
      if (receipt.applied_sequence !== null) {
        if (!current) throw new Error("Compacted sync record is missing.");
        return { mutationId, status: "applied", change: current };
      }
      const compacted = receipt.conflict_sequence !== null && receipt.conflict_sequence <= receipt.floor;
      if (compacted) return { mutationId, status: "conflict", change: current };
      return { mutationId, status: "conflict", change: receipt.conflict_revision === null ||
        receipt.conflict_sequence === null ? null : record({
        sequence: receipt.conflict_sequence,
        record_id: id,
        kind,
        revision: receipt.conflict_revision,
        payload: receipt.conflict_payload,
      }) };
    } catch (error) {
      if (error instanceof SyncError) return invalid(input, error.message);
      throw error;
    }
  }
}

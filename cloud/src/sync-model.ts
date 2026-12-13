export type Kind = "channel" | "server";

export interface ChannelValue {
  title: string;
  body: string;
  folderID: string | null;
  tags: string[];
  pinned: boolean;
  trashed: boolean;
  created: string;
  updated: string;
  journalDay?: string;
  journalZone?: string;
  journalProject?: string | null;
  journalMCP?: boolean;
}

export interface ServerValue {
  name: string;
  color: number;
  icon: string | null;
  journalMCPCreation?: boolean;
}

export interface RecordValue {
  channel: ChannelValue;
  server: ServerValue;
}

interface ChangeHeader<K extends Kind = Kind> {
  sequence: number;
  id: string;
  kind: K;
  revision: number;
}

export interface SyncRecord<K extends Kind = Kind> extends ChangeHeader<K> {
  value: RecordValue[K] | null;
}

export interface BodyPatch {
  start: number;
  deleteCount: number;
  insert: string;
}

export interface SyncMutation {
  mutationId: string;
  kind: Kind;
  id: string;
  baseRevision: number;
  fields?: Record<string, unknown>;
  bodyPatch?: BodyPatch;
  deleted?: boolean;
}

export interface SyncDelta {
  baseRevision: number;
  value?: ChannelValue | ServerValue | null;
  fields?: Record<string, unknown>;
  bodyPatch?: BodyPatch;
  deleted?: boolean;
}

export type SyncChange = ChangeHeader & SyncDelta;

export type MutationResult =
  | { mutationId: string; status: "applied"; change: SyncChange | SyncRecord }
  | { mutationId: string; status: "conflict"; change: SyncRecord | null }
  | { mutationId: string; status: "invalid"; change: null; message: string };

export class SyncError extends Error {}

export const markdownLimit = 768 * 1024;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const schemaDate = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z$/;
const schemaID = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

export function isID(value: unknown): value is string {
  return typeof value === "string" && schemaID.test(value);
}

export function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isCount(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function checkedString(value: unknown, label: string, maxBytes: number): string {
  if (typeof value !== "string" || !value.isWellFormed() || encoder.encode(value).length > maxBytes) {
    throw new SyncError(`Invalid ${label}.`);
  }
  return value;
}

function checkedBoolean(value: unknown, label: string): boolean {
  if (typeof value !== "boolean") throw new SyncError(`Invalid ${label}.`);
  return value;
}

function checkedDate(value: unknown, label: string): string {
  if (typeof value !== "string" || !schemaDate.test(value) || !Number.isFinite(Date.parse(value))) {
    throw new SyncError(`Invalid ${label}.`);
  }
  const canonical = new Date(value).toISOString();
  if (value !== canonical && value !== canonical.replace(".000Z", "Z")) {
    throw new SyncError(`Invalid ${label}.`);
  }
  return value;
}

function checkedJournal(fields: Record<string, unknown>): Partial<ChannelValue> {
  const { journalDay, journalZone, journalProject, journalMCP } = fields;
  if ([journalDay, journalZone, journalProject, journalMCP].every(value => value === undefined)) return {};
  if (typeof journalDay !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(journalDay)) throw new SyncError("Invalid journal day.");
  checkedDate(journalDay + "T00:00:00Z", "journal day");
  if (journalProject !== null && !isID(journalProject)) throw new SyncError("Invalid journal project.");
  return {
    journalDay, journalZone: checkedString(journalZone, "journal time zone", 128),
    journalProject: journalProject?.toLowerCase() ?? null,
    journalMCP: checkedBoolean(journalMCP, "journal permission"),
  };
}

function checkedChannel(fields: Record<string, unknown>): ChannelValue {
  const { folderID, tags } = fields;
  if (folderID !== null && !isID(folderID)) throw new SyncError("Invalid folderID.");
  if (!Array.isArray(tags) || tags.length > 100) throw new SyncError("Invalid tags.");
  return {
    title: checkedString(fields.title, "title", 1024),
    body: checkedString(fields.body, "body", markdownLimit),
    folderID: folderID === null ? null : folderID.toLowerCase(),
    tags: tags.map((tag) => checkedString(tag, "tag", 256)),
    pinned: checkedBoolean(fields.pinned, "pinned"),
    trashed: checkedBoolean(fields.trashed, "trashed"),
    created: checkedDate(fields.created, "created"),
    updated: checkedDate(fields.updated, "updated"),
    ...checkedJournal(fields),
  };
}

function checkedServer(fields: Record<string, unknown>): ServerValue {
  if (typeof fields.color !== "number" || !Number.isSafeInteger(fields.color)) {
    throw new SyncError("Invalid color.");
  }
  return {
    name: checkedString(fields.name, "name", 1024),
    color: fields.color,
    ...(fields.journalMCPCreation !== undefined && {
      journalMCPCreation: checkedBoolean(fields.journalMCPCreation, "journal creation permission"),
    }),
    icon: fields.icon === null ? null : checkedString(fields.icon, "icon", 128),
  };
}

export function parseMutation(input: unknown): SyncMutation {
  if (!isObject(input) || !isID(input.mutationId) || !isID(input.id) ||
      (input.kind !== "channel" && input.kind !== "server") || !isCount(input.baseRevision) ||
      input.baseRevision === Number.MAX_SAFE_INTEGER) {
    throw new SyncError("Expected a mutation UUID, record UUID, kind and base revision.");
  }

  const { fields, bodyPatch, deleted } = input;
  if (fields !== undefined && !isObject(fields)) throw new SyncError("Invalid fields.");
  if (deleted !== undefined && typeof deleted !== "boolean") throw new SyncError("Invalid deletion.");
  if (deleted && (fields || bodyPatch !== undefined || input.baseRevision === 0)) {
    throw new SyncError("A deletion only accepts an existing base revision.");
  }
  if (bodyPatch !== undefined && (!isObject(bodyPatch) || !isCount(bodyPatch.start) ||
      !isCount(bodyPatch.deleteCount) || input.kind !== "channel" || input.baseRevision === 0)) {
    throw new SyncError("Invalid Markdown patch.");
  }

  const allowed = input.kind === "channel"
    ? ["title", "body", "folderID", "tags", "pinned", "trashed", "created", "updated",
      "journalDay", "journalZone", "journalProject", "journalMCP"]
    : ["name", "color", "icon", "journalMCPCreation"];
  const sorted = Object.entries(fields ?? {}).sort(([left], [right]) => left.localeCompare(right));
  for (const [key] of sorted) {
    if (!allowed.includes(key) || (input.baseRevision !== 0 && key === "created") ||
        (key === "body" && bodyPatch !== undefined)) {
      throw new SyncError(`Field ${key} cannot be set in this mutation.`);
    }
  }

  if (!deleted && bodyPatch === undefined && sorted.length === 0) {
    throw new SyncError("Expected updated fields or a Markdown patch.");
  }

  return {
    mutationId: input.mutationId.toLowerCase(),
    id: input.id.toLowerCase(),
    kind: input.kind,
    baseRevision: input.baseRevision,
    ...(sorted.length ? { fields: Object.fromEntries(sorted) } : {}),
    ...(deleted ? { deleted } : {}),
    ...(bodyPatch && {
      bodyPatch: {
        start: bodyPatch.start as number,
        deleteCount: bodyPatch.deleteCount as number,
        insert: checkedString(bodyPatch.insert, "Markdown patch", markdownLimit),
      },
    }),
  };
}

function applyPatch(body: string, patch: BodyPatch): string {
  const bytes = encoder.encode(body);
  const end = patch.start + patch.deleteCount;
  if (patch.start > bytes.length || end > bytes.length) {
    throw new SyncError("Markdown patch is outside the base document.");
  }
  try {
    return decoder.decode(bytes.subarray(0, patch.start)) + patch.insert + decoder.decode(bytes.subarray(end));
  } catch {
    throw new SyncError("Markdown patch must start and end on UTF-8 boundaries.");
  }
}

export function calculateMutation(mutation: SyncMutation, existing: SyncRecord | null):
  { delta: SyncDelta; payload: string | null } | null {
  const { baseRevision, bodyPatch, deleted, fields, kind } = mutation;
  if ((existing?.revision ?? 0) !== baseRevision || existing?.value === null) return null;
  if (deleted) return { delta: { baseRevision, deleted, value: null }, payload: null };

  const draft: Record<string, unknown> = { ...existing?.value, ...fields };
  if (bodyPatch) draft.body = applyPatch((existing?.value as ChannelValue).body, bodyPatch);
  const value = kind === "channel" ? checkedChannel(draft) : checkedServer(draft);
  const payload = JSON.stringify(value);
  if (encoder.encode(payload).length > 1536 * 1024) {
    throw new SyncError("The encoded record is too large to sync.");
  }
  if (baseRevision === 0) return { delta: { baseRevision, value }, payload };

  // Use the validated representation for values such as UUIDs in the delta.
  const canonical = Object.fromEntries(Object.keys(fields ?? {}).map((key) => [key, Reflect.get(value, key)]));
  return {
    payload,
    delta: {
      baseRevision,
      ...(fields && { fields: canonical }),
      ...(bodyPatch && { bodyPatch }),
    },
  };
}

export function invalid(input: unknown, message: string): MutationResult {
  const mutationId = isObject(input) && isID(input.mutationId) ? input.mutationId.toLowerCase() : "";
  return { mutationId, status: "invalid", change: null, message };
}

import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import {
  CallToolRequestSchema, ListResourceTemplatesRequestSchema, ListResourcesRequestSchema,
  ListToolsRequestSchema, ReadResourceRequestSchema,
} from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { allChannels } from "./auth-store.ts";
import type { Grant } from "./auth-store.ts";
import { mcpScope, noStore } from "./environment.ts";
import type { NoteStore } from "./store.ts";
import { isID } from "./sync-model.ts";
import type { SyncMutation, SyncRecord } from "./sync-model.ts";

const base = "fieldnote://channels/";
const requestLimit = 128 * 1024;
const characterLimit = 16_000;
const pageLimit = 100;
const encoder = new TextEncoder();
const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });

const recordID = z.string().refine(isID);
const serverID = z.union([z.literal(""), recordID]);
const expectedRevision = z.string().regex(/^[1-9][0-9]{0,15}$/)
  .refine(value => Number(value) < Number.MAX_SAFE_INTEGER);
const singleLine = z.string().trim().min(1).max(1024).regex(/^[^\r\n\u0085\u2028\u2029]+$/u);
const channelTitle = singleLine.refine(value => value.replace(/^#+\s*/, "").trim().length > 0)
  .describe("Channel title on one line. A leading # is optional. Spaces become hyphens.");
const tags = z.array(z.string().trim().min(1).max(128).regex(/^[^,\r\n\u0085\u2028\u2029]+$/u)).max(32);
const icons = [
  "folder.fill", "pencil.and.outline", "house.fill", "book.closed.fill", "sparkles", "graduationcap.fill",
  "terminal.fill", "gamecontroller.fill", "music.note", "camera.fill", "leaf.fill", "globe",
] as const;
const optionalIcon = z.enum(icons).optional();
const page = {
  offset: z.number().int().min(0).max(Number.MAX_SAFE_INTEGER - pageLimit).optional(),
  limit: z.number().int().min(1).max(pageLimit).optional(),
};
const journalDate = z.iso.date().optional().describe("Journal day (YYYY-MM-DD). Requires a Journal server with MCP creation enabled when creating.");
const list = z.strictObject({
  journal_date: journalDate,
  query: z.string().max(1024).optional(),
  server_id: serverID.optional(),
  include_trashed: z.boolean().optional(),
  ...page,
});
const serverList = z.strictObject(page);
const search = list.required({ query: true });
const read = z.strictObject({
  channel_id: recordID,
  start: z.number().int().min(0).optional(),
  count: z.number().int().min(1).max(characterLimit).optional(),
});
const channelFields = {
  title: channelTitle.optional(),
  markdown: z.string().optional(),
  server_id: serverID.optional().describe("Destination server UUID. Use an empty string for the library root."),
  tags: tags.optional(),
  pinned: z.boolean().optional(),
};
const createChannel = z.strictObject({ ...channelFields, title: channelTitle, journal_date: journalDate });
const changeChannel = z.strictObject({ channel_id: recordID, expected_revision: expectedRevision });
const edit = changeChannel.extend({
  ...channelFields,
  find: z.string().min(1).optional(),
  replace: z.string().optional(),
});
const createServer = z.strictObject({ name: singleLine, icon: optionalIcon });
const changeServer = z.strictObject({ server_id: recordID, expected_revision: expectedRevision });
const editServer = changeServer.extend({ name: singleLine.optional(), icon: optionalIcon });
const management = "Requires active library management access.";
const toolDefinitions: { name: string; schema: z.ZodType; description: string; write?: boolean; destructive?: boolean }[] = [
  { name: "fieldnote_list_channels", schema: list, description: "List the shared Markdown channels. Including Trash requires active library management access." },
  { name: "fieldnote_search_channels", schema: search, description: "Search titles, tags, and Markdown in the shared Fieldnote channels." },
  { name: "fieldnote_read_channel", schema: read, description: "Read a shared Fieldnote channel. Use next_start to continue reading a long channel." },
  { name: "fieldnote_list_servers", schema: serverList, description: "List server IDs, revisions, and available icons. " + management },
  { name: "fieldnote_create_channel", schema: createChannel, write: true, description: "Create a Markdown channel at the library root or in a server. " + management },
  { name: "fieldnote_create_server", schema: createServer, write: true, description: "Create a Fieldnote server. " + management },
  { name: "fieldnote_update_channel", schema: edit, write: true, destructive: true,
    description: "Read the channel first and use its latest expected_revision. Edit Markdown with read and write access. Managing a channel’s title, server, tags, or pin requires library management access." },
  { name: "fieldnote_update_server", schema: editServer, write: true, destructive: true,
    description: "Rename a server or change its icon. Use the expected_revision from fieldnote_list_servers. " + management },
  { name: "fieldnote_delete_server", schema: changeServer, write: true, destructive: true,
    description: "Delete an empty server using its latest revision. Move its channels, including those in Trash, first. " + management },
  { name: "fieldnote_trash_channel", schema: changeChannel, write: true, destructive: true,
    description: "Move a channel to recoverable Trash using its latest revision. " + management },
  { name: "fieldnote_restore_channel", schema: changeChannel, write: true,
    description: "Restore a channel from Trash using its latest revision. " + management },
];

function toolDeclaration({ name, schema, description, write, destructive }: typeof toolDefinitions[number]) {
  const securitySchemes = [{ type: "oauth2", scopes: [mcpScope] }];
  return {
    name, description, securitySchemes, _meta: { securitySchemes },
    annotations: { readOnlyHint: !write, destructiveHint: destructive === true, idempotentHint: !write, openWorldHint: false },
    inputSchema: z.toJSONSchema(schema),
  };
}

function channelMetadata(input: z.infer<typeof createChannel> | z.infer<typeof edit>): Record<string, unknown> {
  return {
    ...(input.title !== undefined && { title: input.title.replace(/^#+\s*/, "").trim().replace(/\s+/gu, "-") }),
    ...(input.server_id !== undefined && { folderID: input.server_id || null }),
    ...(input.pinned !== undefined && { pinned: input.pinned }),
    ...(input.tags !== undefined && { tags: [...new Map(input.tags.map(tag => [tag.toLowerCase(), tag])).values()] }),
  };
}

function channelURI(id: string): string {
  return `${base}${id}.md`;
}

function toolResult(data: Record<string, unknown>) {
  return { structuredContent: data, content: [{ type: "text" as const, text: JSON.stringify(data) }] };
}

function toolError(text: string) {
  return { isError: true, content: [{ type: "text" as const, text }] };
}

function channelSummary(record: SyncRecord<"channel">) {
  const note = record.value!;
  return {
    ...(note.journalDay && { journal_date: note.journalDay }),
    id: record.id, title: note.title, server_id: note.folderID, tags: note.tags, pinned: note.pinned,
    trashed: note.trashed, revision: String(record.revision), excerpt: Array.from(note.body.slice(0, 500)).slice(0, 240).join(""),
    uri: channelURI(record.id),
  };
}

function sliceMarkdown(body: string, start: number, count: number) {
  let characters = 0;
  let beginning = body.length;
  // The store already caps all Markdown bodies by encoded byte length.
  for (const { index } of segmenter.segment(body)) {
    if (characters === start) beginning = index;
    if (characters === start + count) return { markdown: body.slice(beginning, index), next_start: characters };
    characters++;
  }
  return characters < start ? null : { markdown: body.slice(beginning), next_start: null };
}

export function buildMCP(store: NoteStore, grant: Grant, scopes: string[]): Server {
  const canEdit = () => scopes.includes(mcpScope) && (grant.writeExpiresAt ?? 0) > Date.now();
  const all = grant.channels.includes(allChannels);
  const allowedIDs = new Set(grant.channels.map((id) => id.toLowerCase()));
  const canManage = () => all && grant.manageLibrary === true && canEdit();
  const managementError = () => toolError("This connection has no current library management permission. Enable it for all channels in your Fieldnote account.");
  const server = new Server({ name: "fieldnote", title: "Fieldnote", version: "1.2.0" }, {
    capabilities: { tools: {}, resources: {} },
    instructions: "Fieldnote Online provides access to synced Markdown according to the connection’s current permissions.",
  });

  async function readShared(id: string, includeTrash = false) {
    if (!isID(id) || (!all && !allowedIDs.has(id.toLowerCase()))) return null;
    const record = await store.get("channel", id);
    return record?.value && (!record.value.journalDay || record.value.journalMCP === true) && (includeTrash || !record.value.trashed) ? record : null;
  }

  async function sharedChannels(input: z.infer<typeof list>) {
    const folderID = input.server_id === undefined ? undefined : input.server_id.toLowerCase() || null;
    const offset = input.offset ?? 0;
    const limit = input.limit ?? 30;
    const rows = await store.list("channel", limit + 1, "", {
      mcpOnly: true, journalDay: input.journal_date,
      channelIds: all ? undefined : [...allowedIDs], nonTrash: !input.include_trashed || !canManage(), summaryOnly: true, folderID, offset,
      query: input.query?.replace(/(^|\s)#/g, "$1"),
    });
    return { channels: rows.slice(0, limit).map(channelSummary), next_offset: rows.length > limit ? offset + limit : null };
  }

  // Keep discovery stable because clients cache it. The live grant authorizes each edit.
  server.setRequestHandler(ListToolsRequestSchema, () => ({
    tools: toolDefinitions.map(toolDeclaration),
  }));

  async function commit(input: Omit<SyncMutation, "mutationId">) {
    const result = await store.apply({ ...input, mutationId: crypto.randomUUID() }, { grantId: grant.id });
    if (result.status === "invalid") return toolError(result.message);
    if (result.status === "conflict") {
      return toolError(`This ${input.kind} changed. Read its latest revision before editing.`);
    }
    return toolResult({ [input.kind]: { id: input.id, revision: String(result.change.revision), ...(input.deleted && { deleted: true }) } });
  }

  server.setRequestHandler(CallToolRequestSchema, async ({ params }) => {
    switch (params.name) {
      case "fieldnote_list_channels":
      case "fieldnote_search_channels": {
        const schema = params.name === "fieldnote_search_channels" ? search : list;
        const parsed = schema.safeParse(params.arguments ?? {});
        return parsed.success ? toolResult(await sharedChannels(parsed.data)) : toolError("Invalid channel search parameters.");
      }
      case "fieldnote_read_channel": {
        const parsed = read.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid channel read parameters.");
        const record = await readShared(parsed.data.channel_id, canManage());
        if (!record) return toolError("Channel is unavailable.");
        const start = parsed.data.start ?? 0;
        const content = sliceMarkdown(record.value!.body, start, parsed.data.count ?? characterLimit);
        if (!content) return toolError("start is beyond the end of this channel.");
        return toolResult({ channel: { ...channelSummary(record), start, ...content } });
      }
      case "fieldnote_list_servers": {
        if (!canManage()) return managementError();
        const parsed = serverList.safeParse(params.arguments ?? {});
        if (!parsed.success) return toolError("Invalid server list parameters.");
        const { limit = 30, offset = 0 } = parsed.data;
        const records = await store.list("server", limit + 1, "", { offset });
        return toolResult({
          servers: records.slice(0, limit).map(record => ({
            id: record.id, revision: String(record.revision), ...record.value,
          })),
          available_icons: icons.map(symbol => ({ symbol })),
          next_offset: records.length > limit ? offset + limit : null,
        });
      }
      case "fieldnote_create_channel": {
        if (!canManage()) return managementError();
        const parsed = createChannel.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid channel creation parameters.");
        const journalDay = parsed.data.journal_date;
        if (journalDay && (!parsed.data.server_id ||
            !(await store.get("server", parsed.data.server_id))?.value?.journalMCPCreation)) {
          return toolError("Choose a Journal server with MCP creation enabled.");
        }
        const now = new Date().toISOString();
        return commit({
          kind: "channel", id: crypto.randomUUID(), baseRevision: 0,
          fields: {
            ...(journalDay && { journalDay, journalZone: "UTC", journalProject: null, journalMCP: true }),
            body: parsed.data.markdown ?? "", folderID: null, tags: [], pinned: false,
            trashed: false, created: now, updated: now, ...channelMetadata(parsed.data),
          },
        });
      }
      case "fieldnote_create_server": {
        if (!canManage()) return managementError();
        const parsed = createServer.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid server creation parameters.");
        return commit({
          kind: "server", id: crypto.randomUUID(), baseRevision: 0,
          fields: { name: parsed.data.name, color: 0, icon: parsed.data.icon ?? "folder.fill" },
        });
      }
      case "fieldnote_update_server": {
        if (!canManage()) return managementError();
        const parsed = editServer.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid server edit parameters.");
        const { server_id, expected_revision, name, icon } = parsed.data;
        if (name === undefined && icon === undefined) return toolError("Supply a server name or icon to change.");
        return commit({
          kind: "server", id: server_id.toLowerCase(), baseRevision: Number(expected_revision),
          fields: { ...(name !== undefined && { name }), ...(icon !== undefined && { icon }) },
        });
      }
      case "fieldnote_delete_server": {
        if (!canManage()) return managementError();
        const parsed = changeServer.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid server deletion parameters.");
        const id = parsed.data.server_id.toLowerCase();
        const channels = await store.list("channel", 1, "", { folderID: id });
        if (channels.length) return toolError("Move the server’s channels, including any in Trash, before deleting it.");
        return commit({ kind: "server", id, baseRevision: Number(parsed.data.expected_revision), deleted: true });
      }
      case "fieldnote_trash_channel":
      case "fieldnote_restore_channel": {
        if (!canManage()) return managementError();
        const parsed = changeChannel.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid channel Trash parameters.");
        const { channel_id, expected_revision } = parsed.data;
        const trashed = params.name === "fieldnote_trash_channel";
        const record = await readShared(channel_id, true);
        if (!record) return toolError("Channel is unavailable.");
        if (record.revision !== Number(expected_revision)) {
          return toolError("This channel changed. Read its latest revision before editing.");
        }
        if (record.value!.trashed === trashed) {
          return toolResult({ channel: { id: record.id, revision: expected_revision } });
        }
        return commit({
          kind: "channel", id: record.id, baseRevision: Number(expected_revision),
          fields: { trashed, updated: new Date().toISOString() },
        });
      }
      case "fieldnote_update_channel": {
        if (!canEdit()) return toolError("This connection has no current edit permission. To allow edits, update its Read and write access in your Fieldnote account.");
        const parsed = edit.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid channel edit parameters.");
        const input = parsed.data;
        if (input.find !== undefined && !input.find.isWellFormed()) return toolError("find must contain valid Unicode text.");
        const revision = Number(input.expected_revision);
        const fields = channelMetadata(input);
        const updatesMetadata = Object.keys(fields).length > 0;
        if (updatesMetadata && !canManage()) return managementError();
        const record = await readShared(input.channel_id);
        if (!record) return toolError("Channel is unavailable.");
        if (record.revision !== revision) return toolError("This channel changed. Read its latest revision before editing.");
        const current = record.value!.body;
        let bodyPatch;
        if (input.markdown !== undefined && input.find === undefined && input.replace === undefined) {
          bodyPatch = { start: 0, deleteCount: encoder.encode(current).length, insert: input.markdown };
        } else if (input.markdown === undefined && input.find !== undefined && input.replace !== undefined) {
          const offset = current.indexOf(input.find);
          if (offset === -1 || current.indexOf(input.find, offset + 1) !== -1) {
            return toolError("find must match exactly one excerpt.");
          }
          bodyPatch = {
            start: encoder.encode(current.slice(0, offset)).length,
            deleteCount: encoder.encode(input.find).length,
            insert: input.replace,
          };
        } else if (!updatesMetadata || input.markdown !== undefined || input.find !== undefined || input.replace !== undefined) {
          return toolError("Provide markdown, an exact find and replace, or channel metadata to change.");
        }
        return commit({
          kind: "channel", id: record.id, baseRevision: revision,
          fields: { ...fields, updated: new Date().toISOString() }, bodyPatch,
        });
      }
      default:
        return toolError("Unknown Fieldnote tool.");
    }
  });

  server.setRequestHandler(ListResourcesRequestSchema, async () => {
    const result = await sharedChannels({ limit: pageLimit });
    return { resources: result.channels.map(channel => ({
      uri: channel.uri, name: channel.title, mimeType: "text/markdown",
    })) };
  });
  server.setRequestHandler(ListResourceTemplatesRequestSchema, () => ({ resourceTemplates: [] }));
  server.setRequestHandler(ReadResourceRequestSchema, async ({ params }) => {
    const id = params.uri.startsWith(base) && params.uri.endsWith(".md") ? params.uri.slice(base.length, -3) : "";
    const channel = await readShared(id);
    if (!channel) throw new Error("Channel is unavailable.");
    return { contents: [{ uri: params.uri, mimeType: "text/markdown", text: channel.value!.body }] };
  });
  return server;
}

async function boundedBody(request: Request): Promise<unknown> {
  const reader = request.body?.getReader();
  if (!reader) return null;
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > requestLimit) {
      await reader.cancel();
      throw new RangeError("MCP request is too large");
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.length;
  }
  return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
}

export async function handleMCP(request: Request, store: NoteStore, grant: Grant, scopes: string[]): Promise<Response> {
  if (request.method !== "POST") {
    return new Response(null, { status: 405, headers: { ...noStore, Allow: "POST" } });
  }
  let payload;
  try {
    payload = await boundedBody(request);
  } catch (error) {
    const tooLarge = error instanceof RangeError;
    return Response.json({
      jsonrpc: "2.0", id: null, error: { code: tooLarge ? -32600 : -32700, message: tooLarge ? "Request is too large" : "Invalid JSON" },
    }, { status: tooLarge ? 413 : 400, headers: noStore });
  }
  const server = buildMCP(store, grant, scopes);
  const transport = new WebStandardStreamableHTTPServerTransport({ enableJsonResponse: true });
  await server.connect(transport);
  try {
    const result = await transport.handleRequest(request, { parsedBody: payload });
    const response = new Response(result.body, result);
    response.headers.set("Cache-Control", "no-store");
    return response;
  } finally {
    await server.close();
  }
}

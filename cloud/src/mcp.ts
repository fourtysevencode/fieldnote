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
import type { SyncRecord } from "./sync-model.ts";

const base = "fieldnote://channels/";
const requestLimit = 128 * 1024;
const characterLimit = 16_000;
const pageLimit = 100;
const encoder = new TextEncoder();
const segmenter = new Intl.Segmenter(undefined, { granularity: "grapheme" });

const list = z.strictObject({
  query: z.string().max(1024).optional(),
  server_id: z.union([z.literal(""), z.string().refine(isID)]).optional(),
  include_trashed: z.boolean().optional(),
  offset: z.number().int().min(0).max(Number.MAX_SAFE_INTEGER - pageLimit).optional(),
  limit: z.number().int().min(1).max(pageLimit).optional(),
});
const search = list.required({ query: true });
const read = z.strictObject({
  channel_id: z.string().refine(isID),
  start: z.number().int().min(0).optional(),
  count: z.number().int().min(1).max(characterLimit).optional(),
});

const edit = z.strictObject({
  channel_id: z.string().refine(isID),
  expected_revision: z.string().regex(/^[1-9][0-9]{0,15}$/),
  markdown: z.string().optional(),
  find: z.string().min(1).optional(),
  replace: z.string().optional(),
});

const readTools = [
  { name: "fieldnote_list_channels", schema: list, description: "List the Fieldnote Markdown channels shared with this connection." },
  { name: "fieldnote_search_channels", schema: search, description: "Search titles, tags, and Markdown in the shared Fieldnote channels." },
  { name: "fieldnote_read_channel", schema: read, description: "Read a shared Fieldnote channel. Use next_start to continue reading a long channel." },
].map(tool => ({ ...tool, write: false }));
const editTool = {
  name: "fieldnote_update_channel", schema: edit, write: true,
  description: "Edit Markdown in a shared Fieldnote channel with active Read and write access. Read the channel first, then supply its latest expected_revision and either markdown or a unique exact find and replace.",
};

function toolDeclaration({ name, schema, description, write }: typeof readTools[number] | typeof editTool) {
  const securitySchemes = [{ type: "oauth2", scopes: [mcpScope] }];
  return {
    name, description, securitySchemes, _meta: { securitySchemes },
    annotations: { readOnlyHint: !write, destructiveHint: write, idempotentHint: !write, openWorldHint: false },
    inputSchema: z.toJSONSchema(schema),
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
    id: record.id, title: note.title, server_id: note.folderID, tags: note.tags, pinned: note.pinned,
    trashed: false, excerpt: Array.from(note.body.slice(0, 500)).slice(0, 240).join(""),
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
  const server = new Server({ name: "fieldnote", title: "Fieldnote", version: "1.1.0" }, {
    capabilities: { tools: {}, resources: {} },
    instructions: "Fieldnote Online provides access to synced Markdown according to the connection’s current permissions.",
  });

  async function readShared(id: string) {
    if (!isID(id) || (!all && !allowedIDs.has(id.toLowerCase()))) return null;
    const record = await store.get("channel", id);
    return record?.value && !record.value.trashed ? record : null;
  }

  async function sharedChannels(input: z.infer<typeof list>) {
    const folderID = input.server_id === undefined ? undefined : input.server_id.toLowerCase() || null;
    const offset = input.offset ?? 0;
    const limit = input.limit ?? 30;
    const rows = await store.list("channel", limit + 1, "", {
      channelIds: all ? undefined : [...allowedIDs], nonTrash: true, summaryOnly: true, folderID, offset,
      query: input.query?.replace(/(^|\s)#/g, "$1"),
    });
    return { channels: rows.slice(0, limit).map(channelSummary), next_offset: rows.length > limit ? offset + limit : null };
  }

  // Keep discovery stable because clients cache it. The live grant authorizes each edit.
  server.setRequestHandler(ListToolsRequestSchema, () => ({
    tools: [...readTools, editTool].map(toolDeclaration),
  }));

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
        const record = await readShared(parsed.data.channel_id);
        if (!record) return toolError("Channel is unavailable.");
        const start = parsed.data.start ?? 0;
        const content = sliceMarkdown(record.value!.body, start, parsed.data.count ?? characterLimit);
        if (!content) return toolError("start is beyond the end of this channel.");
        return toolResult({ channel: { ...channelSummary(record), revision: String(record.revision), start, ...content } });
      }
      case "fieldnote_update_channel": {
        if (!canEdit()) return toolError("This connection has no current edit permission. To allow edits, update its Read and write access in your Fieldnote account.");
        const parsed = edit.safeParse(params.arguments);
        if (!parsed.success) return toolError("Invalid channel edit parameters.");
        const input = parsed.data;
        if (input.find !== undefined && !input.find.isWellFormed()) return toolError("find must contain valid Unicode text.");
        const revision = Number(input.expected_revision);
        if (!Number.isSafeInteger(revision)) return toolError("Invalid channel revision.");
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
        } else {
          return toolError("Provide markdown or an exact find and replace.");
        }
        const result = await store.apply({
          mutationId: crypto.randomUUID(), kind: "channel", id: record.id, baseRevision: revision,
          fields: { updated: new Date().toISOString() }, bodyPatch,
        }, { grantId: grant.id });
        if (result.status === "invalid") return toolError(result.message);
        if (result.status === "conflict") return toolError("This channel changed. Read its latest revision before editing.");
        return toolResult({ channel: { id: record.id, revision: String(result.change.revision) } });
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

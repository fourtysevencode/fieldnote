import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { after, before, test } from "node:test";
import { convertV4MiniflareOptions, Miniflare } from "miniflare";
import { NoteStore } from "../src/store.ts";
import { handleSync } from "../src/sync.ts";
import type { ChannelValue, SyncMutation } from "../src/sync-model.ts";
import { applyMigrations } from "./migrations.ts";

let simulator: Miniflare;
let db: D1Database;

before(async () => {
  simulator = new Miniflare(convertV4MiniflareOptions({
    name: "fieldnote-sync",
    modules: true,
    script: "export default {};",
    d1Databases: ["DB"],
    compatibilityDate: "2026-01-01",
  }));
  db = await simulator.getD1Database("DB") as unknown as D1Database;
  await applyMigrations(db);
});

after(async () => simulator?.dispose());

const initial: ChannelValue = {
  title: "Packing",
  body: "a📓é",
  folderID: null,
  tags: ["travel"],
  pinned: false,
  trashed: false,
  created: "2026-12-09T19:00:00.000Z",
  updated: "2026-12-09T19:00:00.000Z",
};

function mutation(overrides: Partial<SyncMutation> = {}): SyncMutation {
  return {
    mutationId: randomUUID(),
    kind: "channel",
    id: randomUUID(),
    baseRevision: 0,
    ...overrides,
  };
}

function freshStore() {
  return new NoteStore(db, randomUUID());
}

test("creates, patches Unicode, and returns just the delta for an update", async () => {
  const store = freshStore();
  const create = mutation({ fields: { ...initial } });
  const created = await store.apply(create);
  assert.equal(created.status, "applied");
  assert.deepEqual(created.change.value, initial);
  const patch = { start: 1, deleteCount: 4, insert: "🧳" };
  const edit = mutation({ id: create.id, baseRevision: 1, bodyPatch: patch, fields: { pinned: true } });
  const edited = await store.apply(edit);
  assert.deepEqual(edited, {
    mutationId: edit.mutationId,
    status: "applied",
    change: {
      sequence: 2,
      id: create.id,
      kind: "channel",
      revision: 2,
      baseRevision: 1,
      fields: { pinned: true },
      bodyPatch: patch,
    },
  });
  assert.equal((await store.get("channel", create.id))?.value?.body, "a🧳é");

  const changes = await store.changes(1);
  assert.deepEqual(changes, { cursor: 2, hasMore: false, changes: [edited.change] });

  const invalid = await store.apply(mutation({
    id: create.id, baseRevision: 2, bodyPatch: { start: 2, deleteCount: 3, insert: "" },
  }));
  assert.equal(invalid.status, "invalid");
  assert.equal((await store.changes(2)).changes.length, 0);
});

test("concurrent edits choose one revision and replay stable receipts", async () => {
  const store = freshStore();
  const create = mutation({ fields: { ...initial } });
  const created = await store.apply(create);
  const editOne = mutation({ id: create.id, baseRevision: 1, fields: { title: "One" } });
  const editTwo = mutation({ id: create.id, baseRevision: 1, fields: { title: "Two" } });
  const responses = await Promise.all([store.apply(editOne), store.apply(editTwo)]);
  assert.deepEqual(responses.map(({ status }) => status).sort(), ["applied", "conflict"]);

  const winning = responses.find((response) => response.status === "applied");
  const conflicted = responses.find((response) => response.status === "conflict");
  assert.equal(conflicted?.change?.revision, 2);
  assert.equal((await store.changes(0)).changes.length, 2);

  const next = await store.apply(mutation({ id: create.id, baseRevision: 2, fields: { title: "Three" } }));
  assert.equal(next.status, "applied");
  assert.deepEqual(await store.apply(create), created);
  const winningEdit = winning?.mutationId === editOne.mutationId ? editOne : editTwo;
  const losingEdit = winningEdit === editOne ? editTwo : editOne;
  assert.deepEqual(await store.apply(winningEdit), winning);
  assert.deepEqual(await store.apply(losingEdit), conflicted);

  const changedRequest = { ...winningEdit, fields: { title: "Other" } };
  assert.equal((await store.apply(changedRequest)).status, "invalid");
  assert.equal((await store.get("channel", create.id))?.value?.title, "Three");
});

test("tombstones prevent a stale create and data, receipts and sequence stay account scoped", async () => {
  const owner = freshStore();
  const other = freshStore();
  const create = mutation({ fields: { ...initial } });
  await owner.apply(create);
  const deleteNote = mutation({ id: create.id, baseRevision: 1, deleted: true });
  const deleted = await owner.apply(deleteNote);
  assert.equal(deleted.status, "applied");
  assert.deepEqual(deleted.change, {
    id: create.id, sequence: 2, revision: 2, kind: "channel", baseRevision: 1, deleted: true, value: null,
  });
  assert.equal((await owner.apply(mutation({ id: create.id, fields: { ...initial } }))).status, "conflict");
  assert.deepEqual(await owner.list("channel"), []);
  const expired = await handleSync(new Request("https://fieldnote.test/api/v1/sync?cursor=0"), owner);
  assert.equal(expired.status, 410);
  assert.equal((await expired.json() as { code: string }).code, "reset_required");
  const restored = await owner.snapshot("");
  assert.equal(restored.cursor, 2);
  assert.deepEqual(restored.records.map(({ id, value }) => ({ id, value })), [{ id: create.id, value: null }]);
  assert.deepEqual(await owner.apply(create), {
    mutationId: create.mutationId,
    status: "applied",
    change: { sequence: 2, id: create.id, kind: "channel", revision: 2, value: null },
  });
  assert.equal(await other.get("channel", create.id), null);
  assert.deepEqual(await other.changes(0), { cursor: 0, hasMore: false, changes: [] });

  const otherCreate = await other.apply({ ...create, fields: { ...initial, title: "Another account" } });
  assert.equal(otherCreate.status, "applied");
  assert.equal(otherCreate.change.sequence, 1);
  assert.deepEqual(await other.labels(), [{ id: create.id, title: "Another account" }]);
});

test("limits account-scoped search to selected channels outside Trash", async () => {
  const store = freshStore();
  const visible = mutation({ fields: { ...initial } });
  const ignored = mutation({ fields: { ...initial } });
  const trashed = mutation({ fields: { ...initial, trashed: true } });
  for (const note of [visible, ignored, trashed]) await store.apply(note);
  const results = await store.list("channel", 20, "", {
    nonTrash: true,
    channelIds: [visible.id, trashed.id],
    query: "packing travel",
  });
  assert.deepEqual(results.map(({ id }) => id), [visible.id]);
  assert.deepEqual(await store.list("channel", 20, "", { channelIds: [] }), []);
});

test("expires old cursors after the retained change window", async () => {
  const accountId = randomUUID();
  const store = new NoteStore(db, accountId);
  // Seed an already-populated history without a round trip per existing event.
  await db.prepare(`
    WITH RECURSIVE history(sequence) AS (
      SELECT 1 UNION ALL SELECT sequence + 1 FROM history WHERE sequence < 256
    )
    INSERT INTO sync_changes (account_id, sequence, mutation_id, kind, record_id, revision, delta, deleted)
    SELECT ?1, sequence, 'mutation-' || sequence, 'channel', 'record-' || sequence, 1,
      '{"baseRevision":0,"value":null}', 0 FROM history
  `).bind(accountId).run();
  const created = await store.apply(mutation({ fields: { ...initial } }));
  assert.equal(created.status, "applied");
  assert.equal(created.change.sequence, 257);
  const expired = await handleSync(new Request("https://fieldnote.test/api/v1/sync?cursor=0"), store);
  assert.equal(expired.status, 410);
  const resumed = await store.changes(1);
  assert.equal(resumed.changes[0].sequence, 2);
});

test("an expired, revoked, or differently scoped MCP write grant cannot commit", async () => {
  const accountId = randomUUID();
  const store = new NoteStore(db, accountId);
  const note = mutation({ fields: { ...initial } });
  const another = mutation({ fields: { ...initial } });
  await store.apply(note);
  await store.apply(another);
  const grantId = randomUUID();
  const expiresAt = Date.now() + 60_000;
  await db.batch([
    db.prepare("INSERT INTO auth_accounts (id, google_subject) VALUES (?, ?)").bind(accountId, randomUUID()),
    db.prepare(`
      INSERT INTO auth_mcp_grants (id, account_id, client_name, channel_ids, expires_at, write_expires_at)
      VALUES (?, ?, ?, ?, ?, ?)
    `).bind(grantId, accountId, "Smoke test", JSON.stringify([note.id]), expiresAt, expiresAt),
  ]);
  const edit = mutation({ id: note.id, baseRevision: 1, fields: { title: "Allowed" } });
  assert.equal((await store.apply(edit, { grantId })).status, "applied");
  const scope = mutation({ id: another.id, baseRevision: 1, fields: { title: "Out of scope" } });
  assert.equal((await store.apply(scope, { grantId })).status, "invalid");

  const subsequent = mutation({ id: note.id, baseRevision: 2, fields: { title: "Refused" } });
  await db.prepare("UPDATE auth_mcp_grants SET write_expires_at = 0 WHERE id = ?").bind(grantId).run();
  assert.equal((await store.apply(subsequent, { grantId })).status, "invalid");
  await db.prepare("DELETE FROM auth_mcp_grants WHERE id = ?").bind(grantId).run();
  assert.equal((await store.apply(subsequent, { grantId })).status, "invalid");
  assert.equal((await store.get("channel", note.id))?.value?.title, "Allowed");
});

test("sync routes paginate account records and resume using a consistent cursor", async () => {
  const store = freshStore();
  const mutations = Array.from({ length: 11 }, (_, color) => mutation({
    kind: "server",
    fields: { name: `Server ${color}`, color, icon: null },
  }));
  const url = "https://fieldnote.test/api/v1/sync";
  for (const part of [mutations.slice(0, 6), mutations.slice(6)]) {
    const response = await handleSync(new Request(url, {
      method: "POST",
      body: JSON.stringify({ mutations: part }),
    }), store);
    assert.equal(response.status, 200);
    const { results } = await response.json() as { results: { status: string }[] };
    assert.deepEqual(results.map(({ status }) => status), part.map(() => "applied"));
  }

  const first = await handleSync(new Request(`${url}?cursor=0`), store);
  const { cursor, changes, hasMore } = await first.json() as { cursor: number; changes: unknown[]; hasMore: boolean };
  assert.equal(cursor, 10);
  assert.equal(hasMore, true);
  assert.equal(changes.length, 10);
  const next = await store.changes(cursor);
  assert.equal(next.cursor, 11);
  assert.equal(next.hasMore, false);
  assert.equal(next.changes.length, 1);

  const snapshot = await store.snapshot("");
  assert.equal(snapshot.cursor, 11);
  assert.equal(snapshot.records.length, 10);
  const last = await store.snapshot(snapshot.nextAfter!, snapshot.cursor);
  assert.equal(last.records.length, 1);
  assert.equal(last.nextAfter, null);

  const invalid = await handleSync(new Request(`${url}?cursor=-1`), store);
  assert.equal(invalid.status, 400);
});

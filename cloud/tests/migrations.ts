import { readdir, readFile } from "node:fs/promises";

export async function applyMigrations(db: D1Database, files?: string[]): Promise<void> {
  const { unstable_splitSqlQuery } = await import("wrangler");
  const directory = new URL("../migrations/", import.meta.url);
  const scripts = files ?? (await readdir(directory)).filter((file) => file.endsWith(".sql")).sort();
  for (const file of scripts) {
    const sql = await readFile(new URL(file, directory), "utf8");
    await db.batch(unstable_splitSqlQuery(sql).map((statement) => db.prepare(statement)));
  }
}

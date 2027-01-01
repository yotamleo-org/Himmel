// The items of the local ticket list (TRACKER=local), read through the tracker seam.
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { runChild } from "./lock";
// @ts-ignore -- plain ESM twin of the seam's normalisation, no type declarations
import { parseLocalItem } from "../lib/tracker.mjs";

type Env = Record<string, string | undefined>;
export type LocalItem = { id: string; title: string; status: string; type: string; fix_version: string; epic: string; sector: string };
const TRACKER_SH = join(import.meta.dir, "..", "lib", "tracker.sh");
const READ_MS = 15_000;
const ID_RE = /^[A-Z][A-Z0-9]*-\d+$/;

/** bad counts the ticket files that could not be read. null = the list as a whole could not be. */
export async function readLocalList(env: Env, root: string): Promise<{ items: LocalItem[]; bad: number } | null> {
  const r = await runChild(["bash", "-c", '. "$1"; _tracker_local_store && tracker_query', "_", TRACKER_SH], { cwd: root, env: { ...env, TRACKER: "local" }, timeoutMs: READ_MS });
  if (r.rc !== 0) return null;
  const [store, ...rows] = r.stdout.split("\n");
  let files: string[] = [];
  try { files = readdirSync(store).filter((f) => f.endsWith(".md") && ID_RE.test(f.slice(0, -3))); } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== "ENOENT") return null;
  }
  const out: LocalItem[] = [];
  for (const row of rows) {
    const id = row.split("\t")[0];
    if (!ID_RE.test(id)) continue;
    try { out.push(parseLocalItem(readFileSync(join(store, `${id}.md`), "utf8")) as LocalItem); } catch { }
  }
  return { items: out, bad: Math.max(0, files.length - out.length) };
}

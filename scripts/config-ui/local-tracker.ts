// The items of the local ticket list (TRACKER=local), read through the tracker seam.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { runChild } from "./lock";
// @ts-ignore -- plain ESM twin of the seam's normalisation, no type declarations
import { parseLocalItem } from "../lib/tracker.mjs";

type Env = Record<string, string | undefined>;
export type LocalItem = { id: string; title: string; status: string; type: string; fix_version: string; epic: string; sector: string };
const TRACKER_SH = join(import.meta.dir, "..", "lib", "tracker.sh");
const READ_MS = 15_000;
const ID_RE = /^[A-Z][A-Z0-9]*-\d+$/;

export async function readLocalItems(env: Env, root: string): Promise<LocalItem[] | null> {
  const r = await runChild(["bash", "-c", '. "$1"; _tracker_local_store && tracker_query', "_", TRACKER_SH], { cwd: root, env: { ...env, TRACKER: "local" }, timeoutMs: READ_MS });
  if (r.rc !== 0) return null;
  const [store, ...rows] = r.stdout.split("\n");
  const out: LocalItem[] = [];
  for (const row of rows) {
    const id = row.split("\t")[0];
    if (!ID_RE.test(id)) continue;
    try { out.push(parseLocalItem(readFileSync(join(store, `${id}.md`), "utf8")) as LocalItem); } catch { }
  }
  return out;
}

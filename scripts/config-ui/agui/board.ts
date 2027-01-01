// board.ts — the chief board for the Fleet page
import { lstat, readdir, readFile, realpath, stat } from "node:fs/promises";
import { join, sep } from "node:path";
import { readSections } from "../../handover/chief-kit/board-section.mjs";
import { redact } from "../../handover/chief-kit/redact.mjs";

const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$/;
export const validName = (s: string | null): s is string => !!s && NAME.test(s) && !s.includes("..");

export async function findDoc(root: string, name: string): Promise<string | null> {
  if (!root || !validName(name)) return null;
  try {
    const real = await realpath(root);
    for (const user of await readdir(root, { withFileTypes: true })) {
      if (!user.isDirectory()) continue;
      for (const bucket of await readdir(join(root, user.name), { withFileTypes: true })) {
        if (!bucket.isDirectory()) continue;
        const p = join(root, user.name, bucket.name, `${name}.md`);
        if (!(await stat(p).catch(() => null))?.isFile()) continue;
        const canon = await realpath(p);
        if (canon.startsWith(real + sep)) return canon;
      }
    }
  } catch { }
  return null;
}

const fileCache = new Map<string, { mtimeMs: number; size: number; body: unknown }>();
export async function readBoardFile(doc: string): Promise<{ body: unknown } | null> {
  const p = doc.replace(/\.md$/, "") + ".board.json";
  try {
    const st = await lstat(p);
    if (!st.isFile()) return null;
    const hit = fileCache.get(p);
    if (hit && hit.mtimeMs === st.mtimeMs && hit.size === st.size) return { body: hit.body };
    const body = JSON.parse(await readFile(p, "utf8")) as unknown;
    fileCache.set(p, { mtimeMs: st.mtimeMs, size: st.size, body });
    return { body };
  } catch { return null; }
}

export type Section = { id: string; title: string; body: string; tone: "info" | "warn" | "ok"; order: number };
export const readSectionsFile = (doc: string): Promise<{ sections: Section[]; error?: string }> => readSections(doc);

export const scrub = (v: unknown, extra: (v: unknown) => unknown = (x) => x): unknown =>
  extra(JSON.parse(JSON.stringify(v), (_k, x) => (typeof x === "string" ? redact(x) : x)));

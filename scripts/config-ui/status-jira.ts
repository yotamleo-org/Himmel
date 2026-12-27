// The local Jira copy and the promise files, read for the Status page. Each Jira file is parsed once, and again only when its
// size or time changes. This is the one file to remove when these fields live in the state database.
import { readdirSync, readFileSync, statSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { mirrorFile, parseIssue } from "./roadmap";
import type { Issue } from "./status-model";
import type { StatusModel } from "./status-types";

const BATCH = 256;
const turn = () => new Promise<void>((r) => setImmediate(r));
type Read = { issues: Map<string, Issue>; lastSync: string | null; bad: number };

/** The description's own `proof_target:` and `needs_model_call:` lines, as the Jira tool writes them; nothing when it has neither. */
function proofOf(body: string): Issue["proof"] {
  let fenced = false;
  const description = body.split("\n## Comments\n")[0].split("\n").filter((line) => {
    if (!/^\s{0,3}(```|~~~)/.test(line)) return !fenced;
    fenced = !fenced;
    return false;
  }).join("\n");
  const target = /^proof_target:[ \t]*(sandbox|container|microvm|full_vm)[ \t]*$/m.exec(description)?.[1];
  const model = /^needs_model_call:[ \t]*(yes|no)[ \t]*$/m.exec(description)?.[1];
  return target || model ? { target: target ?? "sandbox", model: model ? model === "yes" : null } : undefined;
}

/** bad counts the files that cannot be parsed now; their last good parse stays in issues. */
export function createMirror(dir: string, project: string, clean: (title: string) => string = (t) => t): { read(): Promise<Read> } {
  const heads = new Map<string, { size: number; mtime: number; issue: Issue | null; bad: boolean }>();
  let issues = new Map<string, Issue>(), running: Promise<Read> | null = null;

  function lastSync(): string | null {
    try {
      const at = JSON.parse(readFileSync(join(dir, ".cursor.json"), "utf8"))?.lastSync;
      return typeof at === "string" && Number.isFinite(Date.parse(at)) ? at : null;
    } catch { return null; }
  }
  function names(): string[] {
    try { return readdirSync(dir).filter((f) => mirrorFile(f, project)); } catch (e) {
      if ((e as NodeJS.ErrnoException).code === "ENOENT") return [];
      throw e;
    }
  }
  async function scan(): Promise<Read> {
    const seen = new Set<string>(), todo: { name: string; size: number; mtime: number }[] = [];
    for (const name of names()) {
      const s = statSync(join(dir, name), { throwIfNoEntry: false });
      if (!s) continue;
      seen.add(name);
      const h = heads.get(name);
      if (!h || h.size !== s.size || h.mtime !== s.mtimeMs) todo.push({ name, size: s.size, mtime: s.mtimeMs });
    }
    let changed = todo.length > 0;
    for (const name of heads.keys()) if (!seen.has(name)) { heads.delete(name); changed = true; }
    for (let i = 0; i < todo.length; i += BATCH) {
      await Promise.all(todo.slice(i, i + BATCH).map(async ({ name, size, mtime }) => {
        const parsed = parseIssue(await readFile(join(dir, name), "utf8").catch(() => ""), project);
        if (!parsed) { heads.set(name, { size, mtime, issue: heads.get(name)?.issue ?? null, bad: true }); return; }
        const { body, ...issue } = parsed, proof = proofOf(body);
        heads.set(name, { size, mtime, issue: { ...issue, title: clean(issue.title), ...(proof ? { proof } : {}) }, bad: false });
      }));
      await turn();
    }
    if (changed) {
      const good = [...heads.values()].flatMap((h) => (h.issue ? [h.issue] : [])).sort((a, b) => a.k - b.k);
      issues = new Map(good.map((m) => [`${m.p}-${m.k}`, m]));
    }
    return { issues, lastSync: lastSync(), bad: [...heads.values()].filter((h) => h.bad).length };
  }
  return { read: () => (running ??= scan().finally(() => { running = null; })) };
}

export function readPromises(bucket: string, version: string): { list: StatusModel["promises"]; of: Map<string, number> } | null {
  const rows = (name: string) => {
    try { return readFileSync(join(bucket, "specs", "versions", name), "utf8").split(/\r?\n/).slice(1).filter(Boolean).map((l) => l.split("\t")); } catch (e) {
      if ((e as NodeJS.ErrnoException).code === "ENOENT") return null;
      throw e;
    }
  };
  const promises = rows(`${version}-promise.tsv`);
  if (!promises) return null;
  const list = promises.map(([n, part, text, state]) => ({ n: Number(n), part: part ?? "", text: text ?? "", shown: (state ?? "").trim() === "shown_true" }));
  const known = new Set(list.map((p) => p.n));
  const of = new Map((rows(`${version}-promise-placement.tsv`) ?? []).map(([key, n]) => [key, Number(n)] as [string, number]).filter(([, n]) => known.has(n)));
  return { list, of };
}

// The unmerged branches for the Status page: the answer of `tree-rows waits`, read from the same state database.
// The rows are written by scripts/state/tree-rows.mjs and nobody types this list.
import type { BranchWait } from "./status-types";
// @ts-ignore plain ESM
import { openReader, resolveRoot } from "../state/db.mjs";
// @ts-ignore plain ESM
import { waiting } from "../state/tree-rows.mjs";

export type BranchRow = { wait: string; who: string; since: string; name: string; ticket: string; head: string; host: string; pr: string };

/** null = no branch rows to show: no database, it is switched off, or the first pass has not run here. */
export function readBranches(env: Record<string, string | undefined>): BranchRow[] | null {
  try {
    const root = resolveRoot({ env }), db = openReader(root.dbPath);
    try {
      const kept = db.prepare("SELECT 1 FROM meta WHERE key = 'enabled' AND value = '1'").all().length
        && db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length
        && db.prepare("SELECT 1 FROM rows WHERE type = 'branch' LIMIT 1").all().length;
      if (!kept) return null;
    } finally { db.close(); }
    return waiting(root) as BranchRow[];
  } catch {
    return null;
  }
}

/** The owner of a row is a thread id: a running thread is named by its title. */
export function branchesOf(rows: BranchRow[] | null, sessions: { threadId: string; title: string }[], titleOf: (key: string) => string | null, plain: (s: unknown) => string, slug: string | null): BranchWait[] | null {
  if (!rows) return null;
  const titles = new Map(sessions.map((s) => [s.threadId, s.title]));
  return rows.map((r) => {
    const number = slug && /^\d+$/.test(r.pr) ? Number(r.pr) : null;
    return { name: plain(r.name), ticket: r.ticket || null, title: (r.ticket && titleOf(r.ticket)) || null, who: r.who ? plain(titles.get(r.who) ?? r.who) : "",
      next: r.wait, since: r.since, host: plain(r.host), repo: number ? slug : null, number };
  });
}

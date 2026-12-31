// The unmerged branches for the Status page, as status-db.ts read them.
// The rows are written by scripts/state/tree-rows.mjs and nobody types this list.
import type { BranchRow } from "./status-db";
import type { BranchWait } from "./status-types";

/** The owner of a row is a thread id: a thread the live store knows is named by its title. A branch name is redacted but never read as a file path. */
export function branchesOf(rows: BranchRow[] | "unread" | null, threads: { threadId: string; title: string }[], titleOf: (key: string) => string | null, plain: (s: unknown) => string, redact: (s: string) => string, slug: string | null): BranchWait[] | "unread" | null {
  if (!rows || rows === "unread") return rows || null;
  const titles = new Map(threads.map((s) => [s.threadId, s.title]));
  return rows.map((r) => {
    const number = slug && /^\d+$/.test(r.pr) ? Number(r.pr) : null;
    return { name: redact(r.name), ticket: r.ticket || null, title: (r.ticket && titleOf(r.ticket)) || null, who: r.who ? plain(titles.get(r.who) || r.who) : "",
      next: r.wait, since: r.since, host: plain(r.host), repo: number ? slug : null, number };
  });
}

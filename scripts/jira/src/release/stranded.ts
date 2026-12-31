import { earlierThan } from './door.js';
import type { Loaded } from './engine-core.js';
import { terminalOf } from './reducer.js';
import { requiredParentOf } from './request-queue.js';
import type { IssueSnap } from './types.js';

/** `blocked` waits on `blocker`, which sits in a later declared version (`blocker_at`) or in none (null). */
export interface StrandedEdge { blocked: string; blocker: string; blocked_at: string; blocker_at: string | null; chunk: string[] }

const byKey = (a: string, b: string): number => a.localeCompare(b, 'en', { numeric: true });

/**
 * The open dependencies a version move has stranded. An edge is a Jira Blocks link or a recorded remainder (the parent
 * needs its child). Finished tickets, Epics and Sub-tasks do not count, as in `release pull`. It admits nothing.
 */
export function strandedBlockers(l: Loaded, issues: Map<string, IssueSnap>): StrandedEdge[] {
  const remainder = Object.entries(requiredParentOf(l.requests.verified, l.rulings.verified));
  const counts = (key: string): boolean => {
    const i = issues.get(key);
    return i !== undefined && terminalOf(i) === null && i.type !== 'Epic' && i.type !== 'Sub-task';
  };
  const at = (key: string): string | null => l.decl.versions.find((v) => issues.get(key)?.fixVersions.includes(v)) ?? null;
  const edges: Array<Omit<StrandedEdge, 'chunk'>> = [];
  for (const blocked of [...issues.keys()].sort(byKey)) {
    const blocked_at = at(blocked);
    if (blocked_at === null || !counts(blocked)) continue;
    const children = remainder.filter(([, parent]) => parent === blocked).map(([child]) => child);
    for (const blocker of [...new Set([...(issues.get(blocked)?.blockedBy ?? []), ...children])].sort(byKey)) {
      const blocker_at = at(blocker);
      if (counts(blocker) && earlierThan(l.decl, blocked_at, blocker_at)) edges.push({ blocked, blocker, blocked_at, blocker_at });
    }
  }
  let connected: Array<Set<string>> = [];
  for (const e of edges) {
    const touching = connected.filter((c) => c.has(e.blocked) || c.has(e.blocker));
    connected = [...connected.filter((c) => !touching.includes(c)), new Set([e.blocked, e.blocker, ...touching.flatMap((c) => [...c])])];
  }
  return edges.map((e) => ({ ...e, chunk: [...connected.find((c) => c.has(e.blocked))!].sort(byKey) }));
}

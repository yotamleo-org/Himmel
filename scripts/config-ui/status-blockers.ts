import { bucketOf, isOpen, type Ver } from "./roadmap";
import type { BlockerReason, OffTrackBlocker, Ticket, Work } from "./status-types";

export type BlockerIssue = {
  sn: string;
  cat: string;
  res: string;
  fv: string[];
  title: string;
};

export type BlockerInputs = {
  issues: Map<string, BlockerIssue>;
  versions: Ver[];
  viewedVersion: string | null;
  noVersion: string;
  versionFor: (key: string, issue: BlockerIssue) => string | null;
  tickets: Pick<Ticket, "key" | "blockedBy">[];
  work: Work | null;
  hasOrderLines: boolean;
  linedKeys: Set<string>;
  plain?: (s: string) => string;
};

const REASON_RANK: Record<BlockerReason, number> = {
  dropped: 0,
  "no-version": 1,
  "later-version": 2,
  "other-version": 3,
  "no-line": 4,
};

const KEY_COLLATOR = new Intl.Collator(undefined, { numeric: true });
const byKey = (a: string, b: string) => KEY_COLLATOR.compare(a, b);

export function offTrackBlockersOf(input: BlockerInputs): OffTrackBlocker[] {
  const { issues, versions, viewedVersion, noVersion, versionFor, tickets, work, hasOrderLines, linedKeys, plain } = input;
  if (!issues.size) return [];
  const versionIndex = new Map<string, number>(versions.map((v, i) => [v.n, i]));
  const curIdx = viewedVersion !== null ? (versionIndex.get(viewedVersion) ?? -1) : -1;
  const format = plain ?? ((s: string) => s);

  const classify = (key: string): { reason: BlockerReason; version: string | null; issue: BlockerIssue } | null => {
    const bi = issues.get(key);
    if (!bi) return null;
    const bucket = bucketOf(bi);
    if (bucket === "done") return null;
    const resolved = bi.fv.length ? (versionFor(key, bi) ?? bi.fv.at(-1)!) : null;
    const ver = resolved === noVersion ? null : resolved;
    if (bucket === "wont") return { reason: "dropped", version: ver, issue: bi };
    if (ver === null) return { reason: "no-version", version: null, issue: bi };
    if (viewedVersion !== null && ver !== viewedVersion) {
      const blkIdx = versionIndex.get(ver) ?? -1;
      return { reason: curIdx >= 0 && blkIdx > curIdx ? "later-version" : "other-version", version: ver, issue: bi };
    }
    if (hasOrderLines && !linedKeys.has(key)) return { reason: "no-line", version: ver, issue: bi };
    return null;
  };

  const found = new Map<string, { reason: BlockerReason; version: string | null; issue: BlockerIssue; blocks: Set<string> }>();
  const record = (blocked: string, blocker: string) => {
    if (blocker === blocked) return;
    const existing = found.get(blocker);
    if (existing) {
      existing.blocks.add(blocked);
      return;
    }
    const hit = classify(blocker);
    if (!hit) return;
    found.set(blocker, { ...hit, blocks: new Set([blocked]) });
  };

  for (const t of tickets) {
    for (const b of t.blockedBy) record(t.key, b);
  }
  if (work) {
    for (const r of [...work.dropped, ...work.unstarted, ...work.running, ...work.waiting]) {
      if (viewedVersion !== null && r.version !== null && r.version !== viewedVersion) continue;
      if (r.key) {
        const ri = issues.get(r.key);
        if (ri && !isOpen(bucketOf(ri))) continue;
      }
      const holder = r.key ?? r.ref;
      for (const a of r.after) {
        if ("key" in a) record(holder, a.key);
      }
    }
  }

  return [...found.entries()]
    .map(([key, item]) => ({
      key,
      title: format(item.issue.title || key),
      reason: item.reason,
      version: item.version,
      jira: item.issue.sn,
      blocks: [...item.blocks].sort(byKey),
    }))
    .sort((a, b) => REASON_RANK[a.reason] - REASON_RANK[b.reason] || b.blocks.length - a.blocks.length || byKey(a.key, b.key));
}

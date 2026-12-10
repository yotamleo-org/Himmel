// Fleet grouping and fragment routing stay dependency-free, like the stream reducer.
export type Row = {
  run: string | null; pid: number | null; name: string; role: string; model: string | null; ticket: string | null; pr: number | null;
  state: "running" | "idle" | "waiting" | "waiting for GO" | "wrapped" | "unknown"; activity: { tool: string; summary: string; at: number } | null;
  lastEventAt: number | null; subagents: { total: number; running: number }; failures: number;
  parent: string | null; predecessor: string | null; agents: { name: string; role: string; state: string }[];
  usage: {
    calls: number; input: number; output: number; cacheRead: number; cacheCreate: number; costEq: number | null;
    resident: number | null; ceiling: number; ceilingFrom: "autocompact" | "window"; fill: number | null;
  } | null;
  cloud: { url: string | null; phase: "working" | "done" | "blocked" | "merged" | "closed" | "unknown" } | null;
  runtime?: { startedAt: number; endedAt: number | null; elapsedMs: number } | null;
  console?: string | null; live?: boolean; lock?: "held" | "released" | "unknown"; lane?: string;
  marker?: string | null; lastSeenAt?: number | null; prUrl?: string | null;
  cadence?: string | null;
};

export const runHash = (token: string, run: string) => `#${new URLSearchParams({ t: token, run })}`;
export const consoleHash = (token: string, name: string) => `#${new URLSearchParams({ t: token, console: name })}`;
export const consoleFromHash = (hash: string): string | null => {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  return p.get("run") ? null : p.get("console");
};
export function fleetToken(hash: string): string | null {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  return p.get("t") && !p.get("run") ? p.get("t") : null;
}

export const chiefName = (r: Row) => r.console === undefined ? r.parent : r.console;
export const isLive = (r: Row) => r.live !== false && r.state !== "wrapped" && r.lock !== "released";
export function chiefOf(r: Row, rows: Row[]): string | null {
  const recorded = chiefName(r);
  if (r.role === "cloud") return recorded;
  const seen = new Set<string>();
  const queue = [recorded];
  for (let name = queue.shift(); name !== undefined; name = queue.shift()) {
    if (!name || seen.has(name)) continue;
    seen.add(name);
    const here = rows.find((c) => c.role === "console" && c.name === name);
    if (here && isLive(here)) return name;
    queue.push(...rows.filter((c) => c.role === "console" && c.predecessor === name).map((c) => c.name));
  }
  return recorded;
}
export const rowHref = (token: string, r: Row) => r.run ? runHash(token, r.run) : r.cloud?.url ?? null;
export function orphanReason(r: Row, rows: Row[]): string | null {
  if (r.role === "console" || r.role === "cloud" || r.role === "interactive" || r.state === "wrapped") return null;
  const name = chiefOf(r, rows);
  if (!name) return "no chief edge";
  const c = rows.find((s) => s.role === "console" && s.name === name);
  if (c?.state === "wrapped" || c?.lock === "released") return "chief wrapped / lock released";
  return c && isLive(c) ? null : "chief process gone";
}
export function visibleRows(rows: Row[]): Row[] {
  return rows.filter((r) => !(r.cloud?.phase === "merged" && !rows.some((c) => c.role === "console" && c.name === chiefOf(r, rows) && isLive(c))));
}
export function consoleGroups(rows: Row[]): { console: Row; rows: Row[] }[] {
  const shown = visibleRows(rows);
  return shown.filter((r) => r.role === "console")
    .sort((a, b) => Number(isLive(b)) - Number(isLive(a)) || a.name.localeCompare(b.name))
    .map((c) => ({ console: c, rows: shown.filter((r) => r.role !== "console" && !r.cadence && chiefOf(r, rows) === c.name && !orphanReason(r, rows)) }));
}

const RANK: Record<Row["state"], number> = { running: 0, "waiting for GO": 1, waiting: 2, idle: 3, unknown: 4, wrapped: 5 };
const recency = (r: Row) => r.activity?.at ?? r.lastEventAt ?? r.runtime?.startedAt ?? null;
const byName = (a: Row, b: Row) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
const newest = (x: number | null, y: number | null) => (x === y ? 0 : x === null ? 1 : y === null ? -1 : y - x);
export const siblingOrder = (a: Row, b: Row) => RANK[a.state] - RANK[b.state] || newest(recency(a), recency(b)) || byName(a, b);
const ended = (r: Row) => r.runtime?.endedAt ?? r.lastSeenAt ?? r.lastEventAt ?? null;
const finishedOrder = (a: Row, b: Row) => newest(ended(a), ended(b)) || byName(b, a);

export const CONTEXT_ATTENTION = 85;
export type Attention = { row: Row; why: string };
type AttentionOwner = "operator" | "chief";
const ATTENTION_REASONS = {
  BLOCKED: { severity: 0, owner: "chief" },
  FINDING: { severity: 0, owner: "chief" },
  "CLOUD-BLOCKED": { severity: 0, owner: "operator" },
  context: { severity: 1, owner: "chief" },
  "CLOUD-DONE": { severity: 2, owner: "chief" },
} as const;
const reason = (kind: keyof typeof ATTENTION_REASONS, text: string): [number, string, AttentionOwner] =>
  [ATTENTION_REASONS[kind].severity, text, ATTENTION_REASONS[kind].owner];
export type ProcessOrphan = { pid: number; owner: string; ageMin: number; kind?: "orphan" | "wait" | "stuck" | "t3"; thread?: string | null };
export type T3Thread = {
  threadId: string; title: string; state: "running" | "waiting" | "blocked" | "settled"; waitingOn: "thread" | "reply" | null;
  provider: string | null; model: string | null; ageMin: number; idleMin: number; pullRequests: number; backgroundTasks: number; pids: number[];
};
export type T3Counts = { total: number; byProvider: Record<string, number>; byRole: Record<string, number>; byProviderRole: Record<string, Record<string, number>> };
export type T3Role = "chief" | "sub-chief" | "builder" | "judge" | "maintainer";
export type T3Node = {
  threadId: string; parent: string | null; title: string; role: T3Role; state: "running" | "waiting" | "blocked";
  instance: string | null; model: string | null; ageMin: number; idleMin: number; ticket: string | null;
  prs: { number: number; url: string | null; open: boolean }[];
};
export type T3Tree = { chief: { id: string; threadId: string | null; doc?: string | null } | null; nodes: T3Node[] };
export type T3Roll = { running: number; idle: number; judges: number; maintainers: number; openPrs: number; waitingGo: number; total: number };
export type T3Group = { node: T3Node; subs: { node: T3Node; leaves: T3Node[]; roll: T3Roll }[]; direct: T3Node[]; roll: T3Roll };

const rollOf = (leaves: T3Node[]): T3Roll => {
  const workers = leaves.filter((n) => n.role === "builder" || n.role === "maintainer");
  const open = (n: T3Node) => n.prs.filter((p) => p.open);
  return {
    running: workers.filter((n) => n.state === "running").length, idle: workers.filter((n) => n.state !== "running").length,
    judges: leaves.filter((n) => n.role === "judge").length, maintainers: leaves.filter((n) => n.role === "maintainer").length,
    openPrs: new Set(leaves.flatMap((n) => open(n).map((p) => p.number))).size,
    waitingGo: workers.filter((n) => n.state === "waiting" && open(n).length > 0).length, total: leaves.length,
  };
};
export function t3Board(tree: T3Tree | null): { active: T3Group[]; past: T3Group[]; loose: T3Node[]; total: number } {
  if (!tree) return { active: [], past: [], loose: [], total: 0 };
  const wanted = tree.chief?.threadId ?? null;
  const lifted = wanted ? tree.nodes.find((n) => n.threadId === wanted && n.parent) ?? null : null;
  const kids = new Map<string, T3Node[]>();
  for (const n of tree.nodes) if (n.parent && n !== lifted) kids.set(n.parent, [...(kids.get(n.parent) ?? []), n]);  const below = (id: string, seen = new Set<string>()): T3Node[] =>
    (kids.get(id) ?? []).flatMap((k) => (seen.has(k.threadId) ? [] : (seen.add(k.threadId), [k, ...below(k.threadId, seen)])));
  const group = (node: T3Node): T3Group => {
    const own = kids.get(node.threadId) ?? [];
    const subs = own.filter((k) => k.role === "sub-chief").map((s) => { const leaves = below(s.threadId); return { node: s, leaves, roll: rollOf(leaves) }; });
    const direct = own.filter((k) => k.role !== "sub-chief").flatMap((k) => [k, ...below(k.threadId)]);
    return { node, subs, direct, roll: rollOf([...subs.flatMap((s) => s.leaves), ...direct]) };
  };
  const roots = tree.nodes.filter((n) => !n.parent);
  const chiefs = roots.filter((n) => n.role === "chief");
  const active = lifted ? [lifted] : tree.chief ? chiefs.filter((n) => n.threadId === wanted) : chiefs;
  const past = tree.chief ? chiefs.filter((n) => n.threadId !== wanted) : [];
  return { active: active.map(group), past: past.map(group), loose: roots.filter((n) => n.role !== "chief"), total: tree.nodes.length };
}
export const t3Visible = (f: { lanes: string[] }) => !f.lanes.length || f.lanes.includes("t3");
export const activeBoardName = (tree: T3Tree | null): string | null => tree?.chief?.doc || tree?.chief?.id || null;
export function boardChiefOf(rows: Row[], active: string | null, selected: string | null): string | null {
  return selected ?? active ?? rows.filter((r) => r.role === "console" && isLive(r)).sort((a, b) => (b.runtime?.startedAt ?? 0) - (a.runtime?.startedAt ?? 0))[0]?.name ?? null;
}
export type Filters = { lanes: string[]; states: string[]; text: string };
export const NO_FILTERS: Filters = { lanes: [], states: [], text: "" };
const strings = (x: unknown) => (Array.isArray(x) ? x.filter((s): s is string => typeof s === "string") : []);
export function savedFilters(v: any): (Filters & { finished: boolean }) | null {
  if (!v || typeof v !== "object") return null;
  return { lanes: strings(v.lanes).filter((l) => l !== "claudex"), states: strings(v.states), text: typeof v.text === "string" ? v.text : "", finished: v.finished === true };
}
export type FleetSections = {
  attention: Record<AttentionOwner, Attention[]>; orphans: Attention[]; processOrphans: ProcessOrphan[]; waits: ProcessOrphan[];
  running: { console: Row | null; showConsole: boolean; rows: Row[] }[]; pastChiefs: { console: Row | null; showConsole: boolean; rows: Row[] }[]; cadences: Row[];
  finished: { row: Row; hops: Row[] }[]; hops: Record<string, Row[]>;
  counts: { running: number; waiting: number; attention: number; orphaned: number; finished: number; shown: number; live: number; total: number };
};

export const laneOf = (r: Row) => (r.role === "cloud" || r.lane === "cloud" ? "cloud" : "native");
export function chainKey(name: string): string | null {
  const m = /^([A-Z][A-Z0-9]+-\d+)-(N\d+)[a-z]?-/.exec(name);
  return m ? `${m[1]}-${m[2]}` : null;
}
const shepherded = (r: Row, rows: Row[]) => rows.some((s) => s.parent === r.name && isLive(s));
export function cloudPhase(r: Row, rows: Row[]): string {
  switch (r.cloud?.phase) {
    case "working": return shepherded(r, rows) ? "shepherded" : "working";
    case "done": return shepherded(r, rows) ? "shepherded" : "CLOUD-DONE";
    case "blocked": return "CLOUD-BLOCKED";
    case "merged": case "closed": return r.cloud.phase;
    default: return "unknown";
  }
}

export function fleetSections(all: Row[], selected: string | null = null, filters: Filters = NO_FILTERS, procs: ProcessOrphan[] = [], activeChief: string | null = null): FleetSections {
  const rows = visibleRows(all);
  const liveConsole = (name: string | null) => !!name && rows.some((c) => c.role === "console" && c.name === name && isLive(c));
  const finished = (r: Row) => !isLive(r) || (r.role === "cloud" && !liveConsole(chiefOf(r, rows)));
  const mine = (r: Row) => !selected || r.name === selected || chiefOf(r, rows) === selected;
  const orphanOf = (r: Row) => (finished(r) ? null : orphanReason(r, rows));
  const why = (r: Row): [number, string, AttentionOwner] | null => {
    if (finished(r)) return null;
    if (r.marker === "BLOCKED" || r.marker === "FINDING") return reason(r.marker, r.marker);
    const pr = r.pr !== null ? ` · PR ${r.pr}` : "";
    if (r.cloud?.phase === "blocked") return reason("CLOUD-BLOCKED", `CLOUD-BLOCKED · a question on the PR${pr}`);
    if (r.usage?.fill != null && r.usage.fill >= CONTEXT_ATTENTION) return reason("context", `context ${Math.round(r.usage.fill)}%`);
    if (r.cloud?.phase === "done" && !shepherded(r, rows)) return reason("CLOUD-DONE", `CLOUD-DONE · awaiting shepherd${pr}`);
    return null;
  };
  const text = filters.text.trim().toLowerCase();
  const states = (r: Row) => finished(r) ? ["finished"]
    : [r.state === "running" ? "running" : r.state === "waiting" || r.state === "waiting for GO" ? "waiting" : "idle", ...(why(r) ? ["attention"] : []), ...(orphanOf(r) ? ["orphaned"] : [])];
  const shown = (r: Row) => mine(r)
    && (!filters.lanes.length || filters.lanes.includes(laneOf(r)))
    && (!filters.states.length || states(r).some((s) => filters.states.includes(s)))
    && (!text || [r.name, r.ticket ?? "", shortName(r.name)].some((s) => s.toLowerCase().includes(text)));
  const byUrgency = (a: { r: Row; w: [number, string, AttentionOwner?] }, b: { r: Row; w: [number, string, AttentionOwner?] }) =>
    a.w[0] - b.w[0] || newest(recency(a.r), recency(b.r)) || byName(a.r, b.r);

  const running = rows.filter((r) => !finished(r) && !orphanOf(r) && mine(r)).sort(siblingOrder);
  const chiefGroups: FleetSections["running"] = running.filter((r) => r.role === "console")
    .sort((a, b) => newest(recency(a), recency(b)) || byName(a, b))
    .map((c) => ({ console: c, showConsole: shown(c), rows: running.filter((r) => r.role !== "console" && !r.cadence && chiefOf(r, rows) === c.name && shown(r)) }))
    .filter((g) => g.showConsole || g.rows.length > 0);
  const superseded = (g: FleetSections["running"][number]) => !!activeChief && !selected && g.console !== null && g.console.name !== activeChief;
  const groups = chiefGroups.filter((g) => !superseded(g));
  const pastChiefs = chiefGroups.filter(superseded);
  const cadences = running.filter((r) => r.cadence && r.role !== "console" && shown(r));
  const rest = running.filter((r) => r.role !== "console" && !r.cadence && !liveConsole(chiefOf(r, rows)) && shown(r));
  if (rest.length) groups.push({ console: null, showConsole: false, rows: rest });

  const done = rows.filter((r) => finished(r) && shown(r)).sort(finishedOrder);
  const hops: Record<string, Row[]> = {};
  const liveHop = new Map([...pastChiefs, ...groups].flatMap((g) => g.rows).flatMap((r) => { const k = chainKey(r.name); return k ? [[k, r.name] as const] : []; }));
  const chiefs = new Set(done.filter((r) => r.role === "console").map((r) => r.name));
  const rootOf = (r: Row) => {
    let n = r.name;
    for (const seen = new Set<string>(); !seen.has(n); ) {
      seen.add(n);
      const p = rows.find((x) => x.name === n)?.predecessor;
      if (!p || !chiefs.has(p)) break;
      n = p;
    }
    return `console:${n}`;
  };
  const chains = new Map<string, Row[]>();
  for (const r of done) {
    const k = r.role === "console" ? rootOf(r) : chainKey(r.name);
    const live = k && liveHop.get(k);
    if (live) (hops[live] ??= []).unshift(r);
    else if (!k) chains.set(`row:${r.name}`, [r]);
    else chains.set(k, [...(chains.get(k) ?? []), r]);
  }
  const finishedEntries = [...chains.values()].map(([row, ...rest]) => ({ row, hops: rest.reverse() }))
    .sort((a, b) => finishedOrder(a.row, b.row));

  const attention: FleetSections["attention"] = { operator: [], chief: [] };
  for (const { r, w } of rows.filter(shown).flatMap((r) => { const w = why(r); return w ? [{ r, w }] : []; }).sort(byUrgency)) {
    attention[w[2]].push({ row: r, why: w[1] });
  }
  const orphans = rows.filter(shown).flatMap((r) => { const o = orphanOf(r); return o ? [{ r, w: [0, o] as [number, string] }] : []; })
    .sort(byUrgency).map(({ r, w }) => ({ row: r, why: w[1] }));
  const owners = new Set(rows.filter(mine).map((r) => r.name));
  const ownerOf = (p: ProcessOrphan) => rows.find((r) => r.name === p.owner);
  const procShown = (p: ProcessOrphan) => (!selected || p.owner === "orphan" || owners.has(p.owner))
    && (!filters.lanes.length || (!!ownerOf(p) && filters.lanes.includes(laneOf(ownerOf(p)!))))
    && (!text || [p.owner, shortName(p.owner), String(p.pid)].some((s) => s.toLowerCase().includes(text)));
  const processOrphans = procs.filter((p) => p.kind !== "wait" && p.kind !== "t3" && procShown(p) && (!filters.states.length || filters.states.includes("orphaned")));
  const waits = procs.filter((p) => p.kind === "wait" && procShown(p) && !filters.states.length);
  const live = [...[...groups, ...pastChiefs].flatMap((g) => [...(g.showConsole && g.console ? [g.console] : []), ...g.rows]), ...cadences];
  return {
    attention, orphans, processOrphans, waits, running: groups, pastChiefs, cadences, finished: finishedEntries, hops,
    counts: {
      running: live.filter((r) => r.state === "running").length, waiting: live.filter((r) => r.state === "waiting for GO").length,
      attention: attention.operator.length + attention.chief.length, orphaned: orphans.length + processOrphans.length, finished: finishedEntries.length,
      shown: rows.filter(shown).length, live: rows.filter((r) => !finished(r) && shown(r)).length, total: rows.filter(mine).length,
    },
  };
}

export function chiefCounts(rows: Row[], chief: string, procs: ProcessOrphan[] = []): { running: number; go: number; attention: number; orphaned: number } {
  const c = fleetSections(rows, chief, NO_FILTERS, procs.filter((p) => p.owner !== "orphan")).counts;
  return { running: c.running, go: c.waiting, attention: c.attention, orphaned: c.orphaned };
}

export function filterCount(rows: Row[], f: Filters, procs: ProcessOrphan[] = [], t3 = 0): number {
  const s = fleetSections(rows, null, f, procs);
  return s.counts.live + (f.states.includes("orphaned") ? s.processOrphans.length : 0) + (f.lanes.includes("t3") ? t3 : 0);
}

export function shortName(name: string): string {
  const c = /-\d{4}-\d{2}-\d{2}([A-Z]+-.*-(?:console|chief))$/.exec(name);
  if (c) return c[1];
  const l = /^[A-Z][A-Z0-9]+-\d+-(N\d+[a-z]?)-(.+?)(?:-\d{4}-\d{2}-\d{2})?(-RESUME)?$/.exec(name);
  return l ? `${l[1]} ${l[2]}${l[3] ? " (resume)" : ""}` : name;
}

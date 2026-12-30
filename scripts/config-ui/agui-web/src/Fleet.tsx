// the live rows render as a tree under the operator (a worker under its chief, a chief beside the one
// it succeeded), each with its subagents, context fill and token usage; a parent or successor name jumps to its row.
// a cloud session (no local process) is a row of role "cloud" under its chief, with its local
// shepherd worker under it: its PR, its CLOUD-DONE phase and session link, and tokens said to be not measured.
// the fleet landing — /agui/ with a token and no run. Every live session (chiefs, workers, judges,
// interactive sessions) from GET /api/agui/fleet, polled; a row opens that session's run stream. A
// worker's row also links to the chief's Health page, whose workers card reads the same handover docs.
// sections from fleet-model's fleetSections — Needs you, Needs the chief, Orphans, Running per live chief, and
// Finished (closed by default) — narrowed by the page's filter bar. A card is one line: its name opens the session's run
// page, its chevron expands it in place to the status (left) and lineage (right) columns.
import { useEffect, useMemo, useState, type ReactNode } from "react";
// @ts-expect-error: plain ES module shared with the chief (no types).
import { pageHref, STALE_LINK } from "../../public/nav.js";
import { FLEET_URL } from "./stream";
import { startPoll } from "./poll";
import { FleetFilterBar } from "./FleetMenu";
import { activeBoardName, boardChiefOf, chainKey, chiefCounts, cloudPhase, consoleHash, fleetSections, rowHref, runHash, shortName, t3Board, t3Visible, type Filters, type ProcessOrphan, type Row, type T3Counts, type T3Group, type T3Node, type T3Roll, type T3Thread, type T3Tree } from "./fleet-model";
import { BoardContext, cardOf, DrawerView, IncomingQueue, Legend, SectionsStrip, StageDots, StateChip, Swatch, Trends, useBoard, useBoardCtx, useDrawerKeys, useRollup, type BoardCtx, type Panel } from "./Board";
import { joinBoard, needsShown, openAt, parseView, viewHash, type Drawer, type Stage } from "./board-model";
import { EMPTY_FILTERS, FILTER_KEY, readFilters, type ViewFilters } from "./fleet-filters";
export { rowHref, orphanReason, visibleRows, consoleGroups, type Row } from "./fleet-model";
type Node = { row: Row; kids: Node[] };

function forest(rows: Row[]): Node[] {
  const live = new Set(rows.map((r) => r.name));
  const placed = new Set<Row>();
  const grow = (r: Row): Node => {
    placed.add(r);
    return { row: r, kids: rows.filter((k) => k.parent === r.name && !placed.has(k)).map(grow) };
  };
  const out = rows.filter((r) => !r.parent || !live.has(r.parent)).map(grow);
  for (const r of rows) if (!placed.has(r)) out.push(grow(r));
  return out;
}

const k = (n: number) => (n >= 1e6 ? `${(n / 1e6).toFixed(1)}M` : n >= 1e3 ? `${(n / 1e3).toFixed(1)}k` : String(n));
type Fleet = { census: "ok" | "degraded" | "unavailable"; generatedAt: number; sessions: Row[]; processOrphans?: ProcessOrphan[] | null; t3Threads?: T3Thread[] | null; t3Tree?: T3Tree | null; t3Counts?: T3Counts | null };

const POLL_MS = 5000;
const CLS: Record<Row["state"], string> = { running: "running", idle: "idle", waiting: "waiting", "waiting for GO": "waiting", wrapped: "finished", unknown: "idle" };
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? "" : "s"}`;
const LOUD = new Set(["BLOCKED", "FINDING", "HALTED", "PARKED-BANK", "PARKED-USAGE"]);

const ago = (ms: number) => {
  const s = Math.max(0, Math.round(ms / 1000));
  return s < 60 ? `${s}s ago` : s < 3600 ? `${Math.floor(s / 60)}m ago` : `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m ago`;
};
const mins = (m: number) => (m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${m % 60}m`);
const since = (at: number | null, now: number) => (at === null ? "?" : mins(Math.max(0, Math.floor((now - at) / 60000))));

export type FleetState = { fleet: Fleet | null; error: string | null; asOf?: number };

export function useFleet(token: string | null): FleetState {
  const [st, setSt] = useState<FleetState>({ fleet: null, error: null });
  useEffect(() => {
    if (!token) return;
    return startPoll<Fleet>({
      url: FLEET_URL, token,
      onData: (f, asOf) => setSt({ fleet: f, error: null, asOf }),
      onFresh: (asOf) => setSt((v) => ({ ...v, error: null, asOf })),
      onError: (error) => setSt((v) => ({ ...v, error })),
      describe: (status) => status === 401 ? STALE_LINK : `the server answered ${status}`,
    });
  }, [token]);
  return st;
}

export function useOpen(key: string, initial: boolean): [boolean, (open: boolean) => void] {
  const [open, setOpen] = useState(() => {
    try { const v = localStorage.getItem(`fleet-open:${key}`); return v === null ? initial : v === "1"; } catch { return initial; }
  });
  return [open, (o) => { setOpen(o); try { localStorage.setItem(`fleet-open:${key}`, o ? "1" : "0"); } catch { } }];
}

export { EMPTY_FILTERS, type ViewFilters };
const FILTER_EVENT = "fleet-filters";
export function useFilters(): [ViewFilters, (f: ViewFilters) => void] {
  const [f, setF] = useState(readFilters);
  useEffect(() => {
    const on = (e: Event) => setF((e as CustomEvent<ViewFilters>).detail);
    window.addEventListener(FILTER_EVENT, on);
    return () => window.removeEventListener(FILTER_EVENT, on);
  }, []);
  return [f, (n) => {
    try { localStorage.setItem(FILTER_KEY, JSON.stringify(n)); } catch { }
    window.dispatchEvent(new CustomEvent(FILTER_EVENT, { detail: n }));
  }];
}
export const filtering = (f: Filters) => f.lanes.length > 0 || f.states.length > 0 || f.text.trim() !== "";
export const roleLabel = (role: string) => role === "console" ? "chief" : role === "worker" ? "worker" : role;

function Section({ id, title, count, initial, force = false, className, children }: { id: string; title: string; count: number; initial: boolean; force?: boolean; className?: string; children: ReactNode }) {
  const [open, setOpen] = useOpen(id, initial);
  return (
    <details className={`fleet-sec ${className ?? ""}`} id={`fleet-sec-${id}`} open={force || open} onToggle={(e) => setOpen(e.currentTarget.open)} aria-label={title}>
      <summary><span>{title}</span> <span className="fleet-count">{count}</span></summary>
      {children}
    </details>
  );
}

export function FleetPage({ token, state, console: selected = null }: { token: string; state: FleetState; console?: string | null }) {
  const { fleet, error, asOf } = state;
  const readAt = asOf ?? fleet?.generatedAt ?? 0;
  const [now, setNow] = useState(Date.now());
  const [filters] = useFilters();

  useEffect(() => {
    const tick = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(tick);
  }, []);

  const all = fleet?.sessions ?? [];
  const tree = fleet?.t3Tree ?? null;
  const t3b = useMemo(() => t3Board(tree), [tree]);
  const activeChief = tree?.chief?.id ?? null;
  const s = fleetSections(all, selected, filters, fleet?.processOrphans ?? [], activeChief);
  const { counts } = s;
  const unavailable = fleet?.census === "unavailable";
  const known = !selected || all.some((r) => r.name === selected || r.console === selected || r.parent === selected);

  const boardChief = boardChiefOf(all, activeBoardName(tree), selected);
  const { board, error: boardError } = useBoard(token, boardChief);
  const rollup = useRollup(token);
  const joined = useMemo(() => (board ? joinBoard(all, board) : []), [all, board]);
  const needs = needsShown(joined, all, filters).filter((j) => !s.attention.operator.some((a) => a.row.name === j.row?.name));
  const [tab, setTab] = useState(() => parseView(location.hash).tab);
  const initial = parseView(location.hash).k;
  const [drawer, setDrawer] = useState<Drawer | null>(initial ? openAt(null, initial.worker, initial.stage) : null);
  const [panel, setPanel] = useState<Panel | null>(initial ? { kind: "worker" } : null);
  useEffect(() => {
    const h = viewHash(token, selected, tab, panel?.kind === "worker" && drawer ? { worker: drawer.worker, stage: drawer.stage } : null);
    if (h !== location.hash) history.replaceState(null, "", h);
  }, [token, selected, tab, drawer, panel]);
  const closeDrawer = () => { setDrawer(null); setPanel(null); };
  const workerOrder = joined.map((j) => j.worker.worker);
  useDrawerKeys(drawer, panel, workerOrder, setDrawer, closeDrawer);
  const ctx: BoardCtx = useMemo(() => ({
    board, cards: new Map(joined.flatMap((j) => (j.row ? [[j.row.name, j] as const] : []))),
    open: (worker, stage = "live") => { setDrawer((d) => openAt(d, worker, stage as Stage)); setPanel({ kind: "worker" }); },
  }), [board, joined]);
  return (
    <BoardContext.Provider value={ctx}>
      <header className="top">
        {selected && <a className="fleet-back" href={`#t=${encodeURIComponent(token)}`}>← Back to Fleet</a>}
        <span className="brand">himmel</span>
        <span className="run">{selected ?? "Fleet"}</span>
        <span className={`state ${error ? "error" : fleet ? "running" : "idle"}`} role="status">{error ? "stopped" : fleet ? "live" : "connecting"}</span>
        {fleet && !unavailable && <span className={`meta${error ? " stale" : ""}`}>
          <Jump to="running">{`${counts.running} running`}</Jump>
          {` · ${counts.waiting} waiting for GO · `}
          {counts.attention > 0 ? <Jump to={s.attention.operator.length ? "attention" : "attention-chief"} className="fleet-attn-count">{`${counts.attention} need attention`}</Jump> : "0 need attention"}
          {" · "}
          {counts.orphaned > 0 ? <Jump to="orphans" className="fleet-orphan-count">{`${counts.orphaned} orphaned`}</Jump> : "0 orphaned"}
          {" · "}<Jump to="finished">{`${counts.finished} finished`}</Jump>
          {filtering(filters) && ` · showing ${counts.shown} of ${counts.total} (filters on)`}
          {` · updated ${ago(now - readAt)}`}
        </span>}
      </header>
      <main className="fleet" aria-label="Fleet">
        {error && (fleet
          ? <p className="run-error fleet-stale" role="alert">The fleet view stopped: {error}. Showing the snapshot from {ago(now - readAt)}.</p>
          : <p className="run-error" role="alert">The fleet view stopped: {error}.</p>)}
        {unavailable && <p className="run-error" role="alert">The process census failed: this list is not the fleet.</p>}
        {fleet?.census === "degraded" && <p className="quiet">Some sessions could not be read; the list may be incomplete.</p>}
        {!fleet && !error && <div className="fleet-skel" aria-hidden="true"><i /><i /><i /></div>}
        {selected && fleet && !known && <p className="quiet">Chief not found: {selected}. <a href={`#t=${encodeURIComponent(token)}`}>The whole fleet</a></p>}
        <div className="bd-tr">
          <nav className="bd-tabs" aria-label="Fleet views">
            {(["fleet", "trends"] as const).map((t) => <button key={t} type="button" aria-current={tab === t ? "page" : undefined} onClick={() => setTab(t)}>{t === "fleet" ? "Fleet" : "Trends"}</button>)}
          </nav>
          {boardChief && <span className="bd-aside">chief <b>{boardChief}</b>{board && ` · read ${board.generated_at.slice(11, 16)}`}</span>}
          {boardChief && boardError && tab === "fleet" && <span className="quiet" role="status">{`board: ${boardError}`}</span>}
        </div>
        {tab === "trends" && <Trends board={board} boardError={boardError} rollup={rollup} chief={boardChief} onCard={(card) => setPanel({ kind: "card", card })} />}
        {tab === "fleet" && board && <Legend board={board} groups={["verb", "stage", "state"]} />}
        {tab === "fleet" && board && <SectionsStrip sections={board.sections} error={board.sections_error} />}
        {tab === "fleet" && <>
        {fleet && <FleetFilterBar rows={all} procs={fleet.processOrphans} t3={tree?.nodes.length ?? fleet.t3Threads?.filter((t) => t.state !== "settled").length ?? 0} />}
        <details className="bd-legend">
          <summary>Session state legend</summary>
          <p><span className="state running">running</span>: busy · <span className="state waiting">waiting</span>: background shell · <span className="state waiting">waiting for GO</span>: ready for the chief · <span className="state idle">idle</span>: at the prompt · wrapped: finished · unknown: state unavailable</p>
        </details>
        {s.attention.operator.length > 0 && <Section id="attention" title="Needs you" count={s.attention.operator.length} initial={true} className="fleet-attention bd-need">
          <Attention label="Needs you" items={s.attention.operator} needs={[]} token={token} now={now} />
        </Section>}
        {(s.attention.chief.length > 0 || needs.length > 0) && <Section id="attention-chief" title="Needs the chief" count={s.attention.chief.length + needs.length} initial={true} className="fleet-attention">
          <Attention label="Needs the chief" items={s.attention.chief} needs={needs} token={token} now={now} />
        </Section>}
        {fleet && (s.orphans.length > 0 || s.processOrphans.length > 0 || fleet.processOrphans === null) &&
          <Section id="orphans" title="Orphans" count={counts.orphaned} initial={true} className="fleet-orphans">
            <Orphans sessions={s.orphans} procs={s.processOrphans} unread={fleet.processOrphans === null} token={token} now={now} />
          </Section>}
        {fleet && s.waits.length > 0 && <Section id="waits" title="Long-lived waits" count={s.waits.length} initial={false} className="fleet-waits">
          <Waits waits={s.waits} now={now} />
        </Section>}
        {fleet && t3Visible(filters) && <Section id="t3-threads" title="T3 threads" count={fleet.t3Counts?.total ?? tree?.nodes.length ?? fleet.t3Threads?.filter((t) => t.state !== "settled").length ?? 0} initial={true} className="fleet-t3">
          <T3LiveCounts counts={fleet.t3Counts ?? null} />
          {tree ? <T3Fleet tree={tree} rows={all} token={token} /> : <T3Threads threads={fleet.t3Threads ?? null} />}
        </Section>}
        {fleet && !unavailable && <Section id="running" title="Running" count={s.running.reduce((n, g) => n + g.rows.length, 0)} initial={true}>
          {s.running.length === 0 && <p className="quiet">{`No running sessions${filtering(filters) ? " match the filters" : ""}.${counts.finished > 0 ? ` ${counts.finished} finished below.` : ""}`}</p>}
          {s.running.map((g) => <ConsoleGroup key={g.console?.name ?? "-"} group={g} all={all} hops={s.hops} token={token} now={now}
            counts={g.console ? chiefCounts(all, g.console.name, fleet.processOrphans ?? []) : null} selected={selected} />)}
        </Section>}
        {fleet && (s.pastChiefs.length > 0 || (t3Visible(filters) && t3b.past.length > 0)) && <Section id="past-chiefs" title="Past chiefs" count={s.pastChiefs.length + (t3Visible(filters) ? t3b.past.length : 0)} initial={false} className="fleet-past">
          {s.pastChiefs.map((g) => <ConsoleGroup key={g.console?.name ?? "-"} group={g} all={all} hops={s.hops} token={token} now={now}
            counts={g.console ? chiefCounts(all, g.console.name, fleet.processOrphans ?? []) : null} selected={selected} />)}
          {t3Visible(filters) && t3b.past.map((g) => <T3Chief key={g.node.threadId} group={g} name={g.node.title} initial={false} rows={all} token={token} />)}
        </Section>}
        {fleet && !unavailable && s.cadences.length > 0 && <Section id="cadences" title="Cadences" count={s.cadences.length} initial={true} className="fleet-cadences">
          <ul className="fleet-rows fleet-tree" aria-label="Cadence sessions">
            {s.cadences.map((r) => <FleetNode key={r.name} node={{ row: r, kids: [] }} live={all} hops={s.hops} token={token} now={now} />)}
          </ul>
        </Section>}
        {s.finished.length > 0 && <Section id="finished" title="Finished" count={counts.finished} initial={false} force={filters.finished} className="fleet-closed">
          <Finished entries={s.finished} token={token} now={now} />
        </Section>}
        {(board?.queue || boardError) && <IncomingQueue queue={board?.queue} boardError={boardError} />}
        </>}
      </main>
      {board && <DrawerView token={token} board={board} joined={joined} drawer={drawer} panel={panel} now={now} set={setDrawer} setPanel={setPanel} close={closeDrawer} />}
    </BoardContext.Provider>
  );
}

function Jump({ to, className, children }: { to: string; className?: string; children: ReactNode }) {
  return <button type="button" className={`fleet-jump ${className ?? ""}`} onClick={() => {
    const el = document.getElementById(`fleet-sec-${to}`) as HTMLDetailsElement | null;
    if (!el) return;
    el.open = true;
    el.scrollIntoView({ block: "start" });
  }}>{children}</button>;
}

function ChiefCounts({ counts }: { counts: ReturnType<typeof chiefCounts> }) {
  const text = [`${counts.running} running`, `${counts.go} waiting for GO`, counts.attention > 0 && `${counts.attention} attention`, counts.orphaned > 0 && `${counts.orphaned} orphaned`].filter(Boolean).join(" · ");
  return <small className="fleet-chief-counts">{text}</small>;
}

function ConsoleGroup({ group, all, hops, token, now, counts, selected }: { group: ReturnType<typeof fleetSections>["running"][number]; all: Row[]; hops: Record<string, Row[]>; token: string; now: number; counts: ReturnType<typeof chiefCounts> | null; selected: string | null }) {
  const name = group.console?.name ?? "Other sessions";
  const [open, setOpen] = useOpen(`console:${name}`, true);
  const cloud = group.rows.filter((r) => r.role === "cloud").length;
  const kids = forest(group.rows);
  return (
    <details className="fleet-chief" open={open} onToggle={(e) => setOpen(e.currentTarget.open)} aria-label={name}>
      <summary><h2>{name}</h2><span className="fleet-count">{[plural(group.rows.length - cloud, "session"), cloud > 0 && `${cloud} cloud`].filter(Boolean).join(" · ")}</span>
        {group.console && counts && <>
          <ChiefCounts counts={counts} />
          <a className="chief-page" href={consoleHash(token, group.console.name)} aria-current={selected === group.console.name ? "page" : undefined} onClick={(e) => e.stopPropagation()}>chief page</a>
        </>}
      </summary>
      <ul className="fleet-rows fleet-tree" aria-label="Live sessions">
        {group.console && group.showConsole
          ? <FleetNode node={{ row: group.console, kids }} live={all} hops={hops} token={token} now={now} />
          : kids.map((n) => <FleetNode key={n.row.name} node={n} live={all} hops={hops} token={token} now={now} />)}
      </ul>
    </details>
  );
}

function FleetNode({ node, live, hops, token, now }: { node: Node; live: Row[]; hops: Record<string, Row[]>; token: string; now: number }) {
  return (
    <li className="fleet-node">
      <FleetRow row={node.row} live={live} hops={hops[node.row.name] ?? []} token={token} now={now} />
      {node.kids.length > 0 && (
        <ul className="fleet-rows fleet-kids" aria-label={`Under ${node.row.name}`}>
          {node.kids.map((n) => <FleetNode key={n.row.name} node={n} live={live} hops={hops} token={token} now={now} />)}
        </ul>
      )}
    </li>
  );
}

function NameLink({ row, token, className = "" }: { row: Row; token: string; className?: string }) {
  const href = rowHref(token, row);
  const name = <span className="fleet-name" title={row.name}>{shortName(row.name)}</span>;
  return href ? <a className={`fleet-head ${className}`} href={href} {...(row.run ? {} : { target: "_blank", rel: "noreferrer" })}>{name}</a> : <span className={`fleet-head ${className}`}>{name}</span>;
}

function Attention({ label, items, needs, token, now }: { label: string; items: ReturnType<typeof fleetSections>["attention"]["chief"]; needs: ReturnType<typeof joinBoard>; token: string; now: number }) {
  const ctx = useBoardCtx();
  return <ul className="fleet-attn-list" aria-label={label}>
    {needs.map(({ worker, need }) => ctx.board && need && <li key={`need:${worker.worker}`} className="fleet-attn bd-need-row">
      <Swatch board={ctx.board} group="verb" k={need.verb} />
      {" · "}<button type="button" className="bd-link" onClick={() => ctx.open(worker.worker, worker.stage)}>{worker.worker}</button>
      {` · ${need.action}`}
      {need.since && <span className="fleet-age">{` · ${ago(now - Date.parse(need.since))}`}</span>}
    </li>)}
    {items.map((a) => {
      const at = a.row.activity?.at;
      return <li key={a.row.name} className="fleet-attn">
        <span className={`fleet-why${a.why === "BLOCKED" || a.why.startsWith("CLOUD-BLOCKED") ? " fail" : ""}`}>{a.why}</span>
        {" · "}<NameLink row={a.row} token={token} />
        {a.row.ticket && !shortName(a.row.name).includes(a.row.ticket) && ` · ${a.row.ticket}`}
        {a.row.console && a.row.console !== a.row.name && ` · ${shortName(a.row.console)}`}
        {at !== undefined && <span className="fleet-age">{` · ${ago(now - at)}`}</span>}
        {a.row.usage?.fill != null && a.why.startsWith("context") && <Meter fill={a.row.usage.fill} />}
      </li>;
    })}
  </ul>;
}

function Orphans({ sessions, procs, unread, token, now }: { sessions: ReturnType<typeof fleetSections>["orphans"]; procs: ProcessOrphan[]; unread: boolean; token: string; now: number }) {
  return <>
    {sessions.length > 0 && <ul className="fleet-orphan-list" aria-label="Orphan sessions">
      {sessions.map((o) => <li key={o.row.name} className="fleet-orphan" id={rowId(o.row.name)} tabIndex={-1}>
        <NameLink row={o.row} token={token} />
        <span className="fleet-kind">{o.row.role}</span>
        {o.row.ticket && <span className="fleet-age">{o.row.ticket}</span>}
        <span className="fleet-why fail">{o.why}</span>
        {o.row.runtime && <span className="fleet-age">{mins(Math.floor(Math.max(0, now - o.row.runtime.startedAt) / 60000))}</span>}
        <span className="fleet-action">adopt via relay / close</span>
      </li>)}
    </ul>}
    {procs.length > 0 && <table className="fleet-procs" aria-label="Orphan processes">
      <thead><tr><th>pid</th><th>owner</th><th>age</th><th>action</th></tr></thead>
      <tbody>{procs.map((p) => <tr key={p.pid}>
        <td>{p.pid}</td>
        <td className={p.owner === "orphan" || p.kind === "stuck" ? "fleet-why fail" : ""}>{p.kind === "stuck" && <b>STUCK </b>}{p.owner === "orphan" ? "no live session above it" : shortName(p.owner)}</td>
        <td>{since(p.startedAt, now)}</td>
        <td className="fleet-action">{p.kind === "stuck" ? "its pgrep -f pattern matches this wrapper, so the wait never ends; " : ""}{p.owner === "orphan" ? `close: kill ${p.pid}` : "ask the owning session to TaskStop"}</td>
      </tr>)}</tbody>
    </table>}
    {procs.length > 0 && <p className="quiet">Shell-tool wrappers older than 30 minutes (TICK_ORPHAN_MIN), as the chief tick reports them.</p>}
    {unread && <p className="quiet">The process-orphan inventory could not be read this poll.</p>}
  </>;
}

function Waits({ waits, now }: { waits: ProcessOrphan[]; now: number }) {
  return <table className="fleet-procs" aria-label="Long-lived waits">
    <thead><tr><th>pid</th><th>owner</th><th>age</th></tr></thead>
    <tbody>{waits.map((p) => <tr key={p.pid}><td>{p.pid}</td><td>{shortName(p.owner)}</td><td>{since(p.startedAt, now)}</td></tr>)}</tbody>
  </table>;
}

const T3_ORDER: Record<T3Thread["state"], number> = { running: 0, blocked: 1, waiting: 2, finished: 3, settled: 4 };
function T3LiveCounts({ counts }: { counts: T3Counts | null }) {
  if (!counts) return <p className="quiet">T3 provider and role counts unavailable.</p>;
  if (!counts.total) return <p className="quiet">0 live T3 threads.</p>;
  const roles = Object.keys(counts.byRole).sort();
  return <table className="fleet-procs" aria-label="Live T3 threads by provider and role">
    <thead><tr><th>Provider</th>{roles.map((role) => <th key={role}>{role.replaceAll("_", " ")}</th>)}<th>Total</th></tr></thead>
    <tbody>{Object.entries(counts.byProvider).sort(([a], [b]) => a.localeCompare(b)).map(([provider, total]) => <tr key={provider}>
      <th scope="row">{provider}</th>{roles.map((role) => <td key={role}>{Object.hasOwn(counts.byProviderRole[provider] ?? {}, role) ? counts.byProviderRole[provider][role] : 0}</td>)}<td>{total}</td>
    </tr>)}
    <tr><th scope="row">Total</th>{roles.map((role) => <td key={role}>{counts.byRole[role]}</td>)}<td>{counts.total}</td></tr></tbody>
  </table>;
}
function T3Threads({ threads }: { threads: T3Thread[] | null }) {
  if (threads === null) return <p className="quiet" role="status">The T3 thread list could not be read.</p>;
  const rows = [...threads].sort((a, b) => T3_ORDER[a.state] - T3_ORDER[b.state] || (b.updatedAt ?? 0) - (a.updatedAt ?? 0));
  return <table className="fleet-procs" aria-label="T3 threads">
    <thead><tr><th>thread</th><th>state</th><th>provider</th><th>age</th><th>pids</th></tr></thead>
    <tbody>{rows.map((t) => <tr key={t.threadId}>
      <td title={t.threadId}>{t.title || t.threadId}</td>
      <td><span className={`state ${t.state === "running" ? "running" : t.state === "settled" || t.state === "finished" ? "idle" : "waiting"}`}>{t.state}</span>{t.waitingOn && ` on a ${t.waitingOn}`}</td>
      <td>{t.provider ?? ""}</td><td>{since(t.createdAt, Date.now())}</td><td>{t.pids.join(", ")}</td>
    </tr>)}</tbody>
  </table>;
}

const T3_CLS: Record<T3Node["state"], string> = { running: "running", waiting: "waiting", blocked: "blocked", finished: "idle" };
const WAITS_FOR: Record<string, string> = { answer: "waiting for an answer", GO: "waiting for the GO", CI: "waiting on CI", unknown: "waiting, for what is not known" };
const t3Word = (n: T3Node) => n.state === "running" ? "working" : n.state === "blocked" ? "failed" : n.state === "finished" ? "finished" : WAITS_FOR[n.waits ?? "unknown"] ?? `waiting on a ${n.waits}`;
const rollText = (r: T3Roll) => [
  `${r.running} working`, `${r.waiting} waiting`, `${r.finished} finished`, r.failed > 0 && `${r.failed} failed`, r.judges > 0 && plural(r.judges, "judge"), r.maintainers > 0 && plural(r.maintainers, "maintainer"),
  `${plural(r.openPrs, "open PR")}`, `${r.waitingGo} waiting on GO`,
].filter(Boolean).join(" · ");
const t3Tip = (n: T3Node) => [n.threadId, n.instance, n.model].filter(Boolean).join(" · ");

function T3Leaf({ n, rows, token }: { n: T3Node; rows: Row[]; token: string }) {
  const bctx = useBoardCtx();
  const local = n.ticket ? rows.find((r) => r.ticket === n.ticket && r.run) : undefined;
  const worker = n.ticket ? bctx.board?.workers.find((w) => w.ticket === n.ticket) : undefined;
  const pr = n.prs.find((p) => p.open) ?? n.prs[0];
  const cls = T3_CLS[n.state];
  return (
    <li className="fleet-node">
      <div className={`fleet-row ${cls}`}>
        <div className="fleet-line">
          <span className={`fleet-dot ${cls}`} aria-hidden="true" />
          <span className="fleet-who">
            <span className="fleet-name" title={t3Tip(n)}>{n.title || n.ticket || "thread"}</span>
            <span className="fleet-chip">{n.role}</span>
          </span>
          <span className="fleet-act">{`changed ${since(n.updatedAt, Date.now())} ago · age ${since(n.createdAt, Date.now())}`}</span>
          <span className="fleet-actions">
            {local && <a className="fleet-link" href={rowHref(token, local) ?? undefined}>open</a>}
            {pr && (pr.url ? <a className="fleet-link" href={pr.url} target="_blank" rel="noreferrer">{`PR ${pr.number}`}</a> : <span className="fleet-age">{`PR ${pr.number}`}</span>)}
            {worker && <button type="button" className="bd-link" onClick={() => bctx.open(worker.worker, worker.stage)}>brief</button>}
          </span>
          <span className={`state ${cls}`}>{t3Word(n)}</span>
        </div>
      </div>
    </li>
  );
}

function T3Sub({ sub, rows, token, bulk }: { sub: T3Group["subs"][number]; rows: Row[]; token: string; bulk: { n: number; open: boolean } }) {
  const [open, setOpen] = useOpen(`t3sub:${sub.node.threadId}`, false);
  useEffect(() => { if (bulk.n > 0) setOpen(bulk.open); }, [bulk.n]);
  return (
    <li className="fleet-node">
      <details className="fleet-sub" open={open} onToggle={(e) => setOpen(e.currentTarget.open)} aria-label={sub.node.title}>
        <summary>
          <span className="fleet-name" title={t3Tip(sub.node)}>{sub.node.title}</span>
          <span className="fleet-chip">{sub.node.role}</span>
          <small className="fleet-chief-counts">{rollText(sub.roll)}</small>
          <span className={`state ${T3_CLS[sub.node.state]}`}>{t3Word(sub.node)}</span>
        </summary>
        <ul className="fleet-rows fleet-kids" aria-label={`Under ${sub.node.title}`}>
          {sub.leaves.map((n) => <T3Leaf key={n.threadId} n={n} rows={rows} token={token} />)}
        </ul>
      </details>
    </li>
  );
}

function T3Chief({ group, name, initial, rows, token }: { group: T3Group; name: string; initial: boolean; rows: Row[]; token: string }) {
  const [open, setOpen] = useOpen(`t3chief:${group.node.threadId}`, initial);
  const [bulk, setBulk] = useState({ n: 0, open: false });
  const stop = (e: { preventDefault(): void; stopPropagation(): void }) => { e.preventDefault(); e.stopPropagation(); };
  return (
    <details className="fleet-chief" open={open} onToggle={(e) => setOpen(e.currentTarget.open)} aria-label={name}>
      <summary>
        <h2 title={t3Tip(group.node)}>{name}</h2>
        <span className="fleet-count">{[plural(group.subs.length, "sub-chief"), plural(group.roll.total, "worker")].join(" · ")}</span>
        <small className="fleet-chief-counts">{rollText(group.roll)}</small>
        {group.subs.length > 0 && <span className="fleet-bulk">
          <button type="button" className="fleet-more-btn" onClick={(e) => { stop(e); setOpen(true); setBulk((b) => ({ n: b.n + 1, open: true })); }}>expand sub-chiefs</button>
          <button type="button" className="fleet-more-btn" onClick={(e) => { stop(e); setBulk((b) => ({ n: b.n + 1, open: false })); }}>collapse sub-chiefs</button>
        </span>}
      </summary>
      <ul className="fleet-rows fleet-tree" aria-label="T3 sub-chiefs and workers">
        {group.subs.map((s) => <T3Sub key={s.node.threadId} sub={s} rows={rows} token={token} bulk={bulk} />)}
        {group.direct.map((n) => <T3Leaf key={n.threadId} n={n} rows={rows} token={token} />)}
      </ul>
    </details>
  );
}

function T3Fleet({ tree, rows, token }: { tree: T3Tree; rows: Row[]; token: string }) {
  const board = t3Board(tree);
  if (board.total === 0) return <p className="quiet">0 live T3 threads.</p>;
  return <>
    {tree.chief && board.active.length === 0 && <p className="quiet" role="status">{`The registered chief ${tree.chief.id} has no live T3 thread.`}</p>}
    {board.active.map((g) => <T3Chief key={g.node.threadId} group={g} name={tree.chief?.id ?? g.node.title} initial={true} rows={rows} token={token} />)}
    {board.loose.length > 0 && <ul className="fleet-rows fleet-tree" aria-label="T3 workers with no live parent">
      {board.loose.map((n) => <T3Leaf key={n.threadId} n={n} rows={rows} token={token} />)}
    </ul>}
  </>;
}

const FINISHED_PAGE = 20;
function Finished({ entries, token, now }: { entries: ReturnType<typeof fleetSections>["finished"]; token: string; now: number }) {
  const [all, setAll] = useState(false);
  const shown = all ? entries : entries.slice(0, FINISHED_PAGE);
  return <>
    <ul className="fleet-rows fleet-finished" aria-label="Finished sessions">{shown.map(({ row: r, hops }) => {
      const end = r.runtime?.endedAt ?? r.lastSeenAt ?? null;
      const how = r.cloud ? PHASE[r.cloud.phase] : r.state === "wrapped" ? "wrapped" : r.lock === "released" ? "ended · lock released" : "ended";
      return <li key={r.name} className={`fleet-row finished ${CLS[r.state]}`} id={rowId(r.name)} tabIndex={-1}>
        <span className="fleet-who">
          <NameLink row={r} token={token} />
          <span className="fleet-role">{[r.role === "console" && hops.length > 0 ? "chiefs" : roleLabel(r.role), r.ticket].filter(Boolean).join(" · ")}</span>
          {hops.length > 0 && <span className="fleet-hops">{`${hops.length + 1} hops: `}{hops.map((h, i) => <span key={h.name}>{i > 0 && ", "}<HopLink row={h} token={token} /></span>)}</span>}
        </span>
        <span className="fleet-meta">
          {how}{end !== null && ` ${ago(now - end)}`}
          {r.pr !== null && <>{" · "}<PrLink row={r} /></>}
        </span>
      </li>;
    })}</ul>
    {!all && entries.length > FINISHED_PAGE && <button type="button" className="fleet-more-btn" onClick={() => setAll(true)}>{`Show all ${entries.length}`}</button>}
  </>;
}

const PrLink = ({ row }: { row: Row }) => row.prUrl?.startsWith("https://") ? <a href={row.prUrl} target="_blank" rel="noreferrer">{`PR ${row.pr}`}</a> : <>{`PR ${row.pr}`}</>;
const HopLink = ({ row, token }: { row: Row; token: string }) => row.run ? <a href={runHash(token, row.run)} title={row.name}>{shortName(row.name)}</a> : <span title={row.name}>{shortName(row.name)}</span>;

const rowId = (name: string) => `fleet-${name}`;

function Rel({ name, live }: { name: string; live: Row[] }) {
  const r = live.find((x) => x.name === name);
  if (!r || r.live === false || r.state === "wrapped") return <span title={name}>{`${shortName(name)} (${r ? "finished" : "not live"})`}</span>;
  return (
    <button type="button" className="fleet-rel" title={name} onClick={() => {
      const el = document.getElementById(rowId(r.name));
      for (let d = el?.parentElement?.closest("details"); d; d = d.parentElement?.closest("details")) d.open = true;
      el?.scrollIntoView({ block: "center" });
      el?.focus();
    }}>{shortName(name)}</button>
  );
}

function Lineage({ row, live }: { row: Row; live: Row[] }) {
  const up: string[] = [];
  for (let p = row.parent; p && !up.includes(p) && p !== row.name && up.length < 8; p = live.find((x) => x.name === p)?.parent ?? null) up.unshift(p);
  return <span className="fleet-graph">
    {"operator"}
    {up.map((p) => <span key={p}>{" › "}<Rel name={p} live={live} /></span>)}
    {" › "}<b>{shortName(row.name)}</b>
  </span>;
}

function Meter({ fill }: { fill: number }) {
  return <span className={`fleet-meter ${fill >= 90 ? "fail" : fill >= 75 ? "warn" : "ok"}`} aria-hidden="true"><i style={{ width: `${Math.min(100, fill)}%` }} /></span>;
}

function usageText(u: NonNullable<Row["usage"]>): string {
  const fill = u.fill === null ? "context not measured" : `context ${u.fill}% of ${k(u.ceiling)} (${u.ceilingFrom === "autocompact" ? "autocompact" : "model window"})`;
  return `${fill} · ${u.calls} call${u.calls === 1 ? "" : "s"} · in ${k(u.input)} · out ${k(u.output)} · cache read ${k(u.cacheRead)} · cache write ${k(u.cacheCreate)} · cost-eq ${u.costEq === null ? "not priced" : k(u.costEq)}`;
}

const PHASE: Record<NonNullable<Row["cloud"]>["phase"], string> = {
  working: "no CLOUD-DONE yet", done: "CLOUD-DONE, shepherd's turn", blocked: "CLOUD-BLOCKED: a question on the PR",
  merged: "PR merged", closed: "PR closed", unknown: "GitHub status unknown (read failed or throttled)",
};

const descriptionOf = (row: Row) => (row as Row & { description?: string }).description?.trim() ?? "";

function FleetRow({ row, live, hops, token, now }: { row: Row; live: Row[]; hops: Row[]; token: string; now: number }) {
  const [open, setOpen] = useOpen(`row:${chainKey(row.name) ?? row.name}`, false);
  const failed = row.agents.filter((a) => a.state === "failed").length;
  const runtime = row.runtime ? `runtime ${Math.floor(Math.max(0, (row.runtime.endedAt ?? now) - row.runtime.startedAt) / 60000)}m${row.runtime.endedAt !== null ? " (ended)" : ""}` : "runtime not measured";
  const successors = live.filter((x) => x.predecessor === row.name);
  const state = row.cloud ? cloudPhase(row, live) : row.marker && LOUD.has(row.marker) ? `${row.state} · ${row.marker}` : row.state;
  const cls = row.marker === "BLOCKED" || row.cloud?.phase === "blocked" ? "blocked" : CLS[row.state];
  const href = rowHref(token, row);
  const bctx = useBoardCtx(), card = cardOf(bctx, row.name);
  const desc = descriptionOf(row);
  const actText = row.cloud ? PHASE[row.cloud.phase] : row.activity ? `${row.activity.tool} · ${row.activity.summary}` : "no activity yet";
  return (
    <div className={`fleet-row ${cls}${open ? " open" : ""}`} id={rowId(row.name)} tabIndex={-1}>
      <div className="fleet-line">
        <button type="button" className="fleet-chev" aria-expanded={open} aria-label={`${open ? "Collapse" : "Expand"} ${row.name}`} onClick={() => setOpen(!open)}>{open ? "▾" : "▸"}</button>
        <span className={`fleet-dot ${cls}`} aria-hidden="true" />
        <span className="fleet-who">
          <NameLink row={row} token={token} />
          {row.cadence && <span className="fleet-chip" title="scheduled cadence session">{`cadence · ${row.cadence}`}</span>}
          {desc &&<span className="fleet-desc fleet-age" title={desc}>{desc}</span>}
          {row.ticket && <span className="fleet-chip">{row.ticket}</span>}
          {row.pr !== null && <span className="fleet-age">{`PR ${row.pr}`}</span>}
          {hops.length > 0 && <span className="fleet-hops-badge">{`${hops.length + 1} hops`}</span>}
        </span>
        {card && bctx.board && <span className="bd-goalcell">
          <button type="button" className="bd-link" onClick={() => bctx.open(card.worker.worker, card.worker.stage)} title="open the worker's stages">{card.worker.goal || card.worker.ticket}</button>
          <StageDots worker={card.worker} board={bctx.board} onPick={(s) => bctx.open(card.worker.worker, s)} />
          <StateChip board={bctx.board} state={card.worker.state} />
        </span>}
        <span className="fleet-act" title={actText}>{actText}</span>
        {row.usage?.fill != null ? <Meter fill={row.usage.fill} /> : <span className="fleet-nometer" />}
        <span className={`state ${cls}`}>{state}</span>
      </div>
      {open && <div className="fleet-detail">
        <div className="fleet-detail-head">
          <span className="fleet-role">{[roleLabel(row.role), row.model, row.lane && `${row.lane} usage budget`].filter(Boolean).join(" · ")}</span>
          {href && <a className="fleet-runlink" href={href} {...(row.run ? {} : { target: "_blank", rel: "noreferrer" })}>{row.run ? "open run page →" : "open cloud session →"}</a>}
        </div>
        <div className="fleet-status">
          {row.cloud ? (
            <span className="fleet-activity fleet-cloud-phase">
              {[row.pr !== null && `PR ${row.pr}`, PHASE[row.cloud.phase]].filter(Boolean).join(" · ")}
              {row.cloud.url && <>{" · "}<a className="fleet-cloud" href={row.cloud.url} target="_blank" rel="noreferrer">cloud session</a></>}
            </span>
          ) : <span className="fleet-activity">
            {row.activity ? <><b>{row.activity.tool}</b> {row.activity.summary} <span className="fleet-age">{ago(now - row.activity.at)}</span></> : "no activity yet"}
          </span>}
          <span className="fleet-meta">
            {runtime}
            {!row.cloud && <>{" · "}{row.pr !== null ? <PrLink row={row} /> : "no PR"}</>}
            {!row.cloud && ` · ${row.subagents.total === 0 ? "no subagents" : `${row.subagents.running} of ${row.subagents.total} subagents running`}`}
            {failed > 0 && <span className="fleet-fails">{` · ${failed} failed`}</span>}
            {row.failures > 0 && ` · ${plural(row.failures, "tool error")}`}
          </span>
        </div>
        <div className="fleet-lineage">
          <Lineage row={row} live={live} />
          {(row.predecessor || successors.length > 0) && <span className="fleet-succession">
            {row.predecessor && <>{"succeeds "}<Rel name={row.predecessor} live={live} /></>}
            {successors.map((x, i) => <span key={x.name}>{row.predecessor || i > 0 ? " · " : ""}{"succeeded by "}<Rel name={x.name} live={live} /></span>)}
          </span>}
          {row.usage?.fill != null
            ? <span className="fleet-context">{`context ${row.usage.fill}% of ${k(row.usage.ceiling)}`}<Meter fill={row.usage.fill} /></span>
            : <span className="fleet-context">{row.cloud ? "tokens not measured (cloud)" : row.usage ? "context unknown (no trusted window)" : "context not measured"}</span>}
          {row.role === "worker" && <a className="fleet-link" href={pageHref({ here: "agui", token, id: "health" })}>workers and usage budget on Health</a>}
          <details className="fleet-more">
            <summary>{[row.agents.length > 0 && plural(row.agents.length, "subagent"), "usage"].filter(Boolean).join(" · ")}</summary>
            {row.agents.length > 0 && (
              <span className="fleet-agents">
                {row.agents.slice(0, 8).map((a, i) => <span key={i} className={`fleet-agent ${a.state}`}>{`${a.role}: ${a.name} (${a.state})`}</span>)}
                {row.agents.length > 8 && <span className="fleet-agent">{`+${row.agents.length - 8} more`}</span>}
              </span>
            )}
            <span className="fleet-usage">{row.usage ? usageText(row.usage) : row.cloud ? "tokens not measured: a cloud session keeps no local journal and no source exposes its usage" : "tokens not measured: no usage records in its journal"}</span>
          </details>
        </div>
        {hops.length > 0 && <div className="fleet-hops">{"previous hops: "}{hops.map((h, i) => <span key={h.name}>{i > 0 && " · "}<HopLink row={h} token={token} />{h.runtime?.endedAt ? ` (ended ${ago(now - h.runtime.endedAt)})` : ""}</span>)}</div>}
      </div>}
    </div>
  );
}

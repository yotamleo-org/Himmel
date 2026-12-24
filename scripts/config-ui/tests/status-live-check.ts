// Runs the real server on this machine's own sources and exits 1 on any miss. It prints counts and times only, never a title.
// Run it by hand: bun scripts/config-ui/tests/status-live-check.ts. It changes nothing.
import { basename } from "node:path";
import { parseIssue, bucketOf } from "../roadmap";
import { startServer, stationRoot } from "../server";
import type { Closed, StatusModel } from "../status-types";
import { jiraMirrorDir, settingsEnv } from "../tracker-sources";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const LIMIT = { first: 5_000, layers: 500, warm: 300, part: 500 * 1024 };
let missed = 0;
const row = (ok: boolean, what: string, got: string) => { if (!ok) missed++; console.log(`${ok ? "ok  " : "MISS"} ${what}: ${got}`); };
const median = (list: number[]) => [...list].sort((a, b) => a - b)[Math.floor(list.length / 2)];
const ms = (n: number) => `${Math.round(n)} ms`;

const { port, token, stop } = startServer({ readOnly: true, noIdle: true });
const ask = (path: string, headers: Record<string, string> = {}, raw = false) =>
  fetch(`http://127.0.0.1:${port}${path}`, { headers: { "x-himmel-token": token, ...headers }, ...(raw ? { decompress: false } : {}) } as RequestInit);
const timed = async <T>(run: () => Promise<T>): Promise<[T, number]> => { const t = performance.now(); return [await run(), performance.now() - t]; };

try {
  await (await ask("/api/layers")).arrayBuffer();
  let reading = true;
  const first = timed(async () => { const r = await ask("/api/status"); return { r, body: await r.json() as StatusModel }; }).finally(() => { reading = false; });
  first.catch(() => {});
  let layers = 0, asked = 0;
  while (reading) { const [, t] = await timed(async () => (await ask("/api/layers")).arrayBuffer()); layers = Math.max(layers, t); asked++; }
  const [{ r, body: model }, firstMs] = await first;
  row(r.status === 200 && firstMs <= LIMIT.first, "first answer", `${r.status}, ${ms(firstMs)}`);
  row(asked > 0 && layers <= LIMIT.layers, "another route during that read", `${asked} asked, slowest ${ms(layers)}`);

  const warm: number[] = [];
  for (let i = 0; i < 5; i++) warm.push((await timed(async () => (await ask("/api/status")).arrayBuffer()))[1]);
  row(median(warm) <= LIMIT.warm, "warm answer, median of 5", ms(median(warm)));

  for (const [name, path] of [["open part", "/api/status"], ["closed part", "/api/status?part=closed"]]) {
    const zipped = await ask(path, { "accept-encoding": "gzip" }, true), size = (await zipped.arrayBuffer()).byteLength;
    row(zipped.headers.get("content-encoding") === "gzip" && size <= LIMIT.part, `${name}, compressed`, `${Math.round(size / 1024)} KB`);
  }

  const tags = (async () => {
    const realChange = (m: StatusModel) => JSON.stringify([m.closedTag, m.tickets.map((t) => [t.key, t.step, t.sessions.map((s) => s.threadId).sort(), t.prs.map((p) => [p.number, p.step])])]);
    const until = performance.now() + 28_000, start = await ask("/api/status");
    let same = 0, tries = 0, moved = 0, etag = start.headers.get("etag") ?? "", was = realChange(await start.json() as StatusModel);
    while (tries < 5 && performance.now() < until) {
      await Bun.sleep(2_500);
      const next = await ask("/api/status", { "if-none-match": etag });
      if (next.status === 304) { tries++; if (next.headers.get("x-himmel-sources-at")) same++; continue; }
      const now = realChange(await next.json() as StatusModel);
      if (now === was) tries++; else moved++;
      etag = next.headers.get("etag") ?? "";
      was = now;
    }
    return { same, tries, moved };
  })();

  const senv = settingsEnv(stationRoot(process.cwd()), process.env), dir = jiraMirrorDir(senv), project = senv.JIRA_PROJECT_KEY || basename(dir);
  const want = new Map<string, string>();
  for (const f of readdirSync(dir)) {
    const m = f.endsWith(".md") ? parseIssue(readFileSync(join(dir, f), "utf8"), project) : null;
    if (m) want.set(`${project}-${m.k}`, bucketOf(m));
  }
  type Board = { versions: { n: string }[]; tickets: { id?: string; k: number; b: string; v: number; noVersion?: true }[] };
  const board = await (await ask("/api/roadmap")).json() as Board, rest = await (await ask("/api/roadmap?nv=1")).json() as Board;
  const boardOf = new Map([...board.tickets, ...rest.tickets].map((t) => [t.id ?? `${project}-${t.k}`, t]));
  let seen = 0, toJira = 0, toBoard = 0, steps = 0;
  const stateOf = (step: string) => (step === "done/merged" ? "done" : step === "done/dropped" ? "wont" : "open");
  const plain = (b: string | undefined) => (b === "done" || b === "wont" ? b : "open");
  for (const v of model.versions) {
    const q = `version=${encodeURIComponent(v.name)}`, open = await (await ask(`/api/status?${q}`)).json() as StatusModel, closed = await (await ask(`/api/status?${q}&part=closed`)).json() as { tickets: Closed[] };
    const all = [...open.tickets, ...closed.tickets];
    if (all.length !== open.counts.total + open.counts.dropped || open.counts.total !== v.total) steps++;
    for (const t of all) {
      seen++;
      if (plain(want.get(t.key)) !== stateOf(t.step)) toJira++;
      const b = boardOf.get(t.key), named = b?.noVersion ? "none" : board.versions[b?.v ?? -1]?.n;
      if (!b || plain(b.b) !== stateOf(t.step) || named !== v.name) toBoard++;
    }
  }
  row(seen > 0 && toJira === 0, "done and dropped against the one rule", `${toJira} of ${seen} differ`);
  row(toBoard === 0, "done, dropped and version against the Board", `${toBoard} of ${seen} differ`);
  row(steps === 0, "each version's steps add up", `${steps} of ${model.versions.length} do not`);
  const { same, tries, moved } = await tags;
  row(same >= 4, "the same tag gets a 304 with the source times", `${same} of ${tries}, ${moved} more had a real change, ${model.tickets.reduce((n, t) => n + t.sessions.length, 0)} sessions running`);
  console.log(`shown version: ${model.counts.done} of ${model.counts.total} done, ${model.counts.open} open, ${model.counts.dropped} dropped, ${model.counts.owed} owe a proof, ${model.counts.openPrs} open pull requests, ${model.notes.length} notes, ${model.asks.length} asks`);
  console.log(`steps: ${model.stages.flatMap((s) => s.steps).filter((s) => s.live).map((s) => `${s.id} ${s.count}`).join(", ")}`);
  console.log(`sources: ${Object.entries(model.sources).map(([id, s]) => `${id} ${s.state}${s.stale ? " stale" : ""}`).join(", ")}`);
} finally { stop(); }
process.exit(missed ? 1 : 0);

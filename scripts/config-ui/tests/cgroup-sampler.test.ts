import { expect, test } from "bun:test";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { gate, groupDelta } from "../../himmelctl/lib/cgroup.js";
import { verbArgs } from "../../telegram/chief-route";
import { abortSignals, collectSample, main, prune, telegramArgv, tick } from "../../station-ops/cgroup-sampler";
import { readSampleHistory, type Probes } from "../station-pressure";

const FIX = join(import.meta.dir, "fixtures", "cgroup-samples");
const rows = (name: string) => readFileSync(join(FIX, name), "utf8").trim().split("\n").map((l) => JSON.parse(l));
const C = "t3code-claude-c1.scope";
const W = "t3code-claude-w1.scope";
const ROOT = "/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service";
const AGENTS = `${ROOT}/app.slice/app-t3code.slice/app-t3code-agents.slice`;
const HOME_SLICE = `${AGENTS}/app-t3code-agents-ab.slice`;

type Fake = { files: Map<string, string>; dirs: Map<string, string[]>; ino: Map<string, number> };
const fake = (): Fake => ({ files: new Map(), dirs: new Map(), ino: new Map() });

function group(f: Fake, dir: string, ino: number, over: Record<string, string> = {}, oomKill = 0) {
  f.ino.set(dir, ino);
  const base = { "memory.current": "1000", "memory.swap.current": "0", "memory.peak": "2000", "memory.max": "max", "memory.low": "0", "memory.events": `low 0\nhigh 0\nmax 0\noom 0\noom_kill ${oomKill}\noom_group_kill 0\n`, "cgroup.procs": "" };
  for (const [k, v] of Object.entries({ ...base, ...over })) f.files.set(`${dir}/${k}`, v);
}

function probes(f: Fake, now: () => number): Probes {
  const fixed: Record<string, string> = {
    "/proc/sys/kernel/random/boot_id": "boot-a\n",
    "/proc/pressure/memory": "some avg10=0.10 avg60=0 avg300=0 total=0\nfull avg10=0.00 avg60=0 avg300=0 total=0\n",
  };
  return {
    platform: "linux", uid: 1000, home: "/nonexistent", now,
    readText: (p) => fixed[p] ?? f.files.get(p) ?? null,
    listDir: (p) => f.dirs.get(p) ?? null,
    realPath: (p) => p,
    statFile: (p) => (f.ino.has(p) ? { size: 0, mtimeMs: 0, ino: f.ino.get(p) } : null),
    statFs: () => null,
    run: () => null,
    cacheKey: "sampler-test",
  };
}

function station(f: Fake) {
  f.dirs.set(`${ROOT}/app.slice`, ["app-com.google.Chrome-42.scope", "app-t3code.slice", "himmel-ui.service"]);
  group(f, `${ROOT}/app.slice/app-com.google.Chrome-42.scope`, 1);
  group(f, `${ROOT}/app.slice/himmel-ui.service`, 2);
  group(f, `${ROOT}/session.slice/plasma-kwin_wayland.service`, 3);
  group(f, `${ROOT}/app.slice/app-t3code.slice`, 4);
  group(f, AGENTS, 5);
  f.dirs.set(AGENTS, ["app-t3code-agents-ab.slice"]);
  f.dirs.set(HOME_SLICE, [C, W, "t3code-acp-x.scope"]);
  group(f, `${HOME_SLICE}/${C}`, 6, { "memory.low": "3221225472" });
  group(f, `${HOME_SLICE}/${W}`, 7, { "memory.max": "8589934592", "cgroup.procs": "900\n" });
  group(f, `${HOME_SLICE}/t3code-acp-x.scope`, 8);
  group(f, `${ROOT}/himmel.slice/himmel-batch.slice`, 9, { "memory.max": "17179869184" });
  f.dirs.set(`${ROOT}/himmel.slice/himmel-batch.slice`, ["himmel-batch-suite-1-2.scope"]);
  group(f, "/sys/fs/cgroup/system.slice/cronie.service", 10);
  f.files.set("/proc/900/cmdline", "bash\0/w/scripts/ci/run-shell-tests.sh\0--fast\0");
}

test("collectSample reads every group with its cgroup id, class and counters", () => {
  const f = fake();
  station(f);
  const r = collectSample(probes(f, () => Date.parse("2026-12-13T10:00:00Z")), { [C]: "chief", [W]: "worker" }, ["t3code-claude-gone.scope"]);
  expect(r.boot_id).toBe("boot-a");
  expect(r.psi.memory?.full).toBe(0);
  expect(Object.keys(r.groups).sort()).toEqual(["app-com.google.Chrome-42.scope", "app-t3code-agents.slice", "app-t3code.slice", "cronie.service", "himmel-batch.slice", "himmel-ui.service", "plasma-kwin_wayland.service", "t3code-acp-x.scope", C, W].sort());
  expect(r.groups[C]).toMatchObject({ class: "chief", cgroup_id: 6, current: 1000, high: 0, oom_kill: 0 });
  expect(r.groups["t3code-acp-x.scope"].class).toBe("unknown");
  expect(r.batch_capped).toBe(true);
  expect(r.counts).toEqual({ capped: 1, protected: 1, unknown: 1, runner_scopes: 1, batch_suite_units: 1, stopped_workers: 1 });
});

test("deltas across a scope restart or a reboot count as missing data, a high delta counts", () => {
  const [a, b] = rows("changed-id.jsonl");
  expect(groupDelta(a, b, C, "oom_kill")).toBeNull();
  const [c, d] = rows("boot-change.jsonl");
  expect(groupDelta(c, d, C, "oom_kill")).toBeNull();
  const [e, g] = rows("high-delta.jsonl");
  expect(groupDelta(e, g, C, "high")).toBe(6);
  expect(abortSignals([a], b, [], [])).toEqual([]);
  expect(abortSignals([c], d, [], [])).toEqual([]);
});

const mk = (unit: string, cls: string, oom: number, t: string) => ({ ts: t, boot_id: "b", psi: { memory: { full: 0 } }, groups: { [unit]: { class: cls, cgroup_id: 1, oom_kill: oom } } });
const T0 = "2026-12-13T10:00:00Z";
const T1 = "2026-12-13T10:01:00Z";

test("abort signal a: a chief scope, Chrome, KWin and himmel-ui each give one abort, a worker none", () => {
  for (const [unit, cls] of [[C, "chief"], ["app-com.google.Chrome-42.scope", "unknown"], ["plasma-kwin_wayland.service", "unknown"], ["himmel-ui.service", "unknown"]]) {
    const out = abortSignals([mk(unit, cls, 0, T0)], mk(unit, cls, 1, T1), [], []);
    expect(out.map((a) => a.unit)).toEqual([unit]);
  }
  expect(abortSignals([mk(W, "worker", 0, T0)], mk(W, "worker", 1, T1), [], [])).toEqual([]);
});

test("a cgroup-oom ledger row for a chief aborts once, with or without the counter delta", () => {
  const prev = mk(C, "chief", 0, T0);
  const ev = [{ ts: "2026-12-13T10:00:30Z", cause: "cgroup-oom", unit: C, class: "chief" }];
  expect(abortSignals([prev], mk(C, "chief", 1, T1), ev, []).length).toBe(1);
  expect(abortSignals([prev], mk(C, "chief", 0, T1), ev, []).length).toBe(1);
  expect(abortSignals([prev], mk(C, "chief", 1, T1), ev, [{ ts: "2026-12-13T10:00:40Z", cause: "abort", unit: C }])).toEqual([]);
});

test("abort signal c: three PSI memory full samples above 10 percent give one abort", () => {
  const r = rows("psi-run.jsonl");
  const hits = r.map((cur, i) => abortSignals(r.slice(0, i), cur, [], []).length);
  expect(hits).toEqual([0, 0, 0, 1, 0]);
  expect(abortSignals([r[1], { ...r[2], boot_id: "boot-z" }], r[3], [], [])).toEqual([]);
  const [a, b] = rows("gap.jsonl");
  expect(abortSignals([a], b, [], [])).toEqual([]);
});

function home(armed = true) {
  const dir = mkdtempSync(join(tmpdir(), "cgroup-sampler-"));
  const env: Record<string, string> = { HOME: dir };
  if (armed) {
    mkdirSync(join(dir, ".config", "systemd", "user"), { recursive: true });
    writeFileSync(join(dir, ".config", "systemd", "user", "himmel-cgroup-sampler.service"), "x");
  }
  return { dir, env, samples: join(dir, ".himmel", "cgroup-samples.jsonl"), events: join(dir, ".himmel", "cgroup-events.jsonl") };
}
const lines = (p: string) => (existsSync(p) ? readFileSync(p, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l)) : []);

test("tick appends a row, one abort row and one Telegram line whose argv parses as reply operator <text>", () => {
  const h = home();
  const f = fake();
  station(f);
  mkdirSync(join(h.dir, ".himmel", "state", "cgroup-warden"), { recursive: true });
  writeFileSync(join(h.dir, ".himmel", "state", "cgroup-warden", "classes.json"), JSON.stringify({ [C]: "chief" }));
  let t = Date.parse(T0);
  const sent: string[][] = [];
  const o = { env: h.env, probes: probes(f, () => t), notify: (argv: string[]) => { sent.push(argv); }, journal: () => "" };
  tick(o);
  group(f, `${HOME_SLICE}/${C}`, 6, {}, 1);
  t += 60_000;
  tick(o);
  t += 60_000;
  tick(o);
  expect(lines(h.samples).length).toBe(3);
  const aborts = lines(h.events).filter((r) => r.cause === "abort");
  expect(aborts.length).toBe(1);
  expect(aborts[0]).toMatchObject({ v: 1, source: "sampler", kind: "cgroup-event", unit: C, class: "chief" });
  expect(sent.length).toBe(1);
  expect(sent[0][0]).toBe("reply");
  const parsed = verbArgs(sent[0].slice(1), [], [], 2);
  expect(parsed?.pos[0]).toBe("operator");
  expect(parsed?.pos[1]).toContain(C);
  expect(telegramArgv("x")).toEqual(["reply", "operator", "x"]);
  expect(readSampleHistory(h.samples, 2).length).toBe(2);
  expect(gate("1a", { env: h.env, now: t }).code).toBe(3);
});

test("the sampler keeps writing with no warden classes file", () => {
  const h = home();
  const f = fake();
  station(f);
  tick({ env: h.env, probes: probes(f, () => Date.parse(T0)), notify: () => {} });
  expect(lines(h.samples)[0].groups[C].class).toBe("unknown");
});

test("without the operator's arm the sampler writes nothing", async () => {
  const h = home(false);
  expect(await main({ env: h.env, once: true })).toBe(0);
  expect(existsSync(join(h.dir, ".himmel"))).toBe(false);
});

test("prune drops samples older than 14 days and events older than 90 days", () => {
  const h = home();
  mkdirSync(join(h.dir, ".himmel"), { recursive: true });
  const now = Date.parse("2026-12-13T00:00:00Z");
  const at = (days: number) => JSON.stringify({ ts: new Date(now - days * 86_400_000).toISOString() });
  writeFileSync(h.samples, `${at(15)}\n${at(13)}\n`);
  writeFileSync(h.events, `${at(91)}\n${at(89)}\n`);
  prune(h.env, now, () => {});
  expect(lines(h.samples).length).toBe(1);
  expect(lines(h.events).length).toBe(1);
});

test("a writer that held the old file loses no row, even a round late, and a crash doubles none", () => {
  const h = home();
  mkdirSync(join(h.dir, ".himmel"), { recursive: true });
  const row = (ts: string) => `${JSON.stringify({ ts })}\n`;
  const now = Date.parse("2026-12-13T00:00:00Z");
  const stamps = () => lines(h.events).map((r) => r.ts.slice(17, 19));
  writeFileSync(h.events, row("2026-01-01T00:00:00Z") + row("2026-12-12T00:00:01Z"));
  prune(h.env, now, () => appendFileSync(`${h.events}.old`, row("2026-12-12T00:00:02Z")));
  expect(stamps()).toEqual(["01", "02"]);
  appendFileSync(`${h.events}.old`, row("2026-12-12T00:00:03Z"));
  prune(h.env, now, () => {});
  appendFileSync(`${h.events}.old`, row("2026-12-12T00:00:04Z"));
  prune(h.env, now, () => {});
  expect(stamps()).toEqual(["01", "02", "03", "04"]);
  writeFileSync(`${h.events}.old`, readFileSync(h.events));
  prune(h.env, now, () => {});
  expect(stamps()).toEqual(["01", "02", "03", "04"]);
});

test("a reviewed mark is not undone and a half-written row does not swallow a carried one", () => {
  const h = home();
  mkdirSync(join(h.dir, ".himmel"), { recursive: true });
  const ts = "2026-12-12T00:00:01Z";
  const now = Date.parse("2026-12-13T00:00:00Z");
  writeFileSync(`${h.events}.old`, `${JSON.stringify({ ts, unit: "a" })}\n${JSON.stringify({ ts, unit: "b" })}\n`);
  writeFileSync(h.events, `${JSON.stringify({ ts, unit: "a", reviewed: "runaway" })}\n{"ts":"${ts}","un`);
  prune(h.env, now, () => {});
  const rows = readFileSync(h.events, "utf8").split("\n").filter((l) => l.endsWith("}")).map((l) => JSON.parse(l));
  expect(rows.map((r) => [r.unit, r.reviewed])).toEqual([["a", "runaway"], ["b", undefined]]);
});

test("a vanished watched unit whose journal cannot be read still aborts", () => {
  const out = abortSignals([mk("himmel-ui.service", "unknown", 0, T0)], mk(W, "worker", 0, T1), [], [], () => null);
  expect(out.map((a) => a.reason)).toEqual(["himmel-ui.service is gone and its journal cannot be read"]);
});

test("a watched unit that systemd killed and removed or restarted aborts from the journal", () => {
  const killed = (unit: string) => `${unit}: A process of this unit has been killed by the OOM killer.`;
  const prev = mk("himmel-ui.service", "unknown", 0, T0);
  const restarted = mk("himmel-ui.service", "unknown", 0, T1);
  restarted.groups["himmel-ui.service"].cgroup_id = 2;
  expect(abortSignals([prev], restarted, [], [], killed).map((a) => a.unit)).toEqual(["himmel-ui.service"]);
  expect(abortSignals([mk(C, "chief", 0, T0)], { ...mk(W, "worker", 0, T1) }, [], [], killed).map((a) => a.unit)).toEqual([C]);
  expect(abortSignals([prev], restarted, [], [], () => "Stopped himmel-ui.service.")).toEqual([]);
});

test("a ledger row stamped in the same second as the last sample is still read", () => {
  const prev = mk(C, "chief", 0, "2026-12-13T10:00:00.500Z");
  const ev = [{ ts: "2026-12-13T10:00:00Z", cause: "cgroup-oom", unit: C, class: "chief" }];
  expect(abortSignals([prev], mk(C, "chief", 0, T1), ev, []).length).toBe(1);
});

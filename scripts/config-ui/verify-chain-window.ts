import { appendFileSync, closeSync, mkdirSync, mkdtempSync, openSync, readFileSync, renameSync, rmSync, statSync, truncateSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { chainLogPaths, chainWindow, eachRunLogLineSync, eachSingleFileLineSync, readChainLogsAsync, rollupChain } from "../eval/worker-digest/chain-incidents.mjs";
import { startServer, stationRoot } from "./server";

const args = process.argv.slice(2);
const usage = (why: string): never => { console.error(`verify-chain-window: ${why}\nusage: --since <date> --through <date> --read-only [--repo <dir>] [--home <dir>]`); process.exit(2); };
const flags: Record<string, string> = {};
let readOnly = false;
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--read-only") { readOnly = true; continue; }
  if (!["--since", "--through", "--repo", "--home"].includes(args[i]) || args[i + 1] === undefined) usage(`unknown or incomplete argument ${args[i]}`);
  flags[args[i].slice(2)] = args[++i];
}
const since = flags.since ?? "", through = Date.parse(flags.through ?? "");
if (!readOnly) usage("--read-only is required");
if (!Number.isFinite(Date.parse(since)) || !Number.isFinite(through) || Date.parse(since) > through) usage("--since and --through must be dates, in order");
const repo = resolve(flags.repo ?? process.env.HIMMEL_REPO ?? stationRoot(dirname(import.meta.dir)));
const home = resolve(flags.home ?? process.env.HOME ?? homedir());

type Name = "skip" | "run";
const NAMES: Name[] = ["skip", "run"];
const FILE: Record<Name, string> = { skip: "hook-chain-skips.jsonl", run: "hook-runs.jsonl" };
const scratch = mkdtempSync(join(tmpdir(), "verify-chain-"));
const copyRepo = join(scratch, "repo"), copyHome = join(scratch, "home");
const env = { PATH: process.env.PATH, HOME: copyHome, HIMMEL_REPO: copyRepo, HIMMELCTL_CACHE_DIR: join(scratch, "cache"),
  CONFIG_UI_HIMMELCTL: join(import.meta.dir, "tests", "stub-himmelctl.js"), CLAUDE_CONFIG_DIR: join(scratch, "claude"),
  HIMMEL_EVAL_RUNS_LEDGER: join(scratch, "none.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(scratch, "none.jsonl") };
const failures: string[] = [];
const check = (ok: boolean, what: string) => { console.log(`${ok ? "ok  " : "FAIL"} ${what}`); if (!ok) failures.push(what); };

function copyUpTo(from: string, to: string): boolean {
  let buf: Buffer;
  try { buf = readFileSync(from); } catch (e: any) { if (e?.code === "ENOENT") return false; throw e; }
  const kept: Buffer[] = [];
  for (let at = 0; at < buf.length;) {
    const nl = buf.indexOf(10, at), end = nl < 0 ? buf.length : nl + 1;
    let ts = NaN;
    try { ts = Date.parse(JSON.parse(buf.toString("utf8", at, end)).ts); } catch { }
    if (!(ts > through)) kept.push(buf.subarray(at, end));
    at = end;
  }
  mkdirSync(dirname(to), { recursive: true });
  writeFileSync(to, Buffer.concat(kept));
  return true;
}

function copyRunLogUpTo(from: string, to: string): boolean {
  mkdirSync(dirname(to), { recursive: true });
  const fd = openSync(to, "w");
  let kept: string[] = [], readable = 0;
  const flush = () => { if (kept.length) writeFileSync(fd, `${kept.join("\n")}\n`); kept = []; };
  try {
    readable = eachRunLogLineSync([from], window, (line: string) => {
      let ts = NaN;
      try { ts = Date.parse(JSON.parse(line).ts); } catch { }
      if (line && !(ts > through) && kept.push(line) === 5000) flush();
    }, { strict: true }).readable;
    flush();
  } finally { closeSync(fd); }
  if (!readable) rmSync(to);
  return readable > 0;
}

const window = chainWindow(new URLSearchParams({ since }), through);

function snapshot(): number {
  mkdirSync(join(copyRepo, ".claude", "logs"), { recursive: true });
  mkdirSync(copyHome, { recursive: true });
  const live = chainLogPaths({ ...process.env, HOME: home }, repo);
  const slots = new Map<string, string>();
  let bytes = 0;
  for (const name of NAMES) {
    const copy = name === "run" ? copyRunLogUpTo : copyUpTo;
    for (const file of live[name]) {
      const dir = dirname(file);
      if (!slots.has(dir)) slots.set(dir, join(copyRepo, ".claude", "worktrees", String(slots.size).padStart(4, "0"), ".claude", "logs"));
      const to = join(slots.get(dir)!, FILE[name]);
      if (copy(file, to)) bytes += statSync(to).size;
    }
  }
  return bytes;
}

function independent() {
  const paths = chainLogPaths(env, copyRepo);
  const source = (name: Name) => {
    const rows: unknown[] = [];
    let malformed = 0, files = 0;
    const take = (line: string) => {
      if (!line.trim()) return;
      try { rows.push(JSON.parse(line)); } catch { malformed++; }
    };
    if (name === "run") {
      files = eachRunLogLineSync(paths.run, window, take, { strict: true }).readable;
    } else {
      for (const file of paths.skip) {
        try { eachSingleFileLineSync(file, take); files++; } catch (e: any) { if (e?.code === "ENOENT") continue; throw e; }
      }
    }
    return { state: files ? "ok" : "absent", rows, malformed, files };
  };
  return rollupChain({ skip: source("skip"), run: source("run") }, window) as any;
}

const counts = (c: any) => ({
  audit: c.audit, joined: c.joined, events_total: c.events_total, by_reason: c.by_reason, by_action: c.by_action,
  invocations: c.invocations, denials: c.denials, infra: c.infra, run_log_start: c.run_log_start, hook_ms_by_tool: c.hook_ms_by_tool,
  files: NAMES.map((n) => [c.sources?.[n]?.files, c.sources?.[n]?.malformed]),
  events: (c.events ?? []).map((e: any) => [e.ts, e.member, e.call_id, e.invocation, e.outcome, e.reason]),
  members: Object.entries(c.members ?? {}).sort().map(([k, m]: [string, any]) => [k, m.denials, m.skips, m.runs, m.errors, m.run_ms, m.max_ms, m.events.length]),
});
const same = (a: any, b: any) => JSON.stringify(counts(a)) === JSON.stringify(counts(b));

async function timed<T>(work: () => Promise<T>): Promise<{ value: T; ms: number; stall: number }> {
  let last = performance.now(), stall = 0;
  const beat = setInterval(() => { const t = performance.now(); stall = Math.max(stall, t - last); last = t; }, 1); // t13b-ok: bounded verifier event-loop stall probe cleared in finally
  await new Promise((r) => setTimeout(r, 5));
  const at = performance.now();
  try {
    const value = await work();
    const ms = performance.now() - at;
    await new Promise((r) => setTimeout(r, 5));
    return { value, ms, stall };
  } finally { clearInterval(beat); }
}

let stop: (() => void) | null = null;
try {
  const bytes = snapshot();
  const server = startServer({ onIdle: () => {}, port: 0, token: "v".repeat(64), now: () => through, env });
  stop = server.stop;
  const get = async () => {
    const res = await fetch(`http://127.0.0.1:${server.port}/api/tool-health?since=${encodeURIComponent(since)}`, { headers: { "X-Himmel-Token": server.token } });
    if (!res.ok) throw new Error(`GET /api/tool-health answered ${res.status}`);
    return ((await res.json()) as any).chain;
  };
  const cold = await timed(get);
  const lookups: number[] = [];
  let held: unknown = null, sameObject = true;
  for (let i = 0; i < 5; i++) {
    const at = performance.now();
    const got = await readChainLogsAsync(env, copyRepo, window);
    lookups.push(performance.now() - at);
    if (held !== null && got !== held) sameObject = false;
    held = got;
  }
  const warm = await timed(get);
  const lookup = lookups.sort((a, b) => a - b)[2];
  const full = independent();
  console.log(`scanned ${(bytes / 1048576).toFixed(1)} MiB; files skip=${full.sources.skip.files} run=${full.sources.run.files}`);
  console.log(`counts events=${full.events_total} denials=${full.denials} invocations=${full.invocations} rows=${full.audit.total}`);
  console.log(`latency cold_get=${cold.ms.toFixed(1)}ms warm_get=${warm.ms.toFixed(1)}ms warm_lookup=${lookup.toFixed(2)}ms; event_loop_delay cold=${cold.stall.toFixed(1)}ms warm=${warm.stall.toFixed(1)}ms`);
  check(same(cold.value, full), "cold GET matches the full-file read");
  check(same(warm.value, full), "warm GET matches the full-file read");
  check(sameObject, "repeated lookups reuse the cached answer");
  check(lookup < 10, "warm lookup under 10 ms");

  const paths = chainLogPaths(env, copyRepo);
  const present = (name: Name) => paths[name].filter((f: string) => { try { return statSync(f).size > 0; } catch { return false; } });
  const largest = (files: string[]) => files.sort((a, b) => statSync(b).size - statSync(a).size)[0];
  const stamp = new Date(through).toISOString();
  const row = JSON.stringify({ ts: stamp, action: "deny", member: "verify-control.sh", reason: "RULE", sessionId: "verify-session", callId: "toolu_verify", invocation: "abcdefabcdef", occurrence: 0, tool: "Bash", event: "PreToolUse", origin: "production" }) + "\n";
  const skipFile = largest(present("skip")) ?? join(copyRepo, ".claude", "logs", FILE.skip);
  const before = (await get()).events_total;
  appendFileSync(skipFile, `\n${row}`);
  const appended = await get();
  check(appended.events_total === before + 1 && same(appended, independent()), "append: the new row is counted");

  const runFile = largest(present("run"));
  if (runFile) {
    truncateSync(runFile, Math.floor(statSync(runFile).size / 2));
    check(same(await get(), independent()), "truncate: the shorter file is re-read");
    renameSync(runFile, `${runFile}.1`);
    writeFileSync(runFile, "");
    check(same(await get(), independent()), "rotate: the new file replaces the old one");
  } else check(false, "truncate and rotate need one non-empty run log");

  unlinkSync(skipFile);
  const gone = await get();
  check(gone.state === "partial" && gone.sources.skip.missing === 1, "a removed log stays visible as missing");
} catch (e) {
  check(false, `the run failed: ${(e as Error).message}`);
} finally {
  stop?.();
  rmSync(scratch, { recursive: true, force: true });
}
console.log(failures.length ? `verify-chain-window: ${failures.length} check(s) failed` : "verify-chain-window: all checks passed");
process.exit(failures.length ? 1 : 0);

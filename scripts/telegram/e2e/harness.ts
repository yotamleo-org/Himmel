#!/usr/bin/env bun
// Usage: bun scripts/telegram/e2e/harness.ts [--rows 1.6,M1] [--json <file>] [--keep] [--throwaway-thread]
// Default: stub T3 command, fake Telegram, scratch HOME; nothing leaves the machine.
// --throwaway-thread: starts one real T3 thread on the cheapest model and runs the single-thread rows against it.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";
import { startThrowawayThread } from "./throwaway-thread";
import { refuseSudo } from "./no-sudo";
import { scratchEnv } from "./scratch";
import { FIXTURE_THREAD, OPERATOR, REPO, makeWorld, type Trace } from "./world";

const TOKEN = "1:e2e-fake-token";
type Real = { bin: string; home: string; thread: string; alias: string };
const flag = (name: string): string | undefined => {
  const i = process.argv.indexOf(name);
  return i < 0 ? undefined : process.argv[i + 1];
};

async function parent(): Promise<number> {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-"));
  const env = scratchEnv(dir, TOKEN);
  let real: Real | undefined;
  if (process.argv.includes("--throwaway-thread")) {
    const bin = join(homedir(), ".t3", "bin", "t3");
    real = { bin, home: homedir(), thread: await startThrowawayThread(bin, REPO), alias: FIXTURE_THREAD };
    console.log(`throwaway thread ${real.thread}: settle it when you are done`);
  }

  const args = process.argv.slice(2);
  const jsonIdx = args.indexOf("--json");
  if (jsonIdx >= 0 && args[jsonIdx + 1]) args[jsonIdx + 1] = resolve(args[jsonIdx + 1]);

  const log = Bun.file(join(dir, "poller.log"));
  const world = new Blob([JSON.stringify({ dir, real })]);
  const child = Bun.spawn([process.execPath, "--no-env-file", import.meta.path, "--child", ...args], { cwd: dir, env, stdin: world, stdout: "inherit", stderr: log });
  const rc = await child.exited;
  if (rc !== 0) console.error(`harness: exit ${rc}; scratch and poller log kept in ${dir}`);
  else if (process.argv.includes("--keep")) console.error(`harness: scratch kept in ${dir}`);
  else rmSync(dir, { recursive: true, force: true });
  return rc;
}

const since = (t: Trace | undefined, key: "picked" | "marked" | "first" | "thread" | "answered"): number | null => {
  if (!t) return null;
  const from = key === "picked" ? t.pushed : t.picked;
  const to = t[key];
  return to === undefined ? null : Math.max(0, to - from);
};

async function redirectHostNs(target: string): Promise<boolean> {
  Bun.plugin({ name: "scratch-host-ns", setup(build) {
    build.onLoad({ filter: /[\\/]release[\\/]fence-ancestry\.ts$/ }, ({ path }) => ({ loader: "ts", contents: readFileSync(path, "utf8").replace("join(passwdHome(), '.claude', 'handover', 'bridge', 'host-ns')", JSON.stringify(target)) }));
  } });
  const { hostNsFile } = await import("../../jira/src/release/fence-ancestry");
  return hostNsFile() === target;
}

async function child(): Promise<number> {
  const { dir, real } = (await Bun.stdin.json()) as { dir: string; real?: Real };
  if (process.env.E2E_T3_DIR !== dir || process.env.HOME !== join(dir, "home")) { console.error("harness: only the harness starts this"); return 3; }
  const refused = refuseSudo();
  if (!(await redirectHostNs(join(dir, "home", ".claude", "handover", "bridge", "host-ns")))) { console.error("harness: host-ns would be written into the account home; not starting the poller"); return 3; }
  const tg = makeFakeTelegram(TOKEN);
  globalThis.fetch = tg.fetch;
  const world = makeWorld(dir, tg, FIXTURE_THREAD, real);
  world.setup();
  const poller = await import("../poller");
  const { BUILT, ROWS } = await import("./rows");
  poller.main().catch((e) => { console.log(`harness: the poller stopped: ${e}`); process.exit(2); });

  if (process.argv.includes("--sudo-shapes")) {
    const { helperInstalled, spawnHelper } = await import("../afk-sudo-route");
    for (const text of ["/afk-lockdown", "/op restart-bridge", "approve abcdefgh x1y2 123456"]) await world.say(OPERATOR, { text });
    const fromPoller = refused.length;
    const direct = await spawnHelper(["lockdown"], "");
    process.stdout.write(JSON.stringify({ installed: helperInstalled(), fromPoller: refused.slice(0, fromPoller).map((a) => a[3]), direct: { code: direct.code, refused: refused.length - fromPoller } }) + "\n");
    return 0;
  }

  const only = flag("--rows")?.split(",");
  const rows = ROWS.filter((r) => (!real || r.real) && (!only || only.includes(r.id)));
  if (!rows.length) { console.log("harness: no row matches"); return 2; }
  const results = [];
  for (const row of rows) {
    let o;
    try { o = await row.run(world); }
    catch (e) { o = { baseline: e instanceof Error ? e.message : String(e) }; }
    const missing = row.slice.filter((s) => !BUILT[s]());
    const status = o.baseline ? "fail" : !o.target ? "pass" : missing.length ? "not built" : "fail";
    const why = o.baseline ?? (o.target && (status === "not built" ? `${missing.join("+")}: ${o.target}` : o.target));
    results.push({
      id: row.id, title: row.title, status, note: [why, o.note].filter(Boolean).join("; "),
      ms: { sent: since(o.trace, "picked"), marked: since(o.trace, "marked"), first: since(o.trace, "first"), thread: since(o.trace, "thread"), answered: since(o.trace, "answered") },
    });
  }

  const cell = (v: number | null) => (v === null ? "-" : String(v));
  const say = (line: string) => process.stdout.write(`${line}\n`);
  say(`T3: ${real ? "throwaway thread" : "stub"}. ms: sent = injected to polled; marked, first sign, in thread, answered = from polled.\n`);
  say("| path | what | result | sent | marked | first sign | in thread | answered | note |\n|---|---|---|---|---|---|---|---|---|");
  for (const r of results) say(`| ${r.id} | ${r.title} | ${r.status} | ${cell(r.ms.sent)} | ${cell(r.ms.marked)} | ${cell(r.ms.first)} | ${cell(r.ms.thread)} | ${cell(r.ms.answered)} | ${r.note.replace(/\|/g, "/").replace(/\n/g, " ")} |`);
  const count = (s: string) => results.filter((r) => r.status === s).length;
  say(`\n${results.length} rows: ${count("pass")} pass, ${count("fail")} fail, ${count("not built")} not built`);
  const out = flag("--json");
  if (out) writeFileSync(out, JSON.stringify(results, null, 2));
  return count("fail") ? 1 : 0;
}

if (import.meta.main) process.exit(process.argv.includes("--child") ? await child() : await parent());

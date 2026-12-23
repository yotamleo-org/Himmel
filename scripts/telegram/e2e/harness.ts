#!/usr/bin/env bun
// Usage: bun scripts/telegram/e2e/harness.ts [--rows 1.6,M1] [--json <file>] [--keep] [--throwaway-thread]
// Default: stub T3 command, fake Telegram, scratch HOME; nothing leaves the machine.
// --throwaway-thread: starts one real T3 thread on the cheapest model and runs the single-thread rows against it.
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { makeFakeTelegram } from "./fake-telegram";
import { startThrowawayThread } from "./throwaway-thread";
import { DIRECT, FIXTURE_THREAD, NEEDS_YOU, OPERATOR, REPO, makeWorld, type Trace } from "./world";

const TOKEN = "1:e2e-fake-token";
const flag = (name: string): string | undefined => {
  const i = process.argv.indexOf(name);
  return i < 0 ? undefined : process.argv[i + 1];
};

async function parent(): Promise<number> {
  const dir = mkdtempSync(join(tmpdir(), "tg-e2e-"));
  const at = (...p: string[]) => join(dir, ...p);
  for (const d of ["home/.t3/bin", "home/.t3/userdata", "home/.himmel", "bin", "bridge/consoles", "handover/.locks/queue", "tmp", "state"]) mkdirSync(at(d), { recursive: true });
  const stub = (path: string, body: string) => { writeFileSync(at(path), `#!/bin/sh\n${body}\n`); chmodSync(at(path), 0o755); };
  const t3 = `exec "${process.execPath}" "${join(import.meta.dir, "fake-t3.ts")}" "$@"`;
  stub("home/.t3/bin/t3", t3);
  stub("bin/t3", t3);
  stub("bin/gh", `cat "${at("gh.json")}"`);
  stub("bin/curl", `echo "$@" >> "${at("curl.log")}"; echo '{"ok":true,"result":{"message_id":1}}'`);
  stub("bin/claude", "exit 1");
  stub("bin/ffmpeg", `for last; do :; done; : > "$last"`);
  stub("bin/whisper-cli", `cat "${at("transcript.txt")}"`);
  writeFileSync(at("home/.t3/userdata/settings.json"), JSON.stringify({ providerInstances: {} }));
  writeFileSync(at("access.json"), JSON.stringify({ allowFrom: [String(OPERATOR)], groups: { [DIRECT]: {}, [NEEDS_YOU]: { mode: "reply" } } }));
  writeFileSync(at("telegram.env"), `TELEGRAM_BOT_TOKEN=${TOKEN}\n`);

  const env: Record<string, string> = {
    PATH: `${at("bin")}:${process.env.PATH}`, HOME: at("home"), TMPDIR: at("tmp"), LANG: process.env.LANG ?? "C.UTF-8",
    BRIDGE_ROOT: at("bridge"), HIMMEL_CONFIG_DIR: at("home", ".himmel"), XDG_STATE_HOME: at("state"), XDG_RUNTIME_DIR: at("tmp"),
    TELEGRAM_ACCESS_PATH: at("access.json"), TELEGRAM_ENV: at("telegram.env"), TELEGRAM_FLUSH_MS: "50", TELEGRAM_TRIAGE: "off",
    HANDOVER_DIR: at("handover"), HIMMEL_REPO: REPO, WHISPER_CLI: at("bin", "whisper-cli"), WHISPER_MODEL: at("model"), FFMPEG_BIN: at("bin", "ffmpeg"),
    E2E_T3_DIR: dir, E2E_DIR: dir,
  };
  if (process.argv.includes("--throwaway-thread")) {
    const bin = join(homedir(), ".t3", "bin", "t3");
    const thread = await startThrowawayThread(bin, REPO);
    Object.assign(env, { E2E_REAL_BIN: bin, E2E_REAL_HOME: homedir(), E2E_REAL_THREAD: thread, T3CODE_HOME: process.env.T3CODE_HOME ?? join(homedir(), ".t3") });
    console.log(`throwaway thread ${thread}: settle it when you are done`);
  }

  const log = Bun.file(at("poller.log"));
  const child = Bun.spawn([process.execPath, import.meta.path, "--child", ...process.argv.slice(2)], { cwd: REPO, env, stdout: "inherit", stderr: log });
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

async function child(): Promise<number> {
  const tg = makeFakeTelegram(TOKEN);
  globalThis.fetch = tg.fetch;
  const real = process.env.E2E_REAL_THREAD ? { bin: process.env.E2E_REAL_BIN!, home: process.env.E2E_REAL_HOME!, thread: process.env.E2E_REAL_THREAD } : undefined;
  const world = makeWorld(process.env.E2E_DIR!, tg, real?.thread ?? FIXTURE_THREAD, real);
  world.setup();
  const poller = await import("../poller");
  const { BUILT, ROWS } = await import("./rows");
  poller.main().catch((e) => { console.log(`harness: the poller stopped: ${e}`); process.exit(2); });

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

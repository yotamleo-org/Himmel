#!/usr/bin/env bun
import { appendFileSync, readFileSync } from "node:fs";
import { join } from "node:path";

const dir = process.env.E2E_T3_DIR!;
const argv = process.argv.slice(2);
const state = JSON.parse(readFileSync(join(dir, "threads.json"), "utf8")) as { threads: any[]; real?: { bin: string; home: string; thread: string; alias: string }; sendDelayMs?: number; listDelayMs?: number };
const verb = argv[1];
const id = argv[2];
const stdin = verb === "send" && argv.includes("-") ? await Bun.stdin.text() : "";
const log = (rc: number) => appendFileSync(join(dir, "calls.jsonl"), JSON.stringify({ ts: Date.now(), verb, id: verb === "list" ? null : id, text: stdin, rc }) + "\n");
const done = (rc: number, out = "") => { log(rc); process.stdout.write(out); process.exit(rc); };

if (argv[0] !== "thread" || !["list", "show", "send"].includes(verb)) done(64);

if (state.real) {
  const { bin, home, thread, alias } = state.real;
  if (verb !== "list" && id !== alias) { process.stderr.write("fake-t3: refused, not the throwaway thread\n"); done(64); }
  const p = Bun.spawn([bin, ...argv.map((a) => (a === alias ? thread : a))], { env: { ...process.env, HOME: home }, stdin: Buffer.from(stdin), stdout: "pipe", stderr: "inherit" });
  const out = await new Response(p.stdout).text();
  const rc = await p.exited;
  const asChief = (t: any) => ({ ...t, threadId: alias, projectId: "e2e-project", providerInstanceId: "claudeAgent_claude_chief", pinned: true, settled: false, parentThreadId: null });
  let shown = out.replaceAll(thread, alias);
  if (rc === 0 && verb === "list") shown = JSON.stringify(JSON.parse(out).filter((t: any) => t.threadId === thread).map(asChief));
  done(rc, shown);
}

const found = state.threads.find((t) => t.threadId === id);
if (verb === "list") await Bun.sleep(state.listDelayMs ?? 0);
if (verb === "list") done(0, JSON.stringify(state.threads.map(({ reply, ...t }) => t)));
if (!found) { process.stderr.write(`fake-t3: no thread ${id}\n`); done(1); }
if (verb === "show") {
  const { reply, ...thread } = found;
  done(0, JSON.stringify({ thread, messages: reply ? [{ role: "assistant", text: reply, runId: thread.latestRunId }] : [] }));
}
await Bun.sleep(state.sendDelayMs ?? 0);
done(0);

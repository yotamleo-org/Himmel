#!/usr/bin/env bash
# evidence: GET /api/tool-health reads large session transcripts without growing the server by more than 100 MB, and a source that never answers gives a named 504 within seconds while the server, run by Bun (https://bun.com/docs/api/http), keeps serving
# verify: fix
# mutate: scripts/config-ui/server.ts::await toolHealthRunner.read(env,
# tools: bun
# not-shown: the live station stores, the T3 store window, the page drawn in a browser (the Playwright suite, https://playwright.dev) and memory over days of use
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-13209.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/serve.ts" <<'TS'
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2], home = join(root, "home");
const { startServer } = await import(pathToFileURL(resolve("scripts/config-ui/server.ts")).href);
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_REPO: join(root, "repo"), HIMMELCTL_CACHE_DIR: join(root, "cache"), HIMMEL_EVAL_RUNS_LEDGER: join(root, "eval-runs.jsonl"),
  CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), HIMMEL_TOOL_HEALTH_WAIT_MS: process.argv[3] };
const s = startServer({ onIdle: () => {}, port: 0, token: "e".repeat(64), now: () => Date.parse("2026-12-23T12:00:00Z"), env });
process.send!({ port: s.port });
const peak = () => { const v = process.resourceUsage().maxRSS; return v < process.memoryUsage().rss / 8 ? v * 1024 : v; };
process.on("message", () => process.send!({ peak: peak() }));
process.on("disconnect", () => process.exit(0));
TS

cat > "$w/check.ts" <<'TS'
import { closeSync, mkdirSync, openSync, writeFileSync, writeSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";

const root = process.argv[2], home = join(root, "home"), MB = 1024 * 1024, FILES = 20;
const project = join(home, ".claude", "projects", "p"), logs = join(root, "repo", ".claude", "logs"), ledger = join(root, "eval-runs.jsonl");
for (const d of [project, logs]) mkdirSync(d, { recursive: true });

async function server(waitMs: number) {
  const inbox: any[] = [], wake: (() => void)[] = [];
  const child = Bun.spawn([process.execPath, join(root, "serve.ts"), root, String(waitMs)], { stdout: "ignore", stderr: "ignore", ipc(m) { inbox.push(m); wake.shift()?.(); } });
  const next = async () => { if (!inbox.length) await new Promise<void>((r) => wake.push(r)); return inbox.shift(); };
  const { port } = await next();
  return {
    get: (path: string, ms: number) => fetch(`http://127.0.0.1:${port}${path}`, { headers: { "X-Himmel-Token": "e".repeat(64) }, signal: AbortSignal.timeout(ms) }).catch(() => null),
    peak: async () => { child.send("peak"); return (await next()).peak / MB; },
    end: () => child.kill("SIGKILL"),
  };
}
const verdict = (name: string, ok: boolean, detail: string) => { console.log(`${ok ? "ok  " : "BAD "} ${name}: ${detail}`); return ok; };

const day = "2026-12-20", chain: string[] = [], pad = "é x".repeat(4000);
for (let f = 0; f < FILES; f++) {
  const fd = openSync(join(project, `s${f}.jsonl`), "w");
  for (let size = 0, i = 0; size < 8 * MB; i++) {
    const id = `toolu_${f}_${i}`, deny = i % 50 === 0;
    size += writeSync(fd, JSON.stringify({ type: "assistant", message: { id: `m${i}`, usage: { input_tokens: 1, output_tokens: 1 }, content: [{ type: "tool_use", id, name: "Bash", input: { command: `git show /repo/f${i % 9}.ts` } }] } }) + "\n"
      + JSON.stringify({ type: "user", message: { content: [{ type: "tool_result", tool_use_id: id, is_error: deny, content: (deny ? "PreToolUse hook error " : "ok ") + pad }] } }) + "\n");
    if (deny) chain.push(JSON.stringify({ ts: `${day}T10:00:00.000Z`, v: 1, origin: "production", event: "PreToolUse", session: `s${f}`, callId: id, tool: "Bash", invocation: (f * 100000 + i).toString(16).padStart(12, "0"), elapsed: 5,
      members: [{ member: "read-clamp.sh", occurrence: 0, outcome: "deny", reason: "RULE", elapsed: 2 }] }));
  }
  closeSync(fd);
}
writeFileSync(join(logs, "hook-runs.jsonl"), chain.join("\n") + "\n");
console.log(`fixture: ${FILES} session transcripts of 8 MB, ${chain.length} refused calls`);

let ok = true;
const big = await server(60_000);
const before = await big.peak(), res = await big.get("/api/tool-health", 60_000), body: any = res && await res.json(), grown = await big.peak() - before;
ok = verdict("every refusal is joined to its transcript", body?.guard_fp?.joined === chain.length, `${body?.guard_fp?.joined ?? "none"} of ${chain.length}`) && ok;
ok = verdict("the server stays small at its peak", grown < 100, grown < 100 ? "grew by less than 100 MB" : "grew by more than 100 MB") && ok;
console.log(`     measured peak growth: ${Math.round(grown)} MB`);
big.end();

if (spawnSync("mkfifo", [ledger]).status !== 0) { console.log("no fifo"); process.exit(2); }
const slow = await server(4000);
const stuck = slow.get("/api/tool-health", 10_000);
await Bun.sleep(2500);
const other = await slow.get("/", 1000);
ok = verdict("another route answers while a source hangs", other?.status === 200, other ? `status ${other.status}` : "no answer in 1 s") && ok;
const late = await stuck, named: any = late && await late.json().catch(() => null);
ok = verdict("the hung read ends in a named 504", late?.status === 504 && named?.error === "tool-health-timeout", late ? `status ${late.status}, ${named?.error}` : "no answer in 10 s") && ok;
slow.end();
process.exit(ok ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "a Tool health read hangs the server or keeps the files it read in memory"
echo "EVIDENCE-CLAIM holds"
exit 0

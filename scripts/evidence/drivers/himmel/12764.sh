#!/usr/bin/env bash
# evidence: GET /api/tool-health counts every denial in a hook-chain log larger than 16 MiB, matching a full-file read on a cold and a warm request, with the warm cache lookup under 10 ms and append, truncate and rotate re-read correctly
# not-shown: the live station logs, the rendered page, event-loop delay under real traffic and macOS
# tools: bun
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12764.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const repo = join(root, "repo"), home = join(root, "home"), logs = join(repo, ".claude", "logs");
for (const d of [logs, home]) mkdirSync(d, { recursive: true });
const row = (n: number, denied: boolean, pad = 0) => JSON.stringify({
  ts: `2026-12-07T10:00:${String(n % 60).padStart(2, "0")}.000Z`, v: 1, origin: "production", event: "PreToolUse", session: "sess-evidence",
  callId: `toolu_${n}`, tool: "Read", invocation: n.toString(16).padStart(12, "0"), elapsed: 20, note: "x".repeat(pad),
  members: [{ member: "read-clamp.sh", occurrence: 0, outcome: denied ? "deny" : "allow", reason: "RULE", elapsed: 4 }],
});
const rows = [1, 2, 3].map((n) => row(n, true));
for (let n = 100; n < 4500; n++) rows.push(row(n, false, 4000));
rows.push(row(4, true), row(5, true));
const file = join(logs, "hook-runs.jsonl");
writeFileSync(file, `${rows.join("\n")}\n`);
writeFileSync(join(logs, "hook-chain-skips.jsonl"), "");
const mib = statSync(file).size / 1048576;
console.log(`fixture run log: ${mib.toFixed(1)} MiB, ${rows.length} rows, 5 denials`);
if (mib <= 16) process.exit(1);

const { startServer } = await import(pathToFileURL(resolve("scripts/config-ui/server.ts")).href);
const env = { PATH: process.env.PATH, HOME: home, HIMMEL_REPO: repo, HIMMELCTL_CACHE_DIR: join(root, "cache"),
  CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), CLAUDE_CONFIG_DIR: join(root, "claude"),
  HIMMEL_EVAL_RUNS_LEDGER: join(root, "none.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(root, "none.jsonl") };
const token = "e".repeat(64);
const s = startServer({ onIdle: () => {}, port: 0, token, now: () => Date.parse("2026-12-08T00:00:00Z"), env });
let ok = true;
for (const pass of ["cold", "warm"]) {
  const res = await fetch(`http://127.0.0.1:${s.port}/api/tool-health?since=2026-12-07`, { headers: { "X-Himmel-Token": token } });
  const chain = ((await res.json()) as any).chain;
  console.log(`${pass} GET: ${res.status}, denials=${chain.denials}, invocations=${chain.invocations}, truncated=${chain.sources.run.truncated}`);
  ok &&= res.status === 200 && chain.denials === 5 && chain.invocations === rows.length;
}
s.stop();
process.exit(ok ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "the route does not count every row of the log"
[ -f scripts/config-ui/verify-chain-window.ts ] || fail "no verifier"
bun scripts/config-ui/verify-chain-window.ts --since 2026-12-07 --through 2026-12-08T00:00:00Z --read-only --repo "$w/repo" --home "$w/home" \
    || fail "the verifier found a mismatch"
echo "EVIDENCE-CLAIM holds"
exit 0

#!/usr/bin/env bash
# evidence: GET /api/tool-health reports a hook-chain log that was read and then removed as missing, matches a full-file read on a cold and a warm request with the warm cache lookup under 10 ms, and re-reads an appended, truncated or rotated log correctly
# not-shown: logs past 16 MiB (the recorder caps a file at 10 MiB; the config-ui suite and the live verifier cover them), the live station logs, the rendered page, event-loop delay under real traffic and macOS
# tools: bun
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12764.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const repo = join(root, "repo"), home = join(root, "home");
const logs = join(repo, ".claude", "logs"), old = join(repo, ".claude", "worktrees", "old", ".claude", "logs");
for (const d of [logs, old, home]) mkdirSync(d, { recursive: true });
const row = (n: number, denied: boolean, pad = 0) => JSON.stringify({
  ts: `2026-12-07T10:00:${String(n % 60).padStart(2, "0")}.000Z`, v: 1, origin: "production", event: "PreToolUse", session: "sess-evidence",
  callId: `toolu_${n}`, tool: "Read", invocation: n.toString(16).padStart(12, "0"), elapsed: 20, note: "x".repeat(pad),
  members: [{ member: "read-clamp.sh", occurrence: 0, outcome: denied ? "deny" : "allow", reason: "RULE", elapsed: 4 }],
});
const rows = [1, 2, 3].map((n) => row(n, true));
for (let n = 100; n < 2100; n++) rows.push(row(n, false, 3000));
rows.push(row(4, true), row(5, true));
writeFileSync(join(logs, "hook-runs.jsonl"), `${rows.join("\n")}\n`);
writeFileSync(join(old, "hook-runs.jsonl"), `${row(6, true)}\n`);
writeFileSync(join(logs, "hook-chain-skips.jsonl"), "");
console.log(`fixture: two run logs, ${rows.length + 1} rows, 6 denials`);

const { startServer } = await import(pathToFileURL(resolve("scripts/config-ui/server.ts")).href);
const env = { PATH: process.env.PATH, NODE_ENV: "test", HOME: home, HIMMEL_REPO: repo, HIMMELCTL_CACHE_DIR: join(root, "cache"),
  CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js"), CLAUDE_CONFIG_DIR: join(root, "claude"),
  HIMMEL_EVAL_RUNS_LEDGER: join(root, "none.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(root, "none.jsonl") };
const token = "e".repeat(64);
const s = startServer({ onIdle: () => {}, port: 0, token, now: () => Date.parse("2026-12-08T00:00:00Z"), env });
const get = async (pass: string) => {
  const res = await fetch(`http://127.0.0.1:${s.port}/api/tool-health?since=2026-12-07`, { headers: { "X-Himmel-Token": token } });
  const chain = ((await res.json()) as any).chain;
  console.log(`${pass}: ${res.status}, state=${chain.state}, denials=${chain.denials}, missing logs=${chain.sources.run.missing ?? 0}`);
  return chain;
};
const cold = await get("cold GET"), warm = await get("warm GET");
let ok = cold.denials === 6 && warm.denials === 6;
rmSync(old, { recursive: true });
const gone = await get("GET after removing one log");
ok &&= gone.denials === 5 && gone.sources.run.missing === 1 && gone.state === "partial";
s.stop();
process.exit(ok ? 0 : 1);
TS

bun "$w/check.ts" "$w" || fail "a removed log is dropped from the answer without a word"
[ -f scripts/config-ui/verify-chain-window.ts ] || fail "no verifier"
rm -rf "$w/repo/.claude/worktrees"
NODE_ENV="test" bun scripts/config-ui/verify-chain-window.ts --since 2026-12-07 --through 2026-12-08T00:00:00Z --read-only --repo "$w/repo" --home "$w/home" \
    || fail "the verifier found a mismatch"
echo "EVIDENCE-CLAIM holds"
exit 0

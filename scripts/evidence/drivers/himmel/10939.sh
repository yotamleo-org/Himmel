#!/usr/bin/env bash
# tools: bun
# verify: fix
# mutate: scripts/config-ui/cost.ts::if (partial && [u!.inputTokens, u!.outputTokens
# evidence: the cost page's T3 Code day total includes a partial turn, and the full total adds a Claude session the phase table already counts (https://github.com/pingdotgg/t3code)
# not-shown: the live T3 database, T3 Code's own totals and the rendered page; the turns are rows in a scratch Bun SQLite database (https://bun.sh/docs/runtime/sqlite)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-10939.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/probe.mjs" <<'EOF'
import { Database } from "bun:sqlite";
import { mkdirSync } from "node:fs";
const [root, dir] = process.argv.slice(2);
mkdirSync(dir + "/userdata", { recursive: true });
const db = new Database(dir + "/userdata/statev2.sqlite");
db.exec(`CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, run_attempt_id TEXT, completed_at TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT);
  CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, provider_session_id TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT, model TEXT);
  CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT, run_id TEXT);
  CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, payload_json TEXT);`);
const turn = (pt, driver, model, status, native) => {
  db.run("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)", [pt, null, JSON.stringify(native ? { nativeThreadRef: { nativeId: native } } : {})]);
  db.run("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?,?)", [pt, pt, pt, null, "2026-11-24T12:00:00.000Z",
    JSON.stringify({ model, nativeTurnRef: { driver }, turnTokenUsage: { usageStatus: status, inputTokens: 100000, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 10000 } })]);
};
turn("whole", "codex", "gpt-6.1-sol", "complete");
turn("cut", "codex", "gpt-6.1-sol", "partial");
turn("phased", "claudeAgent", "claude-opus-5-5", "complete", "p1");
db.close();
try {
  const { buildT3Section, readT3Turns } = await import(root + "/scripts/config-ui/cost.ts");
  const turns = readT3Turns({ T3CODE_HOME: dir, TZ: "UTC" });
  const s = buildT3Section(turns, "2026-11-24", new Set(["p1"]));
  const codex = s.providers.find((p) => p.id === "codex");
  console.log(`Codex input tokens: ${codex?.in} | day total: ${s.usd} | full total: ${s.full}`);
  const ok = codex?.in === 200000 && s.usd === codex.usd && typeof s.full === "number" && s.full > s.usd;
  console.log(ok ? "EVIDENCE-CLAIM holds" : "EVIDENCE-CLAIM fails: the partial turn or the full total is missing");
  process.exit(ok ? 0 : 1);
} catch (e) {
  console.log(`EVIDENCE-CLAIM fails: ${e.name} while reading the fixture`);
  process.exit(1);
}
EOF
bun "$w/probe.mjs" "$PWD" "$w"

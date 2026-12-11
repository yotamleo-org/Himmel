#!/usr/bin/env bash
# Test for scripts/statusline/claude-usage-probe.mjs against a fake stdio claude (no network, no credentials).
# shellcheck disable=SC2034  # PROBE used inside eval'd test body strings
# shellcheck disable=SC2016  # single-quoted test body strings intentionally contain $
set -uo pipefail

PROBE="$(cd "$(dirname "$0")" && pwd)/claude-usage-probe.mjs"
command -v node >/dev/null 2>&1 || { echo "FATAL: node required"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq required"; exit 1; }

W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
unset CLAUDE_BIN

cat > "$W/fake-claude.mjs" <<'EOF'
#!/usr/bin/env node
import { appendFileSync } from "node:fs";
import { createInterface } from "node:readline";
const mode = process.env.FAKE_MODE || "ok";
const log = (line) => process.env.FAKE_LOG && appendFileSync(process.env.FAKE_LOG, line + "\n");
log("argv " + process.argv.slice(2).join(" "));
if (mode === "crash") process.exit(1);
const reply = (id, response, subtype = "success") =>
  process.stdout.write(JSON.stringify({ type: "control_response", response: { subtype, request_id: id, response } }) + "\n");
const rateLimits = {
  five_hour: { utilization: 42.5, resets_at: "2026-12-11T05:00:00Z" },
  seven_day: { utilization: 17, resets_at: "2026-12-14T00:00:00Z" },
  model_scoped: [{ display_name: "Fable", utilization: 9, resets_at: "2026-12-14T00:00:00Z" }, { nope: 1 }],
  extra_usage: { is_enabled: true, used_credits: 350, monthly_limit: 5000, utilization: 7 },
  spend: { enabled: true, used: { amount_minor: 1, currency: "USD", exponent: 2 }, limit: { amount_minor: 100, currency: "USD", exponent: 2 } },
};
createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  log("msg " + m.type + " " + (m.request ? m.request.subtype : "") + " " + JSON.stringify(m.request || {}));
  if (m.type !== "control_request" || mode === "silent") return;
  if (m.request.subtype === "initialize") return reply(m.request_id, { commands: [], account: {} });
  if (m.request.subtype !== "get_usage") return;
  if (mode === "refuse") return reply(m.request_id, "boom", "error");
  if (mode === "unavailable") return reply(m.request_id, { rate_limits_available: false, rate_limits: null });
  if (mode === "null") return reply(m.request_id, { rate_limits_available: true, rate_limits: null });
  if (mode === "garbage-then-ok") process.stdout.write("not json\n");
  reply(m.request_id, { rate_limits_available: true, rate_limits: rateLimits });
});
setInterval(() => {}, 1000);
EOF

_failures=0
run_test() {
  local name="$1" body="$2" rc=0
  ( eval "$body" ) || rc=$?
  if [ "$rc" -eq 0 ]; then printf '  PASS  %s\n' "$name"; else printf '  FAIL  %s (rc=%s)\n' "$name" "$rc"; _failures=$((_failures + 1)); fi
}

export CLAUDE_USAGE_PROBE_BIN="$W/fake-claude.mjs"
chmod +x "$W/fake-claude.mjs"

run_test "(1) success -> five_hour/seven_day/model_scoped/extra_usage/spend on stdout, rc 0" '
  export FAKE_MODE=ok; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 0 ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".five_hour.utilization")" = "42.5" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".five_hour.resets_at")" = "2026-12-11T05:00:00Z" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".seven_day.utilization")" = "17" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".model_scoped|length")" = "1" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".model_scoped[0].display_name")" = "Fable" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".extra_usage.used_credits")" = "350" ] || exit 1;
  [ "$(printf "%s" "$out" | jq -r ".spend.limit.amount_minor")" = "100" ] || exit 1;
'

run_test "(2) only initialize + get_usage(skip_behaviors) are sent, never a user message" '
  export FAKE_MODE=ok FAKE_LOG="$W/log2"; : > "$FAKE_LOG"; node "$PROBE" >/dev/null 2>&1 || exit 1;
  [ "$(grep -c "^msg " "$FAKE_LOG")" = "2" ] || exit 1;
  grep -q "^msg control_request initialize" "$FAKE_LOG" || exit 1;
  grep -q "get_usage .*\"skip_behaviors\":true" "$FAKE_LOG" || exit 1;
  grep -q "^msg user" "$FAKE_LOG" && exit 1;
  grep -q -- "--input-format stream-json" "$FAKE_LOG" || exit 1;
  exit 0
'

run_test "(3) rate_limits_available=false -> rc 3, empty stdout" '
  export FAKE_MODE=unavailable; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 3 ] && [ -z "$out" ] || exit 1;
'

run_test "(4) rate_limits null (endpoint 429) -> rc 3, empty stdout" '
  export FAKE_MODE=null; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 3 ] && [ -z "$out" ] || exit 1;
'

run_test "(5) get_usage error response -> rc 2, empty stdout" '
  export FAKE_MODE=refuse; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 2 ] && [ -z "$out" ] || exit 1;
'

run_test "(6) crash -> rc 2, empty stdout" '
  export FAKE_MODE=crash; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 2 ] && [ -z "$out" ] || exit 1;
'

run_test "(7) timeout -> rc 2 within the deadline, child gone" '
  export FAKE_MODE=silent CLAUDE_USAGE_PROBE_TIMEOUT_MS=700 FAKE_LOG="$W/log7"; : > "$FAKE_LOG";
  start=$(date +%s); out=$(node "$PROBE" 2>"$W/err7"); rc=$?; el=$(( $(date +%s) - start ));
  [ "$rc" -eq 2 ] && [ -z "$out" ] && [ "$el" -le 5 ] || exit 1;
  grep -q "timed out" "$W/err7" || exit 1;
  sleep 1; pgrep -f "$W/fake-claude.mjs" >/dev/null && exit 1; exit 0
'

run_test "(8) a non-JSON line from the CLI is skipped" '
  export FAKE_MODE=garbage-then-ok; out=$(node "$PROBE" 2>/dev/null); rc=$?;
  [ "$rc" -eq 0 ] && [ "$(printf "%s" "$out" | jq -r ".seven_day.utilization")" = "17" ] || exit 1;
'

run_test "(9) CLAUDE_BIN is the fallback binary and a missing binary -> rc 2" '
  export FAKE_MODE=ok; unset CLAUDE_USAGE_PROBE_BIN; export CLAUDE_BIN="$W/fake-claude.mjs";
  node "$PROBE" >/dev/null 2>&1 || exit 1;
  export CLAUDE_BIN="$W/does-not-exist"; out=$(node "$PROBE" 2>/dev/null); rc=$?; [ "$rc" -eq 2 ] && [ -z "$out" ] || exit 1;
'

run_test "(10) the helper never touches credentials: no credentials path in the source" '
  grep -q "credentials" "$PROBE" && exit 1; exit 0
'

if [ "$_failures" -ne 0 ]; then echo "FAILED: $_failures"; exit 1; fi
echo "ALL PASS"

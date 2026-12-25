#!/usr/bin/env bash
# evidence: The Codex quota alert is sent once when the reset time of one window shifts by a second, and a genuinely new window still sends, proven under bun (https://bun.sh/docs/cli/run).
# verify: fix
# not-shown: a real Telegram delivery and a live Codex quota reading (https://core.telegram.org/bots/api#sendmessage)
# mutate: scripts/telegram/codex-reset-alert.ts::if (alerted !== null && Math.abs(
# tools: bun
# billed-exempt: calls the alert function with a stub sender; no network or model call is made
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD/scripts/telegram/codex-reset-alert.ts"
[ -f "$src" ] || fail "no alert script at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13197.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cat > "$w/run.ts" <<EOF
import { runCodexResetAlert } from "$src";
let sent = 0;
for (const resets_at of ["2026-12-25T04:37:14.000Z", "2026-12-25T04:37:13.000Z", "2027-01-01T04:37:14.000Z"]) {
  const outcome = runCodexResetAlert({
    env: { CODEX_RESET_ALERT_STATE: "$w/state.json" },
    readBank: () => ({ state: "measured", used_percent: 100, resets_at }),
    send: () => (sent++, true),
  });
  console.log(resets_at, outcome);
}
console.log("messages sent:", sent);
EOF

echo "reset time, then the same window 1s earlier, then the next week"
out="$(bun run "$w/run.ts" 2>&1)" || fail "the alert run crashed"
printf '%s\n' "$out"
want='2026-12-25T04:37:14.000Z sent
2026-12-25T04:37:13.000Z suppressed
2027-01-01T04:37:14.000Z sent
messages sent: 2'
[ "$out" = "$want" ] || fail "expected one message per window"
echo "EVIDENCE-CLAIM holds"

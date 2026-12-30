#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2153,SC2154  # HBIN, U_BIN, calls and STUB_FAIL_IDS are set by the sourced testlib
# State-touching invocations point TELEGRAM_CHANNEL_DIR + BRIDGE_ROOT at temp
# dirs and pass --skip-tasks --skip-plugins --skip-hooks where destructive, so
# the operator's real bridge, scheduled tasks, plugins, and git hooks are
# never touched. Two deliberate exceptions: test 2 sets no env overrides (the
# unknown flag must abort during arg parsing, before any state is read or
# removed), and test 6 points TELEGRAM_CHANNEL_DIR at $HOME on purpose to
# prove the suspicious-path guard refuses it (nothing is removed). The
# bridge-stop step runs only against a stubbed `bun` + supervisor.pid seeded
# in a temp BRIDGE_ROOT; scheduled-job discovery runs only against
# PATH-stubbed atq/at/crontab under --dry-run — except 9e/9f, which
# exercise the WET crontab rewrite against a stdin-capturing crontab stub
# (PATH puts the stub first, so the real crontab is never invoked).
# Partial-delete residue detection is not asserted here: bash has no portable
# way to hold an open handle that blocks rm.
# Usage: bash scripts/test-uninstall.sh
# selector: names unwire-himmel-repo.sh unwire-luna-vault.sh unwire-handover-dir.sh
set -uo pipefail

CLI="$(cd "$(dirname "$0")" && pwd)/uninstall.sh"
NATIVE_MARKER="$(sed -n "s/^ *marker='\(# native invariant gate;.*\)'$/\1/p" "$(dirname "$CLI")/adopt.sh")"
[ -n "$NATIVE_MARKER" ] || { echo "FAIL could not read the native gate marker from adopt.sh"; exit 1; }

TMPDIR=$(cd -P -- "${TMPDIR:-/tmp}" && pwd) || exit 1; export TMPDIR
TMP=$(mktemp -d "${TMPDIR:-/tmp}/uninstall-suite.XXXXXX") || { echo "FAIL could not create temp dir"; exit 1; }
# shellcheck source=tests/testlib-uninstall.sh
. "$(dirname "$CLI")/tests/testlib-uninstall.sh"


mk_state
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "non-interactive without --yes aborts" 2 "$rc"
assert_has "abort message names --yes" "non-interactive run without --yes" "$out"
if [ -f "$CHANNEL/access.json" ] && [ -d "$BRIDGE" ]; then
    echo "PASS nothing removed on abort"
else
    echo "FAIL state was removed despite abort"; FAILED=$((FAILED + 1))
fi

out=$(PATH="$HBIN" bash "$CLI" --bogus </dev/null 2>&1); rc=$?
assert_rc "unknown flag rejected" 2 "$rc"

mk_state
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "dry-run exits 0" 0 "$rc"
assert_has "dry-run prints DRY rm for channel dir" "DRY: rm -rf -- $CHANNEL" "$out"
assert_has "dry-run prints DRY rm for bridge root" "DRY: rm -rf -- $BRIDGE" "$out"
if [ -f "$CHANNEL/access.json" ] && [ -f "$BRIDGE/sessions/S1/inbox.jsonl" ]; then
    echo "PASS dry-run removed nothing"
else
    echo "FAIL dry-run removed state"; FAILED=$((FAILED + 1))
fi
assert_has "dry-run reports bridge not running" "bridge not running" "$out"

mk_state
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-hooks </dev/null 2>&1); rc=$?
assert_has "RED 9: banner warns about user-scope reach" \
    "USER-SCOPE: affects every repo on this machine" "$out"

mk_state
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "--yes run exits 0" 0 "$rc"
if [ -e "$CHANNEL" ] || [ -e "$BRIDGE" ]; then
    echo "FAIL --yes run left state behind"
    FAILED=$((FAILED + 1))
else
    echo "PASS telegram pairing + bridge state removed"
fi
assert_has "--yes run notes BotFather revocation" "revoke the token via @BotFather" "$out"
assert_has "skip-tasks honored" "kept (--skip-tasks)" "$out"
assert_has "skip-plugins honored" "kept (--skip-plugins)" "$out"
assert_has "skip-hooks honored" "kept (--skip-hooks)" "$out"

mk_state
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "--keep-telegram-state run exits 0" 0 "$rc"
if [ -f "$CHANNEL/access.json" ] && [ -d "$BRIDGE" ]; then
    echo "PASS telegram state kept"
else
    echo "FAIL telegram state removed despite --keep-telegram-state"; FAILED=$((FAILED + 1))
fi

mk_state
# shellcheck disable=SC2031 # false positive: seed_plugin_ledger's HOME export
out=$(TELEGRAM_CHANNEL_DIR="$HOME" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "HOME-as-target run halts, exits 2" 2 "$rc"
assert_has "refuses to rm HOME" "refusing to remove suspicious path" "$out"
assert_not_has "guard refusal not reported as rm failure" "failed to remove" "$out"
assert_not_has "guard refusal does not suggest manual removal" "residue remains" "$out"
assert_has "guard refusal halts later steps" "Uninstall INCOMPLETE" "$out"
# shellcheck disable=SC2031 # same false positive as above.
if [ -d "$HOME" ]; then
    echo "PASS HOME survived"
else
    echo "FAIL HOME gone (!)"; FAILED=$((FAILED + 1))
fi

mk_state
STUB_WIN="$TMP/stub-win"
mkdir -p "$STUB_WIN"
cat > "$STUB_WIN/schtasks" <<'STUB_EOF'
#!/usr/bin/env bash
echo "schtasks was invoked: $*" >> "${STUB_WIN_SENTINEL:?}"
exit 0
STUB_EOF
chmod +x "$STUB_WIN/schtasks"
out=$(STUB_WIN_SENTINEL="$TMP/schtasks-sentinel" TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_WIN:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "dry-run with a schtasks on PATH exits 0" 0 "$rc"
assert_not_has "schtasks is not previewed for deletion" "DRY: schtasks" "$out"
assert_not_has "schtasks on PATH is never invoked" "schtasks was invoked" "$(cat "$TMP/schtasks-sentinel" 2>/dev/null)"

mk_state
STUB_NIX="$TMP/stub-nix"
mkdir -p "$STUB_NIX"
cat > "$STUB_NIX/atq" <<'STUB_EOF'
#!/usr/bin/env bash
printf '5\tTue Jun 16 03:00:00 2026 a user\n'
STUB_EOF
cat > "$STUB_NIX/at" <<'STUB_EOF'
#!/usr/bin/env bash
echo 'claude resume for HIMMEL-Resume-X'
STUB_EOF
cat > "$STUB_NIX/crontab" <<'STUB_EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-l" ] && echo '0 3 * * 0 run-something # HIMMEL-Resume-Y'
exit 0
STUB_EOF
chmod +x "$STUB_NIX/atq" "$STUB_NIX/at" "$STUB_NIX/crontab"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "stubbed at/crontab dry-run exits 0" 0 "$rc"
assert_has "at job extracted" "DRY: atrm 5" "$out"
assert_has "crontab strip previewed" "DRY: crontab — strip lines containing HIMMEL-Resume-" "$out"

cat > "$STUB_NIX/atq" <<'STUB_EOF'
#!/usr/bin/env bash
exit 1
STUB_EOF
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "atq-failure dry-run halts with rc=2" 2 "$rc"
assert_has "atq failure WARNs" "WARN: atq failed (rc=1)" "$out"

cat > "$STUB_NIX/atq" <<'STUB_EOF'
#!/usr/bin/env bash
exit 0
STUB_EOF
cat > "$STUB_NIX/crontab" <<'STUB_EOF'
#!/usr/bin/env bash
echo 'crontab: cannot connect to cron daemon' >&2
exit 2
STUB_EOF
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "crontab-failure dry-run halts with rc=2" 2 "$rc"
assert_has "crontab read failure WARNs" "WARN: crontab -l failed (rc=2)" "$out"
assert_not_has "crontab failure not masked as no-jobs" "no matching scheduled jobs found" "$out"
assert_not_has "no rewrite attempted on failed listing" "stripped HIMMEL-Resume-" "$out"

cat > "$STUB_NIX/crontab" <<'STUB_EOF'
#!/usr/bin/env bash
echo 'no crontab for fakeuser' >&2
exit 1
STUB_EOF
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "no-crontab dry-run exits 0" 0 "$rc"
assert_not_has "no-crontab signature not WARNed" "WARN: crontab -l failed" "$out"
assert_has "no-crontab reports no matching jobs" "no matching scheduled jobs found" "$out"

cat > "$STUB_NIX/crontab" <<'STUB_EOF'
#!/usr/bin/env bash
echo 'crontab: some real error' >&2
exit 1
STUB_EOF
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "rc1-real-stderr dry-run halts with rc=2" 2 "$rc"
assert_has "rc1-real-stderr WARNs" "WARN: crontab -l failed (rc=1)" "$out"
assert_not_has "rc1-real-stderr not masked as no-jobs" "no matching scheduled jobs found" "$out"
assert_not_has "rc1-real-stderr rewrite not attempted" "stripped HIMMEL-Resume-" "$out"

mk_state
CRON_CAPTURE="$TMP/cron-capture"
rm -f "$CRON_CAPTURE"
cat > "$STUB_NIX/atq" <<'STUB_EOF'
#!/usr/bin/env bash
exit 0
STUB_EOF
cat > "$STUB_NIX/crontab" <<STUB_EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  printf '%s\n' '0 3 * * 0 run-himmel # HIMMEL-Resume-Y' '15 4 * * * unrelated-job'
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$CRON_CAPTURE"
  exit 0
fi
exit 1
STUB_EOF
chmod +x "$STUB_NIX/atq" "$STUB_NIX/crontab"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "wet crontab rewrite exits 0" 0 "$rc"
assert_has "wet rewrite reports stripped" "stripped HIMMEL-Resume-* lines from crontab" "$out"
assert_not_has "wet rewrite does not WARN" "failed to rewrite crontab" "$out"
if [ -f "$CRON_CAPTURE" ] && grep -qF 'unrelated-job' "$CRON_CAPTURE"; then
    echo "PASS unrelated cron line survives the rewrite"
else
    echo "FAIL unrelated cron line missing from rewritten crontab (capture: $(cat "$CRON_CAPTURE" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
if grep -qF 'HIMMEL-Resume-' "$CRON_CAPTURE" 2>/dev/null; then
    echo "FAIL HIMMEL-Resume- line still present in rewritten crontab"
    FAILED=$((FAILED + 1))
else
    echo "PASS HIMMEL-Resume- line stripped from rewritten crontab"
fi

mk_state
rm -f "$CRON_CAPTURE"
cat > "$STUB_NIX/crontab" <<STUB_EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  echo '0 3 * * 0 run-himmel # HIMMEL-Resume-Y'
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$CRON_CAPTURE"
  exit 0
fi
exit 1
STUB_EOF
chmod +x "$STUB_NIX/crontab"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_NIX:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "all-matched wet rewrite exits 0" 0 "$rc"
assert_has "all-matched rewrite reports stripped" "stripped HIMMEL-Resume-* lines from crontab" "$out"
assert_not_has "all-matched rewrite does not WARN" "failed to rewrite crontab" "$out"
if [ -f "$CRON_CAPTURE" ] && [ ! -s "$CRON_CAPTURE" ]; then
    echo "PASS legitimately empty crontab installed (captured stdin empty)"
else
    echo "FAIL expected empty rewrite capture (capture: $(cat "$CRON_CAPTURE" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi

mk_state
STUB_CAS="$TMP/stub-cas"
mkdir -p "$STUB_CAS"
CAS_FILE="$TMP/cas-file"
CAS_ONCE="$TMP/cas-once"
printf '%s\n' '0 3 * * 0 run-himmel # HIMMEL-Resume-Y' '15 4 * * * unrelated-job' > "$CAS_FILE"
cat > "$STUB_CAS/crontab" <<STUB_EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  cat "$CAS_FILE"
  [ -e "$CAS_ONCE" ] || { : > "$CAS_ONCE"; echo '30 5 * * * operator-edit' >> "$CAS_FILE"; }
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$CAS_FILE"
  exit 0
fi
exit 1
STUB_EOF
cat > "$STUB_CAS/atq" <<'STUB_EOF'
#!/usr/bin/env bash
exit 0
STUB_EOF
chmod +x "$STUB_CAS/atq" "$STUB_CAS/crontab"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_CAS:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "12705: concurrent crontab edit fails the step" 2 "$rc"
assert_has "12705: warns that the crontab changed" "your crontab changed" "$out"
assert_not_has "12705: no strip reported" "stripped HIMMEL-Resume-" "$out"
if grep -qF 'operator-edit' "$CAS_FILE" && grep -qF 'HIMMEL-Resume-Y' "$CAS_FILE"; then
    echo "PASS 12705: the edited crontab is left unwritten"
else
    echo "FAIL 12705: crontab was rewritten (crontab: $(cat "$CAS_FILE"))"; FAILED=$((FAILED + 1))
fi
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_CAS:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "12705: re-run exits 0" 0 "$rc"
if [ "$(cat "$CAS_FILE")" = "$(printf '%s\n' '15 4 * * * unrelated-job' '30 5 * * * operator-edit')" ]; then
    echo "PASS 12705: re-run strips the Himmel row and keeps the edit"
else
    echo "FAIL 12705: unexpected crontab after re-run (crontab: $(cat "$CAS_FILE"))"; FAILED=$((FAILED + 1))
fi

mk_state
STUB_TR="$TMP/stub-tmpreap"
mkdir -p "$STUB_TR"
link_hermetic_tool stat "$STUB_TR"
CRON_FILE="$TMP/cron-file"
printf '%s\n' '15 4 * * * unrelated-job' > "$CRON_FILE"
cat > "$STUB_TR/crontab" <<STUB_EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  [ -s "$CRON_FILE" ] || { echo 'no crontab for fakeuser' >&2; exit 1; }
  cat "$CRON_FILE"
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$CRON_FILE"
  exit 0
fi
exit 1
STUB_EOF
cat > "$STUB_TR/atq" <<'STUB_EOF'
#!/usr/bin/env bash
exit 0
STUB_EOF
chmod +x "$STUB_TR/atq" "$STUB_TR/crontab"
mkdir -p "$HOME/prov-arm" "$HOME/prov-none" "$HOME/ed/.himmel"
STUB_ARM="$TMP/stub-tmpreap-arm"
mkdir -p "$STUB_ARM"
if command -v getent >/dev/null 2>&1; then link_hermetic_tool getent "$STUB_ARM"; fi
if [ "$(uname -s)" = Darwin ]; then
    link_hermetic_tool df "$STUB_ARM"
    link_hermetic_tool mount "$STUB_ARM"
fi
arm_out=$(HIMMEL_PROVENANCE_DIR="$HOME/prov-arm" PATH="$STUB_TR:$STUB_ARM:$HBIN" bash "$(dirname "$CLI")/luna/tmp-reap-cadence.sh" arm 2>&1); arm_rc=$?
assert_rc "12628: real tmp-reap-cadence arm exits 0" 0 "$arm_rc"
if grep -qE '# HIMMEL-TmpReap$' "$CRON_FILE"; then
    echo "PASS 12628: arm installed the HIMMEL-TmpReap row"
else
    echo "FAIL 12628: arm left no HIMMEL-TmpReap row (arm: $arm_out)"; FAILED=$((FAILED + 1))
fi
out=$(HIMMEL_PROVENANCE_DIR="$HOME/prov-none" TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_TR:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "12628: uninstall after arm exits 0" 0 "$rc"
if grep -q 'HIMMEL-TmpReap' "$CRON_FILE"; then
    echo "FAIL 12628: HIMMEL-TmpReap row survives uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS 12628: no HIMMEL-TmpReap row after uninstall"
fi
if [ "$(cat "$CRON_FILE")" = '15 4 * * * unrelated-job' ]; then
    echo "PASS 12628: the crontab is exactly the unrelated row after uninstall"
else
    echo "FAIL 12628: crontab is not exactly the unrelated row (crontab: $(cat "$CRON_FILE"))"; FAILED=$((FAILED + 1))
fi
out=$(HIMMEL_PROVENANCE_DIR="$HOME/prov-none" TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_TR:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "12628: re-running uninstall with the row already absent exits 0" 0 "$rc"
assert_not_has "12628: re-run strips nothing" "stripped the HIMMEL-TmpReap row" "$out"
assert_not_has "12628: re-run does not WARN about the rewrite" "failed to rewrite crontab" "$out"
if [ "$(cat "$CRON_FILE")" = '15 4 * * * unrelated-job' ]; then
    echo "PASS 12628: the crontab is exactly the unrelated row after the re-run"
else
    echo "FAIL 12628: crontab is not exactly the unrelated row after the re-run (crontab: $(cat "$CRON_FILE"))"; FAILED=$((FAILED + 1))
fi
link_hermetic_tool jq "$STUB_TR"
EDITED_ROW='17 * * * * edited-by-the-operator # HIMMEL-TmpReap'
printf '%s\n%s\n' '15 4 * * * unrelated-job' "$EDITED_ROW" > "$CRON_FILE"
(
    . "$(dirname "$CLI")/lib/provenance.sh"
    HIMMEL_PROVENANCE_DIR="$HOME/ed/.himmel"
    export HIMMEL_PROVENANCE_DIR
    prov_begin --writer cadence-arm -- seed-edited >/dev/null
    prov_record register job - --unit HIMMEL-TmpReap --scope user --class code \
        --writer cadence-arm --field 'scheduler="cron"' --field preexisted=false \
        --post-text "$(printf 'job\n17 * * * * original # HIMMEL-TmpReap' | _prov_sha256)" \
        --field identity_v=1 >/dev/null
    prov_end ok >/dev/null
)
out=$(HIMMEL_PROVENANCE_DIR="$HOME/ed/.himmel" TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_TR:$HBIN" \
    bash "$CLI" --yes --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "12628: uninstall with an edited recorded row exits 0" 0 "$rc"
assert_has "12628: the edited recorded row is reported kept" "kept cron line HIMMEL-TmpReap (" "$out"
assert_not_has "12628: the edited recorded row is not reported stripped" "stripped the HIMMEL-TmpReap row" "$out"
if [ "$(cat "$CRON_FILE")" = "$(printf '%s\n%s' '15 4 * * * unrelated-job' "$EDITED_ROW")" ]; then
    echo "PASS 12628: the edited recorded row stays in the crontab"
else
    echo "FAIL 12628: the edited recorded row was removed (crontab: $(cat "$CRON_FILE"))"; FAILED=$((FAILED + 1))
fi

mk_state
printf '99999999\n' > "$BRIDGE/supervisor.pid"
STUB_BUN="$TMP/stub-bun"
mkdir -p "$STUB_BUN"
cat > "$STUB_BUN/bun" <<STUB_EOF
#!/usr/bin/env bash
printf 'BRIDGE_ROOT=%s\nARGS=%s\n' "\$BRIDGE_ROOT" "\$*" > "$TMP/bun-call.log"
exit "\${BUN_STUB_RC:-0}"
STUB_EOF
chmod +x "$STUB_BUN/bun"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$STUB_BUN:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "bridge-stop run exits 0" 0 "$rc"
if grep -q "^BRIDGE_ROOT=$BRIDGE$" "$TMP/bun-call.log" 2>/dev/null; then
    echo "PASS BRIDGE_ROOT passed through to supervisor --kill"
else
    echo "FAIL BRIDGE_ROOT not passed through (log: $(cat "$TMP/bun-call.log" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
if grep -q "supervisor.ts --kill" "$TMP/bun-call.log" 2>/dev/null; then
    echo "PASS supervisor.ts --kill invoked"
else
    echo "FAIL supervisor.ts --kill not invoked"; FAILED=$((FAILED + 1))
fi
if [ -e "$CHANNEL" ] || [ -e "$BRIDGE" ]; then
    echo "FAIL state left behind after successful kill"; FAILED=$((FAILED + 1))
else
    echo "PASS state removed after successful kill"
fi

mk_state
printf '99999999\n' > "$BRIDGE/supervisor.pid"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" BUN_STUB_RC=2 PATH="$STUB_BUN:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "kill-failure run halts with rc=2" 2 "$rc"
assert_has "kill failure WARNs" "supervisor --kill rc=2 — bridge may still be running" "$out"
assert_has "state removal skipped while bridge may run" "SKIPPED: step 1 could not stop the bridge" "$out"
if [ -f "$CHANNEL/access.json" ] && [ -f "$BRIDGE/sessions/S1/inbox.jsonl" ]; then
    echo "PASS state preserved while bridge may be running"
else
    echo "FAIL state removed despite live-bridge risk"; FAILED=$((FAILED + 1))
fi

mk_state
printf '99999999\n' > "$BRIDGE/supervisor.pid"
out=$(TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "bun-missing run halts with rc=2" 2 "$rc"
assert_has "bun missing WARNs" "bun is not on PATH" "$out"
assert_has "bun-missing recovery names both pidfile PIDs" "supervisor and poller PIDs" "$out"
assert_has "bun-missing run skips state removal" "SKIPPED: step 1 could not stop the bridge" "$out"
if [ -f "$CHANNEL/access.json" ]; then
    echo "PASS state preserved when bridge cannot be stopped"
else
    echo "FAIL state removed though bridge could not be stopped"; FAILED=$((FAILED + 1))
fi

rm -rf "$SUITE_HOME/.claude/channels" "$SUITE_HOME/.claude/handover"

seed_settings() {
  cat > "$HIMMEL_USER_SETTINGS" <<'JSON'
{
  "statusLine": {"type":"command","command":"bash \"C:/h/scripts/statusline/bin/statusline.sh\""},
  "env": {"HIMMEL_REPO":"C:/h","LUNA_VAULT_PATH":"C:/v","HANDOVER_DIR":"C:/v/handovers","KEEP_ME":"1"},
  "hooks": {
    "PreToolUse": [
      {"matcher":"Bash","hooks":[
        {"type":"command","command":"bash C:/h/scripts/hooks/auto-approve-safe-bash.sh"},
        {"type":"command","command":"bash /opt/rtk-hook-guard.sh"}
      ]},
      {"matcher":"*","hooks":[{"type":"command","command":"bash C:/h/scripts/hooks/auto-arm-on-cap.sh"}]}
    ],
    "SessionStart": [
      {"hooks":[
        {"type":"command","command":"bash C:/h/scripts/hooks/check-update-available.sh"},
        {"type":"command","command":"bash C:/h/scripts/hooks/inject-initiative.sh"}
      ]}
    ]
  },
  "permissions": {"allow":["mcp__obsidian-vault__obsidian_simple_search"]}
}
JSON
}

seed_settings
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "[6/8] run exits 0" 0 "$rc"
assert_has "[6/8] banner present" "[6/8] Unwiring" "$out"
assert_rc "statusLine kept (no ledger)" "present" "$(jq -r 'if .statusLine == null then "null" else "present" end' "$HIMMEL_USER_SETTINGS")"
assert_has "statusLine kept hand-command printed" "kept (no ledger): statusLine" "$out"
assert_rc "HIMMEL_REPO removed"     "null"   "$(jq -r '.env.HIMMEL_REPO // "null"' "$HIMMEL_USER_SETTINGS")"
assert_rc "LUNA_VAULT_PATH removed" "null"   "$(jq -r '.env.LUNA_VAULT_PATH // "null"' "$HIMMEL_USER_SETTINGS")"
assert_rc "HANDOVER_DIR kept (no ledger)" "C:/v/handovers" "$(jq -r '.env.HANDOVER_DIR // "null"' "$HIMMEL_USER_SETTINGS")"
assert_has "HANDOVER_DIR kept hand-command printed" "kept (no ledger): env.HANDOVER_DIR" "$out"
assert_rc "non-himmel env kept"     "1"      "$(jq -r '.env.KEEP_ME' "$HIMMEL_USER_SETTINGS")"
assert_rc "UNIVERSAL hook removed"  "0"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command|select(test("auto-approve-safe-bash"))]|length' "$HIMMEL_USER_SETTINGS")"
assert_rc "rtk guard preserved"     "1"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command|select(test("rtk-hook-guard"))]|length' "$HIMMEL_USER_SETTINGS")"
assert_rc "dev-only hook preserved" "1"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command|select(test("auto-arm-on-cap"))]|length' "$HIMMEL_USER_SETTINGS")"
assert_rc "inject-initiative removed" "0"    "$(jq -r '[.hooks.SessionStart[].hooks[].command|select(test("inject-initiative"))]|length' "$HIMMEL_USER_SETTINGS")"
assert_rc "SessionStart sibling kept" "1"    "$(jq -r '[.hooks.SessionStart[].hooks[].command|select(test("check-update-available"))]|length' "$HIMMEL_USER_SETTINGS")"
assert_rc "MCP allow preserved"     "mcp__obsidian-vault__obsidian_simple_search" "$(jq -r '.permissions.allow[0]' "$HIMMEL_USER_SETTINGS")"

seed_settings
before=$(cat "$HIMMEL_USER_SETTINGS")
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-settings --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "--skip-settings run exits 0" 0 "$rc"
assert_has "--skip-settings honored" "kept (--skip-settings)" "$out"
assert_rc "--skip-settings leaves file unchanged" "$before" "$(cat "$HIMMEL_USER_SETTINGS")"

seed_settings
before=$(cat "$HIMMEL_USER_SETTINGS")
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "dry-run [6/8] exits 0" 0 "$rc"
assert_has "dry-run prints [6/8] DRY" "DRY: would keep (no ledger) statusLine" "$out"
assert_rc "dry-run leaves settings unchanged" "$before" "$(cat "$HIMMEL_USER_SETTINGS")"

PROJECT="$SUITE_HOME/adopted project"
mkdir -p "$PROJECT/.claude"
seed_settings
cp "$HIMMEL_USER_SETTINGS" "$TMP/user-before.json"
jq 'del(.hooks.PreToolUse[0].hooks[0]) | del(.hooks.SessionStart[0].hooks[1]) |
    del(.env.HIMMEL_REPO) | del(.env.LUNA_VAULT_PATH)' \
    "$TMP/user-before.json" > "$TMP/user-expected.json"
jq '.hooks.PreToolUse = [range(0;10) | {matcher:"Bash",hooks:[{type:"command",command:"bash $CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh"}]}]' \
    "$HIMMEL_USER_SETTINGS" > "$PROJECT/.claude/settings.json"
cp "$PROJECT/.claude/settings.json" "$TMP/project-before.json"
project_uninstall() {
    (cd "$PROJECT" && TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" PATH="$TMP/project-bin:$HBIN" \
        bash "$CLI" --purge-state --skip-tasks --skip-plugins --skip-hooks "$@" </dev/null 2>&1)
}
out=$(project_uninstall); rc=$?
assert_rc "SC6P no consent aborts" 2 "$rc"
assert_rc "SC6P no consent preserves project" "$(cat "$TMP/project-before.json")" "$(cat "$PROJECT/.claude/settings.json")"
out=$(project_uninstall --dry-run); rc=$?
assert_rc "SC6P dry-run exits 0" 0 "$rc"
assert_has "SC6P dry-run names project" "DRY: project settings: would unwire $PROJECT/.claude/settings.json" "$out"
assert_rc "SC6P dry-run preserves project" "$(cat "$TMP/project-before.json")" "$(cat "$PROJECT/.claude/settings.json")"
out=$(project_uninstall --yes --skip-settings); rc=$?
assert_rc "SC6P skip exits 0" 0 "$rc"
assert_rc "SC6P skip preserves project" "$(cat "$TMP/project-before.json")" "$(cat "$PROJECT/.claude/settings.json")"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P project unwire exits 0" 0 "$rc"
assert_has "SC6P project outcome" "project settings: unwired $PROJECT/.claude/settings.json" "$out"
assert_rc "SC6P project residue is zero" 0 "$(jq '[.env.HIMMEL_REPO, .env.LUNA_VAULT_PATH, .hooks.PreToolUse[].hooks[]] | map(select(. != null)) | length' "$PROJECT/.claude/settings.json")"
assert_rc "SC6P project statusLine kept (no ledger)" "command" "$(jq -r '.statusLine.type // "null"' "$PROJECT/.claude/settings.json")"
assert_rc "SC6P project HANDOVER_DIR kept (no ledger)" "C:/v/handovers" "$(jq -r '.env.HANDOVER_DIR // "null"' "$PROJECT/.claude/settings.json")"
assert_rc "SC6P preserves unrelated env" 1 "$(jq -r '.env.KEEP_ME' "$PROJECT/.claude/settings.json")"
cmp -s "$TMP/user-expected.json" "$HIMMEL_USER_SETTINGS"; rc=$?
assert_rc "SC6P user behavior byte-identical" 0 "$rc"
rm "$PROJECT/.claude/settings.json"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P absent project exits 0" 0 "$rc"
assert_has "SC6P absent project outcome" "project settings: none found" "$out"
cp "$TMP/project-before.json" "$PROJECT/.claude/settings.json"
printf 'invalid json\n' > "$HIMMEL_USER_SETTINGS"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P invalid user halts" 2 "$rc"
assert_rc "SC6P halted project unchanged" "$(cat "$TMP/project-before.json")" "$(cat "$PROJECT/.claude/settings.json")"
cp "$TMP/user-before.json" "$HIMMEL_USER_SETTINGS"
printf 'invalid json\n' > "$PROJECT/.claude/settings.json"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P invalid project halts" 2 "$rc"
assert_not_has "SC6P invalid project never claims unwired" "project settings: unwired" "$out"
assert_not_has "SC6P invalid project never completes" "Uninstall complete." "$out"
for hv in '[]' '"x"' '1'; do
    jq -n --argjson h "$hv" '{hooks: $h}' > "$PROJECT/.claude/settings.json"
    cp "$PROJECT/.claude/settings.json" "$TMP/project-nonobj.json"
    out=$(project_uninstall --yes); rc=$?
    assert_rc "SC6P-NO hooks=$hv exits clean or halted" 1 "$([ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] && echo 1 || echo 0)"
    assert_rc "SC6P-NO hooks=$hv project settings not emptied" 1 "$([ -s "$PROJECT/.claude/settings.json" ] && echo 1 || echo 0)"
    cmp -s "$TMP/project-nonobj.json" "$PROJECT/.claude/settings.json"; rc=$?
    assert_rc "SC6P-NO hooks=$hv project settings byte-identical" 0 "$rc"
done
REAL_CLI="$CLI"
SOURCE_FIXTURE="$SUITE_HOME/source-checkout"
mkdir -p "$SOURCE_FIXTURE/scripts" "$SOURCE_FIXTURE/.claude" "$TMP/project-bin"
cp "$CLI" "$SOURCE_FIXTURE/scripts/uninstall.sh"
ln -s "$(dirname "$REAL_CLI")/lib" "$SOURCE_FIXTURE/scripts/lib"
ln -s "$(dirname "$REAL_CLI")/install" "$SOURCE_FIXTURE/scripts/install"
link_hermetic_tool git "$TMP/project-bin"
git init -q "$SOURCE_FIXTURE"
cp "$TMP/project-before.json" "$SOURCE_FIXTURE/.claude/settings.json"
git -C "$SOURCE_FIXTURE" add scripts/uninstall.sh .claude/settings.json
git -C "$SOURCE_FIXTURE" -c user.name=Test -c user.email=test@example.invalid commit -qm 'test: fixture'
CLI="$SOURCE_FIXTURE/scripts/uninstall.sh"
PROJECT="$SOURCE_FIXTURE"
seed_settings
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P own source checkout exits 0" 0 "$rc"
assert_has "SC6P own source checkout kept" "himmel's own checkout" "$out"
cmp -s "$TMP/project-before.json" "$PROJECT/.claude/settings.json"; rc=$?
assert_rc "SC6P own tracked settings unchanged" 0 "$rc"
git -C "$SOURCE_FIXTURE" worktree add -q --detach "$SUITE_HOME/source-linked" HEAD
PROJECT="$SUITE_HOME/source-linked"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P linked source checkout exits 0" 0 "$rc"
assert_has "SC6P linked source checkout kept" "himmel's own checkout" "$out"
cmp -s "$TMP/project-before.json" "$PROJECT/.claude/settings.json"; rc=$?
assert_rc "SC6P linked tracked settings unchanged" 0 "$rc"
CLI="$REAL_CLI"
PROJECT="$SUITE_HOME/adopted project"
git init -q "$PROJECT"
cp "$TMP/project-before.json" "$PROJECT/.claude/settings.json"
git -C "$PROJECT" add .claude/settings.json
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P tracked adopter unwire exits 0" 0 "$rc"
assert_has "SC6P tracked adopter unwired" "project settings: unwired" "$out"
rm "$PROJECT/.claude/settings.json"
cp "$TMP/project-before.json" "$SUITE_HOME/symlink-dest.json"
ln -s "$SUITE_HOME/symlink-dest.json" "$PROJECT/.claude/settings.json"
cp "$TMP/project-before.json" "$TMP/symlink-before.json"
out=$(project_uninstall --yes); rc=$?
assert_rc "SC6P symlink target refused" 2 "$rc"
cmp -s "$TMP/symlink-before.json" "$SUITE_HOME/symlink-dest.json"; rc=$?
assert_rc "SC6P symlink destination unchanged" 0 "$rc"
seed_settings

H_BIN="$TMP/h-home/h-bin"
mkdir -p "$H_BIN"
link_hermetic_tool git "$H_BIN"
H_CHECKOUT="$TMP/h-home/h-checkout"
mkdir -p "$H_CHECKOUT/scripts"
cp "$CLI" "$H_CHECKOUT/scripts/uninstall.sh"
ln -s "$(dirname "$CLI")/install" "$H_CHECKOUT/scripts/install"
ln -s "$(dirname "$CLI")/lib" "$H_CHECKOUT/scripts/lib"
git init -q "$H_CHECKOUT"
H_PROJECT="$TMP/h-home/h-project"
mkdir -p "$H_PROJECT"
git init -q "$H_PROJECT"
mkdir -p "$H_PROJECT/.git/hooks"
for hook in commit-msg pre-commit pre-push; do
    printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" \
        > "$H_PROJECT/.git/hooks/$hook"
    chmod 755 "$H_PROJECT/.git/hooks/$hook"
    if [ ! -x "$H_PROJECT/.git/hooks/$hook" ]; then echo "FAIL SC6H $hook seeded"; FAILED=$((FAILED + 1)); fi
done
printf '#!/usr/bin/env bash\n# ACME-2771: native invariant gate; lint hooks require pre-commit.\nexit 0\n' \
    > "$H_PROJECT/.git/hooks/pre-push"
mkdir -p "$TMP/h-home"
mkdir -p "$H_PROJECT/.git/hooks/himmel-payload"
printf '#!/usr/bin/env bash\nexit 0\n' > "$H_PROJECT/.git/hooks/himmel-payload/pre-commit-hook.sh"
chmod 755 "$H_PROJECT/.git/hooks/himmel-payload/pre-commit-hook.sh"
out=$(cd "$H_PROJECT" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" \
    bash "$H_CHECKOUT/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6H project native-gate removal exits 0" 0 "$rc"
assert_has "SC6H completion reported" "Uninstall complete." "$out"
for hook in commit-msg pre-commit pre-push; do
    assert_has "SC6H removed $hook reported" "removed native gate: $H_PROJECT/.git/hooks/$hook" "$out"
    if [ ! -e "$H_PROJECT/.git/hooks/$hook" ]; then echo "PASS SC6H $hook removed"
    else echo "FAIL SC6H $hook survived"; FAILED=$((FAILED + 1)); fi
done
assert_has "SC6H removed native payload reported" "removed native payload: $H_PROJECT/.git/hooks/himmel-payload" "$out"
if [ ! -e "$H_PROJECT/.git/hooks/himmel-payload" ]; then echo "PASS SC6H payload dir removed"
else echo "FAIL SC6H payload dir survived"; FAILED=$((FAILED + 1)); fi

H_PROJECT2="$TMP/h-home/h-project2"
mkdir -p "$H_PROJECT2"
git init -q "$H_PROJECT2"
mkdir -p "$H_PROJECT2/.git/hooks"
out=$(cd "$H_PROJECT2" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" \
    bash "$H_CHECKOUT/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6I absent-payload run exits 0" 0 "$rc"
assert_not_has "SC6I no payload line when absent" "native payload" "$out"

H_PROJECT3="$TMP/h-home/h-project3"
mkdir -p "$H_PROJECT3"
git init -q "$H_PROJECT3"
mkdir -p "$H_PROJECT3/.git/hooks/himmel-payload"
printf '#!/usr/bin/env bash\nexit 0\n' > "$H_PROJECT3/.git/hooks/himmel-payload/pre-commit-hook.sh"
chmod 755 "$H_PROJECT3/.git/hooks/himmel-payload/pre-commit-hook.sh"
out=$(cd "$H_PROJECT3" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" \
    bash "$H_CHECKOUT/scripts/uninstall.sh" --dry-run --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6I dry-run exits 0" 0 "$rc"
assert_has "SC6I dry-run previews payload removal" "DRY: would remove native payload: $H_PROJECT3/.git/hooks/himmel-payload" "$out"
if [ -e "$H_PROJECT3/.git/hooks/himmel-payload" ]; then echo "PASS SC6I dry-run payload dir preserved"
else echo "FAIL SC6I dry-run payload dir removed"; FAILED=$((FAILED + 1)); fi

H_PROJECT4="$TMP/h-home/h-project4"
mkdir -p "$H_PROJECT4"
git init -q "$H_PROJECT4"
H_EXTHOOKS="$TMP/h-home/h-exthooks"
mkdir -p "$H_EXTHOOKS/himmel-payload"
printf 'unrelated external data, not written by adopt.sh\n' > "$H_EXTHOOKS/himmel-payload/unrelated-file.txt"
for hook in commit-msg pre-commit pre-push; do
    printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" \
        > "$H_EXTHOOKS/$hook"
    chmod 755 "$H_EXTHOOKS/$hook"
done
git -C "$H_PROJECT4" config core.hooksPath "$H_EXTHOOKS"
H_BIN4="$TMP/h-home/h-bin4"
mkdir -p "$H_BIN4"
link_hermetic_tool git "$H_BIN4"
printf '#!/usr/bin/env bash\nexit 0\n' > "$H_BIN4/pre-commit"
chmod 755 "$H_BIN4/pre-commit"
out=$(cd "$H_PROJECT4" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN4:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" \
    bash "$H_CHECKOUT/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6J configured-hooksPath run exits 0" 0 "$rc"
for hook in commit-msg pre-commit pre-push; do
    assert_has "SC6J removed $hook reported under configured hooksPath" "removed native gate: $H_EXTHOOKS/$hook" "$out"
    if [ ! -e "$H_EXTHOOKS/$hook" ]; then echo "PASS SC6J $hook removed"
    else echo "FAIL SC6J $hook survived"; FAILED=$((FAILED + 1)); fi
done
assert_not_has "SC6J no payload removal line under configured hooksPath" "native payload" "$out"
if [ -e "$H_EXTHOOKS/himmel-payload/unrelated-file.txt" ]; then echo "PASS SC6J unrelated himmel-payload survived"
else echo "FAIL SC6J unrelated himmel-payload was removed"; FAILED=$((FAILED + 1)); fi

H_PROJECT4B="$TMP/h-home/h-project4b"
mkdir -p "$H_PROJECT4B"
git init -q "$H_PROJECT4B"
git -C "$H_PROJECT4B" config core.hooksPath .githooks
mkdir -p "$H_PROJECT4B/.githooks" "$H_PROJECT4B/.git/himmel-payload/packs"
for hook in commit-msg pre-commit pre-push; do
    printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" > "$H_PROJECT4B/.githooks/$hook"
    chmod 755 "$H_PROJECT4B/.githooks/$hook"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$H_PROJECT4B/.git/himmel-payload/packs/run.sh"
out=$(cd "$H_PROJECT4B" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN4:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" \
    bash "$H_CHECKOUT/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1) || true
assert_has "SC6J2 git-directory payload removal reported" "removed native payload: $H_PROJECT4B/.git/himmel-payload" "$out"
if [ ! -e "$H_PROJECT4B/.git/himmel-payload" ]; then echo "PASS SC6J2 git-directory payload removed"
else echo "FAIL SC6J2 git-directory payload survived"; FAILED=$((FAILED + 1)); fi

H_BIN5="$TMP/h-home/h-bin5"
mkdir -p "$H_BIN5"
link_hermetic_tool git "$H_BIN5"
printf '#!/usr/bin/env bash\nexit 0\n' > "$H_BIN5/pre-commit"
chmod 755 "$H_BIN5/pre-commit"
H_NONGIT="$TMP/h-home/h-nongit"
mkdir -p "$H_NONGIT"
_h_ambient=""; _h_d="$H_NONGIT"
while [ "$_h_d" != "/" ] && [ "$_h_d" != "." ]; do
    _h_d=$(dirname "$_h_d")
    if [ -e "$_h_d/.git" ] || [ -L "$_h_d/.git" ]; then _h_ambient="$_h_d/.git"; break; fi
done
if [ -n "$_h_ambient" ]; then
    fail "SC6K needs no .git above $H_NONGIT but found $_h_ambient (a stray, e.g. an empty /tmp/.git): rmdir it when no suite is running"
else
out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_NONGIT" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6K non-git HOOKS_REPO_ROOT exits 0" 0 "$rc"
assert_has "SC6K skip line names the non-git work tree" \
    "skipped: $H_NONGIT is not a git work tree — no repo-local hooks to remove (run from the adopted project to remove its hooks)" "$out"
assert_not_has "SC6K no git-hooks fail_step" "git hooks:" "$out"
assert_has "SC6K step 6 still ran" "kept (--skip-settings)." "$out"
assert_has "SC6K completion reported" "Uninstall complete." "$out"
fi

H_DUBIOUS="$TMP/h-home/h-dubious"
mkdir -p "$H_DUBIOUS"
printf 'gitdir: %s/nonexistent-gitdir\n' "$TMP" > "$H_DUBIOUS/.git"
out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_DUBIOUS" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6L dubious-ownership HOOKS_REPO_ROOT exits 2" 2 "$rc"
assert_has "SC6L error names the hooks-repo git status as unresolved" \
    "could not confirm whether $H_DUBIOUS is a git work tree" "$out"
assert_has "SC6L surfaces git's own unresolved-repo message" \
    "fatal:" "$out"
assert_not_has "SC6L does not take the non-git clean-skip line" \
    "is not a git work tree — no repo-local hooks to remove" "$out"
assert_has "SC6L later step 6 halted as a consequence" \
    "[6/8] settings unwire: skipped — halted after an earlier failure" "$out"

H_CORRUPT="$TMP/h-home/h-corrupt"
mkdir -p "$H_CORRUPT/.git/hooks"
printf '#!/bin/sh\n' > "$H_CORRUPT/.git/hooks/pre-commit"
out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_CORRUPT" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6M corrupted-.git HOOKS_REPO_ROOT exits 2" 2 "$rc"
assert_has "SC6M error names the hooks-repo git status as unresolved" \
    "could not confirm whether $H_CORRUPT is a git work tree" "$out"
assert_not_has "SC6M does not take the non-git clean-skip line" \
    "is not a git work tree — no repo-local hooks to remove" "$out"
assert_has "SC6M later step 6 halted as a consequence" \
    "[6/8] settings unwire: skipped — halted after an earlier failure" "$out"

H_SUBDIR_PARENT="$TMP/h-home/h-subdir-parent"
mkdir -p "$H_SUBDIR_PARENT/sub/dir"
printf 'gitdir: %s/nonexistent-gitdir\n' "$TMP" > "$H_SUBDIR_PARENT/.git"
out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_SUBDIR_PARENT/sub/dir" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6N dubious-ownership subdirectory HOOKS_REPO_ROOT exits 2" 2 "$rc"
assert_has "SC6N error names the hooks-repo git status as unresolved" \
    "could not confirm whether $H_SUBDIR_PARENT/sub/dir is a git work tree" "$out"
assert_not_has "SC6N does not take the non-git clean-skip line" \
    "is not a git work tree — no repo-local hooks to remove" "$out"
assert_has "SC6N later step 6 halted as a consequence" \
    "[6/8] settings unwire: skipped — halted after an earlier failure" "$out"

H_RELROOT="$TMP/h-home/h-relroot"
mkdir -p "$H_RELROOT/mid/leaf"
printf 'gitdir: %s/nonexistent-gitdir\n' "$TMP" > "$H_RELROOT/.git"
out=$(cd "$H_RELROOT/mid" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="leaf" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6O relative HOOKS_REPO_ROOT refused up front" 3 "$rc"
assert_has "SC6O refusal names the relative target" \
    "is not an absolute path" "$out"
assert_not_has "SC6O does not take the non-git clean-skip line (textual fixed point missed the real ancestor)" \
    "is not a git work tree — no repo-local hooks to remove" "$out"

H_DANGLING="$TMP/h-home/h-dangling"
mkdir -p "$H_DANGLING"
ln -s "$TMP/nonexistent-target" "$H_DANGLING/.git"
out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
    TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_DANGLING" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "SC6Q dangling .git symlink refused up front" 3 "$rc"
assert_has "SC6Q refusal names the dangling symlink" \
    "meets a dangling symlink" "$out"
assert_has "SC6Q refusal names a target under the dangling .git" \
    "target $H_DANGLING/.git/" "$out"
assert_not_has "SC6Q does not take the non-git clean-skip line" \
    "is not a git work tree — no repo-local hooks to remove" "$out"
assert_not_has "SC6Q no step ran" "[2/8]" "$out"

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP SC6R inaccessible ancestor: running as root, chmod cannot deny access"
else
    H_UNREAD_ROOT="$TMP/h-home/h-unread-root"
    mkdir -p "$H_UNREAD_ROOT/blocked/leaf"
    chmod 100 "$H_UNREAD_ROOT/blocked"
    out=$(mkdir -p "$TMP/h-home/cwd" && cd "$TMP/h-home/cwd" && HOME="$TMP/h-home" HIMMEL_USER_SETTINGS="$TMP/h-home/user-settings.json" PATH="$H_BIN5:$HBIN" \
        TELEGRAM_CHANNEL_DIR="$TMP/h-home/.claude/channels/telegram" BRIDGE_ROOT="$TMP/h-home/.claude/handover/bridge" \
        HIMMELCTL_CACHE_DIR="$TMP/h-home/.claude/himmel" HIMMEL_UNINSTALL_REPO_ROOT="$H_UNREAD_ROOT/blocked/leaf" \
        bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
    chmod 0755 "$H_UNREAD_ROOT/blocked"
    assert_rc "SC6R inaccessible ancestor exits 2" 2 "$rc"
    assert_has "SC6R error names the inaccessible ancestor" \
        "inaccessible ancestor" "$out"
    assert_has "SC6R error names the hooks-repo git status as unresolved" \
        "could not confirm whether $H_UNREAD_ROOT/blocked/leaf is a git work tree" "$out"
    assert_not_has "SC6R does not take the non-git clean-skip line" \
        "is not a git work tree — no repo-local hooks to remove" "$out"
    assert_has "SC6R later step 6 halted as a consequence" \
        "[6/8] settings unwire: skipped — halted after an earlier failure" "$out"
fi

FAKE_HOME="$TMP/fakehome"
mkdir -p "$FAKE_HOME/.local/bin"
for _t in claude pre-commit; do
    printf '#!/usr/bin/env bash\necho "STUB %s $*"\nexit 0\n' "$_t" > "$FAKE_HOME/.local/bin/$_t"
    chmod +x "$FAKE_HOME/.local/bin/$_t"
done
printf '#!/usr/bin/env bash\necho "[]"\n' > "$FAKE_HOME/.local/bin/claude"
SEED_HOME="$FAKE_HOME" seed_plugin_ledger "" ""
EMPTY_HOME="$TMP/emptyhome"
mkdir -p "$EMPTY_HOME"

out=$(mkdir -p "$FAKE_HOME/cwd" && cd "$FAKE_HOME/cwd" && HOME="$FAKE_HOME" HIMMEL_USER_SETTINGS="$FAKE_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FAKE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FAKE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAKE_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --dry-run --skip-tasks </dev/null 2>&1); rc=$?
assert_rc "off-PATH tools resolved: exits 0" 0 "$rc"
assert_not_has "claude not reported missing" "claude CLI not on PATH" "$out"
assert_not_has "pre-commit not reported missing" "pre-commit not on PATH" "$out"
assert_has "resolved claude named" "$FAKE_HOME/.local/bin/claude" "$out"
assert_has "step 5 runs the resolved pre-commit" \
    "DRY: $FAKE_HOME/.local/bin/pre-commit uninstall" "$out"
assert_has "completion reported when nothing was skipped" "Uninstall complete." "$out"

out=$(mkdir -p "$EMPTY_HOME/cwd" && cd "$EMPTY_HOME/cwd" && HOME="$EMPTY_HOME" HIMMEL_USER_SETTINGS="$EMPTY_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$EMPTY_HOME/.claude/channels/telegram" BRIDGE_ROOT="$EMPTY_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$EMPTY_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --dry-run --skip-tasks </dev/null 2>&1); rc=$?
assert_rc "unresolvable tools exit 2" 2 "$rc"
assert_not_has "no false completion claim" "Uninstall complete." "$out"
assert_has "incomplete verdict named" "Uninstall INCOMPLETE" "$out"
assert_has "skipped plugin step named" "[4/8] Claude plugins" "$out"
assert_has "skipped hook step named" "[5/8] git hooks" "$out"
assert_has "search locations printed" "looked in:" "$out"
assert_has "a known install location is named" ".local/bin/claude" "$out"

out=$(mkdir -p "$EMPTY_HOME/cwd" && cd "$EMPTY_HOME/cwd" && HOME="$EMPTY_HOME" HIMMEL_USER_SETTINGS="$EMPTY_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$EMPTY_HOME/.claude/channels/telegram" BRIDGE_ROOT="$EMPTY_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$EMPTY_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "explicit --skip-plugins/--skip-hooks exits 0" 0 "$rc"
assert_has "explicit skip still completes" "Uninstall complete." "$out"

FAILHOME="$TMP/failhome"
mkdir -p "$FAILHOME/.local/bin"
printf '#!/usr/bin/env bash\necho "STUB claude (failing) $*"\nexit 1\n' > "$FAILHOME/.local/bin/claude"
chmod +x "$FAILHOME/.local/bin/claude"
SEED_HOME="$FAILHOME" seed_plugin_ledger "test-plugin@himmel" ""
out=$(mkdir -p "$FAILHOME/cwd" && cd "$FAILHOME/cwd" && HOME="$FAILHOME" HIMMEL_USER_SETTINGS="$FAILHOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FAILHOME/.claude/channels/telegram" BRIDGE_ROOT="$FAILHOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAILHOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "failing claude stub exits 2" 2 "$rc"
assert_not_has "no false completion claim (failing plugins)" "Uninstall complete." "$out"
assert_has "incomplete verdict named (failing plugins)" "Uninstall INCOMPLETE" "$out"
assert_has "step 4 named incomplete" "[4/8] Claude plugins" "$out"
assert_has "uninstall-plugins.sh WARN still present" "uninstall-plugins.sh reported failures" "$out"

FAILHOME2="$TMP/failhome2"
mkdir -p "$FAILHOME2/.local/bin"
printf '#!/usr/bin/env bash\necho "STUB pre-commit (failing) $*"\nexit 1\n' > "$FAILHOME2/.local/bin/pre-commit"
chmod +x "$FAILHOME2/.local/bin/pre-commit"
out=$(mkdir -p "$FAILHOME2/cwd" && cd "$FAILHOME2/cwd" && HOME="$FAILHOME2" HIMMEL_USER_SETTINGS="$FAILHOME2/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FAILHOME2/.claude/channels/telegram" BRIDGE_ROOT="$FAILHOME2/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAILHOME2/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-settings </dev/null 2>&1); rc=$?
assert_rc "failing pre-commit stub exits 2" 2 "$rc"
assert_not_has "no false completion claim (failing hooks)" "Uninstall complete." "$out"
assert_has "incomplete verdict named (failing hooks)" "Uninstall INCOMPLETE" "$out"
assert_has "step 5 named incomplete" "[5/8] git hooks" "$out"
assert_has "pre-commit uninstall WARN still present" "pre-commit uninstall pre-commit (default) failed" "$out"

mk_cache() {
    CACHE="${1:-$SUITE_HOME/.claude/himmel}"
    rm -rf "$CACHE"
    mkdir -p "$CACHE"
    printf '{"profile":"starter"}\n' > "$CACHE/install-profile.json"
    printf '{"items":{}}\n' > "$CACHE/state.json"
}

mk_cache
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "cache dry-run exits 0" 0 "$rc"
assert_has "dry-run previews the cache removal" "DRY: rm -rf -- $CACHE" "$out"
assert_has "dry-run names the install profile" "install-profile.json" "$out"
if [ -f "$CACHE/install-profile.json" ] && [ -f "$CACHE/state.json" ]; then
    echo "PASS dry-run left the himmelctl cache in place"
else
    echo "FAIL dry-run removed the himmelctl cache"; FAILED=$((FAILED + 1))
fi

mk_cache "$SUITE_HOME/.himmel"
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "cache removal run exits 0" 0 "$rc"
assert_has "cache removal reported" "removed: $CACHE" "$out"
if [ -e "$CACHE" ]; then
    echo "FAIL himmelctl cache survived uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS himmelctl cache removed"
fi

mk_cache
HOOK_SH="$(dirname "$CLI")/hooks/check-update-available.sh"
NG="$TMP/nongit-install"; rm -rf "$NG"; mkdir -p "$NG/scripts/hooks" "$NG/scripts/lib"
cp "$HOOK_SH" "$NG/scripts/hooks/"
cp "$(dirname "$HOOK_SH")/../lib/detach.sh" "$(dirname "$HOOK_SH")/../lib/release-check.sh" "$NG/scripts/lib/"
printf '0.3.0\n' > "$NG/VERSION"
printf 'detach_run() { "$@" || true; }\n' > "$NG/scripts/lib/detach.sh"
NGBIN="$TMP/ngbin"; mkdir -p "$NGBIN"
printf '#!/usr/bin/env bash\nexit 6\n' > "$NGBIN/curl"; chmod +x "$NGBIN/curl"
env -u CLAUDE_PROJECT_DIR -u UPDATE_CHECK_STATE_DIR HIMMELCTL_CACHE_DIR="$CACHE" PATH="$NGBIN:$PATH" \
    UPDATE_CHECK_INTERVAL=0 bash "$NG/scripts/hooks/check-update-available.sh" >/dev/null 2>&1 || true
for f in himmel-update-check-last himmel-update-check-first himmel-latest-release.fail; do
    if [ -f "$CACHE/$f" ]; then echo "PASS the update-check hook wrote $f into the himmelctl cache dir"
    else echo "FAIL the update-check hook did not write $f into \$HIMMELCTL_CACHE_DIR"; FAILED=$((FAILED + 1)); fi
done
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "update-check state dry-run exits 0" 0 "$rc"
assert_has "dry-run names the update-check stamp" "contains: $CACHE/himmel-update-check-first" "$out"
assert_has "dry-run names the throttle stamp" "contains: $CACHE/himmel-update-check-last" "$out"
assert_has "dry-run names the failure reason" "contains: $CACHE/himmel-latest-release.fail" "$out"
if [ -f "$CACHE/himmel-update-check-first" ]; then echo "PASS dry-run left the update-check state in place"
else echo "FAIL dry-run removed the update-check state"; FAILED=$((FAILED + 1)); fi
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "update-check state removal run exits 0" 0 "$rc"
if [ -e "$CACHE/himmel-update-check-first" ] || [ -e "$CACHE/himmel-update-check-last" ] || [ -e "$CACHE" ]; then
    echo "FAIL update-check state survived uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS update-check state removed with the cache"
fi

mk_cache
REAL_SCRIPTS="$(dirname "$CLI")"
LLD="$TMP/launch20c"; mkdir -p "$LLD/scripts/lib" "$LLD/scripts/handover/chief-kit"
for _e in "$REAL_SCRIPTS"/*; do
    case "${_e##*/}" in lib|handover) ;; *) ln -s "$_e" "$LLD/scripts/${_e##*/}" ;; esac
done
for _e in "$REAL_SCRIPTS"/lib/*; do ln -s "$_e" "$LLD/scripts/lib/${_e##*/}"; done
for _e in "$REAL_SCRIPTS"/handover/*; do
    case "${_e##*/}" in chief-kit) ;; *) ln -s "$_e" "$LLD/scripts/handover/${_e##*/}" ;; esac
done
for _e in "$REAL_SCRIPTS"/handover/chief-kit/*; do ln -s "$_e" "$LLD/scripts/handover/chief-kit/${_e##*/}"; done
for _e in lib/chokepoint-seam-guard.sh handover/chief-kit/headed-arm-worker.sh; do
    rm -f "$LLD/scripts/$_e"; cp "$REAL_SCRIPTS/$_e" "$LLD/scripts/$_e"
done
WORKER_SESSION_SH="$LLD/scripts/handover/chief-kit/headed-arm-worker.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$LLD/target.sh"; printf '#!/usr/bin/env bash\necho PROCEED\n' > "$LLD/preflight.sh"
chmod +x "$LLD/target.sh" "$LLD/preflight.sh"
printf '%s\n' '---' 'description: fixture brief' '---' '> **Prior art:** none found (qmd -c jira-himmel "fixture")' > "$LLD/doc.md"
mkdir -p "$SUITE_HOME/.himmel/eval/worker-wt"
export UNGUARDED_LAUNCH_OK=1
export HEADED_ARM_REPO="$SUITE_HOME/.himmel/eval/worker-wt"
mkdir -p "$LLD/ctl-cache"
HIMMEL_FLEET_SLOTS="$LLD/slots-ctl" HEADED_ARM_WORKER_TARGET="$LLD/target.sh" HEADED_ARM_WORKER_PREFLIGHT="$LLD/preflight.sh" \
    HIMMELCTL_CACHE_DIR="$LLD/ctl-cache" \
    bash "$WORKER_SESSION_SH" --no-profile ACME-3270-ctl "$LLD/doc.md" "$LLD/sig" 99999999999 "$LLD/log" claude-sonnet-5 >/dev/null 2>&1 || true
if [ -e "$SUITE_HOME/.claude.json" ]; then echo "PASS control: an unscrubbed worker-session HEADED_ARM_REPO makes the launcher pre-trust into HOME"
else echo "FAIL control: the unscrubbed launch did not pre-trust, so the scrub check below proves nothing"; FAILED=$((FAILED + 1)); fi
rm -f "$SUITE_HOME/.claude.json"
HIMMEL_FLEET_SLOTS="$LLD/slots" HEADED_ARM_WORKER_TARGET="$LLD/target.sh" HEADED_ARM_WORKER_PREFLIGHT="$LLD/preflight.sh" \
    HIMMELCTL_CACHE_DIR="$CACHE" env -u HEADED_ARM_REPO -u WORKER_SESSION_REPO \
    bash "$WORKER_SESSION_SH" --no-profile ACME-3270-u1 "$LLD/doc.md" "$LLD/sig" 99999999999 "$LLD/log" claude-sonnet-5 >/dev/null 2>&1 || true
unset HEADED_ARM_REPO
unset UNGUARDED_LAUNCH_OK
if [ -e "$SUITE_HOME/.claude.json" ]; then echo "FAIL the launcher pre-trusted into the suite HOME ($SUITE_HOME/.claude.json) - HEADED_ARM_REPO leaked in from the session"; FAILED=$((FAILED + 1))
else echo "PASS a worker-session HEADED_ARM_REPO did not reach the launcher (no suitehome/.claude.json)"; fi
rm -rf "$SUITE_HOME/.himmel"
if [ -f "$CACHE/launch-logs/ACME-3270-u1.log" ]; then echo "PASS the launcher wrote its launch record into the himmelctl cache dir"
else echo "FAIL the launcher did not write launch-logs/ACME-3270-u1.log into \$HIMMELCTL_CACHE_DIR"; FAILED=$((FAILED + 1)); fi
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --dry-run --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "launch-record dry-run exits 0" 0 "$rc"
assert_has "dry-run names the launch-record dir with its count" "contains: $CACHE/launch-logs/ (1 launch record(s), *.log)" "$out"
if [ -f "$CACHE/launch-logs/ACME-3270-u1.log" ]; then echo "PASS dry-run left the launch record in place"
else echo "FAIL dry-run removed the launch record"; FAILED=$((FAILED + 1)); fi
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "launch-record removal run exits 0" 0 "$rc"
if [ -e "$CACHE/launch-logs" ] || [ -e "$CACHE" ]; then
    echo "FAIL the launch record survived uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS the launch record was removed with the cache"
fi

out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$SUITE_HOME/.claude/himmel" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "absent cache exits 0" 0 "$rc"
assert_has "absent cache reported, not removed" "absent, skipping: $SUITE_HOME/.claude/himmel" "$out"

out=$(mkdir -p "$FAKE_HOME/cwd" && cd "$FAKE_HOME/cwd" && HOME="$FAKE_HOME" HIMMEL_USER_SETTINGS="$FAKE_HOME/user-settings.json" TELEGRAM_CHANNEL_DIR="$FAKE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FAKE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAKE_HOME" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_has "suspicious cache path refused" "refusing to remove suspicious path" "$out"
if [ -x "$FAKE_HOME/.local/bin/claude" ]; then
    echo "PASS suspicious cache path left \$HOME intact"
else
    echo "FAIL suspicious cache path removed \$HOME contents"; FAILED=$((FAILED + 1))
fi

out=$(mkdir -p "$FAKE_HOME/cwd" && cd "$FAKE_HOME/cwd" && HOME="$FAKE_HOME" HIMMEL_USER_SETTINGS="$FAKE_HOME/user-settings.json" TELEGRAM_CHANNEL_DIR="$FAKE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FAKE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAKE_HOME/." PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_has "\$HOME/. alias refused" "is spelled with a . or .. segment" "$out"
if [ -x "$FAKE_HOME/.local/bin/claude" ]; then
    echo "PASS \$HOME/. alias left \$HOME intact"
else
    echo "FAIL \$HOME/. alias removed \$HOME contents"; FAILED=$((FAILED + 1))
fi
assert_rc "refused cache path exits non-zero (3, the up-front refusal)" 3 "$rc"
assert_not_has "refused cache path claims no completion" "Uninstall complete." "$out"

_drive_n=0
for _drive_spelling in 'C:/' "C:\\" 'D:/'; do
    _drive_n=$((_drive_n + 1))
    out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
        HIMMELCTL_CACHE_DIR="$_drive_spelling" PATH="$HBIN" \
        bash "$CLI" --purge-state --dry-run --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
    assert_has "drive root '$_drive_spelling' refused as suspicious" "refusing to remove suspicious path" "$out"
    assert_rc "drive root '$_drive_spelling' exits 2, not 0" 2 "$rc"
    assert_not_has "drive root '$_drive_spelling' claims no completion" "Uninstall complete." "$out"
done

if [ -d "/c" ]; then
    _drive_n=0
    for _drive_spelling in '/c' '/c/'; do
        _drive_n=$((_drive_n + 1))
        out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
            HIMMELCTL_CACHE_DIR="$_drive_spelling" PATH="$HBIN" \
            bash "$CLI" --purge-state --dry-run --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
        assert_has "resolved drive root '$_drive_spelling' refused as suspicious" "refusing to remove suspicious path" "$out"
        assert_rc "resolved drive root '$_drive_spelling' exits 2, not 0" 2 "$rc"
        assert_not_has "resolved drive root '$_drive_spelling' claims no completion" "Uninstall complete." "$out"
    done
else
    echo "SKIP resolved drive-root cases (/c, /c/) — no /c mount on this platform"
fi

_deep_cache="$SUITE_HOME/.claude/himmel"
mkdir -p "$_deep_cache"
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$_deep_cache" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_not_has "deep cache path is NOT refused as suspicious" "refusing to remove suspicious path" "$out"
assert_rc "deep cache path completes normally" 0 "$rc"

CACHE_FILE="$SUITE_HOME/.claude/himmel"
mkdir -p "$SUITE_HOME/.claude"
printf '{"profile":"starter"}\n' > "$CACHE_FILE"
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE_FILE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "cache path that is a FILE exits 0" 0 "$rc"
assert_not_has "a file at the cache path is not reported absent" "absent, skipping: $CACHE_FILE" "$out"
if [ -e "$CACHE_FILE" ]; then
    echo "FAIL a file at the cache path survived uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS a file at the cache path is removed"
fi

RH_REAL="$TMP/rh-real-home"
mkdir -p "$RH_REAL"
CACHE_DANGLING="$RH_REAL/himmel-cache-dangling"
ln -sf "$RH_REAL/himmel-cache-nonexistent-target" "$CACHE_DANGLING"
out=$(HIMMEL_UNINSTALL_TEST_REAL_HOME="$RH_REAL" \
    TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE_DANGLING" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "dangling symlink cache path inside the real home, outside HOME: exits 3" 3 "$rc"
assert_has "dangling symlink cache path refused by real-home check (c)" "real-home check (c)" "$out"
if [ -L "$CACHE_DANGLING" ]; then
    echo "PASS refused dangling symlink at the cache path is left in place"
else
    echo "FAIL refused dangling symlink at the cache path was removed"; FAILED=$((FAILED + 1))
fi

OBS_TMP=$(mktemp -d "$TMP/obs-inherit.XXXXXX") || { echo "FAIL could not create the observability scratch"; exit 1; }
OBS_DECOY="$TMP/obs-decoy/observability.json"
mkdir -p "$OBS_TMP/other-home" "$TMP/obs-decoy"
printf '{}\n' > "$OBS_DECOY" || { echo "FAIL could not write observability decoy"; exit 1; }
# shellcheck disable=SC2016  # the child shell expands these itself
out=$(HIMMEL_OBSERVABILITY_CONFIG="$OBS_DECOY" CLI="$CLI" TMP="$OBS_TMP" bash -c '
    set -uo pipefail
    . "$(dirname "$CLI")/tests/testlib-uninstall.sh" >/dev/null || exit 1
    [ -z "${HIMMEL_OBSERVABILITY_CONFIG+x}" ] || { echo "FAIL inherited observability override still set"; exit 1; }
    HIMMEL_UNINSTALL_TEST_REAL_HOME="$TMP/other-home" PATH="$HBIN" \
        bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1' 2>&1); rc=$?
assert_rc "uninstall with an inherited observability path completes" 0 "$rc"
if [ -f "$OBS_DECOY" ]; then
    echo "PASS a file named by an inherited HIMMEL_OBSERVABILITY_CONFIG is left alone"
else
    echo "FAIL a file named by an inherited HIMMEL_OBSERVABILITY_CONFIG was removed"; FAILED=$((FAILED + 1))
fi

LINK_DIR=$(mktemp -d "$TMP/uninstall-link-outside-real-home.XXXXXX") || { echo "FAIL could not create the link dir"; exit 1; }
LINK_DIR=$(cd -P -- "$LINK_DIR" && pwd) || exit 1
CACHE_LINK="$LINK_DIR/himmel-cache"
ln -s "$LINK_DIR/no-such-target" "$CACHE_LINK"
ACCOUNT_BIN="$LINK_DIR/bin"
mkdir -p "$ACCOUNT_BIN"
printf '#!/usr/bin/env bash\n[ "$*" = -u ] && echo 4242\n' > "$ACCOUNT_BIN/id"
cat > "$ACCOUNT_BIN/getent" <<'GETENT'
#!/usr/bin/env bash
[ "$*" = "passwd 4242" ] && printf 'fixture:x:4242:4242::%s:/bin/sh\n' "$FIXTURE_HOME"
GETENT
chmod +x "$ACCOUNT_BIN/id" "$ACCOUNT_BIN/getent"
out=$(TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE_LINK" FIXTURE_HOME="$RH_REAL" PATH="$ACCOUNT_BIN:$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "dangling symlink cache path is removed: exits 0" 0 "$rc"
assert_has "dangling symlink cache path is unlinked and reported" "removed symlink (link only): $CACHE_LINK" "$out"
assert_not_has "dangling symlink cache path is not reported absent" "absent, skipping: $CACHE_LINK" "$out"
if [ -L "$CACHE_LINK" ]; then
    echo "FAIL dangling symlink at the cache path survived uninstall"; FAILED=$((FAILED + 1))
else
    echo "PASS dangling symlink at the cache path is gone"
fi
rm -rf "$LINK_DIR"

RH_CACHE="$RH_REAL/himmel-cache"
mkdir -p "$RH_CACHE"
printf '{"profile":"starter"}\n' > "$RH_CACHE/install-profile.json"
out=$(HIMMEL_UNINSTALL_TEST_REAL_HOME="$RH_REAL" \
    TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$RH_CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "check (c): cache inside the real home, outside HOME, exits 3" 3 "$rc"
assert_has "check (c): cache inside the real home, outside HOME, is refused" "real-home check (c): himmelctl-cache target $RH_CACHE" "$out"
if [ -f "$RH_CACHE/install-profile.json" ]; then
    echo "PASS check (c) refusal removed nothing"
else
    echo "FAIL check (c) refusal still removed the cache"; FAILED=$((FAILED + 1))
fi
mk_cache
out=$(HIMMEL_UNINSTALL_TEST_REAL_HOME="$RH_REAL" \
    TELEGRAM_CHANNEL_DIR="$SUITE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SUITE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$CACHE" PATH="$HBIN" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1); rc=$?
assert_rc "check (c) positive control: cache under HOME exits 0" 0 "$rc"
assert_not_has "check (c) positive control is not refused" "real-home check (c)" "$out"
if [ -e "$CACHE" ]; then
    echo "FAIL check (c) positive control left the cache behind"; FAILED=$((FAILED + 1))
else
    echo "PASS check (c) positive control removed the cache under HOME"
fi

FENCE_HOME="$TMP/fencehome"
FENCE_CHANNEL="$FENCE_HOME/.claude/channels/telegram"
FENCE_BRIDGE="$FENCE_HOME/.claude/handover/bridge"
FENCE_CACHE="$FENCE_HOME/.claude/himmel"
mk_fence() {
    rm -rf "$FENCE_HOME" "$FENCE_CHANNEL" "$FENCE_BRIDGE" "$FENCE_CACHE"
    mkdir -p "$FENCE_HOME/.claude" "$FENCE_CHANNEL" "$FENCE_BRIDGE" "$FENCE_CACHE"
    printf '{"token":"x"}\n' > "$FENCE_HOME/.claude/.credentials.json"
    printf 'x\n' > "$FENCE_CHANNEL/access.json"
    printf 'x\n' > "$FENCE_BRIDGE/marker"
    printf '{"profile":"starter"}\n' > "$FENCE_CACHE/install-profile.json"
}

mk_fence
out=$(mkdir -p "$FENCE_HOME/cwd" && cd "$FENCE_HOME/cwd" && HOME="$FENCE_HOME" HIMMEL_USER_SETTINGS="$FENCE_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FENCE_CHANNEL" BRIDGE_ROOT="$FENCE_BRIDGE" \
    HIMMELCTL_CACHE_DIR="$FENCE_CACHE" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "fence refuses a wet run against a live-looking HOME" 3 "$rc"
assert_has "fence names the credentials marker" ".claude/.credentials.json" "$out"
assert_has "fence names the escape-hatch env var" "HIMMEL_UNINSTALL_REAL_HOME" "$out"
assert_not_has "fence run does not claim completion" "Uninstall complete." "$out"
if [ -f "$FENCE_CHANNEL/access.json" ] && [ -f "$FENCE_BRIDGE/marker" ] \
    && [ -f "$FENCE_CACHE/install-profile.json" ]; then
    echo "PASS fence run left every fixture file in place"
else
    echo "FAIL fence run removed fixture state despite refusing"; FAILED=$((FAILED + 1))
fi

FENCE_OWN=("$FENCE_HOME/.claude.json" "$FENCE_HOME/.codex/config.toml")
mkdir -p "$FENCE_HOME/.codex"
printf '{"mcpServers": {"obsidian-vault":{"command":"uvx","args":["mcp-obsidian"]}}}' >"${FENCE_OWN[0]}"
printf '[mcp_servers.obsidian-vault]\ncommand = "uvx"\nargs = ["mcp-obsidian"]\n' >"${FENCE_OWN[1]}"
FENCE_OWN_BEFORE=$(cksum "${FENCE_OWN[@]}")
out=$(mkdir -p "$FENCE_HOME/cwd" && cd "$FENCE_HOME/cwd" && HOME="$FENCE_HOME" HIMMEL_USER_SETTINGS="$FENCE_HOME/user-settings.json" PATH="$HBIN" HIMMEL_UNINSTALL_REAL_HOME=1 \
    TELEGRAM_CHANNEL_DIR="$FENCE_CHANNEL" BRIDGE_ROOT="$FENCE_BRIDGE" \
    HIMMELCTL_CACHE_DIR="$FENCE_CACHE" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "HIMMEL_UNINSTALL_REAL_HOME=1 proceeds" 0 "$rc"
assert_not_has "a wet run prints nothing about the user's own server" "obsidian" "$out"
if [ "$(cksum "${FENCE_OWN[@]}")" = "$FENCE_OWN_BEFORE" ]; then
    echo "PASS a wet run leaves the user's own server in ~/.claude.json and ~/.codex byte-identical"
else
    echo "FAIL a wet run changed the user's own server in ~/.claude.json or ~/.codex"; FAILED=$((FAILED + 1))
fi
if [ -e "$FENCE_CACHE" ]; then
    echo "FAIL cache survived despite HIMMEL_UNINSTALL_REAL_HOME=1"; FAILED=$((FAILED + 1))
else
    echo "PASS cache removed once HIMMEL_UNINSTALL_REAL_HOME=1 is set"
fi

mk_fence
out=$(mkdir -p "$FENCE_HOME/cwd" && cd "$FENCE_HOME/cwd" && HOME="$FENCE_HOME" HIMMEL_USER_SETTINGS="$FENCE_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FENCE_CHANNEL" BRIDGE_ROOT="$FENCE_BRIDGE" \
    HIMMELCTL_CACHE_DIR="$FENCE_CACHE" \
    bash "$CLI" --purge-state --dry-run --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "--dry-run is never fenced" 0 "$rc"
if [ -f "$FENCE_CHANNEL/access.json" ] && [ -f "$FENCE_BRIDGE/marker" ] \
    && [ -f "$FENCE_CACHE/install-profile.json" ]; then
    echo "PASS --dry-run against a live-looking HOME removed nothing"
else
    echo "FAIL --dry-run removed fixture state"; FAILED=$((FAILED + 1))
fi

FENCE_SSH_HOME="$TMP/fencehome-ssh"
mkdir -p "$FENCE_SSH_HOME/.ssh"
printf 'PRIVATE KEY\n' > "$FENCE_SSH_HOME/.ssh/id_ed25519"
out=$(mkdir -p "$FENCE_SSH_HOME/cwd" && cd "$FENCE_SSH_HOME/cwd" && HOME="$FENCE_SSH_HOME" HIMMEL_USER_SETTINGS="$FENCE_SSH_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FENCE_SSH_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FENCE_SSH_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FENCE_SSH_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "an ssh private key alone fences a wet run" 3 "$rc"
assert_has "fence names the ssh key marker" "id_ed25519" "$out"

FENCE_CODEX_HOME="$TMP/fencehome-codex"
mkdir -p "$FENCE_CODEX_HOME/.codex"
out=$(mkdir -p "$FENCE_CODEX_HOME/cwd" && cd "$FENCE_CODEX_HOME/cwd" && HOME="$FENCE_CODEX_HOME" HIMMEL_USER_SETTINGS="$FENCE_CODEX_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FENCE_CODEX_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FENCE_CODEX_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FENCE_CODEX_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "a Codex-only profile (~/.codex alone) fences a wet run" 3 "$rc"
assert_has "fence names the .codex marker" "refusing a wet uninstall — found $FENCE_CODEX_HOME/.codex" "$out"

PHOME="$TMP/protectedhome"
mkdir -p "$PHOME/.claude/himmel" "$PHOME/.ssh"
printf '{"profile":"starter"}\n' > "$PHOME/.claude/himmel/install-profile.json"

_pn=0
for _ptarget in "$PHOME" "$PHOME/.claude" "/" "$PHOME/.ssh"; do
    _pn=$((_pn + 1))
    out=$(mkdir -p "$PHOME/cwd" && cd "$PHOME/cwd" && HOME="$PHOME" HIMMEL_USER_SETTINGS="$PHOME/user-settings.json" PATH="$HBIN" \
        TELEGRAM_CHANNEL_DIR="$PHOME/.claude/channels/telegram" BRIDGE_ROOT="$PHOME/.claude/handover/bridge" \
        HIMMELCTL_CACHE_DIR="$_ptarget" \
        bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
    if [ "$_ptarget" = "/" ]; then
        assert_rc "protected ancestor '$_ptarget' exits 3" 3 "$rc"
        assert_has "protected ancestor '$_ptarget' refused" "real-home check (c)" "$out"
    else
        assert_rc "protected ancestor '$_ptarget' exits 2" 2 "$rc"
        assert_has "protected ancestor '$_ptarget' refused" "refusing to remove suspicious path" "$out"
    fi
    assert_not_has "protected ancestor '$_ptarget' claims no completion" "Uninstall complete." "$out"
    if [ -e "$_ptarget" ]; then
        echo "PASS protected ancestor '$_ptarget' still present"
    else
        echo "FAIL protected ancestor '$_ptarget' was removed (!)"; FAILED=$((FAILED + 1))
    fi
done

out=$(mkdir -p "$PHOME/cwd" && cd "$PHOME/cwd" && HOME="$PHOME" HIMMEL_USER_SETTINGS="$PHOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$PHOME/.claude/channels/telegram" BRIDGE_ROOT="$PHOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$PHOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "allowed cache target under \$HOME/.claude removed: exits 0" 0 "$rc"
if [ -e "$PHOME/.claude/himmel" ]; then
    echo "FAIL allowed cache target under \$HOME/.claude survived"; FAILED=$((FAILED + 1))
else
    echo "PASS allowed cache target under \$HOME/.claude removed"
fi

FAKE_HOME="$PHOME"
mkdir -p "$FAKE_HOME/.ssh/keys"
printf 'PRIVATE KEY\n' > "$FAKE_HOME/.ssh/keys/id_ed25519"
out=$(mkdir -p "$FAKE_HOME/cwd" && cd "$FAKE_HOME/cwd" && HOME="$FAKE_HOME" HIMMEL_USER_SETTINGS="$FAKE_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$FAKE_HOME/.claude/channels/telegram" BRIDGE_ROOT="$FAKE_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$FAKE_HOME/.ssh/keys" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "descendant of protected \$HOME/.ssh refused: exits 2" 2 "$rc"
assert_has "descendant of protected path refused" "refusing to remove suspicious path" "$out"
assert_not_has "descendant refusal claims no completion" "Uninstall complete." "$out"
if [ -e "$FAKE_HOME/.ssh/keys" ]; then
    echo "PASS descendant of protected \$HOME/.ssh survives"
else
    echo "FAIL descendant of protected \$HOME/.ssh was removed (!)"; FAILED=$((FAILED + 1))
fi

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP SC11 halt row: running as root, chmod cannot make rm fail"
else
    HALT_HOME="$TMP/halthome"
    mkdir -p "$HALT_HOME"
    HALT_PARENT="$HALT_HOME/.claude/channels"
    mkdir -p "$HALT_PARENT/telegram"
    printf 'x\n' > "$HALT_PARENT/telegram/access.json"
    HALT_BRIDGE="$HALT_HOME/.claude/handover/bridge"
    mkdir -p "$HALT_BRIDGE"
    printf 'x\n' > "$HALT_BRIDGE/supervisor-state.json"
    HALT_CACHE="$HALT_HOME/.claude/himmel"
    mkdir -p "$HALT_CACHE"
    printf '{"profile":"starter"}\n' > "$HALT_CACHE/install-profile.json"
    chmod 0555 "$HALT_PARENT"
    out=$(mkdir -p "$HALT_HOME/cwd" && cd "$HALT_HOME/cwd" && HOME="$HALT_HOME" HIMMEL_USER_SETTINGS="$HALT_HOME/user-settings.json" PATH="$HBIN" \
        TELEGRAM_CHANNEL_DIR="$HALT_PARENT/telegram" BRIDGE_ROOT="$HALT_BRIDGE" \
        HIMMELCTL_CACHE_DIR="$HALT_CACHE" \
        bash "$CLI" --purge-state --yes --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
    chmod 0755 "$HALT_PARENT"
    assert_rc "a failed step-2 removal halts the run: exits 2" 2 "$rc"
    assert_has "step 8 reports the halted-skip" "skipped (halted after an earlier failure)" "$out"
    assert_has "verdict names step 2's failure" "[2/8]" "$out"
    assert_has "verdict names step 8's skip" "[8/8]" "$out"
    assert_has "verdict says INCOMPLETE" "Uninstall INCOMPLETE" "$out"
    if [ -e "$HALT_CACHE" ]; then
        echo "PASS cache dir survives after a halt"
    else
        echo "FAIL cache dir was removed despite the halt"; FAILED=$((FAILED + 1))
    fi
    if [ -e "$HALT_BRIDGE" ]; then
        echo "PASS bridge root survives — step 2 halts before the second dir"
    else
        echo "FAIL bridge root was removed despite the halt"; FAILED=$((FAILED + 1))
    fi
    assert_has "step 2 skips the remaining dir once halted" "[2/8] telegram pairing + bridge state: $HALT_BRIDGE skipped — halted" "$out"
    assert_has "step 3 skips once halted" "[3/8] scheduled jobs: skipped — halted after an earlier failure" "$out"
fi

SC12_HOME="$TMP/sc12home"
mkdir -p "$SC12_HOME/.claude"
SC12_REAL="$SC12_HOME/linktarget"
mkdir -p "$SC12_REAL"
printf '{"profile":"starter"}\n' > "$SC12_REAL/install-profile.json"
ln -s "$SC12_REAL" "$SC12_HOME/.claude/himmel"
out=$(mkdir -p "$SC12_HOME/cwd" && cd "$SC12_HOME/cwd" && HOME="$SC12_HOME" HIMMEL_USER_SETTINGS="$SC12_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$SC12_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SC12_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$SC12_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "leaf-symlinked allowed target refused: exits 2" 2 "$rc"
assert_has "leaf-symlinked allowed target refused" "refusing to remove suspicious path" "$out"
assert_not_has "leaf-symlinked refusal claims no completion" "Uninstall complete." "$out"
if [ -L "$SC12_HOME/.claude/himmel" ]; then
    echo "PASS symlink itself survives the refusal"
else
    echo "FAIL symlink was removed despite the refusal"; FAILED=$((FAILED + 1))
fi
if [ -d "$SC12_REAL" ] && [ -f "$SC12_REAL/install-profile.json" ]; then
    echo "PASS link target and its contents survive"
else
    echo "FAIL link target or its contents were removed"; FAILED=$((FAILED + 1))
fi

SC12B_HOME="$TMP/sc12bhome"
mkdir -p "$SC12B_HOME/.claude"
SC12B_REAL="$SC12B_HOME/linktarget"
mkdir -p "$SC12B_REAL"
printf '{"profile":"starter"}\n' > "$SC12B_REAL/install-profile.json"
ln -s "$SC12B_REAL" "$SC12B_HOME/.claude/himmel"
out=$(mkdir -p "$SC12B_HOME/cwd" && cd "$SC12B_HOME/cwd" && HOME="$SC12B_HOME" HIMMEL_USER_SETTINGS="$SC12B_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$SC12B_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SC12B_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$SC12B_HOME/.claude/himmel/" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "leaf-symlinked allowed target with trailing slash refused: exits 2" 2 "$rc"
assert_has "trailing-slash leaf-symlinked target refused" "refusing to remove suspicious path" "$out"
assert_not_has "trailing-slash refusal claims no completion" "Uninstall complete." "$out"
if [ -L "$SC12B_HOME/.claude/himmel" ]; then
    echo "PASS symlink itself survives the refusal (trailing slash case)"
else
    echo "FAIL symlink was removed despite the refusal (trailing slash case)"; FAILED=$((FAILED + 1))
fi
if [ -d "$SC12B_REAL" ] && [ -f "$SC12B_REAL/install-profile.json" ]; then
    echo "PASS link target and its contents survive (trailing slash case)"
else
    echo "FAIL link target or its contents were removed (trailing slash case)"; FAILED=$((FAILED + 1))
fi

SC13_HOME="$TMP/sc13-fakehome"
mkdir -p "$SC13_HOME/.claude" "$SC13_HOME/Documents/telegram"
printf 'x\n' > "$SC13_HOME/Documents/telegram/x"
ln -s "$SC13_HOME/Documents" "$SC13_HOME/.claude/channels"
out=$(mkdir -p "$SC13_HOME/cwd" && cd "$SC13_HOME/cwd" && HOME="$SC13_HOME" HIMMEL_USER_SETTINGS="$SC13_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$SC13_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SC13_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$SC13_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "symlinked-parent telegram override refused: exits 2" 2 "$rc"
assert_has "symlinked-parent override refused" "refusing to remove suspicious path" "$out"
assert_not_has "symlinked-parent refusal claims no completion" "Uninstall complete." "$out"
if [ -f "$SC13_HOME/Documents/telegram/x" ]; then
    echo "PASS real Documents/telegram/x survives the symlinked-parent override"
else
    echo "FAIL Documents/telegram/x was removed through the symlinked parent (!)"; FAILED=$((FAILED + 1))
fi

SC14_HOME="$TMP/sc14-fakehome"
mkdir -p "$SC14_HOME/.claude" "$SC14_HOME/elsewhere/telegram"
printf 'x\n' > "$SC14_HOME/elsewhere/telegram/x"
ln -s "$SC14_HOME/elsewhere" "$SC14_HOME/.claude/channels"
out=$(mkdir -p "$SC14_HOME/cwd" && cd "$SC14_HOME/cwd" && HOME="$SC14_HOME" HIMMEL_USER_SETTINGS="$SC14_HOME/user-settings.json" PATH="$HBIN" \
    TELEGRAM_CHANNEL_DIR="$SC14_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SC14_HOME/.claude/handover/bridge" \
    HIMMELCTL_CACHE_DIR="$SC14_HOME/.claude/himmel" \
    bash "$CLI" --purge-state --yes --skip-tasks --skip-plugins --skip-hooks --skip-settings </dev/null 2>&1); rc=$?
assert_rc "symlinked-parent telegram override to a sibling dir inside HOME refused: exits 2" 2 "$rc"
assert_has "symlinked-parent sibling-dir override refused" "refusing to remove suspicious path" "$out"
assert_not_has "symlinked-parent sibling-dir refusal claims no completion" "Uninstall complete." "$out"
if [ -f "$SC14_HOME/elsewhere/telegram/x" ]; then
    echo "PASS real sc14-elsewhere/telegram/x survives the symlinked-parent override"
else
    echo "FAIL sc14-elsewhere/telegram/x was removed through the symlinked parent (!)"; FAILED=$((FAILED + 1))
fi

scope_case() {
    local base="${4:-$TMP}"
    SC15_HOME=$(mktemp -d "$base/sc15-home.XXXXXX") || exit 1
    SC15_CACHE="$SC15_HOME/.claude/himmel"
    SC15_LOG="$base/sc15-$1-argv.log"
    mkdir -p "$SC15_HOME/.local/bin" "$SC15_CACHE"
    : > "$SC15_LOG"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'printf "%%s\\n" "$*" >> %q\n' "$SC15_LOG"
        printf 'exit 0\n'
    } > "$SC15_HOME/.local/bin/claude"
    chmod +x "$SC15_HOME/.local/bin/claude"
    if [ -n "$2" ]; then
        printf '%s\n' "$2" > "$SC15_CACHE/install-profile.json"
    fi
    SEED_HOME="$SC15_HOME" seed_plugin_ledger "sc15-plugin@himmel:${3:-user}" ""
    mkdir -p "$SC15_HOME/cwd"
    (cd "$SC15_HOME/cwd" && HOME="$SC15_HOME" HIMMEL_USER_SETTINGS="$SC15_HOME/user-settings.json" PATH="$HBIN" \
        TELEGRAM_CHANNEL_DIR="$SC15_HOME/.claude/channels/telegram" BRIDGE_ROOT="$SC15_HOME/.claude/handover/bridge" \
        HIMMELCTL_CACHE_DIR="$SC15_CACHE" \
        bash "$CLI" --purge-state --yes --skip-tasks --skip-hooks --skip-settings </dev/null >/dev/null 2>&1)
}

scope_case project '{"profile":"starter","scope":"project"}' project
if [ -s "$TMP/sc15-project-argv.log" ]; then
    echo "PASS SC15a argv log recorded a call"
else
    echo "FAIL SC15a argv log is empty — the stub never recorded a call"; FAILED=$((FAILED + 1))
fi
sc15_log="$(cat "$TMP/sc15-project-argv.log")"
assert_has "SC15a project profile -> plugin uninstall invoked" \
    "plugin uninstall" "$sc15_log"
assert_has "SC15a project profile -> --scope project forwarded" \
    "--scope project" "$sc15_log"
assert_not_has "SC15a project profile -> no call falls back to user scope" \
    "--scope user" "$sc15_log"

scope_case noprofile ''
if [ -s "$TMP/sc15-noprofile-argv.log" ]; then
    echo "PASS SC15b argv log recorded a call"
else
    echo "FAIL SC15b argv log is empty — the stub never recorded a call"; FAILED=$((FAILED + 1))
fi
sc15_log="$(cat "$TMP/sc15-noprofile-argv.log")"
assert_has "SC15b no profile -> falls back to --scope user" \
    "--scope user" "$sc15_log"
assert_not_has "SC15b no profile -> never invents a project scope" \
    "--scope project" "$sc15_log"

scope_case garbage '{"profile":"starter","scope":"not-a-scope"}'
if [ -s "$TMP/sc15-garbage-argv.log" ]; then
    echo "PASS SC15c argv log recorded a call"
else
    echo "FAIL SC15c argv log is empty — the stub never recorded a call"; FAILED=$((FAILED + 1))
fi
sc15_log="$(cat "$TMP/sc15-garbage-argv.log")"
assert_has "SC15c garbage scope -> falls back to --scope user" \
    "--scope user" "$sc15_log"
assert_not_has "SC15c garbage scope -> the bad value never reaches the CLI" \
    "not-a-scope" "$sc15_log"

SC15_SPACE_DIR="$TMP/sc15 space dir"
mkdir -p "$SC15_SPACE_DIR"
scope_case spaced '{"profile":"starter","scope":"project"}' project "$SC15_SPACE_DIR"
if [ -s "$SC15_SPACE_DIR/sc15-spaced-argv.log" ]; then
    echo "PASS SC15d argv log recorded a call despite a space in its path"
else
    echo "FAIL SC15d argv log is empty — the stub never recorded a call (log path quoting broken?)"; FAILED=$((FAILED + 1))
fi
sc15_log="$(cat "$SC15_SPACE_DIR/sc15-spaced-argv.log")"
assert_has "SC15d spaced path -> plugin uninstall invoked" \
    "plugin uninstall" "$sc15_log"
assert_has "SC15d spaced path -> --scope project forwarded" \
    "--scope project" "$sc15_log"
assert_not_has "SC15d spaced path -> no call falls back to user scope" \
    "--scope user" "$sc15_log"

u_suite_setup

UG_OUT=$(mktemp -d "$(dirname "$TMP")/ug.XXXXXX") || exit 1
ln -s "$UG_OUT" "$TMP/ug-link"
for _ug in "$TMP" "$UG_OUT" "$TMP/ug-link"; do
    out=$( (u_suite_setup "$_ug") 2>&1 ); rc=$?
    assert_rc "UG u_suite_setup refuses a U_HOME that is not under the suite temp dir ($_ug)" 1 "$rc"
    assert_has "UG the refusal names the containment rule ($_ug)" "FAIL U_HOME is not a strict descendant" "$out"
done
mkdir -p "$UG_OUT/keep"
UG_SAVE="$U_HOME"; unset U_HOME
out=$(u_fixture ugx 2>&1); rc=$?
U_HOME="$UG_SAVE"
assert_rc "UG u_fixture refuses an unset U_HOME" 1 "$rc"
assert_has "UG u_fixture names its containment rule for an unset U_HOME" "FAIL u_fixture: U_HOME is empty or not under" "$out"
U_HOME="$UG_OUT"
out=$(u_fixture ugx 2>&1); rc=$?
U_HOME="$UG_SAVE"
assert_rc "UG u_fixture refuses a U_HOME outside the suite temp dir" 1 "$rc"
assert_has "UG u_fixture names its containment rule for a U_HOME outside" "FAIL u_fixture: U_HOME is empty or not under" "$out"
if [ -d "$UG_OUT/keep" ]; then echo "PASS UG u_fixture left the outside directory alone"
else echo "FAIL UG u_fixture emptied a U_HOME outside the suite temp dir"; FAILED=$((FAILED + 1)); fi
rm -rf "$UG_OUT"
out=$( (u_suite_setup "$TMP/u-home-control") 2>&1 ); rc=$?
assert_rc "UG u_suite_setup accepts a U_HOME under the suite temp dir" 0 "$rc"

u_fixture u1
STUB_FAIL_IDS='handover@himmel'
u_run
assert_rc 'U1 failed plugins halt teardown' 2 "$rc"
for step in '[6/8] settings unwire' '[7/8] Claude marketplaces' '[8/8] himmelctl cache'; do
    assert_has "U1 $step skipped" "$step: skipped — halted after an earlier failure" "$out"
done
assert_has 'U1 first failure named' 'Halted at: [4/8]' "$out"
cmp -s "$HIMMEL_USER_SETTINGS" "$TMP/u-settings-before"; same=$?
assert_rc 'U1 settings byte-identical' 0 "$same"
if [ -d "$U_CACHE" ] && [ -f "$U_CACHE/install-profile.json" ]; then
    echo 'PASS U1 cache and profile survive'
else
    echo 'FAIL U1 cache or profile removed'; FAILED=$((FAILED + 1))
fi
assert_not_has 'U1 no marketplace removals' 'plugin marketplace remove' "$calls"

u_fixture u2
u_run
assert_rc 'U2 successful plugins complete teardown' 0 "$rc"
assert_has 'U2 completion reported' 'Uninstall complete.' "$out"
cmp -s "$HIMMEL_USER_SETTINGS" "$TMP/u-settings-before"; same=$?
assert_rc 'U2 settings unwired' 1 "$same"
if [ ! -e "$U_CACHE" ]; then echo 'PASS U2 cache removed'
else echo 'FAIL U2 cache survived'; FAILED=$((FAILED + 1)); fi
assert_has 'U2 marketplaces removed' 'plugin marketplace remove' "$calls"

u_fixture u3
u_run
assert_rc 'U3 no framework hooks completes' 0 "$rc"
assert_has 'U3 absent pre-commit is a note' "note: \`pre-commit\` not found and this repo carries no framework hooks — nothing to uninstall" "$out"
assert_has 'U3 settings ran' '[6/8] Unwiring' "$out"
assert_has 'U3 marketplaces ran' 'plugin marketplace remove himmel' "$calls"
assert_not_has 'U3 later steps not skipped' 'skipped — halted' "$out"
if [ ! -e "$U_CACHE" ]; then echo 'PASS U3 step 8 removed cache'
else echo 'FAIL U3 step 8 left cache'; FAILED=$((FAILED + 1)); fi

u_fixture u4
framework_hook_text > "$U_REPO/.git/hooks/commit-msg"
u_run
assert_rc 'U4 framework hooks require pre-commit' 2 "$rc"
assert_has 'U4 first failure is hooks' 'Halted at: [5/8]' "$out"
cmp -s "$HIMMEL_USER_SETTINGS" "$TMP/u-settings-before"; same=$?
assert_rc 'U4 settings byte-identical' 0 "$same"
assert_not_has 'U4 no marketplace removals' 'plugin marketplace remove' "$calls"
u_run --keep-backups
printed=$(grep -E '^ +HIMMEL_UNINSTALL_REAL_HOME=1 bash ' <<<"$out")
assert_rc 'U4kb the halt prints both re-run commands' 2 "$(grep -c . <<<"$printed")"
assert_rc 'U4kb both re-run commands keep --keep-backups' 2 "$(grep -c -- ' --keep-backups' <<<"$printed")"

u_fixture u4b
U_CHECKOUT="$U_REPO"
U_REPO="$U_HOME/u-worktree"
mkdir -p "$U_REPO" "$U_HOME/u-gitdir/hooks"
ln -s "$U_CHECKOUT/scripts" "$U_REPO/scripts"
ln -s "$U_CHECKOUT/docs" "$U_REPO/docs"
printf 'gitdir: %s/u-gitdir\n' "$U_HOME" > "$U_REPO/.git"
framework_hook_text > "$U_HOME/u-gitdir/hooks/pre-commit"
cat > "$U_BIN/git" <<'STUB_EOF'
#!/usr/bin/env bash
[ "$1" = '-C' ] || exit 1
case "$3 $4 $5" in
    'config --get core.hooksPath') exit 1 ;;
    'rev-parse --git-path hooks')
        IFS= read -r gitdir < "$2/.git"
        [ "$gitdir" = "gitdir: ${2%/*}/u-gitdir" ] || exit 1
        printf '../u-gitdir/hooks\n'
        ;;
    'rev-parse --is-inside-work-tree'*)
        # [5/8]'s new non-git-cwd check probes this before the
        # hooks resolution above — a real worktree (this fixture's .git FILE
        # points at a real gitdir) genuinely is inside a work tree.
        printf 'true\n'
        ;;
    *) exit 1 ;;
esac
STUB_EOF
chmod 755 "$U_BIN/git"
u_run
assert_rc 'U4b worktree hooks require pre-commit' 2 "$rc"
assert_has 'U4b first failure is hooks' 'Halted at: [5/8]' "$out"
assert_not_has 'U4b no marketplace removals' 'plugin marketplace remove' "$calls"
rm "$U_BIN/git"
U_REPO="$U_CHECKOUT"

u_fixture u4c
rm -f "$U_REPO/.git/hooks/commit-msg"
for hook in commit-msg pre-commit pre-push; do
    printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" \
        > "$U_REPO/.git/hooks/$hook"
    chmod 755 "$U_REPO/.git/hooks/$hook"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$U_REPO/.git/hooks/post-checkout"
chmod 755 "$U_REPO/.git/hooks/post-checkout"
u_run
assert_rc 'U4c native-only completes all 8 steps' 0 "$rc"
assert_has 'U4c completion reported' 'Uninstall complete.' "$out"
assert_not_has 'U4c no halted steps' 'skipped — halted' "$out"
assert_has 'U4c framework-absent noted' "note: \`pre-commit\` not found and this repo carries no framework hooks — nothing to uninstall" "$out"
for hook in commit-msg pre-commit pre-push; do
    assert_has "U4c removed $hook reported" "removed native gate: $U_REPO/.git/hooks/$hook" "$out"
    if [ ! -e "$U_REPO/.git/hooks/$hook" ]; then echo "PASS U4c $hook removed"
    else echo "FAIL U4c $hook survived"; FAILED=$((FAILED + 1)); fi
done
if [ -f "$U_REPO/.git/hooks/post-checkout" ]; then echo 'PASS U4c foreign hook intact'
else echo 'FAIL U4c foreign hook removed'; FAILED=$((FAILED + 1)); fi
if [ -f "$U_REPO/.git/hooks/pre-commit.sample" ]; then echo 'PASS U4c sample intact'
else echo 'FAIL U4c sample removed'; FAILED=$((FAILED + 1)); fi

u_fixture u4d
for hook in commit-msg pre-commit pre-push; do
    printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" \
        > "$U_REPO/.git/hooks/$hook"
    chmod 755 "$U_REPO/.git/hooks/$hook"
done
U4D_BEFORE="$TMP/u4d-hooks-before.txt"
(cd "$U_REPO/.git/hooks" && cksum -- * | sort) > "$U4D_BEFORE"
u_run --dry-run
assert_rc 'U4d dry-run completes' 0 "$rc"
assert_not_has 'U4d no halted steps' 'skipped — halted' "$out"
for hook in commit-msg pre-commit pre-push; do
    assert_has "U4d dry-run would-remove $hook" "DRY: would remove native gate: $U_REPO/.git/hooks/$hook" "$out"
done
U4D_AFTER="$TMP/u4d-hooks-after.txt"
(cd "$U_REPO/.git/hooks" && cksum -- * | sort) > "$U4D_AFTER"
cmp -s "$U4D_BEFORE" "$U4D_AFTER"; same=$?
assert_rc 'U4d hooks byte-identical across dry-run' 0 "$same"

u_fixture u4e
rm -f "$U_REPO/.git/hooks/post-checkout" "$U_REPO/.git/hooks/pre-commit" "$U_REPO/.git/hooks/pre-push"
printf '#!/usr/bin/env bash\n%s\nexit 0\n' "$NATIVE_MARKER" \
    > "$U_REPO/.git/hooks/commit-msg"
chmod 755 "$U_REPO/.git/hooks/commit-msg"
chmod a-w "$U_REPO/.git/hooks"
if [ -w "$U_REPO/.git/hooks" ]; then
    echo 'SKIP U4e fail-closed (root can write mode a-w dirs; fixture requires an unprivileged user)'
    chmod 755 "$U_REPO/.git/hooks"
    rm -f "$U_REPO/.git/hooks/commit-msg"
else
    u_run
    assert_rc 'U4e undeletable native gate halts' 2 "$rc"
    assert_has 'U4e first failure is hooks' 'Halted at: [5/8]' "$out"
    assert_has 'U4e removal error reported' "could not remove native gate hook $U_REPO/.git/hooks/commit-msg" "$out"
    for step in '[6/8] settings unwire' '[7/8] Claude marketplaces' '[8/8] himmelctl cache'; do
        assert_has "U4e $step skipped" "$step: skipped — halted after an earlier failure" "$out"
    done
    chmod 755 "$U_REPO/.git/hooks"
    rm -f "$U_REPO/.git/hooks/commit-msg"
fi

U_HELP=$(bash "$CLI" --help 2>&1) && rc=0 || rc=$?
assert_rc 'U5 --help exits 0' 0 "$rc"
assert_not_has 'U5 --help does not leak the shellcheck directive' 'shellcheck' "$U_HELP"
assert_has 'U5 --help opens with the script description' 'uninstall.sh — offboard' "$U_HELP"

for _p in /tmp/.git "${TMPDIR:-/tmp}/.git"; do
    case " $GIT_LEAK_PRE " in *" $_p "*) continue ;; esac
    [ -e "$_p" ] && fail "suite created $_p"
done

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILED FAILURE(S)"
    exit 1
fi

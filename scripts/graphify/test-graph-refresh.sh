#!/usr/bin/env bash
# Smoke test for scripts/graphify/graph-refresh.sh.
#
# graph-refresh.sh is a thin wrapper that resolves the vault + fires
# refresh-graph-map.sh per corpus serially, then appends `graphmap-cadence.sh
# status`. Strategy (hermetic — mirrors test-graphmap-cadence.sh): stub the
# runner via the GRAPH_REFRESH_RUNNER env seam (a fake that logs its argv,
# appended so invocation ORDER is preserved, and can fail a named corpus via
# FAIL_REFRESH) and the cadence via GRAPH_REFRESH_CADENCE_SCRIPT (a fake whose
# `status` prints a known stub line). The wrapper forwards the caller's env, so
# RUNNER_LOG + FAIL_REFRESH reach the fake. Runs on EVERY platform (the wrapper
# is platform-agnostic; it delegates the OS-scheduler status to the stubbed
# cadence).
#
# Covers:
#   1. arg parsing — invalid corpus / unknown flag -> rc=1.
#   2. missing-vault -> rc=2.
#   3. default_vault unit — honors LUNA_VAULT_PATH verbatim, else
#      $HOME/Documents/luna (mirrors the cadence resolution exactly).
#   4. --dry-run both -> rc=0, runner NOT invoked, plan shows both corpora +
#      the cadence-status plan, makes no calls.
#   5. serial both -> runner invoked luna THEN himmel (order), with the
#      canonical per-corpus arg sets (luna corpus-root = vault, himmel
#      corpus-root = the repo, both maps-dir = vault/60-Maps, fixed
#      claude-cli backend, identical title/slug/tag literals); the
#      /graph-publish NEXT hint appears; cadence status is appended.
#   6. luna-only -> exactly one invocation, no himmel, no /graph-publish hint.
#   7. himmel-only -> exactly one invocation, /graph-publish hint appears.
#   8. vault override -> luna corpus-root + maps-dir reflect --vault.
#   9. failure propagation -> FAIL_REFRESH=himmel: luna OK + himmel FAIL,
#      both workers still ran (serial continues), rc=3.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/graph-refresh.sh"

PASS=0
FAIL=0
SKIP=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
skip() { echo "  SKIP: $1"; SKIP=$((SKIP+1)); }
assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then fail "$name" "unexpected: $needle"; else pass "$name"; fi
}
assert_rc() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "expected rc=$want, got rc=$got"; fi
}
assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then pass "$name"; else fail "$name" "expected='$expected' actual='$actual'"; fi
}
summary() {
    echo
    echo "===================================="
    echo "test summary: $PASS passed, $FAIL failed, $SKIP skipped"
    echo "===================================="
    [ "$FAIL" -gt 0 ] && exit 1 || exit 0
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/graph-refresh-test.XXXXXX") || { echo "test: mktemp failed" >&2; exit 1; }
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi
echo "test: TMP_ROOT=$TMP_ROOT"

export CLAUDE_GLM_CONFIG_DIR="$TMP_ROOT/phi-config"
mkdir -p "$CLAUDE_GLM_CONFIG_DIR"

REAL_BASH="$(command -v bash)"

HIMMEL_ROOT_EXP="$(cd "$SCRIPT_DIR/../.." && pwd)"

VAULT="$TMP_ROOT/vault"
mkdir -p "$VAULT/60-Maps" "$VAULT/.obsidian"

FAKE_RUNNER="$TMP_ROOT/runner-fake.sh"
cat >"$FAKE_RUNNER" <<'FAKE'
#!/usr/bin/env bash
printf 'ARGS:%s GRAPHIFY_OUT_ROOT=%s\n' "$*" "${GRAPHIFY_OUT_ROOT-UNSET}" >> "$RUNNER_LOG"
name=""
while [ $# -gt 0 ]; do
    case "$1" in
        --name) name="$2"; shift 2 ;;
        *) shift ;;
    esac
done
# SKIP_REFRESH mirrors refresh-graph-map.sh's bank-skip: exit 3 for the named
# corpus (skip-only must NOT read as OK).
if [ -n "${SKIP_REFRESH:-}" ] && [ "$name" = "$SKIP_REFRESH" ]; then
    echo "fake-runner: skipping on $name (SKIP_REFRESH, bank at/over threshold)" >&2
    if [ -n "${SKIP_LINE:-}" ]; then echo "$SKIP_LINE" >&2; fi
    exit 3
fi
if [ -n "${FAIL_REFRESH:-}" ] && [ "$name" = "$FAIL_REFRESH" ]; then
    echo "fake-runner: failing on $name (FAIL_REFRESH)" >&2
    if [ -n "${FAIL_REASON:-}" ]; then echo "${FAIL_PREFIX:-}refresh-graph-map: $FAIL_REASON" >&2; fi
    exit 1
fi
exit 0
FAKE
chmod +x "$FAKE_RUNNER"
export RUNNER_LOG="$TMP_ROOT/runner.log"

FAKE_CADENCE="$TMP_ROOT/cadence-fake.sh"
cat >"$FAKE_CADENCE" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = "status" ]; then
    echo "CADENCE-STATUS-STUB: luna not armed"
    echo "CADENCE-STATUS-STUB: himmel not armed"
    exit 0
fi
exit 0
FAKE
chmod +x "$FAKE_CADENCE"

unset HIMMEL_API_LANE HIMMEL_API_ACCOUNT
run_refresh() {
    GRAPH_REFRESH_RUNNER="$FAKE_RUNNER" GRAPH_REFRESH_CADENCE_SCRIPT="$FAKE_CADENCE" \
    LUNA_VAULT_PATH="${TEST_LUNA_ROOT:-$VAULT}" \
    HIMMEL_API_LANE="${HIMMEL_API_LANE-on}" HIMMEL_API_ACCOUNT="${HIMMEL_API_ACCOUNT-A}" \
        "$REAL_BASH" "$SCRIPT" "$@"
}
reset_runner_log() { : > "$RUNNER_LOG"; }

echo "TEST: invalid corpus / unknown flag rejected (rc=1)"
rc=0; out=$(run_refresh bogus --vault "$VAULT" 2>&1) || rc=$?
assert_rc "invalid corpus -> rc 1" 1 "$rc"
assert_contains "invalid corpus names itself" "unknown arg" "$out"
rc=0; out=$(run_refresh both --vault "$VAULT" --bogus-flag 2>&1) || rc=$?
assert_rc "unknown flag -> rc 1" 1 "$rc"

echo "TEST: missing vault dir -> rc=2"
rc=0; out=$(run_refresh --vault "$TMP_ROOT/does-not-exist" 2>&1) || rc=$?
assert_rc "missing vault -> rc 2" 2 "$rc"
assert_contains "missing vault message" "not a directory" "$out"

echo "TEST: default_vault honors LUNA_VAULT_PATH, else \$HOME/Documents/luna"
DV_SRC="$(sed -n '/^resolve_user_home()/,/^}/p' "$SCRIPT"; sed -n '/^default_vault()/,/^}/p' "$SCRIPT")"
run_dv() { env "$@" bash -c "$DV_SRC"$'\n'"default_vault"; }

dv_a=$(run_dv LUNA_VAULT_PATH="/some/explicit/vault" USERPROFILE='C:\Users\x')
assert_contains "default_vault honors LUNA_VAULT_PATH verbatim" "/some/explicit/vault" "$dv_a"
assert_not_contains "LUNA_VAULT_PATH used verbatim (no Documents/luna append)" "Documents/luna" "$dv_a"

dv_b=$(run_dv -u LUNA_VAULT_PATH -u USERPROFILE HOME="/posix/home")
assert_contains "default_vault POSIX shape is \$HOME/Documents/luna" "/posix/home/Documents/luna" "$dv_b"

echo "TEST: --dry-run prints plan, invokes nothing"
reset_runner_log
rc=0; out=$(run_refresh both --vault "$VAULT" --dry-run 2>&1) || rc=$?
assert_rc "dry-run rc 0" 0 "$rc"
assert_contains "dry-run names the backend" "backend claude-api" "$out"
assert_contains "dry-run plan has luna worker" "--name luna" "$out"
assert_contains "dry-run plan has himmel worker" "--name himmel" "$out"
assert_contains "dry-run plan has luna slug" "--slug graphify-luna-map" "$out"
assert_contains "dry-run plan has himmel slug" "--slug graphify-himmel-map" "$out"
assert_contains "dry-run plan has luna tag" "--corpus-tag luna" "$out"
assert_contains "dry-run plan has himmel tag" "--corpus-tag himmel" "$out"
assert_contains "dry-run luna worker has explicit corpus-class" "--corpus-class luna-personal" "$out"
himmel_dry=$(printf '%s\n' "$out" | grep '\[himmel\]' || true)
assert_not_contains "dry-run himmel worker has no corpus-class" "--corpus-class" "$himmel_dry"
assert_contains "dry-run himmel worker merges into the live graph" "--merge-into-live" "$himmel_dry"
out_plain=${out//\\/}
assert_contains "dry-run plan has luna title" "Graphify Luna Map" "$out_plain"
assert_contains "dry-run plan has himmel title" "Graphify Himmel Map" "$out_plain"
assert_contains "dry-run mentions cadence status plan" "status" "$out"
assert_eq "dry-run invoked the runner zero times" "" "$(cat "$RUNNER_LOG")"

echo "TEST: GRAPHIFY_LUNA_OUT_ROOT adds --out-root to the luna worker only"
reset_runner_log
rc=0; out=$(GRAPHIFY_LUNA_OUT_ROOT="/out/root" run_refresh both --vault "$VAULT" --dry-run 2>&1) || rc=$?
assert_rc "out-root dry-run rc 0" 0 "$rc"
luna_dry=$(printf '%s\n' "$out" | grep '\[luna\]' || true)
himmel_dry_or=$(printf '%s\n' "$out" | grep '\[himmel\]' || true)
assert_contains "out-root dry-run luna worker carries --out-root" "--out-root /out/root" "$luna_dry"
assert_not_contains "out-root dry-run himmel worker has no --out-root" "--out-root" "$himmel_dry_or"

echo "TEST: ambient GRAPHIFY_OUT_ROOT does not leak into the himmel worker (real run)"
reset_runner_log
rc=0; out=$(GRAPHIFY_OUT_ROOT="/ambient/leftover" run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "ambient out-root real-run rc 0" 0 "$rc"
line1=$(sed -n '1p' "$RUNNER_LOG")
line2=$(sed -n '2p' "$RUNNER_LOG")
assert_contains "luna worker still runs" "--name luna" "$line1"
assert_contains "himmel worker still runs" "--name himmel" "$line2"
assert_not_contains "himmel worker does not see the ambient GRAPHIFY_OUT_ROOT" "GRAPHIFY_OUT_ROOT=/ambient/leftover" "$line2"

echo "TEST: dry-run print shows the env -u GRAPHIFY_OUT_ROOT wrapper exactly where the real run applies it"
reset_runner_log
rc=0; out=$(run_refresh both --vault "$VAULT" --dry-run 2>&1) || rc=$?
assert_rc "dry-run wrapper-check rc 0" 0 "$rc"
luna_dry_d=$(printf '%s\n' "$out" | grep '\[luna\]' || true)
himmel_dry_d=$(printf '%s\n' "$out" | grep '\[himmel\]' || true)
assert_not_contains "dry-run luna worker (out-root default) has NO env -u scrub" "env -u GRAPHIFY_OUT_ROOT" "$luna_dry_d"
assert_contains "dry-run himmel worker (in-corpus) shows the env -u scrub" "env -u GRAPHIFY_OUT_ROOT" "$himmel_dry_d"

reset_runner_log
rc=0; out=$(GRAPHIFY_LUNA_OUT_ROOT="/out/root" run_refresh both --vault "$VAULT" --dry-run 2>&1) || rc=$?
assert_rc "dry-run wrapper-check with out-root rc 0" 0 "$rc"
luna_dry_d2=$(printf '%s\n' "$out" | grep '\[luna\]' || true)
himmel_dry_d2=$(printf '%s\n' "$out" | grep '\[himmel\]' || true)
assert_not_contains "dry-run luna worker with --out-root has NO env -u scrub" "env -u GRAPHIFY_OUT_ROOT" "$luna_dry_d2"
assert_contains "dry-run himmel worker (still in-corpus) shows the env -u scrub" "env -u GRAPHIFY_OUT_ROOT" "$himmel_dry_d2"

echo "TEST: real run with no API lane refuses, runner never called"
reset_runner_log
rc=0; out=$(HIMMEL_API_LANE='' HIMMEL_API_ACCOUNT='' run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "no API lane -> rc 2" 2 "$rc"
assert_contains "no API lane names the lane switch" "ERR graph-refresh: backend claude-api needs HIMMEL_API_LANE=on" "$out"
assert_eq "no API lane never invokes the runner" "0" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
reset_runner_log
rc=0; out=$(HIMMEL_API_LANE='' HIMMEL_API_ACCOUNT='' run_refresh both --vault "$VAULT" --dry-run 2>&1) || rc=$?
assert_rc "dry-run without an API lane still rc 0" 0 "$rc"
echo "TEST: an explicit --backend claude-cli runs without the API lane"
reset_runner_log
rc=0; out=$(HIMMEL_API_LANE='' HIMMEL_API_ACCOUNT='' run_refresh himmel --vault "$VAULT" --backend claude-cli 2>&1) || rc=$?
assert_rc "explicit claude-cli rc 0" 0 "$rc"
assert_contains "explicit claude-cli reaches the runner" "--backend claude-cli" "$(cat "$RUNNER_LOG")"
echo "TEST: HIMMEL_API_ACCOUNT=auto passes the preflight for himmel only"
reset_runner_log
rc=0; out=$(HIMMEL_API_ACCOUNT=auto run_refresh himmel --vault "$VAULT" 2>&1) || rc=$?
assert_rc "himmel under auto rc 0" 0 "$rc"
assert_not_contains "himmel under auto is not refused" "ERR graph-refresh: backend claude-api" "$out"
assert_contains "himmel under auto reaches the runner" "--backend claude-api" "$(cat "$RUNNER_LOG")"
reset_runner_log
rc=0; out=$(HIMMEL_API_ACCOUNT=auto run_refresh luna --vault "$VAULT" 2>&1) || rc=$?
assert_rc "luna under auto -> rc 2" 2 "$rc"
assert_contains "luna under auto names the refusal" "ERR graph-refresh: backend claude-api" "$out"
assert_eq "luna under auto never invokes the runner" "0" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
reset_runner_log
rc=0; out=$(HIMMEL_API_ACCOUNT=auto run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "both under auto -> rc 2" 2 "$rc"
assert_eq "both under auto never invokes the runner" "0" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
reset_runner_log
rc=0; out=$(HIMMEL_API_ACCOUNT=B run_refresh himmel --vault "$VAULT" 2>&1) || rc=$?
assert_rc "himmel under a named account rc 0" 0 "$rc"
assert_contains "himmel under a named account reaches the runner" "--backend claude-api" "$(cat "$RUNNER_LOG")"

echo "TEST: serial both invokes luna then himmel with the canonical arg sets"
reset_runner_log
rc=0; out=$(run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "both rc 0" 0 "$rc"
line1=$(sed -n '1p' "$RUNNER_LOG")
line2=$(sed -n '2p' "$RUNNER_LOG")
assert_contains "first worker is luna"   "--name luna"   "$line1"
assert_contains "second worker is himmel" "--name himmel" "$line2"
assert_eq "exactly two invocations" "2" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
assert_contains "luna corpus-root is the vault"          "--corpus-root $VAULT"      "$line1"
assert_contains "luna maps-dir is the vault 60-Maps"      "--maps-dir $VAULT/60-Maps"  "$line1"
assert_contains "luna slug"                              "--slug graphify-luna-map"   "$line1"
assert_contains "luna corpus-tag"                        "--corpus-tag luna"          "$line1"
assert_contains "luna fixed claude-api backend"          "--backend claude-api"       "$line1"
assert_contains "luna title"                             "Graphify Luna Map"          "$line1"
assert_contains "luna worker passes explicit corpus-class" "--corpus-class luna-personal" "$line1"
assert_contains "himmel corpus-root is the himmel repo"  "--corpus-root $HIMMEL_ROOT_EXP" "$line2"
assert_contains "himmel maps-dir is the vault 60-Maps"   "--maps-dir $VAULT/60-Maps"  "$line2"
assert_contains "himmel slug"                            "--slug graphify-himmel-map" "$line2"
assert_contains "himmel corpus-tag"                      "--corpus-tag himmel"        "$line2"
assert_contains "himmel fixed claude-api backend"        "--backend claude-api"       "$line2"
assert_not_contains "no worker passes claude-cli"                "claude-cli"                 "$line1$line2"
assert_contains "himmel title"                           "Graphify Himmel Map"        "$line2"
assert_not_contains "himmel worker passes no corpus-class"  "--corpus-class"             "$line2"
assert_contains "himmel worker merges into the live graph"  "--merge-into-live"          "$line2"
assert_not_contains "luna worker promotes plainly"          "--merge-into-live"          "$line1"
assert_contains "luna OK summary"   "[luna] OK"   "$out"
assert_contains "himmel OK summary" "[himmel] OK" "$out"
assert_contains "himmel /graph-publish hint" "/graph-publish" "$out"
assert_contains "cadence status appended" "CADENCE-STATUS-STUB" "$out"
hint_lines=$(printf '%s\n' "$out" | grep '/graph-publish' || true)
assert_contains "publish hint anchored to the himmel worker" "[himmel]" "$hint_lines"
assert_not_contains "no luna-worker publish hint" "[luna] NEXT" "$out"

echo "TEST: luna-only refreshes luna alone"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$VAULT" 2>&1) || rc=$?
assert_rc "luna-only rc 0" 0 "$rc"
assert_eq "exactly one invocation" "1" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
assert_contains "the one invocation is luna" "--name luna" "$(sed -n '1p' "$RUNNER_LOG")"
assert_not_contains "no himmel worker ran" "--name himmel" "$(cat "$RUNNER_LOG")"
assert_not_contains "no /graph-publish hint on luna-only" "/graph-publish" "$out"

echo "TEST: himmel-only refreshes himmel alone + prints publish hint"
reset_runner_log
rc=0; out=$(run_refresh himmel --vault "$VAULT" 2>&1) || rc=$?
assert_rc "himmel-only rc 0" 0 "$rc"
assert_eq "exactly one invocation" "1" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
assert_contains "the one invocation is himmel" "--name himmel" "$(sed -n '1p' "$RUNNER_LOG")"
assert_contains "himmel /graph-publish hint" "/graph-publish" "$out"

echo "TEST: --vault override flows into the runner corpus-root + maps-dir"
VAULT2="$TMP_ROOT/vault2"
mkdir -p "$VAULT2/60-Maps" "$VAULT2/.obsidian"
V2_CANON=$(realpath "$VAULT2" 2>/dev/null || printf '%s' "$VAULT2")
reset_runner_log
rc=0; out=$(TEST_LUNA_ROOT="$VAULT2" run_refresh luna --vault "$VAULT2" 2>&1) || rc=$?
assert_rc "vault-override rc 0" 0 "$rc"
line1=$(sed -n '1p' "$RUNNER_LOG")
assert_contains "luna corpus-root is the override vault (canonical form)" "--corpus-root $V2_CANON" "$line1"
assert_contains "luna maps-dir is the override vault 60-Maps (canonical form)" "--maps-dir $V2_CANON/60-Maps" "$line1"

echo "TEST: himmel failure propagates rc=3; luna worker still ran (serial continues)"
reset_runner_log
rc=0; out=$(FAIL_REFRESH=himmel run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "failure-propagation rc 3" 3 "$rc"
assert_contains "luna OK despite himmel failure" "[luna] OK" "$out"
assert_contains "himmel FAIL reported" "[himmel] FAIL" "$out"
assert_eq "both workers still ran (serial continues)" "2" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
assert_contains "summary names the failure count" "1 failed (of 2 corpus(corpora)) -- FAILED" "$out"
assert_not_contains "no publish hint on failed himmel worker" "[himmel] NEXT" "$out"

echo "TEST: failed worker carries its reason and an existing log path"
reset_runner_log
rc=0; out=$(FAIL_REFRESH=himmel FAIL_REASON="promote shrink guard: 2734 nodes < 90 percent of live 34907" run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "reason: rc 3" 3 "$rc"
fail_line=$(printf '%s\n' "$out" | grep -F '[himmel] FAIL' | head -1)
assert_contains "FAIL line carries the reason" "promote shrink guard: 2734 nodes" "$fail_line"
assert_contains "FAIL line names a log" "(log: " "$fail_line"
log_path=$(printf '%s\n' "$fail_line" | sed -n 's/.*(log: \(.*\))$/\1/p')
if [ -n "$log_path" ] && [ -f "$log_path" ]; then pass "FAIL log path exists"; else fail "FAIL log path exists" "path='$log_path'"; fi
if [ -n "$log_path" ] && grep -qF 'fake-runner: failing on himmel' "$log_path" 2>/dev/null; then pass "log holds the runner output"; else fail "log holds the runner output" "path='$log_path'"; fi
summary_fail=$(printf '%s\n' "$out" | grep -F 'failed corpus: himmel' | head -1)
assert_contains "end summary lists the failed corpus with its log" "$log_path" "$summary_fail"
ok_line=$(printf '%s\n' "$out" | grep -F '[luna] OK' | head -1)
assert_not_contains "OK line unchanged (no log noise)" "(log:" "$ok_line"

echo "TEST: a refused worker (its ERR refresh-graph-map: line) carries the refusal in the FAIL line"
reset_runner_log
rc=0; out=$(FAIL_REFRESH=himmel FAIL_PREFIX="ERR " FAIL_REASON="--backend claude-api needs HIMMEL_API_LANE=on and HIMMEL_API_ACCOUNT in the launching environment -- refusing, no claude-cli fallback" run_refresh both --vault "$VAULT" 2>&1) || rc=$?
fail_line=$(printf '%s\n' "$out" | grep -F '[himmel] FAIL' | head -1)
assert_contains "refused FAIL line carries the refusal" "needs HIMMEL_API_LANE=on" "$fail_line"

echo "TEST: bank-skip only (no failures) -> exit 4, summary has no OK token"
reset_runner_log
rc=0; out=$(SKIP_REFRESH=himmel run_refresh both --vault "$VAULT" 2>&1) || rc=$?
assert_rc "skip-only rc 4" 4 "$rc"
assert_contains "luna OK despite himmel skip" "[luna] OK" "$out"
assert_contains "himmel SKIPPED reported" "[himmel] SKIPPED" "$out"
assert_eq "both workers still ran (serial continues)" "2" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
summary_line=$(printf '%s\n' "$out" | grep 'corpus(corpora)' | tail -1)
assert_not_contains "summary line has no OK token" "OK" "$summary_line"
assert_contains "summary line names the skip" "1 skipped" "$summary_line"

echo "TEST: an rc 3 worker reports the runner's own reason, never the bank line it did not give"
reset_runner_log
nc_line="refresh-graph-map: no graph choice, and the subscription usage check answered BANK-UNKNOWN; semantic pass skipped (graphify-out left untouched)"
rc=0; out=$(SKIP_REFRESH=himmel SKIP_LINE="$nc_line" run_refresh both --vault "$VAULT" 2>&1) || rc=$?
skipped_line=$(printf '%s\n' "$out" | grep '\[himmel\] SKIPPED' | tail -1)
assert_rc "a reasoned skip is still rc 4" 4 "$rc"
assert_contains "the SKIPPED line carries the runner's reason" "$nc_line" "$skipped_line"
assert_not_contains "the SKIPPED line names no bank threshold" "bank at/over threshold" "$skipped_line"

echo "TEST: salus-marked vault refused before any worker fires (rc=2)"
SALUS_TREE="$TMP_ROOT/salus-tree"
mkdir -p "$SALUS_TREE/vault"
touch "$SALUS_TREE/.salus"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$SALUS_TREE/vault" 2>&1) || rc=$?
assert_rc "salus-marked vault -> rc 2" 2 "$rc"
assert_contains "salus refuse message names salus/PHI" "salus" "$out"
assert_eq "salus refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"

echo "TEST: phi-roots-listed vault refused before any worker fires (rc=2)"
PHI_ZONE="$TMP_ROOT/phi-zone"
mkdir -p "$PHI_ZONE/vault"
printf '%s\n' "$PHI_ZONE" > "$CLAUDE_GLM_CONFIG_DIR/phi-roots"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$PHI_ZONE/vault" 2>&1) || rc=$?
assert_rc "phi-roots vault -> rc 2" 2 "$rc"
assert_contains "phi-roots refuse message names the list" "phi-roots" "$out"
assert_eq "phi-roots refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"
rm -f "$CLAUDE_GLM_CONFIG_DIR/phi-roots"

echo "TEST: indented phi-roots entry between #-comments still refused (rc=2)"
printf '# operator note\n   %s\n\t\n#\n' "$PHI_ZONE" > "$CLAUDE_GLM_CONFIG_DIR/phi-roots"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$PHI_ZONE/vault" 2>&1) || rc=$?
assert_rc "indented phi-roots vault -> rc 2" 2 "$rc"
assert_contains "indented phi-roots refuse message names the list" "phi-roots" "$out"
assert_eq "indented phi-roots refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"
rm -f "$CLAUDE_GLM_CONFIG_DIR/phi-roots"

echo "TEST: unreachable PHI list refuses the vault (rc=2), absent list is a miss"
LOCK_SELF="$TMP_ROOT/lock-self"; mkdir -p "$LOCK_SELF/cfg"
printf '%s\n' "$VAULT" > "$LOCK_SELF/cfg/phi-roots"
LOCK_PARENT="$TMP_ROOT/lock-parent"; mkdir -p "$LOCK_PARENT/cfg"
printf '%s\n' "$VAULT" > "$LOCK_PARENT/cfg/phi-roots"
LIST_LINK_CFG="$TMP_ROOT/dangling-list-cfg"; mkdir -p "$LIST_LINK_CFG"
ln -s "$TMP_ROOT/no-such-list-target" "$LIST_LINK_CFG/phi-roots"
CFG_LINK_LOCKED="$TMP_ROOT/cfg-link-locked"; ln -s "$LOCK_SELF/cfg" "$CFG_LINK_LOCKED"
CFG_LINK_PARENT="$TMP_ROOT/cfg-link-parent"; ln -s "$LOCK_PARENT/cfg" "$CFG_LINK_PARENT"
chmod 000 "$LOCK_SELF/cfg" "$LOCK_PARENT"
if [ -x "$LOCK_SELF/cfg" ] || [ -x "$LOCK_PARENT" ]; then
    skip "unreachable PHI list (chmod could not drop traversal here)"
else
    refuse_row() {
        reset_runner_log
        rc=0; out=$(CLAUDE_GLM_CONFIG_DIR="$2" run_refresh luna --vault "$VAULT" 2>&1) || rc=$?
        assert_rc "$1 -> rc 2" 2 "$rc"
        assert_contains "$1 names unreadable" "unreadable" "$out"
        assert_eq "$1 fired no runner worker" "" "$(cat "$RUNNER_LOG")"
    }
    refuse_row "config dir at mode 000" "$LOCK_SELF/cfg"
    refuse_row "config dir's parent at mode 000" "$LOCK_PARENT/cfg"
    refuse_row "symlinked config dir whose target is at mode 000" "$CFG_LINK_LOCKED"
    refuse_row "symlinked config dir whose target sits under a locked parent" "$CFG_LINK_PARENT"
fi
chmod 755 "$LOCK_SELF/cfg" "$LOCK_PARENT"
reset_runner_log
rc=0; out=$(CLAUDE_GLM_CONFIG_DIR="$LIST_LINK_CFG" run_refresh luna --vault "$VAULT" 2>&1) || rc=$?
assert_rc "dangling phi-roots symlink -> rc 2" 2 "$rc"
assert_contains "dangling phi-roots symlink names unreadable" "unreadable" "$out"
assert_eq "dangling phi-roots symlink fired no runner worker" "" "$(cat "$RUNNER_LOG")"
reset_runner_log
rc=0; out=$(CLAUDE_GLM_CONFIG_DIR="$TMP_ROOT/no-such-cfg/deeper" run_refresh luna --vault "$VAULT" 2>&1) || rc=$?
assert_rc "absent PHI config dir + real vault -> rc 0 (miss)" 0 "$rc"
assert_contains "absent PHI config dir fired the runner" "ARGS:" "$(cat "$RUNNER_LOG")"

echo "TEST: filesystem-root + HOME vaults refused (rc=2)"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "/" 2>&1) || rc=$?
assert_rc "filesystem root -> rc 2" 2 "$rc"
assert_contains "root refuse message" "root" "$out"
home_val=$(bash -c "$DV_SRC"$'\n'"resolve_user_home")
rc=0; out=$(run_refresh luna --vault "$home_val" 2>&1) || rc=$?
assert_rc "HOME vault -> rc 2" 2 "$rc"
assert_contains "HOME refuse message" "HOME" "$out"

echo "TEST: sentinel-bearing NON-luna vault refused unless ratified (rc=2)"
OTHER_VAULT="$TMP_ROOT/other-obsidian-vault"
mkdir -p "$OTHER_VAULT/60-Maps" "$OTHER_VAULT/.obsidian"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$OTHER_VAULT" 2>&1) || rc=$?
assert_rc "non-luna sentinel vault -> rc 2" 2 "$rc"
assert_contains "containment refuse names the configured root" "configured luna root" "$out"
assert_eq "containment refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"
reset_runner_log
rc=0; out=$(TEST_LUNA_ROOT="$OTHER_VAULT" run_refresh luna --vault "$OTHER_VAULT" 2>&1) || rc=$?
assert_rc "ratified via LUNA_VAULT_PATH -> rc 0" 0 "$rc"

echo "TEST: drive-relative vault path refused (rc=2)"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "C:relative-vault" 2>&1) || rc=$?
assert_rc "drive-relative vault -> rc 2" 2 "$rc"
assert_contains "drive-relative refuse names the hazard" "drive-relative" "$out"
assert_eq "drive-relative refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"

echo "TEST: missing-sentinel vault refused on the luna worker (rc=2)"
NO_SENTINEL="$TMP_ROOT/no-sentinel"
mkdir -p "$NO_SENTINEL"
reset_runner_log
rc=0; out=$(run_refresh luna --vault "$NO_SENTINEL" 2>&1) || rc=$?
assert_rc "missing-sentinel luna -> rc 2" 2 "$rc"
assert_contains "sentinel message names 60-Maps" "60-Maps" "$out"
assert_contains "sentinel message names .obsidian" ".obsidian" "$out"
assert_eq "missing-sentinel fired no runner worker" "" "$(cat "$RUNNER_LOG")"
reset_runner_log
rc=0; out=$(run_refresh himmel --vault "$NO_SENTINEL" 2>&1) || rc=$?
assert_rc "himmel-only on non-vault dir -> rc 0 (no sentinel requirement)" 0 "$rc"

echo "TEST: symlinked vault into a salus tree refused via the resolved path (rc=2)"
SALUS_REAL="$TMP_ROOT/salus-real"
mkdir -p "$SALUS_REAL/phizone/vault/60-Maps" "$SALUS_REAL/phizone/vault/.obsidian"
touch "$SALUS_REAL/phizone/.salus"
SALUS_LINK="$TMP_ROOT/salus-link"
if ln -s "$SALUS_REAL/phizone/vault" "$SALUS_LINK" 2>/dev/null && [ -L "$SALUS_LINK" ]; then
    reset_runner_log
    rc=0; out=$(run_refresh luna --vault "$SALUS_LINK" 2>&1) || rc=$?
    assert_rc "symlinked-salus vault -> rc 2" 2 "$rc"
    assert_contains "symlink salus refuse names salus/PHI" "salus" "$out"
    assert_eq "symlink salus refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"
else
    skip "symlink creation unavailable on this platform (ln -s made a copy or failed) -- symlink-into-salus preflight not exercised"
fi

echo "TEST: symlinked vault at a legit stub vault accepted via the resolved path (rc=0)"
GOOD_REAL="$TMP_ROOT/good-real"
mkdir -p "$GOOD_REAL/60-Maps" "$GOOD_REAL/.obsidian"
GOOD_LINK="$TMP_ROOT/good-link"
if ln -s "$GOOD_REAL" "$GOOD_LINK" 2>/dev/null && [ -L "$GOOD_LINK" ]; then
    reset_runner_log
    rc=0; out=$(TEST_LUNA_ROOT="$GOOD_LINK" run_refresh luna --vault "$GOOD_LINK" 2>&1) || rc=$?
    assert_rc "symlinked legit vault -> rc 0" 0 "$rc"
    assert_contains "symlinked legit vault ran the luna worker" "--name luna" "$(sed -n '1p' "$RUNNER_LOG")"
    assert_eq "symlinked legit vault fired exactly one worker" "1" "$(wc -l < "$RUNNER_LOG" | tr -d ' ')"
else
    skip "symlink creation unavailable on this platform (ln -s made a copy or failed) -- symlink-accept preflight not exercised"
fi

echo "TEST: HOME guard refuses HOME by filesystem identity"
DV_HOME="$(bash -c "$DV_SRC"$'\n'"resolve_user_home")"

reset_runner_log
rc=0; out=$(run_refresh himmel --vault "$DV_HOME" 2>&1) || rc=$?
assert_rc "16a HOME itself -> rc 2" 2 "$rc"
assert_contains "16a HOME refuse names HOME" "HOME" "$out"
assert_eq "16a HOME refusal fired no runner worker" "" "$(cat "$RUNNER_LOG")"

FAKE_HOME16="$TMP_ROOT/fake-home-16"
mkdir -p "$FAKE_HOME16"
HOME_LINK16="$TMP_ROOT/home-link-16"
if ln -s "$FAKE_HOME16" "$HOME_LINK16" 2>/dev/null && [ -L "$HOME_LINK16" ]; then
    rc=0; out=$(
        HOME="$FAKE_HOME16" USERPROFILE=""
        export HOME USERPROFILE
        GRAPH_REFRESH_RUNNER="$FAKE_RUNNER" GRAPH_REFRESH_CADENCE_SCRIPT="$FAKE_CADENCE" \
        LUNA_VAULT_PATH="$VAULT" "$REAL_BASH" "$SCRIPT" himmel --vault "$HOME_LINK16" 2>&1
    ) || rc=$?
    assert_rc "16b symlink-to-HOME -> rc 2" 2 "$rc"
    assert_contains "16b symlink-HOME refuse names HOME" "HOME" "$out"
else
    skip "16b symlink creation unavailable on this platform (ln -s made a copy or failed) -- symlink-to-HOME identity refusal not exercised"
fi

for spelling in "$DV_HOME/" "$DV_HOME/."; do
    reset_runner_log
    rc=0; out=$(run_refresh himmel --vault "$spelling" 2>&1) || rc=$?
    assert_rc "16c HOME spelling -> rc 2 ($spelling)" 2 "$rc"
    assert_contains "16c HOME spelling refuse names HOME" "HOME" "$out"
done

NORMAL_ROOT="$TMP_ROOT/normal-root"
mkdir -p "$NORMAL_ROOT"
reset_runner_log
rc=0; out=$(run_refresh himmel --vault "$NORMAL_ROOT" 2>&1) || rc=$?
assert_rc "16d non-HOME root -> rc 0 (allowed)" 0 "$rc"
assert_contains "16d non-HOME root ran the himmel worker" "--name himmel" "$(sed -n '1p' "$RUNNER_LOG")"

BOGUS_HOME="$TMP_ROOT/does-not-exist-home"
rc=0; out=$(
    HOME="$BOGUS_HOME" USERPROFILE=""
    export HOME USERPROFILE
    GRAPH_REFRESH_RUNNER="$FAKE_RUNNER" GRAPH_REFRESH_CADENCE_SCRIPT="$FAKE_CADENCE" \
    LUNA_VAULT_PATH="$VAULT" "$REAL_BASH" "$SCRIPT" himmel --vault "$NORMAL_ROOT" 2>&1
) || rc=$?
assert_rc "16e unprovable HOME identity -> rc 2 (fail-closed)" 2 "$rc"
assert_contains "16e fail-closed message names fail-closed" "fail-closed" "$out"

# shellcheck disable=SC2016 # sed address text matched against the script source
region="$(sed -n '/^    home_canon="\$(_abs/,/^    fi$/p' "$SCRIPT")"
if [ -z "$region" ]; then
    fail "16f HOME identity-guard region not found in source (marker absent)"
else
    assert_contains "16f HOME guard uses filesystem identity (_fs_id)" "_fs_id" "$region"
    assert_not_contains "16f HOME guard region carries no internal id" "HIMMEL-1670" "$region"
    assert_not_contains "16f HOME guard dropped the lowercase-fold mechanism (_lc gone)" "_lc" "$region"
fi

fsid_region="$(sed -n '/^_fs_id()/,/^}/p' "$SCRIPT")"
if [ -z "$fsid_region" ]; then
    fail "16g _fs_id definition not found in source"
else
    assert_contains "16g _fs_id dereferences symlinks via stat -L (GNU)" "stat -L -c" "$fsid_region"
    assert_contains "16g _fs_id dereferences symlinks via stat -L (BSD)" "stat -L -f" "$fsid_region"
fi
if [ -z "$region" ]; then
    fail "16g HOME identity-guard region not found in source"
else
    # shellcheck disable=SC2016 # these are literal SOURCE-TEXT needles to match, not expansions
    assert_contains "16g HOME guard probes the symlink-RESOLVED vault path" '_fs_id "$class_path"' "$region"
    # shellcheck disable=SC2016 # ditto -- expanding would defeat the assertion
    assert_not_contains "16g HOME guard no longer probes the lexical \$canon" '_fs_id "$canon"' "$region"
fi

region="$(sed -n '/^preflight_vault() {/,/^}/p' "$SCRIPT")"
if [ -z "$region" ]; then
    fail "17a preflight_vault() region not found in source"
else
    assert_contains "17a preflight_vault publishes PREFLIGHT_VAULT_ID" "PREFLIGHT_VAULT_ID=" "$region"
    assert_contains "17a preflight_vault publishes PREFLIGHT_MAPS_ID" "PREFLIGHT_MAPS_ID=" "$region"
fi
argv_lines="$(grep -n 'RUNNER_ARGV=(bash' "$SCRIPT" | cut -d: -f1)"
if [ -z "$argv_lines" ]; then
    fail "17b no RUNNER_ARGV construction found in source"
else
    argv_count=0
    for ln in $argv_lines; do
        argv_count=$((argv_count + 1))
        block="$(sed -n "${ln},$((ln + 18))p" "$SCRIPT")"
        assert_contains "17b RUNNER_ARGV builder #$argv_count forwards --corpus-id" "RUNNER_ARGV+=(--corpus-id" "$block"
        assert_contains "17b RUNNER_ARGV builder #$argv_count forwards --maps-id" "RUNNER_ARGV+=(--maps-id" "$block"
        assert_contains "17b RUNNER_ARGV builder #$argv_count forwards --maps-parent-id" "RUNNER_ARGV+=(--maps-parent-id" "$block"
    done
fi

summary

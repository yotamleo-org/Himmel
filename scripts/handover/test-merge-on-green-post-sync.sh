#!/usr/bin/env bash
# Promise: a PR merge-on-green merges in the himmel repo starts the station's per-PR sync detached on both merge paths (an unstarted sync leaves a T3-era merge off the station); other repos start nothing; the MERGED audit line says which; the exit code is unchanged.
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK HIMMEL_CONSOLE_LEG HIMMEL_WORKER_SESSION_DOC HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_NAME HIMMEL_REPO MOG_STATION MOG_STATION_LOG
export MOG_DONE_CHECK=true
export JIRA_PROJECT_KEY=ACME CHECK_CI_CACHE=0
export MERGE_STATIC_RECHECK=0 MERGE_ON_GREEN_FULL_OUTPUT=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPLAY_TREE="${1:-$REPO_ROOT}"
MOG="$REPLAY_TREE/scripts/handover/merge-on-green.sh"
MOG_TEST="$SCRIPT_DIR/test-merge-on-green.sh"

. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT=$(himmel_tmp_root) || { echo "FAIL: no himmel tmp root" >&2; exit 1; }
mkdir -p "$TMP_ROOT"
SUITE_TMP=$(mktemp -d "$TMP_ROOT/mog-post-sync.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
if [ -z "$SUITE_TMP" ] || [ ! -d "$SUITE_TMP" ]; then echo "FAIL: no suite tmp" >&2; exit 1; fi
trap 'chmod -R u+rwX "$SUITE_TMP"; rm -rf "$SUITE_TMP"' EXIT
export TMPDIR="$SUITE_TMP"
export HOME="$SUITE_TMP/home"; mkdir -p "$HOME"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

for f in "$MOG" "$MOG_TEST"; do
    [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 1; }
done

eval "$(sed -n '/^mog_build_fixture() {/,/^}/p' "$MOG_TEST")"
declare -F mog_build_fixture >/dev/null || { echo "FAIL: could not lift mog_build_fixture" >&2; exit 1; }
MOG_RUN_GREEN=$(sed -n "s/^MOG_RUN_GREEN='\(.*\)'\$/\1/p" "$MOG_TEST")
[ -n "$MOG_RUN_GREEN" ] || { echo "FAIL: could not lift MOG_RUN_GREEN" >&2; exit 1; }
export STUB_RUN_LIST_JSON_DEFAULT="$MOG_RUN_GREEN"

new_case() {
    TMP=$(mktemp -d "$SUITE_TMP/case.XXXXXX") || { echo "FAIL: mktemp" >&2; exit 1; }
    mog_build_fixture "$TMP" || { echo "FAIL: mog_build_fixture" >&2; exit 1; }
    cat > "$TMP/station-stub" <<'STUBSTATION'
#!/usr/bin/env bash
printf 'start %s\n' "$*" >> "$MOG_STATION_LOG"
STUBSTATION
    printf '#!/usr/bin/env bash\nexit 7\n' > "$TMP/station-fail"
    chmod +x "$TMP/station-stub" "$TMP/station-fail"
    cat > "$TMP/bin/systemd-run" <<'STUBSDRUN'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SDRUN_LOG"
[ "${SDRUN_OK:-}" = 1 ] || { echo "Failed to connect to bus" >&2; exit 1; }
while [ "$#" -gt 0 ]; do case "$1" in --) shift; break ;; -*) shift ;; *) break ;; esac; done
exec "$@"
STUBSDRUN
    chmod +x "$TMP/bin/systemd-run"
    SDLOG="$TMP/sdrun.log"; : > "$SDLOG"
    : > "$TMP/gh.log"; : > "$TMP/clear.log"; : > "$TMP/audit.log"
    SLOG="$TMP/station.log"; : > "$SLOG"
}

run_merge() {
    local expected="$1"; shift
    local rc nwo="yotamleo-org/Himmel" seam="$TMP/station-stub" priv=false a extra=()
    for a in "$@"; do
        case "$a" in
            NWO=*) nwo="${a#NWO=}"; priv=true ;;
            SEAM=*) seam="${a#SEAM=}" ;;
            *) extra+=("$a") ;;
        esac
    done
    local goargs=() mac
    if [ "$nwo" = yotamleo-org/Himmel ]; then
        mkdir -p "$HOME/.config/himmel" "$TMP/go-root/.locks/go"
        printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
        mac=$(bash -c '. "$1"; go_mac 77 pubok01 yotamleo-org/Himmel "" yes' _ "$SCRIPT_DIR/../lib/go-gate.sh") || fail "cannot sign the himmel GO"
        printf 'pr=77\nhead=pubok01\ncontract=yes\nmac=%s\n' "$mac" > "$TMP/go-root/.locks/go/77.pubok01"
        goargs=(--go "$TMP/go-root/.locks/go/77.pubok01")
        local -x USER_SLUG="${USER_SLUG:-u}"
        [ -e "$TMP/.git" ] || git init -q "$TMP" || fail "cannot make the himmel GO anchor"
    fi
    # shellcheck disable=SC2016
    GH_LOG="$TMP/gh.log" CLEAR_LOG="$TMP/clear.log" MERGE_ON_GREEN_LOG="$TMP/audit.log" PATH="$TMP/bin:$PATH" \
        MERGE_ON_GREEN_SLEEP_CMD=: MERGE_BLOCK_ALERT_DIR="$TMP/alerts" MERGE_BLOCK_ALERT_CMD="$TMP/bin/alert-sender" \
        TELEGRAM_ACCESS_PATH="$TMP/access.json" CR_APP="" TICKET_STATUS_STATE_DIR="$TMP/ts" \
        STUB_NWO="$nwo" STUB_CWD_NWO="$nwo" STUB_PRIVATE="$priv" STUB_SHA=pubok01 HIMMEL_REPO="$TMP" \
        MOG_STATION="$seam" MOG_STATION_LOG="$SLOG" SDRUN_LOG="$SDLOG" ARMAUTOMERGE=1 HANDOVER_DIR="$TMP/go-root" \
        env ${extra[@]+"${extra[@]}"} \
        bash -c 'cd "$1" || exit 1; shift; exec bash "$@"' _ "$TMP" "$TMP/scripts/handover/merge-on-green.sh" ${goargs[@]+"${goargs[@]}"} >/dev/null 2>"$TMP/err"
    rc=$?
    if [ "$rc" -eq "$expected" ]; then pass; else fail "merge exit $expected expected, got $rc (err: $(head -c 400 "$TMP/err"))"; fi
}

wait_starts() {
    local want="$1" i=0 n=0
    while [ "$i" -lt 50 ]; do
        n=$(grep -c '^start ' "$SLOG" 2>/dev/null || true)
        [ "${n:-0}" -ge "$want" ] && break
        sleep 0.1; i=$((i + 1))
    done
    printf '%s' "${n:-0}"
}

assert_eq() { if [ "$2" = "$3" ]; then pass; else fail "$1 (want '$3', got '$2')"; fi; }
merged_line() { grep -F 'MERGED ' "$TMP/audit.log" | tail -n 1; }
audit_has() {
    local line; line=$(merged_line)
    if grep -qF -- "$2" <<< "$line"; then pass; else fail "$1 (MERGED line: $line)"; fi
}
starts() { grep -c '^start ' "$SLOG"; }

new_case
run_merge 0
assert_eq "1 himmel repo: exactly one station start" "$(wait_starts 1)" "1"
if grep -qE '^start --pr 77$' "$SLOG"; then pass; else fail "1 start carries --pr 77 (log: $(cat "$SLOG"))"; fi
audit_has "1 MERGED audit says station=pending" "station=pending"
sleep 0.3
assert_eq "1 still one start after settle" "$(starts)" "1"

new_case
run_merge 0 STUB_MERGE_FAIL=1 STUB_POST_STATE=MERGED
assert_eq "2 merge landed despite gh exit: one station start" "$(wait_starts 1)" "1"
audit_has "2 MERGED audit says station=pending" "station=pending"

new_case
run_merge 0 NWO=owner/repo
sleep 0.5
assert_eq "3 other repo: no station start" "$(starts)" "0"
audit_has "3 MERGED audit says station=skip-repo" "station=skip-repo"

new_case
rm -f "$TMP/scripts/handover/chief-kit/station-sync.sh"
run_merge 0 SEAM=
sleep 0.3
assert_eq "4 no station-sync.sh: no start" "$(starts)" "0"
audit_has "4 MERGED audit says station=skip-no-script" "station=skip-no-script"

new_case
run_merge 0 "SEAM=$TMP/station-fail"
audit_has "5 failing station: merge still exits 0 with station=pending" "station=pending"

PROBE='--user --scope --quiet --collect true'
new_case
SCOPED="$PROBE"$'\n'"--user --scope --quiet --collect --slice=app.slice -- $TMP/station-stub --pr 77"
command -v setsid >/dev/null 2>&1 || SCOPED=''
run_merge 0 SDRUN_OK=1
assert_eq "6 user manager reachable: one station start" "$(wait_starts 1)" "1"
assert_eq "6 station runs in its own app.slice scope where setsid exists" "$(cat "$SDLOG")" "$SCOPED"

command -v setsid >/dev/null 2>&1 || PROBE=''
new_case
run_merge 0
assert_eq "7 probe fails: one station start" "$(wait_starts 1)" "1"
assert_eq "7 nothing but the probe reached systemd-run" "$(cat "$SDLOG")" "$PROBE"
assert_eq "7 the probe is silent" "$(cat "$TMP/err" "$SLOG" | grep -c 'connect to bus')" "0"

echo "post-sync: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

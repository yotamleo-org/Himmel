#!/usr/bin/env bash
# test-arm-resume-base.sh — base verification arm guard.
#
# Chief ruling 66: a worker must not be armed on a fence whose merged PRs
# still have a pending or red after-report. arm-resume.sh reads the
# handover's own `fence:` frontmatter key and, when present, shells out to
# scripts/chief/base-status.sh (through the REAL production script — it
# has its own GH_CMD test seam, so this suite stubs `gh` via GH_CMD rather
# than copying the script tree the way test-arm-resume-tier.sh's sibling
# fable-tier guard does not need to).
#
# Uses --dry-run throughout so no real scheduler job is ever created. Harness
# shields, helpers, and the scheduler stub are copied from
# scripts/handover/test-arm-resume-tier.sh (do not invent a new hermetic
# pattern).
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-base.XXXXXX") || {
    echo "ERR test-arm-resume-base: mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$TMP"' EXIT

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK 2>/dev/null || true
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-shield"
mkdir -p "$ARM_RESUME_DOTENV_ROOT"
unset ARMAUTOMERGE CR_MERGE_GATE_OK 2>/dev/null || true

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label — output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

FAILED=0

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"

_FT_FILE="$TMP/future-time.cache"
future_time() {
    local _now _target _value
    _now=$(date +%s)
    _target=0; _value=""
    [ -s "$_FT_FILE" ] && read -r _target _value < "$_FT_FILE"
    if [ -z "$_value" ] || [ "$(( _target - _now ))" -lt 600 ]; then
        _target=$(( _now + 1800 ))
        _value=$(python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_target")
        printf '%s %s\n' "$_target" "$_value" > "$_FT_FILE"
    fi
    printf '%s' "$_value"
}

make_handover() {
    local fence="${1:-}"
    local path="$HANDOVER_DIR/handover-$RANDOM.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        printf 'resume_cwd: %s\n' "$WORK_REPO"
        [ -n "$fence" ] && printf 'fence: %s\n' "$fence"
        printf -- '---\n'
        printf '# Test handover\n'
    } > "$path"
    printf '%s' "$path"
}

SCHED_STUB="$TMP/sched-stub"
mkdir -p "$SCHED_STUB"
cat > "$SCHED_STUB/schtasks" <<EOF
#!/usr/bin/env bash
db="$TMP/sched-stub.tasks"
cmd="\${1:-}"; shift || true
tn=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        /tn)   tn="\${2:-}"; shift 2 ;;
        /tn=*) tn="\${1#/tn=}"; shift ;;
        *)     shift ;;
    esac
done
case "\$cmd" in
    /query)
        [ -f "\$db" ] || exit 0
        while IFS= read -r t; do
            [ -n "\$t" ] && printf '"\\\\%s","2026-01-01","Ready"\\n' "\$t"
        done < "\$db"
        exit 0 ;;
    /create|/delete)
        if [ -f "\$db" ]; then
            grep -vFx "\$tn" "\$db" > "\$db.tmp" 2>/dev/null || : > "\$db.tmp"
            mv "\$db.tmp" "\$db"
        fi
        [ "\$cmd" = /create ] && printf '%s\\n' "\$tn" >> "\$db"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat > "$SCHED_STUB/atq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/at" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$SCHED_STUB/schtasks" "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/claude" "$SCHED_STUB/powershell"

make_gh_stub() {
    local path="$1" default_branch="$2" prs_json="$3"; shift 3
    {
        echo '#!/usr/bin/env bash'
        echo 'case "$* " in'
        printf '    *"repo view"*defaultBranchRef*) echo %q ;;\n' "$default_branch"
        printf '    *"pr list"*"state merged"*) cat <<'"'"'JSON'"'"'\n%s\nJSON\n        ;;\n' "$prs_json"
        for pair in "$@"; do
            local num="${pair%%:*}" json="${pair#*:}"
            printf '    *"pr view %s"*"comments"*) echo %q ;;\n' "$num" "$json"
        done
        echo '    *) echo "gh stub: unhandled: $*" >&2; exit 99 ;;'
        echo 'esac'
    } > "$path"
    chmod +x "$path"
}

GH_STUB_DIR="$TMP/gh-stub"
mkdir -p "$GH_STUB_DIR"

run_arm() {
    SCHTASKS_CMD="$SCHED_STUB/schtasks" PATH="$SCHED_STUB:$PATH" bash "$ARM" "$@"
}

GH_NOFENCE="$GH_STUB_DIR/gh-nofence"
cat > "$GH_NOFENCE" <<'EOF'
#!/usr/bin/env bash
echo "gh stub: should not be called when no fence: key is present" >&2
exit 99
EOF
chmod +x "$GH_NOFENCE"
HO_A=$(make_handover)
out=$(GH_CMD="$GH_NOFENCE" run_arm --time "$(future_time)" --handover "$HO_A" --dry-run 2>&1)
rc=$?
assert_rc "a: no fence: key -> arm proceeds, base-status never called" 0 "$rc"
assert_not_contains "a: no WARN about base-status" "base-status.sh" "$out"

GH_PENDING="$GH_STUB_DIR/gh-pending"
make_gh_stub "$GH_PENDING" main \
    '[{"number":501,"headRefOid":"sha501","files":[{"path":"scripts/hooks/foo.sh"}]}]' \
    '501:{"comments":[{"body":"@coderabbitai review"}]}'
HO_B=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_PENDING" run_arm --time "$(future_time)" --handover "$HO_B" --dry-run 2>&1)
rc=$?
assert_rc "b: pending after-report -> refused" 21 "$rc"
assert_contains "b: refusal names the fence" "fence 'scripts/hooks'" "$out"
assert_contains "b: refusal shows the PENDING line" "PENDING PR 501" "$out"
assert_contains "b: refusal names the escape hatch" "--provisional-base-ok" "$out"
assert_contains "b: refusal states the rule" "a worker is not armed on a fence whose merged PRs have a pending or red after-report" "$out"
assert_not_contains "b: refusal cites no ruling number" "ruling" "$out"

HO_C=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_PENDING" run_arm --time "$(future_time)" --handover "$HO_C" --dry-run --provisional-base-ok 2>&1)
rc=$?
assert_rc "c: --provisional-base-ok arms despite pending" 0 "$rc"
assert_contains "c: warns loudly" "WARN arm-resume: arming on a PROVISIONAL base" "$out"
assert_contains "c: warning tells the worker to hold fence conclusions" "hold fence conclusions until the fix lands" "$out"
assert_not_contains "c: warning cites no ruling number" "ruling" "$out"
assert_contains "c: warning shows the PENDING line" "PENDING PR 501" "$out"

GH_RED="$GH_STUB_DIR/gh-red"
make_gh_stub "$GH_RED" main \
    '[{"number":502,"headRefOid":"sha502","files":[{"path":"scripts/hooks/bar.sh"}]}]' \
    '502:{"comments":[{"body":"== Summary ==\n head: sha502\n scope: scripts/hooks\n PASS: 3\n FAIL: 2\n"}]}'
HO_D=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_RED" run_arm --time "$(future_time)" --handover "$HO_D" --dry-run 2>&1)
rc=$?
assert_rc "d: red after-report -> refused" 21 "$rc"
assert_contains "d: refusal shows the RED line" "RED PR 502" "$out"

GH_CLEAN="$GH_STUB_DIR/gh-clean"
make_gh_stub "$GH_CLEAN" main \
    '[{"number":503,"headRefOid":"sha503","files":[{"path":"scripts/hooks/baz.sh"}]}]' \
    '503:{"comments":[{"body":"== Summary ==\n head: sha503\n scope: scripts/hooks\n PASS: 9\n FAIL: 0\n"}]}'
HO_E=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_CLEAN" run_arm --time "$(future_time)" --handover "$HO_E" --dry-run 2>&1)
rc=$?
assert_rc "e: clean fence -> arm proceeds" 0 "$rc"
assert_not_contains "e: no refusal text" "refusing to arm" "$out"
assert_not_contains "e: no provisional warning" "PROVISIONAL base" "$out"

GH_QUERYFAIL="$GH_STUB_DIR/gh-queryfail"
cat > "$GH_QUERYFAIL" <<'EOF'
#!/usr/bin/env bash
case "$* " in
    *"repo view"*defaultBranchRef*) echo "gh: rate limited" >&2; exit 1 ;;
    *) echo "gh stub: unhandled: $*" >&2; exit 99 ;;
esac
EOF
chmod +x "$GH_QUERYFAIL"
HO_F=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_QUERYFAIL" run_arm --time "$(future_time)" --handover "$HO_F" --dry-run 2>&1)
rc=$?
assert_rc "f: base-status.sh query error -> refused, not silently proceeded" 21 "$rc"
assert_contains "f: refusal names the fence" "fence 'scripts/hooks'" "$out"

HO_G=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_QUERYFAIL" run_arm --time "$(future_time)" --handover "$HO_G" --dry-run --provisional-base-ok 2>&1)
rc=$?
assert_rc "g: --provisional-base-ok also covers a query error" 0 "$rc"
assert_contains "g: warns loudly on the query error" "WARN arm-resume: arming on a PROVISIONAL base" "$out"

GH_CWDCHECK="$GH_STUB_DIR/gh-cwdcheck"
WORK_REPO_NORM=$(cd "$WORK_REPO" && pwd -P)
cat > "$GH_CWDCHECK" <<EOF
#!/usr/bin/env bash
if [ "\$(pwd)" != "$WORK_REPO_NORM" ]; then
    echo "gh stub: invoked from wrong cwd '\$(pwd)', expected '$WORK_REPO_NORM'" >&2
    exit 95
fi
case "\$* " in
    *"repo view"*defaultBranchRef*) echo "main" ;;
    *"pr list"*"state merged"*) echo "[]" ;;
    *) echo "gh stub: unhandled: \$*" >&2; exit 99 ;;
esac
EOF
chmod +x "$GH_CWDCHECK"
HO_H=$(make_handover "scripts/hooks")
out=$(GH_CMD="$GH_CWDCHECK" run_arm --time "$(future_time)" --handover "$HO_H" --dry-run 2>&1)
rc=$?
assert_rc "h: base-status.sh runs from the resolved work repo, not the launch cwd" 0 "$rc"
assert_not_contains "h: gh stub never saw the wrong-cwd refusal" "invoked from wrong cwd" "$out"

CS_BASH=""
for _b in /usr/bin/bash /bin/bash; do [ -x "$_b" ] && { CS_BASH="$_b"; break; }; done
CS="$TMP/cs"
mkdir -p "$CS/cg/user.slice/user-$UID.slice/user@$UID.service"
printf '%s\n' "cpuset cpu io memory pids" > "$CS/cg/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers"
printf '#!%s\nprintf "%%s\\n" "$*" >> "%s/busctl-calls"\nexit 0\n' "$CS_BASH" "$CS" > "$CS/busctl"
# shellcheck disable=SC2016  # the stub's $ expands when the stub runs
printf '#!%s\nprintf "x\\n" >> "%s/timeout-calls"\nwhile [ "${1:-}" = -k ]; do shift 3; done\nexec "$@"\n' "$CS_BASH" "$CS" > "$CS/timeout"
chmod 755 "$CS/busctl" "$CS/timeout"
CS_SD="$(cd -P "$(dirname "$ARM")" && pwd -P)"
CS_WRAP="$CS_SD/fleet-slice-exec.sh"
cs_tree() {
    local t="$1" e b
    mkdir -p "$t/scripts/handover"
    for e in "$CS_SD/../.."/* "$CS_SD/../.."/.[!.]*; do b="${e##*/}"; [ "$b" = scripts ] || [ -e "$t/$b" ] || ln -s "$e" "$t/$b"; done
    for e in "$CS_SD/.."/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$t/scripts/$b"; done
    for e in "$CS_SD"/*; do
        b="${e##*/}"
        case "$b" in arm-resume.sh|headed-arm.sh|fleet-slice-exec.sh) ;; *) ln -s "$e" "$t/scripts/handover/$b" ;; esac
    done
    cp "$CS_SD/arm-resume.sh" "$CS_SD/headed-arm.sh" "$t/scripts/handover/"
    [ "${2:-}" = nowrapper ] || [ ! -e "$CS_WRAP" ] || cp "$CS_WRAP" "$t/scripts/handover/"
    return 0
}

cs_eq() {
    local e a
    e=$(printf '%s\n' "$2" | sed 's/session\.[A-Za-z0-9]*/session.X/g'); a=$(printf '%s\n' "$3" | sed 's/session\.[A-Za-z0-9]*/session.X/g')
    if [ "$a" = "$e" ]; then echo "PASS $1"; else echo "FAIL $1 -- expected [$2], got [$3]"; FAILED=$((FAILED + 1)); fi
}
cs_arm() {
    local arm="$1"; shift
    local -a kv=()
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do kv+=("$1"); shift; done
    shift
    env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
        ${kv[@]+"${kv[@]}"} PATH="$SCHED_STUB:$PATH" OSTYPE=linux-gnu bash "$arm" --time "$(future_time)" --handover "$HO_CS" --dry-run "$@"
}
HO_CS=$(make_handover)

cs_tree "$TMP/cs-consult-tree"
rm -f "$CS/busctl-calls" "$CS/timeout-calls"
out=$(cs_arm "$TMP/cs-consult-tree/scripts/handover/arm-resume.sh" WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 FLEET_SLICE_PROC_CGROUP="$CS/x" -- 2>&1)
rc=$?
assert_rc "CS-consult a consult with the four seams set still exits 2" 2 "$rc"
assert_contains "CS-consult the existing refusal text" "refusing to arm from inside a consult" "$out"
cs_eq "CS-consult no seam binary ran (the recorder logs are empty)" "none" "$([ -s "$CS/busctl-calls" ] || [ -s "$CS/timeout-calls" ] && echo ran || echo none)"

out=$(cs_arm "$ARM" HEADED_ARM_CGROUP_ROOT="$TMP/cs-no-cg" -- 2>"$TMP/cs-noted.err")
rc=$?
assert_rc "CS-noted a noted off still arms (dry run)" 0 "$rc"
assert_contains "CS-noted the WARN is on stderr, in D5's words" "arm-resume: WARN CPU slice NOT applied for " "$(cat "$TMP/cs-noted.err")"
assert_contains "CS-noted the WARN names the reason" "(cpu not delegated) - launching unthrottled" "$(cat "$TMP/cs-noted.err")"
assert_not_contains "CS-noted the body has no wrapper" "fleet-slice-exec.sh" "$out"
assert_contains "CS-noted the body still launches claude" "--autocompact" "$out"

mac_out=$(env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
    PATH="$SCHED_STUB:$PATH" OSTYPE=darwin23 ARM_TERMINAL_APP=Terminal bash "$ARM" --time "$(future_time)" --handover "$HO_CS" --dry-run 2>&1)
mac_off=$(env HEADED_ARM_CPUSLICE=off HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" \
    PATH="$SCHED_STUB:$PATH" OSTYPE=darwin23 ARM_TERMINAL_APP=Terminal bash "$ARM" --time "$(future_time)" --handover "$HO_CS" --dry-run 2>&1)
cs_eq "CS-control macOS open -a gives the runner body of the off decision, byte for byte" "$mac_off" "$mac_out"
assert_not_contains "CS-control macOS output has no wrapper, WARN or cpuslice text" "CPU slice" "$mac_out"
lin_on=$(cs_arm "$ARM" -- 2>&1)
lin_off=$(env HEADED_ARM_CPUSLICE=off PATH="$SCHED_STUB:$PATH" OSTYPE=linux-gnu bash "$ARM" --time "$(future_time)" --handover "$HO_CS" --dry-run 2>&1)
assert_not_contains "CS-control the off decision's body has no wrapper" "fleet-slice-exec.sh" "$lin_off"
assert_contains "CS-control the on decision's body has the wrapper (the CONTROL row differs from it)" "fleet-slice-exec.sh" "$lin_on"

CS_LIST="$(sed -n 's/^CPUSLICE_SEAMS="\(.*\)"$/\1/p' "$CS_SD/headed-arm.sh" | head -n 1)"
CS_ENTRY="$(jq -r '.["scripts/handover/arm-resume.sh"].seam_env_vars[]' "$CS_SD/../chokepoints.json" 2>/dev/null | sort | tr '\n' ' ')"
# shellcheck disable=SC2086  # the list is words by design
cs_eq "CS-list headed-arm.sh names D4 rule 2's four seams in one list" "4" "$(printf '%s\n' $CS_LIST | grep -c .)"
cs_miss=""
for _s in $CS_LIST; do case " $CS_ENTRY" in *" $_s "*) ;; *) cs_miss="$cs_miss $_s" ;; esac; done
cs_eq "CS-list the arm-resume.sh registry entry holds all four names" "" "$cs_miss"
cs_eq "CS-list BC6: no headed-arm.sh registry entry" "false" "$(jq -r 'has("scripts/handover/headed-arm.sh")' "$CS_SD/../chokepoints.json" 2>/dev/null)"
cs_eq "CS-list BC6: the headed-arm-worker.sh entry carries none of the new seams" "0" "$(jq -r '[.["scripts/handover/chief-kit/headed-arm-worker.sh"].seam_env_vars[] | select(test("BUSCTL|CGROUP_ROOT|FLEET_SLICE|HEADED_ARM_TIMEOUT"))] | length' "$CS_SD/../chokepoints.json" 2>/dev/null)"

mkdir -p "$TMP/cs-par/proc" "$TMP/cs-par/repo"
printf '#!/bin/sh\nexit 0\n' > "$TMP/cs-par/konsole"; printf '#!/bin/sh\nexit 1\n' > "$TMP/cs-par/pgrep"
chmod 755 "$TMP/cs-par/konsole" "$TMP/cs-par/pgrep"
cs_tree "$TMP/cs-par-nowrap" nowrapper
cs_fx_env() {
    case "$1" in
        nobusctl) echo "HEADED_ARM_BUSCTL=$TMP/cs-missing" ;;
        notimeout) echo "HEADED_ARM_TIMEOUT=$TMP/cs-missing" ;;
        nocpu) echo "HEADED_ARM_CGROUP_ROOT=$TMP/cs-no-cg" ;;
        *) echo "CS_NOOP=1" ;;
    esac
}
for fx in "nobusctl:no busctl" "notimeout:no timeout" "nowrapper:no wrapper" "nocpu:cpu not delegated" "on:on"; do
    name="${fx%%:*}"; want="${fx#*:}"
    ha="$CS_SD/headed-arm.sh"; ar="$ARM"
    if [ "$name" = nowrapper ]; then ha="$TMP/cs-par-nowrap/scripts/handover/headed-arm.sh"; ar="$TMP/cs-par-nowrap/scripts/handover/arm-resume.sh"; fi
    ha_out=$(env -u HEADED_ARM_CPUSLICE HEADED_ARM_BUSCTL="$CS/busctl" HEADED_ARM_TIMEOUT="$CS/timeout" HEADED_ARM_CGROUP_ROOT="$CS/cg" "$(cs_fx_env "$name")" \
        HEADED_ARM_UNAME=Linux UNGUARDED_LAUNCH_OK=1 KONSOLE_CMD="$TMP/cs-par/konsole" PGREP_CMD="$TMP/cs-par/pgrep" HEADED_ARM_REPO="$TMP/cs-par/repo" HEADED_ARM_PROC="$TMP/cs-par/proc" \
        bash "$ha" --dry-run "HIMMEL-cs-par-$name" "$HO_CS" "$TMP/cs-par/signal" 9999999999 "$TMP/cs-par/log" 2>&1)
    ar_out=$(cs_arm "$ar" "$(cs_fx_env "$name")" -- 2>"$TMP/cs-par/ar.err")
    ar_err=$(cat "$TMP/cs-par/ar.err")
    assert_contains "CS-parity $name: headed-arm.sh reached its decision (cpuslice=$want)" "headed-arm: cpuslice=$([ "$want" = on ] && echo on || echo "off:$want")" "$ha_out"
    if [ "$want" = on ]; then
        assert_contains "CS-parity $name: arm-resume.sh renders the wrapper prefix" "$CS_BASH -p " "$ar_out"
        assert_not_contains "CS-parity $name: arm-resume.sh writes no WARN" "CPU slice NOT applied" "$ar_err"
    else
        assert_contains "CS-parity $name: arm-resume.sh reached its decision (WARN reason $want)" "($want) - launching unthrottled" "$ar_err"
        assert_not_contains "CS-parity $name: arm-resume.sh renders no wrapper" "fleet-slice-exec.sh" "$ar_out"
    fi
done

echo "---"
if [ "$FAILED" -gt 0 ]; then
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "PASS all cases"
exit 0

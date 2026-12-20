#!/usr/bin/env bash
# Promise: arm-resume refuses a design-leg doc whose key is at next=closure, and resumes a build-leg doc over the same key.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

. "$(dirname "$ARM")/../lib/prim.sh"
TMP=$(tmpdir) || {
    echo "ERR test-arm-resume-closure: mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$TMP"' EXIT
. "$(dirname "$ARM")/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK 2>/dev/null || true
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-shield"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
mkdir -p "$ARM_RESUME_DOTENV_ROOT"
export HIMMEL_POLICY_FOLLOWS_HOME=1
POLICY_HOME="$TMP/policy-home"
mkdir -p "$POLICY_HOME/.himmel"
export HOME="$POLICY_HOME"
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

run_arm() {
    SCHTASKS_CMD="$SCHED_STUB/schtasks" PATH="$SCHED_STUB:$PATH" bash "$ARM" "$@"
}

KEY=WIDGET-9711
SPECS="$TMP/specs"
ROUTE="$(dirname "$ARM")/../telegram/chief-route.ts"
mkdir -p "$SPECS/designs" "$SPECS/plans"
printf -- '---\ntickets: %s\n---\n# A\n' "$KEY" > "$SPECS/designs/$KEY-a.md"
printf -- '---\ntickets: %s\n---\n# P\n' "$KEY" > "$SPECS/plans/$KEY-a-plan.md"
for n in 1 2 3 4 5; do
    printf 'critic return\n- **M1** (major) still open\nSPEC FINDINGS 1\n' > "$SPECS/designs/$KEY-a.md.critic-spec-r$n.md"
    printf 'critic return\n- **M1** (major) still open\nPLAN FINDINGS 1\n' > "$SPECS/plans/$KEY-a-plan.md.critic-plan-r$n.md"
done
bun "$ROUTE" round-seed --all "$SPECS" >/dev/null || { echo "FAIL fixture ledger did not seed"; exit 1; }
status="$(bun "$ROUTE" round-status "$KEY" --specs "$SPECS" --json)"
case "$status" in
    *'"next":"closure"'*) echo "PASS fixture ledger reads next=closure through real round-status" ;;
    *) echo "FAIL fixture ledger is not at next=closure: $status"; FAILED=$((FAILED + 1)) ;;
esac

doc() {
    local name="$1" kind="$2" writes="$3"
    {
        printf -- '---\nresume_cwd: %s\n---\n' "$WORK_REPO"
        printf '# %s \xe2\x80\x94 a fixture \xe2\x80\x94 worker N1 (m, native), 2026-12-18\n\n' "$KEY"
        printf '> **Leg kind:** %s\n\n> **Writes:** %s\n' "$kind" "$writes"
    } > "$HANDOVER_DIR/$name"
    printf '%s' "$HANDOVER_DIR/$name"
}

D1=$(doc design.md design "$SPECS/designs/$KEY-a.md")
out=$(run_arm --time "$(future_time)" --handover "$D1" --dry-run 2>&1); rc=$?
assert_rc "c1: a design-leg doc at next=closure is refused" 27 "$rc"
assert_contains "c1: the refusal names the key and next=closure" "$KEY is at next=closure" "$out"

BUN_REAL="$(command -v bun)"
for st in edited signed; do
    mkdir -p "$TMP/bun-$st"
    cat > "$TMP/bun-$st/bun" <<EOF
#!/usr/bin/env bash
[ "\$2" = round-status ] && { printf '%s' '{"key":"x","next":"$st"}'; exit 0; }
exec "$BUN_REAL" "\$@"
EOF
    chmod +x "$TMP/bun-$st/bun"
    out=$(PATH="$TMP/bun-$st:$PATH" run_arm --time "$(future_time)" --handover "$D1" --dry-run 2>&1); rc=$?
    assert_rc "c1$st: a design-leg doc at next=$st is refused" 27 "$rc"
    assert_contains "c1$st: the refusal names next=$st" "$KEY is at next=$st" "$out"
done

mkdir -p "$TMP/bun-nonext"
cat > "$TMP/bun-nonext/bun" <<EOF
#!/usr/bin/env bash
[ "\$2" = round-status ] && { printf '%s' '{}'; exit 0; }
exec "$BUN_REAL" "\$@"
EOF
chmod +x "$TMP/bun-nonext/bun"
out=$(PATH="$TMP/bun-nonext:$PATH" run_arm --time "$(future_time)" --handover "$D1" --dry-run 2>&1); rc=$?
assert_rc "c1n: a round-status with no next is refused" 27 "$rc"
assert_contains "c1n: the refusal says no next" "printed no next" "$out"

mkdir -p "$TMP/bun-hang"
cat > "$TMP/bun-hang/bun" <<EOF
#!/usr/bin/env bash
[ "\$2" = round-status ] && exec sleep 20
exec "$BUN_REAL" "\$@"
EOF
chmod +x "$TMP/bun-hang/bun"
out=$(PY_ARMOR_TIMEOUT=3 PATH="$TMP/bun-hang:$PATH" run_arm --time "$(future_time)" --handover "$D1" --dry-run 2>&1); rc=$?
assert_rc "c1h: a hung round-status is cut off and refused" 27 "$rc"
assert_contains "c1h: the refusal says round-status failed" "round-status $KEY failed" "$out"

B1=$(doc build.md build "scripts/x/ $SPECS/designs/$KEY-a.md")
out=$(run_arm --time "$(future_time)" --handover "$B1" --dry-run 2>&1); rc=$?
assert_rc "c2: a build-leg doc over the same key resumes" 0 "$rc"
assert_not_contains "c2: no closure refusal" "next=closure" "$out"

D2=$(doc design-none.md design "none named")
out=$(run_arm --time "$(future_time)" --handover "$D2" --dry-run 2>&1); rc=$?
assert_rc "c3: a design-leg doc naming no spec resumes" 0 "$rc"

if [ "$FAILED" -gt 0 ]; then echo "---"; echo "FAIL $FAILED case(s)"; exit 1; fi
echo "---"; echo "PASS all cases"; exit 0

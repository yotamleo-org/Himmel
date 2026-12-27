#!/usr/bin/env bash
# test-arm-resume-queue-lock.sh -- regression test for the
# queue-lock + cross-machine arms-registry integration added to
# scripts/handover/arm-resume.sh (rc=7 / rc=8 refusals + overrides).
#
# Kept SEPARATE from the (already large) test-arm-resume.sh so this
# ticket's surface stays independently reviewable; both suites run
# against the same arm-resume.sh and share its stubbing conventions
# (PATH-stubbed schtasks/atq/at so no real scheduler job is ever
# created; a throwaway WORKSPACE_TRUST_CONFIG and SKILL_TELEMETRY_DIR
# so no operator state is touched).
#
# Usage: bash scripts/handover/test-arm-resume-queue-lock.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
QL="$SCRIPT_DIR/queue-lock.sh"
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/py-armor.sh"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export FLEET_CAP_OK=1

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
export HANDOVER_DIR

XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
export XDG_RUNTIME_DIR
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1

export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
unset QUEUE_LOCK_TAKEOVER QUEUE_LOCK_TTL_SECONDS ARM_DUP_OK 2>/dev/null || true
export ARM_TEMP_CWD_OK=1
export UNGUARDED_LAUNCH_OK=1
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export ARM_SPLIT_WORKER_OK=1
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export ARM_SHIPPED_OK=1
export ARM_TICKET_DUP_OK=1

future_time() { python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=30)).strftime("%H:%M"))'; }
HO="$HANDOVER_DIR/ACME-856-test/next-session-1.md"
mkdir -p "$(dirname "$HO")"
printf -- '---\nsession_kind: test\n---\n# ACME-856 test handover\n' > "$HO"
HO_KEY=$(_arm_registry_identity_path "$HO" "$HANDOVER_DIR")

FAILED=0
assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label -- expected rc=$expected, got rc=$actual"
        if [ -n "${out:-}" ]; then
            printf '%s\n' "$out" | sed 's/^/    | /' >&2
        fi
        FAILED=$((FAILED + 1))
    fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label -- output missing: $needle"
           printf '%s\n' "$haystack" | head -8 | sed 's/^/    got: /'
           FAILED=$((FAILED + 1)) ;;
    esac
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label -- output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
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
cat > "$SCHED_STUB/atq" <<EOF
#!/usr/bin/env bash
d="$TMP/sched-stub.atdir"; [ -d "\$d" ] || exit 0
for f in "\$d"/job-*; do
    [ -f "\$f" ] || continue
    printf '%s\\tThu Jun 11 09:00:00 2026 a user\\n' "\${f##*/job-}"
done
exit 0
EOF
cat > "$SCHED_STUB/at" <<EOF
#!/usr/bin/env bash
d="$TMP/sched-stub.atdir"; mkdir -p "\$d"
case "\${1:-}" in
    -c) cat "\$d/job-\${2:-}" 2>/dev/null; exit 0 ;;
    -t)
        n=\$(cat "\$d/.counter" 2>/dev/null || echo 0); n=\$((n + 1))
        printf '%s' "\$n" > "\$d/.counter"
        cat > "\$d/job-\$n"
        exit 0 ;;
    *) cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
cat > "$SCHED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat > "$SCHED_STUB/reg" <<'EOF'
#!/usr/bin/env bash
echo "HKEY_CURRENT_USER\\Control Panel\\International"
echo "    sShortDate    REG_SZ    M/d/yyyy"
exit 0
EOF
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$SCHED_STUB/crontab" <<EOF
#!/usr/bin/env bash
store="$TMP/sched-stub.crontab"
case "\${1:-}" in
    -l) [ -s "\$store" ] && { cat "\$store"; exit 0; }; exit 1 ;;
    -)  sed 's/^[0-9][0-9]* [0-9][0-9]* /00 09 /' > "\$store" ;;
    *)  exit 0 ;;
esac
EOF
chmod +x "$SCHED_STUB/schtasks" "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/crontab" \
    "$SCHED_STUB/claude" "$SCHED_STUB/powershell" "$SCHED_STUB/reg"
export PATH="$SCHED_STUB:$PATH"

out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T1: no lock/registry, dry-run arm" 0 "$rc"

bash "$QL" acquire "$HO" "live-session" >/dev/null 2>&1
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T2: FRESH queue lock refuses arm" 7 "$rc"
assert_contains "T2: stderr names the live holder" "live-session" "$out"
assert_contains "T2: stderr names the override" "QUEUE_LOCK_TAKEOVER" "$out"

out=$(ARM_PROFILE=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T2b: FRESH queue lock still refuses arm (rc=7)" 7 "$rc"
assert_contains "T2b: PROFILE line present" "PROFILE arm-resume:" "$out"
assert_contains "T2b: PROFILE marks the aborted phase inflight" "queue-lock-probe=inflight" "$out"

out=$(QUEUE_LOCK_TAKEOVER=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T3: QUEUE_LOCK_TAKEOVER=1 overrides FRESH refusal" 0 "$rc"
assert_contains "T3: WARN present on override" "WARN arm-resume: queue lock is FRESH" "$out"

bash "$QL" release "$HO" "live-session" >/dev/null 2>&1
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T4: arm succeeds after release" 0 "$rc"

bash "$QL" acquire "$HO" "old-session" >/dev/null 2>&1
out=$(QUEUE_LOCK_TTL_SECONDS=0 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T5: STALE lock (TTL=0) does not block arming" 0 "$rc"
bash "$QL" release "$HO" "old-session" >/dev/null 2>&1

mkdir -p "$HANDOVER_DIR/.locks"
THIS_HOST=$(hostname 2>/dev/null || echo "${COMPUTERNAME:-${HOSTNAME:-unknown-host}}")
printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-same-host"}\n' \
    "$THIS_HOST" "$HO" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T6: same-host registry entry is not a cross-machine dup" 0 "$rc"

HO_ALT="$HANDOVER_DIR/ACME-856-test/../ACME-856-test/next-session-1.md"
printf '{"host":"other-host","handover":"%s","handover-key":"%s","ticket":"ACME-856","fire-at":"202601010000","task-name":"HIMMEL-Resume-other-host"}\n' \
    "$HO_ALT" "$HO_KEY" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T7: cross-host pending arm under another spelling refuses (rc=8)" 8 "$rc"
assert_contains "T7: stderr names the other host" "other-host" "$out"
assert_contains "T7: stderr names the override" "ARM_DUP_OK" "$out"

printf '{"host":"legacy-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-legacy-host"}\n' \
    "$HO_ALT" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T7b: legacy alternate-spelling record still refuses during migration" 8 "$rc"
assert_contains "T7b: refusal names the legacy host" "legacy-host" "$out"

HO7C="$HANDOVER_DIR/ACME-856-test/next-session-7c.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t7c handover\n' > "$HO7C"
HO7C_FALLBACK_KEY="absolute:$HO7C"
printf '{"host":"fallback-foreign-host","handover":"%s","handover-key":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t7c-scan"}\n' \
    "$HO7C" "$HO7C_FALLBACK_KEY" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO7C" --dry-run 2>&1)
rc=$?
assert_rc "T7c: current scan sees a pending old-library fallback-key record" 8 "$rc"
assert_contains "T7c: fallback-key scan names the foreign host" "fallback-foreign-host" "$out"

THIS_HOST=$(hostname 2>/dev/null || echo "${COMPUTERNAME:-${HOSTNAME:-unknown-host}}")
printf '{"host":"%s","handover":"%s","handover-key":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t7c-prune-old"}\n' \
    "$THIS_HOST" "$HO7C" "$HO7C_FALLBACK_KEY" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO7C" 2>&1)
rc=$?
assert_rc "T7c: current re-arm prunes an old-library fallback-key record" 0 "$rc"
HO7C_KEY=$(_arm_registry_identity_path "$HO7C" "$HANDOVER_DIR")
if ! grep -q 'HIMMEL-Resume-t7c-prune-old' "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -qF "\"handover-key\":\"$HO7C_KEY\"" "$HANDOVER_DIR/.locks/arms.jsonl" \
    && [ "$(wc -l < "$HANDOVER_DIR/.locks/arms.jsonl")" -eq 1 ]; then
    echo "PASS T7c: current prune replaced the fallback-key record exactly once"
else
    echo "FAIL T7c: current prune left or duplicated the fallback-key record ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi

printf '{"host":"%s","handover":"%s","handover-key":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t7c-consume-old"}\n' \
    "$THIS_HOST" "$HO7C" "$HO7C_FALLBACK_KEY" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$QL" acquire "$HO7C" "t7c-consumer" 2>&1)
rc=$?
assert_rc "T7c: current queue-lock acquire consumes a fallback-key record" 0 "$rc"
if [ ! -s "$HANDOVER_DIR/.locks/arms.jsonl" ]; then
    echo "PASS T7c: queue-lock consumption retired the fallback-key record"
else
    echo "FAIL T7c: queue-lock consumption left the fallback-key record ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
bash "$QL" release "$HO7C" "t7c-consumer" >/dev/null 2>&1
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

printf '{"host":"other-host","handover":"%s","handover-key":"%s","ticket":"ACME-856","fire-at":"202601010000","task-name":"HIMMEL-Resume-other-host"}\n' \
    "$HO_ALT" "$HO_KEY" > "$HANDOVER_DIR/.locks/arms.jsonl"

out=$(ARM_DUP_OK=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T8: ARM_DUP_OK=1 overrides cross-host refusal" 0 "$rc"
assert_contains "T8: WARN present on override" "WARN arm-resume: this handover already has a PENDING arm" "$out"

OTHER_HO="$HANDOVER_DIR/ACME-856-test/next-session-2.md"
: > "$OTHER_HO"
printf '{"host":"other-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-unrelated"}\n' \
    "$OTHER_HO" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T9: registry entry for a DIFFERENT handover is not a false-positive dup" 0 "$rc"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" 2>&1)
rc=$?
assert_rc "T10: stubbed real arm succeeds" 0 "$rc"
if [ -f "$HANDOVER_DIR/.locks/arms.jsonl" ] \
    && grep -q "\"handover\":\"$HO\"" "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -qF "\"handover-key\":\"$HO_KEY\"" "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -qF '"ticket":"ACME-856"' "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -q '"task-name":"HIMMEL-Resume-' "$HANDOVER_DIR/.locks/arms.jsonl"; then
    echo "PASS T10: arms.jsonl gained raw+canonical+ticket fields for this arm"
else
    echo "FAIL T10: arms.jsonl missing/malformed after a real arm ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null || echo MISSING))"
    FAILED=$((FAILED + 1))
fi
assert_not_contains "T10: dry-run banner absent on a real (non-dry-run) arm" "dry-run complete" "$out"

HO11="$HANDOVER_DIR/ACME-856-test/next-session-11.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t11 handover\n' > "$HO11"
printf '{"host":"rival-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-rival"}\n' \
    "$HO11" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(ARM_DUP_OK=1 bash "$ARM" --time "$(future_time)" --handover "$HO11" 2>&1)
rc=$?
assert_rc "T11: double-armed arm still succeeds (warning is advisory)" 0 "$rc"
assert_contains "T11: post-append DOUBLE-ARM warning fires" "DOUBLE-ARM DETECTED" "$out"
assert_contains "T11: warning names the rival host" "rival-host" "$out"
if grep -q "\"handover\":\"$HO11\"" "$HANDOVER_DIR/.locks/arms.jsonl" \
    && [ "$(grep -c "\"handover\":\"$HO11\"" "$HANDOVER_DIR/.locks/arms.jsonl")" -eq 2 ]; then
    echo "PASS T11: registry holds both hosts' records after the double-arm"
else
    echo "FAIL T11: registry does not hold both records ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null || echo MISSING))"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO12="$HANDOVER_DIR/ACME-856-test/next-session-12.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t12 handover\n' > "$HO12"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO12" 2>&1)
rc=$?
assert_rc "T12: clean single-host arm succeeds" 0 "$rc"
assert_not_contains "T12: no DOUBLE-ARM warning on a clean arm" "DOUBLE-ARM DETECTED" "$out"

FAKE="$TMP/no-ql"
mkdir -p "$FAKE/handover" "$FAKE/lib"
cp "$SCRIPT_DIR/arm-resume.sh" "$FAKE/handover/arm-resume.sh"
cp -R "$SCRIPT_DIR/../lanes" "$FAKE/lanes"
ln -s "$(cd "$SCRIPT_DIR/../guardrails" && pwd)" "$FAKE/guardrails"
ln -s "$(cd "$SCRIPT_DIR/../hooks" && pwd)" "$FAKE/hooks"
cp "$SCRIPT_DIR/../chokepoints.json" "$FAKE/chokepoints.json"
for lib in chief-context py-armor handover-path telemetry macos-app-resolve chokepoint-seam-guard claude-version prim fleet-launch prompt-target current-models; do
    cp "$SCRIPT_DIR/../lib/$lib.sh" "$FAKE/lib/$lib.sh"
done
cp "$SCRIPT_DIR/../lib/is-main.mjs" "$SCRIPT_DIR/../lib/supported-models.cjs" "$SCRIPT_DIR/../lib/judge-calibration.mjs" "$SCRIPT_DIR/../lib/policy-home.cjs" "$FAKE/lib/"
mkdir -p "$TMP/scripts/models"
cp "$SCRIPT_DIR/../models/prompt-targets.json" "$SCRIPT_DIR/../models/supported-models.json" "$TMP/scripts/models/"
HARD_LIBS=$(grep -E '^\. .*\.\./lib/[a-z-]+\.sh' "$SCRIPT_DIR/arm-resume.sh" \
    | grep -vE '\|\||2>/dev/null' | sed -E 's|.*\.\./lib/([a-z-]+\.sh).*|\1|')
if [ -z "$HARD_LIBS" ]; then
    echo "FAIL T13 fixture: found no hard-sourced lib in arm-resume.sh -- the derivation is vacuous"
    FAILED=$((FAILED + 1))
fi
for lib in $HARD_LIBS; do
    if [ ! -f "$FAKE/lib/$lib" ]; then
        echo "FAIL T13 fixture: arm-resume.sh hard-sources lib/$lib but the fake tree does not copy it -- add it to the copy loop above"
        FAILED=$((FAILED + 1))
    fi
done
HO13="$HANDOVER_DIR/ACME-856-test/next-session-13.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t13 handover\n' > "$HO13"
out=$(bash "$FAKE/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO13" --dry-run 2>&1)
rc=$?
assert_rc "T13: arm proceeds with queue-lock.sh missing" 0 "$rc"
assert_contains "T13: WARN names the missing queue-lock.sh" "queue-lock.sh not found" "$out"

mv "$FAKE/lib/fleet-launch.sh" "$FAKE/lib/fleet-launch.sh.off"
out=$(bash "$FAKE/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO13" --dry-run 2>&1)
rc=$?
mv "$FAKE/lib/fleet-launch.sh.off" "$FAKE/lib/fleet-launch.sh"
assert_rc "T13a: arm refuses with fleet-launch.sh missing" 22 "$rc"
assert_contains "T13a: ERR names the missing fleet-launch.sh" "cannot source" "$out"

rm -f "$FAKE/lib/handover-path.sh" "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$FAKE/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO13" --dry-run 2>&1)
rc=$?
assert_rc "T13b: arm proceeds with handover-path.sh absent" 0 "$rc"
assert_contains "T13b: dry-run reaches the completion banner" "dry-run complete" "$out"

PRE_1344_LIB="$SCRIPT_DIR/fixtures/handover-path-pre-identity-helpers.sh"
if cp "$PRE_1344_LIB" "$FAKE/lib/handover-path.sh" \
    && ! grep -q '^_arm_registry_identity_path()' "$FAKE/lib/handover-path.sh" \
    && ! grep -q '^_hp_arms_record_matches_path()' "$FAKE/lib/handover-path.sh"; then
    mkdir -p "$HANDOVER_DIR/.locks"
    printf '{"handover":"%s","state":"PENDING"}\n' "$HO13" > "$HANDOVER_DIR/.locks/arms.jsonl"
    out=$(bash "$FAKE/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO13" --dry-run 2>&1)
    rc=$?
    assert_rc "T13c: arm proceeds against a pre-1344 handover-path.sh" 0 "$rc"
    assert_contains "T13c: dry-run reaches the completion banner" "dry-run complete" "$out"
else
    echo "FAIL T13c: pre-1344 fixture missing or unexpectedly defines ACME-1344 helpers"
    FAILED=$((FAILED + 1))
fi
rm -f "$FAKE/lib/handover-path.sh" "$HANDOVER_DIR/.locks/arms.jsonl"

printf '#!/usr/bin/env bash\necho "stub queue-lock exploded" >&2\nexit 5\n' > "$FAKE/handover/queue-lock.sh"
out=$(bash "$FAKE/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO13" --dry-run 2>&1)
rc=$?
assert_rc "T14: arm proceeds despite a broken status probe" 0 "$rc"
assert_contains "T14: WARN reports the unexpected status rc" "queue-lock status failed (rc=5)" "$out"

HO15="$HANDOVER_DIR/ACME-856-test/next-session-15.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t15 handover\n' > "$HO15"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO15" 2>&1)
rc=$?
assert_rc "T15: first real arm succeeds" 0 "$rc"
HO15_ALT="$HANDOVER_DIR/ACME-856-test/../ACME-856-test/next-session-15.md"
: > "$TMP/sched-stub.tasks"
rm -rf "$TMP/sched-stub.atdir"
rm -f "$TMP/sched-stub.crontab"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO15_ALT" 2>&1)
rc=$?
assert_rc "T15: second real arm under another spelling succeeds" 0 "$rc"
HO15_KEY=$(_arm_registry_identity_path "$HO15" "$HANDOVER_DIR")
n=$(grep -cF "\"handover-key\":\"$HO15_KEY\"" "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null) || true
[ -n "$n" ] || n=0
if [ "$n" -eq 1 ]; then
    echo "PASS T15: canonical same-host re-arm leaves exactly one registry record (got $n)"
else
    echo "FAIL T15: expected exactly 1 canonical record after alternate-spelling re-arm, got $n ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO16="$HANDOVER_DIR/ACME-856-test/next-session-16.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t16 handover\n' > "$HO16"
printf '{"host":"other-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-fired","fired":"true"}\n' \
    "$HO16" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO16" --dry-run 2>&1)
rc=$?
assert_rc "T16: fired foreign-host record no longer blocks re-arm" 0 "$rc"
assert_not_contains "T16: no rc=8 PENDING-arm refusal for a fired record" "already has a PENDING arm" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO17="$HANDOVER_DIR/ACME-856-test/next-session-17b.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t17 handover\n' > "$HO17"
printf '{"host":"other-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-still-live"}\n' \
    "$HO17" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO17" --dry-run 2>&1)
rc=$?
assert_rc "T17: still-live (unfired) foreign-host record still refuses rc=8" 8 "$rc"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO18="$HANDOVER_DIR/ACME-856-test/next-session-18.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t18 handover\n' > "$HO18"
{
    printf '{"host":"fired-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t18-fired","fired":"true"}\n' "$HO18"
    printf '{"host":"pending-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t18-pending"}\n' "$HO18"
} > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO18" --dry-run 2>&1)
rc=$?
assert_rc "T18: mixed registry still refuses on the PENDING record" 8 "$rc"
assert_contains "T18: refusal names the pending host" "pending-host" "$out"
assert_not_contains "T18: refusal does not list the fired host as a hit" "fired-host" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO19P="$HANDOVER_DIR/ACME-856-test/next-session-19.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t19 handover\n' > "$HO19P"
if command -v cygpath >/dev/null 2>&1; then
    HO19=$(cygpath -w "$HO19P")
else
    HO19="$HANDOVER_DIR/ACME-856-test/"'back\slash-19.md'
    printf -- '---\nsession_kind: test\n---\n# ACME-856 t19 handover\n' > "$HO19"
fi
HO19_ESC=$(printf '%s' "$HO19" | sed -e 's/\\/\\\\/g')
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO19" 2>&1)
rc=$?
assert_rc "T19: first arm with a backslash path succeeds" 0 "$rc"
: > "$TMP/sched-stub.tasks"
rm -rf "$TMP/sched-stub.atdir"
rm -f "$TMP/sched-stub.crontab"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO19" 2>&1)
rc=$?
assert_rc "T19: second arm (re-arm) with a backslash path succeeds" 0 "$rc"
n=$(grep -cF "\"handover\":\"$HO19_ESC\"" "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null || echo 0)
if [ "$n" -eq 1 ]; then
    echo "PASS T19: escaped-path prune matched -- exactly 1 record after 2 re-arms"
else
    echo "FAIL T19: expected 1 record for the backslash path, got $n ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HD20="$TMP/statedocs-t20/handovers"
mkdir -p "$HD20/ACME-856-test"
: > "$HD20/.locks"
HO20="$HD20/ACME-856-test/next-session-20.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t20 handover\n' > "$HO20"
out=$(HANDOVER_DIR="$HD20" bash "$ARM" --time "$(future_time)" --handover "$HO20" 2>&1)
rc=$?
assert_rc "T20: arm still succeeds when the registry root is unwritable" 0 "$rc"
assert_contains "T20: WARN names the failed registry append" "failed to append the arms.jsonl registry record" "$out"

T21_BAD=""
t21_i=0
while [ "$t21_i" -lt 6 ]; do
    HOA="$HANDOVER_DIR/ACME-856-test/t21-arm-$t21_i.md"
    printf -- '---\nsession_kind: test\n---\n# ACME-856 t21 handover\n' > "$HOA"
    HOB="$HANDOVER_DIR/ACME-856-test/t21-acq-$t21_i.md"
    THIS_HOST=$(hostname 2>/dev/null || echo "${COMPUTERNAME:-${HOSTNAME:-unknown-host}}")
    printf '{"host":"%s","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t21-acq"}\n' \
        "$THIS_HOST" "$HOB" > "$HANDOVER_DIR/.locks/arms.jsonl"
    ( bash "$ARM" --time "$(future_time)" --handover "$HOA" >/dev/null 2>&1 ) &
    ( bash "$QL" acquire "$HOB" "t21-acq-$t21_i" >/dev/null 2>&1 ) &
    wait
    if ! grep -qF "\"handover\":\"$HOA\"" "$HANDOVER_DIR/.locks/arms.jsonl" \
        || grep -q 'HIMMEL-Resume-t21-acq' "$HANDOVER_DIR/.locks/arms.jsonl" \
        || [ "$(wc -l < "$HANDOVER_DIR/.locks/arms.jsonl")" -ne 1 ]; then
        T21_BAD="round $t21_i: $(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null)"
        break
    fi
    t21_i=$((t21_i + 1))
done
if [ -z "$T21_BAD" ]; then
    echo "PASS T21: no lost update across 6 arm-vs-acquire race rounds"
else
    echo "FAIL T21: cross-script race lost an update ($T21_BAD)"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

HO22="$HANDOVER_DIR/ACME-856-test/next-session-22b.md"
printf -- '---\nsession_kind: test\n---\n# ACME-856 t22 handover\n' > "$HO22"
{
    printf '{"host":"other-host","handover":"%s","fire-at":"202601010000","task-name":"HIMMEL-Resume-t22-legacy-fired","fired":"true"}\n' "$HO22"
    printf '{"host":"other-host","handover":"t22-unrelated.md","fire-at":"202601010000","task-name":"HIMMEL-Resume-t22-pending-bystander"}\n'
} > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO22" 2>&1)
rc=$?
assert_rc "T22: real arm succeeds over a legacy fired record" 0 "$rc"
if ! grep -q 'HIMMEL-Resume-t22-legacy-fired' "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -q 'HIMMEL-Resume-t22-pending-bystander' "$HANDOVER_DIR/.locks/arms.jsonl" \
    && grep -qF "\"handover\":\"$HO22\"" "$HANDOVER_DIR/.locks/arms.jsonl"; then
    echo "PASS T22: legacy fired line pruned; pending bystander + new record survive"
else
    echo "FAIL T22: retention GC wrong ($(cat "$HANDOVER_DIR/.locks/arms.jsonl" 2>/dev/null))"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo "---"
echo "FAILED=$FAILED"
[ "$FAILED" -eq 0 ]

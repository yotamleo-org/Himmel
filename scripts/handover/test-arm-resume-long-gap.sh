#!/usr/bin/env bash
# long-gap guard twin for scripts/handover/arm-resume.sh.
#
# arm-resume now REFUSES (rc=9) an explicit --time HH:MM more than 60 min out
# unless --long-gap sanctions the park (the ALWAYS-CONTINUE directive: an
# orchestrator worker arms <=30-60 min out while work remains). This twin covers
# the gap arithmetic (incl. the midnight wrap), the refusal path, the
# --long-gap pass-through, the <=60 min silent path, the ARM_RESUME_SAFETY_ARM=1
# safety-arm exemption (auto-arm-on-cap.sh's stale-cache escalation + spawn-glm
# cap-respawn arm at a multi-hour cap reset and cannot pass --long-gap;
# --dedup-any alone does NOT exempt — LG5b), the raw-seconds gap floor (LG7),
# and the long_gap audit field.
#
# Kept SEPARATE from the (large) test-arm-resume.sh, same rationale as the
# identity/proxy/queue-lock twins. Uses --dry-run throughout so no real
# scheduler jobs are created, EXCEPT the audit-field cases (LG6a/LG6b) which
# need a real (stubbed) arm so the telemetry "armed" record is emitted.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume-long-gap.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
. "$(dirname "$ARM")/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
export FLEET_CAP_OK=1

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export UNGUARDED_LAUNCH_OK=1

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

make_handover() {
    local cwd_val="${1:-}"
    local path="$HANDOVER_DIR/handover-$RANDOM.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        [ -n "$cwd_val" ] && printf 'resume_cwd: %s\n' "$cwd_val"
        printf -- '---\n'
        printf '# Test handover\n'
    } > "$path"
    printf '%s' "$path"
}

write_crontab_stub() {
    cat > "$1/crontab" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    -l) [ -s "$2" ] && { cat "$2"; exit 0; }; exit 1 ;;
    -)  cat > /dev/null ;;
esac
exit 0
EOF
    chmod +x "$1/crontab"
}

write_stateful_crontab_stub() {
    cat > "$1/crontab" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    -l) [ -s "$2" ] && { cat "$2"; exit 0; }; exit 1 ;;
    -)  cat > "$2"; exit 0 ;;
esac
exit 0
EOF
    chmod +x "$1/crontab"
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
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
write_crontab_stub "$SCHED_STUB" "$TMP/sched-stub.crontab"
chmod +x "$SCHED_STUB/schtasks" "$SCHED_STUB/atq" "$SCHED_STUB/at" "$SCHED_STUB/claude" "$SCHED_STUB/powershell"

ARMED_STUB="$TMP/armed-stub"
mkdir -p "$ARMED_STUB"
cat > "$ARMED_STUB/schtasks" <<EOF
#!/usr/bin/env bash
db="$TMP/armed-stub.tasks"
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
cat > "$ARMED_STUB/atq" <<EOF
#!/usr/bin/env bash
d="$TMP/armed-stub.atdir"; [ -d "\$d" ] || exit 0
for f in "\$d"/job-*; do
    [ -f "\$f" ] || continue
    printf '%s\\tThu Jun 11 09:00:00 2026 a user\\n' "\${f##*/job-}"
done
exit 0
EOF
cat > "$ARMED_STUB/at" <<EOF
#!/usr/bin/env bash
d="$TMP/armed-stub.atdir"; mkdir -p "\$d"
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
cat > "$ARMED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$ARMED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
write_stateful_crontab_stub "$ARMED_STUB" "$TMP/armed-stub.crontab"
chmod +x "$ARMED_STUB/schtasks" "$ARMED_STUB/atq" "$ARMED_STUB/at" "$ARMED_STUB/claude" "$ARMED_STUB/powershell"

FAR_HHMM=$(python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(hours=3)).strftime("%H:%M"))')
near_hhmm() { python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=20)).strftime("%H:%M"))'; }

lg4_wrap_hhmm() {
    python3 - "$1" <<'PY'
import datetime
import sys

now = datetime.datetime.fromtimestamp(int(sys.argv[1])).astimezone()
if now.hour == 0 and now.minute == 0:
    print("exact local midnight has no earlier same-day HH:MM", file=sys.stderr)
    raise SystemExit(10)

candidate = now - datetime.timedelta(minutes=10)
if candidate.date() != now.date():
    candidate = now.replace(hour=0, minute=0, second=0, microsecond=0)
print(candidate.strftime("%H:%M"))
PY
}

lg4_fixture_epochs() {
    python3 - "$1" "$2" "$3" <<'PY'
import datetime
import sys

year, month, day = (int(x) for x in sys.argv[1:4])
anchor = datetime.datetime(year, month, day)
print(
    int(anchor.replace(hour=0, minute=5, second=0, microsecond=0).timestamp()),
    int(anchor.replace(hour=12, minute=34, second=0, microsecond=0).timestamp()),
    int(anchor.replace(hour=0, minute=0, second=0, microsecond=0).timestamp()),
    int(anchor.replace(hour=2, minute=30, second=0, microsecond=0).timestamp()),
)
PY
}
read -r _lg4_0005_epoch _lg4_1234_epoch _lg4_0000_epoch _lg4_0230_epoch < <(lg4_fixture_epochs "$(date +%Y)" 6 15)
_lg4_0005_roundtrip=$(python3 -c "import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_lg4_0005_epoch")
if [ "$_lg4_0005_roundtrip" = "00:05" ]; then
    echo "PASS LG4 fixture epoch round-trips to the intended 00:05 (no DST gap/fold drift)"
else
    echo "FAIL LG4 fixture epoch round-trips to $_lg4_0005_roundtrip, not 00:05 -- fixture date may sit inside a DST gap/fold"
    FAILED=$((FAILED + 1))
fi
_lg4_0005_anchor=$(python3 -c "import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%m-%d'))" "$_lg4_0005_epoch")
if [ "$_lg4_0005_anchor" = "06-15" ]; then
    echo "PASS LG4 fixture anchor resolves to June 15, independent of the DST replay"
else
    echo "FAIL LG4 fixture anchor resolved to $_lg4_0005_anchor, not 06-15 -- the real-fixture call site no longer pins June 15"
    FAILED=$((FAILED + 1))
fi
if _lg4_dst_tzdata_missing=$(TZ=Europe/Berlin python3 -c '
import datetime
import sys

try:
    from zoneinfo import ZoneInfo
    ZoneInfo("Europe/Berlin")
except Exception as e:
    print(e)
    sys.exit(1)

probe = datetime.datetime.fromtimestamp(0).strftime("%H:%M")
if probe != "01:00":
    print(f"TZ=Europe/Berlin not honored by this Python/OS (epoch 0 -> {probe}, expected 01:00)")
    sys.exit(1)
' 2>&1); then
    read -r _lg4_dst_year _lg4_dst_month _lg4_dst_day < <(python3 -c '
import datetime
year = datetime.date.today().year
d = datetime.date(year, 3, 31)
while d.weekday() != 6:
    d -= datetime.timedelta(days=1)
print(d.year, d.month, d.day)
')
    read -r _lg4_dst_0005_epoch _lg4_dst_1234_epoch _lg4_dst_0000_epoch _lg4_dst_0230_epoch < <(TZ=Europe/Berlin lg4_fixture_epochs "$_lg4_dst_year" "$_lg4_dst_month" "$_lg4_dst_day")
    _lg4_dst_0005_roundtrip=$(TZ=Europe/Berlin python3 -c "import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_lg4_dst_0005_epoch")
    if [ "$_lg4_dst_0005_roundtrip" = "00:05" ]; then
        echo "PASS LG4 DST transition-day fixture epoch (00:05) round-trips cleanly outside the gap"
    else
        echo "FAIL LG4 DST transition-day fixture epoch (00:05) round-tripped to $_lg4_dst_0005_roundtrip, not 00:05"
        FAILED=$((FAILED + 1))
    fi
    _lg4_dst_1234_roundtrip=$(TZ=Europe/Berlin python3 -c "import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_lg4_dst_1234_epoch")
    if [ "$_lg4_dst_1234_roundtrip" = "12:34" ]; then
        echo "PASS LG4 DST transition-day fixture epoch (12:34) round-trips cleanly outside the gap"
    else
        echo "FAIL LG4 DST transition-day fixture epoch (12:34) round-tripped to $_lg4_dst_1234_roundtrip, not 12:34"
        FAILED=$((FAILED + 1))
    fi
    if ! _lg4_dst_0230_roundtrip=$(TZ=Europe/Berlin python3 -c "import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_lg4_dst_0230_epoch"); then
        echo "FAIL LG4 DST transition-day guard: round-trip conversion command failed for local 02:30"
        FAILED=$((FAILED + 1))
    elif [ "$_lg4_dst_0230_roundtrip" != "02:30" ]; then
        echo "PASS LG4 DST transition-day guard fires: local 02:30 (inside the spring-forward gap) round-trips to $_lg4_dst_0230_roundtrip, not 02:30 -- a reintroduced today-based fixture landing here would be caught deterministically"
    else
        echo "FAIL LG4 DST transition-day guard did not fire: local 02:30 round-tripped cleanly to 02:30 -- a reintroduced today-based fixture landing in this gap would silently pass"
        FAILED=$((FAILED + 1))
    fi
    unset _lg4_dst_year _lg4_dst_month _lg4_dst_day _lg4_dst_0005_epoch _lg4_dst_1234_epoch _lg4_dst_0000_epoch _lg4_dst_0230_epoch _lg4_dst_0005_roundtrip _lg4_dst_1234_roundtrip _lg4_dst_0230_roundtrip
else
    echo "SKIP LG4 DST transition-day guard: Europe/Berlin tzdata unavailable ($_lg4_dst_tzdata_missing)"
fi
unset _lg4_dst_tzdata_missing
_lg4_0005_hhmm=$(lg4_wrap_hhmm "$_lg4_0005_epoch")
if [ "$_lg4_0005_hhmm" = "00:00" ]; then
    echo "PASS LG4 fixture local 00:05 stays inside today (00:00)"
else
    echo "FAIL LG4 fixture local 00:05 expected 00:00, got $_lg4_0005_hhmm"
    FAILED=$((FAILED + 1))
fi
_lg4_0005_rolled=$(python3 - "$_lg4_0005_epoch" "$_lg4_0005_hhmm" <<'PY'
import datetime
import sys

now = datetime.datetime.fromtimestamp(int(sys.argv[1])).astimezone()
hh, mm = (int(x) for x in sys.argv[2].split(":"))
candidate = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
print(1 if candidate <= now else 0)
PY
)
if [ "$_lg4_0005_rolled" = "1" ]; then
    echo "PASS LG4 fixture local 00:05 genuinely enters the rollover condition"
else
    echo "FAIL LG4 fixture local 00:05 did not enter the rollover condition"
    FAILED=$((FAILED + 1))
fi
_lg4_1234_hhmm=$(lg4_wrap_hhmm "$_lg4_1234_epoch")
if [ "$_lg4_1234_hhmm" = "12:24" ]; then
    echo "PASS LG4 fixture ordinary time preserves now-minus-10 (12:24)"
else
    echo "FAIL LG4 fixture ordinary time expected 12:24, got $_lg4_1234_hhmm"
    FAILED=$((FAILED + 1))
fi
_lg4_midnight_reason=$(lg4_wrap_hhmm "$_lg4_0000_epoch" 2>&1)
_lg4_midnight_rc=$?
assert_rc "LG4 fixture exact midnight signals skip" 10 "$_lg4_midnight_rc"
assert_contains "LG4 fixture exact midnight names the skip reason" "exact local midnight has no earlier same-day HH:MM" "$_lg4_midnight_reason"
unset _lg4_0005_epoch _lg4_1234_epoch _lg4_0000_epoch _lg4_0230_epoch _lg4_0005_roundtrip _lg4_0005_anchor _lg4_0005_hhmm _lg4_0005_rolled _lg4_1234_hhmm _lg4_midnight_reason _lg4_midnight_rc

compute_wrap_hhmm() {
    LG4_SKIP_REASON=
    WRAP_HHMM=$(lg4_wrap_hhmm "$(python3 -c 'import time; print(int(time.time()))')" 2>"$TMP/lg4-wrap-reason")
    local _rc=$?
    if [ "$_rc" -eq 10 ]; then
        LG4_SKIP_REASON=$(<"$TMP/lg4-wrap-reason")
    elif [ "$_rc" -ne 0 ]; then
        echo "FAIL LG4 fixture helper failed unexpectedly (rc=$_rc)"
        FAILED=$((FAILED + 1))
        LG4_SKIP_REASON="fixture helper failed unexpectedly"
    fi
}

HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "LG1 far HH:MM refused without --long-gap (rc 9)" 9 "$rc"
assert_contains "LG1 WARN asks if the queue is empty" "is the queue actually empty" "$out"
assert_contains "LG1 WARN cites the ALWAYS-CONTINUE directive" "ALWAYS-CONTINUE" "$out"
assert_contains "LG1 WARN names the --long-gap escape" "--long-gap" "$out"
assert_contains "LG1 WARN reports the gap as NhMm out" "m out" "$out"
assert_contains "LG1 WARN names the requested time" "out ($FAR_HHMM)" "$out"

HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$(near_hhmm)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "LG2 near HH:MM proceeds silently (rc 0)" 0 "$rc"
assert_not_contains "LG2 no long-gap WARN on a near arm" "is the queue actually empty" "$out"
assert_not_contains "LG2 no rc-9 refusal text on a near arm" "rc=9" "$out"

HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "LG3 far HH:MM + --long-gap proceeds (rc 0)" 0 "$rc"
assert_not_contains "LG3 no refusal under --long-gap" "is the queue actually empty" "$out"
assert_not_contains "LG3 no rc-9 refusal text under --long-gap" "rc=9" "$out"

compute_wrap_hhmm
if [ -n "$LG4_SKIP_REASON" ]; then
    echo "SKIP LG4 — $LG4_SKIP_REASON"
else
    HO=$(make_handover "$WORK_REPO")
    out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$WRAP_HHMM" --handover "$HO" --dry-run 2>&1)
    rc=$?
    assert_rc "LG4 past-time wrap refused (positive gap, rc 9)" 9 "$rc"
    assert_contains "LG4 wrap refusal still cites the directive" "ALWAYS-CONTINUE" "$out"
    assert_contains "LG4 wrap refusal still asks if the queue is empty" "is the queue actually empty" "$out"
    assert_contains "LG4 wrap refusal names the rollover up front" "already past for today" "$out"
    case "$out" in
        *"already past for today"*"ALWAYS-CONTINUE directive says arm <=30-60 min while work remains"*)
            lg4_order="ROLLOVER-FIRST" ;;
        *) lg4_order="WARN-FIRST-OR-MISSING" ;;
    esac
    assert_contains "LG4 rollover context precedes the full ALWAYS-CONTINUE citation" "ROLLOVER-FIRST" "$lg4_order"
fi

HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB:$PATH" ARM_RESUME_SAFETY_ARM=1 bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "LG5 ARM_RESUME_SAFETY_ARM=1 far arm exempt from the guard (rc 0)" 0 "$rc"
assert_not_contains "LG5 no refusal on a safety-arm env" "is the queue actually empty" "$out"

HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "LG5b --dedup-any alone no longer bypasses the guard (rc 9)" 9 "$rc"
assert_contains "LG5b refusal still cites the directive" "ALWAYS-CONTINUE" "$out"

_now_sec=$(python3 -c 'import datetime; print(datetime.datetime.now().second)')
if [ "$_now_sec" -ge 55 ]; then
    sleep $((61 - _now_sec))
fi
HO=$(make_handover "$WORK_REPO")
EDGE_HHMM=$(python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=61)).strftime("%H:%M"))')
unset _now_sec
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$EDGE_HHMM" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "LG7 ~61 min out ([3601,3660]s) refused under raw-seconds floor (rc 9)" 9 "$rc"

HO=$(make_handover "$WORK_REPO")
TELE_LG6A="$TMP/tel-lg6a"
out=$(TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" SKILL_TELEMETRY_DIR="$TELE_LG6A" \
    bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --long-gap 2>&1)
rc=$?
assert_rc "LG6a far arm + --long-gap arms (rc 0)" 0 "$rc"
TLOG="$TELE_LG6A/skill-usage.jsonl"
if [ -f "$TLOG" ] && [ "$(wc -l < "$TLOG" | tr -d ' ')" = "1" ]; then
    echo "PASS LG6a exactly one telemetry record"
else
    echo "FAIL LG6a expected exactly one telemetry line ($TLOG)"
    FAILED=$((FAILED + 1))
fi
tline=$(tail -1 "$TLOG" 2>/dev/null || true)
assert_contains "LG6a record names the event" '"event":"armed"' "$tline"
assert_contains "LG6a record marks the explicit long-gap choice" '"long_gap":"1"' "$tline"

if declare -F near_hhmm >/dev/null 2>&1; then
    echo "PASS LG-fix near_hhmm is a function (recomputed per use, not captured once)"
else
    echo "FAIL LG-fix near_hhmm is not a function -- a captured NEAR_HHMM goes stale mid-run and LG6b fails rc=9 for a fixture reason"
    FAILED=$((FAILED + 1))
fi
_near_lead=$(python3 -c '
import datetime, sys
hh, mm = (int(x) for x in sys.argv[1].split(":"))
now = datetime.datetime.now().astimezone()
cand = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
if cand <= now:
    cand += datetime.timedelta(days=1)
print(int((cand - now).total_seconds()))
' "$(near_hhmm)")
if [ "$_near_lead" -ge 900 ] && [ "$_near_lead" -le 1200 ]; then
    echo "PASS LG-fix near_hhmm is still genuinely near this late in the run (${_near_lead}s out)"
else
    echo "FAIL LG-fix near_hhmm lead is ${_near_lead}s, outside the 900-1200s window -- LG2/LG6b are about to fail for a fixture reason, not a product one"
    FAILED=$((FAILED + 1))
fi

HO=$(make_handover "$WORK_REPO")
TELE_LG6B="$TMP/tel-lg6b"
out=$(TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" SKILL_TELEMETRY_DIR="$TELE_LG6B" \
    bash "$ARM" --time "$(near_hhmm)" --handover "$HO" 2>&1)
rc=$?
assert_rc "LG6b near arm arms (rc 0)" 0 "$rc"
TLOG="$TELE_LG6B/skill-usage.jsonl"
tline=$(tail -1 "$TLOG" 2>/dev/null || true)
assert_contains "LG6b record names the event" '"event":"armed"' "$tline"
assert_contains "LG6b near arm records long_gap=0" '"long_gap":"0"' "$tline"

HO=$(make_handover "$WORK_REPO")
case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    msys*|cygwin*|win32*|MINGW*) ;;
    *)
        printf '%d %d * * * true # HIMMEL-Other-Cadence\n' "$((10#${FAR_HHMM#*:}))" "$((10#${FAR_HHMM%:*}))" > "$TMP/sched-stub.crontab"
        out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --long-gap --dry-run 2>&1)
        rc=$?
        assert_rc "LG-hermetic stub crontab entry at the same minute refuses (rc 6)" 6 "$rc"
        rm -f "$TMP/sched-stub.crontab"
        ;;
esac
out=$(PATH="$SCHED_STUB:$PATH" bash "$ARM" --time "$FAR_HHMM" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "LG-hermetic control: same arm with the stub entry removed proceeds (rc 0)" 0 "$rc"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
if [ -n "$LG4_SKIP_REASON" ]; then
    echo "PASS all runnable cases (LG4 skipped)"
else
    echo "PASS all cases"
fi
exit 0

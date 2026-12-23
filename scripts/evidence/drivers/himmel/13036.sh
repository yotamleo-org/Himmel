#!/usr/bin/env bash
# evidence: a macOS resume runner whose crontab removal is refused launches once and not on the next fire, and the bank preflight shows why the usage probe failed
# verify: fix
# mutate: scripts/handover/arm-resume.sh::    if [ -e $q_fired ]; then::+2
# not-shown: a real macOS TCC refusal and a real cron daemon (https://support.apple.com/guide/mac-help/mchl07d5cdea/mac); crontab, claude and the usage producer are stubs here
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/handover/arm-resume.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${HOME:?}/ev-13036.XXXXXX")" || fail "no scratch directory" # prim-ok: must not be a temp path, arm-resume refuses one
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/handovers" || fail "fixture directories"

cat > "$w/bin/crontab" <<'STUB'
#!/bin/sh
case "$1" in
    -l) [ -s "$STUB_STORE" ] || exit 1; cat "$STUB_STORE" ;;
    -)  if [ -e "$STUB_DENY" ]; then cat >/dev/null; echo "crontab: Operation not permitted" >&2; exit 1; fi; cat > "$STUB_STORE" ;;
esac
STUB
cat > "$w/bin/claude" <<'STUB'
#!/bin/sh
if [ "$1" = "--version" ]; then echo "2.1.296 (Claude Code)"; exit 0; fi
echo launched >> "$STUB_RUNS"
STUB
printf '#!/bin/sh\nexit 0\n' > "$w/bin/atq"
chmod +x "$w/bin/crontab" "$w/bin/claude" "$w/bin/atq" || fail "fixture stubs"
repo="$w/repo"
mkdir -p "$repo/.claude" "$repo/scripts/hooks" || fail "fixture checkout"
{ cp "$tree/.claude/settings.json" "$repo/.claude/" && cp "$tree/scripts/hooks/wire-hook-bash.mjs" "$repo/scripts/hooks/" \
    && git init -q "$repo"; } || fail "fixture checkout"
printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n# fixture\n' "$repo" > "$w/handovers/handover.md"

export STUB_STORE="$w/cron" STUB_DENY="$w/deny" STUB_RUNS="$w/runs"
export ARM_RUNNER_DIR="$w/runners" ARM_RESUME_LOG_DIR="$w/logs" HIMMEL_CONFIG_DIR="$w/config"
export HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" CLAUDE_USAGE_CACHE="$w/bank.json" CADENCE_USAGE_CACHE="$w/bank.json"
export HEADED_ARM_CPUSLICE=off
: > "$STUB_STORE"; : > "$STUB_RUNS"

echo "1. arm a resume on macOS"
at="$(python3 -I -c 'import datetime; print((datetime.datetime.now() + datetime.timedelta(minutes=30)).strftime("%H:%M"))')"
env PATH="$w/bin:$PATH" OSTYPE=darwin23 ARM_TERMINAL_APP=none \
    bash "$tree/scripts/handover/arm-resume.sh" --time "$at" --handover "$w/handovers/handover.md" > "$w/arm.out" 2>&1 \
    || { grep -E '^(ERR|arm-resume)' "$w/arm.out" | cut -c1-70; fail "the arm was refused"; }
runner="$(find "$ARM_RUNNER_DIR" -name 'HIMMEL-Resume-*.sh' | head -n 1)"
[ -n "$runner" ] || fail "no runner was generated"

echo "2. two fires while crontab refuses the rewrite"
: > "$STUB_DENY"
for day in 1 2; do
    env PATH="$w/bin:$PATH" /bin/sh "$runner" > "$w/fire.out" 2>&1
    rc=$?
    echo "   fire $day: exit $rc, launches so far $(grep -c launched "$STUB_RUNS")"
done
[ "$rc" -eq 0 ] || fail "the refused second fire exited $rc, not 0"
[ "$(grep -c launched "$STUB_RUNS")" -eq 1 ] || fail "expected one launch over two fires, got $(grep -c launched "$STUB_RUNS")"

echo "3. a failed usage probe names its reason"
printf '%s\n' '#!/usr/bin/env bash' 'echo "WARN usage-cache-producer: usage fetch failed (claude-usage-probe: spawn failed: EPERM); keeping previous cache" >&2' > "$w/producer.sh"
CADENCE_USAGE_PRODUCER="$w/producer.sh" CADENCE_USAGE_LEDGER="$w/usage.jsonl" FLEET_PS_CMD=true \
    bash "$tree/scripts/lib/usage-preflight.sh" </dev/null >/dev/null 2>"$w/preflight.err"
grep 'usage fetch failed' "$w/preflight.err" || fail "the preflight dropped the probe's reason"
echo "EVIDENCE-CLAIM holds"

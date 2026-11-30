#!/usr/bin/env bash
# shellcheck disable=SC2015
# scripts/handover/chief/test-chief-next-seed.sh — `chief.sh next` hands over a
# large Live state, and a failing step names its command.
#
# 1: the Live-state readers took a large value through `printf | awk ... exit`; awk quit
#    at the first terminator, printf got SIGPIPE, pipefail failed the reader and set -e ended
#    `next` with no message. A 200 KB Live state must hand over and seed `workers:` verbatim.
# 2: a step that fails under set -e prints its line and command, no unbound-variable
#    line from the cleanup trap, and the half-written successor doc is removed.
#
# `next` runs against a temp handover root and a throwaway fixture repo (same shape as
# test-chief-handoff-roundtrip.sh).
#
# Platform guard: POSIX bash 3.2+; same scope as chief.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-next-seed.XXXXXX")" || { echo "test-chief-next-seed: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME CHIEF_CONTEXT

export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
export HANDOVER_REGISTRY="$tmp/no-registry-for-this-suite.json"
export BRIDGE_ROOT="$tmp/bridge"
export UNGUARDED_LAUNCH_OK=1
printf '#!/usr/bin/env bash\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$tmp/facts-bank.sh"
printf '#!/usr/bin/env bash\necho "#5 [DEMO-1] stub pr (feat/x)"\n' > "$tmp/facts-prs.sh"
export HANDOFF_FACTS_BANK="$tmp/facts-bank.sh" HANDOFF_FACTS_PRS="$tmp/facts-prs.sh"
printf '[]\n' > "$tmp/orphan-prs-none.json"
export ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-none.json" CHIEF_DUTY_SWEEP_PRS="$tmp/orphan-prs-none.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/must-resume-rows.sh"
mkdir -p "$tmp/no-mirror"
export CHIEF_MUST_RESUME_ROWS="$tmp/must-resume-rows.sh" NEXT_DISPATCH_MIRROR="$tmp/no-mirror" HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
printf '#!/usr/bin/env bash\necho "# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' > "$tmp/open-notes-none.sh"
printf '#!/usr/bin/env bash\necho "== STUB action-zero"\n' > "$tmp/az-stub.sh"
export HIMMEL_TEST_FIXTURE=1 CHIEF_OPEN_NOTES="$tmp/open-notes-none.sh" ACTION_ZERO_SCRIPT="$tmp/az-stub.sh"
export HIMMEL_RELEASE_STATE_DIR="$tmp/releases" HIMMEL_CONFIG_DIR="$tmp/config" TICKET_STATUS_STATE_DIR="$tmp/ticket-status-state"
mkdir -p "$HIMMEL_RELEASE_STATE_DIR"

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs"
git init -q "$fixture_repo"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
C="$fixture_repo/scripts/handover/chief/chief.sh"
root="$tmp/handovers"
mkdir -p "$root"
today="$(date +%F)"
datepin="$tmp/datepin"; mkdir -p "$datepin"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo %s; else exec %s "$@"; fi\n' "$today" "$(command -v date)" > "$datepin/date"; chmod +x "$datepin/date"
PATH="$datepin:$PATH"; export PATH
chief() { ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work" bash "$C" "$@" ); }
live_state() { awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$1"; }

# shellcheck disable=SC2016  # literal backticks, unexpanded on purpose
fixture_doc() {
    local bucket="$1" docA live notes
    chief new --bucket "$bucket" >/dev/null 2>&1
    docA="$root/tester/$bucket/DEMO-nextleg-${today}A-chief.md"
    notes="$(awk 'BEGIN { for (i = 1; i <= 2000; i++) printf "note-%d: %0100d\n", i, i }')"
    live='workers: `N1:AP-N1-aaaa1111:lock-one:111`
queue: HIMMEL-1 HELD wake=pr:1 resume=/fixture/one.md
last GO: 3101:0123456789abcdef0123456789abcdef01234567
acked: esc-17
'"$notes"
    printf '%s\n' "$live" > "$tmp/live-$bucket.txt"
    awk -v lf="$tmp/live-$bucket.txt" '
        $0 == "## Live state" { f = 1; print; next }
        f && /^workers:/ { while ((getline l < lf) > 0) print l; skip = 1; next }
        skip && /^## / { skip = 0; f = 0 }
        skip { next }
        { print }' "$docA" > "$docA.new" && mv "$docA.new" "$docA"
    printf '%s' "$docA"
}

docA="$(fixture_doc big)"
check "1 the fixture Live state is over 200 KB" "$([ "$(live_state "$docA" | wc -c)" -gt 200000 ] && echo yes)" "yes"
rc=0
chief next --bucket big --doc "$docA" >"$tmp/big.out" 2>"$tmp/big.err" || rc=$?
check "1 next completes against a 200 KB Live state" "$rc" "0"
docB="$root/tester/big/DEMO-nextleg-${today}B-chief.md"
# shellcheck disable=SC2016  # literal backticks, unexpanded on purpose
want_workers='workers: `N1:AP-N1-aaaa1111:lock-one:111`'
check "1 the successor seeds workers: verbatim" "$(live_state "$docB" 2>/dev/null | grep -Fxc "$want_workers")" "1"
check "1 the successor seeds last GO: verbatim" "$(live_state "$docB" 2>/dev/null | grep -Fxc 'last GO: 3101:0123456789abcdef0123456789abcdef01234567')" "1"
check "1 a clean run prints no failed-step line" "$(grep -c 'chief.sh: failed at' "$tmp/big.err")" "0"

docA="$(fixture_doc forced)"
mkdir -p "$tmp/bin"
real_awk="$(command -v awk)"
printf '#!/bin/sh\ncase "$*" in *"index("*"k) == 1 { f = 1"*) : > %s; exit 1 ;; esac\nexec %s "$@"\n' "$tmp/stub-hit" "$real_awk" > "$tmp/bin/awk"; chmod +x "$tmp/bin/awk"
rc=0
PATH="$tmp/bin:$PATH" chief next --bucket forced --doc "$docA" >"$tmp/forced.out" 2>"$tmp/forced.err" || rc=$?
check "2 a failing step ends next non-zero" "$([ "$rc" -ne 0 ] && echo yes)" "yes"
check "2 the failure names its line and command" "$(grep -c 'chief.sh: failed at line [0-9]* (exit 1): .*seeded_live_field' "$tmp/forced.err")" "1"
check "2 the stub awk was the failing command" "$([ -e "$tmp/stub-hit" ] && echo yes)" "yes"
check "2 no unbound-variable line" "$(grep -c 'unbound variable' "$tmp/forced.err")" "0"
leftover=0
for _f in "$root/tester/forced"/*B-chief*; do [ ! -e "$_f" ] || leftover=$((leftover + 1)); done
check "2 the half-written successor doc is removed" "$leftover" "0"

echo
[ "$fails" -eq 0 ] && echo "test-chief-next-seed: all rows ok" || { echo "test-chief-next-seed: $fails FAILED"; exit 1; }

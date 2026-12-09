#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034
# git-env-ok: every git call here runs in a scratch fixture repo under this suite's own temp dir, as test-*.sh suites do
KP=HIMMEL

unset HIMMEL_BUS_NAME
unset CHIEF_CONTEXT
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
QL="$REPO_REAL/scripts/handover/queue-lock.sh"
# shellcheck source=../../lib/permission-test.sh
. "$HERE/../../lib/permission-test.sh"
# shellcheck source=../../lib/host-caps.sh
. "$HERE/../../lib/host-caps.sh"
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
HOST_SYMLINKS_REAL=0; host_symlinks_real && HOST_SYMLINKS_REAL=1
HOST_MODES_STICK=0; host_modes_stick && HOST_MODES_STICK=1

# shellcheck source=../../lib/himmel-tmp.sh
. "$HERE/../../lib/himmel-tmp.sh"
tmp="$(himmel_tmp_mkdir chief-test)" || { echo "test-chief: himmel_tmp_mkdir failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY

export HIMMEL_CONFIG_DIR="$tmp/config" HIMMEL_RELEASE_STATE_DIR="$tmp/releases"
unset HEADED_ARM_REPO
export UNGUARDED_LAUNCH_OK=1

export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
unset CLAUDE_CODE_SESSION_ID

export HANDOVER_REGISTRY="$tmp/no-registry-for-this-suite.json"

export BRIDGE_ROOT="$tmp/bridge"

printf '#!/usr/bin/env bash\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$tmp/facts-bank.sh"
printf '#!/usr/bin/env bash\necho "#5 [DEMO-1] stub pr (feat/x)"\n' > "$tmp/facts-prs.sh"
export HANDOFF_FACTS_BANK="$tmp/facts-bank.sh" HANDOFF_FACTS_PRS="$tmp/facts-prs.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/must-resume-rows.sh"
mkdir -p "$tmp/no-mirror"
export CHIEF_MUST_RESUME_ROWS="$tmp/must-resume-rows.sh" NEXT_DISPATCH_MIRROR="$tmp/no-mirror" HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
printf '[]\n' > "$tmp/orphan-prs-none.json"
export CHIEF_ORPHAN_SCAN="$tmp/no-orphan-scan" ORPHAN_PR_CHECK_PRS="$tmp/orphan-prs-none.json" CHIEF_DUTY_SWEEP_PRS="$tmp/orphan-prs-none.json" TICKET_STATUS_STATE_DIR="$tmp/ticket-status-state"
printf '#!/usr/bin/env bash\necho "# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' > "$tmp/open-notes-none.sh"
export HIMMEL_TEST_FIXTURE=1 CHIEF_OPEN_NOTES="$tmp/open-notes-none.sh"
printf '#!/usr/bin/env bash\necho "== STUB action-zero"\n' > "$tmp/az-stub.sh"
export ACTION_ZERO_SCRIPT="$tmp/az-stub.sh"

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

stub_doc() { printf '%s\n' "$1" '' '## Current direction' '' 'In work: the fixture.'; }

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo"
git init -q "$fixture_repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
C="$fixture_repo/scripts/handover/chief/chief.sh"
mkdir -p "$fixture_repo/marketplace/plugins/himmel-bus/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture_repo/marketplace/plugins/himmel-bus/bin/bus"
chmod +x "$fixture_repo/marketplace/plugins/himmel-bus/bin/bus"

root="$tmp/handovers"
mkdir -p "$root"
today="$(date +%F)"

root_digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1 | cut -c1-8
    else
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1 | cut -c1-8
    fi
}
root_digest="$(root_digest_of "$root")"

chief_root() {
    local r="$1"; shift
    ( cd "$fixture_repo" && HANDOVER_DIR="$r" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/defaultwork" bash "$C" "$@" )
}

chief() { chief_root "$root" "$@"; }


datepin="$tmp/datepin"; mkdir -p "$datepin"
printf '#!/bin/sh\nif [ "$*" = "+%%F" ]; then echo %s; else exec %s "$@"; fi\n' "$today" "$(command -v date)" > "$datepin/date"; chmod +x "$datepin/date"
PATH="$datepin:$PATH"; export PATH

token_of() {
    local t
    t="$(printf '%s\n' "$1" | sed -n 's/^release-token: //p')"
    t="${t#\`}"
    t="${t%\`}"
    printf '%s' "$t"
}

BANNED='over''lord|yotam''leo|lu''na|cachy''os'
COLLECTION_FLAG_SED='s/(^| )-c lu''na( |$)/\1\2/g'
leak_scan() {
    sed -E "$COLLECTION_FLAG_SED" "$@" 2>/dev/null | grep -iE "$BANNED"
}

contains() { case "$1" in *"$2"*) echo "ok - $3" ;; *) echo "FAIL - $3: [$1] lacks [$2]"; fails=$((fails+1)) ;; esac; }

dir91='Chain order: 0 CI blocker, then 1 audit tickets. In work: N3296. Waits on the operator: the v1.1.3 tag.'
run91() { rc91=0; out91="$(chief next --bucket "$1" --doc "$root/tester/$1/DEMO-nextleg-${today}B-chief.md" 2>&1)" || rc91=$?; }
mkq() {
    mkdir -p "$root/tester/$1"
    printf '# B — CHIEF — successor to none (fill signal 70 %%)\n\n## Live state\nqueue: %s\ndecisions: (46) other ruling\n\n## Current direction\n\n%s\n\n## Results\n' "$2" "$dir91" > "$root/tester/$1/DEMO-nextleg-${today}B-chief.md"
}
q_new='(ZB 08:1xZ; MERGED this shift none) | 5101 alpha bravo HELD until 9001 | 5102 READY charlie'

#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_REAL="$(cd "$HERE/../../.." && pwd)"
. "$REPO_REAL/scripts/lib/himmel-tmp.sh"
tmp="$(himmel_tmp_mkdir chief-short)" || { echo "test-chief-short: himmel_tmp_mkdir failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME CHIEF_CONTEXT
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
export HANDOVER_REGISTRY="$tmp/no-registry.json"
export BRIDGE_ROOT="$tmp/bridge"
export HIMMEL_CONFIG_DIR="$tmp/config"
export HIMMEL_RELEASE_STATE_DIR="$tmp/releases"
export UNGUARDED_LAUNCH_OK=1

fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: [$2]!=[$3]"
        fails=$((fails + 1))
    fi
}

fixture_repo="$tmp/repo"
mkdir -p "$fixture_repo/scripts" "$fixture_repo/docs" "$tmp/releases"
git init -q "$fixture_repo"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$fixture_repo/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$fixture_repo/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$fixture_repo/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$fixture_repo/docs/${_e##*/}" ;;
    esac
done
rm -rf "$fixture_repo/scripts/handover/chief-kit"

C="$fixture_repo/scripts/handover/chief/chief.sh"
QL="$fixture_repo/scripts/handover/queue-lock.sh"
root="$tmp/handovers"
mkdir -p "$root"
today="$(date +%F)"

chief() {
    ( cd "$fixture_repo" && HANDOVER_DIR="$root" USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR="$tmp/work" bash "$C" "$@" )
}

token_of() {
    printf '%s\n' "$1" | sed -n 's/^release-token: //p' | tr -d '\140'
}

out_new="$(chief new --bucket demo 2>&1)"
rc_new=$?
check "1 new succeeds without chief-kit" "$rc_new" "0"
docA="$(printf '%s\n' "$out_new" | sed -n 's/^doc: //p')"
tokA="$(token_of "$out_new")"
check "1 new writes handover page" "$([ -f "$docA" ] && echo yes)" "yes"
check "1 new prints release-token" "$([ -n "$tokA" ] && echo yes)" "yes"
check "1 new prints launch line" "$(printf '%s\n' "$out_new" | grep -c '^launch: ')" "1"
check "1 template has no unresolved placeholders" "$(grep -c '{{' "$docA")" "0"
check "1 template names no chief-kit ceremony" "$(grep -cE 'chief-kit/|action-zero\.sh|chief-wait\.sh|append-results\.sh|worker-token\.sh|owe\.sh|merge-go\.md' "$docA")" "0"

rc_dup=0
out_dup="$(chief start "$docA" 2>&1)" || rc_dup=$?
check "2 second start on the same held page is refused" "$([ "$rc_dup" -ne 0 ] && echo refused || echo allowed)" "refused"
check "2 refused second start names the held queue lock" "$(printf '%s\n' "$out_dup" | grep -c 'queue lock is already held')" "1"
check "2 refused second start prints no launch line" "$(printf '%s\n' "$out_dup" | grep -c '^launch: ')" "0"

rc_dup_flag=0
out_dup_flag="$(chief start --doc "$docA" 2>&1)" || rc_dup_flag=$?
check "2b second start via --doc on the same held page is also refused" "$([ "$rc_dup_flag" -ne 0 ] && echo refused || echo allowed)" "refused"
check "2b refused --doc start names the held queue lock" "$(printf '%s\n' "$out_dup_flag" | grep -c 'queue lock is already held')" "1"
check "2b refused --doc start prints no launch line" "$(printf '%s\n' "$out_dup_flag" | grep -c '^launch: ')" "0"

HANDOVER_DIR="$root" bash "$QL" release "$docA" "$tokA" >/dev/null 2>&1

rc_dry=0
out_dry="$(chief start "$docA" --dry-run 2>&1)" || rc_dry=$?
check "3 start --dry-run succeeds" "$rc_dry" "0"
check "3 start --dry-run prints would-launch" "$(printf '%s\n' "$out_dry" | grep -c '^would-launch: ')" "1"
rc_st_dry=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_st_dry=$?
check "3 start --dry-run leaves lock free" "$rc_st_dry" "0"

rc_start=0
out_start="$(chief start "$docA" 2>&1)" || rc_start=$?
check "4 start succeeds once lock is free" "$rc_start" "0"
tokStart="$(token_of "$out_start")"
check "4 start acquires queue lock and prints release-token" "$([ -n "$tokStart" ] && echo yes)" "yes"
check "4 start prints handover-dir" "$(printf '%s\n' "$out_start" | grep -cFx "handover-dir: $(dirname "$docA")")" "1"
check "4 start prints launch line naming the page" "$(printf '%s\n' "$out_start" | grep -c "^launch: .*load $docA and continue")" "1"
rc_st_held=0
HANDOVER_DIR="$root" bash "$QL" status "$docA" >/dev/null 2>&1 || rc_st_held=$?
check "4 lock is held after start" "$rc_st_held" "11"

rc_dup2=0
out_dup2="$(chief start "$docA" 2>&1)" || rc_dup2=$?
check "4b another start on the same page is refused while held" "$([ "$rc_dup2" -ne 0 ] && echo refused || echo allowed)" "refused"
check "4b second start refusal names the held queue lock" "$(printf '%s\n' "$out_dup2" | grep -c 'queue lock is already held')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docA" "$tokStart" >/dev/null 2>&1

foreign="$tmp/outside-app"
mkdir -p "$foreign"
git init -q "$foreign"
out_proj="$(chief new --project "$foreign" 2>&1)"
rc_proj=$?
check "5 new with --project succeeds for outside repo" "$rc_proj" "0"
docP="$(printf '%s\n' "$out_proj" | sed -n 's/^doc: //p')"
tokP="$(token_of "$out_proj")"
check "5 --project derives handover folder from outside repo" "$(dirname "$docP")" "$root/tester/outside-app"
check "5 --project records outside repo path in handover page" "$(grep -cF "$foreign" "$docP")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docP" "$tokP" >/dev/null 2>&1

rc_ung=0
out_ung="$(UNGUARDED_LAUNCH_OK=0 chief start "$docP" 2>&1)" || rc_ung=$?
check "5b start inherits recorded --project and enforces guard when UNGUARDED_LAUNCH_OK=0" "$rc_ung" "18"
check "5b unguarded start names the refused folder" "$(printf '%s\n' "$out_ung" | grep -c 'refusing to launch')" "1"

out_sp="$(chief start "$docP" 2>&1)"
rc_sp=$?
check "5c start on outside-project page succeeds with guard override" "$rc_sp" "0"
check "5c start prints inherited project path" "$(printf '%s\n' "$out_sp" | grep -cFx "project: $foreign")" "1"
tokSP="$(token_of "$out_sp")"
HANDOVER_DIR="$root" bash "$QL" release "$docP" "$tokSP" >/dev/null 2>&1

cat > "$docP" <<EOF
# A — CHIEF — successor to none

> Session: **\`OUTSIDEAPP-nextleg-${today}A-chief\`**. Handover root: **\`${root}\`**;
> bucket **\`outside-app\`** (at \`${root}/tester/outside-app\`); you ship from and always run in
> **\`${fixture_repo}\`**. The project this console is FOR is **\`${foreign}\`**.

## Live state

workers: \`N1:A-N1-1111aaaa:tok-n1:101\` \`N2:A-N2-2222bbbb:tok-n2:102\`
queue: APP-42 open PR 99 | APP-43 queued
last GO: 98:deadbeef
acked: none
board: none
tracker: none
epics: APP-10=2
decisions: ship short chief first
priority: APP-42 APP-43

## Current direction

Keep APP-42 moving and start APP-43 once N1 lands.

## Results (newest at the bottom)
EOF
printf '{"schema":1,"workers":[{"label":"N1","doc":"%s/n1.md"}]}\n' "$tmp" > "${docP%.md}.fleet.json"

rc_rdry=0
out_rdry="$(chief recover "$docP" --dry-run 2>&1)" || rc_rdry=$?
check "6 recover --dry-run succeeds" "$rc_rdry" "0"
docP_next_dry="$(printf '%s\n' "$out_rdry" | sed -n 's/^would-doc: //p')"
check "6 recover --dry-run does not create next page" "$([ ! -e "$docP_next_dry" ] && echo clean)" "clean"

rc_rec=0
out_rec="$(chief recover "$docP" 2>&1)" || rc_rec=$?
check "7 recover succeeds without chief-kit" "$rc_rec" "0"
docP2="$(printf '%s\n' "$out_rec" | sed -n 's/^doc: //p')"
tokP2="$(token_of "$out_rec")"
check "7 recover writes next handover page in the same handover folder" "$(dirname "$docP2")" "$(dirname "$docP")"
check "7 recover bumps letter to B" "$(basename "$docP2")" "OUTSIDEAPP-nextleg-${today}B-chief.md"
bt="$(printf '\140')"
want_workers="workers: ${bt}N1:A-N1-1111aaaa:tok-n1:101${bt} ${bt}N2:A-N2-2222bbbb:tok-n2:102${bt}"
check "7 recover carries running workers verbatim" "$(grep -cF "$want_workers" "$docP2")" "1"
check "7 recover carries open work queue verbatim" "$(grep -cF 'queue: APP-42 open PR 99 | APP-43 queued' "$docP2")" "1"
check "7 recover carries epics, decisions, priority" "$(grep -cE '^(epics: APP-10=2|decisions: ship short chief first|priority: APP-42 APP-43)$' "$docP2")" "3"
check "7 recover carries Current direction" "$(grep -cF 'Keep APP-42 moving and start APP-43 once N1 lands.' "$docP2")" "1"
check "7 recover preserves outside --project in recovered page" "$(grep -cF "$foreign" "$docP2")" "1"
check "7 recover carries fleet manifest sidecar" "$([ -f "${docP2%.md}.fleet.json" ] && grep -c '"label":"N1"' "${docP2%.md}.fleet.json")" "1"
check "7 recover acquires queue lock on recovered page" "$([ -n "$tokP2" ] && echo yes)" "yes"
check "7 recover writes no unresolved placeholders" "$(grep -c '{{' "$docP2")" "0"

rc_rec_dup=0
out_rec_dup="$(chief start "$docP2" 2>&1)" || rc_rec_dup=$?
check "7b second start on recovered page is refused while lock is held" "$([ "$rc_rec_dup" -ne 0 ] && echo refused || echo allowed)" "refused"
check "7b recovered-page duplicate refusal names the held queue lock" "$(printf '%s\n' "$out_rec_dup" | grep -c 'queue lock is already held')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$docP2" "$tokP2" >/dev/null 2>&1

rc_miss=0
chief start "$tmp/no-such-page.md" >/dev/null 2>&1 || rc_miss=$?
check "8 start refuses missing handover page" "$rc_miss" "1"

rc_noarg=0
chief start >/dev/null 2>&1 || rc_noarg=$?
check "8b start without path exits 1" "$rc_noarg" "1"

for cmd_verb in new start recover; do
    check "9 .claude/commands/chief.md documents /chief $cmd_verb" "$(grep -cF "/chief $cmd_verb" "$REPO_REAL/.claude/commands/chief.md")" "1"
    check "9 plugin commands/chief.md documents /chief $cmd_verb" "$(grep -cF "/chief $cmd_verb" "$REPO_REAL/marketplace/plugins/himmel-ops/commands/chief.md")" "1"
done

if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "$fails FAILED"
    exit 1
fi

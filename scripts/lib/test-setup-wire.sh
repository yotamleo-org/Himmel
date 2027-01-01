#!/usr/bin/env bash
# shellcheck disable=SC2015
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/../.." && pwd)"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

# shellcheck source=wire-statusline.sh
# shellcheck disable=SC1091
. "$here/wire-statusline.sh"
# shellcheck source=wire-himmel-repo.sh
# shellcheck disable=SC1091
. "$here/wire-himmel-repo.sh"
# shellcheck source=wire-pretooluse-hooks.sh
# shellcheck disable=SC1091
. "$here/wire-pretooluse-hooks.sh"

wire_all() {
  local settings="$1" prefix="$2"
  wire_statusline "$settings" "$prefix" >/dev/null
  wire_himmel_repo "$settings" "$prefix" >/dev/null
  wire_pretooluse_hooks "$settings" "$prefix" 0 >/dev/null
  wire_sessionstart_hook "$settings" "$prefix" "inject-initiative.sh" 0 >/dev/null
}

td="$(mktemp -d)"
export HIMMEL_PROVENANCE_DIR="$td/prov"
s="$td/settings.json"
printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash /opt/rtk-hook-guard.sh"}]}],"SessionStart":[{"hooks":[{"type":"command","command":"bash /x/scripts/hooks/check-update-available.sh"}]}]}}' > "$s"

wire_all "$s" "C:/Users/op/himmel"

check "auto-approve wired"   "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$s")" "1"
check "block-edit wired"     "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-edit-on-main"))] | length' "$s")" "1"
check "block-read wired"     "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("block-read-secrets"))] | length' "$s")" "1"
check "inject-initiative wired" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s")" "1"
check "abs path used"        "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("C:/Users/op/himmel/scripts/hooks/auto-approve"))] | length' "$s")" "1"
check "rtk guard preserved"  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$s")" "1"
check "SessionStart sibling preserved" "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("check-update-available"))] | length' "$s")" "1"
check "statusLine set"  "$(jq -r '.statusLine.type' "$s")" "command"
check "HIMMEL_REPO set" "$(jq -r '.env.HIMMEL_REPO' "$s")" "C:/Users/op/himmel"
check "extra-cmd gate set" "$(jq -r '.env.CLAUDE_HUD_ALLOW_EXTRA_CMD' "$s")" "1"

wire_all "$s" "C:/Users/op/himmel-moved"
check "SC8 PreToolUse trio count" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("scripts/hooks/(auto-approve-safe-bash|block-edit-on-main|block-read-secrets)"))] | length' "$s")" "3"
check "SC8 inject single"         "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$s")" "1"
check "SC8 new path applied"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("himmel-moved/scripts/hooks/auto-approve"))] | length' "$s")" "1"
check "SC8 rtk still single"      "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$s")" "1"

aa="$repo_root/scripts/hooks/auto-approve-safe-bash.sh"
outdir="$td/somewhere-else"; mkdir -p "$outdir"
sc2_in="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"node $repo_root/scripts/jira/dist/index.js transition ACME-1 Done\"}}"
sc2_out=$(cd "$outdir" && printf '%s' "$sc2_in" | bash "$aa" 2>/dev/null)
printf '%s' "$sc2_out" | grep -q '"permissionDecision"[: ]*"allow"' \
  && check "SC2 out-of-repo jira call auto-approved" yes yes \
  || check "SC2 out-of-repo jira call auto-approved" "no: $sc2_out" yes

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
h="$td/fresh/.claude/settings.json"
out="$(settings_keep_history "$h" 1 2>&1)"
check "history: a dry run names 180" "$(printf '%s' "$out" | grep -c 'DRY: would set cleanupPeriodDays to 180')" "1"
check "history: a dry run creates nothing" "$([ -e "$td/fresh" ] && echo there || echo absent)" "absent"
settings_keep_history "$h" >/dev/null
check "history: an empty home gets 180" "$(jq -c . "$h")" '{"cleanupPeriodDays":180}'
before="$(cat "$h")"
settings_keep_history "$h" >/dev/null
check "history: a second run changes nothing" "$(cat "$h")" "$before"
k="$td/keep.json"
printf '{"zeta":1,"env":{"B":"2","A":"1"},"alpha":[3]}\n' > "$k"; chmod 640 "$k"
settings_keep_history "$k" >/dev/null
check "history: the other keys and their order stay" "$(jq -c . "$k")" '{"zeta":1,"env":{"B":"2","A":"1"},"alpha":[3],"cleanupPeriodDays":180}'
check "history: the file mode stays" "$(mode_of "$k")" "640"
for own in 30 3650 null; do
  printf '{ "cleanupPeriodDays":%s }' "$own" > "$k"
  settings_keep_history "$k" >/dev/null
  check "history: a chosen $own stays byte for byte" "$(cat "$k")" "{ \"cleanupPeriodDays\":$own }"
done
for bad in 'not json {' '[1]' '{} {}'; do
  printf '%s' "$bad" > "$k"
  out="$(settings_keep_history "$k" 2>&1)" && rc=0 || rc=$?
  check "history: '$bad' is refused" "$rc" "1"
  check "history: '$bad' stays as it is" "$(cat "$k")" "$bad"
  check "history: '$bad' is reported with the file name" "$(printf '%s' "$out" | grep -cF "$k")" "1"
done
printf '{"model":"x"}' > "$td/real.json"; ln -s "$td/real.json" "$td/link.json"
settings_keep_history "$td/link.json" >/dev/null 2>&1 && rc=0 || rc=$?
check "history: a link is refused and its target stays" "$rc:$(cat "$td/real.json")" '1:{"model":"x"}'
sed -n '/^if ! ( \. .*settings-write\.sh/,/^fi$/p' "$repo_root/scripts/setup.sh" > "$td/setup-step.sh"
REPO_ROOT="$repo_root" CLAUDE_CONFIG_DIR="$td/setup/.claude" bash -e "$td/setup-step.sh" >/dev/null
check "history: setup writes 180" "$(jq -c . "$td/setup/.claude/settings.json" 2>&1)" '{"cleanupPeriodDays":180}'
k="$td/setup/.claude/settings.json"; printf 'not json {' > "$k"
REPO_ROOT="$repo_root" CLAUDE_CONFIG_DIR="$td/setup/.claude" bash -e "$td/setup-step.sh" >/dev/null 2>&1 && rc=0 || rc=$?
check "history: setup goes on past a file it cannot read" "$rc:$(cat "$k")" "0:not json {"
l="$td/locked.json"; printf '{"a":1}' > "$l"; printf '%s\n' "$$" > "$l.lock"
out="$(settings_keep_history "$l" 2>&1)" && rc=0 || rc=$?
check "history: a file another writer holds is not written" "$rc:$(cat "$l"):$(cat "$l.lock")" "1:{\"a\":1}:$$"
check "history: the lock that stands in the way is named" "$(printf '%s' "$out" | grep -cF "$l.lock is held by process $$")" "1"
( sleep 1; printf '{"a":1,"cleanupPeriodDays":30}' > "$l"; rm -f "$l.lock" ) & waiter=$!
out="$(settings_keep_history "$l" 2>&1)"; wait "$waiter"
check "history: a number written while it waited stays" "$(jq -c . "$l"):$(printf '%s' "$out" | grep -c 'already stands')" '{"a":1,"cleanupPeriodDays":30}:1'
sleep 0 & gone=$!; wait "$gone"
printf '{"a":1}' > "$l"; printf '%s\n' "$gone" > "$l.lock"
out="$(settings_keep_history "$l" 2>&1)" && rc=0 || rc=$?
check "history: the lock of a dead writer is named, not taken" "$rc:$(cat "$l"):$(printf '%s' "$out" | grep -c "by process $gone.*remove that file")" '1:{"a":1}:1'
printf '4711\n' > "$td/words"; rm -f "$l.lock"; ln -s "$td/words" "$l.lock"
out="$(settings_keep_history "$l" 2>&1)" && rc=0 || rc=$?
check "history: the file behind a linked lock is not printed" "$rc:$(printf '%s' "$out" | grep -c 'by process unknown'):$(printf '%s' "$out" | grep -c 4711)" '1:1:0'
rm -f "$l.lock"; printf 'private words\n' > "$l.lock"
out="$(settings_keep_history "$l" 2>&1)" && rc=0 || rc=$?
check "history: words in the lock file are not printed" "$rc:$(printf '%s' "$out" | grep -c 'by process unknown'):$(printf '%s' "$out" | grep -c private)" '1:1:0'
rm -f "$l.lock"; settings_keep_history "$l" >/dev/null
check "history: the lock is gone after a write" "$(jq -c . "$l"):$([ -e "$l.lock" ] && echo locked || echo free)" '{"a":1,"cleanupPeriodDays":180}:free'

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }

#!/usr/bin/env bash
# Promise: when a caller defines `forge_pre_merge_attempt`, no `gh pr merge` attempt in `gh_forge_pr_merge` runs after it refuses, a defined `forge_post_merge_attempt` sees each issued command's own rc and output, and a caller that defines neither sees unchanged behaviour.
# shellcheck disable=SC1090,SC1091,SC2015,SC2016,SC2034,SC2329
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
unset GH_ADMIN_MERGE_OK GH_CMD 2> /dev/null || true
. "$HERE/himmel-tmp.sh"
TOP="$(himmel_tmp_mkdir ci-fgpre)" || { echo "FAIL: himmel_tmp_mkdir"; exit 1; }
trap 'rm -rf "$TOP"' EXIT
export CR_APP=0 CR_TRIGGER_REPOS="acme/widget" CR_TRIGGER_LEDGER_PATH="$TOP/cr-triggered-heads"
. "$HERE/forge-github.sh"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: [$3] not in [$2]"; fails=$((fails+1)); }; }

GHLOG="$TOP/gh.log"
cat > "$TOP/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_GHLOG"
case " $* " in
    *" --admin "*) printf '%s\n' "${STUB_OUT2:-}"; exit "${STUB_RC2:-0}" ;;
    *) printf '%s\n' "${STUB_OUT1:-}"; exit "${STUB_RC1:-0}" ;;
esac
STUB
chmod +x "$TOP/gh"
export GH_CMD="$TOP/gh" STUB_GHLOG="$GHLOG"
HEAD1=0123456789abcdef0123456789abcdef01234567

merge() { : > "$GHLOG"; : > "$TOP/hooks.log"; MRC=0; MOUT=$(gh_forge_pr_merge 42 "$HEAD1" 2> "$TOP/merr") || MRC=$?; MERR=$(cat "$TOP/merr"); }
gh_calls() { grep -c . "$GHLOG"; }

echo "== FG1 no hook defined: unchanged =="
unset -f forge_pre_merge_attempt forge_post_merge_attempt 2> /dev/null || true
STUB_RC1=0 STUB_OUT1=merged-out merge
check "FG1 plain success rc" "$MRC" 0
contains "FG1 plain success message" "$MOUT" "forge(github): merged PR #42 (bound to vetted head $HEAD1)"
check "FG1 one gh call" "$(gh_calls)" 1
STUB_RC1=1 STUB_OUT1="failed to run git: fatal: 'main' is already used by worktree at '/x'" merge
check "FG1 cosmetic rc" "$MRC" 0
contains "FG1 cosmetic message" "$MOUT" "cosmetic-fail, ignored"
STUB_RC1=1 STUB_OUT1="approving review is required" merge
check "FG1 plain failure without admin rc" "$MRC" 4
contains "FG1 plain failure stderr" "$MERR" "plain squash merge of PR #42 failed:"
check "FG1 plain failure one gh call" "$(gh_calls)" 1
GH_ADMIN_MERGE_OK=1 STUB_RC1=1 STUB_OUT1="HTTP 502" STUB_RC2=0 merge
check "FG1 admin fallback rc" "$MRC" 0
contains "FG1 admin fallback message" "$MOUT" "(--admin fallback, bound to vetted head $HEAD1)"
check "FG1 admin fallback two gh calls" "$(gh_calls)" 2
GH_ADMIN_MERGE_OK=1 STUB_RC1=1 STUB_OUT1="HTTP 502" STUB_RC2=1 STUB_OUT2="admin boom" merge
check "FG1 admin failure rc" "$MRC" 4
contains "FG1 admin failure stderr" "$MERR" "gh pr merge --admin failed:"
MRC=0; MOUT=$(gh_forge_pr_merge 42 "" 2> /dev/null) || MRC=$?
check "FG1 empty head still refuses with 4" "$MRC" 4

echo "== FG2 a hook refusing attempt 1 =="
forge_pre_merge_attempt() { echo "pre $1 $2 $3" >> "$TOP/hooks.log"; return 1; }
GH_ADMIN_MERGE_OK=1 STUB_RC1=0 merge
check "FG2 rc 10" "$MRC" 10
check "FG2 no gh call" "$(gh_calls)" 0
check "FG2 no merged message" "$MOUT" ""

echo "== FG3 a hook passing attempt 1 and refusing attempt 2 =="
forge_pre_merge_attempt() { echo "pre $1 $2 $3" >> "$TOP/hooks.log"; [ "$3" = 1 ]; }
GH_ADMIN_MERGE_OK=1 STUB_RC1=1 STUB_OUT1="HTTP 502" merge
check "FG3 rc 10" "$MRC" 10
check "FG3 exactly one gh call" "$(gh_calls)" 1
check "FG3 no admin call" "$(grep -c -- '--admin' "$GHLOG")" 0

echo "== FG4 hook arguments and the post hook =="
forge_pre_merge_attempt() { echo "pre $1 $2 $3" >> "$TOP/hooks.log"; return 0; }
forge_post_merge_attempt() { printf 'post %s %s %s %s [%s]\n' "$1" "$2" "$3" "$4" "$5" >> "$TOP/hooks.log"; echo "post-stdout-noise"; return 9; }
GH_ADMIN_MERGE_OK=1 STUB_RC1=1 STUB_OUT1="HTTP 502" STUB_RC2=1 STUB_OUT2="approving review is required" merge
check "FG4 post hook rc and noise do not change forge rc" "$MRC" 4
check "FG4 hook log" "$(cat "$TOP/hooks.log")" "pre 42 $HEAD1 1
post 42 $HEAD1 1 1 [HTTP 502]
pre 42 $HEAD1 2
post 42 $HEAD1 2 1 [approving review is required]"
check "FG4 post hook stdout never reaches the caller" "$(printf '%s' "$MOUT" | grep -c post-stdout-noise)" 0
contains "FG4 forge stderr shows only the admin rejection" "$MERR" "approving review is required"
check "FG4 forge stderr lacks attempt 1 text" "$(printf '%s' "$MERR" | grep -c 'HTTP 502')" 0
STUB_RC1=0 STUB_OUT1=ok merge
check "FG4 success rc with hooks" "$MRC" 0
check "FG4 success post hook sees rc 0" "$(grep '^post' "$TOP/hooks.log")" "post 42 $HEAD1 1 0 [ok]"
forge_pre_merge_attempt() { echo "pre $1 $2 $3" >> "$TOP/hooks.log"; return 1; }
STUB_RC1=0 merge
check "FG4 no post call for a refused attempt" "$(grep -c '^post' "$TOP/hooks.log")" 0

echo "---"
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$fails FAILED"; exit 1

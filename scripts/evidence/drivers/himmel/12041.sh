#!/usr/bin/env bash
# evidence: a branch that changes only one of the 15 files the release engine imports, or adds a .js file that would load in place of one, reviews itself.
# verify: fix
# mutate: scripts/cr/pr-check-context.sh::':(top)scripts/jira/src/release/ledger.ts'
# not-shown: the import and call chains that make the review reach the 15 files, which test-cr-guarded-closure.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the other 24 .js names, which test-cr-guarded-closure.sh checks by name (https://github.com/yotamleo-org/Himmel)
set -u

setup() { echo "setup: $1"; exit 2; }
[ -f scripts/cr/pr-check-context.sh ] || setup "pr-check-context.sh is absent"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12041.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || setup "no scratch path"
files="scripts/jira/src/release/admits.ts
scripts/jira/src/release/core.ts
scripts/jira/src/release/filing-rules.ts
scripts/jira/src/release/judge-input.ts
scripts/jira/src/release/ledger.ts
scripts/jira/src/release/lines.ts
scripts/jira/src/release/operator-acts.ts
scripts/jira/src/release/operator-work.ts
scripts/jira/src/release/pin-seal.ts
scripts/jira/src/release/reducer.ts
scripts/jira/src/release/types.ts
scripts/jira/src/release/version-writes.ts
scripts/jira/src/commands/admissions-ledger.ts
scripts/jira/src/live-test-guard.ts
scripts/jira/src/mirror-cursor.ts"
export HOME="$w/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$w/main/scripts/jira/src/release" "$w/main/scripts/jira/src/commands" || setup "no fixture folders"
cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/guardrails" "$w/main/scripts/" || setup "cannot copy the review scripts"
for f in $files scripts/jira/src/release/door.ts; do echo main > "$w/main/$f" || setup "cannot write $f"; done
g() { git -c user.name=t -c user.email=t -c commit.gpgsign=false "$@"; }
{ g init -q -b main "$w/main" && g -C "$w/main" add -A && g -C "$w/main" commit -qm base; } || setup "no fixture repo"

bad=""
n=0
row() {
    local want="$1" file="$2" out got wt
    n=$((n + 1)); wt="$w/wt$n"
    g -C "$w/main" worktree add -q -b "b$n" "$wt" main || setup "no worktree"
    if [ -n "$file" ]; then
        { mkdir -p "$wt/${file%/*}" && echo branch > "$wt/$file"; } || setup "cannot write $file"
        { g -C "$wt" add -A && g -C "$wt" commit -qm change; } || setup "no change commit"
    fi
    out="$(cd "$wt" && HIMMEL_REPO="$w/main" bash "$w/main/scripts/cr/pr-check-context.sh" 2>/dev/null)" || setup "the first step failed for ${file:-no change}"
    got="$(sed -n 's/^pr-check-context: delegated=//p; s/^pr-check-context: cr_diff_files=/ /p' <<< "$out" | tr -d '\n')"
    [ "$(sed -n 's/^pr-check-context: himmel_dir=//p' <<< "$out")" = "$wt" ] || got="$got (runs main's copy)"
    echo "   ${file:-no change}: (${got%% *})"
    [ "$got" = "$want" ] || bad="$bad ${file:-no-change}"
}

echo "== does the branch review itself? no change, then an unlisted file"
row "no " ""
row "no " scripts/jira/src/release/door.ts
[ -z "$bad" ] || setup "a control row is wrong:$bad"
echo "== each of the 15 files, changed alone, then a new ledger.js"
for f in $files scripts/jira/src/release/ledger.js; do row "yes $f" "$f"; done

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: not seen as a change to the review:$bad"
exit 1

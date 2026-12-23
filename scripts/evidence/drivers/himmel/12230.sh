#!/usr/bin/env bash
# evidence: judge-dir.sh --head unpacks the judged head into the judge's own dir, leaving the primary checkout untouched, and the primary-checkout guard passes that call while still refusing a git archive pipe aimed at the checkout.
# verify: fix
# mutate: scripts/judge-dir.sh::HEAD_SHA="$2"
set -uo pipefail
# not-shown: a live judge session (https://code.claude.com/docs/en/sub-agents); the guard is run on the same payload its Bash call sends

cd "${EVIDENCE_REPO:-.}" || exit 2
tree="$(pwd -P)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$r/scripts/lib" "$w/sessions" "$w/home" || exit 2
cp scripts/judge-dir.sh "$r/scripts/" && cp scripts/lib/himmel-tmp.sh "$r/scripts/lib/" || exit 2
g() { git -C "$r" -c user.email=t -c user.name=t -c commit.gpgsign=false "$@"; }
g init -q -b main && g add -A && g commit -qm base && g checkout -qb pr \
    && printf 'at head\n' > "$r/new.txt" && g add new.txt && g commit -qm head || exit 2
head="$(g rev-parse HEAD)"
g checkout -q main || exit 2

guard_rc() {
    jq -cn --arg c "$1" --arg w "$r" '{tool_name:"Bash",tool_input:{command:$c},cwd:$w}' \
        | (cd "$r" && HOME="$w/home" bash "$tree/scripts/hooks/block-write-into-main-checkout.sh" >/dev/null 2>&1)
    echo $?
}
allow=$(guard_rc "bash $r/scripts/judge-dir.sh 9 --head $head")
refuse=$(guard_rc "git archive $head | tar -x -C $r")
d="$(cd "$r" && HOME="$w/home" TMP_REAP_SESSIONS_DIR="$w/sessions" TMP_REAP_TMP_ROOT="$w/root" bash "$r/scripts/judge-dir.sh" 9 --head "$head" 2>"$w/err")"
rc=$?
got="$(cat "$d/tree/new.txt" 2>/dev/null)"
dirty="$(g status --porcelain)" || exit 2
printf 'guard on the judge-dir.sh --head call: rc=%s\n' "$allow"
printf 'guard on a git archive pipe into the primary checkout: rc=%s\n' "$refuse"
printf 'judge-dir.sh --head: rc=%s, tree/new.txt=[%s], checkout changes=[%s]\n' "$rc" "$got" "$dirty"
if [ "$allow" = 0 ] && [ "$refuse" = 2 ] && [ "$rc" = 0 ] && [ "$got" = 'at head' ] && [ -z "$dirty" ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    sed -n '1,3p' "$w/err"
    echo 'EVIDENCE-CLAIM fails: no tree at the head, or the guard answered wrongly'
    exit 1
fi

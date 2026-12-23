#!/usr/bin/env bash
# evidence: the affected-suites list reads all variable-assignment files of a round in one git batch, so its git show calls no longer grow with their number, and the suites reached only through an assignment stay listed
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::asg_keeps_edges "$work/hit.asg.src"
# shellcheck disable=SC2015,SC2016
set -u
# not-shown: the process counts on the two large real heads, which need strace (https://strace.io) and the full repository history

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lister="$PWD/scripts/cr/impacted-suites.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13335.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
fx="$w/repo"
mkdir -p "$fx/lib" "$fx/use" "$w/shim" || fail "fixture folders"
cd "$fx" || fail "no fixture"
git init -q . || fail "git init"
g() { git -c user.email=e@e -c user.name=e "$@"; }
echo '# t' > lib/target-lib.sh
i=1
while [ "$i" -le 20 ]; do
    printf 'T="$d/lib/target-lib.sh"\nsource "$T"\n' > "use/u$i.sh"
    printf 'bash "$d/u%s.sh"\n' "$i" > "use/test-u$i.sh"
    i=$((i + 1))
done
g add -A && g commit -q -m base || fail "base commit"
echo '# x' >> lib/target-lib.sh
g add -A && g commit -q -m change || fail "change commit"

real="$(command -v git)"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$1" >> "$EV_LOG"' 'exec "$EV_GIT" "$@"' > "$w/shim/git"
chmod +x "$w/shim/git"
out="$(EV_LOG="$w/log" EV_GIT="$real" HIMMEL_IMPACTED_MEMO=0 PATH="$w/shim:$PATH" bash "$lister" HEAD~1..HEAD)" || fail "the lister failed"
suites="$(printf '%s\n' "$out" | grep -c '^use/test-u')"
shows="$(grep -cx show "$w/log")"
echo "20 assignment files: $suites suites listed, $shows git show calls"
[ "$suites" -eq 20 ] || fail "$suites of 20 suites listed"
[ "$shows" -lt 20 ] || fail "$shows git show calls for 20 assignment files"
echo "EVIDENCE-CLAIM holds"

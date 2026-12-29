#!/usr/bin/env bash
# evidence: the list of affected tests is read from the pushed commits, while an object of the repository is replaced and after the replacement is removed.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::export GIT_NO_REPLACE_OBJECTS=1
# not-shown: a replaced commit or tree, which the same git setting covers, https://git-scm.com/docs/git-replace
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
lister="$PWD/scripts/cr/impacted-suites.sh"
work=$(mktemp -d "${TMPDIR:?}/ev-14067.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
r="$work/repo"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c user.name=t -c user.email=t@t -C "$r" "$@"; }

mkdir -p "$r/scripts/lib" "$r/scripts/tools" "$work/home" || fail "no fixture folders"
printf '# target\n' > "$r/scripts/tools/targ.sh" || fail "no target"
printf 'lib="$d/tools/targ.sh"\nsource "$lib"\n' > "$r/scripts/lib/r1.sh" || fail "no library"
printf 'bash "$d/lib/r1.sh"\n' > "$r/scripts/test-r1.sh" || fail "no test"
{ g init -q && g add -A && g commit -q -m seed; } || fail "cannot seed the fixture"
base=$(g rev-parse HEAD) || fail "no base"
printf '# changed\n' >> "$r/scripts/tools/targ.sh" || fail "no change"
{ g add -A && g commit -q -m change; } || fail "no head commit"
head=$(g rev-parse HEAD) || fail "no head"

old=$(g rev-parse "$head:scripts/lib/r1.sh") || fail "no object to replace"
new=$(printf 'true\n' | g hash-object -w --stdin) || fail "no replacement object"
g replace "$old" "$new" || fail "cannot replace the object"
[ "$(g cat-file blob "$old")" = true ] || fail "the replacement is not in force"

list() { (cd "$r" && HOME="$work/home" HIMMEL_SUITES_LOCAL=0 HIMMEL_IMPACTED_MEMO=1 bash "$lister" "$base..$head" --shell 2>"$work/lister.err"); }

bad=""
check() {
    local rc=0 out has=no
    out=$(list) || rc=$?
    ! grep -qFx scripts/test-r1.sh <<< "$out" || has=yes
    echo "-- list $1: exit $rc, test-r1 listed: $has"
    [ "$rc" -eq 0 ] || bad="$bad $1-exit-$rc"
    [ "$has" = yes ] || bad="$bad $1-lacks-test-r1"
}
check replaced
g replace -d "$old" >/dev/null || fail "cannot remove the replacement"
check removed

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"

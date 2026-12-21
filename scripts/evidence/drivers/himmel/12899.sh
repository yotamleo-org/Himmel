#!/usr/bin/env bash
# evidence: apply_mutant accepts a changed .cjs line that still passes node --check while refusing a .cjs blank that breaks syntax and unknown extensions
# not-shown: record.sh --mode verify end-to-end orchestration and nested bwrap sandboxing (proved by test-record.sh); macOS
# mutate: scripts/evidence/record.sh::*.mjs|*.js|*.cjs) node --check
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

export HOME="$w/home"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
mkdir -p "$HOME" "$w/repo"

REC="$PWD/scripts/evidence/record.sh"
[ -f "$REC" ] || { echo "EVIDENCE-CLAIM fails: record.sh is missing"; exit 1; }

fn_file="$w/apply_mutant.sh"
{
    sed -n '/^refuse() {$/,/^}$/p' "$REC"
    sed -n '/^apply_mutant() {$/,/^}$/p' "$REC"
} > "$fn_file"
[ -s "$fn_file" ] || { echo "EVIDENCE-CLAIM fails: apply_mutant not found"; exit 1; }

git -C "$w/repo" init -q -b main || exit 2
git -C "$w/repo" config user.name Fixture
git -C "$w/repo" config user.email fixture
printf 'const keep = 1;\n' > "$w/repo/mod.cjs"
printf 'plain\ntext\n' > "$w/repo/notes.cfg"
git -C "$w/repo" add -A
git -C "$w/repo" commit -q -m base || exit 2
base_sha="$(git -C "$w/repo" rev-parse HEAD)"

printf 'const keep = 1;\nconst added = {\n  a: 1,\n};\n' > "$w/repo/mod.cjs"
printf 'plain\nchanged\n' > "$w/repo/notes.cfg"
git -C "$w/repo" add -A
git -C "$w/repo" commit -q -m topic || exit 2
head_sha="$(git -C "$w/repo" rev-parse HEAD)"

run_case() {
    local target="$1"
    CASE_OUT=""
    CASE_RC=99
    rm -rf "${w:?}/run"
    mkdir -p "$w/run/work" "$w/run/scratch"
    git -C "$w/repo" archive --format=tar "$head_sha" | tar -x -C "$w/run/work" || return 2
    CASE_OUT="$(mode=verify ROOT="$w/repo" base="$base_sha" ref="$head_sha" mutate="$target" run="$w/run" HERE="$PWD/scripts/evidence" \
        bash -uo pipefail -c '. "$1" && apply_mutant' _ "$fn_file" 2>&1)"
    CASE_RC=$?
}

bad=""

echo "1. changed .cjs property line (mod.cjs:3)"
run_case "mod.cjs:3" || exit 2
line3="$(sed -n '3p' "$w/run/work/mod.cjs")"
echo "   rc: $CASE_RC | out: (${CASE_OUT:-ok}) | line3: [$line3]"
if [ "$CASE_RC" -eq 0 ] && [ -z "$line3" ]; then
    echo "   accepted and blanked the .cjs line"
else
    bad="$bad cjs-row-not-accepted"
fi

n=2
for c in "mod.cjs:2|blanking the object opener breaks node --check|cjs-break" \
    "notes.cfg:2|unknown extension|unknown-ext"; do
    target="${c%%|*}" rest="${c#*|}"
    echo "$n. ${rest%%|*} ($target)"
    run_case "$target" || exit 2
    echo "   rc: $CASE_RC | out: ($CASE_OUT)"
    if [ "$CASE_RC" -eq 2 ] && grep -q 'EVIDENCE-REFUSED mutate-invalid' <<<"$CASE_OUT"; then
        echo "   refused"
    else
        bad="$bad ${rest#*|}-not-refused"
    fi
    n=$((n + 1))
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

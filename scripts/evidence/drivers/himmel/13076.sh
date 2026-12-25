#!/usr/bin/env bash
# evidence: a mutation target named by text resolves to its one line after unrelated lines move, and the impacted-suites selector runs the target check for an edit to a target file
# verify: feature
# mutate: scripts/evidence/record.sh::line="$(MUT_VALUE="$mutate" awk -f "$HERE/mutate-resolve.awk" "$run/work/$path")" || refuse "mutate-invalid"
# not-shown: record.sh --mode verify end-to-end orchestration and the whole-tree target check, which need nested bubblewrap (https://github.com/containers/bubblewrap) and are proved by test-record.sh and test-mutate-targets.sh
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

export HOME="$w/home"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
mkdir -p "$HOME" "$w/repo"

here="$PWD/scripts/evidence"
REC="$here/record.sh"
IS="$PWD/scripts/cr/impacted-suites.sh"
[ -f "$REC" ] || { echo "EVIDENCE-CLAIM fails: record.sh is missing"; exit 1; }
[ -f "$IS" ] || { echo "EVIDENCE-CLAIM fails: impacted-suites.sh is missing"; exit 1; }

fn_file="$w/apply_mutant.sh"
{
    sed -n '/^refuse() {$/,/^}$/p' "$REC"
    sed -n '/^apply_mutant() {$/,/^}$/p' "$REC"
} > "$fn_file"
[ -s "$fn_file" ] || { echo "EVIDENCE-CLAIM fails: apply_mutant not found"; exit 1; }

r="$w/repo"
git -C "$r" init -q -b main || exit 2
git -C "$r" config user.name Fixture
git -C "$r" config user.email fixture
printf 'echo keep\necho old\necho tail\n' > "$r/mod.sh"
git -C "$r" add -A
git -C "$r" commit -q -m base || exit 2
base_sha="$(git -C "$r" rev-parse HEAD)"
printf 'echo keep\necho new\necho tail\n' > "$r/mod.sh"
git -C "$r" add -A
git -C "$r" commit -q -m topic || exit 2
head_sha="$(git -C "$r" rev-parse HEAD)"
printf 'echo keep\n\n\necho new\necho tail\n' > "$r/mod.sh"
git -C "$r" add -A
git -C "$r" commit -q -m shifted || exit 2
shifted_sha="$(git -C "$r" rev-parse HEAD)"

run_case() {
    local ref="$1" target="$2"
    CASE_OUT=""
    CASE_RC=99
    rm -rf "${w:?}/run"
    mkdir -p "$w/run/work" "$w/run/scratch"
    git -C "$r" archive --format=tar "$ref" | tar -x -C "$w/run/work" || return 2
    CASE_OUT="$(mode=verify ROOT="$r" HERE="$here" base="$base_sha" ref="$ref" mutate="$target" run="$w/run" \
        bash -uo pipefail -c '. "$1" && apply_mutant' _ "$fn_file" 2>&1)"
    CASE_RC=$?
}

bad=""

for label in topic shifted; do
    ref="$head_sha"
    [ "$label" = shifted ] && ref="$shifted_sha"
    echo "text target 'mod.sh::echo new' at the $label head"
    run_case "$ref" "mod.sh::echo new" || exit 2
    echo "   rc: $CASE_RC | out: (${CASE_OUT:-ok})"
    if [ "$CASE_RC" -eq 0 ] && ! grep -q 'echo new' "$w/run/work/mod.sh" && grep -q 'echo keep' "$w/run/work/mod.sh"; then
        echo "   resolved to its one line and blanked it"
    else
        bad="$bad text-target-${label}-not-resolved"
    fi
done

echo "text target that matches nothing"
run_case "$head_sha" "mod.sh::echo nowhere" || exit 2
echo "   rc: $CASE_RC | out: ($CASE_OUT)"
if [ "$CASE_RC" -eq 2 ] && grep -q 'EVIDENCE-REFUSED mutate-invalid' <<<"$CASE_OUT"; then
    echo "   refused"
else
    bad="$bad no-match-not-refused"
fi

s="$w/sel"
mkdir -p "$s/scripts/evidence/drivers/himmel" "$s/scripts/tools"
git -C "$s" init -q -b main || exit 2
git -C "$s" config user.name Fixture
git -C "$s" config user.email fixture
printf '# fixture\n' > "$s/scripts/evidence/test-mutate-targets.sh"
printf '# mutate: scripts/tools/targ.sh::echo target\n' > "$s/scripts/evidence/drivers/himmel/1.sh"
printf '# t\necho target\n' > "$s/scripts/tools/targ.sh"
git -C "$s" add -A
git -C "$s" commit -q -m base || exit 2
printf '# changed\n' >> "$s/scripts/tools/targ.sh"
git -C "$s" add -A
git -C "$s" commit -q -m change || exit 2
selected="$(cd "$s" && bash "$IS" "HEAD~1..HEAD" 2>/dev/null)"
echo "selector output: $selected"
case "$selected" in
    *scripts/evidence/test-mutate-targets.sh*) echo "   the target check is selected for a target edit" ;;
    *) bad="$bad target-check-not-selected" ;;
esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

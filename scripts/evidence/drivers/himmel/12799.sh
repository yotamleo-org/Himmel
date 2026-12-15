#!/usr/bin/env bash
# evidence: apply_mutant accepts a changed non-comment TSV row while still refusing TSV comment lines and unknown extensions!
# not-shown: record.sh --mode verify end-to-end orchestration and nested bwrap sandboxing (proved by test-record.sh); macOS
# mutate: scripts/evidence/record.sh:406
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
printf '# header\nkeep\trow\ntail\trow\n' > "$w/repo/allow.tsv"
printf 'plain\ntext\n' > "$w/repo/notes.cfg"
git -C "$w/repo" add -A
git -C "$w/repo" commit -q -m base || exit 2
base_sha="$(git -C "$w/repo" rev-parse HEAD)"

printf '# header\nkeep\trow\n# new comment\nadded-tsv\trow\ntail\trow\n' > "$w/repo/allow.tsv"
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
    CASE_OUT="$(mode=verify ROOT="$w/repo" base="$base_sha" ref="$head_sha" mutate="$target" run="$w/run" \
        bash -uo pipefail -c '. "$1" && apply_mutant' _ "$fn_file" 2>&1)"
    CASE_RC=$?
}

bad=""

echo "1. changed non-comment TSV row (allow.tsv:4)"
run_case "allow.tsv:4" || exit 2
line4="$(sed -n '4p' "$w/run/work/allow.tsv")"
line2="$(sed -n '2p' "$w/run/work/allow.tsv")"
line5="$(sed -n '5p' "$w/run/work/allow.tsv")"
echo "   rc: $CASE_RC | out: (${CASE_OUT:-ok}) | line4: [$line4] | line2: [$line2] | line5: [$line5]"
if [ "$CASE_RC" -eq 0 ] && [ -z "$line4" ] && [ "$line2" = "$(printf 'keep\trow')" ] && [ "$line5" = "$(printf 'tail\trow')" ]; then
    echo "   accepted and blanked the targeted TSV row!"
else
    bad="$bad tsv-row-not-accepted"
fi

echo "2. TSV comment line inside hunk (allow.tsv:3)"
run_case "allow.tsv:3" || exit 2
echo "   rc: $CASE_RC | out: ($CASE_OUT)"
if [ "$CASE_RC" -eq 2 ] && grep -q 'EVIDENCE-REFUSED mutate-invalid' <<<"$CASE_OUT"; then
    echo "   refused TSV comment line!"
else
    bad="$bad tsv-comment-not-refused"
fi

echo "3. unknown extension inside hunk (notes.cfg:2)"
run_case "notes.cfg:2" || exit 2
echo "   rc: $CASE_RC | out: ($CASE_OUT)"
if [ "$CASE_RC" -eq 2 ] && grep -q 'EVIDENCE-REFUSED mutate-invalid' <<<"$CASE_OUT"; then
    echo "   refused unknown extension!"
else
    bad="$bad unknown-ext-not-refused"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

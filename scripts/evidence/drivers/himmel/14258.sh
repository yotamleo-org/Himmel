#!/usr/bin/env bash
# evidence: the check of a judge's paper takes three outside readings that the ledger holds under an earlier branch name and returns their heads, and refuses two readings, one head named twice, a head nobody read, and an open Critical finding
# verify: feature
# mutate: scripts/cr/review-round.sh::if (heads.length < 3) refuse(heads.length + " different head(s) named as outside readings, 3 are needed");
# not-shown: the paper's signature, the judge's route, which a stub answers here, the judge-go verb, the marker and the promote step, all of which test-review-round-repeat.sh runs, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "$ROOT" || fail "no checkout"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@invalid GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@invalid
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE

body="$(awk '/^outside_readings\(\) \{$/ { p = 1 } p { print } p && /^'"'"'$/ { q = 1 } q && /^}$/ { exit }' scripts/cr/review-round.sh)"
[ -n "$body" ] || fail "no check of named readings at this ref"
eval "$body" || fail "the check cannot be loaded"
. scripts/lib/go-gate.sh || fail "no go-gate library"

mkdir -p "$w/tool/scripts" "$w/repo" || fail "no scratch tree"
cp -R scripts/lib "$w/tool/scripts/lib" || fail "no copy of the library"
echo '' > "$w/tool/scripts/lib/verify-judge-route.mjs" || fail "no route stand-in"
export HIMMEL_ROOT="$w/tool" SCRIPT_DIR="$ROOT/scripts/cr" git_dir="$w/repo/.git" branch=demo

cd "$w/repo" || fail "no demo repository"
{ git init -q -b main . && git commit -q --allow-empty -m base && git checkout -q -b demo; } || fail "no demo branch"
heads=()
for n in one two three four five; do
    { echo "$n" >> code.txt && git add code.txt && git commit -q -m "$n"; } || fail "no commit"
    heads+=("$(git rev-parse HEAD)")
done
tip="${heads[4]}"
for h in "${heads[@]:0:3}"; do
    printf '{"kind":"avail","branch":"demo-old","head":"%s","model":"codex","status":"ok"}\n' "$h" >> "$git_dir/cr-critic-scores.jsonl" || fail "no ledger"
done

n=0
bad=""
check() {
    local want="$1" text x got rc
    shift
    # shellcheck disable=SC2016
    text="$(printf '# VERDICT demo - judge\n\nwriter-session: judge-sess\nwritten-at: 2026-11-29T04:20:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 1\nbranch: demo\neffort: high\nroute_id: 0123456789ab\n' "$tip")"
    for x in "$@"; do text="$text"$'\n'"outside-reading: $x demo-old"; done
    got="$(outside_readings "$text" demo judge "$tip" 2>"$w/err")"
    rc=$?
    n=$((n + 1))
    echo "case $n: exit $rc, heads returned $(grep -oE '[0-9a-f]{40}' <<< "$got" | grep -c .) (want $want)"
    cat "$w/err"
    [ "$rc" = "$want" ] || bad="$bad $n"
    [ "$want" != 0 ] || [ "$got" = "[\"$1\",\"$2\",\"$3\"]" ] || bad="$bad $n"
}
check 1 "${heads[0]}" "${heads[1]}"
check 1 "${heads[0]}" "${heads[1]}" "${heads[1]}"
check 1 "${heads[0]}" "${heads[1]}" "${heads[3]}"
check 0 "${heads[0]}" "${heads[1]}" "${heads[2]}"
printf '{"kind":"finding","branch":"demo-old","head":"%s","model":"codex","finding_id":"c-1","severity":"crit","verdict":"","file":"code.txt"}\n' "${heads[1]}" >> "$git_dir/cr-critic-scores.jsonl" || fail "no ledger"
check 1 "${heads[0]}" "${heads[1]}" "${heads[2]}"

[ -z "$bad" ] || fail "cases$bad"
echo "EVIDENCE-CLAIM holds"

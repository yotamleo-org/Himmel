#!/usr/bin/env bash
# evidence: Two branches reviewing one commit keep separately answerable points, even when the second reading is recorded twice.
# verify: fix
# mutate: scripts/cr/finding-reraise.js::  occupied.set(row.finding_id, row);
# not-shown: live reviewers, older ledger formats and the merge check
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

root="${EVIDENCE_REPO:-$PWD}"
work="$(mktemp -d "${TMPDIR:?}/readings.XXXXXX")" || exit 2 # prim-ok: the recorder supplies a private scratch root
trap 'rm -rf "$work"' EXIT
setup() { printf 'setup: %s\n' "$1" >&2; exit 2; }
fail() { printf 'EVIDENCE-CLAIM fails: %s\n' "$1"; exit 1; }

export HOME="$work/user" HIMMEL_POLICY_FOLLOWS_HOME=1 CR_TARGET_PR=1 CR_PROFILE=free
export GIT_AUTHOR_NAME=reader GIT_AUTHOR_EMAIL=reader GIT_COMMITTER_NAME=reader GIT_COMMITTER_EMAIL=reader
export CRITICS_JSON="$work/critics.json" CRITIC_FIRST_PASS="$work/reader.sh"
mkdir -p "$work/user" "$work/repo" || setup "fixture directories"
printf '%s\n' '{"panel":[{"slug":"reader","model":"fixture/reader","tier":"free"}]}' > "$CRITICS_JSON" || setup "reviewer list"
cat > "$CRITIC_FIRST_PASS" <<'READER' || setup "outside reader"
#!/usr/bin/env bash
set -u
cat >/dev/null || exit 2
printf '# Reader First-Pass Review\n\n## Critical Issues (0 found)\n## Important Issues (1 found)\n- [reader-1]: %s [src.txt:2]\n## Suggestions (0 found)\n' "$POINT"
READER
chmod +x "$CRITIC_FIRST_PASS" || setup "outside reader permissions"
cd "$work/repo" || setup "fixture checkout"
git init -q -b first . || setup "fixture repository"
printf 'base\n' > src.txt || setup "base file"
git add src.txt || setup "base index"
git commit -qm base || setup "base commit"
printf 'change\n' >> src.txt || setup "sample change"
git commit -qam change || setup "review commit"
git diff HEAD^ HEAD > "$work/change" || setup "sample diff"
head_sha="$(git rev-parse HEAD)" || setup "review head"
export CR_LEDGER="$PWD/.git/cr-critic-scores.jsonl"
rr="$root/scripts/cr/review-round.sh"

record() {
    local label="$1" point="$2" rc=0
    POINT="$point" CR_REVIEW_ROUND="$number" bash "$root/scripts/cr/critic-panel.sh" \
        --branch "$label" --head "$head_sha" < "$work/change" > "$work/$label.out" 2> "$work/panel.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$label" = second ] && [ "$rc" -eq 5 ] && grep -qF 'finding reader-1 is ALREADY recorded' "$work/panel.err"; then
            fail "the second reading could not keep its point"
        fi
        setup "recording the $label reading"
    fi
}

for branch in first second; do
    if [ "$branch" = second ]; then git checkout -qb second "$head_sha" || setup "second branch"; fi
    number="$(bash "$rr" start --full --branch "$branch" --head "$head_sha" 2>"$work/round.err")" || setup "starting the $branch reading"
    [ "$number" = 1 ] || setup "unexpected initial counter"
    record "$branch" "$branch point"
    bash "$rr" settle --branch "$branch" --head "$head_sha" >"$work/settle" 2>&1 || setup "settling the $branch reading"
done
cp "$work/second.out" "$work/second-initial.out" || setup "keeping the first report"
record second 'second point'
ids="$(node - "$CR_LEDGER" "$head_sha" <<'JS'
const fs = require('fs');
const rows = fs.readFileSync(process.argv[2], 'utf8').trim().split('\n').map(JSON.parse);
for (const branch of ['first', 'second']) {
  const found = rows.filter(r => r.kind === 'finding' && r.branch === branch && r.head === process.argv[3]);
  const [row] = found;
  if (found.length !== 1 || row.verdict || row.severity !== 'imp' ||
      row.text !== `- [${row.finding_id}]: ${branch} point [src.txt:2]`) process.exit(3);
  console.log(row.finding_id);
}
JS
)" || { [ "$?" = 3 ] && fail "each reading needs one open point"; setup "reading fixture ledger"; }
first="${ids%%$'\n'*}"
second="${ids#*$'\n'}"
[ -n "$first" ] && [ -n "$second" ] && [ "$first" != "$second" ] || fail "two separately addressable points"
grep -qF -- "- [$first]: first point" "$work/first.out" || fail "first printed label"
grep -qF -- "- [$second]: second point" "$work/second.out" || fail "second printed label"
grep -qF -- "- [$second]: second point" "$work/second-initial.out" || fail "second label in the first report"
bash "$root/scripts/cr/ledger-append.sh" amend --head "$head_sha" --branch first --id "$first" \
    --set verdict=disproved --set reason_code=wrong --reason 'First point checked.' >"$work/answer" 2>&1 || setup "answering the first point"
rc=0
bash "$rr" promote --check --branch second --head "$head_sha" >"$work/check" 2>"$work/check.err" || rc=$?
case "$rc" in
    3) grep -qF "still-open $second@" "$work/check" || fail "the second point must stay open" ;;
    0) fail "the first answer closed both readings" ;;
    *) setup "checking the second point" ;;
esac
printf '%s\n' 'EVIDENCE-CLAIM holds'

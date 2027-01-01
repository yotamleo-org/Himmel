#!/usr/bin/env bash
# evidence: of two local CodeRabbit reviews started together the second waits and both write a counted row; a review past the quota is recorded as not run, and cr-scores.sh prints the count
# verify: feature
# mutate: scripts/cr/coderabbit-local.mjs::  if (at) record(top, branch, out.head ?? at, out.outcome === 'completed' ? 'reviewed' : 'not-run', out);
# not-shown: the real CodeRabbit command line (https://docs.coderabbit.ai/cli, a stand-in answers here), the check of which repository may be sent (stubbed), a review longer than the wait limit, the round's 600 s limit, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-14432.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER

mkdir -p "$work/bin" "$work/scratch-user" "$work/repo" || setup "no folders"
cp -R "$ROOT/scripts" "$work/repo/" || setup "cannot copy the scripts"
cat > "$work/bin/coderabbit" <<'CLI'
#!/usr/bin/env bash
if [ "$1" = usage ]; then
    left=5
    [ -f "$QUOTA_GONE" ] && left=0
    printf '{"type":"status","phase":"usage","includedReviews":{"state":"available","remaining":%s,"limit":10}}\n' "$left"
    exit 0
fi
echo begin >> "$CALLS"
sleep 3
echo end >> "$CALLS"
echo '{"type":"finding","severity":"minor","fileName":"f.txt","title":"planted point","startLine":1}'
echo '{"type":"complete","status":"review_completed","findings":1}'
CLI
cat > "$work/review.mjs" <<'RUN'
import { pathToFileURL } from 'node:url';
const tool = await import(pathToFileURL(process.env.TOOL).href);
const out = tool.run({ base: 'main', classify: () => 'himmel-code' });
console.log(tool.summary(out));
process.exitCode = out.outcome === 'completed' ? 0 : 3;
RUN
chmod +x "$work/bin/coderabbit" || setup "no stand-in"

export HOME="$work/scratch-user" PATH="$work/bin:$PATH" CALLS="$work/calls" QUOTA_GONE="$work/quota-gone"
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo
cd "$work/repo" || setup "no demo repository"
git init -q -b main || setup "no demo repository"
echo base > f.txt || setup "no file"
git add . || setup "cannot stage"
git commit -qm base || setup "no base commit"
for n in one two; do
    git worktree add -q -b "$n" "$work/$n" || setup "no worktree $n"
    echo "$n" > "$work/$n/f.txt" || setup "no change"
    git -C "$work/$n" commit -qam "$n" || setup "no change commit"
done
export TOOL="$work/repo/scripts/cr/coderabbit-local.mjs"

(cd "$work/one" && node "$work/review.mjs" >"$work/one.out" 2>&1) &
first=$!
(cd "$work/two" && node "$work/review.mjs" >"$work/two.out" 2>&1) &
second=$!
rc1=0; wait "$first" || rc1=$?
rc2=0; wait "$second" || rc2=$?
cat "$work/one.out" "$work/two.out"
[ "$rc1$rc2" = 00 ] || no "a review did not finish (exit $rc1 and $rc2)"
[ "$(tr '\n' ' ' < "$CALLS")" = "begin end begin end " ] || no "the two reviews did not run one after the other"

touch "$QUOTA_GONE" || setup "cannot empty the quota"
echo third >> "$work/one/f.txt" || setup "no third change"
git -C "$work/one" commit -qam third || setup "no third commit"
(cd "$work/one" && node "$work/review.mjs" >/dev/null 2>&1)

printf '{"kind":"avail","ts":"%s","branch":"one","head":"%s","model":"demo","status":"ok"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(git -C "$work/one" rev-parse HEAD)" > .git/cr-critic-scores.jsonl || setup "no ledger"
out="$(bash "$work/repo/scripts/handover/cr-scores.sh" --since 2000-01-01T00:00:00Z 2>&1)"
printf '%s\n' "$out"
case "$out" in *'heads with a row: 3; reviewed: 2; not run: quota-exhausted 1'*) ;; *) no "the count does not give every head its result" ;; esac
case "$out" in *'findings per review: 1.0 (minor 2)'*) ;; *) no "the count does not give the findings per review" ;; esac
echo "EVIDENCE-CLAIM holds"

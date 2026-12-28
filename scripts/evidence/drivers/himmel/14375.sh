#!/usr/bin/env bash
# evidence: a judge request for a pull request with an open paperwork gap is refused with that gap and the line that closes it; one with no gap is prepared.
# verify: feature
# mutate: scripts/handover/chief-kit/judge-request-prep.sh::keep=1::+1
# not-shown: a live judge subagent (https://docs.claude.com/en/docs/claude-code/sub-agents), GitHub or the real ready check; the preparation script is started, the pull request, its ready check and the brief writer are stand-ins
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GH_REPO
# shellcheck source=scripts/lib/prim.sh
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
w=$(cd "$w" && pwd) || exit 2
trap 'rm -rf "$w" 2>/dev/null' EXIT
mkdir -p "$w/h" "$w/repo/scripts/handover/chief-kit" "$w/repo/scripts/lib" "$w/bucket" "$w/out" || exit 2
cp scripts/handover/chief-kit/judge-request-prep.sh "$w/repo/scripts/handover/chief-kit/" || exit 2
cp scripts/lib/git-clean.sh "$w/repo/scripts/lib/" || exit 2
export HOME="$w/h" PR_JSON="$w/pr.json" READY_TEXT="$w/ready.txt"

cd "$w/repo" || exit 2
git init -q -b main . || exit 2
git config user.email t@t && git config user.name t && git config commit.gpgsign false || exit 2
cat > scripts/lib/gh-read.sh <<'SH'
#!/usr/bin/env bash
cat "$PR_JSON"
SH
chmod +x scripts/lib/gh-read.sh
cat > scripts/handover/chief-kit/ready-check.sh <<'SH'
cat "$READY_TEXT"
grep -q '^\[FAIL\]' "$READY_TEXT" && exit 1
exit 0
SH
cat > scripts/handover/chief-kit/gen-judge-brief.py <<'PY'
import json
print(json.dumps({"prompt": "judge it", "model": "m", "subagent_type": "judge"}))
PY
git add -A && git commit -q -m base || exit 2
head=$(git rev-parse HEAD) || exit 2
key=HIMMEL
printf '{"headRefOid":"%s","headRefName":"feat","isCrossRepository":true,"title":"feat(x): [%s-9001] a change"}\n' "$head" "$key" > "$PR_JSON"

ask() {
    bash scripts/handover/chief-kit/judge-request-prep.sh 1 "$head" --chief c --bucket "$w/bucket" --out-dir "$w/out" > "$w/ask.out" 2>&1
    rc=$?
}

printf '[FAIL] 7. body: no ticket coverage\n  the-line-that-closes-it\nREADY-CHECK FAIL\n' > "$READY_TEXT"
ask
printf 'a request with an open gap: rc=%s\n' "$rc"
if [ "$rc" != 1 ] || ! grep -qF '[FAIL] 7.' "$w/ask.out" || ! grep -qF 'the-line-that-closes-it' "$w/ask.out"; then
    fail "a request with an open gap was not refused with the gap and the line that closes it"
fi

printf 'READY-CHECK PASS\n' > "$READY_TEXT"
ask
printf 'a request with no gap: rc=%s\n' "$rc"
if [ "$rc" != 0 ] || ! grep -qF 'JUDGE-PREP' "$w/ask.out"; then
    fail "a request with no gap was not prepared"
fi
echo 'EVIDENCE-CLAIM holds'

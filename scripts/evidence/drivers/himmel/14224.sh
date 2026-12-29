#!/usr/bin/env bash
# evidence: a review round and a judge brief do not start for a change whose packet names no real use at the head, or gives its changed test no run line; with both written they start.
# verify: feature
# mutate: scripts/cr/real-use.py::+ test_run_faults(found.get('test runs'), tests)
# not-shown: a live judge subagent (https://docs.claude.com/en/docs/claude-code/sub-agents) or a real review panel; the round is started, no model is asked
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY HIMMEL_BUCKET_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY CLAUDECODE
# shellcheck source=scripts/lib/prim.sh
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
w=$(cd "$w" && pwd) || exit 2
trap 'rm -rf "$w" 2>/dev/null' EXIT
mkdir -p "$w/home" "$w/handovers" "$w/repo" "$w/bin" || exit 2
cp -R scripts docs "$w/repo/" || exit 2
repo="$w/repo"
export HOME="$w/home" HANDOVER_DIR="$w/handovers" USER_SLUG=u HIMMEL_REPO="$repo"
export HIMMEL_SECRETS_KEYRING=off

cat > "$w/bin/gh" <<'STUB' || exit 2
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    'api repos/{owner}/{repo}') echo main ;;
    'api repos/{owner}/{repo}/compare/'*) echo ahead ;;
    *) exit 1 ;;
esac
STUB
cat > "$w/bin/judge-gh" <<'STUB' || exit 2
#!/usr/bin/env bash
echo "$JG_HEAD feat false"
STUB
printf 'console.log("");\n' > "$w/jira.js" || exit 2
chmod +x "$w/bin/gh" "$w/bin/judge-gh" || exit 2
export PATH="$w/bin:$PATH"

git init -q -b main "$repo" && cd "$repo" || exit 2
git config user.email t@t && git config user.name t && git config commit.gpgsign false || exit 2
# shellcheck source=scripts/lib/go-gate.sh
. scripts/lib/go-gate.sh || exit 2
go_key_ensure || exit 2
printf 'review-packet.md\n' > .gitignore
git add -A && git commit -q -m base && git update-ref refs/remotes/origin/main HEAD || exit 2
git checkout -q -b feat && printf 'echo ok\n' > scripts/test-thing.sh || exit 2
git add scripts/test-thing.sh && git commit -q -m feature || exit 2
head=$(git rev-parse HEAD) || exit 2
printf 'run of %s\nthe tool printed the new line\n' "$head" > "$w/use.log" || exit 2

real_use() {
    printf '## real use\nmachine: a test machine\ncommand: bash scripts/x.sh\nlog: %s\neffect: it printed the new line.\nseen: printed the new line\n' "$w/use.log"
}

start() {
    bash scripts/cr/review-round.sh start --branch feat --head "$head" > "$w/start.out" 2>&1
    start_rc=$?
}

judge() {
    printf '{"qid": "j%sa", "ticket": "ACME-1", "pr": %s, "head": "%s", "question": "Is the change right?", "reason": "A protected change needs a judge.", "prior": "ACME-2. Source: none.", "tier": {"category": "unverified-finding", "reason": "a finding the chief could not verify"}}\n' \
        "$1" "$1" "$head" > "$w/spec.json" || exit 2
    env JG_HEAD="$head" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-policy.json" \
        HIMMEL_CEILINGS_LEDGER="$w/no-ledger.tsv" BRIEF_LINT_JIRA_CLI="$w/jira.js" GEN_JUDGE_BRIEF_GH="$w/bin/judge-gh" \
        GEN_JUDGE_BRIEF_INTERACTION=off GEN_JUDGE_BRIEF_REMOTE="$repo" \
        python3 scripts/handover/chief-kit/gen-judge-brief.py "$w/spec.json" \
        --chief HIMMEL-nextleg-2026-12-24A-x-chief --dispatch-json > "$w/judge.out" 2> "$w/judge.err"
    judge_rc=$?
}

refused() {
    local lacking=$1 word=$2 pr=$3
    start
    printf 'round start, %s: rc=%s\n' "$lacking" "$start_rc"
    if [ "$start_rc" != 8 ] || ! grep -qF -- "$word" "$w/start.out"; then
        fail "a round was not refused for a change $lacking"
    fi
    judge "$pr"
    printf 'judge brief, %s: rc=%s\n' "$lacking" "$judge_rc"
    if [ "$judge_rc" != 1 ] || ! grep -qF -- "$word" "$w/judge.err"; then
        fail "a judge brief was not refused for a change $lacking"
    fi
}

rm -f review-packet.md
refused 'with no packet' 'real use' 1

real_use > review-packet.md || exit 2
refused 'whose changed test has no run line' 'scripts/test-thing.sh' 2
echo 'the refusal names the test'

{ printf '## test runs\n- test-thing.sh green 0123abcd\n'; real_use; } > review-packet.md || exit 2
judge 3
printf 'judge brief, with real use and run line: rc=%s\n' "$judge_rc"
[ "$judge_rc" = 0 ] || fail "no judge brief for a complete packet"
start
printf 'round start, with real use and run line: rc=%s\n' "$start_rc"
[ "$start_rc" = 0 ] || fail "no round for a complete packet"
printf 'round started: %s\n' "$(tail -n 1 "$w/start.out")"
echo 'EVIDENCE-CLAIM holds'

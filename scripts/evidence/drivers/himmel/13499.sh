#!/usr/bin/env bash
# evidence: the ready check refuses a T3 Code agent's change while a ticket comment newer than the agent's thread has no TICKET-SEEN line in the pull request body or a worker doc, and passes it with the line in the body
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::! check_ticket_comments_t3 "$key" || return 0
# not-shown: a real pull request on GitHub; the answers of gh and jira are made up (https://github.com/cli/cli is not run)
# not-shown: the unreadable start record and --only 7, covered by scripts/handover/chief-kit/test-ready-check-k.sh (https://github.com/yotamleo-org/Himmel)
set -u

kit="scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bash -c '
. "$(dirname "$0")/tests/testlib-ready-check.sh"
tid="thread:delegated-task:t3-agent"
mkdir -p "$tmp/t3-home/.config/himmel" "$tmp/t3-data"
printf "a%.0s" {1..64} > "$tmp/t3-home/.config/himmel/go-hmac.key"
python3 -I -c "import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute(\"CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, created_at TEXT)\")
con.execute(\"INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)\", (sys.argv[2], \"2026-11-24T09:00:00.000Z\"))
con.commit()" "$tmp/t3-data/statev2.sqlite" "$tid"
printf "%s\n" "#!/usr/bin/env bash" "[ \"\$1\" = comments ] || exec \"$tmp/bin/jira-stub\" \"\$@\"" "cat \"$tmp/comments.json\"" > "$tmp/bin/jira-c"
chmod +x "$tmp/bin/jira-c"
printf "%s" "[{\"id\":\"10001\",\"created\":\"2026-11-24T12:30:00.000+0100\",\"author\":\"chief\",\"body\":\"widen the writes\"}]" > "$tmp/comments.json"
git -C "$REPO" checkout -q -B "feat/$kpl-100-thing" "$SHA"
export HANDOVER_DIR="$tmp/no-docs" T3_USERDATA="$tmp/t3-data"
line() {
    reset_stubs
    HOME="$tmp/t3-home" bash "$(dirname "$SCRIPT")/../../cr/set-impl-family.sh" --model claude-opus-5-5 --source "t3:$tid" --actor launcher --worktree "$REPO" >/dev/null || exit 1
    local rc=0 out
    out=$(STUB_BODY="$1" RUN_HOME="$tmp/t3-home" RUN_JIRA_CMD="$tmp/bin/jira-c" run 2>&1) || rc=$?
    echo "rc=$rc $(grep -m1 -F "] 21. " <<<"$out")"
}
bare=$(line "$GREEN_BODY")
seen=$(line "$GREEN_BODY"'"'"'\nTICKET-SEEN 10001 widened\n'"'"')
echo "without the line: $bare"
echo "with the line: $seen"
[[ $bare == "rc=1 [FAIL] 21. "*"comment 10001"*"newer than the agent"* && $seen == "rc=0 [PASS] 21. "* ]] || { echo "EVIDENCE-CLAIM fails: the two lines above"; exit 1; }
echo "EVIDENCE-CLAIM holds"
' "$PWD/$kit/evidence-13499"

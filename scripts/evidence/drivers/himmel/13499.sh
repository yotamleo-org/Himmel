#!/usr/bin/env bash
# evidence: with no launch record the ready check refuses a change while a ticket comment written after the branch's last own commit has no TICKET-SEEN line in the pull request body or a worker doc, and passes it with the line in the body
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::[ -n "$launched" ] || { check_ticket_comments_commits "$key" ${args[@]+"${args[@]}"}; return 0; }
# not-shown: a real pull request on GitHub; the answers of gh and jira are made up (https://github.com/cli/cli is not run)
# not-shown: the warning cases and --only 7, covered by scripts/handover/chief-kit/test-ready-check-k.sh (https://github.com/yotamleo-org/Himmel)
set -u

kit="scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bash -c '
. "$(dirname "$0")/tests/testlib-ready-check.sh"
printf "%s\n" "#!/usr/bin/env bash" "[ \"\$1\" = comments ] || exec \"$tmp/bin/jira-stub\" \"\$@\"" "cat \"$tmp/comments.json\"" > "$tmp/bin/jira-c"
chmod +x "$tmp/bin/jira-c"
printf "%s" "[{\"id\":\"10001\",\"created\":\"2099-01-01T12:30:00.000+0100\",\"author\":\"chief\",\"body\":\"widen the writes\"}]" > "$tmp/comments.json"
export HANDOVER_DIR="$tmp/no-docs"
line() {
    reset_stubs
    local rc=0 out
    out=$(STUB_BODY="$1" RUN_JIRA_CMD="$tmp/bin/jira-c" run 2>&1) || rc=$?
    echo "rc=$rc $(grep -m1 -F "] 21. " <<<"$out")"
}
bare=$(line "$GREEN_BODY")
seen=$(line "$GREEN_BODY"'"'"'\nTICKET-SEEN 10001 widened\n'"'"')
echo "without the line: $bare"
echo "with the line: $seen"
[[ $bare == "rc=1 [FAIL] 21. "*"comment 10001"*"written after the branch"* && $seen == "rc=0 [PASS] 21. "* ]] || { echo "EVIDENCE-CLAIM fails: the two lines above"; exit 1; }
echo "EVIDENCE-CLAIM holds"
' "$PWD/$kit/evidence-13499"

#!/usr/bin/env bash
# test-session-note.sh — focused tests for render_session_note's Summary heuristic
#. The mechanical Summary must drop LEADING preamble/meta lines
# (system-reminder reactions, bare acknowledgments) without dropping substantive
# content once it begins. bash 3.2-safe. Run: bash scripts/lib/test-session-note.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/session-note.sh"
command -v render_session_note >/dev/null 2>&1 || { echo "FATAL: render_session_note not defined"; exit 2; }

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

summary_of() {
    REPO_NAME="r" BRANCH="b" WORKTREE_ABS="/w" FILES_COUNT=0 FILES_RAW="" \
    NOW_ISO="2026-06-20T08:00:00Z" DURATION_MINUTES=1 SESSION_ID="s" SOURCE="live" \
    TRANSCRIPT_READABLE=1 KEPT_COMMANDS="" LAST_ASSISTANT="$1" render_session_note \
        | awk '/^## Summary$/{f=1;next} f&&/^## /{exit} f&&NF{print}'
}

out="$(summary_of "I'll ignore the TaskCreate reminder for now.
Fixed the off-by-one in the parser.
Added a regression test.")"
if printf '%s' "$out" | grep -q 'Fixed the off-by-one'; then pass "F2: substantive line surfaced"; else fail "F2: substantive line missing"; fi
if printf '%s' "$out" | grep -qi 'TaskCreate reminder'; then fail "F2: preamble reminder line leaked into Summary"; else pass "F2: leading TaskCreate-reminder preamble dropped"; fi

out="$(summary_of "Reminder banner shipped to prod.
Wired the cron job.")"
if printf '%s' "$out" | grep -q 'Reminder banner shipped'; then pass "F2: leading 'reminder'-only line kept"; else fail "F2: leading 'reminder'-only line wrongly dropped"; fi
out="$(summary_of "TaskCreate was wired into the job queue.
Added retries.")"
if printf '%s' "$out" | grep -q 'TaskCreate was wired'; then pass "F2: leading 'TaskCreate'-only line kept (gptoss-1)"; else fail "F2: leading 'TaskCreate'-only line wrongly dropped"; fi

ack_line="OKAY.   "
out="$(summary_of "${ack_line}
Wired the webhook handler.")"
if [ "$(printf '%s\n' "$out" | head -n1)" = "Wired the webhook handler." ]; then pass "F2: uppercase ack w/ trailing space dropped (case-insensitive, ws-tolerant)"; else fail "F2: 'OKAY.   ' not dropped (twin-divergence regression)"; fi

out="$(summary_of "Sure.
Implemented the cache layer and wired it into the resolver.")"
if printf '%s' "$out" | grep -q 'Implemented the cache layer'; then pass "F2: content after bare-ack kept"; else fail "F2: content after bare-ack dropped"; fi
first="$(printf '%s\n' "$out" | head -n1)"
if [ "$first" = "Sure." ]; then fail "F2: bare 'Sure.' leaked as first line"; else pass "F2: bare acknowledgment dropped"; fi

out="$(summary_of "Refactored the scheduler.
Added a reminder banner to the UI.")"
if printf '%s' "$out" | grep -q 'reminder banner'; then pass "F2: non-leading 'reminder' line preserved"; else fail "F2: wrongly dropped a substantive 'reminder' line"; fi

out="$(summary_of "Sure.
Okay.")"
if printf '%s' "$out" | grep -q 'Transcript unavailable; auto-summary not generated'; then pass "F2: all-preamble turn falls back to honest unavailable"; else fail "F2: all-preamble produced bogus summary"; fi

out="$(summary_of "Implemented the session-transcript and session-note libs.
Extracted parsing into scripts/lib/session-transcript.sh.")"
if [ "$(printf '%s\n' "$out" | head -n1)" = "Implemented the session-transcript and session-note libs." ]; then pass "F2: clean turn unchanged (first line preserved)"; else fail "F2: clean turn altered"; fi

render_note() {
    REPO_NAME="r" BRANCH="b" WORKTREE_ABS="/w" FILES_COUNT=0 FILES_RAW="" \
    NOW_ISO="2026-06-20T08:00:00Z" DURATION_MINUTES=1 SESSION_ID="s" SOURCE="claude-backfill" \
    TRANSCRIPT_READABLE=1 KEPT_COMMANDS="" LAST_ASSISTANT="$1" render_session_note
}

out="$(FINAL_TURN="Blocked on the lock." render_note "Early line.
Blocked on the lock." | awk '/^## Summary$/{f=1;next} f&&/^## /{exit} f&&NF{print}')"
if [ "$out" = "Blocked on the lock." ]; then pass "final turn wins over the multi-turn tail"; else fail "final turn did not win (got: $out)"; fi

out="$(FINAL_TURN="" render_note "Only line." | awk '/^## Summary$/{f=1;next} f&&/^## /{exit} f&&NF{print}')"
if [ "$out" = "Only line." ]; then pass "an empty final turn falls back to the assistant tail"; else fail "no fallback (got: $out)"; fi

. "$HERE/session-transcript.sh"
sb="$(mktemp -d -t sn12844.XXXXXX)" || exit 1
cat > "$sb/t.jsonl" <<'JSONL'
{"timestamp":"2026-06-20T00:00:00Z","message":{"role":"user","content":"go"}}
{"timestamp":"2026-06-20T00:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"Starting."},{"type":"tool_use","name":"Edit","input":{"file_path":"/w/a.txt"}},{"type":"tool_use","name":"Write","input":{"file_path":"/w/b.txt"}},{"type":"tool_use","name":"Read","input":{"file_path":"/w/c.txt"}}]}}
partial record
{"timestamp":"2026-06-20T00:02:00Z","message":{"role":"assistant","content":[{"type":"tool_use","name":"MultiEdit","input":{"file_path":"/w/a.txt"}},{"type":"tool_use","name":"NotebookEdit","input":{"notebook_path":"/w/n.ipynb"}}]}}
{"timestamp":"2026-06-20T00:03:00Z","message":{"role":"assistant","content":[{"type":"text","text":"All done."}]}}
JSONL
parse_session_transcript "$sb/t.jsonl"
if [ "$EDITED_PATHS" = "$(printf '/w/a.txt\n/w/b.txt\n/w/n.ipynb')" ] && [ "$FINAL_TURN" = "All done." ] && [ "$TRANSCRIPT_FORMAT" = claude ]; then
    pass "parser: edited paths deduped in order, reads skipped, final turn is the last text"
else
    fail "parser output wrong (paths: $EDITED_PATHS | final: $FINAL_TURN)"
fi
note="$(render_note "$LAST_ASSISTANT")"
if printf '%s\n' "$note" | grep -Fxq 'files_touched: 3' && printf '%s\n' "$note" | grep -Fxq -- "- \`/w/n.ipynb\`" &&
    [ "$(printf '%s\n' "$note" | awk '/^## Summary$/{f=1;next} f&&/^## /{exit} f&&NF{print}')" = "All done." ]; then
    pass "backfill call shape (no FILES_RAW) renders the parser's edited paths and final turn"
else
    fail "backfill call shape lost the edited paths or the final turn"
fi
rm -f "$sb/t.jsonl"
rmdir "$sb"

note="$(FILES_RAW="" COMMITS_RAW="abc1234 feat: x" render_note "x")"
if printf '%s\n' "$note" | grep -Fxq -- "- commit \`abc1234\` \`feat: x\`"; then pass "commit lines render after the files"; else fail "commit line missing"; fi

tok="R-$(printf 'aB%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)"
note="$(FINAL_TURN="" COMMITS_RAW="abc1234 relay $tok" FILES_RAW="$tok.txt" FILES_COUNT=1 render_note "Sent $tok to the child.")"
if ! printf '%s\n' "$note" | grep -Fq "$tok" && printf '%s\n' "$note" | grep -Fxq 'Sent [nonce] to the child.' &&
    printf '%s\n' "$note" | grep -Fq '[nonce].txt' && printf '%s\n' "$note" | grep -Fq 'relay [nonce]'; then
    pass "a retask token is hidden in every section"
else
    fail "a retask token reached the note"
fi

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "SOME FAILED"; exit 1

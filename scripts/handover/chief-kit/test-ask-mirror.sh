#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail
unset T3CODE_THREAD_ID

KIT="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$KIT/../../.." && pwd)"
SCRIPT="$REPO/scripts/handover/ask-mirror.sh"
# shellcheck source=../../lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null

pass=0; fail=0
check() {
    if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok   %s\n' "$1"
    else fail=$((fail+1)); printf '  FAIL %s\n       got:  %s\n       want: %s\n' "$1" "$2" "$3"; fi
}

digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
    else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-ask-mirror.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
HANDOVER_DIR="$TMP/handover"; XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$HANDOVER_DIR/.locks/queue" "$XDG_RUNTIME_DIR/himmel-queue-lock"
export HANDOVER_DIR XDG_RUNTIME_DIR

CHIEF_DOC="$HANDOVER_DIR/FIX-nextleg-chief.md"
WORKER_DOC="$HANDOVER_DIR/FIX-worker-W1.md"
printf 'chief doc\n' > "$CHIEF_DOC"; printf 'worker doc\n' > "$WORKER_DOC"
mkdir -p "$HANDOVER_DIR/.locks/queue/FIX-nextleg-chief.lock" "$HANDOVER_DIR/.locks/queue/FIX-worker-W1.lock"
printf '{"handover":"%s"}\n' "$CHIEF_DOC" > "$HANDOVER_DIR/.locks/queue/FIX-nextleg-chief.lock/owner.json"
printf '{"handover":"%s"}\n' "$WORKER_DOC" > "$HANDOVER_DIR/.locks/queue/FIX-worker-W1.lock/owner.json"
: > "$XDG_RUNTIME_DIR/himmel-queue-lock/$(digest_of "chief-sid|$CHIEF_DOC").tok"
: > "$XDG_RUNTIME_DIR/himmel-queue-lock/$(digest_of "worker-sid|$WORKER_DOC").tok"

CALLS="$TMP/calls.log"
STUB="$TMP/route-stub.sh"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
out=""; for a in "$@"; do out="$out|$(printf '%s' "$a" | awk 'BEGIN{ORS="\\n"} {print}' | sed 's/\\n$//')"; done
printf '%s\n' "${out#|}" | sed -E 's/\|ask-[0-9a-f]{16}/|ask-K/' >> "$ASK_MIRROR_TEST_CALLS"
printf '%s\n' "$5" >> "$ASK_MIRROR_TEST_IDS"
printf '%s\n' "${CHIEF_ROUTE_RECEIPT_WAIT_SEC:-unset}" >> "$ASK_MIRROR_TEST_WAIT"
[ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
[ "${ASK_MIRROR_TEST_FAIL_CODE:-0}" = 1 ] && [ "$(wc -l < "$ASK_MIRROR_TEST_CALLS" | tr -d ' ')" -eq 2 ] && { echo "stub: the command failed" >&2; exit 1; }
[ "${ASK_MIRROR_TEST_FAIL:-0}" = 1 ] && { echo "stub: send failed" >&2; exit 1; }
[ "${ASK_MIRROR_TEST_FAIL_FIRST:-0}" = 1 ] && [ "$(wc -l < "$ASK_MIRROR_TEST_CALLS" | tr -d ' ')" -eq 1 ] && { echo "stub: first send failed" >&2; exit 1; }
printf '%s\n' "${T3CODE_THREAD_ID:-unset}" >> "$ASK_MIRROR_TEST_THREAD"
echo escalate
EOF
chmod +x "$STUB"
IDS="$TMP/ids.log"; WAITS="$TMP/waits.log"
export ASK_MIRROR_TEST_THREAD="$TMP/thread.log"
export ASK_MIRROR_ROUTE="$STUB" ASK_MIRROR_TEST_CALLS="$CALLS" ASK_MIRROR_TEST_IDS="$IDS" ASK_MIRROR_TEST_WAIT="$WAITS"

payload() { jq -cn --arg s "$1" --arg m "$2" '{session_id:$s, hook_event_name:"Stop", stop_hook_active:false, last_assistant_message:$m}'; }
run() { : > "$CALLS"; : > "$IDS"; : > "$WAITS"; payload "$1" "$2" | bash "$SCRIPT" > "$TMP/out"; echo "rc=$?" > "$TMP/rc"; [ "$(cat "$TMP/rc")" = rc=0 ] || check "the mirror ran clean on: $2" "$(cat "$TMP/rc")" "rc=0"; }
ncalls() { if [ -s "$CALLS" ]; then wc -l < "$CALLS" | tr -d ' '; else echo 0; fi; }

ASK='Status: two PRs merged.

Needs you: approve the bypass for the station restart. Blocks: the bridge fix.
Reply yes to run it.

Done for now.'

echo "R1: a chief reply with a Needs you: block posts it"
run chief-sid "$ASK"
check "R1 rc 0" "$(cat "$TMP/rc")" "rc=0"
check "R1 stdout stays empty" "$(cat "$TMP/out")" ""
check "R1 one post" "$(ncalls)" "1"
check "R1 posted the block as written, kind chief-ask, to operator" "$(cat "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K|--doc|$CHIEF_DOC|--kind|chief-ask|operator|Needs you: approve the bypass for the station restart. Blocks: the bridge fix.\nReply yes to run it."

echo "R2: a reply with no ask posts nothing"
run chief-sid "All merged. Waiting on two workers."
check "R2 no post" "$(ncalls)" "0"

echo "R3: the same ask twice posts once"
run chief-sid "$ASK"
check "R3 repeat posts nothing" "$(ncalls)" "0"

echo "R4: a changed ask is sent again"
run chief-sid "Needs you: approve the bypass for the station restart, now for two hosts."
check "R4 changed ask posts" "$(ncalls)" "1"

echo "R5: a worker posts nothing"
run worker-sid "Needs you: something a worker wrote."
check "R5 worker posts nothing" "$(ncalls)" "0"
run judge-sid "Needs you: something a judge wrote."
check "R5 unknown session posts nothing" "$(ncalls)" "0"

echo "R6: a code goes alone in its own message right after the ask"
CODE_ASK='Needs you: type this code to approve the merge.

```
GO-7731
```'
run chief-sid "$CODE_ASK"
check "R6 two posts" "$(ncalls)" "2"
check "R6 first is the ask without the code" "$(sed -n 1p "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K|--doc|$CHIEF_DOC|--kind|chief-ask|operator|Needs you: type this code to approve the merge."
check "R6 second is the code alone" "$(sed -n 2p "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K-code|--doc|$CHIEF_DOC|--kind|chief-ask|operator|\`\`\`\\nGO-7731\\n\`\`\`"

echo "R7: a failed post leaves an owed row and is retried next time"
export ASK_MIRROR_TEST_FAIL=1
run chief-sid "Needs you: sign the release notes."
check "R7 rc 0 (never blocks the stop)" "$(cat "$TMP/rc")" "rc=0"
check "R7 tried once" "$(ncalls)" "1"
owed="$HANDOVER_DIR/owed.jsonl"
check "R7 owed row written in the chief's bucket" \
    "$(jq -r 'select(.op=="add") | .kind + " " + .chief + " " + .text' "$owed" 2>/dev/null)" \
    "step FIX-nextleg-chief Telegram ask not delivered, check the bridge: Needs you: sign the release notes."
run chief-sid "Needs you: sign the release notes."
check "R7 retry adds no second owed row" "$(jq -r 'select(.op=="add") | .id' "$owed" 2>/dev/null | wc -l | tr -d ' ')" "1"
unset ASK_MIRROR_TEST_FAIL
run chief-sid "Needs you: sign the release notes."
check "R7 posts once the send works" "$(ncalls)" "1"

echo "R8: with no last_assistant_message the reply is read from the transcript"
TR="$TMP/transcript.jsonl"
{
    jq -cn '{type:"user", message:{role:"user", content:"status?"}}'
    jq -cn '{type:"assistant", message:{role:"assistant", content:[{type:"text", text:"Checking."},{type:"tool_use", id:"t1", name:"Bash", input:{}}]}}'
    jq -cn '{type:"user", message:{role:"user", content:[{type:"tool_result", tool_use_id:"t1", content:"ok"}]}}'
    jq -cn '{type:"assistant", message:{role:"assistant", content:[{type:"text", text:"Needs you: pick the release day."}]}}'
} > "$TR"
: > "$CALLS"
jq -cn --arg t "$TR" '{session_id:"chief-sid", hook_event_name:"Stop", stop_hook_active:false, transcript_path:$t}' | bash "$SCRIPT"
check "R8 transcript ask posted" "$(cat "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K|--doc|$CHIEF_DOC|--kind|chief-ask|operator|Needs you: pick the release day."

echo "R9: junk payload exits 0 and posts nothing"
: > "$CALLS"
printf 'not json' | bash "$SCRIPT"; rc=$?
check "R9 rc 0" "$rc" "0"
check "R9 no post" "$(ncalls)" "0"

owed_rows() { jq -r 'select(.op=="add") | .text' "$owed" 2>/dev/null | grep -c "$1" || true; }
posted_text() { sed -E 's/^.*\|operator\|//' "$CALLS"; }
POSTED="$HANDOVER_DIR/.ask-mirror/FIX-nextleg-chief.posted"

echo "R10: a spent budget cuts the run off and owes the blocks that did not post"
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    export ASK_MIRROR_BUDGET_SEC=2 STUB_SLEEP=3
    t0=$SECONDS
    run chief-sid "$(printf 'Needs you: R10 one.\n\nNeeds you: R10 two.\n\nNeeds you: R10 three.\n\nNeeds you: R10 four.')"
    elapsed=$((SECONDS - t0))
    unset ASK_MIRROR_BUDGET_SEC STUB_SLEEP
    check "R10 one stub call, cut off by the timeout" "$(ncalls)" "1"
    check "R10 four owed rows" "$(owed_rows 'R10 ')" "4"
    check "R10 the run ends in under 6 s" "$([ "$elapsed" -lt 6 ] && echo yes || echo "no ($elapsed s)")" "yes"
else
    echo "  skip R10: no timeout binary"
fi

echo "R11: after a failed post the rest still post, with no receipt wait"
unset CHIEF_ROUTE_RECEIPT_WAIT_SEC
export ASK_MIRROR_TEST_FAIL_FIRST=1
run chief-sid "$(printf 'Needs you: R11 one.\n\nNeeds you: R11 two.\n\nNeeds you: R11 three.\n\nNeeds you: R11 four.')"
unset ASK_MIRROR_TEST_FAIL_FIRST
check "R11 four calls" "$(ncalls)" "4"
check "R11 the first call keeps the receipt wait, the three later ones carry 0" "$(tr '\n' ' ' < "$TMP/waits.log")" "unset 0 0 0 "
check "R11 the first block has an owed row" "$(owed_rows 'R11 one')" "1"
check "R11 the later blocks have none" "$(owed_rows 'R11 [ttf]')" "0"

echo "R12: a renumbered restatement posts once, with its first number"
run chief-sid "1. Needs you: R12 X"
check "R12 first posts" "$(ncalls)" "1"
check "R12 the post begins at its list number" "$(posted_text)" "1. Needs you: R12 X"
run chief-sid "2.  Needs you: R12 X"
check "R12 the renumbered, respaced restatement posts nothing" "$(ncalls)" "0"

echo "R13: a code-less restatement of a sent ask posts nothing"
R13_ASK=$'Needs you: R13 X\n\n```\nGO-13\n```'
run chief-sid "$R13_ASK"
check "R13 the ask and its code post" "$(ncalls)" "2"
run chief-sid "Needs you: R13 X"
check "R13 the code-less restatement posts nothing" "$(ncalls)" "0"

echo "R14: a restatement of a pending post reuses its owed id and text"
export ASK_MIRROR_TEST_FAIL_FIRST=1
run chief-sid "1. Needs you: R14 X"
unset ASK_MIRROR_TEST_FAIL_FIRST
first_id="$(cat "$IDS")"; first_text="$(posted_text)"
run chief-sid "3. Needs you: R14 X"
check "R14 the restatement posts again (the first never landed)" "$(ncalls)" "1"
check "R14 same owed id" "$(cat "$IDS")" "$first_id"
check "R14 same text, with the first number" "$(posted_text)" "$first_text"
check "R14 that text is the first one" "$first_text" "1. Needs you: R14 X"

echo "R15: every posted ask is one chief-route records for reply binding"
if command -v bun >/dev/null 2>&1; then
    printf 'import { recordAsk } from "%s/scripts/telegram/chief-route.ts";\nawait recordAsk(process.argv[2], 1, process.argv[3]);\n' "$REPO" > "$TMP/rec.ts"
    run chief-sid "$(printf '1. Needs you: R15 A\n\n- Needs you: R15 B')"
    check "R15 two posts" "$(ncalls)" "2"
    ROUTE_ROOT="$TMP/route-root"; mkdir -p "$ROUTE_ROOT"
    while IFS= read -r text; do bun "$TMP/rec.ts" "$ROUTE_ROOT" "$text" >/dev/null 2>&1; done <<EOF
$(posted_text)
EOF
    check "R15 each posted text adds one ask row" "$(wc -l < "$ROUTE_ROOT/consoles/asks.ndjson" 2>/dev/null | tr -d ' ')" "2"
else
    echo "  skip R15: no bun"
fi

echo "R16: the .posted store holds every ask as the phone shows it"
run chief-sid "$(printf '1. Needs you: R16 A\n\n2. Needs you: R16 B')"
check "R16 two posts in the first run" "$(ncalls)" "2"
run chief-sid "$(printf '1. Needs you: R16 B\n\n2. Needs you: R16 C')"
check "R16 one post (C) in the second run" "$(ncalls)" "1"
check "R16 the store lists two files that start with 2., the texts of B and C" \
    "$(grep -h '^2\. Needs you: R16' "$POSTED"/* 2>/dev/null | sort | tr '\n' ' ')" "2. Needs you: R16 B 2. Needs you: R16 C "

echo "R17: a reply that only names the marker mid-line posts nothing"
run chief-sid "Status: Needs you: R17 A"
check "R17 a mid-line marker after a label posts nothing, rc 0" "$(ncalls) $(cat "$TMP/rc")" "0 rc=0"
run chief-sid "The hook looks for the Needs you: marker at the start of a line."
check "R17 a marker named in prose posts nothing, rc 0" "$(ncalls) $(cat "$TMP/rc")" "0 rc=0"
run chief-sid "$(printf 'All merged.\n\nSee the Needs you: line above.\nNothing else.')"
check "R17 a marker named in a later line posts nothing, rc 0" "$(ncalls) $(cat "$TMP/rc")" "0 rc=0"
run chief-sid $' Needs you: R17 nbsp'
check "R17 a line led by a non-breaking space is not a marker line, rc 0" "$(ncalls) $(cat "$TMP/rc")" "0 rc=0"
run chief-sid "Needs you: R17 start"
check "R17 control: the marker at the start of a line posts" "$(ncalls)" "1"
run chief-sid "4. Needs you: R17 numbered"
check "R17 control: the marker after a list number posts" "$(ncalls)" "1"
run chief-sid "- Needs you: R17 bullet"
check "R17 control: the marker after a bullet posts" "$(ncalls)" "1"

echo "R18: a bang line after the ask, past a blank line, goes alone in its own message"
run chief-sid $'Needs you: R18 paste the next line into a terminal and tell me done.\n\n! bash /home/u/r18.sh --apply\n\nDone for now.'
check "R18 two posts" "$(ncalls)" "2"
check "R18 first is the ask without the line" "$(sed -n 1p "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K|--doc|$CHIEF_DOC|--kind|chief-ask|operator|Needs you: R18 paste the next line into a terminal and tell me done."
check "R18 second is the line alone" "$(sed -n 2p "$CALLS")" \
    "reply|--chief|FIX-nextleg-chief|--owed|ask-K-code|--doc|$CHIEF_DOC|--kind|chief-ask|operator|\`\`\`\\n! bash /home/u/r18.sh --apply\\n\`\`\`"

echo "R19: a bang line right under the ask is not folded into the ask"
run chief-sid $'Needs you: R19 paste the next line.\n! bash /home/u/r19.sh'
check "R19 two posts" "$(ncalls)" "2"
check "R19 first is the ask alone" "$(posted_text | sed -n 1p)" "Needs you: R19 paste the next line."
check "R19 second is the line alone" "$(posted_text | sed -n 2p)" '```\n! bash /home/u/r19.sh\n```'

echo "R20: an indented command block after the ask goes alone, dedented"
run chief-sid $'Needs you: R20 run the commands below.\n\n    bash /home/u/r20a.sh\n    bash /home/u/r20b.sh\n\nDone for now.'
check "R20 two posts" "$(ncalls)" "2"
check "R20 first is the ask alone" "$(posted_text | sed -n 1p)" "Needs you: R20 run the commands below."
check "R20 second is both commands, dedented" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nbash /home/u/r20a.sh\nbash /home/u/r20b.sh\n```'

echo "R21: an indented list item under the ask stays in the ask"
run chief-sid $'Needs you: R21 pick one.\n    - option A\n    - option B'
check "R21 one post" "$(ncalls)" "1"
check "R21 both options stay in the ask" "$(posted_text)" 'Needs you: R21 pick one.\n - option A\n - option B'

echo "R22: a blank line and a list-looking line inside an indented command block stay in the command"
run chief-sid $'Needs you: R22 paste the block below.\n\n    cat <<EOF\n    one\n\n    - two\n    EOF\n\nDone for now.'
check "R22 two posts" "$(ncalls)" "2"
check "R22 second is the whole block" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\ncat <<EOF\none\n\n- two\nEOF\n```'

echo "R23: a longer fence holds a shorter one, and the first line keeps its indentation"
run chief-sid $'Needs you: R23 paste the block below.\n\n````\n  indented first\n```\nrest\n````'
check "R23 two posts" "$(ncalls)" "2"
check "R23 second is the block" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '````\n  indented first\n```\nrest\n````'

echo "R24: an indented numbered ask after a command is its own ask"
run chief-sid $'Needs you: R24 first.\n\n    bash /home/u/r24.sh\n\n    2. Needs you: R24 second.'
check "R24 three posts" "$(ncalls)" "3"
check "R24 second is the command alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nbash /home/u/r24.sh\n```'
check "R24 third is the second ask" "$(sed -n 3p "$CALLS" | sed -E 's/^.*\|operator\|//')" '2. Needs you: R24 second.'

echo "R25: a backticked command line, a backticked bang line and a bare code each go alone, as a code block"
run chief-sid $'Needs you: R25 paste the line below.\n\n`bash /home/u/r25.sh`'
check "R25 two posts" "$(ncalls)" "2"
check "R25 second is the command as a code block" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nbash /home/u/r25.sh\n```'
run chief-sid $'Needs you: R25 bang.\n\n`! printf r25`'
check "R25 bang keeps its bang" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! printf r25\n```'
run chief-sid $'Needs you: R25 type this code.\n\nGO-R25-7731\n\nDone for now.'
check "R25 bare code: two posts" "$(ncalls)" "2"
check "R25 bare code goes alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R25-7731\n```'
run chief-sid $'Needs you: R25 prose only.\n\nDone for now.'
check "R25 a prose line after the ask is not code" "$(ncalls)" "1"

echo "R26: a backticked line inside an indented block, a bang continuation and a ticket key after a command"
run chief-sid $'Needs you: R26 paste the block below.\n\n    cat <<EOF\n    `literal`\n    EOF'
check "R26 two posts" "$(ncalls)" "2"
check "R26 the block keeps its backticked line" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\ncat <<EOF\n`literal`\nEOF\n```'
run chief-sid $'Needs you: R26 continued.\n\n! bash /home/u/r26.sh \\\n    --apply'
check "R26 the continuation stays in the command" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r26.sh \\n--apply\n```'
run chief-sid $'Needs you: R26 ticket.\n\n! bash /home/u/r26b.sh\n\nACME-11941'
check "R26 a ticket key is not appended to the command" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r26b.sh\n```'

run chief-sid $'Needs you: R26 direct.\n! bash /home/u/r26c.sh \\\n    --apply'
check "R26 a continuation straight under a bang line stays in the command" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r26c.sh \\n--apply\n```'

run chief-sid $'Needs you: R27 indented here-document.\n\n    cat >README.md <<\'EOF\'\n    ```\n    hello\n    ```\n    EOF\n        ! deeper\n'
check "R27 the fence-like lines and the deeper bang line stay in the command" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '````\ncat >README.md <<'"'"'EOF'"'"'\n```\nhello\n```\nEOF\n    ! deeper\n````'

echo "R28: each bare code goes as its own message, also after a bang command and after a fence"
run chief-sid $'Needs you: R28 type these codes.\n\nGO-R28-7731\n\nGO-R28-8842'
check "R28 three posts" "$(ncalls)" "3"
check "R28 second is the first code alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R28-7731\n```'
check "R28 third is the second code alone" "$(sed -n 3p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R28-8842\n```'
run chief-sid $'Needs you: R28 run, then type.\n\n! bash /home/u/r28.sh\n\nGO-R28-1111\n\nGO-R28-2222'
check "R28 after a bang: four posts" "$(ncalls)" "4"
check "R28 after a bang: the command stays alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r28.sh\n```'
check "R28 after a bang: the last code goes alone" "$(sed -n 4p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R28-2222\n```'
run chief-sid $'Needs you: R28 fence then code.\n\n```\nbash /home/u/r28b.sh\n```\n\nGO-R28-3333'
check "R28 after a fence: three posts" "$(ncalls)" "3"
check "R28 after a fence: the code goes alone" "$(sed -n 3p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R28-3333\n```'

echo "R29: a link on its own line after the ask goes as its own message, unfenced, then a code still goes fenced"
run chief-sid $'Needs you: R29 approve the sign-in.\n\nhttps://example.com/login/device\n\nGO-R29-4455\n\nReply done.'
check "R29 three posts" "$(ncalls)" "3"
check "R29 first is the ask alone" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'Needs you: R29 approve the sign-in.'
check "R29 second is the link alone, no fence" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'https://example.com/login/device'
check "R29 third is the code alone, fenced" "$(sed -n 3p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\nGO-R29-4455\n```'
run chief-sid $'Needs you: R29 prose with a link.\n\nSee https://example.com/x for details.'
check "R29 a link inside prose posts only the ask" "$(ncalls)" "1"

echo "R30: one reply-instruction prose line between the ask and its fenced command stays in the ask, the command goes alone (live miss 10444)"
run chief-sid $'Needs you:\n1. Approve the merge.\n2. Sign the notes.\n\nReply `1 yes 2 yes`, or say no to any.\n\n```\n! bash /home/u/r30.sh --apply\n```'
check "R30 two posts" "$(ncalls)" "2"
check "R30 first is the ask with its Reply line" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'Needs you:\n1. Approve the merge.\n2. Sign the notes.\nReply `1 yes 2 yes`, or say no to any.'
check "R30 second is the command alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r30.sh --apply\n```'
run chief-sid $'Needs you: R30 bang.\n\nReply yes to run it.\n\n! bash /home/u/r30b.sh'
check "R30 bang: two posts" "$(ncalls)" "2"
check "R30 bang: the ask keeps its Reply line" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'Needs you: R30 bang.\nReply yes to run it.'
check "R30 a bang command after the prose line also goes alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r30b.sh\n```'
run chief-sid $'Needs you: R30 negative.\n\nReply yes to run it.\n\nDone for now.'
check "R30 a prose line with no command after it posts only the ask" "$(ncalls)" "1"
check "R30 the ask does not take the unrelated prose" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'Needs you: R30 negative.'
run chief-sid $'1. Needs you: R30 two prose lines.\n\nReply yes to run it.\n\nThen wait for me.\n\n```\n! bash /home/u/r30c.sh\n```\n\n2. Needs you: R30 the next one.\n\n```\n! bash /home/u/r30d.sh\n```'
check "R30 two prose lines before a command: both asks and both commands go out" "$(ncalls)" "4"
check "R30 the prose stays with its ask" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" '1. Needs you: R30 two prose lines.\nReply yes to run it.\nThen wait for me.'
check "R30 its command goes alone" "$(sed -n 2p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r30c.sh\n```'
check "R30 the second ask keeps its own command" "$(sed -n 4p "$CALLS" | sed -E 's/^.*\|operator\|//')" '```\n! bash /home/u/r30d.sh\n```'
run chief-sid $'Needs you: R30 no command of its own.\n\nFirst line.\n\nSecond line.\n\nNeeds you: R30 with one.\n\n```\n! bash /home/u/r30e.sh\n```'
check "R30 prose with no command before the next ask stays out" "$(sed -n 1p "$CALLS" | sed -E 's/^.*\|operator\|//')" 'Needs you: R30 no command of its own.'
run chief-sid $'All merged.\n\nNeeds you: nothing.'
check "R30 a reply that needs nothing posts nothing" "$(ncalls)" "0"
run chief-sid $'Needs you: nothing.\n\nThe log:\n\n```\nall green\n```'
check "R30 a log below a reply that needs nothing is no ask" "$(ncalls)" "0"
run chief-sid 'Needs you: Nothing further from me. Can you approve the restart?'
check "R30 a question that begins with nothing is an ask" "$(ncalls)" "1"
run chief-sid 'Needs you: Nothing further from me. Please approve the merge.'
check "R30 so is a request that begins with nothing" "$(ncalls)" "1"
run chief-sid 'Needs you: nothing now, but please approve the merge before noon.'
check "R30 a request behind nothing in the same sentence is an ask" "$(ncalls)" "1"
run chief-sid 'Needs you: nothing now, approve the merge before noon.'
check "R30 so is an order behind it" "$(ncalls)" "1"
run chief-sid 'Needs you: none of the three workers can start until you sign in.'
check "R30 none of something is an ask" "$(ncalls)" "1"
run chief-sid $'Needs you: nothing.\nCan you approve the restart?'
check "R30 a question on the line below nothing is an ask" "$(ncalls)" "1"
run chief-sid 'Needs you: nothing now. All three are merged.'
check "R30 a report after nothing is no ask" "$(ncalls)" "0"
run chief-sid $'Needs you: R30 sign in.\n\nhttps://example.com/r30\n\nThen run this:\n\n```\n! bash /home/u/r30f.sh\n```'
check "R30 a link, then prose, then the command: the command goes too" "$(ncalls) $(sed -n 3p "$CALLS" | sed -E 's/^.*\|operator\|//')" '3 ```\n! bash /home/u/r30f.sh\n```'

export BRIDGE_ROOT="$TMP/bridge" USER_SLUG=fix
mkdir -p "$BRIDGE_ROOT/consoles"
COMMON="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)"
PRIMARY_NAME="$(basename "$(dirname "$COMMON")")"
PROJECT="$(printf '%s' "$PRIMARY_NAME" | tr '[:upper:]' '[:lower:]')"
POINTER="$BRIDGE_ROOT/consoles/live-chief.json"
LIVE='thread:delegated-task:command%3Amcp%3Afix-live'
pointer() { jq -cn --arg p "${2:-$PROJECT}" --arg t "$1" '{project:$p, thread:$t, name:"FIX chief", since:"2026-01-01T00:00:00Z"}' > "$POINTER"; }
REFRESHES="$TMP/refresh.log"
REFRESH="$TMP/refresh-stub.sh"
cat > "$REFRESH" <<'EOF'
#!/usr/bin/env bash
echo refresh >> "$ASK_MIRROR_TEST_REFRESHES"
[ -z "${STUB_NEW_POINTER:-}" ] || printf '%s' "$STUB_NEW_POINTER" > "$BRIDGE_ROOT/consoles/live-chief.json"
exit "${STUB_REFRESH_RC:-0}"
EOF
chmod +x "$REFRESH"
export ASK_MIRROR_REFRESH="$REFRESH" ASK_MIRROR_TEST_REFRESHES="$REFRESHES"
export ASK_MIRROR_ADD=false
t3run() { : > "$REFRESHES"; : > "$ASK_MIRROR_TEST_THREAD"; T3CODE_THREAD_ID="$1" run "t3-sid" "$2" 2> "$TMP/err"; }
nrefresh() { wc -l < "$REFRESHES" | tr -d ' '; }
said_stale() { grep -c 'no current live-chief pointer' "$TMP/err" || true; }

echo "T1: the live chief's ask posts one chief-ask bound to its thread"
pointer "$LIVE"
t3run "$LIVE" 'Needs you: T1 approve.'
check "T1 one post, no --owed, no --doc" "$(cat "$CALLS")" "reply|--chief|$LIVE|--kind|chief-ask|operator|Needs you: T1 approve."
check "T1 the post sees T3CODE_THREAD_ID" "$(cat "$ASK_MIRROR_TEST_THREAD")" "$LIVE"
check "T1 a fresh matching pointer is not refreshed" "$(nrefresh)" "0"

echo "T2: the same ask twice posts once"
t3run "$LIVE" 'Needs you: T1 approve.'
check "T2 no second post" "$(ncalls)" "0"

echo "T3: another thread posts nothing, also one holding a terminal chief lock"
t3run 'mcp:launch:worker' 'Needs you: T3 worker.'
check "T3 worker posts nothing, silently, after one refresh" "$(ncalls) $(said_stale) $(nrefresh)" "0 0 1"
: > "$CALLS"
payload chief-sid 'Needs you: T3 sub-chief.' | T3CODE_THREAD_ID=mcp:launch:sub bash "$SCRIPT"; rc=$?
check "T3 sub-chief posts nothing" "$rc $(ncalls)" "0 0"

echo "T4: a missing or foreign pointer posts nothing and says so; a stale own one posts only when the refresh fails"
rm -f "$POINTER"
t3run "$LIVE" 'Needs you: T4 missing.'
check "T4 missing: nothing posted, said once, refresh tried" "$(ncalls) $(said_stale) $(nrefresh)" "0 1 1"
pointer "$LIVE"; touch -t 202001010000 "$POINTER"
t3run "$LIVE" 'Needs you: T4 stale.'
check "T4 stale own, a refresh that changes nothing: nothing posted, said once" "$(ncalls) $(said_stale) $(nrefresh)" "0 1 1"
STUB_REFRESH_RC=124 t3run "$LIVE" 'Needs you: T4 stale own, T3 slow.'
check "T4 stale own, a failing refresh: posts once" "$(ncalls) $(said_stale) $(nrefresh)" "1 0 1"
pointer 'mcp:launch:other'; touch -t 202001010000 "$POINTER"
STUB_REFRESH_RC=1 t3run "$LIVE" 'Needs you: T4 stale foreign.'
check "T4 stale foreign, a failing refresh: nothing posted, said once" "$(ncalls) $(said_stale) $(nrefresh)" "0 1 1"
pointer "$LIVE"; touch -t 202001010000 "$POINTER"
STUB_NEW_POINTER="$(jq -cn --arg p "$PROJECT" '{project:$p, thread:"mcp:launch:other"}')" t3run "$LIVE" 'Needs you: T4 moved on.'
check "T4 stale own, a refresh that names another thread: nothing posted" "$(ncalls) $(nrefresh)" "0 1"
jq -cn --arg p "$PROJECT" '{project:$p, thread:42}' > "$POINTER"
t3run 42 'Needs you: T4 numeric thread.'
check "T4 a thread that is no string: nothing posted, said once" "$(ncalls) $(said_stale)" "0 1"
rm -f "$POINTER"
STUB_REFRESH_RC=1 t3run "$LIVE" 'Needs you: T4 missing, T3 slow.'
check "T4 missing, a failing refresh: nothing posted, said once" "$(ncalls) $(said_stale)" "0 1"
pointer "$LIVE" otherproject
t3run "$LIVE" 'Needs you: T4 foreign.'
check "T4 another project's pointer: nothing posted" "$(ncalls) $(said_stale)" "0 1"

echo "T5: after a handover the refreshed pointer names the successor, whose ask posts"
pointer 'mcp:launch:predecessor'; touch -t 202001010000 "$POINTER"
STUB_NEW_POINTER="$(jq -cn --arg p "$PROJECT" --arg t "$LIVE" '{project:$p, thread:$t}')" t3run "$LIVE" 'Needs you: T5 successor.'
check "T5 one post after the refresh" "$(ncalls) $(nrefresh)" "1 1"
pointer 'mcp:launch:predecessor'
STUB_NEW_POINTER="$(jq -cn --arg p "$PROJECT" --arg t "$LIVE" '{project:$p, thread:$t}')" t3run "$LIVE" 'Needs you: T5 just handed over.'
check "T5 a predecessor's pointer written just now is refreshed: one post" "$(ncalls) $(nrefresh)" "1 1"

echo "T6: a failed post leaves an owed row and posts when the ask is made again"
pointer "$LIVE"
mkdir -p "$HANDOVER_DIR/fix/$PRIMARY_NAME"
ASK_MIRROR_TEST_FAIL=1 t3run "$LIVE" 'Needs you: T6 sign.'
check "T6 owed row in the project bucket" \
    "$(jq -r 'select(.op=="add") | .text' "$HANDOVER_DIR/fix/$PRIMARY_NAME/owed.jsonl" 2>/dev/null)" \
    "Telegram ask not delivered, check the bridge: Needs you: T6 sign."
check "T6 the owed row has every field the Status page asks for" \
    "$(jq -r 'select(.op=="add") | [.actor, .kind, .action, .next_action, .capability, (.due | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")), (.source_id | startswith("ask-mirror:"))] | join("|")' "$HANDOVER_DIR/fix/$PRIMARY_NAME/owed.jsonl" 2>/dev/null)" \
    "operator|step|next-step|Needs you: T6 sign.|your-decision|true|true"
t3run "$LIVE" 'Needs you: T6 sign.'
check "T6 posts on the next try" "$(ncalls)" "1"
USER_SLUG=nobody ASK_MIRROR_TEST_FAIL=1 t3run "$LIVE" 'Needs you: T6 no bucket.'
check "T6 no owed bucket is said once" "$(grep -c 'no owed bucket' "$TMP/err")" "1"

echo "T7: a T3 chief's ask goes on the Needs you list, which sends it, and its command follows alone"
ADDS="$TMP/adds.log"; : > "$ADDS"
ADD="$TMP/add-stub.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$ADDS" > "$ADD"; chmod +x "$ADD"
export ASK_MIRROR_ADD="$ADD"
t3run "$LIVE" $'1. Needs you: T7 approve.\nReply yes.\n\n```\n! bash /home/u/t7.sh\n```'
check "T7 one point on the list" "$(cat "$ADDS")" " T7 approve. Reply yes."
check "T7 only the command is posted beside it" "$(sed -E 's/^.*\|operator\|//' "$CALLS")" '```\n! bash /home/u/t7.sh\n```'
ASK_MIRROR_TEST_FAIL=1 t3run "$LIVE" $'Needs you: T7 retry.\n\n```\n! bash /home/u/t7b.sh\n```'
t3run "$LIVE" $'Needs you: T7 retry.\n\n```\n! bash /home/u/t7b.sh\n```'
check "T7 a command that is sent again leaves one point" "$(grep -c 'T7 retry' "$ADDS")" "1"
check "T7 the command went out the second time" "$(ncalls)" "1"
ADD_UP="$ASK_MIRROR_ADD"; export ASK_MIRROR_ADD=false
ASK_MIRROR_TEST_FAIL_CODE=1 t3run "$LIVE" $'Needs you: T7 list down.\n\n```\n! bash /home/u/t7c.sh\n```'
export ASK_MIRROR_ADD="$ADD_UP"
t3run "$LIVE" $'Needs you: T7 list down.\n\n```\n! bash /home/u/t7c.sh\n```'
check "T7 a question that went out without the list is not sent again" "$(ncalls) $(grep -c 'T7 list down' "$ADDS")" "1 0"
ANSWERED="$TMP/answered-stub.sh"; printf '#!/usr/bin/env bash\necho "old answer: yes" >&2\nexit 3\n' > "$ANSWERED"; chmod +x "$ANSWERED"
TELL="$TMP/tell-stub.sh"; TOLD="$TMP/told.log"; : > "$TOLD"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$TOLD" > "$TELL"; chmod +x "$TELL"
export ASK_MIRROR_TELL="$TELL"
export ASK_MIRROR_ADD="$ANSWERED"
t3run "$LIVE" $'Needs you: T7 answered before.\n\n```\n! bash /home/u/t7d.sh\n```'
check "T7 a question that was answered before is not sent" "$(ncalls)" "0"
check "T7 the chief is told, with the old answer" "$(cat "$TOLD")" $'Your question was not sent to the operator: Needs you: T7 answered before.\nold answer: yes'
export ASK_MIRROR_ADD="$ADD_UP"
printf '["%s"]' "$LIVE" > "${POINTER%/*}/retired-chiefs.json"
t3run "$LIVE" 'Needs you: T7 retired.'
check "T7 a chief that handed over posts nothing" "$(ncalls) $(grep -c 'T7 retired' "$ADDS")" "0 0"
rm -f "${POINTER%/*}/retired-chiefs.json"
run chief-sid 'Needs you: T7 terminal chief.'
check "T7 a terminal chief posts as before" "$(ncalls) $(grep -c 'terminal chief' "$ADDS")" "1 0"

echo "R31: an unreadable handover root or lock owner reports the cause on stderr and exits 0"
: > "$CALLS"
r31_root_err="$(HANDOVER_DIR="$TMP/no-such-handover" bash "$SCRIPT" 2>&1 >/dev/null <<< "$(payload chief-sid 'Needs you: R31 missing root.')")"; r31_root_rc=$?
check "R31 a HANDOVER_DIR that is no folder exits 0, posts nothing and warns on stderr" "$r31_root_rc:$(ncalls):$(grep -c '^ask-mirror: HANDOVER_DIR is not a folder, nothing posted$' <<< "$r31_root_err")" "0:0:1"
printf 'not json\n' > "$HANDOVER_DIR/.locks/queue/FIX-nextleg-chief.lock/owner.json"
: > "$CALLS"
r31_lock_err="$(bash "$SCRIPT" 2>&1 >/dev/null <<< "$(payload chief-sid 'Needs you: R31 bad lock.')")"; r31_lock_rc=$?
check "R31 unreadable lock owner exits 0, posts nothing and warns on stderr" "$r31_lock_rc:$(ncalls):$(grep -c '^ask-mirror: cannot read .*/owner\.json$' <<< "$r31_lock_err")" "0:0:1"

for f in "$TMP"/xdg/himmel-queue-lock/* "$TMP"/handover/.locks/queue/*/owner.json; do rm -f "$f"; done
mkdir -p "$TMP/fwd/chief-kit"
cp "$KIT/ask-mirror.sh" "$TMP/fwd/chief-kit/"
printf '#!/usr/bin/env bash\nprintf "%%s|" "$@"\ncat\nexit 42\n' > "$TMP/fwd/ask-mirror.sh"
fwd_out="$(printf 'payload' | bash "$TMP/fwd/chief-kit/ask-mirror.sh" "a b" c)"; fwd_rc=$?
check "the old path hands the arguments, the payload and the exit code on" "$fwd_rc:$fwd_out" "42:a b|c|payload"

echo "ask-mirror: $pass passed, $fail failed"
[ "$fail" -eq 0 ]

#!/usr/bin/env bash
# Suite for scripts/hooks/detect-token-in-output.sh.
# Usage: bash scripts/hooks/test-detect-token-in-output.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/detect-token-in-output.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/detect-token.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

rep() { local s="" i; for ((i = 0; i < $2; i++)); do s="$s$1"; done; printf '%s' "$s"; }
B62=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
mk_tok() {
    local b0 b1 b2 b3 c sum="" i
    read -r b0 b1 b2 b3 < <(printf '%s' "$2" | gzip -c | tail -c 8 | head -c 4 | od -An -v -tu1)
    c=$((b0 + b1 * 256 + b2 * 65536 + b3 * 16777216))
    for ((i = 0; i < 6; i++)); do sum="${B62:c%62:1}$sum"; c=$((c / 62)); done
    printf '%s%s%s' "$1" "$2" "$sum"
}
TOK_GHP=$(mk_tok "ghp""_" "$(rep A 30)")
TOK_GHO=$(mk_tok "gho""_" "$(rep b 30)")
pat_body=""
for ((i = 0; i < 82; i++)); do pat_body="$pat_body${B62:i*7%62:1}"; done
TOK_PAT="github""_pat_$pat_body"
masked() { case "$1" in github_pat_*) printf 'github_pat_…%s' "${1:${#1}-4}" ;; *) printf '%s…%s' "${1:0:4}" "${1:${#1}-4}" ;; esac; }
shows_only_mask() {
    local pre
    case "$2" in github_pat_*) pre=11 ;; *) pre=4 ;; esac
    grep -qF "$(masked "$2")" "$1" && ! grep -qF "${2:${#2}-5}" "$1" && ! grep -qF "${2:0:pre+1}" "$1"
}
TOK_SHORT="ghp""_$(rep A 35)"

printf '{"allowFrom":["12345"]}' >"$TMP/access.json"
cat >"$TMP/send.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\n' "$1" "$2" >>"$SENT_LOG"
EOF
chmod +x "$TMP/send.sh"

run_hook() {
    [ "$#" = 1 ] || fail "run_hook got $# arguments, expected one JSON payload"
    printf '%s' "$1" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/alerts" \
        MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" \
        SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    rc=$?
}
j_post() { jq -cn --arg t "$1" --arg s "$2" --arg r "$3" \
    '{session_id: $s, tool_name: $t, tool_input: {command: "x"}, tool_response: {stdout: $r}}'; }
sent_count() { if [ -f "$TMP/sent.log" ]; then wc -l <"$TMP/sent.log" | tr -d ' '; else echo 0; fi; }
no_value() { ! grep -qF "$2" "$1"; }

run_hook "$(j_post Bash s1 "PATH=/usr/bin HOME=/home/u")"
if [ "$rc" = 0 ] && [ ! -s "$TMP/out" ] && [ "$(sent_count)" = 0 ]; then pass "clean result is silent"; else fail "clean result is silent (rc=$rc)"; fi

run_hook "$(j_post Bash s1 "SUITE_X=1
GITHUB_PERSONAL_ACCESS_TOKEN=$TOK_GHO
HOME=/home/u")"
if [ "$rc" = 0 ] && grep -q 'TOKEN-IN-OUTPUT' "$TMP/out" && grep -q 'variable GITHUB_PERSONAL_ACCESS_TOKEN' "$TMP/out" \
    && grep -q 'Bash' "$TMP/out" && no_value "$TMP/out" "$TOK_GHO"; then
    pass "env line: alert names tool and variable, not the value"
else fail "env line alert (rc=$rc): $(head -c 200 "$TMP/out")"; fi
if jq -e '.systemMessage and .hookSpecificOutput.additionalContext and .hookSpecificOutput.hookEventName == "PostToolUse"' "$TMP/out" >/dev/null 2>&1; then
    pass "emits systemMessage + PostToolUse additionalContext"
else fail "hook output JSON shape"; fi
if [ "$(sent_count)" = 1 ] && grep -q '^12345	TOKEN-IN-OUTPUT' "$TMP/sent.log" && no_value "$TMP/sent.log" "$TOK_GHO"; then
    pass "one DM to the operator, without the value"
else fail "DM sent once without value (count=$(sent_count))"; fi
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && shows_only_mask "$TMP/out" "$TOK_GHO" && grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/sent.log" \
    && shows_only_mask "$TMP/sent.log" "$TOK_GHO"; then
    pass "a checksum-valid token pages as LIVE with its prefix and last four only"
else fail "LIVE text with prefix and last four: $(head -c 300 "$TMP/out")"; fi

run_hook "$(j_post Read s1 "GITHUB_PERSONAL_ACCESS_TOKEN=$TOK_GHO")"
if [ "$(sent_count)" = 1 ] && grep -q 'TOKEN-IN-OUTPUT' "$TMP/out"; then pass "repeat in same session: shown, not re-paged"; else fail "dedupe (count=$(sent_count))"; fi

dict_print="{'HOME': '/home/u', 'CODEX_GITHUB_PERSONAL_ACCESS_TOKEN': '$TOK_PAT'}"
run_hook "$(j_post Bash s2 "$dict_print")"
if grep -q 'CODEX_GITHUB_PERSONAL_ACCESS_TOKEN' "$TMP/out" && grep -q 'github_pat_' "$TMP/out" \
    && no_value "$TMP/out" "$TOK_PAT" && [ "$(sent_count)" = 2 ]; then
    pass "github_pat_ in a dict print: variable named, value withheld"
else fail "github_pat_ dict (count=$(sent_count)): $(head -c 200 "$TMP/out")"; fi

run_hook "$(jq -cn --arg r "token: none here, raw $TOK_GHP end" '{session_id:"s3",tool_name:"mcp__x__y",tool_response:[{type:"text",text:$r}]}')"
if grep -q 'variable unknown' "$TMP/out" && grep -q 'mcp__x__y' "$TMP/out" && no_value "$TMP/out" "$TOK_GHP"; then
    pass "bare ghp_ token: variable unknown, tool named"
else fail "bare token: $(head -c 200 "$TMP/out")"; fi

run_hook "$(jq -cn --arg c "X=$TOK_GHP" '{session_id:"s4",tool_name:"Write",tool_input:{file_path:"/tmp/f",content:$c},tool_response:{}}')"
if grep -q 'TOKEN-IN-OUTPUT' "$TMP/out"; then pass "token in tool_input detected"; else fail "token in tool_input"; fi

run_hook "$(j_post Bash s5 "x=$TOK_SHORT")"
if [ "$rc" = 0 ] && [ ! -s "$TMP/out" ]; then pass "35-char near miss is silent"; else fail "near miss fired"; fi

run_hook 'not json'
if [ "$rc" = 0 ]; then pass "garbage stdin exits 0"; else fail "garbage stdin rc=$rc"; fi
run_hook ''
if [ "$rc" = 0 ]; then pass "empty stdin exits 0"; else fail "empty stdin rc=$rc"; fi

run_hook "$(j_post Bash s1 "GITHUB_PERSONAL_ACCESS_TOKEN=$TOK_GHO
CODEX_TOKEN=$TOK_GHP")"
if grep -q 'GITHUB_PERSONAL_ACCESS_TOKEN' "$TMP/out" && grep -q 'CODEX_TOKEN' "$TMP/out" \
    && no_value "$TMP/out" "$TOK_GHP" && [ "$(sent_count)" = 5 ] && grep -q 'CODEX_TOKEN' "$TMP/sent.log"; then
    pass "second token behind an alerted one: named and paged"
else fail "second token (count=$(sent_count)): $(head -c 200 "$TMP/out")"; fi

run_hook "$(j_post Bash s8 "$TOK_PAT=$TOK_GHO")"
if grep -q 'TOKEN-IN-OUTPUT' "$TMP/out" && no_value "$TMP/out" "$TOK_PAT" && no_value "$TMP/out" "$TOK_GHO" \
    && no_value "$TMP/sent.log" "$TOK_PAT"; then
    pass "token in the name position is not echoed"
else fail "token as variable name echoed"; fi

printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/send.sh"
run_hook "$(j_post Bash s6 "T=$TOK_GHP")"
s6=$(find "$TMP/alerts" -name 's6__*' 2>/dev/null)
if [ "$rc" = 0 ] && [ -z "$s6" ]; then pass "failed DM leaves no sentinel"; else fail "failed DM sentinel"; fi

mkdir -p "$TMP/nolib/hooks"
cp "$HOOK" "$TMP/nolib/hooks/detect-token-in-output.sh"
printf '%s' "$(j_post Bash s7 "T=$TOK_GHP")" | env TOKEN_ALERT_DIR="$TMP/alerts" \
    bash "$TMP/nolib/hooks/detect-token-in-output.sh" >/dev/null 2>&1
rc=$?
s7=$(find "$TMP/alerts" -name 's7__*' 2>/dev/null)
if [ "$rc" = 0 ] && [ -z "$s7" ]; then pass "missing alert lib leaves no sentinel"; else fail "missing lib sentinel (rc=$rc)"; fi

# shellcheck disable=SC2016  # the stub body expands at its own run time
printf '#!/usr/bin/env bash\nprintf "%%s\\t%%s\\n" "$1" "$2" >>"$SENT_LOG"\n' >"$TMP/send.sh"
run_hook "$(j_post Bash s9 "T=$TOK_GHP")"
s9=$(find "$TMP/alerts" -name 's9__*' 2>/dev/null)
before=$(sent_count)
if [ -n "$s9" ] && [ "$(cat "$s9")" = sent ]; then pass "sent DM confirms its sentinel"; else fail "sentinel not confirmed"; fi
touch -t 200001010000 "$s9"
run_hook "$(j_post Bash s9 "T=$TOK_GHP")"
if [ "$(sent_count)" = "$before" ]; then pass "confirmed stale sentinel still suppresses"; else fail "confirmed sentinel re-paged"; fi
: >"$s9"; touch -t 200001010000 "$s9"
run_hook "$(j_post Bash s9 "T=$TOK_GHP")"
if [ "$(sent_count)" = "$((before + 1))" ] && [ "$(cat "$s9")" = sent ]; then
    pass "abandoned claim is reclaimed and paged"
else fail "abandoned claim (count=$(sent_count), before=$before)"; fi
: >"$s9"
run_hook "$(j_post Bash s9 "T=$TOK_GHP")"
if [ "$(sent_count)" = "$((before + 1))" ]; then pass "fresh in-flight claim suppresses"; else fail "fresh claim re-paged"; fi

run_hook "$(jq -cn --arg r "T=$TOK_GHP" '{hook_event_name:"PostToolUseFailure",tool_name:"Bash",session_id:"s10",tool_input:{command:"x"},error:$r}')"
if [ "$(jq -r '.hookSpecificOutput.hookEventName' "$TMP/out" 2>/dev/null)" = PostToolUseFailure ]; then
    pass "PostToolUseFailure answered with its own event name"
else fail "failure event name: $(head -c 200 "$TMP/out")"; fi
run_hook "$(jq -cn --arg r "T=$TOK_GHP" '{hook_event_name:"Bogus",tool_name:"Bash",session_id:"s11",tool_response:$r}')"
if [ "$(jq -r '.hookSpecificOutput.hookEventName' "$TMP/out" 2>/dev/null)" = PostToolUse ]; then
    pass "unknown event name falls back to PostToolUse"
else fail "bogus event name: $(head -c 200 "$TMP/out")"; fi

if [ "$(uname -s)" = Linux ]; then
    mkdir -p "$TMP/stub-bin"
    printf '#!/usr/bin/env bash\necho "$*" >>"%s"\n' "$TMP/bun.log" >"$TMP/stub-bin/bun"
    chmod +x "$TMP/stub-bin/bun"
    j_post Bash s-refused "T=$TOK_GHP" | env -u MERGE_BLOCK_ALERT_CMD -u HIMMEL_TEST_FIXTURE PATH="$TMP/stub-bin:$PATH" \
        HIMMEL_REAL_STATE_ASSUME_STATION=1 HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$TMP/stub-bin" TOKEN_ALERT_DIR="$TMP/refused-alerts" \
        TELEGRAM_ACCESS_PATH="$TMP/access.json" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    if [ -z "$(ls -A "$TMP/refused-alerts" 2>/dev/null)" ] && [ ! -e "$TMP/bun.log" ]; then
        pass "a refused send leaves no sentinel and never runs bun"
    else fail "refused send recorded: $(grep -rlc sent "$TMP/refused-alerts" 2>/dev/null) bun=$([ -e "$TMP/bun.log" ] && echo ran)"; fi
    before=$(sent_count)
    j_post Bash s-refused "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/refused-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" \
        TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    if [ "$(sent_count)" = "$((before + 1))" ]; then pass "control: the next run with a working sender pages"; else fail "next run did not page (count=$(sent_count), before=$before)"; fi
fi

cat >"$TMP/start.sh" <<'EOF'
echo "$$" >"$END_PID"
exec bash "$1"
EOF
cat >"$TMP/end-send.sh" <<'EOF'
#!/usr/bin/env bash
kill -9 "$(cat "$END_PID")"
EOF
chmod +x "$TMP/end-send.sh"
j_post Bash s-ended "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/ended-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/end-send.sh" \
    END_PID="$TMP/end.pid" TELEGRAM_ACCESS_PATH="$TMP/access.json" \
    bash "$TMP/start.sh" "$HOOK" >"$TMP/out" 2>"$TMP/err"
rc=$?
ended=$(find "$TMP/ended-alerts" -name 's-ended__*' 2>/dev/null)
if [ "$rc" != 0 ] && [ -n "$ended" ]; then pass "control: the first run ended between its claim and its send"; else fail "first run was not ended (rc=$rc)"; fi
next_run() {
    j_post Bash s-ended "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/ended-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" \
        TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
}
before=$(sent_count)
next_run
if [ "$(sent_count)" = "$((before + 1))" ] && [ "$(cat "$ended")" = sent ]; then pass "a claim whose sender is gone is taken over at once"; else fail "ended sender: nothing sent (count=$(sent_count), before=$before)"; fi
next_run
if [ "$(sent_count)" = "$((before + 1))" ]; then pass "after the take-over the find is not sent again"; else fail "sent twice (count=$(sent_count), before=$before)"; fi
printf '%s\n' "$$" >"$ended"
next_run
if [ "$(sent_count)" = "$((before + 1))" ]; then pass "a claim whose sender still runs suppresses"; else fail "live claim re-paged"; fi
cp "$TMP/end.pid" "$ended"
guard_file="$TMP/ended-alerts/.after-$(cat "$TMP/end.pid")-${ended##*/}"
: >"$guard_file"
next_run
if [ "$(sent_count)" = "$((before + 1))" ]; then pass "a take-over under way is not taken a second time"; else fail "second take-over sent (count=$(sent_count), before=$before)"; fi
touch -t 200001010000 "$guard_file"
next_run
if [ "$(sent_count)" = "$((before + 2))" ] && [ "$(cat "$ended")" = sent ]; then pass "a take-over that was itself cut off is taken again"; else fail "cut-off take-over: nothing sent (count=$(sent_count), before=$before)"; fi
printf '%s\n' "$$" >"$ended"
cat >"$TMP/confirms.sh" <<'EOF'
kill() { printf 'sent\n' >"$ENDED_MARK"; return 1; }
EOF
ENDED_MARK="$ended" BASH_ENV="$TMP/confirms.sh" next_run
if [ "$(sent_count)" = "$((before + 2))" ] && [ "$(cat "$ended")" = sent ]; then pass "a sender that confirms and ends while its mark is read is not sent again"; else fail "confirmed find sent again (count=$(sent_count), before=$before)"; fi

if command -v timeout >/dev/null 2>&1; then
cat >"$TMP/int-send.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\n' "$1" "$2" >>"$SENT_LOG"
kill "$(cat "$END_PID")"
EOF
chmod +x "$TMP/int-send.sh"
before=$(sent_count)
j_post Bash s-int "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/int-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/int-send.sh" \
    END_PID="$TMP/int.pid" TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" \
    bash "$TMP/start.sh" "$HOOK" >"$TMP/out" 2>"$TMP/err"
int_mark=$(find "$TMP/int-alerts" -name 's-int__*' 2>/dev/null)
j_post Bash s-int "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/int-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" \
    TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
if [ "$(sent_count)" = "$((before + 1))" ] && [ "$(cat "$int_mark" 2>/dev/null)" = sent ]; then pass "a stop signal during the send: confirmed, not sent twice"; else fail "stop signal during the send: sent twice or unconfirmed (count=$(sent_count), before=$before)"; fi
fi

cat >"$TMP/kind-send.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s\n' "$#" "${3-}" >>"$KIND_LOG"
EOF
chmod +x "$TMP/kind-send.sh"
j_post Bash s-kind "T=$TOK_GHP" | env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/kind-alerts" MERGE_BLOCK_ALERT_CMD="$TMP/kind-send.sh" \
    TELEGRAM_ACCESS_PATH="$TMP/access.json" KIND_LOG="$TMP/kind.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
if [ "$(cat "$TMP/kind.log" 2>/dev/null)" = "3|token-in-output" ]; then pass "the DM passes the token-in-output kind"; else fail "DM kind (got: $(cat "$TMP/kind.log" 2>/dev/null))"; fi

grep -rqF -e "$TOK_GHO" -e "$TOK_PAT" -e "$TOK_GHP" "$TMP/alerts"
g=$?
if [ "$g" = 1 ] && [ -n "$(ls -A "$TMP/alerts")" ]; then pass "sentinels hold no token"; else fail "token in sentinel dir (grep rc=$g)"; fi

is_placeholder() {
    [ "$rc" = 0 ] && ! grep -q 'LIVE' "$1" && [ "$(grep -c '' "$1")" = 1 ] \
        && jq -e '(.systemMessage | startswith("TOKEN-IN-OUTPUT PLACEHOLDER")) and (has("hookSpecificOutput") | not)' "$1" >/dev/null 2>&1 \
        && shows_only_mask "$1" "$2"
}
before=$(sent_count)
fixtures=("ghp""_$(rep A 36)" "ghp""_$(rep E 36)" "ghp""_$(rep C 36)" "gho""_$(rep b 36)")
for fx in "${fixtures[@]}"; do
    run_hook "$(j_post Bash s12 "T=$fx")"
    if is_placeholder "$TMP/out" "$fx" && [ "$(sent_count)" = "$before" ]; then pass "repeated-char fixture ${fx:0:4} x36 is a PLACEHOLDER, not paged"; else fail "fixture ${fx:0:4} (rc=$rc): $(head -c 300 "$TMP/out")"; fi
done
if [ -z "$(find "$TMP/alerts" -name 's12__*' 2>/dev/null)" ]; then pass "a fixture leaves no sentinel"; else fail "fixture sentinel written"; fi
off="${TOK_GHP%?}0"
[ "$off" != "$TOK_GHP" ] || off="${TOK_GHP%?}1"
run_hook "$(j_post Bash s12 "T=$off")"
if is_placeholder "$TMP/out" "$off" && [ "$(sent_count)" = "$before" ]; then pass "a low-entropy token with a changed checksum is a PLACEHOLDER"; else fail "bad-checksum low-entropy token: $(head -c 300 "$TMP/out")"; fi
rnd="ghp""_${B62:5:36}"
[ "$rnd" != "$(mk_tok "ghp""_" "${B62:5:30}")" ] || rnd="ghp""_${B62:9:36}"
run_hook "$(j_post Bash s12 "T=$rnd")"
if is_placeholder "$TMP/out" "$rnd" && [ "$(sent_count)" = "$before" ]; then pass "high-entropy body with a wrong checksum is a PLACEHOLDER, not paged"; else fail "high-entropy wrong-checksum token: $(head -c 300 "$TMP/out")"; fi
replay="ghp""_${B62:36:26}${B62:0:10}"
run_hook "$(j_post Bash s12 "SECRET=$replay")"
if is_placeholder "$TMP/out" "$replay" && grep -q 'ghp_…6789, variable SECRET' "$TMP/out" && [ "$(sent_count)" = "$before" ] \
    && [ -z "$(find "$TMP/alerts" -name 's12__*' 2>/dev/null)" ]; then
    pass "the 2026-11-26 alphabet fixture is a PLACEHOLDER ghp_…6789, not paged"
else fail "2026-11-26 replay (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
pat_fx="github""_pat_$(rep C 82)"
run_hook "$(j_post Bash s12 "T=$pat_fx")"
if is_placeholder "$TMP/out" "$pat_fx" && [ "$(sent_count)" = "$before" ]; then pass "github_pat_ of one repeated char is a PLACEHOLDER"; else fail "repeated github_pat_: $(head -c 300 "$TMP/out")"; fi
pat_seq="github""_pat_${B62:0:41}${B62:10:41}"
run_hook "$(j_post Bash s12 "T=$pat_seq")"
if is_placeholder "$TMP/out" "$pat_seq" && [ "$(sent_count)" = "$before" ]; then pass "github_pat_ with a sequential body is a PLACEHOLDER"; else fail "sequential github_pat_: $(head -c 300 "$TMP/out")"; fi
run_hook "$(j_post "$replay" "${fixtures[0]}" "T=$replay")"
if is_placeholder "$TMP/out" "$replay" && no_value "$TMP/out" "${fixtures[0]}" && grep -q 'in a unknown tool call or result is' "$TMP/out"; then
    pass "a token-shaped tool or session name is never printed"
else fail "token-shaped tool/session name: $(head -c 300 "$TMP/out")"; fi
ghr_long="ghr""_${pat_body:0:76}"
run_hook "$(j_post Bash s12c "T=$ghr_long")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && shows_only_mask "$TMP/out" "$ghr_long" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "an 80-char ghr_ refresh token is checked whole and pages as LIVE"
else fail "80-char ghr_ (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
run_hook "$(j_post Bash s12d "T=${fixtures[0]}$TOK_GHP")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$(masked "$TOK_GHP")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a real token glued to a fixture is still found and paged"
else fail "glued fixture+real (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
run_hook "$(j_post Bash s12e "T=$TOK_GHO${fixtures[0]}")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$(masked "$TOK_GHO")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a real token with a fixture glued after it is checked on its own 40 chars"
else fail "glued real+fixture (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
run_hook "$(j_post Bash s12f "A=${TOK_GHP}x B=$TOK_GHP")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a token first seen glued is still checked again where it stands alone"
else fail "glued-then-standalone (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
over="ghp""_${pat_body:0:36}"
[ "$over" != "$(mk_tok "ghp""_" "${pat_body:0:30}")" ] || over="ghp""_${pat_body:1:36}"
run_hook "$(j_post Bash s12h "T=${over}x9")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a varied ghp_ body with a wrong checksum and no right boundary pages as LIVE"
else fail "unbounded wrong-checksum ghp_ (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
run_hook "$(j_post Bash s12g "T=$ghr_long$TOK_GHO")"
if grep -qF "$(masked "$ghr_long")" "$TMP/out" && grep -qF "$(masked "$TOK_GHO")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "an 80-char ghr_ glued to a token keeps its own last four, and the next token is found"
else fail "glued ghr_+token (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
run_hook "$(j_post Bash s12b "T=$TOK_PAT")"
if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && shows_only_mask "$TMP/out" "$TOK_PAT" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "github_pat_ with a varied, non-sequential body pages as LIVE"
else fail "varied github_pat_ (count=$(sent_count)): $(head -c 300 "$TMP/out")"; fi
before=$(sent_count)
for pre in ghp gho ghu ghs ghr; do
    run_hook "$(j_post Bash "s13$pre" "T=$(mk_tok "${pre}_" "$(rep Q9 15)")")"
    if grep -q "${pre}_…" "$TMP/out"; then pass "checksum-valid ${pre}_ token alerts"; else fail "valid ${pre}_ token silent"; fi
done
run_hook "$(j_post Bash s14 "A=${fixtures[0]} B=$TOK_GHP")"
if grep -q 'a GitHub token (' "$TMP/out" && grep -q 'variable B' "$TMP/out"; then pass "fixture beside a real token: only the real one is named"; else fail "mixed fixture+real: $(head -c 200 "$TMP/out")"; fi

fx_pre="ghp""_HIMMELFIXTURE"
j_write() { jq -cn --arg s "$1" --arg c "$2" \
    '{session_id:$s,tool_name:"Write",tool_input:{file_path:"/home/u/proof.sh",content:$c},tool_response:{}}'; }
before=$(sent_count)
fx_sum=$(mk_tok "ghp""_" "HIMMELFIXTURE$(rep Z 17)")
fx_over="$fx_pre${pat_body:0:30}"
for fx in "$fx_sum" "$fx_over"; do
    run_hook "$(j_write s15 "export T=$fx")"
    if is_placeholder "$TMP/out" "$fx_pre" && no_value "$TMP/out" "${fx:${#fx_pre}}" && [ "$(sent_count)" = "$before" ]; then pass "fixture prefix, ${#fx} chars: PLACEHOLDER, not paged"; else fail "fixture prefix, ${#fx} chars (count=$(sent_count), before=$before)"; fi
done
if s15=$(find "$TMP/alerts" -name 's15__*') && [ -z "$s15" ]; then pass "the fixture prefix leaves no sentinel"; else fail "fixture prefix sentinel written, or the sentinel dir is unreadable"; fi
if command -v timeout >/dev/null 2>&1; then
    mixed="ghp""_HimmelFixture$(rep Z 23)"
    j_write s18 "export T=$mixed $fx_over" | timeout 20 env BASHOPTS=nocasematch HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/alerts" \
        MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    rc=$?
    if [ "$rc" = 0 ]; then pass "under nocasematch the scan still ends"; else fail "scan under nocasematch (rc=$rc)"; fi
fi
no_pre_over="ghp""_${pat_body:0:43}"
late_pre=$(mk_tok "ghp""_" "xHIMMELFIXTURE$(rep Z 16)")
n=0
for real in "$no_pre_over" "$late_pre" "$fx_over $TOK_GHP" "$fx_sum$TOK_GHP"; do
    n=$((n + 1)); before=$(sent_count)
    run_hook "$(j_write "s16-$n" "export T=$real")"
    case "$real" in *"$TOK_GHP") want=$(masked "$TOK_GHP") ;; *) want='TOKEN-IN-OUTPUT LIVE' ;; esac
    if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$want" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then pass "control $n without a leading fixture prefix still pages LIVE"; else fail "control $n silent (count=$(sent_count), before=$before)"; fi
done
for k in 20 21 22; do
    before=$(sent_count)
    run_hook "$(j_write "s17-$k" "export T=$fx_pre$(rep Z "$k")$TOK_GHP")"
    if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$(masked "$TOK_GHP")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then pass "a real token glued into a short fixture ($k) is still named and paged"; else fail "short fixture $k swallowed the real token (count=$(sent_count), before=$before)"; fi
done

g_key="AIza""Sy${pat_body:0:33}"
g_oauth="ya29"".a0${pat_body:0:60}-_.${pat_body:5:20}"
g_masked() { case "$1" in AIzaSy*) printf 'AIzaSy…%s' "${1:${#1}-4}" ;; *) printf 'ya29.…%s' "${1:${#1}-4}" ;; esac; }
n=0
for real in "$g_key" "$g_oauth"; do
    n=$((n + 1)); before=$(sent_count)
    run_hook "$(j_post Bash "s19-$n" "GOOGLE_VALUE=$real")"
    if grep -q 'TOKEN-IN-OUTPUT LIVE: a Google token' "$TMP/out" && grep -qF "$(g_masked "$real")" "$TMP/out" \
        && grep -q 'variable GOOGLE_VALUE' "$TMP/out" && no_value "$TMP/out" "$real" && ! grep -qF "${real:${#real}-5}" "$TMP/out" \
        && no_value "$TMP/sent.log" "$real" && [ "$(sent_count)" = "$((before + 1))" ]; then
        pass "Google token $n pages as LIVE with its prefix and last four only"
    else fail "Google token $n (rc=$rc, count=$(sent_count), before=$before)"; fi
done
before=$(sent_count)
n=0
for fx in "AIza""Sy$(rep A 33)" "ya29"".$(rep B 40)" "ya29"".short"; do
    n=$((n + 1))
    run_hook "$(j_post Bash s20 "T=$fx")"
    if [ "$rc" = 0 ] && ! grep -q 'LIVE' "$TMP/out" && grep -q 'TOKEN-IN-OUTPUT PLACEHOLDER' "$TMP/out" \
        && no_value "$TMP/out" "$fx" && [ "$(sent_count)" = "$before" ]; then
        pass "Google-shaped fixture $n is a PLACEHOLDER, not paged"
    else fail "Google fixture $n (rc=$rc): $(head -c 120 "$TMP/err")"; fi
done
run_hook "$(j_post Bash s21 "x=AIza""Sy$(rep A 32) y=ya29""\\.[A-Z] z=ya29"".*")"
if [ "$rc" = 0 ] && [ ! -s "$TMP/out" ]; then pass "a 32-char AIzaSy near miss and the written pattern are silent"; else fail "Google near miss fired"; fi
before=$(sent_count)
run_hook "$(j_post Bash s22 "A=$TOK_GHP B=$g_key")"
if grep -q 'TOKEN-IN-OUTPUT LIVE: 2 tokens' "$TMP/out" && grep -qF "$(masked "$TOK_GHP")" "$TMP/out" \
    && grep -qF "$(g_masked "$g_key")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a GitHub and a Google token together are both named"
else fail "mixed GitHub + Google (count=$(sent_count), before=$before)"; fi
glued_live() {
    local label="$1" session="$2" payload="$3" want="$4"
    before=$(sent_count)
    run_hook "$(j_post Bash "$session" "T=$payload")"
    if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$want" "$TMP/out" && no_value "$TMP/out" "$payload" \
        && [ "$(sent_count)" = "$((before + 1))" ]; then
        pass "$label"
    else fail "$label (count=$(sent_count), before=$before)"; fi
}
gh_want=$(masked "$TOK_GHP")
glued_live "a GitHub token after a sequential ya29 run and an underscore still pages and is named" s23 "ya29"".${B62:10:10}_$TOK_GHP" "$gh_want"
glued_live "a GitHub token after a sequential ya29 run and a dot still pages and is named" s24 "ya29"".${B62:10:10}.$TOK_GHP" "$gh_want"
glued_live "a GitHub token overlapped by a short AIzaSy match still pages and is named" s25 "AIza""Sy$(rep A 29)$TOK_GHP" "$gh_want"
glued_live "a GitHub token inside a varied ya29 run is named beside the Google one" s26 "ya29"".a0${pat_body:0:60}.$TOK_GHP" "$gh_want"
if grep -qF 'ya29.…' "$TMP/out"; then pass "the Google token of that run is named too"; else fail "Google token of the glued run not named"; fi
glued_live "an AIzaSy key after a sequential ya29 run is still named" s27 "ya29"".${B62:10:10}.$g_key" "$(g_masked "$g_key")"
glued_live "an AIzaSy key overlapped by a short AIzaSy match is still named" s28 "AIza""Sy$(rep A 20)$g_key" "$(g_masked "$g_key")"
real_head="ya29"".a0${pat_body:0:60}."
glued_live "a real ya29 token followed by a sequential AIzaSy fixture is still named" s29 "${real_head}AIza""Sy${B62:0:33}" "ya29.…"
glued_live "a real ya29 token followed by a sequential ya29 fixture is still named" s30 "${real_head}ya29"".${B62:10:30}" "ya29.…"
glued_live "a live ya29 body holding a bare AIzaSy prefix is not cut short" s31 "ya29"".a0AIza""Sy.${pat_body:0:60}" "ya29.…"
glued_live "a live ya29 body holding a bare ya29 prefix is not cut short" s32 "ya29"".a0ya29"".x.${pat_body:0:60}" "ya29.…"
run_hook "$(j_post Bash s33 "T=$(rep "ya29"".short." 20)")"
if [ "$rc" = 0 ] && grep -qE 'LIVE: a Google token \(|PLACEHOLDER: a token-shaped value' "$TMP/out"; then
    pass "twenty glued ya29 prefixes are judged once, not as nested suffixes"
else fail "glued ya29 prefixes judged more than once (rc=$rc)"; fi
g_sa="ya29"".c.${pat_body:0:60}"
g_real="ya29"".a0${pat_body:0:60}"
seq_oauth="ya29"".${B62:10:30}"
seq_gh="ghp""_${B62:0:36}"
glued_live "a service-account ya29 token glued after a sequential ya29 fixture is named" s34 "$seq_oauth$g_sa" "$(g_masked "$g_sa")"
glued_live "a service-account ya29 token after a sequential ya29 fixture and a dot is named" s35 "$seq_oauth.$g_sa" "$(g_masked "$g_sa")"
glued_live "a service-account ya29 token glued after a sequential AIzaSy fixture is named" s36 "AIza""Sy${B62:0:33}$g_sa" "$(g_masked "$g_sa")"
glued_live "a real ya29 token followed by a sequential GitHub fixture is named" s37 "$g_real$seq_gh" "$(g_masked "$g_real")"
glued_live "a service-account ya29 token followed by a sequential GitHub fixture is named" s38 "$g_sa$seq_gh" "$(g_masked "$g_sa")"
glued_live "a real ya29 token followed by a GitHub fine-grained fixture is named" s41 "$g_real""github""_pat_$(rep A 82)" "$(g_masked "$g_real")"
inner_gh="ya29"".a0x""ghp""_${pat_body:0:36}-${pat_body:0:60}"
glued_live "a real ya29 body holding a GitHub-shaped run in its first 20 chars is not cut short" s42 "$inner_gh" "$(g_masked "$inner_gh")"
glued_live "a repeat of that early GitHub-shaped run past 20 chars cuts at the repeat" s43 "${inner_gh}ghp""_${pat_body:0:36}" "$(g_masked "$inner_gh")"
edge="ya29"".${pat_body:0:20}"
glued_live "a GitHub fixture glued after exactly 20 OAuth body chars is cut off" s44 "$edge$seq_gh" "$(g_masked "$edge")"
n=0
for sep in "" '"' ' ' '=' $'\n'; do
    n=$((n + 1))
    glued_live "control $n: a service-account ya29 token alone or after a separator is named" "s39-$n" "${sep:+$seq_oauth$sep}$g_sa" "$(g_masked "$g_sa")"
    glued_live "control $n: a real ya29 token alone or before a separator is named" "s40-$n" "$g_real${sep:+$sep$seq_gh}" "$(g_masked "$g_real")"
done
dotted="ya29"".${pat_body:0:5}.${pat_body:0:60}"
seq_short="ya29"".${B62:10:8}"
glued_live "one more combination, 1" s45 "$seq_oauth$dotted" "$(g_masked "$dotted")"
glued_live "one more combination, 2" s46 "$dotted$seq_short" "$(g_masked "$dotted")"
before=$(sent_count)
run_hook "$(j_post Bash s47 "T=$seq_oauth""ya29"".${B62:10:5}.${B62:20:10}")"
if [ "$rc" = 0 ] && ! grep -q 'LIVE' "$TMP/out" && grep -q 'TOKEN-IN-OUTPUT PLACEHOLDER' "$TMP/out" && [ "$(sent_count)" = "$before" ]; then
    pass "one more combination, 3"
else fail "one more combination, 3 (rc=$rc, count=$(sent_count), before=$before)"; fi
whole="ya29"".${pat_body:0:8}ya29"".${pat_body:8:5}.${pat_body:13:6}"
glued_live "one more combination, 4" s48 "$whole" "$(g_masked "$whole")"

app_body="1234567_"
for ((i = 0; i < 6; i++)); do app_body="$app_body${pat_body:0:30}-${pat_body:30}."; done
TOK_APP="ghs""_${app_body%.}"
before=$(sent_count)
run_hook "$(j_post Bash s49 "APP_VALUE=$TOK_APP")"
if [ "$rc" = 0 ] && grep -q 'TOKEN-IN-OUTPUT LIVE: a GitHub token' "$TMP/out" && grep -q 'variable APP_VALUE' "$TMP/out" \
    && shows_only_mask "$TMP/out" "$TOK_APP" && shows_only_mask "$TMP/sent.log" "$TOK_APP" && [ "$(sent_count)" = "$((before + 1))" ]; then
    pass "a long ghs_ token without a checksum pages as LIVE with its prefix and last four only"
else fail "long ghs_ token (rc=$rc, count=$(sent_count), before=$before): $(head -c 300 "$TMP/out")"; fi
mark=HIMMELFIXTURE
marked=("ghs""_${mark}_1234567_${pat_body:0:30}-${pat_body:0:25}.${pat_body:0:25}" "github""_pat_$mark${pat_body:0:69}" "AIza""Sy$mark${pat_body:0:20}" "ya29"".$mark${pat_body:0:15}")
for pre in gho ghu ghs ghr; do marked+=("$(mk_tok "${pre}_" "$mark${pat_body:0:17}")"); done
n=0
for fx in "${marked[@]}"; do
    n=$((n + 1)); before=$(sent_count)
    run_hook "$(j_post Bash "s52-$n" "T=$fx")"
    if [ "$rc" = 0 ] && ! grep -q 'LIVE' "$TMP/out" && grep -q 'TOKEN-IN-OUTPUT PLACEHOLDER' "$TMP/out" && no_value "$TMP/out" "$fx" && [ "$(sent_count)" = "$before" ]; then
        pass "marked fixture $n: PLACEHOLDER, not paged"
    else fail "marked fixture $n (rc=$rc, count=$(sent_count), before=$before)"; fi
    for real in "$TOK_GHP" "$TOK_APP"; do
        before=$(sent_count)
        run_hook "$(j_post Bash "s53-$n-${#real}" "T=$fx$real")"
        if grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && grep -qF "$(masked "$real")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
            pass "a real token (${#real} characters) glued to marked fixture $n still pages"
        else fail "marked fixture $n hid a real token of ${#real} characters (count=$(sent_count), before=$before)"; fi
    done
done
n=0
for pre in "ghp""_" "gho""_" "ghu""_" "ghs""_" "ghr""_" "github""_pat_" "AIza""Sy" "ya29""." app few; do
    case "$pre" in
        app) pre="ghs""_"; real=${app_body%.} ;;
        few) pre="ghs""_"; real="1234567_$(rep k 60)-$(rep m. 30)end" ;;
        github*) real=$pat_body ;;
        AIza*) real=${pat_body:0:33} ;;
        ya29*) real=${pat_body:0:40} ;;
        *) real=$(mk_tok "$pre" "${pat_body:0:30}"); real=${real:4} ;;
    esac
    for carried in "$pre$mark$real" "$pre${mark}_$real" "$pre$mark$pre$mark$real" "$pre$mark$mark$real" "$pre${real:0:15}$mark${real:15}" "$pre$real$mark" "$mark$pre$real"; do
        n=$((n + 1)); before=$(sent_count)
        run_hook "$(j_post Bash "s55-$n" "T=$carried")"
        if [ "$rc" = 0 ] && grep -q 'TOKEN-IN-OUTPUT LIVE' "$TMP/out" && no_value "$TMP/out" "${real:15}" && [ "$(sent_count)" = "$((before + 1))" ]; then
            case "$carried" in
                "$pre$mark$real"|"$pre${mark}_$real"|"$pre$mark$pre$mark$real"|"$mark$pre$real")
                    grep -qF "…${real:${#real}-4}," "$TMP/out" || fail "a real $pre token that carries the mark is named by other characters than its last four, $n" ;;
            esac
            pass "a real $pre token that carries the mark still pages, $n"
        else fail "a real $pre token of ${#real} characters hid behind the mark it carries, $n (rc=$rc, count=$(sent_count), before=$before)"; fi
    done
done
run_hook "$(j_post Bash s56 "start a made-up token with ghp_$mark, or ghp_${mark}_abc")"
if [ "$rc" = 0 ] && [ ! -s "$TMP/out" ]; then pass "control: the mark alone in a sentence is silent"; else fail "the mark alone in a sentence fired (rc=$rc)"; fi
run_hook "$(j_post Bash s57 "T=ghs""_${app_body:0:60}ghs""_$mark${app_body:60:60}")"
if [ "$rc" = 0 ] && grep -qF "ghs_…${app_body:116:4}," "$TMP/out"; then pass "a long token with the mark behind an inner prefix still pages"; else fail "the mark behind an inner prefix hid a long token (rc=$rc)"; fi
if command -v timeout >/dev/null 2>&1; then
    long_body=""
    while [ "${#long_body}" -lt 40000 ]; do long_body="$long_body$app_body"; done
    before=$(sent_count)
    j_post Bash s58 "T=ghs""_$long_body" | timeout 10 env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/alerts" \
        MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    rc=$?
    if [ "$rc" = 0 ] && [ "$(sent_count)" = "$((before + 1))" ]; then pass "a long token of 40,000 characters pages in time"; else fail "a long token of 40,000 characters (rc=$rc, count=$(sent_count), before=$before)"; fi
    one_char=$(printf '%040000d' 0 | tr 0 a)
    for tail in "" bcdefgh1; do
        before=$(sent_count); more=0; [ -z "$tail" ] || more=1
        j_post Bash "s59-$more" "T=ghs""_$one_char$tail" | timeout 10 env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/alerts" \
            MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
        rc=$?
        if [ "$rc" = 0 ] && [ -s "$TMP/out" ] && [ "$(sent_count)" = "$((before + more))" ]; then pass "40,000 equal characters with ${#tail} others behind them are judged in time"; else fail "40,000 equal characters with ${#tail} others (rc=$rc, count=$(sent_count), before=$before)"; fi
    done
    many=""
    for pre in "ghs""_" "AIza""Sy" "ya29""."; do
        for ((i = 0; i < 300; i++)); do many="$many$pre$mark"; done
        many="$many "
    done
    before=$(sent_count)
    j_post Bash s54 "T=$many$TOK_GHP" | timeout 20 env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$TMP/alerts" \
        MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" SENT_LOG="$TMP/sent.log" bash "$HOOK" >"$TMP/out" 2>"$TMP/err"
    rc=$?
    if [ "$rc" = 0 ] && grep -qF "$(masked "$TOK_GHP")" "$TMP/out" && [ "$(sent_count)" = "$((before + 1))" ]; then
        pass "a real token after hundreds of marks still pages in time"
    else fail "a real token after hundreds of marks (rc=$rc, count=$(sent_count), before=$before)"; fi
fi
before=$(sent_count)
run_hook "$(j_post Bash s50 "APP_VALUE=ghs""_$(rep a 520)")"
if [ "$rc" = 0 ] && ! grep -q 'LIVE' "$TMP/out" && grep -q 'TOKEN-IN-OUTPUT PLACEHOLDER' "$TMP/out" && [ "$(sent_count)" = "$before" ]; then
    pass "control: a long ghs_ body of one repeated character stays a placeholder"
else fail "repeated long ghs_ body (rc=$rc, count=$(sent_count), before=$before)"; fi
run_hook "$(j_post Bash s51 "the ghs_ prefix of an app, see ghs_installation_notes.for-every-worker_on-the-fleet.md")"
if [ "$rc" = 0 ] && [ ! -s "$TMP/out" ]; then pass "control: the ghs_ prefix alone and an ordinary name are silent"; else fail "ghs_ prefix in a sentence fired (rc=$rc)"; fi

ROOT=$(cd "$(dirname "$HOOK")/../.." && pwd)
if ! git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    pass "token-literal scan skipped (not a git checkout)"
else
    g=0
    lit=$(git -C "$ROOT" grep -lE '(gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}|AIzaSy[A-Za-z0-9_-]{33}|ya29\.[A-Za-z0-9._-]{20,})' -- ':(glob)scripts/**/test-*' ':(glob)scripts/**/*.test.*' 2>/dev/null) || g=$?
    if [ "$g" = 1 ]; then pass "no suite under scripts/ holds a token-shaped literal"
    elif [ "$g" = 0 ]; then fail "token-shaped literal in: $lit"
    else fail "token-literal scan errored (git grep rc=$g)"; fi
fi

echo ""
if [ "$FAILED" -eq 0 ]; then echo "All cases passed."; exit 0; fi
echo "$FAILED case(s) failed."
exit 1

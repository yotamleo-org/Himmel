#!/usr/bin/env bash
set -uo pipefail

unset T3CODE_UNWATCH_OK GH_CMD

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-t3code-unwatch-open-pr.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/t3unwatch.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export GH_STUB_LOG="$TMP/gh.log"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_STUB_LOG:?}"
case "${GH_STUB_MODE:?}" in
  bynum)
    if [ "$3" = 77 ]; then echo '{"state":"OPEN"}'; else echo '{"state":"MERGED"}'; fi ;;
  error) echo "gh: not found" >&2; exit 1 ;;
  garbage) echo "not json"; exit 0 ;;
  *) printf '{"state":"%s","mergeStateStatus":"%s","reviewDecision":"%s"}\n' \
       "${GH_STUB_STATE:-OPEN}" "${GH_STUB_MERGE_STATE:-BLOCKED}" "${GH_STUB_REVIEW:-}" ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

printf '%s' '{"tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"pullRequest":"https://github.com/o/r/pull/5054"}}' > "$TMP/p-url.json"
printf '%s' '{"tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"number":77,"repo":"o/r"}}' > "$TMP/p-num.json"
printf '%s' '{"tool_name":"mcp__t3-code__unwatch_pull_request","tool_input":{"number":78,"owner":"o","repo":"r"}}' > "$TMP/p-owner.json"
printf '%s' '{"tool_name":"mcp__t3-code__other","tool_input":{"number":77}}' > "$TMP/p-other.json"
printf '%s' 'not json' > "$TMP/p-bad.json"

FAIL=0; N=0
run() {
    local name="$1" payload="$2" want="$3" grep_for="$4" rc out
    N=$((N+1))
    : > "$GH_STUB_LOG"
    out=$(bash "$HOOK" < "$payload" 2>&1 >/dev/null); rc=$?
    if [ "$rc" != "$want" ]; then
        echo "FAIL $name: rc=$rc want=$want out=$out"; FAIL=$((FAIL+1)); return
    fi
    if [ "$grep_for" != "-" ] && ! grep -q -- "$grep_for" <<<"$out"; then
        echo "FAIL $name: stderr lacks '$grep_for': $out"; FAIL=$((FAIL+1)); return
    fi
    if [ "$GH_STUB_MODE" = bynum ]; then
        local expected=""
        [ -z "$5" ] || expected="pr view $5 --json state,mergeStateStatus,reviewDecision"
        if [ "$(cat "$GH_STUB_LOG")" != "$expected" ]; then
            echo "FAIL $name: expected gh '$expected', got '$(cat "$GH_STUB_LOG")'"; FAIL=$((FAIL+1)); return
        fi
    fi
    echo "ok   $name"
}

export GH_STUB_MODE=ok
GH_STUB_STATE=OPEN GH_STUB_MERGE_STATE=BLOCKED run "open+blocked denied, names state=OPEN" "$TMP/p-url.json" 2 "state=OPEN"
GH_STUB_STATE=OPEN GH_STUB_MERGE_STATE=BLOCKED run "deny names override" "$TMP/p-url.json" 2 "T3CODE_UNWATCH_OK"
GH_STUB_STATE=OPEN GH_STUB_MERGE_STATE=BLOCKED run "deny prints mergeStateStatus" "$TMP/p-url.json" 2 "mergeStateStatus=BLOCKED"
if grep -q -- "pr view 5054 --repo github.com/o/r" "$GH_STUB_LOG"; then echo "ok   url resolved to repo+number"; else echo "FAIL url resolution: $(cat "$GH_STUB_LOG")"; FAIL=$((FAIL+1)); fi
GH_STUB_STATE=OPEN run "number+repo payload denied" "$TMP/p-num.json" 2 "state=OPEN"
if grep -q -- "pr view 77 --repo o/r" "$GH_STUB_LOG"; then echo "ok   number+repo payload passes --repo o/r to gh"; else echo "FAIL number+repo did not reach gh with --repo: $(cat "$GH_STUB_LOG")"; FAIL=$((FAIL+1)); fi
GH_STUB_STATE=OPEN run "owner+slashless repo payload denied" "$TMP/p-owner.json" 2 "state=OPEN"
if grep -q -- "pr view 78 --repo o/r" "$GH_STUB_LOG"; then echo "ok   owner+repo combined as o/r"; else echo "FAIL owner+repo not combined: $(cat "$GH_STUB_LOG")"; FAIL=$((FAIL+1)); fi
GH_STUB_STATE=MERGED run "MERGED allowed" "$TMP/p-url.json" 0 -
GH_STUB_STATE=CLOSED run "CLOSED allowed" "$TMP/p-url.json" 0 -
GH_STUB_STATE=UNKNOWN run "unexpected state fails open with warning" "$TMP/p-url.json" 0 "unexpected state"
GH_STUB_STATE=OPEN run "other tool ignored" "$TMP/p-other.json" 0 -
if [ ! -s "$GH_STUB_LOG" ]; then echo "ok   other tool never calls gh"; else echo "FAIL other tool called gh"; FAIL=$((FAIL+1)); fi

T3CODE_UNWATCH_OK=1 GH_STUB_STATE=OPEN run "override allows OPEN" "$TMP/p-url.json" 0 "T3CODE_UNWATCH_OK"
T3CODE_UNWATCH_OK=1 GH_STUB_STATE=OPEN run "override allow is printed with state and PR" "$TMP/p-url.json" 0 "state=OPEN"
if [ ! -e "$HOME/.himmel" ]; then echo "ok   override writes no file ledger"; else echo "FAIL override wrote under HOME: $(ls -A "$HOME/.himmel")"; FAIL=$((FAIL+1)); fi

mkdir -p "$TMP/seam"
printf '#!/usr/bin/env bash\nprintf %s\n' "'{\"state\":\"OPEN\",\"mergeStateStatus\":\"BLOCKED\",\"reviewDecision\":\"\"}\n'" > "$TMP/seam/gh-open"
printf '#!/usr/bin/env bash\nexit 4\n' > "$TMP/seam/gh-fail"
chmod +x "$TMP/seam/gh-open" "$TMP/seam/gh-fail"
GH_CMD="$TMP/seam/gh-open" GH_STUB_STATE=MERGED run "GH_CMD names the gh the guard runs, ahead of PATH" "$TMP/p-url.json" 2 "state=OPEN"
GH_CMD="$TMP/seam/gh-fail" GH_STUB_STATE=MERGED run "a failing GH_CMD takes the warn path" "$TMP/p-url.json" 0 "failed (rc=4)"

GH_STUB_MODE=error run "unreadable PR fails open with warning" "$TMP/p-url.json" 0 "WARNING"
GH_STUB_MODE=garbage run "garbage gh output fails open with warning" "$TMP/p-url.json" 0 "WARNING"
run "unparseable hook input fails open with warning" "$TMP/p-bad.json" 0 "WARNING"

printf '%s' '{"tool_name":"mcp__t3-code__tool_call","tool_input":{"name":"unwatch_pull_request","arguments":{"pullRequest":"https://github.com/o/r/pull/5054"}}}' > "$TMP/w-url.json"
printf '%s' '{"tool_name":"mcp__t3_code__tool_call","tool_input":{"name":"unwatch_pull_request","toolSummary":"x","arguments":{"number":77,"repo":"o/r"}}}' > "$TMP/w-num.json"
printf '%s' '{"tool_name":"mcp__t3-code__tool_call","tool_input":{"name":"t3_thread_read","arguments":{"pullRequest":"https://github.com/o/r/pull/5054"}}}' > "$TMP/w-other.json"
printf '%s' '{"tool_name":"mcp__t3-code__tool_call","tool_input":{"name":7}}' > "$TMP/w-bad.json"
GH_STUB_STATE=OPEN run "a wrapped URL for an open PR is denied" "$TMP/w-url.json" 2 "state=OPEN"
GH_STUB_STATE=MERGED run "a wrapped URL for a merged PR is allowed" "$TMP/w-url.json" 0 -

export GH_STUB_MODE=bynum
jq '.tool_input.arguments = {repository:"o/r",number:77}' "$TMP/w-num.json" > "$TMP/open.json"
jq '.tool_input.arguments.number = 78' "$TMP/open.json" > "$TMP/merged.json"
run "U-W1: wrapped open PR" "$TMP/open.json" 2 "still open" "77 --repo o/r"
run "U-W2: wrapped merged PR" "$TMP/merged.json" 0 - "78 --repo o/r"
run "U-W3: other inner tool ignored" "$TMP/w-other.json" 0 - ""
run "U-W4: malformed wrapper defers to thread-tools" "$TMP/w-bad.json" 0 "guard-t3-thread-tools" ""
T3CODE_UNWATCH_OK=1 run "U-W5: override lifts a wrapped open PR" "$TMP/open.json" 0 "T3CODE_UNWATCH_OK" "77 --repo o/r"

jq '.tool_input |= (.toolSummary = "Unwatch PR" | .arguments.toolSummary = "https://github.com/o/r/pull/78")' "$TMP/open.json" > "$TMP/conflict.json"
jq '.tool_name = "mcp__t3_code__unwatch_pull_request" | .tool_input |= (.arguments + {toolSummary})' "$TMP/conflict.json" > "$TMP/direct.json"
run "U-W6: direct summary" "$TMP/direct.json" 2 "still open" "77 --repo o/r"
run "U-W6: conflicting summaries" "$TMP/conflict.json" 2 "still open" "77 --repo o/r"
jq '.tool_input |= (del(.toolSummary) | .note = "https://github.com/o/r/pull/78")' "$TMP/open.json" > "$TMP/note.json"
run "U-W7: wrapper note ignored" "$TMP/note.json" 2 "still open" "77 --repo o/r"
jq '.tool_input = {toolSummary:"https://github.com/o/r/pull/77"}' "$TMP/direct.json" > "$TMP/summary.json"
run "U-W8: summary alone names no target" "$TMP/summary.json" 0 "no PR number" ""
jq '.tool_input.arguments = {}' "$TMP/note.json" > "$TMP/note-only.json"
run "wrapper note alone names no target" "$TMP/note-only.json" 0 "no PR number" ""
jq '.tool_input = {repository:"o/r",number:78,note:"see https://github.com/o/r/pull/77"}' "$TMP/direct.json" > "$TMP/text.json"
run "U-W9: number outranks free text" "$TMP/text.json" 0 - "78 --repo o/r"
jq '.tool_input.url = "https://github.com/o/r/pull/78" | .tool_input.number = 77' "$TMP/text.json" > "$TMP/explicit.json"
run "explicit URL outranks number and text" "$TMP/explicit.json" 0 - "78 --repo github.com/o/r"
jq 'del(.tool_input.number)' "$TMP/text.json" > "$TMP/fallback.json"
run "free text is the last resort" "$TMP/fallback.json" 2 "still open" "77 --repo github.com/o/r"

nolib="$TMP/tree/scripts/hooks"
mkdir -p "$nolib/lib"
cp "$HOOK" "$nolib/"
cp "$SCRIPT_DIR/lib/hook-jq.sh" "$nolib/lib/"
HOOK="$nolib/${HOOK##*/}"
run "U-W10: missing wrapper library warns" "$TMP/open.json" 0 "lib/t3-tool-call.sh missing" ""
if ! node -e '
    const {sourcedClosure} = require(process.argv[1]);
    const {unresolved} = sourcedClosure(process.argv[2], process.argv[3]);
    if (!unresolved.some(line => line.includes("lib/t3-tool-call.sh"))) process.exit(1);
' "$SCRIPT_DIR/hook-integrity.js" "$HOOK" "$TMP/tree"; then
    echo "FAIL U-W10: missing library source was not reported"; FAIL=$((FAIL+1))
fi

echo "$((N-FAIL))/$N cases (+ side checks) ; failures=$FAIL"
[ "$FAIL" = 0 ]

#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-worker-context-handoff.sh: the restore
# gate. After a compaction a chief-spawned worker is denied ordinary tool calls
# until it has read both restore files; the hand-off calls always pass. Nothing
# is refused for the size of a session. Every case runs against a synthetic
# session transcript.
#
# bash 3.2-safe. Platform guard: env vars, jq, sha256sum/shasum.
set -uo pipefail
export JIRA_PROJECTS=HIMMEL,PROJ

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-worker-context-handoff.sh"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/override-env.sh"
scrub_override_env
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_NAME HANDOVER_DIR CLAUDE_CONFIG_DIR \
    CONTEXT_FILL_TRANSCRIPT CLAUDE_CODE_SESSION_ID CLAUDE_PID \
    HIMMEL_WORKER_SESSION_CONTEXT_MODE HIMMEL_WORKER_SESSION_AUTOCOMPACT CLAUDE_CODE_AUTO_COMPACT_WINDOW \
    HIMMEL_WORKER_SESSION_CONTEXT_SHARE WORKER_SESSION_CONTEXT_HANDOFF_OK HIMMEL_WORKER \
    GUARD_CONTEXT_HANDOFF_BRIEF_LINT BRIEF_LINT_JIRA_CLI BRIEF_LINT_MIRROR GUARD_TEST_CORE \
    HIMMEL_WORKER_RESTORE_GATE HIMMEL_WORKER_RESTORE_DIR HIMMEL_WORKER_CONTRACT HIMMEL_WORKER_CONTRACT_SHA256 \
    WORKER_RESTORE_GATE_OK
unset HIMMEL_LEG_CONTEXT_MODE HIMMEL_LEG_CONTEXT_SHARE HIMMEL_LEG_AUTOCOMPACT # old-term-ok
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/guard-worker-ctx.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd)"
CFG="$T/cfg"
DIR="$T/handovers/u/himmel"
mkdir -p "$CFG/projects/p" "$CFG/plugins/claude-hud/context-cache" "$DIR"
DOC="$DIR/ACME-9-N77-thing-2026-10-06.md"
TR="$CFG/projects/p/sess.jsonl"
run_worker() {
    env HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=T-chief CLAUDE_CONFIG_DIR="$CFG" \
        HANDOVER_DIR="$T/handovers" "$@"
}

sha() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
    else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi
}

session() {
    jq -cn --arg t "$1" --arg ts "${2-$(date -u +%Y-%m-%dT%H:%M:%S.000Z)}" \
        '{type:"user",timestamp:$ts,message:{role:"user",content:$t}}' > "$TR"
    printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":1}}}' >> "$TR"
}
fill() {
    printf '{"used_percentage":%s,"remaining_percentage":%s,"context_window_size":%s,"saved_at":%s000}' \
        "$1" "$((100 - $1))" "${2:-200000}" "$(date +%s)" > "$CFG/plugins/claude-hud/context-cache/$(sha "$TR").json"
}
doc() { printf -- '---\n---\n# brief\n\n## Results (newest at the bottom)\n\n%s\n' "$1" > "$DOC"; }

check() {
    local label="$1" expect="$2" json="$3"; shift 3
    local rc got
    printf '%s' "$json" | run_worker "$@" bash "$HOOK" >/dev/null 2>&1
    rc=$?
    case "$rc" in 0) got=allow ;; 2) got=block ;; *) got="?(rc=$rc)" ;; esac
    if [ "$got" = "$expect" ]; then ok "$label"; else bad "$label - expected $expect got $got"; fi
}
bash_call() { jq -cn --arg c "$1" --arg t "$TR" --arg w "$REPO" '{tool_name:"Bash",tool_input:{command:$c},transcript_path:$t,cwd:$w}'; }
tool_call() { jq -cn --arg n "$1" --arg t "$TR" --arg w "$REPO" '{tool_name:$n,tool_input:{},transcript_path:$t,cwd:$w}'; }
write_call() { jq -cn --arg n "$1" --arg p "$2" --arg t "$TR" --arg w "$REPO" '{tool_name:$n,tool_input:{file_path:$p,content:"x"},transcript_path:$t,cwd:$w}'; }
pc_call() { jq -cn --arg g "${1:-auto}" --arg t "$TR" --arg w "$REPO" '{hook_event_name:"PreCompact",trigger:$g,transcript_path:$t,cwd:$w,session_id:"s"}'; }
deny_text() {
    local json="$1"; shift
    # shellcheck disable=SC2069
    printf '%s' "$json" | run_worker "$@" bash "$HOOK" 2>&1 >/dev/null
}
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 - lacks '$2' - got: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 - has '$2'" ;; *) ok "$1" ;; esac; }

REPO="$T/repo"
g() { git -C "$REPO" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@t -c user.name=t "$@"; }
git init -q --bare "$T/up.git"
git init -q "$REPO"
printf 'a\n' > "$REPO/a"
g add a
g commit -qm one
g remote add origin "$T/up.git"
g push -q -u origin HEAD:refs/heads/main 2>/dev/null
g branch -q --set-upstream-to=origin/main

session "load $DOC and continue"
doc "- 10:01 LIVE — working"
LS="$(bash_call 'ls')"
echo "== nothing is refused for the size of a session =="
fill 100
check "100 % full, an ordinary call passes" allow "$LS"
check "100 % full, an Edit passes" allow "$(write_call Edit "$T/notes.md")"
check "100 % full, an auto compaction passes" allow "$(pc_call)"
for m in compact handoff; do
    check "an older size mode ($m) refuses nothing" allow "$LS" "HIMMEL_WORKER_SESSION_CONTEXT_MODE=$m" HIMMEL_WORKER_SESSION_CONTEXT_SHARE=1 CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000
done
silent="$(printf '%s' "$LS" | run_worker bash "$HOOK" 2>&1)"
if [ -z "$silent" ]; then ok "... with no output at all"; else bad "... printed: $silent"; fi
echo "== the restore gate: HIMMEL_WORKER_RESTORE_GATE=1 holds a compacted worker until both restore files are read =="
FX="$HOOKS/../handover/test-compact-restore-fixtures"
RESTORE_PY="$HOOKS/../handover/compact-restore.py"
GBASE="$T/restore-base"; mkdir -p "$GBASE"; chmod 700 "$GBASE"
GC="$T/gate-contract.md"
{
    # shellcheck disable=SC2016  # literal Markdown backticks
    printf '# PROJ-1 gate fixture brief\n\n> **You are N88.** Your RETASK token is `TEST-GEN1`; your chief is **`T-chief`**.\n\n'
    i=1; while [ "$i" -le 140 ]; do
        printf '%d. Contract clause %d: keep the head at the pinned sha, carry every ruling whole, run the named suites.\n' "$i" "$i"; i=$((i + 1))
    done
} > "$GC"
GSHA="$( (sha256sum "$GC" 2>/dev/null || shasum -a 256 "$GC") | cut -d' ' -f1)"
GDOC="$DIR/PROJ-1-N88-gate-2026-11-28.md"
gdoc() { { cat "$GC"; printf '\n## Results (newest at the bottom)\n\n- 10:00 LIVE — working\n'; for b in "$@"; do printf '%s\n' "$b"; done; } > "$GDOC"; }
grow() { jq -c "${2:-.}" "$FX/$1.json"; }
gsession() { session "load $GDOC and continue"; }
gboundary() { grow compact-boundary >> "$TR"; grow compact-summary >> "$TR"; }
grestore() {
    local rd="$1"; shift
    printf '{"session_id":"s","transcript_path":"%s","cwd":"%s","hook_event_name":"SessionStart","source":"compact"}' "$TR" "$REPO" |
        env HIMMEL_CONSOLE_NAME=T-chief HIMMEL_WORKER_CONTRACT="$GC" HIMMEL_WORKER_CONTRACT_SHA256="$GSHA" \
            HIMMEL_WORKER_RESTORE_DIR="$rd" HIMMEL_WORKER_RESTORE_GATE=1 HANDOVER_DIR="$T/handovers" "$@" \
            python3 -I "$RESTORE_PY" --doc "$GDOC" > "$T/gate-hdr" 2> "$T/gate-hdr.err"
}
ghook() { jq -c --rawfile h "${1:-$T/gate-hdr}" '.attachment.content = $h | .attachment.stdout = $h' "$FX/session-start-hook-success.json" >> "$TR"; }
hdr_path() { sed -n "s/^$1: //p" "$T/gate-hdr"; }
lines_of() { awk 'END { print NR }' "$1"; }
gread() {
    local p="$1" id="$2" s="${3:-1}" n="${4:-}" t="${5:-}" cap="${6:-false}" err="${7:-false}"
    [ -n "$n" ] || n="$(lines_of "$p")"; [ -n "$t" ] || t="$n"
    jq -c --arg p "$p" --arg id "$id" --argjson s "$s" \
        '(.message.content[] | select(.type == "tool_use")) |= (.id = $id | .input = (if $s > 1 then {file_path: $p, offset: $s} else {file_path: $p} end))' \
        "$FX/read-whole-use.json" >> "$TR"
    jq -c --arg p "$p" --arg id "$id" --argjson s "$s" --argjson n "$n" --argjson t "$t" --argjson cap "$cap" --argjson err "$err" \
        '(.message.content[] | select(.type == "tool_result")) |= (.tool_use_id = $id | if $err then .is_error = true else . end)
         | .toolUseResult.file.filePath = $p | .toolUseResult.file.startLine = $s | .toolUseResult.file.numLines = $n
         | .toolUseResult.file.totalLines = $t
         | if $cap then .toolUseResult.file.truncatedByTokenCap = true else del(.toolUseResult.file.truncatedByTokenCap) end' \
        "$FX/read-whole-result.json" >> "$TR"
}
greal() {
    jq -c --arg p "$2" '(.message.content[] | select(.type == "tool_use")) |= (.input.file_path = $p)' "$FX/$1-use.json" >> "$TR"
    jq -c --arg p "$2" '.toolUseResult.file.filePath = $p' "$FX/$1-result.json" >> "$TR"
}
read_call() { jq -cn --arg p "$1" --arg t "$TR" --arg w "$REPO" '{tool_name:"Read",tool_input:{file_path:$p},transcript_path:$t,cwd:$w}'; }
GATE_ON="HIMMEL_WORKER_RESTORE_GATE=1"
check_g() { check "$@" "$GATE_ON" "HIMMEL_WORKER_RESTORE_DIR=$GR"; }
check_off() { check "$@"; }
gate_text() { deny_text "$1" "$GATE_ON" "HIMMEL_WORKER_RESTORE_DIR=$GR"; }
EDIT="$(write_call Edit "$T/notes.md")"
GAPPEND="$(bash_call "bash scripts/handover/chief-kit/append-results.sh $GDOC \"BLOCKED — restore read failed\"")"

GR="$GBASE/W1"; gdoc; gsession; gboundary; grestore "$GR"
GCOPY="$(hdr_path contract)"; GPACK="$(hdr_path pack)"
has "gate setup: the real restore wrote its gated header" "Every other tool call is refused until you have." "$(cat "$T/gate-hdr")"
if [ -s "$GCOPY" ] && [ -s "$GPACK" ]; then ok "gate setup: the restore wrote both files it names"; else bad "gate setup: no restore files: $(cat "$T/gate-hdr" "$T/gate-hdr.err")"; fi
cp "$T/gate-hdr" "$T/gate-hdr-w1"

echo "-- before the restore row --"
check_g "a boundary with no restore row denies an Edit" block "$EDIT"
t_none="$(gate_text "$EDIT")"
has "the no-restore deny prints the exact BLOCKED command with the doc" "append-results.sh' '$GDOC' 'BLOCKED — restore after compaction did not run'" "$t_none"
has "... and the absolute script path" "bash '$(cd "$HOOKS/../handover/chief-kit" && pwd)/append-results.sh'" "$t_none"
has "... and the gate's bypass" "WORKER_RESTORE_GATE_OK=1" "$t_none"
check_g "before the restore row, the bare append-results.sh BLOCKED call passes" allow "$GAPPEND"

echo "-- before the reads --"
ghook
cp "$TR" "$T/gate-hook-only.jsonl"
check_g "a restore row with no reads denies an Edit" block "$EDIT"
check_g "... allows a Read of the contract copy" allow "$(read_call "$GCOPY")"
check_g "... allows a Read of the pack" allow "$(read_call "$GPACK")"
check_g "... allows a bare append-results.sh call" allow "$GAPPEND"
check_g "... allows SendMessage" allow "$(tool_call SendMessage)"
t_shut="$(gate_text "$EDIT")"
has "the before-the-reads deny names the contract copy" "$GCOPY" "$t_shut"
has "... and the pack" "$GPACK" "$t_shut"
has "... and how to read on after a stopped read" "offset set to the last line number it returned" "$t_shut"
hasnt "... and names no chief" "T-chief" "$t_shut"
echo "-- everything else is denied while gated --"
check_g "a Read of another path is denied" block "$(read_call "$T/notes.md")"
check_g "a Grep is denied" block "$(tool_call Grep)"
check_g "a bare non-hand-off bash call is denied" block "$LS"
check_g "a bare bash scripts/x.sh (the self-check case) is denied" block "$(bash_call 'bash scripts/x.sh')"
check_g "a Read of a path that only starts with the contract copy's path is denied" block "$(read_call "$GCOPY.extra")"
echo "-- hand-off calls pass while gated, and only in their bare shapes --"
RESUME="$DIR/ACME-9-N77b-thing-2026-10-06-RESUME.md"
check_g "Write the RESUME doc -> allow" allow "$(write_call Write "$RESUME")"
check_g "Edit the RESUME doc -> allow" allow "$(write_call Edit "$RESUME")"
check_g "SendMessage -> allow" allow "$(tool_call SendMessage)"
check_g "ListAgents -> allow" allow "$(tool_call ListAgents)"
check_g "TaskStop -> allow" allow "$(tool_call TaskStop)"
check_g "ToolSearch -> allow" allow "$(tool_call ToolSearch)"
for mail_tool in mcp__himmel-bus__read mcp__plugin_himmel-bus_himmel-bus__read ReadNotifications FetchInboxMessage; do
    check_g "$mail_tool (mail read) -> allow" allow "$(tool_call "$mail_tool")"
done
check_g "mcp__himmel-bus__send (not a read) -> block" block "$(tool_call mcp__himmel-bus__send)"
check_g "a prefix-near name (mcp__himmel-bus__read_all) -> block" block "$(tool_call mcp__himmel-bus__read_all)"
check_g "a Read of a file (not mail) -> block" block "$(tool_call Read)"
check_g "append-results.sh -> allow" allow \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC 'BLOCKED — context 90 %; ctx | see \`RESUME\` & (more)'")"
check_g "absolute append-results.sh -> allow" allow \
    "$(bash_call "bash /x/himmel/scripts/handover/chief-kit/append-results.sh $DOC \"WRAPPED — done\"")"
check_g "R7b append-results.sh under the retired kit path -> block" block \
    "$(bash_call "bash scripts/handover/console-kit/append-results.sh $DOC 'BLOCKED — context 90 %'")" # old-term-ok: the retired name is the input under test
check_g "append-results.sh through chief-kit -> allow" allow \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC 'BLOCKED — context 90 %'")"
check_g "absolute append-results.sh through chief-kit -> allow" allow \
    "$(bash_call "bash /x/himmel/scripts/handover/chief-kit/append-results.sh $DOC \"WRAPPED — done\"")"
check_g "queue-lock.sh release -> allow" allow "$(bash_call "bash scripts/handover/queue-lock.sh release $DOC tok")"
check_g "wrap-subtree-check.sh -> allow" allow "$(bash_call 'bash scripts/handover/wrap-subtree-check.sh')"
check_g "context-fill.sh probe -> allow" allow "$(bash_call 'bash scripts/context-fill.sh --percent')"
check_g "queue-lock.sh acquire -> block (not a hand-off)" block "$(bash_call "bash scripts/handover/queue-lock.sh acquire $DOC")"
check_g "append-results.sh && more -> block" block \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"LIVE x\" && rm -rf /srv/x")"
check_g "append-results.sh || more -> block" block \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"LIVE x\" || ls")"
check_g "append-results.sh with \$( -> block" block \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"\$(ls)\"")"
check_g "echo naming append-results.sh -> block" block "$(bash_call 'echo scripts/handover/chief-kit/append-results.sh')"
check_g "double-quoted append-results.sh -> allow" allow \
    "$(bash_call "bash \"scripts/handover/chief-kit/append-results.sh\" $DOC \"WRAPPED — done\"")"
check_g "single-quoted append-results.sh -> allow" allow \
    "$(bash_call "bash 'scripts/handover/chief-kit/append-results.sh' $DOC \"WRAPPED — done\"")"
check_g "quoted absolute path with a space -> allow" allow \
    "$(bash_call "bash \"/work/a b/himmel/scripts/handover/chief-kit/append-results.sh\" $DOC \"WRAPPED — done\"")"
check_g "single-quoted doc path with a space (as the deny message prints it) -> allow" allow \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh '/work/a b/doc.md' \"BLOCKED — why\"")"
check_g "quoted queue-lock.sh release -> allow" allow \
    "$(bash_call "bash \"scripts/handover/queue-lock.sh\" release $DOC tok")"
check_g "quoted queue-lock.sh acquire -> block" block \
    "$(bash_call "bash \"scripts/handover/queue-lock.sh\" acquire $DOC")"
check_g "quoted other script -> block" block \
    "$(bash_call "bash \"scripts/handover/chief-kit/other.sh\" $DOC")"
check_g "quoted allowed path with a chained suffix word -> block" block \
    "$(bash_call "bash \"scripts/handover/chief-kit/append-results.sh\"x $DOC")"
check_g "quoted path with a variable -> block" block \
    "$(bash_call "bash \"\$H/scripts/handover/chief-kit/append-results.sh\" $DOC")"
check_g "quoted allowed script then && more -> block" block \
    "$(bash_call "bash \"scripts/handover/chief-kit/append-results.sh\" $DOC \"LIVE x\" && ls")"
check_g "quoted path embedding a command -> block" block \
    "$(bash_call "bash \"scripts/handover/chief-kit/append-results.sh x;rm\" $DOC")"
check_g "git add -> allow" allow "$(bash_call 'git add scripts/x.sh')"
check_g "git commit -m -> allow" allow "$(bash_call 'git commit -m "wip: context hand-off"')"
check_g "git push -> allow" allow "$(bash_call 'git push origin fix/x')"
check_g "git -C <dir> commit -> allow" allow "$(bash_call 'git -C /work/tree commit -am wip')"
check_g "git commit && more -> block" block "$(bash_call 'git commit -m wip && ls')"
# shellcheck disable=SC2016 # a literal $( is the shape under test
check_g "git commit with \$( -> block" block "$(bash_call 'git commit -m "$(cat x)"')"
check_g "git status -> allow (the checkpoint reads it)" allow "$(bash_call 'git status --short')"
check_g "git rev-parse HEAD -> allow (the CHECKPOINT sha)" allow "$(bash_call 'git rev-parse HEAD')"
check_g "git log -> block (not a hand-off)" block "$(bash_call 'git log -1')"
check_g "git commitx -> block" block "$(bash_call 'git commitx')"
check_g "bare cd <dir> -> allow" allow "$(bash_call 'cd /work/tree')"
check_g "bare cd -> allow" allow "$(bash_call 'cd')"
check_g "cd <dir>; more -> block" block "$(bash_call "cd $REPO; rm -rf x")"
check_g "cd <dir> | more -> block" block "$(bash_call "cd $REPO | ls")"
check_g "cd a b -> block" block "$(bash_call 'cd a b')"
check_g "cd \"<dir with space>\" -> allow" allow "$(bash_call 'cd "/srv/a b/c"')"
check_g "cd '<dir with space>' -> allow" allow "$(bash_call "cd '/srv/a b/c'")"
check_g "cd \"<dir>\" -> allow" allow "$(bash_call "cd \"$REPO\"")"
check_g "cd \"<dir>\"; more -> block" block "$(bash_call 'cd "/srv/a b"; rm -rf x')"
check_g "cd '<dir>' && more -> block" block "$(bash_call "cd '/srv/a b' && ls")"
check_g "cd \"<dir>\" x -> block" block "$(bash_call 'cd "/srv/a" x')"
# shellcheck disable=SC2016 # a literal $VAR / $( is the shape under test
check_g 'cd "$VAR" -> block' block "$(bash_call 'cd "$VAR"')"
# shellcheck disable=SC2016
check_g 'cd $VAR -> block' block "$(bash_call 'cd $VAR')"
# shellcheck disable=SC2016
check_g 'cd "$(pwd)" -> block' block "$(bash_call 'cd "$(pwd)"')"
# shellcheck disable=SC2016 # literal backticks and <( are the shapes under test
check_g "cd \`payload\` -> block" block "$(bash_call 'cd `./payload`')"
# shellcheck disable=SC2016
check_g "git commit with backticks -> block" block "$(bash_call 'git commit -m "`id`"')"
check_g "git status; more -> block" block "$(bash_call 'git status; touch x')"
check_g "git status | more -> block" block "$(bash_call 'git status | sh')"
check_g "git push & more -> block" block "$(bash_call 'git push & touch x')"
check_g "git commit -F <( -> block" block "$(bash_call 'git commit -F <(echo x)')"
check_g "double-quoted bullet with ; -> allow" allow \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"LIVE a; b | c\"")"
# shellcheck disable=SC2016
check_g "double-quoted bullet with backticks -> block" block \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"LIVE \`id\`\"")"
check_g "escaped quote then ; -> block" block "$(bash_call "git status \\'; touch x; echo \\'")"
check_g "apostrophe in double quotes then ; -> block" block "$(bash_call "git commit -m \"it's\"; touch x; echo \"'\"")"
check_g "unclosed quote -> block" block "$(bash_call "git commit -m 'x")"
check_g "ANSI-C quote then ; -> block" block "$(bash_call "git status \$'a\\'b'; touch x #'")"
check_g "ANSI-C quote alone -> block" block "$(bash_call "git commit -m \$'x'")"
check_g "dollar-quote inside double quotes is literal -> allow" allow "$(bash_call "git commit -m \"cost \$'x'\"")"
check_g "redirect -> block" block "$(bash_call 'git status > x')"
check_g "append-results.sh; more -> block" block \
    "$(bash_call "bash scripts/handover/chief-kit/append-results.sh $DOC \"LIVE x\"; rm -rf /srv/x")"
echo "-- who is gated --"
sub_call() { printf '%s' "$1" | jq -c --arg a "$2" '. + {agent_id:$a}'; }
check_g "agent_id empty string -> not a subagent, gated" block "$(sub_call "$EDIT" '')"
check_g "agent_id non-string -> not a subagent, gated" block "$(printf '%s' "$EDIT" | jq -c '. + {agent_id:true}')"
check_g "HIMMEL_WORKER=1 changes nothing" block "$EDIT" HIMMEL_WORKER=1
mkdir -p "$T/jqhome"
printf 'def type: "string";\n' > "$T/jqhome/.jq"
check_g "the gate starts jq without the user's jq library" block "$EDIT" "HOME=$T/jqhome"
for drop in HIMMEL_CONSOLE_NAME HIMMEL_CONSOLE_LEG; do
    keep=HIMMEL_CONSOLE_LEG=1
    [ "$drop" = HIMMEL_CONSOLE_LEG ] && keep=HIMMEL_CONSOLE_NAME=T-chief
    out="$(printf '%s' "$EDIT" | env "$keep" "$GATE_ON" "HIMMEL_WORKER_RESTORE_DIR=$GR" bash "$HOOK" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ -z "$out" ]; then ok "no $drop -> not gated, no output"; else bad "no $drop: rc=$rc $out"; fi
done
check_g "malformed JSON -> allow" allow '{not json'
check_g "empty stdin -> allow" allow ''
jq -cn --arg t "load $GDOC and continue" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" \
    '{type:"user",timestamp:$ts,message:{role:"user",content:[{type:"text",text:$t}]}}' > "$TR"
gboundary
has "content as a text-block array -> the worker doc is found" "$GDOC" "$(gate_text "$EDIT")"
cp "$T/gate-hook-only.jsonl" "$TR"
echo "-- after both reads --"
gread "$GCOPY" toolu_gate_c1
cp "$TR" "$T/gate-one-read.jsonl"
check_g "one whole read of the contract copy alone keeps it shut" block "$EDIT"
gread "$GPACK" toolu_gate_p1
cp "$TR" "$T/gate-open.jsonl"
check_g "the restore row and two whole reads allow the Edit" allow "$EDIT"
check_g "... and a Grep" allow "$(tool_call Grep)"
check_g "... and an ordinary bash call" allow "$LS"
gsession
{
    grow compact-boundary '.isMeta = false | .compactMetadata.preCompactDiscoveredTools = [] | .compactMetadata.precomputed = false'
    grow compact-summary
    jq -c --rawfile h "$T/gate-hdr-w1" '.attachment.content = $h | .attachment.stdout = $h | .attachment.hookKinds = ["command"] | .rendered = [{content: $h}] | .renderedRole = "system"' "$FX/session-start-hook-success.json"
} >> "$TR"
gread "$GCOPY" toolu_gate_c1; gread "$GPACK" toolu_gate_p1
check_g "with the station-only keys added (hookKinds, rendered, isMeta, compactMetadata extras), both reads still open it" allow "$EDIT"

echo "-- coverage (C11) --"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1; gread "$GPACK" toolu_gate_p1 1 "" "" false true
check_g "C11: an errored read of the pack keeps it shut" block "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1
gp="$(lines_of "$GPACK")"
gread "$GPACK" toolu_gate_p1 1 2 "$gp"; gread "$GPACK" toolu_gate_p2 4 "$((gp - 3))" "$gp"
check_g "C11: reads of the pack leaving line 3 unread keep it shut" block "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1
gread "$GPACK" toolu_gate_p1 1 2 "$gp"; gread "$GPACK" toolu_gate_p2 3 "$((gp - 2))" "$((gp + 5))"
check_g "C11: two reads reporting different totalLines keep it shut" block "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1
gread "$GPACK" toolu_gate_p1 1 2 "$gp"; gread "$GPACK" toolu_gate_p2 3 "$((gp - 2))" "$gp"
check_g "C11: two reads that together cover every line open it" allow "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1; greal read-capped "$GPACK"; greal read-continued "$GPACK"
check_g "C11/Y5: task 0's real token-capped read and its continuation with offset open it" allow "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1; greal read-capped "$GPACK"
check_g "C11: the token-capped read alone keeps it shut" block "$EDIT"
cp "$T/gate-hook-only.jsonl" "$TR"; gread "$GCOPY" toolu_gate_c1; greal read-capped "$GPACK"
gread "$GPACK" toolu_gate_p3 251 157 407
check_g "Y5: after a token-capped read of lines 1-250, a read from 251 leaves the cut line 250 unread and keeps it shut" block "$EDIT"

echo "-- the restore directory as the transcript spells it --"
GR="$GBASE/W\"q"; gdoc; gsession; gboundary; grestore "$GR"; ghook
gread "$(hdr_path contract)" toolu_gate_cq; gread "$(hdr_path pack)" toolu_gate_pq
check_g "a restore directory with a quote (escaped in the transcript): both reads open it" allow "$EDIT"
GR="$GBASE/W1"; cp "$T/gate-open.jsonl" "$TR"
GR='' check_g "with no HIMMEL_WORKER_RESTORE_DIR, both reads still open it" allow "$EDIT"
GR="$GBASE/W1"

echo "-- two boundaries --"
cp "$T/gate-open.jsonl" "$TR"; gboundary
grestore "$GR"; ghook
has "two boundaries: the second restore takes the next ordinal" "HIMMEL-RESTORE v1 n=2" "$(sed -n 1p "$T/gate-hdr")"
check_g "two boundaries: the first restore read, the second not read -> an Edit is denied" block "$EDIT"
gread "$(hdr_path contract)" toolu_gate_c2; gread "$(hdr_path pack)" toolu_gate_p2
check_g "two boundaries: both of the second restore's files read -> allowed" allow "$EDIT"
cp "$T/gate-open.jsonl" "$TR"; gboundary
check_g "two boundaries: the first restore read, no restore row after the second -> an Edit is denied" block "$EDIT"

echo "-- a false boundary (C10) --"
cp "$T/gate-open.jsonl" "$TR"
jq -c --slurpfile b "$FX/compact-boundary.json" '.toolUseResult = {type: "text", quoted: $b[0]}' "$FX/tool-result-quoting-boundary.json" >> "$TR"
grow tool-result-quoting-boundary >> "$TR"
check_g "C10 (control): after the two reads, a tool result quoting a boundary row leaves the gate open" allow "$EDIT"

echo "-- refused restores (C1, C6) --"
GR="$GBASE/W2"; gdoc; gsession; gboundary
grestore "$GR" HIMMEL_WORKER_CONTRACT_SHA256=0000000000000000000000000000000000000000000000000000000000000000
has "C6 setup: an altered contract gives the real refused=contract header" "refused=contract" "$(sed -n 1p "$T/gate-hdr")"
ghook
check_g "C6: the refused restore row leaves the gate shut, so the next Edit is denied" block "$EDIT"
has "C6: the deny says the restore was refused" "was refused (contract)" "$(gate_text "$EDIT")"
check_g "C6: the bare append-results.sh call still passes" allow "$GAPPEND"
GR="$GBASE/W3"; gdoc; gsession; gboundary
TR_SAVE="$TR"; TR="$T/no-such-transcript.jsonl"; grestore "$GR"; TR="$TR_SAVE"
has "C1 setup: a pack the restore cannot build gives the real refused=pack header" "refused=pack" "$(sed -n 1p "$T/gate-hdr")"
ghook
check_g "C1: the refused=pack row leaves the gate shut, so the next Edit is denied" block "$EDIT"

echo "-- an unresolved chief --"
GR="$GBASE/W4"; gdoc "- 10:05 SUCCESSION accepted: T-other replaces T-chief"; gsession; gboundary; grestore "$GR"
has "unresolved setup: the real header's line 1 carries unresolved" "HIMMEL-RESTORE v1 n=1 unresolved" "$(sed -n 1p "$T/gate-hdr")"
ghook
check_g "unresolved: before the reads, an Edit is denied" block "$EDIT"
t_unres="$(gate_text "$EDIT")"
hasnt "unresolved: the gate's deny names no chief (launch)" "T-chief" "$t_unres"
hasnt "unresolved: the gate's deny names no chief (recorded)" "T-other" "$t_unres"
has "unresolved: the gate's deny points to the restore header" "HIMMEL-RESTORE header" "$t_unres"
gread "$(hdr_path contract)" toolu_gate_c4; gread "$(hdr_path pack)" toolu_gate_p4
check_g "unresolved: after both reads an ordinary call passes" allow "$LS"
echo "-- the gate fails open only where it cannot read --"
GR="$GBASE/W1"; cp "$T/gate-hook-only.jsonl" "$TR"
: > "$GR/gate.log"
check_g "an unreadable transcript passes" allow "$(jq -cn --arg t "$T/missing.jsonl" '{tool_name:"Edit",tool_input:{file_path:"x"},transcript_path:$t}')"
if [ "$(lines_of "$GR/gate.log")" = 1 ]; then ok "... and appends one line to gate.log"; else bad "... gate.log: $(cat "$GR/gate.log")"; fi
NOJQ="$T/nojq-bin"; mkdir -p "$NOJQ"
for b in bash cat grep sed awk head tail cut date dirname basename tr mkdir env printf; do
    p="$(command -v "$b" 2>/dev/null)" && [ -n "$p" ] && ln -sf "$p" "$NOJQ/$b"
done
: > "$GR/gate.log"
printf '%s' "$EDIT" | env PATH="$NOJQ" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=T-chief "$GATE_ON" "HIMMEL_WORKER_RESTORE_DIR=$GR" "$(command -v bash)" "$HOOK" >/dev/null 2>&1
rc=$?
if [ "$rc" = 0 ]; then ok "a PATH without jq passes"; else bad "a PATH without jq: rc=$rc"; fi
if [ "$(lines_of "$GR/gate.log")" = 1 ]; then ok "... and appends one line to gate.log"; else bad "... gate.log: $(cat "$GR/gate.log")"; fi
cp "$T/gate-open.jsonl" "$TR"; printf '%s' '{"type":"user","message":{"content":[{"type":"tool_res' >> "$TR"
: > "$GR/gate.log"
check_g "a half-written last row is skipped: the gate stays open" allow "$EDIT"
if [ "$(lines_of "$GR/gate.log")" = 0 ]; then ok "... and is not logged as unreadable"; else bad "... gate.log: $(cat "$GR/gate.log")"; fi

echo "-- never gated --"
cp "$T/gate-hook-only.jsonl" "$TR"
check_off "with the gate flag unset, nothing is gated (control)" allow "$EDIT" "HIMMEL_WORKER_RESTORE_DIR=$GR"
ungated_out="$(printf '%s' "$EDIT" | run_worker "HIMMEL_WORKER_RESTORE_DIR=$GR" bash "$HOOK" 2>&1)"
if [ -z "$ungated_out" ]; then ok "an ungated mode-none worker gets no output (control)"; else bad "an ungated mode-none worker printed: $ungated_out"; fi
check_g "a subagent call (agent_id) is not gated (control)" allow "$(jq -cn --arg t "$TR" '{tool_name:"Edit",tool_input:{file_path:"x"},transcript_path:$t,agent_id:"sub-1"}')"
check_g "a PreCompact event is not gated (control)" allow "$(pc_call)"
check_g "the bypass WORKER_RESTORE_GATE_OK=1 passes (control)" allow "$EDIT" WORKER_RESTORE_GATE_OK=1
check_g "WORKER_RESTORE_GATE_OK=0 keeps the gate on" block "$EDIT" WORKER_RESTORE_GATE_OK=0
check_g "a per-call WORKER_RESTORE_GATE_OK=1 prefix is command text: denied" block "$(bash_call 'WORKER_RESTORE_GATE_OK=1 ls')"
gsession
check_g "a session that never compacted is not gated" allow "$EDIT"

echo "-- the gate's time per call --"
if [ -z "${EPOCHREALTIME:-}" ]; then
    echo "  WARN the gate timing row is skipped: no EPOCHREALTIME (bash 3.2)"
else
    GATE_BUDGET_MS=300
    [ "$(uname -s)" = Darwin ] && GATE_BUDGET_MS=900 # prim-ok: Darwin timing budget
    BIG="$T/big.jsonl"
    filler_a="$(jq -c '.message.content[0].input.command = "ls -la scripts/handover" | .message.content[0].id = "toolu_fill"' <<'ROW'
{"type":"assistant","isSidechain":false,"message":{"role":"assistant","content":[{"type":"tool_use","id":"x","name":"Bash","input":{"command":"x"}}]}}
ROW
)"
    filler_u="$(jq -cn --arg c "$(awk 'BEGIN { for (i = 0; i < 70; i++) printf "line %d of a tool result that a worker read while it worked on its ticket\\n", i }')" \
        '{type:"user",isSidechain:false,message:{role:"user",content:[{type:"tool_result",tool_use_id:"toolu_fill",content:$c}]},toolUseResult:{stdout:$c}}')"
    session "load $GDOC and continue"; cp "$TR" "$BIG"
    {
        awk -v a="$filler_a" -v u="$filler_u" -v n=53900000 'BEGIN { s = 0; while (s < n) { print a; print u; s += length(a) + length(u) + 2 } }'
        grow compact-boundary; grow compact-summary
    } >> "$BIG"
    mv "$BIG" "$TR"; GR="$GBASE/W1"
    ghook "$T/gate-hdr-w1"; gread "$GCOPY" toolu_gate_c1; gread "$GPACK" toolu_gate_p1
    awk -v a="$filler_a" -v u="$filler_u" -v n=5200000 'BEGIN { s = 0; while (s < n) { print a; print u; s += length(a) + length(u) + 2 } }' >> "$TR"
    echo "  the synthetic transcript: $(wc -c < "$TR" | tr -d ' ') bytes"
    t0=${EPOCHREALTIME/./}
    printf '%s' "$EDIT" | run_worker "$GATE_ON" "HIMMEL_WORKER_RESTORE_DIR=$GR" bash "$HOOK" >/dev/null 2>&1
    rc=$?
    ms=$(( (${EPOCHREALTIME/./} - t0) / 1000 ))
    echo "  the gate's call on it: ${ms} ms (budget ${GATE_BUDGET_MS} ms)"
    if [ "$rc" = 0 ] && [ "$ms" -lt "$GATE_BUDGET_MS" ]; then ok "the gate opens on a transcript the size of the largest stored one within ${GATE_BUDGET_MS} ms"
    else bad "the gate on the largest-size transcript: rc=$rc in ${ms} ms (budget ${GATE_BUDGET_MS} ms)"; fi
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

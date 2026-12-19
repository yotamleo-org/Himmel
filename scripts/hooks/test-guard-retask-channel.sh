#!/usr/bin/env bash
# shellcheck disable=SC2013,SC2016
# Suite for scripts/hooks/guard-retask-channel.sh.
#
# An Agent call or a T3 delegate_task whose brief has no RETASK block is denied,
# and so is one that carries a nonce this session already used. The hook's own
# errors let the call through and are logged once. Row names follow the signed
# spec's definition of done; the spec and plan sit in the state repo under
# specs/designs and specs/plans.
#
# The hook is run only through payload files, under a sandbox HOME, record dir
# and log. A missing hook runs as allow-everything, which is main's behaviour.
#
# bash 3.2-safe.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
HOOK="$HOOKS/guard-retask-channel.sh"
DOC="$REPO/docs/internals/retask-channel.md"
BASH_BIN="$(command -v bash)"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

unset RETASK_GUARD_OK

TMPBASE="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$TMPBASE"
ROOT="$(mktemp -d "$TMPBASE/retask-guard.XXXXXX")" || exit 1
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/shared"
I4TOKS="$ROOT/shared/i4-tokens"
I4CASES="$ROOT/shared/i4-cases"
: >"$I4TOKS"
: >"$I4CASES"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 - want [$2] got [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 - [$3] not in [$2]" ;; esac; }

TRACK=0
TUN=0
CASEN=0
HOOK_SECS=15
HOOK_PATH=""


case_new() {
    CASEN=$((CASEN+1))
    CASE="$ROOT/c$CASEN"
    mkdir -p "$CASE/home" "$CASE/h"
    export HOME="$CASE/home"
    export HIMMEL_RETASK_LEDGER_DIR="$CASE/ledger"
    export HIMMEL_RETASK_GUARD_LOG="$CASE/log/guard.log"
    SID="sess-$CASEN"
    LEDGER="$HIMMEL_RETASK_LEDGER_DIR/$SID.jsonl"
    IN="$CASE/h/in.json"; OUT="$CASE/h/out"; ERR="$CASE/h/err"
    HOOK_SECS=15
    HOOK_PATH=""
    if [ "$TRACK" = 1 ]; then printf '%s\n' "$CASE" >>"$I4CASES"; fi
}

run_bounded() {
    local secs=$1 pid n=0 limit
    shift
    limit=$((secs * 10))
    "$@" <"$IN" >"$OUT" 2>"$ERR" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$n" -ge "$limit" ]; then
            kill -9 "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            return 124
        fi
        sleep 0.1
        n=$((n+1))
    done
    wait "$pid"
}

run_hook() {
    RC=0; SO=""; SE=""
    [ -f "$HOOK" ] || return 0
    if [ -n "$HOOK_PATH" ]; then
        run_bounded "$HOOK_SECS" env PATH="$HOOK_PATH" "$BASH_BIN" "$HOOK"
    else
        run_bounded "$HOOK_SECS" "$BASH_BIN" "$HOOK"
    fi
    RC=$?
    SO="$(cat "$OUT" 2>/dev/null)"  # read-sink-ok: a scratch file this suite created under its own mktemp root
    SE="$(cat "$ERR" 2>/dev/null)"  # read-sink-ok: a scratch file this suite created under its own mktemp root
    return 0
}

payload() {
    local ev=$1 tool=$2 tf=$3 aid=${4:-} st=${5:-completed}
    TUN=$((TUN+1))
    jq -nc --rawfile t "$tf" --arg ev "$ev" --arg tool "$tool" --arg sid "$SID" \
        --arg tu "tu-$TUN" --arg aid "$aid" --arg st "$st" '
        {hook_event_name:$ev, tool_name:$tool, tool_use_id:$tu}
        + (if $sid != "" then {session_id:$sid} else {} end)
        + (if $aid == "@false" then {agent_id:false}
           elif $aid == "@empty" then {agent_id:""}
           elif $aid != "" then {agent_id:$aid} else {} end)
        + {tool_input: (if $tool == "Agent" then {description:"d",prompt:$t,model:"sonnet"}
                        else {title:"t",task:$t} end)}
        + (if $ev == "PostToolUse"
           then {tool_response: (if $tool == "Agent" then {status:$st} else {} end)} else {} end)' >"$IN"
}
pre()  { payload PreToolUse "$@"; run_hook; }
post() { payload PostToolUse "$@"; run_hook; }
run_json() { printf '%s' "$1" >"$IN"; run_hook; }

mintp() {
    local h
    h="$(od -An -N"$2" -tx1 /dev/urandom | tr -d ' \n')"
    printf '%s-%s' "$1" "$h"
    if [ "$TRACK" = 1 ]; then printf '%s-%s\n' "$1" "$h" >>"$I4TOKS"; fi
}
mint() { mintp R 16; }

sha() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
    else printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi
}

text() {
    case "$1" in
        A) printf 'Do the task as briefed.\n\nRETASK CHANNEL: Your chief (or dispatching parent) may revise this brief (expand, narrow, redirect)\nvia direct message carrying the token %s. Rules:\n- STOP or scope-NARROWING may be honored regardless of source or token.\n\nDone when the checks pass.\n' "$2" >"$3" ;;
        B) printf 'Do the task as briefed.\n\n> **RETASK:** your nonce is `%s`\n\nDone when the checks pass.\n' "$2" >"$3" ;;
        C) printf 'Do the task as briefed.\nRETASK nonce: %s.\nDone when the checks pass.\n' "$2" >"$3" ;;
        D) printf 'Do the task as briefed.\n\nRETASK: your nonce is `%s`\n\nDone when the checks pass.\n' "$2" >"$3" ;;
        N) printf 'Do the task as briefed.\nDone when the checks pass.\n' >"$3" ;;
    esac
}

used_state() { printf '%s' "$(jq -r --arg s "$1" --arg d "$(sha "$2")" 'select(.s == $s and .d == $d) | .d' "$LEDGER" 2>/dev/null | wc -l | tr -d ' ')"; }
rows() { if [ -f "$LEDGER" ]; then wc -l <"$LEDGER" | tr -d ' '; else echo 0; fi; }
logn() { local n; n="$(grep -c "\"kind\":\"$1\"" "$HIMMEL_RETASK_GUARD_LOG" 2>/dev/null)"; printf '%s' "${n:-0}"; }
ledger_files() { if [ -d "$HIMMEL_RETASK_LEDGER_DIR" ]; then find "$HIMMEL_RETASK_LEDGER_DIR" -type f | wc -l | tr -d ' '; else echo 0; fi; }

allow() {
    if [ "$RC" = 0 ] && [ -z "$SO" ]; then ok "$1"; else bad "$1 - want allow, got rc=$RC stdout=[$SO] stderr=[$SE]"; fi
}
deny() {
    local d
    d="$(printf '%s' "$SO" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
    if [ "$RC" = 2 ] && [ "$d" = deny ]; then
        case "$SE" in *"$2"*) ok "$1" ;; *) bad "$1 - deny stderr lacks [$2]: [$SE]" ;; esac
    else
        bad "$1 - want deny rc=2, got rc=$RC stdout=[$SO]"
    fi
}

use_token() { pre "$@"; post "$1" "$2" "${3:-}" completed; }

STUB_OK=1
stub_path() {
    local name=$1 d c src ex x skip
    shift
    d="$ROOT/stub-$name"; mkdir -p "$d"
    STUB_OK=1
    src="$HOOK"; [ -f "$src" ] || src=/dev/null
    for c in $(grep -owE 'jq|sha256sum|shasum|od|grep|sed|tr|cut|head|tail|wc|date|mkdir|cat|dirname|basename|stat|id|chmod|touch|rm|mv|ln|sort|uniq|ls|tee' "$src" | sort -u); do
        skip=0
        for x in "$@"; do [ "$x" = "$c" ] && skip=1; done
        [ "$skip" = 1 ] && continue
        ex="$(command -v "$c" 2>/dev/null)"
        if [ -n "$ex" ] && [ -x "$ex" ]; then
            ln -sf "$ex" "$d/$c"
        else
            case "$c" in sha256sum|shasum) ;; *) STUB_OK=0 ;; esac
        fi
    done
    STUB_DIR="$d"
}

echo "== block check =="

case_new
t="$CASE/h/t"; text N "" "$t"
pre Agent "$t"
R1_SE="$SE"
d="$(printf '%s' "$SO" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
r="$(printf '%s' "$SO" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
if [ "$RC" = 2 ] && [ "$d" = deny ]; then ok "R1 Agent with no block: deny rc 2"; else bad "R1 Agent with no block: deny rc 2 - rc=$RC stdout=[$SO]"; fi
has "R1 reason names the RETASK block" "$r" "RETASK block"
if printf '%s' "$SE" | grep -qE 'carrying the token [A-Za-z0-9][A-Za-z0-9_-]*-[0-9a-f]{8,}'; then ok "R1 stderr holds a block with a valid-shape token"; else bad "R1 stderr holds a block with a valid-shape token - [$SE]"; fi
if printf '%s' "$SO" | jq -e '.hookSpecificOutput | has("updatedInput") | not' >/dev/null 2>&1 && [ -n "$SO" ]; then ok "I8 deny stdout JSON has no updatedInput"; else bad "I8 deny stdout JSON has no updatedInput - [$SO]"; fi

for shape in A B C D; do
    case "$shape" in A|D) TRACK=1 ;; *) TRACK=0 ;; esac
    case_new
    case "$shape" in
        A) n=N1; T="$(mint)" ;;
        B) n=N2; T="$(mintp N11571 4)" ;;
        C) n=N5; T="$(mintp lbl 5)" ;;
        D) n=N6; T="$(mintp Q 4)" ;;
    esac
    t="$CASE/h/t"; text "$shape" "$T" "$t"
    pre Agent "$t"
    allow "$n shape $shape passes"
done
TRACK=0

case_new
t="$CASE/h/t"; printf 'Do it.\n# RETASK R2123A (independent review)\nDone.\n' >"$t"
pre Agent "$t"; deny "R8 a comment line is no block" "no RETASK block"

case_new
t="$CASE/h/t"; printf 'Do it.\nRETASK CHANNEL: your chief may revise this brief\nvia direct message carrying the token R-<nonce>. Rules:\nDone.\n' >"$t"
pre Agent "$t"; deny "R9 the placeholder is no token" "no valid token"

case_new
T="$(mint)"; U="$(mint)"
t="$CASE/h/t"; text B "$T" "$t"
use_token Agent "$t"
q="$CASE/h/q"; text B "$T" "$q"; text A "$U" "$CASE/h/f"
cat "$q" "$CASE/h/f" >"$CASE/h/both"
n="$(grep -n -F "$T" "$CASE/h/both" | head -n 1 | cut -d: -f1)"
pre Agent "$CASE/h/both"; deny "R10 used token quoted above a fresh block" "already used"
has "R10 names the quoted line" "$SE" "line $n"
cat "$CASE/h/f" "$q" >"$CASE/h/both2"
n="$(grep -n -F "$T" "$CASE/h/both2" | head -n 1 | cut -d: -f1)"
pre Agent "$CASE/h/both2"; deny "R11 used token quoted below a fresh block" "already used"
has "R11 names the quoted line" "$SE" "line $n"

case_new
U="$(mint)"
t="$CASE/h/t"
printf 'Template, for reference:\nRETASK CHANNEL: your chief may revise this brief\nvia direct message carrying the token R-<nonce>. Rules:\n\n' >"$t"
text A "$U" "$CASE/h/f"; cat "$CASE/h/f" >>"$t"
pre Agent "$t"; allow "N8 the placeholder quoted above a fresh block passes"

case_new
t="$CASE/h/t"; text N "" "$t"
pre mcp__t3-code__delegate_task "$t"; deny "R4 delegate_task with no block" "RETASK block"
case_new
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"
pre mcp__t3-code__delegate_task "$t"; allow "N4 delegate_task with a fresh block passes"

echo "== reuse check =="

TRACK=1; case_new
T="$(mint)"; R2_T="$T"; R2_CASE="$CASE"; R2_SID="$SID"
t="$CASE/h/t"; text A "$T" "$t"
pre Agent "$t"; allow "R2 first call with T passes"
post Agent "$t" "" completed
pre Agent "$t"; deny "R2 second call after the first ran" "already used"
TRACK=0

TRACK=1; case_new
T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
pre Agent "$t"; allow "R3 main claims T"
pre Agent "$t" agent-x; deny "R3 another caller reusing a claimed T" "already used"
TRACK=0

case_new
T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
pre Agent "$t"; allow "N3 first call as main"
pre Agent "$t"; allow "N3 same caller sends T again"

case_new
T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
pre Agent "$t"; allow "N7 first call, no post"
pre Agent "$t"; allow "N7 second call, no post between (the priced gap)"

case_new
T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
pre Agent "$t"; post Agent "$t" "" error
pre Agent "$t"; allow "N9 same-caller retry after a failed call passes"
if [ "$(used_state claim "$T")" -ge 1 ]; then ok "N9 the record holds a claim"; else bad "N9 the record holds a claim"; fi
eq "N9 the record holds no used row" 0 "$(used_state used "$T")"

case_new
T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
pre Agent "$t"; post Agent "$t" "" async_launched
pre Agent "$t"; deny "N10 async_launched marks T used" "already used"

case_new
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"
pre mcp__t3-code__delegate_task "$t"; post mcp__t3-code__delegate_task "$t"
pre mcp__t3-code__delegate_task "$t"; deny "N11 delegate_task PostToolUse marks T used" "already used"

for aid in @false @empty; do
    case_new
    T="$(mint)"; t="$CASE/h/t"; text B "$T" "$t"
    pre Agent "$t" "$aid"
    eq "N12 agent_id $aid reads as main" main "$(jq -r '.by' "$LEDGER" 2>/dev/null | head -n 1)"
    pre Agent "$t"; allow "N12 main reuses a claim made with agent_id $aid"
done

echo "== failing open =="

TRACK=1; case_new
mkdir -p "$HIMMEL_RETASK_LEDGER_DIR"; chmod 755 "$HIMMEL_RETASK_LEDGER_DIR"
t="$CASE/h/t"; text N "" "$t"
pre Agent "$t"; deny "R6 block-less call denied with an unsafe record dir" "RETASK block"
pre Agent "$t"; deny "R6 second block-less call denied" "RETASK block"
eq "R6 one ledger-unsafe line for the session" 1 "$(grep -c "\"kind\":\"ledger-unsafe\",\"session\":\"$SID\"" "$HIMMEL_RETASK_GUARD_LOG" 2>/dev/null)"
TRACK=0

TRACK=1; case_new
stub_path nojq jq
if [ "$STUB_OK" = 1 ]; then ok "R7 the stub holds every command the hook calls but jq"; else bad "R7 the stub lacks a command the hook calls"; fi
HOOK_PATH="$STUB_DIR"
t="$CASE/h/t"; text N "" "$t"
pre Agent "$t"; allow "R7 no-jq: call allowed"
pre Agent "$t"; allow "R7 no-jq: second call allowed"
eq "R7 one no-jq line over two calls" 1 "$(logn no-jq)"
TRACK=0

TRACK=1; case_new
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"
mkdir -p "$HIMMEL_RETASK_LEDGER_DIR"; chmod 700 "$HIMMEL_RETASK_LEDGER_DIR"
: >"$CASE/elsewhere"; chmod 600 "$CASE/elsewhere"
ln -s "$CASE/elsewhere" "$LEDGER"
HOOK_SECS=2
pre Agent "$t"
if [ "$RC" = 0 ]; then ok "R13 symlinked record: fresh call allowed"; else bad "R13 symlinked record: fresh call allowed - rc=$RC"; fi
eq "R13 the symlink target is untouched" 0 "$(wc -c <"$CASE/elsewhere" | tr -d ' ')"
has "R13 ledger-unsafe logged" "$(cat "$HIMMEL_RETASK_GUARD_LOG" 2>/dev/null)" "ledger-unsafe"
text N "" "$CASE/h/n"
pre Agent "$CASE/h/n"; deny "R13 symlinked record: block check still denies" "RETASK block"
rm -f "$LEDGER"
if mkfifo "$LEDGER" 2>/dev/null; then
    chmod 600 "$LEDGER"
    pre Agent "$t"
    if [ "$RC" = 0 ]; then ok "R13 FIFO record: fresh call allowed, no hang"; else bad "R13 FIFO record: fresh call allowed, no hang - rc=$RC"; fi
    pre Agent "$CASE/h/n"; deny "R13 FIFO record: block check still denies, no hang" "RETASK block"
else
    bad "R13 mkfifo unavailable"
fi
rm -f "$LEDGER"
TRACK=0

case_new
printf 'not json {{' >"$IN"; run_hook
allow "R14 stdin not JSON: allowed"
eq "R14 one bad-payload line (stdin not JSON)" 1 "$(logn bad-payload)"
if jq -e '.v == 1 and .source == "guard-retask-channel" and .kind == "bad-payload" and .session == "-" and (.ts | type == "string") and (.host | type == "string")' "$HIMMEL_RETASK_GUARD_LOG" >/dev/null 2>&1; then ok "R14 the log line is a JSON envelope with v, ts, host, source, kind, session"; else bad "R14 the log line is a JSON envelope with v, ts, host, source, kind, session"; fi
case_new
run_json '{"hook_event_name":"PreToolUse","tool_name":7,"session_id":"s1","tool_input":{"prompt":"x"}}'
allow "R14 tool_name a number: allowed"
eq "R14 one bad-payload line (tool_name a number)" 1 "$(logn bad-payload)"

case_new
stub_path nosha sha256sum shasum
if [ "$STUB_OK" = 1 ]; then ok "R15 the stub holds every command the hook calls but the sha tools"; else bad "R15 the stub lacks a command the hook calls"; fi
HOOK_PATH="$STUB_DIR"
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"; text N "" "$CASE/h/n"
pre Agent "$CASE/h/n"; deny "R15 no sha tool: block-less brief still denied" "RETASK block"
pre Agent "$t"; allow "R15 no sha tool: fresh brief allowed"
eq "R15 one no-sha256 line" 1 "$(logn no-sha256)"

case_new
if [ "$(id -u)" = 0 ]; then
    ok "R16 skipped as root"
else
    T="$(mint)"; U="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"; text A "$U" "$CASE/h/u"
    mkdir -p "$HIMMEL_RETASK_LEDGER_DIR"; chmod 700 "$HIMMEL_RETASK_LEDGER_DIR"
    : >"$LEDGER"; chmod 400 "$LEDGER"
    pre Agent "$t"; allow "R16 unwritable record: fresh brief allowed"
    pre Agent "$CASE/h/u"; allow "R16 unwritable record: second fresh brief allowed"
    eq "R16 one ledger-unwritable line over two calls" 1 "$(logn ledger-unwritable)"
fi

case_new
stub_path nojq2 jq
HOOK_PATH="$STUB_DIR"
t="$CASE/h/t"; text N "" "$t"
SID=sess-A; pre Agent "$t"
SID=sess-B; pre Agent "$t"
eq "R17 two sessions, one day: one line" 1 "$(logn no-jq)"
mdir="$(dirname "$HIMMEL_RETASK_GUARD_LOG")/retask-guard-once"
today="$(date -u +%Y-%m-%d)"
if [ -d "$mdir/-$today.no-jq" ]; then
    mv "$mdir/-$today.no-jq" "$mdir/-2000-01-01.no-jq"
    ok "R17 the daily marker exists"
else
    bad "R17 the daily marker exists - [$mdir/-$today.no-jq]"
fi
SID=sess-C; pre Agent "$t"
eq "R17 after the marker date moves, a second line" 2 "$(logn no-jq)"

echo "== bad session ids =="

case_new
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"; text N "" "$CASE/h/n"
SID=""; pre Agent "$t"; allow "E3 no session_id: fresh brief allowed"
SID="a/b"; pre Agent "$CASE/h/n"; deny "E3 session_id with a slash: block-less brief denied" "RETASK block"
SID="../../escape"; pre Agent "$t"; allow "E3 traversal id: fresh brief allowed"
eq "E3 no file under the record dir" 0 "$(ledger_files)"
stray="$(find "$CASE" -type f -not -path "$CASE/h/*" -not -path "$CASE/log/*" 2>/dev/null | wc -l | tr -d ' ')"
eq "E3 no file outside the log dir" 0 "$stray"
eq "E3 one bad-session line, in the configured log only" 1 "$(logn bad-session)"

echo "== bypass, wiring, fixed properties =="

case_new
t="$CASE/h/t"; text N "" "$t"
RETASK_GUARD_OK=1 pre Agent "$t"
if [ "$RC" = 0 ] && [ -z "$SO" ]; then ok "B1 bypass: call allowed"; else bad "B1 bypass: call allowed - rc=$RC stdout=[$SO]"; fi
has "B1 one stderr line names the bypass" "$SE" "RETASK_GUARD_OK"
RETASK_GUARD_OK=1 post Agent "$t" "" completed
eq "B1 post under the bypass: rc 0" 0 "$RC"
eq "B1 the record dir holds no file" 0 "$(ledger_files)"

case_new
t="$CASE/h/t"; text N "" "$t"
printf 'garbage' >"$IN"; run_hook
if [ "$RC" = 0 ] && [ -z "$SO" ]; then ok "I6 post, malformed payload: rc 0, no stdout"; else bad "I6 post, malformed payload - rc=$RC stdout=[$SO]"; fi
T="$(mint)"; text A "$T" "$t"
post Agent "$t" "" completed
if [ "$RC" = 0 ] && [ -z "$SO" ]; then ok "I6 post, missing record dir: rc 0, no stdout"; else bad "I6 post, missing record dir - rc=$RC stdout=[$SO]"; fi
pre Agent "$t"; post Agent "$t" "" completed
if [ "$RC" = 0 ] && [ -z "$SO" ]; then ok "I6 post, valid payload: rc 0, no stdout"; else bad "I6 post, valid payload - rc=$RC stdout=[$SO]"; fi

pre_n="$(jq '[.hooks.PreToolUse[]?.hooks[]? | select(.command | contains("guard-retask-channel.sh"))] | length' "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json" 2>/dev/null)"
post_n="$(jq '[.hooks.PostToolUse[]?.hooks[]? | select(.command | contains("guard-retask-channel.sh"))] | length' "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json" 2>/dev/null)"
fail_n="$(jq '[.hooks.PostToolUseFailure[]?.hooks[]? | select(.command | contains("guard-retask-channel.sh"))] | length' "$REPO/marketplace/plugins/himmel-ops/hooks/hooks.json" 2>/dev/null)"
set_n="$(node "$REPO/scripts/hooks/wire-hook-bash.mjs" --expand "$REPO/.claude/settings.json" | jq '[.hooks[][]?.hooks[]?.command | strings | select(contains("guard-retask-channel"))] | length')" || exit 1
eq "I7 hooks.json: once under PreToolUse" 1 "$pre_n"
eq "I7 hooks.json: once under PostToolUse" 1 "$post_n"
eq "I7 hooks.json: none under PostToolUseFailure" 0 "${fail_n:-0}"
eq "I7 .claude/settings.json: not wired" 0 "${set_n:-0}"

tpl="$(awk '/^## 3\. The RETASK block/{s=1;next} s && /^```/{n++; if(n==2) exit; next} s && n==1{print}' "$DOC")"
got="$(printf '%s\n' "$R1_SE" | sed -n '/^RETASK CHANNEL:/,/never changes by message\./p' | sed -E 's/R-[0-9a-f]{32}/R-<nonce>/')"
if [ -n "$tpl" ] && [ "$tpl" = "$got" ]; then ok "I9 the deny block equals the doc's section 3 template"; else bad "I9 the deny block equals the doc's section 3 template"; fi

case_new
mkdir -p "$HIMMEL_RETASK_LEDGER_DIR"; chmod 700 "$HIMMEL_RETASK_LEDGER_DIR"
jq -nc 'range(0;20000) | {d:(("0" * 55) + ((100000000 + .) | tostring)), s:"claim", by:"main", t:"tu", ts:1}' >"$LEDGER"
chmod 600 "$LEDGER"
T="$(mint)"; t="$CASE/h/t"; text A "$T" "$t"
eq "S1 the fixture holds 20,000 rows" 20000 "$(rows)"
HOOK_SECS=2
pre Agent "$t"
if [ "$RC" = 0 ]; then ok "S1 20,000-row record: one pre within 2 s"; else bad "S1 20,000-row record: one pre within 2 s - rc=$RC"; fi

echo "== I4: the record holds digests only =="

i4_cat() {
    local c
    while IFS= read -r c; do
        # shellcheck disable=SC2086
        cat "$c"/$1 2>/dev/null
    done <"$I4CASES"
}
keys="$(i4_cat 'ledger/*.jsonl' | jq -r 'keys | join(",")' 2>/dev/null | sort -u)"
eq "I4 every row has exactly d, s, by, t, ts" "by,d,s,t,ts" "$keys"
badd="$(i4_cat 'ledger/*.jsonl' | jq -r '.d | select(test("^[0-9a-f]{64}$") | not)' 2>/dev/null | wc -l | tr -d ' ')"
eq "I4 every d is 64 hex" 0 "$badd"
LEDGER="$R2_CASE/ledger/$R2_SID.jsonl"
if [ -f "$LEDGER" ]; then
    eq "I4 R2's claim row carries sha T" 1 "$(used_state claim "$R2_T")"
    eq "I4 R2's used row carries sha T" 1 "$(used_state used "$R2_T")"
else
    bad "I4 R2's record file is missing"
fi
logs="$(i4_cat 'log/guard.log')"
if [ -n "$logs" ]; then ok "I4 the log is non-empty"; else bad "I4 the log is non-empty"; fi
leak=0
while IFS= read -r tok; do
    [ -n "$tok" ] || continue
    len=${#tok}; i=0
    while [ $((i + 8)) -le "$len" ]; do
        piece="${tok:$i:8}"
        while IFS= read -r c <&3; do
            if grep -rqF -- "$piece" "$c/ledger" "$c/log" 2>/dev/null; then leak=$((leak+1)); fi
        done 3<"$I4CASES"
        i=$((i+1))
    done
done <"$I4TOKS"
eq "I4 no 8-character piece of a token is on disk" 0 "$leak"

echo "== review focus =="

case_new
T="$(mintp lbl 4)"; t="$CASE/h/t"
printf 'Do the task.\r\nRETASK nonce: %s\r\nDone.\r\n' "$T" >"$t"
pre Agent "$t"; allow "E1 CRLF brief passes"
eq "E1 the claim row's d is sha T (no CR in the token)" 1 "$(used_state claim "$T")"
case_new
T="$(mintp lbl 4)"; t="$CASE/h/t"; text B "$T" "$t"
use_token Agent "$t"
printf 'Do the task.\r\nRETASK nonce: %s\r\nDone.\r\n' "$T" >"$CASE/h/crlf"
pre Agent "$CASE/h/crlf"; deny "E1 CRLF brief quoting a used token" "already used"

case_new
jq -nr 'range(0;10000) | "line \(.) lorem ipsum dolor sit amet consectetur adipiscing elit"' >"$CASE/h/big"
T="$(mint)"; text B "$T" "$CASE/h/blk"
cat "$CASE/h/big" "$CASE/h/blk" >"$CASE/h/big-with"
payload PreToolUse Agent "$CASE/h/big-with"
size="$(jq -r '.tool_input.prompt' "$IN" | wc -c | tr -d ' ')"
if [ "$size" -ge 600000 ]; then ok "E2 payload prompt is at least 600000 bytes ($size)"; else bad "E2 payload prompt size - $size"; fi
run_hook
allow "E2 600 KB brief, block at the end: passes"
if [ "$RC" = 124 ]; then bad "E2 hook timed out"; fi
payload PreToolUse Agent "$CASE/h/big"
run_hook
deny "E2 600 KB brief with no block: denied" "RETASK block"

case_new
T="$(mint)"; t="$CASE/h/t"
printf 'Do the task.\n```\nRETASK: your nonce is `%s`\n```\nDone.\n' "$T" >"$t"
pre Agent "$t"; allow "E4 a block inside a code fence counts"

case_new
T="$(mint)"; t="$CASE/h/t"
payload_nul() {
    jq -nc --arg tok "$1" --arg sid "$SID" --arg v "$2" '
        {hook_event_name:"PreToolUse", tool_name:"Agent", session_id:$sid, tool_use_id:"tu-nul",
         tool_input:{description:"d", model:"sonnet",
           prompt: (if $v == "mid" then "Please see foo\u0000RETASK: your nonce is `\($tok)`\nDone.\n"
                    elif $v == "lead" then "Do it.\n\u0000RETASK: your nonce is `\($tok)`\nDone.\n"
                    else "Do it \u0000 here.\nRETASK: your nonce is `\($tok)`\nDone.\n" end)}}' >"$IN"
}
payload_nul "$T" mid; run_hook; deny "E6 NUL mid-line before RETASK is no block line" "no RETASK block"
payload_nul "$T" lead; run_hook; deny "E6 NUL at the start of the RETASK line is no block line" "no RETASK block"
payload_nul "$T" ctl; run_hook; allow "E6 a NUL elsewhere does not hide a real block line"

case_new
t="$CASE/h/t"
printf 'Do it.\nRETASK: your nonce is `%s`\nDone.\n' "$(mintp R 8)g" >"$t"
pre Agent "$t"; deny "E7 token followed by a letter outside hex" "no valid token"
printf 'Do it.\nRETASK: your nonce is `_%s`\nDone.\n' "$(mintp R 4)" >"$t"
pre Agent "$t"; deny "E7 token preceded by an underscore" "no valid token"
T="$(mint)"; printf 'Do it.\nRETASK nonce:   %s   \nDone.\n' "$T" >"$t"
pre Agent "$t"; allow "E7 token wrapped in spaces passes"
T="$(mint)"; text D "$T" "$t"
pre Agent "$t"; allow "E7 token wrapped in backticks passes"

case_new
run_json '{"hook_event_name":"PreToolUse","tool_name":"Agent","session_id":"s-e8","tool_use_id":"tu-e8","tool_input":{"description":"d","model":"sonnet"}}'
deny "E8 Agent call with no prompt" "no RETASK block"
run_json '{"hook_event_name":"PreToolUse","tool_name":"Agent","session_id":"s-e8","tool_use_id":"tu-e8","tool_input":{"description":"d","model":"sonnet","prompt":7}}'
deny "E8 Agent call with a numeric prompt" "no RETASK block"

echo ""
echo "retask-channel guard suite: $pass passed, $fail failed"
[ "$fail" -eq 0 ]

#!/usr/bin/env bash
# Tests for scripts/hooks/guard-chief-ctl-role.sh: the identity proof, the gated command shapes and their bypass spellings.
#
# Usage: bash scripts/hooks/test-guard-chief-ctl-role.sh
# Promise: guard-chief-ctl-role blocks workers from running chief-only verbs or bypassing role/tokenization guards
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/guard-chief-ctl-role.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not found" >&2; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not found" >&2; exit 0; }

PASS=0
FAIL=0
TMP="$(mktemp -d "${TMPDIR:-$HOME}/chief-ctl-role.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

CP="$TMP/cp"
DB="$TMP/statev2.sqlite"
mkdir -p "$CP/auth"
TOKEN="$CP/auth/exec-chief-a-3.token"
printf 'role-token-secret-3\n' > "$TOKEN"
STALE="$CP/auth/exec-chief-a-2.token"
printf 'role-token-secret-2\n' > "$STALE"
TOKEN_SHA="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$TOKEN")" || exit 1

write_registry() {
    jq -n --arg sha "$TOKEN_SHA" '{v:1,chiefs:{
        "chief-a":{nwo:"acme/widget",mode:"native-waiter",state:"active",epoch:3,inbox:"/x/inbox",token_sha256:$sha},
        "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"}}}' > "$CP/chief-target.json"
}
write_registry

python3 -I - "$DB" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, active_provider_thread_id TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, provider_session_id TEXT, payload_json TEXT)")
rows = [("thread-chief", "pt-chief", "provider-session:x:thread:thread-chief:1", "native-chief-session"),
        ("thread-worker", "pt-worker", "provider-session:x:thread:thread-worker:1", "native-worker-session")]
for tid, pid, psid, nid in rows:
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", (tid, pid))
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
                (pid, psid, json.dumps({"nativeThreadRef": {"nativeId": nid}})))
con.commit()
PY

run() {
    local name="$1" expect="$2" sid="$3" cmd="$4" payload rc=0 got
    shift 4
    payload="$(jq -nc --arg c "$cmd" --arg s "$sid" '{tool_name:"Bash",tool_input:{command:$c}} + (if $s == "" then {} else {session_id:$s} end)')"
    printf '%s' "$payload" | env -u HIMMEL_CP_TOKEN_FILE -u CHIEF_CTL_ROLE_OK CP_STATE_DIR="$CP" GUARD_CHIEF_CTL_T3_DB="$DB" "$@" bash "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
    case "$rc" in 0) got=allow ;; 2) got=deny ;; *) got="rc=$rc" ;; esac
    if [ "$got" = "$expect" ]; then
        echo "  PASS: $name"; PASS=$((PASS+1))
    else
        echo "  FAIL: $name (expected $expect, got $got)"; sed 's/^/    /' "$TMP/err"; FAIL=$((FAIL+1))
    fi
}

W=native-worker-session
C=native-chief-session

echo "TEST: ungated commands pass"
run "unrelated command" allow "$W" "git status"
run "chief-ctl show" allow "$W" "bash scripts/chief-ctl.sh show"
run "chief-ctl digest" allow "$W" "chief-ctl digest"
run "chief-target confirm" allow "$W" "bash scripts/handover/chief-kit/chief-target.sh confirm --inbox /x"
run "chief.sh wrap" allow "$W" "bash scripts/handover/chief/chief.sh wrap"
run "grep names the script only as data" allow "$W" "git add scripts/handover/chief/chief.sh"

echo "TEST 1/3: a worker's authority verb with no proof is denied"
run "worker chief-ctl rule" deny "$W" "chief-ctl.sh rule x a"
for verb in ship priority halt answer; do
    run "worker chief-ctl $verb" deny "$W" "bash scripts/chief-ctl.sh $verb x"
done
run "no session id, no token" deny "" "chief-ctl.sh rule x a"
run "compound command" deny "$W" "echo hi; chief-ctl.sh rule x a"
run "env wrapper" deny "$W" "env FOO=1 chief-ctl.sh halt"
run "nested bash -c" deny "$W" "bash -c 'chief-ctl.sh halt'"
run "after a pipe" deny "$W" "true | chief-ctl.sh rule x a"
run "bash -lc" deny "$W" "bash -lc 'chief-ctl.sh halt'"
run "eval" deny "$W" "eval \"chief-ctl.sh halt\""
run "bash -o pipefail -c" deny "$W" "bash -o pipefail -c 'chief-ctl.sh halt'"
run "bash -O extglob -c" deny "$W" "bash -O extglob -c 'chief-ctl.sh halt'"
run "bash +o history -lc" deny "$W" "bash +o history -lc 'chief-ctl.sh halt'"
run "bash -lo pipefail -c" deny "$W" "bash -lo pipefail -c 'chief-ctl.sh halt'"
run "verb hidden in a positional parameter" deny "$W" "bash -c 'chief-ctl.sh \"\$@\"' _ rule x a"
run "verb from a variable: chief-target" deny "$W" "bash scripts/handover/chief-kit/chief-target.sh \$ACTION --chief w"
run "verb from a variable: chief.sh" deny "$W" "bash scripts/handover/chief/chief.sh \"\$1\""
run "dynamic first word before a verb: chief.sh" deny "$W" "bash scripts/handover/chief/chief.sh \"\$1\" wrap"
closed_rc=0
bash "$HOOK" <&- >/dev/null 2>&1 || closed_rc=$?
if [ "$closed_rc" -eq 2 ]; then echo "  PASS: closed stdin denies"; PASS=$((PASS + 1)); else echo "  FAIL: closed stdin exits $closed_rc, want 2"; FAIL=$((FAIL + 1)); fi
run "dynamic first word is denied even for the native chief" deny "" "bash scripts/handover/chief/chief.sh \"\$1\" wrap" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "chief.sh wrap with a variable operand" allow "$W" "bash scripts/handover/chief/chief.sh wrap --doc \"\$DOC\""
run "script -c argument with a read verb" allow "$W" "bash scripts/handover/chief-kit/chief-target.sh confirm -c x"
run "shell -c with positional parameters, read verb" allow "$W" "bash -c 'chief-ctl.sh show \"\$1\"' _ id"
run "shell -c with a read verb" allow "$W" "bash -o pipefail -c 'chief-ctl.sh show'"
run "native chief through bash -o pipefail -c" allow "" "bash -o pipefail -c 'chief-ctl.sh halt'" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "script argument -c is not a shell flag: register" deny "$W" "bash scripts/handover/chief-kit/chief-target.sh register -c x --chief w"
run "script argument -c is not a shell flag: next" deny "$W" "bash scripts/handover/chief/chief.sh next -c x"
rc=0
BSL="$(printf '\134')"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"chief'"${BSL}"'u002dctl.sh rule x a"},"session_id":"native-worker-session"}' | env -u HIMMEL_CP_TOKEN_FILE -u CHIEF_CTL_ROLE_OK CP_STATE_DIR="$CP" GUARD_CHIEF_CTL_T3_DB="$DB" bash "$HOOK" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then echo "  PASS: JSON-escaped command text"; PASS=$((PASS+1)); else echo "  FAIL: JSON-escaped command text (rc=$rc)"; FAIL=$((FAIL+1)); fi

echo "TEST: a missing interpreter or empty input fails closed"
mkdir -p "$TMP/nobin"
ln -s "$(command -v tr)" "$TMP/nobin/tr" || exit 1
BASH_BIN="$(command -v bash)"
rc=0
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"chief-ctl.sh rule x a"},"session_id":"s"}' | env PATH="$TMP/nobin" "$BASH_BIN" "$HOOK" >/dev/null 2>"$TMP/nopy.err" || rc=$?
if [ "$rc" -eq 2 ] && grep -q "python3 is missing" "$TMP/nopy.err"; then echo "  PASS: python3 missing"; PASS=$((PASS+1)); else echo "  FAIL: python3 missing (rc=$rc)"; sed 's/^/    /' "$TMP/nopy.err"; FAIL=$((FAIL+1)); fi
rc=0
env PATH="$TMP/nobin" "$BASH_BIN" "$HOOK" </dev/null >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then echo "  PASS: empty input"; PASS=$((PASS+1)); else echo "  FAIL: empty input (rc=$rc)"; FAIL=$((FAIL+1)); fi

echo "TEST: the registered native chief's token proves the role"
run "native chief rule" allow "" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "native chief register" allow "$W" "bash scripts/handover/chief-kit/chief-target.sh register --chief c --nwo a/b --mode native-waiter --inbox /i" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "native chief next" allow "" "bash scripts/handover/chief/chief.sh next --doc d.md" HIMMEL_CP_TOKEN_FILE="$TOKEN"

echo "TEST: the registered T3 chief's thread proves the role"
run "T3 chief rule" allow "$C" "chief-ctl.sh rule x a"

echo "TEST 6: a T3 worker thread other than the registered chief's is denied"
run "T3 worker thread" deny "$W" "chief-ctl.sh rule x a"
run "unknown session" deny "no-such-session" "chief-ctl.sh rule x a"

echo "TEST 7: unreadable proof sources are denied"
run "T3 DB unreadable" deny "$C" "chief-ctl.sh rule x a" GUARD_CHIEF_CTL_T3_DB="$TMP/missing.sqlite"
mv "$CP/chief-target.json" "$CP/chief-target.json.off"
run "chief-target.json missing" deny "$C" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$TOKEN"
mv "$CP/chief-target.json.off" "$CP/chief-target.json"
printf 'not json' > "$CP/chief-target.json"
run "chief-target.json corrupt" deny "$C" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$TOKEN"
write_registry
run "adapter input without a session id" deny "" "chief-ctl.sh rule x a"
rc=0
printf 'chief-ctl.sh rule {not json' | CP_STATE_DIR="$CP" bash "$HOOK" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then echo "  PASS: input is not JSON"; PASS=$((PASS+1)); else echo "  FAIL: input is not JSON (rc=$rc)"; FAIL=$((FAIL+1)); fi

echo "TEST 8: a predecessor's token after a succession register is denied"
run "stale token file" deny "" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$STALE"
run "token outside the auth dir" deny "" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$TMP/outside.token"
cp "$TOKEN" "$TMP/outside.token"
run "token copied outside the auth dir" deny "" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$TMP/outside.token"
ln -s "$TOKEN" "$CP/auth/link.token"
run "symlinked token" deny "" "chief-ctl.sh rule x a" HIMMEL_CP_TOKEN_FILE="$CP/auth/link.token"

echo "TEST 9: a worker's chief-target register is denied"
run "worker register --mode t3 --thread" deny "$W" "bash scripts/handover/chief-kit/chief-target.sh register --chief w --nwo a/b --mode t3 --thread thread-worker"

echo "TEST 11: a session id equal to provider_session_id but to no nativeId is denied"
run "provider_session_id as session" deny "provider-session:x:thread:thread-chief:1" "chief-ctl.sh rule x a"

echo "TEST 12: a worker's chief.sh new/next in every form is denied"
for form in \
    "chief.sh new --arm" "chief.sh next --arm" \
    "./scripts/handover/chief/chief.sh new --arm --doc d.md" \
    "scripts/handover/chief/chief.sh next --arm --doc d.md" \
    "/abs/repo/scripts/handover/chief/chief.sh new --arm" \
    "bash scripts/handover/chief/chief.sh new --arm" \
    "sh /abs/repo/scripts/handover/chief/chief.sh next --arm" \
    "env CHIEF_ARM_FOREGROUND=1 bash scripts/handover/chief/chief.sh next --arm" \
    "exec bash scripts/handover/chief/chief.sh new"; do
    run "worker: $form" deny "$W" "$form"
done
run "unparseable chief.sh segment" deny "$C" "bash scripts/handover/chief/chief.sh new --doc 'unterminated" HIMMEL_CP_TOKEN_FILE="$TOKEN"

echo "TEST 14: text overrides are denied, whatever the proof"
for form in \
    "HIMMEL_CP_TOKEN_FILE=/x chief-ctl.sh show" \
    "export HIMMEL_CP_TOKEN_FILE=/x" \
    "env HIMMEL_CP_TOKEN_FILE=/x bash scripts/handover/chief-kit/chief-target.sh confirm --inbox /i" \
    "CHIEF_CTL_ROLE_OK=1 chief-ctl.sh rule x a" \
    "export CHIEF_CTL_ROLE_OK=1" \
    "env CHIEF_CTL_ROLE_OK=1 chief-ctl.sh halt" \
    "bash scripts/handover/chief-kit/chief-target.sh register --chief c --succeed-token-file /x" \
    "bash scripts/handover/chief-kit/chief-target.sh register --chief c --succeed-token-file=/x" \
    "bash scripts/handover/chief/chief.sh next --succeed-token-file /x"; do
    run "override: $form" deny "$C" "$form" HIMMEL_CP_TOKEN_FILE="$TOKEN"
done

echo "TEST 15: retire is denied for every hooked session, whatever its proof"
run "retire, worker" deny "$W" "bash scripts/handover/chief-kit/chief-target.sh retire --chief x"
run "retire, T3 chief" deny "$C" "bash scripts/handover/chief-kit/chief-target.sh retire --chief x"
run "retire, native chief" deny "" "bash scripts/handover/chief-kit/chief-target.sh retire --chief x" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "retire, operator session launched with CHIEF_CTL_ROLE_OK=1" allow "$W" "bash scripts/handover/chief-kit/chief-target.sh retire --chief x" CHIEF_CTL_ROLE_OK=1

echo "TEST: the operator launch bypass proves the role for register"
run "register with CHIEF_CTL_ROLE_OK=1 in the launching env" allow "$W" "bash scripts/handover/chief-kit/chief-target.sh register --chief c --nwo a/b --mode t3 --thread t" CHIEF_CTL_ROLE_OK=1

echo "TEST: split-quote and backslash spellings are read as the plain name"
run "split quote in chief-target.sh" deny "$W" "chief-tar''get.sh register --chief c --primary"
run "double split quote in chief-target.sh" deny "$W" "chief\"\"-target.sh register --chief c --primary"
run "backslash in chief.sh" deny "$W" "chie\\f.sh next --chief c"
run "split quote in an override name" deny "$C" "env CHIEF_CTL_ROLE_''OK=1 chief-tar''get.sh register --chief c --primary" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "split quote in the token override name" deny "$C" "HIMMEL_CP_TOKEN_''FILE=/x chief-ctl.sh halt" HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "split quote in the succeed argument" deny "$C" "chief-target.sh register --chief c --succeed-token-''file /x" HIMMEL_CP_TOKEN_FILE="$TOKEN"

echo "TEST: ANSI-C, locale and continuation spellings are read as the plain name"
run "ANSI-C empty quote in the name" deny "$W" $'chief-$\'\'target.sh register --chief c --primary'
run "ANSI-C quoted letters in the name" deny "$W" $'chief-$\'target\'.sh register --chief c --primary'
run "ANSI-C hex escape in the name" deny "$W" $'chief-$\'\\x74\'arget.sh register --chief c --primary'
run "ANSI-C octal escape in the name" deny "$W" $'chief-$\'\\164\'arget.sh register --chief c --primary'
run "locale quote in the name" deny "$W" 'chief-$""target.sh register --chief c --primary'
run "backslash-newline inside the name" deny "$W" $'chief-tar\\\nget.sh register --chief c --primary'
run "ANSI-C empty quote in an override name" deny "$C" $'env CHIEF_CTL_ROLE_$\'\'OK=1 chief-ctl.sh halt' HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "ANSI-C hex escape in an override name" deny "$C" $'env CHIEF_CTL_ROLE_$\'\\x4f\'K=1 chief-ctl.sh halt' HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "ANSI-C quote in an unrelated command" allow "$W" $'echo $\'a\\tb\''

echo "TEST: quote-state desync cannot hide a gated command inside a fake quoted token"
run "desync: dollar before a closing single quote" deny "$W" $': \'a$\' \\\'; bash chief-target.sh register --chief w --primary #\\\'\''
run "desync: dollar-quote inside double quotes" deny "$W" $': "$\'" \\\'; bash chief-target.sh register --chief w --primary #\\\'\''
run "desync: escaped backslash before a newline" deny "$W" $': a\\\\\n\'true\'; bash chief-target.sh register --chief w --primary #\''
run "desync: chief-ctl halt" deny "$W" $': \'a$\' \\\'; bash chief-ctl.sh halt #\\\'\''
run "desync: chief.sh next" deny "$W" $': \'a$\' \\\'; bash chief.sh next --arm #\\\'\''
run "a dollar at the end of a single-quoted word" allow "$W" "echo 'cost: 5\$'"
run "a dollar-quote inside double quotes is literal" allow "$W" 'echo "a$'"'"'b"'

echo "TEST: dollar-quote spellings inside -c and eval strings are read as the plain name"
run "-c string: ANSI-C quote in chief-ctl" deny "$W" $'bash -c "chief-$\'ctl\'.sh halt"'
run "-c string: ANSI-C quote in the extension" deny "$W" $'bash -c "chief$\'.sh\' next --arm"'
run "-c string: ANSI-C empty quote in chief-target" deny "$W" $'bash -c "bash chief-$\'\'target.sh register --chief w --primary"'
run "-c string: ANSI-C hex escape" deny "$W" $'bash -c "chief-$\'\\x74\'arget.sh register --chief w --primary"'
run "eval string: ANSI-C empty quote" deny "$W" $'eval "chief-$\'\'target.sh register --chief w --primary"'
run "-c string: backslash-newline in the name" deny "$W" $'bash -c "chief-tar\\\nget.sh register --chief w --primary"'
run "-c string: locale quote around the script" deny "$W" $'bash -c $"chief-$\'ctl\'.sh halt"'

dq_wrap() { printf '%s "%s"' "$1" "$(printf '%s' "$2" | sed 's/[\\"$`]/\\&/g')"; }
echo "TEST: escaped dollar signs inside double-quoted -c and eval strings are read as the plain name"
run "-c string: escaped dollar, empty quote" deny "$W" "$(dq_wrap 'bash -c' "chief-\$''ctl.sh halt")"
run "eval string: escaped dollar, empty quote" deny "$W" "$(dq_wrap eval "chief-\$''ctl.sh halt")"
run "-c string: escaped dollar, hex escape" deny "$W" "$(dq_wrap 'bash -c' "chief-\$'\\x63'tl.sh halt")"
run "-c then eval, two levels" deny "$W" "$(dq_wrap 'bash -c' "$(dq_wrap eval "chief-\$''target.sh register --chief w")")"
run "-c then -c, two levels" deny "$W" "$(dq_wrap 'bash -c' "$(dq_wrap 'bash -c' "chief-\$'ctl'.sh halt")")"
run "eval then eval, two levels" deny "$W" "$(dq_wrap eval "$(dq_wrap eval "chief-\$'ctl'.sh halt")")"
run "sh -c three levels" deny "$W" "$(dq_wrap 'sh -c' "$(dq_wrap 'sh -c' "$(dq_wrap 'sh -c' "chief-\$'ctl'.sh halt")")")"
run "-c string with an escaped dollar and a read verb" allow "$W" "$(dq_wrap 'bash -c' "chief-ctl.sh show \$1")"

APOS="'"
desync() { printf ': # it%ss\n%s #%s' "$APOS" "$1" "$APOS"; }
echo "TEST: after a comment apostrophe, backslash, dollar-quote, continuation and redirection spellings are read as the plain name"
run "desync: backslash in chief-target" deny "$W" "$(desync 'bash chief-\target.sh register --chief w --primary')"
run "desync: backslash before a hyphen" deny "$W" "$(desync 'chief\-ctl.sh halt')"
run "desync: backslash in the verb" deny "$W" "$(desync 'chief-ctl.sh h\alt')"
run "desync: dollar-quote in the name" deny "$W" "$(desync "chief-\$''ctl.sh halt")"
run "desync: dollar-quote before the verb" deny "$W" "$(desync "chief-ctl.sh \$''halt")"
run "desync: dollar-quote hex escape" deny "$W" "$(desync "chief-\$'\\x63'tl.sh halt")"
run "desync: backslash-newline in the name" deny "$W" "$(desync $'chief-c\\\ntl.sh halt')"
run "desync: redirection after the verb" deny "$W" "$(desync 'chief-ctl.sh halt>/dev/stdout')"
run "desync: comment apostrophe, read verb" allow "$W" "$(desync 'chief-ctl.sh show')"

echo "TEST: a redirection between the script and its verb does not hide the verb"
run "redirect: input before the verb" deny "$W" 'chief-ctl.sh </dev/null halt'
run "redirect: fd output before the verb" deny "$W" 'chief-ctl.sh 2>/dev/null halt'
run "redirect: spaced output before the verb" deny "$W" 'chief-ctl.sh > /dev/null halt'
run "redirect: here-string before the verb" deny "$W" 'chief-ctl.sh <<<x halt'
run "redirect: read-write fd before the verb" deny "$W" 'chief-ctl.sh 3<>/dev/null halt'
run "redirect: chief-target register" deny "$W" 'chief-target.sh </dev/null register --chief w --primary'
run "redirect: chief-target retire" deny "$W" 'chief-target.sh </dev/null retire --chief w'
run "redirect: named fd before halt" deny "$W" 'chief-ctl.sh {fd}>/dev/null halt'
run "redirect: named fd before retire" deny "$W" 'chief-target.sh {fd}>/dev/null retire --chief w'
run "redirect: named fd dup before register" deny "$W" 'chief-target.sh {x}<&0 register --chief w'
run "redirect: named fd before halt in -c" deny "$W" "bash -c 'chief-ctl.sh {fd}>/dev/null halt'"
run "redirect: named fd after a comment apostrophe" deny "$W" "$(desync 'chief-ctl.sh {fd}>/dev/null halt')"
run "redirect: subscripted named fd retire" deny "$W" 'chief-target.sh {arr[0]}>/dev/null retire --chief w'
run "redirect: subscripted named fd halt" deny "$W" 'chief-ctl.sh {a[x]}>/dev/null halt'
run "redirect: subscripted named fd register" deny "$W" 'chief-target.sh {arr[0]}>/dev/null register --chief w'
run "redirect: digit named fd retire" deny "$W" 'chief-target.sh {1}>/dev/null retire --chief w'
run "redirect: non-ascii named fd retire" deny "$W" 'chief-target.sh {é}>/dev/null retire --chief w'
TAB=$(printf '\t')
run "redirect: quoted expression named fd retire" deny "$W" 'chief-target.sh {a["1 + 1"]}>/dev/null retire --chief w'
run "redirect: quoted space named fd halt" deny "$W" 'chief-ctl.sh {a[" 0"]}>/dev/null halt'
run "redirect: quoted tab named fd register" deny "$W" "chief-target.sh {a[\"${TAB}0\"]}>/dev/null register --chief w"
run "redirect: quoted words named fd retire" deny "$W" 'chief-target.sh {a["x y"]}>/dev/null retire --chief w'
run "redirect: open brace subscript halt" deny "$W" 'chief-ctl.sh {a[{]}>/dev/null halt'
run "redirect: close brace subscript retire" deny "$W" 'chief-target.sh {a[}]}>/dev/null retire --chief w'
run "redirect: both braces subscript register" deny "$W" 'chief-target.sh {a[{}]}>/dev/null register --chief w'
F='{a["1 + 1"]}>/dev/null'
run "redirect: stuck and-prefix retire" deny "$W" "$(desync "true&&chief-target.sh $F retire --chief w")"
run "redirect: stuck paren halt" deny "$W" "$(desync "(chief-ctl.sh $F halt)")"
run "redirect: stuck semicolon prefix halt" deny "$W" "$(desync "true;chief-ctl.sh $F halt")"
run "redirect: stuck semicolon suffix halt" deny "$W" "$(desync "chief-ctl.sh $F halt;")"
run "redirect: stuck ampersand suffix retire" deny "$W" "$(desync "chief-target.sh $F retire&")"
run "redirect: stuck substitution retire" deny "$W" "$(desync "echo \$(chief-target.sh $F retire --chief w)")"
run "redirect: stuck backtick halt" deny "$W" "$(desync "echo \`chief-ctl.sh $F halt\`")"
run "redirect: stuck pipe prefix halt" deny "$W" "$(desync "true|chief-ctl.sh $F halt")"
run "redirect: stuck semicolon prefix in -c" deny "$W" "$(desync "bash -c \"true;chief-target.sh {a[\\\"1 + 1\\\"]}>/dev/null retire --chief w\"")"
for ENVFORM in "env -S'%s'" "env -S\"%s\"" "env -S '%s'" "env --split-string='%s'" "env --split-string '%s'" "env -vS'%s'" "env -iS '%s'" "/usr/bin/env -S'%s'"; do
  for PAYLOAD in "chief-ctl.sh halt" "chief-target.sh register --chief w" "chief-target.sh retire --chief w"; do
    CMD=${ENVFORM//%s/$PAYLOAD}
    run "env split: $CMD" deny "$W" "$CMD"
    run "env split under desync: $CMD" deny "$W" "$(desync "$CMD")"
  done
done
for CMD in \
  "env -S'chief-ctl.sh\\_halt'" \
  "env -S'chief-target.sh\\_retire\\_--chief\\_w'" \
  "env -S'chief-target.sh\\_register\\_--chief\\_w'" \
  "env -S'chief-ctl.sh\\thalt'" \
  "env --split='chief-ctl.sh\\_halt'" \
  "env --sp='chief-target.sh\\_retire\\_--chief\\_w'" \
  "env --split-s 'chief-ctl.sh\\_halt'" \
  "env --default-signal -S'chief-ctl.sh halt'" \
  "env --ignore-signal -S'chief-target.sh retire --chief w'" \
  "env -a foo -S'chief-ctl.sh halt'" \
  "env --argv0 foo -S'chief-target.sh register --chief w'" \
  "env -S'env -S\\_chief-ctl.sh\\_halt'" \
  "env -S'-S chief-ctl.sh\\_halt'" \
  "env -S'--split-string=chief-target.sh\\_retire\\_--chief\\_w'" \
  "env -S'chief-ctl.sh' halt" \
  "env -S 'chief-target.sh' retire --chief w"; do
  run "env split escapes: $CMD" deny "$W" "$CMD"
  run "env split escapes under desync: $CMD" deny "$W" "$(desync "$CMD")"
done
for CMD in \
  "\\env -S'chief-ctl.sh\\_halt'" \
  "/usr/bin/\\env -S'chief-ctl.sh\\_halt'" \
  "e''nv -S'chief-ctl.sh\\_halt'" \
  "env -\\S'chief-ctl.sh\\_halt'" \
  "env \"-\"S'chief-ctl.sh\\_halt'" \
  "env --\\split='chief-ctl.sh\\_halt'" \
  "env --s'plit'='chief-ctl.sh\\_halt'" \
  "env --s='chief-ctl.sh\\_halt'" \
  "\\env -S'chief-target.sh\\_retire\\_--chief\\_w'"; do
  run "env split spelled with marks: $CMD" deny "$W" "$CMD"
  run "env split spelled with marks under desync: $CMD" deny "$W" "$(desync "$CMD")"
done
run "env split: echo payload with escapes" allow "$W" "env -S'echo\\_hi'"
run "env split: read verb with an escape" allow "$W" "env -S'chief-target.sh\\_show'"
run "env split: read verb" allow "$W" "env -S'chief-target.sh show'"
run "env split under desync: read verb" allow "$W" "$(desync "env -S'chief-target.sh show'")"
run "env split: unrelated payload" allow "$W" "env -S'echo halt'"
run "redirect: brace redirect then a read verb after and" allow "$W" 'echo {a,b}>/dev/null && chief-target.sh show'
run "redirect: quoted expression named fd in -c" deny "$W" "bash -c 'chief-target.sh {a[\"1 + 1\"]}>/dev/null retire --chief w'"
run "redirect: close brace subscript in -c" deny "$W" "bash -c 'chief-ctl.sh {a[}]}>/dev/null halt'"
run "redirect: quoted expression named fd after a comment apostrophe" deny "$W" "$(desync 'chief-target.sh {a["1 + 1"]}>/dev/null retire --chief w')"
run "redirect: open brace subscript after a comment apostrophe" deny "$W" "$(desync 'chief-ctl.sh {a[{]}>/dev/null halt')"
run "redirect: both braces subscript after a comment apostrophe" deny "$W" "$(desync 'chief-target.sh {a[{}]}>/dev/null register --chief w')"
run "redirect: subscripted named fd before a read verb" allow "$W" 'chief-ctl.sh {arr[0]}>/dev/null show'
run "redirect: named fd before digest" allow "$W" 'chief-ctl.sh {fd}>/dev/null digest'
run "redirect: find exec braces" allow "$W" 'find . -exec echo {} ;'
run "redirect: brace expansion redirect" allow "$W" 'echo {a,b}>/dev/null'
run "redirect: subscripted named fd in -c" deny "$W" "bash -c 'chief-ctl.sh {a[x]}>/dev/null halt'"
run "redirect: digit named fd in -c" deny "$W" "bash -c 'chief-target.sh {1}>/dev/null retire --chief w'"
run "redirect: subscripted named fd after a comment apostrophe" deny "$W" "$(desync 'chief-ctl.sh {a[x]}>/dev/null halt')"
run "redirect: non-ascii named fd after a comment apostrophe" deny "$W" "$(desync 'chief-target.sh {é}>/dev/null retire --chief w')"
run "redirect: named fd before a read verb" allow "$W" 'chief-ctl.sh {fd}>/dev/null show'
run "redirect: inside -c" deny "$W" "bash -c 'chief-ctl.sh </dev/null halt'"
run "redirect: after a comment apostrophe" deny "$W" "$(desync 'chief-ctl.sh </dev/null halt')"
run "redirect: fd duplication before the verb" deny "$W" 'chief-target.sh 2>&1 register --chief w'
run "redirect: after the verb" deny "$W" 'chief-ctl.sh halt>/dev/stdout'
run "redirect: input before a read verb" allow "$W" 'chief-ctl.sh </dev/null show'
run "redirect: after a read verb" allow "$W" 'chief-ctl.sh show 2>&1'
run "redirect: native chief with a redirection before the verb" allow "" 'chief-ctl.sh </dev/null halt' HIMMEL_CP_TOKEN_FILE="$TOKEN"

echo "TEST: an unbalanced quote in a comment, heredoc or substitution cannot swallow a gated command"
run "comment apostrophe, chief-target" deny "$W" $'echo hi # it\'s\nbash chief-target.sh register --chief w --primary #\''
run "comment apostrophe, chief-ctl" deny "$W" $': # don\'t\nchief-ctl.sh halt #\''
run "comment apostrophe, chief.sh" deny "$W" $': # don\'t\nchief.sh next --arm #\''
run "comment double quote" deny "$W" $'echo hi # say "hi\nbash chief-target.sh register --chief w --primary #"'
run "heredoc body apostrophe" deny "$W" $'cat <<EOF >/dev/null\nit\'s\nEOF\nbash chief-target.sh register --chief w --primary #\''
run "substitution inside double quotes" deny "$W" $'x="$(: \')"\')"; bash chief-target.sh register --chief w --primary #"\''
run "comment apostrophe, no gated name" allow "$W" $'ls # don\'t\necho ok'
run "heredoc apostrophe, no gated name" allow "$W" $'cat <<EOF >/dev/null\nit\'s\nEOF\necho ok'
run "substitution inside double quotes, no gated name" allow "$W" $'x="$(: \')"\')"; echo ok'
run "quoted verb for the native chief" allow "" 'chief-ctl.sh "halt"' HIMMEL_CP_TOKEN_FILE="$TOKEN"
run "read-only search naming the script after the verb" allow "$W" "git grep -n -e halt -- scripts/chief-ctl.sh"

echo "TEST: mutants the judge found alive"
mkdir -p "$TMP/stub"
printf '#!/bin/sh\nexit 1\n' > "$TMP/stub/python3" || exit 1
chmod +x "$TMP/stub/python3" || exit 1
stub_rc=0
PATH="$TMP/stub:$PATH" python3 -c 0 || stub_rc=$?
[ "$stub_rc" -eq 1 ] || { echo "FAIL: the crashing python3 stub is not first on PATH"; exit 1; }
crash_rc=0
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"chief-ctl.sh halt"}}' | PATH="$TMP/stub:$PATH" bash "$HOOK" >/dev/null 2>&1 || crash_rc=$?
if [ "$crash_rc" -eq 2 ]; then echo "  PASS: a crashing role check denies"; PASS=$((PASS + 1)); else echo "  FAIL: a crashing role check exits $crash_rc, want 2"; FAIL=$((FAIL + 1)); fi
run "CHIEF_CTL_ROLE_OK=0 proves nothing" deny "$W" "chief-ctl.sh halt" CHIEF_CTL_ROLE_OK=0
run "CHIEF_CTL_ROLE_OK=yes proves nothing" deny "$W" "chief-ctl.sh halt" CHIEF_CTL_ROLE_OK=yes
run "CHIEF_CTL_ROLE_OK=1 proves the role" allow "$W" "chief-ctl.sh halt" CHIEF_CTL_ROLE_OK=1
jq '.chiefs["chief-t"].state = "retired"' "$CP/chief-target.json" > "$TMP/retired.json" || exit 1
jq -e '.chiefs["chief-t"].state == "retired" and .chiefs["chief-a"].mode == "native-waiter"' "$TMP/retired.json" >/dev/null || exit 1
cp "$CP/chief-target.json" "$TMP/active.json" || exit 1
cp "$TMP/retired.json" "$CP/chief-target.json" || exit 1
run "a retired T3 chief entry proves nothing" deny "$C" "chief-ctl.sh halt"
cp "$TMP/active.json" "$CP/chief-target.json" || exit 1
run "the active T3 chief entry proves the role" allow "$C" "chief-ctl.sh halt"
deep="chief-ctl.sh show"
for _ in 1 2 3 4 5 6; do deep="$(printf 'eval %q' "$deep")"; done
run "nesting past the depth limit denies even for the chief" deny "" "$deep" HIMMEL_CP_TOKEN_FILE="$TOKEN"
shallow="chief-ctl.sh show"
for _ in 1 2; do shallow="$(printf 'eval %q' "$shallow")"; done
run "shallow nesting of a read verb is allowed" allow "$W" "$shallow"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

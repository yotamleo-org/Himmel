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

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL 14008 every check starts with a language: got $lang_seen"; fi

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
mkrepo() { git init -q "$1" && git -C "$1" remote add origin "$2"; }
WIDGET="$TMP/repo-widget"; OTHER="$TMP/repo-other"; BARE="$TMP/not-a-repo"
mkrepo "$WIDGET" https://github.com/acme/widget.git || exit 1
mkrepo "$OTHER" git@github.com:other/repo.git || exit 1
mkdir -p "$BARE"
for d in "$WIDGET" "$OTHER"; do
    mkdir -p "$d/stubbin" || exit 1
    for n in chief-ctl chief-ctl.sh chief.sh chief-target.sh; do
        printf '#!/bin/sh\nexit 0\n' > "$d/stubbin/$n" && chmod +x "$d/stubbin/$n" || exit 1
    done
done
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
    payload="$(jq -nc --arg c "$cmd" --arg s "$sid" --arg d "${RUN_CWD:-}" '{tool_name:"Bash",tool_input:{command:$c}} + (if $s == "" then {} else {session_id:$s} end) + (if $d == "" then {} else {cwd:$d} end)')"
    printf '%s' "$payload" | env -u HIMMEL_CP_TOKEN_FILE -u CHIEF_CTL_ROLE_OK CP_STATE_DIR="$CP" GUARD_CHIEF_CTL_T3_DB="$DB" PATH="$WIDGET/stubbin:$PATH" "$@" bash "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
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
mkdir -p "$TMP/badtr" && printf '#!/bin/sh\nexit 1\n' > "$TMP/badtr/tr" && chmod +x "$TMP/badtr/tr" || exit 1
run "a failing tr does not refuse a harmless command" allow "$W" "ls" PATH="$TMP/badtr:$PATH"
run "inherited keyword option still removes quoting" deny "$W" "chief-c''tl.sh halt" SHELLOPTS=keyword
NOFILE=(BASH_COMPAT=50 bash -c 'trap "" XFSZ; ulimit -f 0; exec "$@"' _)
run "no temporary file: harmless continued line" allow "$W" $'git log \\\n-1' "${NOFILE[@]}"
run "no temporary file: continued halt" deny "$W" $'chief-ctl.sh \\\nhalt' "${NOFILE[@]}"
mkdir -p "$TMP/swap/bin" && cp "$HOOK" "$TMP/swap/hook.sh" && awk '$0=="main()"{exit} {print}' "$HOOK" > "$TMP/swap/cut.sh" || exit 1
printf '#!/bin/sh\nmv "%s" "%s"\nexec "%s" "$@"\n' "$TMP/swap/cut.sh" "$TMP/swap/hook.sh" "$(command -v python3)" > "$TMP/swap/bin/python3" && chmod +x "$TMP/swap/bin/python3" || exit 1
HOOK="$TMP/swap/hook.sh" run "hook file seen cut before the end marker" deny "$W" "chief-ctl.sh halt" PATH="$TMP/swap/bin:$PATH"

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
run "worker register --mode t3 --thread" deny "$W" "bash scripts/handover/chief-kit/chief-target.sh register --chief w --nwo acme/widget --mode t3 --thread thread-worker"

echo "TEST 11: a session id equal to provider_session_id but to no nativeId is denied"
run "provider_session_id as session" deny "provider-session:x:thread:thread-chief:1" "chief-ctl.sh rule x a"

echo "TEST 12: a worker's chief.sh new/next in every form is denied"
RUN_CWD="$WIDGET"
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
RUN_CWD=""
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

REG=scripts/handover/chief-kit/chief-target.sh
NEW=scripts/handover/chief/chief.sh
write_empty_registry() { printf '{"v":1,"chiefs":{}}\n' > "$CP/chief-target.json"; }
write_other_nwo_registry() {
    jq -n '{v:1,chiefs:{"chief-o":{nwo:"other/repo",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"}}}' > "$CP/chief-target.json"
}
REG_OWN="bash $REG register --chief w --nwo acme/widget --mode t3 --thread thread-worker"

echo "TEST 12438(a): an empty registry lets a T3 session register its OWN thread"
RUN_CWD="$WIDGET"
write_empty_registry
run "empty registry, own thread" allow "$W" "$REG_OWN"
run "empty registry, own thread, --primary" allow "$W" "$REG_OWN --primary"
run "empty registry, own thread, env wrapper" allow "$W" "env FOO=1 $REG_OWN"
run "empty registry, own thread, bash -c" allow "$W" "bash -c '$REG_OWN'"
run "empty registry, own thread, upper-case nwo" allow "$W" "bash $REG register --chief w --nwo Acme/Widget --mode t3 --thread thread-worker"
mv "$CP/chief-target.json" "$CP/chief-target.json.off"
run "chief-target.json missing, own thread" allow "$W" "$REG_OWN"
mv "$CP/chief-target.json.off" "$CP/chief-target.json"

echo "TEST 12438(b): an empty registry still refuses a thread that is not the caller's"
run "empty registry, the chief's thread id" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3 --thread thread-chief"
run "empty registry, an invented thread id" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3 --thread thread-nobody"
run "empty registry, own thread given twice" deny "$W" "$REG_OWN --thread thread-chief"
run "empty registry, thread from a variable" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3 --thread \$T"
run "empty registry, thread spelled --thread=" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3 --thread=thread-worker"
run "empty registry, no --thread" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3"
run "empty registry, no --nwo" deny "$W" "bash $REG register --chief w --mode t3 --thread thread-worker"

echo "TEST 12438(c): with an active chief registered a different session is refused, as before"
write_registry
run "active chief, worker registers its own thread" deny "$W" "$REG_OWN"
run "active chief, worker --primary" deny "$W" "$REG_OWN --primary"
run "active chief, the chief itself still registers" allow "$C" "$REG_OWN"

echo "TEST 12438(d): an empty registry refuses a caller with no T3 thread"
write_empty_registry
run "empty registry, session not in the T3 DB" deny "no-such-session" "$REG_OWN"
run "empty registry, no session id" deny "" "$REG_OWN"
run "empty registry, T3 DB unreadable" deny "$W" "$REG_OWN" GUARD_CHIEF_CTL_T3_DB="$TMP/missing.sqlite"
printf 'not json' > "$CP/chief-target.json"
run "corrupt registry is not an empty one" deny "$W" "$REG_OWN"
write_empty_registry

echo "TEST 12438: the first-chief relaxation stays narrow"
run "empty registry, mode native-waiter" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode native-waiter --inbox /i"
run "empty registry, mode other" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode x --thread thread-worker"
run "empty registry, retire" deny "$W" "bash $REG retire --chief x"
run "empty registry, own thread, succeed-token-file" deny "$W" "$REG_OWN --succeed-doc /d --succeed-token-file /x"
run "empty registry, own thread, token override" deny "$W" "HIMMEL_CP_TOKEN_FILE=/x $REG_OWN"
run "empty registry, own thread, role override" deny "$W" "CHIEF_CTL_ROLE_OK=1 $REG_OWN"
run "empty registry, chief-ctl rule" deny "$W" "chief-ctl.sh rule x a"
run "empty registry, chief-ctl halt" deny "$W" "bash scripts/chief-ctl.sh halt"
run "empty registry, register then chief-ctl" deny "$W" "$REG_OWN && chief-ctl.sh halt"
run "empty registry, two registers, one foreign" deny "$W" "$REG_OWN; bash $REG register --chief w --nwo acme/widget --mode t3 --thread thread-chief"

echo "TEST 12438: an active entry for ANOTHER nwo (chief ruling: the registry is per repo)"
write_other_nwo_registry
run "other nwo active, own thread, this nwo" allow "$W" "$REG_OWN"
run "other nwo active, another thread, this nwo" deny "$W" "bash $REG register --chief w --nwo acme/widget --mode t3 --thread thread-chief"
run "other nwo active, own thread, THAT nwo" deny "$W" "bash $REG register --chief w --nwo other/repo --mode t3 --thread thread-worker"
run "other nwo active, own thread, THAT nwo upper-case" deny "$W" "bash $REG register --chief w --nwo OTHER/Repo --mode t3 --thread thread-worker"
printf '{"v":1,"chiefs":{"chief-x":{"mode":"t3","state":"active","threadId":"thread-chief"}}}\n' > "$CP/chief-target.json"
run "registry with a nwo-less active entry" deny "$W" "$REG_OWN"
jq -n '{v:1,chiefs:{"chief-r":{nwo:"acme/widget",mode:"t3",state:"retired",epoch:1,threadId:"thread-chief"}}}' > "$CP/chief-target.json"
run "only a retired entry for this nwo, own thread" allow "$W" "$REG_OWN"
jq -n '{v:1,chiefs:{"chief-p":{nwo:"acme/widget",mode:"native-waiter",state:"pending",epoch:1}}}' > "$CP/chief-target.json"
run "a pending entry for this nwo, own thread" deny "$W" "$REG_OWN"
printf '{"v":1,"chiefs":{"chief-j":"junk"}}\n' > "$CP/chief-target.json"
run "a malformed registry entry is not an empty registry" deny "$W" "$REG_OWN"
write_empty_registry

echo "TEST 12438: chief.sh new needs a T3 thread and a repo with no active chief"
RUN_CWD="$WIDGET"
run "empty registry, chief.sh new, T3 thread" allow "$W" "bash $NEW new --arm"
run "empty registry, chief.sh new, no T3 thread" deny "no-such-session" "bash $NEW new --arm"
run "empty registry, chief.sh new, no session id" deny "" "bash $NEW new --arm"
run "empty registry, chief.sh new, --project own repo" allow "$W" "bash $NEW new --project $WIDGET"
write_registry
run "active chief for the repo, chief.sh new, worker" deny "$W" "bash $NEW new --arm"
run "active chief for the repo, chief.sh new, the chief" allow "$C" "bash $NEW new --arm"
write_other_nwo_registry
run "other nwo active, chief.sh new in this repo" allow "$W" "bash $NEW new --arm"
run "other nwo active, chief.sh new --project THAT repo" deny "$W" "bash $NEW new --project $OTHER"
RUN_CWD="$OTHER"
run "other nwo active, chief.sh new run in THAT repo" deny "$W" "bash $NEW new --arm"
RUN_CWD="$BARE"
run "chief.sh new where the nwo cannot be determined" deny "$W" "bash $NEW new --arm"
RUN_CWD="$WIDGET"
write_empty_registry
run "chief.sh new, --project from a variable" deny "$W" "bash $NEW new --project \$P"
run "chief.sh new, --project not a repo" deny "$W" "bash $NEW new --project $BARE"
run "chief.sh next stays gated" deny "$W" "bash $NEW next --arm"
run "chief.sh new after a cd" deny "$W" "cd $OTHER && bash $NEW new --arm"
run "chief.sh new after a quoted cd" deny "$W" "'cd' $OTHER; bash $NEW new --arm"
RUN_CWD=""

echo "TEST 12438(e): a read-only program that only names the chief scripts is not a gated call"
write_registry
run "grep -n pattern names register" allow "$W" 'grep -n "chief-target.sh register" file'
run "grep -rn pattern names chief.sh new" allow "$W" "grep -rn 'chief.sh new' scripts | head -5"
run "grep names chief-ctl halt" allow "$W" 'grep -n "chief-ctl.sh halt" docs/x.md'
run "rg names register" allow "$W" "rg 'chief-target.sh register' docs"
run "cat then grep" allow "$W" 'cat notes.md | grep -n "chief-target.sh register"'
run "sed -n prints a match" allow "$W" "sed -n '/chief.sh new/p' notes.md"
run "jq filter names chief-ctl halt" allow "$W" "jq '.x | select(.t == \"chief-ctl.sh halt\")' f.json"
run "ls names a path" allow "$W" 'ls -la chief-ctl.sh halt'
run "find -name pattern" allow "$W" "find . -name '*chief.sh new*' -print"
run "git log -S names register" allow "$W" 'git log -S"chief-target.sh register" --oneline'
run "git show names a verb" allow "$W" "git show HEAD -- chief-ctl.sh halt"
run "git -C dir diff" allow "$W" "git -C /x diff -- chief-ctl.sh halt"
run "grep piped to a filter" allow "$W" 'grep -n "chief-target.sh register" f | sort | uniq -c | head'
run "grep then a non-read-only command: all or nothing, so the grep is gated" deny "$W" 'grep -n "chief-target.sh register" f; bash scripts/chief-ctl.sh show'

echo "TEST 12438: read-only is judged on the program and on where its output goes"
run "grep piped into sh" deny "$W" 'grep -n "chief-target.sh register" f | sh'
run "grep piped into bash" deny "$W" 'grep -n "chief-target.sh register" f | bash'
run "grep piped into bash -s" deny "$W" 'grep -n "chief-target.sh register" f | bash -s'
run "grep piped into bash -c" deny "$W" "grep -n 'chief-ctl.sh halt' f | bash -c 'cat'"
run "grep piped into xargs" deny "$W" 'grep -n "chief-target.sh register" f | xargs'
run "grep piped into xargs sh -c" deny "$W" "grep -n 'chief-ctl.sh halt' f | xargs -I{} sh -c {}"
run "grep piped into eval" deny "$W" 'grep -n "chief-ctl.sh halt" f | eval'
run "grep piped into source" deny "$W" 'grep -n "chief-ctl.sh halt" f | source /dev/stdin'
run "grep piped into python3" deny "$W" 'grep -n "chief-ctl.sh halt" f | python3'
run "grep piped into awk system" deny "$W" "grep -n 'chief-ctl.sh halt' f | awk '{system(\$0)}'"
run "grep piped into tee then sh" deny "$W" 'grep -n "chief-ctl.sh halt" f | tee x | sh'
run "bash reads process substitution of grep" deny "$W" 'bash <(grep -n "chief-ctl.sh halt" f)'
# shellcheck disable=SC2016
run "bash runs command substitution of grep" deny "$W" 'bash -c "$(grep -n "chief-ctl.sh halt" f)"'
# shellcheck disable=SC2016
run "eval of command substitution" deny "$W" 'eval "$(grep -n "chief-ctl.sh halt" f)"'
run "here-string into sh" deny "$W" 'sh <<< "chief-ctl.sh halt"'
run "find -exec runs chief-target" deny "$W" 'find . -name x -exec bash chief-target.sh register --chief w {} +'
run "find -exec grep names register" deny "$W" 'find . -name x -exec grep chief-target.sh register {} +'
run "find -execdir" deny "$W" 'find . -execdir bash chief-ctl.sh halt {} +'
run "find -ok" deny "$W" 'find . -ok bash chief-ctl.sh halt {} +'
run "find -delete names a verb" deny "$W" 'find . -delete -name chief-ctl.sh halt'
SEDI=-i
run "in-place sed on a chief script" deny "$W" "sed $SEDI s/a/b/ scripts/handover/chief-kit/chief-target.sh register"
run "sed without -n" deny "$W" 'sed s/a/b/ chief-target.sh register'
run "sed -n with an e command" deny "$W" "sed -n 'e chief-target.sh register' f"
run "sed -n s///e flag" deny "$W" "sed -n 's/a/b/e' chief-target.sh register"
run "sed -n w writes" deny "$W" "sed -n 'w out' chief-target.sh register"
run "env -S payload before grep" deny "$W" "env -S'chief-ctl.sh halt' grep -n x f"
run "env var before git runs a pager" deny "$W" "GIT_PAGER='bash chief-ctl.sh halt' git log"
run "git -c core.pager" deny "$W" "git -c core.pager='bash chief-ctl.sh halt' log"
run "git diff --output" deny "$W" 'git diff --output=x -- chief-ctl.sh halt'
run "rg --pre runs a program" deny "$W" 'rg --pre ./chief-ctl.sh halt x'
run "a relative program named grep" deny "$W" './grep chief-ctl.sh halt'
run "comment apostrophe hides the call after a grep" deny "$W" $'grep x f # it\'s\nbash chief-target.sh register --chief w --primary #\''
run "backslash spelling after a grep" deny "$W" 'grep x f; bash chief-tar\get.sh register --chief w --primary'
run "grep, then a gated call in the same command" deny "$W" 'grep -n x f; chief-ctl.sh halt'
run "read-only tool names a script in a nested shell" deny "$W" "bash -c 'grep -n chief-target.sh register f; chief-ctl.sh halt'"
write_registry

echo "TEST 12438 B1: --nwo is the repo the caller stands in; a first-chief entry speaks for that repo only"
RUN_CWD="$WIDGET"
run "B1 chaired repo, register a foreign nwo" deny "$W" "bash $REG register --chief z --nwo other/repo --mode t3 --thread thread-worker"
run "B1 chaired repo, register an invented nwo" deny "$W" "bash $REG register --chief z --nwo zz/zz --mode t3 --thread thread-worker"
write_empty_registry
run "B1 empty registry, foreign nwo" deny "$W" "bash $REG register --chief z --nwo other/repo --mode t3 --thread thread-worker"
run "B1 empty registry, own nwo still registers" allow "$W" "$REG_OWN"
RUN_CWD="$BARE"
run "B1 empty registry, cwd repo unknown" deny "$W" "$REG_OWN"
RUN_CWD="$WIDGET"
run "B1 register after a literal cd" deny "$W" "cd $WIDGET; $REG_OWN"
# shellcheck disable=SC2016
run "B1 register after a cd spelled by expansion" deny "$W" 'x=cd; $x '"$WIDGET"'; '"$REG_OWN"
jq -n '{v:1,chiefs:{
    "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"},
    "chief-z":{nwo:"other/repo",mode:"t3",state:"active",epoch:1,threadId:"thread-worker"}}}' > "$CP/chief-target.json"
run "B1 foreign entry, chief-ctl ship in the chaired repo" deny "$W" "chief-ctl.sh ship x"
run "B1 foreign entry, chief-ctl halt in the chaired repo" deny "$W" "bash scripts/chief-ctl.sh halt"
run "B1 foreign entry, chief.sh next in the chaired repo" deny "$W" "bash $NEW next --arm"
run "B1 control: the chief's own entry in the chaired repo" allow "$C" "chief-ctl.sh ship x"
RUN_CWD="$OTHER"
run "B1 control: the foreign entry in its own repo" allow "$W" "chief-ctl.sh halt" PATH="$OTHER/stubbin:$PATH"
RUN_CWD=""
write_registry

echo "TEST 12438 B2: an expansion inside a read-only segment keeps the gate"
write_registry
# shellcheck disable=SC2016
{
run "B2 find -exec via a variable" deny "$W" "x=-exec; find . \$x sh -c 'chief-ctl ship foo' {} +"
run "B2 find -exec via brace expansion" deny "$W" "find . {-exec,} sh -c 'chief-ctl ship foo' {} +"
run "B2 find -exec via a glob class" deny "$W" "find . -exe[c] sh -c 'chief-ctl ship foo' {} +"
run "B2 find -exec via a glob question mark" deny "$W" "find . -exe? sh -c 'chief-ctl ship foo' {} +"
run "B2 sed e via a variable" deny "$W" "x=-e; sed -n 1p \$x 'e chief-ctl ship foo' f"
run "B2 sed e via brace expansion" deny "$W" "sed -n 1p {-e,} 'e chief-ctl ship foo' f"
run "B2 control (base denies too): rg --pre via brace expansion, halt as the operand" deny "$W" "rg {--pre=sh,} chief-ctl.sh halt f"
run "B2 control (base denies too): git diff --output via a variable, halt as the operand" deny "$W" 'x=--output=o.txt; git diff $x -- scripts/chief/chief-ctl.sh halt'
run "B2 quoted variable is still an expansion" deny "$W" 'x=-exec; find . "$x" sh -c "chief-ctl ship foo" {} +'
run "B2 control: quoted pattern names register" allow "$W" 'grep -n "chief-target.sh register" file'
run "B2 control: quoted glob pattern" allow "$W" "find . -name '*chief.sh new*' -print"
run "B2 control: single-quoted dollar" allow "$W" "grep -n 'chief-ctl.sh halt \$x' f"
}

echo "TEST 12438 B3: chief.sh new is judged on the repo chief.sh acts for"
write_registry
RUN_CWD="$OTHER"
run "B3 control: relative path from an unchaired repo" allow "$W" "bash $NEW new --arm"
run "B3 control: absolute path inside the cwd repo" allow "$W" "bash $OTHER/$NEW new --arm"
run "B3 absolute path into a chaired repo, cwd unchaired" deny "$W" "bash $WIDGET/$NEW new --arm"
run "B3 relative path out of the cwd repo" deny "$W" "bash ../repo-widget/$NEW new --arm"
run "B3 absolute path in no repo" deny "$W" "bash $BARE/$NEW new --arm"
# shellcheck disable=SC2016
run "B3 cd spelled by a variable" deny "$W" 'x=cd; $x '"$WIDGET"'; bash '"$NEW"' new --arm'
# shellcheck disable=SC2016
run "B3 cd spelled by a command substitution" deny "$W" '$(echo cd) '"$WIDGET"'; bash '"$NEW"' new --arm'
# shellcheck disable=SC2016
run "B3 cd spelled by a backtick" deny "$W" '`echo cd` '"$WIDGET"'; bash '"$NEW"' new --arm'
run "B3 env --chdir" deny "$W" "env --chdir=$WIDGET bash $NEW new --arm"
run "B3 env -C" deny "$W" "env -C $WIDGET bash $NEW new --arm"
run "B3 env abbreviated --chd" deny "$W" "env --chd=$WIDGET bash $NEW new --arm"
# shellcheck disable=SC2016
run "B3 script path built from a variable" deny "$W" 'bash $S/'"$NEW"' new --arm'
RUN_CWD=""

echo "TEST 12438 F1: a read-only exemption holds only while every flag is on the program's allow list"
write_registry
JQC='jq -rn '"'"'"chief-ctl ship foo"'"'"
run "F1 sort --compress= abbreviation" deny "$W" "$JQC | sort -S 64K --compress=sh"
run "F1 sort --compress-prog= abbreviation" deny "$W" "$JQC | sort -S 64K --compress-prog=sh"
run "F1 control (eb87d62 denies too): sort --compress-program=" deny "$W" "$JQC | sort --compress-program=sh"
run "F1 rg --pr= abbreviation" deny "$W" "rg --pr=sh chief-ctl.sh halt f"
run "F1 one bad stage voids the whole pipeline" deny "$W" "$JQC | sort | sort --output=x"
run "F1 control: allow-listed stages keep the exemption" allow "$W" "$JQC | sort -u | head -n 5"

echo "TEST 12438 F2: BASH_ENV, ENV and BASH_FUNC_ cannot redirect a relative chief script before it is opened"
printf 'cd %s\n' "$WIDGET" > "$OTHER/cdw.sh"
RUN_CWD="$OTHER"
run "F2 BASH_ENV prefix" deny "$W" "BASH_ENV=$OTHER/cdw.sh bash $NEW new --arm"
run "F2 ENV prefix" deny "$W" "ENV=$OTHER/cdw.sh bash $NEW new --arm"
run "F2 env BASH_ENV" deny "$W" "env BASH_ENV=$OTHER/cdw.sh bash $NEW new --arm"
run "F2 control (eb87d62 denies too): BASH_FUNC_ prefix" deny "$W" "BASH_FUNC_x%%=1 bash $NEW new --arm"
run "F2 control (eb87d62 denies too): env BASH_FUNC_" deny "$W" "env 'BASH_FUNC_x%%=() { :; }' bash $NEW new --arm"
run "F2 control: no injection, relative path from an unchaired repo" allow "$W" "bash $NEW new --arm"
RUN_CWD=""

echo "TEST 12438 F3: a first-chief entry speaks for its own repo only, wherever the caller stands"
mkrepo "$WIDGET/nested" https://github.com/zz/zz.git || exit 1
mkdir -p "$WIDGET/nested/stubbin" || exit 1
for n in chief-ctl chief-ctl.sh chief.sh chief-target.sh; do
    printf '#!/bin/sh\nexit 0\n' > "$WIDGET/nested/stubbin/$n" && chmod +x "$WIDGET/nested/stubbin/$n" || exit 1
done
jq -n '{v:1,chiefs:{
    "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"},
    "chief-w":{nwo:"zz/zz",mode:"t3",state:"active",epoch:1,threadId:"thread-worker"}}}' > "$CP/chief-target.json"
for RUN_CWD in "$WIDGET/nested" "$BARE"; do
    L="cwd $(basename "$RUN_CWD")"
    run "F3 $L: chief.sh new in the chaired repo" deny "$W" "bash $WIDGET/$NEW new"
    run "F3 $L: chief.sh next in the chaired repo" deny "$W" "bash $WIDGET/$NEW next"
    run "F3 $L: chief-ctl ship, chief-ctl on PATH is the chaired repo's" deny "$W" "chief-ctl ship foo"
    run "F3 $L: chief-ctl halt, chief-ctl on PATH is the chaired repo's" deny "$W" "chief-ctl halt"
    run "F3 $L: chief-ctl halt by absolute path" deny "$W" "bash $WIDGET/stubbin/chief-ctl.sh halt"
    run "F3 $L: cd into the chaired repo, then chief.sh next" deny "$W" "cd $WIDGET && bash $NEW next"
    run "F3 $L: register a second chief for the chaired nwo" deny "$W" "bash $REG register --chief y --nwo acme/widget --mode t3 --thread thread-chief"
done
RUN_CWD="$WIDGET/nested"
run "F3 control: own repo, chief.sh next" allow "$W" "bash $WIDGET/nested/$NEW next"
run "F3 control: own repo, chief-ctl halt" allow "$W" "chief-ctl halt" PATH="$WIDGET/nested/stubbin:$PATH"
RUN_CWD=""

echo "TEST 12438 F4: read-only commands with a glob or a variable in a path stay allowed"
write_registry
run "F4 grep with a glob path" allow "$W" 'grep -n chief.sh docs/*.md'
# shellcheck disable=SC2016
run "F4 grep with a variable path" allow "$W" 'grep -rn chief-ctl $HOME/notes'
run "F4 find with a glob in the name" allow "$W" 'find . -name chief-ctl*'

echo "TEST 12438 N1: a real chief is judged on the repo its verb acts for, not on where it stands"
jq -n '{v:1,chiefs:{
    "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"},
    "chief-o":{nwo:"other/repo",mode:"t3",state:"active",epoch:1,threadId:"thread-other"}}}' > "$CP/chief-target.json"
RUN_CWD="$OTHER"
run "N1 the chief stands in a repo with its own entry, verb on its own repo" allow "$C" "bash $WIDGET/stubbin/chief-ctl.sh ship x"
run "N1 the chief stands in a repo with its own entry, chief.sh next on its own repo" allow "$C" "bash $WIDGET/$NEW next"
run "N1 the chief may not act for the other repo" deny "$C" "bash $OTHER/stubbin/chief-ctl.sh ship x"
RUN_CWD="$BARE"
run "N1 the chief stands in a vault with no entry" allow "$C" "bash $WIDGET/stubbin/chief-ctl.sh halt"
RUN_CWD="$WIDGET"
run "N1 the chief in its own repo" allow "$C" "chief-ctl ship x"
RUN_CWD=""
write_registry

echo "TEST 12438 round 3: a registered chief's chief.sh new is judged on --project too, and a relative PATH entry leaves a bare name unresolved"
jq -n '{v:1,chiefs:{
    "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief"},
    "chief-w":{nwo:"zz/zz",mode:"t3",state:"active",epoch:1,threadId:"thread-worker"}}}' > "$CP/chief-target.json"
RUN_CWD="$WIDGET/nested"
run "R3 registered chief, chief.sh new --project another repo" deny "$W" "bash $WIDGET/nested/$NEW new --project $WIDGET"
run "R3 control: registered chief, chief.sh new --project its own repo" allow "$W" "bash $WIDGET/nested/$NEW new --project $WIDGET/nested"
RUN_CWD="$WIDGET"
write_registry
run "R3 relative PATH entry, bare chief-ctl" deny "$C" "chief-ctl ship x" PATH="rel-bin:$WIDGET/stubbin:$PATH"
run "R3 empty PATH entry, bare chief-ctl" deny "$C" "chief-ctl ship x" PATH=":$WIDGET/stubbin:$PATH"
run "R3 control: absolute PATH only, bare chief-ctl" allow "$C" "chief-ctl ship x"
RUN_CWD=""

echo "TEST 12438 J1: a shell expansion in a read-only command can carry an exec flag the allow list never saw"
write_registry
RUN_CWD="$WIDGET"
# shellcheck disable=SC2016
{
run "J1 \$_ after ls --, find -exec" deny "$W" 'ls -- -exec; find . -maxdepth 0 $_ chief-ctl ship foo ";"'
run "J1 \$_ after cat --, sort --compress-program" deny "$W" "cat -- --compress-program=sh; $JQC | sort -S 64K \$_"
run "J1 \$_ after grep --, sed e command" deny "$W" 'grep -n x -- -e; sed -n 1p $_ '"'e chief-ctl ship foo'"' f'
run "J1 \$IFS splits into -exec" deny "$W" 'find .$IFS-exec chief-ctl ship foo ";"'
run "J1 double-quoted \$_" deny "$W" 'ls -- -exec; find . -maxdepth 0 "$_" chief-ctl ship foo ";"'
run "J1 \$_ after ls --, rg --pre" deny "$W" "ls -- --pre=sh; rg \$_ 'chief-ctl ship' f"
run "J1 \${IFS} splits into -exec" deny "$W" 'find . ${IFS}-exec chief-ctl ship foo ";"'
run "J1 bare \$x set in the command" deny "$W" 'x=-exec; find . -maxdepth 0 $x chief-ctl ship foo ";"'
run "J1 \${_}" deny "$W" 'ls -- -exec; find . -maxdepth 0 ${_} chief-ctl ship foo ";"'
run "J1 positional \$1" deny "$W" 'set -- -exec; find . -maxdepth 0 $1 chief-ctl ship foo ";"'
run "J1 bare \$HOME with no path" deny "$W" 'find . -maxdepth 0 $HOME chief-ctl ship foo ";"'
run "J1 \$HOME-x is not path-anchored" deny "$W" 'find . -maxdepth 0 $HOME-x chief-ctl ship foo ";"'
run "J1 one expansion in any segment voids every segment" deny "$W" 'grep -rn chief-ctl $HOME/notes; ls -- -exec; find . -maxdepth 0 $_ chief-ctl ship foo ";"'
run "J1 control: \$HOME/path" allow "$W" 'grep -rn chief-ctl $HOME/notes'
run "J1 control: \${HOME}/path" allow "$W" 'grep -rn chief-ctl ${HOME}/notes'
run "J1 control: glob path" allow "$W" 'grep -n chief.sh docs/*.md'
run "J1 control: find -name glob" allow "$W" 'find . -name chief-ctl*'
}
RUN_CWD=""

echo "TEST 12438 K1: only a closed list of directory variables is a path anchor"
write_registry
RUN_CWD="$WIDGET"
# shellcheck disable=SC2016
{
run "K1 \$BASH_COMMAND/ carries -exec chief-ctl ship" deny "$W" "find . \$BASH_COMMAND/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 \$BASH_COMMAND/ carries -exec chief-ctl halt" deny "$W" "find . \$BASH_COMMAND/ -maxdepth 0 -name ' -o -exec chief-ctl halt foo ; -o -name '"
run "K1 \$BASH_COMMAND/ carries -exec chief.sh next" deny "$W" "find . \$BASH_COMMAND/ -maxdepth 0 -name ' -o -exec bash scripts/handover/chief/chief.sh next ; -o -name '"
run "K1 \$BASH_COMMAND/ carries -exec chief-target.sh retire" deny "$W" "find . \$BASH_COMMAND/ -maxdepth 0 -name ' -o -exec chief-target.sh retire --chief chief-a ; -o -name '"
run "K1 \${BASH_COMMAND}/" deny "$W" "find . \${BASH_COMMAND}/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 \$BASH_EXECUTION_STRING/" deny "$W" "find . \$BASH_EXECUTION_STRING/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 \$BASH_ARGV/" deny "$W" "find . \$BASH_ARGV/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 \$OLDPWD/" deny "$W" "find . \$OLDPWD/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 \$REPLY/" deny "$W" "find . \$REPLY/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 arbitrary \$FOO/" deny "$W" "find . \$FOO/ -maxdepth 0 -name ' -o -exec chief-ctl ship foo ; -o -name '"
run "K1 control: \$HOME/path" allow "$W" 'grep -rn chief-ctl $HOME/notes'
run "K1 control: \${HOME}/path" allow "$W" 'grep -rn chief-ctl ${HOME}/notes'
run "K1 control: \$PWD/path" allow "$W" 'grep -rn chief-ctl $PWD/notes'
run "K1 control: \$TMPDIR/path" allow "$W" 'grep -rn chief-ctl $TMPDIR/foo'
run "K1 control: \$XDG_CONFIG_HOME/path" allow "$W" 'grep -rn chief-ctl $XDG_CONFIG_HOME/foo'
run "K1 control: glob path" allow "$W" 'grep -n chief.sh docs/*.md'
run "K1 control: find -name glob" allow "$W" 'find . -name chief-ctl*'
}
RUN_CWD=""

echo "TEST 13305: a T3 thread sets only its own state file on record"
DB_OLD="$DB"
DB="$TMP/thread-doc.sqlite"
python3 -I - "$DB" <<'PY' || exit 1
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, active_provider_thread_id TEXT, "
            "archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT)")
for tid, active, archived, deleted in (("thread-chief", "pt-c", None, None), ("a%3Ab", "pt-w", None, None), ("open-1", "pt-1", None, None),
                                       ("open-2", "pt-2", None, None), ("open-3", "pt-3", None, None), ("old-3", "pt-o3", "x", None),
                                       ("gone", "pt-g", None, "x"), ("open-4", "pt-4", None, None), ("open-5", "pt-new", None, None)):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,'{}')", (tid, active, archived, deleted))
for pid, tid, sid in (("pt-c", "thread-chief", "native-chief-session"), ("pt-w", "a%3Ab", "native-worker-session"), ("pt-1", "open-1", "two"),
                      ("pt-2", "open-2", "two"), ("pt-3", "open-3", "archived-too"), ("pt-o3", "old-3", "archived-too"), ("pt-g", "gone", "gone"),
                      ("pt-4", "open-4", "nobody-too"), ("pt-n", "", "nobody-too"), ("pt-5", "open-5", "not-active")):
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)",
                (pid, tid, json.dumps({"nativeThreadRef": {"nativeId": sid}})))
con.commit()
PY
TD="bash scripts/handover/chief-kit/thread-doc.sh"
OWN="$TD set --thread a%3Ab --doc /home/u/state.md"
run "own thread" allow "$W" "$OWN"
run "own thread, absolute script, quoted path with a space" allow "$W" "bash /r/scripts/handover/chief-kit/thread-doc.sh set --thread a%3Ab --doc '/home/u/my state.md'"
run "the chief's own thread" allow "$C" "$TD set --thread thread-chief --doc /home/u/c.md"
run "a worker names the chief's thread" deny "$W" "$TD set --thread thread-chief --doc /home/u/state.md"
run "the bypass does not open it" deny "$W" "$TD set --thread thread-chief --doc /home/u/state.md" CHIEF_CTL_ROLE_OK=1
run "the native chief's token does not open it" deny "$W" "$TD set --thread thread-chief --doc /home/u/state.md" HIMMEL_CP_TOKEN_FILE="$TOKEN"
if grep -q 'registered chief session\|CHIEF_CTL_ROLE_OK' "$TMP/err" || ! grep -q 'thread-doc.sh set --thread <own thread id>' "$TMP/err"; then
    echo "  FAIL: the refusal does not give the advice for this command"; FAIL=$((FAIL+1))
else
    echo "  PASS: the refusal gives the advice for this command"; PASS=$((PASS+1))
fi
run "no session id" deny "" "$OWN"
run "unknown session" deny nobody "$OWN"
run "two open threads with the session" deny two "$TD set --thread open-1 --doc /home/u/s.md"
run "an archived thread with the session too" deny archived-too "$TD set --thread open-3 --doc /home/u/s.md"
run "a row without a thread too" deny nobody-too "$TD set --thread open-4 --doc /home/u/s.md"
run "only a deleted thread" deny gone "$TD set --thread gone --doc /home/u/s.md"
run "a session the thread no longer runs" deny not-active "$TD set --thread open-5 --doc /home/u/s.md"
run "database unreadable" deny "$W" "$OWN" GUARD_CHIEF_CTL_T3_DB="$TMP/no-such.sqlite"
# shellcheck disable=SC2016
for form in "$TD set --doc /home/u/s.md" "$TD set --thread a%3Ab --thread thread-chief --doc /home/u/s.md" "$TD set --thread \$T --doc /home/u/s.md" \
    "$TD set --thread a%3Ab --doc state.md" "$TD \$A" "$OWN; $TD set --thread thread-chief --doc /home/u/s.md" "HOME=/x $OWN" \
    "bash -c '$TD set --thread thread-chief --doc /home/u/s.md'" "echo set --thread thread-chief --doc /a | xargs $TD" \
    "bash scripts/handover/chief-kit/thread-'doc'.sh set --thread thread-chief --doc /home/u/s.md" "$OWN > /home/u/out"; do
    run "not the one plain form: $form" deny "$W" "$form"
done
run "reading the script" allow "$W" "grep -n 'set' scripts/handover/chief-kit/thread-doc.sh"
run "staging the script" allow "$W" "git add scripts/handover/chief-kit/thread-doc.sh"
run "its test suite" allow "$W" "bash scripts/quiet-run.sh set -- bash scripts/handover/chief-kit/test-thread-doc.sh"
rc=0
jq -nc --arg c "$OWN" --arg s "$W" '{tool_name:"Bash",tool_input:{command:$c},session_id:$s,agent_id:"helper-1"}' |
    env -u CHIEF_CTL_ROLE_OK CP_STATE_DIR="$CP" GUARD_CHIEF_CTL_T3_DB="$DB" bash "$HOOK" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then echo "  PASS: a helper in the own thread"; PASS=$((PASS+1)); else echo "  FAIL: a helper in the own thread (rc=$rc)"; FAIL=$((FAIL+1)); fi
DB="$DB_OLD"

echo "TEST 12592: the primary chief, and only the primary chief, passes its registration on"
python3 -I - "$DB" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for who in ("older", "new", "lead", "builder"):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", ("thread-" + who, "pt-" + who))
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
                ("pt-" + who, "s-" + who, json.dumps({"nativeThreadRef": {"nativeId": "native-" + who + "-session"}})))
con.commit()
PY
write_chiefs() {
    jq -n --arg sha "$TOKEN_SHA" '{v:1,chiefs:{
        "chief-a":{nwo:"acme/widget",mode:"native-waiter",state:"active",epoch:3,inbox:"/x/inbox",token_sha256:$sha,primary:false},
        "chief-t":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-chief",primary:true},
        "chief-old":{nwo:"acme/widget",mode:"t3",state:"active",epoch:1,threadId:"thread-older",primary:false}}}' > "$CP/chief-target.json"
}
pass_is() {
    local want="$1" reason="$2" sid="$3" cmd="$4" payload rc=0
    shift 4
    payload="$(jq -nc --arg c "$cmd" --arg s "$sid" --arg d "$RUN_CWD" '{tool_name:"Bash",tool_input:{command:$c},session_id:$s,cwd:$d}')"
    printf '%s' "$payload" | env -u HIMMEL_CP_TOKEN_FILE -u CHIEF_CTL_ROLE_OK CP_STATE_DIR="$CP" GUARD_CHIEF_CTL_T3_DB="$DB" PATH="$WIDGET/stubbin:$PATH" "$@" bash "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
    case "$want" in
        allow) [ "$rc" -eq 0 ] ;;
        deny) [ "$rc" -eq 2 ] && grep -qF -- "$reason" "$TMP/err" ;;
    esac || { echo "    $sid: $cmd: rc=$rc $(cat "$TMP/err")"; return 1; }
}
tally() {
    if [ "$1" = 1 ]; then echo "  PASS: $2"; PASS=$((PASS+1)); else echo "  FAIL: $2"; FAIL=$((FAIL+1)); fi
}
RUN_CWD="$WIDGET"
write_chiefs
PASSON="bash stubbin/chief-target.sh pass-on --chief c2 --thread thread-new --doc /d/c2.md --from chief-t"
all=1
pass_is allow "" "$C" "$PASSON" || all=0
pass_is allow "" "$C" "chief-target.sh pass-on --chief c2 --thread thread-new --doc /d/c2.md --from chief-t" || all=0
tally "$all" "12592 pass-on from the primary chief is allowed"
all=1
for who in lead builder new older; do
    pass_is deny "only the primary chief passes its registration on" "native-$who-session" "$PASSON" || all=0
done
pass_is deny "only the primary chief passes its registration on" no-such-session "$PASSON" HIMMEL_CP_TOKEN_FILE="$TOKEN" || all=0
tally "$all" "12592 pass-on from a lead, a builder, the new chief or an old chief is refused"
all=1
for name in CHIEF_TARGET_THREAD_LIST CP_STATE_DIR T3_SEND_BIN T3_USERDATA T3CODE_HOME T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT HOME; do
    for spelled in "$name=/x $PASSON" "env $name=/x $PASSON" "export $name=/x; $PASSON"; do
        pass_is deny "would choose T3's record or the list" "$C" "$spelled" || all=0
    done
done
tally "$all" "12592 pass-on that sets T3's record or the list's place is refused"
all=1
pass_is deny "cannot be parsed" "$C" "xargs chief-target.sh pass-on" || all=0
tally "$all" "12592 pass-on in a shape that cannot be read is refused"
form_rows() {
    local label="$1" cmd; shift
    all=1
    for cmd in "$@"; do
        pass_is deny "cannot be parsed" "$C" "$cmd" || all=0
        grep -qF "chief-target.sh pass-on --chief <id> --thread <threadId> --doc <path> --from <id>" "$TMP/err" || { all=0; echo "    no plain form named: $cmd"; }
    done
    tally "$all" "14134 $label"
}
for verb in register retire pass-on; do
    form_rows "text form 1, $verb" "chief-target.sh {$verb,--chief} c2" "bash stubbin/chief-target.sh {$verb,--chief} c2 --thread thread-new" \
        "bash -c 'chief-target.sh {$verb,--chief} c2'" "timeout 5 chief-target.sh {$verb,--chief} c2" "chief-target.sh 2>/dev/null {$verb,--chief} c2"
    form_rows "text form 2, $verb" "bash {stubbin/chief-target.sh,$verb} --chief c2"
    form_rows "text form 3, $verb" "chief-target.sh ${verb%?}? --chief c2" "chief-target.sh ${verb%?}* --chief c2" "chief-target.sh ${verb%?}[a-z] --chief c2"
    form_rows "text form 4, $verb" "chief-target.sh \$V --chief c2" "chief-target.sh \`echo $verb\` --chief c2"
    form_rows "text form 5, $verb" "chief-target.sh $verb --chief c2 {--thread,thread-new}" "bash stubbin/chief-target.sh $verb --chief c2 --{thread,doc} /d" \
        "chief-target.sh $verb --chief c2 --doc \$D" "chief-target.sh $verb --chief c2 --doc /d/*.md"
    form_rows "text form 6, $verb" "chief-target.sh {$verb,--chief} >/dev/null c2" "chief-target.sh {$verb,--chief}>/dev/null c2"
    form_rows "text form 7, $verb" "chief-target.sh {$verb,} --chief c2" "bash stubbin/chief-target.sh {,$verb} --chief c2" "chief-target.sh ${verb%?}{${verb: -1},} --chief c2"
done
for cmd in "chief-ctl.sh ship" "chief-ctl.sh rule" "chief-ctl.sh priority" "chief-ctl.sh halt" "chief-ctl.sh answer" "chief.sh new" "chief.sh next"; do
    prog="${cmd% *}" verb="${cmd#* }"
    form_rows "text form 7, $cmd" "$prog {$verb,} a" "$prog {,$verb} a" "$prog ${verb%?}{${verb: -1},} a"
    form_rows "text form 3, $cmd" "$prog ${verb%?}? a" "$prog ${verb%?}* a" "$prog ${verb%?}[a-z] a"
    form_rows "text form 4, $cmd" "$prog \$V a" "$prog ${verb%?}\$V a"
done
for prog in chief-ctl.sh chief-target.sh chief.sh; do
    form_rows "text form 6, $prog, a list that cannot be read" "$prog {\$V,}>/dev/null a" "$prog -x {\$V,} >x a" "bash stubbin/$prog {,\$V}<x a" \
        "bash -c '$prog {\$V,}>x a'" "bash {,}>y stubbin/$prog {\$V,x}>x a" "$prog {\${E[0]},x}>x a" "eval $prog {\$V,x}>x a"
    form_rows "text form 8, $prog" "bash {,}>/dev/null stubbin/$prog \$V a" "bash -x {,-x}>>x stubbin/$prog \"\$V\" a" "{a,b}<x stubbin/$prog \${V} a" \
        "env {,}>&2 bash stubbin/$prog \$V a" "bash -c 'bash {,}>x stubbin/$prog \$V a'"
    form_rows "text form 8, $prog, other words in front" "bash {1..2}>x stubbin/$prog \$V a" "bash {\$E,}>x stubbin/$prog \$V a" \
        "bash {,} >x stubbin/$prog \$V a" "bash {fd}>x {,}>y stubbin/$prog \$V a"
done
form_rows "text form 6, the two other scripts" "chief-ctl.sh {ship,x}>/dev/null a" "chief-ctl.sh {-q,halt} >x a" "chief.sh {next,--arm}>x" "eval chief.sh {,new}>x a"
all=1
for cmd in "chief-ctl.sh {show,digest}>/dev/null" "chief-ctl.sh {,}>/dev/null digest" "chief-ctl.sh digest {a,ship}>x" \
    "chief-target.sh {a[1,2]}>/dev/null confirm --inbox /i" "chief.sh {1..2} >x wrap" "git add stubbin/chief.sh {a,b}>x"; do
    pass_is allow "" "$C" "$cmd" || all=0
done
tally "$all" "14134 text form 6, a list without such a command is allowed as before"
form_rows "text form 8, a quoted word" "git -C '{a,b}' > /dev/null show HEAD:stubbin/chief-ctl.sh ship"
all=1
pass_is allow "" "$C" "bash {,}>/dev/null stubbin/chief-ctl.sh digest" || all=0
pass_is allow "" "$C" "bash {fd}>/dev/null stubbin/chief-ctl.sh digest" || all=0
tally "$all" "14134 text form 8, a reading verb is allowed"
BAD="{\$E,\${F#\\$APOS}}>/dev/null"
all=1
pass_is deny "chief-ctl halt needs the registered chief" "$W" "$(dq_wrap "bash -c $BAD" "$(dq_wrap 'bash -c' "\$'\\x63hief-ctl.sh' halt")")" || all=0
tally "$all" "14134 text form 9, a word that cannot be read does not end the check"
form_rows "text form 9, a word as an option's value" "env -u '{a,b}' > /dev/null -S'chief.sh show new'"
form_rows "text form 5, an otherwise plain call" "chief-target.sh register --chief c2 --nwo acme/widget --mode t3 --thread thread-new {--nwo,other/repo}"
form_rows "text form 6, a later word" "chief-target.sh register --chief c2 --nwo acme/widget --mode t3 --thread thread-new {--nwo,other/repo} >/dev/null"
form_rows "text form 1, the two other scripts" "chief-ctl.sh {rule,x} a" "chief.sh {next,--arm}"
all=1
pass_is allow "" "$C" "bash stubbin/chief-target.sh register --chief c2 --nwo acme/widget --mode t3 --thread thread-new --doc /d/c2.md --primary" || all=0
pass_is allow "" "$C" "bash stubbin/chief-target.sh retire --chief c2" CHIEF_CTL_ROLE_OK=1 || all=0
pass_is allow "" "$C" "$PASSON" || all=0
pass_is allow "" "$C" "bash stubbin/chief-target.sh 'pass-on' --chief c2 --thread thread-new --doc /d/c2.md --from chief-t" || all=0
pass_is allow "" "$C" "bash stubbin/chief-target.sh confirm --inbox \"\$INBOX\"" || all=0
pass_is allow "" "$C" "git add stubbin/{chief-target.sh,chief.sh}" || all=0
pass_is allow "" "$C" "git add stubbin/chief-target.sh docs/{a,b}.md" || all=0
pass_is allow "" "$C" "cp stubbin/chief-target.sh \"\$T/\"" || all=0
tally "$all" "14134 plain calls and ordinary file work are answered as before"

mkdir -p "$TMP/pass/scripts/handover/chief-kit"
mkrepo "$TMP/pass" https://github.com/acme/widget.git || exit 1
cp -R "$SCRIPT_DIR/../lib" "$TMP/pass/scripts/lib" && cp "$SCRIPT_DIR/../handover/chief-kit/chief-target.sh" "$TMP/pass/scripts/handover/chief-kit/" || exit 1
printf '#!/bin/sh\ncat "%s/record.json"\n' "$TMP" > "$TMP/rec.sh"
printf '%s' '{"threads":[{"threadId":"thread-new","state":"running","launchedFrom":"thread-chief","parentThreadId":null,"delegated":false,"settled":false,"turnRan":true,"queued":false}]}' > "$TMP/record.json"
: > "$TMP/next.md"
all=1
env CP_STATE_DIR="$CP" CHIEF_TARGET_THREAD_LIST="sh $TMP/rec.sh" bash "$TMP/pass/scripts/handover/chief-kit/chief-target.sh" pass-on --chief c2 --thread thread-new --doc "$TMP/next.md" --from chief-t >/dev/null 2>"$TMP/err" || { all=0; cat "$TMP/err"; }
pass_is deny "not the thread of a chief registered" "$C" "chief-ctl.sh rule x a" || all=0
pass_is allow "" native-new-session "chief-ctl.sh rule x a" || all=0
tally "$all" "12592 afterwards the old thread is refused and the new one allowed"
RUN_CWD=""
write_registry

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

#!/usr/bin/env bash
# scripts/lib/test-bash-ast.sh — the command-position model (bash-ast.sh).
#
# Rows are this week's guard false positives and false negatives, read as
# positions: a jq string is one argv word, a heredoc body is data, a cd right
# of a pipe or behind || moves the cwd only where the shell really runs it.
# Also: the inlined model matches scripts/hooks/lib/bash-ast.jq, and a missing
# shfmt fails closed with a message naming it.
# shellcheck disable=SC2016  # rows are literal commands for the model, never expanded here

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LIB="$SCRIPT_DIR/bash-ast.sh"
CANON="$SCRIPT_DIR/../hooks/lib/bash-ast.jq"
pass=0 fail=0
ok() { echo "PASS $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

inl=$(awk '/^BASH_AST_JQ_EOF$/ {on = 0} on {print} /^IFS= read -r -d .. _BASH_AST_JQ <</ {on = 1}' "$LIB")
if [ -n "$inl" ] && [ "$inl" = "$(cat "$CANON")" ]; then ok "inlined model matches hooks/lib/bash-ast.jq"
else bad "inlined model matches hooks/lib/bash-ast.jq (re-copy the file between the bash-ast markers)"; fi

# shellcheck source=scripts/lib/bash-ast.sh
. "$LIB"

FIX=$(mktemp -d "${TMPDIR:-/tmp}/bash-ast.XXXXXX") || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$FIX"' EXIT
export XDG_STATE_HOME="$FIX/state"

nosh="$FIX/no-shfmt-bin"; mkdir -p "$nosh"
oifs=$IFS; IFS=:
for d in $PATH; do
    for t in "$d"/*; do
        case "${t##*/}" in shfmt) ;; *) [ -e "$nosh/${t##*/}" ] || ln -s "$t" "$nosh/${t##*/}" 2>/dev/null ;; esac
    done
done
IFS=$oifs
err=$(PATH="$nosh" bash_ast_positions 'ls' 2>&1 >/dev/null); rc=$?
if [ "$rc" = 2 ] && [[ $err == *"shfmt not on PATH"* ]]; then ok "no shfmt: rc 2 and the message names shfmt"
else bad "no shfmt: rc 2 and the message names shfmt — rc=$rc err=$err"; fi

if ! command -v shfmt >/dev/null 2>&1; then
    if [ "${HIMMEL_REQUIRE_SHFMT:-}" = 1 ]; then bad "HIMMEL_REQUIRE_SHFMT=1 but shfmt is not on PATH — the model rows did not run"
    else echo "SKIP: shfmt not on PATH — the model rows did not run"; fi
    printf '\n%d passed, %d failed\n' "$pass" "$fail"
    [ "$fail" -eq 0 ]
    exit
fi

row() {
    local out
    out=$(bash_ast_positions "$2" 2>&1) || { bad "$1 — rc=$? $out"; return; }
    if printf '%s' "$out" | jq -e "$3" >/dev/null 2>&1; then ok "$1"
    else bad "$1 — got $(printf '%s' "$out" | jq -c '[.[] | {prog, argv: [.argv[] | .v // .raw], cwd, in, opaque}]')"; fi
}
nl=$'\n'

row "jq string (.jobs | length) is one argv word, no pipe, no redirect" \
    "jq '(.jobs | length)' run.json" \
    'length == 1 and .[0].prog == "jq" and (.[0].argv | map(.v)) == ["jq", "(.jobs | length)", "run.json"] and .[0].redirs == [] and .[0].in == []'
row "gh --jq (.jobs | length) > /dev/null writes only /dev/null" \
    "gh run view 5 --json jobs --jq '(.jobs | length)' > /dev/null" \
    'length == 1 and ([.[].redirs[] | .w.v] == ["/dev/null"]) and any(.[0].argv[]; .v == "(.jobs | length)")'
row "heredoc body naming settings.json is data, not a write" \
    "cat <<'EOF' | wc -l${nl}the live file is ~/.claude/settings.json${nl}EOF" \
    '([.[].redirs[] | select(.op | test(">"))] | length) == 0
     and ([.[].argv[] | select((.v // .raw) | test("settings"))] | length) == 0
     and ([.[].redirs[] | select(.hdoc and (.text | test("settings.json")))] | length) == 1'
row "cd left of a pipe runs in a subshell" \
    'cd sub | true; cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[]]'
row "cd right of a pipe: bash stays, zsh moves" \
    'echo x | cd sub && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[], ["sub"]]'
row "cd skipped by || (PR 3198)" \
    'cd R || cd V && engine' \
    '(.[] | select(.prog == "engine") | .cwd) == [["R"], ["V"]]'
row "|| body runs only where the cd failed" \
    'cd sub || cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[]]'
row "&& after a cd runs in the new dir" \
    'cd sub && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [["sub"]]'
row "; after a cd runs in either dir" \
    'cd sub; cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[], ["sub"]]'
row "cd inside a subshell does not leave it" \
    '(cd sub) && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[]] and (.[] | select(.prog == "cd") | .in) == ["subshell"]'
row "cd inside a brace group does leave it" \
    '{ cd sub; } && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [["sub"]]'
row "env -C moves only its own command" \
    'env -C sub cat x; cat y' \
    '(.[0] | .prog == "cat" and .cwd == [["sub"]] and .via == ["env"]) and (.[1].cwd == [[]])'
row "a later -C in one env replaces the earlier; a nested env chains" \
    'env -C a -C b cat x; env -C a env --chdir=b cat y' \
    '(.[0] | .argv[1].v == "x" and .cwd == [["b"]]) and (.[1] | .argv[1].v == "y" and .cwd == [["a", "b"]])'
row "a cd to an expansion is unknown" \
    'cd "$D" && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [null]'
row "cd - and popd are unknown" \
    'cd - && cat x; popd && cat y' \
    '([.[] | select(.prog == "cat") | .cwd] | .[0] == [null] and (.[1] | index(null) != null))'
row "a bash -c body is re-parsed from the outer cwd" \
    "cd a && bash -c 'cd ../b; cat x'" \
    '(.[] | select(.prog == "cat") | .cwd == [["a"], ["a", "../b"]] and .in == ["shell-c"])'
row "a literal eval body is re-parsed; the cwd after it is unknown" \
    "eval 'cd b' && cat x" \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null) and any(.[]; .prog == "cd" and .in == ["eval"])'
row "a loop that moves the cwd makes it unknown" \
    'for d in a b; do cd $d; done; cat x' \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "a function definition makes the cwd unknown" \
    'f() { cd a; }; f; cat x' \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "a CDPATH assignment makes the cwd unknown" \
    'CDPATH=/x; cd a && cat x' \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "a CDPATH prefix assignment makes a nested bash -c body's cwd unknown" \
    "CDPATH=/tmp bash -c 'cd x && cat f'" \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "env CDPATH= makes a nested bash -c body's cwd unknown" \
    "env CDPATH=/tmp bash -c 'cd x && cat f'" \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "a CDPATH prefix assignment makes a nested eval body's cwd unknown" \
    "CDPATH=/tmp eval 'cd x && cat f'" \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "an exported CDPATH makes a later bash -c body's cwd unknown" \
    "export CDPATH=/tmp; bash -c 'cd x && cat f'" \
    '(.[] | select(.prog == "cat") | .cwd | index(null) != null)'
row "a non-CDPATH prefix assignment keeps a nested body's cwd known" \
    "FOO=1 bash -c 'cd x && cat f'" \
    '(.[] | select(.prog == "cat") | .cwd) == [["x"]]'
row "a \$(…) cd does not leave the substitution" \
    'echo $(cd a; cat x) && cat y' \
    '(.[] | select(.prog == "cat" and .argv[1].v == "y") | .cwd) == [[]] and (.[] | select(.prog == "cat" and .argv[1].v == "x") | .in) == ["subst"]'
row "command -v cd is a lookup, not a cd" \
    'command -v cd && cat x' \
    '(.[] | select(.prog == "cat") | .cwd) == [[]] and .[0].lookup'
row "sudo, xargs and find -exec are opaque" \
    'sudo cat x; ls | xargs cat; find . -exec cat {} \;' \
    '[.[] | .opaque | select(. != null)] | length == 3'
row "a shell reading stdin is opaque" \
    "bash <<'EOF'${nl}cat x${nl}EOF" \
    '.[0].opaque | test("stdin")'
row "env NAME=value operands reach assigns, through a nested env too" \
    "env FOO=1 echo x; env A=1 env -u Z B=2 echo y; FOO=1 env BAR='x; cat .env' echo z; env -i echo w" \
    '(.[0] | .prog == "echo" and .via == ["env"] and .assigns == ["FOO"])
     and (.[1] | .assigns == ["A", "B"])
     and (.[2] | .assigns == ["FOO", "BAR"])
     and (.[3] | .assigns == [])'
row "a glob arg keeps its live-glob flag and raw text" \
    'cat .en* ".en"*' \
    '(.[0].argv[1] | .v == ".en*" and .g and .raw == ".en*") and (.[0].argv[2] | .g and .raw == "\".en\"*")'
row "env -C runs in its dir but the caller expands words and opens redirects" \
    'cd sub && env -C e cat x* < y*' \
    '(.[] | select(.prog == "cat") | .cwd == [["sub", "e"]] and .ecwd == [["sub"]]) and (.[] | select(.prog == "cd") | .ecwd == .cwd)'
row "pushd -n does not move the cwd; a dash target is unknown" \
    'cd sub && pushd -n /e && cat x; pushd -n; cat y; cd -q; cat z' \
    '(.[] | select(.prog == "cat" and .argv[1].v == "x") | .cwd) == [["sub"]] and (.[] | select(.prog == "cat" and .argv[1].v == "y") | .cwd) == [[], ["sub"]] and (.[] | select(.prog == "cat" and .argv[1].v == "z") | .cwd | index(null) != null)'
row "a redirect on a subshell, brace or loop is a position in the outer cwd" \
    'cd sub && (cat) < a*; { cat; } < b*; while read -r l; do :; done < c*' \
    '[.[] | select(.prog == null) | {w: .redirs[0].w.v, cwd}] == [{w: "a*", cwd: [["sub"]]}, {w: "b*", cwd: [[], ["sub"]]}, {w: "c*", cwd: [[], ["sub"]]}]'
row "a pipeline numbers its stages and keeps one id; in is unchanged" \
    'a | b |& c; d' \
    '([.[] | .pipe | if . == null then null else {stage, n} end] == [{stage: 0, n: 3}, {stage: 1, n: 3}, {stage: 2, n: 3}, null])
     and ([.[:3][] | .pipe.id] | unique | length) == 1
     and ([.[] | .in] == [["pipe", "pipe"], ["pipe", "pipe"], ["pipe"], []])'
row "two pipelines have different ids" \
    'a | b; c | d' \
    '([.[] | .pipe.id] | .[0] == .[1] and .[2] == .[3] and .[0] != .[2])'
row "a brace group takes its element's stage; a substitution is its own pipeline" \
    '{ a; } | b; x=$(c | d); echo $(f) | g' \
    '(.[] | select(.prog == "a") | .pipe | .stage == 0 and .n == 2)
     and (.[] | select(.prog == "c") | .pipe | .stage == 0 and .n == 2)
     and ((.[] | select(.prog == "c") | .pipe.id) != (.[] | select(.prog == "a") | .pipe.id))
     and (.[] | select(.prog == "f") | .pipe == null)
     and (.[] | select(.prog == "g") | .pipe.stage == 1)'
row "a bash -c body inherits its caller's stage; its own pipeline wins inside" \
    "bash -c 'a' | b; bash -c 'c | d' | e" \
    '(.[] | select(.prog == "a") | .pipe) == (.[] | select(.prog == "bash" and .body == "a") | .pipe)
     and (.[] | select(.prog == "a") | .pipe.id) == (.[] | select(.prog == "b") | .pipe.id)
     and (.[] | select(.prog == "c") | .pipe | .stage == 0 and .n == 2)
     and ((.[] | select(.prog == "c") | .pipe.id) != (.[] | select(.prog == "e") | .pipe.id))'
row "two bash -c bodies get different pipeline ids" \
    "bash -c 'a | b'; bash -c 'c | d'" \
    '(.[] | select(.prog == "a") | .pipe.id) != (.[] | select(.prog == "c") | .pipe.id)'

if [ -n "${HIMMEL_JQ_171:-}" ] && [ -x "$HIMMEL_JQ_171" ] && [ "$("$HIMMEL_JQ_171" --version 2>/dev/null)" = "jq-1.7.1" ]; then
    mkdir -p "$FIX/jq171" && ln -s "$HIMMEL_JQ_171" "$FIX/jq171/jq"
    out=$(PATH="$FIX/jq171:$PATH" bash_ast_positions 'for ((i = 0; i < 2; i++)); do cat x; done' 2>/dev/null); rc=$?
    if [ "$rc" = 0 ]; then ok "jq 1.7.1: the model reads a C-style for loop"; else bad "jq 1.7.1: the model reads a C-style for loop — rc=$rc"; fi
    for f in "$SCRIPT_DIR/../hooks/lib/bash-ast.jq" "$SCRIPT_DIR/../hooks/lib/bash-ast-bwimc.jq"; do
        err=$("$HIMMEL_JQ_171" -n -f "$f" 2>&1)
        if [[ $err == *"syntax error"* ]]; then bad "jq 1.7.1: ${f##*/} compiles — ${err%%$'\n'*}"; else ok "jq 1.7.1: ${f##*/} compiles"; fi
    done
else
    echo "note: HIMMEL_JQ_171 is not a jq 1.7.1 binary — the jq 1.7 compile rows did not run"
fi

row "brace groups expand left to right, in bash order" \
    'echo a{b,c}{d,e} x{1..2}' \
    '(.[0].argv | map(.v)) == ["echo", "abd", "abe", "acd", "ace", "x1", "x2"]'

row "an empty single-quote pair inside a word joins it: git sta''sh drop" \
    "git sta''sh drop" \
    '.[0].prog == "git" and (.[0].argv | map(.v)) == ["git", "stash", "drop"]'
row "an empty single-quote pair inside the program name: g''it stash drop" \
    "g''it stash drop" \
    '.[0].prog == "git" and (.[0].argv | map(.v)) == ["git", "stash", "drop"]'
row "a leading empty single-quote pair: git ''stash drop" \
    "git ''stash drop" \
    '(.[0].argv | map(.v)) == ["git", "stash", "drop"]'
row "echo a''b reads as echo ab" \
    "echo a''b" \
    '(.[0].argv | map(.v)) == ["echo", "ab"]'
row "a bare empty single-quote word is one empty argv word" \
    "echo '' x" \
    '(.[0].argv | map(.v)) == ["echo", "", "x"]'
row "an empty ANSI-C quote pair is one empty argv word" \
    "echo \$'' x" \
    '(.[0].argv | map(.v)) == ["echo", "", "x"]'
row "control: echo a\"\"b reads as echo ab" \
    'echo a""b' \
    '(.[0].argv | map(.v)) == ["echo", "ab"]'

ms_now() {
    local n
    n=$(date +%s%N 2>/dev/null)
    case $n in *N | '') python3 -c 'import time; print(int(time.time() * 1000))' ;; *) echo $((n / 1000000)) ;; esac
}
tmo=$(command -v timeout || command -v gtimeout)
timed() {
    local t0 out rc el
    t0=$(ms_now)
    # read-sink-ok: $2 is a command fixture this suite names, from its own fixtures dir or its own mktemp dir
    out=$("$tmo" -k 2 20 bash -c '. "$1"; bash_ast_positions "$(cat "$2")"' _ "$LIB" "$2" 2>&1); rc=$?
    el=$(($(ms_now) - t0))
    if [ "$rc" = 0 ] && [ "$el" -lt 5000 ] && printf '%s' "$out" | jq -e "$3" >/dev/null 2>&1; then ok "$1 (${el}ms)"
    else bad "$1 — rc=$rc ${el}ms $(printf '%s' "$out" | head -c 300)"; fi
}
if [ -n "$tmo" ]; then
    b18=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; do b18="$b18{a,b}"; done
    printf 'echo %s\n' "$b18" >"$FIX/b18.cmd"
    timed "eighteen brace groups are past 64 words in under five seconds" "$FIX/b18.cmd" \
        '.[0].argv[1].t == "amb"'
    timed "a heredoc of many brace groups (the 2026-10-25 hang) reads in under five seconds" \
        "$SCRIPT_DIR/fixtures/bash-ast/heredoc-brace-groups.cmd" 'any(.[]; .prog == "python3")'

    mkdir -p "$FIX/stuck-jq"
    printf '#!/usr/bin/env bash\ncase "$*" in *"def positions("*) exec sleep 60 ;; esac\nexec %s "$@"\n' "$(type -P jq)" >"$FIX/stuck-jq/jq"
    chmod +x "$FIX/stuck-jq/jq"
    t0=$(ms_now)
    err=$(BASH_AST_TIMEOUT_S=1 XDG_STATE_HOME="$FIX/state" PATH="$FIX/stuck-jq:$PATH" \
        "$tmo" -k 2 20 bash -c '. "$1"; bash_ast_positions "echo stuck-model-row"' _ "$LIB" 2>&1 >/dev/null); rc=$?
    el=$(($(ms_now) - t0))
    log="$FIX/state/himmel/bash-ast-timeouts.log"
    if [ "$rc" = 5 ] && [ "$el" -lt 5000 ] && [[ $err == *"timed out"* ]]; then ok "a stuck model run is rc 5 within the bound (${el}ms)"
    else bad "a stuck model run is rc 5 within the bound — rc=$rc ${el}ms err=$err"; fi
    if grep -q 'stuck-model-row' "$log" 2>/dev/null && [ -n "$(find "$log" -perm 600 2>/dev/null)" ]; then ok "a stuck model run logs its command, owner-only"
    else bad "a stuck model run logs its command, owner-only — $(head -c 200 "$log" 2>&1)"; fi

    mkdir -p "$FIX/argv-timeout"
    printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\ncase "$5" in jq) echo "$1 $2 $3 $4 $5" >>"$TMO_ARGV"; exit 124 ;; esac\nexit 0\n' >"$FIX/argv-timeout/timeout"
    chmod +x "$FIX/argv-timeout/timeout"
    big="echo $(head -c 10240 /dev/zero | tr '\0' x)"
    TMO_ARGV="$FIX/timeout-argv" XDG_STATE_HOME="$FIX/state" PATH="$FIX/argv-timeout:$PATH" bash -c \
        '. "$1"; bash_ast_positions "echo short"; bash_ast_positions "$2"; BASH_AST_TIMEOUT_S=3 bash_ast_positions "$2"' _ "$LIB" "$big" >/dev/null 2>&1
    # read-sink-ok: the file is this suite's own stub output in its mktemp dir
    argv=$(tr '\n' ';' <"$FIX/timeout-argv" 2>&1)
    if [ "$argv" = "--foreground -k 2 10 jq;--foreground -k 2 16 jq;--foreground -k 2 3 jq;" ]; then ok "the model bound is --foreground, scales with the command and takes BASH_AST_TIMEOUT_S"
    else bad "the model bound is --foreground, scales with the command and takes BASH_AST_TIMEOUT_S — $argv"; fi

    huge="echo $(head -c 60000 /dev/zero | tr '\0' x)"
    rm -f "$FIX/timeout-argv"
    TMO_ARGV="$FIX/timeout-argv" XDG_STATE_HOME="$FIX/state" PATH="$FIX/argv-timeout:$PATH" bash -c \
        '. "$1"; bash_ast_positions "$2"' _ "$LIB" "$huge" >/dev/null 2>&1
    # read-sink-ok: the file is this suite's own stub output in its mktemp dir
    argv=$(tr '\n' ';' <"$FIX/timeout-argv" 2>&1)
    if [ "$argv" = "--foreground -k 2 40 jq;" ]; then ok "the scaled model bound stops at 40 s"
    else bad "the scaled model bound stops at 40 s — $argv"; fi

    rm -f "$FIX/timeout-argv" "$FIX/state/himmel/bash-ast-timeouts.log"
    err=$(BASH_AST_TIMEOUT_S=60 TMO_ARGV="$FIX/timeout-argv" XDG_STATE_HOME="$FIX/state" PATH="$FIX/argv-timeout:$PATH" bash -c \
        '. "$1"; bash_ast_positions "echo pinned-row"' _ "$LIB" 2>&1 >/dev/null); rc=$?
    # read-sink-ok: the file is this suite's own stub output in its mktemp dir
    argv=$(tr '\n' ';' <"$FIX/timeout-argv" 2>&1)
    if [ "$rc" = 5 ] && [ "$argv" = "--foreground -k 2 13 jq;" ] && [[ $err == *"timed out after 13s"* ]] && grep -q 'pinned-row' "$log" 2>/dev/null; then ok "a pin of 60 s is capped at 13 s, and its cut-off is rc 5 with a log line"
    else bad "a pin of 60 s is capped at 13 s, and its cut-off is rc 5 with a log line — rc=$rc argv=$argv err=$err"; fi

    mkdir -p "$FIX/slow-jq"
    printf '#!/usr/bin/env bash\ncase "$*" in *"def positions("*) sleep 2 ;; esac\nexec %s "$@"\n' "$(type -P jq)" >"$FIX/slow-jq/jq"
    chmod +x "$FIX/slow-jq/jq"
    rm -f "$FIX/state/himmel/bash-ast-timeouts.log"
    t0=$(ms_now)
    err=$(BASH_AST_TIMEOUT_S=3 XDG_STATE_HOME="$FIX/state" PATH="$FIX/slow-jq:$PATH" \
        "$tmo" -k 2 20 bash -c '. "$1"; bash_ast_positions "bash -c \"echo a\"; bash -c \"echo b\""' _ "$LIB" 2>&1 >/dev/null); rc=$?
    el=$(($(ms_now) - t0))
    if [ "$rc" = 5 ] && [[ $err == *"timed out"* ]] && grep -q 'echo [ab]' "$log" 2>/dev/null; then ok "nested shell bodies share one deadline: rc 5 with a log line (${el}ms)"
    else bad "nested shell bodies share one deadline: rc 5 with a log line — rc=$rc ${el}ms err=$err"; fi

    mkdir -p "$FIX/bad-tmo" "$FIX/good-tmo"
    printf '#!/bin/sh\necho "$*" >>"$BAD_LOG"\nexit 1\n' >"$FIX/bad-tmo/timeout"
    printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\necho "$*" >>"$GOOD_LOG"\n[ "$1" = --foreground ] && shift\n[ "$1" = -k ] && shift 2\nshift\nexec "$@"\n' >"$FIX/good-tmo/gtimeout"
    chmod +x "$FIX/bad-tmo/timeout" "$FIX/good-tmo/gtimeout"
    out=$(BAD_LOG="$FIX/bad-log" GOOD_LOG="$FIX/good-log" PATH="$FIX/bad-tmo:$FIX/good-tmo:$PATH" bash -c \
        '. "$1"; bash_ast_positions "echo skip-bad-timeout"' _ "$LIB" 2>&1); rc=$?
    # read-sink-ok: the files are this suite's own stub output in its mktemp dir
    badcalls=$(sort -u "$FIX/bad-log" 2>&1)
    if [ "$rc" = 0 ] && [ "$badcalls" = "--version" ] && grep -q -e '^--foreground -k 2 10 jq ' "$FIX/good-log" 2>/dev/null; then ok "a timeout that fails --version, ahead of a working one, is skipped"
    else bad "a timeout that fails --version, ahead of a working one, is skipped — rc=$rc bad=$badcalls out=$(printf '%s' "$out" | head -c 200)"; fi

    mkdir -p "$FIX/nofg-tmo"
    printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; --foreground) echo "timeout: unrecognized option" >&2; exit 125 ;; esac\n[ "$1" = -k ] && shift 2\nshift\nexec "$@"\n' >"$FIX/nofg-tmo/timeout"
    chmod +x "$FIX/nofg-tmo/timeout"
    out=$(PATH="$FIX/nofg-tmo:$PATH" bash -c '. "$1"; bash_ast_positions "echo no-foreground"' _ "$LIB" 2>&1); rc=$?
    if [ "$rc" = 0 ] && printf '%s' "$out" | jq -e '.[0].prog == "echo"' >/dev/null 2>&1; then ok "a timeout without --foreground still reads the command"
    else bad "a timeout without --foreground still reads the command — rc=$rc out=$(printf '%s' "$out" | head -c 200)"; fi
else
    echo "SKIP: no timeout binary — the termination rows did not run"
fi

out=$(bash_ast_positions 'if then' 2>/dev/null); rc=$?
if [ "$rc" = 3 ]; then ok "a parse error is rc 3"; else bad "a parse error is rc 3 — rc=$rc"; fi

stub="$FIX/fail-jq"; mkdir -p "$stub"
real_jq=$(type -P jq)
printf '#!/bin/sh\nfp=$(cat "%s/fail-prog" 2>/dev/null)\nfor a in "$@"; do [ "$a" = "$fp" ] && exit 5; done\nexec "%s" "$@"\n' "$FIX" "$real_jq" >"$stub/jq"
chmod +x "$stub/jq"
rc_row() {
    local rc
    printf '%s' "$3" >"$FIX/fail-prog"
    (
        PATH="$stub:$PATH"
        hash -r
        bash_ast_positions "$4" >/dev/null 2>&1
    )
    rc=$?
    : >"$FIX/fail-prog"
    if [ "$rc" = "$2" ]; then ok "$1"; else bad "$1 — rc=$rc"; fi
}
rc_row '9600: S1 a failed body test returns rc 4' 4 'any(.[]; .body != null)' "bash -c 'echo hi | sh'"
rc_row '9600: S2 a failed depth-cap rewrite returns rc 4' 4 'map(if .body != null then .opaque = "shell bodies nested past depth 4" else . end)' 'eval eval eval eval eval echo hi'
rc_row '9600: S3 a failed body read returns rc 4' 4 '.body' "bash -c 'echo hi | sh'"
rc_row '9600: S3b a failed cwd read returns rc 4' 4 '.cwd + (if (.assigns | index("CDPATH")) != null then [null] else [] end) | unique | if length > 16 then [null] else . end' "bash -c 'echo hi | sh'"
rc_row '9600: S3c a failed tags read returns rc 4' 4 '.in + [if .prog == "eval" then "eval" else "shell-c" end]' "bash -c 'echo hi | sh'"
rc_row '9600: S3d a failed pipe read returns rc 4' 4 '.pipe' "bash -c 'echo hi | sh'"
rc_row '9600: S4 a failed body list returns rc 4' 4 '.[] | select(.body != null)' "bash -c 'echo hi | sh'"
rc_row '9600: S5 a failed final add returns rc 4, not the timeout rc' 4 'add' "bash -c 'echo hi | sh'"

row '9600: L1 a runner in front of a shell reading stdin carries stdin' 'nice -n 5 sh' '.[0] | .prog == "nice" and .stdin == true and (.opaque | startswith("it runs its arguments"))'
row '9600: L2 sudo with options and env in front of bash -s carries stdin' 'sudo -u root env X=1 bash -s' '.[0].stdin == true'
row '9600: L3 a runner whose shell is given -c is not a stdin shell' "timeout 5 sh -c 'echo hi'" '.[0].stdin == false'
row '9600: L4 noglob, nocorrect and - are read as wrappers' 'noglob sh; nocorrect sh; - sh' 'length == 3 and all(.[]; .prog == "sh" and .stdin == true) and ([.[].via[0]] == ["noglob","nocorrect","-"])'
row '9600: L5 an =cmd word is read as cmd' '=sh' '.[0] | .prog == "sh" and .stdin == true'
row '9600: L6 a direct shell keeps its opaque text and -c is not stdin' "bash; sh -c 'x'" '.[0].stdin == true and (.[0].opaque | test("stdin")) and .[1].stdin == false'
row '9600: L7 =cmd after a runner and a precommand word after a runner' 'nice =sh; timeout 5 noglob sh' 'length == 2 and all(.[]; .stdin == true)'

# shellcheck disable=SC2016
{
fill_row() { local got; if ! type bash_ast_fill_paths >/dev/null 2>&1; then bad "$1 - no such function"; return; fi; got=$(bash_ast_fill_paths "$2"); if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 - got: $got"; fi; }
fill_none() { fill_row "10568 fill: $1 gives nothing" "W=/w; $2" ''; }
G='; git -C $W add x'
fill_row '10568 fill: a path set first is filled in' 'W=/a/b; git -C $W add x' 'W=/a/b; git -C /a/b add x'
fill_row '10568 fill: braces, double quotes, two names, a new line' 'S=/s && W=/w
git -C "${W}" diff > $S/d 2>&1 && git -C "$S" log | head -3' 'S=/s && W=/w
git -C "/w" diff > $S/d 2>&1 && git -C "/s" log | head -3'
fill_row '10568 fill: single quotes keep the name' 'W=/w; echo '\''$W; . x'\''; git -C $W commit -m "a (b) $W"' 'W=/w; echo '\''$W; . x'\''; git -C /w commit -m "a (b) $W"'
fill_row '10568 fill: a longer name is another name' 'W=/w; git -C $WX log; git -C $W_a log; git -C $W log' 'W=/w; git -C $WX log; git -C $W_a log; git -C /w log'
fill_row '10568 fill: every other use stays' 'W=/w; git -C $W/y log; cd $W; git -c a=$W log; echo git -C $W' 'W=/w; git -C $W/y log; cd $W; git -c a=$W log; echo git -C $W'
fill_row '10568 fill: a value with .. gives nothing' 'W=/w/../x; git -C $W log' ''
fill_row '10568 fill: a prefix assignment gives nothing' 'W=/w git -C $W log' ''
fill_row '10568 fill: a value with a comma gives nothing' 'W=/w,x; git -C $W log' ''
fill_row '10568 fill: no leading path gives nothing' 'git status' ''
fill_none 'a control byte' 'git -C $W log'$'\001''; git -C $W add x'
fill_none 'a control byte at the end' 'git -C $W log'$'\001'
fill_none 'a second assignment' "W=/x$G"
fill_none 'an appended value' "W+=/x$G"
fill_none 'an element' "W[0]=/x$G"
fill_none 'a dot' ". ./x.sh$G"
fill_none 'a quoted dot' "\".\" ./x.sh$G"
fill_none 'a dot after a backslash' "\\. ./x.sh$G"
fill_none 'a dot after !' "! . ./x.sh$G"
fill_none 'a dot after if' "if . ./x.sh; then true; fi$G"
fill_none 'a dot after elif' "if false; then true; elif . ./x.sh; then true; fi$G"
fill_none 'a dot after while' "while . ./x.sh; do true; done$G"
fill_none 'a dot after until' "until . ./x.sh; do true; done$G"
fill_none 'a dot after time' "time . ./x.sh$G"
fill_none 'a dot after an assignment' "A=1 . ./x.sh$G"
fill_none 'a dot after a case pattern' "case a in a) . ./x.sh;; esac$G"
fill_none 'a dot after a redirect' "> /dev/null . ./x.sh$G"
fill_none 'a dot after coproc' "coproc . ./x.sh$G"
fill_none 'a dot after repeat' "repeat 1 . ./x.sh$G"
fill_none 'a dot after cd' "cd /y && . ./x.sh$G"
fill_none 'source' "source ./x.sh$G"
fill_none 'eval' 'eval "$X"'"$G"
fill_none 'trap' "trap '. ./x.sh' DEBUG$G"
fill_none 'a function' "f() { . ./x.sh; }; f$G"
fill_none 'the word function' "function f { true; }; f$G"
fill_none 'alias' "alias g='. ./x.sh'$G"
fill_none 'read' "read W$G"
fill_none 'printf -v' "printf -v W x$G"
fill_none 'export' "export W=/x$G"
fill_none 'declare' "declare W=/x$G"
fill_none 'a for loop' 'for W in /x; do git -C $W add x; done'
fill_none 'a select loop' 'select W in /x; do git -C $W add x; done'
fill_none 'an arithmetic command' "((W=1))$G"
fill_none 'arithmetic in an argument' 'echo $((W=1))'"$G"
fill_none 'arithmetic in double quotes' 'echo "$((W=1))"'"$G"
fill_none 'arithmetic in a subscript' 'echo $a[W=1]'"$G"
fill_none 'let' "let W=1$G"
fill_none 'the := form' 'echo ${W:=/x}'"$G"
fill_none 'the = form in double quotes' 'echo "${W=/x}"'"$G"
fill_none 'a name as the command' '$x y'"$G"
fill_none 'a name as the command after !' '! $x y'"$G"
fill_none 'mapfile' "mapfile W$G"
fill_none 'getopts' "getopts a W$G"
fill_none 'unset' "unset W$G"
fill_none 'wait -p' "wait -p W$G"
fill_none 'exec with a named file number' "exec {W}>f$G"
fill_none 'enable' "enable -f ./x.so y; y$G"
fill_none 'autoload' "autoload y; y$G"
fill_none 'builtin' "builtin . ./x.sh$G"
fill_none 'an unknown command word' "zz$G"
fill_none 'another program with git in its name' './my-git -C $W log'
fill_none 'a background list' 'true & git -C $W add x'
fill_none 'a command substitution' 'echo "$(true)"'"$G"
fill_none 'a backtick' 'echo `true`'"$G"
fill_none 'a heredoc' 'git -C $W apply <<E
x
E'
fill_none 'a comment sign' 'git -C $W log # '\'
fill_none 'an open quote' 'git -C $W log "x'
}

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

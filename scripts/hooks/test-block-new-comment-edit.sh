#!/usr/bin/env bash

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
HOOK="$HERE/block-new-comment-edit.sh"
SIM="$HERE/simulate-memory-edit.js"
LINT="$HERE/../lint"
LAUNCHER="$HERE/run-hook-with-bash.js"
WIRER="$HERE/wire-hook-bash.mjs"
BL=scripts/lint/comment-baseline.tsv
# shellcheck source=lib/testlib-path-forms.sh
. "$HERE/lib/testlib-path-forms.sh"
for tool in git jq node; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf 'SKIP - test-block-new-comment-edit.sh (%s not installed)\n' "$tool"
        exit 0
    fi
done

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

T="$(mktemp -d -t new-comment-edit.XXXXXX)" || { echo "mktemp failed" >&2; exit 1; }
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

if [ ! -f "$HOOK" ]; then
    echo "FAIL: $HOOK does not exist yet (RED)"
    exit 1
fi

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset NEW_COMMENT_EDIT_OK PROJ

HASH='#'
N=0
rows() {
    : "${1-}"
    while [ $# -gt 1 ]; do
        printf '%s\t%s\n' "$(printf '%s' "$1" | git hash-object --stdin)" "$2"
        shift 2
    done
}
mkrepo() {
    N=$((N + 1)); R="$T/r$N"
    mkdir -p "$R/scripts/lint" "$R/scripts/lib" "$R/src"
    cp "$LINT/../lib/staged-net-diff.sh" "$R/scripts/lib/"
    cp "$LINT/check-new-comments.sh" "$LINT/comment-count.awk" "$LINT/ticket-refs.awk" "$LINT/ticket-ref-allow.tsv" "$R/scripts/lint/"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@example.invalid
    git -C "$R" config user.name t
    printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s first old note\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
    i=0
    while [ "$i" -lt 30 ]; do i=$((i + 1)); printf 'echo line%s\n' "$i" >> "$R/src/a.sh"; done
    rows src/a.sh 2 > "$R/$BL"
    git -C "$R" add -A
    git -C "$R" commit -q -m base
}

P="$T/payload.json"
ERRF="$T/err"
edit() { jq -nc --arg f "$1" --arg o "$2" --arg n "$3" --arg c "$R" '{tool_name:"Edit",cwd:$c,tool_input:{file_path:$f,old_string:$o,new_string:$n}}' > "$P"; }
write() { jq -nc --arg f "$1" --arg b "$2" --arg c "$R" '{tool_name:"Write",cwd:$c,tool_input:{file_path:$f,content:$b}}' > "$P"; }
multi() { jq -nc --arg f "$1" --arg o1 "$2" --arg n1 "$3" --arg o2 "$4" --arg n2 "$5" --arg c "$R" '{tool_name:"MultiEdit",cwd:$c,tool_input:{file_path:$f,edits:[{old_string:$o1,new_string:$n1},{old_string:$o2,new_string:$n2}]}}' > "$P"; }
run() {
    OUT="$(CLAUDE_PROJECT_DIR="${PROJ:-$R}" bash "$HOOK" < "$P" 2> "$ERRF")"; RC=$?
    ERR="$(cat "$ERRF")"
}
has() { case "$ERR" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
want() {
    if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 -> rc=$RC, wanted $2: $ERR"; fi
}
denied() {
    if [ "$RC" -eq 2 ] && has "new-comment-edit:" && has "$2" && case "$OUT" in *'"permissionDecision":"deny"'*) true ;; *) false ;; esac; then pass "$1"; else fail "$1 -> rc=$RC: $ERR / $OUT"; fi
}
quiet() {
    if [ "$RC" -eq 0 ] && [ -z "$ERR" ] && [ -z "$OUT" ]; then pass "$1"; else fail "$1 -> rc=$RC: $ERR / $OUT"; fi
}

echo "== 1. the deny rows =="
mkrepo
edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
run; denied "an Edit adding one comment line to a file at its base count is denied" "src/a.sh: 3 comment lines outside the keep list, the base's version of the file holds 2"
if has "To move a comment, delete it first" && has "commit message" && has "NEW_COMMENT_EDIT_OK=1"; then pass "the deny carries the move line, the commit-message route and the bypass"; else fail "deny text: $ERR"; fi
mkrepo
write "$R/src/new.sh" "echo x
$HASH one
"
run; denied "a Write of a new code file with one non-header comment is denied" "src/new.sh: 1 comment lines"
mkrepo
write "$R/brand/new/dir/x.sh" "echo x
$HASH one
"
run; denied "a Write into a directory that does not exist yet is denied" "brand/new/dir/x.sh: 1 comment lines"
mkrepo
multi "$R/src/a.sh" "set -u" "set -u
echo a" "echo line1" "echo line1
$HASH third note"
run; denied "a MultiEdit whose second edit adds the comment is denied" "src/a.sh: 3 comment lines"
mkrepo
ln -s "$R/src" "$T/linkdir$N"
write "$T/linkdir$N/new.sh" "echo x
$HASH one
"
run; denied "a path through a symlinked directory is judged by its physical path" "src/new.sh: 1 comment lines"

echo "== 1b. every spelling of a path gets the plain spelling's verdict =="
mkdir -p "$T/scratch"
spelled() {
    local label=$1 want_deny=$2 body=$3 form forms nform=0
    mkrepo
    forms=$(path_forms "$R/src/new.sh" "$T/scratch")
    while read -r form; do
        [ -n "$form" ] || continue
        nform=$((nform + 1))
        write "$form" "$body"
        run
        if [ "$want_deny" = deny ]; then denied "$label: $form" "src/new.sh: 1 comment lines"; else quiet "$label: $form"; fi
    done <<EOF
$forms
EOF
    if [ "$nform" -ge 5 ]; then pass "$label: $nform spellings tried"; else fail "$label: only $nform spellings tried"; fi
}
spelled "a refused Write" deny "echo x
$HASH one
"
spelled "an allowed Write" allow "echo x
"

echo "== 2. the pass rows =="
mkrepo
edit "$R/src/a.sh" "$HASH first old note
" ""
run; quiet "an Edit removing a comment passes"
mkrepo
edit "$R/src/a.sh" "set -u" "set -u
echo more"
run; quiet "an Edit touching no comment passes"
mkrepo
printf '%s extra one\n%s extra two\n' "$HASH" "$HASH" >> "$R/src/a.sh"
edit "$R/src/a.sh" "set -u" "set -u
echo more"
run; quiet "a file already over its limit passes an edit that adds no comment line"
mkrepo
printf '%s extra one\n%s extra two\n' "$HASH" "$HASH" >> "$R/src/a.sh"
edit "$R/src/a.sh" "set -u" "set -u
$HASH one more"
run; denied "a file already over its limit refuses an edit that adds a comment line" "comment lines outside the keep list"
mkrepo
edit "$R/src/a.sh" "$HASH first old note
" ""
run; quiet "a move, first the delete"
node "$SIM" --out "$T/after-delete" < "$P"
cp "$T/after-delete" "$R/src/a.sh"
edit "$R/src/a.sh" "set -u" "set -u
$HASH first old note"
run; quiet "a move, then the insert, passes"
mkrepo
edit "$R/src/a.sh" "set -u" "set -u
$HASH first old note"
run; denied "a move that inserts first is denied with the move line" "To move a comment, delete it first"
mkrepo
ln -s a.sh "$R/src/ln.sh"
edit "$R/src/ln.sh" "set -u" "set -u
$HASH new note"
run; quiet "a symlinked file_path passes"
mkrepo
mkdir -p "$R/marketplace/plugins/claude-hud/dist"
write "$R/marketplace/plugins/claude-hud/dist/x.js" "f();
// upstream note
"
run; quiet "an exempt path passes"
mkrepo
write "$R/README.md" "text
$HASH heading
"
run; quiet "a path outside the code files passes"
mkrepo
edit "$R/src/a.sh" "text that is not there" "$HASH new note"
run; quiet "an unmatched old_string passes"
mkrepo
edit "$T/outside.sh" "x" "$HASH y"
run; quiet "a file outside any repository passes"
mkrepo
edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
NEW_COMMENT_EDIT_OK=1 run; quiet "NEW_COMMENT_EDIT_OK=1 passes"
PROJ="$T/elsewhere"; mkdir -p "$PROJ"; git -C "$PROJ" init -q -b main
run; quiet "a file in a repository other than the session's passes without running its gate"
unset PROJ
mkrepo
FAKE="$T/fake$N"; MARK="$T/mark$N"
mkdir -p "$FAKE/scripts/lint" "$FAKE/src"
printf 'gitdir: %s/.git\n' "$R" > "$FAKE/.git"
printf '#!/usr/bin/env bash\n: > %s\nprintf "%%s\\n" %s\nexit 1\n' "'$MARK'" "'\\.(sh)\$'" > "$FAKE/scripts/lint/check-new-comments.sh"
printf 'set -u\n' > "$FAKE/src/a.sh"
edit "$FAKE/src/a.sh" "set -u" "set -u
$HASH new note"
run
if [ "$RC" -eq 0 ] && [ ! -e "$MARK" ]; then pass "a directory whose .git file points at the session's repository never runs its gate"; else fail "gitfile directory -> rc=$RC, marker=$([ -e "$MARK" ] && echo ran || echo absent): $ERR"; fi
mkrepo
edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
OUT="$(env -u CLAUDE_PROJECT_DIR bash "$HOOK" < "$P" 2> "$ERRF")"; RC=$?; ERR="$(cat "$ERRF")"
quiet "no CLAUDE_PROJECT_DIR passes"
mkrepo
jq -nc --arg f "$R/src/a.sh" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$f}}' > "$P"
run; quiet "a tool the hook does not judge passes"
printf 'not json' > "$P"
run; quiet "unparseable input passes"

echo "== 3. a gate the hook cannot use =="
mkrepo
printf '#!/usr/bin/env bash\nexit 2\n' > "$R/scripts/lint/check-new-comments.sh"
edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
run; quiet "a gate copy without --code-re passes with no stderr"
mkrepo
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$1" in --code-re) printf "%%s\\n" %s ;; *) exit 2 ;; esac\n' "'\\.(sh)\$'" > "$R/scripts/lint/check-new-comments.sh"
edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
run
if [ "$RC" -eq 0 ] && has "new-comment-edit: cannot evaluate, the pre-commit gate still judges the commit"; then pass "exit 2 from --proposed passes with the stderr line"; else fail "--proposed exit 2 -> rc=$RC: $ERR"; fi

echo "== 4. the hook agrees with --staged =="
gate_staged() { OUTS="$(cd "$R" && bash scripts/lint/check-new-comments.sh --staged 2>&1)"; RCS=$?; }
count_of_line() { printf '%s\n' "$1" | sed -n 's/^[^ ]*: \([0-9][0-9]*\) comment lines.*$/\1/p' | head -n 1; }
limit_of_line() { printf '%s\n' "$1" | sed -n 's/^[^ ]*: [0-9][0-9]* comment lines.* \([0-9][0-9]*\)$/\1/p' | head -n 1; }
apply_staged() {
    node "$SIM" --out "$T/final" < "$P" && cp "$T/final" "$R/$1" && git -C "$R" add -A
}
agree() {
    local label="$1" file="$2" n_hook m_hook n_gate m_gate
    run
    n_hook="$(count_of_line "$ERR")"; m_hook="$(limit_of_line "$(printf '%s\n' "$ERR" | grep 'comment lines outside')")"
    apply_staged "$file" || { fail "$label: cannot stage the edit"; return; }
    gate_staged
    if [ "$EXPECT" = allow ]; then
        if [ "$RC" -eq 0 ] && [ "$RCS" -eq 0 ]; then pass "$label: an allowed edit passes both"; else fail "$label: allowed edit hook rc=$RC gate rc=$RCS: $ERR / $OUTS"; fi
    else
        n_gate="$(count_of_line "$OUTS")"; m_gate="$(limit_of_line "$(printf '%s\n' "$OUTS" | grep 'comment lines outside')")"
        if [ "$RC" -eq 2 ] && [ "$RCS" -ne 0 ] && [ -n "$n_hook" ] && [ "$n_hook" = "$n_gate" ] && [ -n "$m_hook" ] && [ "$m_hook" = "$m_gate" ]; then pass "$label: a refused edit is refused by both with n=$n_hook m=$m_hook"; else fail "$label: refused edit hook rc=$RC ($n_hook/$m_hook) gate rc=$RCS ($n_gate/$m_gate): $ERR / $OUTS"; fi
    fi
}
plain_case() {
    mkrepo
    if [ "$EXPECT" = allow ]; then edit "$R/src/a.sh" "set -u" "set -u
echo more"; else edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"; fi
    agree "plain" src/a.sh
}
rename_case() {
    mkrepo
    git -C "$R" mv src/a.sh src/b.sh
    rows src/b.sh 2 > "$R/$BL"
    git -C "$R" add -A
    if [ "$EXPECT" = allow ]; then edit "$R/src/b.sh" "set -u" "set -u
echo more"; else edit "$R/src/b.sh" "set -u" "set -u
$HASH new note"; fi
    agree "staged rename" src/b.sh
}
merge_case() {
    mkrepo
    git -C "$R" checkout -q -b other
    printf 'echo other\n' > "$R/src/o.sh"
    rows src/a.sh 2 src/o.sh 0 > "$R/$BL"
    git -C "$R" add -A
    git -C "$R" commit -q -m other
    git -C "$R" checkout -q main
    printf 'echo main\n' > "$R/src/m.sh"
    rows src/a.sh 2 src/m.sh 0 > "$R/$BL"
    git -C "$R" add -A
    git -C "$R" commit -q -m main
    git -C "$R" merge -q --no-commit other > /dev/null 2>&1
    rows src/a.sh 2 src/o.sh 0 src/m.sh 0 > "$R/$BL"
    git -C "$R" add -A
    if [ "$EXPECT" = allow ]; then edit "$R/src/a.sh" "set -u" "set -u
echo more"; else edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"; fi
    agree "merge in progress" src/a.sh
}
classifier_case() {
    mkrepo
    printf '\n' >> "$R/scripts/lint/comment-count.awk"
    git -C "$R" add -A
    if [ "$EXPECT" = allow ]; then edit "$R/src/a.sh" "set -u" "set -u
echo more"; else edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"; fi
    agree "staged comment-count.awk change" src/a.sh
}
for EXPECT in allow refuse; do
    plain_case
    rename_case
    merge_case
    classifier_case
done

echo "== 5. the hook in the chain, ahead of the write hold =="
HOLD="$HERE/check-write-hold.sh"
if [ -f "$HOLD" ] && command -v python3 >/dev/null 2>&1; then
    mkrepo
    mkdir -p "$T/home" "$T/h/u/r" "$T/xdg" "$T/cache" "$T/cfg"
    chmod 700 "$T/xdg"
    : > "$T/cache/.env"
    : > "$R/scripts/lib/rename-aliases.tsv"
    git -C "$R" add -A
    git -C "$R" commit -q -m aliases
    printf '# doc\n' > "$T/h/u/r/ACME-1-case.md"
    esc() { local s="${1//\%/%25}"; printf '%s' "${s//\//%2F}"; }
    ROW="$T/home/.himmel/state/holds/$(esc "$R")/$(esc src/a.sh)"
    chain() {
        env HOME="$T/home" HANDOVER_DIR="$T/h" XDG_RUNTIME_DIR="$T/xdg" HIMMELCTL_CACHE_DIR="$T/cache" HIMMEL_CONFIG_DIR="$T/cfg" CLAUDE_CONFIG_DIR="$T/home/.claude" CLAUDE_PROJECT_DIR="$R" \
            HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY=ACME-1 HIMMEL_HOLD_DOC="$T/h/u/r/ACME-1-case.md" HIMMEL_HOLD_LABEL="ACME-1 lbl" \
            RUN_HOOK_CHAIN_RUN_LOG="$T/run.jsonl" node "$LAUNCHER" --chain "$HOOK" "$HOLD" < "$P" > "$T/chain.out" 2> "$T/chain.err"
        RC=$?
    }
    edit "$R/src/a.sh" "set -u" "set -u
$HASH new note"
    chain
    if [ "$RC" -eq 2 ] && [ ! -e "$ROW" ]; then pass "a refused edit leaves no hold row"; else fail "refused edit through the chain -> rc=$RC, row exists: $([ -e "$ROW" ] && echo yes || echo no): $(cat "$T/chain.err")"; fi
    if [ -s "$T/run.jsonl" ] && jq -e -s 'any(.[]; any(.members[]?; (.member | endswith("block-new-comment-edit.sh")) and .outcome == "deny"))' "$T/run.jsonl" > /dev/null 2>&1; then pass "the run record holds a members[] entry for the hook with outcome deny"; else fail "run record: $(cat "$T/run.jsonl" 2>/dev/null | head -c 600)"; fi
    edit "$R/src/a.sh" "set -u" "set -u
echo more"
    chain
    if [ "$RC" -eq 0 ] && [ -e "$ROW" ]; then pass "the control, an allowed edit, leaves a hold row"; else fail "allowed edit through the chain -> rc=$RC, row exists: $([ -e "$ROW" ] && echo yes || echo no): $(cat "$T/chain.err")"; fi
else
    echo "  SKIP: chain rows need check-write-hold.sh and python3"
fi
ORDER="$(node --input-type=module -e "import { EXPECTED_SCRIPT_ORDER as o } from '$WIRER'; const a = o.indexOf('block-new-comment-edit.sh'); const b = o.indexOf('check-write-hold.sh'); console.log(a >= 0 && b > a ? 'ok' : 'bad ' + a + ' ' + b);" 2>&1)"
if [ "$ORDER" = ok ]; then pass "EXPECTED_SCRIPT_ORDER puts check-write-hold.sh after the hook"; else fail "EXPECTED_SCRIPT_ORDER: $ORDER"; fi

echo
echo "test-block-new-comment-edit: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

#!/usr/bin/env bash
# test-check-history-comments.sh — tests for scripts/lint/check-history-comments.sh.
#
# Each case feeds the gate a unified diff (--diff <file>) built with printf, so
# this file carries no history-shaped comment of its own, and every key is built
# from $H, $LU and $SA at runtime so the widened gate passes this file. Cases:
#   1-5.  one added comment per history shape (ticket, review-fix note, bot round,
#         round N, judge qid)                                   -> exit 1, path:line named
#   6.    a ceiling marker line citing a ticket                  -> exit 1
#   7.    old (context) line carrying a ticket                   -> exit 0
#   8.    a ticket in code, data or output is refused in non-test files; test files,
#         fixtures and clean output pass
#   9.    // comment in a .mjs file                              -> exit 1
#   10.   a doc heading with a key is refused; a fixtures path passes
#   11.   clean why-comment                                      -> exit 0
#   12.   --staged and --range read real git state
#   13.   the lint-job step of ci.yml, run against throwaway PR ranges, with the
#         base copies and a base without the rule list
#   14.   a .gitattributes -diff entry does not hide an added line (--staged, --range)
#   15.   --range ignores unchanged output ids
#   16.   a verbatim move (old path left as a symlink) adds no lines; an edited move is checked
#   17.   a moved file with one edited line: its old comments are not judged, the edit is
#   18.   the ship-gate and CI writers print no ticket id
#   19-20. a key in a doc heading and in a YAML comment
#   21-23. test files: the four citation shapes are refused, data passes
#   24-29. key boundaries, marker lines, history rows, other project keys, K6 rows, a swapped list
#   30.   a missing rule list or classifier -> exit 2
#   31.   --count-comments shapes
#   32.   a binary file is skipped by content
#   33-35. the one-shot tree check on a temp repo, the pre-commit entry, --root on every call
#   37-39b. a key in a pre-commit name, a hook deny message and a command description is refused, each proven live by a mutated copy of the classifier
#   39.   --range with --tip on a branch HEAD is not on
#   40.   a malformed rule row or a second key row exits 2 (never an exempt-everything row)
#   41.   a symlink replaced by a regular file is judged
#   42.   an added ceiling marker is refused in every file type and case; a fixture path
#         and a deleted line pass; the exempt mode lists whole-file rows
#
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GATE="$SELF_DIR/check-history-comments.sh"
AWKF="$SELF_DIR/ticket-refs.awk"
LIST="$SELF_DIR/ticket-ref-allow.tsv"
ONESHOT="$SELF_DIR/../one-shot/check-ticket-refs.sh"

PASS=0; FAIL=0
PT="pony""tail:"
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
push=$(awk '$1=="-" && $2=="id:" {show=($3=="comment-gates-push")} show' "$SELF_DIR/../../.pre-commit-config.yaml")
# shellcheck disable=SC2016
case "$push" in
    *'check-history-comments.sh --range "$base" --tip "$tip"'*'check-new-ticket-ids.sh --range "$base" --tip "$tip"'*"always_run: true"*"stages: [pre-push]"*) pass "history and ticket gates use the push range" ;;
    *) fail "missing pre-push comment gate" ;;
esac


T="$(mktemp -d "${TMPDIR:-/tmp}/hist-comment-gate.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

if [ ! -f "$GATE" ]; then
    echo "FAIL: $GATE does not exist yet (RED)"
    exit 1
fi

mkdiff() {
    local path="$1"; shift
    {
        printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -1,1 +1,%d @@\n' "$path" "$path" "$path" "$path" "$#"
        local l
        for l in "$@"; do
            case "$l" in
                +*|-*) printf '%s\n' "$l" ;;
                =*) printf ' %s\n' "${l#=}" ;;
            esac
        done
    } > "$T/d.diff"
}
run() { OUT="$(bash "$GATE" --diff "$T/d.diff" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

H='HIMMEL'; LU='LUNA'; SA='SALUS'; HL='himmel'; TAB="$(printf '\t')"
expect_block() {
    mkdiff "$2" '+echo ok' "$3"
    run
    if [ "$RC" -eq 1 ] && has "$2:" && has "code-comments.md"; then pass "$1 refused"; else fail "$1 -> rc=$RC: $OUT"; fi
}
expect_allow() {
    local label="$1" path="$2"; shift 2
    mkdiff "$path" "$@"
    run
    if [ "$RC" -eq 0 ]; then pass "$label allowed"; else fail "$label -> rc=$RC: $OUT"; fi
}

echo "== 1-5. history shapes =="
expect_block "ticket id"          scripts/a.sh "+# ${H}-1234 added this guard"
expect_block "CR fix"             scripts/a.sh "+    # CR fix: quote the path"
expect_block "CodeRabbit round"   scripts/a.sh "+# CodeRabbit round two asked for this"
expect_block "round N"            scripts/a.sh "+# review round 3 moved the check here"
expect_block "judge qid"          scripts/a.sh "+# verdict j0042a said keep"

echo "== 6. a ceiling marker is no exemption =="
expect_block "marker line with ticket" scripts/a.sh "+# ${PT} prefix match only, upgrade tracked in ${H}-77"

echo "== 6b. the lowercase key is refused, a version is not =="
expect_block "lowercase key in a doc" docs/x.md "+git switch fix/${HL}-9101-thing"
expect_block "lowercase key in a code comment" scripts/a.sh "+# ${HL}-42 added this"
expect_allow "version in a doc" docs/x.md "+tarball ${HL}-1.2.3.tar.gz"
expect_allow "name with no number" docs/x.md "+gpt-6-luna and ${HL}-linux"
expect_allow "run id and cache name" docs/x.md "+T1-luna-1 and TA-luna-2 and yotamleo-${HL}-97.json"
expect_allow "hash" docs/x.md "+key ${HL}-380d03577bfc6dc9"
expect_block "lowercase key in parentheses" docs/x.md "+see (${HL}-42)"
expect_block "lowercase key after a quote" docs/x.md "+say \"${HL}-42"
expect_block "lowercase key at line start" docs/x.md "+${HL}-42 begins this"

echo "== 7. unchanged old line =="
expect_allow "context line" scripts/a.sh "=# ${H}-1234 old history" '+echo new'

echo "== 8. user-facing output =="
expect_block "ticket in data" scripts/a.sh "+ticket=\"${H}-1234\""
expect_block "ticket before clean shell output" scripts/a.sh "+ticket=\"${H}-123\"; echo ready"
expect_block "ticket after clean shell output" scripts/a.sh "+echo ready; ticket=\"${H}-123\""
expect_block "ticket before clean JS output" scripts/a.ts "+const ticket = '${H}-123'; console.log('ready');"
expect_block "ticket after clean JS output" scripts/a.ts "+console.log('ready'); const ticket = '${H}-123';"
expect_block "ticket before clean Python output" scripts/a.py "+ticket = '${H}-123'; print('ready')"
expect_block "ticket after clean Python output" scripts/a.py "+print('ready'); ticket = '${H}-123'"
expect_block "ticket in separate shell and-list" scripts/a.sh "+ticket='${H}-123' && echo ready"
expect_block "ticket in separate shell or-list" scripts/a.sh "+echo ready || ticket='${H}-123'"
expect_block "shell echo output" scripts/a.sh "+echo \"see ${H}-1234 for details\""
expect_block "shell printf output" scripts/a.sh "+printf '%s\\n' '${H}-123'"
expect_block "shell die output" scripts/a.sh "+die '${H}-123 failed'"
expect_block "shell warn output" scripts/a.sh "+warn '${H}-123 failed'"
expect_block "shell say output" scripts/a.sh "+say '${H}-123 ready'"
expect_block "shell stderr echo" scripts/a.sh "+>&2 echo '${H}-123 failed'"
expect_block "shell inline output" scripts/a.sh "+[ -f a ] || echo '${H}-123 missing'"
expect_block "shell then output" scripts/a.sh "+if true; then echo '${H}-123'; fi"
expect_block "shell do output" scripts/a.sh "+for a in b; do echo '${H}-123'; done"
expect_block "shell else output" scripts/a.sh "+if false; then :; else echo '${H}-123'; fi"
expect_block "console error output" scripts/a.ts "+console.error('${H}-123 failed');"
expect_block "console log output" scripts/a.mjs "+console.log('${H}-123 ready');"
expect_block "console warn output" scripts/a.js "+console.warn('${H}-123 warning');"
expect_block "stdout write output" scripts/a.cjs "+process.stdout.write('${H}-123 ready');"
expect_block "stderr write output" scripts/a.tsx "+process.stderr.write('${H}-123 failed');"
expect_block "Python print output" scripts/a.py "+print('${H}-123 ready')"
expect_block "Python stderr output" scripts/a.py "+sys.stderr.write('${H}-123 failed')"
expect_block "output marker" scripts/a.sh "+echo '${H}-123 ready' # ${PT} fixed text only, replace when localized"
expect_block "output fixture" scripts/fixtures/a.sh "+echo '${H}-123 fixture'"
expect_allow "output test file" scripts/test-a.sh "+echo '${H}-123 test'"
expect_allow "output test directory" scripts/tests/a.py "+print('${H}-123 test')"
expect_allow "output JS test file" src/a.test.ts "+console.error('${H}-123 test');"
expect_allow "output spec file" src/a.spec.js "+console.log('${H}-123 test');"
expect_allow "output clean" scripts/a.sh '+echo ready'
expect_block "command mentioned in data" scripts/a.sh "+example=\"echo ${H}-123\""
expect_block "quoted shell delimiter" scripts/a.sh "+example=\"; echo ${H}-123\""
expect_block "quoted JS delimiter" scripts/a.ts "+const example = \"; console.log('${H}-123')\";"
expect_block "quoted Python delimiter" scripts/a.py "+example = \"; print('${H}-123')\""
expect_allow "Python test filename" scripts/test_a.py "+print('${H}-123 fixture')"
expect_block "console mentioned in data" scripts/a.ts "+const example = \"console.error('${H}-123')\";"
expect_block "no invented history-ok exemption" docs/a.md "+echo '${H}-123' # history-ok: example"
expect_block "history-ok is not an exemption" scripts/a.sh "+echo '${H}-123' # history-ok: debug only"
mkdiff scripts/a.sh '+echo clean' "+echo '${H}-123 failed'"
run
if [ "$RC" -eq 1 ] && has "scripts/a.sh:2: ticket id:" && has "echo '${H}-123 failed'"; then pass "output reports path, line and text"; else fail "output diagnostic -> rc=$RC: $OUT"; fi

echo "== 9. // comment =="
expect_block "js comment" scripts/a.mjs "+// ${H}-5 workaround"

echo "== 10. doc heading refused, fixtures path refused =="
expect_block "markdown" docs/x.md "+# ${H}-1 heading"
expect_block "fixture"  scripts/fixtures/a.sh "+# ${H}-1 fixture comment"

echo "== 11. clean why-comment =="
expect_allow "why comment" scripts/a.sh '+# macOS bash 3.2 has no mapfile, so read the list in a loop'

echo "== 12. real git state =="
R="$T/repo"; mkdir -p "$R/scripts"; git -C "$R" init -q
git -C "$R" config user.email t@t; git -C "$R" config user.name t
printf '# %s-1 old history\necho a\n' "$H" > "$R/scripts/a.sh"
git -C "$R" add -A; git -C "$R" commit -q -m base
base="$(git -C "$R" rev-parse HEAD)"
printf '# %s-1 old history\necho a\n# why: tool X drops the last newline\n' "$H" > "$R/scripts/a.sh"
git -C "$R" add -A
OUT="$(cd "$R" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--staged: old history line + clean addition -> 0"; else fail "--staged clean -> rc=$RC: $OUT"; fi
printf '# %s-1 old history\necho a\n# CR fix: added\n' "$H" > "$R/scripts/a.sh"
git -C "$R" add -A; git -C "$R" commit -q -m two
OUT="$(cd "$R" && bash "$GATE" --range "$base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:3"; then pass "--range names scripts/a.sh:3"; else fail "--range -> rc=$RC: $OUT"; fi
git -C "$R" rev-parse HEAD > "$R/.git/MERGE_HEAD"
printf '# %s-1 old history\necho a\n# CR fix: added\n# why: clean line from our side\n' "$H" > "$R/scripts/a.sh"
git -C "$R" add -A
OUT="$(cd "$R" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--staged in a merge: a history line already in MERGE_HEAD is not new"; else fail "merge merged-in line -> rc=$RC: $OUT"; fi
printf '# %s-1 old history\necho a\n# CR fix: added\n# round 2 of ours\n' "$H" > "$R/scripts/a.sh"
git -C "$R" add -A
OUT="$(cd "$R" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:4"; then pass "--staged in a merge: a history line our side adds is still blocked"; else fail "merge own line -> rc=$RC: $OUT"; fi
printf '\n++ /dev/null\n%s-%s\n' "$H" 123 > "$R/evil.txt"
git -C "$R" add evil.txt
OUT="$(cd "$R" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" = 1 ] && has 'evil.txt:3:'; then pass "header-like content keeps its path"; else fail "header-like content hid a key: $OUT"; fi

echo "== 13. ci.yml lint step (extracted from the real workflow) =="
CI_YML="$SELF_DIR/../../.github/workflows/ci.yml"
STEP="$T/step.sh"
awk '
    /^  [a-z][a-z0-9-]*:/ { injob = ($1 == "lint:") }
    injob && /^      - name: history-comment gate/ { instep = 1; next }
    instep && /^        run: \|/ { inrun = 1; next }
    inrun && /^          / { sub(/^          /, ""); print; next }
    inrun { exit }
' "$CI_YML" > "$STEP"
if [ -s "$STEP" ]; then pass "lint job has a history-comment gate step"; else fail "no history-comment gate step in the lint job of ci.yml"; fi
S="$T/ci"; mkdir -p "$S/scripts/lint" "$S/tmp"; git -C "$S" init -q
git -C "$S" config user.email t@t; git -C "$S" config user.name t
cp "$GATE" "$AWKF" "$LIST" "$S/scripts/lint/"
printf 'echo a\n' > "$S/scripts/a.sh"
git -C "$S" add -A; git -C "$S" commit -q -m base
pr_base="$(git -C "$S" rev-parse HEAD)"
printf 'echo a\n# %s-1234 added this guard\n' "$H" > "$S/scripts/a.sh"
git -C "$S" add -A; git -C "$S" commit -q -m ticket
step() { OUT="$(cd "$S" && BASE_SHA="$1" RUNNER_TEMP="$S/tmp" bash "$STEP" 2>&1)"; RC=$?; }
step "$pr_base"
if [ "$RC" -eq 1 ] && has "scripts/a.sh:2"; then pass "step: PR range adding a ticket comment fails"; else fail "step ticket -> rc=$RC: $OUT"; fi
step ""
if [ "$RC" -ne 0 ]; then pass "step: missing base sha fails closed"; else fail "step empty base -> rc=$RC: $OUT"; fi
step "0000000000000000000000000000000000000000"
if [ "$RC" -ne 0 ]; then pass "step: unreachable base sha fails closed"; else fail "step bad base -> rc=$RC: $OUT"; fi
printf 'echo a\n# %s prefix only, upgrade tracked in %s-77\n' "$PT" "$H" > "$S/scripts/a.sh"
git -C "$S" add -A; git -C "$S" commit -q -m marker
step "$pr_base"
if [ "$RC" -eq 1 ] && has "scripts/a.sh:2"; then pass "step: marker line citing a ticket is refused"; else fail "step marker -> rc=$RC: $OUT"; fi
B="$T/boot"; mkdir -p "$B/scripts/lint" "$B/tmp"; git -C "$B" init -q
git -C "$B" config user.email t@t; git -C "$B" config user.name t
cp "$GATE" "$AWKF" "$B/scripts/lint/"
printf 'echo a\n' > "$B/scripts/a.sh"
git -C "$B" add -A; git -C "$B" commit -q -m base
boot_base="$(git -C "$B" rev-parse HEAD)"
printf 'echo a\necho b\n' > "$B/scripts/a.sh"
git -C "$B" add -A; git -C "$B" commit -q -m clean
bstep() { OUT="$(cd "$B" && BASE_SHA="$1" RUNNER_TEMP="$B/tmp" bash "$STEP" 2>&1)"; RC=$?; }
bstep "$boot_base"
if [ "$RC" -ne 0 ] && has "ticket-ref-allow.tsv absent"; then pass "step: a base without the rule list is a red job, even for a clean PR"; else fail "step no-rule-list clean -> rc=$RC: $OUT"; fi
printf 'echo a\necho b\n# %s-1234 added this guard\n' "$H" > "$B/scripts/a.sh"
git -C "$B" add -A; git -C "$B" commit -q -m ticket
bstep "$boot_base"
if [ "$RC" -ne 0 ] && has "ticket-ref-allow.tsv absent"; then pass "step: a base without the rule list is a red job for a ticket comment too"; else fail "step no-rule-list ticket -> rc=$RC: $OUT"; fi
P="$T/widen"; mkdir -p "$P/scripts/lint" "$P/docs" "$P/tmp"; git -C "$P" init -q
git -C "$P" config user.email t@t; git -C "$P" config user.name t
cp "$GATE" "$AWKF" "$LIST" "$P/scripts/lint/"
printf 'x\n' > "$P/docs/z.md"
printf 'tmp/\n' > "$P/.gitignore"
git -C "$P" add -A; git -C "$P" commit -q -m base
widen_base="$(git -C "$P" rev-parse HEAD)"
printf 'K2%s^docs/z\\.md$%s%sthe PR allows itself\n' "$TAB" "$TAB" "$TAB" >> "$P/scripts/lint/ticket-ref-allow.tsv"
printf 'x\nsee %s-5\n' "$H" > "$P/docs/z.md"
git -C "$P" add -A; git -C "$P" commit -q -m widen
OUT="$(cd "$P" && BASE_SHA="$widen_base" RUNNER_TEMP="$P/tmp" bash "$STEP" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "docs/z.md:2"; then pass "step: a PR that adds a rule row and a line it would allow is still refused (base list)"; else fail "step widen -> rc=$RC: $OUT"; fi
printf 'x\n' > "$P/docs/z.md"
git -C "$P" add -A; git -C "$P" commit -q -m clean
OUT="$(cd "$P" && BASE_SHA="$widen_base" RUNNER_TEMP="$P/tmp" bash "$STEP" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "step: the same range without the key line passes"; else fail "step widen clean -> rc=$RC: $OUT"; fi

echo "== 14. .gitattributes -diff cannot hide added lines =="
A="$T/attr"; mkdir -p "$A/scripts"; git -C "$A" init -q
git -C "$A" config user.email t@t; git -C "$A" config user.name t
printf '*.sh -diff\n' > "$A/.gitattributes"
printf 'echo a\n' > "$A/scripts/a.sh"
git -C "$A" add -A; git -C "$A" commit -q -m base
attr_base="$(git -C "$A" rev-parse HEAD)"
printf 'echo a\n# %s-1234 added this guard\n' "$H" > "$A/scripts/a.sh"
git -C "$A" add -A
OUT="$(cd "$A" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:2"; then pass "--staged: -diff attribute does not hide the line"; else fail "--staged -diff -> rc=$RC: $OUT"; fi
git -C "$A" commit -q -m ticket
OUT="$(cd "$A" && bash "$GATE" --range "$attr_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:2"; then pass "--range: -diff attribute does not hide the line"; else fail "--range -diff -> rc=$RC: $OUT"; fi

echo "== 15. --range ignores unchanged output ids =="
O="$T/output"; mkdir -p "$O/scripts"; git -C "$O" init -q
git -C "$O" config user.email t@t; git -C "$O" config user.name t
printf 'echo "%s-123 old output"\n' "$H" > "$O/scripts/a.sh"
git -C "$O" add -A; git -C "$O" commit -q -m base
output_base="$(git -C "$O" rev-parse HEAD)"
printf 'echo ready\n' >> "$O/scripts/a.sh"
git -C "$O" add -A; git -C "$O" commit -q -m clean
OUT="$(cd "$O" && bash "$GATE" --range "$output_base" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--range: unchanged output id is not new"; else fail "unchanged output -> rc=$RC: $OUT"; fi
printf 'echo "%s-456 new output"\n' "$H" >> "$O/scripts/a.sh"
git -C "$O" add -A
OUT="$(cd "$O" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:3"; then pass "--staged: new output id refused"; else fail "staged output -> rc=$RC: $OUT"; fi
git -C "$O" commit -q -m output
OUT="$(cd "$O" && bash "$GATE" --range "$output_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/a.sh:3"; then pass "--range: new output id refused"; else fail "range output -> rc=$RC: $OUT"; fi

echo "== 16. a verbatim move adds no lines =="
M="$T/move"; mkdir -p "$M/scripts/old"; git -C "$M" init -q
git -C "$M" config user.email t@t; git -C "$M" config user.name t
printf 'echo a\n# %s-9 old history\n' "$H" > "$M/scripts/old/a.sh"
git -C "$M" add -A; git -C "$M" commit -q -m base
move_base="$(git -C "$M" rev-parse HEAD)"
git -C "$M" mv scripts/old scripts/new
ln -s new "$M/scripts/old"
git -C "$M" add -A
OUT="$(cd "$M" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--staged: moved dir with a symlink at the old path -> 0"; else fail "staged move -> rc=$RC: $OUT"; fi
git -C "$M" commit -q -m move
OUT="$(cd "$M" && bash "$GATE" --range "$move_base" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--range: moved dir with a symlink at the old path -> 0"; else fail "range move -> rc=$RC: $OUT"; fi
printf 'echo a\n# %s-9 old history\n# round 2 note\n' "$H" > "$M/scripts/new/a.sh"
git -C "$M" add -A; git -C "$M" commit -q -m edit
OUT="$(cd "$M" && bash "$GATE" --range "$move_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/new/a.sh"; then pass "--range: a move that also edits the file is still checked"; else fail "range move+edit -> rc=$RC: $OUT"; fi

echo "== 17. a moved file with one edited line judges only the edit =="
E="$T/moveedit"; mkdir -p "$E/scripts/old"; git -C "$E" init -q
git -C "$E" config user.email t@t; git -C "$E" config user.name t
printf 'echo a\n# %s-9 old history\necho c\necho d\necho e\necho f\n' "$H" > "$E/scripts/old/a.sh"
git -C "$E" add -A; git -C "$E" commit -q -m base || exit 1
edit_base="$(git -C "$E" rev-parse HEAD)"
git -C "$E" mv scripts/old scripts/new || exit 1
printf 'echo b\n# %s-9 old history\necho c\necho d\necho e\necho f\n' "$H" > "$E/scripts/new/a.sh"
git -C "$E" add -A; git -C "$E" commit -q -m move-edit || exit 1
OUT="$(cd "$E" && bash "$GATE" --range "$edit_base" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--range: moved file's old ticket comment is not judged"; else fail "moved+edited old comment -> rc=$RC: $OUT"; fi
printf 'echo b\n# %s-9 old history\necho c\necho d\necho e\n# %s-10 added this guard\n' "$H" "$H" > "$E/scripts/new/a.sh"
git -C "$E" add -A; git -C "$E" commit -q -m add-ticket || exit 1
OUT="$(cd "$E" && bash "$GATE" --range "$edit_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "scripts/new/a.sh:6" && ! has "scripts/new/a.sh:2"; then pass "--range: the edited line adding a ticket comment is flagged alone"; else fail "moved+edited new comment -> rc=$RC: $OUT"; fi

echo "== 18. the ship-gate and CI writers print no ticket id =="
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"
for f in scripts/check-ci.sh scripts/ci/run-shell-tests.sh scripts/lib/go-gate.sh \
         scripts/handover/merge-on-green.sh scripts/handover/chief-kit/go.sh \
         scripts/handover/chief-kit/write-verdict.sh; do
    RAW="$(grep -n -E "(echo|printf|die|warn).*${H}-[0-9]+" "$REPO_ROOT/$f")"; GRC=$?
    OUT="$(printf '%s\n' "$RAW" | grep -v '^$')"
    if [ "$GRC" -gt 1 ]; then fail "$f: grep could not read it (rc=$GRC)"
    elif [ -z "$OUT" ]; then pass "$f: no output line carries a ticket id"; else fail "$f: $(printf '%s' "$OUT" | cut -c1-120 | head -3)"; fi
done
HELP="$(bash "$REPO_ROOT/scripts/check-ci.sh" --help 2>&1)"; HRC=$?
OUT="$(printf '%s\n' "$HELP" | grep -n -E "${H}-[0-9]+" | cut -c1-100)"
if [ "$HRC" -ne 0 ] || ! grep -q 'exit codes' <<< "$HELP"; then fail "check-ci.sh --help: rc=$HRC, usage text not printed"
elif [ -z "$OUT" ]; then pass "check-ci.sh --help prints no ticket id"; else fail "check-ci.sh --help: $(printf '%s' "$OUT" | head -3)"; fi

echo "== 19-20. a key in a doc heading and in a YAML comment =="
expect_block "markdown heading" docs/x.md "+### Foo (${H}-1234)"
expect_block "yaml comment" x.yaml "+# ${H}-1234"

echo "== 21-23. test files: four citation shapes refused, data passes =="
TF=scripts/test-a.sh
expect_block "G1 row name" "$TF" "+check 'x works (${H}-1234)' true"
expect_block "G1 two keys" "$TF" "+check \"x works (${H}-1, ${H}-2)\" true"
expect_block "G2 SKIP" "$TF" "+echo \"  SKIP ${H}-1234\""
expect_block "G2 FAIL" "$TF" "+echo \"FAIL ${H}-1234 x\""
expect_block "G3 message prefix" "$TF" "+fail \"${H}-1234: x\""
expect_block "G4 trailing comment" "$TF" "+run x  # ${H}-1234"
expect_block "G4 trailing slash comment" src/a.test.ts "+run(x); // ${H}-1234"
expect_block "whole-line comment in a test" "$TF" "+# ${H}-1234 why"
expect_allow "quoted # is data" "$TF" "+printf '# ${H}-2 — x\\n'"
expect_allow "data row" "$TF" "+mk ${H}-28 Task \"To Do\""
expect_allow "key built at runtime" "$TF" "+echo \"\$H-5 ok\""
expect_allow "test/ directory data" scripts/himmelctl/test/_hermetic-home.sh "+mk ${H}-1"

echo "== 24-26. key boundaries, marker lines, history rows =="
expect_allow "key glued to a word" docs/x.md "+foo${H}-1"
expect_block "key in parentheses" docs/x.md "+see (${H}-1)"
expect_block "key at line end" docs/x.md "+ends with ${H}-1"
expect_block "marker line carries a key" scripts/a.sh "+# ${PT} x, upgrade when ${H}-1234 lands"
expect_block "release history" docs/release/v1.md "+- shipped ${H}-1"
expect_block "fixture markdown" fixtures/x.md "+${H}-1 input"

echo "== 27-28. a row's file and shape; other project keys =="
KB=scripts/handover/chief-kit/known-checker-bugs.tsv
expect_block "data row" "$KB" "+${H}-7980${TAB}UNOWNED${TAB}${H}-7848${TAB}2026-10-28T22:31:00Z"
expect_block "same file, another line" "$KB" "+# note about ${H}-7980"
FL=scripts/lib/flags.tsv
expect_block "flag row ticket columns" "$FL" "+demo_flag${TAB}on${TAB}feature${TAB}${H}-1${TAB}${H}-1${TAB}2026-11-28${TAB}text"
expect_block "same flags file, a comment" "$FL" "+# see ${H}-1"
LW=scripts/ci/live-write-exempt.txt
expect_block "live-write exempt line with a ticket column" "$LW" "+*/scripts/x/test-y.sh ${H}-1 quarantined"
expect_block "same exempt file, a comment" "$LW" "+# see ${H}-1"
expect_block "LUNA key in a doc" docs/x.md "+see ${LU}-12"
expect_block "SALUS key in a doc" docs/x.md "+see ${SA}-3"

echo "== 29. the key pattern comes from the rule list =="
W="$T/swap"; mkdir -p "$W/scripts/lint"
cp "$GATE" "$AWKF" "$W/scripts/lint/"
awk -F'\t' 'BEGIN { OFS = "\t" } $1 == "key" { $3 = "ZZZ-[0-9]+" } { print }' "$LIST" > "$W/scripts/lint/ticket-ref-allow.tsv"
SWAPGATE="$W/scripts/lint/check-history-comments.sh"
swap() {
    mkdiff "$3" "$4"
    OUT="$(bash "$SWAPGATE" --diff "$T/d.diff" 2>&1)"; RC=$?
    if [ "$RC" -eq "$2" ]; then pass "swapped list: $1"; else fail "swapped list $1 -> rc=$RC: $OUT"; fi
}
swap "ZZZ in a code comment is refused" 1 scripts/a.sh "+# ZZZ-1 x"
swap "ZZZ in an output call is refused" 1 scripts/a.sh "+echo 'ZZZ-1 x'"
swap "ZZZ in a doc line is refused" 1 docs/x.md "+see ZZZ-1"
swap "ZZZ in a G1 test row is refused" 1 "$TF" "+check 'x (ZZZ-1)' true"
swap "HIMMEL in a code comment passes" 0 scripts/a.sh "+# ${H}-1 x"
swap "HIMMEL in an output call passes" 0 scripts/a.sh "+echo '${H}-1 x'"
swap "HIMMEL in a doc line passes" 0 docs/x.md "+see ${H}-1"
swap "HIMMEL in a G1 test row passes" 0 "$TF" "+check 'x (${H}-1)' true"

echo "== 30. a missing rule list or classifier cannot evaluate =="
M2="$T/miss"; mkdir -p "$M2/scripts/lint"; git -C "$M2" init -q
git -C "$M2" config user.email t@t; git -C "$M2" config user.name t
printf 'echo a\n' > "$M2/scripts/a.sh"
git -C "$M2" add -A; git -C "$M2" commit -q -m base
miss_base="$(git -C "$M2" rev-parse HEAD)"
printf 'echo a\necho b\n' > "$M2/scripts/a.sh"
git -C "$M2" add -A
cp "$GATE" "$AWKF" "$M2/scripts/lint/"
MG="$M2/scripts/lint/check-history-comments.sh"
OUT="$(cd "$M2" && bash "$MG" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "no rule list: --staged exits 2"; else fail "no rule list --staged -> rc=$RC: $OUT"; fi
OUT="$(cd "$M2" && bash "$MG" --range "$miss_base" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "no rule list: --range exits 2"; else fail "no rule list --range -> rc=$RC: $OUT"; fi
rm -f "$M2/scripts/lint/ticket-refs.awk"; cp "$LIST" "$M2/scripts/lint/"
OUT="$(cd "$M2" && bash "$MG" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "no classifier: --staged exits 2"; else fail "no classifier --staged -> rc=$RC: $OUT"; fi
OUT="$(cd "$M2" && bash "$MG" --range "$miss_base" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "no classifier: --range exits 2"; else fail "no classifier --range -> rc=$RC: $OUT"; fi

echo "== 31. --count-comments =="
count() {
    local label="$1" want="$2" path="$3"; shift 3
    mkdiff "$path" "$@"
    OUT="$(bash "$GATE" --diff "$T/d.diff" --count-comments 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ]; then pass "count: $label -> $want"; else fail "count $label -> rc=$RC out=$OUT (want $want)"; fi
}
count "two # lines and one code line" 2 scripts/a.sh '+# a' '+x=1' '+# b'
count "three-line JSDoc" 3 src/a.ts '+/**' '+ * doc' '+ */'
count "block without leading stars" 3 src/a.ts '+/* start' '+inner' '+end */'
count "docstring opener alone" 1 src/a.py '+"""doc text'
count "docstring with inner and closing lines" 3 src/a.py '+    """Doc.' '+    inner' '+    """'
count "quote-aware trailing comment" 1 scripts/a.sh '+x=1  # why'
count "# inside a quote" 0 scripts/a.sh "+printf '# x'"
count "markdown heading" 0 docs/x.md '+## heading'

echo "== 32. a binary file is skipped by content =="
BN="$T/bin"; mkdir -p "$BN/assets" "$BN/docs"; git -C "$BN" init -q
git -C "$BN" config user.email t@t; git -C "$BN" config user.name t
printf 'x\n' > "$BN/docs/t.md"; git -C "$BN" add -A; git -C "$BN" commit -q -m base
printf '\211PNG\r\n\032\n\000\000 %s-1234 \000' "$H" > "$BN/assets/a.png"
git -C "$BN" add -A
OUT="$(cd "$BN" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "--staged: a PNG whose bytes carry a key is skipped"; else fail "staged binary -> rc=$RC: $OUT"; fi
printf 'x\nsee %s-1234\n' "$H" > "$BN/docs/t.md"; git -C "$BN" add -A
OUT="$(cd "$BN" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "docs/t.md:2" && ! has "assets/a.png"; then pass "--staged: the text file beside the PNG is still refused"; else fail "staged text beside binary -> rc=$RC: $OUT"; fi

echo "== 33. the one-shot on a temp repo =="
OS="$T/oneshot"; mkdir -p "$OS/docs/release"; git -C "$OS" init -q
git -C "$OS" config user.email t@t; git -C "$OS" config user.name t
printf 'see %s-5\n' "$H" > "$OS/docs/a.md"; printf 'clean\n' > "$OS/docs/clean.md"
printf 'shipped %s-6\n' "$H" > "$OS/docs/release/v1.md"
git -C "$OS" add -A; git -C "$OS" commit -q -m base
OUT="$(bash "$ONESHOT" --root "$OS" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "HIT docs/a.md:1" && has "HIT docs/release/v1.md:1"; then pass "one-shot: a tracked key is a HIT, a release doc too"; else fail "one-shot -> rc=$RC: $OUT"; fi
printf 'docs/clean.md\n' > "$T/paths.txt"
OUT="$(bash "$ONESHOT" --root "$OS" --paths "$T/paths.txt" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "one-shot: --paths excluding the file exits 0"; else fail "one-shot --paths -> rc=$RC: $OUT"; fi
OUT="$(bash "$ONESHOT" --root "$OS" --bogus 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "one-shot: a bad flag exits 2"; else fail "one-shot bad flag -> rc=$RC: $OUT"; fi

echo "== 34. pre-commit entry sees every file =="
PC="$SELF_DIR/../../.pre-commit-config.yaml"
ENTRY="$(awk '/^      - id: /{ inb = ($3 == "no-history-comments") } inb' "$PC")"
if [ -n "$ENTRY" ] \
   && ! grep -q '^ *files:' <<< "$ENTRY" \
   && ! grep -q '^ *types:' <<< "$ENTRY" \
   && grep -q '^ *pass_filenames: false' <<< "$ENTRY"; then
    pass "no-history-comments has no files: or types: filter and pass_filenames: false"
else
    fail "no-history-comments entry: $ENTRY"
fi

echo "== 35. every one-shot call in this file carries --root =="
SELF_FILE="${BASH_SOURCE[0]:-$0}"
# shellcheck disable=SC2016
CALLS="$(grep -c 'bash "\$ONESHOT"' "$SELF_FILE")"
# shellcheck disable=SC2016
BADCALL="$(grep -n 'bash "\$ONESHOT"' "$SELF_FILE" | grep -v -e '--root')"
if [ "$CALLS" -ge 1 ] && [ -z "$BADCALL" ]; then pass "$CALLS one-shot calls, all with --root"; else fail "one-shot calls without --root: $BADCALL"; fi

echo "== 36. non-key refusals stay on code and YAML files =="
expect_allow "round word in a doc" docs/x.md "+## Review round 2"
expect_block "CR fix note in YAML" x.yaml "+# CR fix: y"
expect_block "round note in code" scripts/a.sh "+# round 2"

echo "== 37-39b. the surfaces the retired user-strings hook scanned =="
expect_block "37 a key in a pre-commit name value" .pre-commit-config.yaml "+        name: guard that stops ${H}-1 from landing"
expect_block "38 a key in a hook deny message" scripts/hooks/x.sh "+    echo \"refused, see ${H}-1\" >&2"
expect_block "39b a key on a command description line" .claude/commands/x.md "+description: runs the ${H}-1 flow"
live() {
    local d="$T/live-$$-$RANDOM"
    mkdir -p "$d"
    cp "$GATE" "$LIST" "$d/"
    sed "$2" "$AWKF" > "$d/ticket-refs.awk"
    mkdiff "$3" "$4"
    OUT="$(bash "$d/check-history-comments.sh" --diff "$T/d.diff" 2>&1)"; RC=$?
    if [ "$RC" -eq "$5" ]; then pass "liveness: $1"; else fail "liveness $1 -> rc=$RC (want $5): $OUT"; fi
}
KEYCODE='s/if (!is_test(p)) return 1/if (!is_test(p)) return is_code(p)/'
KEYNONE='s/if (!is_test(p)) return 1/if (!is_test(p)) return 0/'
live "37 passes when the key refusal covers only code files" "$KEYCODE" .pre-commit-config.yaml "+        name: guard that stops ${H}-1 from landing" 0
live "39b passes when the key refusal covers only code files" "$KEYCODE" .claude/commands/x.md "+description: runs the ${H}-1 flow" 0
live "38 passes when the key refusal is removed" "$KEYNONE" scripts/hooks/x.sh "+    echo \"refused, see ${H}-1\" >&2" 0
live "38 is still refused when the refusal covers code files" "$KEYCODE" scripts/hooks/x.sh "+    echo \"refused, see ${H}-1\" >&2" 1

echo "== 39. --range --tip with HEAD on another branch =="
TP="$T/tip"; mkdir -p "$TP/scripts"; git -C "$TP" init -q
git -C "$TP" config user.email t@t; git -C "$TP" config user.name t
printf 'echo a\n' > "$TP/scripts/a.sh"
git -C "$TP" add -A; git -C "$TP" commit -q -m base
tip_base="$(git -C "$TP" rev-parse HEAD)"
git -C "$TP" checkout -q -b b
printf 'echo a\n# why: tool X drops the last newline\n' > "$TP/scripts/a.sh"
git -C "$TP" add -A; git -C "$TP" commit -q -m comment
git -C "$TP" checkout -q -
OUT="$(cd "$TP" && bash "$GATE" --range "$tip_base" --tip b --count-comments 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = "1" ]; then pass "--tip b counts the comment added on b"; else fail "--tip count -> rc=$RC out=$OUT"; fi
OUT="$(cd "$TP" && bash "$GATE" --range "$tip_base" --count-comments 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = "0" ]; then pass "default tip is HEAD, which has no new comment"; else fail "default tip count -> rc=$RC out=$OUT"; fi

echo "== 40. a malformed rule row cannot turn the gate off =="
MR="$T/malformed"; mkdir -p "$MR/scripts/lint"
cp "$GATE" "$AWKF" "$MR/scripts/lint/"
mkdiff docs/x.md "+see ${H}-1"
MRG="$MR/scripts/lint/check-history-comments.sh"
cp "$LIST" "$MR/scripts/lint/ticket-ref-allow.tsv"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ]; then pass "control: the real list refuses a doc key"; else fail "control -> rc=$RC: $OUT"; fi
{ cat "$LIST"; printf 'K7 docs/ whole file by spaces\n'; } > "$MR/scripts/lint/ticket-ref-allow.tsv"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "a space-separated row exits 2"; else fail "space-separated row -> rc=$RC: $OUT"; fi
{ cat "$LIST"; printf 'K9\tdocs/\t\tunknown kind\n'; } > "$MR/scripts/lint/ticket-ref-allow.tsv"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "an unknown kind exits 2"; else fail "unknown kind -> rc=$RC: $OUT"; fi
{ cat "$LIST"; printf 'K1\t\t\tempty path\n'; } > "$MR/scripts/lint/ticket-ref-allow.tsv"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "a row with an empty path exits 2"; else fail "empty path row -> rc=$RC: $OUT"; fi
{ cat "$LIST"; printf 'key\t\tZZZ-[0-9]+\tsecond key row\n'; } > "$MR/scripts/lint/ticket-ref-allow.tsv"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "a second key row exits 2"; else fail "second key row -> rc=$RC: $OUT"; fi

echo "== 41. a symlink replaced by a regular file is judged =="
SL="$T/symlink"; mkdir -p "$SL/scripts"; git -C "$SL" init -q
git -C "$SL" config user.email t@t; git -C "$SL" config user.name t
printf 'echo a\n' > "$SL/scripts/real.sh"
ln -s real.sh "$SL/scripts/a.sh"
git -C "$SL" add -A; git -C "$SL" commit -q -m base
sl_base="$(git -C "$SL" rev-parse HEAD)"
rm "$SL/scripts/a.sh"
printf 'echo a\n# why: %s-1 x\n' "$H" > "$SL/scripts/a.sh"
git -C "$SL" add -A; git -C "$SL" commit -q -m typechange
OUT="$(cd "$SL" && bash "$GATE" --range "$sl_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ]; then pass "a key in a file that replaced a symlink is refused"; else fail "symlink replaced -> rc=$RC: $OUT"; fi

echo "== 42. an added ceiling marker is refused =="
PT="pony""tail:"; PTU="PONY""TAIL:"; PTM="Pony""Tail:"
expect_marker() {
    mkdiff "$2" '+echo ok' "$3"
    run
    if [ "$RC" -eq 1 ] && has "$2:2: ${PT%:} marker:" && has "ceiling-add.sh" && has "code-comments.md"; then
        pass "$1 refused"
    else fail "$1 -> rc=$RC: $OUT"; fi
}
expect_marker "marker in a code comment" scripts/a.sh "+# $PT prefix match only, upgrade if it matters"
expect_marker "marker in a trailing comment" scripts/a.sh "+echo x  # $PT fixed text only"
expect_marker "marker in a test file" scripts/test-a.sh "+# $PT x, y"
expect_marker "marker in Markdown" docs/x.md "+- $PT x, y"
expect_marker "marker in YAML" x.yaml "+  # $PT x, y"
expect_marker "marker in a Python docstring line" scripts/a.py "+    $PT x, y"
expect_marker "marker in a JSDoc line" scripts/a.ts "+ * $PT x, y"
expect_marker "marker in a JSON string" x.json "+  \"note\": \"$PT x, y\""
expect_marker "marker in upper case" scripts/a.sh "+# $PTU x, y"
expect_marker "marker in mixed case" scripts/a.sh "+# $PTM x, y"
expect_allow "a marker under a fixture path" scripts/fixtures/a.sh "+# $PT x, y"
expect_allow "a marker under testdata" scripts/cr/testdata/x.diff "+# $PT x, y"
expect_allow "a review-round comment under a fixture path" scripts/fixtures/a.sh "+# round 3 fix"
expect_allow "a CR-fix comment under testdata" scripts/cr/testdata/a.sh "+# CR fix: x"
expect_block "a key under a fixture path stays refused" scripts/fixtures/a.sh "+echo ${H}-1"
expect_block "a key in a comment under testdata stays refused" scripts/cr/testdata/a.sh "+# ${H}-1 x"
expect_block "a review-round comment outside a fixture path" scripts/a.sh "+# round 3 fix"
expect_allow "a deleted marker line" scripts/a.sh "-# $PT x, y" '+echo ok'
expect_allow "a context marker line" scripts/a.sh "=# $PT x, y" '+echo ok'
expect_allow "the word without a colon" scripts/a.sh "+# the pony""tail convention is retired"
OUT="$(printf '%s\n' scripts/a.sh scripts/fixtures/a.sh CHANGELOG.md docs/x.md scripts/cr/testdata/x.diff \
    | LC_ALL=C awk -f "$AWKF" -v allow="$LIST" -v mode=exempt 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then
    pass "exempt mode prints nothing: no whole-file row is left"
else fail "exempt mode -> rc=$RC: $OUT"; fi
OUT="$(printf '%s\n' scripts/a.sh scripts/fixtures/a.sh CHANGELOG.md docs/x.md scripts/cr/testdata/x.diff \
    | LC_ALL=C awk -f "$AWKF" -v allow="$LIST" -v mode=comment-exempt 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = "$(printf 'scripts/fixtures/a.sh\nscripts/cr/testdata/x.diff')" ]; then
    pass "comment-exempt mode prints the fixture and testdata paths"
else fail "comment-exempt mode -> rc=$RC: $OUT"; fi

echo "== 43. the test row: one test-path definition, shared with check-added-unwired.sh =="
expect_allow "testlib- helper data" scripts/x/testlib-foo.sh "+mk ${H}-1"
expect_allow "a *-cases/ fixture's data" scripts/guardrails/x-cases/a.sh "+mk ${H}-1"
expect_block "a whole-line comment in a testlib- helper" scripts/x/testlib-foo.sh "+# ${H}-1 why"
expect_block "a non-test helper's key" scripts/x/foo-lib.sh "+mk ${H}-1"
mkdiff docs/x.md "+see ${H}-1"
awk -F'\t' '$1 != "test"' "$LIST" > "$MR/scripts/lint/ticket-ref-allow.tsv" || fail "no test row: fixture setup failed"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && has "no test row"; then pass "a list without the test row exits 2"; else fail "no test row -> rc=$RC: $OUT"; fi
{ cat "$LIST" && printf 'test\tdocs/\t\tsecond test row\n'; } > "$MR/scripts/lint/ticket-ref-allow.tsv" || fail "second test row: fixture setup failed"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && has "more than one test row"; then pass "a second test row exits 2"; else fail "second test row -> rc=$RC: $OUT"; fi
{ printf 'test\t\t\tempty test row\n' && cat "$LIST"; } > "$MR/scripts/lint/ticket-ref-allow.tsv" || fail "empty test row: fixture setup failed"
OUT="$(bash "$MRG" --diff "$T/d.diff" 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && has "empty path pattern"; then pass "an empty test row before a valid one exits 2"; else fail "empty test row -> rc=$RC: $OUT"; fi

echo "== 44. history wording =="
expect_block "trailing review round" scripts/a.sh "+echo ok # round 2 fix"
expect_block "trailing review round in YAML" x.yaml "+  foo: bar  # review round 3"
expect_block "PR number" scripts/a.sh "+# fixed in PR #1234"
expect_block "bare PR number" scripts/a.sh "+# PR 1234 moved the guard"
expect_block "issue number" scripts/a.sh "+# see #1234 for why"
expect_block "a two-digit issue number" scripts/a.sh "+# see #42 for why"
expect_block "a one-digit PR number" scripts/a.sh "+# fixed in PR #9"
expect_allow "a one-digit ordinal" scripts/a.sh "+# cause #1 is a stale lock"
expect_block "a linked issue number in a doc comment" scripts/a.ts "+/** see [#42](https://github.com/acme/tool/issues/42) */"
expect_block "a lower-case pr number" scripts/a.sh "+# follow-up from pr #9"
expect_allow "a --pr flag in a usage line" scripts/a.sh "+# run it with --pr 1003"
expect_block "trailing PR number" scripts/a.sh "+echo ok # PR #1234"
expect_block "PR number in YAML" x.yaml "+# fixed in PR #1234"
expect_block "PR number in JS" scripts/a.mjs "+// fixed in PR #1234"
expect_block "PR number in a JS block opener" scripts/a.ts "+x(); /* PR #1234 */"
expect_block "a whole-line issue number" scripts/a.sh "+# before #2341 this was a loop"
expect_allow "an issue number in heredoc data" scripts/a.sh "+last PR #5155, owed: x"
expect_allow "an issue number in a multi-line string" scripts/a.sh "+- 11:05 WRAPPED - PR #4002"
expect_block "an ISO date" scripts/a.sh "+# on 2026-12-04 the hook broke"
expect_block "a date in parentheses" scripts/a.sh "+# the guard moved (2026-12-04)"
expect_block "a comment opening with a date" scripts/a.sh "+# 2026-12-04: the hook broke"
expect_allow "an example date in a doc comment" scripts/a.ts "+/** due is a day: 2026-01-15 */"
expect_block "used to" scripts/a.sh "+# this used to run twice"
expect_block "used to at comment start" scripts/a.sh "+# used to run twice"
expect_block "used to after a word ending in is" scripts/a.sh "+# this analysis used to run twice"
expect_block "passive beside a real used to" scripts/a.sh "+# a key is used to sign; this used to be a token"
expect_block "formerly" scripts/a.sh "+# formerly named x"
expect_block "previously" scripts/a.sh "+# previously this was a loop"
expect_block "was renamed" scripts/a.sh "+# was renamed from y"
expect_block "operator ruling" scripts/a.sh "+# operator ruling says keep it"
expect_block "motivating incident" scripts/a.sh "+# the motivating incident was a stale lock"
expect_block "after the incident" scripts/a.sh "+# added after the incident"
expect_block "history in YAML" x.yaml "+# used to be a matrix job"
expect_block "history in a test comment" scripts/test-a.sh "+# this used to run twice"
expect_allow "a date format shape" scripts/a.sh "+# the stamp is YYYY-MM-DD"
expect_allow "history words inside a string" scripts/a.sh '+echo "used to fix PR #1234 on 2026-12-04"'
expect_allow "an ISO date in a data string" scripts/a.sh '+since="2026-12-04"'
expect_allow "reused is not used to" scripts/a.sh "+# a reused token"
expect_allow "no longer, about present behaviour" scripts/a.sh "+# skip a lock whose owner is no longer running"
expect_allow "incident response" scripts/a.sh "+# incident response webhook"
expect_allow "history wording in a doc" docs/x.md "+this used to run twice, PR #1234"
for aux in "is" "are" "was" "be" "being" "can be" "gets" "is also" "it's"; do
    expect_allow "passive '$aux used to'" scripts/a.sh "+# the key $aux used to sign the token"
done

echo "== 45. Himmel release numbers =="
RV="$T/release"; mkdir -p "$RV"; git -C "$RV" init -q
git -C "$RV" config user.email t@t; git -C "$RV" config user.name t
printf '1.1.2\n' > "$RV/VERSION"
rrun() { OUT="$(cd "$RV" && bash "$GATE" --diff "$T/d.diff" 2>&1)"; RC=$?; }
rel_block() {
    mkdiff "$2" "$3"; rrun
    if [ "$RC" -eq 1 ] && has "$2:1: release number:" && has "read VERSION"; then pass "$1 refused"; else fail "$1 -> rc=$RC: $OUT"; fi
}
rel_allow() {
    mkdiff "$2" "$3"; rrun
    if [ "$RC" -eq 0 ]; then pass "$1 allowed"; else fail "$1 -> rc=$RC: $OUT"; fi
}
rel_block "current release in a comment" scripts/a.sh "+# new in v1.1.2"
rel_block "current release in code" scripts/a.sh '+tag="v1.1.2"'
rel_block "older patch" scripts/a.mjs "+const since = 'v1.0.1';"
rel_block "next patch" x.yaml "+      # needs the v1.1.3 batches"
rel_block "next minor" scripts/a.py '+MIN = "v1.2.0"'
rel_block "a prerelease" scripts/a.sh "+# v0.3.0-pre.4 moved it"
rel_block "a release before the current major" scripts/a.sh '+x=v0.1.0'
rel_block "a release ending a sentence" scripts/a.sh "+# shipped in v1.1.0."
rel_allow "an action pin tag" .github/workflows/x.yml "+      - uses: a/b@0123456789abcdef0123456789abcdef01234567 # v1.0.2"
rel_allow "a newer action pin tag" .github/workflows/x.yml "+      - uses: a/b@0123456789abcdef0123456789abcdef01234567 # v7.2.0"
rel_allow "a pre-commit rev" .pre-commit-config.yaml "+    rev: v1.1.0"
rel_block "a rev outside a pre-commit config" deploy.yaml "+rev: v1.1.2"
rel_block "a release beside an action pin tag" .github/workflows/x.yml "+      - uses: a/b@0123456789abcdef0123456789abcdef01234567 # v7.2.0, needed since v1.1.2"
rel_allow "a third-party tool pin" scripts/a.sh '+TLA=v1.7.4'
rel_allow "bash version" scripts/a.sh "+# bash 3.2.57 lacks it"
rel_allow "a bare 1.0.0" scripts/a.sh '+v=1.0.0'
rel_allow "an at-ref" scripts/a.sh '+npx tool@v1.0.0'
rel_allow "a four-part number" scripts/a.sh '+v=v1.1.0.4'
rel_allow "a longer word" scripts/a.sh '+x=rev1.1.0'
rel_allow "a changelog line" CHANGELOG.md "+## v1.1.2"
rel_allow "release notes" docs/release/v1.1.2-notes.md "+v1.1.2"
rel_allow "a manifest" package.json '+  "tag": "v1.1.2"'
rel_allow "VERSION" VERSION "+v1.1.2"
rel_allow "a test file" scripts/test-a.sh '+tag=v1.1.2'
rel_allow "a fixture" scripts/fixtures/a.sh '+tag=v1.1.2'
rel_allow "the site sidebar" site/astro.config.mjs "+  { label: 'v1.1.2 notes' },"
rel_allow "an evidence driver" scripts/evidence/drivers/himmel/1.sh '+tag=v1.1.2'
mkdiff scripts/a.sh "=tag=v1.1.2" '+echo new'; rrun
if [ "$RC" -eq 0 ]; then pass "an unchanged release line beside an added one allowed"; else fail "context release line -> rc=$RC: $OUT"; fi
printf 'echo a\n' > "$RV/a.sh"; git -C "$RV" add -A; git -C "$RV" commit -q -m base
rv_base="$(git -C "$RV" rev-parse HEAD)"
printf 'echo a\ntag=v1.1.2\n' > "$RV/a.sh"; git -C "$RV" add -A
OUT="$(cd "$RV" && bash "$GATE" --staged 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "a.sh:2: release number:"; then pass "--staged refuses a release number"; else fail "staged release -> rc=$RC: $OUT"; fi
git -C "$RV" commit -q -m tag
OUT="$(cd "$RV" && bash "$GATE" --range "$rv_base" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && has "a.sh:2: release number:"; then pass "--range refuses a release number"; else fail "range release -> rc=$RC: $OUT"; fi
git -C "$RV" rm -q VERSION; git -C "$RV" commit -q -m no-version
OUT="$(cd "$RV" && bash "$GATE" --range "$rv_base" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "a repo with no VERSION has no release rule"; else fail "no VERSION -> rc=$RC: $OUT"; fi

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]

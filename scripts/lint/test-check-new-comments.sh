#!/usr/bin/env bash
# test-check-new-comments.sh — tests for scripts/lint/check-new-comments.sh.
#
# Each case builds a throwaway git repo that carries the gate, its classifier and a
# baseline, then stages or commits one change.
#
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GATE="$SELF_DIR/check-new-comments.sh"
CI_YML="$SELF_DIR/../../.github/workflows/ci.yml"
BL=scripts/lint/comment-baseline.tsv

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
push=$(awk '$1=="-" && $2=="id:" {show=($3=="comment-gates-push")} show' "$SELF_DIR/../../.pre-commit-config.yaml")
# shellcheck disable=SC2016
case "$push" in
    *'check-new-comments.sh --range "$base" --tip "$tip"'*"always_run: true"*"stages: [pre-push]"*) pass "comment range gate at push" ;;
    *) fail "missing pre-push comment gate" ;;
esac


T="$(mktemp -d "${TMPDIR:-/tmp}/new-comment-gate.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

if [ ! -f "$GATE" ]; then
    echo "FAIL: $GATE does not exist yet (RED)"
    exit 1
fi

HASH='#'
D='$'
SQ="'"
N=0
mkrepo() {
    N=$((N + 1)); R="$T/r$N"
    mkdir -p "$R/scripts/lint" "$R/src"
    mkdir -p "$R/scripts/lib"
    cp "$SELF_DIR/../lib/staged-net-diff.sh" "$R/scripts/lib/"
    cp "$GATE" "$SELF_DIR/comment-count.awk" "$SELF_DIR/ticket-refs.awk" "$SELF_DIR/ticket-ref-allow.tsv" "$R/scripts/lint/"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@example.invalid
    git -C "$R" config user.name t
    printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s first old note\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
    rows src/a.sh 2 > "$R/$BL"
    git -C "$R" add -A
    git -C "$R" commit -q -m base
}
rows() {
    : "${1-}"
    while [ $# -gt 1 ]; do
        printf '%s\t%s\n' "$(printf '%s' "$1" | git hash-object --stdin)" "$2"
        shift 2
    done
}
gate() { OUT="$(cd "$R" && bash scripts/lint/check-new-comments.sh "$@" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
stage() {
    local left
    if git -C "$R" add -A && git -C "$R" diff --quiet && left="$(git -C "$R" ls-files --others --exclude-standard)" && [ -z "$left" ]; then
        gate --staged
    else
        OUT="the fixture in $R is not staged, or git could not check it"; RC=125
    fi
}
want() {
    if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 -> rc=$RC, wanted $2: $OUT"; fi
}

echo "== 1. an added restating comment is refused =="
mkrepo
printf '%s print it again\necho again\n' "$HASH" >> "$R/src/a.sh"
stage
if [ "$RC" -eq 1 ] && has "src/a.sh:6: $HASH print it again" && has "code-comments.md"; then pass "restating comment refused with path:line"; else fail "restating comment -> rc=$RC: $OUT"; fi

echo "== 2. keep-list comments pass =="
mkrepo
printf '%s Copyright (c) 2026 Example, MIT license\necho l\n' "$HASH" >> "$R/src/a.sh"; stage; want "license line" 0
mkrepo
printf '%s https://example.invalid/issues/7 caps the page at 100\necho u\n' "$HASH" >> "$R/src/a.sh"; stage; want "comment with a link" 0
mkrepo
printf '%s shellcheck disable=SC2086\necho x\n' "$HASH" >> "$R/src/a.sh"; stage; want "suppression directive" 0
mkrepo
printf 'tok=fixture %s leak-allow: a fixture value\n' "$HASH" >> "$R/src/a.sh"; stage; want "a leak-gate marker" 0
mkrepo
printf 'export const x = 1; // oxlint-disable-line no-unused-vars\n' > "$R/src/n.ts"; stage; want "an oxlint directive" 0
mkrepo
printf 'name=old %s old-term-ok\n' "$HASH" >> "$R/src/a.sh"; stage; want "an old-term marker without a colon" 0
mkrepo
printf 'export const id = setInterval(tick, 50); // t13b-ok: cleared by stop()\n' > "$R/src/n.ts"; stage; want "a lint marker whose name has a digit" 0
mkrepo
printf 'export const id = setInterval(tick, 50); // cleared by stop()\n' > "$R/src/n.ts"; stage; want "the same line without the marker is refused" 1
mkrepo
printf '/** Returns the sum. */\nexport const f = (a, b) => a + b;\n' > "$R/src/n.mjs"; stage; want "doc block in a new file" 0
mkrepo
printf '%s!/usr/bin/env bash\n%s n.sh: a new tool\n%s Usage: n.sh\n\necho n\n' "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; want "file header in a new file" 0

echo "== 3. the baseline =="
mkrepo
printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s first old note\necho fine  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
stage; want "count equal to its row (an edited line keeps its comment)" 0
mkrepo
printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\necho ok\n' "$HASH" "$HASH" > "$R/src/a.sh"
stage; want "count below its row" 0
mkrepo
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
stage
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, baseline 2"; then pass "count above its row refused"; else fail "count above row -> rc=$RC: $OUT"; fi
mkrepo
printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s reworded note\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
stage; want "a reworded comment at the same count" 0

echo "== 4. the baseline only goes down =="
mkrepo
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
rows src/a.sh 3 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "$BL: src/a.sh raised to 3, the base allows 2"; then pass "raised row refused"; else fail "raised row -> rc=$RC: $OUT"; fi
mkrepo
printf 'echo n  %s note\n' "$HASH" > "$R/src/n.sh"
rows src/a.sh 2 src/n.sh 1 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "src/n.sh raised to 1, the base allows 0"; then pass "new non-zero row refused"; else fail "new row -> rc=$RC: $OUT"; fi
mkrepo
rows src/a.sh 1 > "$R/$BL"
stage; want "a row lowered below the count adds no comment" 0
mkrepo
rows src/a.sh 2 src/later.sh 5 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "which names no file at the tip or the base, raised to 5, the base allows 0"; then pass "a row for a file that does not exist is refused"; else fail "row for no file -> rc=$RC: $OUT"; fi
mkrepo
printf 'src/a.sh\t2\n' > "$R/$BL"
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
stage
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, baseline 0"; then pass "a row keyed by the path itself allows nothing"; else fail "path-keyed row -> rc=$RC: $OUT"; fi

echo "== 5. a new file =="
mkrepo
printf '%s!/usr/bin/env bash\n%s n.sh: a new tool\necho n\n%s say it twice\necho n\n' "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"
stage
if [ "$RC" -eq 1 ] && has "src/n.sh:4: $HASH say it twice" && has "baseline 0"; then pass "body comment in a new file refused"; else fail "new file -> rc=$RC: $OUT"; fi
mkrepo
printf 'const a = 1; // one\n' > "$R/src/n.ts"
stage
if [ "$RC" -eq 1 ] && has "src/n.ts:1: // one"; then pass "trailing // comment in a new file refused"; else fail "new ts -> rc=$RC: $OUT"; fi

echo "== 6. a rename =="
mkrepo
git -C "$R" mv src/a.sh src/b.sh
rows src/b.sh 2 > "$R/$BL"
stage; want "renamed file, row moved" 0
mkrepo
git -C "$R" mv src/a.sh src/b.sh
stage; want "renamed file without its row adds no comment" 0
mkrepo
git -C "$R" mv src/a.sh src/b.sh
printf '%s third\n' "$HASH" >> "$R/src/b.sh"
stage
if [ "$RC" -eq 1 ] && has "src/b.sh: 3 comment lines outside the keep list, baseline 0" && has "write-baseline"; then pass "renamed file without its row refused"; else fail "rename, no row -> rc=$RC: $OUT"; fi

echo "== 7. --range and --tip =="
mkrepo
git -C "$R" checkout -q -b topic
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
git -C "$R" commit -q -am topic
gate --range main; want "--range refuses a committed comment" 1
git -C "$R" checkout -q main
gate --range main; want "--range on an empty range" 0
gate --range main --tip topic; want "--tip judges a branch HEAD is not on" 1

echo "== comment-gates-push on divergent branches =="
entry=$(awk '/^          / { printf "%s ", $0 }' <<< "$push")
push_gate() {
    OUT=$(cd "$R" && PRE_COMMIT_TO_REF="${1:-}" bash -c "$entry" 2>&1); RC=$?
}
mkrepo
cp "$SELF_DIR/check-history-comments.sh" "$SELF_DIR/check-new-ticket-ids.sh" "$R/scripts/lint/"
git -C "$R" branch topic
echo 'echo ok' > "$R/src/a.sh"
git -C "$R" commit -qam "remove old comments upstream"
git -C "$R" checkout -q topic
echo 'echo topic' > "$R/src/b.sh"
git -C "$R" add src/b.sh
git -C "$R" commit -qm topic
push_gate
if [ "$RC" -ne 0 ]; then pass "missing merge base blocks push"; else fail "missing merge base accepted"; fi
git -C "$R" update-ref refs/remotes/origin/main main
push_gate; want "upstream-only comment removals are outside the push" 0
printf '%s print it again\necho again\n' "$HASH" >> "$R/src/a.sh"
git -C "$R" commit -qam "add a comment on topic"
push_gate
if [ "$RC" -eq 1 ] && has "src/a.sh:6: $HASH print it again"; then pass "comment added on topic refused"; else fail "topic comment -> rc=$RC: $OUT"; fi
push_gate HEAD^; want "the pushed tip selects the clean parent" 0

echo "== 8. heredoc bodies and triple-quoted strings =="
mkrepo
printf 'cat <<EOF\n%s Title\n%s not a comment\nEOF\necho after\n' "$HASH" "$HASH" >> "$R/src/a.sh"
stage; want "heredoc body" 0
mkrepo
printf 'DOC = """\n%s Title\n"""\nprint(DOC)\n' "$HASH" > "$R/src/n.py"
stage; want "triple-quoted string" 0
mkrepo
printf 'cat <<EOF\nbody\nEOF\n%s after the heredoc\necho after\n' "$HASH" >> "$R/src/a.sh"
stage; want "a comment after a closed heredoc is still judged" 1

echo "== 9. paths that are not judged =="
mkrepo
mkdir -p "$R/src/fixtures"
printf 'echo f\n%s a fixture comment\n' "$HASH" > "$R/src/fixtures/f.sh"
printf 'key: v\n%s a yaml comment\n' "$HASH" > "$R/src/c.toml"
stage; want "fixtures path and a non-code file" 0

echo "== 10. cannot evaluate =="
mkrepo
rm "$R/scripts/lint/comment-count.awk"
gate --staged; want "missing classifier" 2
mkrepo
git -C "$R" rm -q "$BL"
gate --staged; want "missing baseline" 2

echo "== 11. --write-baseline =="
mkrepo
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
printf 'echo n\n%s a note\n' "$HASH" > "$R/src/n.sh"
git -C "$R" add -A
gate --write-baseline
if [ "$RC" -eq 0 ] && grep -qxF "$(rows src/a.sh 3)" "$R/$BL" && grep -qxF "$(rows src/n.sh 1)" "$R/$BL" && ! grep -q src/ "$R/$BL"; then pass "baseline rows are the counts"; else fail "write-baseline -> rc=$RC: $OUT; $(cat "$R/$BL")"; fi
stage; want "the gate still refuses the rows --write-baseline raised" 1

echo "== 12. a base without a baseline =="
mkrepo
git -C "$R" rm -q "$BL"
git -C "$R" commit -q -m "no baseline"
rows src/a.sh 2 > "$R/$BL"
stage; want "the first baseline is taken as it is" 0
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
stage; want "and it already judges the files of that change" 1

echo "== 13. the ci.yml step =="
STEP="$T/step.sh"
awk '
    /^      - name: new-comment gate \(PR range\)$/ { on = 1; next }
    on && /^      - / { exit }
    on && /^        run: \|$/ { run = 1; next }
    on && run { sub(/^          /, ""); print }
' "$CI_YML" > "$STEP"
pr_merge() {
    git -C "$R" checkout -q main
    git -C "$R" merge -q --no-ff -m "the PR merge ref" topic || fail "the merge commit setup failed"
}
step() { OUT="$(cd "$R" && RUNNER_TEMP="$T/$1" BASE_SHA="$2" bash "$STEP" 2>&1)"; RC=$?; }
refused_at() {
    if [ "$RC" -eq 1 ] && has "$2"; then pass "$1"; else fail "$1 -> rc=$RC: $OUT"; fi
}
third() {
    git -C "$R" checkout -q -b topic
    printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
    git -C "$R" commit -q -am third
}
finding="src/a.sh: 3 comment lines outside the keep list, baseline 2"
if [ -s "$STEP" ]; then
    mkrepo
    base="$(git -C "$R" rev-parse HEAD)"
    third
    step rt0 "$base"
    refused_at "a checkout that is not a merge commit is red" "not a merge commit"
    pr_merge
    step rt1 "$base"
    refused_at "the step refuses an added comment" "$finding"
    git -C "$R" reset -q --hard "$base"
    git -C "$R" checkout -q topic
    : > "$R/scripts/lint/comment-count.awk"
    git -C "$R" commit -q -am "blank the classifier"
    pr_merge
    step rt2 "$base"
    refused_at "the step judges with the base classifier, not the branch copy" "$finding"
    mkrepo
    git -C "$R" rm -q scripts/lint/check-new-comments.sh
    git -C "$R" commit -q -m "a base before the gate"
    base="$(git -C "$R" rev-parse HEAD)"
    third
    pr_merge
    step rt4 "$base"
    if [ "$RC" -eq 0 ] && has "absent at base"; then pass "a base without the gate passes with a notice"; else fail "base without gate -> rc=$RC: $OUT"; fi
    mkrepo
    git -C "$R" rm -q scripts/lint/check-new-comments.sh
    git -C "$R" commit -q -m "a base before the gate"
    lagged="$(git -C "$R" rev-parse HEAD)"
    cp "$GATE" "$R/scripts/lint/"
    git -C "$R" add -A; git -C "$R" commit -q -m "main gains the gate"
    third
    pr_merge
    step rt5 "$lagged"
    refused_at "a base.sha that predates the gate does not skip a PR whose merge parent has it" "$finding"
else
    fail "ci.yml has no 'new-comment gate (PR range)' step"
fi

echo "== 14. shapes that must not hide a comment =="
mkrepo
printf 'f();// note\n' > "$R/src/t.mjs"; stage; refused_at "a trailing // with no space before it" "src/t.mjs:1: // note"
mkrepo
printf 'f()%s note\n' "$HASH" > "$R/src/p.py"; stage; refused_at "a trailing Python comment with no space before it" "src/p.py:1: $HASH note"
mkrepo
printf 'f;%s note\n' "$HASH" > "$R/src/s.sh"; stage; refused_at "a shell comment straight after a semicolon" "src/s.sh:1: $HASH note"
mkrepo
printf 'echo "%s{%sx} %s%s a%sb"\n' "$D" "$HASH" "$D" "$HASH" "$HASH" > "$R/src/s.sh"; printf 'n=%s{%sx}; echo a%sb %s%s\n' "$D" "$HASH" "$HASH" "$D" "$HASH" >> "$R/src/s.sh"; stage; want "a shell hash inside a word is no comment" 0
mkrepo
printf '/* head */ const x = 1;\n// body note\nconst y = 2;\n' > "$R/src/h.mjs"; stage; refused_at "code after a leading block comment ends the header" "src/h.mjs:2: // body note"
mkrepo
printf 'echo "<<EOF"\n%s body note\necho x\n' "$HASH" > "$R/src/q.sh"; stage; refused_at "a quoted << opens no heredoc" "src/q.sh:2: $HASH body note"
mkrepo
printf 'echo x  %s see <<EOF\n%s body note\necho y\n' "$HASH" "$HASH" > "$R/src/q.sh"; stage; refused_at "a << inside a comment opens no heredoc" "src/q.sh:2: $HASH body note"
mkrepo
printf 'r="%s(cat <<EOF\n%s heredoc text\nEOF\n)"\necho r\n' "$D" "$HASH" > "$R/src/q.sh"; stage; want "a heredoc opened inside a quoted command substitution is skipped" 0
mkrepo
printf 'x = 1  %s """\n%s body note\ny = 2\n' "$HASH" "$HASH" > "$R/src/d.py"; stage; refused_at "a triple quote inside a comment opens no string" "src/d.py:2: $HASH body note"

mkrepo
printf 'const re = /[a/*]/;\nconst y = 1;\n' > "$R/src/r.mjs"; stage; want "a /* inside a regex class opens no block" 0
mkrepo
printf 'const u = /[/]/; // note\n' > "$R/src/r.mjs"; stage; refused_at "a comment after a regex literal" "src/r.mjs:1: // note"

mkrepo
printf 'print(%s"""%s)\n%s body note\ny = 2\n' "$SQ" "$SQ" "$HASH" > "$R/src/d.py"; stage; refused_at "a triple quote inside an ordinary string opens no string" "src/d.py:2: $HASH body note"
mkrepo
printf 'x = """one line"""\n%s body note\n' "$HASH" > "$R/src/d.py"; stage; refused_at "a triple-quoted string closed on its line" "src/d.py:2: $HASH body note"
mkrepo
printf '%s!/usr/bin/env node\n// n.mjs: a new tool\n// Usage: n.mjs\n\nconsole.log(1);\n' "$HASH" > "$R/src/n.mjs"; stage; want "a JS file header after a shebang" 0

echo "== 15. a classifier change recounts untouched files only =="
mkrepo
echo >> "$R/scripts/lint/comment-count.awk"
rows src/a.sh 3 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "$BL: src/a.sh raised to 3, the base allows 2"; then pass "a row raised past the changed classifier's count is refused"; else fail "inflated row -> rc=$RC: $OUT"; fi
mkrepo
printf 'echo u\n%s https://example.invalid/x\n' "$HASH" > "$R/src/u.sh"
git -C "$R" add -A; git -C "$R" commit -q -m link
grep -v 'https?:' "$R/scripts/lint/comment-count.awk" > "$R/cc.awk"; mv "$R/cc.awk" "$R/scripts/lint/comment-count.awk"
rows src/a.sh 2 src/u.sh 1 > "$R/$BL"
stage; want "an untouched file's row may rise to the changed classifier's count" 0
mkrepo
echo >> "$R/scripts/lint/comment-count.awk"
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
rows src/a.sh 3 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "$BL: src/a.sh raised to 3, the base allows 2"; then pass "a touched file's row may not rise with the classifier"; else fail "touched file with classifier change -> rc=$RC: $OUT"; fi

echo "== 16. a row below the base's own count bills nobody =="
stale() {
    mkrepo
    rows "$@" > "$R/$BL"
    git -C "$R" add -A; git -C "$R" commit -q -m "a stale baseline"
}
stale src/a.sh 1
echo 'echo more' >> "$R/src/a.sh"; stage; want "a change that adds no comment passes a stale row" 0
stale
echo 'echo more' >> "$R/src/a.sh"; stage; want "a change that adds no comment passes a missing row" 0
stale src/a.sh 1
printf '%s third\n' "$HASH" >> "$R/src/a.sh"; stage
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, baseline 1"; then pass "a comment added over a stale row is refused"; else fail "added over a stale row -> rc=$RC: $OUT"; fi
stale src/a.sh 1
rows src/a.sh 2 > "$R/$BL"; stage; want "a stale row may rise to the base file's count" 0
stale src/a.sh 1
rows src/a.sh 3 > "$R/$BL"; stage
if [ "$RC" -eq 1 ] && has "$BL: src/a.sh raised to 3, the base allows 2"; then pass "a stale row may not rise past the base file's count"; else fail "row past the base count -> rc=$RC: $OUT"; fi

echo "== 17. one classifier per file, quoted paths, a silent classifier =="
mkrepo
base="$(git -C "$R" rev-parse HEAD)"
mkdir -p "$T/basegate"
cp "$R/scripts/lint/"* "$T/basegate/"
printf 'END { print 1 }\n' > "$R/scripts/lint/comment-count.awk"
rows src/a.sh 1 > "$R/$BL"
git -C "$R" commit -q -am "the classifier counts fewer lines"
OUT="$(cd "$R" && bash "$T/basegate/check-new-comments.sh" --range "$base" 2>&1)"; RC=$?
want "a classifier that counts fewer, with the row lowered on an untouched file" 0
mkrepo
printf 'echo q\n%s body note\necho r\n' "$HASH" > "$R/src/q\"x.sh"; stage; want "a comment in a file whose path git quotes is not waved through" 2
mkrepo
printf 'END { }\n' > "$R/scripts/lint/comment-count.awk"
echo 'echo more' >> "$R/src/a.sh"; stage; want "a classifier that prints no count" 2
mkrepo
base="$(git -C "$R" rev-parse HEAD)"
printf 'echo n\n%s body note\necho m\n' "$HASH" > "$R/-n.sh"
git -C "$R" add -A; git -C "$R" commit -q -m "a file named like an option"
gate --range "$base"; want "a comment in a file named like an option" 1
for bad in +nan +inf 99999999999999999999 9223372036854775808; do
    mkrepo
    printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
    rows src/a.sh "$bad" > "$R/$BL"
    stage; want "a comment added under a $bad baseline row" 2
done
mkrepo
rows src/a.sh +nan > "$R/$BL"
git -C "$R" commit -q -am "a base row that is no count"
echo 'echo more' >> "$R/src/a.sh"
rows src/a.sh 2 > "$R/$BL"
stage; want "a base baseline row that is no count" 2
raw_name="caf$(printf '\351').sh"
mkdir -p "$T/namefs" || fail "could not create the probe directory for the non-UTF-8 file name row"
: > "$T/namefs/$raw_name" 2>/dev/null
if [ "$(QUOTING_STYLE=literal LC_ALL=C ls -1 "$T/namefs" 2>/dev/null)" = "$raw_name" ]; then
    mkrepo
    base="$(git -C "$R" rev-parse HEAD)"
    printf 'echo n\n%s body note\necho m\n' "$HASH" > "$R/src/$raw_name"
    git -C "$R" add -A; git -C "$R" commit -q -m "a file name that is not UTF-8"
    OUT="$(cd "$R" && LC_ALL=C.UTF-8 bash scripts/lint/check-new-comments.sh --range "$base" 2>&1)"; RC=$?
    want "a comment in a file whose name is not UTF-8, under a UTF-8 locale" 1
else
    echo "  SKIP: a comment in a file whose name is not UTF-8 - this $(uname -s) file system ($(df -P "$T" | awk 'NR==2 {print $1}')) does not keep a non-UTF-8 file name byte-exact"
fi

echo "== 18. a touched file is held to the lower of its row and the base's count =="
settle() {
    git -C "$R" commit -q "$@" || fail "the setup commit '$*' failed, so the rows after it judge an uncommitted base"
}
notes() {
    local i=0
    : > "$R/$2"
    while [ "$i" -lt "$1" ]; do
        i=$((i + 1))
        printf 'echo %s  %s note %s\n' "$i" "$HASH" "$i" >> "$R/$2"
    done
}
seven() {
    mkrepo
    notes 7 src/a.sh
    rows src/a.sh 7 > "$R/$BL"
    git -C "$R" add -A; settle -m "seven comments"
}
seven
notes 2 src/a.sh
stage; want "a sweep that deletes five comments and leaves the baseline alone" 0
settle -m "sweep"
notes 3 src/a.sh
stage
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, the base's version of the file holds 2" && has "src/a.sh:3: $HASH note 3"; then pass "a second change that adds one comment back is refused"; else fail "comment added back after a sweep -> rc=$RC: $OUT"; fi
notes 2 src/a.sh
echo 'echo more' >> "$R/src/a.sh"
stage; want "a change that adds no comment still passes under the lowered limit" 0
seven
notes 2 src/a.sh
rows src/a.sh 2 > "$R/$BL"
stage; want "a sweep that lowers the row with it" 0
settle -m "sweep with its row"
notes 3 src/a.sh
stage
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, baseline 2"; then pass "row lower: the lowered row refuses the comment added back"; else fail "row lower -> rc=$RC: $OUT"; fi
seven
notes 2 src/a.sh
settle -am "sweep"
git -C "$R" mv src/a.sh src/b.sh
notes 2 src/b.sh
rows src/b.sh 7 > "$R/$BL"
stage; want "a renamed file at the base's count passes" 0
notes 3 src/b.sh
stage
if [ "$RC" -eq 1 ] && has "src/b.sh: 3 comment lines outside the keep list, the base's version of the file holds 2"; then pass "a renamed file is held to the count of the file it was renamed from"; else fail "rename after a sweep -> rc=$RC: $OUT"; fi
seven
notes 2 src/a.sh
settle -am "sweep"
printf 'echo n\n' > "$R/src/n.sh"
stage; want "a new file with no comment passes" 0
printf 'echo n  %s say it\n' "$HASH" > "$R/src/n.sh"
rows src/a.sh 7 src/n.sh 1 > "$R/$BL"
stage
if [ "$RC" -eq 1 ] && has "src/n.sh raised to 1, the base allows 0"; then pass "a new file with a comment and a row is refused"; else fail "new file after a sweep -> rc=$RC: $OUT"; fi

echo "== 19. classifier and gate edge cases =="
mkrepo
printf "cat <<%sEND-TEXT%s\nbody\nEND-TEXT\n%s after the heredoc\necho after\n" "$SQ" "$SQ" "$HASH" >> "$R/src/a.sh"
stage; refused_at "a quoted heredoc delimiter with a hyphen closes, and a comment after it is judged" "src/a.sh:9: $HASH after the heredoc"
mkrepo
printf 'cat <<END-TEXT\nbody\nEND-TEXT\n%s after the heredoc\necho after\n' "$HASH" >> "$R/src/a.sh"
stage; refused_at "an unquoted heredoc delimiter with a hyphen closes" "src/a.sh:9: $HASH after the heredoc"
mkrepo
printf 'cat <<-%sEOF%s\n\t%s tab body\n\tEOF\necho after\n' "$SQ" "$SQ" "$HASH" >> "$R/src/a.sh"
stage; want "a <<- heredoc with a tab-indented terminator is skipped" 0
mkrepo
printf '/** API contract. */ export function f() {} // declares f\n' > "$R/src/n.mjs"
stage; refused_at "a comment after a one-line doc block" "src/n.mjs:1: // declares f"
mkrepo
printf 'DOC = """\nbody %s inside """ %s real note\nprint(DOC)\n' "$HASH" "$HASH" > "$R/src/n.py"
stage; refused_at "a comment after the closing triple quote" "src/n.py:2: $HASH real note"
mkrepo
printf 'export const id = setInterval(tick, 50); // example-ok: cleared by stop()\n' > "$R/src/n.ts"
stage; refused_at "an -ok tag no lint reads keeps nothing" "src/n.ts:1: // example-ok:"
mkrepo
printf 'echo n  %s swallow-ok: a marker a lint reads\n' "$HASH" > "$R/src/n.sh"
stage; want "a tag a lint reads is kept" 0
mkrepo
printf 'function f(x) { return /[a/*]/.test(x); }\nconst y = 1;\n' > "$R/src/r.mjs"
stage; want "a /* inside a regex class after return opens no block" 0
mkrepo
printf 'function f(x) { return /[a/*]/.test(x); } // note\n' > "$R/src/r.mjs"
stage; refused_at "a comment after a regex literal after return" "src/r.mjs:1: // note"
mkrepo
printf 'label = %sit\\%ss %s1%s\n' "$SQ" "$SQ" "$HASH" "$SQ" > "$R/src/n.py"
stage; want "an escaped apostrophe in a Python string" 0
mkrepo
printf 'const label = %sit\\%ss // 1%s;\n' "$SQ" "$SQ" "$SQ" > "$R/src/n.mjs"
stage; want "an escaped apostrophe in a JS string" 0
mkrepo
printf 'echo %sa\\%s  %s note\n' "$SQ" "$SQ" "$HASH" > "$R/src/s.sh"
stage; refused_at "a backslash in a shell single-quoted string escapes nothing" "src/s.sh:1: $HASH note"
mkrepo
printf 'echo n\n%s a note\n' "$HASH" > "$R/a=b.sh"
git -C "$R" add -A
gate --write-baseline
if [ "$RC" -eq 0 ] && grep -qxF "$(rows a=b.sh 1)" "$R/$BL"; then pass "a root file named like an awk assignment gets its baseline row"; else fail "a=b.sh in write mode -> rc=$RC: $OUT; $(cat "$R/$BL")"; fi
mkrepo
git -C "$R" config diff.noprefix true
printf '%s print it again\necho again\n' "$HASH" >> "$R/src/a.sh"
stage; refused_at "diff.noprefix does not hide the path:line text" "src/a.sh:6: $HASH print it again"
merge_setup() {
    mkrepo
    git -C "$R" checkout -q -b topic
    printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s first old note, reworded\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
    git -C "$R" commit -q -am "topic rewords a note"
    git -C "$R" checkout -q main
    printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
    rows src/a.sh 1 > "$R/$BL"
    git -C "$R" commit -q -am "main sweeps a note"
    git -C "$R" checkout -q topic
    git -C "$R" merge -q --no-commit main > /dev/null 2>&1
    git -C "$R" checkout -q --ours -- src/a.sh
    git -C "$R" show "HEAD:$BL" > "$R/$BL"
}
merge_setup
stage; want "a merge that keeps a comment only HEAD has" 0
merge_setup
printf '%s third\necho t\n' "$HASH" >> "$R/src/a.sh"
rows src/a.sh 3 > "$R/$BL"
stage; want "a merge that adds a comment neither parent has" 1
mkrepo
git -C "$R" checkout -qb topic
git -C "$R" commit --allow-empty -qm topic
git -C "$R" checkout -q main
git -C "$R" commit --allow-empty -qm main
git -C "$R" checkout -q topic
git -C "$R" merge -q --no-ff --no-commit main || exit 2
git -C "$R" mv src/a.sh src/resolution.sh
printf 'true\n' >> "$R/src/resolution.sh"
rows src/resolution.sh 2 > "$R/$BL"
stage; want "a merge-only rename inherits the source comment budget" 0
printf '%s new prose\n' "$HASH" >> "$R/src/resolution.sh"
stage; want "a merge-only rename still rejects a higher count" 1
mkrepo
git -C "$R" checkout -qb topic
git -C "$R" commit --allow-empty -qm topic
git -C "$R" checkout -q main
cp "$R/src/a.sh" "$R/src/incoming.sh" || exit 2
printf 'echo first\necho next\necho last\n' > "$R/src/second.sh"
git -C "$R" config diff.renameLimit 1
rows src/a.sh 2 src/incoming.sh 3 > "$R/$BL"
git -C "$R" add -A && git -C "$R" commit -qm incoming || exit 2
git -C "$R" checkout -q topic
git -C "$R" merge -q --no-ff --no-commit main || exit 2
git -C "$R" mv src/incoming.sh src/resolution.sh || exit 2
git -C "$R" mv src/second.sh src/second-resolution.sh || exit 2
printf 'true\n' >> "$R/src/second-resolution.sh"
printf 'true\n' >> "$R/src/resolution.sh"
rows src/a.sh 2 src/resolution.sh 3 > "$R/$BL"
stage; want "a renamed incoming-only file retains its parent's baseline" 0
printf '%s new prose\n' "$HASH" >> "$R/src/resolution.sh"
stage; want "an inherited allowance does not buy an extra comment" 1
mkrepo
git -C "$R" checkout -qb topic
git -C "$R" commit --allow-empty -qm topic
git -C "$R" checkout -q main
git -C "$R" mv src/a.sh src/inherited.sh || exit 2
rows src/inherited.sh 2 > "$R/$BL"
git -C "$R" add -A && git -C "$R" commit -qm rename || exit 2
git -C "$R" checkout -q topic
git -C "$R" merge -q --no-ff --no-commit main || exit 2
cp "$R/src/inherited.sh" "$R/src/extra.sh" || exit 2
printf 'true\n' >> "$R/src/extra.sh" || exit 2
rows src/inherited.sh 2 src/extra.sh 2 > "$R/$BL"
stage; want "an inherited rename keeps its source away from a merge-only copy" 1
mkrepo
git -C "$R" checkout -q -b topic
git -C "$R" mv src/a.sh src/b.sh
printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\n%s first old note, reworded\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/b.sh"
rows src/b.sh 2 > "$R/$BL"
git -C "$R" add -A
git -C "$R" commit -q -m "topic renames the file and rewords a note"
git -C "$R" checkout -q main
printf '%s!/usr/bin/env bash\n%s a.sh: prints ok\nset -u\necho ok  %s second old note\n' "$HASH" "$HASH" "$HASH" > "$R/src/a.sh"
rows src/a.sh 1 > "$R/$BL"
git -C "$R" commit -q -am "main sweeps a note"
git -C "$R" checkout -q topic
git -C "$R" merge -q --no-commit main > /dev/null 2>&1
git -C "$R" show HEAD:src/b.sh > "$R/src/b.sh"
git -C "$R" show "HEAD:$BL" > "$R/$BL"
git -C "$R" rm -q --cached -f src/a.sh > /dev/null 2>&1
rm -f "$R/src/a.sh"
stage; want "a merge that keeps a comment of a file only HEAD renamed" 0

echo "== 20. quoting that spans lines or nests =="
mkrepo
printf 'awk %s\n%s one\n  %s two\n%s f\n' "$SQ" "$HASH" "$HASH" "$SQ" > "$R/src/q.sh"
stage; want "a # inside a multi-line single-quoted string" 0
mkrepo
printf 'msg="\n%s%s Heading\n"\n' "$HASH" "$HASH" > "$R/src/q.sh"
stage; want "a # heading inside a multi-line double-quoted string" 0
mkrepo
printf 'x=%s%sa\\%sb %s c%s\n' "$D" "$SQ" "$SQ" "$HASH" "$SQ" > "$R/src/q.sh"
stage; want "an escaped quote inside a dollar-quoted string" 0
mkrepo
printf 'n="%s(jq -r %sif 1 then "PR %s\\(.n)" end%s f)"\n' "$D" "$SQ" "$HASH" "$SQ" > "$R/src/q.sh"
stage; want "a # in a quoted jq program inside a double-quoted command substitution" 0
mkrepo
printf 'n="%s(echo "a %s b")"\n' "$D" "$HASH" > "$R/src/q.sh"
stage; want "a # in a quoted word inside a double-quoted command substitution" 0
mkrepo
printf 'awk %s\n%s one\n%s f %s real note\n' "$SQ" "$HASH" "$SQ" "$HASH" > "$R/src/q.sh"
stage; refused_at "a comment after a multi-line string closes is counted" "src/q.sh:3: $HASH real note"
mkrepo
printf 'n="%s(echo "a")"  %s real note\n' "$D" "$HASH" > "$R/src/q.sh"
stage; refused_at "a comment after a nested command substitution is counted" "src/q.sh:1: $HASH real note"
mkrepo
printf 'echo it%ss fine\n%s real note\n' "$SQ" "$HASH" > "$R/src/q.sh"
stage; refused_at "a file whose quotes never balance is counted line by line" "src/q.sh:2: $HASH real note"

echo "== 21. trees the gate does not judge =="
mkrepo
mkdir -p "$R/marketplace/plugins/claude-hud/dist"
printf 'f();\n// upstream note\n' > "$R/marketplace/plugins/claude-hud/dist/x.js"
stage; want "a comment in a vendor row's tree is not judged" 0
mkrepo
mkdir -p "$R/marketplace/plugins/himmel-ops"
printf 'f();\n// own note\n' > "$R/marketplace/plugins/himmel-ops/x.js"
stage; refused_at "the same comment in a tree of ours is refused" "marketplace/plugins/himmel-ops/x.js:2: // own note"
mkrepo
mkdir -p "$R/scripts/guardrails/git-env-scrub-cases"
printf 'echo x\n%s case input\n' "$HASH" > "$R/scripts/guardrails/git-env-scrub-cases/x.sh"
stage; want "a scrub case whose comment is the input is not judged" 0
KEY="HIMM""EL-12"
OUT="$(printf '+++ b/marketplace/plugins/claude-hud/dist/x.js\n@@ -0,0 +1 @@\n+f(); // see %s here\n' "$KEY" | awk -f "$SELF_DIR/ticket-refs.awk" -v allow="$SELF_DIR/ticket-ref-allow.tsv" -v mode=diff 2>&1)"; RC=$?
refused_at "a vendor row leaves the ticket key refusal in force" "ticket id"
OUT="$(printf 'marketplace/plugins/claude-hud/dist/x.js\nsrc/a.sh\n' | awk -f "$SELF_DIR/ticket-refs.awk" -v allow="$SELF_DIR/ticket-ref-allow.tsv" -v mode=comment-exempt 2>&1)"
if [ "$OUT" = "marketplace/plugins/claude-hud/dist/x.js" ]; then pass "comment-exempt lists the vendor tree and nothing else"; else fail "comment-exempt printed: $OUT"; fi
OUT="$(printf 'marketplace/plugins/claude-hud/dist/x.js\n' | awk -f "$SELF_DIR/ticket-refs.awk" -v allow="$SELF_DIR/ticket-ref-allow.tsv" -v mode=exempt 2>&1)"
if [ -z "$OUT" ]; then pass "exempt keeps the vendor tree under the other refusals"; else fail "exempt printed: $OUT"; fi

echo "== 22. the leading comment block is capped at three lines =="
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n\necho n\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; want "three leading lines in a new file" 0
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s four\n\necho n\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; refused_at "a fourth leading line in a new file" "src/n.sh:5: $HASH four"
mkrepo
printf '%s!/usr/bin/env bash\n%s Copyright (c) 2026 Example, MIT license\n%s shellcheck disable=SC2086\n%s https://example.invalid/spec\n%s one\n%s two\n%s three\n\necho n\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; want "a shebang, a license, a pragma and a link keep their three prose lines" 0
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n%s Copyright (c) 2026 Example, MIT license\n%s two\n%s three\n%s four\necho n\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; refused_at "a kept line between prose lines does not widen the budget" "src/n.sh:6: $HASH four"
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n\n%s two\n\n%s three\n%s four\necho n\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; refused_at "blank lines inside the leading block do not reset the budget" "src/n.sh:7: $HASH four"
mkrepo
printf '// one\n// two\n// three\n// four\nconsole.log(1);\n' > "$R/src/n.mjs"; stage; refused_at "a fourth leading line in a JS file" "src/n.mjs:4: // four"
mkrepo
printf '/** Returns the sum. */\n// one\n// two\n// three\nexport const f = (a, b) => a + b;\n' > "$R/src/n.mjs"; stage; want "a doc block does not use the JS file's three lines" 0
mkrepo
printf '%s one\n%s two\n%s three\n%s four\nx = 1\n' "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.py"; stage; refused_at "a fourth leading line in a Python file" "src/n.py:4: $HASH four"
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\necho n\n%s body\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/n.sh"; stage; refused_at "the budget does not cover a comment after the first code line" "src/n.sh:6: $HASH body"
verbose_base() {
    mkrepo
    printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s four\n%s five\n%s six\n\necho v\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/v.sh"
    rows src/a.sh 2 > "$R/$BL"
    git -C "$R" add -A
    git -C "$R" commit -q -m verbose
}
verbose_base
printf 'echo more\n' >> "$R/src/v.sh"; stage; want "a verbose header the change leaves alone passes" 0
verbose_base
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s four\n%s five\n%s six\n%s seven\n\necho v\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/v.sh"; stage; refused_at "a verbose header cannot gain a line" "src/v.sh: 4 comment lines outside the keep list"
verbose_base
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s four\n\necho v\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/v.sh"; stage; want "a verbose header can shrink" 0

echo "== 23. --code-re and --proposed =="
mkrepo
mkdir -p "$T/outside"
OUT="$(cd "$T/outside" && bash "$R/scripts/lint/check-new-comments.sh" --code-re 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = '\.(sh|bash|zsh|ps1|psm1|py|js|mjs|cjs|ts|tsx|mts|cts|yml|yaml|sql|css|awk)$|(^|/)[^./]+$' ]; then pass "--code-re prints CODE_RE from a directory outside any repo"; else fail "--code-re outside a repo -> rc=$RC: $OUT"; fi
OUT="$(cd "$R" && bash scripts/lint/check-new-comments.sh --code-re --staged 2>&1)"; RC=$?
want "--code-re takes no other mode" 2
propose() {
    local path="$1" file="$T/proposed.$N"
    cat > "$file"
    OUT="$(cd "$R" && bash scripts/lint/check-new-comments.sh --proposed "$path" "$file" 2>&1)"; RC=$?
}
mkrepo
{ cat "$R/src/a.sh"; printf '%s print it again\necho again\n' "$HASH"; } > "$T/in"; propose src/a.sh < "$T/in"
if [ "$RC" -eq 1 ] && has "src/a.sh: 3 comment lines outside the keep list, the base's version of the file holds 2" && has "src/a.sh:6: $HASH print it again" && has "commit message" && has "code-comments.md"; then pass "--proposed refuses an added comment with the finding, the line and the remedy"; else fail "--proposed refuse -> rc=$RC: $OUT"; fi
mkrepo
{ cat "$R/src/a.sh"; printf 'echo again\n'; } > "$T/in"; propose src/a.sh < "$T/in"
want "--proposed allows an edit that adds no comment" 0
mkrepo
{ cat "$R/src/a.sh"; printf '%s print it again\n' "$HASH"; } > "$T/in"; propose README.md < "$T/in"
want "--proposed does not judge a path outside the code files" 0
mkrepo
printf 'echo x\n%s one\n' "$HASH" > "$T/in"; propose src/new.sh < "$T/in"
if [ "$RC" -eq 1 ] && has "src/new.sh: 1 comment lines outside the keep list, the base's version of the file holds 0"; then pass "--proposed refuses a comment in a new file"; else fail "--proposed new file -> rc=$RC: $OUT"; fi
mkrepo
printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s four\n%s five\n%s six\n\necho v\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$R/src/v.sh"
{ cat "$R/src/v.sh"; printf 'echo more\n'; } > "$T/in"; propose src/v.sh < "$T/in"
want "--proposed passes a file already over its limit when the edit adds no comment" 0
mkrepo
{ cat "$R/src/a.sh"; printf '%s print it again\n' "$HASH"; } > "$R/src/a.sh.new"
mv "$R/src/a.sh.new" "$R/src/a.sh"
{ cat "$R/src/a.sh"; printf 'echo more\n'; } > "$T/in"; propose src/a.sh < "$T/in"
want "--proposed passes when the working file already holds the comment" 0
mkrepo
{ cat "$R/src/a.sh"; printf '%s print it again\n' "$HASH"; } > "$R/src/a.sh.new"
mv "$R/src/a.sh.new" "$R/src/a.sh"
{ cat "$R/src/a.sh"; printf '%s and another\n' "$HASH"; } > "$T/in"; propose src/a.sh < "$T/in"
want "--proposed refuses a further comment on a file already over its limit" 1
mkrepo
git -C "$R" rm -q --cached "$BL"
rm -f "$R/$BL"
git -C "$R" commit -q -m nobl
{ cat "$R/src/a.sh"; printf '%s print it again\n' "$HASH"; } > "$T/in"; propose src/a.sh < "$T/in"
want "--proposed with no baseline at HEAD or in the index cannot evaluate" 2
mkrepo
printf '%s print it again\necho again\n' "$HASH" >> "$R/src/a.sh"
stage
if [ "$RC" -eq 1 ] && has "commit message"; then pass "a --staged refusal carries the commit-message line"; else fail "--staged remedy -> rc=$RC: $OUT"; fi

echo "== 24. YAML comments =="
mkrepo
CRE="$(cd "$R" && bash scripts/lint/check-new-comments.sh --code-re 2>&1)"
case "$CRE" in *'yml|yaml|'*) pass "--code-re matches .yml and .yaml" ;; *) fail "--code-re lacks yml|yaml: $CRE" ;; esac
printf 'name: x\non: push\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '%s restates the next line\njobs: {}\n' "$HASH" >> "$R/src/w.yml"; stage
if [ "$RC" -eq 1 ] && has "src/w.yml:3: $HASH restates the next line"; then pass "new prose comment in a .yml refused with path:line"; else fail "yml comment -> rc=$RC: $OUT"; fi
mkrepo
printf 'name: x\n' > "$R/src/w.yaml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf 'k: v %s trailing prose\n' "$HASH" >> "$R/src/w.yaml"; stage; want "new trailing comment in a .yaml refused" 1
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  - uses: actions/checkout@0123456789abcdef0123456789abcdef01234567 %s v4.2.2\n' "$HASH" >> "$R/src/w.yml"; stage; want "SHA-pin version tag passes" 0
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  - uses: actions/checkout@abc123 %s v4.2.2\n' "$HASH" >> "$R/src/w.yml"; stage; want "a version tag after a short ref is refused" 1
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf 'url: https://example.test%sfrag\nkey: foo%sbar\ncolor: a%sfff\n' "$HASH" "$HASH" "$HASH" >> "$R/src/w.yml"; stage; want "a # with no preceding whitespace is not a comment" 0
mkrepo
printf 'name: x\n%s old note\n' "$HASH" > "$R/src/old.yaml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf 'more: 1\n' >> "$R/src/old.yaml"; stage; want "existing YAML comments at the base count pass" 0
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  body: |\n    %s Heading\n\n    text\n' "$HASH" >> "$R/src/w.yml"; stage; want "a # line inside a block scalar is content" 0
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  body: |\n    text\n  %s prose after dedent\n' "$HASH" >> "$R/src/w.yml"; stage; want "a comment after the block scalar dedents is refused" 1
mkrepo
printf 'name: x\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf "name: don't merge  %s prose\n" "$HASH" >> "$R/src/w.yml"; stage; want "an apostrophe in a plain scalar does not hide a trailing comment" 1
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '      - run: |\n          echo hi\n        %s why env is set\n        env:\n          FOO: bar\n' "$HASH" >> "$R/src/w.yml"; stage; want "a comment at the key indent after a sequence-item block scalar is refused" 1
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  note: x@0123456789abcdef0123456789abcdef01234567 %s v2 explains retry\n' "$HASH" >> "$R/src/w.yml"; stage; want "a version-looking comment on a non-uses line is refused" 1
mkrepo
printf 'steps:\n' > "$R/src/w.yml"; git -C "$R" add -A; git -C "$R" commit -q -m y
printf '  - uses: actions/checkout@0123456789abcdef0123456789abcdef01234567 %s v4.2.2 and more prose\n' "$HASH" >> "$R/src/w.yml"; stage; want "a pin tag followed by prose is refused" 1

echo "== 25. a comment inside a YAML run block counts =="
YW='name: x\njobs:\n  a:\n    steps:\n'
mkrepo
printf "${YW}      - run: |\n          echo hi\n          %s narrate the loop\n          echo bye\n" "$HASH" > "$R/src/w.yml"; stage; want "a comment in a run block is refused" 1
mkrepo
printf "${YW}      - run: |\n          echo hi\n          echo bye  %s narrate the loop\n" "$HASH" > "$R/src/w.yml"; stage; want "a trailing comment in a run block is refused" 1
mkrepo
{ printf '%b' "$YW"; printf '      - run: |\n          echo hi\n          echo bye\n'; } > "$R/src/w.yml"; stage; want "a run block without a comment passes" 0
mkrepo
printf "${YW}      - run: |\n          %s shellcheck disable=SC2086\n          echo \$x\n" "$HASH" > "$R/src/w.yml"; stage; want "a directive in a run block passes" 0
mkrepo
printf "${YW}      - run: |\n          cat <<EOF\n          %s not a comment\n          EOF\n" "$HASH" > "$R/src/w.yml"; stage; want "heredoc text in a run block passes" 0
mkrepo
printf "${YW}      - run: |\n          echo \"a %s b\"\n          echo \$%s\n" "$HASH" "$HASH" > "$R/src/w.yml"; stage; want "a hash inside a string in a run block passes" 0
mkrepo
printf "${YW}      - name: x\n        with:\n          body: |\n            %s Heading\n" "$HASH" > "$R/src/w.yml"; stage; want "a hash in a non-run block scalar passes" 0
mkrepo
{ printf '%b' "$YW"; printf '      - run: |\n          echo hi\n        env:\n          FOO: bar\n'; } > "$R/src/w.yml"; stage; want "a run block that ends is left" 0

echo "== 26. the keep list is anchored at the comment start =="
mkrepo
printf 'echo x %s increment x now (see https://example.invalid/x)\n' "$HASH" >> "$R/src/a.sh"; stage; want "a link inside a sentence is counted" 1
mkrepo
printf '%s set y to license: MIT\necho y\n' "$HASH" >> "$R/src/a.sh"; stage; want "license: inside a sentence is counted" 1
mkrepo
printf 'echo hi %s loop over things prim-ok: foo\n' "$HASH" >> "$R/src/a.sh"; stage; want "a -ok marker inside a sentence is counted" 1
mkrepo
printf 'x = 1  %s fix it later noqa\n' "$HASH" > "$R/src/n.py"; stage; want "noqa inside a sentence is counted" 1
mkrepo
printf 'x = 1  %s noqa: E501\n' "$HASH" > "$R/src/n.py"; stage; want "a leading noqa passes" 0
mkrepo
printf 'echo hi %s prim-ok: reason\n' "$HASH" >> "$R/src/a.sh"; stage; want "a leading -ok marker passes" 0
mkrepo
printf '%s https://example.invalid/x\necho u\n' "$HASH" >> "$R/src/a.sh"; stage; want "a bare link passes" 0
mkrepo
printf '%s see https://example.invalid/x\necho u\n' "$HASH" >> "$R/src/a.sh"; stage; want "a see-link passes" 0
mkrepo
printf '%s Copyright (c) 2026 Example\necho u\n' "$HASH" >> "$R/src/a.sh"; stage; want "a leading copyright passes" 0
mkrepo
printf 'const u = 1;\n/*\n * Copyright (c) 2026 Example\n * SPDX-License-Identifier: MIT\n */\n' > "$R/src/k.js"; stage; want "the unstarred block lines are still counted" 1
case "$OUT" in *Copyright*|*SPDX*) fail "a starred license line is listed: $OUT" ;; *) pass "no starred license line is listed" ;; esac

mkrepo
printf '%s loop over the rows and add one (https://example.invalid/x)\necho u\n' "$HASH" >> "$R/src/a.sh"; stage; want "narration that carries a link is refused" 1
mkrepo
printf "${YW}      - run: |\n          echo it%ss\n          %s hidden by the open quote\n      - name: b\n" "$SQ" "$HASH" > "$R/src/w.yml"; stage; want "an open quote does not hide a comment in a run block" 1
mkrepo
for i in 1 2 3; do printf 'echo %s  %s loop over the rows (https://example.invalid/x)\n' "$i" "$HASH"; done > "$R/src/old.sh"
printf 'echo n  %s narrate prim-ok: x\n' "$HASH" >> "$R/src/old.sh"
git -C "$R" add -A; git -C "$R" commit -q -m old
echo 'echo more' >> "$R/src/old.sh"; stage; want "comments the stricter rules count do not bill a change that adds none" 0

echo "== 27. evidence driver header fields =="
header() {
    printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n' "$HASH" "$HASH" "$HASH" "$HASH"
    for k in evidence verify mutate not-shown size tools capture; do printf '%s %s: value\n' "$HASH" "$k"; done
    printf 'set -u\n'
}
driver() {
    mkrepo
    mkdir -p "$R/scripts/evidence/drivers/himmel"
    DRV="$R/scripts/evidence/drivers/himmel/1.sh"
}
driver; header > "$DRV"; stage; want "a driver's header fields pass without a link" 0
driver; { header; printf '%s evidence: after the code\n' "$HASH"; } > "$DRV"; stage; want "a header field after the first code line is counted" 1
driver; printf '%s!/usr/bin/env bash\n%s one\n%s two\n%s three\n%s narrate: the next line\nset -u\n' "$HASH" "$HASH" "$HASH" "$HASH" "$HASH" > "$DRV"; stage; want "an unknown field in a driver header is counted" 1
mkrepo
header > "$R/src/n.sh"; stage; want "the same fields outside the drivers are counted" 1

echo "== 28. SQL, CSS, awk and extensionless scripts =="
added() {
    mkrepo
    printf '%b' "$2" > "$R/src/$1"
    stage
    want "$3" "$4"
}
added q.sql 'SELECT 1;\n-- restates the query\n' "a -- line in SQL is refused" 1
added q.sql 'SELECT 1; -- restates\n' "a trailing -- in SQL is refused" 1
added q.sql 'SELECT 1;\n/* restates\n   the query */\n' "a block comment in SQL is refused" 1
added q.sql "SELECT 'a -- b', 'c /* d', 'it''s # e', \"f--g\";\\n" "comment marks inside SQL strings pass" 0
added q.sql "SELECT 'a\\0134' AS x; -- note\\n" "a backslash in a SQL string escapes nothing" 1
added q.sql '-- https://example.invalid/x\nSELECT 1;\n' "a link line in SQL passes" 0
added q.sql "SELECT \$\$-- generated output\$\$, \$q\$/* x \$q\$;\\n" "comment marks inside SQL dollar quotes pass" 0
added q.sql "SELECT \$\$x\$\$; -- note\\n" "a comment after a SQL dollar quote is refused" 1
added s.css 'a { color: red; }\n/* restates */\n' "a block comment in CSS is refused" 1
added s.css 'a { color: red; } /* restates */\n' "a trailing comment in CSS is refused" 1
added s.css 'a::after { content: "/* # -- //"; }\nb { background: url(//x/y.png); }\n' "comment marks inside CSS strings and urls pass" 0
added s.css 'a { x: 1; }\n/* stylelint-disable */\n' "a CSS lint directive passes" 0
added p.awk '{ n++ }\n# restates the rule\n' "a comment in awk is refused" 1
added p.awk '{ n++ }# restates\n' "a trailing awk comment with no space is refused" 1
added p.awk '/[ #]/ { sub(/ #.*/, ""); print "a # b" }\n' "a hash in an awk regex or string passes" 0
added tool '#!/usr/bin/env bash\necho n\n# restates\n' "a comment in an extensionless bash script is refused" 1
added tool '#!/usr/bin/env node\nf();\n// restates\n' "a comment in an extensionless node script is refused" 1
added tool '#!/usr/bin/env python3\nx = """\n# not one\n"""\n' "a docstring in an extensionless python script passes" 0
added NOTES 'Title\n# not a script\n' "an extensionless file without a shebang is not judged" 0
mkrepo
printf '%s!/usr/bin/env bash\necho n\n%s restates\n' "$HASH" "$HASH" > "$T/in"; propose src/tool < "$T/in"; want "--proposed judges an extensionless script" 1

echo
echo "test-check-new-comments: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

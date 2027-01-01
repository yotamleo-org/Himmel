#!/usr/bin/env bash
# test-check-swallowed-errors.sh — tests for scripts/lint/check-swallowed-errors.sh.
# shellcheck disable=SC2016  # fixture lines are literal shell text, never expanded
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
LINT="$SELF_DIR/check-swallowed-errors.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$LINT" ]; then
    echo "FAIL: $LINT does not exist yet (RED)"
    exit 1
fi

T="$(mktemp -d "${TMPDIR:-/tmp}/swallowed-lint.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
# shellcheck disable=SC2016  # the fixture lines are literal shell, never expanded
L_DEVNULL='ledger="${CR_LEDGER:-$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl}"'
L_TRUE="_raw=\$(printf '%s' \"\$_fm\" | sed -n 's/^ticket:[[:space:]]*//p' | head -1) || true"
L_ZERO='last="$(stat -c %Y "$stamp" 2>/dev/null || echo 0)"'  # gnu-ok: fixture text only, never run
L_EMPTY_LIST='rows=$(cat "$reg" || echo [])'

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
g() { git -C "$R" "$@"; }
commit() { g add -A && g commit -qm "$1" --allow-empty; }
newrepo() { R="$T/$1"; mkdir -p "$R" && g init -q -b main; }
{ git config --global user.name tester && git config --global user.email tester@example.com; } || { echo "git fixture failed" >&2; exit 1; }

newroot() { { newrepo "$1" && commit base && g tag base; } || { echo "git fixture failed" >&2; exit 1; }; }
put() { local p="$1"; shift; mkdir -p "$R/$(dirname "$p")"; printf '%s\n' "$@" > "$R/$p"; }
run() {
    { g reset -q --soft base && commit change; } || { OUT="fixture commit failed"; RC=99; return; }
    OUT="$(cd "$R" && bash "$LINT" --range base "$@" 2>&1)"; RC=$?
}
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

expect_flag() {
    newroot "$1"; put scripts/hooks/g.sh '#!/usr/bin/env bash' "$3"
    run --all
    if [ "$RC" -eq 1 ] && has "scripts/hooks/g.sh:2" && has "$2"; then pass "$1 refused"; else fail "$1 -> rc=$RC: $OUT"; fi
}
expect_flag "devnull-in-cmdsub" cmdsub-devnull "$L_DEVNULL"
expect_flag "true-after-read"   true-after-read "$L_TRUE"
expect_flag "echo-0-default"    default-zero "$L_ZERO"
expect_flag "echo-[]-default"   default-zero "$L_EMPTY_LIST"

newroot allow
put scripts/cr/a.sh '#!/usr/bin/env bash' "$L_ZERO # swallow-ok: stamp may be absent" \
    '# swallow-ok: ledger path is advisory' "$L_DEVNULL"
run --all
if [ "$RC" -eq 0 ]; then pass "swallow-ok exempts its line and the next"; else fail "allowlist -> rc=$RC: $OUT"; fi

newroot idle
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'echo one # swallow-ok: nothing fails here' '# swallow-ok: nothing fails below' 'echo two' \
    '# swallow-ok: an empty line follows' '' '# swallow-ok: the line has its own mark' "$L_DEVNULL # swallow-ok: an absent ledger is fine" \
    'a="$(cat x 2>/dev/null)" || return 1 # swallow-ok: the line leaves' '# swallow-ok: the file ends here'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2: idle-mark" && has "g.sh:3: idle-mark" && has "g.sh:5: idle-mark" && has "g.sh:7: idle-mark" && ! has "g.sh:8" && has "g.sh:9: idle-mark" && has "g.sh:10: idle-mark"; then pass "a mark that exempts nothing is refused"; else fail "idle mark -> rc=$RC: $OUT"; fi
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'a="$(cat x 2>/dev/null)" || a="" # swallow-ok: an empty text is refused below (exit 2)' \
    'echo "mark it: # swallow-ok: <reason>"' '# a line with swallow-ok: in the middle of a sentence'
run --all
if [ "$RC" -eq 0 ]; then pass "a mark is judged without its own words, and a text about marks is no mark"; else fail "words of a mark -> rc=$RC: $OUT"; fi

newroot harmless
GET='x="$(cat f 2>/dev/null)"'
form() {
    local want="$1" label="$2"; shift 2
    put scripts/hooks/g.sh '#!/usr/bin/env bash' "$@"; run --all
    if [ "$RC" -eq "$want" ] && { [ "$want" -eq 0 ] || has "scripts/hooks/g.sh:2: "; }; then pass "$label"; else fail "$label -> rc=$RC: $OUT"; fi
}
near() {
    form 1 "$@"; run
    if [ "$RC" -eq 1 ] && has "scripts/hooks/g.sh:2: "; then pass "$1, as GitHub runs it"; else fail "$1, as GitHub runs it -> rc=$RC: $OUT"; fi
}
form 0 "read -d '' of a heredoc ends with a failure by itself" "IFS= read -r -d '' x <<'EOF' || true" 'text' 'EOF'
form 0 "read -d '' of the input ends with a failure by itself" "IFS= read -r -d '' x 2>/dev/null || :"
form 0 "a note at read -d '' of the input may stay" "IFS= read -r -d '' x || true  # swallow-ok: it ends with a failure by itself"
near "read -d '' of a file that may be missing is refused" "IFS= read -r -d '' x < f || true" '[ -n "$x" ] || return 0'
near "a read of one line is refused" 'IFS= read -r x || true' '[ -n "$x" ] || return 0'
near "a command beside read -d '' is refused" "y=\"\$(cat f)\" || true; read -r -d '' x || true" '[ -n "$y" ] || return 0'
form 0 "a code that is kept and read" "$GET || rc=\$?" '[ "$rc" = 0 ] || return 1'
form 0 "a code that is kept and read on the line" "$GET || cat_rc=\$?; [ \"\$cat_rc\" = 0 ] || return 1"
near "a code that nobody reads is refused" "$GET || rc=\$?" '[ -n "$x" ] || return 0'
near "a code that only a comment names is refused" "$GET || rc=\$?" '# $rc is not read' '[ -n "$x" ] || return 0'
form 0 "a named refusal" "$GET || die \"cannot read f\""
form 0 "a named refusal in braces" "$GET || { refuse \"cannot read f\"; }"
near "a note instead of a refusal is refused" "$GET || note \"cannot read f\"" '[ -n "$x" ] || return 0'
near "a flag that nobody reads is refused" "$GET || bad=1" '[ -n "$x" ] || return 0'
form 0 "a flag that is read" "$GET || bad=1" '[ "$bad" = 0 ] || return 1'
near "a command whose name only begins like a refusal is refused" "$GET || die_later" '[ -n "$x" ] || return 0'
form 0 "a value that says unknown" "$GET || x='?'"
near "a value that looks like an answer is refused" "$GET || x=none" '[ -n "$x" ] || return 0'
form 0 "an empty value that is refused" "$GET || x=''" '[ -n "$x" ] || return 1'
form 0 "an empty value that is refused after a comment" "$GET" '# the file is ours' '[ -z "$x" ] && { echo "no f" >&2; exit 1; }'
form 0 "an empty value that an if refuses" "$GET || x=''" 'if [ -z "$x" ]; then' '    return 1' 'fi'
near "a failed read that looks clean is refused" 'x="$(git status --porcelain 2>/dev/null)" || x=""' '[ -n "$x" ] && return 1'
near "a failed read that looks clean to an if is refused" 'x="$(git status --porcelain 2>/dev/null)" || x=""' 'if [ -n "$x" ]; then' '    return 1' 'fi'
near "an empty value that passes is refused" "$GET || x=''" '[ -z "$x" ] || return 1'
near "an empty value that leaves with success is refused" "$GET || x=''" '[ -n "$x" ] || return 0'
near "an empty value that is used before the test is refused" "$GET || x=''" 'drop <<<"$x"' '[ -n "$x" ] || return 1'
form 1 "a value that is set again before the test is refused" "$GET || x=''" 'x=1' '[ -n "$x" ] || return 1'
form 1 "a test that another test can skip is refused" "$GET || x=''" '[ -z "$y" ] || [ -n "$x" ] || return 1'
near "a test of another value is refused" "$GET || x=''" '[ -n "$xy" ] || return 1' '[ -n "$x" ] || return 0'

newroot ignored
put scripts/hooks/c.sh '#!/usr/bin/env bash' "# $L_ZERO"
put scripts/hooks/test-x.sh '#!/usr/bin/env bash' "$L_ZERO"
put scripts/ci/fixtures/f.sh '#!/usr/bin/env bash' "$L_ZERO"
run --all
if [ "$RC" -eq 0 ]; then pass "comments, tests and fixtures ignored"; else fail "ignored -> rc=$RC: $OUT"; fi

newroot masked
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'local a="$(cat x 2>/dev/null)"; rc=$?' 'b="$(cat x 2>/dev/null || exit 1)"' \
    '[ -z "$(cat x 2>/dev/null)" ] || return 1' 'local d; d="$(cat x 2>/dev/null)" || return 1'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3" && has "g.sh:4" && ! has "g.sh:5"; then pass "a result that local, a subshell or an emptiness test hides is refused"; else fail "masked -> rc=$RC: $OUT"; fi

put scripts/hooks/g.sh '#!/usr/bin/env bash' 'printf "%s\n" "$(cat x 2>/dev/null)" || return 1' 'note "$(cat x 2>/dev/null)"; rc=$?' 'ok && d="$(cat x 2>/dev/null)" || return 1' \
    'case "$k" in a) d="$(cat x 2>/dev/null)" || return 1 ;; esac'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3" && ! has "g.sh:4" && ! has "g.sh:5"; then pass "a look at the command around a read is no look at the read"; else fail "around a read -> rc=$RC: $OUT"; fi

put scripts/hooks/g.sh '#!/usr/bin/env bash' 'D="$(cat x 2>/dev/null)" printenv D; rc=$?' 'D=$(cat x 2>/dev/null) run "$D" || return 1' 'D="a $(cat x 2>/dev/null) b" E=1 run || exit 1' \
    'if D="$(cat x 2>/dev/null)" run; then ok; fi' 'D="$(cat x 2>/dev/null)" E="$(date)" || return 1'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3" && has "g.sh:4" && has "g.sh:5" && has "g.sh:6"; then pass "a look at the command behind an assignment is no look at the read"; else fail "before a command -> rc=$RC: $OUT"; fi

put scripts/hooks/g.sh '#!/usr/bin/env bash' 'D="$(cat x 2>/dev/null)" 2>&1 printenv D; rc=$?' 'D=$(cat x 2>/dev/null) >"$a b" <y run || return 1' \
    'D="$(cat x 2>/dev/null)$(date)" || return 1' 'D=$(cat x 2>/dev/null)-$(date) || return 1' 'D="$(cat x 2>/dev/null)$((n + 1))" || return 1'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3" && has "g.sh:4" && has "g.sh:5" && ! has "g.sh:6"; then pass "a redirection before the command and a second read in the word hide the first read"; else fail "redirection or second read -> rc=$RC: $OUT"; fi

newroot handled
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'a="$(cat x 2>/dev/null)" || return 1' 'b="$(cat x 2>/dev/null)"; rc=$?' \
    'e="a $(cat x 2>/dev/null) b" || return 1' 'f=$(cat x 2>/dev/null) || { note "$(date) no" >&2; return 1; }' 'if g=$(cat "$x" 2>/dev/null) && ok; then run; else exit 1; fi' \
    'if ! c="$(cat x 2>/dev/null)"; then exit 1; fi' 'd="$(cat x 2>/dev/null)" || { echo no >&2; exit 2; }'
run --all
if [ "$RC" -eq 0 ]; then pass "a line that looks at the result is clean"; else fail "handled -> rc=$RC: $OUT"; fi
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'a="$(cat x 2>/dev/null)"; b="$(cat y 2>/dev/null)" || return 1' 'a="$(cat x 2>/dev/null)"; b="$(cat y 2>/dev/null)"; rc=$?' \
    'a="$(cat x 2>/dev/null)" || return 1; b="$(cat y 2>/dev/null)"; rc=$?' \
    "a=\"\$(grep -F '(' x 2>/dev/null)\" || return 1; b=\"\$(cat y 2>/dev/null)\"" \
    'a="$(cat x 2>/dev/null)" || { echo "this would exit 1"; a=""; }' \
    'guest "c=\$(jq -r .x f 2>/dev/null); [ -n \"\$c\" ] || echo none"' \
    'n=$(vm_ssh "find . -name x 2>/dev/null | wc -l" | tr -d " ")' \
    'sum="$(cat x 2>/dev/null | jq -s --arg n "$(date)" '"'"
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3" && ! has "g.sh:4" && has "g.sh:5" && has "g.sh:6" && has "g.sh:7" && has "g.sh:8" && has "g.sh:9"; then pass "a check of the second read does not cover the first"; else fail "two reads -> rc=$RC: $OUT"; fi
put scripts/hooks/g.sh '#!/usr/bin/env bash' 'a="$(cat x 2>/dev/null)" || return 0' 'b="$(cat x 2>/dev/null)" || continue'
run --all
if [ "$RC" -eq 1 ] && has "g.sh:2" && has "g.sh:3"; then pass "a silent way out is refused"; else fail "silent way out -> rc=$RC: $OUT"; fi

newroot fine
fine() {
    local want="$1" label="$2" file="$3" line="$4"; shift 4
    put "$file" "$@"; run
    if [ "$RC" -eq "$want" ] && { [ "$want" -eq 0 ] || has "$file:$line: "; }; then pass "$label"; else fail "$label -> rc=$RC: $OUT"; fi
}
sh_fine() { local want="$1" label="$2"; shift 2; fine "$want" "$label" scripts/x/a.sh 3 '#!/usr/bin/env bash' 'set -uo pipefail' "$@"; }
ts_fine() { local want="$1" label="$2" line="$3"; shift 3; fine "$want" "$label" scripts/x/a.ts "$line" "$@"; }
READ='x="$(jq -r .x f 2>/dev/null)" || x=""'
LIST='while IFS= read -r p; do all+=("$p"); done < <(find . -name package.json)'
sh_fine 1 "an empty answer that leaves as fine" "$READ" '[ -n "$x" ] || return 0'
sh_fine 1 "an empty answer that leaves as fine, said the other way" "$READ" '[ -z "$x" ] && { echo none; return 0; }'
sh_fine 0 "an empty answer that says it is unknown" "$READ" '[ -n "$x" ] || { echo unknown; return 0; }'
sh_fine 1 "a tool name that could not be read lets the call through" "$READ" 'case "$x" in Edit|Write) ;; *) exit 0 ;; esac'
sh_fine 0 "a tool name that could not be read is refused" "$READ" 'case "$x" in Edit|Write) ;; *) exit 1 ;; esac'
sh_fine 1 "an empty answer skips the step in silence" "$READ" 'if [ -n "$x" ]; then' '    run "$x"' 'fi' 'echo done'
sh_fine 0 "an empty answer has its own way" "$READ" 'if [ -n "$x" ]; then' '    run "$x"' 'else' '    note' 'fi'
sh_fine 1 "a count that could not be read is zero" "$READ" 'if [ "$x" -gt 0 ]; then echo red; fi'
sh_fine 1 "two values that could not be read are equal" 'if [ "$(cat a 2>/dev/null)" != "$x" ]; then' '    drop b' 'fi'
sh_fine 1 "two reads that both fail are equal" 'if [ "$(rest "$a")" != "$(rest "$b")" ]; then' '    bad=1' 'fi'
sh_fine 0 "two reads with a text beside them are never both empty" 'if [ "$(rest "$a") $mode" != "$(rest "$b")" ]; then' '    bad=1' 'fi'
sh_fine 1 "a list whose command failed is an empty list" "$LIST" 'audit'
sh_fine 0 "a list that is counted before it is used" "$LIST" '[ "${#all[@]}" -gt 0 ] || die "no package.json"'
sh_fine 1 "a list into grep -q, which leaves early" 'if printf "%s\n" "$list" | grep -qxF -- "$f"; then' '    own=1' 'fi'
sh_fine 1 "a list that is fed on" "$READ" 'while IFS= read -r n; do drop "$n"; done <<<"$x"'
sh_fine 0 "a value that is only shown" "$READ" 'echo "host $x"'
sh_fine 0 "a text of its own, searched" 'x="$(printf "%s\n" "$list" | grep -v "^#" || true)"' '[ -n "$x" ] || return 0'
put scripts/x/a.sh '#!/usr/bin/env bash' 'echo ok'
ts_fine 1 "TypeScript: a file that could not be read hides nothing" 2 'let raw = "";' 'try { raw = readFileSync(join(root, "names"), "utf8"); } catch { }' 'serve(raw);'
ts_fine 1 "TypeScript: a list that could not be read is empty" 4 'try {' '  return JSON.parse(readFileSync(list, "utf8"));' '} catch {' '  return [];' '}'
ts_fine 0 "TypeScript: a clean-up that fails" 1 'try { unlinkSync(tmp); } catch { }' 'done();'
ts_fine 0 "TypeScript: a failed read that is told" 1 'let raw;' 'try { raw = readFileSync(f, "utf8"); }' 'catch { raw = undefined; }' 'if (raw === undefined) return { state: "unread" };'
ts_fine 1 "TypeScript: a failed read that nobody tells" 3 'let raw;' 'try { raw = readFileSync(f, "utf8"); }' 'catch { raw = undefined; }' 'serve(raw);'
ts_fine 1 "TypeScript: a catch on one line that sets an empty text" 2 'let raw;' 'try { raw = readFileSync(f, "utf8"); } catch { raw = ""; }' 'serve(raw);'

newrepo notes || exit 1
put scripts/x/a.sh '#!/usr/bin/env bash' "$READ # swallow-ok: no f, no x" '[ -n "$x" ] || return 0' '# swallow-ok: no g, no y' 'y="$(jq -r .y g 2>/dev/null)" || y=""' '[ -n "$y" ] || return 0'
put scripts/x/a.mjs 'try { a = read(); } catch { // swallow-ok: no list yet' '  return [];' '}'
{ commit base && g tag base; } || exit 1
put scripts/x/a.sh '#!/usr/bin/env bash' "$READ" '[ -n "$x" ] || return 0' 'y="$(jq -r .y g 2>/dev/null)" || y=""' '[ -n "$y" ] || return 0'
put scripts/x/a.mjs 'try { a = read(); } catch {' '  return [];' '}'
run
if [ "$RC" -eq 0 ]; then pass "a note may go from an old line"; else fail "old notes -> rc=$RC: $OUT"; fi
put scripts/x/a.sh '#!/usr/bin/env bash' 'x="$(jq -r .z f 2>/dev/null)" || x=""' '[ -n "$x" ] || return 0'
run
if [ "$RC" -eq 1 ] && has "a.sh:2: cmdsub-devnull"; then pass "a changed line is judged also where a note was"; else fail "changed line -> rc=$RC: $OUT"; fi

newrepo range || { echo "git fixture failed" >&2; exit 1; }
put scripts/t3/old.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
put scripts/x/old.mjs 'let a;' 'try { a = read(); } catch { a = null; }' 'export const b = 1;'
commit base || exit 1
judged() {
    local want="$1" name="$2"; shift 2
    commit change || { fail "$name: fixture commit"; return; }
    OUT="$(cd "$R" && bash "$LINT" --range main --all 2>&1)"; RC=$?
    local w ok=1
    [ "$RC" -eq "$want" ] || ok=0
    for w in "$@"; do has "$w" || ok=0; done
    if [ "$ok" = 1 ]; then pass "--range: $name"; else fail "--range: $name -> rc=$RC: $OUT"; fi
    g checkout -q -f main && g branch -q -D t && g checkout -q -b t
}
g checkout -q -b t
put scripts/cleanup/retire-map-jobs.sh '#!/usr/bin/env bash' "flows=\"\$(jq -r '.flows[]?.name // empty' \"\$registry\" 2>/dev/null)\" || return 0"
judged 1 "the swallowed line of an earlier miss is refused outside the four old folders" "scripts/cleanup/retire-map-jobs.sh:2: cmdsub-devnull"
put scripts/t3/guard-answer.sh '#!/usr/bin/env bash' 'dec="$(printf '"'%s'"' "$out" | jq -r '"'.hookSpecificOutput.permissionDecision // empty'"' 2>/dev/null || true)"'
judged 1 "the swallowed line of #5764, in a program, is refused" "scripts/t3/guard-answer.sh:2: true-after-read"
put scripts/t3/old.sh '#!/usr/bin/env bash' 'echo zero' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
judged 0 "a finding that was there before does not count"
g mv scripts/t3/old.sh scripts/t3/moved.sh
judged 0 "a moved file brings its findings along"
put scripts/t3/old.sh '#!/usr/bin/env bash' "$L_ZERO" 'n=$(wc -l x || echo 0)'
judged 1 "one more finding in an old file is refused, and only the new line is shown" "old.sh:3: default-zero"
put scripts/x/one.mjs 'try { a = read(); } catch (e) { return []; }'
judged 1 "mjs: a catch that answers an empty list" "scripts/x/one.mjs:1: catch-value"
put scripts/x/two.mjs 'try { a = read(); }' 'catch {' '  return 0;' '}'
judged 1 "mjs: the same over several lines" "scripts/x/two.mjs:3: catch-value"
put scripts/t3/old.sh '#!/usr/bin/env bash' 'n=$(wc -l x || echo 0)' 'echo one' 'echo two' 'echo three' 'echo four'
judged 1 "a new finding in the place of an old one is refused" "old.sh:2: default-zero"
put scripts/x/log.mjs 'try { a = read(); } catch (e) {' '  if (e.code) { note(e); }' '  console.error(e);' '  return [];' '}'
judged 1 "mjs: a catch that says it and still answers an empty list" "scripts/x/log.mjs:4: catch-value"
put scripts/x/text.mjs 'try { a = read(); } catch (e) {' '  log("} swallow-ok: x");' '  return [];' '}'
judged 1 "mjs: a text that names a note does not end the catch" "scripts/x/text.mjs:3: catch-value"
put scripts/x/text.mjs 'try { a = read(); } catch (e) {' '  log("} // swallow-ok: x");' '  return [];' '}'
judged 1 "mjs: a text that looks like a note does not end the catch" "scripts/x/text.mjs:3: catch-value"
put scripts/x/text.mjs 'try { a = read(); } catch (e) {' '  log("/*", "} swallow-ok: x */");' '  return [];' '}'
judged 1 "mjs: two texts that look like a note do not end the catch" "scripts/x/text.mjs:3: catch-value"
put scripts/x/after.mjs 'try { a = read(); } catch (e) {' '  if (e.code !== 1) {' '    throw e;' '  }' '  note(e);' '}' 'return [];'
judged 0 "mjs: a value after the catch has ended is clean"
put scripts/t3/copy.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
put scripts/t3/old.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four' 'echo five'
judged 1 "a copy does not inherit the findings of a file that keeps them" "copy.sh:2: default-zero"
put scripts/t3/copy.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
put scripts/t3/old.sh '#!/usr/bin/env bash' 'exec bash scripts/t3/copy.sh'
judged 0 "a file that moved and left a starter behind brings its findings along"
put scripts/x/note.mjs 'try { a = read(); } catch { // no list yet' '  return []; // empty' '}'
judged 1 "mjs: comments at the end of the lines hide nothing" "scripts/x/note.mjs:2: catch-value"
put scripts/x/deep.mjs 'try { a = read(); } catch (e) {' '  if (e.code === 1) {' '    return [];' '  }' '  if (e.code === 2) return 0;' '  throw e;' '}'
judged 1 "mjs: an answer inside a condition of the catch" "deep.mjs:3: catch-value" "deep.mjs:5: catch-value"
put scripts/x/brace.mjs 'try { a = read(); } catch (e) {' '  console.error("}");' '  return [];' '}'
judged 1 "mjs: a brace in a text does not end the catch" "brace.mjs:3: catch-value"
put scripts/x/inner.mjs 'try { a = read(); } catch (e) {' '  const size = () => {' '    return 0;' '  };' '  const none = () => { return []; };' \
    '  function zero(x) {' '    if (x) return 1;' '    return 0;' '  }' '  note(size(), none(), zero());' '  throw e;' '}'
judged 0 "mjs: what a function inside the catch answers is not the answer of the catch"
put scripts/x/outer.mjs 'try { a = read(); } catch (e) {' '  list.forEach((x) => {' '    note(x);' '  });' '  list.map(() => { note(e); }); return [];' '}'
judged 1 "mjs: an answer after such a function is still seen" "outer.mjs:5: catch-value"
put scripts/x/close.mjs 'try { a = read(); } catch (e) {' '  list.forEach((x) => {' '    if (x) {' '      note(x);' '    }' '  }); return [];' '}'
judged 1 "mjs: an answer on the line that closes such a function" "close.mjs:6: catch-value"
put scripts/x/words.mjs 'try { a = read(); } catch (e) {' "  return 'unknown';" '}'
judged 0 "mjs: an answer that says it is unknown is clean"
put scripts/t3/tab.sh '#!/usr/bin/env bash' $'n=$(wc -l x ||\techo 0)' $'m=$(wc -l "a\tb" || echo 0)'
{ commit tab && g checkout -q main && g merge -q --ff-only t && g checkout -q t; } || fail "tab fixture"
put scripts/t3/tab.sh '#!/usr/bin/env bash' $'n=$(wc -l x ||\techo 0) # other'
judged 1 "a change behind a tab is seen" "tab.sh:2: default-zero: n=\$(wc -l x ||␉echo 0) # other"
put scripts/t3/tab.sh '#!/usr/bin/env bash' 'n=$(wc -l x || echo 0)'
judged 1 "a tab that became a space is a change" "tab.sh:2: default-zero"
put scripts/t3/tab.sh '#!/usr/bin/env bash' 'm=$(wc -l "a\tb" || echo 0)'
judged 1 "a tab that became a backslash and a t is a change" "tab.sh:2: "
put scripts/t3/copy.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
put scripts/t3/copy2.sh '#!/usr/bin/env bash' "$L_ZERO" 'echo one' 'echo two' 'echo three' 'echo four'
put scripts/t3/old.sh '#!/usr/bin/env bash' 'exec bash scripts/t3/copy.sh'
judged 1 "two copies cannot both take the one finding the old file gave up" ": default-zero"
put "scripts/x/a\\b.sh" '#!/usr/bin/env bash' 'echo one'
judged 2 "a path with a backslash cannot be judged" "a tab, a line break or a backslash"
put scripts/x/three.mjs "const t = await r.text().catch(() => '');"
judged 1 "mjs: a promise that answers an empty text" "scripts/x/three.mjs:1: catch-value"
put scripts/x/fine.mjs 'try { a = read(); } catch { return null; }' 'try { a(); } catch (e) { throw e; }' \
    '// swallow-ok: an absent list is an empty list' 'try { a = read(); } catch { return []; }'
judged 0 "mjs: unknown, a new throw and a marked line are clean"
put scripts/x/cover.mjs 'try { a = read(); } catch { // swallow-ok: an absent list is an empty list' '  note(1);' '  return [];' '}' \
    '// swallow-ok: an absent list is an empty list' 'try { a = read(); } catch {' '  return [];' '}'
judged 0 "mjs: a mark at the start of a catch covers the answer further down"
put scripts/x/bare.mjs 'try { a = read(); } catch { // swallow-ok: nothing is answered' '  note(1);' '}' 'return [];' 'run(); // swallow-ok: nothing fails here'
judged 1 "mjs: a mark at a catch that answers nothing is refused" "bare.mjs:1: idle-mark" "bare.mjs:5: idle-mark"
put scripts/x/a.py 'pass  # swallow-ok: this check reads no Python'
judged 1 "a mark in a file the check does not read is refused" "a.py:1: idle-mark"
put scripts/t3/old.sh '#!/usr/bin/env bash' "$L_ZERO # swallow-ok: the stamp may be absent" 'echo one # swallow-ok: an old idle mark'
{ commit marks && g checkout -q main && g merge -q --ff-only t && g checkout -q t; } || fail "marks fixture"
put scripts/t3/old.sh '#!/usr/bin/env bash' 'echo zero' "$L_ZERO # swallow-ok: the stamp may be absent" 'echo one # swallow-ok: an old idle mark'
judged 0 "an idle mark that was there before does not count"
put scripts/t3/old.sh '#!/usr/bin/env bash' 'last="$(date +%s)" # swallow-ok: the stamp may be absent' 'echo one # swallow-ok: an old idle mark'
judged 1 "a mark left behind on a repaired line is refused" "old.sh:2: idle-mark"
put scripts/x/test-t.sh '#!/usr/bin/env bash' "$L_ZERO"; put scripts/x/t.test.mjs 'try { a(); } catch { return 0; }'
judged 0 "tests are not judged"
OUT="$(cd "$R" && bash "$LINT" --range no-such-base 2>&1)"; RC=$?
if [ "$RC" -eq 2 ]; then pass "--range: an unknown base cannot be judged"; else fail "--range unknown base -> rc=$RC: $OUT"; fi

echo "test-check-swallowed-errors: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

# shellcheck disable=SC2016
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GATE="$SELF_DIR/check-no-npx-test-tools.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$GATE" ]; then
    echo "FAIL: $GATE does not exist yet (RED)"
    exit 1
fi

TMPBASE="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$TMPBASE" || { echo "cannot make $TMPBASE" >&2; exit 1; }
T="$(mktemp -d "$TMPBASE/no-npx-test-tools.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

N=0
mkrepo() {
    N=$((N + 1)); R="$T/r$N"
    mkdir -p "$R/scripts/lib" "$R/scripts/cr" "$R/scripts/lint" "$R/scripts/eval/retrieval-eval/fixtures" "$R/docs" "$R/other"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@example.invalid
    git -C "$R" config user.name t
    git -C "$R" config commit.gpgsign false
    printf 'first\nold = npx vitest run old.test.ts\nlast\n' > "$R/scripts/old.sh"
    printf 'plain\n' > "$R/docs/a.md"
    git -C "$R" add -A
    git -C "$R" commit -q -m base
}
commit() { git -C "$R" add -A; git -C "$R" commit -q -m change; }
gate() { OUT="$(cd "$R" && bash "$GATE" "$@" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
want() {
    if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 -> rc=$RC, wanted $2: $OUT"; fi
}
check() { commit; gate --range HEAD~1; }

echo "== 1. a new npx vitest or npx tsc is refused with path:line =="
mkrepo
printf 'cd scripts/jira && npx vitest run src/a.test.ts\n' >> "$R/scripts/old.sh"
check
if [ "$RC" -eq 1 ] && has "scripts/old.sh:4: npx test tool: cd scripts/jira && npx vitest run src/a.test.ts"; then pass "npx vitest refused with path:line"; else fail "npx vitest -> rc=$RC: $OUT"; fi
mkrepo; printf 'run npx tsc --noEmit first\n' >> "$R/docs/a.md"; check; want "npx tsc in docs refused" 1
mkrepo; printf 'npx --yes vitest run x\n' >> "$R/scripts/old.sh"; check; want "npx with a flag before vitest refused" 1
mkrepo; printf 'npx -y tsc -p .\n' >> "$R/scripts/old.sh"; check; want "npx -y tsc refused" 1
mkrepo; printf 'x=$(npx vitest)\n' >> "$R/scripts/old.sh"; check; want "npx vitest at the end of a substitution refused" 1
mkrepo; printf 'npx   vitest run\n' >> "$R/scripts/old.sh"; check; want "extra spaces between npx and vitest refused" 1
mkrepo; printf 'npx --package typescript tsc --noEmit\n' >> "$R/scripts/old.sh"; check; want "npx --package <name> tsc refused" 1
mkrepo; printf 'npx -p typescript tsc\n' >> "$R/scripts/old.sh"; check; want "npx -p <name> tsc refused" 1
mkrepo; printf 'run npx vitest.\n' >> "$R/docs/a.md"; check; want "a sentence ending in npx vitest. refused" 1
mkrepo; printf 'npx vitest.mjs\n' >> "$R/scripts/old.sh"; check; want "a file named vitest.mjs is not the tool" 0

echo "== 2. the local binary and other forms pass =="
mkrepo; printf 'cd scripts/jira && node_modules/.bin/vitest run src/a.test.ts\n' >> "$R/scripts/old.sh"; check; want "node_modules/.bin/vitest passes" 0
mkrepo; printf 'cd scripts/jira && node_modules/.bin/tsc --noEmit\n' >> "$R/scripts/old.sh"; check; want "node_modules/.bin/tsc passes" 0
mkrepo; printf 'npm run test\nnpx cowsay hi\nnpx vitest-ui\nnpx tsc-watch\nnpx tsconfig-paths\n' >> "$R/scripts/old.sh"; check; want "other npx programs and near-miss names pass" 0
mkrepo; printf 'bunx vitest run\n' >> "$R/scripts/old.sh"; check; want "a bunx line is not this lint" 0

echo "== 3. only added lines are judged =="
mkrepo; printf 'another plain line\n' >> "$R/scripts/old.sh"; check; want "a line next to an old npx vitest line passes" 0
mkrepo; printf 'first\nlast\n' > "$R/scripts/old.sh"; check; want "removing an npx vitest line passes" 0
mkrepo; git -C "$R" mv scripts/old.sh scripts/new.sh; check; want "renaming a file that holds an old npx vitest line passes" 0

echo "== 4. exempt files and paths outside scripts and docs pass =="
mkrepo; printf 'npx vitest run x\n' > "$R/scripts/eval/retrieval-eval/fixtures/census-labelled-2026-11-26.jsonl"; check; want "the census fixture passes" 0
mkrepo; printf 'npx vitest run x\n' > "$R/scripts/lint/test-check-no-npx-test-tools.sh"; check; want "this lint's own test passes" 0
mkrepo; printf '    case "$line" in *"npx vitest"*|*"bunx vitest"*) n=1 ;; esac\n' > "$R/scripts/cr/impacted-suites.sh"; check; want "the planner's detection pattern for a CI npx step passes" 0
mkrepo; printf "done < <(grep -E 'run:.*(npm test|npx vitest|bunx vitest|vitest run)' ci.yml)\n" > "$R/scripts/cr/impacted-suites.sh"; check; want "the planner's CI-step grep passes" 0
mkrepo; printf "printf 'cd scripts/jira && npx vitest run %%q\\\\n' \"\$rel\" ;;\n" > "$R/scripts/cr/impacted-suites.sh"; check; want "the planner printing an npx command is refused" 1
mkrepo; printf '      - run: npx vitest run scripts/newthing/foo.test.ts\n' > "$R/scripts/cr/test-impacted-suites.sh"; check; want "the planner suite's CI-step fixture passes" 0
mkrepo; printf 'cmd="cd x && npx vitest run y"\n' > "$R/scripts/cr/test-impacted-suites.sh"; check; want "any other npx line in the planner suite is refused" 1
mkrepo; cp "$GATE" "$R/scripts/lint/check-no-npx-test-tools.sh"; check; want "the lint's own text passes its own check" 0
mkrepo; printf 'npx vitest run x\n' > "$R/other/a.sh"; check; want "a file outside scripts and docs passes" 0
mkrepo; printf 'npx vitest run x\n' > "$R/scripts/lib/other.sh"; check; want "an unlisted scripts file with the same line fails (control)" 1
mkrepo; printf '    case "$line" in *"npx vitest"*|*"bunx vitest"*) n=1 ;; esac; npx tsc\n' > "$R/scripts/cr/impacted-suites.sh"; check; want "a real npx tsc after an exempt detection pattern on the same line is refused" 1
mkrepo; printf '      - run: npx vitest run a.test.ts && npx tsc\n' > "$R/scripts/cr/test-impacted-suites.sh"; check; want "a real npx tsc after the fixture's CI step on the same line is refused" 1

echo "== 5. two hunks report their own lines =="
mkrepo
printf 'a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\n' > "$R/scripts/long.sh"
git -C "$R" add -A; git -C "$R" commit -q -m long
printf 'npx vitest one\n' >> "$R/scripts/long.sh"
sed 's|^c$|npx tsc two|' "$R/scripts/long.sh" > "$R/scripts/long.new" && mv "$R/scripts/long.new" "$R/scripts/long.sh"
check
if [ "$RC" -eq 1 ] && has "scripts/long.sh:3:" && has "scripts/long.sh:17:"; then pass "both hunks report their own line numbers"; else fail "two hunks -> rc=$RC: $OUT"; fi

echo "== 6. --tip and bad input =="
mkrepo
printf 'npx vitest run x\n' >> "$R/scripts/old.sh"; commit
printf 'plain too\n' >> "$R/scripts/old.sh"; commit
gate --range HEAD~2 --tip HEAD~1; want "--tip judges the named tip" 1
gate --range HEAD~1; want "the range excludes the earlier commit" 0
gate --range no-such-ref; want "an unknown base is rc 2" 2
gate --range HEAD~1 --tip no-such-ref; want "an unknown tip is rc 2" 2
gate; want "no arguments is rc 2" 2

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

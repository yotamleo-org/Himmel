#!/usr/bin/env bash
# Promise: the lint fails on a missing section heading, an unknown PR tool in the section, or a retired tool name copied anywhere else, and passes on the real tree and on the one exact sentence.
# test-check-t3-pr-tool-rules.sh — tests for scripts/lint/check-t3-pr-tool-rules.sh. Exit: 0 all passed, 1 any failed. bash 3.2-safe.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO="$(cd "$SELF_DIR/../.." && pwd)"
LINT="$SELF_DIR/check-t3-pr-tool-rules.sh"
DOC="docs/internals/t3-tool-call-rules.md"
HEADING="## PR reads, watches and CI logs"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "cannot load himmel-tmp.sh" >&2; exit 1; }
T="$(himmel_tmp_mkdir t3-pr-tool-rules)" || { echo "cannot make a scratch dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

fresh() {
    rm -rf "$T/w"; mkdir -p "$T/w/docs/internals" "$T/w/marketplace/plugins/p/skills/s" || exit 1
    cp "$REPO/$DOC" "$T/w/$DOC"
    printf '# skill\n\nRead a PR with pull_request_read.\n' > "$T/w/marketplace/plugins/p/skills/s/SKILL.md"
    git -C "$T/w" init -q
}
run() {
    git -C "$T/w" add -A 2>/dev/null
    OUT="$(bash "$LINT" "$T/w" 2>&1)"; RC=$?
}

OUT="$(bash "$LINT" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then pass "the real tree -> 0"; else fail "real tree exit $RC: $OUT"; fi

fresh; run
if [ "$RC" -eq 0 ]; then pass "copy of the doc plus a clean skill -> 0"; else fail "clean copy exit $RC: $OUT"; fi

fresh
grep -v -x -F -- "$HEADING" "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 1 ] && has "missing section heading"; then pass "heading dropped -> 1"; else fail "no heading exit $RC: $OUT"; fi

fresh
printf 'Call pull_request_get first.\n' >> "$T/w/marketplace/plugins/p/skills/s/SKILL.md"
run
if [ "$RC" -eq 1 ] && has "SKILL.md:4"; then pass "pull_request_get in a skill -> 1 with file:line"; else fail "skill hit exit $RC: $OUT"; fi

for name in pull_request_checks pull_request_status; do
    fresh
    printf 'Use %s.\n' "$name" >> "$T/w/CLAUDE.md"
    run
    if [ "$RC" -eq 1 ] && has "CLAUDE.md:1"; then pass "$name in CLAUDE.md -> 1"; else fail "$name exit $RC: $OUT"; fi
done

fresh
mkdir -p "$T/w/.agents/skills/a"
printf 'pull_request_get\n' > "$T/w/.agents/skills/a/SKILL.md"
run
if [ "$RC" -eq 1 ] && has ".agents/skills/a/SKILL.md:1"; then pass "retired name under .agents/skills -> 1"; else fail ".agents exit $RC: $OUT"; fi

for loc in marketplace/plugins/p/agents/a.md marketplace/plugins/p/commands/c.md .claude/agents/a.md .claude/commands/c.md; do
    fresh
    mkdir -p "$T/w/$(dirname "$loc")"
    printf 'Read a PR with pull_request_read.\n' > "$T/w/$loc"
    run
    if [ "$RC" -eq 0 ]; then pass "clean prompt at $loc -> 0"; else fail "clean $loc exit $RC: $OUT"; fi
    printf 'Call pull_request_status.\n' >> "$T/w/$loc"
    run
    if [ "$RC" -eq 1 ] && has "$loc:2"; then pass "retired name at $loc -> 1 with file:line"; else fail "$loc exit $RC: $OUT"; fi
done

fresh
awk -v h="$HEADING" '{print} $0 == h {print ""; print "Also try `pull_request_foo`."}' "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 1 ] && has "pull_request_foo"; then pass "unknown pull_request_foo in the section -> 1"; else fail "unknown tool exit $RC: $OUT"; fi

fresh
awk -v h="$HEADING" '{print} $0 == h {print ""; print "Also try `ci_status` or `watch_pull_requests`."}' "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 1 ] && has "ci_status" && has "watch_pull_requests"; then pass "unknown ci_ and watch_ names -> 1"; else fail "ci/watch exit $RC: $OUT"; fi

for bad in 'mcp__t3-code__pull_request_foo' 'read_pull_request_guides' 'unlink_pull_request_all' 'write_pull_request_x'; do
    fresh
    awk -v h="$HEADING" -v b="$bad" '{print} $0 == h {print ""; print "Also try `" b "`."}' "$REPO/$DOC" > "$T/w/$DOC"
    run
    if [ "$RC" -eq 1 ] && has "${bad#mcp__t3-code__}"; then pass "unknown name in the section -> 1: $bad"; else fail "$bad exit $RC: $OUT"; fi
done

fresh
awk -v h="$HEADING" '{print} $0 == h {print ""; print "Live: `mcp__t3-code__ci_logs`, `read_pull_request_guide`, `link_pull_requests`."}' "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 0 ]; then pass "qualified and prefixed live names -> 0"; else fail "live names exit $RC: $OUT"; fi

fresh
# shellcheck disable=SC2016
sentence="$(grep -F 'There is no `pull_request_get`' "$REPO/$DOC")"
printf '\n%s\n' "$sentence" >> "$T/w/docs/other.md"
run
if [ "$RC" -eq 1 ] && has "docs/other.md:2"; then pass "the exempt sentence copied to another doc -> 1"; else fail "copy elsewhere exit $RC: $OUT"; fi

fresh
printf '\n%s\n' "$sentence" >> "$T/w/$DOC"
run
if [ "$RC" -eq 1 ]; then pass "the exempt sentence appended after the section -> 1"; else fail "outside the section exit $RC: $OUT"; fi

fresh
awk -v h="$HEADING" -v s="$sentence" '{print} $0 == h {print ""; print s}' "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 1 ]; then pass "a second copy inside the section -> 1"; else fail "second copy exit $RC: $OUT"; fi

fresh
awk -v s="$sentence" '$0 == s {print s " Also pull_request_get works."; next} {print}' "$REPO/$DOC" > "$T/w/$DOC"
run
if [ "$RC" -eq 1 ]; then pass "the exempt sentence extended -> 1"; else fail "extended sentence exit $RC: $OUT"; fi

fresh
rm -rf "$T/w/.git"
run
if [ "$RC" -eq 2 ]; then pass "not a git work tree -> 2"; else fail "no git exit $RC: $OUT"; fi

echo
echo "passed: $PASS failed: $FAIL"
[ "$FAIL" -eq 0 ]

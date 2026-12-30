#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-cr-best-effort.sh.
#
# CodeRabbit is best effort: a tracked line that names it AND schedules,
# queues or holds work on it is a violation. Exercises the guard's direct-file
# mode against hermetic fixtures. Case 1 is the RED control — the exact
# sentence a chief derived on 2026-09-21 that held seven finished PRs.
#
# Usage: bash scripts/hooks/test-check-cr-best-effort.sh
set -uo pipefail

GUARD="$(cd "$(dirname "$0")" && pwd)/check-cr-best-effort.sh"

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/h3360.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

run() { bash "$GUARD" "$@" 2>&1; }

echo "== Case 1: 'CodeRabbit is 1/hour account-wide. Queue the opens' -> exit 1 =="
cat > "$tmp/c1.md" <<'EOF'
# Rulings
4. CodeRabbit is 1/hour account-wide. Queue the opens yourself; a push after create discards the review.
EOF
out=$(run "$tmp/c1.md"); rc=$?
if [ "$rc" -eq 1 ]; then pass "case 1 -> exit 1"; else fail "case 1 -> expected 1 got $rc" "$out"; fi
case "$out" in
    *"$tmp/c1.md:2 schedules or holds work on CodeRabbit"*) pass "case 1 -> message names file:line" ;;
    *) fail "case 1 -> message does not name file:line" "$out" ;;
esac

echo "== Case 2: the best-effort rule and unrelated queue/slot prose -> exit 0 =="
cat > "$tmp/c2.md" <<'EOF'
CodeRabbit is best effort, not gating: the merge gate is CI green + zero
unresolved review threads + the /pr-check panel. A finding that exists blocks.
The chief sequences workers into the hourly slot of the bank.
A PR goes through the merge queue once CodeRabbit posts nothing new.
Fill the value slot (coderabbit-1) from the ledger row.
EOF
out=$(run "$tmp/c2.md"); rc=$?
if [ "$rc" -eq 0 ]; then pass "case 2 -> exit 0"; else fail "case 2 -> expected 0 got $rc" "$out"; fi

echo "== Case 3: 'cr-best-effort-ok:' marker on the line -> exit 0 =="
cat > "$tmp/c3.md" <<'EOF'
Old rule: wait for CodeRabbit, one review per hour. cr-best-effort-ok: quoting the retired ruling
EOF
out=$(run "$tmp/c3.md"); rc=$?
if [ "$rc" -eq 0 ]; then pass "case 3 -> exit 0"; else fail "case 3 -> expected 0 got $rc" "$out"; fi

echo "== Case 4: mixed files, one offending line -> exit 1 with one report =="
cat > "$tmp/c4a.sh" <<'EOF'
# CodeRabbit is one reviewer beside the panel; never a bottleneck.
# WORKER_SESSION_SUPPRESS_CR_TRIGGER: opt-out for the CodeRabbit auto-trigger hooks.
warn "not triggering CodeRabbit for this head; trigger manually once a slot is confirmed free"
EOF
out=$(run "$tmp/c2.md" "$tmp/c4a.sh"); rc=$?
if [ "$rc" -eq 1 ]; then pass "case 4 -> exit 1"; else fail "case 4 -> expected 1 got $rc" "$out"; fi
n=$(printf '%s\n' "$out" | grep -c 'schedules or holds work on CodeRabbit')
if [ "$n" -eq 1 ]; then pass "case 4 -> exactly one report (line 3)"; else fail "case 4 -> expected 1 report got $n" "$out"; fi

echo "== Case 5: missing file -> exit 2 =="
out=$(run "$tmp/does-not-exist.md"); rc=$?
if [ "$rc" -eq 2 ]; then pass "case 5 -> exit 2"; else fail "case 5 -> expected 2 got $rc" "$out"; fi

echo "== Case 6: directory argument -> exit 2 (grep execution error, not clean) =="
dir="$tmp/adir"
mkdir -p "$dir"
out=$(run "$dir"); rc=$?
if [ "$rc" -eq 2 ]; then pass "case 6 -> exit 2"; else fail "case 6 -> expected 2 got $rc" "$out"; fi

gate_repo() {
    repo="$tmp/$1"
    mkdir -p "$repo/docs" && git -C "$repo" init -q
}
gate() { git -C "$repo" add -A && ( cd "$repo" && bash "$GUARD" 2>&1 ); }
bad='wait for CodeRabbit before the push'

echo "== Case 7: gate mode names a file with a space and one with a leading dash =="
gate_repo odd
printf '%s\n' "$bad" > "$repo/docs/a b.md"
printf '%s\n' "$bad" > "$repo/docs/-c.md"
out=$(gate); rc=$?
if [ "$rc" -eq 1 ]; then pass "case 7 -> exit 1"; else fail "case 7 -> expected 1 got $rc" "$out"; fi
case "$out" in *"docs/a b.md:1 "*) pass "case 7 -> the file with a space" ;; *) fail "case 7 -> space file not named" "$out" ;; esac
case "$out" in *"docs/-c.md:1 "*) pass "case 7 -> the file with a leading dash" ;; *) fail "case 7 -> dash file not named" "$out" ;; esac

echo "== Case 8: gate mode refuses a name with a line break -> exit 2 =="
gate_repo newline
printf 'clean\n' > "$repo/docs/a
b.md"
out=$(gate); rc=$?
if [ "$rc" -eq 2 ]; then pass "case 8 -> exit 2"; else fail "case 8 -> expected 2 got $rc" "$out"; fi

echo "== Case 9: nothing in scope -> exit 2; only excluded files in scope -> exit 0 =="
gate_repo empty
printf 'x\n' > "$repo/other.txt"
out=$(gate); rc=$?
if [ "$rc" -eq 2 ]; then pass "case 9 -> empty list exit 2"; else fail "case 9 -> expected 2 got $rc" "$out"; fi
mkdir -p "$repo/docs/fixtures"
printf '%s\n' "$bad" > "$repo/docs/fixtures/old.md"
out=$(gate </dev/null); rc=$?
if [ "$rc" -eq 0 ]; then pass "case 9 -> excluded only exit 0"; else fail "case 9 -> expected 0 got $rc" "$out"; fi

echo "== Case 10: a relative call with CDPATH set still loads its library -> exit 0 =="
gate_repo cdpath
mkdir -p "$repo/scripts/hooks" "$repo/scripts/lib"
cp "$GUARD" "$repo/scripts/hooks/"
cp "$(dirname "$GUARD")/../lib/prim.sh" "$repo/scripts/lib/"
printf 'clean\n' > "$repo/docs/a.md"
git -C "$repo" add -A
out=$(cd "$repo/scripts" && CDPATH=. bash hooks/check-cr-best-effort.sh 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "case 10 -> exit 0"; else fail "case 10 -> expected 0 got $rc" "$out"; fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

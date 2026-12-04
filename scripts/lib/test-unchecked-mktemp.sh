#!/usr/bin/env bash
# shellcheck disable=SC2016  # fixture files are built with single-quoted
# printf on purpose -- every `$var`/`$(...)` below is literal text the
# fixture must contain, never an expansion in THIS shell.
# scripts/lib/test-unchecked-mktemp.sh -- suite for the unchecked_mktemp_scan
# predicate (scripts/lib/unchecked-mktemp.sh) and its gate
# (scripts/hooks/check-unchecked-mktemp.sh).
#
# Platform guard: POSIX bash 3.2+.
#
# The predicate's contract is deliberately simple -- see
# scripts/lib/unchecked-mktemp.sh's header for the full rule list and why it
# does not classify guard QUALITY. T21 below is the regression lock for the
# specific failure that simplification fixed: the predicate must never flag
# its own gate or suite file (a `|| {` multiline block used to false-positive
# there).
#
# Three sections: (1) direct predicate cases, positive and negative, against
# scratch files; (2) the gate exercised end-to-end against a throwaway
# fixture git repo, one case per documented behaviour; (3) one RED control
# (scripts/lib/red-control.sh) proving the staged-vs-working-tree distinction
# in the gate is actually exercised, not just asserted.
#
# Usage: bash scripts/lib/test-unchecked-mktemp.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS_DIR="$(cd "$LIB_DIR/../hooks" && pwd)"
GATE="$HOOKS_DIR/check-unchecked-mktemp.sh"

# shellcheck source=scripts/lib/unchecked-mktemp.sh
# shellcheck disable=SC1091
. "$LIB_DIR/unchecked-mktemp.sh"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$LIB_DIR/fixture-tempdir.sh"
# shellcheck source=scripts/lib/red-control.sh
# shellcheck disable=SC1091
. "$LIB_DIR/red-control.sh"

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/test-unchecked-mktemp.XXXXXX")" || {
    echo "FAIL: mktemp -d failed" >&2
    exit 1
}
trap 'rm -rf "$TMPDIR_ROOT"' EXIT
# shellcheck disable=SC2034  # read by the sourced red-control.sh; the repo's
RED_CONTROL_TMPDIR="$TMPDIR_ROOT"

_pass=0
_fail=0

assert_rc() {
    local test_name="$1" expected_rc="$2" actual_rc="$3"
    if [ "$actual_rc" -eq "$expected_rc" ]; then
        echo "PASS: $test_name (rc=$actual_rc)"
        _pass=$((_pass + 1))
    else
        echo "FAIL: $test_name -- expected rc=$expected_rc got rc=$actual_rc"
        _fail=$((_fail + 1))
    fi
}

assert_eq() {
    local test_name="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS: $test_name"
        _pass=$((_pass + 1))
    else
        echo "FAIL: $test_name -- expected [$expected] got [$actual]"
        _fail=$((_fail + 1))
    fi
}

rc=0
bash -n "$LIB_DIR/unchecked-mktemp.sh" >/dev/null 2>&1 || rc=$?
assert_rc "T0 predicate library passes bash -n" 0 "$rc"

t0b_dir=$(fixture_mktemp_dir) || { echo "FAIL: T0b setup: fixture_mktemp_dir failed -- aborting suite" >&2; exit 1; }
: > "$t0b_dir/empty.sh"
rc=0
t0b_err="$(unchecked_mktemp_scan "$t0b_dir/empty.sh" 2>&1 >/dev/null)" || rc=$?
assert_rc "T0b predicate awk program runs (empty file)" 0 "$rc"
assert_eq "T0b predicate awk program prints no error" "" "$t0b_err"

scan_lines() {
    unchecked_mktemp_scan "$1" | wc -l | tr -d ' '
}

f="$TMPDIR_ROOT/t1.sh"
printf 'A=$(mktemp -d)\n' > "$f"
assert_eq "T1 bare unguarded assignment -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t2.sh"
printf 'B=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T2 same-line || guard -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t3.sh"
printf 'C="$(mktemp -d)"\n[ -n "$C" ]\n' > "$f"
assert_eq "T3 next-line bare [ -n ] test -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t3b.sh"
printf 'C="$(mktemp -d)"\n[ -n "$C" ] || exit 1\n' > "$f"
assert_eq "T3b next-line [ -n ] || exit guard -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t3c.sh"
printf 'C="$(mktemp -d)"\nif [ -z "$C" ]; then exit 1; fi\n' > "$f"
assert_eq "T3c next-line if [ -z ] condition guard -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t4.sh"
printf 'D="$(mktemp -d)"\n: "${D:?missing}"\n' > "$f"
assert_eq "T4 next-line \${D:?} guard -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t5.sh"
printf 'E=$(mktemp -d)  # mktemp-unchecked-ok: x\n' > "$f"
assert_eq "T5 mktemp-unchecked-ok escape -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t6.sh"
printf 'local F=$(mktemp)\n' > "$f"
assert_eq "T6 local-prefixed unguarded -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t7.sh"
printf 'if ! G=$(mktemp -d); then\n    exit 1\nfi\n' > "$f"
assert_eq "T7 if-guarded condition -> ok (not an assignment statement)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t8.sh"
printf 'H="$(mktemp -d)"; trap '"'"'rmdir "$H"'"'"' EXIT\n' > "$f"
assert_eq "T8 trap cleanup is not a guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t9.sh"
printf 'I="$(mktemp -d)"\n\n[[ -d "$I" ]] || exit 1\n' > "$f"
assert_eq "T9 blank line does not consume guard window -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t10.sh"
printf 'export J="$(mktemp -d)"\n' > "$f"
assert_eq "T10 export-prefixed unguarded -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t11.sh"
printf 'K=$(mktemp "${TMPDIR:-/tmp}/x.XXXXXX")\n' > "$f"
assert_eq "T11 explicit template, unguarded -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t13.sh"
printf 'T=$(mktemp -d) || echo failed\n' > "$f"
assert_eq "T13 || echo failed -> ok (accepted false negative)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t14.sh"
printf 'T=$(mktemp -d) || return 1\n' > "$f"
assert_eq "T14 || return 1 -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t15.sh"
printf 'T=$(mktemp -d) || fail "mktemp failed"\n' > "$f"
assert_eq "T15 || fail \"...\" -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t16.sh"
printf 'T=$(mktemp -d) || { echo failed; exit 1; }\n' > "$f"
assert_eq "T16 || { echo failed; exit 1; } -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t16b.sh"
printf 'scratch_dir="$(mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX")" || {\n    echo "FAIL" >&2\n    exit 1\n}\n' > "$f"
assert_eq "T16b multiline || { ... } block (codex-1) -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t17.sh"
printf 'local T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T17 local T=\$(mktemp -d) || exit 1 -> offending (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t18.sh"
printf 'export T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T18 export T=\$(mktemp -d) || exit 1 -> offending (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t18b.sh"
printf 'declare T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T18b declare T=\$(mktemp -d) || exit 1 -> offending (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t18c.sh"
printf 'typeset T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T18c typeset T=\$(mktemp -d) || exit 1 -> offending (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t18d.sh"
printf 'readonly T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T18d readonly T=\$(mktemp -d) || exit 1 -> offending (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t20.sh"
printf 'T="$(mktemp -d)"\n: "${T?msg}"\n' > "$f"
assert_eq "T20 next-line \${T?msg} (no colon) -> offending (codex-4)" "1" "$(scan_lines "$f")"

lt='<'
sq="'"
dq='"'

f="$TMPDIR_ROOT/t22.sh"
printf 'cat > f.sh %s%sEOF\nT=$(mktemp -d)\nEOF\nU=$(mktemp -d)\n' "$lt" "$lt" > "$f"
assert_eq "T22 unquoted <<EOF executes -> both captures flagged (finding 1)" "2" "$(scan_lines "$f")"
assert_eq "T22 unquoted <<EOF: both lines flagged" "$(printf '2\n4')" "$(unchecked_mktemp_scan "$f" | cut -f1)"

f="$TMPDIR_ROOT/t23.sh"
printf 'cat > f.sh %s%s%sEOF%s\nT=$(mktemp -d)\nEOF\nU=$(mktemp -d)\n' "$lt" "$lt" "$sq" "$sq" > "$f"
assert_eq "T23 <<'EOF' heredoc body ignored -> only 1 flagged" "1" "$(scan_lines "$f")"
assert_eq "T23 <<'EOF': flagged line is the one AFTER the terminator" "4" "$(unchecked_mktemp_scan "$f" | cut -f1)"

f="$TMPDIR_ROOT/t23dq.sh"
printf 'cat > f.sh %s%s%sEOF%s\nT=$(mktemp -d)\nEOF\nU=$(mktemp -d)\n' "$lt" "$lt" "$dq" "$dq" > "$f"
assert_eq "T23dq double-quoted heredoc body ignored -> only 1 flagged" "1" "$(scan_lines "$f")"
assert_eq "T23dq double-quoted: flagged line is the one AFTER the terminator" "4" "$(unchecked_mktemp_scan "$f" | cut -f1)"

f="$TMPDIR_ROOT/t24.sh"
printf 'cat > f.sh %s%s-%sEOF%s\n\tT=$(mktemp -d)\n\tEOF\nU=$(mktemp -d)\n' "$lt" "$lt" "$sq" "$sq" > "$f"
assert_eq "T24 <<-'EOF' quoted dash heredoc body ignored -> only 1 flagged" "1" "$(scan_lines "$f")"
assert_eq "T24 <<-'EOF': flagged line is the one AFTER the terminator" "4" "$(unchecked_mktemp_scan "$f" | cut -f1)"

f="$TMPDIR_ROOT/t24b.sh"
printf 'cat > f.sh %s%s-EOF\n\tT=$(mktemp -d)\n\tEOF\nU=$(mktemp -d)\n' "$lt" "$lt" > "$f"
assert_eq "T24b unquoted <<-EOF executes -> both captures flagged (finding 1)" "2" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t22c.sh"
printf 'echo %s%s%s%sEOF%s%s\nV=$(mktemp -d)\n' "$dq" "$lt" "$lt" "$sq" "$sq" "$dq" > "$f"
assert_eq "T22c quoted heredoc opener with no terminator -> capture still flagged (finding 1)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t25.sh"
printf 'T=$(mktemp -d); : "${T:?x}"\n' > "$f"
assert_eq "T25 same-line \${T:?x} after ; -> ok (finding 4)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t25b.sh"
printf 'T=$(mktemp -d); [ -n "$T" ]\n' > "$f"
assert_eq "T25b same-line [ -n ] test after ; -> ok (finding 4)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t26.sh"
printf 'local T=$(mktemp -d); : "${T:?x}"\n' > "$f"
assert_eq "T26 local + same-line \${T:?x} -> ok (finding 2)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t26b.sh"
printf 'local T=$(mktemp -d); [ -n "$T" ]\n' > "$f"
assert_eq "T26b local + same-line [ -n ] test -> ok (finding 2)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t27.sh"
printf 'local -r T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T27 local -r capture + same-line || -> flagged (declaration masks status)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t27b.sh"
printf 'typeset -r T=$(mktemp -d)\n' > "$f"
assert_eq "T27b typeset -r capture, unguarded -> flagged" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t28.sh"
printf 'T=$(mktemp -d)\n# [ -d "$T" ] || exit 1\n' > "$f"
assert_eq "T28 next-line comment-only guard ignored -> offending (N333 item 1)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t28b.sh"
printf 'T=$(mktemp -d)\n# validate with [ -n "$T" ]\n' > "$f"
assert_eq "T28b next-line comment-only guard (alt wording) ignored -> offending (N333 item 1)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t28c.sh"
printf 'T=$(mktemp -d)\n[ -d "$T" ] || exit 1\n' > "$f"
assert_eq "T28c control: real next-line guard still accepted (N333 item 1)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t29.sh"
printf 'local T; T=$(mktemp -d)\n' > "$f"
assert_eq "T29 split declaration local T; T=\$(mktemp -d), unguarded -> offending (N333 item 2)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t29b.sh"
printf 'readonly T; T=$(mktemp -d)\n' > "$f"
assert_eq "T29b split declaration readonly T; T=\$(mktemp -d), unguarded -> offending (N333 item 2)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t29c.sh"
printf 'declare T; T=$(mktemp -d)\n' > "$f"
assert_eq "T29c split declaration declare T; T=\$(mktemp -d), unguarded -> offending (N333 item 2)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t29d.sh"
printf 'local T; T=$(mktemp -d) || exit 1\n' > "$f"
assert_eq "T29d control: split declaration local T with guarded capture -> ok (N333 item 2)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30.sh"
printf 'T=$(mktemp_metadata)\n' > "$f"
assert_eq "T30 mktemp_metadata is not mktemp -> ok (N333 item 3)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30b.sh"
printf 'T=$(mktemp_wrapper -d)\n' > "$f"
assert_eq "T30b mktemp_wrapper is not mktemp -> ok (N333 item 3)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30c.sh"
printf 'T=$(mktemp -d)\n' > "$f"
assert_eq "T30c control: real mktemp -d still matched -> offending (N333 item 3)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30d.sh"
printf 'T=$(mktemp)\n' > "$f"
assert_eq "T30d control: bare mktemp() still matched -> offending (N333 item 3)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30e.sh"
printf 'T=$(mktemp-wrapper -d)\n' > "$f"
assert_eq "T30e mktemp-wrapper is not mktemp -> ok (N333 item 3, codex-1)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t30f.sh"
printf 'T=$(mktemp.sh -d)\n' > "$f"
assert_eq "T30f mktemp.sh is not mktemp -> ok (N333 item 3, codex-1)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31.sh"
printf 'tmp="$(mktemp -d)"\nout="$(foo)"\nif [ "$out" = "$tmp/bin/node.exe" ]; then true; fi\n' > "$f"
assert_eq "T31 rule (c) mention-only (\$tmp embedded in a compared string) does not guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31b.sh"
printf 'tmp="$(mktemp -d)"\n[ -d "$tmp" ] || exit 1\n' > "$f"
assert_eq "T31b control: real [ -d \"\$tmp\" ] test of the var still guards -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31c.sh"
printf 'T=$(mktemp -d)\n[ "$T" ] || exit 1\n' > "$f"
assert_eq "T31c control: bare [ \"\$T\" ] truthiness test still guards -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31d.sh"
printf 'tmp="$(mktemp -d)"\nout="$(resolve)"\nif [ "$rc" -eq 0 ] && { [ "$out" = "$tmp/bin/node.exe" ] || [ "$out" = "$tmp/bin/node" ]; }; then true; fi\n' > "$f"
assert_eq "T31d regression lock: test-resolve-node.sh:73 shape -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31e.sh"
printf 'tmp="$(mktemp -d)"\nout="$(foo)"\nif [ "$out" = "${tmp}/bin/node" ]; then true; fi\n' > "$f"
assert_eq "T31e rule (c) braced mention-only (\${tmp} embedded in a compared string) does not guard -> offending (codex-1)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31f.sh"
printf 'a=$(mktemp 2>/dev/null) && b=$(mktemp 2>/dev/null)\nif [ -z "${a:-}" ] || [ -z "${b:-}" ]; then exit 1; fi\n' > "$f"
assert_eq "T31f control: \${VAR:-} inside [ -z ] still guards (codex-1 widen)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t31g.sh"
printf 'tmp=$(mktemp)\nother=$(foo)\nif [ -n "${tmp_other}" ]; then true; fi\n' > "$f"
assert_eq "T31g rule (c) braced same-prefix different var (\${tmp_other} does not guard tmp) -> offending (codex-1 round 2)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32.sh"
printf 'T=$(mktemp) # || exit 1\n' > "$f"
assert_eq "T32 same-line trailing-comment fake || guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32b.sh"
printf 'T=$(mktemp)\n# ${T:?}\n' > "$f"
assert_eq "T32b next-line commented \${T:?} guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32c.sh"
printf 'T=$(mktemp)\n# [ -d "$T" ]\n' > "$f"
assert_eq "T32c next-line commented [ -d ] guard (bare) -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32d.sh"
printf 'T=$(mktemp -d)\n[ -n "$T" ] # len=${#T}\n' > "$f"
assert_eq "T32d control: \${#T} length op in a trailing comment does not break guard recognition -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32e.sh"
printf 'T=$(mktemp -d "#tag") || exit 1\n' > "$f"
assert_eq "T32e control: quoted # in the capture line args does not break || recognition -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32f.sh"
printf 'T=$(mktemp /tmp/name#XXXXXX) || exit 1\n' > "$f"
assert_eq "T32f control: unquoted # glued to a template arg (no space) does not break || recognition -> ok (codex-2)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t32g.sh"
printf 'T=$(mktemp);# || exit 1\n' > "$f"
assert_eq "T32g operator-delimited comment (;# ) still strips a fake guard -> offending (codex-2 round 2)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33.sh"
printf 'T=$(mktemp</dev/null)\n' > "$f"
assert_eq "T33 mktemp</dev/null boundary -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33b.sh"
printf 'T=$(mktemp>"$f2")\n' > "$f"
assert_eq "T33b mktemp>redirect boundary -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33c.sh"
printf 'T=$(mktemp%s-d%s)\n' "$sq" "$sq" > "$f"
assert_eq "T33c mktemp$sq-d$sq word-concatenation -> NOT offending (reversed)" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33c2.sh"
printf 'T=$(mktemp %s-d%s)\n' "$sq" "$sq" > "$f"
assert_eq "T33c2 mktemp $sq-d$sq whitespace-separated arg -> offending (control)" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33d.sh"
printf 'T=$(mktemp\\\n -d)\n' > "$f"
assert_eq "T33d mktemp\\<newline> continuation boundary -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33e.sh"
printf 'T=$(mktemp\r\n)\r\n' > "$f"
assert_eq "T33e mktemp<CRLF> boundary -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t33f.sh"
printf 'T=$(mktemp -d)\r\n[ -n "$T" ] || exit 1\r\n' > "$f"
assert_eq "T33f control: CRLF-terminated guard line still recognized -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t34.sh"
printf 'local T U; T=$(mktemp)\n' > "$f"
assert_eq "T34 multi-var local T U; T=\$(mktemp) -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t34b.sh"
printf 'local T; local U; T=$(mktemp)\n' > "$f"
assert_eq "T34b chained local T; local U; T=\$(mktemp) -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t34c.sh"
printf 'local -- T; T=$(mktemp)\n' > "$f"
assert_eq "T34c local -- T; T=\$(mktemp) -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t34d.sh"
printf 'local T && T=$(mktemp)\n' > "$f"
assert_eq "T34d local T && T=\$(mktemp) -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t34e.sh"
printf 'local T U; T=$(mktemp) || exit 1\n' > "$f"
assert_eq "T34e control: guarded multi-var declaration -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35.sh"
printf 'T=$(mktemp)\n[ "$out" = "$T-suffix" ] || exit 1\n' > "$f"
assert_eq "T35 rule (c) \$T glued before a suffix does not guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35b.sh"
printf 'T=$(mktemp)\n[ "$out" = "prefix$T" ] || exit 1\n' > "$f"
assert_eq "T35b rule (c) \$T glued after a prefix does not guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35c.sh"
printf 'T=$(mktemp); [ "$out" = "a ${T}" ] && true\n' > "$f"
assert_eq "T35c rule (c) same-line \${T} inside a larger quoted string does not guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35d.sh"
printf 'T=$(mktemp)\n[[ -n $T && -d "$T" ]] || exit 1\n' > "$f"
assert_eq "T35d control: bare and quoted whole-operand tests still guard -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35e.sh"
printf 'T=$(mktemp)\n[ "$out" = "prefix $T suffix" ] || exit 1\n' > "$f"
assert_eq "T35e rule (c) \$T space-delimited inside a larger double-quoted string does not guard -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t35f.sh"
printf 'T=$(mktemp)\n[ "$out" = %sa $T b%s ] || exit 1\n' "$sq" "$sq" > "$f"
assert_eq "T35f rule (c) \$T inside a single-quoted literal is not a reference -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t36.sh"
printf 'T=$(mktemp)#tag || exit 1\n' > "$f"
assert_eq "T36 \$(mktemp)# is one word, the || after it still guards -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t36b.sh"
printf 'T=$(mktemp); (true)# || exit 1\n' > "$f"
assert_eq "T36b control: # after a subshell ) is still a comment -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t37.sh"
printf 'T=$(mktemp\\ -d)\n' > "$f"
assert_eq "T37 mktemp\\<space>-d word-concatenation -> NOT offending" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t37b.sh"
printf 'T=$(mktemp"-d")\n' > "$f"
assert_eq "T37b mktemp\"-d\" word-concatenation -> NOT offending" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t37c.sh"
printf 'T=$(mktemp"" -d)\nU=$(mktemp%s%s -d)\n' "$sq" "$sq" > "$f"
assert_eq "T37c control: an empty quote pair leaves the word mktemp -> both offending" "2" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t38.sh"
printf '%s\n%s\n' 'T=$(mktemp)' '[ "$out" = "prefix \" $T suffix" ] || exit 1' > "$f"
assert_eq "T38 mask_quoted honors a backslash-escaped quote inside a larger double-quoted string -> offending" "1" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t38b.sh"
printf '%s\n' 'T=$(mktemp) && x="a \" # b" || exit 1' > "$f"
assert_eq "T38b strip_comment does not read a # after an escaped quote as a comment start -> ok" "0" "$(scan_lines "$f")"

f="$TMPDIR_ROOT/t38c.sh"
printf '%s\n' 'T=$(mktemp) && x=\\"a # b" || exit 1' > "$f"
assert_eq "T38c strip_comment honors a double backslash before a real quote -> ok" "0" "$(scan_lines "$f")"

self_check_offenders="$( { unchecked_mktemp_scan "$GATE"; unchecked_mktemp_scan "$LIB_DIR/test-unchecked-mktemp.sh"; } )"
assert_eq "T21 self-check: gate + suite scan clean" "" "$self_check_offenders"

rc=0
unchecked_mktemp_scan "$TMPDIR_ROOT/does-not-exist.sh" >/dev/null 2>&1 || rc=$?
assert_rc "T12 nonexistent path -> scan fails" 1 "$rc"

setup_repo() {
    R=$(fixture_mktemp_dir) || return 1
    git -C "$R" init -q
    git -C "$R" config user.email t@t
    git -C "$R" config user.name t
    git -C "$R" commit -q --allow-empty -m init
}

run_gate() {
    ( cd "$R" && bash "$GATE" >/dev/null 2>&1 )
}

setup_repo || { echo "FAIL: G1 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d) || exit 1\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G1 guarded mktemp added -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G2 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
g2_out="$(cd "$R" && bash "$GATE" 2>&1)"
g2_rc=$?
assert_rc "G2 unguarded mktemp added -> gate refuses" 1 "$g2_rc"
g2_named="$(printf '%s' "$g2_out" | grep -Fc 'scripts.sh:2:' || true)"
assert_eq "G2 names the exact file:line" "1" "$g2_named"

setup_repo || { echo "FAIL: G3 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
git -C "$R" commit -q -m "pre-existing unguarded (fixture debt)"
printf 'echo "unrelated"\n' >> "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G3 pre-existing unguarded, unrelated added line -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G4 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
( cd "$R" && UNCHECKED_MKTEMP_OK=1 bash "$GATE" >/dev/null 2>&1 )
assert_rc "G4 UNCHECKED_MKTEMP_OK=1 bypasses" 0 "$?"

setup_repo || { echo "FAIL: G5 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
mkdir -p "$R/scripts/cr/testdata"
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts/cr/testdata/bad.sh"
git -C "$R" add scripts/cr/testdata/bad.sh
run_gate
assert_rc "G5 testdata/ path skipped -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G6 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
head -c 64 /dev/urandom > "$TMPDIR_ROOT/g6-garbage.idx" 2>/dev/null || {
    echo "FAIL: G6 setup: could not build a garbage index fixture" >&2
    _fail=$((_fail + 1))
}
g6_rc=0
( cd "$R" && GIT_INDEX_FILE="$TMPDIR_ROOT/g6-garbage.idx" bash "$GATE" >/dev/null 2>&1 ) || g6_rc=$?
assert_rc "G6 corrupt staged index -> fail-closed" 1 "$g6_rc"

setup_repo || { echo "FAIL: G7 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\necho "one"\necho "two"\necho "three"\necho "four"\necho "five"\n' > "$R/old.sh"
git -C "$R" add old.sh
git -C "$R" commit -q -m "add old.sh"
git -C "$R" mv old.sh new.sh
printf 'T=$(mktemp -d)\necho "$T"\n' >> "$R/new.sh"
git -C "$R" add new.sh
g7_out="$(cd "$R" && bash "$GATE" 2>&1)"
g7_rc=$?
assert_rc "G7 renamed file, added unguarded capture -> gate refuses" 1 "$g7_rc"
g7_named="$(printf '%s' "$g7_out" | grep -Fc 'new.sh:7:' || true)"
assert_eq "G7 names the exact new-path:line" "1" "$g7_named"

setup_repo || { echo "FAIL: G8 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
weird_path='scripts/wéird file.sh'
mkdir -p "$R/scripts"
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/$weird_path"
git -C "$R" add -- "$weird_path"
g8_out="$(cd "$R" && bash "$GATE" 2>&1)"
g8_rc=$?
assert_rc "G8 non-ASCII + space filename -> gate refuses" 1 "$g8_rc"
g8_named="$(printf '%s' "$g8_out" | grep -Fc "$weird_path:2:" || true)"
assert_eq "G8 names the exact file:line" "1" "$g8_named"

setup_repo || { echo "FAIL: G9 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/pre.sh"
git -C "$R" add pre.sh
git -C "$R" commit -q -m "add pre.sh with pre-existing unguarded capture"
git -C "$R" mv pre.sh post.sh
run_gate
assert_rc "G9 pure rename, pre-existing unguarded capture, no content change -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G10 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
real_grep=$(command -v grep)
shim_dir="$R/.shim"
mkdir -p "$shim_dir"
printf '#!/usr/bin/env bash\n[ "$1" = "-Fxq" ] && exit 2\nexec %s "$@"\n' "$real_grep" > "$shim_dir/grep"
chmod +x "$shim_dir/grep"
( cd "$R" && PATH="$shim_dir:$PATH" bash "$GATE" >/dev/null 2>&1 )
assert_rc "G10 added-line lookup error -> fail-closed" 1 "$?"

setup_repo || { echo "FAIL: G11 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
git -C "$R" config color.ui always
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G11 color.ui=always, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G12 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
git -C "$R" config diff.external /bin/true
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G12 diff.external=/bin/true, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G12b setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
( cd "$R" && GIT_EXTERNAL_DIFF=/bin/true bash "$GATE" >/dev/null 2>&1 )
assert_rc "G12b GIT_EXTERNAL_DIFF=/bin/true, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G13 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '*.sh -diff\n' > "$R/.gitattributes"
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G13 .gitattributes -diff, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G13b setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '*.sh diff=blind\n' > "$R/.gitattributes"
git -C "$R" config diff.blind.textconv /bin/true
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G13b textconv=/bin/true, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G14 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf 'x\n' > "$R/target.txt"
ln -s target.txt "$R/scripts.sh"
git -C "$R" add target.txt scripts.sh
git -C "$R" commit -q -m link
rm "$R/scripts.sh"
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G14 symlink -> regular typechange, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G15 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
git -C "$R" commit -q -n -m pre
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\necho more\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
( cd "$R" && GIT_DIFF_OPTS=-u3 bash "$GATE" >/dev/null 2>&1 )
assert_rc "G15 GIT_DIFF_OPTS=-u3, pre-existing capture, unrelated added line -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G15b setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
( cd "$R" && GIT_DIFF_OPTS=-u3 bash "$GATE" >/dev/null 2>&1 )
assert_rc "G15b GIT_DIFF_OPTS=-u3, unguarded capture added -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G16 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
: > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G16 empty new *.sh (no hunk) -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G16b setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
git -C "$R" commit -q -n -m pre
chmod +x "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G16b mode-only change (no hunk) -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G16c setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
git -C "$R" commit -q -n -m pre
git -C "$R" mv scripts.sh renamed.sh
run_gate
assert_rc "G16c pure rename (no hunk) -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G17 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
awk 'BEGIN { print "#!/usr/bin/env bash"; for (i = 0; i < 4000; i++) printf "echo line-%06d-padding-padding-padding-padding\n", i }' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G17 large clean diff (> pipe buffer) -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G18 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\necho a\nT=$(mktemp -d)\necho b\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
git -C "$R" commit -q -n -m pre
git -C "$R" config diff.interHunkContext 5
printf '#!/usr/bin/env bash\necho A\nT=$(mktemp -d)\necho B\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
run_gate
assert_rc "G18 diff.interHunkContext=5, pre-existing capture between edits -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G19 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\necho 2\necho 3\necho 4\necho 5\necho 6\necho 7\necho 8\necho 9\nT=$(mktemp -d)\n' > "$R/:(exclude):*.sh"
printf 'echo b\n' > "$R/b.sh"
git --literal-pathspecs -C "$R" add -- ':(exclude):*.sh' b.sh
run_gate
assert_rc "G19 pathspec-magic filename with an unguarded capture -> gate refuses" 1 "$?"

setup_repo || { echo "FAIL: G19b setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho 3\necho 4\n' > "$R/a*.sh"
git --literal-pathspecs -C "$R" add -- 'a*.sh'
git -C "$R" commit -q -n -m pre
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho 3\necho FOUR\n' > "$R/a*.sh"
printf '#!/usr/bin/env bash\necho b\n' > "$R/ab.sh"
git --literal-pathspecs -C "$R" add -- 'a*.sh' ab.sh
run_gate
assert_rc "G19b glob-named file, sibling it matches staged -> gate ok" 0 "$?"

setup_repo || { echo "FAIL: G20 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
for f in x y; do
    printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho 3\necho 4\necho 5\necho 6\necho 7\necho 8\necho %s\n' "$f" > "$R/$f.sh"
done
git -C "$R" add x.sh y.sh
git -C "$R" commit -q -n -m pre
git -C "$R" config diff.renameLimit 1
for f in x y; do
    git -C "$R" mv "$f.sh" "${f}2.sh"
    printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho 3\necho 4\necho 5\necho 6\necho 7\necho 8\necho %s-renamed\n' "$f" > "$R/${f}2.sh"
done
git -C "$R" add x2.sh y2.sh
run_gate
assert_rc "G20 diff.renameLimit=1, two inexact renames of pre-existing debt -> gate ok" 0 "$?"

if [ "$(id -u)" = 0 ]; then
    echo "SKIP: G21 needs a non-root user (root ignores a read-only file)"
else
    setup_repo || { echo "FAIL: G21 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
    real_mktemp=$(command -v mktemp) || { echo "FAIL: G21 setup: no mktemp -- aborting suite" >&2; exit 1; }
    shim_dir="$R/.shim"
    mkdir "$shim_dir"
    printf '#!/usr/bin/env bash\nd=$("%s" "$@") || exit 1\nif [ "$1" = -d ]; then : > "$d/diff-names.nul" && chmod 444 "$d/diff-names.nul"; fi\nprintf "%%s\\n" "$d"\n' "$real_mktemp" > "$shim_dir/mktemp"
    chmod +x "$shim_dir/mktemp"
    printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"
    git -C "$R" add scripts.sh
    g21_out="$(cd "$R" && PATH="$shim_dir:$PATH" bash "$GATE" 2>&1)"
    g21_rc=$?
    assert_rc "G21 read-only scratch name list -> gate refuses" 1 "$g21_rc"
    case "$g21_out" in
        *"cannot write the staged-name list"*) _pass=$((_pass + 1)) ;;
        *) echo "FAIL: G21 refusal must name the name-list write failure -- got: $g21_out"; _fail=$((_fail + 1)) ;;
    esac
fi

must() {
    "$@" || { echo "FAIL: fixture setup: $* failed -- aborting suite" >&2; exit 1; }
}
must_merge_head() {
    git -C "$R" rev-parse -q --verify MERGE_HEAD >/dev/null || {
        echo "FAIL: $1 setup: no MERGE_HEAD after the merge -- aborting suite" >&2
        exit 1
    }
}

range_repo() {
    setup_repo || return 1
    must git -C "$R" branch -m main
    printf '#!/usr/bin/env bash\necho "one"\n' > "$R/base.sh"
    must git -C "$R" add base.sh
    must git -C "$R" commit -q -m "base"
}

run_range() {
    ( cd "$R" && bash "$GATE" "$@" >/dev/null 2>&1 )
}

range_repo || { echo "FAIL: G22 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "add unchecked capture"
printf 'echo "later unrelated"\n' >> "$R/base.sh"
must git -C "$R" commit -q -am "unrelated later commit"
g22_out="$(cd "$R" && bash "$GATE" --range main 2>&1)"
g22_rc=$?
assert_rc "G22 unchecked capture added in PR range -> range gate refuses" 1 "$g22_rc"
g22_named="$(printf '%s' "$g22_out" | grep -Fc 'pr.sh:2:' || true)"
assert_eq "G22 range gate names the exact file:line" "1" "$g22_named"

range_repo || { echo "FAIL: G23 setup: range_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/debt.sh"
must git -C "$R" add debt.sh
must git -C "$R" commit -q -m "pre-existing debt on main"
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\nT=$(mktemp -d) || exit 1\necho "$T"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "add guarded capture"
run_range --range main
assert_rc "G23 guarded capture in range, untouched debt on main -> range gate ok" 0 "$?"

range_repo || { echo "FAIL: G24 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "add unchecked capture"
printf '#!/usr/bin/env bash\nT=$(mktemp -d) || exit 1\necho "$T"\n' > "$R/pr.sh"
must git -C "$R" commit -q -am "guard it"
run_range --range main
assert_rc "G24 capture added then guarded in range -> range gate ok" 0 "$?"

range_repo || { echo "FAIL: G25 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\necho "pr"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "pr work"
must git -C "$R" checkout -q main
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/main-debt.sh"
must git -C "$R" add main-debt.sh
must git -C "$R" commit -q -m "main gains an unchecked capture"
must git -C "$R" checkout -q feature
must git -C "$R" merge -q --no-edit main
run_range --range main
assert_rc "G25 merge-forward of main's debt, range gate -> ok" 0 "$?"

range_repo || { echo "FAIL: G26 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "pr adds unchecked capture"
must git -C "$R" checkout -q main
printf '#!/usr/bin/env bash\necho "main moved"\n' > "$R/other.sh"
must git -C "$R" add other.sh
must git -C "$R" commit -q -m "main moves on"
must git -C "$R" checkout -q --detach main
must git -C "$R" merge -q --no-ff --no-edit feature
stale_base="$(git -C "$R" rev-parse main~1)" || { echo "FAIL: G26 setup: rev-parse main~1 failed -- aborting suite" >&2; exit 1; }
g26_out="$(cd "$R" && bash "$GATE" --range --merge-ref "$stale_base" 2>&1)"
g26_rc=$?
assert_rc "G26 merge ref carrying the PR's unchecked capture -> range gate refuses" 1 "$g26_rc"
g26_named="$(printf '%s' "$g26_out" | grep -Fc 'pr.sh:2:' || true)"
assert_eq "G26 names the PR's file:line" "1" "$g26_named"

range_repo || { echo "FAIL: G27 setup: range_repo failed -- aborting suite" >&2; exit 1; }
run_range --range no-such-ref
assert_rc "G27 unresolvable range base -> refuses" 1 "$?"

range_repo || { echo "FAIL: G28 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\necho "pr"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "pr work"
must git -C "$R" checkout -q main
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/main-debt.sh"
must git -C "$R" add main-debt.sh
must git -C "$R" commit -q -m "main gains an unchecked capture"
must git -C "$R" checkout -q feature
must git -C "$R" merge -q --no-commit --no-ff main
must_merge_head G28
run_gate
assert_rc "G28 staged merge inheriting main's unchecked capture -> gate ok" 0 "$?"
printf 'invalid-parent\n' >> "$R/.git/MERGE_HEAD"
run_gate
assert_rc "an unreadable additional merge parent refuses the scope" 1 "$?"

range_repo || { echo "FAIL: G29 setup: range_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\necho "a"\necho "shared"\necho "z"\n' > "$R/conf.sh"
must git -C "$R" add conf.sh
must git -C "$R" commit -q -m "conf base"
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\necho "a"\necho "branch side"\necho "z"\n' > "$R/conf.sh"
must git -C "$R" commit -q -am "branch edit"
must git -C "$R" checkout -q main
printf '#!/usr/bin/env bash\necho "a"\necho "main side"\necho "z"\n' > "$R/conf.sh"
must git -C "$R" commit -q -am "main edit"
must git -C "$R" checkout -q feature
g29_merge_rc=0
git -C "$R" merge -q --no-commit --no-ff main >/dev/null 2>&1 || g29_merge_rc=$?
[ "$g29_merge_rc" -ne 0 ] || { echo "FAIL: G29 setup: the conflicting merge did not stop on a conflict -- aborting suite" >&2; exit 1; }
must_merge_head G29
printf '#!/usr/bin/env bash\necho "a"\nT=$(mktemp -d)\necho "z"\n' > "$R/conf.sh"
must git -C "$R" add conf.sh
g29_out="$(cd "$R" && bash "$GATE" 2>&1)"
g29_rc=$?
assert_rc "G29 merge conflict resolution adds an unchecked capture -> gate refuses" 1 "$g29_rc"
g29_named="$(printf '%s' "$g29_out" | grep -Fc 'conf.sh:3:' || true)"
assert_eq "G29 names the resolution's file:line" "1" "$g29_named"

range_repo || { echo "FAIL: G30 setup: range_repo failed -- aborting suite" >&2; exit 1; }
must git -C "$R" checkout -q -b feature
printf '#!/usr/bin/env bash\necho "pr"\n' > "$R/pr.sh"
must git -C "$R" add pr.sh
must git -C "$R" commit -q -m "pr work"
must git -C "$R" checkout -q main
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/main-debt.sh"
must git -C "$R" add main-debt.sh
must git -C "$R" commit -q -m "main gains an unchecked capture"
must git -C "$R" checkout -q feature
must git -C "$R" merge -q --no-commit --no-ff main
must_merge_head G30
printf 'U=$(mktemp -d)\n' >> "$R/pr.sh"
must git -C "$R" add pr.sh
g30_out="$(cd "$R" && bash "$GATE" 2>&1)"
g30_rc=$?
assert_rc "G30 merge adding its own capture beside inherited debt -> gate refuses" 1 "$g30_rc"
g30_named="$(printf '%s' "$g30_out" | grep -Fc 'pr.sh:3:' || true)"
g30_inherited="$(printf '%s' "$g30_out" | grep -Fc 'main-debt.sh' || true)"
assert_eq "G30 names the merge's own line" "1" "$g30_named"
assert_eq "G30 does not name the inherited file" "0" "$g30_inherited"


setup_repo || { echo "FAIL: R1 setup: setup_repo failed -- aborting suite" >&2; exit 1; }
printf '#!/usr/bin/env bash\nT=$(mktemp -d) || exit 1\necho "$T"\n' > "$R/scripts.sh"
git -C "$R" add scripts.sh
printf '#!/usr/bin/env bash\nT=$(mktemp -d)\necho "$T"\n' > "$R/scripts.sh"

real_out="$(cd "$R" && bash "$GATE" 2>&1)"
real_rc=$?
real_named=$(printf '%s' "$real_out" | grep -Fc 'scripts.sh:2:' || true)
correct_value="rc=$real_rc flagged=$([ "$real_named" -gt 0 ] && echo yes || echo no)"

mkdir -p "$R/scripts/hooks" "$R/scripts/lib"
cp "$LIB_DIR/unchecked-mktemp.sh" "$R/scripts/lib/unchecked-mktemp.sh"
mutant="$R/scripts/hooks/check-unchecked-mktemp.mutant.sh"
sed 's#git show "$(blob_spec "$sh_path")"#cat "$sh_path"#' "$GATE" > "$mutant"
chmod +x "$mutant"

red_control_run --cwd "$R" -- sh -c 'bash "'"$mutant"'" 2>&1'
mutant_out="$RED_CONTROL_OUT"
mutant_named=$(printf '%s' "$mutant_out" | grep -Fc 'scripts.sh:2:' || true)
observed="rc=$RED_CONTROL_RC flagged=$([ "$mutant_named" -gt 0 ] && echo yes || echo no)"
red_control_assert \
    --label "R1 staged-vs-working-tree" \
    --observed "$observed" \
    --expect-wrong "rc=1 flagged=yes" \
    --expect-rc 1 \
    --correct "$correct_value" \
    --note "mutant reads the WORKING TREE instead of the staged blob and flags the working-tree-only unguarded line" \
    && _pass=$((_pass + 1)) || _fail=$((_fail + 1))

echo "-- $_pass passed, $_fail failed --"
[ "$_fail" -eq 0 ]

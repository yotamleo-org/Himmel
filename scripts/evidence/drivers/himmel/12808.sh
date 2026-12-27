#!/usr/bin/env bash
# evidence: case 11953-17 of the live-settings guard test hands its brace word to the hook as one command string, not split by bash 3.2.
# not-shown: the hook itself (unchanged) and the full suite run; the Mac mini /bin/bash 3.2.57 run is quoted in the PR body
# mutate: scripts/hooks/test-block-edit-live-settings.sh::"$(bash_rc_of "$PRIMARY" "gh api graphql -f b='x .claude/settings.json' | tee $FAKEHOME/.claude/settings.json" HOME="$FAKEHOME")"
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
t="$src/scripts/hooks/test-block-edit-live-settings.sh"
[ -f "$t" ] || fail "no test file"
w="$(mktemp -d "${TMPDIR:?}/ev-12808.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

start="$(grep -n '^assert_rc "11953-17 ' "$t" | cut -d: -f1)"
[ -n "$start" ] && [ "$(printf '%s\n' "$start" | wc -l)" -eq 1 ] || fail "case 11953-17 is missing or repeated"
sed -n "$((start - 1)),$((start + 1))p" "$t" > "$w/case.sh"
[ "$(wc -l < "$w/case.sh")" -eq 3 ] || fail "the case is not three lines"
echo "== case 11953-17 found at line $start"

name=settings
want_c='c="gh api graphql -f {q=1,-Fb=@$FAKEHOME/.claude/'$name'.json}"'
export EXPECT_ARGS="BRCOF_OK|3|/primary|gh api graphql -f {q=1,-Fb=@/fake/.claude/$name.json}|HOME=/fake"
want_call='    "$(bash_rc_of "$PRIMARY" "$c" HOME="$FAKEHOME")"'
[ "$(sed -n 1p "$w/case.sh")" = "$want_c" ] || fail "the command string is not assigned in full before the assert"
sed -n 2p "$w/case.sh" | grep -Eq '^assert_rc "11953-17 a brace word after -f that expands to a -F file read stays judged and denies" 2 \\$' || fail "the assert does not expect rc 2"
[ "$(sed -n 3p "$w/case.sh")" = "$want_call" ] || fail "the assert does not pass the variable to the hook helper"

cat > "$w/head.sh" <<'EOF'
FAKEHOME=/fake PRIMARY=/primary
assert_rc() {
    if [ "$#" -eq 3 ] && [ "$2" = 2 ] && [ "$3" = "$EXPECT_ARGS" ]; then
        echo "assert_rc got: exact"
    else
        echo "assert_rc got: expected=$2 actual=$3"
    fi
}
bash_rc_of() { echo "BRCOF_OK|$#|$1|$2|$3"; }
EOF
cat "$w/head.sh" "$w/case.sh" > "$w/run.sh"

shells=("$BASH")
for b in "${BASH32:-}" /bin/bash; do
    [ -n "$b" ] && [ -x "$b" ] || continue
    case "$("$b" -c 'echo "$BASH_VERSION"' 2>/dev/null)" in 3.2*) shells+=("$b"); break ;; esac
done

echo "== the helper must receive the exact command as one word, and the assert must expect rc 2"
for s in "${shells[@]}"; do
    "$s" "$w/run.sh" > "$w/out" || fail "the synthetic script exited non-zero under bash $("$s" -c 'echo "$BASH_VERSION"')"
    got="$(sed -n 's/^assert_rc got: //p' "$w/out")"
    echo "   $("$s" -c 'echo "bash $BASH_VERSION"'): $got"
    [ "$got" = exact ] || fail "the helper call differs under bash $("$s" -c 'echo "$BASH_VERSION"')"
done

echo "EVIDENCE-CLAIM holds"
exit 0

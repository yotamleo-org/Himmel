#!/usr/bin/env bash
# evidence: the remote-setup suite's Ctrl-C case passes when the suite itself was started with SIGINT ignored (a CI runner or a nohup parent), and fails again once the SIGINT reset in the tty wrapper is taken out
# not-shown: the other 47 suite cases, which the full test-remote-setup.sh run covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
suite="$src/scripts/remote-setup/test-remote-setup.sh"
[ -f "$suite" ] || fail "setup: no test-remote-setup.sh"
mut=$(mktemp "$src/scripts/remote-setup/.ev-10697-mut.XXXXXX") || fail "setup: mktemp"
trap 'rm -f "$mut"' EXIT

# shellcheck disable=SC2016  # a literal perl snippet
fix='$SIG{INT} = "DEFAULT"; '

case_name=bot_sigint_during_onboard_restarts_unit
export SHELL=/bin/bash
run() {
    bash -c "trap '' INT; exec bash \"\$0\" $case_name" "$1" 2>&1
}

echo "== 1. suite as shipped, SIGINT ignored on entry"
out=$(run "$suite")
grep -E "^(ok|FAIL): $case_name" <<< "$out" | sed 's/:.*/: the Ctrl-C case/'
grep -q "^ok: $case_name\$" <<< "$out" || fail "the Ctrl-C case does not pass with SIGINT ignored on entry"
grep -qF "$fix" "$suite" || fail "setup: the SIGINT reset is not in the tty wrapper"

echo
echo "== 2. same suite with the SIGINT reset removed"
awk -v f="$fix" '{ i = index($0, f); if (i) $0 = substr($0, 1, i - 1) substr($0, i + length(f)); print }' "$suite" > "$mut" || fail "setup: mutate"
if grep -qF "$fix" "$mut"; then fail "setup: mutation left the fix in place"; fi
out=$(run "$mut")
grep -E "^(ok|FAIL): $case_name" <<< "$out" | sed 's/:.*/: the Ctrl-C case/'
grep -q "^FAIL: $case_name" <<< "$out" || fail "the Ctrl-C case does not fail without the SIGINT reset"
echo
echo "EVIDENCE-CLAIM holds"

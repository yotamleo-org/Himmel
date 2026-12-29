#!/usr/bin/env bash
# Promise: run-tree-invariant-suites.sh exits 0 when every listed suite passes, exits non-zero and prints the failing suite's name and output when one fails, skips comment and blank rows, leaves out the suites named in TREE_SUITE_SKIP, refuses a missing or empty list, and runs each row with the program its file type needs, refusing an unknown type.
# Platform guard (posix-bash): bash 3.2+.
set -uo pipefail

HERE="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
RUNNER="$HERE/run-tree-invariant-suites.sh"
. "$HERE/../lib/prim.sh" || exit 2
W="$(tmpdir)" || exit 2
trap 'rm -rf "$W"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && echo "       $2"; }

mkdir -p "$W/s"
printf '#!/usr/bin/env bash\necho green-output\nexit 0\n' > "$W/s/test-green.sh"
printf '#!/usr/bin/env bash\necho red-output\nexit 1\n' > "$W/s/test-red.sh"

printf '# a comment\n\n%s\t^x$\n%s\n' "$W/s/test-green.sh" "$W/s/test-green.sh" > "$W/all-green.txt"
out="$(bash "$RUNNER" "$W/all-green.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "1. every suite green: exit 0, no output"; else bad "1. every suite green: exit 0, no output" "rc=$rc out=$out"; fi

printf '%s\t^x$\n%s\t^x$\n' "$W/s/test-green.sh" "$W/s/test-red.sh" > "$W/one-red.txt"
out="$(bash "$RUNNER" "$W/one-red.txt" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then ok "2. one red suite: non-zero exit"; else bad "2. one red suite: non-zero exit" "rc=$rc"; fi
case "$out" in *"FAILED $W/s/test-red.sh"*"red-output"*) ok "3. the failing suite is named with its output" ;; *) bad "3. the failing suite is named with its output" "$out" ;; esac
case "$out" in *green-output*) bad "4. a passing suite stays quiet" "$out" ;; *) ok "4. a passing suite stays quiet" ;; esac

out="$(bash "$RUNNER" "$W/missing.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ]; then ok "5. a missing list: exit 2"; else bad "5. a missing list: exit 2" "rc=$rc out=$out"; fi

printf '# only a comment\n\n' > "$W/empty.txt"
out="$(bash "$RUNNER" "$W/empty.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ]; then ok "6. a list with no suite: exit 2"; else bad "6. a list with no suite: exit 2" "rc=$rc out=$out"; fi

printf '#!/usr/bin/env bash\ntouch "%s/ran"\n' "$W" > "$W/s/test-mark.sh"
printf '%s\t^x$\n%s\t^x$\n' "$W/s/test-mark.sh" "$W/s/test-red.sh" > "$W/mark-red.txt"
out="$(TREE_SUITE_SKIP="$W/s/test-red.sh" bash "$RUNNER" "$W/mark-red.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ -e "$W/ran" ]; then ok "7. a skipped suite does not run: red suite skipped, the kept suite ran, exit 0"; else bad "7. a skipped suite does not run: red suite skipped, the kept suite ran, exit 0" "rc=$rc out=$out"; fi

out="$(TREE_SUITE_SKIP="$W/s/test-red.sh $W/s/test-green.sh" bash "$RUNNER" "$W/one-red.txt" 2>&1)"; rc=$?
if [ "$rc" -eq 2 ]; then ok "8. skipping every suite: exit 2"; else bad "8. skipping every suite: exit 2" "rc=$rc out=$out"; fi

for pkg in ci-orchestrator jira; do
    mkdir -p "$W/repo/scripts/$pkg/node_modules/.bin" "$W/repo/scripts/$pkg/tests"
    printf "#!/usr/bin/env bash\necho \"\$PWD \$*\" >> '%s/vitest-calls'\n" "$W" > "$W/repo/scripts/$pkg/node_modules/.bin/vitest"
    chmod +x "$W/repo/scripts/$pkg/node_modules/.bin/vitest"
    printf 'touch "%s/shelled"\n' "$W" > "$W/repo/scripts/$pkg/tests/a.test.ts"
    printf 'scripts/%s/tests/a.test.ts\t^x$\n' "$pkg" >> "$W/ts.txt"
done
out="$(cd "$W/repo" && bash "$RUNNER" "$W/ts.txt" 2>&1)"; rc=$?
calls="$(cat "$W/vitest-calls" 2>/dev/null)"
if [ "$rc" -eq 0 ] && [ ! -e "$W/shelled" ] \
    && [[ "$calls" == *"/scripts/ci-orchestrator run tests/a.test.ts"* ]] \
    && [[ "$calls" == *"/scripts/jira run tests/a.test.ts"* ]]; then
    ok "9. a .ts row runs with its package's vitest, never a shell"
else
    bad "9. a .ts row runs with its package's vitest, never a shell" "rc=$rc calls=$calls out=$out"
fi

printf 'touch "%s/unknown-ran"\n' "$W" > "$W/s/test-unknown.ts"
printf '%s\t^x$\n' "$W/s/test-unknown.ts" > "$W/unknown.txt"
out="$(bash "$RUNNER" "$W/unknown.txt" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$W/unknown-ran" ] && [[ "$out" == *"unknown file type, not run: $W/s/test-unknown.ts"* ]]; then
    ok "10. a row of unknown type is refused and not run"
else
    bad "10. a row of unknown type is refused and not run" "rc=$rc out=$out"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

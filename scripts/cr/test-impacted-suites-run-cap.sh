#!/usr/bin/env bash
# Promise: --run cuts a large suite log but keeps its failure line, exit code and full log; --uncut prints all; test-*.mjs runs with node.
# selector: names impacted-suites.sh
# Platform guard: POSIX bash 3.2+, coreutils and git.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IS="$REPO_ROOT/scripts/cr/impacted-suites.sh"
work="$(mktemp -d "${TMPDIR:?}/is-run-cap.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT
git init -q "$work/fx" || { echo "FAIL: git init" >&2; exit 1; }
mkdir "$work/tmp"

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=1; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

cat > "$work/fx/test-noisy.sh" <<'NOISY'
i=0
while [ "$i" -lt 1200 ]; do
    printf 'noise line %05d padding padding padding padding padding padding padding padding\n' "$i"
    i=$((i + 1))
    [ "$i" -eq 600 ] && echo "FAIL: widget broke at step 600" >&2
done
exit "${NOISY_RC:-7}"
NOISY
printf 'echo "small ok"\nexit 3\n' > "$work/fx/test-small.sh"

run() { ( cd "$work/fx" && env -u QUIET_RUN_UNCUT -u QUIET_RUN_MAX_BYTES -u NOISY_RC HIMMEL_TMP_ROOT="$work/tmp" "$@" 2>&1 ); }
bytes() { printf '%s\n' "$1" | wc -c | tr -d ' '; }

out="$(run bash "$IS" --run test-noisy.sh)"; rc=$?
if [ "$rc" -eq 7 ]; then pass "exit code is the suite's"; else fail "exit code: $rc"; fi
if [ "$(bytes "$out")" -le 16384 ]; then pass "default cap holds"; else fail "default cap: $(bytes "$out") bytes"; fi
if has "$out" "FAIL: widget broke at step 600"; then pass "failure line kept"; else fail "failure line lost"; fi
log="$(printf '%s\n' "$out" | sed -n 's/.*(log: \([^;]*\);.*/\1/p')"
if [ -f "$log" ] && grep -q 'noise line 00000' "$log" && grep -q 'noise line 01199' "$log"; then
    pass "full log kept and named"
else
    fail "full log: '$log'"
fi

out="$(run NOISY_RC=0 QUIET_RUN_MAX_BYTES=2000 bash "$IS" --run test-noisy.sh)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(bytes "$out")" -le 2000 ]; then pass "a passing run is capped at QUIET_RUN_MAX_BYTES"; else fail "passing run: rc=$rc bytes=$(bytes "$out")"; fi

full="$(run bash test-noisy.sh)"
out="$(run bash "$IS" --run test-noisy.sh --uncut)"; rc=$?
if [ "$rc" -eq 7 ] && [ "$out" = "$full" ]; then pass "--uncut prints every line"; else fail "--uncut: rc=$rc"; fi
out="$(run QUIET_RUN_UNCUT=1 QUIET_RUN_MAX_BYTES=abc bash "$IS" --run test-noisy.sh)"; rc=$?
if [ "$rc" -eq 7 ] && [ "$out" = "$full" ]; then pass "QUIET_RUN_UNCUT=1 prints every line and ignores the cap"; else fail "QUIET_RUN_UNCUT=1: rc=$rc"; fi

out="$(run bash "$IS" --run test-small.sh)"; rc=$?
if [ "$rc" -eq 3 ] && [ "$out" = "small ok" ]; then pass "a small log prints unchanged"; else fail "small log: rc=$rc out='$out'"; fi

printf '// a comment bash cannot read\nconsole.log("node ok");\nprocess.exit(4);\n' > "$work/fx/test-plain.mjs"
out="$(run bash "$IS" --run test-plain.mjs)"; rc=$?
if [ "$rc" -eq 4 ] && [ "$out" = "node ok" ]; then pass "a test named test-*.mjs runs with node"; else fail "test-plain.mjs: rc=$rc out='$out'"; fi

mkdir -p "$work/fx/--check"
cp "$work/fx/test-plain.mjs" "$work/fx/--check/test-plain.mjs"
out="$(run bash "$IS" --run ./--check/test-plain.mjs)"; rc=$?
if [ "$rc" -eq 4 ] && [ "$out" = "node ok" ]; then pass "a folder that looks like an option is a path"; else fail "--check/test-plain.mjs: rc=$rc out='$out'"; fi

printf 'import { test } from "node:test";\ntest("one", () => {});\n' > "$work/fx/test-cases.mjs"
out="$(run bash "$IS" --run test-cases.mjs)"; rc=$?
if [ "$rc" -eq 0 ] && has "$out" "pass 1"; then pass "a test-*.mjs with node:test cases runs with node --test"; else fail "test-cases.mjs: rc=$rc out='$out'"; fi

for cap in abc 999 0128; do
    run QUIET_RUN_MAX_BYTES="$cap" bash "$IS" --run test-small.sh >/dev/null; rc=$?
    if [ "$rc" -eq 2 ]; then pass "cap $cap is refused"; else fail "cap $cap: rc=$rc"; fi
done
run bash "$IS" --uncut >/dev/null; rc=$?
if [ "$rc" -eq 2 ]; then pass "--uncut without --run is refused"; else fail "--uncut alone: rc=$rc"; fi

exit "$FAILED"

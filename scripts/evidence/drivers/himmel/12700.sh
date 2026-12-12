#!/usr/bin/env bash
# evidence: on a host whose uname says Darwin, the shell test runner skips the 8 evidence tool suites loudly instead of failing them, and on Linux its plan still runs them
# not-shown: a real macOS host and bash 3.2 (the Mac mini logs cover those)
# not-shown: the Linux run of the 8 suites themselves and the CI macOS job
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-12700.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

runner="scripts/ci/run-shell-tests.sh"
[ -f "$runner" ] || fail "runner missing from the checkout"
mkdir -p "$w/tree/scripts/evidence" "$w/bin" || fail "fixture folders"
names="compose gate prove publish record render required secret-scan"
for n in $names; do
    cp "scripts/evidence/test-$n.sh" "$w/tree/scripts/evidence/" || fail "fixture copy"
done

printf '#!/usr/bin/env bash\necho ok\n' > "$w/tree/scripts/test-ok.sh" || fail "fixture control suite"

echo "control: the run plan on this Linux host"
bash "$runner" --list "$w/tree" > "$w/linux" 2>&1 || fail "the Linux plan exited $?"
grep -F 'scripts/evidence/' "$w/linux" | grep -F SKIP && fail "Linux skips an evidence suite"
for n in $names; do
    grep -qF "test-$n.sh" "$w/linux" || fail "the Linux plan omits test-$n.sh"
done
echo "all 8 suites are planned to run on Linux"

cat > "$w/bin/uname" <<'SHIM' || fail "uname shim"
#!/bin/sh
[ "${1:-}" = -m ] && exec /usr/bin/uname -m
echo Darwin
SHIM
chmod +x "$w/bin/uname"

echo "the same suites with uname answering Darwin"
export HIMMEL_TMP_ROOT="$w/tmproot"
PATH="$w/bin:$PATH" bash "$runner" "$w/tree" > "$w/out" 2>&1
rc=$?
grep -E '\[(SKIP|FAIL|PASS)\]|scripts/evidence/test-|Summary|^ *(pass|fail|skip)' "$w/out" | sed "s|$w|<scratch>|g"
echo "runner exit code: $rc"
[ "$rc" -eq 0 ] || { tail -8 "$w/out" | cut -c1-200; fail "the runner failed off Linux (exit $rc)"; }
for n in $names; do
    grep -F '[SKIP]' "$w/out" | grep -qF "test-$n.sh" || fail "no loud SKIP line for test-$n.sh"
done
echo "EVIDENCE-CLAIM holds"
exit 0

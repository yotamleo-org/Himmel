#!/usr/bin/env bash
# evidence: a suite run by the bwrap sandbox reads a non-zero session id from ps, where it read 0 before
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh:2404
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
box=$(tmpdir) || fail "setup: tmpdir"
trap 'rm -r -f "$box"' EXIT
mkdir -p "$box/suites" "$box/home" || fail "setup: mkdir"
cat > "$box/suites/test-sid.sh" <<'SHEOF'
#!/usr/bin/env bash
sid=$(ps -o sid= -p "$$" | tr -d '[:space:]')
echo "session id inside the sandbox: ${sid:-empty}"
[ "${sid:-0}" -gt 0 ]
SHEOF

out=$(HOME="$box/home" SUITE_SANDBOX=bwrap HIMMEL_RUNTIME_PREFLIGHT=0 bash "$src/scripts/ci/run-shell-tests.sh" "$box/suites" 2>&1); rc=$?
grep -E 'session id inside|^\[(PASS|FAIL)\]|refusing' <<< "$out"
grep -q 'session id inside the sandbox:' <<< "$out" || grep -q '^\[PASS\]' <<< "$out" || fail "setup: the probe suite did not run (rc=$rc)"
[ "$rc" -eq 0 ] || fail "the sandboxed suite reads no session id of its own"
echo "EVIDENCE-CLAIM holds"

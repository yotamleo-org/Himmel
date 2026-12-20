#!/usr/bin/env bash
# evidence: a suite run by the bwrap sandbox reads a non-zero session id from ps, where it read 0 before
# mutate: scripts/ci/run-shell-tests.sh:2415
# not-shown: the VM lease and launch-guest suites that read the session id; a one-line probe suite stands in (https://man7.org/linux/man-pages/man2/setsid.2.html)
# not-shown: the VM lease and launch-guest suites that read the session id; a one-line probe suite stands in
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
box=$(tmpdir) || fail "setup: tmpdir"
disk=""
trap 'rm -r -f "$box" ${disk:+"$disk"}' EXIT
disk=$(TMPDIR="$src" tmpdir) || fail "setup: disk tmpdir"
export HIMMEL_TMP_ROOT="$disk"
mkdir -p "$box/suites" "$box/home" || fail "setup: mkdir"
cat > "$box/suites/test-sid.sh" <<'SHEOF'
#!/usr/bin/env bash
inner=$(readlink /proc/self/ns/pid) || { echo "inner pid ns unreadable"; exit 1; }
[ -n "$PROBE_HOST_PIDNS" ] && [ -n "$inner" ] && [ "$inner" != "$PROBE_HOST_PIDNS" ] || { echo "pid ns not isolated (host=$PROBE_HOST_PIDNS inner=$inner)"; exit 1; }
sid=$(ps -o sid= -p "$$" | tr -d '[:space:]')
echo "session id inside the sandbox: ${sid:-empty}"
[ "${sid:-0}" -gt 0 ]
SHEOF

out=$(PROBE_HOST_PIDNS="$(readlink /proc/self/ns/pid)" SUITE_DIRECT='' HOME="$box/home" SUITE_SANDBOX=bwrap SUITE_LOCK=0 HIMMEL_RUNTIME_PREFLIGHT=0 bash "$src/scripts/ci/run-shell-tests.sh" "$box/suites" 2>&1); rc=$?
grep -E 'session id inside|inner pid ns unreadable|pid ns not isolated|^\[(PASS|FAIL)\]|refusing' <<< "$out"
grep -qE 'session id inside the sandbox:|inner pid ns unreadable|pid ns not isolated|^\[PASS\]' <<< "$out" || fail "setup: the probe suite did not run (rc=$rc)"
[ "$rc" -eq 0 ] || fail "the probe was not isolated in its pid namespace with a session id of its own"
echo "EVIDENCE-CLAIM holds"

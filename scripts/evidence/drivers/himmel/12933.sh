#!/usr/bin/env bash
# evidence: run-shell-tests.sh --list plans the suites without taking the cgroup-run.sh suite re-exec (and so without waiting for a suite slot), while a real run, a --list that is the value of --skip-extra, and a --list after -- are still wrapped.
# not-shown: live systemd cgroup, the real six-slot suite semaphore and a fleet at capacity
# mutate: scripts/ci/run-shell-tests.sh:212
# not-shown: live systemd cgroup, the real six-slot suite semaphore and a fleet at capacity (https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/ci/run-shell-tests.sh ] || fail "no runner at this ref"
[ -d scripts/lib ] || fail "no scripts/lib at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-12933.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fx="$w/fx"
mkdir -p "$fx/scripts" "$fx/probe" || { echo "setup: no fixture tree"; exit 2; }
cp -R scripts/ci scripts/lib "$fx/scripts/" || { echo "setup: no fixture copy"; exit 2; }
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/probe/test-a.sh"
git -C "$fx" init -q || { echo "setup: no fixture repository"; exit 2; }

log="$w/cgroup-calls.log"
cat > "$fx/scripts/lib/cgroup-run.sh" <<STUB
#!/usr/bin/env bash
case "\$1" in --armed) exit 0 ;; esac
printf '%s\n' "\$*" >> "$log"
exit 0
STUB

wrapped=0
runner() {
    : > "$log"
    out="$(cd "$fx" && HIMMEL_BATCH_SCOPE='' HIMMEL_SUITE_SLOT_HELD='' \
        SUITE_LOCK_DIR="$w/lock" HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" \
        bash scripts/ci/run-shell-tests.sh --scan-repo-of-script "$@" 2>&1)"
    rc=$?
    wrapped=0
    [ -s "$log" ] && wrapped=1
    return 0
}

echo "1. run-shell-tests.sh --list probe, with an armed cgroup-run.sh stub"
runner --list probe
echo "   exit $rc, wrapped in cgroup-run.sh --kind suite: $wrapped"
[ "$wrapped" -eq 0 ] || fail "--list took the cgroup-run.sh --kind suite re-exec"
case "$out" in *'(--list: nothing executed)'*) ;; *) fail "--list did not print the plan" ;; esac

echo "2. the same runner without --list"
runner probe
echo "   exit $rc, wrapped: $wrapped"
[ "$wrapped" -eq 1 ] || fail "a run without --list was not wrapped"

echo "3. --skip-extra --list probe (--list is the value)"
runner --skip-extra --list probe
echo "   exit $rc, wrapped: $wrapped"
[ "$wrapped" -eq 1 ] || fail "--skip-extra --list was not wrapped"

echo "4. -- --list"
runner -- --list
echo "   exit $rc, wrapped: $wrapped"
[ "$wrapped" -eq 1 ] || fail "-- --list was not wrapped"

echo "EVIDENCE-CLAIM holds"

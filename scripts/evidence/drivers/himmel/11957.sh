#!/usr/bin/env bash
# evidence: a sandboxed runner on 24 CPUs with 24 GiB available takes 4 suite slots, a run-alone suite holds the host suite lock exclusively while it runs, and required evidence on a host with no sandbox fails the prepublish check.
# not-shown: four real bwrap suite runs side by side, their RAM use and speed-up (CPU count, RAM, sandbox state and the non-Linux host are stubbed), and the parallel non-shell suites
# mutate: scripts/ci/run-shell-tests.sh:2354
# shellcheck disable=SC2016,SC2034,SC2154,SC2329
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
runner="$PWD/scripts/ci/run-shell-tests.sh"
publish="$PWD/scripts/cr/pr-check-prepublish.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-11957.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset SUITE_SLOTS SUITE_JOBS SUITE_LOCK SUITE_LOCK_WAIT HIMMEL_SUITE_LOCK_HELD HIMMEL_SUITE_HOST_LOCK_HELD

block="$(sed -n '/^_ncpu=\$(getconf/,/^\[ -z "\${SUITE_SLOTS:-}" \]/p' "$runner")"
[ -n "$block" ] || fail "no slot default in the runner"
slots="$(
  getconf() { echo 24; }
  awk() { echo 25165824; }
  sandbox_active=1
  eval "$block"
  echo "$suite_slots"
)"
echo "slots on 24 CPUs with 24 GiB: $slots"
[ "$slots" = 4 ] || fail "the runner takes $slots slots, not 4"

mkdir -p "$w/u" "$w/suites" "$w/locks"
cat > "$w/suites/test-alone.sh" <<SHEOF
#!/usr/bin/env bash
! flock -n -s "$w/locks/himmel-shell-suite-host.rw" true # prim-ok: probes the runner's shared/exclusive lock, which with_lock cannot express
SHEOF
printf '*/test-alone.sh fixed port\n' > "$w/deny.txt"
if ! HOME="$w/u" HIMMEL_TMP_ROOT="$w/t" SUITE_SANDBOX=off SUITE_JOBS=1 SUITE_PARALLEL_DENY="$w/deny.txt" SUITE_LOCK_DIR="$w/locks/one.lock" \
  bash "$runner" "$w/suites" > "$w/run.out" 2>&1; then
  cat "$w/run.out"
  fail "a run-alone suite does not hold the host suite lock exclusively"
fi
echo "run-alone suite: host lock held exclusively"

fn="$(sed -n '/^evidence_header() {/,/^}/p' "$publish")"
[ -n "$fn" ] || fail "no evidence header check"
refused="$(
  git() { [ "$1" != show ] || printf '#!/usr/bin/env bash\n# mutate: a:1\n'; }
  uname() { echo Darwin; }
  fail() { printf '%s: %s\n' "$1" "$2"; }
  die() { echo "die: $1"; }
  tip=x mutate="" tmp="$w"
  eval "$fn"
  evidence_header x-1
)"
echo "required evidence without a sandbox: ${refused:-passed over}"
[ "$refused" = "evidence: no sandbox" ] || fail "required evidence that cannot be recorded is not refused"

echo "EVIDENCE-CLAIM holds"

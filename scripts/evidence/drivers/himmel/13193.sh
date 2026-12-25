#!/usr/bin/env bash
# evidence: A suite started by the shell test runner no longer sees the outer run's suite selection, while a mode the suite sets itself still reaches its own nested run.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::unset SUITE_TIER_MODE SUITE_CHANGED_SINCE
# not-shown: a real pull request shard; the driver runs the runner on a throwaway folder of two fixture suites. See https://github.com/yotamleo-org/Himmel
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP: $1"; exit 2; }

unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_REPORT_PR SUITE_TIER SUITE_CONDITIONAL SUITE_REQUIRE_TOOL SUITE_TIERS_TSV GUARD_CORPUS_TIER

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
runner="$root/scripts/ci/run-shell-tests.sh"
[ -f "$runner" ] || setup "no repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-13193.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/outer" "$w/inner" || setup "no fixture directories"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/inner/test-x.sh" || setup "cannot write the inner suite"
cat > "$w/outer/test-env.sh" <<'SHEOF' || setup "cannot write the outer suite"
#!/usr/bin/env bash
d="$(dirname "$0")/.."
for v in SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_REPORT_PR SUITE_TIER SUITE_CONDITIONAL \
         SUITE_REQUIRE_TOOL SUITE_TIERS_TSV; do
  [ -z "${!v+x}" ] || printf '%s ' "$v"
done > "$d/leaked"
bash "$EV_RUNNER" --list "$d/inner" > "$d/inherit" 2>&1
env -u SUITE_CHANGED_SINCE SUITE_TIER_MODE=daily bash "$EV_RUNNER" --list "$d/inner" > "$d/own" 2>&1
exit 0
SHEOF
chmod +x "$w/inner/test-x.sh" "$w/outer/test-env.sh" || setup "cannot mark the fixtures executable"

echo "== outer run: SUITE_TIER_MODE=fast with a tier table naming test-x.sh"
out="$(cd "$w" && EV_RUNNER="$runner" SUITE_TIMEOUT=120 SUITE_JOBS=1 HIMMEL_TMP_ROOT="$w/tmp-root" \
  SUITE_LOCK_DIR="$w/suite.lock" SUITE_HOST_LOCK="$w/host" \
  SUITE_TIER_MODE=fast SUITE_TIER='test-x.sh  extended' bash "$runner" "$w/outer" 2>&1)"
rc=$?
if [ ! -f "$w/leaked" ] || [ ! -f "$w/own" ]; then
  tail -15 <<< "${out//$w/W}"
  setup "the suite left no record (runner rc=$rc)"
fi

view="$(cat "$w/leaked")"
row="$(grep -E '^\[(RUN |SKIP)\] .*test-x\.sh' "$w/inherit")"
echo "  selection variables the suite sees: [$view]"
echo "  nested plan: ${row//$w/W}"
[ -z "$view" ] || fail "the suite inherited the outer selection"
grep -q '^\[RUN \] ' <<< "$row" || fail "the nested run filtered the suite by the outer selection"

echo "== the suite sets SUITE_TIER_MODE=daily on its own nested run"
own="$(grep -E 'test-x\.sh' "$w/own")"
echo "  nested plan: ${own//$w/W}"
grep -q 'tier: not daily (SUITE_TIER_MODE=daily' <<< "$own" || fail "the suite's own mode did not reach its nested run"
echo "EVIDENCE-CLAIM holds"

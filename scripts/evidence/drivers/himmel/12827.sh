#!/usr/bin/env bash
# evidence: the cleaned test files carry no cygpath conversion, and the Hermes parity guard suite passes without its path wrapper.
# not-shown: macOS, product code, and the test files left for a later slice
set -u

files="scripts/afk/test-build-plan.sh
scripts/afk/test-morning-report.sh
scripts/afk/test-self-heal.sh
scripts/afk/test-stop-marker.sh
scripts/chief/test-base-status.sh
scripts/chief/test-sweep-cr-threads.sh
scripts/cr/test-file-deferred-issues.sh
scripts/cr/test-hermes-critic.sh
scripts/cr/test-install-cr-gate.sh
scripts/graphify/test-graph-publish.sh
scripts/graphify/test-graph-refresh.sh
scripts/hermes/test-invoke.sh
scripts/hermes/test-parity-guard.sh
scripts/install/test-himmel-ops-plugin-enablement.sh
scripts/install/test-mcp-profile-providers.sh
scripts/install/test-observability-stack-manifest.sh
scripts/lanes/test-worker-pr-open.sh
scripts/lanes/tests/bench-dispatch-luna.test.mjs
scripts/luna/test-backfill-sessions.sh
scripts/luna/test-graphmap-cadence.sh
scripts/luna/test-pipeline-cadence.sh
scripts/luna/test-qmd-cadence.sh
scripts/luna/test-qmd-reindex.sh
scripts/machine-setup/test-install-plugins-autoupdate.sh
scripts/machine-setup/test-install-plugins-diagnostics.sh
scripts/machine-setup/test-reconcile-enabled-plugins.sh
scripts/observability/test-promtool-validation.sh
scripts/setup/test-check-user-slug.sh
scripts/telegram/test-phi-egress-guard-parity.sh
scripts/test-clean-garden-accounting.sh
scripts/test-clean-only.sh
scripts/test-clean-prune-strays.sh
scripts/test-clean-stray-sweep.sh
scripts/test-cr-marker-sweep.sh
scripts/test-himmel-doctor.sh
scripts/test-retitle.sh
scripts/test-sweep-health.sh
scripts/test-user-slug-resolve.sh
scripts/tests/testlib-himmel-doctor.sh"

echo "1. cleaned test files that still name cygpath"
total=0
left=0
for f in $files; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this ref"; exit 1; }
    total=$((total + 1))
    grep -q 'cygpath' "$f"
    case $? in
        0) left=$((left + 1)); echo "   $f" ;;
        1) ;;
        *) echo "EVIDENCE-CLAIM fails: cannot read $f"; exit 1 ;;
    esac
done
echo "   $left of $total files"

echo "2. bash scripts/hermes/test-parity-guard.sh"
out="$(bash scripts/hermes/test-parity-guard.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | tail -n 4 | sed 's/^/   /'
echo "   exit $rc"

bad=""
[ "$left" -eq 0 ] || bad="$bad cygpath-left"
{ [ "$rc" -eq 0 ] && grep -qx 'ALL PASS' <<<"$out"; } || bad="$bad parity-guard-suite"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

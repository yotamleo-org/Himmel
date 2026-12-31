#!/usr/bin/env bash
# evidence: chief-kit and lane scripts whose usage text was only a header comment print it for --help, and a script that answers by its exit status exits 2 for it.
# verify: fix
# mutate: scripts/handover/chief-kit/chain-add.sh::Both tickets must be open, share a fixVersion and be joined by a Jira Blocks link.
# not-shown: what the scripts did with --help before this change (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
tree=$(pwd)
fails=""

check() {
    local run="$1" path="$2" code="$3" want="$4" out rc
    out=$(CLAUDECODE='' "$run" "$tree/$path" --help 2>/dev/null </dev/null)
    rc=$?
    case "$out" in
        *"$want"*) ;;
        *) fails="$fails $path text;" ;;
    esac
    [ "$rc" = "$code" ] || fails="$fails $path exit $rc;"
    echo "$path: exit $rc"
}

s=scripts/handover/chief-kit
check node $s/board-section.mjs 0 'board-section.mjs - '
check bash $s/chain-add.sh 0 'Both tickets must be open, share a fixVersion and be joined by a Jira Blocks link.'
check bash $s/chain-plan.sh 2 'chain-plan.sh - '
check node $s/chain-state.mjs 0 'chain-state.mjs - '
check bash $s/ci-cadence.sh 0 'ci-cadence.sh - '
check bash $s/ci-guardrail.sh 0 'ci-guardrail.sh - '
check node $s/cloud-liveness.mjs 0 'cloud-liveness.mjs - '
check bash $s/critic-seal.sh 0 'critic-seal.sh - '
check node $s/drift-summary.mjs 0 'drift-summary.mjs - '
check bash $s/file-slices.sh 0 'file-slices.sh - '
check node $s/fleet.mjs 0 'fleet.mjs - '
check bash $s/graph-pass-detached.sh 0 'graph-pass-detached.sh - '
check bash $s/handoff-facts.sh 0 'handoff-facts.sh - '
check bash $s/ice-followups.sh 0 'ice-followups.sh - '
check bash $s/intake-backfill.sh 0 'intake-backfill.sh - '
check bash $s/judge-desk.sh 0 'judge-desk.sh - '
check bash $s/judge-queue.sh 0 'judge-queue.sh - '
check bash $s/known-bugs-sync.sh 0 'known-bugs-sync.sh - '
check bash $s/orphan-scan.sh 0 'orphan-scan.sh - '
check bash $s/priority-prune.sh 0 'priority-prune.sh - '
check bash $s/queue-prune.sh 0 'queue-prune.sh - '
check bash $s/readiness.sh 0 'readiness.sh - '
check bash $s/stop-worker-processes.sh 0 'stop-worker-processes.sh - '
check bash $s/stuck-scan.sh 0 'stuck-scan.sh - '
check bash $s/trust-owner-sample.sh 0 'trust-owner-sample.sh - '
check bash $s/trust-reach-sample.sh 0 'trust-reach-sample.sh - '
check bash $s/trust-refusal-sample.sh 0 'trust-refusal-sample.sh - '
check bash $s/trust-slot-sample.sh 0 'trust-slot-sample.sh - '
check bash $s/vault-status.sh 0 'vault-status.sh - '
check bash $s/version-counts-check.sh 2 'version-counts-check.sh - '
check bash $s/version-status-audit.sh 2 'version-status-audit.sh - '
check bash $s/versionless-done.sh 0 'versionless-done.sh - '
check bash $s/vm-runner.sh 0 'vm-runner.sh - '
check bash $s/worker-budget.sh 2 'worker-budget.sh - '

s=scripts/lanes
check node $s/build-class.mjs 0 'build-class.mjs - '
check node $s/effort-route.mjs 0 'effort-route.mjs - '
check node $s/fanout-plan.mjs 0 'fanout-plan.mjs - '
check bash $s/lane-parity-check.sh 2 'lane-parity-check.sh - '
check node $s/launch-site-scan.mjs 2 'launch-site-scan.mjs - '
check bash $s/profile-settings.sh 2 'profile-settings.sh - '
check node $s/vendored-skill-dupes.mjs 2 'vendored-skill-dupes.mjs - '
check bash $s/worker-cost-report.sh 0 'worker-cost-report.sh - '

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"

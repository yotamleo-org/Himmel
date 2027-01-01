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
    out=$(CLAUDECODE='' "$run" "$tree/$path" --help 2>"${5:-/dev/null}" </dev/null)
    rc=$?
    case "$out" in
        *"$want"*) ;;
        *) fails="$fails $path text;" ;;
    esac
    [ "$rc" = "$code" ] || fails="$fails $path exit $rc;"
    echo "$path: exit $rc"
}

s=scripts/station-ops
check bash $s/autologin.sh 2 'A login keyring stays locked'
check bash $s/docker.sh 2 'stop takes docker.socket first'
check bash $s/system-update.sh 2 'The full log is /var/log/himmel/ops/<id>.log.'
check node scripts/trust/wire-trust-hooks.mjs 2 'an ambiguous one is refused'
check node scripts/ci/codeowner-review-gate.mjs 2 'at least one changed file and one matching owner'
check bash scripts/ci/home-canary.sh 2 'its report names no suites that never ran'
check node scripts/ci/js-suite-manifest.mjs 0 'A path resolves against its report'

s=scripts/handover/chief-kit
check node $s/board-section.mjs 0 'redacted: <count>'
check bash $s/chain-add.sh 0 'Both tickets must be open, share a fixVersion and be joined by a Jira Blocks link.'
check bash $s/chain-plan.sh 2 'chain-graph.py --open --json'
check node $s/chain-state.mjs 0 '--done-days'
check bash $s/ci-cadence.sh 0 'SKIP: the whole run was skipped'
check bash $s/ci-guardrail.sh 0 'do not name the live folder'
check node $s/cloud-liveness.mjs 0 'unshepherded'
check bash $s/critic-seal.sh 0 'above the verdict line'
check node $s/drift-summary.mjs 0 'a known checker bug whose ticket is not Done'
check bash $s/file-slices.sh 0 'do not run it again before'
check node $s/fleet.mjs 0 '--handover-root <dir>'
check bash $s/handoff-facts.sh 0 'the 5-hour and 7-day use'
check bash $s/ice-followups.sh 0 'follow-up, deferred or residual'
check bash $s/intake-backfill.sh 0 'HIMMEL_DOOR_REPO'
check bash $s/judge-desk.sh 0 'GO-DRAFT <line>, HOLD-DRAFT or WAIT-DRAFT'
check bash $s/judge-queue.sh 0 'QUEUE? <path>'
check bash $s/known-bugs-sync.sh 0 'while a focus refresh runs'
check bash $s/orphan-scan.sh 0 'orphan finished <name> pr=<n> merged=<sha>'
check bash $s/priority-prune.sh 0 '--from-chains STATE_JSON [--registry FILE]'
check bash $s/queue-prune.sh 0 'specs/history/chief-live-state-<doc stem>.md'
check bash $s/readiness.sh 2 'usage: readiness.sh append' /dev/stdout
check bash $s/stop-worker-processes.sh 0 'and every process it started'
check bash $s/stuck-scan.sh 0 'STUCK_SCAN_PR_LIMIT'
check bash $s/trust-owner-sample.sh 0 'chief-go   a chief doc says READY'
check bash $s/trust-reach-sample.sh 0 'operator-step'
check bash $s/trust-refusal-sample.sh 0 'No command text is read out'
check bash $s/trust-slot-sample.sh 0 'While a fleet hold or a dispatch pause stands'
check bash $s/vault-status.sh 0 'pre-commit hook by hand'
check bash $s/version-counts-check.sh 2 'Only the open counts decide'
check bash $s/version-status-audit.sh 2 'UNKNOWN: no owner was found'
check bash $s/versionless-done.sh 0 'would-set <KEY> <version>'
check bash $s/vm-runner.sh 0 'DISAGREE:<up>/<want>,online=<n>'
check bash $s/worker-budget.sh 2 'in an ordinary Bash call, not in a Monitor'

s=scripts/lanes
check node $s/build-class.mjs 0 'five or more code files'
check node $s/effort-route.mjs 0 'node effort-route.mjs <record.json>'
check node $s/fanout-plan.mjs 0 'A destructive item'
check bash $s/lane-parity-check.sh 2 'Claude Code, Codex CLI, Gemini'
check node $s/launch-site-scan.mjs 2 'near the launch'
check bash $s/profile-settings.sh 2 'HIMMEL_PROFILE_REPO'
check node $s/vendored-skill-dupes.mjs 2 'keep the upstream plugin'
check bash $s/worker-cost-report.sh 0 'Tab-separated: group, number of workers'

check bash scripts/api-lane/strip-env.sh 2 'without the Anthropic credentials'
check node scripts/api-lane/cache-report.mjs 2 'cheaper TTL per call kind and model'
check bash scripts/cr/cr-reset.sh 2 'not deleted'
check bash scripts/handover/chief-kit/run-suite.sh 2 'CHECKPOINT <i>/<n> <root>'
check bash scripts/handover/chief-kit/delta-class.sh 2 'sage: delta-class.sh'

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"

#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-run-shell-tests-ledger-fresh.sh -- Case 22-fresh, the committed ledger balances measured shard time.
#
# Split from scripts/ci/test-run-shell-tests.sh so no CI shard is bounded by one
# runner self-test file: the sharder parallelises across FILES. Siblings: test-run-shell-tests.sh (Cases 1-25) and test-run-shell-tests-retry.sh (Cases 26-34).
# Shared fixtures (grepq, pass/fail, the sandboxed lock) are in run-shell-tests-fixture.sh.
#
# Usage: bash scripts/ci/test-run-shell-tests-ledger-fresh.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

run_lines() { grep -F '[RUN ] ' <<< "$1" | sed 's/^\[RUN \] //'; }

echo "== Case 22-fresh: the committed ledger balances measured shard time =="
sb22w=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22w.XXXXXX") || { fail "22w: mktemp failed"; sb22w=""; }
if [ -n "$sb22w" ]; then
fix22w="$sb22w/measured.tsv"
cat > "$fix22w" <<'FIXEOF'
marketplace/plugins/himmel-ops/hooks/test-block-agent-native-egress.sh	12
marketplace/plugins/obsidian-triage/tests/test-fxtwitter-enrich.sh	94
marketplace/plugins/obsidian-triage/tests/test-ig-media-enrich.sh	17
marketplace/plugins/obsidian-triage/tests/test-requirements-resolve-ci-mode.sh	1
marketplace/plugins/obsidian-triage/tests/test-yt-scrapling.sh	32
marketplace/plugins/telegram-himmel/tests/test-telegram-poller-gate.sh	12
scripts/afk/test-self-heal.sh	12
scripts/api-lane/test-claude-api.sh	286
scripts/chief/test-base-status.sh	15
scripts/ci/test-billed-optin.sh	45
scripts/ci/test-check-ci-install-locks.sh	54
scripts/ci/test-check-flags.sh	20
scripts/ci/test-ci-lint-tree-gates.sh	31
scripts/ci/test-home-canary.sh	42
scripts/ci/test-impacted-selection.sh	34
scripts/ci/test-knockout-gate.sh	36
scripts/ci/test-queue-latency.sh	24
scripts/ci/test-run-shell-tests-discovery.sh	24
scripts/ci/test-run-shell-tests-flake.sh	20
scripts/ci/test-run-shell-tests-impacted.sh	18
scripts/ci/test-run-shell-tests-ledger-fresh.sh	150
scripts/ci/test-run-shell-tests-parallel.sh	94
scripts/ci/test-run-shell-tests-retry.sh	90
scripts/ci/test-run-shell-tests-rotation-cursor.sh	14
scripts/ci/test-run-shell-tests-rotation-guards.sh	14
scripts/ci/test-run-shell-tests-rotation.sh	14
scripts/ci/test-run-shell-tests-timing.sh	131
scripts/ci/test-run-shell-tests.sh	176
scripts/ci/test-suite-concurrency.sh	166
scripts/ci/test-suite-lock-brand-gap.sh	18
scripts/ci/test-suite-lock-orphan-reaper.sh	18
scripts/ci/test-suite-tiers.sh	56
scripts/ci/test-tier-replay.sh	60
scripts/ci/test-tier-replay-b.sh	95
scripts/ci/test-tier-replay-c.sh	135
scripts/cloud/test-parity-probe.sh	9
scripts/codex/test-dispatch-codex-exec.sh	229
scripts/codex/test-hook-smoke-demo.sh	17
scripts/cr/test-claude-floor-review.sh	29
scripts/cr/test-clear-cr-marker-b.sh	194
scripts/cr/test-clear-cr-marker-c.sh	265
scripts/cr/test-clear-cr-marker.sh	195
scripts/cr/test-cr-guarded-closure.sh	16
scripts/cr/test-critic-first-pass-claude.sh	107
scripts/cr/test-critic-first-pass.sh	190
scripts/cr/test-critic-panel-fallback.sh	39
scripts/cr/test-critic-panel.sh	263
scripts/cr/test-dependabot-go.sh	100
scripts/cr/test-finding-reraise.sh	88
scripts/cr/test-impacted-suites-b.sh	120
scripts/cr/test-impacted-suites-c.sh	110
scripts/cr/test-impacted-suites-d.sh	130
scripts/cr/test-impacted-suites.sh	191
scripts/cr/test-ledger-append.sh	108
scripts/cr/test-panel-first-pass.sh	311
scripts/cr/test-pr-check-context.sh	316
scripts/docs/test-dev-graph.sh	6
scripts/docs/test-docs-dropped-terms.sh	23
scripts/eval/guard-corpus/test-guard-corpus.sh	85
scripts/eval/lane-quality/test-lane-quality-calibration.sh	36
scripts/eval/lane-quality/test-lane-quality.sh	88
scripts/eval/lane-quality/test-trajectory.sh	8
scripts/eval/mcp-tasks-probe/test-probe.sh	4
scripts/eval/qmd-quality/test-qmd-burst-proof.sh	4
scripts/eval/relay-cost/test-relay-cost.sh	16
scripts/eval/retrieval-eval/test-retrieval-eval.sh	40
scripts/eval/review-panel/test-review-panel.sh	125
scripts/eval/review-panel/test-review-panel-c.sh	70
scripts/eval/review-panel/test-review-panel-d.sh	78
scripts/eval/routing/test-score.sh	17
scripts/eval/steering-cull/test-steering-cull.sh	12
scripts/eval/test-eval-runs.sh	16
scripts/eval/worker-digest/test-worker-ledger.sh	46
scripts/guardrails/test-check-git-env-scrub.sh	50
scripts/guardrails/test-graphify-fence.sh	43
scripts/guardrails/test-hook-probe.sh	6
scripts/guardrails/test-lesson-write-fence.sh	131
scripts/handover/chief-kit/test-append-results.sh	43
scripts/handover/chief-kit/test-board.sh	130
scripts/handover/chief-kit/test-brief-lint.sh	280
scripts/handover/chief-kit/test-chief-kit-e2e.sh	35
scripts/handover/chief-kit/test-chief-wait-b.sh	392
scripts/handover/chief-kit/test-chief-wait-pool.sh	379
scripts/handover/chief-kit/test-chief-wait-r0.sh	37
scripts/handover/chief-kit/test-chief-wait-r0-b.sh	58
scripts/handover/chief-kit/test-chief-wait-r0-c.sh	50
scripts/handover/chief-kit/test-chief-wait-r0-d.sh	162
scripts/handover/chief-kit/test-chief-wait.sh	353
scripts/handover/chief-kit/test-close-wrapped-worker.sh	101
scripts/handover/chief-kit/test-cr-disposition.sh	234
scripts/handover/chief-kit/test-doc-reader-agreement.sh	111
scripts/handover/chief-kit/test-fleet.sh	18
scripts/handover/chief-kit/test-gen-briefs.sh	125
scripts/handover/chief-kit/test-gen-briefs-b.sh	105
scripts/handover/chief-kit/test-gen-briefs-c.sh	100
scripts/handover/chief-kit/test-gen-briefs-d.sh	85
scripts/handover/chief-kit/test-gen-briefs-e.sh	135
scripts/handover/chief-kit/test-go.sh	78
scripts/handover/chief-kit/test-go-b.sh	92
scripts/handover/chief-kit/test-go-c.sh	97
scripts/handover/chief-kit/test-go-d.sh	75
scripts/handover/chief-kit/test-grant-round.sh	62
scripts/handover/chief-kit/test-handover-token-grammar.sh	29
scripts/handover/chief-kit/test-holds.sh	111
scripts/handover/chief-kit/test-judge-ladder.sh	18
scripts/handover/chief-kit/test-live-state.sh	38
scripts/handover/chief-kit/test-next-dispatchable.sh	135
scripts/handover/chief-kit/test-next-dispatchable-b.sh	135
scripts/handover/chief-kit/test-next-dispatchable-c.sh	165
scripts/handover/chief-kit/test-next-dispatchable-d.sh	140
scripts/handover/chief-kit/test-next-dispatchable-e.sh	120
scripts/handover/chief-kit/test-next-dispatchable-f.sh	165
scripts/handover/chief-kit/test-orphan-pr-check.sh	24
scripts/handover/chief-kit/test-ready-check-i.sh	361
scripts/handover/chief-kit/test-ready-check-j.sh	14
scripts/handover/chief-kit/test-ready-check-k.sh	36
scripts/handover/chief-kit/test-ready-check.sh	347
scripts/handover/chief-kit/test-relay-batch.sh	112
scripts/handover/chief-kit/test-series-next.sh	30
scripts/handover/chief-kit/test-series-publish.sh	36
scripts/handover/chief-kit/test-status-drift-b.sh	110
scripts/handover/chief-kit/test-status-drift-c.sh	66
scripts/handover/chief-kit/test-status-drift-d.sh	178
scripts/handover/chief-kit/test-status-drift.sh	95
scripts/handover/chief-kit/test-tick-busedge.sh	23
scripts/handover/chief-kit/test-tick-deadwin.sh	22
scripts/handover/chief-kit/test-tick-fields.sh	289
scripts/handover/chief-kit/test-tick-nolive.sh	32
scripts/handover/chief-kit/test-tick-repair.sh	136
scripts/handover/chief-kit/test-tick-rmqueue.sh	78
scripts/handover/chief-kit/test-tick-rmqueue-b.sh	87
scripts/handover/chief-kit/test-tick-rmqueue-c.sh	133
scripts/handover/chief-kit/test-tick.sh	251
scripts/handover/chief-kit/test-tracker.sh	27
scripts/handover/chief-kit/test-worker-doc-lock.sh	11
scripts/handover/chief-kit/test-worker-event.sh	47
scripts/handover/chief-kit/test-worker-jira-status.sh	182
scripts/handover/chief-kit/test-worker-pretrust.sh	72
scripts/handover/chief-kit/test-wrap-merged.sh	90
scripts/handover/chief-kit/test-write-verdict.sh	120
scripts/handover/chief/test-chief-b.sh	79
scripts/handover/chief/test-chief-b-b.sh	106
scripts/handover/chief/test-chief-c.sh	74
scripts/handover/chief/test-chief-c-b.sh	95
scripts/handover/chief/test-chief-c-c.sh	47
scripts/handover/chief/test-chief-c-d.sh	86
scripts/handover/chief/test-chief-handoff-roundtrip.sh	23
scripts/handover/chief/test-chief.sh	241
scripts/handover/test-generate-morning-briefing.sh	37
scripts/handover/test-handover-root-dotenv.sh	13
scripts/handover/test-merge-fork-pr.sh	24
scripts/handover/test-merge-forward-check.sh	14
scripts/handover/test-merge-on-green-jira-end-state.sh	26
scripts/handover/test-merge-on-green-static-recheck.sh	77
scripts/handover/test-merge-on-green.sh	165
scripts/handover/test-merge-on-green-c.sh	150
scripts/handover/test-pr-merge.sh	73
scripts/handover/test-queue-lock.sh	86
scripts/handover/test-register-state.sh	11
scripts/handover/test-worker-lifecycle.sh	3
scripts/himmelctl/test/test-luna-config-migration.sh	23
scripts/himmelctl/test/test-versioned-layout.sh	49
scripts/himmelctl/test/test-wizard-adopter-profile.sh	47
scripts/himmelctl/test/test-wizard-config.sh	17
scripts/himmelctl/test/test-wizard-derive.sh	15
scripts/himmelctl/test/test-wizard-luna-sections.sh	32
scripts/himmelctl/test/test-wizard-probes.sh	60
scripts/himmelctl/test/test-wizard-save-profile.sh	21
scripts/himmelctl/test/test-wizard-statusreport.sh	57
scripts/himmelctl/test/test-wizard-vm-mode.sh	20
scripts/hooks/test-auto-approve-safe-bash.sh	72
scripts/hooks/test-auto-arm-on-cap.sh	8
scripts/hooks/test-block-destructive-commands-a.sh	78
scripts/hooks/test-block-destructive-commands-b.sh	70
scripts/hooks/test-block-destructive-commands-c.sh	67
scripts/hooks/test-block-destructive-commands-d.sh	168
scripts/hooks/test-block-docker-privesc.sh	32
scripts/hooks/test-block-git-stash.sh	16
scripts/hooks/test-block-graphify-egress.sh	24
scripts/hooks/test-block-himmel-config-writes.sh	132
scripts/hooks/test-block-read-secrets.sh	61
scripts/hooks/test-block-read-secrets-b.sh	96
scripts/hooks/test-block-read-secrets-c.sh	66
scripts/hooks/test-block-unresolved-cr-merge.sh	574
scripts/hooks/test-block-vault-sweep.sh	13
scripts/hooks/test-bus-deliver-hook.sh	16
scripts/hooks/test-cadence-approve-engines.sh	21
scripts/hooks/test-check-cr-before-push.sh	27
scripts/hooks/test-check-hook-file-parse.sh	10
scripts/hooks/test-ci-doc-invariants.sh	19
scripts/hooks/test-crlf-boundary.sh	39
scripts/hooks/test-end-session-wiki.sh	51
scripts/hooks/test-escape-class-corpus.sh	65
scripts/hooks/test-fork-precommit-core.sh	78
scripts/hooks/test-guard-bus-store.sh	20
scripts/hooks/test-guard-empty-expansion.sh	54
scripts/hooks/test-hook-chain-latency.sh	30
scripts/hooks/test-hook-construct-scaling.sh	80
scripts/hooks/test-hook-rewrite-integrity.sh	38
scripts/hooks/test-log-classifier-denial.sh	11
scripts/hooks/test-qmd-staleness-notice.sh	43
scripts/hooks/test-refresh-where-are-we-on-end.sh	14
scripts/hooks/test-run-hook-with-bash-unroll.sh	29
scripts/hooks/test-session-end-timeout-budget.sh	12
scripts/hooks/test-stop-chief-idle-guard.sh	20
scripts/hooks/test-telegram-session-end.sh	16
scripts/lanes/test-worker-pr-open.sh	92
scripts/lanes/tests/test-stop-worker.sh	7
scripts/lib/test-afk-sudo.sh	113
scripts/lib/test-api-credit-state.sh	23
scripts/lib/test-bank-monitor.sh	9
scripts/lib/test-bank-preflight-fleet.sh	148
scripts/lib/test-bank-preflight.sh	114
scripts/lib/test-claude-headless-trap.sh	17
scripts/lib/test-claude-headless.sh	89
scripts/lib/test-config-audit.sh	91
scripts/lib/test-cr-first-release.sh	84
scripts/lib/test-cr-merge-gate.sh	87
scripts/lib/test-fixture-trap-clean.sh	64
scripts/lib/test-go-gate.sh	151
scripts/lib/test-provenance-read.sh	34
scripts/lib/test-qmd-bin.sh	19
scripts/lib/test-qmd-bounded.sh	21
scripts/lib/test-red-control-lint.sh	17
scripts/lib/test-sandbox-run.sh	39
scripts/lib/test-suite-semaphore.sh	117
scripts/lib/test-suite-semaphore-b.sh	124
scripts/lib/test-suite-semaphore-c.sh	94
scripts/lib/test-timeout-bin.sh	15
scripts/lib/test-wire-pretooluse-hooks.sh	13
scripts/lib/test-wire-statusline.sh	49
scripts/lint/test-shell-lint.sh	58
scripts/luna/test-qmd-cadence.sh	17
scripts/luna/test-qmd-reindex.sh	58
scripts/luna/test-vault-stall-cadence.sh	160
scripts/machine-setup/test-install-plugins-ondemand.sh	20
scripts/machine-setup/test-install-plugins-provenance.sh	15
scripts/machine-setup/test-machine-setup-hermetic.sh	48
scripts/observability/test-tool-call-census.sh	11
scripts/qmd/test-ensure-qmd-daemon-leak.sh	12
scripts/qmd/test-ensure-qmd-daemon.sh	183
scripts/qmd/test-qmd-jina-gate.sh	26
scripts/setup/test-migrate-env.sh	140
scripts/setup/test-migrate-env-b.sh	130
scripts/setup/test-migrate-env-c.sh	130
scripts/station-ops/test-station-ops.sh	150
scripts/statusline/test-hud-composer-parity.sh	0
scripts/statusline/test-usage-cache-producer.sh	24
scripts/telegram/test-dispatch-lane.sh	41
scripts/telegram/test-restart-bridge.sh	67
scripts/test-adopt-features.sh	95
scripts/test-adopt-features-b.sh	120
scripts/test-adopt-hooks-chain.sh	83
scripts/test-adopt-hooks-gates.sh	122
scripts/test-adopt-merge-gate.sh	141
scripts/test-adopt-provenance.sh	231
scripts/test-adopt-sequences.sh	74
scripts/test-check-ci-cache.sh	66
scripts/test-check-ci-run.sh	14
scripts/test-check-ci.sh	140
scripts/test-check-ci-b.sh	155
scripts/test-check-ci-c.sh	130
scripts/test-check-plugin-drift.sh	128
scripts/test-claude-openrouter.sh	76
scripts/test-clean-garden-accounting.sh	20
scripts/test-doctor-cadence.sh	78
scripts/test-e2e-provenance-settings.sh	13
scripts/test-e2e-symmetry-isolation.sh	13
scripts/test-e2e-symmetry.sh	8
scripts/test-himmel-doctor.sh	212
scripts/test-himmel-update-axis-b.sh	11
scripts/test-himmel-update-check.sh	39
scripts/test-himmel-update-clis.sh	11
scripts/test-himmel-update-migrations.sh	27
scripts/test-himmel-update-plugin-update.sh	43
scripts/test-himmel-update-versions.sh	11
scripts/test-lane-mirror-seed.sh	67
scripts/test-luna-upgrade-all.sh	31
scripts/test-quiet-run.sh	20
scripts/test-real-state-guard.sh	27
scripts/test-template-nostash-hooks.sh	58
scripts/test-tmp-reap.sh	49
scripts/test-uninstall-plugins.sh	4
scripts/test-uninstall-provenance-legacy.sh	266
scripts/test-uninstall-provenance-qmd.sh	233
scripts/test-uninstall-provenance-tty-block.sh	246
scripts/test-uninstall-provenance.sh	117
scripts/test-uninstall-provenance-b.sh	76
scripts/test-uninstall-real-home-callers.sh	188
scripts/test-uninstall-real-home-runtime.sh	88
scripts/test-uninstall-routines.sh	112
scripts/test-uninstall-standalone.sh	27
scripts/test-uninstall-ux.sh	147
scripts/test-uninstall.sh	504
scripts/test-worktree-orphans.sh	61
scripts/test-worktree-verbs.sh	38
scripts/testing/test-documented-commands.sh	53
scripts/upstreams/test-upstream-watch.sh	107
scripts/usage/test-usage.sh	82
scripts/vm/test-after-report.sh	28
scripts/vm/test-assert-provenance.sh	32
scripts/vm/test-ci-runner.sh	6
scripts/vm/test-dry-run-restore.sh	11
scripts/vm/test-provenance-roundtrip-dry.sh	68
scripts/vm/test-vm-lock.sh	28
templates/luna-second-brain/scripts/test-upgrade.sh	103
templates/luna-second-brain/scripts/test-vault-autosync-stall.sh	18
templates/luna-second-brain/scripts/test-vault-git.sh	100
FIXEOF
while IFS=$'\t' read -r _p _s; do
  mkdir -p "$sb22w/stubs/$(dirname "$_p")"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$sb22w/stubs/$_p"
  chmod +x "$sb22w/stubs/$_p"
done < "$fix22w"
awk -F'\t' -v r="$sb22w/stubs/" '/^[[:space:]]*#/ { next } { print r $1 "\t" $2 }' \
  "$RST_FIXTURE_DIR/suite-durations.tsv" > "$sb22w/ledger.tsv"
fakebin22w=$(mktemp -d "${TMPDIR:-/tmp}/rst-case22w-fakebin.XXXXXX") || { fail "22w: fakebin mktemp failed"; fakebin22w=""; }
if [ -n "$fakebin22w" ]; then
printf '#!/usr/bin/env bash\necho Darwin\n' > "$fakebin22w/uname"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin22w/sandbox-exec"
chmod +x "$fakebin22w/uname" "$fakebin22w/sandbox-exec"
fi
nfix22w=$(grep -c . "$fix22w")
skip22w=$(awk '/^SKIP_LIST="$/{f=1; next} f && /^"$/{exit} f && /^scripts\//{print $1}' "$RUNNER")
nonlinux22w=$(awk '/^SKIP_LIST_NON_LINUX="$/{f=1; next} f && /^"$/{exit} f && /^scripts\//{print $1}' "$RUNNER")
deny22w=$(awk '!/^[[:space:]]*(#|$)/ { print $1 }' "$RST_FIXTURE_DIR/parallel-deny.txt")
for os22w in "" Darwin Darwin+notool Linux+notool; do
case "$os22w" in *+notool) [ "$(uname -s)" = "Linux" ] || continue ;; esac
tot22w=0; max22w=0; slow22w=0; n22w=0; rc22w=0; capl22w=""
_pass22w="${os22w:-$(uname -s)}"
_uname22w="${_pass22w%%+*}"
_req22w=""
[ "${os22w%+notool}" = "$os22w" ] || _req22w="scripts/handover/chief-kit/test-worker-doc-lock.sh  no-such-tool-22w  # a required tool the host lacks"
_skips22w="$skip22w"
[ "$_uname22w" = "Linux" ] || _skips22w="$skip22w
$nonlinux22w"
nskip22w=$(S22W="$_skips22w" awk -F'\t' 'BEGIN{n=split(ENVIRON["S22W"],a,"\n"); for(i=1;i<=n;i++) k[a[i]]=1} ($1 in k){c++} END{print c+0}' "$fix22w")
nexp22w=$((nfix22w - nskip22w))
_path22w="$PATH"; [ "${os22w%%+*}" != "Darwin" ] || _path22w="$fakebin22w:$PATH"
for _i in 1 2 3 4 5 6 7 8; do
  _out=$(HIMMEL_RUNTIME_PREFLIGHT=0 PATH="$_path22w" SUITE_DURATIONS="$sb22w/ledger.tsv" SUITE_REQUIRE_TOOL="$_req22w" bash "$RUNNER" --list --shard "$_i/8" "$sb22w/stubs" 2>&1) || rc22w=$((rc22w + 1))
  capl22w="$capl22w$_out
"
  _t=0
  while IFS= read -r _p; do
    [ -n "$_p" ] || continue
    _s=$(awk -F'\t' -v k="${_p#"$sb22w"/stubs/}" '$1 == k { print $2 + 0; exit }' "$fix22w")
    [ -n "$_s" ] && n22w=$((n22w + 1))
    while IFS= read -r _g; do
      # shellcheck disable=SC2254  # the list entries are patterns
      case "/${_p#"$sb22w"/stubs/}" in $_g) _s=$(( ${_s:-0} * 4 )); break ;; esac
    done <<< "$deny22w"
    _t=$(( _t + ${_s:-0} ))
    [ "${_s:-0}" -gt "$max22w" ] && max22w=${_s:-0}
  done <<< "$(run_lines "$_out")"
  tot22w=$((tot22w + _t))
  [ "$_t" -gt "$slow22w" ] && slow22w=$_t
done
ncap22w=0
while IFS= read -r _l; do
  _l="${_l#"[SKIP] $sb22w/stubs/"}"
  _p="${_l%% — capability: *}"
  _tool="${_l#* — capability: }"; _tool="${_tool%% not on PATH*}"
  awk -F'\t' -v k="$_p" '$1 == k { f = 1 } END { exit !f }' "$fix22w" || continue
  grep -qxF "$_p" <<< "$_skips22w" && continue
  # shellcheck disable=SC2030
  ( PATH="$_path22w"; command -v "$_tool" >/dev/null 2>&1 ) && continue
  ncap22w=$((ncap22w + 1))
done <<< "$(grep -F "[SKIP] $sb22w/stubs/" <<< "$capl22w" | grep -F ' — capability: ' | sort -u)"
[ "$_uname22w" = "Linux" ] || nexp22w=$((nexp22w - ncap22w))
floor22w=$(( tot22w / 8 )); [ "$max22w" -gt "$floor22w" ] && floor22w=$max22w
bound22w=$(( floor22w * 105 / 100 ))
want22w=$nexp22w; [ "$os22w" != "Linux+notool" ] || want22w=$((nexp22w - 1))
if [ "$rc22w" -eq 0 ] && [ "$n22w" -eq "$want22w" ] && [ "$slow22w" -le "$bound22w" ] \
   && { [ "${os22w%+notool}" = "$os22w" ] || [ "$ncap22w" -eq 1 ]; }; then
  pass "22w (uname=$_pass22w): slowest measured shard ${slow22w}s is within 5% of the ${floor22w}s floor ($n22w suites, $nskip22w skip-listed, $ncap22w tool-absent)"
else
  fail "22w (uname=$_pass22w): slowest measured shard ${slow22w}s vs bound ${bound22w}s (floor ${floor22w}s), $n22w of $nexp22w expected suites placed ($nskip22w skip-listed, $ncap22w tool-absent), $rc22w failed shard listings: refresh scripts/ci/suite-durations.tsv if the ledger is stale"
fi
done
rm -rf "$sb22w" "$fakebin22w"
fi


rst_tally

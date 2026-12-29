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
marketplace/plugins/obsidian-triage/tests/test-ig-media-enrich.sh	20
marketplace/plugins/obsidian-triage/tests/test-requirements-resolve-ci-mode.sh	15
marketplace/plugins/obsidian-triage/tests/test-yt-scrapling.sh	32
marketplace/plugins/telegram-himmel/tests/test-telegram-poller-gate.sh	11
scripts/afk/test-self-heal.sh	11
scripts/api-lane/test-claude-api.sh	286
scripts/chief/test-base-status.sh	16
scripts/ci/test-billed-optin.sh	45
scripts/ci/test-check-ci-install-locks.sh	54
scripts/ci/test-check-flags.sh	23
scripts/ci/test-ci-lint-tree-gates.sh	40
scripts/ci/test-home-canary.sh	36
scripts/ci/test-impacted-selection.sh	28
scripts/ci/test-knockout-gate.sh	26
scripts/ci/test-queue-latency.sh	17
scripts/ci/test-run-shell-tests-discovery.sh	21
scripts/ci/test-run-shell-tests-flake.sh	19
scripts/ci/test-run-shell-tests-impacted.sh	18
scripts/ci/test-run-shell-tests-ledger-fresh.sh	150
scripts/ci/test-run-shell-tests-parallel.sh	94
scripts/ci/test-run-shell-tests-retry.sh	87
scripts/ci/test-run-shell-tests-rotation-cursor.sh	14
scripts/ci/test-run-shell-tests-rotation-guards.sh	15
scripts/ci/test-run-shell-tests-rotation.sh	14
scripts/ci/test-run-shell-tests-timing.sh	82
scripts/ci/test-run-shell-tests.sh	176
scripts/ci/test-suite-concurrency.sh	166
scripts/ci/test-suite-lock-brand-gap.sh	71
scripts/ci/test-suite-lock-orphan-reaper.sh	17
scripts/ci/test-suite-tiers.sh	56
scripts/ci/test-tier-replay.sh	381
scripts/cloud/test-parity-probe.sh	9
scripts/codex/test-dispatch-codex-exec.sh	220
scripts/codex/test-hook-smoke-demo.sh	17
scripts/cr/test-claude-floor-review.sh	29
scripts/cr/test-clear-cr-marker.sh	534
scripts/cr/test-cr-guarded-closure.sh	16
scripts/cr/test-critic-first-pass-claude.sh	107
scripts/cr/test-critic-first-pass.sh	190
scripts/cr/test-critic-panel-fallback.sh	33
scripts/cr/test-critic-panel.sh	263
scripts/cr/test-dependabot-go.sh	9
scripts/cr/test-finding-reraise.sh	50
scripts/cr/test-impacted-suites-b.sh	295
scripts/cr/test-impacted-suites.sh	191
scripts/cr/test-ledger-append.sh	108
scripts/cr/test-panel-first-pass.sh	174
scripts/cr/test-pr-check-context.sh	212
scripts/docs/test-dev-graph.sh	6
scripts/docs/test-docs-dropped-terms.sh	23
scripts/eval/compaction-handoff/test-compaction-ab.sh	18
scripts/eval/graphify-ab/test-graphify-ab.sh	9
scripts/eval/guard-corpus/test-guard-corpus.sh	85
scripts/eval/lane-quality/pilot-4869/test-pilot.sh	53
scripts/eval/lane-quality/test-lane-quality-calibration.sh	42
scripts/eval/lane-quality/test-lane-quality.sh	99
scripts/eval/lane-quality/test-trajectory.sh	8
scripts/eval/mcp-tasks-probe/test-probe.sh	10
scripts/eval/qmd-quality/test-qmd-burst-proof.sh	10
scripts/eval/relay-cost/test-relay-cost.sh	16
scripts/eval/retrieval-eval/test-retrieval-eval.sh	40
scripts/eval/review-panel/test-review-panel.sh	854
scripts/eval/routing/test-score.sh	17
scripts/eval/steering-cull/test-steering-cull.sh	12
scripts/eval/test-eval-runs.sh	16
scripts/eval/worker-digest/test-worker-ledger.sh	41
scripts/graphify/test-graph-cadence.sh	89
scripts/graphify/test-refresh-graph-map-lock.sh	115
scripts/graphify/test-refresh-graph-map-resume.sh	27
scripts/graphify/test-refresh-graph-map.sh	209
scripts/graphify/test-semantic-update.sh	153
scripts/guardrails/test-check-git-env-scrub.sh	52
scripts/guardrails/test-graphify-fence.sh	43
scripts/guardrails/test-hook-probe.sh	12
scripts/guardrails/test-lesson-write-fence.sh	131
scripts/handover/chief-kit/test-append-results.sh	43
scripts/handover/chief-kit/test-auto-go-b.sh	261
scripts/handover/chief-kit/test-auto-go-c.sh	188
scripts/handover/chief-kit/test-auto-go-d.sh	299
scripts/handover/chief-kit/test-auto-go-e.sh	211
scripts/handover/chief-kit/test-auto-go.sh	406
scripts/handover/chief-kit/test-board.sh	106
scripts/handover/chief-kit/test-brief-lint.sh	280
scripts/handover/chief-kit/test-chief-kit-e2e.sh	35
scripts/handover/chief-kit/test-chief-wait-b.sh	392
scripts/handover/chief-kit/test-chief-wait-pool.sh	379
scripts/handover/chief-kit/test-chief-wait-r0.sh	362
scripts/handover/chief-kit/test-chief-wait.sh	353
scripts/handover/chief-kit/test-close-wrapped-worker.sh	100
scripts/handover/chief-kit/test-cr-disposition.sh	214
scripts/handover/chief-kit/test-doc-reader-agreement.sh	114
scripts/handover/chief-kit/test-fleet.sh	15
scripts/handover/chief-kit/test-gen-briefs.sh	250
scripts/handover/chief-kit/test-gen-briefs-b.sh	200
scripts/handover/chief-kit/test-gen-briefs-c.sh	200
scripts/handover/chief-kit/test-go.sh	200
scripts/handover/chief-kit/test-go-b.sh	175
scripts/handover/chief-kit/test-grant-round.sh	41
scripts/handover/chief-kit/test-handover-token-grammar.sh	29
scripts/handover/chief-kit/test-headed-arm-worker-env.sh	16
scripts/handover/chief-kit/test-headed-arm-worker.sh	279
scripts/handover/chief-kit/test-holds.sh	112
scripts/handover/chief-kit/test-judge-ladder.sh	13
scripts/handover/chief-kit/test-live-state.sh	27
scripts/handover/chief-kit/test-next-dispatchable.sh	814
scripts/handover/chief-kit/test-orphan-pr-check.sh	27
scripts/handover/chief-kit/test-ready-check-i.sh	361
scripts/handover/chief-kit/test-ready-check-j.sh	271
scripts/handover/chief-kit/test-ready-check-k.sh	320
scripts/handover/chief-kit/test-ready-check.sh	347
scripts/handover/chief-kit/test-ready-go.sh	133
scripts/handover/chief-kit/test-relay-batch.sh	112
scripts/handover/chief-kit/test-series-next.sh	21
scripts/handover/chief-kit/test-series-publish.sh	48
scripts/handover/chief-kit/test-status-drift-b.sh	81
scripts/handover/chief-kit/test-status-drift-c.sh	53
scripts/handover/chief-kit/test-status-drift-d.sh	146
scripts/handover/chief-kit/test-status-drift.sh	85
scripts/handover/chief-kit/test-tick-busedge.sh	23
scripts/handover/chief-kit/test-tick-deadwin.sh	20
scripts/handover/chief-kit/test-tick-fields.sh	289
scripts/handover/chief-kit/test-tick-nolive.sh	34
scripts/handover/chief-kit/test-tick-repair.sh	286
scripts/handover/chief-kit/test-tick-rmqueue.sh	328
scripts/handover/chief-kit/test-tick.sh	251
scripts/handover/chief-kit/test-tracker.sh	27
scripts/handover/chief-kit/test-worker-doc-lock.sh	11
scripts/handover/chief-kit/test-worker-event.sh	47
scripts/handover/chief-kit/test-worker-jira-status.sh	128
scripts/handover/chief-kit/test-worker-pretrust.sh	72
scripts/handover/chief-kit/test-wrap-merged.sh	101
scripts/handover/chief-kit/test-write-verdict.sh	120
scripts/handover/chief/test-chief-b.sh	271
scripts/handover/chief/test-chief-c.sh	230
scripts/handover/chief/test-chief-c2.sh	130
scripts/handover/chief/test-chief-c3.sh	220
scripts/handover/chief/test-chief-handoff-roundtrip.sh	20
scripts/handover/chief/test-chief.sh	241
scripts/handover/test-arm-resume-1879.sh	216
scripts/handover/test-arm-resume-bus-rebind.sh	21
scripts/handover/test-arm-resume-context.sh	38
scripts/handover/test-arm-resume-cron.sh	41
scripts/handover/test-arm-resume-fast.sh	345
scripts/handover/test-arm-resume-identity.sh	40
scripts/handover/test-arm-resume-proxy.sh	21
scripts/handover/test-arm-resume-queue-lock.sh	87
scripts/handover/test-bus-idle-waker.sh	153
scripts/handover/test-generate-morning-briefing.sh	37
scripts/handover/test-handover-root-dotenv.sh	10
scripts/handover/test-headed-arm-tabs.sh	75
scripts/handover/test-headed-arm.sh	265
scripts/handover/test-konsole-macos.sh	27
scripts/handover/test-merge-fork-pr.sh	24
scripts/handover/test-merge-forward-check.sh	14
scripts/handover/test-merge-on-green-jira-end-state.sh	26
scripts/handover/test-merge-on-green-static-recheck.sh	75
scripts/handover/test-merge-on-green.sh	250
scripts/handover/test-merge-on-green-c.sh	270
scripts/handover/test-pr-merge.sh	73
scripts/handover/test-queue-lock.sh	86
scripts/handover/test-register-state.sh	11
scripts/handover/test-worker-lifecycle.sh	11
scripts/hermes/test-parity-guard.sh	46
scripts/hermes/test-parity-measure.sh	21
scripts/himmelctl/test/test-luna-config-migration.sh	23
scripts/himmelctl/test/test-versioned-layout.sh	42
scripts/himmelctl/test/test-wizard-adopter-profile.sh	47
scripts/himmelctl/test/test-wizard-config.sh	17
scripts/himmelctl/test/test-wizard-derive.sh	15
scripts/himmelctl/test/test-wizard-luna-sections.sh	32
scripts/himmelctl/test/test-wizard-probes.sh	60
scripts/himmelctl/test/test-wizard-save-profile.sh	307
scripts/himmelctl/test/test-wizard-statusreport.sh	30
scripts/himmelctl/test/test-wizard-vm-mode.sh	17
scripts/hooks/test-auto-approve-safe-bash.sh	56
scripts/hooks/test-auto-arm-on-cap.sh	9
scripts/hooks/test-block-bank-lift-writes.sh	13
scripts/hooks/test-block-bare-qmd-query.sh	145
scripts/hooks/test-block-chokepoint-env-prefix.sh	188
scripts/hooks/test-block-destructive-commands-a.sh	51
scripts/hooks/test-block-destructive-commands-b.sh	61
scripts/hooks/test-block-destructive-commands-c.sh	47
scripts/hooks/test-block-destructive-commands-d.sh	115
scripts/hooks/test-block-docker-privesc.sh	24
scripts/hooks/test-block-edit-live-settings.sh	257
scripts/hooks/test-block-git-stash.sh	13
scripts/hooks/test-block-graphify-egress.sh	20
scripts/hooks/test-block-himmel-config-writes.sh	132
scripts/hooks/test-block-jira-compound-write.sh	26
scripts/hooks/test-block-primary-git-writes.sh	274
scripts/hooks/test-block-read-secrets.sh	172
scripts/hooks/test-block-tail-pipe-on-gates.sh	26
scripts/hooks/test-block-terminal-write-fence.sh	41
scripts/hooks/test-block-unresolved-cr-merge.sh	574
scripts/hooks/test-block-vault-sweep.sh	14
scripts/hooks/test-block-worker-write-fence.sh	16
scripts/hooks/test-block-write-into-main-checkout-adopted.sh	16
scripts/hooks/test-block-write-into-main-checkout-cd.sh	158
scripts/hooks/test-block-write-into-main-checkout-evaldata.sh	148
scripts/hooks/test-block-write-into-main-checkout-heredoc.sh	85
scripts/hooks/test-block-write-into-main-checkout-matrix1.sh	154
scripts/hooks/test-block-write-into-main-checkout-matrix2.sh	162
scripts/hooks/test-block-write-into-main-checkout-matrix3.sh	145
scripts/hooks/test-block-write-into-main-checkout-wrappers.sh	117
scripts/hooks/test-block-write-into-main-checkout.sh	206
scripts/hooks/test-bus-deliver-hook.sh	16
scripts/hooks/test-cadence-approve-engines.sh	25
scripts/hooks/test-check-cr-before-push.sh	27
scripts/hooks/test-check-hook-file-parse.sh	11
scripts/hooks/test-ci-doc-invariants.sh	19
scripts/hooks/test-crlf-boundary.sh	39
scripts/hooks/test-end-session-wiki.sh	51
scripts/hooks/test-escape-class-corpus.sh	65
scripts/hooks/test-fork-precommit-core.sh	76
scripts/hooks/test-guard-bus-store.sh	20
scripts/hooks/test-guard-empty-expansion.sh	16
scripts/hooks/test-guard-implementor-dispatch.sh	276
scripts/hooks/test-guard-pr-check-literal.sh	105
scripts/hooks/test-guard-relay-writes.sh	15
scripts/hooks/test-guard-worker-context-handoff.sh	77
scripts/hooks/test-hook-chain-latency.sh	112
scripts/hooks/test-hook-construct-scaling.sh	80
scripts/hooks/test-hook-rewrite-integrity.sh	38
scripts/hooks/test-log-classifier-denial.sh	11
scripts/hooks/test-qmd-staleness-notice.sh	43
scripts/hooks/test-refresh-where-are-we-on-end.sh	14
scripts/hooks/test-run-hook-with-bash-unroll.sh	29
scripts/hooks/test-session-end-timeout-budget.sh	12
scripts/hooks/test-stop-chief-idle-guard.sh	20
scripts/hooks/test-telegram-session-end.sh	16
scripts/lanes/test-lane-canary.sh	12
scripts/lanes/test-worker-pr-open.sh	64
scripts/lanes/tests/test-stop-worker.sh	20
scripts/lib/test-afk-sudo.sh	113
scripts/lib/test-api-credit-state.sh	23
scripts/lib/test-bank-monitor.sh	9
scripts/lib/test-bank-preflight-fleet.sh	128
scripts/lib/test-bank-preflight.sh	114
scripts/lib/test-claude-headless-trap.sh	17
scripts/lib/test-claude-headless.sh	51
scripts/lib/test-config-audit.sh	56
scripts/lib/test-cr-first-release.sh	44
scripts/lib/test-cr-merge-gate.sh	87
scripts/lib/test-fixture-trap-clean.sh	71
scripts/lib/test-go-gate.sh	151
scripts/lib/test-graphify-bin.sh	17
scripts/lib/test-provenance-read.sh	21
scripts/lib/test-qmd-bin.sh	19
scripts/lib/test-qmd-bounded.sh	21
scripts/lib/test-red-control-lint.sh	12
scripts/lib/test-sandbox-run.sh	21
scripts/lib/test-suite-semaphore.sh	335
scripts/lib/test-timeout-bin.sh	14
scripts/lib/test-watch-loop.sh	13
scripts/lib/test-wire-pretooluse-hooks.sh	11
scripts/lib/test-wire-statusline.sh	29
scripts/lint/test-shell-lint.sh	58
scripts/luna/test-graphmap-cadence.sh	79
scripts/luna/test-qmd-cadence.sh	13
scripts/luna/test-qmd-reindex.sh	58
scripts/luna/test-vault-stall-cadence.sh	87
scripts/machine-setup/test-install-plugins-ondemand.sh	20
scripts/machine-setup/test-install-plugins-provenance.sh	23
scripts/machine-setup/test-machine-setup-hermetic.sh	14
scripts/observability/test-tool-call-census.sh	11
scripts/parity/test-t13b-daemon-prose.sh	9
scripts/qmd/test-ensure-qmd-daemon-leak.sh	12
scripts/qmd/test-ensure-qmd-daemon.sh	163
scripts/qmd/test-qmd-jina-gate.sh	26
scripts/setup/test-migrate-env.sh	374
scripts/station-ops/test-station-ops.sh	150
scripts/statusline/test-hud-composer-parity.sh	1
scripts/statusline/test-usage-cache-producer.sh	24
scripts/telegram/test-dispatch-lane.sh	41
scripts/telegram/test-restart-bridge.sh	65
scripts/test-adopt-features.sh	601
scripts/test-adopt-hooks-chain.sh	72
scripts/test-adopt-hooks-gates.sh	90
scripts/test-adopt-merge-gate.sh	119
scripts/test-adopt-provenance.sh	231
scripts/test-adopt-sequences.sh	356
scripts/test-check-ci-cache.sh	66
scripts/test-check-ci-run.sh	14
scripts/test-check-ci.sh	330
scripts/test-check-plugin-drift.sh	128
scripts/test-claude-openrouter.sh	37
scripts/test-clean-garden-accounting.sh	20
scripts/test-codex-exec.sh	23
scripts/test-doctor-cadence.sh	78
scripts/test-e2e-provenance-settings.sh	17
scripts/test-e2e-symmetry-isolation.sh	19
scripts/test-e2e-symmetry.sh	15
scripts/test-himmel-doctor.sh	137
scripts/test-himmel-update-axis-b.sh	11
scripts/test-himmel-update-check.sh	39
scripts/test-himmel-update-clis.sh	11
scripts/test-himmel-update-migrations.sh	18
scripts/test-himmel-update-plugin-update.sh	6
scripts/test-himmel-update-versions.sh	9
scripts/test-lane-mirror-seed.sh	57
scripts/test-luna-upgrade-all.sh	31
scripts/test-quiet-run.sh	36
scripts/test-real-state-guard.sh	42
scripts/test-template-nostash-hooks.sh	83
scripts/test-tmp-reap.sh	49
scripts/test-uninstall-plugins.sh	4
scripts/test-uninstall-provenance-legacy.sh	266
scripts/test-uninstall-provenance-qmd.sh	335
scripts/test-uninstall-provenance-tty-block.sh	246
scripts/test-uninstall-provenance.sh	349
scripts/test-uninstall-real-home-callers.sh	120
scripts/test-uninstall-real-home-runtime.sh	104
scripts/test-uninstall-routines.sh	175
scripts/test-uninstall-standalone.sh	125
scripts/test-uninstall-ux.sh	147
scripts/test-uninstall.sh	504
scripts/test-worktree-orphans.sh	61
scripts/test-worktree-verbs.sh	38
scripts/testing/test-documented-commands.sh	116
scripts/upstreams/test-upstream-watch.sh	69
scripts/usage/test-usage.sh	191
scripts/vm/test-after-report.sh	27
scripts/vm/test-assert-provenance.sh	18
scripts/vm/test-ci-runner.sh	12
scripts/vm/test-codex-guest.sh	12
scripts/vm/test-dry-run-restore.sh	11
scripts/vm/test-provenance-roundtrip-dry.sh	53
scripts/vm/test-vm-lock.sh	23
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

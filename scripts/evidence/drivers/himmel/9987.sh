#!/usr/bin/env bash
# evidence: the unused program that wrote folder trust into Claude Code's config file beside the shared helper is gone with its test and its list rows, every other program in its row of the trust path list is still guarded, and the helper keeps both entries when a second writer finishes while the first is about to write
# verify: fix
# mutate: scripts/ci/ci-trust-paths.txt::^scripts/handover/(console|chief)-kit/(verdict-go|write-verdict
# mutate-with: ^scripts/handover/(console|chief)-kit/(verdict-go)\.
# not-shown: a real Claude Code start (https://code.claude.com/docs/en/settings); the config file is a made-up one
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

kit=scripts/handover/chief-kit
for p in "$kit/worker-pretrust.sh" "$kit/test-worker-pretrust.sh"; do
    [ ! -e "$p" ] || { echo "${p##*/} is still present"; fail "the second writer is still there"; }
done
hits="$(grep -nE '(worker|leg)-pretrust' scripts/ci/ci-trust-paths.txt scripts/ci/suite-tiers.tsv scripts/ci/suite-durations.tsv scripts/lint/shell-lint-baseline.tsv scripts/lint/swallowed-errors-baseline.txt)"
case $? in
    0) printf '%s\n' "$hits" | cut -c1-160; fail "a list still names the removed program" ;;
    1) ;;
    *) fail "a list cannot be read" ;;
esac
echo "the second writer, its test and its list rows: gone"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
D="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$D"' EXIT
grep -v '^#' scripts/ci/ci-trust-paths.txt | grep . > "$D/trust" || fail "the trust path list cannot be read"
n=0
for p in verdict-go write-verdict delta-class ready-check ready-go judge-ladder himmel-gate grant-round grant-delta go-batch \
    close-wrapped-leg close-wrapped-worker wrap-merged bucket-gitleaks leg-doc-lock worker-doc-lock leg-jira-status worker-jira-status \
    run-suite succession-tracker compacted-check consult-relay brief-lint salus_marked minerva_siblings mirror_heal ack-denial \
    denial-ack-lib cr-disposition; do
    for k in console chief; do
        grep -qEf "$D/trust" <<<"scripts/handover/$k-kit/$p.sh" || fail "$p is no longer a guarded path in the $k kit"
        n=$((n + 1))
    done
done
echo "the other programs in that row: still guarded ($n paths)"

mkdir -p "$D/home" "$D/one" "$D/two" || fail "no fixture folders"
export HOME="$D/home" WORKSPACE_TRUST_CONFIG="$D/trust.json" TRUST_WRITE_JITTER_MS=0
printf '{"keep":1}\n' > "$WORKSPACE_TRUST_CONFIG"
TRUST_WRITE_PAUSE_MARKER="$D/pause" bash scripts/lib/ensure-workspace-trust.sh "$D/one" > "$D/said-one" 2>&1 & first=$!
for _ in $(seq 100); do [ ! -e "$D/pause.reached.1" ] || break; sleep 0.1; done
[ -e "$D/pause.reached.1" ] || { cat "$D/said-one"; fail "the first writer never came to its write"; }
bash scripts/lib/ensure-workspace-trust.sh "$D/two" > "$D/said-two" 2>&1 || { cat "$D/said-two"; fail "the helper refused the second folder"; }
touch "$D/pause.go.1" "$D/pause.go.2" || fail "the first writer cannot be let go"
wait "$first" || { cat "$D/said-one"; fail "the helper refused the first folder"; }
[ -e "$D/pause.reached.2" ] || fail "the first writer did not read the file again after the second one wrote"
kept="$(jq -r '[.keep, ([.projects[] | select(.hasTrustDialogAccepted == true)] | length)] | join(" ")' "$WORKSPACE_TRUST_CONFIG")" || fail "the config file is no longer readable"
echo "after two writers that overlap: old setting and trusted folders = $kept"
[ "$kept" = "1 2" ] || fail "one of two writers lost its entry"
echo "EVIDENCE-CLAIM holds"

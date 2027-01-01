#!/usr/bin/env bash
# evidence: the unused program that wrote folder trust into Claude Code's config file beside the shared helper is gone with its test and its list rows, every other program in its row of the trust path list is still guarded, and the helper keeps both entries when two writers start at once
# verify: fix
# mutate: scripts/ci/ci-trust-paths.txt::^scripts/handover/(console|chief)-kit/(verdict-go|write-verdict
# mutate-with: ^scripts/handover/(console|chief)-kit/(verdict-go)\.
# not-shown: a real Claude Code start (https://code.claude.com/docs/en/settings); the config file is a made-up one
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

kit=scripts/handover/chief-kit
for p in "$kit/worker-pretrust.sh" "$kit/test-worker-pretrust.sh"; do
    [ ! -e "$p" ] || { echo "still present: $p"; fail "the second writer is still there"; }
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
for p in go-batch grant-delta close-wrapped-worker wrap-merged worker-doc-lock worker-jira-status cr-disposition; do
    grep -qEf "$D/trust" <<<"$kit/$p.sh" || fail "$p.sh is no longer a guarded path"
done
echo "the other programs in that row: still guarded"

mkdir -p "$D/home" "$D/one" "$D/two" || fail "no fixture folders"
export HOME="$D/home" WORKSPACE_TRUST_CONFIG="$D/home/.claude.json"
printf '{"keep":1}\n' > "$WORKSPACE_TRUST_CONFIG"
bash scripts/lib/ensure-workspace-trust.sh "$D/one" > "$D/said-one" 2>&1 & first=$!
bash scripts/lib/ensure-workspace-trust.sh "$D/two" > "$D/said-two" 2>&1 & second=$!
wait "$first" || { cat "$D/said-one"; fail "the helper refused the first folder"; }
wait "$second" || { cat "$D/said-two"; fail "the helper refused the second folder"; }
kept="$(jq -r '[.keep, ([.projects[] | select(.hasTrustDialogAccepted == true)] | length)] | join(" ")' "$WORKSPACE_TRUST_CONFIG")" || fail "the config file is no longer readable"
echo "after two writers at once: old setting and trusted folders = $kept"
[ "$kept" = "1 2" ] || fail "one of two writers lost its entry"
echo "EVIDENCE-CLAIM holds"

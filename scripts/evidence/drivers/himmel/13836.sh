#!/usr/bin/env bash
# evidence: The list of shell suites no longer names the eleven removed test starters, still names a state test that stays, and pstack is at the version its own test pins (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: marketplace/plugins/pstack/.claude-plugin/plugin.json::"version":
# not-shown: the nine removed proof scripts, which the suite list never names
# not-shown: the workflow run on GitHub itself
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

list="$(HIMMEL_JS_JOBS_RUN=1 HIMMEL_RUNTIME_PREFLIGHT=0 bash scripts/ci/run-shell-tests.sh --list . 2>&1)" || fail "the suite list could not be made"
named() { grep -cE "^\[[A-Z ]+\] (\./)?$1( |$)" <<<"$list"; }

gone=0
for suite in \
    marketplace/plugins/pstack/test-vendor.sh \
    scripts/cr/test-coderabbit-local.sh \
    scripts/graphify/test-semantic-batch.sh \
    scripts/handover/chief-kit/test-ask-question.sh \
    scripts/handover/chief-kit/test-critic-policy.sh \
    scripts/lib/test-user-scope-filter.sh \
    scripts/qa/test-qa.sh \
    scripts/state/test-import-work.sh \
    scripts/state/test-state-go-pipeline.sh \
    scripts/state/test-state-ledger.sh \
    scripts/state/test-state-rows.sh; do
    [ "$(named "$suite")" -eq 0 ] || gone=$((gone + 1))
done
kept="$(named scripts/state/test-state-core.sh)"
echo "removed test starters still named in the suite list: $gone of 11"
echo "a state test that stays, test-state-core.sh, is named $kept time(s)"
[ "$kept" -eq 1 ] || fail "the suite list lost a test that stays"
[ "$gone" -eq 0 ] || fail "the suite list still names removed starters"

version="$(sed -n 's/^ *"version": *"\([0-9.]*\)".*/\1/p' marketplace/plugins/pstack/.claude-plugin/plugin.json)"
[ -n "$version" ] || fail "pstack names no version"
pinned="$(grep -cF "release-managed version $version'" scripts/lanes/tests/pstack-plugin.test.mjs)"
echo "pstack version $version is pinned by its test $pinned time(s)"
[ "$pinned" -eq 1 ] || fail "pstack is not at the version its test pins"

echo "EVIDENCE-CLAIM holds"

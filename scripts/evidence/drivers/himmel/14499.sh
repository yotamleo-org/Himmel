#!/usr/bin/env bash
# evidence: every path pr-check-context.sh guards is in scripts/lib/review-paths.tsv, so the first step of the review sees a change to it (its rows: https://github.com/yotamleo-org/Himmel)
# not-shown: the daily job and the pull request run on GitHub (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/lib/review-paths.tsv::scripts/state/open-readonly.mjs
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
out="$(bash scripts/cr/test-pr-check-pair.sh 2>&1)"
line="$(grep -F '(xiv) scripts/lib/review-paths.tsv' <<<"$out")"
cut -c 1-300 <<<"$line"
case "$line" in
    *"holds the entries of cr_guarded"*) ;;
    *differ*) fail "a guarded path is missing from the list" ;;
    *) fail "the case did not run" ;;
esac
echo "EVIDENCE-CLAIM holds"

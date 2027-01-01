#!/usr/bin/env bash
# evidence: the critic's diff prompt exempts a change that misses its claimed behaviour from "pick the LOWER" and no longer says Suggestions are auto-filed as deferred issues.
# not-shown: a live critic model reading the prompt, the artifact-mode prompt (covered by test-critic-first-pass.sh AC6), and macOS.
# mutate: scripts/cr/critic-first-pass.sh::Every bullet must cite something that is actually in the diff.::+2
set -u
work=$(mktemp -d "${TMPDIR:?}/settings.XXXXXX") || exit 2 # prim-ok: standalone evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/cr/critic-first-pass.sh ] || fail "run this driver from the repository root"

diff_in='diff --git a/foo.sh b/foo.sh
index 0000000..1111111 100644
--- a/foo.sh
+++ b/foo.sh
@@ -1,1 +1,3 @@
 line
+echo changed
+another line'
prompt="$(printf '%s\n' "$diff_in" | bash scripts/cr/critic-first-pass.sh --model x/y --slug s --print-prompt 2>/dev/null)" || fail "the prompt did not build"
[ -n "$prompt" ] || fail "the prompt is empty"

bad=""
has() { printf '%s\n' "$prompt" | grep -qF -- "$1"; }

echo "1. the tie-break line"
printf '%s\n' "$prompt" | grep -F 'When uncertain between two severities' | sed 's/^/> /'
has 'When uncertain between two severities, pick the LOWER — downgrade, do not drop.' || bad="$bad pick-the-lower-rule-gone"
has 'does not deliver the behaviour it claims is at least Important' || bad="$bad no-acceptance-exception"
has '"pick the LOWER" does not apply' || bad="$bad exception-not-tied-to-tie-break"

echo "2. the filing line"
filing="$(printf '%s\n' "$prompt" | grep -F 'Filtering happens in a LATER pass')"
printf '%s\n' "$filing" | sed 's/^/> /'
case "$filing" in *'recorded fix or drop decision in the review ledger'*) ;; *) bad="$bad no-ledger-wording-on-filing-line" ;; esac
has 'auto-filed as deferred issues' && bad="$bad stale-auto-filed-text"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"

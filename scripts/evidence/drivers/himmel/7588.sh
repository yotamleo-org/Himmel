#!/usr/bin/env bash
# evidence: the ci-image, scrapling and whisper locks are byte for byte the reviewed bumped locks, and obsidian-triage is version 0.2.219
# not-shown: a package install from the locks, a ci-image build, and any later dependency roll-up on this standing ticket
set -u

tools=marketplace/plugins/obsidian-triage/tools
bad=""

sha256sum --check --strict - <<SUMS || bad="$bad lock-differs"
83ffaa37b2435df490e8db3785ac7c33aff5464f95c10e6cfbc3cdf0d36f7180  .github/ci-image/requirements-ci.txt
8cecb775c1f8829dc3dcf104ee90d397efc02b8f5ecbe8a45888b5f593126835  $tools/requirements-scrapling.txt
ada7dc7cc5be7652d42497736315792372040bef6ec5dfffa53e984e363ce467  $tools/requirements-whisper.txt
SUMS
grep -q '"version": "0\.2\.219"' marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json || bad="$bad plugin-version"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

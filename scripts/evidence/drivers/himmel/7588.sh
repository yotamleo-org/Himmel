#!/usr/bin/env bash
# evidence: the ci-image, scrapling and whisper locks pin the bumped releases, the scrapling lock carries the 0.5.3 artifact hash, and obsidian-triage is version 0.2.219
# not-shown: a package install from the locks, a ci-image build, and any later dependency roll-up on this standing ticket
set -u

tools=marketplace/plugins/obsidian-triage/tools
bad=""
pin() { grep -q -E "^[[:space:]]*$2" "$1" || bad="$bad [$1: $2]"; }

pin .github/ci-image/requirements-ci.txt 'pip==26\.3\.1 '
pin .github/ci-image/requirements-ci.txt 'virtualenv==21\.17\.3 '
pin "$tools/requirements-scrapling.txt" 'scrapling==0\.5\.3 '
pin "$tools/requirements-scrapling.txt" '--hash=sha256:44ad1b0b80ace60623b7d175f48d6ff34df8c2bb964a76cede9dc6b5275aae9e'
pin "$tools/requirements-scrapling.txt" 'playwright==1\.66\.0 '
pin "$tools/requirements-whisper.txt" 'ctranslate2==4\.9\.2 '
pin "$tools/requirements-whisper.txt" 'huggingface-hub==2\.7\.0 '
pin marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json '"version": "0\.2\.219"'

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

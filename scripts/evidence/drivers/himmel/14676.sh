#!/usr/bin/env bash
# evidence: the three plugin homepages and the issue form's README link name the repository's current address, not the old one
# verify: data
# not-shown: the pages on GitHub themselves; only the committed links are read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

old="github.com/yotamleo/himmel"
new="github.com/yotamleo-org/Himmel"
n=0
form=ISSUE_TEMPLATE
for f in marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json \
    plugins/himmel-gh/.claude-plugin/plugin.json \
    plugins/himmel-jira/.claude-plugin/plugin.json \
    ".github/$form/config.yml"; do
    n=$((n + 1))
    [ -r "$f" ] || fail "file $n is missing"
    text="$(cat "$f")"
    if printf '%s\n' "$text" | grep -i -F -q "$old"; then
        echo "file $n: old address"
        fail "file $n still names the old address"
    fi
    printf '%s\n' "$text" | grep -F -q "$new" || fail "file $n does not name the current address"
    echo "file $n: current address"
done
echo "EVIDENCE-CLAIM holds"
exit 0

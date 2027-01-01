#!/usr/bin/env bash
# evidence: the three plugin homepages, the issue form's README link and the baseline capture's stubbed origin name the repository's current address, not the old one
# verify: data
# not-shown: the pages on GitHub themselves; only the committed links are read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

host=github.com
new="https://$host/yotamleo-org/Himmel"
n=0
for f in marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json \
    plugins/himmel-gh/.claude-plugin/plugin.json \
    plugins/himmel-jira/.claude-plugin/plugin.json; do
    n=$((n + 1))
    home="$(jq -r '.homepage // ""' "$f")" || fail "plugin $n cannot be read"
    if [ "$home" != "$new" ]; then
        echo "plugin $n: homepage is not the current address"
        fail "plugin $n homepage"
    fi
    echo "plugin $n: homepage is the current address"
done

urls="$(cd .github/ISSUE_TEMPLATE && awk 'u { if ($1 != "about:") print "continued"; u = 0 } $1 == "url:" { v = $0; sub(/^[ \t]*url:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); print v; u = 1 } END { if (u) print "continued" }' config.yml)" || fail "the issue form cannot be read"
want="$new/blob/main/README.md"
if [ "$urls" != "$want" ]; then
    echo "issue form: README link is not the current address"
    fail "issue form link"
fi
[ -f README.md ] || fail "the linked README is not in the repository"
echo "issue form: README link is the current address"

stub="$(awk '/remote get-url origin/ { getline; print; exit }' scripts/hooks/capture-baseline.sh)" || fail "the baseline capture cannot be read"
case "$stub" in
    *"echo \"${new%/*}/himmel.git\""*) echo "baseline capture: the stubbed origin is the current address" ;;
    *) echo "baseline capture: the stubbed origin is not the current address"; fail "baseline capture origin" ;;
esac
echo "EVIDENCE-CLAIM holds"
exit 0

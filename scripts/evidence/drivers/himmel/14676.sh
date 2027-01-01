#!/usr/bin/env bash
# evidence: the three plugin manifests drop their old-address homepage, the issue form has no contact link left, and the baseline capture's stubbed origin is a made-up address that keeps the himmel name
# verify: fix
# mutate: scripts/hooks/capture-baseline.sh::echo "https://github.com/acme/himmel.git"
# mutate-with: :
# not-shown: the pages on GitHub themselves; only the committed files are read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

n=0
for f in marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json \
    plugins/himmel-gh/.claude-plugin/plugin.json \
    plugins/himmel-jira/.claude-plugin/plugin.json; do
    n=$((n + 1))
    has="$(jq -r 'has("homepage")' "$f")" || fail "plugin $n cannot be read"
    if [ "$has" != false ]; then
        echo "plugin $n: the manifest still carries a homepage"
        fail "plugin $n homepage"
    fi
    echo "plugin $n: the manifest carries no homepage"
done

cd .github/ISSUE_TEMPLATE || fail "the issue template folder is missing"
[ -f config.yml ] || fail "the issue form settings are missing"
if grep -Eq '^[[:space:]]*(contact_links:|-?[[:space:]]*url:)' config.yml; then
    echo "issue form: a contact link is still there"
    fail "issue form link"
fi
grep -Eq '^blank_issues_enabled:[[:space:]]*true[[:space:]]*$' config.yml || fail "issue form: blank issues are no longer on"
echo "issue form: no contact link, blank issues on"
cd ../.. || fail "cannot return to the repository root"

origin="$(awk '/^cat > "[$][{]STUBS[}][/]git" << .EOF.$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' scripts/hooks/capture-baseline.sh | bash -s remote get-url origin)"
if [ "$origin" != "https://github.com/acme/himmel.git" ]; then
    echo "baseline capture: the stub's origin is not the made-up address"
    fail "baseline capture origin"
fi
echo "baseline capture: the stub's origin is the made-up address, named himmel"
echo "EVIDENCE-CLAIM holds"
exit 0

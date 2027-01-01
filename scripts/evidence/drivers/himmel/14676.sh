#!/usr/bin/env bash
# evidence: no plugin manifest and no issue template links a GitHub repository other than a tracked upstream, the three plugin manifests drop their old-address homepage, the issue form keeps only blank issues on, and the baseline capture's stubbed origin is a made-up address that keeps the himmel name
# verify: fix
# mutate: scripts/hooks/capture-baseline.sh::echo "https://github.com/acme/himmel.git"
# mutate-with: :
# not-shown: the pages on GitHub themselves; only the committed files are read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tracked="$(jq -r '.entries[].tracked_repo // empty' scripts/upstreams.json | tr '[:upper:]' '[:lower:]')" || fail "the upstream list cannot be read"
[ -n "$tracked" ] || fail "the upstream list is empty"
files="$(find . -path ./.git -prune -o -path '*/node_modules' -prune -o -path '*/.claude-plugin/plugin.json' -type f -print; find .github/ISSUE_TEMPLATE -type f)"
[ -n "$files" ] || fail "no plugin manifest or issue template found"
checked=0
while IFS= read -r f; do
    checked=$((checked + 1))
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        p="$(printf '%s' "${m#github.com/}" | tr '[:upper:]' '[:lower:]')"
        p="${p%.git}"
        case "$p" in
            */*) printf '%s\n' "$tracked" | grep -Fxq "$p" ;;
            *) printf '%s\n' "$tracked" | cut -d/ -f1 | grep -Fxq "$p" ;;
        esac || { echo "linked repository not a tracked upstream: $f"; fail "a manifest or template links an untracked repository"; }
    done <<EOF
$(grep -ohE 'github\.com/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)?' "$f")
EOF
done <<EOF
$files
EOF
echo "plugin manifests and issue templates: every GitHub link is a tracked upstream ($checked files)"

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
[ "$(cat config.yml)" = "blank_issues_enabled: true" ] || fail "issue form: the settings hold more than blank issues on"
echo "issue form: only blank issues on, no contact link"
cd ../.. || fail "cannot return to the repository root"

origin="$(awk '/^cat > "[$][{]STUBS[}][/]git" << .EOF.$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' scripts/hooks/capture-baseline.sh | bash -s remote get-url origin)"
if [ "$origin" != "https://github.com/acme/himmel.git" ]; then
    echo "baseline capture: the stub's origin is not the made-up address"
    fail "baseline capture origin"
fi
echo "baseline capture: the stub's origin is the made-up address, named himmel"
echo "EVIDENCE-CLAIM holds"
exit 0

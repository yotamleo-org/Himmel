#!/usr/bin/env bash
# evidence: no plugin manifest and no issue template links this project under its old owner, the three plugin manifests drop their homepage, the issue form keeps only blank issues on, and the baseline capture's stubbed origin is a made-up address that keeps the himmel name
# verify: fix
# mutate: scripts/hooks/capture-baseline.sh::echo "https://github.com/acme/himmel.git"
# mutate-with: :
# not-shown: the pages on GitHub themselves; only the committed files are read; a link to someone's fork of the same name would count as an old address, and there is none
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

# shellcheck source=scripts/lib/release-check.sh
own="$(. scripts/lib/release-check.sh && printf '%s' "$HIMMEL_RELEASES_PAGE" | tr '[:upper:]' '[:lower:]')" || fail "the project's own address cannot be read"
own="${own#https://github.com/}"
own="${own%/releases}"
name="${own#*/}"
[ -n "$name" ] && [ "$own" != "$name" ] || fail "the project's own address is not owner/name"
files="$(find . -path ./.git -prune -o -path '*/node_modules' -prune -o -path '*/.claude-plugin/plugin.json' -type f -print; find .github/ISSUE_TEMPLATE -type f)"
[ -n "$files" ] || fail "no plugin manifest or issue template found"
while IFS= read -r f; do
    [ -r "$f" ] || fail "cannot read $f"
    while IFS= read -r m; do
        p="${m#*github.com/}"
        p="${p%.git}"
        if [ "${p#*/}" = "$name" ] && [ "$p" != "$own" ]; then
            echo "$f links this project under another owner"
            fail "an old address is still linked"
        fi
    done <<EOF
$(grep -ohiE '(https?://|^|[^a-z0-9./-])(www\.)?github\.com/[a-z0-9_.-]+/[a-z0-9_.-]+' "$f" | tr '[:upper:]' '[:lower:]')
EOF
done <<EOF
$files
EOF
echo "plugin manifests and issue templates: none links this project under another owner"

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

origin="$(awk 'index($0, "cat > \"${STUBS}/git\" << ") == 1 { on = 1; next } on && /^EOF$/ { exit } on { print }' scripts/hooks/capture-baseline.sh | bash -s remote get-url origin)"
if [ "$origin" != "https://github.com/acme/himmel.git" ]; then
    echo "baseline capture: the stub's origin is not the made-up address"
    fail "baseline capture origin"
fi
echo "baseline capture: the stub's origin is the made-up address, named himmel"
echo "EVIDENCE-CLAIM holds"
exit 0

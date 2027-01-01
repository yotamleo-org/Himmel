#!/usr/bin/env bash
# evidence: the three plugin manifests drop their old-address homepage, and the issue form's README link and the baseline capture's stubbed origin name the repository's current address, not the old one
# verify: fix
# mutate: scripts/hooks/capture-baseline.sh::echo "https://github.com/yotamleo-org/himmel.git"
# mutate-with: :
# not-shown: the pages on GitHub themselves; only the committed links are read
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

host=github.com
new="https://$host/yotamleo-org/Himmel"  # env-literal-ok: the project's own address the links must name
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

urls="$(cd .github/ISSUE_TEMPLATE && awk 'u { if ($1 != "about:") print "continued"; u = 0 } $1 == "url:" { v = $0; sub(/^[ \t]*url:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); print v; u = 1 } END { if (u) print "continued" }' config.yml)" || fail "the issue form cannot be read"
want="$new/blob/main/README.md"
if [ "$urls" != "$want" ]; then
    echo "issue form: README link is not the current address"
    fail "issue form link"
fi
[ -f README.md ] || fail "the linked README is not in the repository"
echo "issue form: README link is the current address"

w="$(mktemp -d "${TMPDIR:?}/ev-14676.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
awk '/^cat > "[$][{]STUBS[}][/]git" << .EOF.$/ { on = 1; next } on && /^EOF$/ { exit } on { print }' scripts/hooks/capture-baseline.sh > "$w/git" || fail "the baseline capture cannot be read"
origin="$(bash "$w/git" remote get-url origin)"
if [ "$origin" != "${new%/*}/himmel.git" ]; then
    echo "baseline capture: the stub's origin is not the current address"
    fail "baseline capture origin"
fi
echo "baseline capture: the stub's origin is the current address"
echo "EVIDENCE-CLAIM holds"
exit 0

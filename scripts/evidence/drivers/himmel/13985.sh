#!/usr/bin/env bash
# evidence: two shared name lists match their originals, and a name that stays as it is still does (https://www.gnu.org/software/bash/manual/bash.html)
# verify: fix
# mutate: scripts/vm/boat/lib/boat-fence.sh::.credentials.json | _netrc
# not-shown: a send to a real test machine and a billed API lane (https://docs.anthropic.com/en/api/getting-started)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

original_names() {
    {
        sed -n '/^is_secret_basename() {/,/^}/p' scripts/guardrails/lib.sh | grep -E '^        [^ ()]+\)$'
        sed -n '/^g4_secret_path() {/,/^}/p' scripts/hooks/block-read-secrets.sh | grep -E '^        [^ /*()]+\) +return 0 ;;$'
    } | sed -e 's/).*//' -e 's/^ *//' | tr '|' '\n' | sed -e 's/\[a-z\]/a/g' -e 's/\*/x/g'
}

. scripts/vm/boat/lib/boat-fence.sh || fail "the boat list did not load"
total=0
missing=""
while IFS= read -r name; do
    total=$((total + 1))
    secret_path "made/up/$name" || missing="$missing $name"
done < <(original_names)
echo "boat list: $total original names, missing:${missing:- none}"
[ "$total" -ge 25 ] || fail "only $total original names were read"
[ -z "$missing" ] || fail "the boat list lacks:$missing"
secret_path made/up/.env.example && fail "the example env file is fenced"

names="ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_PROFILE ANTHROPIC_FEDERATION_RULE_ID ANTHROPIC_ORGANIZATION_ID ANTHROPIC_ORG_A_KEY"
left=""
for name in $names; do
    env -i PATH="$PATH" "$name=made-up" bash scripts/api-lane/strip-env.sh -- printenv "$name" >/dev/null && left="$left $name"
done
echo "child env: left:${left:- none}"
[ -z "$left" ] || fail "the child still has:$left"
env -i PATH="$PATH" ANTHROPIC_BASE_URL=made-up bash scripts/api-lane/strip-env.sh -- printenv ANTHROPIC_BASE_URL >/dev/null || fail "a setting that is no credential was removed"
echo "EVIDENCE-CLAIM holds"
exit 0

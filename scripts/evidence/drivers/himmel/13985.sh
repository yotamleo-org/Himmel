#!/usr/bin/env bash
# evidence: two shared name lists match their originals, and a name that stays as it is still does (https://www.gnu.org/software/bash/manual/bash.html)
# verify: fix
# mutate: scripts/api-lane/strip-env.sh::-u ANTHROPIC_PROFILE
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
secret_path made/up/notes.txt && fail "an ordinary file is fenced"

left=""
for tail in API_KEY AUTH_TOKEN PROFILE FEDERATION_RULE_ID ORGANIZATION_ID ORG_A_KEY OAUTH; do
    case "$tail" in
        OAUTH) name="CLAUDE_CODE_OAUTH_TOKEN" ;;
        *) name="ANTHROPIC_$tail" ;;
    esac
    child=$(env -i PATH="$PATH" "$name=made-up" bash scripts/api-lane/strip-env.sh -- env) || fail "the wrapper failed with $name set"
    case "$child" in *"$name="*) left="$left $name" ;; esac
done
echo "child env: left:${left:- none}"
[ -z "$left" ] || fail "the child still has:$left"
kept="ANTHROPIC_BASE_URL"
env -i PATH="$PATH" "$kept=made-up" bash scripts/api-lane/strip-env.sh -- printenv "$kept" >/dev/null || fail "a setting that is no credential was removed"
echo "EVIDENCE-CLAIM holds"
exit 0

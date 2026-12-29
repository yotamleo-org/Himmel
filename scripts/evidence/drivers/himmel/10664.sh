#!/usr/bin/env bash
# evidence: the adopt plugins VM check expects exactly the starter plugin ids that an external core adopt enables, not the full maintainer floor
# verify: fix
# mutate: scripts/vm/adopt-plugins-e2e.sh::FLOOR_IDS_JQ='(.starterPlugins // []) as $s | [.enabledPlugins | to_entries[] | select(.value == true and (.key as $k | $s | index($k) != null)) | .key]'
set -u
# not-shown: the live himmel-ar-1 guest run, which needs the operator's VM host (https://github.com/yotamleo-org/Himmel)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
vm_dir=scripts/vm
e2e="$vm_dir/adopt-plugins-e2e.sh"
template="docs/setup/settings-template.json"
[ -f "$e2e" ] || fail "no e2e script at this ref"

echo "1. take the id filter the e2e applies to the template"
expr="$(sed -n "s/^  FLOOR_IDS_JQ='\(.*\)'\$/\1/p" "$e2e")"
[ -n "$expr" ] || expr="$(sed -n "s/^  floor_ids=\$(jq -c '\(.*\)' .*/\1/p" "$e2e")"
[ -n "$expr" ] || fail "the e2e carries no id filter"
got="$(jq -c "$expr" "$template")" || fail "the e2e id filter does not run"

echo "2. compute the starter ids an external core adopt enables"
want="$(jq -c '. as $t | [$t.enabledPlugins | to_entries[] | select(.value == true) | .key as $k | select($t.starterPlugins | index($k) != null) | $k]' "$template")" || fail "no starter ids"
[ "$want" != "[]" ] || fail "the template has no starter ids"

if [ "$got" = "$want" ]; then
  echo "   the e2e expects exactly the starter ids"
else
  fail "the e2e expects ids outside the starter set"
fi
echo "EVIDENCE-CLAIM holds"

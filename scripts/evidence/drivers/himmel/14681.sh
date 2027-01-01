#!/usr/bin/env bash
# evidence: the Claude Cloud environment kit, its setup page, its brief template and the /cloud-route command are gone, the router only sorts tickets and writes no cloud brief, and no live list (site menu and page list, upstream literal pins, suite tables, feature map, prompt targets, command catalogs) still names them or a missing file
# verify: fix
# mutate: scripts/lanes/cloud-route.mjs::  const sortsTickets = opt.classifyOnly && keys.length > 0;
# mutate-with:   const sortsTickets = keys.length > 0;
# not-shown: the built docs site itself; its menu and page list are read as files
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

missing() {
    local what="$1" f n=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        n=$((n + 1))
        [ -e "$f" ] || { echo "$what names a missing file: $f"; fail "$what names a missing file"; }
    done
    [ "$n" -gt 0 ] || fail "$what could not be read"
}

jq -r '.pins[].file' scripts/upstreams/literal-pins.json | missing "the upstream literal pins" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-tiers.tsv | missing "the suite tiers" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/ci/suite-durations.tsv | missing "the suite durations" || exit 1
awk -F'\t' '!/^#/ && $1 ~ /\// { print $1 }' scripts/qa/feature-map.tsv | missing "the feature map" || exit 1
jq -r '.. | strings' scripts/models/prompt-targets.json | grep -E '^(docs|scripts|marketplace|\.claude)/' | grep -v '[*]' | missing "the prompt targets" || exit 1
awk '!/^#/ && NF { print "docs/" $1 }' site/allowlist.txt | missing "the site page list" || exit 1
echo "lists: every named file exists"

hits="$(grep -rlE '/cloud-route|cloud-environment|cloud-brief-template|scripts/cloud/' docs/README.md docs/commands-catalog.md docs/tooling-catalog.md site/astro.config.mjs marketplace/plugins/himmel-ops)"
case $? in
    0) printf '%s\n' "$hits" | sort; fail "a menu or catalog still names the cloud lane" ;;
    1) ;;
    *) fail "a menu or catalog cannot be read" ;;
esac
echo "site menu and catalogs: no cloud lane entry"

grep -nE 'scripts/cloud/|cloud-brief|claude --cloud' scripts/lanes/cloud-route.mjs
case $? in
    0) fail "the router still writes a brief that names the removed set-up" ;;
    1) ;;
    *) fail "the router cannot be read" ;;
esac
said="$(CLOUD_ROUTE_JIRA_CMD=false CLOUD_ROUTE_GH_CMD=false node scripts/lanes/cloud-route.mjs --bucket no-such-folder --chief c ACME-1 2>&1)"
case "$?:$said" in
    2:usage:*) ;;
    *) printf '%s\n' "$said"; fail "the router takes a call that is not --classify-only" ;;
esac
echo "router: writes no cloud brief, and only sorts tickets"

for p in scripts/cloud docs/setup/cloud-environment.md docs/handover/cloud-brief-template.md marketplace/plugins/himmel-ops/commands/cloud-route.md; do
    [ ! -e "$p" ] || { echo "still present: $p"; fail "a cloud lane file is still there"; }
done
echo "cloud lane files: gone"
echo "EVIDENCE-CLAIM holds"
exit 0

#!/usr/bin/env bash
# evidence: himmel ships no i-have-adhd plugin: it is gone from the marketplace, the profile registry (so the telegram bridge no longer enables it), the install manifest settings template, the upstream pin registry and the update and install scripts, while the telegram profile keeps obsidian-triage and a chief still launches with himmel's own reply-style brief.
# mutate: scripts/lanes/plugin-profiles.json::"_comment": "Wired ONLY at the bridge dispatch::+2
# not-shown: a real session start on a machine that had the plugin installed, and the live operator settings, which the change never touches
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
reg=scripts/lanes/plugin-profiles.json
[ -f "$reg" ] || fail "no profile registry at this ref"

echo "1. no shipped file names the plugin"
hits=""
for f in "$reg" marketplace/.claude-plugin/marketplace.json docs/setup/settings-template.json scripts/upstreams.json \
         scripts/himmel-update.sh scripts/machine-setup/install-plugins.sh scripts/himmelctl/lib/feed-bundles.json; do
    [ -f "$f" ] || fail "$f is missing"
    n="$(grep -c 'i-have-adhd@himmel\|"i-have-adhd"\|enable-i-have-adhd' "$f")"
    echo "   $f: $n"
    [ "$n" = 0 ] || hits="$hits $f"
done
[ -z "$hits" ] || fail "the plugin is still named in:$hits"

echo "2. the vendored plugin and its always-on flag script are gone"
[ ! -e marketplace/plugins/i-have-adhd ] || fail "marketplace/plugins/i-have-adhd still exists"
[ ! -e scripts/machine-setup/enable-i-have-adhd-always.sh ] || fail "the always-on flag script still exists"
echo "   marketplace/plugins/i-have-adhd: absent"
echo "   scripts/machine-setup/enable-i-have-adhd-always.sh: absent"

echo "3. the telegram profile still enables obsidian-triage:"
enabled="$(awk '/^    "telegram": \{/ { t = 1 } t && /"enable": \[/ { e = 1; next } t && e && /\]/ { exit } t && e { print }' "$reg")"
printf '%s\n' "${enabled:-(empty)}" | sed 's/^ */   /'
grep -q '"obsidian-triage@himmel"' <<<"$enabled" || fail "the telegram profile lost obsidian-triage"

echo "4. a chief still launches with himmel's own reply-style brief"
brief=docs/handover/chief-adhd-brief.md
[ -f "$brief" ] || fail "the chief reply-style brief is missing"
head -n1 "$brief"
for s in scripts/handover/headed-arm.sh scripts/handover/chief/chief.sh; do
    grep -q 'chief-adhd-brief\.md' "$s" || fail "$s does not wire the chief brief"
    echo "   $s wires it"
done

echo "EVIDENCE-CLAIM holds"

#!/usr/bin/env bash
# evidence: himmel ships no i-have-adhd plugin: it is gone from the marketplace, the profile registry (so the telegram bridge no longer enables it), the install manifest settings template, the upstream pin registry and the update and install scripts, while the telegram profile keeps obsidian-triage and a chief still launches with himmel's own reply-style brief.
# mutate: scripts/lanes/plugin-profiles.json::"_comment": "Wired ONLY at the bridge dispatch (scripts/telegram/poller.ts's makeRunFn/runOnce, the sole per-message cold `claude` spawn) — the entry-point inventory found two other Telegram-adjacent spawn sites and both are out of scope: auto-action.ts's dispatchAutoAction spawns no claude at all (it shells out to fixed scripts), and hermes is its own interpreter, dormant, with no plugin-profile seam to wire. enable is obsidian-triage (the actual Telegram workload — clip/harvest/archive/triage/media-enrich commands). claude-obsidian was DROPPED: the bridge's vault-filing prompt (run.ts) named only a vault-local skill or the vault-note plugin, and 147 bridge transcripts show 0 claude-obsidian skill calls and 0 obsidian-vault MCP calls (only obsidian-triage:luna-ingest/telegram-clip ran), while its skill listing costs ~1.6k first-turn tokens; telegram-himmel@himmel is deliberately EXCLUDED even though it is the bridge's own plugin — its .mcp.json defines an MCP server also named telegram (gated by HIMMEL_MCP_TELEGRAM/TELEGRAM_OWN_POLLER) that launches a second poller-adjacent process, which would be self-referential/recursive inside the very session the live poller spawned. luna-correlate@himmel is excluded as unrelated (health-factor correlation, not content work). mcpServers names only qmd — of every plugin in this profile's enable+base+floor union, qmd is the sole one that bundles an MCP server this profile's own plugin set actually needs (of the other marketplace plugins that bundle one, luna-correlate and telegram-himmel are excluded above); --strict-mcp-config then strips every USER-level server (graphify/obsidian-vault/context7/etc.) the bridge never touches. MEASURED (profile-context-probe.mjs): baseline (no --settings, today's live bridge) = 33440-33493 first-turn tokens across runs; telegram profile measured=32541 against contextBudget=45000 (delta -952) — the injected lean set is already BELOW the unleaned baseline, so the win here is deny-by-default correctness (no ambient full ~/.claude leak into an unattended bridge run) rather than a token reduction. The vault-note plugin that had been added here was REMOVED: 0 skill calls in 457 bridge runs over 30 days for ~2.4k-3.5k tokens per spawn; its validate-ai-first write hook now ships in obsidian-triage, and run.ts's filing prompt names obsidian-triage.",::+2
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

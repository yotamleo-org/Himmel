#!/usr/bin/env bash
# evidence: when the macOS Keychain login rotates, the graph refresh's copy of it follows the rotation and the running profile is left in place.
# verify: fix
# mutate: scripts/graphify/seed-claude-config.sh:286
# not-shown: the real macOS login Keychain and a live claude-cli chunk run; a stub security command stands in for the Keychain and uname is forced to Darwin
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-11746.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
seed="$repo/scripts/graphify/seed-claude-config.sh"
[ -f "$seed" ] || { echo "setup: seed-claude-config.sh is absent"; exit 2; }

mkdir -p "$w/bin" "$w/hm" "$w/src/plugins/marketplaces/demo"
printf '#!/bin/sh\necho Darwin\n' > "$w/bin/uname"
cat > "$w/bin/security" <<'SH'
#!/bin/sh
[ "$1" = "find-generic-password" ] || exit 2
[ -f "$KC_FIXTURE" ] || exit 44
cat "$KC_FIXTURE"
SH
chmod +x "$w/bin/uname" "$w/bin/security"
echo '{}' > "$w/src/settings.json"
export KC_FIXTURE="$w/keychain"
cfg="$w/hm/graphcfg"; copy="$cfg/.credentials.json"

seed_run() {
    HOME="$w/hm" GRAPHIFY_CLAUDE_CONFIG_DIR="$cfg" GRAPHIFY_CLAUDE_SOURCE_CONFIG_DIR="$w/src" PATH="$w/bin:$PATH" bash "$seed" > "$w/seed.log" 2>&1
}

echo "== the first run copies the Keychain login into the graph profile"
echo '{"login":"rot-a"}' > "$KC_FIXTURE"
seed_run || { echo "setup: first seed failed"; exit 2; }
cmp -s "$KC_FIXTURE" "$copy" || { echo "setup: first copy missing or stale"; exit 2; }
mkdir -p "$cfg/plugins/marketplaces"
: > "$cfg/plugins/marketplaces/live-chunk-marker"

echo "== the Keychain token rotates mid-run and the next chunk's seed runs"
echo '{"login":"rot-b"}' > "$KC_FIXTURE"
seed_run || { echo "EVIDENCE-CLAIM fails: refresh failed"; exit 1; }

bad=""
cmp -s "$KC_FIXTURE" "$copy" || bad="$bad copy-stale"
[ -f "$cfg/plugins/marketplaces/live-chunk-marker" ] || bad="$bad running-profile-rebuilt"
mode="$(stat -c %a "$copy" 2>/dev/null || stat -f %Lp "$copy" 2>/dev/null)"
[ "$mode" = "600" ] || bad="$bad mode-$mode"
echo "   profile marker kept: $([ -f "$cfg/plugins/marketplaces/live-chunk-marker" ] && echo yes || echo no), copy mode $mode"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

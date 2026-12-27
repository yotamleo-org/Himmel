#!/usr/bin/env bash
# evidence: when the macOS Keychain login rotates, the graph refresh's copy of it follows the rotation and the running profile is left in place.
# verify: fix
# mutate: scripts/graphify/seed-claude-config.sh::elif keychain_copy_rotated; then::+2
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
echo lookup >> "$KC_FIXTURE.log" || exit 2
cat "$KC_FIXTURE"
SH
chmod +x "$w/bin/uname" "$w/bin/security" || exit 2
echo '{}' > "$w/src/settings.json"
export KC_FIXTURE="$w/keychain"
cfg="$w/hm/graphcfg"

seed_run() {
    HOME="$w/hm" GRAPHIFY_CLAUDE_CONFIG_DIR="$cfg" GRAPHIFY_CLAUDE_SOURCE_CONFIG_DIR="$w/src" PATH="$w/bin:$PATH" bash "$seed" > "$w/seed.log" 2>&1
}

echo "== the first run copies the Keychain login into the graph profile"
echo '{"login":"rot-a"}' > "$KC_FIXTURE" || exit 2
seed_run || { echo "setup: first seed failed"; exit 2; }
: > "$cfg/plugins/marketplaces/live-chunk-marker" || exit 2

echo "== the Keychain token rotates mid-run and the next chunk's seed runs"
echo '{"login":"rot-b"}' > "$KC_FIXTURE" || exit 2
seed_run || { echo "EVIDENCE-CLAIM fails: refresh failed"; exit 1; }

echo "== the next chunk needs only one lookup of the renewed login"
: > "$KC_FIXTURE.log" || exit 2
seed_run || { echo "EVIDENCE-CLAIM fails: login still stale"; exit 1; }
[ "$(cat "$KC_FIXTURE.log")" = lookup ] || { echo "EVIDENCE-CLAIM fails: expected one comparison"; exit 1; }
[ -f "$cfg/plugins/marketplaces/live-chunk-marker" ] || { echo "EVIDENCE-CLAIM fails: running profile rebuilt"; exit 1; }
echo "EVIDENCE-CLAIM holds"

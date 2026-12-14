#!/usr/bin/env bash
# evidence: a prune of a settings-strip item refuses a git-tracked settings file without --write-tracked, and the statusline teardown removes the HUD gate when the statusLine is custom or absent.
# not-shown: the scope set retry, the updater cleanup record, project scope and macOS
set -u

ROOT="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12777.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset CLAUDE_CONFIG_DIR
mkdir -p "$HOME/.claude" "$w/repo/scripts/install" "$w/target" "$w/cache"
printf '{"schemaVersion":2,"harness":"claude","items":[{"id":"set-item","kind":"plugin","scopes":["user"],"profiles":["luna"],"deps":[],"probe":{"type":"settings-key","file":".claude/settings.json","key":"enabledPlugins"},"install":{"type":"plugins"},"unwire":{"type":"settings-strip","file":"~/.claude/settings.json","keys":["/enabledPlugins/gone@himmel"]},"removable":"per-item"}]}\n' > "$w/repo/scripts/install/manifest.json"
printf '{"role":"adopter","tier":"standard","scope":"user","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}\n' > "$w/cache/install-profile.json"
printf '{"enabledPlugins":{"gone@himmel":true}}\n' > "$HOME/.claude/settings.json"
git init -q "$HOME"
git -C "$HOME" -c core.hooksPath=/dev/null add .claude/settings.json
git -C "$HOME" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@example.invalid commit -q -m seed

bad=""
echo "1. ensure --prune on a git-tracked settings file, without --write-tracked"
out="$(cd "$w/target" && HIMMELCTL_REPO_ROOT="$w/repo" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_LUNA_CONFIG_PATH="$w/luna-config.json" node "$ROOT/scripts/himmelctl/bin.js" ensure --profile core --yes --prune 2>&1 </dev/null)"
rc=$?
printf '%s\n' "$out" | sed "s|$w|<scratch>|g"
after="$(jq -c . "$HOME/.claude/settings.json")"
echo "   rc=$rc settings after: $after"
[ "$after" = '{"enabledPlugins":{"gone@himmel":true}}' ] || bad="$bad tracked-settings-written"
if [ "$rc" -ne 2 ] || ! grep -q -- '--write-tracked' <<< "$out"; then bad="$bad no-write-tracked-refusal"; fi

hud() {
    printf '%s\n' "$2" > "$w/hud.json"
    bash "$ROOT/scripts/lib/unwire-statusline.sh" --with-hud-gate "$w/hud.json" >/dev/null
    local got
    got="$(jq -c . "$w/hud.json")"
    echo "   $1: $got"
    jq -e '[.. | objects | has("CLAUDE_HUD_ALLOW_EXTRA_CMD")] | any | not' "$w/hud.json" >/dev/null || bad="$bad hud-gate-kept-$1"
}
echo "2. unwire-statusline.sh --with-hud-gate without a himmel statusLine"
hud custom '{"statusLine":{"command":"mine.sh"},"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"}}'
hud absent '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"}}'

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

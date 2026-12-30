#!/usr/bin/env bash
# verify: fix
# evidence: A plugin that Claude Code loads from a folder is compared by that folder's version: a stale install record no longer reads as behind, and a folder that really is older still does.
# not-shown: the operator's own station and a real Claude Code plugin load
# mutate: scripts/himmel-update.sh::iv="$fv" ;;
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
work="$(mktemp -d "${TMPDIR:?}/ev-11441.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

clone="$work/checkout"
export HOME="$work/githome"
export XDG_CONFIG_HOME="$HOME/.config"
git init -q --bare "$work/upstream.git"
git init -q "$clone"
git -C "$clone" config user.email t@t
git -C "$clone" config user.name t
git -C "$clone" remote add origin "$work/upstream.git"
mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib" "$clone/marketplace/plugins/alpha/.claude-plugin"
for f in himmel-update.sh guardrails/lib.sh lib/cadence-format.sh lib/resolve-hermes-py.sh lib/load-dotenv.sh \
    lib/resolve-bun.sh lib/claude-version.sh lib/update-channel.sh lib/plugin-cache-drift.sh; do
    cp "$repo/scripts/$f" "$clone/scripts/$f"
done
printf '{"name":"alpha","version":"2.0.0"}\n' > "$clone/marketplace/plugins/alpha/.claude-plugin/plugin.json"
git -C "$clone" add -A
git -C "$clone" commit -q -m scaffold
git -C "$clone" push -q origin HEAD:main
git -C "$clone" branch -q --set-upstream-to=origin/main

mp="$work/mp"
mkdir -p "$work/home" "$mp/.claude-plugin" "$mp/plugins/alpha/.claude-plugin"
printf '{"name":"himmel","plugins":[{"name":"alpha","source":"./plugins/alpha"}]}\n' > "$mp/.claude-plugin/marketplace.json"
jq -n --arg dir "$mp" '{himmel:{source:{source:"directory",path:$dir}}}' > "$work/known_marketplaces.json" || fail "cannot register the folder"
printf '{"plugins":{"alpha@himmel":[{"scope":"user","version":"1.0.0"}]}}\n' > "$work/installed.json"

plugins_row() {
    local rc=0
    printf '{"name":"alpha","version":"%s"}\n' "$1" > "$mp/plugins/alpha/.claude-plugin/plugin.json"
    HOME="$work/home" USERPROFILE='' HERMES_HOME="$work/no-hermes" HIMMEL_UPDATE_CLAUDE_BIN="$work/no-claude" \
        CLAUDE_BIN="$work/no-claude" CODEX_BIN="$work/no-codex" \
        HIMMEL_MARKETPLACE_JSON="$mp/.claude-plugin/marketplace.json" HIMMEL_INSTALLED_PLUGINS_JSON="$work/installed.json" \
        bash "$clone/scripts/himmel-update.sh" --versions > "$work/versions" 2>&1 || rc=$?
    [ "$rc" = "$2" ] || return 1
    grep -E '^ *plugins ' "$work/versions" | head -n 1
}

current="$(plugins_row 2.0.0 0)" || fail "unexpected status for the current folder"
older="$(plugins_row 1.5.0 1)" || fail "unexpected status for the older folder"
printf 'folder at 2.0.0, record at 1.0.0: %s\nfolder at 1.5.0: %s\n' "$current" "$older"

case "$current" in *current*) ;; *) fail "a current folder still reads behind" ;; esac
case "$older" in *behind*"alpha(1.5.0->2.0.0)"*) ;; *) fail "an older folder does not read behind" ;; esac
echo "EVIDENCE-CLAIM holds"

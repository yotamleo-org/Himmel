#!/usr/bin/env bash
# evidence: The drift-fix job file finds the user's own programs (codex in ~/.local/bin, bun in ~/.bun/bin) under cron's search path, and a full update that cannot find Claude or Codex names both in its last line instead of ending as updated.
# not-shown: the real crontab and the operator's station; no job is armed and no real update runs
# mutate: scripts/upstreams/drift-fix-cadence.sh::printf 'PATH="$HOME/.local/bin:$PATH"\nexport PATH\n'
set -u
unset XDG_STATE_HOME GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
work="$(mktemp -d "${TMPDIR:?}/ev-13887.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

home="$work/home"
root="$work/root"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/gitconfig"
mkdir -p "$home/.local/bin" "$home/.bun/bin" "$home/.codex/plugins/cache" "$home/.claude/plugins" \
    "$root/scripts/upstreams" "$root/scripts/lib" "$root/.claude/commands"
for f in scripts/check-plugin-drift.sh scripts/upstreams/apply-drift-bump.sh scripts/upstreams/apply-tool-upgrade.sh \
    scripts/upstreams/resync-fork.sh .claude/commands/drift-fix.md .claude/commands/fork-resync.md; do
    printf 'stub\n' > "$root/$f"
done
cp scripts/lib/resolve-bun.sh "$root/scripts/lib/resolve-bun.sh"
# shellcheck disable=SC2016  # the stubs expand these when they run
printf '#!/bin/sh\nfor p in codex bun; do echo "found $p=$(command -v $p)"; done\n' > "$home/.local/bin/claude"
printf '#!/bin/sh\nexit 0\n' > "$home/.local/bin/codex"
printf '#!/bin/sh\nexit 0\n' > "$home/.bun/bin/bun"
# shellcheck disable=SC2016  # as above
printf '#!/bin/sh\n[ "$1" = -l ] && exit 0\ncat >/dev/null\n' > "$work/crontab"
chmod +x "$home/.local/bin/claude" "$home/.local/bin/codex" "$home/.bun/bin/bun" "$work/crontab"

echo "1. arm into a temp folder, then run the job file with cron's search path"
HOME="$home" DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" DRIFTFIX_CRONTAB="$work/crontab" \
    DRIFTFIX_BAT_DIR="$work/bat" HIMMEL_PROVENANCE_DIR="$work/provenance" DRIFTFIX_CLAUDE="$home/.local/bin/claude" \
    bash scripts/upstreams/drift-fix-cadence.sh arm >/dev/null 2>&1 || fail "arm failed"
env -i HOME="$home" PATH=/usr/bin:/bin /bin/sh "$work/bat/drift-fix.sh"
grep '^found ' "$work/bat/drift-fix.log" | sed "s|$home|~|"

echo "2. full update in a throwaway clone, Claude and Codex missing"
clone="$work/checkout"
git init -q --bare "$work/upstream.git"
git init -q "$clone"
git -C "$clone" config user.email t@t
git -C "$clone" config user.name t
git -C "$clone" remote add origin "$work/upstream.git"
mkdir -p "$clone/scripts/guardrails" "$clone/scripts/lib"
for f in himmel-update.sh guardrails/lib.sh lib/cadence-format.sh lib/resolve-hermes-py.sh lib/load-dotenv.sh \
    lib/resolve-bun.sh lib/claude-version.sh lib/update-channel.sh lib/plugin-cache-drift.sh; do
    cp "$repo/scripts/$f" "$clone/scripts/$f"
done
git -C "$clone" add -A
git -C "$clone" commit -q -m scaffold || fail "no scaffold commit"
git -C "$clone" push -q origin HEAD:main
git -C "$clone" branch -q --set-upstream-to=origin/main
printf '{}\n' > "$home/.claude/plugins/installed_plugins.json"
out="$(USERPROFILE='' HOME="$home" HIMMEL_UPDATE_CLAUDE_BIN="$work/no-claude" CODEX_BIN="$work/no-codex" CODEX_HOME="$home/.codex" \
    HERMES_HOME="$work/no-hermes" CLAUDE_CONFIG_DIR="$home/.claude" HIMMEL_UPDATE_VERBOSE=1 \
    CLAUDE_USER_SETTINGS="$home/.claude/settings.json" bash "$clone/scripts/himmel-update.sh" 2>&1)"
last="$(printf '%s\n' "$out" | tail -n 1)"
printf 'last line: %s\n' "$last"

grep -q "^found codex=$home/.local/bin/codex$" "$work/bat/drift-fix.log" || fail "codex is not found under cron's search path"
grep -q "^found bun=$home/.bun/bin/bun$" "$work/bat/drift-fix.log" || fail "bun is not found under cron's search path"
case "$last" in
    *"NOT complete"*"Claude plugins (claude CLI not on PATH)"*"Codex ("*) ;;
    *) fail "the last line does not name Claude and Codex" ;;
esac
echo "EVIDENCE-CLAIM holds"

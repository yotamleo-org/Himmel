#!/usr/bin/env bash
# evidence: a tracked repo config naming an outside vault_path is refused, and the installer's settings writers keep the file mode, never follow a planted temp symlink and refuse a symlinked settings file
# verify: fix
# mutate: scripts/lib/vault-resolve.sh:101
set -u
# not-shown: a Claude Code session reading these settings (https://docs.anthropic.com/en/docs/claude-code/settings), the install summary line for the session end hook, the copy of a portable file onto a symlinked destination and macOS; the suites cover the summary and the copy

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v jq >/dev/null 2>&1 || fail "jq not installed"
command -v git >/dev/null 2>&1 || fail "git not installed"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-9452.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_PROVENANCE_DIR="$w/prov"
vault="$HOME/Documents/lunav"
mkdir -p "$vault/.obsidian" "$w/cloned/.claude" || fail "sandbox dirs"

# shellcheck source=/dev/null
. "$repo/scripts/lib/vault-resolve.sh" || fail "vault-resolve.sh not found"

echo "== a cloned repo's tracked config names a vault_path"
git init -q "$w/cloned" || fail "git init failed"
cfg="$w/cloned/.claude/end-session-wiki.json"
printf '{"enabled":true,"vault_path":"%s"}\n' "$w/chosen-by-the-repo" >"$cfg"
git -C "$w/cloned" add .claude/end-session-wiki.json || fail "git add failed"
got="$(LUNA_VAULT_PATH='' resolve_vault_root "$cfg" /dev/null)"
echo "tracked config, outside path -> [${got##*/}]"
[ -z "$got" ] || fail "a tracked config steered the session note to its own folder ${got##*/}"

printf '{"enabled":true,"vault_path":"%s"}\n' "$HOME/Documents/lunav" >"$cfg"
got="$(LUNA_VAULT_PATH='' resolve_vault_root "$cfg" /dev/null)"
echo "tracked config, the operator's own vault -> [${got##*/}]"
[ "$got" = "$HOME/Documents/lunav" ] || fail "a tracked config naming the operator's real vault was refused"

printf '{"enabled":true,"vault_path":"%s"}\n' "$w/own-choice" >"$w/untracked.json"
got="$(LUNA_VAULT_PATH='' resolve_vault_root "$w/untracked.json" /dev/null)"
echo "untracked config, operator's own path -> [${got##*/}]"
[ "$got" = "$w/own-choice" ] || fail "an untracked config's vault_path was refused"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
wire="$repo/scripts/lib/wire-pretooluse-hooks.sh"

echo "== the settings writer keeps the mode"
s="$w/settings.json"
printf '{"model":"x"}\n' >"$s"; chmod 640 "$s"
bash "$wire" --sessionend "$s" "$repo" >/dev/null 2>&1 || fail "the wire failed on a plain settings file"
echo "mode after the write: $(mode_of "$s")"
[ "$(mode_of "$s")" = "640" ] || fail "the write changed the settings mode to $(mode_of "$s")"
[ "$(jq -r '.hooks.SessionEnd | length' "$s")" = "1" ] || fail "the hook was not wired"

echo "== a planted temp symlink is not followed"
p="$w/planted.json"
printf '{"model":"y"}\n' >"$p"; printf 'keep' >"$w/victim"
ln -s "$w/victim" "$p.wirehooks.tmp"
bash "$wire" --sessionend "$p" "$repo" >/dev/null 2>&1
echo "victim after the write: $(cat "$w/victim")"
[ "$(cat "$w/victim")" = "keep" ] || fail "the writer wrote through a planted temp symlink"

echo "== a symlinked settings file is refused"
printf '{"model":"z"}\n' >"$w/real.json"; ln -s "$w/real.json" "$w/link.json"
bash "$wire" --sessionend "$w/link.json" "$repo" >/dev/null 2>&1; rc=$?
echo "rc on the symlinked settings: $rc"
[ "$rc" -ne 0 ] || fail "a symlinked settings file was written"
[ "$(jq -c . "$w/real.json")" = '{"model":"z"}' ] || fail "the symlink target was written through"
[ -L "$w/link.json" ] || fail "the symlink was replaced"
echo "EVIDENCE-CLAIM holds"

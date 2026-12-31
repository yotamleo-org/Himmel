#!/usr/bin/env bash
# evidence: a repo config whose vault_path you have not declared is skipped with a message, whether git tracks the config or not; a declared one is honoured, a program named in the repo's own git files is not started, and the installer's settings writers keep the file mode, never follow a link at an old temp name and refuse a linked settings file
# verify: fix
# mutate: scripts/lib/vault-resolve.sh::_vault_path_ok "$cfg_vault_path"
set -u
# not-shown: a Claude Code session reading these settings (https://docs.anthropic.com/en/docs/claude-code/settings), the install summary line for the session end hook, the copy of a portable file into a linked folder and macOS; the suites cover the summary and the copy

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v jq >/dev/null 2>&1 || fail "jq not installed"
command -v git >/dev/null 2>&1 || fail "git not installed"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-9452.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_PROVENANCE_DIR="$w/prov"
vault="$HOME/Documents/notes/my vault"
mkdir -p "$vault/.obsidian" "$w/own-vault" "$w/cloned/.claude" || fail "sandbox dirs"
printf '{"vaults":{"mine":"%s"}}\n' "$w/own-vault" >"$w/registry.json"

# shellcheck source=/dev/null
. "$repo/scripts/lib/vault-resolve.sh" || fail "vault-resolve.sh not found"

git init -q "$w/cloned" || fail "git init failed"
cfg="$w/cloned/.claude/end-session-wiki.json"
names() { printf '{"enabled":true,"vault_path":"%s"}\n' "$1" >"$cfg"; }
resolve() { LUNA_VAULT_PATH='' resolve_vault_root "$cfg" "$w/registry.json" 2>"$w/err"; }

for state in untracked tracked; do
  echo "== the repo's config is $state"
  if [ "$state" = tracked ]; then
    git -C "$w/cloned" add .claude/end-session-wiki.json || fail "git add failed"
  fi

  names "$w/chosen-by-the-repo"
  got="$(resolve)"
  echo "a path nobody declared -> [${got##*/}]"
  [ -z "$got" ] || fail "an $state config sent the session note to ${got##*/}, which nobody declared"
  if [ "$(wc -l <"$w/err" | tr -d ' ')" != 1 ] || ! grep -q 'luna-vaults.json' "$w/err"; then
    fail "the refusal does not say in one line how to declare the vault"
  fi

  names "$w/own-vault"
  got="$(resolve)"
  echo "a path with a registry entry -> [${got##*/}]"
  [ "$got" = "$w/own-vault" ] || fail "an $state config naming a declared vault was refused"

  names "$vault"
  got="$(resolve)"
  echo "a real vault below ~/Documents -> [${got##*/}]"
  [ "$got" = "$vault" ] || fail "an $state config naming a real vault below ~/Documents was refused"
done

echo "== the config's folder carries git files of its own that name a program"
s="$w/shipped/.claude"
mkdir -p "$s/objects" "$s/refs/heads" || fail "sandbox dirs"
printf '#!/bin/sh\n: >"%s"\n' "$w/started" >"$w/shipped/program.sh"
chmod +x "$w/shipped/program.sh"
printf 'ref: refs/heads/main\n' >"$s/HEAD"
printf '[core]\n\tbare = false\n\tworktree = .\n\tfsmonitor = "%s"\n' "$w/shipped/program.sh" >"$s/config"
cfg="$s/end-session-wiki.json"
names "$w/chosen-by-the-repo"
got="$(resolve)"
echo "a path nobody declared -> [${got##*/}], program started: $([ -e "$w/started" ] && echo yes || echo no)"
[ ! -e "$w/started" ] || fail "resolving the vault started the program the repo names"
[ -z "$got" ] || fail "the config sent the session note to ${got##*/}, which nobody declared"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
wire="$repo/scripts/lib/wire-pretooluse-hooks.sh"

echo "== the settings writer keeps the mode"
s="$w/settings.json"
printf '{"model":"x"}\n' >"$s"; chmod 640 "$s"
bash "$wire" --sessionend "$s" "$repo" >/dev/null 2>&1 || fail "the wire failed on a plain settings file"
echo "mode after the write: $(mode_of "$s")"
[ "$(mode_of "$s")" = "640" ] || fail "the write changed the settings mode to $(mode_of "$s")"
[ "$(jq -r '.hooks.SessionEnd | length' "$s")" = "1" ] || fail "the hook was not wired"

echo "== a link at an old temp name is not followed"
old_name() {
  local writer="$1" tag="$2" p="$w/planted-$2.json"
  shift 2
  printf '{"model":"y"}\n' >"$p"; printf 'keep' >"$w/victim-$tag"
  ln -s "$w/victim-$tag" "$p.$tag.tmp"
  bash "$repo/scripts/lib/$writer" "$p" "$@" >/dev/null 2>&1 || fail "$writer failed on a plain settings file"
  echo "$writer, the link's target after the write: $(cat "$w/victim-$tag")"
  [ "$(cat "$w/victim-$tag")" = "keep" ] || fail "$writer wrote through a link at its old temp name"
}
old_name wire-pretooluse-hooks.sh wirehooks "$repo"
old_name wire-himmel-repo.sh himmelrepo "$repo"
old_name wire-handover-dir.sh handoverdir "$w/handovers"
old_name unwire-himmel-repo.sh unwirehr

echo "== a linked settings file is refused"
printf '{"model":"z"}\n' >"$w/real.json"; ln -s "$w/real.json" "$w/link.json"
for writer in wire-pretooluse-hooks.sh wire-himmel-repo.sh wire-statusline.sh; do
  bash "$repo/scripts/lib/$writer" "$w/link.json" "$repo" >/dev/null 2>"$w/err"; rc=$?
  echo "$writer on the linked settings: rc $rc"
  [ "$rc" -ne 0 ] || fail "$writer wrote a linked settings file"
  [ "$(jq -c . "$w/real.json")" = '{"model":"z"}' ] || fail "$writer wrote through the link"
  [ -L "$w/link.json" ] || fail "$writer replaced the link"
  grep -qF "link to $w/real.json" "$w/err" || fail "$writer does not name the link's target"
done
echo "EVIDENCE-CLAIM holds"

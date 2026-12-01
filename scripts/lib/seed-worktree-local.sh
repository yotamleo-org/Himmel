#!/usr/bin/env bash
# seed-worktree-local.sh -- give a new worktree of an adopted project the primary's
# himmel-owned local keys (.claude/settings.local.json is gitignored, so a new checkout
# lacks it). The one owner of the himmel-owned local key set.
#
# Usage:
#   seed-worktree-local.sh <primary> <worktree>   merge the primary's himmel-owned keys into the
#       worktree's local file (older copies replaced, every other key kept) and copy the
#       primary's local enabledPlugins, the worktree's own winning. A new file also turns the
#       atlassian MCP plugin off. No-op when the primary's local file holds no --print-keys key.
#   seed-worktree-local.sh --print-keys           the owned key set as JSON
#   seed-worktree-local.sh --strip <worktree>     delete the owned keys, keep everything else
#
# Requires jq. adopt.sh ships this file into the adopter's tree with SEED_HOOK_SET_JSON filled
# in, so the copy needs no himmel tree.
set -uo pipefail

SEED_HOOK_SET_JSON=''

SEED_ENV_KEYS='["HIMMEL_REPO","LUNA_VAULT_PATH","HANDOVER_DIR","CLAUDE_HUD_ALLOW_EXTRA_CMD"]'
SEED_SL_PAT='marketplace/plugins/claude-hud/dist/index[.]js|scripts/(statusline/bin/statusline|where-are-we/statusline)[.]sh'

die() { echo "seed-worktree-local: $1" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || die "jq required"

seed_keys() {
  local set="$SEED_HOOK_SET_JSON"
  if [ -z "$set" ]; then
    set=$(bash "$(dirname "${BASH_SOURCE[0]}")/wire-pretooluse-hooks.sh" --print-hook-set) || die "cannot read the hook-set list"
  fi
  jq -nc --argjson env "$SEED_ENV_KEYS" --arg sl "$SEED_SL_PAT" --argjson set "$set" '
    { env: $env, statusLine: $sl, marketplaces: ["himmel"],
      hooks: {
        PreToolUse: ("scripts/hooks/(" + ([$set[] | .name, .aliases[]] | join("|")) + ")[.]sh"),
        SessionStart: "scripts/hooks/inject-initiative[.]sh",
        SessionEnd: "scripts/hooks/end-session-wiki[.]sh" } }'
}

# shellcheck disable=SC2016  # a jq program: $k/$ev are jq bindings
SEED_JQ='
  def obj: if type == "object" then . else {} end;
  def ownsl: (.statusLine.command? // "") | test($k.statusLine);
  def ownmkt($n): .extraKnownMarketplaces[$n]?.source.source? == "directory";
  def ownhook($ev): (.command? // "") | test($k.hooks[$ev]);
  def keep($ev; $own): map(.hooks = ((.hooks // []) | map(select(ownhook($ev) == $own)))) | map(select((.hooks | length) > 0));
  def strip_hooks:
    if (.hooks | type) == "object" then
      reduce ($k.hooks | keys[]) as $ev (.;
        if (.hooks[$ev] | type) == "array" then
          .hooks[$ev] |= keep($ev; false) | if (.hooks[$ev] | length) == 0 then del(.hooks[$ev]) else . end
        else . end)
    else . end;
  def prune($key): if .[$key] == {} then del(.[$key]) else . end;
  def strip_owned:
    (if (.env | type) == "object" then reduce $k.env[] as $e (.; del(.env[$e])) | prune("env") else . end)
    | (if ownsl then del(.statusLine) else . end)
    | reduce $k.marketplaces[] as $n (.; if ownmkt($n) then del(.extraKnownMarketplaces[$n]) | prune("extraKnownMarketplaces") else . end)
    | strip_hooks | prune("hooks");
'

refuse_linked_folder() {
  [ ! -L "$1/.claude" ] || die "$1/.claude is a symlink -- nothing written through it"
  [ ! -L "$1/.claude/settings.local.json" ] && [ ! -d "$1/.claude/settings.local.json" ] \
    || die "$1/.claude/settings.local.json is a symlink or a folder -- nothing written through it"
}

write_json() {
  local f="$1" tmp now
  mkdir -p "$(dirname "$f")" || die "cannot create the folder of $f"
  tmp=$(mktemp "$f.seed.XXXXXX") || die "mktemp beside $f"
  if [ -f "$f" ]; then cp -p "$f" "$tmp" || { rm -f "$tmp"; die "cannot copy $f"; }; fi
  now=$(read_json "$f") || { rm -f "$tmp"; exit 1; }
  [ "$(printf '%s' "$now" | jq -cS .)" = "$(printf '%s' "$3" | jq -cS .)" ] \
    || { rm -f "$tmp"; die "$f changed while seeding -- re-run"; }
  # prim-ok: the temp is a sibling of the target, so the rename is atomic
  if ! { printf '%s\n' "$2" > "$tmp" && mv "$tmp" "$f"; }; then
    rm -f "$tmp"
    die "cannot write $f"
  fi
}

read_json() {
  local c=""
  if [ -f "$1" ]; then
    c=$(cat "$1") || die "cannot read $1" # read-sink-ok: a settings.local.json of the project being seeded
  fi
  [ -n "$(printf '%s' "$c" | tr -d '[:space:]')" ] || c='{}'
  printf '%s' "$c" | jq -ce 'select(type == "object")' 2>/dev/null || die "$1 is not a JSON object -- left as it is"
}

case "${1:-}" in
  --print-keys)
    seed_keys
    exit 0 ;;
  --strip)
    [ "$#" -eq 2 ] || die "usage: --strip <worktree>"
    refuse_linked_folder "$2"
    f="$2/.claude/settings.local.json"
    [ -f "$f" ] || exit 0
    cur=$(read_json "$f") || exit 1
    keys=$(seed_keys) || exit 1
    out=$(jq -n --argjson k "$keys" --argjson w "$cur" "$SEED_JQ"'$w | strip_owned') || die "cannot strip $f"
    [ "$(printf '%s' "$out" | jq -cS .)" = "$(printf '%s' "$cur" | jq -cS .)" ] || write_json "$f" "$out" "$cur"
    exit 0 ;;
  -*|'')
    die "usage: <primary> <worktree> | --print-keys | --strip <worktree>" ;;
esac

[ "$#" -eq 2 ] || die "usage: <primary> <worktree>"
primary="$1" worktree="$2"
[ -d "$worktree" ] || die "no worktree at $worktree"
[ "$primary" -ef "$worktree" ] && exit 0
pf="$primary/.claude/settings.local.json"
[ -f "$pf" ] || exit 0
pj=$(read_json "$pf") || exit 1
keys=$(seed_keys) || exit 1
has_rc=0
jq -ne --argjson k "$keys" --argjson p "$pj" "$SEED_JQ"'
  $p
  | (.env | obj | keys | any(. as $e | $k.env | index($e))) or ownsl
    or any($k.marketplaces[]; . as $n | $p | ownmkt($n))
    or any($k.hooks | keys[]; . as $ev | $p.hooks[$ev]? // [] | any(.[].hooks[]?; ownhook($ev)))' >/dev/null || has_rc=$?
case "$has_rc" in
  0) ;;
  1) exit 0 ;;
  *) die "cannot read the himmel keys of $pf" ;;
esac

refuse_linked_folder "$worktree"
wf="$worktree/.claude/settings.local.json"
new=false
[ -e "$wf" ] || new=true
cur=$(read_json "$wf") || exit 1
out=$(jq -n --argjson k "$keys" --argjson p "$pj" --argjson w "$cur" --argjson new "$new" "$SEED_JQ"'
  ($w | if $new then .enabledPlugins = {"atlassian@claude-plugins-official": false} else . end) as $base
  | $base | strip_owned
  | reduce $k.env[] as $e (.; if ($p.env | obj | has($e)) then .env[$e] = $p.env[$e] else . end)
  | if ($p | ownsl) and (.statusLine == null) then .statusLine = $p.statusLine else . end
  | reduce $k.marketplaces[] as $n (.; if ($p | ownmkt($n)) then .extraKnownMarketplaces[$n] = $p.extraKnownMarketplaces[$n] else . end)
  | reduce ($k.hooks | keys[]) as $ev (.;
      (($p.hooks[$ev]? // []) | keep($ev; true)) as $mine
      | if ($mine | length) > 0 then .hooks[$ev] = ((.hooks[$ev]? // []) + $mine) else . end)
  | if ($p.enabledPlugins | type) == "object" then .enabledPlugins = ($p.enabledPlugins + (.enabledPlugins // {})) else . end
') || die "cannot merge $pf into $wf"
if [ "$new" = true ] || [ "$(printf '%s' "$out" | jq -cS .)" != "$(printf '%s' "$cur" | jq -cS .)" ]; then
  write_json "$wf" "$out" "$cur"
  echo "  seeded the himmel local keys -> $wf" >&2
fi

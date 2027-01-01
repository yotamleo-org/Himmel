#!/usr/bin/env bash
# Tests for wire-statusline.sh.
# Warning: pin CLAUDE_CONFIG_DIR to an absolute temp dir (or HOME for unset, blank, ~, or ~/...); otherwise wire-statusline writes or purges under claude_config_dir() (cases 1-9 inherit the caller's dir).
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$HERE/wire-statusline.sh"
REPO_ROOT="$(cd -- "$HERE/../.." && pwd)"
. "$HERE/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir wire-statusline)" || exit 1
export HIMMEL_PROVENANCE_DIR="$TMP/prov"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
guarded_cmd() {
  local js="$1/marketplace/plugins/claude-hud/dist/index.js"
  printf '[ -f "%s" ] && exec node "%s" || true' "$js" "$js"
}

if [ "${1:-}" = --daily-cost-case ]; then
  cost_home="$TMP/daily-cost-case"
  cfg_cost="$cost_home/.claude"; hud_cost="$cfg_cost/plugins/claude-hud"
  project_cost="$cost_home/project"
  mkdir -p "$hud_cost/transcript-cache" "$project_cost"
  real_home=$(python3 -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)') || fail "cannot read the passwd home"
  case "$cost_home" in "$TMP"/?*) ;; *) fail "scratch HOME $cost_home is not under the scratch root $TMP" ;; esac
  [ "$(cd "$cost_home" && pwd -P)" != "$(cd "$real_home" && pwd -P)" ] || fail "scratch HOME $cost_home is the real home"
  printf '{"date":"20260101","sessions":{"session-a":{"costUsd":12.5}}}\n' > "$TMP/daily-cost-before.json"
  cp "$TMP/daily-cost-before.json" "$hud_cost/daily-cost.json"
  printf '{"stale":true}\n' > "$hud_cost/transcript-cache/session-a.json"
  bash "$HERE/clean-sandbox.sh" --scratch "$cost_home" -- env -u HIMMELCTL_CACHE_DIR HOME="$cost_home" \
    bash "$HELPER" "$cfg_cost/settings.json" "$REPO_ROOT" >/dev/null
  cmp -s "$TMP/daily-cost-before.json" "$hud_cost/daily-cost.json" \
    || fail "daily-cost history changed or disappeared during adopt wiring"
  [ ! -e "$hud_cost/transcript-cache" ] || fail "adopt wiring did not purge the transcript cache"
  (
    cd "$project_cost"
    bash "$HERE/clean-sandbox.sh" --scratch "$cost_home" -- env -u HIMMELCTL_CACHE_DIR HOME="$cost_home" \
      bash "$REPO_ROOT/scripts/uninstall.sh" --yes --skip-plugins --skip-tasks --skip-hooks
  ) > "$TMP/uninstall-cost.log" 2>&1 || { cat "$TMP/uninstall-cost.log"; fail "cost-history uninstall failed"; }
  [ ! -f "$cfg_cost/claude-hud.json" ] || fail "uninstall did not remove the wired HUD config"
  [ "$(jq -r 'has("statusLine")' "$cfg_cost/settings.json")" = false ] \
    || fail "uninstall did not remove the wired statusLine"
  cmp -s "$TMP/daily-cost-before.json" "$hud_cost/daily-cost.json" \
    || fail "daily-cost history changed or disappeared during uninstall"
  echo "ok daily-cost history survives adopt wiring and uninstall byte-for-byte"
  exit 0
fi
operator_cost="$TMP/operator"
mkdir -p "$operator_cost/tmp" "$operator_cost/.claude/plugins/claude-hud"
printf '{"operator":"history-must-not-change"}\n' > "$TMP/operator-history.json"
cp "$TMP/operator-history.json" "$operator_cost/.claude/plugins/claude-hud/daily-cost.json"
bash "$HERE/clean-sandbox.sh" --scratch "$TMP/daily-cost" -- \
  env HOME="$operator_cost" TMPDIR="$operator_cost/tmp" CLAUDE_CONFIG_DIR="$operator_cost/.claude" \
  bash "${BASH_SOURCE[0]}" --daily-cost-case \
  > "$TMP/daily-cost.log" 2>&1 || { cat "$TMP/daily-cost.log"; fail "daily-cost preservation regression"; }
cat "$TMP/daily-cost.log"
cmp -s "$TMP/operator-history.json" "$operator_cost/.claude/plugins/claude-hud/daily-cost.json" \
  || fail "direct daily-cost case modified caller HOME history"
[ "${1:-}" != --daily-cost-only ] || exit 0

bash "$HELPER" "$TMP/s1.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .statusLine.type "$TMP/s1.json")" = "command" ] || fail "fresh type"
[ "$(jq -r .statusLine.command "$TMP/s1.json")" = "$(guarded_cmd /c/Users/me/himmel)" ] || fail "fresh command"
[ "$(jq -r .env.CLAUDE_HUD_ALLOW_EXTRA_CMD "$TMP/s1.json")" = "1" ] || fail "extra-cmd gate set"
echo "ok 1 fresh file"

echo '{"theme":"dark","hooks":{"PreToolUse":[1]},"env":{"CR_PROFILE":"paid"}}' > "$TMP/s2.json"
bash "$HELPER" "$TMP/s2.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .theme "$TMP/s2.json")" = "dark" ] || fail "theme preserved"
[ "$(jq -r '.hooks.PreToolUse[0]' "$TMP/s2.json")" = "1" ] || fail "hooks preserved"
[ "$(jq -r .env.CR_PROFILE "$TMP/s2.json")" = "paid" ] || fail "pre-existing env key preserved"
[ "$(jq -r .env.CLAUDE_HUD_ALLOW_EXTRA_CMD "$TMP/s2.json")" = "1" ] || fail "extra-cmd gate merged"
[ "$(jq -r .statusLine.type "$TMP/s2.json")" = "command" ] || fail "statusLine added"
echo "ok 2 existing keys preserved"

bash "$HELPER" "$TMP/s3.json" "/c/Users/me/himmel" >/dev/null
A="$(cat "$TMP/s3.json")"
bash "$HELPER" "$TMP/s3.json" "/c/Users/me/himmel" >/dev/null
[ "$A" = "$(cat "$TMP/s3.json")" ] || fail "not idempotent"
echo "ok 3 idempotent"

echo '{"statusLine":{"type":"command","command":"OLD"}}' > "$TMP/s5.json"
bash "$HELPER" "$TMP/s5.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .statusLine.command "$TMP/s5.json")" != "OLD" ] || fail "stale not refreshed"
echo "ok 5 stale refreshed"

: > "$TMP/s6.json"
bash "$HELPER" "$TMP/s6.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .statusLine.type "$TMP/s6.json")" = "command" ] || fail "empty file not handled"
echo "ok 6 empty file handled"

printf '{not valid' > "$TMP/s7.json"
if bash "$HELPER" "$TMP/s7.json" "/c/Users/me/himmel" >/dev/null 2>&1; then
  fail "invalid json was not refused"
fi
[ "$(cat "$TMP/s7.json")" = '{not valid' ] || fail "invalid json was clobbered"
echo "ok 7 invalid json refused"

printf '  \n\t ' > "$TMP/s8.json"
bash "$HELPER" "$TMP/s8.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .statusLine.type "$TMP/s8.json")" = "command" ] || fail "whitespace-only not handled"
echo "ok 8 whitespace-only handled"

bash "$HELPER" "$TMP/nested/deep/s9.json" "/c/Users/me/himmel" >/dev/null
[ "$(jq -r .statusLine.type "$TMP/nested/deep/s9.json")" = "command" ] || fail "nested dir not created"
echo "ok 9 nested parent dir created"

sdir="$TMP/cfgdrop"
cfgdir="$TMP/cfgdrop-config"
CLAUDE_CONFIG_DIR="$cfgdir" bash "$HELPER" "$sdir/settings.json" "$REPO_ROOT" >/dev/null
dropped="$cfgdir/claude-hud.json"
[ -f "$dropped" ] || fail "hud config not dropped under CLAUDE_CONFIG_DIR"
jq -e . "$dropped" >/dev/null 2>&1 || fail "dropped config not valid JSON"
grep -q '<himmel-path>' "$dropped" && fail "placeholder <himmel-path> left in dropped config"
grep -qF "$REPO_ROOT" "$dropped" || fail "real himmel path not substituted into dropped config"
[ "$(jq -r .statusLine.command "$sdir/settings.json")" = "$(guarded_cmd "$REPO_ROOT")" ] || fail "command not node w/ real path"
[ "$(jq -r .display.showPromptCache "$dropped")" = "true" ] || fail "dropped config missing showPromptCache: true"
[ ! -f "$cfgdir/plugins/claude-hud/config.json" ] \
  || fail "a fresh wire also (or instead) wrote the swept plugins/claude-hud/config.json path"
echo "ok 10 hud config dropped under CLAUDE_CONFIG_DIR + substituted, nothing under plugins/"

B="$(cat "$dropped")"
CLAUDE_CONFIG_DIR="$cfgdir" bash "$HELPER" "$sdir/settings.json" "$REPO_ROOT" >/dev/null
[ "$B" = "$(cat "$dropped")" ] || fail "config drop not idempotent"
echo "ok 11 config drop idempotent"

proj12="$TMP/proj12"
cfg12="$TMP/cfg12"
mkdir -p "$proj12/.claude"
CLAUDE_CONFIG_DIR="$cfg12" bash "$HELPER" "$proj12/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ ! -e "$proj12/.claude/plugins" ] \
  || fail "hud config dropped INSIDE the project dir ($proj12/.claude/plugins) — it belongs under the config dir"
[ -f "$cfg12/claude-hud.json" ] \
  || fail "hud config not written under CLAUDE_CONFIG_DIR ($cfg12) for a project settings path"
[ "$(jq -r .statusLine.type "$proj12/.claude/settings.json")" = "command" ] \
  || fail "project settings.json did not get its statusLine"
echo "ok 12 project settings path: hud config lands under the config dir, nothing inside the repo"

home13="$TMP/home13"; mkdir -p "$home13"
proj13="$TMP/proj13"; mkdir -p "$proj13/.claude"
env -u CLAUDE_CONFIG_DIR HOME="$home13" bash "$HELPER" "$proj13/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ -f "$home13/.claude/claude-hud.json" ] \
  || fail "with CLAUDE_CONFIG_DIR unset the hud config should land under \$HOME/.claude"
[ ! -e "$proj13/.claude/plugins" ] || fail "hud config leaked into the project dir with CLAUDE_CONFIG_DIR unset"
echo "ok 13 CLAUDE_CONFIG_DIR unset falls back to \$HOME/.claude"

padded_cfg="$TMP/cfg14"
proj14="$TMP/proj14"; mkdir -p "$proj14/.claude"
CLAUDE_CONFIG_DIR="   $padded_cfg   " bash "$HELPER" "$proj14/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ -f "$padded_cfg/claude-hud.json" ] \
  || fail "a PADDED CLAUDE_CONFIG_DIR must resolve to the same dir the hud reads (expected $padded_cfg)"
[ ! -e "$TMP/   $padded_cfg" ] || fail "padded CLAUDE_CONFIG_DIR leaked its whitespace into the path"
echo "ok 14 padded CLAUDE_CONFIG_DIR is trimmed"

home15="$TMP/home15"; mkdir -p "$home15"
proj15="$TMP/proj15"; mkdir -p "$proj15/.claude"
CLAUDE_CONFIG_DIR="   " HOME="$home15" bash "$HELPER" "$proj15/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ -f "$home15/.claude/claude-hud.json" ] \
  || fail "a whitespace-only CLAUDE_CONFIG_DIR must fall back to \$HOME/.claude"
[ ! -e "$proj15/.claude/plugins" ] || fail "whitespace-only CLAUDE_CONFIG_DIR leaked the hud config into the project dir"
echo "ok 15 whitespace-only CLAUDE_CONFIG_DIR falls back to \$HOME/.claude"

seed_hud_cache() {
  local dir="$1" sub
  for sub in transcript-cache context-cache config-cache; do
    mkdir -p "$dir/$sub"
    printf '{"stale":true}' > "$dir/$sub/deadbeef.json"
  done
  printf '{"reads":1,"writes":2,"inputs":3,"computedAt":1}' > "$dir/cache-economics-all.json"
  printf '{"date":"20260101","sessions":{}}' > "$dir/daily-cost.json"
}

cfg16="$TMP/cfg16"; hud16="$cfg16/plugins/claude-hud"
proj16="$TMP/proj16"; mkdir -p "$proj16/.claude"
s16="$proj16/.claude/settings.json"
echo '{"statusLine":{"type":"command","command":"node \"/old/himmel/marketplace/plugins/claude-hud/dist/index.js\""}}' > "$s16"
seed_hud_cache "$hud16"
cp "$hud16/daily-cost.json" "$TMP/history16.json"
CLAUDE_CONFIG_DIR="$cfg16" bash "$HELPER" "$s16" "$REPO_ROOT" >/dev/null
[ ! -e "$hud16/transcript-cache" ] || fail "16: transcript-cache survived a changed wiring"
[ ! -e "$hud16/context-cache" ]    || fail "16: context-cache survived a changed wiring"
[ ! -e "$hud16/config-cache" ]     || fail "16: config-cache survived a changed wiring"
[ ! -e "$hud16/cache-economics-all.json" ] || fail "16: cache-economics ledger survived a changed wiring"
cmp -s "$TMP/history16.json" "$hud16/daily-cost.json" || fail "16: daily-cost history changed during a changed wiring"
[ -f "$cfg16/claude-hud.json" ] || fail "16: config.json must SURVIVE the purge — this script owns it"
jq -e . "$cfg16/claude-hud.json" >/dev/null 2>&1 || fail "16: surviving config.json is not valid JSON"
echo "ok 16 changed wiring drops the hud cache state, keeps config.json"

seed_hud_cache "$hud16"
CLAUDE_CONFIG_DIR="$cfg16" bash "$HELPER" "$s16" "$REPO_ROOT" >/dev/null
[ -f "$hud16/transcript-cache/deadbeef.json" ] || fail "17: an unchanged re-wire purged the transcript cache"
[ -f "$hud16/context-cache/deadbeef.json" ]    || fail "17: an unchanged re-wire purged the context cache"
[ -f "$hud16/daily-cost.json" ]                || fail "17: an unchanged re-wire purged the daily-cost ledger"
echo "ok 17 unchanged re-wire preserves the hud cache state"

printf '{"display":{"showPromptCache":false}}\n' > "$cfg16/claude-hud.json"
seed_hud_cache "$hud16"
CLAUDE_CONFIG_DIR="$cfg16" bash "$HELPER" "$s16" "$REPO_ROOT" >/dev/null
[ ! -e "$hud16/transcript-cache" ] || fail "18: a stale hud config did not trigger the purge"
[ "$(jq -c '[.display.showPromptCache, .display.timeFormat]' "$cfg16/claude-hud.json")" = '[false,"absolute"]' ] \
  || fail "18: the user's value is gone, or a missing key was not added"
echo "ok 18 a changed hud config drops the cache state"

mkdir -p "$hud16/data/speed-cache" "$hud16/stripped"
mv "$hud16/daily-cost.json" "$hud16/data/daily-cost.json"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg16/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg16" bash "$HELPER" "$s16" "$REPO_ROOT" >/dev/null
cmp -s "$TMP/history16.json" "$hud16/data/daily-cost.json" || fail "18b: the daily-cost history in data/ changed or disappeared"
[ ! -e "$hud16/data/speed-cache" ] || fail "18b: data/speed-cache survived a changed wiring"
[ ! -e "$hud16/stripped" ]         || fail "18b: stripped/ survived a changed wiring"
echo "ok 18b the daily-cost history in data/ survives a changed wiring, the rest of data/ goes"

mv "$hud16/data/daily-cost.json" "$hud16/daily-cost.json"
mkdir -p "$hud16/data/speed-cache"
printf '{"display":{}}\n' > "$hud16/config.undo.json"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg16/claude-hud.json"
mkdir -p "$TMP/bin18"
cat > "$TMP/bin18/rm" <<SHIM
#!/bin/sh
case "\$*" in *"$hud16/data"*) [ ! -f "$hud16/daily-cost.json" ] || mv "$hud16/daily-cost.json" "$hud16/data/daily-cost.json" ;; esac
exec /bin/rm "\$@"
SHIM
chmod +x "$TMP/bin18/rm"
PATH="$TMP/bin18:$PATH" CLAUDE_CONFIG_DIR="$cfg16" bash "$HELPER" "$s16" "$REPO_ROOT" >/dev/null
cmp -s "$TMP/history16.json" "$hud16/data/daily-cost.json" || fail "18c: a history that moved into data/ during the purge disappeared"
[ ! -e "$hud16/data/speed-cache" ] || fail "18c: data/speed-cache survived a changed wiring"
[ -f "$hud16/config.undo.json" ]   || fail "18c: the undo copy of the hud config disappeared"
echo "ok 18c a history that moves into data/ during the purge survives, and so does the undo copy"

cfg19="$TMP/cfg19"; hud19="$cfg19/plugins/claude-hud"
proj19="$TMP/proj19"; mkdir -p "$proj19/.claude"
s19="$proj19/.claude/settings.json"
CLAUDE_CONFIG_DIR="$cfg19" bash "$HELPER" "$s19" "/old/path/himmel" >/dev/null
seed_hud_cache "$hud19"
cp "$hud19/daily-cost.json" "$TMP/history19.json"
CLAUDE_CONFIG_DIR="$cfg19" bash "$HELPER" "$s19" "/new/path/himmel" >/dev/null
[ ! -e "$hud19/transcript-cache" ] || fail "19: a moved clone did not drop the hud cache state"
cmp -s "$TMP/history19.json" "$hud19/daily-cost.json" || fail "19: a moved clone changed the daily-cost history"
echo "ok 19 a moved himmel clone drops the hud cache state"

cfg20="$TMP/cfg20"; hud20="$cfg20/plugins/claude-hud"
proj20="$TMP/proj20"; mkdir -p "$proj20/.claude" "$cfg20/plugins/marketplaces/m1"
s20="$proj20/.claude/settings.json"
printf 'keep me\n' > "$cfg20/plugins/installed_plugins.json"
printf 'keep me\n' > "$cfg20/plugins/marketplaces/m1/plugin.json"
seed_hud_cache "$hud20"
CLAUDE_CONFIG_DIR="$cfg20" bash "$HELPER" "$s20" "$REPO_ROOT" >/dev/null
[ -f "$cfg20/plugins/installed_plugins.json" ] || fail "20: purge deleted a sibling of the hud plugin dir"
[ -f "$cfg20/plugins/marketplaces/m1/plugin.json" ] || fail "20: purge reached into another plugin's dir"
[ ! -e "$hud20/transcript-cache" ] || fail "20: purge did not run for a first-time wire"
echo "ok 20 purge stays inside the hud plugin dir"

cfg21="$TMP/cfg21"; hud21="$cfg21/plugins/claude-hud"
proj21a="$TMP/proj21a"; mkdir -p "$proj21a/.claude"
proj21b="$TMP/proj21b"; mkdir -p "$proj21b/.claude"
CLAUDE_CONFIG_DIR="$cfg21" bash "$HELPER" "$proj21a/.claude/settings.json" "$REPO_ROOT" >/dev/null
seed_hud_cache "$hud21"
CLAUDE_CONFIG_DIR="$cfg21" bash "$HELPER" "$proj21b/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ -f "$hud21/transcript-cache/deadbeef.json" ] \
  || fail "21: wiring a second PROJECT on the same install purged the per-user cache state"
[ -f "$hud21/daily-cost.json" ] || fail "21: second-project wire purged the daily-cost ledger"
echo "ok 21 a second project on the same install preserves the hud cache state"

cfg22="$TMP/cfg22"; hud22="$cfg22/plugins/claude-hud"
proj22="$TMP/proj22"; mkdir -p "$proj22/.claude"
mkdir -p "$hud22"
printf '{"display":{"showPromptCache":true},"customLineCommand":"/old/clone/x.sh"}\n' > "$cfg22/claude-hud.json"
seed_hud_cache "$hud22"
CLAUDE_CONFIG_DIR="$cfg22" bash "$HELPER" "$proj22/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ ! -e "$hud22/transcript-cache" ] \
  || fail "22: a config from an OLD clone did not trigger the purge on a fresh project settings file"
echo "ok 22 an old clone's hud config still purges on a fresh project wire"

rm_bin23="$TMP/rm23-bin"; mkdir -p "$rm_bin23"
real_rm23="$(command -v rm)"
cfg23="$TMP/cfg23"; hud23="$cfg23/plugins/claude-hud"
proj23="$TMP/proj23"; mkdir -p "$proj23/.claude"
s23="$proj23/.claude/settings.json"
old23='node "/old/himmel/marketplace/plugins/claude-hud/dist/index.js"'
printf '{"statusLine":{"type":"command","command":%s}}\n' "\"$(printf '%s' "$old23" | sed 's/"/\\"/g')\"" > "$s23"
mkdir -p "$hud23"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg23/claude-hud.json"
seed_hud_cache "$hud23"

rm_marker23="$TMP/rm23-was-called"
cat > "$rm_bin23/rm" <<EOF
#!/usr/bin/env bash
# Refuse exactly the seeded cache entries; everything else (the staged config,
# the settings temp file) goes to the real rm.
for _a in "\$@"; do
  case "\$_a" in
    "$hud23/transcript-cache"|"$hud23/context-cache"|"$hud23/config-cache"|\\
    "$hud23/cache-economics-all.json")
      : > "$rm_marker23"
      exit 1 ;;
  esac
done
exec "$real_rm23" "\$@"
EOF
chmod +x "$rm_bin23/rm"

rc23=0
PATH="$rm_bin23:$PATH" CLAUDE_CONFIG_DIR="$cfg23" bash "$HELPER" "$s23" "$REPO_ROOT" >/dev/null 2>&1 || rc23=$?
[ "$rc23" -ne 0 ] || fail "23: a failed purge must fail the wire, not report success"
[ -e "$rm_marker23" ] \
  || fail "23: precondition — the purge was never reached; this case proves nothing about a failed purge"
[ -z "$(find "$cfg23" -maxdepth 1 -name ".settings-write.*")" ] \
  || fail "23: the staged config was left behind after the failed purge"
[ -z "$(find "$proj23/.claude" -name '.settings-write.*')" ] || fail "23: a staged settings file was left behind"
[ "$(jq -r .statusLine.command "$s23")" = "$old23" ] \
  || fail "23: the settings file was published despite the failed purge — the retry will see no change"
[ "$(jq -r .display.showPromptCache "$cfg23/claude-hud.json")" = "false" ] \
  || fail "23: the hud config was published despite the failed purge"
[ -e "$hud23/transcript-cache" ] || fail "23: the seeded cache dir should have survived the failed purge"
[ -e "$hud23/daily-cost.json" ] || fail "23: the seeded ledger should have survived the failed purge"

CLAUDE_CONFIG_DIR="$cfg23" bash "$HELPER" "$s23" "$REPO_ROOT" >/dev/null
[ ! -e "$hud23/transcript-cache" ] || fail "23: the retry did not purge — the failure was not repeatable"
[ "$(jq -r .statusLine.command "$s23")" != "$old23" ] || fail "23: the retry did not wire"
echo "ok 23 a failed purge aborts the wire and the retry still purges"

cfg24="$TMP/cfg24"; hud24="$cfg24/plugins/claude-hud"
proj24="$TMP/proj24"; mkdir -p "$proj24/.claude"
s24="$proj24/.claude/settings.json"
mkdir -p "$hud24"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg24/claude-hud.json"
seed_hud_cache "$hud24"
(
  shopt -s dotglob
  # shellcheck disable=SC1090  # the helper under test, resolved at runtime
  . "$HELPER"
  # shellcheck disable=SC2030,SC2031  # deliberately subshell-local: the sourced
  export CLAUDE_CONFIG_DIR="$cfg24"
  wire_statusline "$s24" "$REPO_ROOT"
) >/dev/null || fail "24: sourced wire_statusline failed under dotglob"
[ -f "$cfg24/claude-hud.json" ] || fail "24: the staged config was purged under dotglob — nothing published"
[ "$(jq -r .display.customLineCommand "$cfg24/claude-hud.json")" = "bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\"" ] \
  || fail "24: the published config under dotglob is not this clone's"
[ ! -e "$hud24/transcript-cache" ] || fail "24: the purge itself did not run under dotglob"
echo "ok 24 the purge skips the staged config even with dotglob set"

cfg25="$TMP/cfg25"; hud25="$cfg25/plugins/claude-hud"
proj25="$TMP/proj25"; mkdir -p "$proj25/.claude"
mkdir -p "$hud25"
printf '{"display":{"showPromptCache":"STALE-STAGED"}}\n' > "$cfg25/claude-hud.json.tmp"
CLAUDE_CONFIG_DIR="$cfg25" bash "$HELPER" "$proj25/.claude/settings.json" "/synthetic/himmel" >/dev/null
[ ! -e "$cfg25/claude-hud.json" ] \
  || fail "25: a source-absent wire published a temp file a previous call left behind"
[ "$(jq -r .statusLine.type "$proj25/.claude/settings.json")" = "command" ] \
  || fail "25: the source-absent wire should still do its statusLine/env half"
echo "ok 25 a source-absent wire never publishes a leftover staged config"

cfg26="$TMP/cfg26"; hud26="$cfg26/plugins/claude-hud"
proj26="$TMP/proj26"; mkdir -p "$proj26/.claude"
s26="$proj26/.claude/settings.json"
old26='node "/old/himmel/marketplace/plugins/claude-hud/dist/index.js"'
printf '{"env":"invalid","statusLine":{"type":"command","command":%s}}\n' "\"$(printf '%s' "$old26" | sed 's/"/\\"/g')\"" > "$s26"
mkdir -p "$hud26"
seed_hud_cache "$hud26"
rc26=0
CLAUDE_CONFIG_DIR="$cfg26" bash "$HELPER" "$s26" "$REPO_ROOT" >/dev/null 2>&1 || rc26=$?
[ "$rc26" -ne 0 ] || fail "26: an untransformable settings file must fail the wire"
[ -f "$hud26/transcript-cache/deadbeef.json" ] \
  || fail "26: live cache state was purged for a wire that could never publish"
[ "$(jq -r .statusLine.command "$s26")" = "$old26" ] || fail "26: the settings file was modified"
[ -z "$(find "$cfg26" -maxdepth 1 -name ".settings-write.*")" ] || fail "26: the staged config was left behind"
echo "ok 26 an untransformable settings file aborts before the purge"

mv_bin27="$TMP/mv27-bin"; mkdir -p "$mv_bin27"
real_mv27="$(command -v mv)"
cfg27="$TMP/cfg27"; hud27="$cfg27/plugins/claude-hud"
proj27="$TMP/proj27"; mkdir -p "$proj27/.claude"
s27="$proj27/.claude/settings.json"
old27='node "/old/himmel/marketplace/plugins/claude-hud/dist/index.js"'
printf '{"statusLine":{"type":"command","command":%s}}\n' "\"$(printf '%s' "$old27" | sed 's/"/\\"/g')\"" > "$s27"
mkdir -p "$hud27"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg27/claude-hud.json"
seed_hud_cache "$hud27"

cat > "$mv_bin27/mv" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *" $s27") exit 1 ;;
esac
exec "$real_mv27" "\$@"
EOF
chmod +x "$mv_bin27/mv"

rc27=0
PATH="$mv_bin27:$PATH" CLAUDE_CONFIG_DIR="$cfg27" bash "$HELPER" "$s27" "$REPO_ROOT" >/dev/null 2>&1 || rc27=$?
[ "$rc27" -ne 0 ] || fail "27: a failed settings publish must fail the wire"
[ "$(jq -r .statusLine.command "$s27")" = "$old27" ] \
  || fail "27: precondition — the settings publish is what failed, so the OLD command must still be wired"
[ -z "$(find "$proj27/.claude" -name '.settings-write.*')" ] || fail "27: a staged settings file was left behind"
[ "$(jq -r .display.timeFormat "$cfg27/claude-hud.json")" = "absolute" ] \
  || fail "27: the config publish ran first, so it should have landed"
[ ! -e "$hud27/transcript-cache" ] || fail "27: the purge runs before either publish and should have happened"

CLAUDE_CONFIG_DIR="$cfg27" bash "$HELPER" "$s27" "$REPO_ROOT" >/dev/null
[ "$(jq -r .statusLine.command "$s27")" != "$old27" ] || fail "27: the retry did not wire"
echo "ok 27 a failed settings publish leaves the OLD command wired and the retry completes"

cfg28="$TMP/cfg28"; hud28="$cfg28/plugins/claude-hud"
proj28="$TMP/proj28"; mkdir -p "$proj28/.claude"
s28="$proj28/.claude/settings.json"
mkdir -p "$hud28"
(
  shopt -s failglob
  # shellcheck disable=SC1090  # the helper under test, resolved at runtime
  . "$HELPER"
  # shellcheck disable=SC2030,SC2031  # deliberately subshell-local: the sourced
  export CLAUDE_CONFIG_DIR="$cfg28"
  wire_statusline "$s28" "$REPO_ROOT"
) >/dev/null || fail "28: sourced wire_statusline failed under failglob"

[ -f "$cfg28/claude-hud.json" ] || fail "28: the config was not published under failglob"
[ "$(jq -r .statusLine.type "$s28")" = "command" ] || fail "28: the statusLine was not wired under failglob"
echo "ok 28 the purge survives a caller's failglob on an otherwise-empty hud dir"

cfg29="$TMP/cfg29"; hud29="$cfg29/plugins/claude-hud"
proj29="$TMP/proj29"; mkdir -p "$proj29/.claude" "$hud29"
s29="$proj29/.claude/settings.json"
printf '{"display":{"customLineCommand":"HIMMEL_RETIRED_KNOB=off bash \\"/old/himmel/scripts/statusline/hud-custom-lines.sh\\""}}\n' > "$cfg29/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg29" bash "$HELPER" "$s29" "$REPO_ROOT" >/dev/null
expected29="bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\""
[ "$(jq -r .display.customLineCommand "$cfg29/claude-hud.json")" = "$expected29" ] \
  || fail "29: an older install's env prefix was carried forward across a rewire"
echo "ok 29 an older env prefix is dropped across a rewire"

cfg30="$TMP/cfg30"; hud30="$cfg30/plugins/claude-hud"
proj30="$TMP/proj30"; mkdir -p "$proj30/.claude" "$hud30"
s30="$proj30/.claude/settings.json"
printf '{"display":{"customLineCommand":"bash \\"/old/himmel/scripts/statusline/hud-custom-lines.sh\\""}}\n' > "$cfg30/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg30" bash "$HELPER" "$s30" "$REPO_ROOT" >/dev/null
expected30="bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\""
[ "$(jq -r .display.customLineCommand "$cfg30/claude-hud.json")" = "$expected30" ] \
  || fail "30: no-prefix rewire should yield the bare template command"
echo "ok 30 no prefix on the previous config leaves the bare template command"

cfg31="$TMP/cfg31"; hud31="$cfg31/plugins/claude-hud"
proj31="$TMP/proj31"; mkdir -p "$proj31/.claude" "$hud31"
s31="$proj31/.claude/settings.json"
printf '{"display":{"customLineCommand":"FOO=1 bash \\"/old/himmel/scripts/statusline/hud-custom-lines.sh\\""}}\n' > "$cfg31/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg31" bash "$HELPER" "$s31" "$REPO_ROOT" >/dev/null
expected31="bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\""
[ "$(jq -r .display.customLineCommand "$cfg31/claude-hud.json")" = 'FOO=1 bash "/old/himmel/scripts/statusline/hud-custom-lines.sh"' ] \
  || fail "31: a line with a prefix of the user's own was replaced"
echo "ok 31a a line with a prefix of the user's own stays"

cfg31b="$TMP/cfg31b"; hud31b="$cfg31b/plugins/claude-hud"
proj31b="$TMP/proj31b"; mkdir -p "$proj31b/.claude" "$hud31b"
s31b="$proj31b/.claude/settings.json"
# shellcheck disable=SC2016  # literal $(x) fixture text, not meant to expand
printf '{"display":{"customLineCommand":"HIMMEL_RETIRED_KNOB=$(x) bash \\"/old/himmel/scripts/statusline/hud-custom-lines.sh\\""}}\n' > "$cfg31b/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg31b" bash "$HELPER" "$s31b" "$REPO_ROOT" >/dev/null
[ "$(jq -r .display.customLineCommand "$cfg31b/claude-hud.json")" = "$expected31" ] \
  || fail "31b: a malformed NAME=\$(x) prefix must not be carried"
echo "ok 31b a malformed prefix value is not carried"

cfg32="$TMP/cfg32"; hud32="$cfg32/plugins/claude-hud"
proj32="$TMP/proj32"; mkdir -p "$proj32/.claude"
s32="$proj32/.claude/settings.json"
old32='node "/old/himmel/marketplace/plugins/claude-hud/dist/index.js"'
printf '{"statusLine":{"type":"command","command":%s}}\n' "\"$(printf '%s' "$old32" | sed 's/"/\\"/g')\"" > "$s32"
mkdir -p "$hud32"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg32/claude-hud.json"
seed_hud_cache "$hud32"
chmod 300 "$hud32"
if ls "$hud32" >/dev/null 2>&1; then
  chmod 700 "$hud32"
  echo "ok 32 (skipped: directory permissions do not bind here, uid $(id -u))"
else
  rc32=0
  err32="$(CLAUDE_CONFIG_DIR="$cfg32" bash "$HELPER" "$s32" "$REPO_ROOT" 2>&1 >/dev/null)" || rc32=$?
  chmod 700 "$hud32"
  [ "$rc32" -ne 0 ] || fail "32: an unenumerable hud dir must fail the purge, not report success"
  case "$err32" in
    *"$hud32"*) : ;;
    *) fail "32: the failure must name the unreadable directory (got: $err32)" ;;
  esac
  [ -z "$(find "$cfg32" -maxdepth 1 -name ".settings-write.*")" ] || fail "32: the staged config was left behind after the failed purge"
  [ -z "$(find "$proj32/.claude" -name '.settings-write.*')" ] || fail "32: a staged settings file was left behind"
  [ "$(jq -r .statusLine.command "$s32")" = "$old32" ] \
    || fail "32: the settings file was published despite the failed purge — the retry will see no change"
  [ "$(jq -r .display.showPromptCache "$cfg32/claude-hud.json")" = "false" ] \
    || fail "32: the hud config was published despite the failed purge"
  [ -e "$hud32/transcript-cache" ] || fail "32: the seeded cache dir should still be there"
  CLAUDE_CONFIG_DIR="$cfg32" bash "$HELPER" "$s32" "$REPO_ROOT" >/dev/null
  [ ! -e "$hud32/transcript-cache" ] || fail "32: the retry did not purge once the dir was readable"
  echo "ok 32 an unenumerable hud dir fails the purge and the retry still purges"
fi

hud_rows() { jq -c --arg p "$1" 'select(.kind == "file" and (.path | endswith($p)))' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl"; }
sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
cfg33="$TMP/cfg33"; hud33="$cfg33/plugins/claude-hud"
proj33="$TMP/proj33"; mkdir -p "$proj33/.claude" "$hud33"
s33="$proj33/.claude/settings.json"
printf '{"display":{"customLineCommand":"echo mine","showPromptCache":false}}\n' > "$cfg33/claude-hud.json"
chmod 640 "$cfg33/claude-hud.json"
seed33="$(sha_of "$cfg33/claude-hud.json")"
CLAUDE_CONFIG_DIR="$cfg33" bash "$HELPER" "$s33" "$REPO_ROOT" >/dev/null
row33="$(hud_rows "cfg33/claude-hud.json")"
[ "$(printf '%s\n' "$row33" | grep -c .)" = 1 ] || fail "33: want exactly one hud config file row, got: $row33"
[ "$(printf '%s' "$row33" | jq -r '[.op, .scope, .class, .manifest_row, .pre.state, .pre.sha, .pre.mode] | join(",")')" \
  = "replace,user,code,hud-config,present,$seed33,0640" ] \
  || fail "33: the hud config replace row is wrong: $row33"
bk33="$(printf '%s' "$row33" | jq -r .pre.backup)"
[ "$([ -f "$bk33" ] && sha_of "$bk33")" = "$seed33" ] || fail "33: the backup does not hold the user's prior config bytes ($bk33)"
[ "$(printf '%s' "$row33" | jq -r .post.sha)" = "$(sha_of "$cfg33/claude-hud.json")" ] \
  || fail "33: post.sha does not match the config that was published"
[ "$(jq -c '[.display.customLineCommand, .display.showPromptCache, .display.timeFormat]' "$cfg33/claude-hud.json")" = '["echo mine",false,"absolute"]' ] \
  || fail "33: the user's own values are gone, or a missing key was not added"
echo "ok 33 the user's hud values stay, missing keys are added, and the prior bytes are backed up"

wire_case() {
  local name="$1"
  c33="$TMP/$name"; mkdir -p "$c33/plugins/claude-hud" "$c33/p"
  [ "$2" = - ] || printf '%s\n' "$2" > "$c33/claude-hud.json"
  [ "$3" = - ] || printf '%s\n' "$3" > "$c33/plugins/claude-hud/config.json"
  err33="$(CLAUDE_CONFIG_DIR="$c33" bash "$HELPER" "$c33/p/settings.json" "$REPO_ROOT" 2>&1 >/dev/null)" || fail "$name: wire failed: $err33"
}
ours33="bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\""
moved33='"customLineCommand":"bash \"/old/himmel/scripts/statusline/hud-custom-lines.sh\""'

full33="$(sed "s#<himmel-path>#$REPO_ROOT#g" "$REPO_ROOT/marketplace/plugins/claude-hud/config/himmel-config.json" \
  | jq -c '.display.showPromptCache = null | .display.timeFormat = "" | .display.sevenDayThreshold = 50 | .mine = [1]')"
wire_case 33b "$full33" -
[ "$(cat "$c33/claude-hud.json")" = "$full33" ] || fail "33b: a config that lacks nothing was rewritten: $(cat "$c33/claude-hud.json")"
wire_case 33c '{"display":null,"mine":1}' -
[ "$(jq -c . "$c33/claude-hud.json")" = '{"display":null,"mine":1}' ] || fail "33c: a switched-off section was filled"
wire_case 33d "{\"display\":{$moved33,\"timeFormat\":\"relative\"}}" -
[ "$(jq -r '.display | .customLineCommand + "|" + .timeFormat' "$c33/claude-hud.json")" = "$ours33|relative" ] \
  || fail "33d: after a moved clone want the new path and the user's value: $(cat "$c33/claude-hud.json")"
big33="{\"display\":{\"timeFormat\":\"relative\"},\"pad\":\"$(printf '%070000d' 0)\"}"
for bad33 in '{not json' '' "$big33"; do
  wire_case 33e "$bad33" -
  [ "$(cat "$c33/claude-hud.json")" = "$bad33" ] || fail "33e: a config that cannot be read as settings was overwritten"
  case "$err33" in *"$c33/claude-hud.json cannot be read as settings"*) ;; *) fail "33e: no message names the file: $err33" ;; esac
  [ "$(jq -r .statusLine.type "$c33/p/settings.json")" = command ] || fail "33e: the statusLine was not wired"
done
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$c33/claude-hud.json"; rm "$c33/p/settings.json"
  CLAUDE_CONFIG_DIR="$c33" bash "$HELPER" "$c33/p/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "33e: a config without read permission stopped the wiring"
  chmod 600 "$c33/claude-hud.json"
  [ "$(cat "$c33/claude-hud.json")" = "$bad33" ] || fail "33e: a config without read permission was overwritten"
fi
for odd33 in nul nan; do
  c33="$TMP/33e-$odd33"; mkdir -p "$c33/plugins/claude-hud" "$c33/p"
  if [ "$odd33" = nul ]; then printf '{"display":{"customLineCommand":"echo \000"}}' > "$c33/claude-hud.json"; else printf '{"a":nan}' > "$c33/claude-hud.json"; fi
  cp "$c33/claude-hud.json" "$c33/before"
  CLAUDE_CONFIG_DIR="$c33" bash "$HELPER" "$c33/p/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "33e: a file the status line refuses stopped the wiring ($odd33)"
  cmp -s "$c33/before" "$c33/claude-hud.json" || fail "33e: a file the status line refuses was written as a good one ($odd33)"
done
for size33 in 40000 65400; do
  own33="{\"display\":{\"timeFormat\":\"relative\"},\"pad\":\"$(printf "%0${size33}d" 0)\"}"
  wire_case "33e-$size33-new" "$own33" -
  [ "$(jq -r .display.timeFormat "$c33/claude-hud.json")" = relative ] || fail "33e: a value of a large config is gone ($size33)"
  [ "$(wc -c < "$c33/claude-hud.json")" -le 65536 ] || fail "33e: the config grew past what the status line reads ($size33)"
  [ "$size33" = 40000 ] || [ "$(cat "$c33/claude-hud.json")" = "$own33" ] || fail "33e: a config without room for more was changed"
  [ "$size33" != 40000 ] || jq -e '.display.customLineCommand' "$c33/claude-hud.json" >/dev/null || fail "33e: a config of 40 KB got no missing key"
  wire_case "33e-$size33-old" - "$own33"
  jq -e '.display | has("customLineCommand") and (has("timeFormat") | not)' "$c33/claude-hud.json" >/dev/null || fail "33e: a value of a large older config is hidden by a default ($size33)"
  [ "$(cat "$c33/plugins/claude-hud/config.json")" = "$own33" ] || fail "33e: a large older config was changed ($size33)"
done
deep33="{\"display\":{\"timeFormat\":\"relative\"},\"pad\":$(printf '%0100d' 0 | sed 's/0/[/g')$(printf '%0100d' 0 | sed 's/0/]/g')"
deep33="$deep33$(for i in $(seq 9); do printf ',"pad%s":%s%s' "$i" "$(printf '%0100d' 0 | sed 's/0/[/g')" "$(printf '%0100d' 0 | sed 's/0/]/g')"; done)}"
wire_case 33e-deep "$deep33" -
jq -e '.display.timeFormat == "relative" and (.display | has("customLineCommand")) and has("pad9")' "$c33/claude-hud.json" >/dev/null || fail "33e: a nested config got no missing key, or lost a value"
[ "$(wc -c < "$c33/claude-hud.json")" -le 65536 ] || fail "33e: a nested config grew past what the status line reads"
if [ "$(id -u)" != 0 ]; then
  c33="$TMP/33e-perm"; mkdir -p "$c33/plugins/claude-hud" "$c33/p"
  printf '{"mine":1}' > "$c33/plugins/claude-hud/config.json"; chmod 000 "$c33/plugins/claude-hud/config.json"
  err33="$(CLAUDE_CONFIG_DIR="$c33" bash "$HELPER" "$c33/p/settings.json" "$REPO_ROOT" 2>&1 >/dev/null)" || fail "33e: an older config without read permission stopped the wiring"
  case "$err33" in *"plugins/claude-hud/config.json cannot be read as settings"*) ;; *) fail "33e: no message names the older file: $err33" ;; esac
  chmod 600 "$c33/plugins/claude-hud/config.json"
  [ "$(cat "$c33/plugins/claude-hud/config.json")" = '{"mine":1}' ] || fail "33e: an older config without read permission was changed"
fi
echo "ok 33b-33e own values, a switched-off section and an unreadable file stay; only himmel's own line is renewed"

legacy33="$TMP/33f/plugins/claude-hud/config.json"
wire_case 33f - '{"display":{"timeFormat":"relative","customLineCommand":"echo mine"}}'
[ "$(jq -c '.display | [has("timeFormat"), has("customLineCommand"), .contextValue]' "$c33/claude-hud.json")" = '[false,false,"both"]' ] \
  || fail "33f: the new file hides values of the user's config.json: $(cat "$c33/claude-hud.json")"
[ "$(jq -r .display.timeFormat "$legacy33")" = relative ] || fail "33f: the user's config.json changed"
for upper33 in - '{"display":{"showPromptCache":false}}'; do
  old33="{\"lineLayout\":\"compact\",\"display\":{$moved33,\"timeFormat\":\"relative\"}}"
  wire_case 33g "$upper33" "$old33"
  [ "$(cat "$c33/plugins/claude-hud/config.json")" = "$old33" ] || fail "33g: an older file with a value of the user was removed or changed"
  [ "$(jq -r '.display | .customLineCommand + "|" + (has("timeFormat") | tostring)' "$c33/claude-hud.json")" = "$ours33|false" ] \
    || fail "33g: want himmel's new path above it and the user's value not hidden: $(cat "$c33/claude-hud.json")"
  rm "$c33/claude-hud.json"
done
wire_case 33h - "{\"display\":{$moved33,\"timeFormat\":\"absolute\"}}"
[ ! -e "$c33/plugins/claude-hud/config.json" ] || fail "33h: an older file with only himmel's values was not removed"
[ "$(jq -r .display.timeFormat "$c33/claude-hud.json")" = absolute ] || fail "33h: a value of the removed file is missing in the new one"
wire_case 33i - "{\"mine\":1}{\"display\":{$moved33}}"
[ -e "$c33/plugins/claude-hud/config.json" ] || fail "33i: an older file that is not one JSON object was removed"
echo "ok 33f-33i the older config.json goes only when nothing of the user is in it"

cfg34="$TMP/cfg34"
proj34="$TMP/proj34"; mkdir -p "$proj34/.claude"
CLAUDE_CONFIG_DIR="$cfg34" bash "$HELPER" "$proj34/.claude/settings.json" "$REPO_ROOT" >/dev/null
row34="$(hud_rows "cfg34/claude-hud.json")"
[ "$(printf '%s' "$row34" | jq -r '[.op, .pre.state, .post.sha] | join(",")')" = "create,absent,$(sha_of "$cfg34/claude-hud.json")" ] \
  || fail "34: a first drop must record create/absent: $row34"
CLAUDE_CONFIG_DIR="$cfg34" bash "$HELPER" "$proj34/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ "$(hud_rows "cfg34/claude-hud.json" | tail -n 1 | jq -r '[.op, .pre.sha == .post.sha, .pre.backup] | map(tostring) | join(",")')" = "noop,true,null" ] \
  || fail "35: an unchanged hud config must record noop with pre.sha == post.sha and no backup"
echo "ok 34-35 a first hud config drop records create/absent and an unchanged re-wire records noop"

mode35b="$(stat -c %a "$cfg34/claude-hud.json" 2>/dev/null || stat -f %Lp "$cfg34/claude-hud.json")"
if [ "$mode35b" = 640 ]; then want35b=600; else want35b=640; fi
chmod "$want35b" "$cfg34/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg34" bash "$HELPER" "$proj34/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ "$(stat -c %a "$cfg34/claude-hud.json" 2>/dev/null || stat -f %Lp "$cfg34/claude-hud.json")" = "$want35b" ] \
  || fail "35b: a re-wire must keep the hud config's mode"
[ "$(hud_rows "cfg34/claude-hud.json" | tail -n 1 | jq -r .op)" = "noop" ] \
  || fail "35b: a re-wire that changes nothing must record noop: $(hud_rows "cfg34/claude-hud.json" | tail -n 1)"
echo "ok 35b a re-wire keeps the hud config's own mode and records noop"

cfg36="$TMP/cfg36"; hud36="$cfg36/plugins/claude-hud"
proj36="$TMP/proj36"; mkdir -p "$proj36/.claude" "$hud36"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg36/claude-hud.json"
seed_hud_cache "$hud36"
CLAUDE_CONFIG_DIR="$cfg36" bash "$HELPER" "$proj36/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ ! -e "$hud36/transcript-cache" ] || fail "36: precondition — the purge did not run"
tree36="$(jq -c --arg p "cfg36/plugins/claude-hud" 'select(.kind == "tree" and (.path | endswith($p)))' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl")"
[ "$(printf '%s\n' "$tree36" | grep -c .)" = 1 ] || fail "36: want exactly one purge tree row, got: $tree36"
[ "$(printf '%s' "$tree36" | jq -r '[.scope, .class, .manifest_row] | join(",")')" = "user,state,hud-config" ] \
  || fail "36: the purge tree row is wrong: $tree36"
CLAUDE_CONFIG_DIR="$cfg36" bash "$HELPER" "$proj36/.claude/settings.json" "$REPO_ROOT" >/dev/null
[ "$(jq -c --arg p "cfg36/plugins/claude-hud" 'select(.kind == "tree" and (.path | endswith($p)))' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" | grep -c .)" = 1 ] \
  || fail "36: a re-wire that purged nothing must not record another tree row"
echo "ok 36 a cache purge records one tree row class state and a no-purge wire records none"

mk_bin37="$TMP/mktemp37-bin"; mkdir -p "$mk_bin37"
printf '#!/usr/bin/env bash\ncase "$*" in */.settings-write.*) exec "%s" "$@" ;; esac\nexit 1\n' "$(command -v mktemp)" > "$mk_bin37/mktemp"; chmod +x "$mk_bin37/mktemp"
cfg37="$TMP/cfg37"; hud37="$cfg37/plugins/claude-hud"
proj37="$TMP/proj37"; mkdir -p "$proj37/.claude" "$hud37"
printf '{"display":{"showPromptCache":false}}\n' > "$cfg37/claude-hud.json"
seed_hud_cache "$hud37"
rc37=0
err37="$(PATH="$mk_bin37:$PATH" CLAUDE_CONFIG_DIR="$cfg37" bash "$HELPER" "$proj37/.claude/settings.json" "$REPO_ROOT" 2>&1 >/dev/null)" || rc37=$?
[ "$rc37" -eq 0 ] || fail "37: a mktemp failure must not fail the wire (rc=$rc37): $err37"
[ ! -e "$hud37/transcript-cache" ] || fail "37: the purge must still run when mktemp fails"
case "$err37" in
  *"wire-statusline: warning: provenance record skipped"*) ;;
  *) fail "37: no warning when the purge recording was skipped for a failed mktemp: $err37" ;;
esac
[ "$(jq -c --arg p "cfg37/plugins/claude-hud" 'select(.kind == "tree" and (.path | endswith($p)))' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" | grep -c .)" = 0 ] \
  || fail "37: no purge tree row can be recorded without a listing file"
echo "ok 37 a failed mktemp warns that the purge recording was skipped and still purges"

h38="$TMP/h38"; s38="$TMP/s38.json"
mkdir -p "$h38/marketplace/plugins/claude-hud/dist"
printf 'process.stdout.write("HUD-OK")\n' > "$h38/marketplace/plugins/claude-hud/dist/index.js"
CLAUDE_CONFIG_DIR="$TMP/cfg38" bash "$HELPER" "$s38" "$h38" >/dev/null || fail "38: wire failed"
cmd38="$(jq -r .statusLine.command "$s38")"
[ "$cmd38" = "$(guarded_cmd "$h38")" ] || fail "38: not the guarded command: $cmd38"
if command -v node >/dev/null 2>&1; then
  out38="$(sh -c "$cmd38" </dev/null 2>&1)" || fail "38: present renderer failed: $out38"
  [ "$out38" = "HUD-OK" ] || fail "38: present renderer did not render (got: $out38)"
else
  echo "skip 38 present-renderer half: node not on PATH"
fi
rm -rf "$h38"
rc38=0; out38="$(sh -c "$cmd38" </dev/null 2>&1)" || rc38=$?
[ "$rc38" -eq 0 ] || fail "38: a missing clone must not fail the statusLine (rc=$rc38)"
[ -z "$out38" ] || fail "38: a missing clone must render nothing (got: $out38)"
echo "ok 38 guarded statusLine renders when present and is silent when the clone is gone"

# shellcheck source=unwire-statusline.sh
. "$HERE/unwire-statusline.sh"
for form in bare guarded; do
  s39="$TMP/s39-$form.json"
  if [ "$form" = bare ]; then c39='node "/old/himmel/marketplace/plugins/claude-hud/dist/index.js"'
  else c39="$(guarded_cmd /old/himmel)"; fi
  jq -n --arg c "$c39" '{statusLine:{type:"command",command:$c},theme:"dark"}' > "$s39"
  unwire_statusline "$s39" >/dev/null || fail "39: unwire failed ($form)"
  [ "$(jq -c 'has("statusLine")' "$s39")" = false ] || fail "39: $form form not removed"
  [ "$(jq -r .theme "$s39")" = dark ] || fail "39: sibling key lost ($form)"
done
s39u="$TMP/s39-user.json"
printf '{"statusLine":{"type":"command","command":"[ -f ~/mine.js ] && exec node ~/mine.js || true"}}' > "$s39u"
unwire_statusline "$s39u" >/dev/null || fail "39: unwire failed (user)"
[ "$(jq -r .statusLine.command "$s39u")" = '[ -f ~/mine.js ] && exec node ~/mine.js || true' ] || fail "39: a user's own statusLine was touched"
echo "ok 39 unwire removes the bare and guarded forms, keeps a user statusLine"

cfg40="$TMP/cfg40"; hud40="$cfg40/plugins/claude-hud"
proj40="$TMP/proj40"; mkdir -p "$proj40/.claude" "$hud40"
s40="$proj40/.claude/settings.json"
printf '{"display":{"customLineCommand":"HIMMEL_RETIRED_KNOB=off bash \\"/old/himmel/scripts/statusline/hud-custom-lines.sh\\""}}\n' > "$hud40/config.json"
[ ! -f "$cfg40/claude-hud.json" ] || fail "40 precondition: new-path config must not pre-exist"
CLAUDE_CONFIG_DIR="$cfg40" bash "$HELPER" "$s40" "$REPO_ROOT" >/dev/null
[ -f "$cfg40/claude-hud.json" ] || fail "40: migration did not publish the new-path config"
newcmd40="$(jq -r .display.customLineCommand "$cfg40/claude-hud.json")"
[ "$newcmd40" = "bash \"$REPO_ROOT/scripts/statusline/hud-custom-lines.sh\"" ] \
  || fail "40: the legacy-only config's env prefix was carried forward (got: $newcmd40)"
[ ! -f "$hud40/config.json" ] || fail "40: himmel-owned legacy config was not removed after migration"
echo "ok 40 a legacy-only starting config migrates to the new path without its env prefix and the legacy file is removed"

(
  # shellcheck source=unwire-hud-config.sh
  . "$HERE/unwire-hud-config.sh"
  match41() { jq -n --arg c "$1" '{display:{customLineCommand:$c}}' | jq -e --arg re "$_UNWIRE_HUD_PAT" '.display.customLineCommand | test($re)' >/dev/null 2>&1; }
  hud41='/x/scripts/statusline/hud-custom-lines.sh'
  for ok in "bash \"$hud41\"" "HIMMEL_RETIRED_KNOB=off bash \"$hud41\"" "A1_B=x bash \"$hud41\""; do
    match41 "$ok" || fail "41: himmel's own command was not matched: $ok"
  done
  # shellcheck disable=SC2016  # literal $(x) fixture text, not meant to expand
  for no in 'bash "/x/scripts/other.sh"' 'FOO=1 bash "/x/scripts/other.sh"' "echo bash \"$hud41\"" \
            "FOO=\$(x) bash \"$hud41\"" "foo=1 bash \"$hud41\"" "FOO=1 BAR=2 bash \"$hud41\"" \
            "bash \"$hud41\" && rm -rf /x" "FOO=1 sh \"$hud41\""; do
    if match41 "$no"; then fail "41: a non-himmel command was matched: $no"; fi
  done
) || exit 1
cfg41="$TMP/cfg41.json"
printf '{"display":{"customLineCommand":"FOO=1 bash \\"/x/scripts/other.sh\\""}}\n' > "$cfg41"
( . "$HERE/unwire-hud-config.sh"; unwire_hud_config "$cfg41" >/dev/null ) || fail "41: unwire errored on a non-himmel config"
[ -f "$cfg41" ] || fail "41: unwire removed a non-himmel hud config"
echo "ok 41 the shape check matches only himmel's hud command (bare or one NAME=alnum prefix)"


mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
cfg42="$TMP/cfg42"; proj42="$TMP/proj42/.claude"; mkdir -p "$cfg42" "$proj42"
printf '{"model":"x"}\n' > "$proj42/mode.json"; chmod 640 "$proj42/mode.json"
printf 'keep' > "$TMP/victim42"; ln -s "$TMP/victim42" "$proj42/mode.json.statusline.tmp"
CLAUDE_CONFIG_DIR="$cfg42" bash "$HELPER" "$proj42/mode.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "42: the wire failed on a plain settings file"
[ "$(cat "$TMP/victim42")" = "keep" ] || fail "42: a link at the old temp name was written through"
[ "$(mode_of "$proj42/mode.json")" = "640" ] || fail "42: the settings file lost its mode, got $(mode_of "$proj42/mode.json")"
[ "$(jq -r '.model + ":" + .statusLine.type' "$proj42/mode.json")" = "x:command" ] || fail "42: the wire did not take effect"
echo "ok 42 the settings file keeps its mode and a link at the old temp name is not written through"

printf '{"model":"z"}\n' > "$proj42/real.json"; ln -s "$proj42/real.json" "$proj42/link.json"
rc43=0
err43="$(CLAUDE_CONFIG_DIR="$cfg42" bash "$HELPER" "$proj42/link.json" "$REPO_ROOT" 2>&1 >/dev/null)" || rc43=$?
[ "$rc43" -ne 0 ] || fail "43: a linked settings file was written"
[ -L "$proj42/link.json" ] || fail "43: the link was replaced"
[ "$(jq -c . "$proj42/real.json")" = '{"model":"z"}' ] || fail "43: the link's target was written"
case "$err43" in *"link to $proj42/real.json"*) : ;; *) fail "43: the message does not name the target (got: $err43)" ;; esac
echo "ok 43 a linked settings file is refused and its target is named"

cfg44="$TMP/cfg44"; ro44="$TMP/ro44"; mkdir -p "$cfg44" "$ro44"
printf '{"model":"x"}\n' > "$ro44/settings.json"; chmod 500 "$ro44"
if [ ! -w "$ro44" ]; then
  rc44=0
  CLAUDE_CONFIG_DIR="$cfg44" bash "$HELPER" "$ro44/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || rc44=$?
  chmod 700 "$ro44"
  [ "$rc44" -ne 0 ] || fail "44: the wire succeeded on a settings folder that is not writable"
  [ ! -e "$cfg44/claude-hud.json" ] || fail "44: the hud config was published before the refusal"
  echo "ok 44 a settings folder that is not writable is refused before anything changes"
else
  chmod 700 "$ro44"
  echo "skip 44: this user writes into any folder"
fi

cfg45="$TMP/cfg45"; hud45="$cfg45/plugins/claude-hud"
proj45="$TMP/proj45"; mkdir -p "$proj45/.claude" "$TMP/bin45"
s45="$proj45/.claude/settings.json"
echo '{"statusLine":{"type":"command","command":"node old.js"}}' > "$s45"
cp "$s45" "$TMP/settings45.json"
seed_hud_cache "$hud45"
printf '{"old":true}\n' > "$cfg45/claude-hud.json"
printf '#!/usr/bin/env bash\ncase "$*" in */.claude/.settings-write.*) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v mktemp)" > "$TMP/bin45/mktemp"
chmod +x "$TMP/bin45/mktemp"
if PATH="$TMP/bin45:$PATH" CLAUDE_CONFIG_DIR="$cfg45" bash "$HELPER" "$s45" "$REPO_ROOT" >/dev/null 2>&1; then
  fail "45: a settings file that could not be staged reported success"
fi
cmp -s "$TMP/settings45.json" "$s45" || fail "45: the settings file changed"
[ "$(cat "$cfg45/claude-hud.json")" = '{"old":true}' ] || fail "45: the hud config changed although the settings could not be staged"
[ -f "$hud45/transcript-cache/deadbeef.json" ] || fail "45: the hud cache was purged although the settings could not be staged"
echo "ok 45 a failed staging leaves the settings, the hud config and the cache as they were"

cfg46="$TMP/cfg46"; proj46="$TMP/proj46/.claude"; mkdir -p "$cfg46" "$proj46"
printf 'keep' > "$TMP/victim46"; ln -s "$TMP/victim46" "$cfg46/claude-hud.json.tmp"
printf '{"old":true}\n' > "$cfg46/claude-hud.json"; chmod 640 "$cfg46/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg46" bash "$HELPER" "$proj46/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "46: the wire failed"
[ "$(cat "$TMP/victim46")" = "keep" ] || fail "46: the hud config was not written in one step"
[ ! -L "$cfg46/claude-hud.json" ] || fail "46: the hud config became a link"
[ "$(mode_of "$cfg46/claude-hud.json")" = "640" ] || fail "46: the hud config lost its mode, got $(mode_of "$cfg46/claude-hud.json")"
jq -e '.old and (.display.customLineCommand | type == "string")' "$cfg46/claude-hud.json" >/dev/null || fail "46: the hud config was not published, or a value of the user is gone"
echo "ok 46 the hud config is written in one step"

cfg47="$TMP/cfg47"; proj47="$TMP/proj47/.claude"; mkdir -p "$cfg47" "$proj47"
printf '{broken\n' > "$cfg47/claude-hud.json"
CLAUDE_CONFIG_DIR="$cfg47" bash "$HELPER" "$proj47/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "47: a broken hud config stopped the wire"
[ "$(cat "$cfg47/claude-hud.json")" = '{broken' ] || fail "47: the broken hud config was changed"
printf '{"mine":true}\n' > "$TMP/victim47"; rm -f "$cfg47/claude-hud.json"; ln -s "$TMP/victim47" "$cfg47/claude-hud.json"
err47="$(CLAUDE_CONFIG_DIR="$cfg47" bash "$HELPER" "$proj47/settings.json" "$REPO_ROOT" 2>&1 >/dev/null)" || fail "47: a linked hud config stopped the wire"
case "$err47" in *"$cfg47/claude-hud.json cannot be read as settings"*) ;; *) fail "47: no message names the linked hud config: $err47" ;; esac
[ -L "$cfg47/claude-hud.json" ] || fail "47: the linked hud config became a file, so the status line would start to read it"
[ "$(cat "$TMP/victim47")" = '{"mine":true}' ] || fail "47: the link's target was written"
rm "$cfg47/claude-hud.json"; mkdir -p "$cfg47/plugins/claude-hud"; ln -s "$TMP/victim47" "$cfg47/plugins/claude-hud/config.json"
CLAUDE_CONFIG_DIR="$cfg47" bash "$HELPER" "$proj47/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "47: a linked older hud config stopped the wire"
jq -e 'has("mine") | not' "$cfg47/claude-hud.json" >/dev/null || fail "47: a value behind the older link came into force"
mkdir "$TMP/bin47"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$TMP/reads47" "$(command -v cat)" > "$TMP/bin47/cat"
chmod +x "$TMP/bin47/cat"
for linked47 in "$cfg47/claude-hud.json" "$cfg47/plugins/claude-hud/config.json"; do
  rm -f "$cfg47/claude-hud.json" "$cfg47/plugins/claude-hud/config.json" "$TMP/reads47"
  ln -s "$TMP/victim47" "$linked47"
  PATH="$TMP/bin47:$PATH" CLAUDE_CONFIG_DIR="$cfg47" bash "$HELPER" "$proj47/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "47: the wire failed with $linked47 as a link"
  PATH="$TMP/bin47:$PATH" cat "$TMP/victim47" >/dev/null
  grep -qxF "$TMP/victim47" "$TMP/reads47" || fail "47: the recording cat does not record"
  ! grep -qF "$linked47" "$TMP/reads47" || fail "47: $linked47 was read although it is a link"
done
echo "ok 47 a broken or linked hud config stays as it is, and nothing behind a link comes into force"

cfg49="$TMP/cfg49"; proj49="$TMP/proj49/.claude"; mkdir -p "$cfg49/plugins/claude-hud" "$proj49" "$TMP/lib49"
cp "$(dirname "$HELPER")"/*.sh "$TMP/lib49/"
printf '#!/bin/sh\nexit 2\n' > "$TMP/lib49/run-node.sh"
printf '{"display":{"timeFormat":"relative"}}\n' > "$cfg49/plugins/claude-hud/config.json"
CLAUDE_CONFIG_DIR="$cfg49" bash "$TMP/lib49/wire-statusline.sh" "$proj49/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "49: the wire failed while Node did not start"
[ ! -e "$cfg49/claude-hud.json" ] || fail "49: new display settings hide the older ones that could not be checked"
CLAUDE_CONFIG_DIR="$cfg49" bash "$HELPER" "$proj49/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "49: the wire failed once Node started again"
jq -e '.display | has("customLineCommand") and (has("timeFormat") | not)' "$cfg49/claude-hud.json" >/dev/null || fail "49: a default hides the value of the older config"
echo "ok 49 older display settings are not hidden while Node does not start"

if mkfifo "$TMP/fifo48" 2>/dev/null && command -v timeout >/dev/null 2>&1; then
  rm -f "$cfg47/claude-hud.json"; ln -s "$TMP/fifo48" "$cfg47/claude-hud.json"
  CLAUDE_CONFIG_DIR="$cfg47" timeout 60 bash "$HELPER" "$proj47/settings.json" "$REPO_ROOT" >/dev/null 2>&1 || fail "48: a hud config linked to a pipe stopped the wire"
  [ -L "$cfg47/claude-hud.json" ] || fail "48: the link to a pipe was replaced"
  echo "ok 48 a hud config linked to a pipe stays and is not opened"
else
  echo "skip 48: no pipe or time limit program here"
fi

echo "ALL PASS"

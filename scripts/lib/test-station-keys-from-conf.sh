#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-station-keys-from-conf.sh - given scopes, slice S3: the station keys (HIMMEL_REPO,
# LUNA_VAULT_PATH, HANDOVER_DIR) come from himmel.conf and a project adopt copies them into the
# project's gitignored local file, never into the shared one. HOME, the Claude config dir and
# himmel.conf live under a temp dir; the claude CLI is a stub.
set -uo pipefail

W=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
. "$W/scripts/lib/hermetic-path.sh"
. "$W/scripts/lib/canon-path.sh"
adopt="$W/scripts/adopt.sh"
SE="$W/scripts/lib/station-env.sh"
SEED="$W/scripts/lib/seed-worktree-local.sh"
wizard="$W/scripts/himmelctl/bin.js"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
command -v node >/dev/null 2>&1 || die "node required"
command -v jq >/dev/null 2>&1 || die "jq required"
node_bin=$(command -v node)

work_raw=$(mktemp -d -t station-keys.XXXXXX) || die "mktemp"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || die "canon $work_raw"

export HOME="$work/home"
mkdir -p "$HOME/.claude" "$HOME/.himmel" || die "mkdir $HOME"
export USERPROFILE="$HOME" CLAUDE_CONFIG_DIR="$HOME/.claude" HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel"
export HIMMEL_LUNA_CONFIG_PATH="$work/luna-config.json" HIMMEL_PROVENANCE_DIR="$work/prov"
export HIMMEL_MCP_ONDEMAND_FILE="$work/mcp-on-demand.json" HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset HIMMEL_REPO HANDOVER_DIR LUNA_VAULT_PATH HIMMEL_CONFIG_DIR HIMMEL_PROFILE HIMMELCTL_REPO_ROOT CLAUDE_USER_SETTINGS
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main
printf '{}\n' > "$CLAUDE_CONFIG_DIR/settings.json"

core_bin="$work/core-bin"; node_dir="$work/node-bin"
build_hermetic_bin "$core_bin" bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail \
  basename dirname mktemp dd sort cut xargs date stat uname id awk cmp find env touch ls readlink realpath tee \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" || die "build_hermetic_bin"
mkdir -p "$node_dir" && ln -s "$node_bin" "$node_dir/node" || die "link node"
cat > "$core_bin/claude" <<'STUB' || die "claude stub"
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
tpl="$STUB_TEMPLATE"
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
file_for() { case "$1" in user) echo "$cfg/settings.json" ;; project) echo "$PWD/.claude/settings.json" ;; local) echo "$PWD/.claude/settings.local.json" ;; esac; }
upd() { local f="$1"; shift; mkdir -p "$(dirname "$f")"; [ -s "$f" ] || echo '{}' > "$f"; jq "$@" "$f" > "$f.stub.tmp" && mv "$f.stub.tmp" "$f"; }
scope=user
for ((i = 1; i <= $#; i++)); do [ "${!i}" = "--scope" ] && { j=$((i + 1)); scope="${!j}"; }; done
if [ "$1" = plugin ] && [ "$2" = list ]; then jq -r '.enabledPlugins | keys[]' "$tpl"; exit 0; fi
if [ "$1" = plugin ] && [ "$2" = install ]; then upd "$(file_for "$scope")" --arg s "$3" '.enabledPlugins[$s] = true'; exit 0; fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
chmod +x "$core_bin/claude" "$core_bin/npm" || die "chmod"
rest_path=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
export PATH="$node_dir:$core_bin:$rest_path" STUB_TEMPLATE="$W/docs/setup/settings-template.json"

noclaude=(env -u CLAUDECODE)
for v in $(compgen -e); do
  case "$v" in CLAUDE_CODE_*) noclaude+=(-u "$v") ;; esac
done

new_repo() { mkdir -p "$1" && git -C "$1" init -q && git -C "$1" commit -q --allow-empty -m init || die "repo $1"; }

conf_vault="$work/conf-vault"; conf_hd="$work/conf-handovers"; stale_hd="$work/stale-handovers"
mkdir -p "$conf_vault" "$conf_hd" "$stale_hd"
printf 'LUNA_VAULT_PATH=%s\nHANDOVER_DIR=%s\n' "$conf_vault" "$conf_hd" > "$HOME/.himmel/himmel.conf"

P1="$work/proj"; new_repo "$P1"
( cd "$P1" && "${noclaude[@]}" HANDOVER_DIR="$stale_hd" bash "$adopt" --scope project --profile core --target "$P1" ) > "$work/adopt1.log" 2>&1 \
  || { cat "$work/adopt1.log" >&2; die "adopt.sh --scope project into $P1 failed"; }
LO="$P1/.claude/settings.local.json"; SH="$P1/.claude/settings.json"
got=$(jq -c '{h: .env.HANDOVER_DIR, v: .env.LUNA_VAULT_PATH}' "$LO" 2>&1)
[ "$got" = "$(jq -nc --arg h "$conf_hd" --arg v "$conf_vault" '{h: $h, v: $v}')" ] \
  && pass "adopt: the local env carries the himmel.conf HANDOVER_DIR and LUNA_VAULT_PATH, not the stale process value" \
  || fail "adopt: the local env carries the himmel.conf HANDOVER_DIR and LUNA_VAULT_PATH, not the stale process value" "$got"
jq -e '(.env.HIMMEL_REPO // null) == null' "$LO" >/dev/null 2>&1 \
  && pass "adopt: a station key himmel.conf leaves unset is not written" || fail "adopt: a station key himmel.conf leaves unset is not written" "$(jq -c .env "$LO")"
jq -e '[(.env // {}) | keys[] | select(. == "HIMMEL_REPO" or . == "LUNA_VAULT_PATH" or . == "HANDOVER_DIR")] | length == 0' "$SH" >/dev/null 2>&1 \
  && pass "adopt: the shared file carries no station key" || fail "adopt: the shared file carries no station key" "$(jq -c .env "$SH")"

printf 'HANDOVER_DIR=%s/dotenv-hd\n' "$work" > "$work/root.env.d"
mkdir -p "$work/root" && cp "$work/root.env.d" "$work/root/.env"
got=$(cd "$work" && HANDOVER_DIR="$stale_hd" HIMMEL_REPO="$work/stale-repo" bash -c '. "$1"; load_dotenv --no-env --root "$2" HANDOVER_DIR HIMMEL_REPO; printf "%s|%s" "$HANDOVER_DIR" "${HIMMEL_REPO-UNSET}"' _ "$W/scripts/lib/load-dotenv.sh" "$work/root" 2>/dev/null)
[ "$got" = "$conf_hd|UNSET" ] && pass "load_dotenv --no-env: the conf value wins over the process env and .env, a key no layer sets stays unset" \
  || fail "load_dotenv --no-env: the conf value wins over the process env and .env, a key no layer sets stays unset" "$got"
got=$(cd "$work" && HANDOVER_DIR="$stale_hd" bash -c '. "$1"; load_dotenv --root "$2" HANDOVER_DIR; printf "%s" "$HANDOVER_DIR"' _ "$W/scripts/lib/load-dotenv.sh" "$work/root" 2>/dev/null)
[ "$got" = "$stale_hd" ] && pass "load_dotenv without --no-env: the process env still wins" || fail "load_dotenv without --no-env: the process env still wins" "$got"

got=$(bash "$SE" keys 2>&1)
[ "$got" = "HIMMEL_REPO LUNA_VAULT_PATH HANDOVER_DIR" ] && pass "station-env.sh keys prints the station key set" || fail "station-env.sh keys prints the station key set" "$got"
got=$(bash "$SEED" --print-keys 2>&1 | jq -c '.env')
[ "$got" = '["HIMMEL_REPO","LUNA_VAULT_PATH","HANDOVER_DIR","CLAUDE_HUD_ALLOW_EXTRA_CMD"]' ] \
  && pass "seed-worktree-local.sh --print-keys takes its env keys from station-env.sh keys" || fail "seed-worktree-local.sh --print-keys takes its env keys from station-env.sh keys" "$got"
HANDOVER_DIR="$stale_hd" bash "$SE" check "$LO" >/dev/null 2>&1 && pass "station-env.sh check: a fresh copy is equal" || fail "station-env.sh check: a fresh copy is equal"
jq --arg h "$stale_hd" '.env.HANDOVER_DIR = $h' "$LO" > "$work/lo.tmp" && mv "$work/lo.tmp" "$LO" || die "stale the local copy"
err=$(bash "$SE" check "$LO" 2>&1); rc=$?
[ "$rc" = 1 ] && [ "$err" = "HANDOVER_DIR differs from himmel.conf: re-run adopt" ] \
  && pass "station-env.sh check: a stale copy exits 1 naming the key" || fail "station-env.sh check: a stale copy exits 1 naming the key" "rc=$rc $err"
bash "$SE" write "$LO" >/dev/null 2>&1 || fail "station-env.sh write exits 0"
[ "$(jq -r .env.HANDOVER_DIR "$LO")" = "$conf_hd" ] && pass "station-env.sh write: replaces a stale copy with the conf value" || fail "station-env.sh write: replaces a stale copy with the conf value" "$(jq -c .env "$LO")"

SL="$work/linked"; mkdir -p "$SL/.claude"; printf '{"env": {"OWN": "1"}}\n' > "$work/link-target.json"
ln -s "$work/link-target.json" "$SL/.claude/settings.local.json" || die "symlink the local file"
target_before=$(cat "$work/link-target.json")
bash "$SE" write "$SL/.claude/settings.local.json" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ] && [ -L "$SL/.claude/settings.local.json" ] && [ "$(readlink "$SL/.claude/settings.local.json")" = "$work/link-target.json" ] \
  && [ "$(cat "$work/link-target.json")" = "$target_before" ]; then
  pass "station-env.sh write: a symlinked local file exits 2 and leaves the link and its target as they were"
else
  fail "station-env.sh write: a symlinked local file exits 2 and leaves the link and its target as they were" "rc=$rc target=$(cat "$work/link-target.json")"
fi

PL="$work/parent-linked"; mkdir -p "$PL" "$work/elsewhere" || die "create parent-symlink fixture"
ln -s "$work/elsewhere" "$PL/.claude" || die "symlink the parent folder"
bash "$SE" write "$PL/.claude/settings.local.json" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ] && [ -L "$PL/.claude" ] && [ "$(readlink "$PL/.claude")" = "$work/elsewhere" ] && [ "$(find "$work/elsewhere" -mindepth 1 | wc -l)" -eq 0 ]; then
  pass "station-env.sh write: a symlinked parent folder exits 2 and creates nothing in its target"
else
  fail "station-env.sh write: a symlinked parent folder exits 2 and creates nothing in its target" "rc=$rc target=$(find "$work/elsewhere" -mindepth 1)"
fi

if [ "$(id -u)" = 0 ]; then
  pass "station-env.sh write: an unreadable himmel.conf (skipped: root reads a mode-000 file)"
else
  lo_before=$(cat "$LO")
  chmod 000 "$HOME/.himmel/himmel.conf" || die "chmod himmel.conf"
  bash "$SE" write "$LO" >/dev/null 2>&1; rc=$?
  chmod 644 "$HOME/.himmel/himmel.conf" || die "restore himmel.conf"
  [ "$rc" = 2 ] && [ "$(cat "$LO")" = "$lo_before" ] \
    && pass "station-env.sh write: an unreadable himmel.conf exits 2 and leaves the local file as it was" \
    || fail "station-env.sh write: an unreadable himmel.conf exits 2 and leaves the local file as it was" "rc=$rc"
fi
printf 'HANDOVER_DIR=\n' > "$P1/.env"
jq --arg h "$stale_hd" '.env.HANDOVER_DIR = $h' "$LO" > "$work/lo.tmp" && mv "$work/lo.tmp" "$LO" || die "stale the local copy"
err=$(bash "$SE" check "$LO" 2>&1); rc=$?
[ "$rc" = 1 ] && [ "$err" = "HANDOVER_DIR shadows the project's own choice: re-run adopt" ] \
  && pass "station-env.sh check: a local HANDOVER_DIR over a project .env choice exits 1" || fail "station-env.sh check: a local HANDOVER_DIR over a project .env choice exits 1" "rc=$rc $err"
bash "$SE" write "$LO" >/dev/null 2>&1 || fail "station-env.sh write exits 0 with a project .env HANDOVER_DIR"
got=$(jq -c '{h: (.env.HANDOVER_DIR // "ABSENT"), v: .env.LUNA_VAULT_PATH}' "$LO")
[ "$got" = "$(jq -nc --arg v "$conf_vault" '{h: "ABSENT", v: $v}')" ] \
  && pass "station-env.sh write: a project .env HANDOVER_DIR removes an earlier copy, stale or current" || fail "station-env.sh write: a project .env HANDOVER_DIR removes an earlier copy, stale or current" "$got"
bash "$SE" check "$LO" >/dev/null 2>&1 && pass "station-env.sh check: the project .env HANDOVER_DIR is not compared to himmel.conf" || fail "station-env.sh check: the project .env HANDOVER_DIR is not compared to himmel.conf"
rm -f "$P1/.env"
bash "$SE" write "$LO" >/dev/null 2>&1 || fail "station-env.sh write exits 0 after the project choice is gone"

P2="$work/old"; new_repo "$P2"; mkdir -p "$P2/.claude"
jq -n --arg r "$W" --arg v "$work/old-vault" --arg h "$work/old-hd" '{env: {HIMMEL_REPO: $r, LUNA_VAULT_PATH: $v, HANDOVER_DIR: $h, OTHER_KEY: "kept"}}' > "$P2/.claude/settings.json"
( cd "$P2" && "${noclaude[@]}" bash "$adopt" --scope project --profile core --target "$P2" ) > "$work/adopt2.log" 2>&1 \
  || { cat "$work/adopt2.log" >&2; die "adopt.sh --scope project into $P2 failed"; }
got=$(jq -c '.env' "$P2/.claude/settings.json")
[ "$got" = '{"OTHER_KEY":"kept"}' ] && pass "re-adopt: the old shared station keys are stripped and other env keys kept" || fail "re-adopt: the old shared station keys are stripped and other env keys kept" "$got"
[ "$(jq -r .env.HANDOVER_DIR "$P2/.claude/settings.local.json")" = "$conf_hd" ] \
  && pass "re-adopt: the local file carries the conf HANDOVER_DIR" || fail "re-adopt: the local file carries the conf HANDOVER_DIR" "$(jq -c .env "$P2/.claude/settings.local.json")"

P3="$work/own-hd"; new_repo "$P3"; mkdir -p "$P3/.claude"
printf 'HANDOVER_DIR=%s/project-hd\n' "$work" > "$P3/.env"
printf '{"env": {"HANDOVER_DIR": "", "LUNA_VAULT_PATH": ""}}\n' > "$P3/.claude/settings.json"
( cd "$P3" && "${noclaude[@]}" bash "$adopt" --scope project --profile core --target "$P3" ) > "$work/adopt3.log" 2>&1 \
  || { cat "$work/adopt3.log" >&2; die "adopt.sh --scope project into $P3 failed"; }
got=$(jq -c '{h: (.env.HANDOVER_DIR // "ABSENT"), v: .env.LUNA_VAULT_PATH}' "$P3/.claude/settings.local.json" 2>&1)
[ "$got" = "$(jq -nc --arg v "$conf_vault" '{h: "ABSENT", v: $v}')" ] \
  && pass "adopt: a project .env HANDOVER_DIR is not shadowed by the himmel.conf copy" || fail "adopt: a project .env HANDOVER_DIR is not shadowed by the himmel.conf copy" "$got"
got=$(jq -c '.env // {}' "$P3/.claude/settings.json" 2>&1)
[ "$got" = "{}" ] && pass "adopt: an empty shared station key is stripped too" || fail "adopt: an empty shared station key is stripped too" "$got"

( cd "$work" && "${noclaude[@]}" node "$wizard" config set himmel.repo "$W" ) > "$work/cfg.log" 2>&1 \
  && pass "himmelctl config set himmel.repo exits 0" || fail "himmelctl config set himmel.repo exits 0" "$(cat "$work/cfg.log")"
grep -qxF "HIMMEL_REPO=$W" "$HOME/.himmel/himmel.conf" && pass "himmelctl config set himmel.repo writes HIMMEL_REPO to himmel.conf" \
  || fail "himmelctl config set himmel.repo writes HIMMEL_REPO to himmel.conf" "$(cat "$HOME/.himmel/himmel.conf")"
got=$(cd "$work" && HIMMEL_REPO="$work/stale-repo" bash -c '. "$1"; load_dotenv --no-env HIMMEL_REPO; printf "%s" "$HIMMEL_REPO"' _ "$W/scripts/lib/load-dotenv.sh" 2>/dev/null)
[ "$got" = "$W" ] && pass "load_dotenv --no-env resolves the HIMMEL_REPO himmelctl wrote" || fail "load_dotenv --no-env resolves the HIMMEL_REPO himmelctl wrote" "$got"

got=$(cd "$work" && bash -c '. "$1"; default_vault' _ "$W/scripts/lib/resolve-user-home.sh" 2>/dev/null)
[ "$got" = "$conf_vault" ] && pass "other shell reader: default_vault reads LUNA_VAULT_PATH from himmel.conf" || fail "other shell reader: default_vault reads LUNA_VAULT_PATH from himmel.conf" "$got"
got=$(cd "$work" && LUNA_VAULT_PATH="$work/env-vault" bash -c '. "$1"; default_vault' _ "$W/scripts/lib/resolve-user-home.sh" 2>/dev/null)
[ "$got" = "$work/env-vault" ] && pass "other shell reader: a set LUNA_VAULT_PATH still wins" || fail "other shell reader: a set LUNA_VAULT_PATH still wins" "$got"

ui_bin="$work/ui-bin"; mkdir -p "$ui_bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$ui_bin/bun"; printf '#!/usr/bin/env bash\nexit 0\n' > "$ui_bin/systemctl"
chmod +x "$ui_bin/bun" "$ui_bin/systemctl" || die "chmod ui stubs"
# shellcheck disable=SC2016 # a JS program, not shell
got=$(cd "$work" && PATH="$ui_bin:$PATH" HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$work/units" node -e '
  const r = require(process.argv[1]).install({ repoRoot: process.argv[2], port: null, dryRun: true });
  process.stdout.write(`${r.ok} ${r.lines[0]}`);' "$W/scripts/himmelctl/lib/ui-service.js" "$W" 2>&1)
case "$got" in "true dry-run: would write"*) pass "JS reader: ui-service install takes HANDOVER_DIR from himmel.conf with none in the env" ;;
  *) fail "JS reader: ui-service install takes HANDOVER_DIR from himmel.conf with none in the env" "$got" ;; esac

echo
[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails check(s) failed"; exit 1; }

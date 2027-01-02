#!/usr/bin/env bash
# test-reconcile-enabled-plugins.sh — hermetic tests for the lean plugin-set reconciler
# Each case drives the real script with --settings/--template against a temp fixture; no home config is touched.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

file_id() {
  stat -c '%d:%i' "$1" 2>/dev/null || stat -f '%d:%i' "$1" 2>/dev/null || true
}
plant_attack_link() {
  local link="$1" target="$2" li ti
  rm -f "$link"
  if ln -s "$target" "$link" 2>/dev/null && [ -L "$link" ]; then return 0; fi
  rm -f "$link"
  ln "$target" "$link" 2>/dev/null || true
  li="$(file_id "$link")"; ti="$(file_id "$target")"
  if [ -n "$li" ] && [ "$li" = "$ti" ]; then return 0; fi
  echo "FATAL: plant_attack_link: could not plant an attack link at '$link' -- cannot exercise the case in this environment" >&2
  exit 1
}

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/machine-setup/reconcile-enabled-plugins.sh"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

for flag in --scope --settings --template; do
    set +e
    out=$(bash "$script" "$flag" 2>&1); rc=$?
    set -e
    [ "$rc" -eq 2 ] || fail "trailing $flag should exit 2, got $rc (out: $out)"
    grepq "$out" -- "$flag requires a value" || fail "trailing $flag missing usage diagnostic (out: $out)"
    grepq "$out" -- "unbound variable" && fail "trailing $flag leaked an unbound-variable death (out: $out)"
    echo "ok: trailing $flag exits 2 with its own diagnostic"
done

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 3 argument-parsing case(s) passed; remaining jq-dependent cases not run (jq not on PATH)"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "SKIP: node not on PATH"; echo "$(basename "$0"): SKIPPED — 3 argument-parsing case(s) passed; remaining cases not run (node not on PATH)"; exit 0; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home" CLAUDE_CONFIG_DIR="$tmp" HIMMEL_PROVENANCE_DIR="$tmp/prov" HIMMELCTL_CACHE_DIR="$tmp/cache"
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR"
t0=2026-01-01T10:00:00Z
export HIMMEL_PROVENANCE_NOW="$t0"
printf '%s\n' '{"schemaVersion":1,"harness":"claude","targets":{"user":{"items":{"claude-plugins-pluginSet":{"enabled":true}}}}}' > "$HIMMELCTL_CACHE_DIR/state.json"
# shellcheck source=scripts/lib/provenance.sh
. "$repo_root/scripts/lib/provenance.sh"

ledger="$tmp/plugins/installed_plugins.json"
installed() {
  mkdir -p "$tmp/plugins"
  [ -f "$ledger" ] || printf '%s\n' '{"version":2,"plugins":{}}' > "$ledger"
  jq --arg k "$1" --arg at "${2:-$t0}" --arg up "${3:-${2:-$t0}}" \
    '.plugins[$k] = [{scope:"user", installedAt:$at, lastUpdated:$up}]' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
}

record() {
  rm -rf "$HIMMEL_PROVENANCE_DIR" "$ledger"
  prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot open"
  local row spec pre scope
  for row in "$@"; do
    IFS='|' read -r spec pre scope <<< "$row"
    prov_record register plugin "$tmp/settings.json" --unit "$spec" --scope "${scope:-user}" --class code --row plugins \
      --field "cli_scope=\"${scope:-user}\"" --field "preexisted=$pre" --writer install-plugins.sh || fail "record: cannot write $spec"
    [ "${scope:-user}" != user ] || installed "$spec"
  done
  prov_end ok || fail "record: cannot close"
}

snapshot() { cp "$1" "$1.snap"; }
unchanged() { cmp -s "$1" "$1.snap"; }

tmpl="$tmp/settings-template.json"
cat > "$tmpl" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true, "demote@mkt": false } }
JSON

val() { jq -r --arg k "$2" 'if (.enabledPlugins | has($k)) then (.enabledPlugins[$k] | tostring) else "absent" end' "$1"; }

s="$tmp/settings.json"
cat > "$s" <<'JSON'
{ "enabledPlugins": { "mine@other": true, "ours@mkt": true } }
JSON
record 'ours@mkt|false'
out=$(bash "$script" --settings "$s" --template "$tmpl")
[ "$(val "$s" mine@other)" = "true" ] || fail "a plugin the user installed must stay on"
[ "$(val "$s" ours@mkt)" = "false" ] || fail "control: a plugin himmel installed that the list no longer names must be off"
grepq "$out" -F 'mine@other (on): no line in the install record' || fail "the plugin left alone must be named with its reason (got: $out)"
echo "ok: the user's plugin stays on; the recorded one beside it is switched off"

cat > "$s" <<'JSON'
{ "enabledPlugins": { "mine@other": false, "keep@mkt": false, "demote@mkt": true, "odd@mkt": true, "moved@mkt": true, "proj@mkt": true, "ours@mkt": true, "back@mkt": false } }
JSON
cat > "$tmp/tmpl-back.json" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true, "demote@mkt": false, "back@mkt": true, "new@mkt": true } }
JSON
record 'keep@mkt|true' 'demote@mkt|true' 'odd@mkt|"maybe"' 'ours@mkt|false' 'proj@mkt|false|project' 'back@mkt|false' 'gone@mkt|false'
prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot reopen"
prov_record register plugin "$s" --unit moved@mkt --scope user --class code --row plugins \
  --field 'cli_scope="user"' --field preexisted=false --field identity_v=1 --field 'marketplace="mkt"' \
  --post-text "$(printf '%064d' 0)" --writer install-plugins.sh || fail "record: moved"
prov_end ok || fail "record: cannot close"
installed moved@mkt
out=$(bash "$script" --settings "$s" --template "$tmp/tmpl-back.json")
[ "$(val "$s" mine@other)" = "false" ] || fail "a plugin the user switched off must stay off"
[ "$(val "$s" keep@mkt)" = "false" ] || fail "a plugin that was there before himmel must not be switched on"
[ "$(val "$s" demote@mkt)" = "true" ] || fail "a plugin that was there before himmel must not be switched off"
[ "$(val "$s" odd@mkt)" = "true" ] || fail "preexisted neither true nor false must be left alone"
[ "$(val "$s" moved@mkt)" = "true" ] || fail "a plugin the record no longer matches must be left alone"
[ "$(val "$s" proj@mkt)" = "true" ] || fail "a project-scope line must not cover the user settings"
[ "$(val "$s" new@mkt)" = "absent" ] || fail "a listed plugin with no record line must not be written"
[ "$(val "$s" ours@mkt)" = "false" ] || fail "control: recorded and off the list must be off"
[ "$(val "$s" back@mkt)" = "true" ] || fail "recorded and listed must be on"
[ "$(val "$s" gone@mkt)" = "absent" ] || fail "no entry may be added for a recorded plugin that has none"
grepq "$out" -F 'demote@mkt (on): it was there before himmel' || fail "reason for preexisted missing (got: $out)"
grepq "$out" -F 'odd@mkt (on): the install record does not say' || fail "reason for a bad preexisted value missing (got: $out)"
grepq "$out" -F 'moved@mkt (on): the install record no longer matches it (keep user-modified)' || fail "reason for a changed identity missing (got: $out)"
echo "ok: user's, preexisting, unclear and changed plugins are left as they are and named"

uninstall_himmel() {
  bash -c '. "$1"; prov_read_load && prov_read_session_begin wet && prov_read_session_end ok' _ "$repo_root/scripts/lib/provenance-read.sh" >/dev/null \
    || fail "record: cannot write the uninstall rows"
}
again() {
  prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot reopen"
  prov_record register plugin "$tmp/settings.json" --unit "$1" --scope user --class code --row plugins \
    --field 'cli_scope="user"' --field "preexisted=$2" --writer install-plugins.sh || fail "record: cannot write $1"
  prov_end ok || fail "record: cannot close"
}
for reinstall in by-the-user-then-installer by-the-user by-himmel; do
  printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$tmp/settings.json"
  record 'gone@mkt|false'
  uninstall_himmel
  want=true
  case "$reinstall" in
    by-the-user-then-installer) again gone@mkt true ;;
    by-himmel) again gone@mkt false; want=false ;;
  esac
  out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
  [ "$(val "$tmp/settings.json" gone@mkt)" = "$want" ] || fail "installed again $reinstall after an uninstall: expected $want (got: $out)"
  if [ "$want" = true ]; then
    grepq "$out" -F 'gone@mkt (on): himmel has not installed it since it was last uninstalled' || fail "installed again $reinstall: must be named (got: $out)"
  fi
  echo "ok: after an uninstall, installed again $reinstall: $want"
done

printf '%s\n' '{ "enabledPlugins": { "keep@mkt": false, "demote@mkt": true } }' > "$tmp/settings.json"
record 'keep@mkt|true' 'demote@mkt|true'
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
grepq "$out" -F 'no drift among the plugins this run may switch' || fail "all preexisting: the no-drift line must be limited (got: $out)"
grepq "$out" -F 'plugins himmel installed are at the lean floor' && fail "all preexisting: no claim about plugins that were not checked (got: $out)"
grepq "$out" -F 'lean floor: 1 plugin(s) enabled in this file.' || fail "the count must be named as this file's (got: $out)"
echo "ok: a record of preexisting plugins only claims nothing about them"

printf '%s\n' '{ "enabledPlugins": { "moved@mkt": true } }' > "$tmp/settings.json"
record
prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot reopen"
prov_record register plugin "$tmp/settings.json" --unit moved@mkt --scope user --class code --row plugins \
  --field 'cli_scope="user"' --field preexisted=false --field identity_v=1 --field 'marketplace="mkt"' \
  --post-text "$(printf '%064d' 0)" --writer install-plugins.sh || fail "record: moved"
prov_end ok || fail "record: cannot close"
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
grepq "$out" -F 'no drift among the plugins this run may switch' || fail "changed marketplace: the no-drift line must be limited (got: $out)"
grepq "$out" -F 'plugins himmel installed are at the lean floor' && fail "changed marketplace: no claim about plugins that were not checked (got: $out)"
echo "ok: a changed marketplace path claims nothing about its plugins"

printf '%s\n' '{ "enabledPlugins": { "back@mkt": false } }' > "$tmp/settings.json"
record 'back@mkt|false'
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmp/tmpl-back.json")
grepq "$out" -F '"<plugin>": false in settings.local.json keeps it off' || fail "the ON list must say how to keep a plugin off (got: $out)"
echo "ok: the ON list says how to keep a plugin off"

late() {
  local label="$1" want="$2" why="$3" out
  printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$tmp/settings.json"
  out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
  [ "$(val "$tmp/settings.json" gone@mkt)" = "$want" ] || fail "$label: expected $want (got: $out)"
  [ -z "$why" ] || grepq "$out" -F "gone@mkt (on): $why" || fail "$label: the reason must be printed (got: $out)"
  echo "ok: $label: $want"
}
fresh() { HIMMEL_PROVENANCE_NOW="${1:-$t0}" record 'gone@mkt|false'; }
again_why='it was installed again after himmel installed it'
fresh; installed gone@mkt 2026-01-01T10:05:00.123Z
late 'removed with claude and installed again by the user' true "$again_why"
again gone@mkt true
late 'the same after a further installer run' true "$again_why"
fresh; installed gone@mkt 2026-01-01T09:59:59.500Z 2026-03-04T05:06:07.000Z
late 'updated by Claude Code after himmel installed it' false ''
fresh; installed gone@mkt 2026-01-01T10:00:02.900Z
late 'installed within the margin' false ''
fresh; installed gone@mkt 2026-01-01T10:00:03Z
late 'installed past the margin, time without milliseconds' true "$again_why"
fresh; installed gone@mkt 2026-01-01T09:00:00Z
late 'installed one hour before the record line' false ''
fresh; installed gone@mkt 2026-01-01T08:59:59Z
late 'installed more than one hour before the record line' true 'its install time is more than an hour before the record line'
fresh; rm -f "$ledger"
late 'no installed_plugins.json' true "Claude Code's installed_plugins.json is missing"
fresh; printf '{ not json\n' > "$ledger"
late 'unreadable installed_plugins.json' true "Claude Code's installed_plugins.json cannot be read"
fresh; printf '%s\n' '{"version":2,"plugins":[]}' > "$ledger"
late 'installed_plugins.json of another shape' true "Claude Code's installed_plugins.json cannot be read"
fresh; printf '%s\n' '{"version":2,"plugins":{"gone@mkt":[{"scope":"project","installedAt":"2000-01-01T00:00:00Z"}]}}' > "$ledger"
late 'no entry at user scope' true 'Claude Code lists no install of it at user scope'
fresh; printf '%s\n' '{"version":2,"plugins":{"gone@mkt":[{"scope":"user"}]}}' > "$ledger"
late 'an entry without a time' true 'its install time at user scope cannot be read'
fresh; installed gone@mkt yesterday
late 'a time that cannot be read' true 'its install time at user scope cannot be read'
fresh 'not-a-time'
late 'a record line without a readable time' true 'its install time at user scope cannot be read'
record
prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot reopen"
prov_record register plugin "$tmp/settings.json" --unit gone@mkt --scope user --class code --row plugins \
  --field 'cli_scope="user"' --field preexisted=false --field identity_v=1 --field 'marketplace="mkt"' \
  --post-text "$(printf '%064d' 0)" --writer install-plugins.sh || fail "record: token"
prov_end ok || fail "record: cannot close"
printf '%s\n' '{"version":2,"plugins":{"gone@mkt":[{"scope":"project","installedAt":"2026-01-01T10:00:00Z"}]}}' > "$ledger"
late 'a line with an identity token and no entry at user scope' true 'the install record no longer matches it (keep already-absent)'

b="$tmp/b"; mkdir -p "$b/plugins"
record 'gone@mkt|false'
printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$b/settings.json"
cp "$ledger" "$b/plugins/installed_plugins.json"
out=$(CLAUDE_CONFIG_DIR="$b" bash "$script" --settings "$b/settings.json" --template "$tmpl")
[ "$(val "$b/settings.json" gone@mkt)" = "true" ] || fail "installed by himmel in one folder, by the user in another: must stay on there (got: $out)"
grepq "$out" -F 'gone@mkt (on): the install record has it for another settings file' || fail "another settings file: the reason must be printed (got: $out)"
echo "ok: a line written for another settings file does not count"
late 'the clean-up for the folder the line was written for' false ''

if ln -s "$tmp" "$tmp/alias" 2>/dev/null && [ -L "$tmp/alias" ]; then
  printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$tmp/settings.json"
  out=$(CLAUDE_CONFIG_DIR="$tmp/alias" bash "$script" --settings "$tmp/alias/settings.json" --template "$tmpl")
  [ "$(val "$tmp/settings.json" gone@mkt)" = "false" ] || fail "the same folder under a linked name must count (got: $out)"
  echo "ok: the same settings file under a linked folder name counts"
  rm -f "$tmp/alias"
fi

for line in "-|names no settings file" "$tmp/nowhere/settings.json|names a settings file that cannot be found"; do
  record
  installed gone@mkt
  prov_begin --writer install-plugins.sh --target "$tmp" -- || fail "record: cannot reopen"
  prov_record register plugin "${line%|*}" --unit gone@mkt --scope user --class code --row plugins \
    --field 'cli_scope="user"' --field preexisted=false --writer install-plugins.sh || fail "record: ${line#*|}"
  prov_end ok || fail "record: cannot close"
  late "a record line that ${line#*|}" true "its install record line ${line#*|}"
done

REAL_NODE=$(command -v node) REAL_JQ=$(command -v jq)
export REAL_NODE REAL_JQ
mkdir -p "$tmp/walk" "$tmp/nojq"
cat > "$tmp/walk/node" <<'STUB'
#!/usr/bin/env bash
case "$*" in *list-targets*) cp "$CLAUDE_CONFIG_DIR/reinstalled.json" "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json" ;; esac
exec "$REAL_NODE" "$@"
STUB
cat > "$tmp/nojq/jq" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
  if [[ "$a" == *"$JQ_FAIL"* ]]; then
    if [ "$JQ_SKIP" = 1 ] && [ ! -e "$JQ_SEEN" ]; then
      : > "$JQ_SEEN"
    else
      : > "$JQ_SEEN.failed"
      exit 1
    fi
  fi
done
exec "$REAL_JQ" "$@"
STUB
chmod +x "$tmp/walk/node" "$tmp/nojq/jq"

fresh
jq '.plugins["gone@mkt"][0].installedAt = "2026-01-01T10:05:00Z"' "$ledger" > "$tmp/reinstalled.json"
printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$tmp/settings.json"
out=$(PATH="$tmp/walk:$PATH" bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
cmp -s "$ledger" "$tmp/reinstalled.json" || fail "the stand-in for the project list did not run"
[ "$(val "$tmp/settings.json" gone@mkt)" = "true" ] || fail "installed again while the other projects were listed: must stay on (got: $out)"
grepq "$out" -F "gone@mkt (on): $again_why" || fail "installed again during the list: the reason must be printed (got: $out)"
echo "ok: a plugin installed again while the other projects are listed is left alone"

unread() {
  local label="$1" dir="$2" out
  rm -f "$tmp/jq-seen" "$tmp/jq-seen.failed"
  printf '%s\n' '{ "enabledPlugins": { "gone@mkt": true } }' > "$dir/settings.json"
  out=$(PATH="$tmp/nojq:$PATH" JQ_FAIL="$3" JQ_SKIP="$4" JQ_SEEN="$tmp/jq-seen" CLAUDE_CONFIG_DIR="$dir" \
    bash "$script" --settings "$dir/settings.json" --template "$tmpl")
  [ -f "$tmp/jq-seen.failed" ] || fail "$label: the stand-in never returned an error"
  [ "$(val "$dir/settings.json" gone@mkt)" = "true" ] || fail "$label: nothing may be switched (got: $out)"
  grepq "$out" -F 'the install record could not be read' || fail "$label: the output must say why (got: $out)"
  echo "ok: $label: nothing changed"
}
fresh; installed gone@mkt 2026-01-01T10:05:00Z
unread 'the list of recorded plugins cannot be read' "$tmp" '["plugin"]' 1
unread 'a recorded plugin name cannot be read' "$tmp" '"\(.k)\t\(.u | tojson)"' 0
unread 'an install time verdict cannot be read' "$tmp" "\$late[\$k]" 0
fresh; cp "$ledger" "$b/plugins/installed_plugins.json"
unread 'the reason for another settings file cannot be read' "$b" "\$lines.elsewhere[\$k]" 0

record 'keep@mkt|false'
printf '%s\n' '{ "enabledPlugins": { "keep@mkt": true } }' > "$tmp/settings.json"
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
program=$(sed -n "/^read -r -d '' UPD_AWK_PROG <<'AWK'/,/^AWK\$/p" "$repo_root/scripts/himmel-update.sh" | sed '1d;$d')
[ -n "$program" ] || fail "the update's output filter was not found"
shown=$(printf '%s\n' "${out//"$tmp"//home/u/.claude}" | awk -v mode=out -v color=0 -v full=0 -v logfile= -v sent=x -v ack=/dev/null "$program")
[ -z "$shown" ] || fail "the update must hide a clean-up with nothing to do (got: $shown)"
echo "ok: the update prints nothing for a clean-up with nothing to do"

record 'keep@mkt|false' 'demote@mkt|false' 'adhoc@mkt|false'
s="$tmp/settings.json"
cat > "$s" <<'JSON'
{ "other": 1, "enabledPlugins": { "keep@mkt": true, "demote@mkt": true, "adhoc@mkt": true } }
JSON
bash "$script" --settings "$s" --template "$tmpl" >/dev/null
[ "$(val "$s" keep@mkt)"   = "true"  ] || fail "template-true 'keep' should stay true"
[ "$(val "$s" demote@mkt)" = "false" ] || fail "template-false 'demote' should be forced false"
[ "$(val "$s" adhoc@mkt)"  = "false" ] || fail "recorded off-list 'adhoc' should be switched off"
[ "$(jq -r '.other' "$s")" = "1" ] || fail "reconcile must not disturb other settings keys"
echo "ok: recorded plugins — floor kept, template-false and off-list switched off, other keys intact"

before=$(cat "$s")
out=$(bash "$script" --settings "$s" --template "$tmpl")
[ "$(cat "$s")" = "$before" ] || fail "second run must not mutate the file"
grepq "$out" "no drift" || fail "second run should report 'no drift'"
echo "ok: idempotent — re-run is a no-op reporting no drift"

s2="$tmp/settings.json"
rm -f "$s2"; cat > "$s2" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true, "demote@mkt": true } }
JSON
cat > "$tmp/settings.local.json" <<'JSON'
{ "enabledPlugins": { "adhoc@mkt": true, "keep@mkt": false } }
JSON
bash "$script" --settings "$s2" --template "$tmpl" >/dev/null
[ "$(val "$s2" adhoc@mkt)" = "true"  ] || fail "local 'true' override should keep off-template plugin enabled"
[ "$(val "$s2" keep@mkt)"  = "false" ] || fail "local 'false' override should disable a floor plugin"
[ "$(val "$s2" demote@mkt)" = "false" ] || fail "template-false still forced off under local overrides"
rm -f "$tmp/settings.local.json"
echo "ok: settings.local.json overrides win in both directions"

for case_name in missing unparsable broken-line; do
  rm -f "$s2"; printf '%s\n' '{ "enabledPlugins": { "keep@mkt": false, "demote@mkt": true, "adhoc@mkt": true } }' > "$s2"; snapshot "$s2"
  record 'keep@mkt|false' 'demote@mkt|false' 'adhoc@mkt|false'
  case "$case_name" in
    missing) rm -rf "$HIMMEL_PROVENANCE_DIR"; why="no ledger at" ;;
    unparsable) printf 'garbage\n' > "$HIMMEL_PROVENANCE_DIR/provenance.jsonl"; why="no valid rows" ;;
    broken-line) printf '{"op":"regis' >> "$HIMMEL_PROVENANCE_DIR/provenance.jsonl"; why="1 unreadable line" ;;
  esac
  printf '%s\n' '{ "enabledPlugins": { "adhoc@mkt": false } }' > "$tmp/settings.local.json"
  rc=0; out=$(bash "$script" --settings "$s2" --template "$tmpl") || rc=$?
  [ "$rc" -eq 0 ] || fail "$case_name record must not stop the update, got rc $rc"
  unchanged "$s2" || fail "$case_name record: nothing may change"
  grepq "$out" -F "$why" || fail "$case_name record: the output must say why (got: $out)"
  grepq "$out" -F 'demote@mkt (on): the install record cannot be used' || fail "$case_name record: plugin not named (got: $out)"
  rm -f "$tmp/settings.local.json"
  echo "ok: $case_name install record — nothing changed, reason printed"
done

mkdir -p "$tmp/project/.claude"; sp="$tmp/project/.claude/settings.json"
printf '%s\n' '{ "enabledPlugins": { "demote@mkt": true } }' > "$sp"; snapshot "$sp"
record 'demote@mkt|false' 'demote@mkt|false|project'
out=$(bash "$script" --settings "$sp" --template "$tmpl")
unchanged "$sp" || fail "a project settings file must not be changed"
grepq "$out" -F 'cannot tell projects apart' || fail "the project refusal must say why (got: $out)"
echo "ok: a target other than the user settings is left as it is"

jq -n --arg d "$tmp/project" '{schemaVersion:1,harness:"claude",targets:{user:{items:{"claude-plugins-pluginSet":{enabled:true}}}},given:{($d):{items:[]}}}' > "$HIMMELCTL_CACHE_DIR/state.json"
printf '%s\n' '{ "enabledPlugins": { "ours@mkt": true, "mine@other": true } }' > "$sp"
printf '%s\n' '{ "enabledPlugins": {} }' > "$tmp/settings.json"
record 'ours@mkt|false'
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
grepq "$out" -F "$tmp/project: enabled beyond the lean floor: ours@mkt" || fail "the project list must name himmel's plugin (got: $out)"
grepq "$out" -F 'mine@other' && fail "the project list must not call the user's plugin drift (got: $out)"
rm -rf "$HIMMEL_PROVENANCE_DIR"
out=$(bash "$script" --settings "$tmp/settings.json" --template "$tmpl")
grepq "$out" -F "$tmp/project: drift not checked: no ledger at" || fail "without a record the project list must say why (got: $out)"
echo "ok: the list of other projects counts only himmel's plugins"

record 'keep@mkt|false' 'demote@mkt|false' 'adhoc@mkt|false'
s2b="$tmp/settings.json"; rm -f "$s2b"
cat > "$s2b" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true, "demote@mkt": true } }
JSON
printf '{ bad json' > "$tmp/settings.local.json"; snapshot "$s2b"
rc=0; out=$(bash "$script" --settings "$s2b" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -ne 0 ] || fail "invalid settings.local.json should exit non-zero (override must not be silently dropped)"
grepq "$out" -i "not valid JSON" || fail "invalid local should report a 'not valid JSON' diagnostic (got: $out)"
unchanged "$s2b" || fail "settings.json must be untouched when local override is invalid"
rm -f "$tmp/settings.local.json"
echo "ok: invalid settings.local.json fails loud, base settings untouched"

rc=0; out=$(bash "$script" --settings "$tmp/settings.local.json" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "targeting settings.local.json should exit 2 (protected override input), got $rc"
grepq "$out" -i "protected override" || fail "refusal should name the protected override input"
rc=0; bash "$script" --scope local --template "$tmpl" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "--scope local should be rejected (exit 2), got $rc"
rc=0; bash "$script" --settings "$tmp/SETTINGS.LOCAL.JSON" --template "$tmpl" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "SETTINGS.LOCAL.JSON (case variant) should be refused (exit 2), got $rc"
echo "ok: settings.local.json refused as target (case-insensitive); --scope local rejected"

s4d="$tmp/settings.json"; rm -f "$s4d"
cat > "$s4d" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true } }
JSON
printf '{ "enabledPlugins": "not-an-object" }' > "$tmp/settings.local.json"; snapshot "$s4d"
rc=0; out=$(bash "$script" --settings "$s4d" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -ne 0 ] || fail "non-object local enabledPlugins should exit non-zero"
grepq "$out" -i "non-object" || fail "should report a non-object enabledPlugins diagnostic (got: $out)"
unchanged "$s4d" || fail "settings.json untouched when local shape is invalid"
rm -f "$tmp/settings.local.json"
echo "ok: non-object settings.local.json enabledPlugins refused"

s4e="$tmp/settings.json"; rm -f "$s4e"
printf '{ "enabledPlugins": ["a","b"] }' > "$s4e"
rc=0; out=$(bash "$script" --settings "$s4e" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -ne 0 ] || fail "non-object live enabledPlugins should exit non-zero"
grepq "$out" -i "non-object" || fail "should report a non-object diagnostic for live settings (got: $out)"
echo "ok: non-object live enabledPlugins refused"

s4f="$tmp/settings.json"; rm -f "$s4f"
printf '{ "enabledPlugins": { "demote@mkt": false, "keep@mkt": true } }' > "$s4f"
snapshot "$s4f"
out=$(bash "$script" --settings "$s4f" --template "$tmpl")
grepq "$out" -i "unchanged" || fail "reordered-but-equal map should report unchanged (got: $out)"
unchanged "$s4f" || fail "reordered-but-equal map must not be rewritten"
echo "ok: key-order-insensitive unchanged detection"

s4g="$tmp/settings.json"; rm -f "$s4g"
printf '{ "enabledPlugins": { "keep@mkt": "false" } }' > "$s4g"; snapshot "$s4g"
rc=0; out=$(bash "$script" --settings "$s4g" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -ne 0 ] || fail "non-boolean enabledPlugins value should exit non-zero"
grepq "$out" -i "not a boolean" || fail "should report a non-boolean value diagnostic (got: $out)"
unchanged "$s4g" || fail "settings.json must be untouched when a value is non-boolean"
echo "ok: non-boolean enabledPlugins value refused (settings untouched)"

s3="$tmp/settings.json"; rm -f "$s3"
cat > "$s3" <<'JSON'
{ "enabledPlugins": { "demote@mkt": true } }
JSON
snapshot "$s3"
out=$(bash "$script" --dry-run --settings "$s3" --template "$tmpl")
unchanged "$s3" || fail "--dry-run must not write"
grepq "$out" "DRY:" || fail "--dry-run should print a DRY line"
echo "ok: --dry-run reports the plan, writes nothing"

s4="$tmp/settings.json"; printf '{ not json' > "$s4"; snapshot "$s4"
rc=0; bash "$script" --settings "$s4" --template "$tmpl" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "invalid settings JSON should exit non-zero"
unchanged "$s4" || fail "invalid settings file must be left untouched"
echo "ok: invalid settings JSON — non-zero exit, file untouched"

rc=0; out=$(bash "$script" --settings "$tmp/nope.json" --template "$tmpl" 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "missing settings file should exit 0 (nothing to reconcile), got $rc"
grepq "$out" -i "nothing to reconcile" || fail "missing file should say nothing to reconcile"
echo "ok: missing settings file — exit 0, nothing to reconcile"

s10="$tmp/settings.json"; rm -f "$s10"
cat > "$s10" <<'JSON'
{ "enabledPlugins": { "keep@mkt": true, "demote@mkt": true } }
JSON
canary10="$tmp/canary10.txt"
printf 'CANARY-UNCHANGED\n' > "$canary10"
plant_attack_link "$s10.reconcile.tmp" "$canary10"
bash "$script" --settings "$s10" --template "$tmpl" >/dev/null
[ "$(cat "$canary10")" = "CANARY-UNCHANGED" ] || fail "write landed through the predictable temp path onto the canary file"
[ -f "$s10" ] || fail "settings.json missing after reconcile"
[ ! -L "$s10" ] || fail "settings.json ended up as a symlink"
[ "$(val "$s10" demote@mkt)" = "false" ] || fail "intended patch (demote->false) did not land"
[ "$(val "$s10" keep@mkt)"   = "true"  ] || fail "intended patch (keep stays true) did not land"
echo "ok: pre-planted link at the predictable temp path is not written through"

echo "PASS"

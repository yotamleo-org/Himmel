#!/usr/bin/env bash
# test-install-plugins-provenance.sh — hermetic tests for the install-provenance ledger rows written by scripts/machine-setup/install-plugins.sh
# Platform guard: any POSIX bash 3.2+.
set -uo pipefail

unset HIMMEL_RECONCILE_PLUGINS HIMMEL_PROVENANCE_IID HIMMEL_PROVENANCE_DIR CLAUDE_CONFIG_DIR DRY_RUN

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/machine-setup/install-plugins.sh"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }
. "$repo_root/scripts/lib/sha256-bin.sh"
[ -n "$_SHA256_CMD" ] || { echo "SKIP: no sha256sum/shasum on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (no sha256 tool on PATH)"; exit 0; }

FAILED=0
TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-install-plugins-provenance.XXXXXX") || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
TMP=$(cd -P "$TMP" && pwd -P) || { echo "resolve TMP failed" >&2; exit 1; }

REAL_LEDGER="$HOME/.himmel/provenance.jsonl"
real_ledger_sha() { if [ -f "$REAL_LEDGER" ]; then sha256_hex "$REAL_LEDGER"; else echo absent; fi; }
REAL_LEDGER_BEFORE=$(real_ledger_sha)

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

assert_eq() {
    local label="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$label"; else fail "$label — want [$want], got [$got]"; fi
}

export STUB_PRESENT="context7@claude-plugins-official himmel-ops@himmel"
STUB_DIR="$TMP/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/claude" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
[ -n "${STUB_LOG:-}" ] && echo "$*" >> "$STUB_LOG"
cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
scope=""; prev=""
for arg in "$@"; do
  if [ "$prev" = "--scope" ]; then scope="$arg"; fi
  prev="$arg"
done
case "$scope" in
  project) sf="$PWD/.claude/settings.json" ;;
  local)   sf="$PWD/.claude/settings.local.json" ;;
  *)       sf="$cfg/settings.json" ;;
esac
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "list" ]; then
  for s in ${STUB_PRESENT:-}; do printf '  %s\n' "$s"; done
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "add" ]; then
  case " ${STUB_MKT_FAIL:-} " in *" ${4:-} "*) echo "stub: marketplace add failed" >&2; exit 1 ;; esac
  mkdir -p "$cfg/plugins"
  mf="$cfg/plugins/known_marketplaces.json"
  name="${STUB_MKT_NAME:-${4##*/}}"
  src=$(jq -n --arg p "$4" '{source:"directory",path:$p}')
  if [ -f "$mf" ]; then
    tmp=$(mktemp "$mf.stub.XXXXXX"); jq --arg n "$name" --argjson s "$src" '.[$n] = {source:$s}' "$mf" > "$tmp" && mv "$tmp" "$mf"
  else
    jq -n --arg n "$name" --argjson s "$src" '{($n): {source:$s}}' > "$mf"
  fi
  # STUB_MKT_SETTINGS=1: like the real CLI, also declare the marketplace in the
  # scope's settings file (an existing entry is left as it is).
  if [ "${STUB_MKT_SETTINGS:-}" = 1 ]; then
    mkdir -p "$(dirname "$sf")"
    [ -f "$sf" ] || echo '{}' > "$sf"
    tmp=$(mktemp "$sf.stub.XXXXXX"); jq --arg n "$name" --argjson s "$src" '.extraKnownMarketplaces[$n] //= {source:$s}' "$sf" > "$tmp" && mv "$tmp" "$sf"
  fi
  exit 0
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "install" ]; then
  spec="${3:-}"
  mkdir -p "$(dirname "$sf")" "$cfg/plugins/cache/${spec##*@}/${spec%@*}" "$cfg/plugins"
  if [ -f "$sf" ]; then
    tmp=$(mktemp "$sf.stub.XXXXXX"); jq --arg k "$spec" '.enabledPlugins[$k] = true' "$sf" > "$tmp" && mv "$tmp" "$sf"
  else
    jq -n --arg k "$spec" '{enabledPlugins: {($k): true}}' > "$sf"
  fi
  pf="$cfg/plugins/installed_plugins.json"
  pid="$spec"
  proj=""
  case "$scope" in project|local) proj="$PWD" ;; esac
  entry=$(jq -n --arg s "$scope" --arg p "$proj" '{scope:$s} + (if $p != "" then {projectPath:$p} else {} end)')
  if [ -f "$pf" ]; then
    tmp=$(mktemp "$pf.stub.XXXXXX"); jq --arg id "$pid" --argjson e "$entry" '.version = 2 | .plugins[$id] = ((.plugins[$id] // []) + [$e])' "$pf" > "$tmp" && mv "$tmp" "$pf"
  else
    jq -n --arg id "$pid" --argjson e "$entry" '{version:2, plugins: {($id): [$e]}}' > "$pf"
  fi
  exit 0
fi
exit 0
STUB
chmod +x "$STUB_DIR/claude"

TEMPLATE="$TMP/settings-template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": {
    "context7@claude-plugins-official": true,
    "himmel-ops@himmel": true
  },
  "extraKnownMarketplaces": {
    "claude-plugins-official": { "source": { "source": "github", "repo": "anthropics/claude-plugins-official" } },
    "himmel": { "autoUpdate": true, "source": { "source": "directory", "path": "<himmel-path>" } }
  }
}
JSON

fresh_env() {
    CASE="$TMP/$1"
    rm -rf "$CASE"; mkdir -p "$CASE/home" "$CASE/cwd"
    export HOME="$CASE/home"
    unset CLAUDE_CONFIG_DIR HIMMEL_PROVENANCE_IID
    LEDGER="$HOME/.himmel/provenance.jsonl"
    cd "$CASE/cwd" || exit 1
}

seed_operator_state() {
    mkdir -p "$1/plugins/cache/claude-plugins-official/context7" "$1/plugins/marketplaces/claude-plugins-official"
    cat > "$1/settings.json" <<'JSON'
{ "enabledPlugins": { "context7@claude-plugins-official": true },
  "extraKnownMarketplaces": { "claude-plugins-official": { "source": { "source": "github", "repo": "anthropics/claude-plugins-official" } } } }
JSON
}

run_install() {
    PATH="$STUB_DIR:$PATH" bash "$script" --template "$TEMPLATE" --himmel-path "$repo_root" "$@" 2>&1
}

row() {
    jq -c --arg k "$1" --arg u "$2" 'select(.op == "register" and .kind == $k and .unit == $u)' "$LEDGER" 2>/dev/null
}
field() { jq -r "$2" <<< "$1" 2>/dev/null; }
count_rows() { jq -c --arg k "$1" --arg u "$2" 'select(.op == "register" and .kind == $k and .unit == $u)' "$LEDGER" 2>/dev/null | wc -l | tr -d ' '; }

scope_cases() {
fresh_env user
seed_operator_state "$HOME/.claude"
out=$(run_install --scope user); rc=$?
assert_eq "1 install rc" 0 "$rc"
[ -f "$LEDGER" ] || { fail "1 ledger written"; echo "$out" >&2; }
r=$(row plugin context7@claude-plugins-official)
assert_eq "1 context7 rows" 1 "$(count_rows plugin context7@claude-plugins-official)"
assert_eq "1 context7 preexisted" true "$(field "$r" .preexisted)"
assert_eq "1 context7 scope" user "$(field "$r" .scope)"
assert_eq "1 context7 cli_scope" user "$(field "$r" .cli_scope)"
assert_eq "1 context7 marketplace" claude-plugins-official "$(field "$r" .marketplace)"
assert_eq "1 context7 manifest_row" plugins "$(field "$r" .manifest_row)"
assert_eq "1 context7 path" "$HOME/.claude/settings.json" "$(field "$r" .path)"
r=$(row plugin himmel-ops@himmel)
assert_eq "1 himmel-ops rows" 1 "$(count_rows plugin himmel-ops@himmel)"
assert_eq "1 himmel-ops preexisted" false "$(field "$r" .preexisted)"
r=$(row marketplace claude-plugins-official)
assert_eq "1 operator marketplace rows" 1 "$(count_rows marketplace claude-plugins-official)"
assert_eq "1 operator marketplace preexisted" true "$(field "$r" .preexisted)"
assert_eq "1 operator marketplace manifest_row" marketplaces "$(field "$r" .manifest_row)"
r=$(row marketplace himmel)
assert_eq "1 himmel marketplace preexisted" false "$(field "$r" .preexisted)"
assert_eq "1 one session, begun and ended ok" "install-begin,install-end:ok" \
    "$(jq -r 'select(.op == "install-begin" or .op == "install-end") | .op + (if .status then ":" + .status else "" end)' "$LEDGER" | paste -sd, -)"
assert_eq "1 every row shares one iid" 1 "$(jq -r .iid "$LEDGER" | sort -u | wc -l | tr -d ' ')"

out=$(run_install --scope user); rc=$?
assert_eq "2 re-run rc" 0 "$rc"
assert_eq "2 re-run himmel-ops rows" 2 "$(count_rows plugin himmel-ops@himmel)"
assert_eq "2 re-run himmel-ops preexisted (last row)" true "$(field "$(row plugin himmel-ops@himmel | tail -n 1)" .preexisted)"

fresh_env cfgdir
export CLAUDE_CONFIG_DIR="$CASE/cfg"
seed_operator_state "$CLAUDE_CONFIG_DIR"
out=$(run_install --scope user); rc=$?
assert_eq "3 install rc" 0 "$rc"
r=$(row plugin context7@claude-plugins-official)
assert_eq "3 context7 preexisted via CLAUDE_CONFIG_DIR" true "$(field "$r" .preexisted)"
assert_eq "3 context7 path under CLAUDE_CONFIG_DIR" "$CASE/cfg/settings.json" "$(field "$r" .path)"
assert_eq "3 himmel-ops preexisted" false "$(field "$(row plugin himmel-ops@himmel)" .preexisted)"
assert_eq "3 nothing written under HOME/.claude" "" "$(ls "$HOME/.claude" 2>/dev/null)"
unset CLAUDE_CONFIG_DIR

fresh_env project
seed_operator_state "$HOME/.claude"
out=$(run_install --scope project); rc=$?
assert_eq "4 install rc" 0 "$rc"
r=$(row plugin context7@claude-plugins-official)
assert_eq "4 project context7 preexisted (user-scope copy does not count)" false "$(field "$r" .preexisted)"
assert_eq "4 project context7 scope" project "$(field "$r" .scope)"
assert_eq "4 project context7 cli_scope" project "$(field "$r" .cli_scope)"
assert_eq "4 project context7 path" "$CASE/cwd/.claude/settings.json" "$(field "$r" .path)"
assert_eq "4 marketplace known at user level still reads preexisted" true \
    "$(field "$(row marketplace claude-plugins-official)" .preexisted)"

fresh_env project-preseeded
mkdir -p .claude
echo '{ "enabledPlugins": { "context7@claude-plugins-official": true } }' > .claude/settings.json
out=$(run_install --scope project); rc=$?
assert_eq "5 install rc" 0 "$rc"
assert_eq "5 project context7 preexisted" true "$(field "$(row plugin context7@claude-plugins-official)" .preexisted)"

fresh_env local
out=$(run_install --scope local); rc=$?
assert_eq "6 install rc" 0 "$rc"
r=$(row plugin himmel-ops@himmel)
assert_eq "6 local scope recorded as project" project "$(field "$r" .scope)"
assert_eq "6 local cli_scope" local "$(field "$r" .cli_scope)"
assert_eq "6 local path" "$CASE/cwd/.claude/settings.local.json" "$(field "$r" .path)"

fresh_env corrupt
mkdir -p "$HOME/.claude"
echo '{ not json' > "$HOME/.claude/settings.json"
out=$(run_install --scope user); rc=$?
assert_eq "7 corrupt settings: context7 reads preexisted (unknown = keep)" true \
    "$(field "$(row plugin context7@claude-plugins-official)" .preexisted)"
}

failure_and_override_cases() {
fresh_env mktfail
out=$(STUB_MKT_FAIL="anthropics/claude-plugins-official" run_install --scope user); rc=$?
assert_eq "8 install rc" 1 "$rc"
assert_eq "8 no plugin rows" 0 "$(count_rows plugin himmel-ops@himmel)"
assert_eq "8 no row for the failed marketplace" 0 "$(count_rows marketplace claude-plugins-official)"
assert_eq "8 session ended failed" failed "$(jq -r 'select(.op == "install-end") | .status' "$LEDGER" 2>/dev/null)"

fresh_env dry
out=$(run_install --dry-run --scope user); rc=$?
assert_eq "9 dry-run rc" 0 "$rc"
if [ ! -e "$HOME/.himmel" ]; then pass "9 dry-run wrote no ledger dir"; else fail "9 dry-run wrote $HOME/.himmel"; fi
case "$out" in *"DRY: record register plugin "*) pass "9 dry-run names the plugin record" ;; *) fail "9 dry-run missing 'DRY: record register plugin'" ;; esac

fresh_env child
out=$(HIMMEL_PROVENANCE_IID=20260921T000000Z-abc123 run_install --scope user); rc=$?
assert_eq "10 install rc" 0 "$rc"
assert_eq "10 rows carry the parent's iid" 20260921T000000Z-abc123 "$(jq -r .iid "$LEDGER" | sort -u)"
assert_eq "10 no begin/end rows from the child" 0 "$(jq -c 'select(.op == "install-begin" or .op == "install-end")' "$LEDGER" | wc -l | tr -d ' ')"

fresh_env noledger
mkdir -p "$HOME/.himmel"; : > "$HOME/.himmel/provenance.jsonl"; chmod 0400 "$HOME/.himmel/provenance.jsonl"
out=$(run_install --scope user); rc=$?
if [ "$(id -u)" = 0 ]; then
    echo "SKIP 11 (root ignores file modes)"
else
    assert_eq "11 unwritable ledger: install still rc 0" 0 "$rc"
    case "$out" in *"provenance"*) pass "11 unwritable ledger is reported" ;; *) fail "11 no provenance warning in output" ;; esac
fi
chmod 0600 "$HOME/.himmel/provenance.jsonl" 2>/dev/null

fresh_env refused_override
printf '{}\n' > "$CASE/elsewhere.json"
out=$(unset HIMMEL_PLUGIN_INSTALL_TEST; run_install --scope user --settings "$CASE/elsewhere.json"); rc=$?
assert_eq "settings override refused outside tests" 2 "$rc"
case "$out" in *"--settings is only for tests"*) pass "override diagnostic" ;; *) fail "missing override diagnostic" ;; esac
assert_eq "refused override unchanged" '{}' "$(cat "$CASE/elsewhere.json")"
[ ! -e "$LEDGER" ] || fail "refused override opened a ledger"

fresh_env self_install
mkdir -p scripts/machine-setup docs/setup .claude
cp "$script" scripts/machine-setup/
ln -s "$repo_root/scripts/lib" scripts/lib
cp "$TEMPLATE" docs/setup/settings-template.json
printf '{}\n' > .claude/settings.json
out=$(
    unset HIMMEL_PLUGIN_INSTALL_TEST
    eval "$(sed -n '/^install_plugins() {/,/^}/p' "$repo_root/scripts/adopt.sh")"
    PATH="$STUB_DIR:$PATH" TARGET="$PWD" HIMMEL_ROOT="$PWD" SCOPE=project PROFILE=core DRY_RUN=0 WITH_GUARD_PLUGIN=0 install_plugins
); rc=$?
assert_eq "own checkout: install succeeds" 0 "$rc"
assert_eq "own checkout: shared settings unchanged" '{}' "$(cat .claude/settings.json)"
[ -f .claude/settings.local.json ] || fail "own checkout: no local settings"

fresh_env override
mkdir -p "$HOME/.claude"
echo '{ "enabledPlugins": { "context7@claude-plugins-official": true } }' > "$HOME/.claude/settings.json"
out=$(HIMMEL_PLUGIN_INSTALL_TEST=1 run_install --scope user --settings "$CASE/elsewhere.json"); rc=$?
assert_eq "12 install rc" 0 "$rc"
r=$(row plugin context7@claude-plugins-official)
assert_eq "12 --settings override: context7 still reads preexisted" true "$(field "$r" .preexisted)"
assert_eq "12 --settings override: path is the scope's settings file" "$HOME/.claude/settings.json" "$(field "$r" .path)"

fresh_env badregistry
mkdir -p "$HOME/.claude/plugins"
echo '{ not json' > "$HOME/.claude/plugins/installed_plugins.json"
echo '{ not json' > "$HOME/.claude/plugins/known_marketplaces.json"
out=$(run_install --scope user); rc=$?
assert_eq "13 install rc" 0 "$rc"
assert_eq "13 corrupt installed_plugins.json: plugin reads preexisted" true \
    "$(field "$(row plugin context7@claude-plugins-official)" .preexisted)"
assert_eq "13 corrupt known_marketplaces.json: marketplace reads preexisted" true \
    "$(field "$(row marketplace claude-plugins-official)" .preexisted)"

fresh_env goodregistry
mkdir -p "$HOME/.claude/plugins"
echo '{ "plugins": {} }' > "$HOME/.claude/plugins/installed_plugins.json"
echo '{}' > "$HOME/.claude/plugins/known_marketplaces.json"
out=$(run_install --scope user); rc=$?
assert_eq "14 install rc" 0 "$rc"
assert_eq "14 valid registry without the plugin: preexisted false" false \
    "$(field "$(row plugin context7@claude-plugins-official)" .preexisted)"
assert_eq "14 valid registry without the marketplace: preexisted false" false \
    "$(field "$(row marketplace claude-plugins-official)" .preexisted)"

refuse_case() {
    local label="$1" json="$2" key="$3" sha_before sha_after
    shift 3
    fresh_env "wrongshape-$label"
    mkdir -p "$HOME/.claude"
    printf '%s\n' "$json" > "$HOME/.claude/settings.json"
    sha_before=$(sha256_hex "$HOME/.claude/settings.json")
    export STUB_LOG="$CASE/claude.log"
    out=$(run_install --scope user "$@"); rc=$?
    unset STUB_LOG
    sha_after=$(sha256_hex "$HOME/.claude/settings.json")
    assert_eq "15 $label: exit code" 3 "$rc"
    case "$out" in *"$HOME/.claude/settings.json"*) pass "15 $label: message names the file" ;; *) fail "15 $label: message does not name the file: $out" ;; esac
    case "$out" in *"\"$key\""*) pass "15 $label: message names the key" ;; *) fail "15 $label: message does not name \"$key\": $out" ;; esac
    assert_eq "15 $label: settings file byte-identical" "$sha_before" "$sha_after"
    assert_eq "15 $label: no claude call made" absent "$([ -e "$CASE/claude.log" ] && echo present || echo absent)"
    assert_eq "15 $label: no install rows" 0 "$(jq -c 'select(.op == "register")' "$LEDGER" 2>/dev/null | wc -l | tr -d ' ')"
}
refuse_case enabledplugins-string '{ "enabledPlugins": "invalid" }' enabledPlugins
refuse_case marketplaces-string '{ "extraKnownMarketplaces": "invalid" }' extraKnownMarketplaces
refuse_case both-string '{ "enabledPlugins": "invalid", "extraKnownMarketplaces": "invalid" }' enabledPlugins
refuse_case enabledplugins-false '{ "enabledPlugins": false }' enabledPlugins
refuse_case enabledplugins-array '{ "enabledPlugins": [] }' enabledPlugins
refuse_case dry-run '{ "enabledPlugins": "invalid" }' enabledPlugins --dry-run

fresh_env wrongshape-override
mkdir -p "$HOME/.claude"
echo '{ "enabledPlugins": "invalid" }' > "$CASE/override.json"
out=$(HIMMEL_PLUGIN_INSTALL_TEST=1 run_install --scope user --settings "$CASE/override.json"); rc=$?
assert_eq "15 --settings override: exit code" 3 "$rc"
case "$out" in *"$CASE/override.json"*) pass "15 --settings override: message names the override" ;; *) fail "15 --settings override: message does not name it: $out" ;; esac

fresh_env nullsections
mkdir -p "$HOME/.claude"
echo '{ "enabledPlugins": null }' > "$HOME/.claude/settings.json"
out=$(run_install --scope user); rc=$?
assert_eq "15 null enabledPlugins is not a wrong shape: install rc" 0 "$rc"
}

identity_and_ownership_cases() {
fresh_env wrongshape-registry
mkdir -p "$HOME/.claude/plugins"
echo '{ "plugins": "invalid" }' > "$HOME/.claude/plugins/installed_plugins.json"
echo '"invalid"' > "$HOME/.claude/plugins/known_marketplaces.json"
out=$(run_install --scope user); rc=$?
assert_eq "16 install rc" 0 "$rc"
assert_eq "16 wrong-shape installed_plugins.json: plugin reads preexisted" true \
    "$(field "$(row plugin himmel-ops@himmel)" .preexisted)"
assert_eq "16 wrong-shape known_marketplaces.json: marketplace reads preexisted" true \
    "$(field "$(row marketplace himmel)" .preexisted)"

fresh_env goodsettings
mkdir -p "$HOME/.claude"
echo '{ "enabledPlugins": { "other@elsewhere": true }, "extraKnownMarketplaces": { "elsewhere": {} } }' > "$HOME/.claude/settings.json"
out=$(run_install --scope user); rc=$?
assert_eq "17 install rc" 0 "$rc"
assert_eq "17 valid settings without the plugin: preexisted false" false \
    "$(field "$(row plugin himmel-ops@himmel)" .preexisted)"
assert_eq "17 valid settings without the marketplace: preexisted false" false \
    "$(field "$(row marketplace himmel)" .preexisted)"

fresh_env identity
export STUB_MKT_NAME=himmel
out=$(run_install --scope user); rc=$?
unset STUB_MKT_NAME
assert_eq "19 install rc" 0 "$rc"
r=$(row plugin himmel-ops@himmel)
assert_eq "19 himmel-ops identity_v" 1 "$(field "$r" .identity_v)"
sha=$(field "$r" .post.sha)
case "$sha" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*)
    if [ "${#sha}" -eq 64 ]; then pass "19 himmel-ops post.sha is 64-hex"; else fail "19 himmel-ops post.sha wrong length: $sha"; fi ;;
  *) fail "19 himmel-ops post.sha not hex: $sha" ;;
esac
r=$(row marketplace himmel)
assert_eq "19 himmel marketplace identity_v" 1 "$(field "$r" .identity_v)"
sha=$(field "$r" .post.sha)
case "$sha" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*)
    if [ "${#sha}" -eq 64 ]; then pass "19 himmel marketplace post.sha is 64-hex"; else fail "19 himmel marketplace post.sha wrong length: $sha"; fi ;;
  *) fail "19 himmel marketplace post.sha not hex: $sha" ;;
esac

fresh_env dualscope
out=$(run_install --scope project); rc=$?
assert_eq "20 project install rc" 0 "$rc"
assert_eq "20 project himmel-ops preexisted" false "$(field "$(row plugin himmel-ops@himmel)" .preexisted)"
out=$(run_install --scope user); rc=$?
assert_eq "20 user install rc" 0 "$rc"
assert_eq "20 user himmel-ops preexisted (fresh, same round as project)" false \
    "$(field "$(row plugin himmel-ops@himmel | tail -n 1)" .preexisted)"

fresh_env dualscope-control
seed_operator_state "$HOME/.claude"
out=$(run_install --scope project); rc=$?
assert_eq "20c project install rc" 0 "$rc"
out=$(run_install --scope user); rc=$?
assert_eq "20c user install rc" 0 "$rc"
assert_eq "20c user context7 preexisted (genuinely operator-owned, control)" true \
    "$(field "$(row plugin context7@claude-plugins-official | tail -n 1)" .preexisted)"
assert_eq "20c user himmel-ops preexisted (fresh, unaffected by the control plugin)" false \
    "$(field "$(row plugin himmel-ops@himmel | tail -n 1)" .preexisted)"
}

marketplace_cases() {
fresh_env marketscope
mkdir -p "$CASE/himmel"
out=$(run_install --scope project --himmel-path "$CASE/himmel"); rc=$?
assert_eq "21 project install rc" 0 "$rc"
assert_eq "21 project himmel marketplace preexisted" false "$(field "$(row marketplace himmel)" .preexisted)"
out=$(run_install --scope user --himmel-path "$CASE/himmel"); rc=$?
assert_eq "21 user install rc" 0 "$rc"
assert_eq "21 user himmel marketplace preexisted (fresh, same round as project)" false \
    "$(field "$(row marketplace himmel | tail -n 1)" .preexisted)"

fresh_env marketscope-control
seed_operator_state "$HOME/.claude"
mkdir -p "$CASE/himmel"
out=$(run_install --scope project --himmel-path "$CASE/himmel"); rc=$?
assert_eq "21c project install rc" 0 "$rc"
out=$(run_install --scope user --himmel-path "$CASE/himmel"); rc=$?
assert_eq "21c user install rc" 0 "$rc"
assert_eq "21c user claude-plugins-official marketplace preexisted (genuinely operator-owned, control)" true \
    "$(field "$(row marketplace claude-plugins-official | tail -n 1)" .preexisted)"
assert_eq "21c user himmel marketplace preexisted (fresh, unaffected by the control marketplace)" false \
    "$(field "$(row marketplace himmel | tail -n 1)" .preexisted)"

fresh_env marketscope-stale
mkdir -p "$CASE/himmel"
out=$(run_install --scope user --himmel-path "$CASE/himmel"); rc=$?
assert_eq "22 first install rc" 0 "$rc"
assert_eq "22 first install himmel marketplace preexisted (ours)" false \
    "$(field "$(row marketplace himmel)" .preexisted)"

# shellcheck source=scripts/lib/provenance.sh
. "$repo_root/scripts/lib/provenance.sh"
# shellcheck source=scripts/lib/provenance-read.sh
. "$repo_root/scripts/lib/provenance-read.sh"
prov_read_load
prov_read_session_begin wet --scope user
rm -f "$HOME/.claude/plugins/known_marketplaces.json"
PATH="$STUB_DIR:$PATH" "$STUB_DIR/claude" plugin marketplace add "$CASE/himmel" >/dev/null 2>&1

out=$(run_install --scope user --himmel-path "$CASE/himmel"); rc=$?
assert_eq "22 second install rc" 0 "$rc"
assert_eq "22 user himmel marketplace preexisted (operator re-added after an uninstall — kept, not claimed as ours)" true \
    "$(field "$(row marketplace himmel | tail -n 1)" .preexisted)"

TEMPLATE_AU="$TMP/settings-template-au.json"
jq '.extraKnownMarketplaces |= with_entries(.value.autoUpdate = true)' "$TEMPLATE" > "$TEMPLATE_AU"
jrow() {
    jq -c --arg p "$1" --arg u "$2" 'select(.kind == "json-key" and .path == $p and .unit == $u)' "$LEDGER" 2>/dev/null
}

fresh_env au-preexisting
mkdir -p "$CASE/himmel"
seed_operator_state "$HOME/.claude"
pre_entry=$(jq -c '.extraKnownMarketplaces["claude-plugins-official"]' "$HOME/.claude/settings.json")
out=$(STUB_MKT_SETTINGS=1 PATH="$STUB_DIR:$PATH" bash "$script" --template "$TEMPLATE_AU" --himmel-path "$CASE/himmel" --scope user 2>&1); rc=$?
assert_eq "23 install rc" 0 "$rc"
assert_eq "23 operator's own marketplace entry left byte-identical (no autoUpdate patch)" "$pre_entry" \
    "$(jq -c '.extraKnownMarketplaces["claude-plugins-official"]' "$HOME/.claude/settings.json")"
assert_eq "23 control: the entry himmel's add created still gets autoUpdate" true \
    "$(jq -r '.extraKnownMarketplaces.himmel.autoUpdate' "$HOME/.claude/settings.json")"

fresh_env proj-entries
mkdir -p "$CASE/himmel"
seed_operator_state "$HOME/.claude"
out=$(STUB_MKT_SETTINGS=1 PATH="$STUB_DIR:$PATH" bash "$script" --template "$TEMPLATE_AU" --himmel-path "$CASE/himmel" --scope project 2>&1); rc=$?
PS="$CASE/cwd/.claude/settings.json"
assert_eq "24 install rc" 0 "$rc"
assert_eq "24 marketplace itself still reads preexisted (known at user level)" true \
    "$(field "$(row marketplace claude-plugins-official)" .preexisted)"
r=$(jrow "$PS" /extraKnownMarketplaces/claude-plugins-official)
assert_eq "24 project entry for the pre-existing marketplace: one create row" create "$(field "$r" .op)"
assert_eq "24 project entry row pre is absent" absent "$(field "$r" .pre.state)"
r=$(jrow "$PS" /extraKnownMarketplaces)
assert_eq "24 extraKnownMarketplaces container: create row, pre absent" "create absent" "$(field "$r" '.op + " " + .pre.state')"
r=$(jrow "$PS" /enabledPlugins)
assert_eq "24 enabledPlugins container: create row, pre absent" "create absent" "$(field "$r" '.op + " " + .pre.state')"
assert_eq "24 control: no entry row for a marketplace himmel's own add created" "" \
    "$(jrow "$PS" /extraKnownMarketplaces/himmel)"

fresh_env proj-preexisting
mkdir -p "$CASE/himmel" .claude
seed_operator_state "$HOME/.claude"
echo '{ "enabledPlugins": {}, "extraKnownMarketplaces": { "claude-plugins-official": { "source": { "source": "github", "repo": "anthropics/claude-plugins-official" } } } }' > .claude/settings.json
pre_entry=$(jq -c '.extraKnownMarketplaces["claude-plugins-official"]' .claude/settings.json)
out=$(STUB_MKT_SETTINGS=1 PATH="$STUB_DIR:$PATH" bash "$script" --template "$TEMPLATE_AU" --himmel-path "$CASE/himmel" --scope project 2>&1); rc=$?
PS="$CASE/cwd/.claude/settings.json"
assert_eq "25 install rc" 0 "$rc"
assert_eq "25 control: no container or entry rows when all pre-existed" "" \
    "$(jrow "$PS" /extraKnownMarketplaces)$(jrow "$PS" /enabledPlugins)$(jrow "$PS" /extraKnownMarketplaces/claude-plugins-official)"
assert_eq "25 pre-existing project entry left byte-identical" "$pre_entry" \
    "$(jq -c '.extraKnownMarketplaces["claude-plugins-official"]' "$PS")"
}

groups=(scopes failures ownership marketplaces)
pids=()
for group in "${groups[@]}"; do
    (
        case "$group" in
            scopes) scope_cases ;;
            failures) failure_and_override_cases ;;
            ownership) identity_and_ownership_cases ;;
            marketplaces) marketplace_cases ;;
            *) exit 1 ;;
        esac
        printf '%d\n' "$FAILED" > "$TMP/$group.failures"
    ) > "$TMP/$group.log" 2>&1 &
    pids+=("$!")
done

for i in "${!groups[@]}"; do
    group=${groups[$i]}
    wait "${pids[$i]}"; rc=$?
    cat "$TMP/$group.log"
    if [ "$rc" -eq 0 ] && read -r failures < "$TMP/$group.failures"; then
        FAILED=$((FAILED + failures))
    else
        fail "$group did not finish"
    fi
done

if [ "$(real_ledger_sha)" = "$REAL_LEDGER_BEFORE" ]; then
    pass "18 the real ~/.himmel ledger is untouched by this suite"
else
    fail "18 the real ~/.himmel ledger changed during this suite (a case leaked out of its scratch HOME)"
fi

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"; exit 0
else
    echo "$FAILED FAILURE(S)"; exit 1
fi

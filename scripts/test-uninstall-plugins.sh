#!/usr/bin/env bash
# Platform guard: bash suite for the shell uninstaller and its stateful CLI
# stub; this tests the bash implementation directly.
set -uo pipefail

CLI="$(cd "$(dirname "$0")" && pwd)/machine-setup/uninstall-plugins.sh"

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_has() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *)
            echo "FAIL $label — output missing: $needle"
            FAILED=$((FAILED + 1))
            ;;
    esac
}

assert_not_has() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*)
            echo "FAIL $label — output unexpectedly contains: $needle"
            FAILED=$((FAILED + 1))
            ;;
        *) echo "PASS $label" ;;
    esac
}


FAILED=0
TMP=$(mktemp -d "${TMPDIR:-/tmp}/uninstall-plugins-suite.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
stub_state() {
    mkdir -p "$TMP/$1/home" || exit 1
    export HOME="$TMP/$1/home"
    export CLAUDE_CALL_LOG="$TMP/$1/claude.log"
    export STUB_PLUGINS_JSON="$TMP/$1/plugins.json"
    export STUB_MARKETPLACES_JSON="$TMP/$1/marketplaces.json"
}
export STUB_FAIL_IDS="" STUB_ADD_NAME="himmel"
cat > "$TMP/bin/claude" <<'STUB_EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CLAUDE_CALL_LOG"
if [[ ${STUB_PROBE_REPORT:-} == 1 ]]; then
    printf 'unexpected CLI output: %s\n' "$*" 2>/dev/null >&3 || :
fi
json_list() {
    if [ ! -s "$1" ]; then echo '[]'
    elif [ "$(cat "$1")" = "DEGRADED" ]; then exit 1
    else cat "$1"
    fi
}
case "$*" in
    'plugin list --json') json_list "$STUB_PLUGINS_JSON" ;;
    'plugin marketplace list --json') json_list "$STUB_MARKETPLACES_JSON" ;;
    'plugin uninstall '* )
        [ "$#" -eq 5 ] && [ "$4" = '--scope' ] || exit 2
        if grep -qxF -- "$3" <<< "${STUB_FAIL_IDS:-}"; then exit 1; fi
        if [ "$(cat "$STUB_PLUGINS_JSON")" != DEGRADED ]; then
            jq --arg id "$3" --arg scope "$5" '[.[] | select(.id != $id or .scope != $scope)]' \
                "$STUB_PLUGINS_JSON" > "$STUB_PLUGINS_JSON.next"
            mv "$STUB_PLUGINS_JSON.next" "$STUB_PLUGINS_JSON"
        fi
        ;;
    'plugin marketplace remove '* )
        [ "$#" -eq 6 ] && [ "$5" = '--scope' ] || exit 2
        if grep -qxF -- "$4" <<< "${STUB_FAIL_IDS:-}"; then echo "no write access to the marketplace folder" >&2; exit 1; fi
        if grep -qxF -- "$4" <<< "${STUB_UNDECLARED_IDS:-}"; then echo "Marketplace '$4' is not declared in $6 settings" >&2; exit 1; fi
        # WHY: a row may carry a scope; only that scope's row is
        # removed. Rows without a scope keep the older remove-by-name behaviour.
        jq --arg name "$4" --arg scope "$6" '[.[] | select(.name != $name or (.scope // $scope) != $scope)]' \
            "$STUB_MARKETPLACES_JSON" > "$STUB_MARKETPLACES_JSON.next"
        mv "$STUB_MARKETPLACES_JSON.next" "$STUB_MARKETPLACES_JSON"
        ;;
    'plugin marketplace add '* )
        [ "$#" -eq 6 ] && [ "$5" = '--scope' ] || exit 2
        jq --arg name "${STUB_ADD_NAME:-himmel}" '. + [{name: $name}]' \
            "$STUB_MARKETPLACES_JSON" > "$STUB_MARKETPLACES_JSON.next"
        mv "$STUB_MARKETPLACES_JSON.next" "$STUB_MARKETPLACES_JSON"
        ;;
    *) exit 2 ;;
esac
STUB_EOF
chmod 755 "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH"
TEMPLATE="$TMP/template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": {
    "handover@himmel": true, "ops@himmel": true,
    "review@claude-plugins-official": true, "notes@obsidian-skills": true,
    "extra@himmel": true, "spare@himmel": true
  },
  "extraKnownMarketplaces": {
    "obsidian-skills": {"source": {"source":"github", "repo":"kepano/obsidian-skills"}},
    "himmel": {"source": {"source":"directory", "path":"<himmel-path>/marketplace"}},
    "claude-plugins-official": {"source": {"source":"github", "repo":"anthropics/claude-plugins-official"}}
  }
}
JSON
reset_case() {
    : > "$CLAUDE_CALL_LOG"
    printf '[]\n' > "$STUB_PLUGINS_JSON"
    printf '[{"name":"himmel"},{"name":"obsidian-skills"},{"name":"claude-plugins-official"}]\n' > "$STUB_MARKETPLACES_JSON"
    STUB_FAIL_IDS=""
}
run_case() {
    out=$(bash "$CLI" --template "$TEMPLATE" "$@" 2>&1); rc=$?
    calls=$(cat "$CLAUDE_CALL_LOG")
}

removal_cases() {
local FAILED=0
stub_state removal
reset_case
jq -n --arg p "$PWD" '["handover@himmel", "notes@obsidian-skills", "review@claude-plugins-official"]
    | map({id:., scope:"project", projectPath:$p})' > "$STUB_PLUGINS_JSON"
run_case
assert_rc "P1 project plugins removed" 0 "$rc"
for spec in handover@himmel notes@obsidian-skills review@claude-plugins-official; do
    assert_has "P1 $spec uses project scope" "plugin uninstall $spec --scope project" "$calls"
    assert_not_has "P1 $spec never uninstalls at user scope" "plugin uninstall $spec --scope user" "$calls"
done
assert_has "P1 marketplace also tries install-profile scope" 'plugin marketplace remove himmel --scope user' "$calls"

reset_case
mkdir -p "$TMP/local-other"
jq -n --arg here "$PWD" --arg other "$TMP/local-other" '[
    {id:"handover@himmel",scope:"local",projectPath:$here},
    {id:"ops@himmel",scope:"local",projectPath:$other}
]' > "$STUB_PLUGINS_JSON"
run_case --plugins-only
if [ "$rc" -eq 0 ] && grep -qxF 'plugin uninstall handover@himmel --scope local' <<< "$calls" &&
    ! grep -qF 'plugin uninstall ops@himmel' <<< "$calls"; then
    echo 'ok - P1b local selection keeps other projects and removes current project'
else
    echo 'FAIL - P1b: local selection crossed projects or missed current project'; FAILED=$((FAILED + 1))
fi

reset_case
printf '[{"id":"handover@himmel","scope":"user"},{"id":"ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case
assert_rc "P2 clean subset exits 0" 0 "$rc"
assert_rc "P2 exactly two uninstalls" 2 "$(grep -c '^plugin uninstall ' "$CLAUDE_CALL_LOG")"
assert_rc "P2 four absent-template notes" 4 "$(printf '%s\n' "$out" | grep -c 'note: .* — not installed, nothing to remove')"
assert_has "P2 roll-up" '2 installed plugin(s) targeted; 4 template entry(ies) not installed' "$out"

reset_case
printf '[{"id":"handover@himmel","scope":"user"},{"id":"ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
STUB_FAIL_IDS='ops@himmel'
run_case
assert_rc "P3 failed plugin exits 1" 1 "$rc"
assert_has "P3 dependent marketplace blocked" 'SKIP: marketplace himmel' "$out"
assert_not_has "P3 marketplace not stranded" 'plugin marketplace remove himmel' "$calls"
assert_has "P3 independent marketplace removed" 'plugin marketplace remove obsidian-skills' "$calls"

reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[]\n' > "$STUB_MARKETPLACES_JSON"
run_case
assert_rc "P4 repair succeeds" 0 "$rc"
add_line=$(grep -n '^plugin marketplace add ' "$CLAUDE_CALL_LOG" | cut -d: -f1)
uninstall_line=$(grep -n '^plugin uninstall handover@himmel ' "$CLAUDE_CALL_LOG" | cut -d: -f1)
if [ -n "$add_line" ] && [ -n "$uninstall_line" ] && [ "$add_line" -lt "$uninstall_line" ]; then
    echo 'PASS P4 repair precedes uninstall'
else
    echo 'FAIL P4 repair did not precede uninstall'; FAILED=$((FAILED + 1))
fi
assert_has "P4 transient removed" 'plugin marketplace remove himmel --scope user' "$calls"
assert_has "P4 cleanup reported" 'repair: removed transient marketplace himmel' "$out"

reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[]\n' > "$STUB_MARKETPLACES_JSON"
STUB_FAIL_IDS='himmel'
run_case
if [ "$rc" -ne 0 ] && grep -qF 'WARN: could not remove transient marketplace himmel' <<< "$out"; then
    echo 'ok - P4b transient cleanup failure exits nonzero and warns'
else
    echo 'FAIL - P4b: transient cleanup failure did not exit nonzero and warn'; FAILED=$((FAILED + 1))
fi

reset_case
printf 'DEGRADED\n' > "$STUB_PLUGINS_JSON"
run_case
assert_rc "P5 successful degraded uninstalls still block marketplaces" 1 "$rc"
assert_has "P5 fallback warning" "WARN: \`claude plugin list --json\` unavailable — falling back to the template set at scope user" "$out"
assert_rc "P5 all six template plugins attempted" 6 "$(grep -c '^plugin uninstall .* --scope user$' "$CLAUDE_CALL_LOG")"
for spec in handover@himmel ops@himmel review@claude-plugins-official notes@obsidian-skills extra@himmel spare@himmel; do
    assert_has "P5 $spec uses user scope" "plugin uninstall $spec --scope user" "$calls"
done
assert_not_has "P5 no marketplace removals" 'plugin marketplace remove' "$calls"
assert_not_has "P5 output carries no internal id" "HIMMEL-" "$out"
assert_has "P5 skip names enumeration failure" 'SKIP: marketplace himmel — cannot verify remaining plugins (enumeration unavailable); removing it could strand plugins' "$out"

reset_case
printf 'DEGRADED\n' > "$STUB_PLUGINS_JSON"
STUB_FAIL_IDS='handover@himmel'
run_case
assert_rc "P5b failed degraded run exits 1" 1 "$rc"
assert_not_has "P5b no marketplace removals" 'plugin marketplace remove' "$calls"
assert_not_has "P5b output carries no internal id" "HIMMEL-" "$out"
assert_has "P5b skip names the cause" 'SKIP: marketplace himmel — cannot verify remaining plugins (enumeration unavailable); removing it could strand plugins' "$out"

reset_case
printf 'DEGRADED\n' > "$STUB_PLUGINS_JSON"
run_case --marketplaces-only
if [ "$rc" -eq 1 ] && ! grep -qF 'plugin marketplace remove' <<< "$calls" &&
    grep -qF 'SKIP: marketplace himmel — cannot verify remaining plugins (enumeration unavailable); removing it could strand plugins' <<< "$out" &&
    ! grep -qF 'proceeding with marketplace removal' <<< "$out"; then
    echo 'ok - P5c degraded marketplaces-only refuses unverified removal'
else
    echo 'FAIL - P5c: degraded marketplaces-only removed without plugin-phase evidence'; FAILED=$((FAILED + 1))
fi

reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case --plugins-only
assert_rc "P6 plugins-only exits 0" 0 "$rc"
assert_has "P6 plugins-only uninstalls" 'plugin uninstall handover@himmel' "$calls"
assert_not_has "P6 plugins-only keeps marketplaces" 'plugin marketplace remove' "$calls"
reset_case
run_case --marketplaces-only
assert_rc "P6 marketplaces-only exits 0" 0 "$rc"
assert_has "P6 marketplaces-only removes" 'plugin marketplace remove himmel' "$calls"
assert_not_has "P6 marketplaces-only never uninstalls" 'plugin uninstall' "$calls"
run_case --plugins-only --marketplaces-only
assert_rc "P6 conflicting phases rejected" 2 "$rc"
return "$FAILED"
}
removal_cases &
removal_pid=$!

stub_state preview
reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case --dry-run
assert_has "P7 dry-run prints commands" 'DRY:' "$out"
assert_not_has "P7 no uninstall mutation" 'plugin uninstall' "$calls"
assert_not_has "P7 no marketplace mutation" 'plugin marketplace remove' "$calls"

for preview_case in P7b P7c; do
    reset_case
    printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
    if [ "$preview_case" = P7b ]; then
        preview_label="full dry-run"
        run_case --dry-run
    else
        preview_label="marketplaces-only dry-run with handoff"
        run_case --plugins-only --dry-run --scope-map "$TMP/preview-scope-map"
        assert_rc "P7c simulated plugin phase writes exact handoff" 0 "$rc"
        run_case --marketplaces-only --dry-run --scope-map "$TMP/preview-scope-map"
    fi
    if [ "$rc" -eq 0 ] && ! grep -qF 'SKIP:' <<< "$out" &&
        grep -qF 'DRY: claude plugin marketplace remove himmel' <<< "$out" &&
        ! grep -qF 'plugin marketplace remove' <<< "$calls"; then
        echo "ok - $preview_case $preview_label previews marketplace removal"
    else
        echo "FAIL - $preview_case: $preview_label blocked marketplace preview"; FAILED=$((FAILED + 1))
    fi
done
reset_case
jq -n --arg p "$(pwd -P)" '[{id:"handover@himmel",scope:"project",projectPath:$p}]' > "$STUB_PLUGINS_JSON"
run_case --dry-run
preview_rc=$rc
mkdir -p "$TMP/dry-other"
jq -n --arg here "$PWD" --arg other "$TMP/dry-other" '[
    {id:"handover@himmel",scope:"project",projectPath:$here},
    {id:"handover@himmel",scope:"project",projectPath:$other}
]' > "$STUB_PLUGINS_JSON"
run_case --dry-run
if [ "$preview_rc" -eq 0 ] && [ "$rc" -eq 1 ] && grep -qF 'SKIP: marketplace himmel' <<< "$out" &&
    ! grep -qF 'DRY: claude plugin marketplace remove himmel' <<< "$out"; then
    echo 'ok - P7d dry-run discounts current project but keeps other-project blocker'
else
    echo 'FAIL - P7d: dry-run did not distinguish current and other projects'; FAILED=$((FAILED + 1))
fi

reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[{"name":"himmel"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case --marketplaces-only --dry-run
assert_rc "P7e standalone marketplace preview blocks" 1 "$rc"
assert_has "P7e installed dependency blocks preview" 'SKIP: marketplace himmel — 1 plugin(s) sourced from it are still installed' "$out"
assert_not_has "P7e dependent marketplace removal not previewed" 'DRY: claude plugin marketplace remove' "$out"
assert_not_has "P7e preview makes no marketplace removals" 'plugin marketplace remove' "$calls"

reset_case
mkdir -p "$TMP/other-project"
ln -s "$PWD" "$TMP/project-link"
jq -n --arg here "$PWD" --arg alias "$TMP/project-link" --arg other "$TMP/other-project" --arg gone "$TMP/gone" '[
    {id:"handover@himmel",scope:"project",projectPath:$here},
    {id:"handover@himmel",scope:"project",projectPath:$alias},
    {id:"ops@himmel",scope:"project",projectPath:$other},
    {id:"extra@himmel",scope:"project",projectPath:$gone},
    {id:"foreign@unowned",scope:"user"},
    {id:"disabled@himmel",scope:"local",projectPath:$here,enabled:false}
]' > "$STUB_PLUGINS_JSON"
run_case --plugins-only
assert_rc "canonical selection exits 0" 0 "$rc"
assert_rc "canonical selection targets two unique pairs" 2 "$(grep -c '^plugin uninstall ' "$CLAUDE_CALL_LOG")"
assert_has "disabled installed plugin still targeted" 'plugin uninstall disabled@himmel --scope local' "$calls"
assert_not_has "other project untouched" 'plugin uninstall ops@himmel' "$calls"
assert_not_has "missing project untouched" 'plugin uninstall extra@himmel' "$calls"
assert_not_has "unowned plugin untouched" 'plugin uninstall foreign@unowned' "$calls"

reset_case
jq -n --arg p "$(pwd -P)" '[{id:"handover@himmel",scope:"project",projectPath:$p}]' > "$STUB_PLUGINS_JSON"
printf '[]\n' > "$STUB_MARKETPLACES_JSON"
STUB_FAIL_IDS='handover@himmel'
run_case --plugins-only
assert_rc "failed repair run preserves rc" 1 "$rc"
assert_has "failed repair run cleans transient" 'plugin marketplace remove himmel --scope project' "$calls"

P8_TEMPLATE="$TMP/p8-template.json"
cat > "$P8_TEMPLATE" <<'JSON'
{
  "enabledPlugins": {"a@m1": true, "b@m2": true},
  "extraKnownMarketplaces": {
    "m1": {"source": {"source":"github", "repo":"example/m1"}},
    "m2": {"source": {"source":"github", "repo":"example/m2"}}
  }
}
JSON
TEMPLATE="$P8_TEMPLATE"
P8_SCOPE_MAP="$TMP/p8-scope-map"
printf 'm1\tproject\n' > "$P8_SCOPE_MAP"
reset_case
printf '[{"id":"b@m2","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[{"name":"m1"},{"name":"m2"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case --plugins-only --scope-map "$P8_SCOPE_MAP"
assert_rc "P8 first retry merge exits 0" 0 "$rc"
assert_rc "P8 preserves prior project scope" 1 "$(grep -xcF $'m1\tproject' "$P8_SCOPE_MAP")"
assert_rc "P8 records new user scope" 1 "$(grep -xcF $'m2\tuser' "$P8_SCOPE_MAP")"
printf '[{"id":"b@m2","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case --plugins-only --scope-map "$P8_SCOPE_MAP"
assert_rc "P8 duplicate retry exits 0" 0 "$rc"
assert_rc "P8 deduplicates repeated scope record" 1 "$(grep -xcF $'m2\tuser' "$P8_SCOPE_MAP")"
printf 'm1\tproject\nm2\tuser\nb@m2\tuser\n' > "$TMP/p8-expected-scope-map"
cmp -s "$TMP/p8-expected-scope-map" "$P8_SCOPE_MAP"; p8_map_rc=$?
assert_rc "P8 keeps prior records before current records" 0 "$p8_map_rc"
printf 'the user index\n' > "$TMP/p43-index"
printf '[{"id":"b@m2","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
INDEX_PATH="$TMP/p43-index" run_case --plugins-only --scope-map "$TMP/p43-index"
assert_rc "RED43 scope map is the search index: the index is untouched" 1 "$(grep -cxF 'the user index' "$TMP/p43-index")"
assert_rc "RED43 scope map is the search index: nothing is appended" 1 "$(wc -l < "$TMP/p43-index" | tr -d ' ')"
unset INDEX_PATH
mkdir -p "$TMP/xdg43/qmd"
printf 'the user index\n' > "$TMP/p43-default"
ln -s "$TMP/p43-default" "$TMP/xdg43/qmd/index.sqlite"
printf '[{"id":"b@m2","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
XDG_CACHE_HOME="$TMP/xdg43" run_case --plugins-only --scope-map "$TMP/p43-default"
assert_rc "RED43 scope map is the default index: nothing is appended" 1 "$(wc -l < "$TMP/p43-default" | tr -d ' ')"
printf 'the user index\n' > "$TMP/p43-reindex"
printf '[{"id":"b@m2","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
QMD_INDEX_PATH="$TMP/p43-reindex" run_case --plugins-only --scope-map "$TMP/p43-reindex"
assert_rc "RED43 scope map is the reindex database: nothing is appended" 1 "$(wc -l < "$TMP/p43-reindex" | tr -d ' ')"

TEMPLATE="$TMP/template.json"
reset_case
printf '[{"id":"personal@claude-plugins-official","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case --plugins-only
assert_rc "P9 foreign plugin exits 0" 0 "$rc"
assert_not_has "P9 foreign plugin never uninstalled" 'plugin uninstall personal@claude-plugins-official' "$calls"
assert_has "P9 foreign plugin noted" "  note: personal@claude-plugins-official — installed from claude-plugins-official but not named by himmel's template; left installed" "$out"

reset_case
printf '[{"id":"personal@claude-plugins-official","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
STUB_FAIL_IDS='personal@claude-plugins-official'
run_case
assert_rc "P10 foreign dependency exits 0" 0 "$rc"
assert_has "P10 foreign marketplace kept" '  keep: marketplace claude-plugins-official' "$out"
assert_not_has "P10 foreign marketplace never removed" 'plugin marketplace remove claude-plugins-official' "$calls"
assert_has "P10 no blocked marketplaces" '0 blocked marketplace removal(s)' "$out"

reset_case
printf '[{"id":"review@claude-plugins-official","scope":"user"},{"id":"personal@claude-plugins-official","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
STUB_FAIL_IDS='review@claude-plugins-official'
run_case
assert_rc "P11 owned failure exits 1" 1 "$rc"
assert_has "P11 owned uninstall attempted" 'plugin uninstall review@claude-plugins-official --scope user' "$calls"
assert_has "P11 owned dependency blocks marketplace" 'SKIP: marketplace claude-plugins-official' "$out"
assert_not_has "P11 blocked marketplace never removed" 'plugin marketplace remove claude-plugins-official' "$calls"
assert_has "P11 one blocked marketplace" '1 blocked marketplace removal(s)' "$out"

TEMPLATE="$TMP/p12-template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": {"a@m1": true, "b@m1": true},
  "extraKnownMarketplaces": {
    "m1": {"source": {"source":"github", "repo":"example/m1"}}
  }
}
JSON
reset_case
jq -n --arg p "$(pwd -P)" '[{id:"a@m1",scope:"project",projectPath:$p},{id:"b@m1",scope:"user"}]' > "$STUB_PLUGINS_JSON"
printf '[{"name":"m1"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case
assert_rc "P12 both scopes exit 0" 0 "$rc"
assert_rc "P12 marketplace removed once at project scope" 1 "$(grep -xcF 'plugin marketplace remove m1 --scope project' "$CLAUDE_CALL_LOG")"
assert_rc "P12 marketplace removed once at user scope" 1 "$(grep -xcF 'plugin marketplace remove m1 --scope user' "$CLAUDE_CALL_LOG")"

TEMPLATE="$TMP/template.json"
run_case_ledger() {
    local ledger="$1"; shift
    out=$(bash "$CLI" --template "$TEMPLATE" --ledger-owned "$ledger" "$@" 2>&1); rc=$?
    calls=$(cat "$CLAUDE_CALL_LOG")
}

LEDGER1="$TMP/ledger1.tsv"
printf 'plugin\thimmel-ops@himmel\tuser\n' > "$LEDGER1"
reset_case
printf '[{"id":"context7@claude-plugins-official","scope":"user"},{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case_ledger "$LEDGER1" --plugins-only
assert_rc "L1 ledger-owned run exits 0" 0 "$rc"
assert_has "L1 listed plugin uninstalled" 'plugin uninstall himmel-ops@himmel --scope user' "$calls"
assert_not_has "L1 unlisted template plugin kept" 'plugin uninstall context7@claude-plugins-official' "$calls"

LEDGER2="$TMP/ledger2.tsv"
printf 'plugin\thimmel-ops@himmel\tuser\nmarketplace\tclaude-plugins-official\tuser\n' > "$LEDGER2"
reset_case
printf '[{"id":"context7@claude-plugins-official","scope":"user"},{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[{"name":"claude-plugins-official"}]\n' > "$STUB_MARKETPLACES_JSON"
STUB_PROBE_REPORT=1 run_case_ledger "$LEDGER2" --plugins-only --report-kept 3>"$TMP/kept.json"
assert_rc "L2 ledger-owned run exits 0" 0 "$rc"
assert_has "L2 owned uninstall ran" 'plugin uninstall himmel-ops@himmel --scope user' "$calls"
jq -se 'length == 1 and (.[0] | map(.id) == ["context7@claude-plugins-official"])' "$TMP/kept.json" >/dev/null
assert_rc "L2 only the helper can write to the kept report" 0 "$?"
assert_has "L2 foreign note reads 'no ledger row claims it'" "note: context7@claude-plugins-official — installed from claude-plugins-official but no ledger row claims it; left installed" "$out"

LEDGER3="$TMP/ledger3.tsv"
printf 'plugin\thimmel-ops@himmel\tuser\nmarketplace\thimmel\tproject\n' > "$LEDGER3"
reset_case
printf '[{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[{"name":"himmel"},{"name":"obsidian-skills"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case_ledger "$LEDGER3"
assert_rc "L3 ledger-owned run exits 0" 0 "$rc"
assert_has "L3 listed marketplace removed at recorded cli_scope" 'plugin marketplace remove himmel --scope project' "$calls"
assert_not_has "L3 unlisted template marketplace kept" 'plugin marketplace remove obsidian-skills' "$calls"

LEDGER_EMPTY="$TMP/ledger-empty.tsv"
: > "$LEDGER_EMPTY"
reset_case
printf '[{"id":"handover@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
printf '[{"name":"himmel"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case_ledger "$LEDGER_EMPTY"
assert_rc "L4 empty ledger exits 0" 0 "$rc"
assert_not_has "L4 empty ledger uninstalls nothing" 'plugin uninstall' "$calls"
assert_not_has "L4 empty ledger removes no marketplace" 'plugin marketplace remove' "$calls"

LEDGER_BAD="$TMP/ledger-bad.tsv"
printf 'widget\tfoo\tuser\n' > "$LEDGER_BAD"
run_case_ledger "$LEDGER_BAD"
assert_rc "L5 bad ledger row kind exits 2" 2 "$rc"

reset_case
printf '[{"id":"handover@himmel","scope":"user"},{"id":"ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case
assert_rc "L6 no-flag behaviour unchanged (rc)" 0 "$rc"
assert_has "L6 no-flag behaviour unchanged (uninstalls)" 'plugin uninstall handover@himmel --scope user' "$calls"

LEDGER6B="$TMP/ledger6b.tsv"
printf 'plugin\there@himmel\tproject\t%s\nplugin\tother@himmel\tproject\t%s\n' "$(pwd -P)" "$TMP/project-a" > "$LEDGER6B"
reset_case
printf 'DEGRADED' > "$STUB_PLUGINS_JSON"
run_case_ledger "$LEDGER6B" --plugins-only
assert_has "L6b listing unavailable: this project's recorded plugin uninstalled" 'plugin uninstall here@himmel --scope project' "$calls"
assert_not_has "L6b listing unavailable: another project's record removes nothing here" 'plugin uninstall other@himmel' "$calls"

LEDGER7="$TMP/ledger7.tsv"
printf 'plugin\thimmel-ops@himmel\tproject\nmarketplace\thimmel\tproject\n' > "$LEDGER7"
reset_case
jq -n --arg p "$(pwd -P)" '[{id:"himmel-ops@himmel",scope:"user"},{id:"himmel-ops@himmel",scope:"project",projectPath:$p}]' > "$STUB_PLUGINS_JSON"
run_case_ledger "$LEDGER7" --plugins-only
assert_rc "L7 exits 0" 0 "$rc"
assert_has "L7 recorded project-scope plugin uninstalled" 'plugin uninstall himmel-ops@himmel --scope project' "$calls"
assert_not_has "L7 pre-existing user-scope plugin kept" 'plugin uninstall himmel-ops@himmel --scope user' "$calls"
assert_has "L7 user-scope copy noted as unclaimed" "note: himmel-ops@himmel — installed from himmel but no ledger row claims it; left installed" "$out"

LEDGER8="$TMP/ledger8.tsv"
printf 'plugin\thimmel-ops@himmel\t\n' > "$LEDGER8"
reset_case
printf '[{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$STUB_PLUGINS_JSON"
run_case_ledger "$LEDGER8" --plugins-only
assert_rc "L8 exits 0" 0 "$rc"
assert_not_has "L8 scope-less ledger row uninstalls nothing" 'plugin uninstall' "$calls"

reset_case
printf 'DEGRADED\n' > "$STUB_PLUGINS_JSON"
run_case_ledger "$LEDGER7" --plugins-only
assert_has "L9 degraded list falls back to the recorded scope" 'plugin uninstall himmel-ops@himmel --scope project' "$calls"
assert_not_has "L9 degraded list never uses the fallback scope" 'plugin uninstall himmel-ops@himmel --scope user' "$calls"

LEDGER10="$TMP/ledger10.tsv"
printf 'marketplace\thimmel\tproject\n' > "$LEDGER10"
reset_case
printf '[{"name":"himmel","scope":"user"},{"name":"himmel","scope":"project"}]\n' > "$STUB_MARKETPLACES_JSON"
run_case_ledger "$LEDGER10" --marketplaces-only
assert_rc "L10 exits 0" 0 "$rc"
assert_has "L10 recorded project-scope marketplace removed" 'plugin marketplace remove himmel --scope project' "$calls"
assert_not_has "L10 fallback user scope never removed" 'plugin marketplace remove himmel --scope user' "$calls"
assert_not_has "L10 no sweep of scopes the ledger did not record" 'trying' "$out"
assert_has "L10 user-scope registration survives" '"scope": "user"' "$(jq '.' "$STUB_MARKETPLACES_JSON")"
assert_not_has "L10 project-scope registration gone" '"scope": "project"' "$(jq '.' "$STUB_MARKETPLACES_JSON")"

reset_case
printf '[{"name":"himmel","scope":"project"}]\n' > "$STUB_MARKETPLACES_JSON"
STUB_FAIL_IDS='himmel'
run_case_ledger "$LEDGER10" --marketplaces-only
assert_rc "L11 failed recorded-scope removal exits 1" 1 "$rc"
assert_has "L11 and shows why" 'no write access to the marketplace folder' "$out"
reset_case
STUB_FAIL_IDS='himmel'
err=$(bash "$CLI" --template "$TEMPLATE" --ledger-owned "$LEDGER10" --marketplaces-only 2>&1 >/dev/null)
assert_has "L11 on the error output" 'no write access to the marketplace folder' "$err"

LEDGER12="$TMP/ledger12.tsv"
printf 'marketplace\thimmel\tuser\nmarketplace\tobsidian-skills\tuser\n' > "$LEDGER12"
reset_case
export STUB_UNDECLARED_IDS=himmel
run_case_ledger "$LEDGER12" --marketplaces-only
unset STUB_UNDECLARED_IDS
assert_rc "L12 a marketplace the settings no longer declare does not fail the step" 0 "$rc"
assert_has "L12 it is skipped with a note" 'note: marketplace himmel — no longer declared in user settings' "$out"
assert_has "L12 what Claude still lists is named as maybe the user's, with what the command does" 'it may be yours. If nothing of yours uses it, this removes it from every scope: claude plugin marketplace remove himmel' "$out"
assert_not_has "L12 and is not put down to another scope" 'a registration at a scope the ledger did not record' "$out"
assert_not_has "L12 the declared one goes without a note" 'note: marketplace obsidian-skills — no longer declared' "$out"
assert_not_has "L12 and is removed" 'obsidian-skills' "$(cat "$STUB_MARKETPLACES_JSON")"

wait "$removal_pid" || FAILED=$((FAILED + $?))
echo ""
if [ "$FAILED" -eq 0 ]; then echo 'ALL PASS'; else echo "$FAILED FAILURE(S)"; fi
exit $((FAILED > 0))

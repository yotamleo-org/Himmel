#!/usr/bin/env bash
# test-remove-retired-plugin.sh — hermetic tests for
# scripts/machine-setup/remove-retired-plugin.sh.
# Usage: bash scripts/machine-setup/test-remove-retired-plugin.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/machine-setup/remove-retired-plugin.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

TMP="$(mktemp -d)"
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

make_claude() {
    local dir="$1" state="$2" un_rc="${3:-0}" scope="${4:-user}" specs='' markets='' rows='' spec
    mkdir -p "$dir"
    case "$state" in
        present) specs='caveman@caveman'; markets='caveman' ;;
        absent) ;;
        *) specs="$state"; markets='himmel' ;;
    esac
    for spec in $specs; do
        rows="$rows${rows:+,}{\"id\":\"$spec\",\"scope\":\"$scope\"}"
    done
    printf '[%s]\n' "$rows" > "$dir/list.json"
    cat > "$dir/claude" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$dir/calls.log"
case "\$1 \$2" in
  "plugin list")        if [ "\${3:-}" = --json ]; then cat "$dir/list.json"; else printf '%s\n' "$specs"; fi ;;
  "plugin marketplace") [ "\$3" = list ] && printf '%s\n' "$markets" ;;
  "plugin uninstall")   exit $un_rc ;;
esac
exit 0
STUB
    chmod +x "$dir/claude"
    : > "$dir/calls.log"
}

EMPTY_SETTINGS="$TMP/settings.json"
printf '{}\n' > "$EMPTY_SETTINGS"

run_case() {
    local dir="$1" input="$2"; shift 2
    HIMMEL_UPDATE_CLAUDE_BIN="$dir/claude" \
    CLAUDE_USER_SETTINGS="$EMPTY_SETTINGS" \
    HIMMEL_RETIRED_PLUGIN_ASSUME_TTY="${ASSUME_TTY:-1}" \
        bash "$SCRIPT" "$@" <<< "$input" 2>&1
}

echo "== absent -> silent, rc 0, no removal calls =="
d="$TMP/absent"; make_claude "$d" absent
out="$(run_case "$d" '')"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "absent -> silent rc0"; else fail "absent -> rc=$rc, out: $out"; fi
if grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then
    fail "absent -> a removal command was invoked"
else
    pass "absent -> no removal command invoked"
fi

echo "== present + default (empty answer) -> uninstall then marketplace remove =="
d="$TMP/yes-default"; make_claude "$d" present
out="$(run_case "$d" '')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "present+default -> rc=$rc"
if grepq "$out" 'Remove now?'; then pass "present -> prompted"; else fail "present -> no prompt: $out"; fi
if grepq "$calls" 'plugin uninstall caveman@caveman'; then pass "default -> uninstall invoked"; else fail "default -> no uninstall: $calls"; fi
if grepq "$calls" 'plugin marketplace remove caveman'; then pass "default -> marketplace remove invoked"; else fail "default -> no marketplace remove: $calls"; fi
_u=$(grep -n 'plugin uninstall' <<< "$calls" | head -1 | cut -d: -f1)
_m=$(grep -n 'plugin marketplace remove' <<< "$calls" | head -1 | cut -d: -f1)
if [ -n "$_u" ] && [ -n "$_m" ] && [ "$_u" -lt "$_m" ]; then pass "default -> uninstall precedes marketplace remove"; else fail "default -> wrong order ($_u before $_m)"; fi

echo "== present + explicit y -> both removal commands =="
d="$TMP/yes"; make_claude "$d" present
run_case "$d" 'y' >/dev/null
calls="$(cat "$d/calls.log")"
if grepq "$calls" 'plugin uninstall caveman@caveman' && grepq "$calls" 'plugin marketplace remove caveman'; then
    pass "y -> both removal commands invoked"
else
    fail "y -> missing a removal command: $calls"
fi

echo "== present + n -> nothing removed =="
d="$TMP/no"; make_claude "$d" present
out="$(run_case "$d" 'n')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "present+n -> rc=$rc"
if grepq "$calls" 'plugin uninstall\|plugin marketplace remove'; then
    fail "n -> a removal command was invoked: $calls"
else
    pass "n -> no removal command invoked"
fi
if grepq "$out" 'kept'; then pass "n -> one-line keep notice"; else fail "n -> no keep notice: $out"; fi

echo "== a non-affirmative answer (typo) must NOT remove =="
d="$TMP/typo"; make_claude "$d" present
out="$(run_case "$d" 'q')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "typo answer -> rc=$rc"
if grepq "$calls" 'plugin uninstall\|plugin marketplace remove'; then
    fail "typo answer -> a removal command was invoked: $calls"
else
    pass "typo answer -> no removal command invoked"
fi
if grepq "$out" 'not y/yes'; then pass "typo answer -> explains why it kept"; else fail "typo answer -> no explanation: $out"; fi

echo "== EOF at the prompt must NOT be read as the [Y/n] default =="
d="$TMP/eof"; make_claude "$d" present
out="$(HIMMEL_UPDATE_CLAUDE_BIN="$d/claude" CLAUDE_USER_SETTINGS="$EMPTY_SETTINGS" \
       HIMMEL_RETIRED_PLUGIN_ASSUME_TTY=1 bash "$SCRIPT" </dev/null 2>&1)"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "EOF -> rc=$rc"
if grepq "$calls" 'plugin uninstall\|plugin marketplace remove'; then
    fail "EOF -> a removal command was invoked: $calls"
else
    pass "EOF -> no removal command invoked"
fi
if grepq "$out" 'no answer was read'; then pass "EOF -> explains the keep"; else fail "EOF -> no explanation: $out"; fi

echo "== a FAILED 'plugin list' must not let a marketplace-only removal through =="
d="$TMP/list-fails"; mkdir -p "$d"
cat > "$d/claude" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/calls.log"
case "\$1 \$2" in
  "plugin list")        exit 1 ;;
  "plugin marketplace") [ "\$3" = list ] && printf '%s\n' 'caveman' ;;
esac
exit 0
STUB
chmod +x "$d/claude"; : > "$d/calls.log"
out="$(run_case "$d" '')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "list-fails -> rc=$rc"
if grepq "$calls" 'plugin marketplace remove'; then
    fail "list-fails -> marketplace removed on unknown plugin state (orphan risk): $calls"
else
    pass "list-fails -> marketplace removal refused"
fi
if grepq "$out" 'UNKNOWN'; then pass "list-fails -> reports the unknown state"; else fail "list-fails -> no unknown-state message: $out"; fi

echo "== present + non-interactive -> advisory only, no prompt, no removal =="
d="$TMP/nontty"; make_claude "$d" present
out="$(ASSUME_TTY=0 run_case "$d" '')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "non-interactive -> rc=$rc"
if grepq "$out" 'non-interactive: nothing was removed'; then pass "non-interactive -> advisory printed"; else fail "non-interactive -> $out"; fi
if grepq "$out" 'Remove now?'; then fail "non-interactive -> prompted anyway"; else pass "non-interactive -> no prompt"; fi
if grepq "$calls" 'plugin uninstall\|plugin marketplace remove'; then
    fail "non-interactive -> a removal command was invoked: $calls"
else
    pass "non-interactive -> no removal command invoked"
fi

echo "== present + --advisory-only on a TTY -> advisory only =="
d="$TMP/advisory"; make_claude "$d" present
out="$(run_case "$d" '' --advisory-only)"
calls="$(cat "$d/calls.log")"
if grepq "$out" 'non-interactive: nothing was removed' && ! grepq "$calls" 'plugin uninstall'; then
    pass "--advisory-only -> advisory, nothing removed"
else
    fail "--advisory-only -> out: $out; calls: $calls"
fi

echo "== lookalike identifiers must NOT trigger the offer =="
for _case in 'caveman-tools@other-market|caveman-tools' 'other@caveman-x|caveman-x'; do
    _specs="${_case%%|*}"; _markets="${_case##*|}"
    d="$TMP/lookalike-${_markets}"; mkdir -p "$d"
    cat > "$d/claude" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/calls.log"
case "\$1 \$2" in
  "plugin list")        printf '%s\n' '$_specs' ;;
  "plugin marketplace") [ "\$3" = list ] && printf '%s\n' '$_markets' ;;
esac
exit 0
STUB
    chmod +x "$d/claude"; : > "$d/calls.log"
    out="$(run_case "$d" '')"; rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then pass "lookalike '$_specs' -> silent (no false offer)"; else fail "lookalike '$_specs' -> rc=$rc, out: $out"; fi
done

echo "== a FAILING uninstall must NOT proceed to the marketplace removal =="
d="$TMP/uninstall-fails"; make_claude "$d" present 1
out="$(run_case "$d" '')"; rc=$?
calls="$(cat "$d/calls.log")"
[ "$rc" -eq 0 ] || fail "failing uninstall -> rc=$rc"
if grepq "$calls" 'plugin uninstall caveman@caveman'; then pass "failing uninstall -> uninstall attempted"; else fail "failing uninstall -> no uninstall attempt: $calls"; fi
if grepq "$calls" 'plugin marketplace remove'; then
    fail "failing uninstall -> marketplace removed anyway (would orphan the plugin): $calls"
else
    pass "failing uninstall -> marketplace removal skipped"
fi
if grepq "$out" 'skipping the marketplace removal'; then pass "failing uninstall -> explains the skip"; else fail "failing uninstall -> no explanation: $out"; fi

echo "== settings.json detector: extraKnownMarketplaces entry with a silent CLI =="
d="$TMP/settings-only"; make_claude "$d" absent
s2="$TMP/settings-with-entry.json"
printf '{"extraKnownMarketplaces":{"caveman":{}}}\n' > "$s2"
out="$(HIMMEL_UPDATE_CLAUDE_BIN="$d/claude" CLAUDE_USER_SETTINGS="$s2" \
       HIMMEL_RETIRED_PLUGIN_ASSUME_TTY=0 bash "$SCRIPT" </dev/null 2>&1)"
if grepq "$out" 'retired plugin still installed'; then pass "settings detector -> present"; else fail "settings detector -> $out"; fi

echo "== the two Obsidian plugins of the himmel marketplace: kept unless the answer is yes =="
for _spec in claude-obsidian@himmel obsidian-second-brain@himmel; do
    for _answer in '' n q; do
        d="$TMP/$_spec-keep-$_answer"; make_claude "$d" "$_spec"
        out="$(run_case "$d" "$_answer")"; rc=$?
        if [ "$rc" -eq 0 ] && grepq "$out" -F "$_spec is installed" && grepq "$out" -F '[y/N]' && grepq "$out" 'kept' \
            && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then
            pass "$_spec, answer '$_answer' -> asked and kept"
        else
            fail "$_spec, answer '$_answer' -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
        fi
    done
    d="$TMP/$_spec-yes"; make_claude "$d" "$_spec"
    out="$(run_case "$d" y)"; rc=$?
    _removed="$(grep 'uninstall\|marketplace remove' "$d/calls.log")"
    if [ "$rc" -eq 0 ] && [ "$_removed" = "plugin uninstall --scope user --keep-data $_spec" ]; then
        pass "$_spec, answer y -> only that plugin goes, its data and the himmel marketplace stay"
    else
        fail "$_spec, answer y -> rc=$rc, removal calls: $_removed"
    fi
    d="$TMP/$_spec-nontty"; make_claude "$d" "$_spec"
    out="$(ASSUME_TTY=0 run_case "$d" y)"
    if grepq "$out" -F "claude plugin uninstall --scope user --keep-data $_spec" && ! grepq "$out" 'marketplace remove' \
        && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then
        pass "$_spec, no terminal -> names the command, removes nothing"
    else
        fail "$_spec, no terminal -> $out; calls: $(cat "$d/calls.log")"
    fi
done

echo "== --advisory-only with a terminal: both named, no question, nothing removed =="
d="$TMP/obsidian-advisory"; make_claude "$d" $'claude-obsidian@himmel\nobsidian-second-brain@himmel'
out="$(run_case "$d" $'y\ny' --advisory-only)"
if grepq "$out" -F 'keep-data claude-obsidian@himmel' && grepq "$out" -F 'keep-data obsidian-second-brain@himmel' \
    && ! grepq "$out" 'Remove now?' && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then
    pass "--advisory-only -> both named, nothing removed"
else
    fail "--advisory-only -> $out; calls: $(cat "$d/calls.log")"
fi

echo "== --obsidian-only (the tarball update) -> caveman is neither named nor removed =="
d="$TMP/obsidian-only"; make_claude "$d" present
out="$(run_case "$d" y --obsidian-only)"
if [ -z "$out" ] && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then pass "--obsidian-only -> caveman silent"; else fail "--obsidian-only -> $out"; fi

echo "== both installed: each gets its own answer =="
d="$TMP/both"; make_claude "$d" $'claude-obsidian@himmel\nobsidian-second-brain@himmel'
run_case "$d" $'n\ny' >/dev/null
_removed="$(grep 'uninstall\|marketplace remove' "$d/calls.log")"
if [ "$_removed" = 'plugin uninstall --scope user --keep-data obsidian-second-brain@himmel' ]; then pass "both -> only the one with a yes goes"; else fail "both -> removal calls: $_removed"; fi

echo "== installed for one project only -> the project's choice, silent =="
for _scope in project local; do
    d="$TMP/scope-$_scope"; make_claude "$d" claude-obsidian@himmel 0 "$_scope"
    out="$(run_case "$d" y)"
    if [ -z "$out" ] && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then pass "$_scope install -> silent"; else fail "$_scope install -> $out"; fi
done

echo "== a user's own Obsidian plugins, and himmel's live one, are never named =="
d="$TMP/own"; make_claude "$d" $'claude-obsidian@luna-brain\nobsidian@obsidian-skills\nobsidian-triage@himmel\nmy-claude-obsidian@himmel'
printf '{"enabledPlugins":{"claude-obsidian@himmel":false}}\n' > "$TMP/settings-off.json"
out="$(HIMMEL_UPDATE_CLAUDE_BIN="$d/claude" CLAUDE_USER_SETTINGS="$TMP/settings-off.json" \
       HIMMEL_RETIRED_PLUGIN_ASSUME_TTY=1 bash "$SCRIPT" <<< $'y\ny' 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && ! grepq "$(cat "$d/calls.log")" 'uninstall\|marketplace remove'; then
    pass "own plugins -> silent, also with a leftover switched-off row in the settings"
else
    fail "own plugins -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
fi

BUS=himmel-bus@himmel
BUS_ROWS='{"model":"x","enabledPlugins":{"zeta@other":true,"himmel-bus@himmel":true,"alpha@himmel":false},"hooks":{"Stop":[]},"n":1.50}'
bus_case() {
    local d="$1" scope="$2" un_rc="$3" settings="$4"; shift 4
    [ -e "$d/claude" ] || make_claude "$d" $'himmel-bus@himmel\nmy-himmel-bus@himmel' "$un_rc" "$scope"
    [ -e "$d/settings.json" ] || printf '%s\n' "$settings" > "$d/settings.json"
    mkdir -p "$d/state/himmel/bus"; printf 'log\n' > "$d/state/himmel/bus/chain.jsonl"
    HIMMEL_UPDATE_CLAUDE_BIN="$d/claude" CLAUDE_USER_SETTINGS="$d/settings.json" XDG_STATE_HOME="$d/state" \
    HIMMEL_RETIRED_PLUGIN_ASSUME_TTY=0 bash "$SCRIPT" "$@" </dev/null 2>&1
}
bus_removals() { grep 'uninstall\|marketplace remove' "$1/calls.log"; }

echo "== the three design guides: gone while switched off, asked when switched on =="
for _name in popular-web-designs design-md hermes-artifact-design; do
    _spec="$_name@himmel"
    for _on in false true list; do
        d="$TMP/$_name-$_on"; make_claude "$d" "$_spec"$'\nmine@himmel'
        _row="$_on"
        [ "$_on" != list ] || { _row=false; printf '[{"id":"%s","scope":"user","enabled":true}]\n' "$_spec" > "$d/list.json"; }
        printf '{"enabledPlugins":{"%s":%s,"mine@himmel":true}}\n' "$_spec" "$_row" > "$d/settings.json"
        cp "$d/settings.json" "$d/before"
        out="$(HIMMEL_UPDATE_CLAUDE_BIN="$d/claude" CLAUDE_USER_SETTINGS="$d/settings.json" HIMMEL_RETIRED_PLUGIN_ASSUME_TTY=1 bash "$SCRIPT" <<< '' 2>&1)"; rc=$?
        _calls="$(grep 'uninstall\|marketplace remove' "$d/calls.log")"
        if [ "$_on" = false ]; then
            if [ "$rc" -eq 0 ] && [ "$_calls" = "plugin uninstall --scope user --keep-data $_spec" ] && ! grepq "$out" 'Remove now?' \
                && ! grepq "$out" 'message log' && [ "$(jq -c . "$d/settings.json")" = '{"enabledPlugins":{"mine@himmel":true}}' ]; then
                pass "$_spec off -> only that plugin and its settings row go"
            else
                fail "$_spec off -> rc=$rc, out: $out; calls: $_calls; settings: $(cat "$d/settings.json")"
            fi
        elif [ "$rc" -eq 0 ] && grepq "$out" -F '[y/N]' && ! grepq "$out" 'Obsidian' && [ -z "$_calls" ] && cmp -s "$d/before" "$d/settings.json"; then
            pass "$_spec on ($_on) -> asked and kept"
        else
            fail "$_spec on ($_on) -> rc=$rc, out: $out; calls: $_calls"
        fi
    done
done

echo "== himmel-bus@himmel: removed without a terminal and without a question =="
for _arg in '' --obsidian-only; do
    d="$TMP/bus-gone$_arg"
    out="$(bus_case "$d" user 0 "$BUS_ROWS" ${_arg:+"$_arg"})"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$(bus_removals "$d")" = "plugin uninstall --scope user --keep-data $BUS" ] && ! grepq "$out" 'Remove now?'; then
        pass "bus '$_arg' -> only that user-scope plugin is uninstalled"
    else
        fail "bus '$_arg' -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
    fi
    want="$(jq . <<< "${BUS_ROWS/\"himmel-bus@himmel\":true,/}")"
    if [ "$(cat "$d/settings.json")" = "$want" ]; then pass "bus '$_arg' -> every other settings key and the order stay"; else fail "bus '$_arg' -> settings: $(cat "$d/settings.json")"; fi
    if grepq "$out" -F "stays in $d/state/himmel/bus" && [ "$(cat "$d/state/himmel/bus/chain.jsonl")" = log ]; then
        pass "bus '$_arg' -> the message log stays and is named"
    else
        fail "bus '$_arg' -> log line: $out"
    fi
done

echo "== himmel-bus@himmel: a second run does nothing =="
d="$TMP/bus-gone"
printf '[{"id":"my-himmel-bus@himmel","scope":"user"}]\n' > "$d/list.json"; : > "$d/calls.log"
cp "$d/settings.json" "$d/before"
out="$(bus_case "$d" user 0 '')"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ -z "$(bus_removals "$d")" ] && cmp -s "$d/before" "$d/settings.json"; then
    pass "second run -> silent, settings byte for byte the same"
else
    fail "second run -> rc=$rc, out: $out"
fi

echo "== himmel-bus@himmel: a project-scope install stays =="
d="$TMP/bus-project"
out="$(bus_case "$d" project 0 '{"enabledPlugins":{"a@himmel":true}}')"; rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ -z "$(bus_removals "$d")" ] && [ "$(cat "$d/settings.json")" = '{"enabledPlugins":{"a@himmel":true}}' ]; then
    pass "project scope -> silent, nothing removed"
else
    fail "project scope -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
fi

echo "== himmel-bus@himmel: --advisory-only only names it =="
d="$TMP/bus-advisory"
out="$(bus_case "$d" user 0 "$BUS_ROWS" --advisory-only)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F "uninstall --scope user --keep-data $BUS" && [ -z "$(bus_removals "$d")" ] && [ "$(cat "$d/settings.json")" = "$BUS_ROWS" ]; then
    pass "advisory -> named, nothing removed"
else
    fail "advisory -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
fi

echo "== himmel-bus@himmel: a failed uninstall is one warning, rc 0 =="
d="$TMP/bus-fails"
out="$(bus_case "$d" user 1 "$BUS_ROWS")"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c 'warn:' <<< "$out")" = 1 ] && ! grepq "$out" 'removed\.' && [ "$(cat "$d/settings.json")" = "$BUS_ROWS" ]; then
    pass "failed uninstall -> one warning, settings untouched"
else
    fail "failed uninstall -> rc=$rc, out: $out"
fi

echo "== himmel-bus@himmel: the settings file is replaced whole, never cut and written again =="
d="$TMP/bus-whole"; mkdir -p "$d"
printf '%s\n' "$BUS_ROWS" > "$d/settings.json"; ln "$d/settings.json" "$d/old"; chmod 640 "$d/settings.json"
bus_case "$d" user 0 "$BUS_ROWS" >/dev/null
if [ "$(cat "$d/old")" = "$BUS_ROWS" ] && ! grep -q '"himmel-bus@himmel"' "$d/settings.json" && [ -n "$(find "$d/settings.json" -perm 640)" ]; then
    pass "whole file -> the old text was never cut, the new file keeps its mode"
else
    fail "whole file -> old: $(cat "$d/old"); new: $(ls -l "$d/settings.json")"
fi

echo "== himmel-bus@himmel: a linked settings file stays a link =="
d="$TMP/bus-link"; mkdir -p "$d/dots"; make_claude "$d" absent
printf '%s\n' "$BUS_ROWS" > "$d/dots/real.json"; ln -s real.json "$d/dots/mid.json"; ln -s "$d/dots/mid.json" "$d/settings.json"
out="$(bus_case "$d" user 0 "$BUS_ROWS")"; rc=$?
if [ "$rc" -eq 0 ] && [ -L "$d/settings.json" ] && [ -L "$d/dots/mid.json" ] && ! grep -q '"himmel-bus@himmel"' "$d/dots/real.json" \
    && ! grepq "$out" 'warn:' && [ -z "$(bus_case "$d" user 0 '')" ]; then
    pass "linked settings -> the row leaves the real file, and a second run is silent"
else
    fail "linked settings -> rc=$rc, out: $out; $(ls -l "$d" "$d/dots")"
fi

echo "== himmel-bus@himmel: a claude that cannot list its plugins =="
for _record in none user; do
    d="$TMP/bus-nolist-$_record"; make_claude "$d" absent
    sed 's/^  "plugin list").*/  "plugin list") exit 1 ;;/' "$d/claude" > "$d/claude.new" && cat "$d/claude.new" > "$d/claude"
    mkdir -p "$d/plugins"
    [ "$_record" = none ] || printf '{"version":2,"plugins":{"%s":[{"scope":"%s"}]}}\n' "$BUS" "$_record" > "$d/plugins/installed_plugins.json"
    want=''; [ "$_record" = none ] || want="plugin uninstall --scope user --keep-data $BUS"
    out="$(bus_case "$d" user 0 "$BUS_ROWS")"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$(bus_removals "$d" | grep -F "$BUS")" = "$want" ] && ! grepq "$out" "warn:.*$BUS" && ! grep -q '"himmel-bus@himmel"' "$d/settings.json"; then
        pass "no list, install record $_record -> the row goes, uninstall only where the record names it"
    else
        fail "no list, install record $_record -> rc=$rc, out: $out; calls: $(cat "$d/calls.log")"
    fi
done

echo "== himmel-bus@himmel: settings that are no JSON are left alone =="
d="$TMP/bus-badjson"
out="$(bus_case "$d" user 0 '{"enabledPlugins":')"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c 'warn:' <<< "$out")" = 1 ] && [ "$(cat "$d/settings.json")" = '{"enabledPlugins":' ] \
    && [ "$(bus_removals "$d")" = "plugin uninstall --scope user --keep-data $BUS" ]; then
    pass "broken settings -> uninstalled, file left as it is, one line"
else
    fail "broken settings -> rc=$rc, out: $out"
fi

echo ""
if [ "$failures" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "$failures FAILURE(S)"
exit 1

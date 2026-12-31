#!/usr/bin/env bash
# Promise: retire-map-program.mjs takes out only the graphify switch, hook and server entry Himmel wrote (the switch by the
# install record) and keeps a copy of the file as it was, and a file it cannot replace neither stops the others nor is damaged.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STEP="$ROOT/scripts/cleanup/retire-map-program.mjs"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

W="$(mktemp -d -t retire-map-program.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
NODE="$(command -v node)" || { echo "node is absent" >&2; exit 1; }
mkdir -p "$W/home/.claude"

cat > "$W/fault.cjs" <<'JS'
const fs = require('fs');
const { writeFileSync, renameSync } = fs;
fs.writeFileSync = (file, ...rest) => {
  writeFileSync(file, ...rest);
  if (process.env.RACE && String(file).startsWith(`${process.env.RACE}.`)) writeFileSync(process.env.RACE, '{"theirs":1}\n');
};
fs.renameSync = (from, to) => {
  if (to === process.env.NO_RENAME) throw Object.assign(new Error('refused'), { code: 'EACCES' });
  renameSync(from, to);
};
require('module').syncBuiltinESMExports();
JS

settings() { # <graphify@himmel value>
    printf '{\n    "model": "m",\n    "enabledPlugins": {\n        "graphify@himmel": %s,\n        "graphify@other": true,\n        "qmd@himmel": true\n    },\n    "hooks": {}\n}\n' "$1"
}
ledger() ( unset HIMMEL_PROVENANCE_DIR HIMMEL_PROVENANCE_IID; export HOME="$W/home"; . "$ROOT/scripts/lib/provenance.sh"; "$@" )
ROW=(--scope user --class code --row plugins --writer test)
installed() { ledger prov_record register plugin "$1" --unit graphify@himmel --field "preexisted=$2" "${ROW[@]}"; }
switched() { ledger prov_record create json-key "$1" --unit /enabledPlugins/graphify@himmel --pre-absent --post-json "$2" "${ROW[@]}"; }
installed_and_stripped() {
    prov_begin --writer test
    prov_record register plugin "$1" --unit graphify@himmel --field preexisted=false "${ROW[@]}"
    prov_record noop json-key "$1" --unit /enabledPlugins --pre-json '{}' --post-json '{}' "${ROW[@]}"
    prov_end ok
}
project() { mkdir -p "$W/$1/.claude"; settings true > "$W/$1/.claude/settings.json"; installed "$W/$1/.claude/settings.json" false; }
file() { printf '%s/%s/.claude/settings.json' "$W" "$1"; }
step() { env -i HOME="$W/home" "${WITH[@]}" "$NODE" --require "$W/fault.cjs" "$STEP" "$@" 2>&1; }
no_temp() { [ "$(find "$W/$1/.claude" -type f | wc -l | tr -d ' ')" = 1 ]; }
gone() { grep -v '"graphify@himmel"' "$W/before" | cmp -s - "$1"; }
WITH=(NONE=1)
settings true > "$W/before"
USER_FILE="$W/home/.claude/settings.json"

LEDGER="$W/home/.himmel/provenance.jsonl"
stays() {
    cp "$W/before" "$USER_FILE"
    out="$(step)"; rc=$?
    [ "$rc" -eq 0 ] && [ -z "$out" ] && cmp -s "$W/before" "$USER_FILE" && [ ! -e "$W/home/.himmel/state" ] && pass "$1 stays" || fail "$1: rc=$rc $out $(cat "$USER_FILE")"
}
stays "a switch set by hand, with no install record,"
installed "$USER_FILE" true
stays "a switch that was there before himmel's install"
switched "$USER_FILE" false
stays "a switch himmel wrote as off and the user turned on"
ledger installed_and_stripped "$USER_FILE"
stays "a switch set after an install that took its own out again"
ledger prov_record register plugin "$USER_FILE" --unit graphify@himmel --field preexisted=false "${ROW[@]:0:6}" --writer himmel-update.sh
stays "a switch set after an update installed the plugin, which turns nothing on,"
mkdir -p "$W/elsewhere/.claude"; cp "$W/before" "$W/elsewhere/.claude/settings.json"
installed "$W/elsewhere/.claude/settings.json" false
stays "a switch himmel wrote only in another file"
installed "$USER_FILE" false
echo '{"op":"uninstall-begin"}' >> "$LEDGER"
stays "a switch set after himmel was uninstalled"

echo 'cut off {' >> "$LEDGER"
switched "$USER_FILE" true
out="$(step)"
gone "$USER_FILE" && pass "a switch himmel wrote without installing the plugin goes, and a damaged line does not hide it" || fail "written switch: $out"
rm -r "$W/home/.himmel"

installed "$USER_FILE" false
cp "$W/before" "$USER_FILE"
out="$(step --check)"; rc=$?
[ "$rc" -eq 0 ] && cmp -s "$W/before" "$USER_FILE" && [ ! -e "$W/home/.himmel/state" ] && pass "--check changes nothing" || fail "--check: rc=$rc $out"
case "$out" in *"would go from $USER_FILE"*) pass "--check names the file" ;; *) fail "--check does not name the file: $out" ;; esac

out="$(step)"; rc=$?
[ "$rc" -eq 0 ] && gone "$USER_FILE" && pass "himmel's switch goes, the user's own graphify and every other line stay" || fail "switch: rc=$rc $out $(cat "$USER_FILE")"
case "$out" in "==> attention: "*"is gone from $USER_FILE;"*) pass "the update's line names the file" ;; *) fail "the file is not named: $out" ;; esac
kept="${out##*the files as they were: }"; kept="${kept%%; the program*}"
real="$(cd "$W/home/.claude" && pwd -P)/settings.json"
cmp -s "$W/before" "$kept$real" && pass "the file as it was is kept, and the line says where" || fail "kept copy: $out"
[ -z "$(step)" ] && pass "a second run has nothing to say" || fail "a second run speaks"
cp "$W/before" "$USER_FILE"
out="$(step)"
[ -z "$out" ] && cmp -s "$W/before" "$USER_FILE" && pass "a switch the user puts back after it was taken out stays" || fail "put back: $out"

for value in false '["1.0"]'; do
    settings "$value" > "$USER_FILE"
    cp "$USER_FILE" "$W/other"
    out="$(step)"; rc=$?
    [ "$rc" -eq 0 ] && [ -z "$out" ] && cmp -s "$W/other" "$USER_FILE" && pass "a switch the user set to $value stays" || fail "value $value: rc=$rc $out"
done

cp "$W/before" "$USER_FILE"; cp "$W/before" "$W/custom.json"; installed "$W/custom.json" false
WITH=(CLAUDE_USER_SETTINGS="$W/custom.json")
out="$(step)"
WITH=(NONE=1)
gone "$W/custom.json" && cmp -s "$W/before" "$USER_FILE" && pass "a settings file named by the user is the one that is changed" || fail "named settings file: $out"
rm "$USER_FILE"

for p in one two three; do project "$p"; done
two="$(cd "$W/two/.claude" && pwd -P)/settings.json"
WITH=(NO_RENAME="$two")
out="$(step "$W/one" "$W/two" "$W/three")"; rc=$?
WITH=(NONE=1)
[ "$rc" -eq 0 ] && gone "$(file one)" && gone "$(file three)" && pass "a file that cannot be replaced does not stop the next project" || fail "later project: rc=$rc $out"
case "$out" in *"still there"*"$(file two) (EACCES)"*) pass "the file that failed is named" ;; *) fail "failed file: $out" ;; esac
cmp -s "$W/before" "$two" && no_temp two && pass "a failure leaves the file whole and no temp file" || fail "after a failure: $(ls "$W/two/.claude")"
out="$(step "$W/two")"
gone "$(file two)" && pass "the next run takes the switch out of the file that failed" || fail "next run: $out"

project local.json
cp "$W/before" "$W/local.json/.claude/settings.local.json"; installed "$W/local.json/.claude/settings.local.json" false
out="$(step "$W/local.json")"
gone "$(file local.json)" && gone "$W/local.json/.claude/settings.local.json" && pass "the project's local settings file is cleaned too" || fail "local settings: $out"

OURS='{"matcher":"Grep|Glob","hooks":[{"type":"command","command":"command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0","timeout":3}]}'
THEIRS='{"matcher":"Bash","hooks":[]}'
mkdir -p "$W/hook/.claude"
printf '{"hooks":{"PreToolUse":[%s,%s]}}\n' "$OURS" "$THEIRS" > "$(file hook)"
out="$(step "$W/hook")"
[ "$(cat "$(file hook)")" = "{\"hooks\":{\"PreToolUse\":[$THEIRS]}}" ] && pass "himmel's search hook goes, the user's hook stays" || fail "hook: $out $(cat "$(file hook)")"
for change in 's/Grep|Glob/Grep/' 's/"timeout":3/"timeout":9/' 's/hook-guard search/hook-guard mine/'; do
    printf '{"hooks":{"PreToolUse":[%s]}}\n' "$(sed "$change" <<< "$OURS")" > "$(file hook)"
    cp "$(file hook)" "$W/other"
    out="$(step "$W/hook")"
    [ -z "$out" ] && cmp -s "$W/other" "$(file hook)" && pass "a hook the user changed stays ($change)" || fail "changed hook $change: $out"
done
SERVERS="$W/home/.config/himmel/mcp-on-demand.json"
mkdir -p "${SERVERS%/*}"
server() { printf '{"mcpServers":{"graphify":{"type":"stdio","command":"%s/graphify-mcp","args":[%s],"env":{}},"mine":{"command":"x"}}}\n' "$1" "$2"; }
for args in '' '"--mine"'; do
    server "$W/home/.local/bin" "$args" > "$SERVERS"
    cp "$SERVERS" "$W/other"
    out="$(step)"
    if [ -z "$args" ]; then
        [ "$(cat "$SERVERS")" = '{"mcpServers":{"mine":{"command":"x"}}}' ] && pass "himmel's server entry goes, the user's server stays" || fail "server: $out $(cat "$SERVERS")"
    else
        [ -z "$out" ] && cmp -s "$W/other" "$SERVERS" && pass "a server entry the user changed stays" || fail "changed server: $out"
    fi
done
server "$W/my-build/bin" '' > "$SERVERS"
cp "$SERVERS" "$W/other"
out="$(step)"
[ -z "$out" ] && cmp -s "$W/other" "$SERVERS" && pass "a server entry with the user's own program stays" || fail "own program: $out"
rm "$SERVERS"
mkdir -p "$W/server/.claude"
server "$W/home/.local/bin" '' > "$(file server)"
cp "$(file server)" "$W/other"
out="$(step "$W/server")"
[ -z "$out" ] && cmp -s "$W/other" "$(file server)" && pass "a server entry in a settings file, where himmel wrote none, stays" || fail "server in settings: $out"

project shut/inner
project open
chmod 000 "$W/shut"
out="$(step "$W/shut/inner" "$W/open")"; rc=$?
chmod 700 "$W/shut"
[ "$rc" -eq 0 ] && gone "$(file open)" && pass "a project that cannot be entered does not stop the next one" || fail "shut project: rc=$rc $out"

project held
cp "$W/before" "$W/one.json"; installed "$W/one.json" false
sleep 60 & holder=$!
echo "$holder" > "$(file held).lock"
( sleep 1; printf '{"enabledPlugins": {"graphify@himmel": true}, "theirs": 1}\n' > "$(file held)"; rm "$(file held).lock" ) &
out="$(step "$W/held" "$W/one.json")"
kill "$holder" 2>/dev/null
case "$(cat "$(file held)")" in *graphify@himmel*) fail "held lock: the switch is still there: $out" ;; *'"theirs"'*) pass "a himmel writer that holds the settings lock keeps what it saved" ;; *) fail "held lock: $(cat "$(file held)") $out" ;; esac
[ ! -e "$(file held).lock" ] && gone "$W/one.json" && pass "a settings file can be named by itself, and no lock stays" || fail "named file: $out"

project race
race="$(cd "$W/race/.claude" && pwd -P)/settings.json"
WITH=(RACE="$race")
out="$(step "$W/race")"
WITH=(NONE=1)
[ "$(cat "$race")" = '{"theirs":1}' ] && no_temp race && pass "a file another program changed meanwhile is left alone" || fail "race: $(cat "$race") $out"

project mode
chmod 664 "$(file mode)"
out="$(umask 077; step "$W/mode")"
[ -n "$(find "$W/mode/.claude" -name settings.json -perm 664)" ] && gone "$(file mode)" && pass "the file mode stays under a narrow umask" || fail "mode: $(ls -l "$(file mode)") $out"

project crlf
CR="$(printf '\r')"
sed "s/\$/$CR/" "$W/before" > "$(file crlf)"
grep -v '"graphify@himmel"' "$(file crlf)" > "$W/want"
out="$(step "$W/crlf")"
cmp -s "$W/want" "$(file crlf)" && pass "Windows line ends stay" || fail "line ends: $out $(od -c "$(file crlf)" | head -5)"

echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]

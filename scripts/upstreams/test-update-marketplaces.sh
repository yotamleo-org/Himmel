#!/usr/bin/env bash
# test-update-marketplaces.sh — hermetic tests for update-marketplaces.sh
#
# Fully offline: known_marketplaces.json is a fixture supplied via

set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/update-marketplaces.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

assert_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then assert_pass "$desc"
    else assert_fail "$desc — expected '$pattern', got: $actual"; fi
}
assert_not_contains() {
    local desc="$1" pattern="$2" actual="$3"
    if grepq "$actual" "$pattern"; then
        assert_fail "$desc — did NOT expect '$pattern', got: $actual"
    else assert_pass "$desc"; fi
}
assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then assert_pass "$desc"
    else assert_fail "$desc — expected '$expected', got '$actual'"; fi
}

make_claude_stub() {
    local path="$1" log="$2" fail_names="${3:-}"
    cat >"$path" <<EOF
#!/usr/bin/env bash
# args: plugin marketplace update <name>
name="\$4"
echo "\$name" >> "$log"
for f in ${fail_names}; do
    if [ "\$f" = "\$name" ]; then
        echo "stub: refusing \$name" >&2
        exit 1
    fi
done
echo "stub: updated \$name"
exit 0
EOF
    chmod +x "$path"
}

run_case() {
    local fixture="$1" claude_bin="$2"; shift 2
    DRIFT_KNOWN_MARKETPLACES="$fixture" \
    HIMMEL_UPDATE_CLAUDE_BIN="$claude_bin" \
        bash "$SCRIPT" "$@" 2>&1
}

echo "== test 1+2: tier filter (autoUpdate + himmel exclusion) =="
FIX1="$TMP/mkts1.json"
cat >"$FIX1" <<'JSON'
{
  "himmel":           { "source": { "source": "directory" }, "autoUpdate": false },
  "obsidian-skills":  { "source": { "source": "github", "repo": "kepano/obsidian-skills" }, "autoUpdate": true },
  "openai-codex":     { "source": { "source": "github", "repo": "openai/codex-plugin-cc" } },
  "claude-video":     { "source": { "source": "github", "repo": "bradautomates/claude-video" }, "autoUpdate": false }
}
JSON
LOG1="$TMP/log1"; : >"$LOG1"
STUB1="$TMP/claude1.sh"; make_claude_stub "$STUB1" "$LOG1"
OUT1="$(run_case "$FIX1" "$STUB1")"; RC1=$?
assert_eq "rc 0 when every selected row updates" "0" "$RC1"
assert_contains "reports what it updated" "updated:.*openai-codex" "$OUT1"
assert_not_contains "a clean run reports no failures" "FAILED:" "$OUT1"
CALLS1="$(cat "$LOG1")"
assert_contains "openai-codex (autoUpdate absent) IS updated" "openai-codex" "$CALLS1"
assert_contains "claude-video (autoUpdate false) IS updated" "claude-video" "$CALLS1"
assert_not_contains "obsidian-skills (autoUpdate true) is NOT updated" "obsidian-skills" "$CALLS1"
assert_not_contains "himmel is NOT updated even with autoUpdate false" "himmel" "$CALLS1"

echo ""
echo "== test 3: failure isolation =="
FIX3="$TMP/mkts3.json"
cat >"$FIX3" <<'JSON'
{
  "aaa-first":  { "source": { "source": "github", "repo": "x/a" } },
  "bbb-broken": { "source": { "source": "github", "repo": "x/b" } },
  "ccc-last":   { "source": { "source": "github", "repo": "x/c" } }
}
JSON
LOG3="$TMP/log3"; : >"$LOG3"
STUB3="$TMP/claude3.sh"; make_claude_stub "$STUB3" "$LOG3" "bbb-broken"
OUT3="$(run_case "$FIX3" "$STUB3")"; RC3=$?
CALLS3="$(cat "$LOG3")"
assert_contains "row before the failure was attempted" "aaa-first" "$CALLS3"
assert_contains "the failing row was attempted" "bbb-broken" "$CALLS3"
assert_contains "row AFTER the failure was still attempted" "ccc-last" "$CALLS3"
assert_eq "rc 1 when a row failed" "1" "$RC3"
assert_contains "the failed row is named in the report" "FAILED:.*bbb-broken" "$OUT3"
assert_contains "the succeeding rows are reported as updated" "updated:.*aaa-first" "$OUT3"

echo ""
echo "== test 4: --check mutates nothing =="
LOG4="$TMP/log4"; : >"$LOG4"
STUB4="$TMP/claude4.sh"; make_claude_stub "$STUB4" "$LOG4"
OUT4="$(run_case "$FIX3" "$STUB4" --check)"; RC4=$?
assert_eq "--check exits 0" "0" "$RC4"
assert_eq "--check invoked the claude stub ZERO times" "" "$(cat "$LOG4")"
assert_contains "--check lists the rows it would update" "bbb-broken" "$OUT4"

echo ""
echo "== test 5: no manual-tier rows -> rc 0 =="
FIX5="$TMP/mkts5.json"
cat >"$FIX5" <<'JSON'
{ "himmel": { "source": { "source": "directory" }, "autoUpdate": true },
  "obsidian-skills": { "source": { "source": "github", "repo": "k/o" }, "autoUpdate": true } }
JSON
LOG5="$TMP/log5"; : >"$LOG5"
STUB5="$TMP/claude5.sh"; make_claude_stub "$STUB5" "$LOG5"
OUT5="$(run_case "$FIX5" "$STUB5")"; RC5=$?
assert_eq "empty selection is a successful no-op (rc 0)" "0" "$RC5"
assert_eq "no claude call on an empty selection" "" "$(cat "$LOG5")"
assert_contains "says nothing to update" "nothing to update" "$OUT5"

echo ""
echo "== test 6: malformed / missing registry -> rc 2 =="
FIX6="$TMP/mkts6.json"
printf '{ this is not json' >"$FIX6"
LOG6="$TMP/log6"; : >"$LOG6"
STUB6="$TMP/claude6.sh"; make_claude_stub "$STUB6" "$LOG6"
OUT6="$(run_case "$FIX6" "$STUB6")"; RC6=$?
assert_eq "malformed registry exits 2 (never a clean 0)" "2" "$RC6"
assert_eq "no claude call on a malformed registry" "" "$(cat "$LOG6")"
assert_contains "a parse failure refuses to report a clean run" "refusing to report a clean run" "$OUT6"
assert_not_contains "a parse failure never says 'nothing to update'" "nothing to update" "$OUT6"

OUT6b="$(run_case "$TMP/does-not-exist.json" "$STUB6")"; RC6b=$?
assert_eq "missing registry exits 2" "2" "$RC6b"
assert_contains "missing registry names the path it looked at" "does-not-exist.json" "$OUT6b"

FIX6c="$TMP/mkts6c.json"
printf '["not", "an", "object"]' >"$FIX6c"
OUT6c="$(run_case "$FIX6c" "$STUB6")"; RC6c=$?
assert_eq "valid JSON of the wrong shape exits 2, not a clean 0" "2" "$RC6c"
assert_not_contains "wrong-shape registry never says 'nothing to update'" "nothing to update" "$OUT6c"

FIX6d="$TMP/mkts6d.json"
printf '{ "good": { "source": { "source": "github" } }, "broken": "not-an-object" }' >"$FIX6d"
LOG6d="$TMP/log6d"; : >"$LOG6d"
STUB6d="$TMP/claude6d.sh"; make_claude_stub "$STUB6d" "$LOG6d"
OUT6d="$(run_case "$FIX6d" "$STUB6d")"; RC6d=$?
assert_eq "a malformed ENTRY exits 2, not a partial clean run" "2" "$RC6d"
assert_eq "no marketplace is updated when an entry is malformed" "" "$(cat "$LOG6d")"
assert_contains "a malformed entry refuses to report a clean run" "refusing to report a clean run" "$OUT6d"

FIX6e="$TMP/mkts6e.json"
printf '{ "good": { "source": { "source": "github" }, "autoUpdate": "false" } }' >"$FIX6e"
LOG6e="$TMP/log6e"; : >"$LOG6e"
STUB6e="$TMP/claude6e.sh"; make_claude_stub "$STUB6e" "$LOG6e"
OUT6e="$(run_case "$FIX6e" "$STUB6e")"; RC6e=$?
assert_eq "a non-boolean autoUpdate exits 2, never a silent skip" "2" "$RC6e"
assert_eq "no marketplace is updated when autoUpdate is malformed" "" "$(cat "$LOG6e")"
assert_not_contains "a malformed autoUpdate never says 'nothing to update'" "nothing to update" "$OUT6e"

echo ""
echo "== test 7: claude CLI absent -> rc 2, not rc 1 =="
OUT7="$(run_case "$FIX3" "$TMP/no-such-claude-binary")"; RC7=$?
assert_eq "absent claude CLI exits 2 (cannot look), not 1 (looked and broke)" "2" "$RC7"
assert_contains "names the missing CLI" "claude CLI not on PATH" "$OUT7"

echo ""
echo "== test 8: bad flag -> rc 2 =="
OUT8="$(run_case "$FIX3" "$STUB3" --wat)"; RC8=$?
assert_eq "unknown flag exits 2" "2" "$RC8"
assert_contains "prints usage" "usage:" "$OUT8"


echo ""
echo "== test 9 (12969): named rows only; per-name results file =="
LOG9="$TMP/log9"; : >"$LOG9"
STUB9="$TMP/claude9.sh"; make_claude_stub "$STUB9" "$LOG9" "bbb-broken"
RES9="$TMP/results9"; : >"$RES9"
OUT9="$(HIMMEL_UPDATE_MKT_RESULTS="$RES9" run_case "$FIX3" "$STUB9" ccc-last bbb-broken)"; RC9=$?
CALLS9="$(cat "$LOG9")"
assert_not_contains "a name not given is not updated" "aaa-first" "$CALLS9"
assert_contains "a given name is updated" "ccc-last" "$CALLS9"
assert_eq "rc 1 when a named row failed" "1" "$RC9"
assert_contains "the failed named row is reported" "FAILED:.*bbb-broken" "$OUT9"
assert_eq "per-name results: ok row" "ccc-last ok" "$(grep '^ccc-last ' "$RES9")"
assert_eq "per-name results: failed row" "bbb-broken failed" "$(grep '^bbb-broken ' "$RES9")"

echo ""
echo "== test 10: another Claude profile's list is the one read =="
mkdir -p "$TMP/profile/plugins"
cp "$FIX3" "$TMP/profile/plugins/known_marketplaces.json"
OUT10="$(HOME="$TMP/no-home" CLAUDE_CONFIG_DIR="$TMP/profile" DRIFT_KNOWN_MARKETPLACES='' HIMMEL_UPDATE_CLAUDE_BIN="$STUB4" bash "$SCRIPT" --check 2>&1)"; RC10=$?
assert_eq "profile list: rc 0" "0" "$RC10"
assert_contains "profile list: its rows are named" "bbb-broken" "$OUT10"

echo ""
echo "== test 11 (14580): only the call of an update from an old version refreshes himmel's plugins =="
mkdir -p "$TMP/co/scripts/upstreams"
cp "$SCRIPT" "$TMP/co/scripts/upstreams/update-marketplaces.sh"
CALLS11="$TMP/calls11"; : >"$CALLS11"
cat >"$TMP/co/scripts/himmel-update.sh" <<EOF
echo "\$*" >> "$CALLS11"
exit "\${STUB_UPDATE_RC:-0}"
EOF
LOG11="$TMP/log11"; : >"$LOG11"
STUB11="$TMP/claude11.sh"; make_claude_stub "$STUB11" "$LOG11"
run11() { env -u HIMMEL_UPDATE_MKT_RESULTS -u DRIFT_KNOWN_MARKETPLACES CLAUDE_CONFIG_DIR="$TMP/profile" "$@" 2>&1; }
S11="$TMP/co/scripts/upstreams/update-marketplaces.sh"
run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" HIMMEL_UPDATE_MKT_RESULTS= bash "$S11" >/dev/null
run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" bash "$S11" --check >/dev/null
run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" bash "$S11" ccc-last >/dev/null
run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" DRIFT_KNOWN_MARKETPLACES="$FIX3" bash "$S11" >/dev/null
assert_eq "a new update, a check, a named row and a list from a fixture do not start it" "" "$(cat "$CALLS11")"
run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" bash "$S11" >/dev/null
assert_eq "the old update's call starts it once" "--only plugin-refresh" "$(cat "$CALLS11")"
: >"$LOG11"
OUT11="$(run11 HIMMEL_UPDATE_CLAUDE_BIN="$STUB11" STUB_UPDATE_RC=1 bash "$S11")"
assert_contains "a failed refresh is said" "run the update once more" "$OUT11"
assert_contains "and the marketplaces are still updated" "ccc-last" "$(cat "$LOG11")"
echo ""
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

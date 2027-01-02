#!/usr/bin/env bash
# test-install-plugins-diagnostics.sh — a real step failure is surfaced loudly and exits non-zero via presence-verify; a benign re-run stays exit 0.
# Stubs the CLI on PATH so nothing touches real plugin state.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/install-plugins.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_PLUGIN_INSTALL_TEST=1
export HIMMEL_PROVENANCE_DIR="$TMP/provenance"

cat > "$TMP/template.json" <<'JSON'
{
  "extraKnownMarketplaces": {
    "mp": { "source": { "source": "github", "repo": "x/y" }, "autoUpdate": false }
  },
  "enabledPlugins": { "foo@mp": true }
}
JSON

STUB_DIR="$TMP/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then echo "${STUB_VERSION-2.1.295} (Claude Code)"; exit 0; fi
[ -z "${STUB_CALLS:-}" ] || echo "$*" >> "$STUB_CALLS"
if [ "$1" = "plugin" ] && [ "$2" = "marketplace" ] && [ "$3" = "add" ]; then exit 0; fi
if [ "$1" = "plugin" ] && [ "$2" = "install" ]; then
  if [ -n "${STUB_INSTALL_FAIL:-}" ]; then echo "error: failed to clone marketplace: network unreachable" >&2; exit 1; fi
  if [ -n "${STUB_INSTALL_SOFTFAIL:-}" ]; then echo "error: git-subdir fetch failed: No space left on device" >&2; exit 0; fi
  if [ -n "${STUB_INSTALL_BENIGN:-}" ]; then echo "Plugin already installed"; exit 1; fi
  exit 0
fi
if [ "$1" = "plugin" ] && [ "$2" = "list" ]; then
  for s in ${STUB_PRESENT:-}; do printf '  %s\n' "$s"; done
  exit 0
fi
exit 0
STUB
chmod +x "$STUB_DIR/claude"

fail() { echo "FAIL: $1"; exit 1; }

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

SETTINGS="$TMP/settings-not-created.json"

jq '.enabledPlugins = {"himmel-ops@himmel": true, "foo@mp": true}' "$TMP/template.json" > "$TMP/template-ops.json"
for v in 2.1.294 "" 2.1.295; do
  : > "$TMP/calls"; rc0=0
  out0=$(cd "$TMP" && HOME="$TMP/floor-home" CLAUDE_CONFIG_DIR="$TMP/floor-home/.claude" \
         PATH="$STUB_DIR:$PATH" STUB_VERSION="$v" STUB_CALLS="$TMP/calls" STUB_PRESENT="foo@mp himmel-ops@himmel" \
         bash "$SUT" --scope user --template "$TMP/template-ops.json" --settings "$SETTINGS" 2>&1) || rc0=$?
  if [ "$v" = 2.1.295 ]; then
    grepq "$(cat "$TMP/calls")" "plugin install himmel-ops@himmel" || fail "Claude Code at the floor: himmel-ops was not installed"
  else
    [ "$rc0" -ne 0 ] || fail "Claude Code $v: the run must be refused"
    [ ! -s "$TMP/calls" ] || fail "Claude Code $v: a refused run called: $(cat "$TMP/calls")"
    [ ! -e "$HIMMEL_PROVENANCE_DIR" ] && [ ! -e "$TMP/floor-home" ] || fail "Claude Code $v: a refused run wrote files"
    grepq "$out0" "${v:-cannot be read}.*2.1.295.*run the same install command again" || fail "Claude Code $v: text: $out0"
    if grepq "$out0" "retry: claude plugin install"; then fail "Claude Code $v: a retry line cannot help"; fi
  fi
  if [ "$v" = 2.1.294 ]; then
    named="${out0#*Run: bash }"; named="${named%% --only clis*}"
    (cd "$TMP" && eval "[ -f $named ]") || fail "Claude Code $v: the named updater is not there from another folder: $named"
  fi
done

set +e
out1=$(PATH="$STUB_DIR:$PATH" STUB_INSTALL_FAIL=1 STUB_PRESENT="" \
       bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS" 2>&1)
rc1=$?
set -e
[ "$rc1" -ne 0 ] || fail "real failure should exit non-zero (got $rc1)"
grepq "$out1" "step FAILED"            || fail "missing loud 'step FAILED' marker"
grepq "$out1" "network unreachable"    || fail "captured CLI error text not surfaced"
summary1="${out1#*not present after install}"
grepq "$summary1" "install output for foo@mp"   || fail "summary names no install output for the missing plugin"
grepq "$summary1" "network unreachable"         || fail "summary lacks the failing plugin's install error"
grepq "$summary1" "retry: claude plugin install foo@mp" || fail "a plugin that fails for another reason lost its retry line"

cat > "$STUB_DIR/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$STUB_DIR/sleep"

mkdir "$TMP/once-bin"
cat > "$TMP/once-bin/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then echo "2.1.295 (Claude Code)"; exit 0; fi
case "$*" in
  'plugin install '*)
    echo "$*" >> "$STUB_CALLS"
    [ "$(wc -l < "$STUB_CALLS")" -gt 1 ] || { echo "error: fetch failed once" >&2; exit "${STUB_FIRST_RC:-1}"; }
    touch "$STUB_CALLS.installed"
    mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
    echo '{"version":2,"plugins":{"foo@mp":[{"scope":"user"}]}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
    echo '{"mp":{"source":{"source":"github","repo":"x/y"}}}' > "$CLAUDE_CONFIG_DIR/plugins/known_marketplaces.json" ;;
  'plugin list') [ ! -e "$STUB_CALLS.installed" ] || echo "  foo@mp" ;;
esac
exit 0
STUB
cp "$STUB_DIR/sleep" "$TMP/once-bin/sleep"
chmod +x "$TMP/once-bin/claude"

for first_rc in 1 0; do
  : > "$TMP/once-calls"; rm -f "$TMP/once-calls.installed"; rc_once=0
  out_once=$(PATH="$TMP/once-bin:$PATH" STUB_CALLS="$TMP/once-calls" STUB_FIRST_RC="$first_rc" HIMMEL_PROVENANCE_DIR="$TMP/prov-$first_rc" CLAUDE_CONFIG_DIR="$TMP/cfg-$first_rc" \
             bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS" 2>&1) || rc_once=$?
  [ "$rc_once" -eq 0 ] || fail "a plugin that fails once (exit $first_rc) should end installed (got $rc_once): $out_once"
  [ "$(wc -l < "$TMP/once-calls")" -eq 2 ] || fail "a plugin that fails once (exit $first_rc) should be tried twice"
  grepq "$out_once" "plugin install retry in 2 seconds: foo@mp" || fail "the retry is not named (exit $first_rc)"
  records=$(grep -rh '"foo@mp"' "$TMP/prov-$first_rc" | grep -c '"register"' || true)
  [ "$records" -eq $((2 - first_rc)) ] || fail "the retry's success is not recorded (exit $first_rc): $records record(s)"
  grep -q 'identity_v' < <(grep -rh '"foo@mp"' "$TMP/prov-$first_rc" | grep '"register"' | tail -n 1) \
    || fail "the retry's record carries no identity for uninstall (exit $first_rc)"
done
echo "ok: a plugin that fails once is installed by the retry, whatever its exit code"

: > "$TMP/always-calls"
PATH="$STUB_DIR:$PATH" STUB_INSTALL_FAIL=1 STUB_PRESENT="" STUB_CALLS="$TMP/always-calls" \
  bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS" >/dev/null 2>&1 \
  && fail "a plugin that fails every time must still end in an error"
[ "$(grep -c '^plugin install ' "$TMP/always-calls")" -eq 2 ] || fail "a plugin that fails every time should be tried exactly twice"
echo "ok: a plugin that fails every time is tried twice and ends in an error"

set +e
out1b=$(PATH="$STUB_DIR:$PATH" STUB_INSTALL_SOFTFAIL=1 STUB_PRESENT="" \
        bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS" 2>&1)
rc1b=$?
set -e
[ "$rc1b" -ne 0 ] || fail "an absent plugin should exit non-zero (got $rc1b)"
summary1b="${out1b#*not present after install}"
grepq "$summary1b" "No space left on device"    || fail "exit-0 install error not shown in the summary: $out1b"
echo "ok: a missing plugin's install error is printed in the summary"

set +e
out2=$(PATH="$STUB_DIR:$PATH" STUB_INSTALL_BENIGN=1 STUB_PRESENT="foo@mp" \
       bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS" 2>&1)
rc2=$?
set -e
[ "$rc2" -eq 0 ] || fail "benign already-installed re-run should exit 0 (got $rc2): $out2"
grepq "$out2" "already present"        || fail "benign path should print quiet 'already present'"
grepq "$out2" "step FAILED"            && fail "benign path must NOT print 'step FAILED'"

SETTINGS3="$TMP/settings3.json"
cat > "$SETTINGS3" <<'JSON'
{ "enabledPlugins": { "foo@mp": false } }
JSON
CANARY3="$TMP/canary3.txt"
printf 'CANARY-UNCHANGED\n' > "$CANARY3"
plant_attack_link "$SETTINGS3.enable.tmp" "$CANARY3"
set +e
out3=$(PATH="$STUB_DIR:$PATH" STUB_PRESENT="foo@mp" \
       bash "$SUT" --scope user --template "$TMP/template.json" --settings "$SETTINGS3" 2>&1)
rc3=$?
set -e
[ "$rc3" -eq 0 ] || fail "force-enable run should exit 0 (got $rc3): $out3"
[ "$(cat "$CANARY3")" = "CANARY-UNCHANGED" ] || fail "write landed through the predictable force-enable temp path onto the canary file"
[ -f "$SETTINGS3" ] || fail "settings3.json missing after force-enable"
[ ! -L "$SETTINGS3" ] || fail "settings3.json ended up as a symlink"
[ "$(jq -r '.enabledPlugins["foo@mp"]' "$SETTINGS3")" = "true" ] || fail "drifted plugin was not force-enabled"
echo "ok: pre-planted link at the predictable force-enable temp path is not written through"

mkdir -p "$TMP/registration-bin" "$TMP/home"
cat > "$TMP/registration.json" <<'JSON'
{
  "extraKnownMarketplaces": {
    "one": {"source": {"source": "github", "repo": "owner/one"}},
    "two": {"source": {"source": "github", "repo": "owner/two"}},
    "three": {"source": {"source": "github", "repo": "owner/three"}}
  },
  "enabledPlugins": {"first@one": true, "second@two": true, "third@three": true}
}
JSON
cat > "$TMP/registration-bin/claude" <<'STUB'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$STUB_LOG"
case "$*" in
  'plugin marketplace add '*)
    if [ "$STUB_MODE" = drain ]; then cat >/dev/null; fi
    if [ "$4" = owner/two ]; then
      if [ "$STUB_MODE" = fail ]; then echo 'network unreachable' >&2; exit 7; fi
      if [ "$STUB_MODE" = misleading ]; then echo 'cache already exists; registration failed' >&2; exit 7; fi
      if [ "$STUB_MODE" = retry ] && [ ! -f "$STUB_LOG.retried" ]; then
        touch "$STUB_LOG.retried"
        echo 'clone timed out' >&2
        exit 7
      fi
    fi
    ;;
  'plugin install '*)
    if [ "$STUB_MODE" = drain ]; then cat >/dev/null; fi
    ;;
  'plugin marketplace list --json')
    case "$STUB_MODE" in
      list-fail) echo 'registry unavailable' >&2; exit 9 ;;
      malformed) printf 'not json\n' ;;
      missing) printf '[{"name":"one","source":"github","repo":"owner/one"}]\n' ;;
      *) printf '[{"name":"one","source":"github","repo":"owner/one"},{"name":"two","source":"github","repo":"owner/two"},{"name":"three","source":"github","repo":"owner/three"}]\n' ;;
    esac
    ;;
  'plugin list')
    case "$STUB_MODE" in
      missing|list-fail|malformed) printf 'first@one\n' ;;
      *) printf 'first@one\nsecond@two\nthird@three\n' ;;
    esac
    ;;
  *) echo "unexpected claude call: $*" >&2; exit 99 ;;
esac
STUB
cat > "$TMP/registration-bin/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'sleep %s\n' "$*" >> "$STUB_LOG"
STUB
chmod +x "$TMP/registration-bin/claude" "$TMP/registration-bin/sleep"

registration_run() {
  local mode="$1"
  REG_LOG="$TMP/$mode.argv"
  REG_RC=0
  REG_OUT=$(HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/home/.claude" \
    PATH="$TMP/registration-bin:$PATH" STUB_LOG="$REG_LOG" STUB_MODE="$mode" \
    HIMMEL_RECONCILE_PLUGINS=0 bash "$SUT" --scope project \
    --template "$TMP/registration.json" --settings "$TMP/absent.json" 2>&1) || REG_RC=$?
}
REG_FAILURES=0
reg_check() {
  local label="$1"; shift
  if "$@"; then echo "ok: $label"; else
    echo "FAIL: $label (installer rc=$REG_RC; argv=$REG_LOG)"
    REG_FAILURES=$((REG_FAILURES + 1))
  fi
}
for mode in no-drain drain; do
  registration_run "$mode"
  reg_check "$mode exits successfully" test "$REG_RC" -eq 0
  reg_check "$mode visits all three marketplaces" test "$(grep -c '^plugin marketplace add ' "$REG_LOG")" -eq 3
  reg_check "$mode visits all three plugins" test "$(grep -c '^plugin install ' "$REG_LOG")" -eq 3
  for src in one two three; do
    reg_check "$mode registers owner/$src" grep -qxF "plugin marketplace add owner/$src --scope project" "$REG_LOG"
  done
done
registration_run misleading
reg_check 'benign-looking error text cannot certify registration' test "$REG_RC" -ne 0
reg_check 'benign-looking registration failure prevents plugin installs' test "$(grep -c '^plugin install ' "$REG_LOG" || true)" -eq 0
registration_run fail
reg_check 'registration failure exits nonzero even when plugins already present' test "$REG_RC" -ne 0
reg_check 'failed marketplace is named immediately' grepq "$REG_OUT" 'ERROR:.*marketplace'
reg_check 'failed source is named' grepq "$REG_OUT" 'owner/two'
reg_check 'CLI failure cause is surfaced' grepq "$REG_OUT" 'network unreachable'
reg_check 'failure prevents all plugin installs' test "$(grep -c '^plugin install ' "$REG_LOG" || true)" -eq 0
reg_check 'registration retries only once' test "$(grep -c '^plugin marketplace add owner/two ' "$REG_LOG")" -eq 2
reg_check 'retry waits once' test "$(grep -c '^sleep ' "$REG_LOG" || true)" -eq 1
registration_run retry
reg_check 'transient registration failure recovers' test "$REG_RC" -eq 0
reg_check 'transient registration is retried' test "$(grep -c '^plugin marketplace add owner/two ' "$REG_LOG")" -eq 2
reg_check 'retry delay is disclosed' grepq "$REG_OUT" 'retry.*[0-9].*second'
reg_check 'all successful outcomes are printed' test "$(grep -c 'marketplace registered:' <<< "$REG_OUT" || true)" -eq 3
for mode in missing list-fail malformed; do
  registration_run "$mode"
  reg_check "$mode missing plugins remain fatal" test "$REG_RC" -ne 0
  if [ "$mode" = missing ]; then
    reg_check 'missing plugins grouped by marketplace two' grepq "$REG_OUT" '1 missing plugin(s).*two.*NOT registered'
    reg_check 'missing plugins grouped by marketplace three' grepq "$REG_OUT" '1 missing plugin(s).*three.*NOT registered'
  else
    reg_check "$mode registry status is unknown, not absent" grepq "$REG_OUT" 'registration UNKNOWN'
    reg_check "$mode does not falsely claim unregistered" test "$(grep -c 'NOT registered' <<< "$REG_OUT" || true)" -eq 0
  fi
done
[ "$REG_FAILURES" -eq 0 ] || fail "$REG_FAILURES registration assertions failed"

echo "PASS"

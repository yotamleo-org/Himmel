#!/usr/bin/env bash
# test-machine-setup-hermetic.sh — structural guard: no machine-setup suite may
# reach a REAL user settings.json write.
#
# WHY this exists: the install-plugins verify/diagnostics suites drove
# install-plugins -Scope user with no settings pin. install-plugins had
# NO -Settings seam at all, so `user` scope always resolved to the operator's
# real $HOME/.claude/settings.json — and on a verify-FAIL case, control still
# reached the reconcile step (gated by HIMMEL_RECONCILE_PLUGINS, which
# is `1` in the operator's live env), silently rewriting real enabledPlugins down
# to the fixture floor. The fix teaches install-plugins.sh the same
# CLAUDE_CONFIG_DIR idiom the sibling reconcile-enabled-plugins.sh and
# remove-retired-plugin.sh already use, and the two leaking suites now pin it.
#
# WHY behavioral, not textual: a static grep for "does this suite mention
# CLAUDE_CONFIG_DIR" has idiom blind spots — a sibling HIMMEL worker's own textual
# guard missed an in-process invocation this exact way. Instead, each suite
# under test is run as a CHILD with HOME, USERPROFILE and CLAUDE_CONFIG_DIR all
# pointed at a fresh sandbox holding a canary .claude/settings.json of known
# content. A properly hermetic suite pins its own temp settings and never
# touches the sandbox canary; a suite that resolves `user` scope for real
# writes the canary and is caught by a sha256 mismatch. This observes the
# WRITE, not the source text, so it can't be fooled by an idiom it doesn't
# recognize.
#
# Positive control (mandatory — a guard that cannot fail is
# worthless): before touching any real suite, a deliberately NON-hermetic
# fixture ("$HOME/.claude/settings.json" writer) is generated and run through
# the same canary check, which must report it FAILED. If it doesn't, the
# guard's own instrument is broken and this script aborts loudly rather than
# silently passing everything downstream.
#
# EXPANSION: CLAUDE_CONFIG_DIR is PRODUCTION behavior
# in install-plugins.sh now, not test-only scaffolding, so two more
# properties are proven directly against the installer (not its test
# suites):
#   - unset-path negative control: with CLAUDE_CONFIG_DIR UNSET, `user` scope
#     must still resolve to (a sandboxed) $HOME/.claude/settings.json exactly
#     as before this ticket — proven by observing a real write land there.
#   - set-path case: with CLAUDE_CONFIG_DIR set, the installer writes there
#     and leaves $HOME/.claude alone.
#
# Scope: only the suites that can actually reach a plugin-settings write are
# driven here (kept fast — this does not run the whole directory).
#
# Usage: bash scripts/machine-setup/test-machine-setup-hermetic.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
MS_DIR="$REPO_ROOT/scripts/machine-setup"
INSTALL_SH="$MS_DIR/install-plugins.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }
SHA_TOOL=""
if command -v sha256sum >/dev/null 2>&1; then SHA_TOOL=sha256sum
elif command -v shasum >/dev/null 2>&1; then SHA_TOOL="shasum -a 256"
fi
[ -n "$SHA_TOOL" ] || { echo "SKIP: no sha256sum/shasum on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (no sha256 tool on PATH)"; exit 0; }
sha256_of() { $SHA_TOOL "$1" 2>/dev/null | awk '{print $1}'; }

PASS_COUNT=0
SKIP_COUNT=0
FAIL_COUNT=0
pass() { printf 'PASS %s\n' "$1"; PASS_COUNT=$((PASS_COUNT + 1)); }
fail() { printf 'FAIL %s -- %s\n' "$1" "$2"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
skip() { printf 'SKIP %s -- %s\n' "$1" "$2"; SKIP_COUNT=$((SKIP_COUNT + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-hermetic.XXXXXX")" || { echo "FAIL: mktemp -d failed - cannot build the canary sandboxes"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

check_hermetic() {
  local label="$1"; shift
  local sandbox cfg canary before after rc outfile
  sandbox="$(mktemp -d "$TMP/sbx.XXXXXX")"
  cfg="$sandbox/.claude"
  mkdir -p "$cfg"
  canary="$cfg/settings.json"
  printf '{"HIMMEL-2353-canary": true, "label": "%s"}\n' "$label" > "$canary"
  before="$(sha256_of "$canary")"
  outfile="$sandbox/child.out"

  (
    cd "$REPO_ROOT" || exit 99
    HOME="$sandbox" USERPROFILE="$sandbox" CLAUDE_CONFIG_DIR="$cfg" \
      HIMMEL_RECONCILE_PLUGINS=1 "$@" >"$outfile" 2>&1
  )
  rc=$?

  if [ ! -f "$canary" ]; then
    fail "$label" "canary file gone after run (sandbox: $sandbox)"
    return
  fi
  after="$(sha256_of "$canary")"
  if [ "$before" != "$after" ]; then
    fail "$label" "canary settings.json was WRITTEN (sandbox: $sandbox)"
    return
  fi
  if [ "$rc" -ne 0 ]; then
    fail "$label" "suite exited $rc -- run inconclusive, not a pass (sandbox: $sandbox)"
    return
  fi
  if grep -qE 'SKIPPED (—|-) 0 cases ran' "$outfile" 2>/dev/null; then
    skip "$label" "suite reported SKIPPED — 0 cases ran; hermeticity unproven, not a pass (sandbox: $sandbox)"
    return
  fi
  if grep -q 'SKIP:' "$outfile" 2>/dev/null; then
    pass "$label (partial: some cases skipped)"
    return
  fi
  pass "$label"
}

assert_check_hermetic_catches() {
  local name="$1"; shift
  echo "(the FAIL line below is expected -- it's the \"$name\" control's deliberately-broken fixture, not a real suite failure)"
  local before="$FAIL_COUNT"
  check_hermetic "$name control fixture (expected FAIL)" "$@"
  if [ "$FAIL_COUNT" -gt "$before" ]; then
    FAIL_COUNT="$before"
    pass "$name: deliberately-broken fixture correctly reported as a FAILURE by check_hermetic"
  else
    echo "FATAL: $name control did NOT trip — check_hermetic no longer gates on this; refusing to trust any PASS below." >&2
    FAIL_COUNT=$((before + 1))
    printf 'PASS: %s SKIP: %s FAIL: %s\n' "$PASS_COUNT" "$SKIP_COUNT" "$FAIL_COUNT"
    exit 1
  fi
}

echo "──── positive control: a deliberately non-hermetic fixture must be CAUGHT ────"
BAD_FIXTURE="$TMP/non-hermetic-fixture.sh"
cat > "$BAD_FIXTURE" <<'FIXTURE'
#!/usr/bin/env bash
# Deliberately BAD: resolves `user` scope the way install-plugins.sh
# used to, straight off $HOME, ignoring CLAUDE_CONFIG_DIR entirely.
mkdir -p "$HOME/.claude"
printf '{"tampered": true}\n' > "$HOME/.claude/settings.json"
FIXTURE
chmod +x "$BAD_FIXTURE"
assert_check_hermetic_catches "positive control (canary write)" bash "$BAD_FIXTURE"

echo "──── second control: an early-exiting fixture (no write, non-zero exit) must be CAUGHT ────"
EARLY_EXIT_FIXTURE="$TMP/early-exit-fixture.sh"
cat > "$EARLY_EXIT_FIXTURE" <<'FIXTURE'
#!/usr/bin/env bash
# Deliberately BAD: dies before doing anything -- never touches the canary,
# so only an exit-status check (not the canary check) can catch this.
exit 7
FIXTURE
chmod +x "$EARLY_EXIT_FIXTURE"
assert_check_hermetic_catches "second control (early exit, rc!=0)" bash "$EARLY_EXIT_FIXTURE"

assert_check_hermetic_skips() {
  local name="$1"; shift
  echo "(the SKIP line below is expected -- it's the \"$name\" control's total-skip fixture, not a real suite skip)"
  local before="$SKIP_COUNT"
  check_hermetic "$name control fixture (expected SKIP)" "$@"
  if [ "$SKIP_COUNT" -gt "$before" ]; then
    SKIP_COUNT="$before"
    pass "$name: total-skip fixture correctly classified as SKIP (not a vacuous PASS) by check_hermetic"
  else
    echo "FATAL: $name control did NOT trip -- check_hermetic no longer classifies a total-skip marker as SKIP; refusing to trust any PASS below." >&2
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'PASS: %s SKIP: %s FAIL: %s\n' "$PASS_COUNT" "$SKIP_COUNT" "$FAIL_COUNT"
    exit 1
  fi
}

echo "──── third control: a total-skip fixture (0 cases ran, exit 0) must be classified SKIP, not PASS ────"
SKIP_MARKER_FIXTURE="$TMP/skip-marker-fixture.sh"
cat > "$SKIP_MARKER_FIXTURE" <<'FIXTURE'
#!/usr/bin/env bash
# Deliberately vacuous: reports the repo's standard total-skip marker and
# exits 0 without touching anything -- exactly the shape that used to read
# as a hermetic PASS while proving nothing.
echo "SKIP: nothing on PATH"
echo "$(basename "$0"): SKIPPED — 0 cases ran (fixture)"
exit 0
FIXTURE
chmod +x "$SKIP_MARKER_FIXTURE"
assert_check_hermetic_skips "third control (total skip marker)" bash "$SKIP_MARKER_FIXTURE"

echo "──── scoped suite scan ────"
SH_SUITES=(
  test-install-plugins-verify.sh
  test-install-plugins-diagnostics.sh
  test-install-plugins-autoupdate.sh
  test-install-plugins-scope.sh
  test-reconcile-enabled-plugins.sh
  test-remove-retired-plugin.sh
)

for s in "${SH_SUITES[@]}"; do
  suite="$MS_DIR/$s"
  if [ ! -f "$suite" ]; then
    fail "$s: hermetic" "suite not found: $suite"
    continue
  fi
  check_hermetic "$s: hermetic (real settings.json untouched)" bash "$suite"
done

echo "──── CLAUDE_CONFIG_DIR: unset-path default + set-path case (HIMMEL-2353 EXPANSION) ────"

TWIN_TEMPLATE="$TMP/twin-template.json"
cat > "$TWIN_TEMPLATE" <<'JSON'
{
  "enabledPlugins": {},
  "extraKnownMarketplaces": {
    "mp": { "source": { "source": "directory", "path": "/nonexistent" }, "autoUpdate": true }
  }
}
JSON

seed_settings() {
  mkdir -p "$(dirname "$1")"
  printf '{ "extraKnownMarketplaces": { "mp": { "autoUpdate": false } } }\n' > "$1"
}
seed_settings_unregistered() {
  mkdir -p "$(dirname "$1")"
  printf '{}\n' > "$1"
}
autoupdate_true() {
  [ -f "$1" ] || { echo "MISSING"; return; }
  jq -r 'if (.extraKnownMarketplaces.mp | has("autoUpdate")) then (.extraKnownMarketplaces.mp.autoUpdate | tostring) else "absent" end' "$1" 2>/dev/null
}

make_sh_claude_stub() {
  mkdir -p "$1"
  cat > "$1/claude" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "add" ]; then
  f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  [ -f "$f" ] || exit 0
  jq --arg p "$4" '.extraKnownMarketplaces.mp //= {source: {source: "directory", path: $p}}' "$f" >"$f.stub" 2>/dev/null \
    && mv "$f.stub" "$f"
  rm -f "$f.stub"
fi
exit 0
STUB
  chmod +x "$1/claude"
}

parity_verdict() {
  local label="$1" patched_ok="$2" rc="$3" mismatch_detail="$4"
  if [ "$patched_ok" -ne 1 ]; then
    fail "$label" "$mismatch_detail"
    return
  fi
  if [ "$rc" -ne 0 ]; then
    fail "$label" "installer patched the expected file(s) but exited $rc -- not a clean pass"
    return
  fi
  pass "$label"
}

echo "──── fourth control: an installer that patches correctly but exits non-zero must go RED ────"
PARITY_RC_FIXTURE_TARGET="$TMP/parity-rc-fixture-settings.json"
printf '{ "extraKnownMarketplaces": { "mp": { "autoUpdate": false } } }\n' > "$PARITY_RC_FIXTURE_TARGET"
PARITY_RC_FIXTURE_INSTALLER="$TMP/parity-rc-fixture-installer.sh"
cat > "$PARITY_RC_FIXTURE_INSTALLER" <<FIXTURE
#!/usr/bin/env bash
printf '{ "extraKnownMarketplaces": { "mp": { "autoUpdate": true } } }\n' > "$PARITY_RC_FIXTURE_TARGET"
exit 9
FIXTURE
chmod +x "$PARITY_RC_FIXTURE_INSTALLER"
bash "$PARITY_RC_FIXTURE_INSTALLER" >/dev/null 2>&1
fixture_rc=$?
fixture_patched_ok=0
[ "$(autoupdate_true "$PARITY_RC_FIXTURE_TARGET")" = "true" ] && fixture_patched_ok=1
echo "(the FAIL line below is expected -- it's the \"installer non-zero exit\" control's deliberately-broken fixture, not a real parity failure)"
before_fail_count="$FAIL_COUNT"
parity_verdict "fourth control fixture (expected FAIL)" "$fixture_patched_ok" "$fixture_rc" "control fixture did not patch as expected"
if [ "$FAIL_COUNT" -gt "$before_fail_count" ]; then
  FAIL_COUNT="$before_fail_count"
  pass "fourth control: patched-but-nonzero-exit fixture correctly reported as a FAILURE by parity_verdict"
else
  echo "FATAL: fourth control did NOT trip -- parity_verdict no longer gates on installer exit status; refusing to trust any PASS below." >&2
  FAIL_COUNT=$((before_fail_count + 1))
  printf 'PASS: %s SKIP: %s FAIL: %s\n' "$PASS_COUNT" "$SKIP_COUNT" "$FAIL_COUNT"
  exit 1
fi

sbx="$(mktemp -d "$TMP/sh-unset.XXXXXX")"
bindir="$sbx/bin"; make_sh_claude_stub "$bindir"
default_settings="$sbx/.claude/settings.json"
seed_settings_unregistered "$default_settings"
env -u CLAUDE_CONFIG_DIR -u HIMMEL_RECONCILE_PLUGINS \
  HOME="$sbx" USERPROFILE="$sbx" PATH="$bindir:$PATH" \
  bash "$INSTALL_SH" --template "$TWIN_TEMPLATE" --scope user >/dev/null 2>&1
rc=$?
patched_ok=0
[ "$(autoupdate_true "$default_settings")" = "true" ] && patched_ok=1
parity_verdict "sh: CLAUDE_CONFIG_DIR unset -- default still resolves to \$HOME/.claude/settings.json" \
  "$patched_ok" "$rc" \
  "expected the sandboxed \$HOME/.claude/settings.json to be patched; it was not (sandbox: $sbx)"

sbx="$(mktemp -d "$TMP/sh-set.XXXXXX")"
bindir="$sbx/bin"; make_sh_claude_stub "$bindir"
home_settings="$sbx/home/.claude/settings.json"
cfg_dir="$sbx/cfgdir"
cfg_settings="$cfg_dir/settings.json"
seed_settings "$home_settings"
seed_settings_unregistered "$cfg_settings"
env -u HIMMEL_RECONCILE_PLUGINS \
  HOME="$sbx/home" USERPROFILE="$sbx/home" CLAUDE_CONFIG_DIR="$cfg_dir" PATH="$bindir:$PATH" \
  bash "$INSTALL_SH" --template "$TWIN_TEMPLATE" --scope user >/dev/null 2>&1
rc=$?
patched_ok=0
if [ "$(autoupdate_true "$cfg_settings")" = "true" ] && [ "$(autoupdate_true "$home_settings")" = "false" ]; then patched_ok=1; fi
parity_verdict "sh: honors CLAUDE_CONFIG_DIR when set (writes there, not \$HOME/.claude)" \
  "$patched_ok" "$rc" \
  "cfgdir autoUpdate=$(autoupdate_true "$cfg_settings"), home autoUpdate=$(autoupdate_true "$home_settings") (sandbox: $sbx)"

echo ""
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo "ALL PASS"
else
  echo "$FAIL_COUNT FAILURE(S)"
fi
printf 'PASS: %s SKIP: %s FAIL: %s\n' "$PASS_COUNT" "$SKIP_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] && exit 0 || exit 1

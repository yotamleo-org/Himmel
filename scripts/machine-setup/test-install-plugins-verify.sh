#!/usr/bin/env bash
# test-install-plugins-verify.sh — hermetic test for the post-install
# PRESENCE verification in scripts/machine-setup/install-plugins.sh.
#
# Stubs the `claude` CLI on PATH so nothing touches the operator's real plugin
# set, then drives the real script against a temp template and asserts:
#   1. every template plugin present → exit 0 + "All N enabled plugins present"
#   2. one template plugin absent    → exit 1, naming the absent plugin
#   3. --dry-run                     → exit 0, verify skipped
#   4. false-flagged entry           → NOT installed / not in the verify set
#      (follow-up: install-plugins.sh must honor enabledPlugins'
#      boolean value, not install every key regardless)
#

set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/machine-setup/install-plugins.sh"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }

FAILED=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_PROVENANCE_DIR="$TMP/provenance"

STUB_DIR="$TMP/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/claude" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "list" ]; then
  # STUB_LIST_FAIL simulates `claude plugin list` erroring out (e.g. broken CLI).
  if [ -n "${STUB_LIST_FAIL:-}" ]; then echo "stub: list boom" >&2; exit 3; fi
  for s in ${STUB_PRESENT:-}; do printf '  %s\n' "$s"; done
  exit 0
fi
exit 0
STUB
chmod +x "$STUB_DIR/claude"

TEMPLATE="$TMP/settings-template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": {
    "good-a@mp": true,
    "good-b@mp": true,
    "bogus@nowhere": true
  },
  "extraKnownMarketplaces": {}
}
JSON

SETTINGS="$TMP/settings-not-created.json"

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"; FAILED=$((FAILED + 1))
    fi
}

assert_has() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}

out=$(PATH="$STUB_DIR:$PATH" STUB_PRESENT="good-a@mp good-b@mp bogus@nowhere" \
      bash "$script" --template "$TEMPLATE" --settings "$SETTINGS" 2>&1); rc=$?
assert_rc "all-present exits 0" 0 "$rc"
assert_has "all-present prints summary" "All 3 enabled plugins present" "$out"

out=$(PATH="$STUB_DIR:$PATH" STUB_PRESENT="good-a@mp good-b@mp" \
      bash "$script" --template "$TEMPLATE" --settings "$SETTINGS" 2>&1); rc=$?
assert_rc "missing exits 1" 1 "$rc"
assert_has "missing names the absent plugin" "bogus@nowhere" "$out"
assert_has "missing reports a failure count" "1 plugin(s) not present" "$out"
case "$out" in
    *"good-a@mp —"*|*"good-b@mp —"*) echo "FAIL present plugin wrongly flagged"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS present plugins not flagged" ;;
esac

out=$(PATH="$STUB_DIR:$PATH" STUB_PRESENT="" \
      bash "$script" --template "$TEMPLATE" --settings "$SETTINGS" --dry-run 2>&1); rc=$?
assert_rc "dry-run exits 0" 0 "$rc"
assert_has "dry-run skips verify" "verify skipped" "$out"

out=$(PATH="$STUB_DIR:$PATH" STUB_LIST_FAIL=1 \
      bash "$script" --template "$TEMPLATE" --settings "$SETTINGS" 2>&1); rc=$?
assert_rc "list-failure fails closed (exit 1)" 1 "$rc"
assert_has "list-failure surfaces claude stderr" "stub: list boom" "$out"

TEMPLATE_LEAN="$TMP/settings-template-lean.json"
cat > "$TEMPLATE_LEAN" <<'JSON'
{
  "enabledPlugins": {
    "enabled@mp": true,
    "disabled@mp": false
  },
  "extraKnownMarketplaces": {}
}
JSON

out=$(PATH="$STUB_DIR:$PATH" STUB_PRESENT="enabled@mp" \
      bash "$script" --template "$TEMPLATE_LEAN" --settings "$SETTINGS" 2>&1); rc=$?
assert_rc "lean template exits 0" 0 "$rc"
assert_has "lean template installs the true-flagged plugin" "install: enabled@mp" "$out"
assert_has "lean template verify summary counts only the true entry" "All 1 enabled plugins present" "$out"
case "$out" in
    *"install: disabled@mp"*) echo "FAIL false-flagged plugin was installed"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS false-flagged plugin not installed" ;;
esac
case "$out" in
    *"disabled@mp —"*) echo "FAIL false-flagged plugin appeared in verify failure output"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS false-flagged plugin absent from verify output" ;;
esac

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"; exit 0
else
    echo "$FAILED FAILURE(S)"; exit 1
fi

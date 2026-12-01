#!/usr/bin/env bash
# himmel-update.sh resolves its own repo root via BASH_SOURCE/.. and cd's there,
# so we test it by COPYING it into a throwaway mock clone and running it from
# inside that clone — same technique as test-himmel-update-check.sh, sharing
# its channel-fixture helpers via scripts/lib/himmel-update-fixtures.sh.
#
# Bash 3.2 compatible.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"

if [ ! -f "$SCRIPT" ]; then
    echo "FAIL: $SCRIPT not found" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# scope the profile lookup to this suite's own tmp dir and clear
# any inherited channel so a station's real install profile (e.g. channel:
# stable) cannot steer this --only marketplace scenario.
export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
mkdir -p "$HIMMELCTL_CACHE_DIR"
unset HIMMEL_UPDATE_CHANNEL

export USERPROFILE=''
export HOME="$TMP/suite-home"
export CLAUDE_CONFIG_DIR="$TMP/suite-no-claude-config"
export HERMES_HOME="$TMP/suite-no-hermes"
mkdir -p "$HOME/.claude/plugins"
printf '{"himmel":{"source":{"source":"directory","path":"/stub/marketplace"}}}\n' \
    > "$HOME/.claude/plugins/known_marketplaces.json"

export STUB_CALLS="$TMP/claude-calls.log"
export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/stub-claude"
cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
[ "$#" -eq 4 ] && [ "$*" = "plugin marketplace update himmel" ] || exit 2
grep -q '"himmel"' "$HOME/.claude/plugins/known_marketplaces.json"
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN"

# shellcheck source=lib/himmel-update-fixtures.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/himmel-update-fixtures.sh"

echo "Test 19 (residual): malformed profile channel does not abort an unrelated --only marketplace item"
make_repo_channel
PROFILE_DIR="$TMP/th19-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":false}\n' > "$PROFILE_DIR/install-profile.json"

capture_only_marketplace_rc_and_calls() {
    : > "$STUB_CALLS"
    rc=0
    env -u CLAUDE_CONFIG_DIR HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only marketplace >/dev/null 2>&1 || rc=$?
    calls="$(cat "$STUB_CALLS")"
}

capture_only_marketplace_rc_and_calls
assert_eq "malformed channel: --only marketplace (unrelated item) still exits 0" "0" "$rc"
assert_eq "--only marketplace calls the marketplace update once" "plugin marketplace update himmel" "$calls"

echo "Test 19 RED control: himmel-update.sh without the marketplace update"
# shellcheck disable=SC2016 # the sed pattern matches the literal $claude_bin
sed 's/"$claude_bin"  *plugin  *marketplace  *update  *himmel/true/' "$SCRIPT" > "$CHECKOUT_DIR/scripts/himmel-update.sh"
mutated=yes
if cmp -s "$SCRIPT" "$CHECKOUT_DIR/scripts/himmel-update.sh"; then mutated=no; fi
assert_eq "the mutation changed the copy" "yes" "$mutated"
capture_only_marketplace_rc_and_calls
assert_eq "mutated copy: runs to a clean exit" "0" "$rc"
assert_eq "mutated copy: no marketplace update call is recorded" "" "$calls"

echo
# shellcheck disable=SC2154 # pass/fail assigned by the sourced fixtures lib
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0

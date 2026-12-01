#!/usr/bin/env bash
# test-himmel-update.sh — the --only marketplace case for scripts/himmel-update.sh.
#
# The other cases of this scenario run in scripts/test-himmel-update-check.sh.
# This one runs `--only marketplace` against a stubbed marketplace registration:
# a throwaway HOME holds the registry and a stub claude reads it, so the real
# claude is never called.
#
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

# throwaway HOME, CLAUDE_CONFIG_DIR and HERMES_HOME for the whole suite.
export USERPROFILE=''
export HOME="$TMP/suite-home"
export CLAUDE_CONFIG_DIR="$TMP/suite-no-claude-config"
export HERMES_HOME="$TMP/suite-no-hermes"
mkdir -p "$HOME/.claude/plugins"
printf '{"himmel":{"source":{"source":"directory","path":"/stub/marketplace"}}}\n' \
    > "$HOME/.claude/plugins/known_marketplaces.json"

# The stub claude succeeds only for `plugin marketplace update himmel`, and only
# when the throwaway HOME's registry names himmel. It logs every call.
export STUB_CALLS="$TMP/claude-calls.log"
export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/stub-claude"
cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_CALLS"
[ "$*" = "plugin marketplace update himmel" ] || exit 2
grep -q '"himmel"' "$HOME/.claude/plugins/known_marketplaces.json"
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN"

# shellcheck source=lib/himmel-update-fixtures.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/himmel-update-fixtures.sh"

# ─── Test 19, the --only marketplace sub-case ──
# The rest of Test 19 (--plugins-check and --only pull) runs in
# test-himmel-update-check.sh.
echo "Test 19 (residual): malformed profile channel does not abort an unrelated --only marketplace item"
make_repo_channel
PROFILE_DIR="$TMP/th19-profile"
mkdir -p "$PROFILE_DIR"
printf '{"channel":false}\n' > "$PROFILE_DIR/install-profile.json"

# Sets rc and calls from the mock clone's himmel-update.sh. CLAUDE_CONFIG_DIR is
# unset so the registry is read from the throwaway HOME.
run_only_marketplace() {
    : > "$STUB_CALLS"
    rc=0
    env -u CLAUDE_CONFIG_DIR HIMMELCTL_CACHE_DIR="$PROFILE_DIR" bash "$CHECKOUT_DIR/scripts/himmel-update.sh" --only marketplace >/dev/null 2>&1 || rc=$?
    calls="$(cat "$STUB_CALLS")"
}

run_only_marketplace
assert_eq "malformed channel: --only marketplace (unrelated item) still exits 0" "0" "$rc"
assert_eq "--only marketplace calls the marketplace update once" "plugin marketplace update himmel" "$calls"

# RED control: a copy with the marketplace update cut records no call, so the
# call assertion above fails against it.
echo "Test 19 RED control: himmel-update.sh without the marketplace update"
# shellcheck disable=SC2016 # the sed pattern matches the literal $claude_bin
sed 's/"$claude_bin" plugin marketplace update himmel ||/true ||/' "$SCRIPT" > "$CHECKOUT_DIR/scripts/himmel-update.sh"
mutated=yes
if cmp -s "$SCRIPT" "$CHECKOUT_DIR/scripts/himmel-update.sh"; then mutated=no; fi
assert_eq "the mutation changed the copy" "yes" "$mutated"
run_only_marketplace
assert_eq "mutated copy: runs to a clean exit" "0" "$rc"
assert_eq "mutated copy: no marketplace update call is recorded" "" "$calls"

echo
# shellcheck disable=SC2154 # pass/fail assigned by the sourced fixtures lib
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0

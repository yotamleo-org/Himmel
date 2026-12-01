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

echo "Test 20: a successful update ends with one proof runner call, a failed one has none"
make_repo_channel
git -C "$CHECKOUT_DIR" push --quiet -u origin "HEAD:$CHECKOUT_ORIG_BRANCH" 2>/dev/null
cp "$(dirname "$SCRIPT")/lib/plugin-cache-drift.sh" "$CHECKOUT_DIR/scripts/lib/"
mkdir -p "$CHECKOUT_DIR/scripts/proof"
export PROOF_CALLS="$TMP/proof.calls"
cat > "$CHECKOUT_DIR/scripts/proof/run.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$0" >> "$PROOF_CALLS"
exit 1
STUB
update_with_claude_exit() {
    : > "$PROOF_CALLS"
    printf '#!/bin/sh\nexit %s\n' "$1" > "$TMP/proof-claude"
    chmod +x "$TMP/proof-claude"
    rc=0
    HIMMEL_UPDATE_CLAUDE_BIN="$TMP/proof-claude" HIMMEL_UPDATE_AUTOSTASH='' \
        bash "$CHECKOUT_DIR/scripts/himmel-update.sh" >/dev/null 2>&1 || rc=$?
}
update_with_claude_exit 0
assert_eq "a successful update exits 0 although the proof runner exits 1" "0" "$rc"
assert_eq "a successful update calls the proof runner once" "$CHECKOUT_DIR/scripts/proof/run.sh" "$(cat "$PROOF_CALLS")"
update_with_claude_exit 3
assert_eq "a failed update exits 1" "1" "$rc"
assert_eq "a failed update does not call the proof runner" "" "$(cat "$PROOF_CALLS")"

echo
# shellcheck disable=SC2154 # pass/fail assigned by the sourced fixtures lib
echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
exit 0

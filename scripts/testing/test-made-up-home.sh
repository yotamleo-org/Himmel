#!/usr/bin/env bash
# Promise: a path test built on testlib-made-up-home.sh cannot quietly reach the real home, a real tool or a real remote.
# Tests: scripts/testing/testlib-made-up-home.sh
# Deterministic: scratch roots and stubs only, no network, no clock, no fixed wait; reads the committed HEAD.
# shellcheck disable=SC2015,SC2016  # ok/no never fail; the single-quoted bash -c body expands inside the made-up home
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=testlib-made-up-home.sh
# shellcheck disable=SC1091
. "$HERE/testlib-made-up-home.sh"
muh_need git tar

pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass+1)); }
no() { echo "  FAIL  $1"; fail=$((fail+1)); }

out="$( (muh_need git) 2>&1)" && [ -z "$out" ] && ok "need: a present tool passes" || no "need: present tool: $out"
rc=0; out="$( (muh_need git muh-no-such-tool; echo went-on) 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && [ "$out" = "made-up-home: missing tool: muh-no-such-tool" ] \
    && ok "need: a missing tool leaves with one line naming it" || no "need: missing tool (rc=$rc): $out"

muh_new one
[ -d "$MUH_HOME" ] && [ -d "$MUH_TMP" ] && [ -d "$MUH_BIN" ] && [ -f "$MUH_CALLS" ] && [ ! -s "$MUH_CALLS" ] \
    && ok "new: root with home, tmp, bin and an empty call log" || no "new: root is incomplete"
gone="$(bash -c '. "$1"; muh_new two; printf %s "$MUH_ROOT"' _ "$HERE/testlib-made-up-home.sh")"
[ -n "$gone" ] && [ ! -e "$gone" ] && ok "new: the root is removed on exit" || no "new: root left behind: $gone"

export MUH_PROBE=outside
out="$(muh_run bash -c 'printf "%s|%s|%s|%s|%s" "$HOME" "$PRE_COMMIT_HOME" "${MUH_PROBE-unset}" "$GIT_ALLOW_PROTOCOL" "$(git config --global user.name)"')"
[ "$out" = "$MUH_HOME|$MUH_HOME/.pre-commit|unset|file|Made Up" ] \
    && ok "run: made-up home and identity, a caller variable stays out" || no "run: $out"
muh_keep MUH_PROBE
out="$(muh_run printenv MUH_PROBE)"
[ "$out" = outside ] && ok "run: muh_keep lets a named variable through" || no "keep: $out"
muh_keep HOME
[ "$(muh_run printenv HOME)" = "$MUH_HOME" ] && ok "run: a kept HOME does not replace the made-up one" || no "keep: HOME got out"
muh_new fresh
rc=0; muh_run printenv MUH_PROBE >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && ok "keep: a new root forgets kept variables" || no "keep: MUH_PROBE still passed"

printf 'canned line\n' >"$MUH_TMP/canned"
muh_stub muhtool 3 "$MUH_TMP/canned"
rc=0; out="$(muh_run muhtool a 'b c')" || rc=$?
[ "$rc" -eq 3 ] && [ "$out" = "canned line" ] && ok "stub: first on PATH, exit status and printed file" || no "stub (rc=$rc): $out"
muh_run muhtool
[ "$(muh_calls muhtool)" = 2 ] && [ "$(muh_calls other)" = 0 ] && ok "calls: counts this tool only" || no "calls: muhtool $(muh_calls muhtool), other $(muh_calls other)"
muh_stub quiet
muh_no_calls quiet other && ok "no_calls: an uncalled stand-in passes" || no "no_calls: uncalled refused"
rc=0; out="$(muh_no_calls quiet muhtool 2>&1)" || rc=$?
[ "$rc" -ne 0 ] && grep -q 'stand-in muhtool was called 2' <<<"$out" \
    && ok "no_calls: a called stand-in is refused" || no "no_calls (rc=$rc): $out"

muh_repo scripts/lib
head="$(muh_run git -C "$MUH_REPO" rev-parse HEAD)"
[ -f "$MUH_REPO/scripts/lib/fixture-tempdir.sh" ] && [ ! -e "$MUH_REPO/scripts/testing" ] \
    && [ "$(muh_run git -C "$MUH_REPO" rev-parse origin/main origin/HEAD)" = "$head
$head" ] && [ ! -e "$MUH_REPO/.git/objects/info/alternates" ] && [ ! -e "$MUH_REPO/.git/hooks/pre-push" ] \
    && ok "repo: the named folders of HEAD, origin/main and origin/HEAD, no ties" || no "repo: not as described"
muh_fenced && ok "fenced: a fresh home and repository pass" || no "fenced: refused a clean root"
muh_run git -C "$MUH_REPO" remote set-url --push origin "$MUH_ROOT/elsewhere.git"
rc=0; muh_fenced 2>/dev/null || rc=$?
[ "$rc" -ne 0 ] && ok "fenced: another push address is refused" || no "fenced: foreign origin passed"

muh_new missing
rc=0; muh_repo muh/no-such-folder >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] && ok "repo: a folder HEAD does not have is refused" || no "repo: missing folder passed"

muh_new fence
inside="$MUH_HOME"
MUH_HOME="${MUH_ROOT%/*}/outside"
rc=0; muh_fenced 2>/dev/null || rc=$?
[ "$rc" -ne 0 ] && ok "fenced: a home outside the root is refused" || no "fenced: outside home passed"
MUH_HOME="$inside"

real="$MUH_TMP/realhome"
mkdir -p "$real"
rc=0; out="$(HOME="$real" bash -c '. "$1"; muh_new marked; muh_fenced 2>&1 && echo clean; echo x >>"$HOME/.gitconfig"; muh_fenced 2>&1' _ "$HERE/testlib-made-up-home.sh")" || rc=$?
[ "$rc" -ne 0 ] && grep -qx clean <<<"$out" && grep -q 'the real home changed' <<<"$out" \
    && ok "fenced: a written real home is refused" || no "fenced: marker (rc=$rc): $out"

muh_new keyring
muh_keep DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR
found="$(muh_run bash -c 'command -v secret-tool busctl security')"
want="$MUH_BIN/secret-tool
$MUH_BIN/busctl
$MUH_BIN/security"
[ "$found" = "$want" ] && ok "keyring: no real keyring tool is found on PATH" || no "keyring: a real keyring tool is found: $found"
got=""
if [ "$found" = "$want" ]; then
    printf 'made-up-value' | muh_run secret-tool store --label row service himmel key MUH_ROW scope user
    got="$(muh_run secret-tool lookup service himmel key MUH_ROW scope user)"
fi
[ "$got" = made-up-value ] && grep -q made-up-value "$MUH_HOME/keyring.tsv" \
    && ok "keyring: a save lands in the made-up home" || no "keyring: a save cannot leave the made-up home"
out="$(muh_run bash -c 'printf "%s|%s|%s" "$DBUS_SESSION_BUS_ADDRESS" "$XDG_RUNTIME_DIR" "$HIMMEL_SECRETS_RUNTIME_DIR"')"
[ "$out" = "unix:path=$MUH_ROOT/no-bus|$MUH_ROOT/runtime|$MUH_ROOT/runtime" ] && [ ! -e "$MUH_ROOT/no-bus" ] && [ ! -e "$MUH_ROOT/runtime/bus" ] \
    && ok "keyring: the session bus is a dead path, also when a caller keeps the real one" || no "keyring: bus: $out"

rc=0; out="$(muh_new inner 2>&1; echo went-on)" || rc=$?
[ "$rc" -ne 0 ] && [ "$out" = "made-up-home: muh_new called in a subshell; call it in the test's own shell" ] && [ -d "$MUH_ROOT" ] \
    && ok "new: a call in a subshell is refused and the parent's root stays" || no "new: subshell (rc=$rc): $out"

echo "made-up-home: $pass passed, $fail failed"
[ "$fail" -eq 0 ]

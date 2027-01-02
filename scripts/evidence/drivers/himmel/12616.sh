#!/usr/bin/env bash
# evidence: The T3 lifecycle harness's macOS leftovers scan stays quiet under the guest zsh when no himmel file exists and still reports one that does, and its adopter-settings compare ignores the empty enabledPlugins and extraKnownMarketplaces that claude plugin marketplace remove leaves while still flagging a real leftover entry.
# verify: fix
# mutate: scripts/verify/t3-lifecycle-vm.sh::vmux "bash -c $(printf '%q' "$scan")"
# not-shown: a real macOS Tart guest and the claude CLI that writes the empty containers, which a local zsh and a hand-written settings.json stand in for (zsh NOMATCH: https://zsh.sourceforge.io/Doc/Release/Options.html)
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/verify/t3-lifecycle-vm.sh ] || { echo "setup: t3-lifecycle-vm.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }
command -v zsh >/dev/null 2>&1 || { echo "setup: zsh absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12616.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
lib="$PWD/scripts/verify/t3-lifecycle-vm.sh"
mkdir -p "$w/guest/.claude" "$w/guest/.t3-harness" "$w/guest/Library/LaunchAgents" "$w/guest/.local/bin" || { echo "setup: no fixture home"; exit 2; }

scan() {
    HIMMEL_VERIFY_HOME="$w/verify" HOME="$w/guest" PATH=/usr/bin:/bin \
        bash -c '. "$1"; vmux() { zsh -c "$1"; }; mac_leftovers' _ "$lib" 2>&1
}

echo "== leftovers scan under zsh with no himmel file"
out=$(scan)
rc=$?
[ "$rc" = 0 ] || fail "the scan exited $rc"
[ -z "$out" ] || fail "the scan printed on a clean guest"

echo "== leftovers scan under zsh with one himmel file"
: >"$w/guest/.local/bin/himmel-x"
out=$(scan)
[ "$out" = "$w/guest/.local/bin/himmel-x" ] || fail "the scan did not report the leftover"

compare() {
    HIMMEL_VERIFY_HOME="$w/verify" HOME="$w/guest" \
        bash -c '. "$1"; vexec() { bash -c "$1"; }; seed_settings_kept' _ "$lib" >/dev/null 2>&1
}

kept=$(HIMMEL_VERIFY_HOME="$w/verify" HOME="$w/guest" bash -c '. "$1"; printf %s "$KEPT"' _ "$lib")
[ -n "$kept" ] || fail "the harness names no kept settings"

echo "== settings compare"
echo '{"env":{"A":"1"}}' >"$w/guest/.t3-harness/seed-settings.json"
jq -n "$kept"' + {"env":{"A":"1"},"enabledPlugins":{},"extraKnownMarketplaces":{}}' >"$w/guest/.claude/settings.json"
compare || fail "empty plugin containers were reported as a settings change"
jq -n "$kept"' + {"env":{"A":"1"},"enabledPlugins":{"x@y":true}}' >"$w/guest/.claude/settings.json"
! compare || fail "a leftover plugin entry was not flagged"
echo "EVIDENCE-CLAIM holds"

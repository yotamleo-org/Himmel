#!/usr/bin/env bash
# evidence: a plain Antigravity backstop install leaves a bare Antigravity and the .gemini home vanilla, a Himmel profile home stays wired, and the global backstop is opt-in and removable without touching the user's own hooks.
# not-shown: a live Antigravity session or T3 Code (https://github.com/pingdotgg/t3code), which the sandbox has neither, and macOS
# billed-exempt: the driver runs the installer against a scratch HOME and T3 home; no model call is made
# verify: feature
# mutate: scripts/antigravity/install-antigravity-backstop.sh::case "$profile_hexes" in
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
inst="$PWD/scripts/antigravity/install-antigravity-backstop.sh"
[ -f "$inst" ] || fail "the installer is absent at this commit"

w="$(mktemp -d "${HOME:?}/ev-12595.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" T3CODE_HOME="$w/t3" HIMMEL_CONFIG_DIR="$w/conf"
unset HIMMEL_PRIMARY_ROOT
u="$T3CODE_HOME/userdata"; agy="$u/providers"; agy="$agy/antigravity"
hex() { printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1; }
bare="$agy/$(hex antigravity)"
prof="$agy/$(hex antigravity_worker)"
extra="$agy/extrahome"
mkdir -p "$HIMMEL_CONFIG_DIR" "$HOME" "$bare/config" "$prof/config" "$extra/config" || fail "fixture folders"
user_hook='{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]}}'
printf '%s\n' "$user_hook" >"$bare/config/hooks.json"

bad=""
# shellcheck disable=SC2329 # has_key is called through yn
has_key() { jq -e 'has("himmel-antigravity-backstop")' "$1" >/dev/null 2>&1; }
user_kept() { jq -e '.["custom-user-hook"].Stop[0].command == "true"' "$1" >/dev/null 2>&1; }
step() {
    local label="$1" want="$2" got="$3"
    echo "$label -> $got (expected $want)"
    [ "$got" = "$want" ] || bad="$bad [$label]"
}
yn() { if "$@"; then echo wired; else echo vanilla; fi; }

echo "a plain run, as himmel-update makes it"
bash "$inst" >"$w/plain.out" 2>&1 || fail "the plain installer run exited non-zero: $(cat "$w/plain.out")"
step "bare antigravity home" vanilla "$(yn has_key "$bare/config/hooks.json")"
step "the .gemini home/config/hooks.json" vanilla "$(if [ -e "$HOME/.gemini/config/hooks.json" ]; then echo wired; else echo vanilla; fi)"
step "profile home config/hooks.json" wired "$(yn has_key "$prof/config/hooks.json")"
step "extra provider home" vanilla "$(yn has_key "$extra/config/hooks.json")"
rm -f "$prof/config/hooks.json"

echo "a profile home named with --home"
bash "$inst" --home "$prof" >"$w/home.out" 2>&1 || fail "the --home run exited non-zero: $(cat "$w/home.out")"
step "profile home" wired "$(yn has_key "$prof/config/hooks.json")"
step "bare antigravity home" vanilla "$(yn has_key "$bare/config/hooks.json")"

echo "opting in, then out"
bash "$inst" --enable-global >"$w/enable.out" 2>&1 || fail "--enable-global exited non-zero: $(cat "$w/enable.out")"
step "the .gemini home after --enable-global" wired "$(yn has_key "$HOME/.gemini/config/hooks.json")"
step "non-profile provider home after --enable-global" wired "$(yn has_key "$extra/config/hooks.json")"
bash "$inst" --disable-global >"$w/disable.out" 2>&1 || fail "--disable-global exited non-zero: $(cat "$w/disable.out")"
marker="${HIMMEL_CONFIG_DIR}/agy-global-backstop"
step "opt-in marker after --disable-global" gone "$(if [ -e "$marker" ]; then echo present; else echo gone; fi)"
step "the .gemini home after --disable-global" vanilla "$(yn has_key "$HOME/.gemini/config/hooks.json")"
step "bare home after --disable-global" vanilla "$(yn has_key "$bare/config/hooks.json")"
step "the user's own hook in the bare home" kept "$(if user_kept "$bare/config/hooks.json"; then echo kept; else echo lost; fi)"
step "non-profile provider home after --disable-global" vanilla "$(yn has_key "$extra/config/hooks.json")"
step "profile home after --disable-global" wired "$(yn has_key "$prof/config/hooks.json")"

echo "a computer whose only hook is in an extra account folder, updated twice"
printf '%s\n' '{"custom-user-hook":{"Stop":[{"type":"command","command":"true","timeout":5}]},"himmel-antigravity-backstop":{}}' >"$extra/config/hooks.json"
bash "$inst" >"$w/folder1.out" 2>&1 || fail "the first update run exited non-zero: $(cat "$w/folder1.out")"
bash "$inst" >"$w/folder2.out" 2>&1 || fail "the second update run exited non-zero: $(cat "$w/folder2.out")"
step "the account folder's hook is refreshed" refreshed "$(if jq -e '.["himmel-antigravity-backstop"].PreToolUse' "$extra/config/hooks.json" >/dev/null 2>&1; then echo refreshed; else echo stale; fi)"
step "the user's own hook in that folder" kept "$(if user_kept "$extra/config/hooks.json"; then echo kept; else echo lost; fi)"
step "the .gemini home stays without the hook" vanilla "$(yn has_key "$HOME/.gemini/config/hooks.json")"

echo "a computer that already has the .gemini entry"
mkdir -p "$HOME/.gemini/config"
printf '{"himmel-antigravity-backstop":{}}\n' >"$HOME/.gemini/config/hooks.json"
bash "$inst" >"$w/existing.out" 2>&1 || fail "the run on an existing computer exited non-zero: $(cat "$w/existing.out")"
step "the existing .gemini entry is refreshed" refreshed "$(if jq -e '.["himmel-antigravity-backstop"].PreToolUse' "$HOME/.gemini/config/hooks.json" >/dev/null 2>&1; then echo refreshed; else echo stale; fi)"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

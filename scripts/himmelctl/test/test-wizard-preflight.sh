#!/usr/bin/env bash
# test-wizard-preflight.sh: hermetic tests for the install wizard's preflight-first gate.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

preflight_cwd="$work/suite-cwd"; mkdir -p "$preflight_cwd"; cd "$preflight_cwd"

build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  for _t in "${_present[@]}"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  for _t in t3 codex gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' > "$_stub/$_t"; chmod +x "$_stub/$_t"; done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

stub1="$work/case1"; mkdir -p "$stub1"
c1path=$(build_path "$stub1" bash git python3 npm -- jq claude)
PATH="$c1path" command -v jq >/dev/null 2>&1 \
  && fail "case1 sanity: jq should be absent on the stub PATH"
h1="$work/h1"; mkdir -p "$h1"
set +e
out=$(PATH="$c1path" HOME="$h1" HIMMELCTL_CACHE_DIR="$h1.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$h1.himmelctl-cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "case1: missing jq should exit non-zero (got $rc)"
grepq "$out" 'jq' \
  || fail "case1: missing-tool message should mention jq (got: $out)"
echo "ok: case1 non-interactive missing jq -> message + exit non-zero"

stub2="$work/case2"; mkdir -p "$stub2"
c2path=$(build_path "$stub2" bash git jq python3 npm -- )
h2="$work/h2"; mkdir -p "$h2"
set +e
out=$(PATH="$c2path" HOME="$h2" HIMMELCTL_CACHE_DIR="$h2.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$h2.himmelctl-cache/luna-config.json" \
      "$node_bin" "$wizard" install --dry-run </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "case2: all tools present should reach preflight OK (got rc=$rc)"
grepq "$out" 'preflight OK' \
  || fail "case2: expected 'preflight OK' (got: $out)"
echo "ok: case2 all hard-gate tools present -> install --dry-run reaches preflight OK"

stub3="$work/case3"; mkdir -p "$stub3"
log3="$work/case3-pkgmgr.log"
c3path=$(build_path "$stub3" bash git python3 npm -- jq claude)
for t in brew sudo apt-get; do printf '#!/bin/sh\necho called >> "%s"\n' "$log3" > "$stub3/$t"; chmod +x "$stub3/$t"; done
if [ "$(uname -s)" = Darwin ]; then line3='jq (brew install jq)'; else line3='jq (sudo apt-get install -y jq)'; fi
for user_scope in 0 1; do
  h3="$work/h3-$user_scope"; mkdir -p "$h3/.himmelctl-cache"
  [ "$user_scope" = 0 ] || printf '{}' > "$h3/.himmelctl-cache/install-profile.json"
  set +e
  out=$(PATH="$c3path" HOME="$h3" HIMMEL_USER_SCOPE_INSTALL="$user_scope" HIMMELCTL_CACHE_DIR="$h3/.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$h3/.himmelctl-cache/luna-config.json" HIMMELCTL_INTERACTIVE=1 \
        "$node_bin" "$wizard" install <<<"y" 2>&1); rc=$?
  set -e
  [ "$rc" -eq 1 ] || fail "case3: missing jq must stop the install (older install: $user_scope, rc=$rc): $out"
  grepq "$out" -F "$line3" || fail "case3: want the line that installs jq (older install: $user_scope): $out"
  [ ! -e "$log3" ] || fail "case3: Himmel installed something itself: $(cat "$log3")"
done
echo "ok: case3 interactive missing jq -> the line to install it, nothing installed, stop"

stub5="$work/case5"; mkdir -p "$stub5"
c5path=$(build_path "$stub5" bash git jq python3 npm -- )
h5="$work/h5"; mkdir -p "$h5"
set +e
out=$(PATH="$c5path" HOME="$h5" HIMMELCTL_CACHE_DIR="$h5.himmelctl-cache" HIMMEL_LUNA_CONFIG_PATH="$h5.himmelctl-cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
      "$node_bin" "$wizard" install uninstall </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "case5: 'install uninstall' should hard-error with rc=2 (got rc=$rc): $out"
grepq "$out" "multiple subcommands given ('install' and 'uninstall')" \
  || fail "case5: expected the multiple-subcommands error message (got: $out)"
grepq "$out" 'preflight OK' \
  && fail "case5: a rejected arg line must not reach the preflight gate (got: $out)"
grepq "$out" 'derived:' \
  && fail "case5: a rejected arg line must derive/run nothing (got: $out)"
echo "ok: case5 'install uninstall' -> rc=2 multiple-subcommands error, nothing derived or run"

echo "PASS"

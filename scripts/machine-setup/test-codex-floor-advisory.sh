#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; macOS and Linux. Hermetic: a fake codex on PATH, a synthetic HOME, no sudo, never the real /etc/codex or ~/.codex.
# billed-exempt: no codex runs here
# Promise: station setup keeps telling the operator when the Codex floor is missing or has drifted, never writes it itself, and never fails the setup over it
set -u
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
A="$HERE/codex-floor-advisory.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir test-codex-floor-advisory)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
expect() {
  local name="$1" want="$2" needle="$3" out rc
  shift 3
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<< "$out"; then ok "$name"; else bad "$name (want rc=$want, got rc=$rc): $out"; fi
}

[ -f "$A" ] || { bad "codex-floor-advisory.sh exists"; echo "FAILED: $fails"; exit 1; }

mkdir -p "$T/bin" "$T/nocodex" "$T/home" "$T/none" "$T/floor" "$T/drift"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/codex"
chmod +x "$T/bin/codex"
for x in bash sh dirname cat cmp mktemp install python3 mkdir rm; do
  p="$(command -v "$x" 2>/dev/null)" && ln -sf "$p" "$T/nocodex/$x"
done
cp "$REPO/scripts/codex/codex-requirements.toml" "$T/floor/requirements.toml"
echo 'allowed_sandbox_modes = ["read-only"]' > "$T/drift/requirements.toml"

adv() {
  local dir="$1"
  shift
  env -i HOME="$T/home" PATH="$T/bin:$T/nocodex" HIMMEL_PATH="$REPO" HIMMEL_CODEX_FLOOR_DIR="$dir" "$(command -v bash)" "$A" "$@"
}

expect "no codex: skipped, exit 0" 0 "skipped: no codex" env -i HOME="$T/home" PATH="$T/nocodex" HIMMEL_PATH="$REPO" HIMMEL_CODEX_FLOOR_DIR="$T/none" "$(command -v bash)" "$A"
expect "a codex named by CODEX_BIN counts though none is on PATH" 0 "NOT INSTALLED" env -i HOME="$T/home" PATH="$T/nocodex" CODEX_BIN="$T/bin/codex" HIMMEL_PATH="$REPO" HIMMEL_CODEX_FLOOR_DIR="$T/none" "$(command -v bash)" "$A"
mkdir -p "$T/other bin"
cp "$T/bin/codex" "$T/other bin/codex-nightly"
named=(env -i HOME="$T/home" PATH="$T/other bin:$T/nocodex" HIMMEL_PATH="$REPO" HIMMEL_CODEX_FLOOR_DIR="$T/floor")
expect "the printed check names the codex that CODEX_BIN chose" 0 'other\ bin/codex-nightly' "${named[@]}" CODEX_BIN="$T/other bin/codex-nightly" "$(command -v bash)" "$A"
expect "a CODEX_BIN that is only a name is printed as its path" 0 'other\ bin/codex-nightly' "${named[@]}" CODEX_BIN=codex-nightly "$(command -v bash)" "$A"
expect "a CODEX_BIN that leads nowhere is named in the skip" 0 "skipped: no codex at CODEX_BIN ($T/gone)" "${named[@]}" CODEX_BIN="$T/gone" "$(command -v bash)" "$A"
expect "floor missing: names it and the sudo command, exit 0" 0 "NOT INSTALLED" adv "$T/none"
out="$(adv "$T/none" 2>&1)"
if grep -qF "sudo install -d -m 0755 /etc/codex && sudo install -m 0644" <<< "$out" && grep -qF "codex-requirements.toml" <<< "$out"; then ok "missing floor prints the one-line root install"; else bad "no install command: $out"; fi
if grep -qF -- "--codex" <<< "$out"; then bad "a codex from PATH is named in the check: $out"; else ok "without CODEX_BIN the check picks codex from PATH"; fi
if grep -qF "verify-codex-floor-live.sh" <<< "$out"; then ok "missing floor points at the live probe"; else bad "no live probe pointer: $out"; fi
expect "floor installed: says so, exit 0" 0 "INSTALLED" adv "$T/floor"
expect "floor drifted: says so, exit 0" 0 "DIFFERS" adv "$T/drift"
expect "floor drifted: names the live probe" 0 "verify-codex-floor-live.sh" adv "$T/drift"
expect "--strict fails a missing floor" 1 "NOT INSTALLED" adv "$T/none" --strict
expect "--strict fails a drifted floor" 1 "DIFFERS" adv "$T/drift" --strict
expect "--strict passes an installed floor" 0 "INSTALLED" adv "$T/floor" --strict
expect "--strict still skips when codex is absent" 0 "skipped: no codex" env -i HOME="$T/home" PATH="$T/nocodex" HIMMEL_PATH="$REPO" HIMMEL_CODEX_FLOOR_DIR="$T/none" "$(command -v bash)" "$A" --strict
expect "unknown argument is refused" 2 "unknown argument" adv "$T/none" --nope

mkdir -p "$T/sp repo/scripts"
ln -s "$REPO/scripts/codex" "$T/sp repo/scripts/codex"
expect "a checkout path with a space is quoted for the shell" 0 'sp\ repo/scripts/codex/verify-codex-floor-live.sh' env -i HOME="$T/home" PATH="$T/bin:$T/nocodex" HIMMEL_PATH="$T/sp repo" HIMMEL_CODEX_FLOOR_DIR="$T/drift" "$(command -v bash)" "$A"

mkdir -p "$T/rootonly"
cp "$T/floor/requirements.toml" "$T/rootonly/requirements.toml"
chmod 000 "$T/rootonly/requirements.toml"
if [ -r "$T/rootonly/requirements.toml" ]; then
  echo "SKIP - unreadable floor file row (this user can read a mode 000 file)"
else
  expect "an unreadable floor file is not called different" 0 "CANNOT BE READ" adv "$T/rootonly"
fi

mkdir -p "$T/closed" "$T/dangling"
cp "$T/drift/requirements.toml" "$T/closed/requirements.toml"
ln -s /nonexistent "$T/dangling/requirements.toml"
chmod 000 "$T/closed"
if [ -x "$T/closed" ]; then
  echo "SKIP - closed floor dir rows (this user can traverse a mode 000 directory)"
else
  out="$(adv "$T/closed" 2>&1)"
  if grep -qF "CANNOT BE READ" <<< "$out" && ! grep -qF "sudo install" <<< "$out"; then ok "an unreadable floor dir prints no install command"; else bad "unreadable floor dir: $out"; fi
  expect "--strict fails an unreadable floor dir" 1 "CANNOT BE READ" adv "$T/closed" --strict
fi
chmod 755 "$T/closed"
out="$(adv "$T/dangling" 2>&1)"
if grep -qF "DIFFERS" <<< "$out" && ! grep -qF "sudo install" <<< "$out"; then ok "a dangling floor link prints no install command"; else bad "dangling floor link: $out"; fi

if [ -z "$(ls -A "$T/none")" ]; then ok "a missing floor is never written by the advisory"; else bad "the advisory wrote into the floor dir"; fi
if [ "$(cat "$T/drift/requirements.toml")" = 'allowed_sandbox_modes = ["read-only"]' ]; then ok "a drifted floor is never overwritten"; else bad "the advisory rewrote a drifted floor"; fi
if [ -z "$(ls -A "$T/home")" ]; then ok "the synthetic HOME stays empty"; else bad "the advisory wrote into HOME"; fi

if grep -q 'codex-floor-advisory.sh' "$HERE/macos.sh"; then ok "macos.sh runs the advisory"; else bad "macos.sh does not run the advisory"; fi
if grep -q 'codex-floor-advisory.sh' "$HERE/ubuntu.sh"; then ok "ubuntu.sh runs the advisory"; else bad "ubuntu.sh does not run the advisory"; fi
printf '#!/bin/sh\necho "$*" >> "%s/sudo.log"\nexit 1\n' "$T" > "$T/bin/sudo"
chmod +x "$T/bin/sudo"
adv "$T/none" >/dev/null 2>&1
adv "$T/drift" --strict >/dev/null 2>&1
if [ ! -e "$T/sudo.log" ]; then ok "the advisory only prints sudo, never runs it"; else bad "the advisory ran sudo: $(cat "$T/sudo.log")"; fi

[ "$fails" -eq 0 ] && { echo "PASS"; exit 0; }
echo "FAILED: $fails"; exit 1

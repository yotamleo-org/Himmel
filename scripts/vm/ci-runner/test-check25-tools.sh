#!/usr/bin/env bash
# Promise: the tool installer of the runner machines installs only pinned, checked tools, says what is missing and runs no install step on a dry run.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TOOLS="$ROOT/scripts/vm/ci-runner/check25-tools.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

out="$(PATH=/nonexistent "$BASH" "$TOOLS" --dry-run 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "check25-tools --dry-run exits 0 as non-root"; else bad "check25-tools --dry-run rc=$rc"; fi
for f in 'chrome-headless-shell-linux*/chrome-headless-shell' gitleaks_8 'node-v' 'bun-v' bubblewrap ffmpeg shellcheck 'chromium-headless-shell' 'loginctl enable-linger runner'; do
    if grep -qF -- "$f" <<< "$out"; then ok "installer covers $f"; else bad "installer lacks $f"; fi
done
if [ "$(grep -vc '^DRY-RUN' <<< "$out")" -eq 0 ]; then ok "installer --dry-run only prints"; else bad "installer --dry-run printed a non-DRY-RUN line"; fi
steps="$(sed -e '1,/run as root/d' -e '/^$/d' "$TOOLS")"
if [ -n "$steps" ] && [ "$(grep -vcE '^(run|sh_run) ' <<< "$steps")" -eq 0 ]; then ok "every install step goes through the dry-run switch"; else bad "an install step goes past the dry-run switch"; fi
pins="$(grep -c '_SHA256=[0-9a-f]\{64\}$' "$TOOLS")"
if [ "$pins" -eq 3 ]; then ok "node, bun and gitleaks are each pinned to a sha256"; else bad "sha256 pins: $pins of 3"; fi
loads="$(grep -c 'curl -fsSLo' <<< "$out")"
if [ "$loads" -eq 3 ]; then ok "three downloads"; else bad "downloads: $loads of 3"; fi
for k in NODE BUN GITLEAKS; do
    v="$(sed -n "s/^${k}_VERSION=//p" "$TOOLS")"
    if grep -qE "ARG ${k}_VERSION=$v\$" "$ROOT/.github/ci-image/Dockerfile"; then ok "$k pin matches the hosted CI image ($v)"; else bad "$k pin $v drifted from .github/ci-image/Dockerfile"; fi
    sum="$(sed -n "s/^${k}_SHA256=//p" "$TOOLS")"
    if grep -qE "curl -fsSLo ([^ ]+) [^ ]*v$v/[^ ]+ && echo '$sum  \1' \| sha256sum -c - && " <<< "$out"; then ok "the $k download is checked against its own sum before it is unpacked"; else bad "the $k download is not checked against its own sum"; fi
done
vout="$(PATH=/nonexistent "$BASH" "$TOOLS" --verify 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "--verify fails when tools are absent"; else bad "--verify rc=$rc on an empty PATH"; fi
for f in ffmpeg ffprobe gitleaks chromium bwrap shellcheck bun "node-v$(sed -n 's/^NODE_VERSION=//p' "$TOOLS")" linger; do
    if grep -qF -- "$f" <<< "$vout"; then ok "--verify checks $f"; else bad "--verify does not check $f"; fi
done
bash "$TOOLS" --bogus > /dev/null 2>&1; rc=$?; if [ "$rc" -eq 2 ]; then ok "an unknown installer flag is refused"; else bad "unknown flag rc=$rc"; fi
if [ "$(id -u)" != 0 ]; then
    bash "$TOOLS" > /dev/null 2>&1; rc=$?
    if [ "$rc" -eq 3 ]; then ok "the installer refuses to run for real as a non-root user"; else bad "non-root install rc=$rc"; fi
fi

GUEST="$ROOT/scripts/vm/ci-runner/guest-provision.sh"
if grep -qE '^bash "[$]here/check25-tools.sh"$' "$GUEST" && grep -qE '^bash "[$]here/check25-tools.sh" --verify$' "$GUEST"; then ok "guest-provision.sh runs and verifies the installer"; else bad "guest-provision.sh does not call check25-tools.sh"; fi

if [ "$fails" -eq 0 ]; then echo "PASS: $0"; exit 0; fi
echo "FAILED: $fails case(s)" >&2
exit 1

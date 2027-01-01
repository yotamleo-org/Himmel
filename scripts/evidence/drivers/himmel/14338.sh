#!/usr/bin/env bash
# evidence: The installer and CI image agree on Bun 1.5.0 or later and its checksum. Changing HOME alone leaves the settings path at the account home under the recorder's Bun.
# verify: fix
# tools: bun
# mutate: scripts/machine-setup/installer-pins.sh::1.5.0:bun-linux-x64) echo
# not-shown: Downloading tools, the image rebuild, other package updates and worktree cleanup.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

version=$(tr -d '[:space:]' < .bun-version) || exit 2
echo "Repository Bun pin $version"
printf '1.5.0\n%s\n' "$version" | sort -V -C || fail "Bun pin predates 1.5.0"
. scripts/machine-setup/installer-pins.sh || exit 2
sum=$(bun_sha256 "$version" 2>/dev/null) || fail "installer lacks the pinned checksum"
grep -Fxq "ARG BUN_VERSION=$version" .github/ci-image/Dockerfile || fail "image version differs"
grep -Fxq "ARG BUN_SHA256=$sum" .github/ci-image/Dockerfile || fail "image checksum differs"
echo "Installer and CI image agree"

unset HIMMEL_POLICY_FOLLOWS_HOME
expected=$(node scripts/lib/policy-home.cjs path) || exit 2
actual=$(HOME="${TMPDIR:?}/other-home" bun scripts/lib/policy-home.cjs path) || fail "Bun could not resolve the settings path"
[ -n "$expected" ] && [ "$actual" = "$expected" ] || fail "changing HOME redirected settings"
echo "Settings stay at the account home under Bun $(bun --version)"
echo "EVIDENCE-CLAIM holds"

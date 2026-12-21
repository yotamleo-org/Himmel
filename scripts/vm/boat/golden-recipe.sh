#!/usr/bin/env bash
# golden-recipe.sh — build the per-run golden sandbox; runs inside the sandbox with BOAT_COMMIT and BOAT_REPO_URL set.
set -uo pipefail
trap 'exit 1' ERR
stage() { echo "stage $1 at ${SECONDS}s" >&2; }

sudo apt-get update -qq
# NodeSource nodejs bundles npm and conflicts with the npm package: https://github.com/nodesource/distributions
sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get install -y -qq git curl jq shellcheck python3 nodejs unzip ca-certificates bubblewrap openssh-client iproute2 >/dev/null
command -v npm >/dev/null

stage clone
git clone -q "${BOAT_REPO_URL:?}" "$HOME/himmel"
cd "$HOME/himmel" || exit 1
git checkout -q --detach "${BOAT_COMMIT:?}"
[ "$(git rev-parse HEAD)" = "$BOAT_COMMIT" ]
git remote remove origin

pins=scripts/station-ops/gcp-worker.sh
bun_version="$(sed -n 's/^BUN_VERSION=//p' "$pins")"
bun_sha="$(sed -n 's/^BUN_SHA256=//p' "$pins")"
stage bun
dl="$HOME/bun-download" && mkdir -p "$dl"
curl -fsSL -o "$dl/bun.zip" "https://github.com/oven-sh/bun/releases/download/bun-v${bun_version:?}/bun-linux-x64.zip"
printf '%s  %s\n' "${bun_sha:?}" "$dl/bun.zip" | sha256sum -c --quiet
unzip -q -o "$dl/bun.zip" -d "$dl"
sudo install -m 0755 "$dl/bun-linux-x64/bun" /usr/local/bin/bun

stage manifest
printf 'bun_sha %s\ncommit %s\nkernel %s\n' "$bun_sha" "$BOAT_COMMIT" "$(uname -r)"
dpkg-query -W -f='package ${Package} (${Version})\n' git curl jq shellcheck python3 nodejs unzip ca-certificates bubblewrap openssh-client iproute2
grep -E '^(ID|VERSION_ID)=' /etc/os-release

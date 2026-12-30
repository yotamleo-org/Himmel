#!/usr/bin/env bash
# install-higgsfield.sh — install or upgrade the Higgsfield CLI for this user: Homebrew on macOS, upstream's install.sh at its release tag into ~/.local on Linux.
# Usage: bash install-higgsfield.sh
# standalone-cli: operator — first install on a machine; the nightly drift run upgrades it through scripts/upstreams.json
set -uo pipefail

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || { echo "install-higgsfield: cannot load scripts/lib/prim.sh" >&2; exit 2; }

REPO=higgsfield-ai/cli
FORMULA=higgsfield-ai/tap/higgsfield

case "$(uname -s)" in
  Darwin)
    brew update --quiet || exit 1
    if brew list --versions higgsfield >/dev/null 2>&1; then verb=upgrade; else verb=install; fi
    brew "$verb" "$FORMULA" || exit 1
    want="$(brew --prefix)/bin/higgsfield"
    ;;
  Linux)
    work="$(tmpdir)" || exit 1
    trap 'rm -rf "$work"' EXIT
    curl -fsSL --max-time 30 "https://api.github.com/repos/$REPO/releases/latest" -o "$work/release.json" || exit 1
    tag="$(jq -r .tag_name "$work/release.json")"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "install-higgsfield: unexpected release tag '$tag'" >&2; exit 2; }
    curl -fsSL --max-time 30 "https://raw.githubusercontent.com/$REPO/$tag/install.sh" -o "$work/install.sh" || exit 1
    sh "$work/install.sh" --tag "$tag" --prefix "$HOME/.local" --no-hf || exit 1
    want="$HOME/.local/bin/higgsfield"
    ;;
  *) echo "install-higgsfield: supports Linux and macOS only" >&2; exit 2 ;;
esac

hash -r
found="$(command -v higgsfield || true)"
if [ "$found" != "$want" ]; then
  echo "install-higgsfield: installed $want, but 'higgsfield' runs '${found:-nothing}'. Remove that copy (npm: npm uninstall -g @higgsfield/cli) or put $(dirname "$want") first on PATH." >&2
  exit 4
fi
"$want" --version

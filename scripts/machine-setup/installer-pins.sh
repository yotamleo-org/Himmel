#!/usr/bin/env bash
# installer-pins.sh — sourced by ubuntu.sh and macos.sh: every installed tool is an exact version checked against a sha256 pinned here.
# shellcheck disable=SC2034 # the pins are consumed by the script that sources this

# nvm — install.sh at an exact tag; the clone it makes must land on NVM_COMMIT.
NVM_TAG="v0.41.0"
NVM_COMMIT="4e8758a801eea9479b32a904f31093e410ddaba4"
NVM_INSTALL_SHA256="045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b"

NODE_VERSION="26.14.0"
NODE_TARBALL_SHA256="9d71dc178e15eb59247e7acfc863b1ad501d0c8feffbec81ff775d43cfb0e8f1"
NODE_BIN_SHA256="60d8c15fd5297c82b93afb606a1031a05abff9d2b7d00dc7db1a280198a774bb"

UV_VERSION="0.13.13"
UV_SHA256="f5721ccf97321af0b405ca7d615a830a332848e3dfb293bcd93e95c829ab37a9"

CLAUDE_VERSION="2.1.337"
CLAUDE_LINUX_X64_SHA256="e102f5752019657477a0f39f9c8eed2bab7bf99e6adbbe4be10f939a8990e282"

RTK_VERSION="1.3.0"
RTK_DEB_SHA256="76d354e8ba3761d07d426122ea3561613419e8554dd72c426e791fcff1cc3864"

GH_VERSION="2.108.0"
GH_LINUX_AMD64_SHA256="09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e"

TLA2TOOLS_VERSION="1.7.4"
TLA2TOOLS_SHA256="936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"

GIT_PPA_VERSION="2.56.1-0ppa1~ubuntu24.04.1"
GIT_PPA_DEB_SHA256="393c26f55ca46ac58b8bdc193f254c0922ea690a98ebe96b3811295f7a10d754"
GIT_PPA_MAN_DEB_SHA256="783ac5f4cd3d9d01aa309441b6b1706eb311f73f840c4db24fbf1bb9fae5e2b8"

bun_sha256() {
  case "$1" in
    1.4.4) echo "bf8ccbfb2b0b80159e0f9a6d15c55317add8077534dbc6130a3edb52fccb395c" ;;
    1.4.5) echo "94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb" ;;
    *) echo "ERROR: no pinned sha256 for bun $1 — add it to installer-pins.sh after verifying the release on a VM" >&2; return 1 ;;
  esac
}

_sha256_check() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -c -; else shasum -a 256 -c -; fi
}

pin_fetch() {
  local url="$1" sha="$2" dest="$3"
  rm -f "$dest"
  if ! curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$dest" "$url"; then
    rm -f "$dest"
    echo "ERROR: download failed: $url" >&2
    return 1
  fi
  if ! printf '%s  %s\n' "$sha" "$dest" | _sha256_check >/dev/null 2>&1; then
    rm -f "$dest"
    echo "ERROR: sha256 mismatch for $url (expected $sha) — refusing to install" >&2
    return 1
  fi
}

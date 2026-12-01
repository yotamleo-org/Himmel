#!/usr/bin/env bash
# installer-pins.sh — sourced by ubuntu.sh (and read by macos.sh). Every tool
# our installer pulls onto a machine is an exact version whose bytes are
# checked against a sha256 pinned here. No `curl | sh`, no `releases/latest`.
#
# Each value was taken from the upstream-published checksum on a credential-free
# VM and cross-checked against the git tag. To
# move a pin: fetch the new artifact on a VM, verify it against the upstream
# checksum file and the tag, then change the version and the sha256 together.
# Defining the pins has no side effects.
# shellcheck disable=SC2034 # the pins are consumed by the script that sources this

# nvm — install.sh at an exact tag; the clone it makes must land on NVM_COMMIT.
NVM_TAG="v0.41.0"
NVM_COMMIT="4e8758a801eea9479b32a904f31093e410ddaba4"
NVM_INSTALL_SHA256="045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b"

# node — exact patch release (its major must equal .nvmrc); sha256 of the
# linux-x64 .tar.xz and of the bin/node inside it. This release also drops the emSign
# ECC G3 root from node's bundled CA store.
NODE_VERSION="26.13.1"
NODE_TARBALL_SHA256="5c063e46bab0fbc1c17cc445d7ff129cbdcd0471be6ed83b6ab864f8143bc864"
NODE_BIN_SHA256="d931c649850ffa7155b8ceffb400dc916ef325866e509cc52ae36e33e8fbb9a9"

# uv — GHSA-hq85-5cpj-mr62 is fixed from 0.13.4.
UV_VERSION="0.13.10"
UV_SHA256="bf65ac1a0af10f92c522d91ac096c7c0a39657647b155577e7836c2cbbb4526c"

# Claude Code — the native binary, checksum from the release manifest.
CLAUDE_VERSION="2.1.330"
CLAUDE_LINUX_X64_SHA256="f390eaa0814e6a1bff74cbb47acb74cb9c89d30ced809fe0af5af00c7bfe8ebb"

# RTK — the versioned .deb, never the mutable rtk_amd64.deb alias.
RTK_VERSION="1.2.1"
RTK_DEB_SHA256="0a56f0481565a23922662a8f05a354cc6ae7d0b16b8f7e12a39faf71e8e1694a"

# TLC — tla2tools.jar from the tlaplus release, consumed by setup-statechart.sh
# (the optional statechart check). The same bytes the pstack statechart runtime
# and scripts/handover/chief-kit/model-check-report.sh pin; a test keeps all three equal.
TLA2TOOLS_VERSION="1.7.4"
TLA2TOOLS_SHA256="936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"

# bun — the version is .bun-version; a version without a row here is refused.
bun_sha256() {
  case "$1" in
    1.4.4) echo "bf8ccbfb2b0b80159e0f9a6d15c55317add8077534dbc6130a3edb52fccb395c" ;;
    1.4.5) echo "94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb" ;;
    *) echo "ERROR: no pinned sha256 for bun $1 — add it to installer-pins.sh after verifying the release on a VM" >&2; return 1 ;;
  esac
}

# _sha256_check — verifies "<sha>  <file>" lines on stdin: sha256sum where it
# exists (Linux, and the stub the ubuntu shim test puts on PATH), else macOS shasum.
_sha256_check() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -c -; else shasum -a 256 -c -; fi
}

# pin_fetch <https-url> <sha256> <dest> — download, verify, or leave nothing.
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

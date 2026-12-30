#!/usr/bin/env bash
# installer-pins.sh — sourced by ubuntu.sh and macos.sh: every installed tool is an exact version checked against a sha256 pinned here.
# shellcheck disable=SC2034 # the pins are consumed by the script that sources this

# nvm — install.sh at an exact tag; the clone it makes must land on NVM_COMMIT.
NVM_TAG="v0.42.0"
NVM_COMMIT="2c3c81460220c3164d991cfcd68f130dc85e25e2"
NVM_INSTALL_SHA256="0c41bdc6d7fb9aa87d07a6e2dbac8584bc0ef76d59a2bfab625a83fe36917b80"

NODE_VERSION="26.15.1"
NODE_TARBALL_SHA256="382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae"
NODE_BIN_SHA256="6ed25b3b5f44fc7cc4802bd4e71535b0a55a0b693f4d60c7f134b0ee06042a33"

GO_VERSION="1.27.5"
GO_LINUX_X64_SHA256="174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91"

UV_VERSION="0.14.0"
UV_SHA256="5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9"

CLAUDE_VERSION="2.1.358"
CLAUDE_LINUX_X64_SHA256="b4867406bbf4053e627d466a46dde08b509962e4f0cd240deefc08ed440617d5"

RTK_VERSION="1.4.0"
RTK_DEB_SHA256="3dcbde4faf990e725cbfc2407351eac682fa8d65f2580f426d7de1509b8e0a5e"

GH_VERSION="2.108.0"
GH_LINUX_AMD64_SHA256="09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e"

TLA2TOOLS_VERSION="1.7.4"
TLA2TOOLS_SHA256="936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"

GIT_PPA_VERSION="2.56.1-0ppa1~ubuntu24.04.1"
GIT_PPA_DEB_SHA256="393c26f55ca46ac58b8bdc193f254c0922ea690a98ebe96b3811295f7a10d754"
GIT_PPA_MAN_DEB_SHA256="783ac5f4cd3d9d01aa309441b6b1706eb311f73f840c4db24fbf1bb9fae5e2b8"

bun_sha256() {
  case "$1:${2-bun-linux-x64}" in
    1.4.4:bun-linux-x64) echo "bf8ccbfb2b0b80159e0f9a6d15c55317add8077534dbc6130a3edb52fccb395c" ;;
    1.4.5:bun-linux-x64) echo "94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb" ;;
    # https://github.com/oven-sh/bun/releases/expanded_assets/bun-v1.5.0
    1.5.0:bun-darwin-aarch64) echo "f194c2c97c18cf3b1e55b5be86bcc6f31d8fb614e196da266986df44027e6e67" ;;
    1.5.0:bun-darwin-x64) echo "02fc11bf84ae4fc0ff8b63e744f4e25599a277109e144f65b0e2f491bc9e29d5" ;;
    1.5.0:bun-linux-aarch64) echo "24f0230bcb70747cf48920197a22ba4e057d67636381a3a764b6a77f7062f159" ;;
    1.5.0:bun-linux-x64-baseline) echo "95e57eecbe15d4570b0353bad0e9eee33656c8a4e533aee867781adbe2da701d" ;;
    1.5.0:bun-linux-x64) echo "a88270d43012c3dd0bf41f1977af753851c383b179c889ae1dba822c43533b8e" ;;
    *) echo "ERROR: no pinned sha256 for bun $1 (${2-bun-linux-x64})" >&2; return 1 ;;
  esac
}

_sha256_check() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -c -; else shasum -a 256 -c -; fi
}

pin_fetch() {
  local url="$1" sha="$2" dest="$3" try=1
  if ! [[ "$sha" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "ERROR: invalid sha256 for $url" >&2
    return 1
  fi
  rm -f "$dest"
  until curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 -o "$dest" "$url"; do
    rm -f "$dest"
    if [ "$try" -ge 3 ]; then
      echo "ERROR: download failed: $url" >&2
      return 1
    fi
    sleep $((try * 2))
    try=$((try + 1))
  done
  if ! printf '%s  %s\n' "$sha" "$dest" | _sha256_check >/dev/null 2>&1; then
    rm -f "$dest"
    echo "ERROR: sha256 mismatch for $url (expected $sha) — refusing to install" >&2
    return 1
  fi
}

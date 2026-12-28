# shellcheck shell=bash

install_pinned_bun() {
  local root="$1" want os arch asset base sha tmp rc=0
  local dest="${BUN_INSTALL:-$HOME/.bun}/bin/bun"
  want="$(tr -d '[:space:]' < "$root/.bun-version")" || return 1
  case "$(uname -s)" in Darwin) os=darwin ;; Linux) os=linux ;;
    *) echo "  bun: no release for this system, install it from https://bun.sh" >&2; return 1 ;; esac
  case "$(uname -m)" in x86_64|amd64) arch=x64 ;; arm64|aarch64) arch=aarch64 ;;
    *) echo "  bun: no release for this processor, install it from https://bun.sh" >&2; return 1 ;; esac
  asset="bun-$os-$arch"
  if [ "$asset" = bun-linux-x64 ] && ! grep -qw avx2 /proc/cpuinfo 2>/dev/null; then asset="$asset-baseline"; fi
  if [ ! -x "$dest" ]; then
    # shellcheck source=scripts/machine-setup/installer-pins.sh
    # shellcheck disable=SC1091
    . "$root/scripts/machine-setup/installer-pins.sh" || return 1
    # shellcheck source=scripts/lib/prim.sh
    # shellcheck disable=SC1091
    . "$root/scripts/lib/prim.sh" || return 1
    base="https://github.com/oven-sh/bun/releases/download/bun-v$want"
    echo "  Installing Bun $want into ${dest%/bin/bun} ..."
    mkdir -p "${dest%/*}" || return 1
    tmp="$(TMPDIR="${dest%/*}" tmpdir)" || return 1
    sha=""
    if [ "$asset" = bun-linux-x64 ]; then sha="$(bun_sha256 "$want" 2>/dev/null)" || sha=""; fi
    if [ -z "$sha" ] && curl -fsSL --proto '=https' --proto-redir '=https' --max-time 120 -o "$tmp/sums" "$base/SHASUMS256.txt"; then
      sha="$(awk -v f="$asset.zip" '$2 == f || $2 == "*" f { print $1 }' "$tmp/sums")"
    fi
    if [ -n "$sha" ] && pin_fetch "$base/$asset.zip" "$sha" "$tmp/bun.zip" \
        && python3 -I -m zipfile -e "$tmp/bun.zip" "$tmp/x" \
        && chmod 755 "$tmp/x/$asset/bun" \
        && mv -f "$tmp/x/$asset/bun" "$dest"; then  # prim-ok: tmp sits beside dest, so this is a rename
      :
    else
      rc=1
    fi
    rm -rf "$tmp"
    [ "$rc" -eq 0 ] || return 1
  fi
  "$dest" --version >/dev/null 2>&1 || return 1
  if mkdir -p "$HOME/.local/bin" && [ ! -e "$HOME/.local/bin/bun" ] && [ ! -L "$HOME/.local/bin/bun" ]; then
    ln -s "$dest" "$HOME/.local/bin/bun"
  fi
  PATH="${dest%/*}:$PATH"
  export PATH
}

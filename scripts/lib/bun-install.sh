# shellcheck shell=bash

install_pinned_bun() {
  local root="$1" want os arch asset base sha tmp
  local dest="${BUN_INSTALL:-$HOME/.bun}/bin/bun"
  case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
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
    sha="$(bun_sha256 "$want" "$asset")" || return 1
    base="https://github.com/oven-sh/bun/releases/download/bun-v$want"
    echo "  Installing Bun $want into ${dest%/bin/bun} ..."
    mkdir -p "${dest%/*}" || return 1
    (
      tmp="$(TMPDIR="${dest%/*}" tmpdir)" || exit 1
      trap 'rm -rf -- "$tmp"' EXIT
      trap 'exit 129' HUP
      trap 'exit 130' INT
      trap 'exit 143' TERM
      pin_fetch "$base/$asset.zip" "$sha" "$tmp/bun.zip" &&
        python3 -I -m zipfile -e "$tmp/bun.zip" "$tmp/x" &&
        chmod 755 "$tmp/x/$asset/bun" &&
        mv -f "$tmp/x/$asset/bun" "$dest"  # prim-ok: tmp sits beside dest, so this is a rename
    ) || return 1
  fi
  "$dest" --version >/dev/null 2>&1 || return 1
  if mkdir -p "$HOME/.local/bin" && [ ! -e "$HOME/.local/bin/bun" ] && [ ! -L "$HOME/.local/bin/bun" ]; then
    ln -s "$dest" "$HOME/.local/bin/bun"
  fi
  PATH="${dest%/*}${PATH:+:$PATH}"
  export PATH
  printf "  To use Bun in other shells, add this to your shell profile: export PATH=%q:\"\$PATH\"\n" "${dest%/*}"
}

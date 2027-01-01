#!/usr/bin/env bash
# ensure-tools.sh — best-effort install of missing required tools via the platform package manager.
set -uo pipefail

_ensure_pkg_for() {
  case "$1" in
    git)        echo git ;;
    jq)         echo jq ;;
    python3)    echo python3 ;;
    shellcheck) echo shellcheck ;;
    gitleaks)   echo gitleaks ;;
    shfmt)      echo shfmt ;;
    timeout)    echo coreutils ;;
    ffmpeg)     echo ffmpeg ;;
    rg)         echo ripgrep ;;
    fd)         case "${2:-}" in apt-get|dnf) echo fd-find ;; *) echo fd ;; esac ;;
    *)          echo "" ;;
  esac
}

_ensure_have() {
  if [ "$1" = fd ] && command -v fdfind >/dev/null 2>&1; then return 0; fi
  if [ "$1" != timeout ]; then command -v "$1" >/dev/null 2>&1; return; fi
  local c
  for c in timeout gtimeout; do
    command -v "$c" >/dev/null 2>&1 && "$c" -k 1 1 true >/dev/null 2>&1 && return 0
  done
  return 1
}

_ensure_install_cmd() {
  case "$(uname -s 2>/dev/null || echo x)" in
    Darwin) echo "brew install$(_ensure_pkgs_for brew "$@")"; return 0 ;;
  esac
  if command -v apt-get >/dev/null 2>&1; then echo "sudo apt-get install -y$(_ensure_pkgs_for apt-get "$@")"
  elif command -v pacman >/dev/null 2>&1; then echo "sudo pacman -S$(_ensure_pkgs_for pacman "$@")"
  elif command -v dnf >/dev/null 2>&1; then echo "sudo dnf install -y$(_ensure_pkgs_for dnf "$@")"
  else echo "sudo apt-get install -y$(_ensure_pkgs_for apt-get "$@") (Arch: sudo pacman -S$(_ensure_pkgs_for pacman "$@"))"
  fi
}

_ensure_pkgs_for() {
  local pm="$1" t
  shift
  for t in "$@"; do printf ' %s' "$(_ensure_pkg_for "$t" "$pm")"; done
}

ensure_name_wanted() {
  local t missing=()
  for t in "$@"; do _ensure_have "$t" || missing+=("$t"); done
  [ "${#missing[@]}" -gt 0 ] || return 0
  echo "  Not needed to go on, but some jobs want them: ${missing[*]}"
  echo "    install: $(_ensure_install_cmd "${missing[@]}")"
}

_ensure_bespoke_for() {
  case "$1" in
    node) echo "install node via nvm/fnm or https://nodejs.org -- the distro package is deliberately not used" ;;
    npm)  echo "apt's npm is 9.2 and its expired registry key fails the pre-push 'npm audit signatures' gate -- install Node+npm from NodeSource (https://github.com/nodesource/distributions), or 'sudo apt-get install -y npm && sudo npm install -g npm@11'" ;;
    *)    echo "" ;;
  esac
}

_ensure_manual_hint() {
  case "$1" in
    gh) echo "GitHub's official apt repo (https://cli.github.com/packages) or the release tarball (https://github.com/cli/cli/releases)" ;;
    *)  echo "" ;;
  esac
}

_ensure_fallback_hint() {
  case "$1" in
    gitleaks) echo "install gitleaks from its official release tarball, then re-run" ;;
    *)        echo "" ;;
  esac
}

_ensure_detect_pm() {
  if command -v apt-get >/dev/null 2>&1; then echo apt-get; return 0; fi
  if command -v dnf     >/dev/null 2>&1; then echo dnf;     return 0; fi
  if command -v brew    >/dev/null 2>&1; then echo brew;    return 0; fi
  echo ""; return 1
}

_ensure_pm_candidate() {
  local pm="$1" pkg="$2" cand out status
  case "$pm" in
    apt-get)
      command -v apt-cache >/dev/null 2>&1 || return 2
      out=$(LC_ALL=C apt-cache policy "$pkg" 2>/dev/null)
      status=$?
      [ "$status" -eq 0 ] || return 3
      cand=$(printf '%s\n' "$out" | awk -F': *' '/^[[:space:]]*Candidate:/{print $2; exit}')
      [ -n "$cand" ] && [ "$cand" != "(none)" ] && return 0
      return 1
      ;;
    dnf)
      dnf list "$pkg" >/dev/null 2>&1 && return 0
      return 1
      ;;
    brew)
      brew info --formula "$pkg" >/dev/null 2>&1 && return 0
      return 1
      ;;
    *)
      return 1
      ;;
  esac
}

_ensure_no_candidate_msg() {
  local pm="$1" t="$2"
  case "$pm" in
    apt-get) echo "$pm has no candidate for '$t' on this system" ;;
    *)       echo "$pm reported no installable candidate for '$t' (a failed metadata refresh looks the same)" ;;
  esac
}

_ensure_bun_prereq_unzip() {
  command -v unzip >/dev/null 2>&1 && return 0
  local pm sudo_pfx
  pm=$(_ensure_detect_pm) || pm=""
  [ "$pm" = brew ] && return 0
  if [ -z "$pm" ]; then
    echo "  ensure-tools: bun's installer needs unzip -- no supported package manager (apt-get/dnf/brew) found; install unzip manually, then re-run" >&2
    return 1
  fi
  if ! sudo_pfx=$(_ensure_sudo_prefix); then
    echo "  ensure-tools: bun's installer needs unzip -- run this yourself: sudo $pm install -y unzip" >&2
    return 1
  fi
  echo "  ensure-tools: installing 'unzip' via $pm (required by bun's installer)..."
  if [ "$pm" = apt-get ]; then
    $sudo_pfx apt-get update >/dev/null 2>&1 || true
    $sudo_pfx apt-get install -y unzip >/dev/null 2>&1
  else
    $sudo_pfx dnf install -y unzip >/dev/null 2>&1
  fi
  if ! command -v unzip >/dev/null 2>&1; then
    echo "  ensure-tools: bun's installer needs unzip -- run this yourself: sudo $pm install -y unzip" >&2
    return 1
  fi
  return 0
}

_ensure_install_bun() {
  if [ -x "$HOME/.bun/bin/bun" ]; then
    echo "  ensure-tools: bun is already installed at ~/.bun/bin -- not on your PATH; add it (export PATH=\"\$HOME/.bun/bin:\$PATH\") to your shell rc"
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    echo "  ensure-tools: 'bun' needs curl to bootstrap (curl not found) -- install bun manually: https://bun.sh" >&2
    return 1
  fi
  if ! _ensure_bun_prereq_unzip; then
    return 1
  fi
  echo "  ensure-tools: installing 'bun' via the official installer (https://bun.sh/install)..."
  local installer errfile lastline
  installer=$(curl -fsSL https://bun.sh/install 2>/dev/null) || installer=""
  errfile=$(mktemp "${TMPDIR:-/tmp}/ensure-tools-bun.XXXXXX" 2>/dev/null) || errfile=""
  if [ -n "$installer" ]; then
    if [ -n "$errfile" ]; then
      printf '%s' "$installer" | bash >/dev/null 2>"$errfile" && { rm -f "$errfile"; return 0; }
    else
      printf '%s' "$installer" | bash >/dev/null 2>&1 && return 0
    fi
  fi
  lastline=""
  [ -n "$errfile" ] && [ -s "$errfile" ] && lastline=$(grep -v '^[[:space:]]*$' "$errfile" | tail -n1)
  [ -n "$errfile" ] && rm -f "$errfile"
  if [ -n "$lastline" ]; then
    echo "  ensure-tools: bun official installer failed -- $lastline -- install bun manually: https://bun.sh" >&2
  else
    echo "  ensure-tools: bun official installer failed -- install bun manually: https://bun.sh" >&2
  fi
  return 1
}

# shellcheck disable=SC2120
_ensure_install_uv() {
  if [ -x "$HOME/.local/bin/uv" ] && [ "${1:-}" != upgrade ]; then
    echo "  ensure-tools: uv is already installed at ~/.local/bin -- not on your PATH; add it (export PATH=\"\$HOME/.local/bin:\$PATH\") to your shell rc"
    return 0
  fi
  if command -v curl >/dev/null 2>&1; then
    :
  else
    echo "  ensure-tools: 'uv' needs curl to bootstrap (curl not found) -- install uv manually: https://astral.sh/uv/install.sh" >&2
    return 1
  fi
  echo "  ensure-tools: installing 'uv' via the official installer (https://astral.sh/uv/install.sh)..."
  local installer errfile lastline
  installer=$(curl -fsSL https://astral.sh/uv/install.sh 2>/dev/null) || installer=""
  errfile=$(mktemp "${TMPDIR:-/tmp}/ensure-tools-uv.XXXXXX" 2>/dev/null) || errfile=""
  if [ -n "$installer" ]; then
    if [ -n "$errfile" ]; then
      printf '%s' "$installer" | sh >/dev/null 2>"$errfile" && { rm -f "$errfile"; return 0; }
    else
      printf '%s' "$installer" | sh >/dev/null 2>&1 && return 0
    fi
  fi
  lastline=""
  [ -n "$errfile" ] && [ -s "$errfile" ] && lastline=$(grep -v '^[[:space:]]*$' "$errfile" | tail -n1)
  [ -n "$errfile" ] && rm -f "$errfile"
  if [ -n "$lastline" ]; then
    echo "  ensure-tools: uv official installer failed -- $lastline -- install uv manually: https://astral.sh/uv/install.sh" >&2
  else
    echo "  ensure-tools: uv official installer failed -- install uv manually: https://astral.sh/uv/install.sh" >&2
  fi
  return 1
}

# shellcheck disable=SC2120
_ensure_install_precommit() {
  local mode="${1:-}" uv_bin uv_tool_list uv_tool_list_rc pc_installed pc_force_flag pc_err
  uv_bin=$(command -v uv 2>/dev/null) || uv_bin=""
  [ -z "$uv_bin" ] && [ -x "$HOME/.local/bin/uv" ] && uv_bin="$HOME/.local/bin/uv"
  if [ -z "$uv_bin" ]; then
    if ! _ensure_install_uv "$mode"; then
      echo "  ensure-tools: 'pre-commit' needs uv, and uv could not be installed -- install uv manually (https://astral.sh/uv/install.sh), then run: uv tool install pre-commit" >&2
      return 1
    fi
    uv_bin=$(command -v uv 2>/dev/null) || uv_bin=""
    [ -z "$uv_bin" ] && [ -x "$HOME/.local/bin/uv" ] && uv_bin="$HOME/.local/bin/uv"
  fi
  if [ -z "$uv_bin" ]; then
    echo "  ensure-tools: 'pre-commit' needs uv, and uv was just installed but is not on PATH -- add ~/.local/bin to your PATH, then run: uv tool install pre-commit" >&2
    return 1
  fi
  uv_tool_list=$("$uv_bin" tool list 2>/dev/null)
  uv_tool_list_rc=$?
  if [ "$uv_tool_list_rc" -ne 0 ]; then
    echo "  ensure-tools: '$uv_bin tool list' failed (exit $uv_tool_list_rc) -- cannot tell whether 'pre-commit' is installed; run it yourself: $uv_bin tool list" >&2
    return 1
  fi
  pc_installed=$(printf '%s\n' "$uv_tool_list" | grep '^pre-commit ') || true
  if [ "$mode" = upgrade ] && [ -n "$pc_installed" ]; then
    echo "  ensure-tools: upgrading 'pre-commit' via 'uv tool upgrade'..."
    "$uv_bin" tool upgrade pre-commit >/dev/null 2>&1 || { echo "  ensure-tools: 'uv tool upgrade pre-commit' failed -- run it yourself: $uv_bin tool upgrade pre-commit" >&2; return 1; }
    return 0
  fi
  echo "  ensure-tools: installing 'pre-commit' via 'uv tool install'..."
  pc_force_flag=""
  [ "$mode" = upgrade ] && pc_force_flag="--force"
  pc_err=$("$uv_bin" tool install $pc_force_flag pre-commit 2>&1 >/dev/null) || {
    pc_err=$(printf '%s\n' "$pc_err" | grep -v '^[[:space:]]*$' | tail -n1)
    echo "  ensure-tools: 'uv tool install pre-commit' failed${pc_err:+ -- $pc_err} -- run it yourself: $uv_bin tool install $pc_force_flag pre-commit" >&2
    return 1
  }
  return 0
}

_ensure_sudo_prefix() {
  if [ "$(id -u 2>/dev/null || echo 0)" = "0" ]; then echo ""; return 0; fi
  if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then echo "sudo -n"; return 0; fi
  return 1
}

ensure_tools() {
  [ "$#" -gt 0 ] || return 0
  local pm t pkg sudo_pfx errfile rc lastline hint msg bespoke candrc
  pm=$(_ensure_detect_pm) || pm=""
  for t in "$@"; do
    _ensure_have "$t" && continue
    if [ "$t" = bun ]; then
      _ensure_install_bun
      continue
    fi
    if [ "$t" = uv ]; then
      _ensure_install_uv
      continue
    fi
    if [ "$t" = "pre-commit" ]; then
      _ensure_install_precommit
      continue
    fi
    if [ -z "$pm" ]; then
      hint="install it manually"
      case "$t" in shfmt|timeout) hint="$hint: $(_ensure_install_cmd "$t")" ;; esac
      echo "  ensure-tools: no supported package manager (apt-get/dnf/brew) found -- cannot auto-install '$t'; $hint." >&2
      continue
    fi
    pkg=$(_ensure_pkg_for "$t" "$pm")
    if [ -z "$pkg" ]; then
      bespoke=$(_ensure_bespoke_for "$t")
      if [ -n "$bespoke" ]; then
        echo "  ensure-tools: '$t' is deliberately left to a bespoke installer -- $bespoke" >&2
        continue
      fi
      hint=$(_ensure_manual_hint "$t")
      _ensure_pm_candidate "$pm" "$t"
      candrc=$?
      if [ "$candrc" -eq 0 ]; then
        pkg="$t"
      elif [ "$candrc" -eq 2 ] || [ "$candrc" -eq 3 ]; then
        if [ "$candrc" -eq 2 ]; then
          msg="  ensure-tools: cannot ask $pm whether it has '$t' (apt-cache not found) -- install it manually"
        else
          msg="  ensure-tools: cannot ask $pm whether it has '$t' (apt-cache failed) -- install it manually"
        fi
        if [ -n "$hint" ]; then msg="$msg: $hint"; else msg="$msg."; fi
        echo "$msg" >&2
        continue
      else
        msg="  ensure-tools: $(_ensure_no_candidate_msg "$pm" "$t") -- install it manually"
        if [ -n "$hint" ]; then msg="$msg: $hint"; else msg="$msg."; fi
        echo "$msg" >&2
        continue
      fi
    fi
    if [ "$pm" = brew ]; then
      echo "  ensure-tools: installing '$t' via brew..."
      brew install "$pkg" >/dev/null 2>&1 || echo "  ensure-tools: 'brew install $pkg' failed -- install '$t' manually." >&2
      continue
    fi
    if ! sudo_pfx=$(_ensure_sudo_prefix); then
      echo "  ensure-tools: '$t' needs $pm but no root/sudo available -- run this yourself: sudo $pm install -y $pkg" >&2
      continue
    fi
    echo "  ensure-tools: installing '$t' via $pm..."
    errfile=$(mktemp "${TMPDIR:-/tmp}/ensure-tools.XXXXXX" 2>/dev/null) || errfile=""
    if [ "$pm" = apt-get ]; then
      $sudo_pfx apt-get update >/dev/null 2>&1 || true
      if [ -n "$errfile" ]; then
        $sudo_pfx apt-get install -y "$pkg" >/dev/null 2>"$errfile"
      else
        $sudo_pfx apt-get install -y "$pkg" >/dev/null 2>&1
      fi
    else
      if [ -n "$errfile" ]; then
        $sudo_pfx dnf install -y "$pkg" >/dev/null 2>"$errfile"
      else
        $sudo_pfx dnf install -y "$pkg" >/dev/null 2>&1
      fi
    fi
    rc=$?
    if [ "$rc" -ne 0 ]; then
      lastline=""
      [ -n "$errfile" ] && [ -s "$errfile" ] && lastline=$(grep -v '^[[:space:]]*$' "$errfile" | tail -n1)
      hint=$(_ensure_fallback_hint "$t")
      [ -z "$hint" ] && hint=$(_ensure_manual_hint "$t")
      msg="  ensure-tools: '$pm install $pkg' failed"
      [ -n "$lastline" ] && msg="$msg -- $lastline"
      if [ -n "$hint" ]; then msg="$msg -- $hint"; else msg="$msg -- install '$t' manually."; fi
      echo "$msg" >&2
    fi
    [ -n "$errfile" ] && rm -f "$errfile"
  done
  return 0
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  case "${1:-}" in
    -h|--help)
      cat <<'EOF'
ensure-tools.sh — best-effort install of missing required tools via the platform package manager.

Usage:
  bash scripts/setup/ensure-tools.sh <tool>...
  source scripts/setup/ensure-tools.sh; ensure_tools <tool>...
  bash scripts/setup/ensure-tools.sh -h | --help

Checks each named tool and attempts to install missing ones:
  - Known packages (git, jq, python3, shellcheck, gitleaks, shfmt, timeout/coreutils,
    ffmpeg, rg/ripgrep, fd):
    installed via apt-get, dnf, or brew (requires root or passwordless sudo on Linux).
  - bun, uv, pre-commit: installed via their official installers or uv tool install.
  - node, npm: deliberately left to bespoke installers; prints a manual hint.
  - Other tools: queries the detected package manager for a candidate before
    installing or printing a manual hint.

Best-effort: when no supported package manager, root/sudo, or installable
candidate is available, or an install fails, the tool remains missing and a
hint is printed to stderr; callers should re-check afterwards.

Exit codes:
  0  completed (best-effort; re-check tools afterwards) or help printed
EOF
      exit 0 ;;
  esac
  ensure_tools "$@"
fi

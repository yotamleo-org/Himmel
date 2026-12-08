#!/usr/bin/env bash
# install-code-kit-clis.sh — install the CLIs of the opt-in `code` kit (ast-grep, shfmt, bats).
# Usage: install-code-kit-clis.sh [--dry-run]
set -euo pipefail

AST_GREP_VERSION="${AST_GREP_VERSION:-0.51.3}"
DRY=0
INCOMPLETE=0
case "${1:-}" in
  --dry-run) DRY=1 ;;
  '') ;;
  *) echo "usage: install-code-kit-clis.sh [--dry-run]" >&2; exit 2 ;;
esac

run() {
  if [ "$DRY" = 1 ]; then echo "would run: $*"; else "$@"; fi
}

ast_grep_ver=""
if command -v ast-grep >/dev/null 2>&1; then ast_grep_ver="$(ast-grep --version 2>/dev/null || true)"; fi
if [ "${ast_grep_ver##* }" = "$AST_GREP_VERSION" ]; then
  echo "ast-grep $AST_GREP_VERSION already installed"
elif command -v npm >/dev/null 2>&1; then
  run npm install -g "@ast-grep/cli@${AST_GREP_VERSION}"
else
  echo "install-code-kit-clis: npm not found, skipping ast-grep" >&2
  INCOMPLETE=1
fi

missing=""
for tool in shfmt bats; do
  command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
if [ -z "$missing" ]; then
  echo "shfmt and bats already installed"
elif command -v apt-get >/dev/null 2>&1; then
  # shellcheck disable=SC2086 # $missing is a deliberate word list of package names
  run sudo apt-get install -y $missing
elif command -v brew >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  run brew install $missing
elif command -v pacman >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  run sudo pacman -S --needed --noconfirm $missing
else
  echo "install-code-kit-clis: no supported package manager, install${missing} by hand" >&2
  INCOMPLETE=1
fi
[ "$DRY" = 1 ] || [ "$INCOMPLETE" = 0 ]

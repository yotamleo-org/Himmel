#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; macOS and Linux. Read-only: never runs sudo and never writes the floor.
set -uo pipefail

STRICT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1 ;;
    -h|--help)
      cat <<'EOF'
codex-floor-advisory.sh - report whether himmel's Codex sandbox floor is installed on this host.

  codex-floor-advisory.sh [--strict]

Prints INSTALLED, DIFFERS or NOT INSTALLED for /etc/codex/requirements.toml and, when it
is not installed, the one root command that installs it. Exit 0 unless --strict, which
exits 1 for DIFFERS and NOT INSTALLED. A host without codex is skipped (exit 0).
EOF
      exit 0 ;;
    *) echo "ERR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
HIMMEL_PATH="${HIMMEL_PATH:-$(cd "$HERE/../.." && pwd)}"
FLOOR_DIR="${HIMMEL_CODEX_FLOOR_DIR:-/etc/codex}"
SRC="$HIMMEL_PATH/scripts/codex/codex-requirements.toml"

if ! command -v codex >/dev/null 2>&1; then
  echo "  skipped: no codex on PATH, so there is no Codex floor to install"
  exit 0
fi

if [ ! -e "$FLOOR_DIR/requirements.toml" ]; then
  state="NOT INSTALLED"
elif bash "$HIMMEL_PATH/scripts/codex/install-codex-floor.sh" --verify --dest "$FLOOR_DIR" >/dev/null 2>&1; then
  state="INSTALLED"
else
  state="DIFFERS"
fi

case "$state" in
  INSTALLED)
    echo "  Codex floor INSTALLED at $FLOOR_DIR/requirements.toml (content matches)"
    echo "  Prove it holds: bash $HIMMEL_PATH/scripts/codex/verify-codex-floor-live.sh"
    ;;
  DIFFERS)
    echo "  Codex floor DIFFERS: $FLOOR_DIR/requirements.toml is not himmel's policy; merge it by hand (nothing was changed)"
    echo "  Policy: $SRC"
    ;;
  *)
    echo "  Codex floor NOT INSTALLED: raw codex runs here can still be given danger-full-access."
    echo "  Install it (root, one command; this script never runs sudo):"
    printf "    sudo install -d -m 0755 /etc/codex && sudo install -m 0644 '%s' /etc/codex/requirements.toml\n" "$SRC"
    echo "  Then prove it holds: bash $HIMMEL_PATH/scripts/codex/verify-codex-floor-live.sh"
    ;;
esac

if [ "$STRICT" -eq 1 ] && [ "$state" != INSTALLED ]; then exit 1; fi
exit 0

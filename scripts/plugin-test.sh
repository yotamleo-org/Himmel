#!/usr/bin/env bash
# plugin-test.sh: install one marketplace plugin's deps, then run its tests (--help).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
  echo "Usage: $0 <plugin>" >&2
  echo "  <plugin> = a directory name under marketplace/plugins/ that has a package.json" >&2
  exit 2
}

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
plugin-test.sh: run `bun install` for one plugin, then `bun test`, so a fresh
checkout reaches a green baseline in one command.

Usage: bash scripts/plugin-test.sh <plugin>
  <plugin>  a directory name under marketplace/plugins/, e.g. luna-correlate
EOF
    exit 0 ;;
esac
[ $# -eq 1 ] || usage
PLUGIN="$1"
DIR="$ROOT/marketplace/plugins/$PLUGIN"

[ -d "$DIR" ] || { echo "ERR plugin-test: no such plugin dir: marketplace/plugins/$PLUGIN" >&2; exit 2; }
[ -f "$DIR/package.json" ] || { echo "ERR plugin-test: $PLUGIN has no package.json (nothing to bootstrap/test)" >&2; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "ERR plugin-test: bun not on PATH (install: https://bun.sh)" >&2; exit 127; }

echo "== plugin-test: $PLUGIN =="
echo "-- bun install --no-summary"
( cd "$DIR" && bun install --no-summary )
echo "-- bun test"
( cd "$DIR" && bun test )

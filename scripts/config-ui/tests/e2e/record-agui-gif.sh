#!/usr/bin/env bash
# regenerate scripts/config-ui/docs/agui-live-run.gif.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
case "${1:-}" in
  "") out="$here/../../docs/agui-live-run.gif" ;;
  /*) out="$1" ;;
  *) out="$PWD/$1" ;;
esac
tmp="$(mktemp -d "${TMPDIR:-/tmp}/agui-gif.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

[ -f "$here/../../agui-web/dist/index.html" ] || { echo "agui-web/dist missing: cd scripts/config-ui/agui-web && bun install && bun run build" >&2; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg not found" >&2; exit 1; }

cd "$here"
[ -d node_modules ] || bun install
AGUI_FRAMES="$tmp/frames" bun x playwright test -c playwright.record.config.ts record-agui

mkdir -p "$(dirname "$out")"
frames=(-framerate 8 -i "$tmp/frames/%05d.png")
ffmpeg -loglevel error -y "${frames[@]}" -vf "palettegen=max_colors=64:stats_mode=full" "$tmp/palette.png"
ffmpeg -loglevel error -y "${frames[@]}" -i "$tmp/palette.png" -lavfi "[0:v][1:v] paletteuse=dither=none:diff_mode=rectangle" "$out"
echo "wrote $out ($(wc -c <"$out") bytes)"

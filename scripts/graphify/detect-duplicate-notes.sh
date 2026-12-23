#!/usr/bin/env bash
# detect-duplicate-notes.sh -- report-only: flag graphify person-note twins (names equal once case-folded and "@" stripped) and curated-vs-importer overlaps.
# Usage: detect-duplicate-notes.sh --graph-dir <dir> [--curated-dir <dir>]; `_COMMUNITY_*` files are excluded from both checks.
# Exit: 0 clean; 1 findings printed (advisory, never mutates); 2 usage error.
set -euo pipefail

GRAPH_DIR="" CURATED_DIR=""
usage() { echo "usage: detect-duplicate-notes.sh --graph-dir <dir> [--curated-dir <dir>]" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --graph-dir|--curated-dir)
      [ $# -ge 2 ] || usage
      [ "$1" = "--graph-dir" ] && GRAPH_DIR="$2" || CURATED_DIR="$2"
      shift 2 ;;
    -h|--help) usage ;;
    *) echo "detect-duplicate-notes: unknown flag: $1" >&2; usage ;;
  esac
done
[ -n "$GRAPH_DIR" ] || usage
[ -d "$GRAPH_DIR" ] || { echo "detect-duplicate-notes: --graph-dir not found: $GRAPH_DIR" >&2; exit 2; }
if [ -n "$CURATED_DIR" ] && [ ! -d "$CURATED_DIR" ]; then
  echo "detect-duplicate-notes: --curated-dir not found: $CURATED_DIR" >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "detect-duplicate-notes: python3 not found" >&2; exit 2; }

python3 - "$GRAPH_DIR" "$CURATED_DIR" <<'PYEOF'
import os, sys

graph_dir, curated_dir = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "")

def norm(basename_no_ext):
    s = basename_no_ext
    if s.startswith("@"):
        s = s[1:]
    return s.casefold()

def list_notes(d):
    out = {}  # norm-key -> [basenames]
    for fn in os.listdir(d):
        if not fn.lower().endswith(".md"):
            continue
        if not os.path.isfile(os.path.join(d, fn)):
            continue  # a directory (or other non-file) named "*.md" is not a note
        stem = fn[:-3]
        if stem.upper().startswith("_COMMUNITY_"):
            continue
        out.setdefault(norm(stem), []).append(fn)
    return out

graph_notes = list_notes(graph_dir)

findings = 0

for key, files in sorted(graph_notes.items()):
    if len(files) > 1:
        findings += 1
        print("TWIN: " + " | ".join(sorted(files)) + f"  (under {graph_dir})")

if curated_dir:
    curated_notes = list_notes(curated_dir)
    for key, cfiles in sorted(curated_notes.items()):
        if key in graph_notes:
            findings += 1
            print("OVERLAP: curated " + " | ".join(sorted(cfiles)) +
                  " vs importer " + " | ".join(sorted(graph_notes[key])))

if findings:
    print(f"\ndetect-duplicate-notes: {findings} finding(s).", file=sys.stderr)
    sys.exit(1)
print("detect-duplicate-notes: clean, no twins/overlaps found.")
sys.exit(0)
PYEOF

#!/usr/bin/env bash
# scripts/cloud/package-skills.sh — build the claude.ai upload bundle of the plugin skills a cloud brief uses.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SKILLS_DIR="${HIMMEL_CLOUD_SKILLS_DIR:-$ROOT/marketplace/plugins/lean-skills/skills}"
LIST="${HIMMEL_CLOUD_SKILLS_LIST:-test-driven-development systematic-debugging verification-before-completion}"
OUT_DIR="${TMPDIR:-/tmp}/himmel-cloud-skills"
MODE=pack

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) [ "$#" -ge 2 ] || { echo "package-skills: --out needs a directory" >&2; exit 2; }; OUT_DIR="$2"; shift ;;
    --list) MODE=list ;;
    -h|--help) cat <<'USAGE'
Build the claude.ai upload bundle of the plugin skills a cloud brief uses. It uploads nothing.
Skills under .claude/skills load from the clone and are not bundled.

Usage: package-skills.sh [--out <dir>]   write <dir>/<skill>.zip per skill (default dir: himmel-cloud-skills
                                         under $TMPDIR, else in the system temp folder); choose none inside the repo
       package-skills.sh --list          print each skill and its source folder

HIMMEL_CLOUD_SKILLS_DIR   folder the skills are read from (default: marketplace/plugins/lean-skills/skills)
HIMMEL_CLOUD_SKILLS_LIST  space-separated skill names to pack instead of the default ones
Exit: 0 done, 1 a skill has no SKILL.md or a write failed, 2 bad argument.
USAGE
      exit 0 ;;
    *) echo "package-skills: unknown argument '$1'" >&2; exit 2 ;;
  esac
  shift
done

missing=0
for s in $LIST; do
  if [ -f "$SKILLS_DIR/$s/SKILL.md" ]; then
    [ "$MODE" = list ] && echo "$s  $SKILLS_DIR/$s"
  else
    echo "package-skills: skill '$s' has no SKILL.md under $SKILLS_DIR" >&2
    missing=$((missing + 1))
  fi
done
[ "$missing" -eq 0 ] || exit 1
[ "$MODE" = list ] && exit 0

mkdir -p "$OUT_DIR" || exit 1
for s in $LIST; do
  python3 -I - "$SKILLS_DIR" "$s" "$OUT_DIR/$s.zip" <<'PY' || exit 1
import os, sys, zipfile
base, skill, dest = sys.argv[1:4]
with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED) as z:
    for dirpath, _, files in os.walk(os.path.join(base, skill)):
        for f in sorted(files):
            p = os.path.join(dirpath, f)
            z.write(p, os.path.relpath(p, base))
PY
  echo "package-skills: wrote $OUT_DIR/$s.zip"
done

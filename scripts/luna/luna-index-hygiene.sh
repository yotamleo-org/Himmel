#!/usr/bin/env bash
# luna-index-hygiene.sh — keep generated graph output out of the luna qmd
# collection and out of the graphify AST corpus.
#
# Idempotent steps, dry-run by default, --apply to write:
#   1. qmd: persist luna-curated membership and ignores. Marker checks are not atomic with config replacement.
#      The exclusive fence owner must hold the lock through apply; existing archive registrations stay for fenced retirement.
#   2. graphify: add the same trees to <vault>/.graphifyignore, which
#      `graphify update` reads at the corpus root, so the hourly AST run stops
#      ingesting graphify's own Obsidian export and the archive.
#   3. offload (only with --offload-root): MOVE <vault>/graphify-out to
#      <offload-root>/graphify-snapshots/. Never rm. Refused while a promote
#      lock is held or any file in it changed in the last 24 h, because either
#      means a writer still targets it.
# 60-Maps/graph/ itself is never touched: Obsidian may use the export.
#
# Usage: luna-index-hygiene.sh --vault DIR --qmd-config FILE [--collection luna]
#                              [--handover-slug owner/repo] [--offload-root DIR] [--apply] [--ignores-only] [--dry-run]
# Exit: 0 ok, 1 write/offload failed, 2 usage or missing family fence, 3 missing collection,
# 4 unsupported config shape or conflicting existing curated metadata.
set -uo pipefail

IGNORES_ONLY_PATTERNS=('sessions/**' 'handovers/**/archive/**' 'handovers/**/verdicts/**' 'handovers/**/*critic*-r*.md' 'chats/**' '50-Journal/**')

usage() {
  cat <<'EOF'
Usage: luna-index-hygiene.sh --vault DIR --qmd-config FILE [--collection luna]
                             [--handover-slug owner/repo] [--offload-root DIR]
                             [--apply] [--ignores-only [--dry-run]]

Default: dry-run; --apply writes curated membership, ignores and .graphifyignore.

--ignores-only is a station choice, not the install default. It appends only the
search-ignore lines in IGNORES_ONLY_PATTERNS (top of this script) that the
collection's ignore list lacks, keeps existing lines in order and prints each
added line. It never writes membership keys, never runs the legacy-ignore
removal (that runs only when membership is written), and skips .graphifyignore
and offload. It writes only with --apply; --dry-run forces a preview that
writes nothing. It refuses the live qmd config unless LUNA_HYGIENE_LIVE=1.
EOF
}

VAULT=""; CFG=""; COLLECTION="luna"; OFFLOAD_ROOT=""; APPLY=0; HANDOVER_SLUG=""
IGNORES_ONLY=0; DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --vault|--qmd-config|--collection|--offload-root|--handover-slug)
      [ $# -ge 2 ] || { echo "luna-index-hygiene: $1 needs a value" >&2; exit 2; } ;;
  esac
  case "$1" in
    --vault) VAULT="${2:-}"; shift 2 ;;
    --qmd-config) CFG="${2:-}"; shift 2 ;;
    --collection) COLLECTION="${2:-}"; shift 2 ;;
    --offload-root) OFFLOAD_ROOT="${2:-}"; shift 2 ;;
    --handover-slug) HANDOVER_SLUG="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --ignores-only) IGNORES_ONLY=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "luna-index-hygiene: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
[ "$DRY_RUN" -eq 0 ] || APPLY=0
if [ "$IGNORES_ONLY" -eq 1 ] && [ -n "$OFFLOAD_ROOT" ]; then
  echo "luna-index-hygiene: --ignores-only does not take --offload-root" >&2; exit 2
fi
[ -d "$VAULT" ] || { echo "luna-index-hygiene: --vault must be an existing directory" >&2; exit 2; }
[ -f "$CFG" ] || { echo "luna-index-hygiene: --qmd-config must be an existing file" >&2; exit 2; }
[ -n "$COLLECTION" ] || { echo "luna-index-hygiene: --collection must not be empty" >&2; exit 2; }
if [ "$IGNORES_ONLY" -eq 1 ]; then
  qmd_dir="${QMD_CONFIG_DIR:-}"
  [ -n "$qmd_dir" ] || qmd_dir="${XDG_CONFIG_HOME:-$HOME/.config}/qmd"
  live_cfg="$qmd_dir/${INDEX_NAME:-index}.yml"
  same_live="$(python3 -I -c '
import os, sys
print("yes" if os.path.realpath(sys.argv[1]) == os.path.realpath(sys.argv[2]) else "no")' "$CFG" "$live_cfg")" \
    || { echo "luna-index-hygiene: cannot resolve --qmd-config" >&2; exit 2; }
  if [ "$same_live" = yes ] && [ "${LUNA_HYGIENE_LIVE:-}" != 1 ]; then
    echo "luna-index-hygiene: --ignores-only refuses the live qmd config $live_cfg; set LUNA_HYGIENE_LIVE=1 to edit it" >&2
    exit 2
  fi
fi
marker="${QMD_MAINTENANCE_MARKER:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/.maintenance.lock.marker}"
if [ "$APPLY" -eq 1 ] && [ "$COLLECTION" = luna ] && [ ! -f "$marker" ]; then
  echo "luna-index-hygiene: refuse curated activation outside the QMD family maintenance fence; stage a compatible QMD fork and enter maintenance first" >&2
  exit 2
fi
if [ -n "$OFFLOAD_ROOT" ]; then
  nested="$(python3 -I -c '
import os, sys
src = os.path.realpath(os.path.join(sys.argv[1], "graphify-out"))
root = os.path.realpath(sys.argv[2])
print("yes" if root == src or root.startswith(src + os.sep) else "no")' "$VAULT" "$OFFLOAD_ROOT")" \
    || { echo "luna-index-hygiene: cannot resolve --offload-root" >&2; exit 2; }
  [ "$nested" = no ] || { echo "luna-index-hygiene: --offload-root must not be inside $VAULT/graphify-out" >&2; exit 2; }
fi

QMD_IGNORE=('graphify-out/**' '60-Maps/graph/**')
GRAPHIFY_IGNORE=('60-Maps/graph/' 'graphify-out/' 'handovers/**/archive/' 'sessions/_archive/')

if [ "$IGNORES_ONLY" -eq 0 ] && [ "$COLLECTION" = luna ] && [ -z "$HANDOVER_SLUG" ]; then
  lib="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
  # shellcheck source=../lib/user-slug.sh
  . "$lib/user-slug.sh"
  common="$(git -C "$lib" rev-parse --path-format=absolute --git-common-dir)" || exit 2
  primary="$(dirname "$common")"
  # shellcheck source=../lib/load-dotenv.sh
  . "$lib/load-dotenv.sh"
  load_dotenv --root "$primary" USER_SLUG || exit 2
  owner="$(cd "$primary" && user_slug)" || exit 2
  HANDOVER_SLUG="$owner/$(basename "$primary")"
fi
if [ "$IGNORES_ONLY" -eq 0 ] && [ "$COLLECTION" = luna ] && ! [[ "$HANDOVER_SLUG" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]]; then
  echo "luna-index-hygiene: --handover-slug must be owner/repo" >&2; exit 2
fi

mode=$([ "$APPLY" -eq 1 ] && echo apply || echo dry-run)
echo "luna-index-hygiene: $mode vault=$VAULT collection=$COLLECTION"

if [ "$IGNORES_ONLY" -eq 1 ]; then WANT=("${IGNORES_ONLY_PATTERNS[@]}"); else WANT=("${QMD_IGNORE[@]}"); fi
python3 -I - "$CFG" "$COLLECTION" "$APPLY" "$HANDOVER_SLUG" "$marker" "$IGNORES_ONLY" "${WANT[@]}" <<'PY'
import os, re, sys
cfg, coll, apply = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
slug, marker = sys.argv[4:6]
ignores_only = sys.argv[6] == "1"
want = sys.argv[7:]
lines = open(cfg).read().split("\n")

def indent(s):
    return len(s) - len(s.lstrip(" "))

start = next((i for i, l in enumerate(lines) if l == "  %s:" % coll), None)
if start is None:
    print("luna-index-hygiene: collection '%s' is not in %s" % (coll, cfg), file=sys.stderr)
    sys.exit(3)
end = start + 1
while end < len(lines) and (lines[end].strip() == "" or indent(lines[end]) > 2):
    end += 1
while end > start + 1 and lines[end - 1].strip() == "":
    end -= 1

block = lines[start + 1:end]
ig = next((j for j, l in enumerate(block) if l.startswith("    ignore:")), None)
if ig is not None and block[ig].strip() != "ignore:":
    print("luna-index-hygiene: '%s' has an inline ignore list; only block style is supported" % coll, file=sys.stderr)
    sys.exit(4)

have = []
if ig is not None:
    j = ig + 1
    while j < len(block) and (block[j].strip() == "" or block[j].lstrip().startswith(("#", "- "))):
        if block[j].lstrip().startswith("- "):
            if not block[j].startswith("      - "):
                print("luna-index-hygiene: '%s' ignore items are not indented six spaces; refusing to edit" % coll, file=sys.stderr)
                sys.exit(4)
            item = re.match(r"""("[^"]*"|'[^']*'|[^\s#][^#]*?)\s*(#.*)?$""", block[j][8:].strip())
            have.append(item[1].strip('"').strip("'") if item else block[j][8:].strip())
        j += 1
# Remove legacy operational-tree ignores that would shadow admitted specs.
if coll == "luna" and not ignores_only:
    legacy = {"handovers/**", "**/handovers/**", "sessions/**", "**/sessions/**",
              "handovers/**/verdicts/*/scratch/**", "handovers/**/archive/**", "sessions/_archive/**"}
    block = [line for line in block if not (
        line.startswith("      - ") and line[8:].strip().strip('"').strip("'") in legacy)]
    have = [w for w in have if w not in legacy]
    if any(any(seg in ("handovers", "sessions") for seg in w.split("/")) for w in have):
        print("luna-index-hygiene: custom handover/session ignores retained; verify curated recall before activation", file=sys.stderr)
    prefix = "handovers/%s/specs/" % slug
    metadata = {"membership_mode": "luna-curated",
                "curated_allow_prefixes": [prefix],
                "curated_deny_prefixes": [prefix + "drafts/", prefix + "archive/"]}
    existing = {}
    cleaned = []
    field = None
    for line in block:
        if indent(line) == 4 and not line.strip().startswith("#"):
            key, _, value = line.strip().partition(":")
            field = key if key in metadata else None
            if field:
                if field in existing:
                    print("luna-index-hygiene: duplicate curated metadata; reconcile before apply", file=sys.stderr)
                    sys.exit(4)
                existing[field] = value.strip().strip('"').strip("'") if value.strip() else []
                continue
        if field:
            if line.strip().startswith("- ") and isinstance(existing[field], list):
                existing[field].append(line.strip()[2:].strip().strip('"').strip("'"))
            elif line.strip() and not line.strip().startswith("#"):
                print("luna-index-hygiene: unsupported curated metadata shape", file=sys.stderr)
                sys.exit(4)
        else:
            cleaned.append(line)
    if existing and existing != metadata:
        print("luna-index-hygiene: existing curated metadata differs; reconcile prefixes before applying", file=sys.stderr)
        sys.exit(4)
    block = cleaned
missing = [w for w in want if w not in have]
if ignores_only:
    for m in missing:
        print("luna-index-hygiene: + %s" % m)
ig = next((j for j, l in enumerate(block) if l == "    ignore:"), None)
if missing:
    new = ['      - "%s"' % m for m in missing]
    if ig is None:
        block.extend(["    ignore:"] + new)
    else:
        at = ig + 1
        while at < len(block) and (indent(block[at]) > 4 or not block[at].strip()):
            at += 1
        block[at:at] = new
if coll == "luna" and not ignores_only:
    prefix = "handovers/%s/specs/" % slug
    block.extend(["    membership_mode: luna-curated",
                  "    curated_allow_prefixes:", '      - "%s"' % prefix,
                  "    curated_deny_prefixes:", '      - "%sdrafts/"' % prefix,
                  '      - "%sarchive/"' % prefix])
if block == lines[start + 1:end]:
    print("luna-index-hygiene: qmd config already complete")
else:
    print("luna-index-hygiene: qmd collection hygiene updated")
    if apply:
        if coll == "luna" and not os.path.isfile(marker):
            print("luna-index-hygiene: family maintenance marker disappeared before config write", file=sys.stderr)
            sys.exit(2)
        lines[start + 1:end] = block
        tmp = cfg + ".hygiene.tmp"
        with open(tmp, "w") as fh:
            fh.write("\n".join(lines))
        if coll == "luna" and not os.path.isfile(marker):
            os.unlink(tmp)
            print("luna-index-hygiene: family maintenance marker disappeared before config replacement", file=sys.stderr)
            sys.exit(2)
        os.replace(tmp, cfg)
PY
rc=$?
[ "$rc" -eq 0 ] || exit "$rc"
[ "$IGNORES_ONLY" -eq 0 ] || exit 0

GI="$VAULT/.graphifyignore"
gi_missing=()
for entry in "${GRAPHIFY_IGNORE[@]}"; do
  if [ ! -f "$GI" ] || ! grep -qxF "$entry" "$GI"; then gi_missing+=("$entry"); fi
done
if [ "${#gi_missing[@]}" -eq 0 ]; then
  echo "luna-index-hygiene: .graphifyignore already complete"
else
  echo "luna-index-hygiene: .graphifyignore +${gi_missing[*]}"
  if [ "$APPLY" -eq 1 ]; then
    if [ -s "$GI" ] && [ -n "$(tail -c1 "$GI")" ]; then
      printf '\n' >> "$GI" || { echo "luna-index-hygiene: cannot write $GI" >&2; exit 1; }
    fi
    printf '%s\n' "${gi_missing[@]}" >> "$GI" || { echo "luna-index-hygiene: cannot write $GI" >&2; exit 1; }
  fi
fi

if [ -n "$OFFLOAD_ROOT" ]; then
  SRC="$VAULT/graphify-out"
  if [ ! -d "$SRC" ]; then
    echo "luna-index-hygiene: offload: no $SRC, nothing to move"
  elif [ -e "$SRC/.promote.lock" ]; then
    echo "luna-index-hygiene: offload REFUSED: promote lock held in $SRC" >&2
  elif ! recent="$(find "$SRC" -type f -mmin -1440 -print -quit)"; then
    echo "luna-index-hygiene: offload REFUSED: could not scan $SRC for recent writes" >&2
  elif [ -n "$recent" ]; then
    echo "luna-index-hygiene: offload REFUSED: $SRC has a file written in the last 24 h, a writer may still target it" >&2
  else
    DEST="$OFFLOAD_ROOT/graphify-snapshots/graphify-out-$(date +%Y%m%d-%H%M%S)"
    echo "luna-index-hygiene: offload $SRC -> $DEST"
    if [ "$APPLY" -eq 1 ]; then
      mkdir -p "$OFFLOAD_ROOT/graphify-snapshots" || exit 1
      [ ! -e "$DEST" ] || { echo "luna-index-hygiene: $DEST exists; refusing to overwrite" >&2; exit 1; }
      mv "$SRC" "$DEST" || exit 1
    fi
  fi
fi
exit 0

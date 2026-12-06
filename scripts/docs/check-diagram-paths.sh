#!/usr/bin/env bash
# check-diagram-paths.sh — every repo path a docs diagram names must exist.
#
# docs/architecture.md and docs/system-design.md draw the system in mermaid
# blocks. A box that names a file is a promise that the file can be opened; a
# renamed script silently turns the picture into a lie. Two invariants, both
# mechanical:
#
#   1. DIAGRAM — each page holds at least one ```mermaid block. A design page
#                with no picture is the failure this check exists to stop.
#   2. PATHS   — every repo path named inside a mermaid block resolves. A token
#                is a repo path when it starts with a repo root (scripts/,
#                .claude/, .github/, marketplace/, docs/, site/, tests/) or is
#                a root-level file with a source extension. It must exist as a
#                file or directory; a glob (scripts/handover/resume*.sh) must
#                match at least one entry. A path whose first segment is not a
#                repo root, or a bare file name with an extension, is refused as
#                unanchored: name the full path so this check can see it.
#
# Not paths, so not checked: tokens that start with ~, $ or / (a user-scope
# file, a variable, a slash command) and tokens holding a <placeholder>.
# GENERATED lists build artifacts a clean checkout lacks; the page says so in
# its prose.
#
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/awk/sed/grep.
#
# Usage: bash scripts/docs/check-diagram-paths.sh [<page.md> ...]
#        (default: docs/architecture.md docs/system-design.md)
# Exit:  0 = every diagram path resolves, 1 = a violation (all are printed),
#        2 = a named page does not exist.
set -uf

ROOTS='scripts .claude .github marketplace docs site tests templates packaging plugins policy .agents .codex'
GENERATED='scripts/jira/dist/index.js'
EXT='sh|ts|mjs|cjs|js|json|ya?ml|py|md|toml|txt'

if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR}" ]; then
  ROOT=${CLAUDE_PROJECT_DIR}
else
  ROOT=$(git rev-parse --show-toplevel) || exit 2
fi

if [ "$#" -eq 0 ]; then
  set -- docs/architecture.md docs/system-design.md
fi

fail=0
report() {
  echo "check-diagram-paths: FAIL $*" >&2
  fail=1
}

is_root() {
  for r in $ROOTS; do
    [ "$r" = "$1" ] && return 0
  done
  return 1
}

is_generated() {
  for g in $GENERATED; do
    [ "$g" = "$1" ] && return 0
  done
  return 1
}

resolves() {
  set +f
  # shellcheck disable=SC2086 # the glob is the point
  set -- "$ROOT"/$1
  set -f
  [ -e "$1" ]
}

diagram_lines() {
  awk '
    /^```mermaid[[:space:]]*$/ { inblock = 1; next }
    /^```/                     { inblock = 0; next }
    inblock                    { print NR "\t" $0 }
  ' "$1" |
    sed -e 's#<br[[:space:]]*/\{0,1\}>#  #g' -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g' \
      -e 's/·/ /g' -e 's/→/ /g' -e 's/—/ /g'
}

check_page() {
  page=$1
  case "$page" in
    /*) file=$page ;;
    *) file=$ROOT/$page ;;
  esac
  if [ ! -f "$file" ]; then
    echo "check-diagram-paths: no such page: $page" >&2
    exit 2
  fi
  if [ ! -r "$file" ]; then
    echo "check-diagram-paths: cannot read page: $page" >&2
    exit 2
  fi

  lines=$(diagram_lines "$file")
  blocks=$(grep -cE '^```mermaid[[:space:]]*$' "$file")
  grep_rc=$?
  if [ "$grep_rc" -gt 1 ]; then
    echo "check-diagram-paths: cannot read page: $page" >&2
    exit 2
  fi
  if [ "$blocks" -eq 0 ]; then
    report "$page: no mermaid diagram"
    return
  fi

  checked=0
  while IFS="$(printf '\t')" read -r lineno text; do
    [ -n "$lineno" ] || continue
    for tok in $(printf '%s\n' "$text" | tr "\"'\`(),;:[]{}|" ' ' | tr -s ' ' '\n'); do
      tok=${tok%.}
      case "$tok" in
        '' | '~'* | '$'* | '/'* | *'<'* | *'>'* | *'='*) continue ;;
      esac
      first=${tok%%/*}
      case "$tok" in
        */*)
          if is_root "$first"; then
            :
          else
            last=${tok##*/}
            case "$tok" in
              */) report "$page:$lineno: '$tok' is not under a repo root; name the full path" ;;
              *)
                if [[ $last =~ ^[A-Za-z0-9_.*?-]+\.($EXT)$ ]]; then
                  report "$page:$lineno: '$tok' is not under a repo root; name the full path"
                fi
                ;;
            esac
            continue
          fi
          ;;
        *)
          if [[ $tok =~ ^[A-Za-z0-9_.*?-]+\.($EXT)$ ]]; then
            if [ -e "$ROOT/$tok" ]; then
              checked=$((checked + 1))
            else
              report "$page:$lineno: bare file name '$tok'; name the full repo path"
            fi
          fi
          continue
          ;;
      esac
      checked=$((checked + 1))
      is_generated "$tok" && continue
      resolves "$tok" || report "$page:$lineno: '$tok' does not exist in the repo"
    done
  done <<EOF
$lines
EOF
  echo "check-diagram-paths: $page: $blocks diagram(s), $checked path token(s) checked"
}

for p in "$@"; do
  check_page "$p"
done

exit "$fail"

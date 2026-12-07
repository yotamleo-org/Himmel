#!/usr/bin/env bash
# check-diagram-paths.sh — every repo path a docs diagram names must exist.
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/awk/sed/grep.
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

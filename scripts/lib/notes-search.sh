#!/usr/bin/env bash
# notes-search.sh -- the local search over the notes of one project, and over nothing else.
# Usage: notes-search.sh add <settings> <name> <folder>          give a folder to the search
#        notes-search.sh drop <settings> <name>                   take it out again
#        notes-search.sh refresh <settings>                     read new and changed notes
#        notes-search.sh ask <settings> <question>              search by meaning
# <settings> is the .himmel file of the project's notes folder. Exit 2: wrong call; 3: no folder is in the search; else the search's own exit code.
set -uo pipefail

lib="${BASH_SOURCE[0]%/*}"
# shellcheck source=scripts/lib/git-clean.sh
. "$lib/git-clean.sh" || exit 2
git_env_scrub
# shellcheck source=scripts/lib/qmd-bin.sh
. "$lib/qmd-bin.sh" || exit 2

usage() { sed -n '3,7s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 2; }
[ "$#" -ge 2 ] && [ -f "$2" ] || usage

names=()
while IFS= read -r one; do [ -z "$one" ] || names+=("$one"); done <<EOF
$(git config --file "$2" --get-all from.search)
EOF

case "$1" in
  add)
    [ "$#" -eq 4 ] || usage
    qmd_register_collection "$4" "$3" || exit $?
    git config --file "$2" --add from.search "$3"
    ;;
  drop)
    [ "$#" -eq 3 ] || usage
    qmd_cmd collection remove "$3"
    ;;
  refresh)
    [ "${#names[@]}" -gt 0 ] || exit 3
    rc=0
    for one in "${names[@]}"; do
      qmd_cmd update -c "$one" && qmd_cmd embed -c "$one" || rc=$?
    done
    exit "$rc"
    ;;
  ask)
    [ "$#" -eq 3 ] || usage
    [ "${#names[@]}" -gt 0 ] || { echo "notes-search: no folder is in the search" >&2; exit 3; }
    only=()
    for one in "${names[@]}"; do only+=(-c "$one"); done
    qmd_cmd query "${only[@]}" "$3"
    ;;
  *) usage ;;
esac

#!/usr/bin/env bash
# ticket.sh — the tickets of the project you stand in, whichever ticket system it uses.
set -uo pipefail

usage() {
    cat <<'TXT'
usage: himmelctl ticket <command>     (run it inside the project)
  new <title> [body file]     make a ticket, print its number
  get <ticket>                print it as JSON
  status <ticket> <status>    To Do, In Progress, In Review or Done; Done closes it
  comment <ticket> <file>     add the text of the file as a comment
  list [status=<status>]      number, status and title, one ticket per line
Exit: 0 done, 1 it failed (the reason is printed), 2 wrong use, 3 no such ticket, 4 this project keeps no tickets.
TXT
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$HERE/lib/load-dotenv.sh" || exit 1
# shellcheck source=scripts/lib/tracker.sh
. "$HERE/lib/tracker.sh" || exit 1
load_dotenv TRACKER JIRA_PROJECT_KEY

run() {
    local rc
    "$@"; rc=$?
    [ "$rc" -ne 3 ] || echo "There is no ticket $2 in this project." >&2
    exit "$rc"
}

[ "${1:-}" != --help ] || { usage; exit 0; }
kind=$(project_mode_tracker) || exit 1
if [ "$kind" = none ]; then
    echo "This project keeps no tickets. Choose a ticket system: himmelctl config set commit.tracker <jira|github|local>" >&2
    exit 4
fi
case "${1:-}:$#" in
    new:2|new:3) run tracker_id_new Task "${@:2}" ;;
    get:2) run tracker_get "$2" ;;
    status:3)
        [ "$3" != "In Progress" ] || bash "$HERE/minerva/minerva.sh" started "$2" || exit $?
        if [ "$kind:$3" = "github:In Progress" ]; then
            n="${2#\#}"
            printf 'Name the issue in each commit and in the title of the pull request, like (#%s).\nWrite "Fixes #%s" in the text of the pull request: GitHub links the two and closes the issue at the merge.\n' "$n" "$n" >&2
        fi
        run tracker_transition "$2" "$3" --allow-back ;;
    comment:3) run tracker_comment "$2" "$3" ;;
    list:1|list:2) run tracker_query "${@:2}" ;;
    *) usage >&2; exit 2 ;;
esac

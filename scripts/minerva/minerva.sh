#!/usr/bin/env bash
# minerva.sh — what a ticket needs, asked before the first line of code.
set -uo pipefail

usage() {
    cat <<'TXT'
usage: himmelctl minerva <command>     (run it inside the project)
  start <ticket> --lines <n> --two-writers yes|no --undo yes|no
        --sure seen|read|guess --new yes|no --check <text> --today <text> <file>...
        before the first line of code: the files you will change, about how many new
        lines, and
          --two-writers  do two programs, or two runs, write the same record, or does
                         one wait for the other?
          --undo         does putting the old version back undo it? no: something that
                         was written, deleted or sent stays wrong
          --sure         how do you know that the plan is right? seen: a run or a number
                         shows it. read: you read it in the code. guess: neither;
                         then look or try first, it does not start on a guess
          --new          is it a page, program or service that does not exist yet?
          --check        how one sees, from end to end, that it does what the ticket
                         asks. It stays as you write it here; do not weaken it later
          --today        what that check shows now. Make a fault happen first
        Prints the level; at 1 you go on at once. Level 2 and 3 also need:
          --page <file>      the plan, at most a page, with the headings it names
          --reading <file>   what another model answered that read the plan once
          --reader <model>   its name
        --level <1-3>        set the level by hand; lower also needs --because <reason>
        It writes level, check and plan on the ticket and sets it to In Progress.
  check <ticket> [--base <branch>]
        before the reviews: is the real change larger than it was planned?
  show <ticket>              the record as JSON
The user can switch it off on the Configuration page or with:
  himmelctl config set minerva.gate off
Exit: 0 go on, 1 it failed, 2 wrong use, 3 the plan is missing.
TXT
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$HERE/../lib/load-dotenv.sh" || exit 1
# shellcheck source=scripts/lib/tracker.sh
. "$HERE/../lib/tracker.sh" || exit 1
load_dotenv TRACKER JIRA_PROJECT_KEY HIMMEL_MINERVA_GATE

case "${1:-}" in
    ''|--help) usage; exit 0 ;;
    start|check|started|show) ;;
    *) usage >&2; exit 2 ;;
esac
[ -n "${2:-}" ] || { usage >&2; exit 2; }
verb="$1"; ticket="${2#\#}"; shift 2

in_progress() {
    local kind
    kind=$(project_mode_tracker) || return 1
    [ "$kind" = none ] || bash "$HERE/../ticket.sh" status "$ticket" "In Progress"
}

case "${HIMMEL_MINERVA_GATE:-on}" in
    on|1) ;;
    off|0)
        case "$verb" in
            start) echo "Minerva is off in this project."; in_progress; exit $? ;;
            check) echo "Minerva is off in this project."; exit 0 ;;
            started) exit 0 ;;
        esac ;;
    *) echo "minerva: HIMMEL_MINERVA_GATE is neither on nor off" >&2; exit 1 ;;
esac

common=$(git rev-parse --git-common-dir) || exit 1
common=$(cd "$common" && pwd) || exit 1
note="$common/himmel-minerva/note.$$"
trap 'rm -f "$note"' EXIT
node "$HERE/minerva.mjs" "$verb" "$common/himmel-minerva" "$ticket" "$note" "$@" || exit $?
[ "$verb" = start ] || exit 0

kind=$(project_mode_tracker) || exit 1
[ "$kind" = none ] || tracker_comment "$ticket" "$note" || { echo "minerva: the plan could not be written on $ticket, so it does not start; run the same command again" >&2; exit 1; }
node "$HERE/minerva.mjs" written "$common/himmel-minerva" "$ticket" "$note" || exit $?
in_progress

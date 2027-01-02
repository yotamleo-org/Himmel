#!/usr/bin/env bash
# plan.sh — how much planning a ticket needs, asked before the first line of code.
set -uo pipefail

usage() {
    cat <<'TXT'
usage: himmelctl plan <command>     (run it inside the project)
  start <ticket> --lines <n> --two-writers yes|no --loss yes|no --new yes|no <file>...
        before the first line of code: the files you will change, about how many new
        lines, and three answers. Do two programs, or two runs, write the same record?
        Can a user lose data or money? Is it a page, program or service that does not
        exist yet? Prints the level; at 1 you go on at once.
        Level 2 and 3 also need:
          --page <file>      the plan, at most a page, with the headings it names
          --reading <file>   what another model answered that read the plan once
          --reader <model>   its name
        --level <1-3>        set the level by hand; lower also needs --because <reason>
        It writes level, plan and answer on the ticket and sets it to In Progress.
  check <ticket> [--base <branch>]
        before the reviews: is the real change larger than it was planned?
  show <ticket>              the record as JSON
The user can switch it off on the Configuration page or with:
  himmelctl config set planning.gate off
Exit: 0 go on, 1 it failed, 2 wrong use, 3 the plan is missing.
TXT
}

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$HERE/../lib/load-dotenv.sh" || exit 1
# shellcheck source=scripts/lib/tracker.sh
. "$HERE/../lib/tracker.sh" || exit 1
load_dotenv TRACKER JIRA_PROJECT_KEY HIMMEL_PLAN_GATE

case "${1:-}" in
    ''|--help) usage; exit 0 ;;
    start|check|started|show) ;;
    *) usage >&2; exit 2 ;;
esac
[ -n "${2:-}" ] || { usage >&2; exit 2; }
verb="$1"; ticket="${2#\#}"; shift 2

case "${HIMMEL_PLAN_GATE:-on}" in
    on|1) ;;
    off|0) [ "$verb" = show ] || { [ "$verb" = started ] || echo "Planning levels are off in this project."; exit 0; } ;;
    *) echo "plan: HIMMEL_PLAN_GATE is neither on nor off" >&2; exit 1 ;;
esac

common=$(git rev-parse --git-common-dir) || exit 1
common=$(cd "$common" && pwd) || exit 1
note="$common/himmel-plan/note.$$"
trap 'rm -f "$note"' EXIT
node "$HERE/plan.mjs" "$verb" "$common/himmel-plan" "$ticket" "$note" "$@" || exit $?
[ "$verb" = start ] || exit 0

kind=$(project_mode_tracker) || exit 1
[ "$kind" != none ] || exit 0
[ ! -s "$note" ] || tracker_comment "$ticket" "$note" || { echo "plan: the plan could not be written on $ticket; run the same command again" >&2; exit 1; }
tracker_transition "$ticket" "In Progress" --allow-back

#!/usr/bin/env bash
# job-started-hook.sh — runner-side fork guard, wired as ACTIONS_RUNNER_HOOK_JOB_STARTED; non-zero fails the job.
# Allows only main pushes, same-repo operator PRs, operator dispatches and schedules; GITHUB_REPOSITORY must equal HIMMEL_CI_RUNNER_REPO.
set -u

deny() { echo "himmel-vm fork guard: REFUSED — $1" >&2; exit 1; }

owner_only() {
    local a
    for a in "${GITHUB_ACTOR:-}" "${GITHUB_TRIGGERING_ACTOR:-${GITHUB_ACTOR:-}}"; do
        case "$a" in
            yotamleo|yotamleo11-test) ;;
            *) deny "$GITHUB_EVENT_NAME started by '${a:-<none>}', not an operator account" ;;
        esac
    done
}

want="${HIMMEL_CI_RUNNER_REPO:-}"
[ -n "$want" ] || deny "HIMMEL_CI_RUNNER_REPO is not set in the runner environment"
[ "${GITHUB_REPOSITORY:-}" = "$want" ] || deny "repository '${GITHUB_REPOSITORY:-}' is not '$want'"
[ -r "${GITHUB_EVENT_PATH:-}" ] || deny "no readable event payload at '${GITHUB_EVENT_PATH:-}'"

case "${GITHUB_EVENT_NAME:-}" in
    push)
        [ "${GITHUB_REF:-}" = "refs/heads/main" ] || deny "push to '${GITHUB_REF:-}', not refs/heads/main"
        ;;
    pull_request)
        { IFS= read -r head; IFS= read -r author; IFS= read -r sender; } < <(python3 -I -c '
import json, sys
try:
    e = json.load(open(sys.argv[1]))
    print(e["pull_request"]["head"]["repo"]["full_name"])
    print(e["pull_request"]["user"]["login"])
    print(e["sender"]["login"])
except Exception:
    pass
' "$GITHUB_EVENT_PATH")
        [ "$head" = "$want" ] || deny "pull_request head repo '${head:-<none>}' is not '$want' (fork PRs run on hosted runners)"
        owner_only
        for a in "$author" "$sender"; do
            case "$a" in
                yotamleo|yotamleo11-test) ;;
                *) deny "pull_request author/sender '${a:-<none>}' is not an operator account" ;;
            esac
        done
        ;;
    workflow_dispatch) owner_only ;;
    schedule) ;;
    *) deny "event '${GITHUB_EVENT_NAME:-}' is not routed to this runner" ;;
esac
echo "himmel-vm fork guard: allowed ${GITHUB_EVENT_NAME} on ${GITHUB_REPOSITORY} (${GITHUB_REF:-})"

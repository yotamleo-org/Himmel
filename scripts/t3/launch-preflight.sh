#!/usr/bin/env bash
# scripts/t3/launch-preflight.sh - refuse a T3 worker launch that would start blocked, and flag a worker that ended early.
#
# Usage: launch-preflight.sh check <brief> [--model M] [--effort E] [--instance I] [--kind K] [--profile P] [--repo DIR]
#        launch-preflight.sh early-exit [--rows] [<threads.json>]
# check: one pass over the brief, every refusal reported (not only the first), as `PREFLIGHT <CODE> <reason>` on stderr:
#   GUARD-LIB  Writes names a file the pinned hook guards run or source (brief-lint.sh guard-lib rule), unless --profile maintainer-hooks.
#              A convenience check before the launch: the hard enforcement stays brief-lint's guard-lib rule and the hook-integrity pin.
#   CORE-SPEC  the brief's ticket is core with no signed spec (brief-lint.sh core rule: NO-SPEC, BYPASS-NEEDS-SPEC, ...)
#   PREREQ     a path, commit or `Depends on` ticket named on a `> **Requires:**` / `> **Depends on:**` line is not on origin/main.
#              A ticket counts as landed when a merged PR titled `[KEY]` carries `completes-ticket: yes` in its body, or when
#              LAUNCH_PREFLIGHT_JIRA_DONE <KEY> exits 0 (a command that tells whether the Jira statusCategory is Done).
#   ROUTE      scripts/lanes/route.mjs verify disagrees with --model/--effort for the brief's kind (needs --model)
#   WARN REFUSAL-PRONE (stderr, not a refusal)  a gpt-6.2-sol launch whose title or Writes reads as security work: route Sonnet at high
# The kind defaults to the brief's first `ROUTE: <kind>` line. Prints `PREFLIGHT OK` on a pass.
# early-exit: reads a JSON array (file or stdin) of {threadId, title, status, itemCount, commitCount, pullRequests, ticket, runId,
#   triggerSource} and prints `EARLY-EXIT <threadId> items=<n> <title>` for each completed thread with <=6 items, no commit and no
#   pull request, skipping a run whose triggerSource names a chief or a nudge. --rows prints the tab row chief-wait.sh reads from its
#   CHIEF_WAIT_T3_FAIL helper instead: `<ticket> <threadId> <runId> early_exit <items> -` (`-` for an empty field).
# rc: check 0 pass, 1 refusal, 2 usage; early-exit 0 none flagged, 1 flagged, 2 usage or unreadable input.
# Env seams: LAUNCH_PREFLIGHT_LINT (brief-lint.sh), LAUNCH_PREFLIGHT_ROUTE (route.mjs), LAUNCH_PREFLIGHT_GH (gh),
#   LAUNCH_PREFLIGHT_JIRA_DONE, LAUNCH_PREFLIGHT_NO_FETCH=1.
# Platform: bash 3.2+, git, node, jq (early-exit and Depends on), gh (Depends on).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
LINT="${LAUNCH_PREFLIGHT_LINT:-$ROOT/scripts/handover/chief-kit/brief-lint.sh}"
ROUTE="${LAUNCH_PREFLIGHT_ROUTE:-$ROOT/scripts/lanes/route.mjs}"
GH="${LAUNCH_PREFLIGHT_GH:-gh}"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh"
FAILS=""

usage() { echo "usage: launch-preflight.sh check <brief> [--model M] [--effort E] [--instance I] [--kind K] [--profile P] [--repo DIR] | early-exit [--rows] [<threads.json>]" >&2; exit 2; }
refuse() { FAILS="$FAILS$1"; printf 'PREFLIGHT %s\n' "$2" >&2; }

early_exit() {
    local rows="$1" src="${2:-}" json flagged shape
    command -v jq >/dev/null 2>&1 || { echo "launch-preflight: jq is required" >&2; exit 2; }
    if [ -n "$src" ]; then json="$(cat "$src" 2>/dev/null)" || { echo "launch-preflight: cannot read $src" >&2; exit 2; }; else json="$(cat)"; fi
    printf '%s' "$json" | jq -e 'type == "array" and all(.[]; type == "object")' >/dev/null 2>&1 || { echo "launch-preflight: input is not a JSON array of thread objects" >&2; exit 2; }
    shape='"EARLY-EXIT \(.threadId) items=\(.itemCount // 0) \(.title // "")"'
    [ "$rows" -eq 0 ] || shape='def d: if . == null or . == "" then "-" else . end; [(.ticket | d), (.threadId | d), (.runId | d), "early_exit", ((.itemCount // 0) | tostring), "-"] | @tsv'
    flagged="$(printf '%s' "$json" | jq -r ".[] | select(.status == \"completed\" and (.itemCount // 0) <= 6 and (.commitCount // 0) == 0 and ((.pullRequests // []) | length) == 0
        and ((.triggerSource // \"\") | test(\"chief|nudge\"; \"i\") | not)) | $shape")" || { echo "launch-preflight: input rows are not thread objects" >&2; exit 2; }
    [ -z "$flagged" ] && return 0
    printf '%s\n' "$flagged"
    return 1
}

git_path() {
    local p
    p="$(git -C "$1" rev-parse --git-path "$2" 2>/dev/null)" || return 1
    case "$p" in /*) printf '%s\n' "$p" ;; *) printf '%s/%s\n' "$1" "$p" ;; esac
}

fetch_main() {
    local repo="$1" stamp lock
    stamp="$(git_path "$repo" launch-preflight.fetched)" || return 1
    [ -z "$(find "$stamp" -mmin -1 2>/dev/null)" ] || return 0
    lock="$(git_path "$repo" launch-preflight.lock)" || return 1
    with_lock "$lock" git -C "$repo" fetch -q origin main >/dev/null 2>&1 || return 1
    : > "$stamp"
}

ticket_landed() {
    local key="$1" repo="$2" prs found
    if [ -n "${LAUNCH_PREFLIGHT_JIRA_DONE:-}" ] && "$LAUNCH_PREFLIGHT_JIRA_DONE" "$key" >/dev/null 2>&1; then return 0; fi
    prs="$(cd "$repo" && "$GH" pr list --state merged --base main --limit 100 --search "$key in:title" --json number,title,body 2>/dev/null)" || return 2
    found="$(printf '%s' "$prs" | jq --arg k "[$key]" '[.[] | select((.title | contains($k)) and ((.body // "") | test("(^|\n)[[:space:]]*completes-ticket:[[:space:]]*yes[[:space:]]*(\r|\n|$)"; "i")))] | length' 2>/dev/null)" || return 2
    [ "${found:-0}" -gt 0 ]
}

check_prereqs() {
    local brief="$1" repo="$2" line tok key keys rc
    if [ "${LAUNCH_PREFLIGHT_NO_FETCH:-0}" != 1 ]; then
        fetch_main "$repo" || echo "PREFLIGHT WARN PREREQ could not fetch origin main; reading the local origin/main" >&2
    fi
    set -f
    while IFS= read -r line; do
        for tok in $(printf '%s' "$line" | tr '`,;' '   '); do
            if [[ $tok =~ ^[0-9a-f]{7,40}$ ]]; then
                git -C "$repo" merge-base --is-ancestor "$tok" origin/main >/dev/null 2>&1 \
                    || refuse P "PREREQ commit $tok is not an ancestor of origin/main"
            elif [[ $tok == *[/.]* ]]; then
                git -C "$repo" cat-file -e "origin/main:$tok" >/dev/null 2>&1 \
                    || refuse P "PREREQ path $tok does not exist on origin/main"
            fi
        done
    done <<EOF
$(sed -n 's/^> \*\*Requires:\*\*[[:space:]]*//p' "$brief")
EOF
    set +f
    keys="$(sed -n 's/^> \*\*Depends on:\*\*[[:space:]]*//p' "$brief" | grep -Eo '[A-Z][A-Z0-9]*-[0-9]+' | sort -u)"
    for key in $keys; do
        rc=0
        ticket_landed "$key" "$repo" || rc=$?
        case "$rc" in
            0) ;;
            1) refuse P "PREREQ Depends on $key has no merged PR titled [$key] with completes-ticket: yes" ;;
            *) echo "PREFLIGHT WARN PREREQ could not read merged PRs for $key" >&2 ;;
        esac
    done
}

check_lint() {
    local brief="$1" profile="$2" ticket out rc=0
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    if [ "$profile" = maintainer-hooks ]; then
        out="$(HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 JIRA_PROJECTS="${ticket%%-*}" bash "$LINT" --core-only --skip-bucket "$brief" 2>&1)" || rc=$?
    else
        out="$(env -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK JIRA_PROJECTS="${ticket%%-*}" bash "$LINT" --core-only --skip-bucket "$brief" 2>&1)" || rc=$?
    fi
    [ "$rc" -ne 0 ] || return 0
    case "$out" in
        *HIMMEL_HOOK_INTEGRITY_BYPASS_OK*|*"pinned guards"*) refuse G "GUARD-LIB $(printf '%s' "$out" | sed -n 1p)" ;;
        *) refuse C "CORE-SPEC $(printf '%s' "$out" | sed -n 1p)" ;;
    esac
}

check_route() {
    local brief="$1" model="$2" effort="$3" instance="$4" kind="$5" out rc=0
    [ -n "$model" ] || return 0
    [ -n "$kind" ] || kind="$(sed -n 's/^ROUTE: \([A-Za-z0-9_-]*\).*$/\1/p' "$brief" | sed -n 1p)"
    [ -n "$kind" ] || { refuse R "ROUTE the brief has no ROUTE: <kind> line and no --kind"; return 0; }
    out="$(HIMMEL_ROUTE_LEDGER=/dev/null node "$ROUTE" verify --brief "$brief" --kind "$kind" --model "$model" ${effort:+--effort "$effort"} ${instance:+--instance "$instance"} 2>&1 >/dev/null)" || rc=$?
    [ "$rc" -eq 0 ] || refuse R "ROUTE $kind: $(printf '%s' "$out" | tr '\n' ' ')"
}

check_refusal_prone() {
    local brief="$1" model="$2" text
    case "$model" in *gpt-6.2-sol*) ;; *) return 0 ;; esac
    text="$(sed -n '/^# /{p;q;}' "$brief"; sed -n 's/^> \*\*Writes:\*\*//p' "$brief")"
    if grep -Eqi 'security|guard|bypass|witness|hook|redact' <<< "$text"; then
        echo "PREFLIGHT WARN REFUSAL-PRONE gpt-6.2-sol often refuses security, guard, bypass and witness work; route this brief to Sonnet at high" >&2
    fi
}

verb="${1:-}"
[ "$#" -gt 0 ] || usage
shift
case "$verb" in
    early-exit)
        rows=0
        if [ "${1:-}" = --rows ]; then rows=1; shift; fi
        [ "$#" -le 1 ] || usage
        early_exit "$rows" "${1:-}"
        exit $?
        ;;
    check) ;;
    *) usage ;;
esac

[ "$#" -ge 1 ] || usage
brief="$1"; shift
model=""; effort=""; instance=""; kind=""; profile=""; repo="$ROOT"
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || usage
    case "$1" in
        --model) model="$2" ;;
        --effort) effort="$2" ;;
        --instance) instance="$2" ;;
        --kind) kind="$2" ;;
        --profile) profile="$2" ;;
        --repo) repo="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[ -f "$brief" ] && [ -r "$brief" ] || { echo "launch-preflight: cannot read $brief" >&2; exit 2; }

check_lint "$brief" "$profile"
check_prereqs "$brief" "$repo"
check_route "$brief" "$model" "$effort" "$instance" "$kind"
check_refusal_prone "$brief" "$model"

[ -z "$FAILS" ] || exit 1
echo "PREFLIGHT OK"

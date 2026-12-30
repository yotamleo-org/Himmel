#!/usr/bin/env bash
# scripts/t3/launch-preflight.sh - refuse a T3 worker launch that would start blocked, and flag a worker that ended early.
#
# Usage: launch-preflight.sh check <brief> [--model M] [--effort E] [--instance I] [--kind K] [--profile P] [--repo DIR]
#        launch-preflight.sh early-exit [--rows] [<threads.json>]
# check: one pass over the brief, a refusal per stage (the lint stage reports the one failure brief-lint stops at), as
#   `PREFLIGHT <CODE> <reason>` on stderr:
#   GUARD-LIB  Writes names a file the pinned hook guards run or source, in the brief's resume_cwd or else this checkout, unless --profile maintainer-hooks. brief-lint.sh's rule and the hook-integrity pin stay the hard enforcement; a check that did not run prints `PREFLIGHT WARN GUARD-LIB skipped=<why>`.
#   WRITES     a build brief (--kind or its ROUTE line) has no filled `> **Writes:**` line, which the guard-lib rule and the trust-path route read; `none named` counts as filled.
#   CORE-SPEC  the brief's ticket is core with no signed spec (brief-lint.sh core rule: NO-SPEC, BYPASS-NEEDS-SPEC, ...)
#   PREREQ     a path, commit or `Depends on` ticket named on a `> **Requires:**` / `> **Depends on:**` line is not on origin/main.
#              A path token contains `/` or `.`; a bare word on the line is prose, not a path.
#              A ticket counts as landed when a merged PR titled `[KEY]` carries `completes-ticket: yes` in its body and
#              scripts/lib/pr_remainder.py reads no remainder in it (a `Remaining:` or `deferred ->` line makes it a partial merge),
#              or when the Jira statusCategory is Done: LAUNCH_PREFLIGHT_JIRA_DONE <KEY> exits 0 when set, else the built Jira CLI
#              (LAUNCH_PREFLIGHT_JIRA_CLI, default <primary checkout>/scripts/jira/dist/index.js) reads it. An unreadable Jira is not Done.
#   ROUTE      policy alignment: scripts/lanes/route.mjs verify (routing-table.json) disagrees with --model/--effort for the brief's kind
#              (needs --model); the refusal prints the table's configured route. Nothing is rerouted on its own.
#   BANK       a Codex launch (--instance maps to codex-t3) while the Codex weekly bank is at or above the funded threshold (USED percent).
#              `PREFLIGHT BANK reroute lane=<lane> model=<model> ...` when the route table's own route for the brief is another lane that is
#              not spent (relaunch with that model on the provider that serves it); otherwise `PREFLIGHT BANK defer until=<reset> ...`.
#              A missing, stale or windowless bank prints `PREFLIGHT WARN BANK unknown reason="..."` and does not block; an existing unreadable or corrupt cache is `PREFLIGHT BANK unreadable`. A Codex launch needs --instance.
# The kind defaults to the brief's first `ROUTE: <kind>` line. Prints `PREFLIGHT OK` on a pass.
# early-exit: reads a JSON array (file or stdin) of {threadId, title, status, itemCount, commitCount, pullRequests, ticket, runId,
#   triggerSource} and prints `EARLY-EXIT <threadId> items=<n> <title>` for each completed thread with <=6 items, no commit and no
#   pull request, skipping a run whose triggerSource names a chief or a nudge. A flagged run is a blocked outcome for chief review.
#   --rows prints the tab row chief-wait.sh reads from its CHIEF_WAIT_T3_FAIL helper instead: `<ticket> <threadId> <runId> early_exit
#   <items> -`. Ids only: ticket is a key or `-`, threadId and runId match [A-Za-z0-9:._/@-]+; a flagged record that fails that is
#   not printed and makes the command exit 2.
# rc: check 0 pass, 1 refusal, 2 usage; early-exit 0 none flagged, 1 flagged, 2 usage, unreadable input or a flagged record with bad ids.
# Env seams: LAUNCH_PREFLIGHT_LINT (brief-lint.sh), LAUNCH_PREFLIGHT_ROUTE (route.mjs), LAUNCH_PREFLIGHT_GH (gh),
#   LAUNCH_PREFLIGHT_JIRA_DONE, LAUNCH_PREFLIGHT_JIRA_CLI, LAUNCH_PREFLIGHT_REMAINDER (pr_remainder.py), LAUNCH_PREFLIGHT_BANK_VALUE (codex-bank-value.mjs), LAUNCH_PREFLIGHT_NO_FETCH=1.
# Platform: bash 3.2+, git, node, jq (early-exit, Depends on and the route diagnostic), gh and python3 (Depends on).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
LINT="${LAUNCH_PREFLIGHT_LINT:-$ROOT/scripts/handover/chief-kit/brief-lint.sh}"
ROUTE="${LAUNCH_PREFLIGHT_ROUTE:-$ROOT/scripts/lanes/route.mjs}"
BANK_VALUE="${LAUNCH_PREFLIGHT_BANK_VALUE:-$ROOT/scripts/lanes/codex-bank-value.mjs}"
USAGE_PREFLIGHT="${LAUNCH_PREFLIGHT_USAGE_PREFLIGHT:-$ROOT/scripts/lib/usage-preflight.sh}"
GH="${LAUNCH_PREFLIGHT_GH:-gh}"
REMAINDER="${LAUNCH_PREFLIGHT_REMAINDER:-$ROOT/scripts/lib/pr_remainder.py}"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh"
FAILS=""

usage() { echo "usage: launch-preflight.sh check <brief> [--model M] [--effort E] [--instance I] [--kind K] [--profile P] [--repo DIR] | early-exit [--rows] [<threads.json>]" >&2; exit 2; }
refuse() { FAILS="$FAILS$1"; printf 'PREFLIGHT %s\n' "$2" >&2; }

early_exit() {
    local rows="$1" src="${2:-}" json flagged bad pick='select(.status == "completed" and (.itemCount // 0) <= 6 and (.commitCount // 0) == 0 and ((.pullRequests // []) | length) == 0 and ((.triggerSource // "") | test("chief|nudge"; "i") | not))'
    local defs='def idok: type == "string" and test("\\A[A-Za-z0-9:._/@-]+\\z"); def tkok: . == null or . == "" or (type == "string" and test("\\A[A-Z][A-Z0-9]*-[0-9]+\\z")); def ok: (.threadId | idok) and (.runId | idok) and (.ticket | tkok);'
    command -v jq >/dev/null 2>&1 || { echo "launch-preflight: jq is required" >&2; exit 2; }
    if [ -n "$src" ]; then json="$(cat "$src" 2>/dev/null)" || { echo "launch-preflight: cannot read $src" >&2; exit 2; }; else json="$(cat)"; fi
    printf '%s' "$json" | jq -e 'type == "array" and all(.[]; type == "object")' >/dev/null 2>&1 || { echo "launch-preflight: input is not a JSON array of thread objects" >&2; exit 2; }
    if [ "$rows" -eq 0 ]; then
        flagged="$(printf '%s' "$json" | jq -r ".[] | $pick | \"EARLY-EXIT \\(.threadId) items=\\(.itemCount // 0) \\(.title // \"\")\"")" || { echo "launch-preflight: input rows are not thread objects" >&2; exit 2; }
        [ -z "$flagged" ] && return 0
        printf '%s\n' "$flagged"
        return 1
    fi
    flagged="$(printf '%s' "$json" | jq -r "$defs .[] | $pick | select(ok) | [(.ticket | if . == null or . == \"\" then \"-\" else . end), .threadId, .runId, \"early_exit\", (if (.itemCount | type) == \"number\" then (.itemCount | floor | tostring) else \"0\" end), \"-\"] | @tsv")" || { echo "launch-preflight: input rows are not thread objects" >&2; exit 2; }
    bad="$(printf '%s' "$json" | jq -r "$defs [.[] | $pick | select(ok | not)] | length")" || exit 2
    [ -z "$flagged" ] || printf '%s\n' "$flagged"
    if [ "$bad" -gt 0 ]; then echo "launch-preflight: $bad flagged record(s) have no valid ticket, threadId or runId and were not printed" >&2; exit 2; fi
    [ -z "$flagged" ] && return 0
    return 1
}

common_path() {
    local d
    d="$(git -C "$1" rev-parse --git-common-dir 2>/dev/null)" || return 1
    case "$d" in /*) ;; *) d="$1/$d" ;; esac
    printf '%s/%s\n' "$d" "$2"
}

fetch_if_stale() {
    [ -z "$(find "$2" -mmin -1 2>/dev/null)" ] || return 0
    git -C "$1" fetch -q origin main >/dev/null 2>&1 || return 1
    : > "$2"
}

fetch_main() {
    local repo="$1" stamp lock
    stamp="$(common_path "$repo" launch-preflight.fetched)" || return 1
    lock="$(common_path "$repo" launch-preflight.lock)" || return 1
    with_lock "$lock" fetch_if_stale "$repo" "$stamp"
}

jira_done() {
    local cli="${LAUNCH_PREFLIGHT_JIRA_CLI:-}" common json
    if [ -z "$cli" ]; then
        common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
        cli="$(dirname "$common")/scripts/jira/dist/index.js"
    fi
    [ -e "$cli" ] || return 1
    case "$cli" in
        *.js) json="$(node "$cli" get "$1" --json 2>/dev/null)" || return 1 ;;
        *) json="$("$cli" get "$1" --json 2>/dev/null)" || return 1 ;;
    esac
    printf '%s' "$json" | jq -e '.fields.status.statusCategory.key == "done"' >/dev/null 2>&1
}

ticket_landed() {
    local key="$1" repo="$2" prs cands pr body ans
    if [ -n "${LAUNCH_PREFLIGHT_JIRA_DONE:-}" ]; then
        "$LAUNCH_PREFLIGHT_JIRA_DONE" "$key" >/dev/null 2>&1 && return 0
    else
        jira_done "$key" && return 0
    fi
    prs="$(cd "$repo" && "$GH" pr list --state merged --base main --limit 100 --search "$key in:title" --json number,title,body 2>/dev/null)" || return 2
    cands="$(printf '%s' "$prs" | jq -c --arg k "[$key]" '.[] | select((.title | contains($k)) and ((.body // "") | test("(^|\n)[[:space:]]*completes-ticket:[[:space:]]*yes[[:space:]]*(\r|\n|$)"; "i")))' 2>/dev/null)" || return 2
    while IFS= read -r pr; do
        [ -n "$pr" ] || continue
        body="$(printf '%s' "$pr" | jq -r '.body // ""' 2>/dev/null)" || continue
        ans="$(printf '%s' "$body" | python3 -I "$REMAINDER" "$key" 2>/dev/null)" || continue
        [ "$ans" = none ] && return 0
    done <<EOF
$cands
EOF
    return 1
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
            1) refuse P "PREREQ Depends on $key has no merged PR titled [$key] with completes-ticket: yes and no remainder" ;;
            *) echo "PREFLIGHT WARN PREREQ could not read merged PRs for $key" >&2 ;;
        esac
    done
}

unfenced() { awk '/^ ? ? ?(```|~~~)/ { s = $0; sub(/^ +/, "", s); match(s, /^(`+|~+)/); m = substr(s, 1, RLENGTH); if (!f) f = m; else if (index(m, f) == 1 && substr(s, RLENGTH + 1) ~ /^[[:space:]]*$/) f = ""; next } !f' "$1"; }; brief_kind() { unfenced "$1" | sed -n 's/^ROUTE: \([A-Za-z0-9_-]*\).*$/\1/p' | sed -n 1p; }
check_lint() {
    local brief="$1" profile="$2" ticket projects="" out reason rc=0 bypass=(-u HIMMEL_HOOK_INTEGRITY_BYPASS_OK)
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    [ -z "$ticket" ] || projects="${ticket%%-*}"
    [ "$profile" != maintainer-hooks ] || bypass=(HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)
    out="$(env "${bypass[@]}" ${projects:+JIRA_PROJECTS="$projects"} bash "$LINT" --core-only --skip-bucket --guard-root "$ROOT" "$brief" 2>&1)" || rc=$?
    warn_guard_skip "$rc" "$out"
    [ "$rc" -ne 0 ] || return 0
    reason="$(lint_reason "$brief" "$out")"
    case "$out" in
        *HIMMEL_HOOK_INTEGRITY_BYPASS_OK*|*"pinned guards"*|*"cannot read hook command"*) refuse G "GUARD-LIB $reason" ;;
        *) refuse C "CORE-SPEC $reason" ;;
    esac
}

check_route() {
    local brief="$1" model="$2" effort="$3" instance="$4" kind="$5" out detail dev rc=0 noline=0
    [ -n "$model" ] || return 0
    [ -n "$kind" ] || kind="$(brief_kind "$brief")"
    [ -n "$kind" ] || { kind=unknown; noline=1; }
    out="$(node "$ROUTE" verify --no-record --brief "$brief" --kind "$kind" --model "$model" ${effort:+--effort "$effort"} ${instance:+--instance "$instance"} 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 0 ]; then
        dev="$(printf '%s' "$out" | jq -r 'select(.deviation != null) | "reason: \(.deviation.reason)"' 2>/dev/null)" || dev=""
        [ -z "$dev" ] || echo "PREFLIGHT WARN DEVIATION $kind model=$model effort=${effort:--} $dev" >&2
        return 0
    fi
    [ "$noline" = 0 ] || { refuse R "ROUTE the brief has no ROUTE: <kind> line and no --kind; add one, or a line > **Reason:** <why>"; return 0; }
    detail="$(printf '%s' "$out" | jq -r '"table route " + (.route.alias // "none") + " at " + (.route.effort // "-") + " (rule " + (.route.rule // "-") + "): " + ([.differences[]? | "\(.field) is " + (.given | tostring) + ", the table says " + (.route | tostring)] | join(", "))' 2>/dev/null)" || detail=""
    refuse R "ROUTE $kind: ${detail:-route.mjs verify refused the launch}"
}

bank_route() {
    local brief="$1" kind="$2" spent="${3:-codex-t3}" out rc=0
    [ -n "$kind" ] || return 1
    out="$(node "$ROUTE" verify --no-record --brief "$brief" --kind "$kind" --role t3 2>/dev/null)" || rc=$?
    [ "$rc" -eq 0 ] || return 1
    printf '%s' "$out" | jq -er --arg spent "$spent" 'select(.ok == true and (.route.refusal // null) == null and ((.route.lane // "") | . != "" and . != $spent) and (.route.bank // "") != "spent" and (.route.model // "") != "") | "lane=\(.route.lane) model=\(.route.model)"' 2>/dev/null
}

check_antigravity_bank() {
    local brief="$1" lane="$2" model="$3" kind="$4" ticket verdict target
    [ -n "$model" ] || return 0
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    verdict="$(CADENCE_USAGE_WORKER="${ticket:-launch-preflight}" CADENCE_USAGE_LANE="$lane" CADENCE_USAGE_MODEL="$model" bash "$USAGE_PREFLIGHT" 2>/dev/null | tail -n 1)" || verdict=""
    case "$verdict" in
        PROCEED) return 0 ;;
        SKIPPED-BANK)
            if target="$(bank_route "$brief" "$kind" "$lane")"; then
                refuse B "BANK reroute $target quota pool of $lane model=$model spent"
            else
                refuse B "BANK defer lane=$lane model=$model quota pool spent or unreadable"
            fi
            ;;
        *) echo "PREFLIGHT WARN BANK unknown reason=\"antigravity quota verdict ${verdict:-empty}\"" >&2 ;;
    esac
}

check_claude_bank() {
    local brief="$1" model="$2" ticket verdict
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    verdict="$(env -u CADENCE_USAGE_LAUNCH CADENCE_USAGE_WORKER="${ticket:-launch-preflight}" CADENCE_USAGE_LANE=native ${model:+CADENCE_USAGE_MODEL="$model"} bash "$USAGE_PREFLIGHT" 2>/dev/null | tail -n 1)" || verdict=""
    case "$verdict" in
        PROCEED|SKIPPED-FLEET) return 0 ;;
        SKIPPED-BANK) refuse B "BANK defer lane=native model=${model:--} Claude bank spent or unreadable" ;;
        *) echo "PREFLIGHT WARN BANK unknown reason=\"claude bank verdict ${verdict:-empty}\"" >&2 ;;
    esac
}

check_bank() {
    local brief="$1" instance="$2" kind="$3" model="${4:-}" value threshold used until reason target lane over
    [ -n "$instance" ] || return 0
    case "$instance" in claudeAgent_*) check_claude_bank "$brief" "$model"; return 0 ;; esac
    lane="$(node "$BANK_VALUE" --lane-of "$instance" 2>/dev/null)" || { echo "PREFLIGHT WARN BANK unknown reason=\"codex bank reader failed\"" >&2; return 0; }
    case "$lane" in antigravity-t3*) check_antigravity_bank "$brief" "$lane" "$model" "$kind"; return 0 ;; esac
    [ "$lane" = codex-t3 ] || return 0
    value="$(node "$BANK_VALUE" 2>/dev/null)" || value=""
    if [ "$(printf '%s' "$value" | jq -r '.state // empty' 2>/dev/null)" != measured ]; then
        reason="$(printf '%s' "$value" | jq -r '.reason // empty' 2>/dev/null)"
        case "$reason" in
            *"cache unreadable"*|*"cache unparseable"*|*"cache malformed"*|*"cache has no usable capturedAt"*)
                refuse B "BANK unreadable file=${CODEX_USAGE_CACHE:-$HOME/.himmel/cache/codex-bank.json} reason=\"$reason\"; the Codex bank cache exists but cannot be used: fix its permissions or delete it so the next probe rewrites it"
                return 0 ;;
        esac
        echo "PREFLIGHT WARN BANK unknown reason=\"${reason:-codex bank reader printed no value}\"" >&2
        return 0
    fi
    threshold="$(node "$BANK_VALUE" --threshold 2>/dev/null)" || threshold=""
    used="$(printf '%s' "$value" | jq -r '.used_percent')"
    until="$(printf '%s' "$value" | jq -r '.resets_at')"
    over="$(jq -n --argjson u "$used" --argjson t "${threshold:-null}" 'if ($t | type) == "number" then $u >= $t else "bad" end' 2>/dev/null)" || over=""
    case "$over" in
        true) ;;
        false) return 0 ;;
        *) echo "PREFLIGHT WARN BANK unknown reason=\"codex bank threshold unreadable\"" >&2; return 0 ;;
    esac
    if target="$(bank_route "$brief" "$kind")"; then
        refuse B "BANK reroute $target used_percent=$used threshold=$threshold"
    else
        refuse B "BANK defer until=$until used_percent=$used threshold=$threshold"
    fi
}

warn_guard_skip() {
    local rc="$1" note
    note="$(printf '%s\n' "$2" | sed -n 's/^brief-lint: guard-lib //p' | sed -n 1p)"
    [ "$rc" -ne 0 ] || [ -n "$note" ] || note="skipped=no-answer brief-lint printed no guard-lib line"
    case "$note" in skipped=*) echo "PREFLIGHT WARN GUARD-LIB $note" >&2 ;; esac
}

lint_reason() {
    local reason
    reason="$(printf '%s\n' "$2" | grep -F "brief-lint: $1: " | sed -n 1p)"
    [ -n "$reason" ] || reason="$(printf '%s\n' "$2" | grep -v '^brief-lint: guard-lib ' | sed -n 1p)"
    printf '%s\n' "$reason"
}

check_writes() {
    local brief="$1" kind="$2"
    case " $kind $(brief_kind "$brief") " in *" build "*) ;; *) return 0 ;; esac
    unfenced "$brief" | awk '/^> \*\*Writes:\*\*[[:space:]]+[^[:space:]<]/ { found = 1 } END { exit !found }' \
        || refuse W "WRITES the build brief has no filled Writes line: add \`> **Writes:** <path> <path>\` in exactly that form, naming every file the worker edits, repo-relative and on that one line (or \`none named\`)"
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
check_writes "$brief" "$kind"
check_prereqs "$brief" "$repo"
check_route "$brief" "$model" "$effort" "$instance" "$kind"
[ -n "$kind" ] || kind="$(brief_kind "$brief")"
check_bank "$brief" "$instance" "$kind" "$model"

[ -z "$FAILS" ] || exit 1
echo "PREFLIGHT OK"

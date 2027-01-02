#!/usr/bin/env bash
# scripts/t3/launch-preflight.sh - refuse a T3 worker launch that would start blocked, and flag a worker that ended early.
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
bank_unreadable() {
    if env -u USAGE_LIFT_FILE bash "$ROOT/scripts/lib/usage-lift.sh" opted-out 2>/dev/null; then
        printf 'PREFLIGHT WARN BANK unreadable %s; the launch goes on because the usage limits are switched off\n' "$1" >&2
    else
        refuse B "BANK unreadable $1; nothing starts while the usage cannot be read${2:-}"
    fi
}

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
        *) refuse C "BRIEF-LINT $reason" ;;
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

antigravity_pool() {
    [ -n "${1:-}" ] && [ -r "$ROOT/scripts/lanes/lanes.json" ] || return 1
    jq -er --arg m "$1" '.lanes[]? | select(.id == "antigravity-t3") | .models[]? | select(.id == $m) | .quota.bank // empty' "$ROOT/scripts/lanes/lanes.json" 2>/dev/null
}

bank_route() {
    local brief="$1" kind="$2" spent="${3:-codex-t3}" spent_model="${4:-}" out rc=0 cand_lane cand_model spent_pool cand_pool
    [ -n "$kind" ] || return 1
    out="$(node "$ROUTE" verify --no-record --brief "$brief" --kind "$kind" --role t3 2>/dev/null)" || rc=$?
    [ "$rc" -eq 0 ] || return 1
    out="$(printf '%s' "$out" | jq -ces 'select(length == 1) | .[0]' 2>/dev/null)" || return 1
    cand_lane="$(printf '%s' "$out" | jq -er 'select(.ok == true and (.route.refusal // null) == null and (.route.bank // "") != "spent" and (.route.lane // "") != "" and (.route.model // "") != "") | .route.lane' 2>/dev/null)" || return 1
    cand_model="$(printf '%s' "$out" | jq -er '.route.model // empty' 2>/dev/null)" || return 1
    case "$spent" in
        antigravity-t3*)
            case "$cand_lane" in
                antigravity-t3*)
                    spent_pool="$(antigravity_pool "$spent_model")" || spent_pool=""
                    cand_pool="$(antigravity_pool "$cand_model")" || cand_pool=""
                    if [ -z "$spent_pool" ] || [ -z "$cand_pool" ] || [ "$spent_pool" = "$cand_pool" ]; then
                        return 1
                    fi ;;
            esac ;;
        *) [ "$cand_lane" != "$spent" ] || return 1 ;;
    esac
    printf 'lane=%s model=%s\n' "$cand_lane" "$cand_model"
}

check_antigravity_bank() {
    local brief="$1" lane="$2" model="$3" kind="$4" ticket verdict target
    [ -n "$model" ] || return 0
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    verdict="$(env -u CADENCE_USAGE_LAUNCH CADENCE_USAGE_WORKER="${ticket:-launch-preflight}" CADENCE_USAGE_LANE="$lane" CADENCE_USAGE_MODEL="$model" bash "$USAGE_PREFLIGHT" 2>/dev/null | tail -n 1)" || verdict=""
    case "$verdict" in
        PROCEED) return 0 ;;
        SKIPPED-BANK)
            if target="$(bank_route "$brief" "$kind" "$lane" "$model")"; then
                refuse B "BANK reroute $target quota pool of $lane model=$model spent"
            else
                refuse B "BANK defer lane=$lane model=$model quota pool spent or unreadable"
            fi
            ;;
        *) bank_unreadable "lane=$lane reason=\"antigravity quota verdict ${verdict:-empty}\"" ;;
    esac
}

check_claude_bank() {
    local brief="$1" model="$2" ticket verdict
    ticket="$(sed -n 's/^# \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p' "$brief" | sed -n 1p)"
    verdict="$(env -u CADENCE_USAGE_LAUNCH CADENCE_USAGE_WORKER="${ticket:-launch-preflight}" CADENCE_USAGE_LANE=native ${model:+CADENCE_USAGE_MODEL="$model"} bash "$USAGE_PREFLIGHT" 2>/dev/null | tail -n 1)" || verdict=""
    case "$verdict" in
        PROCEED|SKIPPED-FLEET) return 0 ;;
        SKIPPED-BANK) refuse B "BANK defer lane=native model=${model:--} Claude bank spent or unreadable" ;;
        *) bank_unreadable "lane=native reason=\"claude bank verdict ${verdict:-empty}\"" ": run bash $ROOT/scripts/lib/usage-preflight.sh, it says why" ;;
    esac
}

check_bank() {
    local brief="$1" instance="$2" kind="$3" model="${4:-}" value threshold used until reason target lane over
    [ -n "$instance" ] || return 0
    case "$instance" in claudeAgent_*) check_claude_bank "$brief" "$model"; return 0 ;; esac
    lane="$(node "$BANK_VALUE" --lane-of "$instance" 2>/dev/null)" || { bank_unreadable "reason=\"codex bank reader failed\""; return 0; }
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
        bank_unreadable "reason=\"${reason:-codex bank reader printed no value}\""
        return 0
    fi
    threshold="$(node "$BANK_VALUE" --threshold 2>/dev/null)" || threshold=""
    used="$(printf '%s' "$value" | jq -r '.used_percent')"
    until="$(printf '%s' "$value" | jq -r '.resets_at')"
    over="$(jq -n --argjson u "$used" --argjson t "${threshold:-null}" 'if ($t | type) == "number" then $u >= $t else "bad" end' 2>/dev/null)" || over=""
    case "$over" in
        true) ;;
        false) return 0 ;;
        *) bank_unreadable "reason=\"codex bank threshold unreadable\""; return 0 ;;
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
    -h|--help)
        cat <<'USAGE'
launch-preflight.sh - refuse a T3 worker launch that would start blocked, and find workers that ended early.

Usage:
  launch-preflight.sh check <brief> [--model M] [--effort E] [--instance I] [--kind K] [--profile P] [--repo DIR]
  launch-preflight.sh early-exit [--rows] [<threads.json>]     (default: stdin)

check prints PREFLIGHT OK, or one `PREFLIGHT <CODE> <reason>` line per refusal on stderr:
  GUARD-LIB  the brief writes a file the pinned guards use (allowed with --profile maintainer-hooks)
  BRIEF-LINT another brief-lint failure
  WRITES     a build brief has no filled Writes line
  PREREQ     a path, commit or ticket the brief requires is not on origin/main; a ticket has landed when
             Jira has it Done, or a PR merged into main has [KEY] in its title, says
             `completes-ticket: yes` and names no remainder
  ROUTE      --model or --effort does not match the route table for the brief's kind (needs --model)
  BANK       the quota of the --instance is spent, or its cache is unreadable; a reroute names another
             lane, a defer the reset time when it is known
The kind is --kind, else the brief's `ROUTE: <kind>` line. A `PREFLIGHT WARN` line does not refuse.

early-exit reads a JSON array of thread objects and lists completed threads with at most 6 items, no commit
and no pull request, but not a run whose triggerSource names a chief or a nudge. --rows prints
<ticket> <threadId> <runId> early_exit <items> - instead, tab-separated; a listed run with an invalid id is
left out and makes it exit 2.

Environment: LAUNCH_PREFLIGHT_NO_FETCH=1 (do not fetch origin main). Other tools in place of the usual ones,
each with the prefix LAUNCH_PREFLIGHT_: LINT (brief-lint.sh), ROUTE (route.mjs), BANK_VALUE
(codex-bank-value.mjs), USAGE_PREFLIGHT (usage-preflight.sh), GH (gh), REMAINDER (pr_remainder.py), JIRA_CLI
(the Jira CLI), JIRA_DONE (a command that exits 0 when the ticket it is given is Done).
Exit codes: 0 pass or none listed, 1 refused or some listed, 2 usage, unreadable input or an invalid id with --rows.
USAGE
        exit 0 ;;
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

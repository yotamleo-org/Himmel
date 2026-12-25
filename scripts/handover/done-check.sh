#!/usr/bin/env bash
# standalone-cli: chief — after a merge closed its ticket, say on the ticket what was shown to run; warns only
# usage: done-check.sh [--dry-run] <ticket-key> <pr-number>
# Writes one comment per merge. Always exit 0 (2 on a usage error). Holds, closes and arms nothing.
set -u

dry=0
if [ "${1:-}" = --dry-run ]; then dry=1; shift; fi
key="${1:-}" pr="${2:-}"
[[ "$key" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ && "$pr" =~ ^[0-9]+$ ]] || { echo "usage: done-check.sh [--dry-run] <ticket-key> <pr-number>" >&2; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
# shellcheck source=../lib/timeout-bin.sh
. "$root/scripts/lib/timeout-bin.sh" 2>/dev/null
. "$root/scripts/lib/git-clean.sh" && git_env_scrub
primary="$(dirname "$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")" # swallow-ok: an empty primary ends as a missing map or ticket line
jira_js="$primary/scripts/jira/dist/index.js"

bounded() { local secs="$1"; shift; "$_TIMEOUT_BIN" -k 2 "$secs" "$@"; }
jira() { bounded 8 node "$jira_js" "$@"; }

post() {
    printf '%s\n' "$1"
    [ "$dry" -eq 0 ] || return 0
    jira comment "$key" "$1" >/dev/null 2>&1 || echo "check not done: the comment was not posted on $key"
}

if [ -z "${_TIMEOUT_BIN:-}" ]; then
    echo "check not done: no timeout tool"
    exit 0
fi
if [ -z "${DONE_CHECK_INNER:-}" ]; then
    limit="${DONE_CHECK_LIMIT:-50}"
    args=("$key" "$pr")
    [ "$dry" -eq 0 ] || args=(--dry-run "${args[@]}")
    rc=0
    DONE_CHECK_INNER=1 "$_TIMEOUT_BIN" -k 2 "$limit" bash "${BASH_SOURCE[0]}" "${args[@]}" || rc=$?
    case "$rc" in
        0) ;;
        124|137) post "Done check for PR #$pr: check not done: it took over $limit s" ;;
        *) post "Done check for PR #$pr: check not done: it ended with exit $rc" ;;
    esac
    exit 0
fi

meta="$(cd "$root" && bounded 8 gh pr view "$pr" --json mergeCommit,files --jq '.mergeCommit.oid, .files[].path' 2>/dev/null)" # swallow-ok: an empty answer is said as an unread merge commit
sha="${meta%%$'\n'*}"
if ! [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    post "Done check for PR #$pr: check not done: the merge commit could not be read"
    exit 0
fi
files="${meta#*$'\n'}"
short="${sha:0:12}"
head_line="Done check for PR #$pr at $short (warnings only)"
if ! comments="$(jira comments "$key" 2>/dev/null)"; then # swallow-ok: the failure is said and nothing is posted
    echo "check not done: the comments of $key could not be read"
    exit 0
fi
case "$comments" in *"$head_line"*) echo "done-check: PR #$pr is already on $key"; exit 0 ;; esac
git -C "$root" cat-file -e "$sha^{commit}" 2>/dev/null || bounded 8 git -C "$root" fetch -q origin main 2>/dev/null

run_line="Run proof: WARN not proven: no run row yet"

chart_line() {
    local out rc=0 said
    out="$(cd "$root" && bounded 25 node "$root/scripts/qa/qa-model-replay.mjs" --base "$sha^" --head "$sha" --budget-s 20 --json 2>/dev/null)" || rc=$? # swallow-ok: no result is said as check not done
    if ! said="$(printf '%s' "$out" | jq -r 'if (.models | length) == 0 then "no chart registered for the changed files"
        else (if all(.models[]; .verdict == "CLEAR-BOUNDED") then "" else "WARN " end) + ([.models[] | "\(.id) \(.verdict)"] | join(", ")) end' 2>/dev/null)" || [ -z "$said" ]; then
        said="check not done: the replay gave no result (exit $rc)"
    fi
    printf 'Chart: %s' "$said"
}

blast_line() {
    local out callers suites done_n unknown n run run_sha concl log red="" s where=""
    if ! out="$(printf '%s\n' "$files" | bounded 12 python3 -I -c '
import json, sys
code = (".sh", ".mjs", ".cjs", ".js", ".ts", ".py")
base = lambda f: f.rsplit("/", 1)[-1]
files = {f for f in sys.stdin.read().split() if f.endswith(code) and not base(f).startswith("test-") and ".test." not in base(f)}
g = json.load(open(sys.argv[1]))
src = {n["id"]: n.get("source_file") or "" for n in g["nodes"]}
known = files & set(src.values())
used = {"calls", "sources", "imports", "imports_from", "references", "shares_data_with"}
callers = {src.get(l["source"], "") for l in g["links"] if l.get("relation") in used and src.get(l["target"]) in known}
print(len(known), len(files - known))
print("\n".join(sorted(c for c in callers - files if c and not c.endswith(".md"))))
' "$primary/graphify-out/graph.json" 2>/dev/null)"; then
        printf 'Blast radius: check not done: the code map could not be read'
        return 0
    fi
    read -r done_n unknown <<<"${out%%$'\n'*}"
    if [ "$done_n" -eq 0 ]; then
        if [ "$unknown" -gt 0 ]; then printf 'Blast radius: the code map does not know the %s changed code files, so no caller is listed' "$unknown"
        else printf 'Blast radius: no code file changed'; fi
        return 0
    fi
    callers=""
    [ "$out" = "${out#*$'\n'}" ] || callers="${out#*$'\n'}"
    n="$(printf '%s' "$callers" | grep -c .)"
    suites="$(printf '%s\n' "$callers" | sed 's|.*/||' | grep -E '^test-|\.test\.' | sort -u)"
    printf 'Blast radius: %s callers of %s changed files' "$n" "$done_n"
    [ "$n" -eq 0 ] || printf ' (%s)' "$(printf '%s\n' "$callers" | head -n 6 | paste -sd ' ' -)"
    [ "$unknown" -eq 0 ] || printf '; %s changed files not in the code map' "$unknown"
    [ -n "$suites" ] || { printf '; no suite among the callers'; return 0; }

    local state label="main CI" fields='"\(.databaseId) \(.status) \(.headSha) \(.conclusion)"'
    run="$(cd "$root" && bounded 8 gh run list --workflow CI --branch main --commit "$sha" --limit 5 --json databaseId,status,conclusion,headSha --jq "(map(select(.status == \"completed\"))[0] // .[0] // empty) | $fields" 2>/dev/null)" # swallow-ok: no run is said as no run at this commit
    read -r run state run_sha concl <<<"$run"
    if [ "$state" != completed ]; then
        if [ -n "$state" ]; then where="; main CI running at this commit"; else where="; no main CI run at this commit"; fi
        label="last finished main run"
        run="$(cd "$root" && bounded 8 gh run list --workflow CI --branch main --status completed --limit 1 --json databaseId,status,conclusion,headSha --jq ".[] | $fields" 2>/dev/null)" # swallow-ok: no run is said as check not done
        read -r run state run_sha concl <<<"$run"
    fi
    printf '%s' "$where"
    if [ -z "$run" ]; then printf '; check not done: no finished main CI run could be read'; return 0; fi
    if [ "$concl" = success ]; then
        printf '; %s green at %s' "$label" "${run_sha:0:12}"
        return 0
    fi
    if ! log="$(cd "$root" && bounded 10 gh run view "$run" --log-failed 2>/dev/null)" || [ -z "$log" ]; then # swallow-ok: an unread log is said
        printf '; WARN %s %s at %s, its failed log could not be read' "$label" "$concl" "${run_sha:0:12}"
        return 0
    fi
    while IFS= read -r s; do
        case "$log" in *"$s"*) red+=" $s" ;; esac
    done <<<"$suites"
    if [ -n "$red" ]; then printf '; WARN red in %s at %s:%s' "$label" "${run_sha:0:12}" "$red"
    else printf '; WARN %s %s at %s, none of these suites is named in its failed log' "$label" "$concl" "${run_sha:0:12}"; fi
}

caller_line() {
    local ticket text said gate="$primary/scripts/jira/dist/commands/runs-gate.js" t state
    if ! ticket="$(jira get "$key" 2>/dev/null)"; then # swallow-ok: the failure is said
        printf 'Caller: check not done: the ticket could not be read'
        return 0
    fi
    text="$ticket"$'\n'"$comments"
    if ! printf '%s\n' "$ticket" | grep -qiE '^[[:space:]]*(([-*]|[0-9]+\.)[[:space:]]+)?Runs:'; then
        printf 'Caller: the ticket has no "Runs:" line, so it claims no caller'
    elif [ ! -f "$gate" ]; then
        printf 'Caller: check not done: the "Runs:" reader is not built here'
    elif ! said="$(DC_T="$ticket" DC_C="$comments" DC_K="$key" bounded 8 node --input-type=module -e \
            'const { runsVerdict } = await import(process.argv[1]); const e = process.env; console.log(runsVerdict(e.DC_K, e.DC_T, [e.DC_C]).refuse ? "missing" : "there");' "$gate" 2>/dev/null)"; then
        printf 'Caller: check not done: the "Runs:" reader failed'
    elif [ "$said" = there ]; then
        printf 'Caller: the "Runs:" line is answered ("Called by:" and "Real run:")'
    else
        printf 'Caller: WARN the ticket says it runs and lacks "Called by:" or "Real run:"'
    fi
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        if ! command -v systemctl >/dev/null 2>&1; then printf '; %s not checked (no systemctl)' "$t"; continue; fi
        state="$(bounded 5 systemctl --user is-enabled "$t" 2>/dev/null)" # swallow-ok: anything but enabled warns
        case "$state" in
            enabled*) printf '; %s is enabled' "$t" ;;
            *) printf '; WARN %s is not enabled on this machine' "$t" ;;
        esac
    done <<<"$(printf '%s\n' "$text" | grep -iE '(Runs|Called by|Real run):' | grep -oE '[A-Za-z0-9_@][A-Za-z0-9_@.-]*\.timer\b' | sort -u)"
}

post "$head_line
1. $run_line
2. $(chart_line)
3. $(blast_line)
4. $(caller_line)
Row: missing, there is no rows table on main yet"
exit 0

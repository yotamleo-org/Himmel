#!/usr/bin/env bash
# merge-on-green.sh starts it after a merge closed its ticket: it says on the ticket what was shown to run; warns only
# usage: done-check.sh [--dry-run] <ticket-key> <pr-number>
# Writes one comment per merge. Always exit 0 (2 on a usage error). Holds, closes and arms nothing.
set -u

dry=0
if [ "${1:-}" = --dry-run ]; then dry=1; shift; fi
key="${1:-}" pr="${2:-}"
[[ $# -eq 2 && "$key" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ && "$pr" =~ ^[0-9]+$ ]] || { echo "usage: done-check.sh [--dry-run] <ticket-key> <pr-number>" >&2; exit 2; }

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
# shellcheck source=../lib/timeout-bin.sh
. "$root/scripts/lib/timeout-bin.sh"
. "$root/scripts/lib/git-clean.sh" && git_env_scrub
. "$root/scripts/lib/himmel-tmp.sh"
GH_READ_BIN="$root/scripts/lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
primary="$(dirname "$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)")"
jira_js="$primary/scripts/jira/dist/index.js"
head_line="Done check for PR #$pr (warnings only)"

bounded() { local secs="$1"; shift; "$_TIMEOUT_BIN" --foreground -k 5 "$secs" "$@"; }
jira() { "$_TIMEOUT_BIN" --foreground -k 2 8 node "$jira_js" "$@"; }

run_line() { printf 'Run proof: no run row yet (run rows cannot be read here yet)'; }

chart_line() {
    local out rc=0 said
    out="$(cd "$root" && bounded 22 node "$root/scripts/qa/qa-model-replay.mjs" --base "$sha^" --head "$sha" --budget-s 18 --out "$work/replay" --json)" || rc=$?
    printf '%s\n' "$out" >&2
    if ! said="$(printf '%s' "$out" | jq -r '.models as $m
        | def word: if any($m[]; .reason // "" | test("no planted control")) then "no control"
            elif any($m[]; .reason // "" | test("time|budget"; "i")) then "time"
            elif all($m[]; .verdict == "CLEAR-BOUNDED" or .verdict == "MODEL-ONLY") then "model only"
            else "inconclusive" end;
        if ($m | length) == 0 then "no chart registered for the changed files"
        elif any($m[]; .verdict == "CONFIRMED") then "WARN a registered chart no longer matches, see the log"
        elif all($m[]; .verdict == "CLEAR-BOUNDED") then "matches"
        else "check not done: " + word end')" || [ -z "$said" ]; then
        case "$rc" in 124|137) said="check not done: time" ;; *) said="check not done: failed" ;; esac
    fi
    printf 'Chart: %s' "$said"
}

newest_main_run() {
    cd "$root" && bounded 8 "$GH_READ_BIN" run list --workflow CI --branch main "$@" --json databaseId,status,conclusion,headSha --jq '(map(select(.status == "completed"))[0] // .[0] // empty) | "\(.databaseId) \(.status) \(.headSha) \(.conclusion)"'
}

main_ci() {
    local suites="$1" run state run_sha concl where="" holds="" label="main CI" rc=0 log red="" s
    if ! run="$(newest_main_run --commit "$sha" --limit 5)"; then printf '; check not done: unreadable'; return 0; fi
    read -r run state run_sha concl <<<"$run"
    if [ "$state" != completed ]; then
        if [ -n "$state" ]; then where="; main CI running at this commit"; else where="; no main CI run at this commit"; fi
        label="last finished main run"
        read -r run state run_sha concl <<<"$(newest_main_run --status completed --limit 1)"
        if [ -n "$run" ]; then
            git -C "$root" merge-base --is-ancestor "$sha" "$run_sha" || rc=$?
            case "$rc" in
                0) ;;
                1) holds=", this merge is not in it" ;;
                *) holds=", whether it holds this merge is not known" ;;
            esac
        fi
    fi
    local warn=""
    [ -n "$holds" ] || warn="WARN "
    printf '%s' "$where"
    if [ -z "$run" ]; then printf '; check not done: unreadable'; return 0; fi
    if [ "$concl" = success ]; then
        printf '; %s green at %s%s' "$label" "${run_sha:0:12}" "$holds"
        return 0
    fi
    if ! log="$(cd "$root" && bounded 10 "$GH_READ_BIN" run view "$run" --log-failed)" || [ -z "$log" ]; then
        printf '; %s%s %s at %s%s, its failed log is unreadable' "$warn" "$label" "$concl" "${run_sha:0:12}" "$holds"
        return 0
    fi
    log="$(printf '%s\n' "$log" | sed -nE 's/.*\[FAIL\] ([^ ]+).*/\1/p' | sed 's|.*/||')"
    while IFS= read -r s; do
        ! grep -qxF -- "$s" <<<"$log" || red+=" $s"
    done <<<"$suites"
    if [ -n "$red" ]; then printf '; %sred in %s at %s%s:%s' "$warn" "$label" "${run_sha:0:12}" "$holds" "$red"
    else printf '; %s%s %s at %s%s, none of these suites has a [FAIL] line in its log' "$warn" "$label" "$concl" "${run_sha:0:12}" "$holds"; fi
}

blast_line() {
    local out callers suites done_n unknown map_sha n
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
print(len(known), len(files - known), (g.get("built_at_commit") or "unknown")[:12])
print("\n".join(sorted(c for c in callers - files if c and not c.endswith(".md"))))
' "$primary/graphify-out/graph.json")"; then
        printf 'Blast radius: check not done: unreadable'
        return 0
    fi
    read -r done_n unknown map_sha <<<"${out%%$'\n'*}"
    if [ "$done_n" -eq 0 ]; then
        if [ "$unknown" -gt 0 ]; then printf 'Blast radius: %s changed code files not in the map at %s, so no caller is listed' "$unknown" "$map_sha"
        else printf 'Blast radius: no code file changed'; fi
        return 0
    fi
    callers=""
    [ "$out" = "${out#*$'\n'}" ] || callers="${out#*$'\n'}"
    n="$(printf '%s' "$callers" | grep -c .)"
    suites="$(printf '%s\n' "$callers" | sed 's|.*/||' | grep -E '^test-|\.test\.' | sort -u)"
    printf 'Blast radius: %s callers of %s changed files, map at %s' "$n" "$done_n" "$map_sha"
    [ "$n" -eq 0 ] || printf ' (%s)' "$(printf '%s\n' "$callers" | head -n 6 | paste -sd ' ' -)"
    [ "$unknown" -eq 0 ] || printf '; %s changed files not in the map' "$unknown"
    [ -n "$suites" ] || { printf '; no suite among the callers'; return 0; }
    main_ci "$suites"
}

caller_line() {
    local ticket said gate="$primary/scripts/jira/dist/commands/runs-gate.js" t state comments
    comments="$(cat "$work/comments")"
    if ! ticket="$(jira get "$key" --no-comments)"; then
        printf 'Caller: check not done: unreadable'
        return 0
    fi
    if ! printf '%s\n' "$ticket" | grep -iE '^[[:space:]]*(([-*]|[0-9]+\.)[[:space:]]+)?Runs:[[:space:]]*[^[:space:]]' | grep -qivE 'Runs:[[:space:]]*(no|none|nothing|n/a)[[:space:].]*$'; then
        printf 'Caller: the ticket has no "Runs:" line, so it claims no caller'
    elif [ ! -f "$gate" ]; then
        printf 'Caller: check not done: not built here'
    elif ! said="$(DC_T="$ticket" DC_C="$comments" DC_K="$key" bounded 8 node --input-type=module -e \
            'const { runsVerdict } = await import(process.argv[1]); const e = process.env; console.log(runsVerdict(e.DC_K, e.DC_T, [e.DC_C]).refuse ? "missing" : "there");' "$gate")"; then
        printf 'Caller: check not done: failed'
    elif [ "$said" = there ]; then
        printf 'Caller: the "Runs:" line is answered ("Called by:" and "Real run:")'
    else
        printf 'Caller: WARN the ticket says it runs and lacks "Called by:" or "Real run:"'
    fi
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        if ! command -v systemctl >/dev/null 2>&1; then printf '; %s check not done: no tool' "$t"; continue; fi
        state="$(bounded 5 systemctl --user is-enabled "$t")"
        case "$state" in
            enabled*) printf '; %s is enabled' "$t" ;;
            '') printf '; %s check not done: unreadable' "$t" ;;
            *) printf '; WARN %s is not enabled on this machine' "$t" ;;
        esac
    done <<<"$(printf '%s\n' "$ticket" "$comments" | grep -iE '(Runs|Called by|Real run):' | grep -oE '[A-Za-z0-9_@][A-Za-z0-9_@.-]*\.timer\b' | sort -u)"
}

if [ -n "${DONE_CHECK_WORK:-}" ]; then
    work="$DONE_CHECK_WORK"
    meta="$(cd "$root" && bounded 8 "$GH_READ_BIN" pr view "$pr" --json mergeCommit,files --jq '.mergeCommit.oid, .files[].path')"
    sha="${meta%%$'\n'*}"
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || exit 3
    files="${meta#*$'\n'}"
    printf '%s' "${sha:0:12}" > "$work/sha"
    git -C "$root" cat-file -e "$sha^{commit}" || bounded 8 git -C "$root" fetch -q origin main
    put() { mv "$work/part" "$work/$1"; }
    run_line > "$work/part" && put 1
    chart_line > "$work/part" && put 2
    blast_line > "$work/part" && put 3
    caller_line > "$work/part" && put 4
    exit 0
fi

if [ -z "${_TIMEOUT_BIN:-}" ]; then echo "check not done: no tool"; exit 0; fi
if ! work="$(himmel_tmp_mkdir done-check)"; then echo "check not done: no tool"; exit 0; fi
trap 'rm -rf "$work"' EXIT
if ! jira comments "$key" > "$work/comments"; then echo "check not done: unreadable, nothing posted on $key"; exit 0; fi
if grep -qF "$head_line, merge " "$work/comments"; then echo "done-check: PR #$pr is already on $key"; exit 0; fi

rc=0
DONE_CHECK_WORK="$work" "$_TIMEOUT_BIN" -k 2 "${DONE_CHECK_LIMIT:-38}" bash "${BASH_SOURCE[0]}" "$key" "$pr" || rc=$?
case "$rc" in
    124|137) why='time' ;;
    3) why='unreadable' ;;
    *) why='failed' ;;
esac
if [ -f "$work/sha" ]; then
    body="$head_line, merge $(cat "$work/sha")"
    n=0
    for name in "Run proof" "Chart" "Blast radius" "Caller"; do
        n=$((n + 1))
        if [ -f "$work/$n" ]; then line="$(cat "$work/$n")"; else line="$name: check not done: $why"; fi
        body+=$'\n'"$n. $line"
    done
    body+=$'\n'"Row: not written, this check writes none yet"
else
    body="$head_line"$'\n'"check not done: $why"
fi
printf '%s\n' "$body"
[ "$dry" -eq 0 ] || exit 0
jira comment "$key" "$body" >/dev/null || echo "check not done: the comment was not posted on $key"
exit 0

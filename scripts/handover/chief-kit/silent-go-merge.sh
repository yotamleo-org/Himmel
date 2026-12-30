#!/usr/bin/env bash
# silent-go-merge.sh — merge a GO'd PR whose worker went silent.
#
#   silent-go-merge.sh --doc <chief doc> --workers-from <manifest> --state <file> | --go-scan [--dry-run [--pr <n>]] --state <file>
#
# Only the worker merges (merge-on-green.sh); the chief only writes the GO file.
# A worker that goes silent after its READY leaves a GO'd PR unmerged. For each
# manifest worker this checks the following, in order, and stops at the first
# that fails:
#   - the newest marker bullet is `READY <pr> <head40> GREEN`, or the last bullet
#     is a hand-off (it names its brief: `RESUME written: <…-RESUME.md>`), or the
#     worker parked at PR-open (`LIVE — PR-OPEN-PARKED pr=N head=SHA`, optionally
#     followed by a matching WRAPPED park marker and no intervening status),
#     with no newer status; the READY or park marker gives pr and head;
#   - the GO file <GO root>/.locks/go/<pr>.<head> exists and carries head=<head>;
#   - neither the worker doc nor the GO file has been written for
#     CHIEF_WAIT_WORKER_SILENT_MIN minutes (default 45), or CHIEF_WAIT_PARKED_SILENT_MIN
#     minutes (default 1, 0 allowed) only for an explicitly parked worker whose
#     matching process has exited and whose queue lock is no longer held;
#   - no process carries the doc's stem in its argv, unless the worker handed off.
#     A parked worker with a live process or held queue lock is never merged.
#     Alive and only quiet: one alert, no merge.
# Then ready-check.sh <pr> <head> must PASS, and either print `TRUST-PATH: no` or,
# with `TRUST-PATH: yes`, find a trust-reviewed= line in the GO file.
# If all of that holds, it runs, from the root of the himmel checkout this helper
# lives in (the cwd must be that root, else it holds as not-checkout-root), the bare
# relative form the merge allow rule matches (any other spelling is classifier-denied):
#   bash scripts/handover/merge-on-green.sh <pr> [--jira-transition] --worker-doc <doc> --go <GO file>
# --jira-transition is added only when the worker doc says `completes-ticket: yes`
# above its Results, and no line there says no. merge-on-green.sh and the GO
# verification it runs stay the authority; this only decides when to ask.
#
# Every merge, failed merge or refusal sends one operator alert through the
# waiter's page sender (CHIEF_WAIT_PAGE_CMD, else merge-block-alert's bridge
# send) and appends one bullet to --doc. It also prints the same line on stdout:
#   SILENT-WORKER-MERGE <label> pr=<n> head=<sha> silent=<m>m
#   SILENT-WORKER-MERGE-FAILED <label> pr=<n> head=<sha> rc=<rc>
#   SILENT-WORKER-HELD <label> pr=<n> head=<sha> reason=<alive|ready-check|trust-path|not-checkout-root>
# Each happens once per (worker, pr, head, outcome). --state keeps the keys, so a
# re-arm neither re-merges nor re-alerts. A held worker that later dies still merges.
#
# Exit 0 when it printed a line; 1 when there was nothing new; 2 on a usage error or a failed scan read.
# Seams (tests): CHIEF_SILENT_GO_READY_CHECK (replaces ready-check.sh),
# CHIEF_SILENT_GO_PS (prints `<pid> <args>` lines instead of ps),
# CHIEF_SILENT_GO_QUEUE_LOCK (replaces queue-lock.sh), CHIEF_SILENT_GO_CLOCK and CP_STATE_DIR (fixture only).
# CHIEF_SILENT_GO_TIMEOUT bounds the merge (seconds, default 1500). On expiry the
# merge's process group and descendants are killed and it is reported as rc=124.
#
# PLATFORM GUARD: the chief kit is Linux-only. bash 3.2-safe.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HERE_REAL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../../.." && pwd)"

usage() {
    echo "usage: silent-go-merge.sh --doc <chief doc> --workers-from <manifest> --state <file> | --go-scan [--dry-run [--pr <n>]] --state <file>" >&2
    exit 2
}

doc="" from="" state="" scan=0 dry=0 only_pr=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --doc) doc="${2:-}"; shift 2 || break ;;
        --workers-from) from="${2:-}"; shift 2 || break ;;
        --state) state="${2:-}"; shift 2 || break ;;
        --go-scan) scan=1; shift ;;
        --dry-run) dry=1; shift ;;
        --pr) only_pr="${2:-}"; case "$only_pr" in ''|*[!0-9]*) usage ;; esac; shift 2 ;;
        *) usage ;;
    esac
done
if [ "$scan" -eq 1 ]; then
    [ -n "$state" ] && [ -z "$doc$from" ] || usage
    [ -z "$only_pr" ] || [ "$dry" -eq 1 ] || usage
else
    [ "$dry" -eq 0 ] && [ -z "$only_pr" ] || usage
    [ -n "$doc" ] && [ -n "$from" ] && [ -n "$state" ] || usage
    [ -f "$from" ] || exit 1
fi

# shellcheck source=../../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh" || exit 2
# shellcheck source=../../lib/go-gate.sh
. "$REPO/scripts/lib/go-gate.sh" || exit 2
# shellcheck source=../../lib/portable-timeout.sh
. "$REPO/scripts/lib/portable-timeout.sh" || exit 2
# shellcheck source=../../lib/portable-time.sh
. "$REPO/scripts/lib/portable-time.sh" || exit 2
# shellcheck source=../../lib/git-clean.sh
. "$REPO/scripts/lib/git-clean.sh" || exit 2
git_env_scrub

merge_tmo="${CHIEF_SILENT_GO_TIMEOUT:-1500}"
case "$merge_tmo" in ''|*[!0-9]*) merge_tmo=1500 ;; esac

page() {
    if [ -n "${CHIEF_WAIT_PAGE_CMD:-}" ]; then
        timeout -k 2 45 "$CHIEF_WAIT_PAGE_CMD" "$1" </dev/null >/dev/null 2>&1 9>&-
    else
        # shellcheck disable=SC2016  # $1/$2 expand in the child bash
        send_sh='. "$1" && chat="$(_mba_operator_chat)" && [ -n "$chat" ] && _mba_send "$chat" "$2" silent-go-merge'
        timeout -k 2 45 bash -c "$send_sh" _ "$REPO/scripts/lib/merge-block-alert.sh" "$1" </dev/null >/dev/null 2>&1 9>&-
    fi
}
descendants() {
    ps -A -o pid=,ppid= 2>/dev/null | awk -v root="$1" '{ kid[$2] = kid[$2] " " $1 }
        END { q = kid[root]; while (q != "") { n = split(q, a, " "); q = ""; for (i = 1; i <= n; i++) { print a[i]; q = q kid[a[i]] } } }'
}
press() {
    local out="$1" end mpid kids k
    shift
    set -m
    bash scripts/handover/merge-on-green.sh "$@" </dev/null >"$out" 2>&1 9>&- &
    mpid=$!
    set +m
    end=$(( $(date +%s) + merge_tmo ))
    while kill -0 "$mpid" 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 1; done
    if ! kill -0 "$mpid" 2>/dev/null; then wait "$mpid"; return $?; fi
    kids="$(descendants "$mpid")"
    kill -TERM -- "-$mpid" 2>/dev/null
    for k in $kids; do kill -TERM "$k" 2>/dev/null; done
    end=$(( $(date +%s) + 5 ))
    while kill -0 "$mpid" 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do sleep 1; done
    kill -KILL -- "-$mpid" 2>/dev/null
    for k in $kids; do kill -KILL "$k" 2>/dev/null; done
    wait "$mpid" 2>/dev/null
    return 124
}

now_s() {
    if [ -n "${CHIEF_SILENT_GO_CLOCK:-}" ]; then cat "$CHIEF_SILENT_GO_CLOCK"; else date +%s; fi # read-sink-ok: fixture clock; go_scan unsets it without HIMMEL_TEST_FIXTURE=1
}
say() { printf '%s\n' "$1"; printed=1; }
row() { [ "$dry" -eq 1 ] || printf '%s %s\n' "$(now_s)" "$*" >> "$state"; }
log_awk() { cat "$state" 2>/dev/null | awk "$@"; }
hist() {
    local resigned=0 mark="$state.signed.$1.$2"
    [ -e "$mark" ] && [ "${GOROOT:-}/.locks/go/$1.$2" -nt "$mark" ] && resigned=1
    log_awk -v pr="$1" -v head="$2" -v resigned="$resigned" '$3 == pr && $4 == head {
            if ($2 == "end") { open = 0; le = $1; lrc = $5; if ($5 == "17" && resigned) { } else if ($5 == "crashed" || $5 ~ /^(0|15|17|18|27|29|124)$/) r = 1; else if ($5 != "28" && $5 != "31") n++ }
            if ($2 == "start") { open = 1; ls = $1 }
            if ($2 == "tried") lt = $1
        }
        END { print (r || open || n >= 3) ? 1 : 0, le + 0, (lrc == "" ? "-" : lrc), ls + 0, lt + 0 }'
}
hold_q() {
    log_awk -v pr="$1" -v head="$2" -v q="$3" '$3 == pr && $4 == head {
            if ($2 == "clear") { since = ""; why = ""; split("", told) }
            if ($2 == "hold") { if (since == "") since = $1; why = $5 }
            if ($2 == "told") told[$5] = 1
        }
        END { print (since == "" ? "-" : since), (why == "" ? "-" : why), (q in told) ? 1 : 0 }'
}
census() {
    T3_SEND_PROJECT="$REPO" timeout -k 5 60 bash "$REPO/scripts/t3/thread-list.sh" --census --also "$1" </dev/null 2>/dev/null 9>&-
}
chief_entries() {
    jq -r --arg n "$LNWO" "[(.chiefs // {}) | .[] | select(((.nwo // \"\") | ascii_downcase) == \$n and .mode == \"t3\")] | $1" "$REG" 2>/dev/null
}
live_chief() {
    local t="" d="" st
    CHIEF_THREAD="" CHIEF_DOC=""
    [ -n "$LNWO" ] || return 1
    IFS=$'\t' read -r t d <<< "$(chief_entries 'sort_by(.registered_epoch // 0) | last // empty | [.threadId // "", .doc // ""] | @tsv')"
    [ -n "$t" ] && [ -n "$d" ] && [ -f "$d" ] && [ -r "$d" ] || return 1
    st="$(census "$t" | jq -r --arg t "$t" '(.threads | map(select(.threadId == $t)) | .[0].state) // "missing"' 2>/dev/null)"  # swallow-ok: an empty answer reads as no live chief
    case "$st" in ''|missing|settled) return 1 ;; esac
    awk '/^## / { s = ($0 ~ /^## (Results|Chief Rulings|Console Rulings)([^A-Za-z0-9_]|$)/) }
        s && /^- [0-9]?[0-9]:[0-9][0-9] (\*\*)?WRAPPED —/ { f = 1 }
        END { exit f }' "$d" || return 1
    CHIEF_THREAD="$t" CHIEF_DOC="$d"
}
send() {
    if live_chief && printf '%s\n' "$1" | timeout -k 2 45 bash "$REPO/scripts/t3/t3-send.sh" "$CHIEF_THREAD" - >/dev/null 2>&1 9>&-; then
        return 0
    fi
    page "$1"
}
send_owed() {
    local pr head why text
    while IFS=' ' read -r pr head why text <&4; do
        send "$text" && row told "$pr" "$head" "$why"
    done 4< <(log_awk '$2 == "owed" { k = $3 " " $4 " " $5; t = $0; sub(/^[^ ]+ [^ ]+ /, "", t); if (!(k in o)) order[++n] = k; o[k] = t }
        $2 == "told" { d[$3 " " $4 " " $5] = 1 }
        END { for (i = 1; i <= n; i++) if (!(order[i] in d)) print o[order[i]] }')
}
hold() {
    local pr="$1" head="$2" class="$3" why="$4" detail="${5:-}" since last told now line
    line="HELD pr=$pr head=$head class=$class reason=$why"
    [ "$pr" = - ] || say "$line"
    [ "$dry" -eq 0 ] || return 0
    read -r since last told <<< "$(hold_q "$pr" "$head" "$why")"
    now="$(now_s)"
    [ "$last" = "$why" ] || row hold "$pr" "$head" "$why"
    [ "$since" != - ] || since="$now"
    if [ $((now - since)) -ge 900 ] && [ "$told" != 1 ]; then
        send "$line: held $(( (now - since) / 60 ))m by the merge timer${detail:+ ($detail)}" && row told "$pr" "$head" "$why"
    fi
}
unhold() {
    local since rest
    read -r since rest <<< "$(hold_q "$1" "$2" -)"
    [ "$since" = - ] || row clear "$1" "$2"
}
OWNERS_PY='
import json, os, sqlite3, sys, urllib.parse
db, pr, nwo, branch, repo = sys.argv[1:6]
con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
con.execute("PRAGMA query_only=ON")
want = os.path.realpath(repo)
mine = set()
for pid, root in con.execute("SELECT project_id, workspace_root FROM projection_projects WHERE deleted_at IS NULL"):
    real = os.path.realpath(os.path.expanduser(root))
    if want == real or want.startswith(real.rstrip(os.sep) + os.sep):
        mine.add(pid)
for tid, proj, payload in con.execute("SELECT thread_id, project_id, payload_json FROM orchestration_v2_projection_threads WHERE deleted_at IS NULL AND archived_at IS NULL"):
    p = json.loads(payload or "{}")
    if proj in mine and p.get("branch") == branch:
        print("b", tid)
    elif any(str(l.get("number")) == pr and str(l.get("repository") or "").lower() == nwo for l in p.get("pullRequests") or []):
        print("l", tid)
'
owners_idle() {
    local pr="$1" branch="$2" skip found kind tid ids="" head_owner=0 verdict
    skip="$(chief_entries '.[] | .threadId // empty')" || { echo worker-unknown; return; }
    found="$(python3 -I -c "$OWNERS_PY" "${T3_USERDATA:-$HOME/.t3/userdata}/statev2.sqlite" "$pr" "$LNWO" "$branch" "$REPO" </dev/null 2>/dev/null)" || { echo worker-unknown; return; }  # swallow-ok: a failed read holds as worker-unknown
    while read -r kind tid; do
        [ -n "$tid" ] || continue
        ! grep -qxF -- "$tid" <<< "$skip" || continue
        [ "$kind" != b ] || head_owner=1
        ids="${ids:+$ids,}$tid"
    done <<< "$found"
    [ "$head_owner" -eq 1 ] || { echo worker-unknown; return; }
    verdict="$(census "$ids" | jq -r --arg ids "$ids" '
        (.threads | map({key: .threadId, value: .}) | from_entries) as $m
        | [$ids | split(",")[] | $m[.]
           | if . == null then "unknown"
             elif .state == "settled" then "idle"
             elif .state == "waiting" and .waitingOn == "reply"
                 and all((.pendingBackgroundTasks // [])[]; (.taskId // "") | startswith("pull-request-watch:")) then "idle"
             else "busy" end]
        | if any(. == "unknown") then "worker-unknown" elif any(. == "busy") then "worker-busy" else "idle" end' 2>/dev/null)"
    echo "${verdict:-worker-unknown}"
}
gate() {
    local pr="$1" class="$2" branch="$3" draft="$4" rc=0 out
    WHY="" DETAIL=""
    out="$(go_stop_file merge "$class" "pr-$pr")" || rc=$?
    case "$rc:$out" in
        1:*) ;;
        0:/*/off.*) WHY="${out##*/}"; return ;;
        *) WHY=stop-unreadable DETAIL="$out"; return ;;
    esac
    [ "$draft" != true ] || { WHY=draft; return; }
    live_chief || { WHY=no-chief; return; }
    rc=0
    out="$(GH="$GH_BIN" go_pr_hold "$NWO" "$pr" "$REPO" "$CHIEF_DOC" </dev/null 9>&-)" || rc=$?
    [ "$rc" -eq 1 ] || { WHY=pr-hold DETAIL="$out"; return; }
    WHY="$(owners_idle "$pr" "$branch")"
    [ "$WHY" != idle ] || WHY=""
}
merge_press() {
    local pr="$1" head="$2" class="$3" contract="$4" out rc line leaks=0 retired rest jt="" mark again="" key=retired
    out="$(mktemp "${state}.press.XXXXXX")" || return
    row start "$pr" "$head" || { rm -f "$out"; return; }
    pressed=1
    [ "$contract" != yes ] || jt=--jira-transition
    mark="$state.signed.$pr.$head"
    touch -r "$GOROOT/.locks/go/$pr.$head" "$mark.now"
    MERGE_ON_GREEN_FULL_OUTPUT=1 HIMMEL_CONSOLE_DOC="$CHIEF_DOC" \
        press "$out" "$pr" ${jt:+"$jt"} --go "$GOROOT/.locks/go/$pr.$head"
    rc=$?
    if [ "$rc" -eq 17 ]; then
        mv -f "$mark.now" "$mark"
        again=" until a new GO is signed"
        key="retired-$(now_s)"
    else
        rm -f "$mark.now"
    fi
    row end "$pr" "$head" "$rc"
    [ "$rc" -eq 28 ] || [ "$rc" -eq 31 ] || unhold "$pr" "$head"
    case "$rc" in
        0)
            say "MERGED pr=$pr head=$head class=$class"
            bash "$HERE/append-results.sh" "$CHIEF_DOC" "MERGE-RUNNER MERGED pr=$pr head=$head class=$class" </dev/null >/dev/null 2>&1 \
                || echo "silent-go-merge: the chief doc line for PR $pr was not written" >&2
            [ "$contract" != no ] \
                || row owed "$pr" "$head" contract-no "merge timer: PR #$pr merged with contract=no, so the ticket is not complete: dispatch its next slice" ;;
        29)
            say "MERGED pr=$pr head=$head class=$class rc=29, owed lines not all recorded"
            bash "$HERE/append-results.sh" "$CHIEF_DOC" "MERGE-RUNNER MERGED pr=$pr head=$head class=$class rc=29, owed lines not all recorded" </dev/null >/dev/null 2>&1 \
                || echo "silent-go-merge: the chief doc line for PR $pr was not written" >&2
            [ "$contract" != no ] \
                || row owed "$pr" "$head" contract-no "merge timer: PR #$pr merged with contract=no, so the ticket is not complete: dispatch its next slice"
            row owed "$pr" "$head" owed-missing "merge timer: PR #$pr merged, but owed lines are missing from the owe spool or could not be checked (merge-on-green rc=29) and the timer does not press it again: on this station, with the same state dir, run: cd \"$REPO\" && bash scripts/handover/merge-on-green.sh $pr${jt:+ $jt} --go \"$GOROOT/.locks/go/$pr.$head\"" ;;
        28|31)
            hold "$pr" "$head" "$class" not-pressed ;;
        *)
            say "MERGE-FAILED pr=$pr head=$head class=$class rc=$rc"
            read -r retired rest <<< "$(hist "$pr" "$head")"
            [ "$retired" != 1 ] \
                || row owed "$pr" "$head" "$key" "merge timer: the press of PR #$pr at $head ended rc=$rc; the timer does not press this head again$again" ;;
    esac
    while IFS= read -r line <&4; do
        case "$line" in
            "merge-on-green: LEAK "*) leaks=$((leaks + 1)); row owed "$pr" "$head" "leak-$leaks" "$line" ;;
            "MAIN-RED advisory:"*) row owed "$pr" "$head" main-red "$line" ;;
        esac
    done 4< "$out"
    rm -f "$out"
    send_owed
}
scan_pr() {
    local pr="$1" head="$2" branch="$3" draft="$4" mstate="$5" has_go="$6"
    local rc=0 contract class retired le lrc ls lt now scope out
    if [ "$has_go" != 1 ]; then hold "$pr" "$head" - go-stale; return; fi
    read -r retired le lrc ls lt <<< "$(hist "$pr" "$head")"
    if [ "$retired" = 1 ]; then
        [ "$dry" -eq 0 ] || hold "$pr" "$head" - retired
        return
    fi
    contract="$(go_gate_contract "$pr" "$head" "$GOROOT" "$NWO")" || { hold "$pr" "$head" - go-signature; return; }
    [ "$contract" != legacy ] || { hold "$pr" "$head" - no-contract; return; }
    class="$(GH="$GH_BIN" pr_class "$NWO" "$pr" "$head" "$DBRANCH" "$REPO" </dev/null 2>/dev/null 9>&-)" || rc=$?  # swallow-ok: rc is checked, a refusal holds as class-unknown
    [ "$rc" -eq 0 ] && [ -n "$class" ] || { hold "$pr" "$head" - class-unknown; return; }
    if [[ " $MERGE_CLASSES " != *" $class "* ]]; then
        if [ "$dry" -eq 1 ]; then say "SKIPPED pr=$pr head=$head class=$class reason=class-$class"; else unhold "$pr" "$head"; fi
        return
    fi
    now="$(now_s)"
    if [ "$lrc" != - ] && [ "$lrc" != 28 ] && [ "$lrc" != 31 ] && [ $((now - le)) -lt 600 ]; then
        [ "$dry" -eq 0 ] || hold "$pr" "$head" "$class" retry-wait
        return
    fi
    gate "$pr" "$class" "$branch" "$draft"
    if [ -z "$WHY" ]; then
        case "$mstate" in CLEAN|UNSTABLE) ;; *) WHY="merge-state-$mstate" ;; esac
    fi
    [ -z "$WHY" ] || { hold "$pr" "$head" "$class" "$WHY" "$DETAIL"; return; }
    if [ "$lt" -ne 0 ] && [ $((now - lt)) -lt 600 ]; then hold "$pr" "$head" "$class" ready-check; return; fi
    if ! timeout -k 5 150 bash "${CHIEF_SILENT_GO_READY_CHECK:-$HERE/ready-check.sh}" --observe "$pr" "$head" </dev/null >/dev/null 2>&1 9>&-; then
        row tried "$pr" "$head" ready-check
        hold "$pr" "$head" "$class" ready-check
        return
    fi
    gate "$pr" "$class" "$branch" "$draft"
    if [ -z "$WHY" ]; then
        rc=0
        scope="$(go_verdict_scope "$REPO")" && out="$(go_judge_pending "$GOROOT/$scope" "$pr" "$head" "$(now_s)")" || rc=$?
        [ "$rc" -eq 0 ] && [ -z "$out" ] || WHY=judge-pending DETAIL="${out:-}"
    fi
    [ -z "$WHY" ] || { hold "$pr" "$head" "$class" "$WHY" "$DETAIL"; return; }
    if [ "$dry" -eq 1 ]; then say "WOULD-MERGE pr=$pr head=$head class=$class"; return; fi
    [ "$lrc" = 28 ] || [ "$lrc" = 31 ] || unhold "$pr" "$head"
    [ $(( $(now_s) - T0 )) -lt 600 ] || return
    merge_press "$pr" "$head" "$class" "$contract"
}
go_scan() {
    local meta why="" list="" rows pr head branch draft mstate has_go f ls rest cands=""
    cd "$REPO" || exit 2
    # shellcheck source=../../lib/flock.sh
    . "$REPO/scripts/lib/flock.sh" || exit 2
    GH_BIN="$REPO/scripts/lib/gh-read.sh"
    [ -f "$GH_BIN" ] || GH_BIN=gh
    [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || unset JIRA_CMD CHIEF_SILENT_GO_CLOCK CP_STATE_DIR
    REG="${CP_STATE_DIR:-$HOME/.himmel/state/cp}/chief-target.json"
    printed=0 pressed=0 T0="$(now_s)"
    if [ "$dry" -eq 0 ]; then
        mkdir -p "$(dirname "$state")" && exec 9>>"$state.lock" || exit 2
        himmel_flock -n 9 || exit 1
        : >> "$state" || exit 2
    fi
    { [ ! -e "$state" ] && [ ! -L "$state" ]; } || { [ -f "$state" ] && [ -r "$state" ]; } || exit 2
    NWO="" DBRANCH=""
    meta="$(timeout -k 5 60 "$GH_BIN" repo view --json nameWithOwner,defaultBranchRef --jq '.nameWithOwner + " " + (.defaultBranchRef.name // "")' </dev/null 2>/dev/null 9>&-)" || meta=""  # swallow-ok: an empty answer fails the pass as repo-name
    read -r NWO DBRANCH <<< "$meta"
    case "$NWO" in */*) [ -n "$DBRANCH" ] || why="repo-name" ;; *) NWO="" why="repo-name" ;; esac
    LNWO="$(printf '%s' "$NWO" | tr '[:upper:]' '[:lower:]')"
    GOROOT="$(go_resolve_root "$REPO" 2>/dev/null)" || GOROOT=""  # swallow-ok: an empty root fails the pass as go-root
    if [ -z "$GOROOT" ] || { [ -d "$GOROOT/.locks/go" ] && ! { [ -r "$GOROOT/.locks/go" ] && [ -x "$GOROOT/.locks/go" ]; }; }; then why="go-root"; fi
    if [ "$dry" -eq 0 ]; then
        while read -r pr head <&5; do
            row owed "$pr" "$head" crashed "merge timer: the press of PR #$pr at $head left no result (the pass died); the timer does not press this head again"
            row end "$pr" "$head" crashed
        done 5< <(log_awk '$2 == "start" { o[$3 " " $4] = 1 } $2 == "end" { delete o[$3 " " $4] } END { for (k in o) print k }')
        send_owed
    fi
    if [ -z "$why" ]; then
        list="$(timeout -k 5 120 "$GH_BIN" pr list -R "$NWO" --state open --limit 500 --json number,headRefOid,headRefName,isDraft,mergeStateStatus \
            --jq '.[] | [.number, .headRefOid, .headRefName, (.isDraft | tostring), .mergeStateStatus] | @tsv' </dev/null 2>/dev/null 9>&-)" || why="pr-list"
        rows="$(printf '%s' "$list" | grep -c '')"
        [ "$rows" -lt 500 ] || why="pr-list"
    fi
    if [ -n "$why" ]; then
        echo "silent-go-merge: the pass failed: $why" >&2
        hold - - - "$why"
        exit 2
    fi
    unhold - -
    while IFS=$'\t' read -r pr head branch draft mstate <&5; do
        [ -n "$pr" ] || continue
        [ -z "$only_pr" ] || [ "$pr" = "$only_pr" ] || continue
        has_go=0
        if [ -e "$GOROOT/.locks/go/$pr.$head" ]; then
            has_go=1
        else
            rest=0
            for f in "$GOROOT/.locks/go/$pr".*; do [[ ${f##*/} =~ ^[0-9]+\.[0-9a-f]{40}$ ]] && rest=1; done
            [ "$rest" -eq 1 ] || continue
        fi
        read -r rest rest rest ls rest <<< "$(hist "$pr" "$head")"
        cands="$cands$ls"$'\t'"$pr"$'\t'"$head"$'\t'"$branch"$'\t'"$draft"$'\t'"$mstate"$'\t'"$has_go"$'\n'
    done 5<<< "$list"
    if [ "$dry" -eq 0 ]; then
        while read -r pr head <&5; do
            printf '%s' "$cands" | awk -F'\t' -v pr="$pr" -v head="$head" '$2 == pr && $3 == head { f = 1 } END { exit !f }' \
                || row clear "$pr" "$head"
        done 5< <(log_awk '$2 == "hold" && $3 != "-" { h[$3 " " $4] = 1 } $2 == "clear" { delete h[$3 " " $4] } END { for (k in h) print k }')
    fi
    while IFS=$'\t' read -r ls pr head branch draft mstate has_go <&5; do
        [ -n "$pr" ] || continue
        [ $(( $(now_s) - T0 )) -lt 600 ] || break
        scan_pr "$pr" "$head" "$branch" "$draft" "$mstate" "$has_go"
        [ "$pressed" -eq 0 ] || break
    done 5< <(printf '%s' "$cands" | sort -s -n -k1,1)
    [ "$printed" -eq 1 ]
}

if [ "$scan" -eq 1 ]; then
    go_scan
    exit $?
fi

go_root="$(go_resolve_root "$REPO" 2>/dev/null)" || exit 1  # swallow-ok: rc is checked, no root merges nothing

bound_min="${CHIEF_WAIT_WORKER_SILENT_MIN:-45}"
case "$bound_min" in ''|*[!0-9]*|???????*) bound_min=45 ;; *) bound_min=$((10#$bound_min)) ;; esac
parked_bound_min="${CHIEF_WAIT_PARKED_SILENT_MIN:-1}"
case "$parked_bound_min" in ''|*[!0-9]*|???????*) parked_bound_min=1 ;; *) parked_bound_min=$((10#$parked_bound_min)) ;; esac

alert() {
    page "$1"
    bash "$HERE/append-results.sh" "$doc" "$1" >/dev/null 2>&1 || true  # swallow-ok: the page and stdout line still carry it
    printf '%s\n' "$1"
}
once() {
    grep -qxF -- "$1" "$state" 2>/dev/null && return 1  # swallow-ok: no state file yet reads as unseen
    printf '%s\n' "$1" >> "$state"
}
mtime() { portable_mtime "$1"; }
alive() {
    local stem="${1##*/}" table
    stem="${stem%.md}"; stem="${stem%-RESUME}"
    if [ -n "${CHIEF_SILENT_GO_PS:-}" ]; then
        table="$(bash "$CHIEF_SILENT_GO_PS")" || return 0
    else
        table="$(ps -ww -eo pid=,args=)" || return 0
    fi
    [ -n "$table" ] || return 0
    printf '%s\n' "$table" | awk -v me="$$" -v s="$stem" '$1 != me && index($0, s) { f = 1 } END { exit !f }'
}
lock_held() {
    local ql="${CHIEF_SILENT_GO_QUEUE_LOCK:-}" out rc=0
    local stale_dead_re='^status: STALE-DEAD \(age [0-9]+s >= ttl [0-9]+s; owner pid gone, no live claude session names this doc\)$'
    if [ -z "$ql" ]; then
        ql="$REPO/scripts/handover/queue-lock.sh"
        [ -f "$ql" ] || ql="$HERE_REAL/../queue-lock.sh"
    fi
    [ -f "$ql" ] || return 0
    out="$(timeout -k 2 15 bash "$ql" status "$1" </dev/null 2>&1)" || rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = free ]; then return 1; fi
    if [ "$rc" -eq 12 ] && [[ ${out##*$'\n'} =~ $stale_dead_re ]]; then return 1; fi
    return 0
}

workers="$(jq -r '(.workers // [])[]? | [.label, .doc] | @tsv' "$from" 2>/dev/null)" || exit 1  # swallow-ok: rc is checked, an unreadable manifest merges nothing
acted=0
now="$(date +%s)"
while IFS=$'\t' read -r label wdoc; do
    [ -n "$label" ] && [ -f "$wdoc" ] || continue
    worker_text="$(cat "$wdoc")" || continue
    park_status="$(printf '%s\n' "$worker_text" | grep -E '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?(LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-[A-Z]+|RESUMED|MERGED)([^A-Za-z0-9_]|$)' | tail -n 2)"
    marker="$(printf '%s\n' "$park_status" | tail -n 1)"
    last="$(printf '%s\n' "$worker_text" | grep -E '^- ' | tail -n 1)"
    handoff=0
    parked=0
    pr=""
    head=""
    # shellcheck disable=SC2016  # the backtick is a literal Markdown quote around the path
    printf '%s\n' "$last" | grep -qE 'RESUME written:[[:space:]]*`?[^[:space:]`"<>():,;]+-RESUME\.md' && handoff=1
    if [ "$handoff" -eq 1 ]; then
        # The waiver holds only when no stop marker is newer than the newest READY.
        ready_ln="$(printf '%s\n' "$worker_text" | grep -nE '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?READY[[:space:]]' | tail -n 1 | cut -d: -f1)"
        stop_ln="$(printf '%s\n' "$worker_text" | grep -nE '^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?(FINDING|HALTED|BLOCKED|PARKED-[A-Z]+|WRAPPED|MERGED|LIVE[[:space:]]+—[[:space:]]+PR-OPEN-PARK-PENDING)([^A-Za-z0-9_]|$)' | tail -n 1 | cut -d: -f1)"
        if [ -n "$ready_ln" ] && [ "${stop_ln:-0}" -lt "$ready_ln" ]; then
            marker="$(printf '%s\n' "$worker_text" | sed -n "${ready_ln}p")"
        else
            handoff=0
        fi
    fi
    park_latest="$(printf '%s\n' "$park_status" | tail -n 1 | sed -E 's/^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?//')"
    park_re='^(LIVE|WRAPPED)[[:space:]]+—[[:space:]]+PR-OPEN-PARKED[[:space:]]+pr=([1-9][0-9]*)[[:space:]]+head=([0-9a-f]{40})([[:space:]]|$)'
    if [[ $park_latest =~ $park_re ]]; then
        park_kind="${BASH_REMATCH[1]}"; park_pr="${BASH_REMATCH[2]}"; park_head="${BASH_REMATCH[3]}"
        park_previous="$(printf '%s\n' "$park_status" | head -n 1 | sed -E 's/^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?//')"
        if [ "$park_kind" = LIVE ] || { [[ $park_previous =~ $park_re ]] && [ "${BASH_REMATCH[1]}" = LIVE ] \
            && [ "${BASH_REMATCH[2]}" = "$park_pr" ] && [ "${BASH_REMATCH[3]}" = "$park_head" ]; }; then
            parked=1; pr="$park_pr"; head="$park_head"
        fi
    fi
    if [ -z "$pr" ]; then
        rest="$(printf '%s\n' "$marker" | sed -E 's/^- ([0-9]{1,2}:[0-9]{2} )?(\*\*)?//')"
        [[ $rest =~ ^READY[[:space:]]+#?([0-9]+)[[:space:]]+([0-9a-f]{40})[[:space:]]+GREEN([^A-Za-z0-9_]|$) ]] || continue
        pr="${BASH_REMATCH[1]}"; head="${BASH_REMATCH[2]}"
    fi
    gofile="$go_root/.locks/go/$pr.$head"
    if [ ! -f "$gofile" ] || ! grep -qxF "head=$head" "$gofile"; then continue; fi
    dm="$(mtime "$wdoc")"; gm="$(mtime "$gofile")"
    [ "$gm" -gt "$dm" ] && dm="$gm"
    silent=$(( (now - dm) / 60 ))
    min_bound="$bound_min"
    if [ "$parked_bound_min" -lt "$min_bound" ]; then min_bound="$parked_bound_min"; fi
    [ "$silent" -ge "$min_bound" ] || continue
    is_alive=0
    if alive "$wdoc"; then is_alive=1; fi
    use_parked=0
    waive_alive="$handoff"
    if [ "$parked" -eq 1 ] && [ "$is_alive" -eq 0 ] && ! lock_held "$wdoc"; then
        use_parked=1
    fi
    eff_bound="$bound_min"
    if [ "$use_parked" -eq 1 ]; then eff_bound="$parked_bound_min"; fi
    [ "$silent" -ge "$eff_bound" ] || continue
    id="SILENT-WORKER-HELD $label pr=$pr head=$head"
    if [ "$parked" -eq 1 ] && [ "$use_parked" -eq 0 ]; then
        once "$label $pr $head alive" && { alert "$id reason=alive: parked worker's process or queue lock is still live, not merged"; acted=1; }
        continue
    fi
    if [ "$waive_alive" -eq 0 ] && [ "$is_alive" -eq 1 ]; then
        once "$label $pr $head alive" && { alert "$id reason=alive: silent ${silent}m after its GO but its process is alive, not merged"; acted=1; }
        continue
    fi
    rc_out="$(timeout -k 5 150 bash "${CHIEF_SILENT_GO_READY_CHECK:-$HERE/ready-check.sh}" --observe "$pr" "$head" </dev/null 2>&1)"; rcc=$?
    if [ "$rcc" -ne 0 ]; then
        once "$label $pr $head ready-check" && { alert "$id reason=ready-check: ready-check rc=$rcc at the GO head, not merged"; acted=1; }
        continue
    fi
    trust="$(printf '%s\n' "$rc_out" | sed -n 's/^TRUST-PATH: //p' | tail -n 1)"
    if [ "$trust" != no ] && ! { [ "$trust" = yes ] && grep -qE '^trust-reviewed=.' "$gofile"; }; then
        once "$label $pr $head trust-path" && { alert "$id reason=trust-path: TRUST-PATH=${trust:-unknown} and the GO is not trust-reviewed, not merged"; acted=1; }
        continue
    fi
    top="$(git rev-parse --show-toplevel 2>/dev/null)"  # swallow-ok: outside a checkout reads as empty, which refuses
    if [ "$top" != "$(pwd -P)" ] || [ "$top" != "$(cd "$REPO" && pwd -P)" ] || [ ! -f scripts/handover/merge-on-green.sh ]; then
        once "$label $pr $head not-checkout-root" && { alert "$id reason=not-checkout-root: the waiter does not run from the root of the himmel checkout this helper lives in, not merged"; acted=1; }
        continue
    fi
    once "$label $pr $head merge" || continue
    jt=""
    comp="$(sed '/^## Results/q' "$wdoc" | grep -ioE 'completes[- ]ticket:?[*[:space:]]*:?[[:space:]]*(yes|no)' | grep -ioE '(yes|no)$')"
    printf '%s\n' "$comp" | grep -qix yes && ! printf '%s\n' "$comp" | grep -qix no && jt="--jira-transition"
    press /dev/null "$pr" ${jt:+"$jt"} --worker-doc "$wdoc" --go "$gofile"
    mrc=$?
    if [ "$mrc" -eq 28 ] || [ "$mrc" -eq 31 ]; then
        keys="$(grep -vxF -- "$label $pr $head merge" "$state")"
        printf '%s\n' "$keys" > "$state"
        continue
    fi
    if [ "$mrc" -eq 0 ]; then
        alert "SILENT-WORKER-MERGE $label pr=$pr head=$head silent=${silent}m: the worker went silent after its GO; the chief's waiter merged it through merge-on-green.sh --go"
    elif [ "$mrc" -eq 29 ]; then
        alert "SILENT-WORKER-MERGE-OWED $label pr=$pr head=$head rc=29: the pull request is merged, but its owed lines are not recorded; re-run merge-on-green.sh on this station as its message says, do not merge by hand"
    else
        alert "SILENT-WORKER-MERGE-FAILED $label pr=$pr head=$head rc=$mrc: the worker went silent after its GO; merge-on-green.sh refused or failed, merge it by hand"
    fi
    acted=1
done <<EOF
$workers
EOF
[ "$acted" -eq 1 ]

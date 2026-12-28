#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Branch-scoped /pr-check review-round state and round-4 cap.
# The first round and a start --full review the whole PR; every later one reviews the
# increment from the reviewed head R (increment_of) and its class decides the
# spend: carried, a free class (<branch>.free) or work.
# After three full rounds the only round left is ONE delta round for a work
# increment, when R raised a finding, or through the triggers below.
# A 4th full round and a second delta are refused. Every start writes
# <branch>.scope, which defer reads.
# State lives under the repository's shared git common directory, so head
# commits and merge-forwards do not reset it and linked worktrees agree.
# A third trigger - a judge NO-GO on the last reviewed head, as
# chief-kit/write-verdict.sh records it in this repo's verdict scope - buys
# one more delta round per reviewed head, even after the fix delta was used.
# Consumed records are kept in <branch>.verdicts; their repeated-class veto
# runs for every class past the cap.
# A conflict-resolving merge whose lines are not all inside conflict spans needs
# a judge GO carrying `delta-scope: merge-resolution` and `delta-from:`, bound
# like the scope records.
# Every verdict record read here (NO-GO delta, layer-decision,
# scope) must carry write-verdict.sh's mac under the GO key; a hand-written or
# edited record disqualifies its qid. Scope records also bind to this branch's
# PR/branch, and any NO-GO for the new head blocks the scope round. The key is
# readable by the same uid, so the ceiling is a same-uid forger;
# a lint-only record still rests on the judge's word.
# Once the delta round ran, one more delta round, from the head it
# reviewed, is admitted without a judge record when that head raised critic
# findings and every one is recorded fixed there. Consumed once: the .delta pair
# carries trigger postcap-fixed and a post-cap round never chains into another.
# A CI-red reviewed head (delta round spent or not) buys ONE bounded delta
# round with no judge record: the last reviewed head has a COMPLETED check-run with conclusion failure (read through
# gh api, none still running), the increment since it is at most 40 diff lines, and
# the PR has not had this unlock before (.cired). Recorded in the ledger.
# A non-empty --base-sha is verified once at intake against the
# REMOTE only (gh api: default branch name, then compare <sha>...<default> must
# be identical or ahead); no local ref names or vouches for it. Offline, no gh
# or an unreadable answer therefore refuses every --base-sha round (exit 8).
# A start at the head the last counted round ran on, below the cap, reuses that
# round; bookkeeping-only heads get their ledger row from the `evidence` verb.
# A started round counts unless a give-back rule applies. A round whose panel aborted
# before it ran is given back (`abort`). A round whose panel exited 0 or 1 is given
# back by panel-first-pass (`abort --unanswered`) when the round spent a counter step,
# a non-Claude critic that this run's panel reported failed has an `unavailable` row
# with a provider-failure reason written during the round, and no critic has an ok or
# finding row at the head. At most three rounds are given back per outage; the fourth
# counts. A same-head re-run that writes no fresh `unavailable` row counts. Panel exits
# 2, 5 and 6 settle as before.
# A start with --head first writes <branch>.start.bak, a snapshot of every round
# file before and after it. A round whose panel aborted after start reviewed
# nothing and spends nothing: `abort` restores the snapshot, so the count, the
# delta slot, the CI-red unlock and a consumed judge record all come back. A
# round a dead session left with no panel row is continued by a start at its
# head, or given back by a start at another head two hours after it began;
# `settle` keeps such a round counted and drops its snapshot.
# The snapshot also holds a random attempt id and the ledger's byte length and
# whole-prefix sha256 at the start. `abort --unanswered` gives a round back only when
# the --evidence a caller passes (each <slug>:<reason> its own panel printed) has a
# ledger row at or after that length, and the first <length> bytes still hash the
# same. Its commit point is one line in <branch>.outage, append-only:
# "<L> <fp> <attempt id> <round> <head> <head .head went back to, or none>", L and fp
# being the ledger view it decided on. The restore and the snapshot removal follow,
# each one rename; while a charged line's snapshot remains, start and settle exit 5,
# and a re-run by the starter (or after it ended) finishes it without re-deciding.
# Exit 0 prints "<round> <head .head names, or none>"; 8 refused, nothing written; 5
# an error before the charge; 9 charged but unfinished, or a round file moved after
# the charge (re-run, or cr-reset.sh moves the snapshot aside); 1 --head is not .head.
# `repair-11815 [--apply]` is the chief's one-off give-back of rounds 2 and 3 of the
# 11815 branch, which ran while codex was down. The rp_* table below was captured
# read-only on 2026-11-29: each round file's sha256 (or absent), and rp_p, the byte
# offset just past the branch's newest round-bearing ledger row, with rp_pfp, the
# sha256 of the ledger's bytes [0, rp_p). It changes state only on that state, on I1
# (the counter at one) or on I2 (I1 with .head the answered head), with no .outage and no
# snapshot; before its charge no avail, finding, round-scope, judge-go or attempt row
# of the branch may start at or after rp_p. --apply writes .round, then .head, then
# the two .outage lines; I2 with exactly those lines is "already repaired". Exit 0 done
# or a dry run; 8 refused, naming the first mismatch; 5 a lock or write error.
# defer also exits 6, writing nothing, when --defer-to or CR_DEFER_TO names the PR's own
# ticket: a key of that project in the branch name, or the first in the one open PR's title.
# defer exits 6 when automatic residual filing cannot resolve the parent from
# the open PR title (or, before round four, the branch's commit subjects) or
# cannot create a ticket; supply --defer-to to recover
# against the recorded findings without rerunning the panel. A hardening
# finding with no recorded fu_why also exits 6 until --fu-why <code> names one
# of unseen-failure|no-check|vacuous-check|no-recovery|silent-rot.
# Decisions 746, 762: a polish Suggestion/nit files no ticket. With no
# --defer-to, defer amends its row verdict=deferred, fu_class=polish with no
# deferred_to, and the marker still clears; defer makes no tracker call for it. An
# unresolvable tracker setting exits 6.
# A Suggestion keeps its ledger class: escape blocks (exit 4) and hardening takes
# the hardening road on a Jira repo.
# A finding raised Critical or Important and amended lower is routed by the
# severity it was raised with, so defer never drops it as polish (exit 4). A
# hardening finding is filed only with --fu-override <judge verdict id|decision-N>;
# without one defer exits 6 naming the flag. A pre-existing Important classed polish
# cannot be dropped: reclassify it or supply --defer-to <plain ticket>.
# Defer also drops unadjudicated polish Suggestions/nits from ancestor
# rounds on this branch. It exits 4 if unresolved earlier findings remain
# without eligible work, and propagates the final clearance result after writing.
# A Suggestions-only round below the cap closes early on a change that touches
# no CI trust path. Its polish rows file nothing (see above); an explicit
# --defer-to attaches pending findings at the requested head to that existing ticket, and a
# hardening row with an override is filed as ONE
# batch residual per branch and keeps its key in
# <branch>.deferred-to, which every later early close reuses, adding its
# findings to that ticket as a comment (a failed comment exits 6; rerun to
# retry it); the start of a
# new loop's first round removes it and cr-reset.sh moves it aside. With no PR
# title key the batch's parent is the first [KEY-n] in the branch's commit
# subjects. A .deferred-to that cannot be removed or written exits 5, like
# every other state-file error; a write failure names the filed key for
# --defer-to.
# start runs bounded: an outer holds CR_REVIEW_START_TIMEOUT_SECS (1 to 280, default
# 240) over a body in its own process group, with its output in temp files. A body that
# answered, or exited by itself, is never refused. At the bound the outer stops the
# body's group, releases the counter lock only when its record names the body, and
# exits 5 with one line naming the last step reached and the processes it was waiting
# on. It does not give the round back: the files stay as a hand kill leaves them, and
# the next start settles them. When ps cannot confirm the caller, start does not split
# and runs unbounded, with one stderr line saying so.
# start --branch with --head and --base-sha also sizes the PR (added plus deleted lines since the merge-base with --base-sha, test and fixture paths left out) and keeps its round-1 size in <branch>.size0.
# A later start at 1.5x that size and 100 lines more exits 8 (SCOPE-GROWTH BREAKER), writing only a loop-stop row; a branch with no .size0 is seeded at its current size. start --pr and a start without --base-sha are not sized. A start exits 10 (REPEAT-STOP) when one file or known class was flagged Critical or Important at 3 reviewed heads, lifted per head by judge-go. A start --branch that would run a panel also exits 8, nothing counted, while real-use.py refuses the branch's review-packet.md at the head (a `real-use:` line): the builder's to answer, not the chief's.
# The chief lifts the breaker for one head with chief-kit/grant-round.sh --rebaseline (a signed judge GO), and the next start at that head re-arms .size0.
# cr-reset.sh moves .size0 aside with the rest of the loop state, and abort restores it from the snapshot.
# Bash 3.2-safe.
# Platform guard: requires POSIX Bash 3.2+; on Windows, run under Git Bash.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
export GIT_NO_REPLACE_OBJECTS=1
unset GIT_CONFIG

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
if [ -f "$HIMMEL_ROOT/scripts/lib/gh-read.sh" ]; then _RR_GH=(bash "$HIMMEL_ROOT/scripts/lib/gh-read.sh"); else _RR_GH=(gh); fi
# shellcheck source=scripts/lib/t3-thread-id.sh
# shellcheck disable=SC1091
. "$HIMMEL_ROOT/scripts/lib/t3-thread-id.sh" 2>/dev/null || t3_thread_id_ok() { return 1; }
writer_session_line_ok() {
    local LC_ALL=C v
    case "$1" in "writer-session: "*) v="${1#writer-session: }" ;; *) return 1 ;; esac
    case "$v" in t3:*) t3_thread_id_ok "${v#t3:}" ;; *) [[ $v =~ ^[A-Za-z0-9-]+$ ]] ;; esac
}

usage() {
    echo "usage: review-round.sh start --branch <name> [--head <sha> [--base-sha <sha>]] [--full]   (prints <round>, <round> increment <L>, <round> delta <L> or <round> carried <R>; --full reviews the whole PR and is never classified; past the cap a head with no outside answer can be started again as a free round only; exits 10 REPEAT-STOP when a file or class was flagged at 3 reviewed heads; exits 8 on a real-use: line while review-packet.md names no real use at the head)" >&2
    echo "       review-round.sh defer --branch <name> --head <sha> [--defer-to <ticket>] [--fu-why <code>] [--fu-override <id>]   (includes earlier polish, exits 4 for unresolved earlier findings when no eligible work remains, and propagates clearance after writing)" >&2
    echo "       review-round.sh promote [--check] --branch <name> --head <sha> [--review-head <sha>]   (a writing run exits 4 unless the review head, default --head, has a usable critic row and no open Critical or Important; --check: the same per-finding verdict, read only, nothing written)" >&2
    echo "       review-round.sh judge-go --branch <name> --head <sha> [--open-threads-ok <reason>]   (after the cap: a signed judge GO at <sha> stands in for the review; after a REPEAT-STOP it needs a repeat-ruling: (simplify|cut|defer) <why> line, at any round; refused while the PR has an unresolved review thread unless the chief names the override)" >&2
    echo "       review-round.sh judge-go --cross-family --pr <n> --branch <name> --head <sha> --verdict <path>   (a validated independent signed T3 judge GO for the exact open PR; zero unresolved review threads required)" >&2
    echo "       review-round.sh evidence --branch <name> --head <sha>   (ledger ok row for a tests-only head after a reviewed head; spends no round)" >&2
    echo "       review-round.sh abort --branch <name> --head <sha>   (give back the round started at <sha> when its panel reviewed nothing)" >&2
    echo "       review-round.sh abort --unanswered --branch <name> --head <sha> [--evidence <slug>:<reason>]...   (give back the round started at <sha> when no external critic answered there and one failed in this round; branch path only)" >&2
    echo "       review-round.sh repair-11815 [--apply]   (one-off: give back rounds 2 and 3 of the 11815 branch; a dry run without --apply)" >&2
    echo "       review-round.sh settle --branch <name> --head <sha>   (the round started at <sha> stays counted; its snapshot is dropped, so no later start waits on it)" >&2
    echo "       review-round.sh trivial-descendant [--tests-only] <from-sha> <to-sha>   (exit 0 yes, 1 no)" >&2
    echo "       review-round.sh clean-merge-forward <base-sha> <from-sha> <to-sha>   (exit 0 when <to>'s tree is the merge of the base into <from> with no conflict marker left; 1 no)" >&2
    echo "       review-round.sh start|check --pr <n> --head <40-hex sha>   (an outside PR reviewed from its diff, its branch not checked out; check reads only)" >&2
    echo "       review-round.sh abort --pr <n> --head <40-hex sha>   (give back that PR's round when its panel reviewed nothing)" >&2
    exit 2
}

rp_branch=fix/himmel-11815-cr-one-node-start-per-document
rp_h3=746fb2c00b0565a5b1f80a694934e8405e817cd1
rp_h2=06c1deeef3e298c21cf707b1d3eb64c57c5e7238
rp_h1=0c1d562852c012e6edc68f3af91fdc67a627a4fd
rp_files="round=1121cfccd5913f0a63fec40a6ffd44ea64f9dc135c66634ba001d10bcf4302a2 free=8e29feb58134349b40343e6083c1be574b6b874294b62db0a2904ec139bdfa7d scope=4aee8cdf6edb370c6da9a98132a115cf67abd3b7c2508abec2d4828cc67f770a head=0a7be01609c301ca4c499343e368f273aaa6edd822b09044df51654a622decf7 prev=67f485914d7b71cc7106f4d877def2ceb0262ccb2ae33f1932e8abb63d10be6d delta=absent cired=absent verdicts=absent"
rp_p=60669857
rp_pfp=6313bd277a6674f586ee61a744dfecbead99ddece660121e607a350ebfd85423
UNANSWERED_GIVEBACK_MAX=3

rr_phase_file=""
rr_caller="$PPID"
rr_body=""
rr_wd=""
rr_dir=""
rr_bound=240
rr_usr1=0
rr_lock_clause=""
rr_phase() { [ -z "$rr_phase_file" ] || printf '%s\n' "$1" > "$rr_phase_file" 2>/dev/null; return 0; }

rr_tree() {
    local f="$1" n=0
    {
        { ps -ww -A -o pgid=,pid=,ppid=,stat=,args= 2>/dev/null || ps -A -o pgid=,pid=,ppid=,stat=,args= 2>/dev/null; } \
            | awk -v g="$rr_body" '
                { pg[NR] = $1; pd[NR] = $2; pp[NR] = $3; st[NR] = $4; ln[NR] = $0; n = NR; if ($1 == g) ing[$2] = 1 }
                END {
                    for (i = 1; i <= n; i++) if (st[i] !~ /^Z/ && (pg[i] == g || (pp[i] in ing))) {
                        s = ln[i]
                        sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+[0-9]+[ \t]+[^ \t]+[ \t]*/, "", s)
                        print pd[i] " " substr(s, 1, 100)
                    }
                }' > "$f.part"
    } </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    rr_rt=$!
    while [ "$n" -lt 20 ] && kill -0 "$rr_rt" 2>/dev/null; do n=$((n + 1)); sleep 0.1; done
    if kill -0 "$rr_rt" 2>/dev/null || ! cat "$f.part" > "$f" 2>/dev/null; then
        printf 'tree not read\n' > "$f"
    fi
    return 0
}

rr_stop_group() {
    local n=0
    kill -TERM -- "-$rr_body" 2>/dev/null || return 0
    while [ "$n" -lt 2 ]; do
        sleep 1
        kill -0 -- "-$rr_body" 2>/dev/null || return 0
        n=$((n + 1))
    done
    kill -KILL -- "-$rr_body" 2>/dev/null
    return 0
}

rr_stop_watchdog() {
    kill -KILL -- "-$rr_wd" 2>/dev/null
    wait "$rr_wd" 2>/dev/null
    return 0
}

rr_release_lock() {
    local lib="$HIMMEL_ROOT/scripts/lib/shared-branch-lock.sh" rec rc
    rr_lock_clause="the counter lock was not checked"
    [ -f "$lib" ] && [ -f "$HIMMEL_ROOT/scripts/lib/qmd-bounded.sh" ] || return 0
    # shellcheck source=scripts/lib/qmd-bounded.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/qmd-bounded.sh" 2>/dev/null || return 0
    # swallow-ok: rc 2 or 124 from the capped status call leaves the clause at "not checked"
    rec="$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round QMD_KILL_GRACE_SECS=1 qmd_bounded 10 bash "$lib" status "." "$branch" 2>/dev/null)"
    rc=$?
    case "$rc" in
        0) rr_lock_clause="it holds no counter lock" ;;
        11)
            case "$rec" in
                "{\"pid\":$rr_body,"*|"{\"pid\":$rr_body}"*)
                    SHARED_BRANCH_LOCK_NS=himmel-cr-review-round QMD_KILL_GRACE_SECS=1 \
                        qmd_bounded 10 bash "$lib" release-if-owner "." "$branch" "$rec" >/dev/null 2>&1
                    case $? in
                        0) rr_lock_clause="the counter lock it held was released" ;;
                        3) rr_lock_clause="it holds no counter lock" ;;
                    esac ;;
                '{"pid":'*) rr_lock_clause="it holds no counter lock" ;;
                *) rr_lock_clause="the counter lock has no owner record; if no start or grant is running on $branch, clear it with SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash scripts/lib/shared-branch-lock.sh release . $branch" ;;
            esac ;;
    esac
    return 0
}

rr_refuse() {
    local last="unknown" tree round
    [ -e "$rr_dir/flag" ] || rr_tree "$rr_dir/tree"
    rr_stop_group
    rr_stop_watchdog
    rr_release_lock
    cat "$rr_dir/err" >&2 2>/dev/null
    [ ! -s "$rr_dir/phase" ] || read -r last < "$rr_dir/phase" || last="unknown"
    # swallow-ok: an unreadable tree file reads as "nothing recorded" in the refusal line
    tree="$(awk 'NR > 1 { printf "; " } { printf "%s", $0 }' "$rr_dir/tree" 2>/dev/null)"
    [ -n "$tree" ] || tree="nothing recorded"
    case "$last" in
        snapshot-write|delta-write|persist)
            round="its round may stay counted; a restart at ${head_sha:-unknown} continues it, and a start at another head may wait up to two hours" ;;
        *) round="its round files are left as a killed start leaves them, and the next start settles them" ;;
    esac
    printf 'review-round: start on %s at %s %s (last step: %s) - %s; %s; it was waiting on: %s\n' \
        "$branch" "${head_sha:-unknown}" "$1" "$last" "$rr_lock_clause" "$round" "$tree" >&2
    exit 5
}
rr_on_signal() {
    trap : TERM INT HUP
    rr_refuse "was stopped by signal inside its ${rr_bound}s bound"
}

rr_start_outer() {
    local why="" pp
    # swallow-ok: a failed ps read leaves start unsplit, and the stderr line says why
    pp="$(ps -o ppid= -p "$$" 2>/dev/null)" || pp=""
    pp="${pp//[[:space:]]/}"
    if [ "$pp" != "$PPID" ]; then why="ps cannot confirm the caller"
    elif ! command -v sleep >/dev/null 2>&1; then why="no sleep on PATH"
    # prim-ok: fixture copies of this script have no scripts/lib/prim.sh
    elif ! rr_dir="$(mktemp -d "${TMPDIR:-/tmp}/review-round-start.XXXXXX" 2>/dev/null)"; then why="no temp dir"  # swallow-ok: a failed mktemp leaves start unsplit, and the stderr line says why
    fi
    if [ -n "$why" ]; then
        rr_dir=""
        echo "review-round: start runs unbounded ($why)" >&2
        return 0
    fi
    trap 'rm -rf "$rr_dir"' EXIT
    rr_bound="${CR_REVIEW_START_TIMEOUT_SECS:-240}"
    case "$rr_bound" in ''|*[!0-9]*) rr_bound=240 ;; esac
    { [ "$rr_bound" -ge 1 ] && [ "$rr_bound" -le 280 ]; } 2>/dev/null || rr_bound=240
    trap 'rr_usr1=1' USR1
    set -m
    _RR_START_INNER=1 _RR_START_CALLER="$PPID" _RR_START_PHASE="$rr_dir/phase" "$BASH" "$0" start ${rr_args[@]+"${rr_args[@]}"} \
        </dev/null >"$rr_dir/out" 2>"$rr_dir/err" 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    rr_body=$!
    (
        sleep "$rr_bound"
        rr_tree "$rr_dir/tree"
        : > "$rr_dir/flag"
        rr_stop_group
        kill -USR1 "$$" 2>/dev/null
    ) </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    rr_wd=$!
    set +m
    trap rr_on_signal TERM INT HUP
    local w=0 w2 st rc=0
    while :; do
        wait "$rr_body" 2>/dev/null
        w=$?
        if kill -0 "$rr_body" 2>/dev/null; then
            if [ "$rr_usr1" -eq 1 ]; then
                # swallow-ok: no stat means the body is gone, which the next wait settles
                st="$(ps -o stat= -p "$rr_body" 2>/dev/null)"
                st="${st//[[:space:]]/}"
                case "$st" in ''|Z*) continue ;; *) rc=137; break ;; esac
            fi
            continue
        fi
        if [ "$rr_usr1" -eq 1 ] && [ "$w" -gt 128 ]; then
            wait "$rr_body" 2>/dev/null
            w2=$?
            [ "$w2" -eq 127 ] || w="$w2"
        fi
        rc="$w"
        break
    done
    trap : TERM INT HUP
    if [ -s "$rr_dir/out" ]; then
        rr_stop_watchdog
        cat "$rr_dir/err" >&2
        cat "$rr_dir/out"
        [ "$rc" -le 128 ] || rc=0
        exit "$rc"
    fi
    if [ "$rc" -ne 0 ] && [ "$rc" -le 128 ]; then
        rr_stop_watchdog
        cat "$rr_dir/err" >&2
        exit "$rc"
    fi
    if [ -e "$rr_dir/flag" ]; then rr_refuse "did not finish within ${rr_bound}s"
    elif [ "$rc" -gt 128 ]; then rr_refuse "was killed by signal $((rc - 128))"
    else rr_refuse "exited 0 but its answer was lost"
    fi
}

test_path_p() {
    case "$1" in
        */tests/*|tests/*|*/test/*|test/*|*/__tests__/*) return 0 ;;
    esac
    case "${1##*/}" in
        test-*.sh|*.test.[a-z]*) return 0 ;;
    esac
    return 1
}

plugin_json_path() {
    case "$1" in
        marketplace/plugins/*/.claude-plugin/plugin.json) ;;
        *) return 1 ;;
    esac
    _pj_name="${1#marketplace/plugins/}"
    _pj_name="${_pj_name%/.claude-plugin/plugin.json}"
    case "$_pj_name" in ''|*/*) return 1 ;; esac
    return 0
}
_version_lib() {
    _vl_f="$SCRIPT_DIR/../lib/version-bump-only.sh"
    [ -f "$_vl_f" ] || { echo "review-round: the version rules library $_vl_f is missing - refusing" >&2; exit 2; }
    # shellcheck source=scripts/lib/version-bump-only.sh
    # shellcheck disable=SC1091
    . "$_vl_f" || exit 2
}

trivial_descendant() {
    [ "$1" != "$2" ] || return 1
    git merge-base --is-ancestor "$1" "$2" 2>/dev/null || return 1
    _td_tree="$(git rev-parse --verify --quiet "$1^{tree}" 2>/dev/null)"
    if [ -n "$_td_tree" ] && [ "$_td_tree" = "$(git rev-parse --verify --quiet "$2^{tree}" 2>/dev/null)" ] \
        && _td_merges="$(git rev-list --merges "$1..$2" 2>/dev/null)" && [ -z "$_td_merges" ]; then
        return 0
    fi
    tests_only_paths "$1" "$2" && return 0
    [ "${_td_tests_only:-0}" -eq 0 ] || return 1
    comment_only_diff "$1" "$2"
}

tests_only_paths() {
    _td_paths="$(git -c core.quotepath=off diff --no-renames --name-only "$1" "$2" 2>/dev/null)" || return 1
    [ -n "$_td_paths" ] || return 1
    _td_ok=1
    _td_tests=0
    while IFS= read -r _td_p; do
        if plugin_json_path "$_td_p"; then
            _version_lib
            version_bump_only "$1" "$2" "$_td_p" || { _td_ok=0; break; }
        elif test_path_p "$_td_p"; then
            _td_tests=1
        else
            _td_ok=0; break
        fi
    done <<EOF
$_td_paths
EOF
    [ "$_td_ok" -eq 1 ] && [ "$_td_tests" -eq 1 ]
}

comment_only_diff() {
    _td_bin="$(git diff --no-renames --numstat "$1" "$2" 2>/dev/null | grep -E '^-' || true)"
    [ -z "$_td_bin" ] || return 1
    _td_sum="$(git diff --no-renames --summary "$1" "$2" 2>/dev/null)" || return 1
    [ -z "$_td_sum" ] || return 1
    _td_lines="$(git diff --no-renames --no-color -U0 "$1" "$2" 2>/dev/null | sed -n -e '/^+++ /d' -e '/^--- /d' -e '/^[-+]/p')" || return 1
    [ -n "$_td_lines" ] || return 1
    _td_bad="$(printf '%s\n' "$_td_lines" | grep -vE '^[-+][[:space:]]*($|#([[:space:]#]|$)|//)' || true)"
    [ -z "$_td_bad" ] || return 1
    _td_dir="$(printf '%s\n' "$_td_lines" | grep -iE '^[-+][[:space:]]*((#|//).*(shellcheck|disable|noqa|nolint|eslint|pragma|gitleaks|-ok:|coding[:=]|go:|\+build|@ts-|type:|fmt:|isort|pylint|mypy|pyright|yapf|-\*-|vim?:|<reference|sourceMappingURL)|#[[:space:]]*(define|include|undef|ifn?def|if|else|elif|endif|line|error|import)([^[:alnum:]_]|$))' || true)"
    [ -z "$_td_dir" ] || return 1
    return 0
}

merge_forward_shape() {
    [ -n "$base_sha" ] || return 1
    [ -n "$(git rev-list --merges "$1..$2" "^$base_sha" 2>/dev/null)" ] || return 1
    [ -z "$(git rev-list --no-merges "$1..$2" "^$base_sha" 2>/dev/null)" ] || return 1
    _mf_old="$(git merge-base "$1" "$base_sha" 2>/dev/null)" || return 1
    [ -n "$_mf_old" ] || return 1
    for _mf_m in $(git rev-list --merges "$1..$2" "^$base_sha" 2>/dev/null); do
        _mf_p1="" _mf_p2="" _mf_p3=""
        read -r _mf_p1 _mf_p2 _mf_p3 <<EOF
$(git rev-list --parents -n 1 "$_mf_m" 2>/dev/null | cut -d' ' -f2-)
EOF
        [ -n "$_mf_p2" ] && [ -z "$_mf_p3" ] || return 1
        git merge-base --is-ancestor "$1" "$_mf_p1" 2>/dev/null || return 1
        ! git merge-base --is-ancestor "$_mf_p1" "$base_sha" 2>/dev/null || return 1
        git merge-base --is-ancestor "$_mf_p2" "$base_sha" 2>/dev/null || return 1
        [ "$_mf_p2" != "$_mf_old" ] || return 1
        git merge-base --is-ancestor "$_mf_old" "$_mf_p2" 2>/dev/null || return 1
    done
    [ -n "$(git merge-base "$2" "$base_sha" 2>/dev/null)" ]
}
increment_of() {
    rr_phase increment
    inc_l="" inc_b="" inc_t="" inc_merge=0 inc_mt_out="" inc_mt_rc=0 inc_empty=0 inc_size=""
    git merge-base --is-ancestor "$1" "$2" 2>/dev/null || return 1
    if [ -n "$base_sha" ]; then
        _io_m="$(git rev-list --merges "$1..$2" "^$base_sha" 2>/dev/null)" || return 1
        [ -z "$_io_m" ] || inc_merge=1
    fi
    if [ "$inc_merge" -eq 1 ]; then
        inc_b="$(git merge-base "$2" "$base_sha" 2>/dev/null)" && [ -n "$inc_b" ] || return 1
        _io_empty="$(git hash-object -t tree /dev/null 2>&1)" || { printf 'review-round: empty tree hash failed: %s\n' "$_io_empty" >&2; return 1; }
        case "$_io_empty" in ''|*[!0-9a-f]*) printf 'review-round: empty tree hash unreadable: %s\n' "$_io_empty" >&2; return 1 ;; esac
        _io_info="$(git rev-parse --git-path info/attributes 2>&1)" || { printf 'review-round: info/attributes path failed: %s\n' "$_io_info" >&2; return 1; }
        _io_tab="$(printf '\t')"
        if [ -e "$_io_info" ] && { [ ! -f "$_io_info" ] || LC_ALL=C grep -qv "^[ $_io_tab]*\(#.*\)\{0,1\}\$" "$_io_info"; }; then
            printf 'review-round: %s sets attributes, so no trusted increment base exists\n' "$_io_info" >&2
            return 1
        fi
        _io_drv="$(git config --get-regexp '^merge\..*\.driver$' 2>&1)"
        case "$?" in
            1) ;;
            0) printf 'review-round: a merge driver is configured, so no trusted increment base exists\n' >&2; return 1 ;;
            *) printf 'review-round: reading merge drivers failed: %s\n' "$_io_drv" >&2; return 1 ;;
        esac
        inc_mt_out="$(GIT_ATTR_NOSYSTEM=1 git -c core.attributesFile=/dev/null -c merge.conflictStyle=merge -c merge.default=text --attr-source="$_io_empty" \
            merge-tree --write-tree --name-only --no-messages "$1" "$inc_b" 2>/dev/null)"
        inc_mt_rc=$?
        [ "$inc_mt_rc" -eq 0 ] || [ "$inc_mt_rc" -eq 1 ] || return 1
        inc_t="$(printf '%s\n' "$inc_mt_out" | sed -n '1p')"
        [ -n "$inc_t" ] || return 1
        inc_l="$(GIT_AUTHOR_NAME=review-round GIT_AUTHOR_EMAIL=review-round@invalid GIT_AUTHOR_DATE=2000-01-01T00:00:00Z \
            GIT_COMMITTER_NAME=review-round GIT_COMMITTER_EMAIL=review-round@invalid GIT_COMMITTER_DATE=2000-01-01T00:00:00Z \
            git -c i18n.commitEncoding=UTF-8 commit-tree --no-gpg-sign "$inc_t" -p "$1" -p "$inc_b" -m 'review-round increment base' 2>/dev/null)" \
            && [ -n "$inc_l" ] || return 1
    else
        inc_l="$(git rev-parse --verify --quiet "$1^{commit}" 2>/dev/null)" && [ -n "$inc_l" ] || return 1
    fi
    _io_rc=0
    git diff --quiet "$inc_l" "$2" 2>/dev/null || _io_rc=$?
    case "$_io_rc" in 0) inc_empty=1 ;; 1) ;; *) return 1 ;; esac
    _io_num="$(git diff --numstat --no-renames "$inc_l" "$2" 2>/dev/null)" || return 1
    inc_size="$(printf '%s\n' "$_io_num" | awk '$1 == "-" || $2 == "-" { bad = 1 } NF { n += $1 + $2 } END { if (!bad) print n + 0 }')"
}

growth_excluded_p() {
    test_path_p "$1" && return 0
    case "$1" in
        fixtures/*|*/fixtures/*|testdata/*|*/testdata/*) return 0 ;;
    esac
    return 1
}
nontest_size() {
    _ns_mb="$(git merge-base "$1" "$base_sha" 2>/dev/null)" && [ -n "$_ns_mb" ] || return 1
    _ns_f="$(mktemp -t cr-numstat.XXXXXX)" || return 1
    if ! git diff -z --numstat --no-renames "$_ns_mb" "$1" >"$_ns_f" 2>/dev/null; then
        rm -f "$_ns_f"
        return 1
    fi
    _ns_tab="$(printf '\t')"
    _ns_total=0
    while IFS= read -r -d '' _ns_rec; do
        _ns_a="${_ns_rec%%"$_ns_tab"*}"
        _ns_r="${_ns_rec#*"$_ns_tab"}"
        _ns_d="${_ns_r%%"$_ns_tab"*}"
        _ns_p="${_ns_r#*"$_ns_tab"}"
        [ -n "$_ns_p" ] || continue
        growth_excluded_p "$_ns_p" && continue
        case "$_ns_a$_ns_d" in *[!0-9]*) continue ;; esac
        _ns_total=$((_ns_total + _ns_a + _ns_d))
    done <"$_ns_f"
    rm -f "$_ns_f"
    printf '%s\n' "$_ns_total"
}

inc_no_markers() {
    [ "$inc_mt_rc" -eq 0 ] && return 0
    while IFS= read -r _nm_p; do
        [ -n "$_nm_p" ] || continue
        git cat-file -e "$inc_t:$_nm_p" 2>/dev/null || return 1
        _nm_rc=0
        git --literal-pathspecs grep -qE '^(<{7,}( |$)|={7,}$|>{7,}( |$)|[|]{7,}( |$))' "$inc_t" -- "$_nm_p" >/dev/null 2>&1 || _nm_rc=$?
        [ "$_nm_rc" -eq 1 ] || return 1
    done <<EOF
$(printf '%s\n' "$inc_mt_out" | sed '1d')
EOF
    return 0
}

inc_resolution_only() {
    _ro_paths="$(git -c core.quotepath=off diff --numstat --no-renames "$inc_l" "$1" 2>/dev/null)" || return 1
    [ -n "$_ro_paths" ] || return 1
    _ro_conf="$(printf '%s\n' "$inc_mt_out" | sed '1d')"
    _ro_tab="$(printf '\t')"
    while IFS="$_ro_tab" read -r _ro_a _ro_d _ro_p; do
        [ -n "$_ro_p" ] || return 1
        case "$_ro_a$_ro_d" in *[!0-9]*) return 1 ;; esac
        ! plugin_json_path "$_ro_p" || return 1
        case "
$_ro_conf
" in *"
$_ro_p
"*) ;; *) return 1 ;; esac
        _ro_sum="$(git diff --no-renames --summary "$inc_l" "$1" -- "$_ro_p" 2>/dev/null)" || return 1
        [ -z "$_ro_sum" ] || return 1
        _ro_spans="$(git cat-file blob "$inc_t:$_ro_p" 2>/dev/null | awk '/^<<<<<<< / { s = NR } /^>>>>>>> / { if (s) print s, NR; s = 0 }')" || return 1
        [ -n "$_ro_spans" ] || return 1
        _ro_hunks="$(git diff -U0 --no-color --no-ext-diff --no-textconv --no-renames "$inc_l" "$1" -- "$_ro_p" 2>/dev/null | sed -n 's/^@@ -\([0-9][0-9]*\)\(,\([0-9][0-9]*\)\)\{0,1\} .*/\1 \3/p')" || return 1
        [ -n "$_ro_hunks" ] || return 1
        SPANS="$_ro_spans" awk '
            BEGIN { n = split(ENVIRON["SPANS"], v, /[ \n]/); for (i = 1; i + 1 <= n; i += 2) { s[++k] = v[i] + 0; e[k] = v[i + 1] + 0 } }
            { a = $1 + 0; c = ($2 == "") ? 1 : $2 + 0; ok = 0
              for (j = 1; j <= k; j++) {
                  if (c == 0 && s[j] <= a && a < e[j]) ok = 1
                  if (c > 0 && s[j] <= a && a + c - 1 <= e[j]) ok = 1
              }
              if (!ok) bad = 1 }
            END { exit bad ? 1 : 0 }' <<EOF_HUNKS || return 1
$_ro_hunks
EOF_HUNKS
    done <<EOF
$_ro_paths
EOF
    return 0
}

free_cap=5
free_size_cap=80
growth_ratio=1.5
growth_floor=100
finding_heads() {
    printf '%s\n' "$1"
    { [ -f "$free_state" ] && [ ! -L "$free_state" ]; } || return 0
    _fh_cur="$1" _fh_n=0
    while [ "$_fh_n" -lt "$free_cap" ]; do
        _fh_prev="$(awk -v c="$_fh_cur" '$2 == c { p = $1 } END { if (p != "") print p }' "$free_state")" || return 0
        { [ -n "$_fh_prev" ] && [ "$_fh_prev" != "$_fh_cur" ]; } || return 0
        printf '%s\n' "$_fh_prev"
        _fh_cur="$_fh_prev"
        _fh_n=$((_fh_n + 1))
    done
}
free_reaches() {
    _fr_hit="$(finding_heads "$1" | awk -v d="$2" '$0 == d { print "y"; exit }')" || return 1
    [ "$_fr_hit" = y ]
}
increment_touches_only_open_finding_files() {
    _fx_files=""
    while IFS= read -r _fx_h; do
        [ -n "$_fx_h" ] || continue
        _fx_f="$(ledger_query findfiles "$_fx_h")" || return 1
        [ -z "$_fx_f" ] || _fx_files="$_fx_files
$_fx_f"
    done <<EOF
$(finding_heads "$1")
EOF
    [ -n "$_fx_files" ] || return 1
    _fx_paths="$(git -c core.quotepath=off diff --no-renames --name-only "$inc_l" "$2")" || return 1
    [ -n "$_fx_paths" ] || return 1
    _fx_cited=0
    while IFS= read -r _fx_p; do
        [ -n "$_fx_p" ] || continue
        if test_path_p "$_fx_p"; then continue; fi
        case "
$_fx_files
" in
            *"
$_fx_p
"*) _fx_cited=1 ;;
            *) return 1 ;;
        esac
    done <<EOF
$_fx_paths
EOF
    [ "$_fx_cited" -eq 1 ]
}
increment_class() {
    if [ "$inc_merge" -eq 1 ] && [ "$inc_empty" -eq 1 ] && inc_no_markers; then
        inc_class=carried
        return 0
    fi
    inc_class=work
    [ "$inc_empty" -eq 0 ] && [ -n "$inc_size" ] && [ "$inc_size" -le "$free_size_cap" ] \
        && [ "${free_count:-$free_cap}" -lt "$free_cap" ] || return 0
    if tests_only_paths "$inc_l" "$2"; then
        inc_class=tests
    elif comment_only_diff "$inc_l" "$2"; then
        inc_class=comments
    elif [ "$inc_merge" -eq 1 ] && merge_forward_shape "$1" "$2" \
        && { inc_resolution_only "$2" || { _version_lib; version_only_merge "$1" "$inc_b" "$2" "$inc_mt_out" "$inc_mt_rc"; }; }; then
        inc_class=merge-resolution
    elif increment_touches_only_open_finding_files "$1" "$2"; then
        inc_class=fix
    fi
    return 0
}

clean_merge_forward() {
    increment_of "$1" "$2" || return 1
    [ "$inc_merge" -eq 1 ] && [ "$inc_empty" -eq 1 ] && inc_no_markers
}

verb="${1:-}"
[ -n "$verb" ] || usage
shift
rr_args=("$@")
if [ "$verb" = "trivial-descendant" ]; then
    _td_tests_only=0
    if [ "${1:-}" = "--tests-only" ]; then _td_tests_only=1; shift; fi
    [ $# -eq 2 ] || usage
    trivial_descendant "$1" "$2"
    exit $?
fi
if [ "$verb" = "clean-merge-forward" ]; then
    [ $# -eq 3 ] && [[ "$1" =~ ^[0-9a-f]{40}$ ]] || usage
    git cat-file -e "$1^{commit}" 2>/dev/null || exit 1
    base_sha="$1"
    clean_merge_forward "$2" "$3"
    exit $?
fi
branch=""
pr=""
head_sha=""
base_sha=""
defer_to="${CR_DEFER_TO:-}"
fu_why_arg=""
fu_override_arg=""
threads_ok=""
check_only=0
full_arg=0
unanswered=0
evidence_args=()
apply_arg=0
cross_family=0
verdict_arg=""
review_head_arg=""
while [ $# -gt 0 ]; do
    case "$1" in
        --check) check_only=1; shift ;;
        --full) full_arg=1; shift ;;
        --unanswered) unanswered=1; shift ;;
        --evidence) [ $# -ge 2 ] && [ -n "$2" ] || usage; evidence_args+=("$2"); shift 2 ;;
        --apply) apply_arg=1; shift ;;
        --cross-family) cross_family=1; shift ;;
        --verdict) [ $# -ge 2 ] && [ -n "$2" ] || usage; verdict_arg="$2"; shift 2 ;;
        --open-threads-ok) [ $# -ge 2 ] && [ -n "$2" ] || usage; threads_ok="$2"; shift 2 ;;
        --branch) [ $# -ge 2 ] || usage; branch="$2"; shift 2 ;;
        --pr) [ $# -ge 2 ] || usage; pr="$2"; shift 2 ;;
        --head) [ $# -ge 2 ] || usage; head_sha="$2"; shift 2 ;;
        --review-head) [ $# -ge 2 ] && [ -n "$2" ] || usage; review_head_arg="$2"; shift 2 ;;
        --base-sha) [ $# -ge 2 ] || usage; base_sha="$2"; shift 2 ;;
        --defer-to) [ $# -ge 2 ] || usage; defer_to="$2"; shift 2 ;;
        --fu-why) [ $# -ge 2 ] || usage; fu_why_arg="$2"; shift 2 ;;
        --fu-override) [ $# -ge 2 ] || usage; fu_override_arg="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ "$unanswered" -eq 0 ] || { [ "$verb" = abort ] && [ -z "$pr" ]; } || usage
[ "${#evidence_args[@]}" -eq 0 ] || [ "$unanswered" -eq 1 ] || usage
[ "$apply_arg" -eq 0 ] || [ "$verb" = repair-11815 ] || usage
[ "$cross_family" -eq 0 ] || [ "$verb" = "judge-go" ] || usage
[ -z "$verdict_arg" ] || [ "$cross_family" -eq 1 ] || usage
if [ "$verb" = repair-11815 ]; then
    [ -z "$branch$pr$head_sha$base_sha" ] && [ "$check_only$full_arg" = 00 ] || usage
    branch="$rp_branch"
fi
if [ "$verb" = "judge-go" ] && [ "$cross_family" -eq 1 ]; then
    [ -n "$pr" ] && [ -n "$branch" ] && [ -n "$verdict_arg" ] && [ "$check_only" -eq 0 ] && [ -z "$threads_ok" ] || usage
    [[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] && [[ "$head_sha" =~ ^[0-9a-f]{40}$ ]] || usage
elif [ -n "$pr" ]; then
    [ -z "$branch" ] && [ "$check_only" -eq 0 ] || usage
    case "$verb" in start|check|abort) ;; *) usage ;; esac
    [[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] && [[ "$head_sha" =~ ^[0-9a-f]{40}$ ]] || usage
    branch="outside-$pr"
fi
[ -n "$branch" ] || usage
[ "$check_only" -eq 0 ] || [ "$verb" = "promote" ] || usage
[ -z "$review_head_arg" ] || [ "$verb" = "promote" ] || usage
[ -z "$threads_ok" ] || [ "$verb" = "judge-go" ] || usage
[ "$full_arg" -eq 0 ] || { [ "$verb" = "start" ] && [ -z "$pr" ]; } || usage
case "$verb" in
    check) [ -n "$pr" ] || usage ;;
    start) [ -n "$head_sha" ] || [ -z "$base_sha" ] || usage ;;
    defer) [ -n "$head_sha" ] || usage ;;
    promote) [ -n "$head_sha" ] || usage ;;
    judge-go) [ -n "$head_sha" ] || usage ;;
    evidence) [ -n "$head_sha" ] || usage ;;
    abort) [ -n "$head_sha" ] || usage ;;
    settle) [ -n "$head_sha" ] && [ -z "$base_sha" ] || usage ;;
    repair-11815) ;;
    *) usage ;;
esac

if [ "$verb" = "start" ] && [ "${_RR_START_INNER:-}" = 1 ]; then
    rr_c="${_RR_START_CALLER:-}"
    rr_phase_file="${_RR_START_PHASE:-}"
    unset _RR_START_INNER _RR_START_CALLER _RR_START_PHASE
    # swallow-ok: a failed ps read cannot confirm the caller, and the body then exits 5
    rr_pp="$(ps -o ppid= -p "$PPID" 2>/dev/null)" || rr_pp=""
    rr_pp="${rr_pp//[[:space:]]/}"
    if [ -n "$rr_c" ] && [ "$rr_pp" = "$rr_c" ]; then
        rr_caller="$rr_c"
    else
        echo "review-round: cannot confirm the caller of start" >&2
        exit 5
    fi
elif [ "$verb" = "start" ]; then
    rr_start_outer
fi

if ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
    echo "review-round: invalid branch name '$branch'" >&2
    exit 2
fi
current_branch="$(git branch --show-current 2>/dev/null)" || current_branch=""
if [ "$check_only" -eq 0 ] && [ -z "$pr" ] && [ "$verb" != repair-11815 ] && { [ -z "$current_branch" ] || [ "$current_branch" != "$branch" ]; }; then
    echo "review-round: --branch '$branch' is not the branch checked out in this directory ('${current_branch:-detached HEAD}') - run it from that branch's worktree" >&2
    exit 2
fi

rr_offline_stop() {
    echo "review-round: OFFLINE-STOP reason=github-unreachable step=$1 exit=8 recovery='restore the network or gh auth, then re-run the same start command; a base commit GitHub does not have reads the same, so then re-run with a base already on the default branch'" >&2
}

if [ -n "$base_sha" ]; then
    rr_phase verify-base
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    case "$base_sha" in
        *[!0-9a-f]*|'')
            echo "review-round: --base-sha '$base_sha' must be exactly 40 lowercase hex chars - refused" >&2
            exit 8 ;;
    esac
    if [ "${#base_sha}" -ne 40 ]; then
        echo "review-round: --base-sha '$base_sha' must be exactly 40 lowercase hex chars - refused" >&2
        exit 8
    fi
    _vb_got="$(git rev-parse --verify --quiet "$base_sha^{commit}" 2>/dev/null)" || _vb_got=""
    _vb_def="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" api "repos/{owner}/{repo}" --jq .default_branch 2>/dev/null)" || _vb_def=""
    case "$_vb_def" in
        ''|*[!A-Za-z0-9._/-]*) _vb_def="" ;;
    esac
    if [ -z "$_vb_got" ] || [ -z "$_vb_def" ] || ! git check-ref-format --branch "$_vb_def" >/dev/null 2>&1; then
        echo "review-round: --base-sha '$base_sha' cannot be verified (unresolvable commit or unreadable remote default branch) - refused" >&2
        [ -z "$_vb_got" ] || rr_offline_stop base-sha-verify
        exit 8
    fi
    _vb_status="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" api "repos/{owner}/{repo}/compare/$_vb_got...$_vb_def" --jq .status 2>/dev/null)" || _vb_status=""
    case "$_vb_status" in
        identical|ahead) base_sha="$_vb_got" ;;
        *)
            echo "review-round: --base-sha $_vb_got is not on the remote $_vb_def history (gh compare says '${_vb_status:-unreadable}') - refused" >&2
            [ -n "$_vb_status" ] || rr_offline_stop base-sha-verify
            exit 8 ;;
    esac
fi

git_dir="$(git rev-parse --git-common-dir 2>/dev/null)" || git_dir=""
if [ -z "$git_dir" ]; then
    echo "review-round: cannot resolve the shared git common directory" >&2
    exit 5
fi
state="$git_dir/cr-review-rounds/$branch.round"
delta_state="$git_dir/cr-review-rounds/$branch.delta"
delta_run="$git_dir/cr-review-rounds/$branch.delta.run"
verdict_state="$git_dir/cr-review-rounds/$branch.verdicts"
head_state="$git_dir/cr-review-rounds/$branch.head"
prev_state="$git_dir/cr-review-rounds/$branch.head.prev"
cired_state="$git_dir/cr-review-rounds/$branch.cired"
deferred_to_state="$git_dir/cr-review-rounds/$branch.deferred-to"
free_state="$git_dir/cr-review-rounds/$branch.free"
scope_state="$git_dir/cr-review-rounds/$branch.scope"
size0_state="$git_dir/cr-review-rounds/$branch.size0"
snap_state="$git_dir/cr-review-rounds/$branch.start.bak"
outage_state="$git_dir/cr-review-rounds/$branch.outage"
ledger_file="$git_dir/cr-critic-scores.jsonl"
snap_wait=7200
state_dir="$(dirname "$state")"
mkdir -p "$state_dir" || {
    echo "review-round: cannot create state directory $state_dir" >&2
    exit 5
}

read_round() {
    round=0
    if [ -f "$state" ]; then
        round="$(cat "$state" 2>/dev/null)" || round=""
        case "$round" in
            ''|*[!0-9]*)
                echo "review-round: invalid counter state in $state — refusing to reset it silently" >&2
                return 5
                ;;
        esac
    fi
    return 0
}

ledger_query() {
    _lq_floor=""
    case "$1" in
        avail|seen) ;;
        *)
            _lq_line="$(bash "$SCRIPT_DIR/single-family.sh" 2>/dev/null)" || _lq_line=""
            case "$_lq_line" in "mode=declared "*) _lq_floor="${_lq_line##*family=}-floor" ;; esac ;;
    esac
    SF_FLOOR="$_lq_floor" LEDGER="$git_dir/cr-critic-scores.jsonl" BRANCH="$branch" MATCH_ANY_BRANCH="${pr:+1}" MODE="$1" FROM="$2" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" LINES="$SCRIPT_DIR/ledger-lines.js" node -e '
const fs = require("fs"), e = process.env;
let lines = [], pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
try { pick = require(e.LINES); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
try { lines = pick(e.LEDGER, { values: e.MATCH_ANY_BRANCH === "1" ? null : [e.BRANCH], cutover: true }); } catch (err) { process.exit(err.code === "ENOENT" ? 0 : 2); }
const at = (h) =>{ h = String(h || "").toLowerCase(); return h.length >= 7 && e.FROM.startsWith(h); };
const critic = (m) => !["claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv"].includes(m);
const findCritic = (m) => critic(m) || (e.SF_FLOOR !== "" && m === e.SF_FLOOR);
let reviewed = false, rowed = false, seen = false, floorLive = false;
const notDispatchedSkipReasons = new Set(["same-family-skipped", "standby-skipped", "tier-excluded", "keep-one-skipped"]);
const verdicts = new Map(), settled = new Set(), files = new Map(), severities = new Map();
// One finding is id + artifact + perspective, as the defer
// analysis and clear-cr-marker key it; a bare id merges distinct findings.
const keyOf = (o) => [String(o.finding_id), o.artifact || "diff", o.perspective || "off"].join("\u001f");
const note = (id, v) => {
  verdicts.set(id, v);
  if (v === "deferred" || v === "disproved") settled.add(id);
};
// Past the cutover only a signed lowering amend counts (ledger-amend-auth.js).
for (const line of require(e.AMEND_AUTH).filterLines(lines)) {
  let o;
  try { o = JSON.parse(line); } catch { continue; }
  if (!o || (e.MATCH_ANY_BRANCH !== "1" && o.branch !== e.BRANCH)) continue;
  if ((o.kind === "avail" || o.kind === "finding") && at(o.head) && !(o.kind === "avail" && o.status === "unavailable" && notDispatchedSkipReasons.has(String(o.reason || "")))) seen = true;
  if (o.kind === "avail" && o.status === "ok" && critic(o.model) && at(o.head)) reviewed = true;
  if (o.kind === "avail" && e.SF_FLOOR !== "" && o.model === e.SF_FLOOR && at(o.head)) {
    if (o.status === "ok") floorLive = true;
    else if (o.status === "unavailable" && o.reason === "record-failed") floorLive = false;
  }
  if (o.kind === "finding" && findCritic(o.model) && at(o.head)) { rowed = true; note(keyOf(o), String(o.verdict || "")); files.set(keyOf(o), String(o.file || "")); severities.set(keyOf(o), String(o.severity || "")); }
  if (o.kind === "amend" && at(o.target_head) && verdicts.has(keyOf(o)) && o.set) {
    if (typeof o.set.verdict === "string") note(keyOf(o), o.set.verdict);
    if (typeof o.set.severity === "string") severities.set(keyOf(o), o.set.severity);
  }
}
if (e.MODE === "avail") { if (reviewed) process.stdout.write("ok"); }
else if (e.MODE === "floorok") { if (floorLive) process.stdout.write("ok"); }
else if (e.MODE === "row") { if (rowed) process.stdout.write("row"); }
else if (e.MODE === "seen") { if (seen) process.stdout.write("seen"); }
else if (e.MODE === "open-blocking") { if ([...verdicts].some(([id, v]) => (v === "" || v === "agreed") && ["crit", "imp"].includes(severities.get(id)))) process.stdout.write("open"); }
else if (e.MODE === "allfixed") { if (rowed && [...verdicts.values()].every((v) => v === "fixed")) process.stdout.write("allfixed"); }
else if (e.MODE === "findfiles") { const out = new Set(); for (const [id, v] of verdicts) if (!settled.has(id) && (v === "" || v === "agreed" || v === "fixed") && files.get(id)) out.add(files.get(id)); if (out.size) process.stdout.write([...out].join("\n")); }
else if ([...verdicts].some(([id, v]) => !settled.has(id) && (v === "" || v === "agreed" || v === "fixed"))) process.stdout.write("finding");
'
}

repeat_keys() {
    _rk_floor=""
    _rk_line="$(bash "$SCRIPT_DIR/single-family.sh" 2>/dev/null)" || _rk_line=""
    case "$_rk_line" in "mode=declared "*) _rk_floor="${_rk_line##*family=}-floor" ;; esac
    SF_FLOOR="$_rk_floor" LEDGER="$ledger_file" BRANCH="$1" KNOWN="$SCRIPT_DIR/known-findings.json" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" LINES="$SCRIPT_DIR/ledger-lines.js" node -e '
const fs = require("fs"), e = process.env;
let lines = [], pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
try { pick = require(e.LINES); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
try { lines = pick(e.LEDGER, { values: [e.BRANCH], branchless: true, cutover: true }); } catch (err) { process.exit(err.code === "ENOENT" ? 0 : 2); }
const rows = [];
for (const line of require(e.AMEND_AUTH).filterLines(lines)) {
  try { const o = JSON.parse(line); if (o && (o.branch === e.BRANCH || (o.kind === "amend" && !o.branch))) rows.push(o); } catch {}
}
const critic = (m) => !["claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv"].includes(m) || (e.SF_FLOOR !== "" && m === e.SF_FLOOR);
const lc = (h) => String(h || "").toLowerCase();
const reviewed = rows.filter((o) => o.kind === "avail" && o.status === "ok" && critic(o.model) && lc(o.head).length >= 7).map((o) => lc(o.head));
const reviewedAt = (h) => { h = lc(h); return h.length >= 7 ? reviewed.find((r) => r.startsWith(h) || h.startsWith(r)) : undefined; };
const keyOf = (o, head) => [lc(head), String(o.finding_id), o.artifact || "diff", o.perspective || "off"].join("\u001f");
const sets = new Map();
const amends = rows.filter((o) => o.kind === "amend" && o.set && typeof o.set === "object");
for (const o of amends.filter((a) => !a.branch).concat(amends.filter((a) => a.branch))) {
  const k = keyOf(o, o.target_head);
  sets.set(k, Object.assign({}, sets.get(k) || {}, o.set));
}
const blocking = (v) => ["crit", "critical", "imp", "important"].includes(String(v || "").trim().toLowerCase());
const files = new Map(), classes = new Map();
const flag = (map, key, head) => { if (!map.has(key)) map.set(key, new Set()); map.get(key).add(head); };
for (const o of rows) {
  if (o.kind !== "finding") continue;
  const head = reviewedAt(o.head);
  if (!head) continue;
  const eff = Object.assign({}, o, sets.get(keyOf(o, o.head)) || {});
  if (eff.pre_existing === true || !(blocking(o.severity) || blocking(eff.severity))) continue;
  const file = String(o.file || "").trim(), cls = String(eff.class || "").trim();
  if (file && !/^\(.*\)$/.test(file)) flag(files, file, head);
  if (cls && cls !== "unattributed" && !cls.startsWith("new:")) flag(classes, cls, head);
}
const out = [];
const emit = (kind, map, keep) => {
  for (const [key, heads] of map) if (heads.size >= 3 && keep(key)) out.push(kind + ":" + key + " " + [...heads].join(","));
};
emit("file", files, () => true);
if ([...classes.values()].some((h) => h.size >= 3)) {
  const known = new Set(JSON.parse(fs.readFileSync(e.KNOWN, "utf8")).classes.map((c) => c.id));
  emit("class", classes, (id) => known.has(id));
}
process.stdout.write(out.join("\n"));
'
}

state_sha() {
    { [ -f "$1" ] && [ ! -L "$1" ]; } || return 1
    _ss="$(sed -n '1p' "$1")" || return 1
    case "$_ss" in *[!0-9a-f]*|'') return 1 ;; esac
    { [ "${#_ss}" -eq 40 ] || [ "${#_ss}" -eq 64 ]; } || return 1
    git rev-parse --verify --quiet "$_ss^{commit}" 2>/dev/null
}

reviewed_head() {
    rr_phase reviewed-head
    _rh_head="$(state_sha "$head_state")" || return 1
    _rh_delta=""
    if [ -f "$delta_state" ] && [ ! -L "$delta_state" ]; then
        IFS= read -r _rh_delta < "$delta_state" 2>/dev/null || _rh_delta=""
    fi
    # swallow-ok: a missing or unreadable .head.prev is no candidate
    _rh_prev="$(state_sha "$prev_state")" || _rh_prev=""
    anchor_of "$_rh_head" "$_rh_delta" "$_rh_prev"
}

anchor_of() {
    _ao_head="$1" _ao_delta="$2" _ao_prev="$3"
    [ -n "$_ao_head" ] || return 1
    if head_reviewed "$_ao_head"; then
        printf '%s\n' "$_ao_head"
        return 0
    fi
    _ao_from="" _ao_to=""
    [ -z "$_ao_delta" ] || read -r _ao_from _ao_to _ <<EOF
$_ao_delta
EOF
    if [ -n "$_ao_from" ] && [ "$_ao_to" = "$_ao_head" ] \
        && _ao_from="$(git rev-parse --verify --quiet "$_ao_from^{commit}")" \
        && head_reviewed "$_ao_from"; then
        printf '%s\n' "$_ao_from"
        return 0
    fi
    [ -n "$_ao_prev" ] || return 1
    head_reviewed "$_ao_prev" || return 1
    printf '%s\n' "$_ao_prev"
}

head_reviewed() {
    [ "$(ledger_query avail "$1")" = "ok" ] && return 0
    _hr_line="$(bash "$SCRIPT_DIR/single-family.sh" 2>/dev/null)" || return 1
    _hr_mode="${_hr_line#mode=}"; _hr_mode="${_hr_mode%% *}"
    [ "$_hr_mode" = declared ] || return 1
    bash "$SCRIPT_DIR/floor-provenance.sh" --git-dir "$git_dir" --head "$1" --family "${_hr_line##*family=}" >/dev/null 2>&1 || return 1
    [ "$(ledger_query floorok "$1")" = "ok" ]
}

counter_lock() {
    lock_lib="$HIMMEL_ROOT/scripts/lib/shared-branch-lock.sh"
    if [ ! -f "$lock_lib" ]; then
        echo "review-round: counter lock library is missing at $lock_lib" >&2
        return 5
    fi
    lock_out=$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
        bash "$lock_lib" acquire-wait "." "$branch" "review-round" 10 300 2>&1)
    lock_rc=$?
    [ -z "$lock_out" ] || printf '%s\n' "$lock_out" >&2
    if [ "$lock_rc" -ne 0 ]; then
        echo "review-round: cannot acquire the counter lock for $branch (rc=$lock_rc)" >&2
        return 5
    fi
    lock_owner=$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" status "." "$branch" 2>/dev/null || true)
    if ! printf '%s' "$lock_owner" | grep -q '^{"pid":'; then  # pipefail-ok: bounded small input, see comment above
        echo "review-round: counter lock holder state for $branch is missing or unreadable — refusing" >&2
        return 5
    fi
    return 0
}

snap_list=(round "$state" free "$free_state" scope "$scope_state" head "$head_state" prev "$prev_state" delta "$delta_state" cired "$cired_state" verdicts "$verdict_state" size0 "$size0_state")
snap_node() {
    node -e '
const fs = require("fs"), crypto = require("crypto");
const [mode, ...a] = process.argv.slice(1);
const enc = (p) => { try { return "=" + fs.readFileSync(p).toString("base64"); } catch (err) { if (err.code === "ENOENT") return "absent"; throw err; } };
const parse = (p) => {
  const lines = fs.readFileSync(p, "utf8").split("\n");
  if (lines[0] !== "start-snapshot 1") throw new Error("not a snapshot");
  const s = { head: "", pid: "", time: "", continued: "0", id: "", ledger: "", answer: null, files: [] };
  for (const l of lines.slice(1)) {
    if (!l) continue;
    const sp = l.indexOf(" ");
    const k = sp < 0 ? l : l.slice(0, sp), v = sp < 0 ? "" : l.slice(sp + 1);
    if (k === "file") {
      const [n, b, af] = v.split(" ");
      if (!n || !b || !af) throw new Error("bad file line");
      s.files.push({ n, b, af });
    } else if (k in s && k !== "files") s[k] = v;
    else throw new Error("bad key");
  }
  if (!/^[0-9a-f]{40}([0-9a-f]{24})?$/.test(s.head) || !/^[0-9]+$/.test(s.time) || !/^[01]$/.test(s.continued) || !s.files.length) throw new Error("bad snapshot");
  if ((s.id && !/^[0-9a-f]{32}$/.test(s.id)) || (s.ledger && !/^[0-9]+ [0-9a-f]{64}$/.test(s.ledger))) throw new Error("bad snapshot");
  return s;
};
const dump = (s) => ["start-snapshot 1", "head " + s.head, "pid " + s.pid, "time " + s.time, "continued " + s.continued]
  .concat(s.id ? ["id " + s.id] : [], s.ledger ? ["ledger " + s.ledger] : [])
  .concat(s.answer === null ? [] : ["answer " + s.answer])
  .concat(s.files.map((f) => ["file", f.n, f.b, f.af].join(" "))).join("\n") + "\n";
const list = (rest) => { const m = new Map(); for (let i = 0; i + 1 < rest.length; i += 2) m.set(rest[i], rest[i + 1]); return m; };
const at = (m, n) => { if (!m.has(n)) throw new Error("unknown file " + n); return m.get(n); };
const live = (fs_) => fs_.filter((f) => f.n !== "from");
try {
  if (mode === "before") {
    const [out, head, pid, time, ledger, ...rest] = a;
    const s = { head, pid, time, continued: "0", id: crypto.randomBytes(16).toString("hex"), ledger: "", answer: null, files: [] };
    let lb = null;
    try { lb = fs.readFileSync(ledger); } catch (err) { if (err.code === "ENOENT") lb = Buffer.alloc(0); }
    if (lb) s.ledger = lb.length + " " + crypto.createHash("sha256").update(lb).digest("hex");
    for (const [n, p] of list(rest)) s.files.push({ n, b: enc(p), af: "-" });
    fs.writeFileSync(out, dump(s), { flag: "wx" });
  } else if (mode === "after") {
    const [snap, out, answer, ...rest] = a;
    const s = parse(snap), m = list(rest);
    for (const f of s.files) f.af = enc(at(m, f.n));
    s.answer = answer;
    fs.writeFileSync(out, dump(s), { flag: "wx" });
  } else if (mode === "continue") {
    const [snap, out, pid] = a;
    const s = parse(snap);
    s.pid = pid; s.continued = "1";
    fs.writeFileSync(out, dump(s), { flag: "wx" });
  } else if (mode === "read") {
    const s = parse(a[0]);
    const r = s.files.find((f) => f.n === "round");
    const spent = r && r.af !== "-" && r.af !== r.b ? "1" : "0";
    process.stdout.write([s.head, s.pid, s.time, s.continued, s.answer === null ? "0" : "1", s.answer || "", s.id, s.ledger, spent].join("\n") + "\n");
  } else if (mode === "bytes") {
    const [snap, n, which] = a;
    const f = parse(snap).files.find((x) => x.n === n);
    if (!f || (which !== "b" && which !== "af")) process.exit(3);
    const v = f[which];
    if (v === "absent") process.exit(4);
    if (v[0] !== "=") process.exit(3);
    process.stdout.write(Buffer.from(v.slice(1), "base64"));
  } else if (mode === "check-resume") {
    const [snap, t, ...rest] = a;
    const s = parse(snap), m = list(rest);
    const tb = t ? "=" + Buffer.from(t + "\n").toString("base64") : "absent";
    let ok = true;
    for (const f of live(s.files)) {
      const c = enc(at(m, f.n));
      if (c !== f.af && c !== f.b && !(f.n === "head" && c === tb)) ok = false;
    }
    process.stdout.write(ok ? "ok" : "moved");
  } else if (mode === "refund") {
    const [snap, t, ...rest] = a;
    const s = parse(snap), m = list(rest);
    const tb = t ? "=" + Buffer.from(t + "\n").toString("base64") : "absent";
    for (const f of live(s.files)) {
      const p = at(m, f.n), want = f.n === "head" ? tb : f.b;
      if (enc(p) === want) continue;
      if (want === "absent") { fs.rmSync(p, { force: true }); continue; }
      const tmp = p + ".tmp." + process.pid;
      fs.writeFileSync(tmp, Buffer.from(want.slice(1), "base64"));
      fs.renameSync(tmp, p);
    }
  } else if (mode === "check") {
    const [snap, ...rest] = a;
    const s = parse(snap), m = list(rest);
    let after = true, allowed = true;
    for (const f of live(s.files)) {
      const c = enc(at(m, f.n));
      if (c !== f.af) after = false;
      if (c !== f.af && c !== f.b) allowed = false;
    }
    process.stdout.write(after ? "after" : allowed ? "allowed" : "moved");
  } else if (mode === "restore") {
    const [snap, ...rest] = a;
    const s = parse(snap), m = list(rest);
    for (const f of live(s.files)) {
      const p = at(m, f.n);
      if (enc(p) === f.b) continue;
      if (f.b === "absent") { fs.rmSync(p, { force: true }); continue; }
      const tmp = p + ".tmp." + process.pid;
      fs.writeFileSync(tmp, Buffer.from(f.b.slice(1), "base64"));
      fs.renameSync(tmp, p);
    }
  } else process.exit(2);
} catch (err) { process.exit(3); }
' "$@"
}

snap_load() {
    { [ -e "$snap_state" ] || [ -L "$snap_state" ]; } || return 1
    { [ -f "$snap_state" ] && [ ! -L "$snap_state" ]; } || return 5
    _sl="$(snap_node read "$snap_state")" || return 5
    { read -r snap_head; read -r snap_pid; read -r snap_time; read -r snap_continued; read -r snap_complete; read -r snap_answer
      read -r snap_id; read -r snap_ledger; read -r snap_spent; } <<EOF
$_sl
EOF
    case "$snap_pid" in *[!0-9]*) snap_pid="" ;; esac
    return 0
}

snap_starter() {
    if [ -z "$snap_pid" ]; then echo unknown
    elif [ "$snap_pid" = "$rr_caller" ]; then echo caller
    elif kill -0 "$snap_pid" 2>/dev/null; then echo alive
    else echo ended
    fi
}

snap_young() {
    _sy_age=$(( $(date +%s) - snap_time ))
    [ "$_sy_age" -lt "$snap_wait" ] || return 1
    snap_left=$(( (snap_wait - _sy_age + 59) / 60 ))
}

snap_write() {
    _sw_tmp="$snap_state.tmp.$$"
    rm -f "$_sw_tmp"
    _sw_mode="$1"
    shift
    case "$_sw_mode" in
        before) snap_node before "$_sw_tmp" "$@" ;;
        *) snap_node "$_sw_mode" "$snap_state" "$_sw_tmp" "$@" ;;
    esac && mv "$_sw_tmp" "$snap_state" && return 0  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
    rm -f "$_sw_tmp"
    return 5
}

restore_snapshot() {
    _rs="$(snap_node check "$snap_state" "${snap_list[@]}")" || return 5
    case "$_rs" in
        after|allowed)
            snap_node restore "$snap_state" "${snap_list[@]}" || return 5
            rm -f "$snap_state" || return 5
            return 0 ;;
        moved)
            echo "review-round: a round file on $branch changed after the round at $snap_head started (a grant), so that round stays counted and its snapshot is dropped" >&2
            rm -f "$snap_state" || return 5
            return 1 ;;
    esac
    return 5
}

gb_view() {
    LEDGER="$ledger_file" BRANCH="$branch" HEAD_="$1" OFFSET="$2" FP="$3" EVIDENCE="$4" \
        OUTAGE="$outage_state" K="$UNANSWERED_GIVEBACK_MAX" node -e '
const fs = require("fs"), crypto = require("crypto"), e = process.env;
let buf, lines = [];
try { buf = fs.readFileSync(e.LEDGER); } catch (err) { if (err.code !== "ENOENT") process.exit(2); buf = Buffer.alloc(0); }
try { lines = fs.readFileSync(e.OUTAGE, "utf8").split("\n").filter(Boolean).map((l) => l.split(" ")); } catch (err) { if (err.code !== "ENOENT") process.exit(2); }
const L0 = buf.length, K = Number(e.K);
const FAIL = new Set(["timeout", "quota-5h", "quota-long", "rate-limit", "auth", "http-4xx", "http-5xx", "upstream-error",
  "hermes-gateway-down", "empty-response", "malformed-output", "panel-deadline", "record-failed",
  "codex-dispatch-refused"]);
const failing = (r) => FAIL.has(r) || /^generic-rc-[0-9]+$/.test(r);
const critic = (m) => !["claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv", "critic-panel"].includes(m);
const isAnswer = (o) => critic(o.model) && ((o.kind === "avail" && o.status === "ok") || o.kind === "finding");
const head = String(e.HEAD_).toLowerCase();
const at = (h) => { h = String(h || "").toLowerCase(); return h.length >= 7 && head.startsWith(h); };
const ev = new Set(String(e.EVIDENCE || "").split("\n").filter((x) => {
  const i = x.indexOf(":"); return i > 0 && critic(x.slice(0, i)) && failing(x.slice(i + 1)); }));
const offset = /^[0-9]+$/.test(e.OFFSET || "") ? Number(e.OFFSET) : -1;
let answered = 0, fresh = 0, E = 0, done = -1;
const needle = Buffer.from(e.BRANCH);
for (let i = buf.indexOf(needle); i >= 0; i = buf.indexOf(needle, i + 1)) {
  const s = buf.lastIndexOf(0x0a, i) + 1;
  if (s === done) continue;
  done = s;
  const n = buf.indexOf(0x0a, i), end = n < 0 ? L0 : n + 1;
  let o = null;
  try { o = JSON.parse(buf.subarray(s, n < 0 ? L0 : n).toString("utf8")); } catch (err) { continue; }
  if (!o || o.branch !== e.BRANCH) continue;
  if (isAnswer(o)) { E = end; if (at(o.head)) answered = 1; }
  if (offset >= 0 && s >= offset && o.kind === "avail" && o.status === "unavailable" && at(o.head)
      && critic(o.model) && failing(String(o.reason || "")) && ev.has(o.model + ":" + o.reason)) fresh = 1;
  i = end - 1;
}
const need = new Set([L0]);
if (offset >= 0 && offset <= L0) need.add(offset);
for (const f of lines) if (/^[0-9]+$/.test(f[0] || "") && Number(f[0]) <= L0) need.add(Number(f[0]));
const dig = new Map(), h = crypto.createHash("sha256");
let pos = 0;
for (const p of [...need].sort((x, y) => x - y)) { h.update(buf.subarray(pos, p)); pos = p; dig.set(p, h.copy().digest("hex")); }
let count = 0;
for (const f of lines) {
  if (f.length !== 6 || !/^[0-9]+$/.test(f[0]) || Number(f[0]) > L0 || dig.get(Number(f[0])) !== f[1]) { count = K; break; }
  if (Number(f[0]) >= E) count++;
}
const identity = offset >= 0 && offset <= L0 && dig.get(offset) === e.FP ? 1 : 0;
process.stdout.write(["identity " + identity, "answered " + answered, "fresh " + fresh, "evidence " + (ev.size ? 1 : 0),
  "outage " + count, "L0 " + L0, "fp " + dig.get(L0)].join("\n") + "\n");
'
}

snap_before_sha() {
    _sb="$(snap_node bytes "$snap_state" "$1" b)" || return 1
    _sb="${_sb%%$'\n'*}"
    case "$_sb" in *[!0-9a-f]*|'') return 1 ;; esac
    { [ "${#_sb}" -eq 40 ] || [ "${#_sb}" -eq 64 ]; } || return 1
    git rev-parse --verify --quiet "$_sb^{commit}" 2>/dev/null
}

give_back_check() {
    gb_head="$1"
    case "$snap_rc" in
        1) gb_why="there is no round snapshot at $gb_head"; return 8 ;;
        0) ;;
        *) gb_why="cannot read the round snapshot $snap_state"; return 8 ;;
    esac
    [ "$snap_head" = "$gb_head" ] || { gb_why="the round snapshot is at $snap_head, not $gb_head"; return 8; }
    [ "$snap_complete" = 1 ] || { gb_why="the round snapshot at $gb_head is incomplete"; return 8; }
    { [ -n "$snap_id" ] && [ -n "$snap_ledger" ]; } || { gb_why="the round snapshot at $gb_head has no id or ledger key"; return 8; }
    [ "$snap_spent" = 1 ] || { gb_why="the start at $gb_head spent no round"; return 8; }
    case "$(snap_starter)" in
        unknown) gb_why="no start caller is recorded for the round on $gb_head"; return 8 ;;
        alive) gb_why="the round on $gb_head is still running (start by pid $snap_pid)"; return 8 ;;
        caller) _gb_wait="$snap_continued" ;;
        *) _gb_wait=1 ;;
    esac
    if [ "$_gb_wait" = 1 ] && snap_young; then gb_why="a dead round at $gb_head is younger than two hours ($snap_left min left)"; return 8; fi
    # swallow-ok: an unreadable round file reads as moved, which refuses
    _gb_files="$(snap_node check "$snap_state" "${snap_list[@]}")" || _gb_files=moved
    [ "$_gb_files" != moved ] || { gb_why="a round file on $branch changed after the round at $gb_head started (a grant)"; return 8; }
    { [ ! -e "$outage_state" ] && [ ! -L "$outage_state" ]; } || { [ -f "$outage_state" ] && [ ! -L "$outage_state" ] && [ -r "$outage_state" ]; } \
        || { gb_why="cannot read $outage_state"; return 8; }
    _gb_ev="$(printf '%s\n' ${evidence_args[@]+"${evidence_args[@]}"})"
    _gb_view="$(gb_view "$gb_head" "${snap_ledger%% *}" "${snap_ledger#* }" "$_gb_ev")" \
        || { gb_why="cannot read the panel ledger or $outage_state"; return 8; }
    _gb_get() { printf '%s\n' "$_gb_view" | sed -n "s/^$1 //p"; }
    gb_L0="$(_gb_get L0)" gb_fp="$(_gb_get fp)" gb_n="$(_gb_get outage)"
    [ "$(_gb_get identity)" = 1 ] || { gb_why="the ledger changed since the round started (its first ${snap_ledger%% *} bytes differ), so no failure row can be shown to come from this round"; return 8; }
    [ "$(_gb_get answered)" = 0 ] || { gb_why="a critic answered at $gb_head"; return 8; }
    [ "$(_gb_get evidence)" = 1 ] || { gb_why="this run reported no external critic failure with a provider-failure reason"; return 8; }
    [ "$(_gb_get fresh)" = 1 ] || { gb_why="no external critic failure row this run reported was written in this round"; return 8; }
    [ "$gb_n" -lt "$UNANSWERED_GIVEBACK_MAX" ] || { gb_why="the outage bound ($UNANSWERED_GIVEBACK_MAX given-back rounds) is reached, so the round counts"; return 8; }
    gb_R="$(snap_node bytes "$snap_state" round af)" || { gb_why="cannot read the round the start at $gb_head spent"; return 8; }
    gb_R="${gb_R%%$'\n'*}"
    # swallow-ok: a missing or unreadable before-file is no candidate for the target
    _gb_h="$(snap_before_sha head)" || _gb_h=""
    _gb_p="$(snap_before_sha prev)" || _gb_p=""
    _gb_d="$(snap_node bytes "$snap_state" delta b)" || _gb_d=""
    # swallow-ok: no answered head in the before-files removes .head
    gb_T="$(anchor_of "$_gb_h" "${_gb_d%%$'\n'*}" "$_gb_p")" || gb_T=""
    return 0
}

charged_line() {
    gb_line=""
    [ -n "${snap_id:-}" ] || return 0
    { [ ! -e "$outage_state" ] && [ ! -L "$outage_state" ]; } && return 0
    { [ -f "$outage_state" ] && [ ! -L "$outage_state" ]; } || return 5
    gb_line="$(awk -v k="$snap_id" '$3 == k { print; exit }' "$outage_state")" || return 5
    return 0
}
charged_refuse() {
    if ! charged_line; then
        echo "review-round: cannot read $outage_state, so a charged give-back cannot be ruled out - refusing $1" >&2
        return 0
    fi
    [ -n "$gb_line" ] || return 1
    echo "review-round: the give-back on $snap_head for $branch is charged but unfinished - re-run review-round.sh abort --unanswered --branch $branch --head $snap_head" >&2
    return 0
}

# shellcheck disable=SC2016  # JavaScript template fields are literal here
judge_class_check() {
    VERDICT_DIR="$5" HISTORY="$verdict_state" CANDIDATE="$1" WANT="$2" SIGNED="$3" ALT="${4:-}" NEW="${6:-}" node -e '
const fs = require("fs"), path = require("path"), cp = require("child_process"), crypto = require("crypto"), e = process.env;
// A layer-decision counts only from a record whose mac verified; the
// bash side hands over qid/name:sha256 of the bytes it verified, and the record
// read here must hash to the same bytes (no window between verify and read).
const signed = new Set((e.SIGNED || "").split(" ").filter(Boolean));
const allowed = new Set(["option-parsing", "cwd-indirection", "shell-parsing", "tool-defaults", "reader-allowlist", "other"]);
const seg = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const writerOk = (line) => {
  const m = /^writer-session: (t3:)?([^]*)$/.exec(line || "");
  if (!m) return false;
  if (!m[1]) return /^[A-Za-z0-9-]+$/.test(m[2]);
  return m[2].length <= 256 && !/\.\.|%2[ef]|%5c|%00/i.test(m[2]) && /^[A-Za-z0-9](?:[A-Za-z0-9._:-]|%[0-9A-Fa-f]{2})*$/.test(m[2]);
};
const candidates = e.CANDIDATE.split(" ").map(r => r.split("/")[0]);
const records = (qid) => {
  const dir = path.join(e.VERDICT_DIR, qid);
  if (!seg.test(qid) || !fs.lstatSync(dir).isDirectory() || fs.lstatSync(dir).isSymbolicLink()) throw Error("invalid history qid " + qid);
  return fs.readdirSync(dir).filter(n => n.endsWith(".md")).map(n => {
    const file = path.join(dir, n), name = n.slice(0, -3);
    const stat = fs.lstatSync(file);
    if (!stat.isFile() || stat.isSymbolicLink()) throw Error("invalid history file " + file);
    const bytes = fs.readFileSync(file);
    const lines = bytes.toString("utf8").split("\n");
    const isSigned = signed.has(`${qid}/${name}:${crypto.createHash("sha256").update(bytes).digest("hex")}`);
    if (!seg.test(name) || lines[0] !== `# VERDICT ${qid} - ${name}` || lines[1] || lines[4] || lines[6]
        || !writerOk(lines[2])
        || !/^written-at: \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(lines[3]) || lines[5] !== "## Verdict") throw Error("invalid history record " + file);
    const verdict = /^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/.exec(lines[7]);
    if (!verdict) throw Error("invalid history verdict " + file);
    const evidence = lines.slice(8);
    const fields = evidence.filter(l => l.startsWith("class:"));
    let classes = [];
    if (verdict[1] === "NO-GO" && fields.length) {
      classes = fields[0].slice(6).trim().split(",").map(s => s.trim());
      if (fields.length !== 1 || classes.some(c => !allowed.has(c))) throw Error("invalid history class " + file);
    }
    return { head: verdict[2], nogo: verdict[1] === "NO-GO", classes,
      scope: evidence.some(l => /^delta-(scope|from): /.test(l)),
      noop: evidence.some(l => l === "delta: no-op"),
      // A layer-decision line that lacks the layer keyword is not honoured; say so.
      malformed: evidence.some(l => /^layer-decision:/.test(l) && !/^layer-decision: (text|os|classifier|accept)\s+\S.*$/.test(l)),
      decision: isSigned && evidence.some(l => /^layer-decision: (text|os|classifier|accept)\s+\S.*$/.test(l)) };
  });
};
try {
  const candidateRecords = candidates.flatMap(records);
  // A NO-GO on a test- or comment-only descendant counts as bound to WANT.
  const alt = new Set((e.ALT || "").split(" ").filter(Boolean));
  const current = candidateRecords.filter(r => r.nogo && (r.head === e.WANT || alt.has(r.head)));
  const roundGo = candidateRecords.filter(r => !r.nogo && e.NEW && r.head === e.NEW && !r.scope && !r.noop);
  if (current.some(r => r.decision) || roundGo.some(r => r.decision)) process.exit(0);
  const classes = new Set(current.flatMap(r => r.classes));
  const prior = [];
  let history = "";
  try { history = fs.readFileSync(e.HISTORY, "utf8"); } catch (err) { if (err.code !== "ENOENT") throw err; }
  for (const line of history.split("\n").filter(Boolean)) {
    const [head, , record] = line.split(" ");
    if (!record || !/^[0-9a-f]{40}$/.test(head)) throw Error("invalid consumed verdict history");
    if (record.startsWith("round-grant/")) continue;
    if (head !== e.WANT) prior.push(...records(record.split("/")[0]).filter(r => r.nogo && r.head === head));
  }
  for (const r of candidateRecords) {
    if (!r.nogo || r.head === e.WANT || alt.has(r.head)) continue;
    // Only a clean exit 1 means "not an ancestor"; a git error
    // (128: missing or shallow history), a spawn error or a signal keeps the
    // record, so an unreadable history never drops an earlier NO-GO.
    const anc = cp.spawnSync("git", ["merge-base", "--is-ancestor", r.head, e.WANT]);
    if (anc.status === 1) continue;
    if (anc.status !== 0) console.error(`review-round: ancestry check could not run for ${r.head} (${anc.error ? anc.error.message : anc.signal || "git exit " + anc.status}) - keeping its NO-GO record`);
    prior.push(r);
  }
  const repeated = [...new Set(prior.flatMap(r => r.classes).filter(c => classes.has(c)))];
  if (repeated.length) {
    const lacks = current.some(r => r.malformed) || roundGo.some(r => r.malformed) ? " - a layer-decision line is present but lacks a layer keyword, so it is not honoured" : "";
    console.error(`review-round: repeated NO-GO class ${repeated.join(", ")} across heads of this PR - delta round refused; record layer-decision: text|os|classifier|accept <reason> in the candidate evidence${lacks}`);
    process.exit(8);
  }
} catch (err) {
  console.error("review-round: cannot read class history - delta round refused: " + err.message);
  process.exit(8);
}
'
}

record_binds() {
    [ -z "$1" ] || return 1
    _rb_branch_form=0
    case "$2" in
        'pr: '[1-9]*) ;;
        'branch: '*) [ "${4:-}" = prepr ] && [ "${2#branch: }" = "$branch" ] || return 1
                     _rb_branch_form=1 ;;
        *) return 1 ;;
    esac
    if [ "$_rb_branch_form" -eq 0 ]; then
        case "${2#pr: }" in *[!0-9]*) return 1 ;; esac
        case "$3" in 'branch: '*) [ "${3#branch: }" = "$branch" ] || return 1 ;; esac
    fi
    if [ -z "$pr_want" ]; then
        # shellcheck source=scripts/lib/timeout-bin.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
        _rb_rc=0
        pr_want="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr list --head "$branch" --state open \
            --json number -q '.[].number' 2>/dev/null)" || _rb_rc=1
        if [ "$_rb_rc" -ne 0 ]; then pr_want=""; fi
        if [ "$_rb_rc" -eq 0 ] && [ -z "$pr_want" ]; then pr_none=1; fi
        case "$pr_want" in ''|0*|*[!0-9]*)
            if [ "$_rb_branch_form" -eq 0 ] || [ -z "${pr_none:-}" ]; then
                echo "review-round: cannot resolve the one open PR for $branch (gh pr list --head) - no judge record is honoured" >&2
            fi
            pr_want="-" ;;
        esac
    fi
    if [ "$_rb_branch_form" -eq 1 ]; then
        [ -n "${pr_none:-}" ]
        return
    fi
    [ "${2#pr: }" = "$pr_want" ]
}

pr_repo_nwo() {
    local LC_ALL=C pr_nwo own_nwo
    pr_nwo="$(_origin_nwo .)" && [ -n "$pr_nwo" ] || return 0
    own_nwo="$(_origin_nwo "$HIMMEL_ROOT")" || own_nwo=""
    [ "$(printf '%s' "$pr_nwo" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$own_nwo" | tr '[:upper:]' '[:lower:]')" ] || return 0
    printf '%s\n' "$pr_nwo"
}
_origin_nwo() {
    local url nwo
    url="$(git -C "$1" remote get-url origin 2>/dev/null)" || return 1
    nwo="$(printf '%s' "$url" | sed -nE 's#^(https?://([^/@]+@)?[^/]+/|ssh://([^/@]+@)?[^/]+/|[^/@:]+@[^/:]+:)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$#\4#p')"
    printf '%s\n' "${nwo%.git}"
}

# shellcheck disable=SC2016  # JavaScript source is literal here
verdict_select() {
    VS_DIR="$1" VS_WANT="$2" VS_MODE="$3" node -e '
const fs = require("fs"), path = require("path"), e = process.env;
const seg = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const nogo = /^\*\*NO-GO\*\* for head `([0-9a-f]{40})`\.?$/;
const want = Buffer.from(e.VS_WANT || "");
let top;
try { top = fs.readdirSync(e.VS_DIR); } catch (_) { process.exit(2); }
const out = [], heads = new Set();
let probe = "";
for (const q of top) {
  if (q.startsWith(".")) continue;
  const qdir = path.join(e.VS_DIR, q);
  let names;
  const plain = seg.test(q);
  try {
    if (!fs.statSync(qdir).isDirectory()) continue;
    names = fs.readdirSync(qdir);
  } catch (_) { if (plain) out.push("S " + q); continue; }
  let named = false;
  for (const n of names) {
    if (n.startsWith(".") || !n.endsWith(".md")) continue;
    const f = path.join(qdir, n);
    let buf;
    try {
      if (!fs.lstatSync(f).isFile()) { named = true; continue; }
      buf = fs.readFileSync(f);
    } catch (_) { named = true; continue; }
    if (buf.length === 0 || buf.includes(0)) { named = true; continue; }
    if (buf.includes(want) || (buf.includes(13) && buf.toString("latin1").replace(/\r/g, "").includes(e.VS_WANT))) named = true;
    if (e.VS_MODE === "nogo" && plain) {
      const l8 = buf.toString("latin1").split("\n")[7];
      const m = l8 === undefined ? null : nogo.exec(l8.replace(/\r/g, ""));
      if (m && m[1] !== e.VS_WANT) { out.push("N " + q + " " + m[1]); heads.add(m[1]); }
    }
    if (!probe && plain && seg.test(n.slice(0, -3))) probe = q + "/" + n;
  }
  if (named && plain) out.push("S " + q);
}
for (const h of heads) out.push("H " + h);
if (probe) out.push("P " + probe);
if (out.length) process.stdout.write(out.join("\n") + "\n");
'
}

verdict_skip() {
    case "$1" in [ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789]*) ;; *) return 1 ;; esac
    case "$1" in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) return 1 ;; esac
    case " $2 " in *" $1 "*) return 1 ;; esac
}

verdict_sel_read() {
    sel="" vs_heads="" vs_probe=""
    while read -r vs_k vs_q vs_h; do
        case "$vs_k" in
            S) sel="$sel $vs_q" ;;
            H) vs_heads="$vs_heads$vs_q
" ;;
            P) vs_probe="$vs_q" ;;
        esac
    done <<EOF
$1
EOF
}

verdict_sel_descendants() {
    vs_crc=0
    [ -n "$vs_heads" ] || return 0
    vs_types="$(printf '%s' "$vs_heads" | git cat-file --batch-check)" || vs_crc=$?
    [ "$vs_crc" -eq 0 ] || return 1
    vs_keep=""
    while read -r vs_sha vs_type _; do
        case "$vs_type" in
            commit|tag) git merge-base --is-ancestor "$1" "$vs_sha" 2>/dev/null && vs_keep="$vs_keep $vs_sha " ;;
        esac
    done <<EOF
$vs_types
EOF
    while read -r vs_k vs_q vs_h; do
        [ "$vs_k" = N ] || continue
        case "$vs_keep" in *" $vs_h "*) sel="$sel $vs_q" ;; esac
    done <<EOF
$2
EOF
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
judge_nogo_record() (
    rr_phase judge-nogo
    want="$1"
    lib="$HIMMEL_ROOT/scripts/lib"
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    . "$lib/handover-path.sh" 2>/dev/null || exit 1
    # shellcheck source=/dev/null
    # shellcheck disable=SC1091
    . "$lib/go-gate.sh" 2>/dev/null || exit 1
    root="$(go_resolve_root "$HIMMEL_ROOT")" && [ -n "$root" ] || exit 1
    scope="$(go_verdict_scope "$HIMMEL_ROOT" "$(pr_repo_nwo)")" && [ -n "$scope" ] || exit 1
    dir="$root"
    [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    for seg in "${scope%%/*}" "${scope#*/}" verdicts; do
        dir="$dir/$seg"
        [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    done
    vs_out="$(verdict_select "$dir" "$want" nogo)"; vs_rc=$?
    if [ "$vs_rc" -ne 0 ]; then
        echo "review-round: verdict selection failed (rc $vs_rc) - the judge record is refused" >&2
        exit 8
    fi
    verdict_sel_read "$vs_out"
    if ! verdict_sel_descendants "$want" "$vs_out"; then
        echo "review-round: verdict selection failed (cat-file rc $vs_crc) - the judge record is refused" >&2
        exit 8
    fi
    if [ -d "$git_dir/cr-review-rounds" ]; then
        vs_scan=0
        grep -rqsF --include='*.verdicts' ' ./' "$git_dir/cr-review-rounds" 2>/dev/null || vs_scan=$?
        if [ "$vs_scan" -ne 1 ]; then
            echo "review-round: cannot scan $git_dir/cr-review-rounds (grep rc $vs_scan) - the judge record is refused" >&2
            exit 8
        fi
    fi
    if [ -e "$verdict_state" ] || [ -L "$verdict_state" ]; then
        vs_scan=0
        grep -qsF ' ./' "$verdict_state" 2>/dev/null || vs_scan=$?
        if [ "$vs_scan" -ne 1 ]; then
            echo "review-round: cannot read $verdict_state for class history - delta round refused" >&2
            exit 8
        fi
    fi
    if [ -n "$vs_probe" ] && ! go_verdict_snapshot "$dir/$vs_probe"; then
        echo "review-round: cannot snapshot a verdict record ($vs_probe) - the judge record is refused" >&2
        exit 8
    fi
    pr_want=""
    re_written='^written-at: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    hits="" check_hits="" signed="" alt="" go_signed="" go_pend=""
    go_tab="$(printf '\t')"
    for qdir in "$dir"/*/; do
        qdir="${qdir%/}"
        qid="${qdir##*/}"
        if [ ! -d "$qdir" ] || [ -L "$qdir" ]; then continue; fi
        case "$qid" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) continue ;; esac
        if verdict_skip "$qid" "$sel"; then continue; fi
        consumed=0 bound=""
        if [ -d "$git_dir/cr-review-rounds" ]; then
            scan=0
            grep -rqsF --include='*.verdicts' " $qid/" "$git_dir/cr-review-rounds" 2>/dev/null || scan=$?
            if [ "$scan" -eq 0 ]; then
                consumed=1
                local_scan=1
                if [ -e "$verdict_state" ] || [ -L "$verdict_state" ]; then
                    local_scan=0
                    grep -qsF " $qid/" "$verdict_state" 2>/dev/null || local_scan=$?
                fi
                [ "$local_scan" -ne 1 ] || continue
                if [ "$local_scan" -ne 0 ]; then
                    echo "review-round: cannot read $verdict_state for class history - delta round refused" >&2
                    exit 8
                fi
            elif [ "$scan" -ne 1 ]; then
                echo "review-round: cannot scan $git_dir/cr-review-rounds for a consumed $qid (grep rc $scan) - the judge record is refused" >&2
                exit 1
            fi
        fi
        hit="" bad=0 macbad=0 snapfail=0 go_pend=""
        for f in "$qdir"/*.md; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            if [ -L "$f" ] || [ ! -f "$f" ]; then bad=1; break; fi
            name="${f##*/}"; name="${name%.md}"
            case "$name" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) bad=1; break ;; esac
            if ! go_verdict_snapshot "$f"; then snapfail=1; bad=1; break; fi
            snap=$GO_VERDICT_SNAP
            l1="" l2="" l3="" l4="" l5="" l6="" l7="" l8="" l9="" l10="" l11=""
            { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3; IFS= read -r l4
              IFS= read -r l5; IFS= read -r l6; IFS= read -r l7; IFS= read -r l8
              IFS= read -r l9; IFS= read -r l10; IFS= read -r l11; } <<EOF_SNAP 2>/dev/null
$snap
EOF_SNAP
            if [ "$l1" != "# VERDICT $qid - $name" ] || [ -n "$l2$l5$l7" ] || [ "$l6" != "## Verdict" ] \
                || ! writer_session_line_ok "$l3" || ! [[ $l4 =~ $re_written ]]; then
                bad=1; break
            fi
            word="$(printf '%s\n' "$l8" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\1 \2/p')"
            [ -n "$word" ] || { bad=1; break; }
            mac_ok=0
            if go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name"; then mac_ok=1; else macbad=1; fi
            judged=""
            case "$word" in
                "NO-GO "[0-9a-f]*)
                    judged="${word#NO-GO }"
                    if [ "$judged" != "$want" ] && [ "$judged" != "${2:-}" ] && trivial_descendant "$want" "$judged"; then
                        case " $alt " in *" $judged "*) ;; *) alt="${alt:+$alt }$judged" ;; esac
                    else
                        judged=""
                    fi ;;
            esac
            if [ "$word" = "NO-GO $want" ] || { [ -n "$judged" ] && [ "$word" = "NO-GO $judged" ]; }; then
                [ -n "$hit" ] || hit="$qid/$name"
                if record_binds "$l9" "$l10" "$l11"; then
                    [ -n "$bound" ] || bound="$qid/$name"
                    if [ "$mac_ok" -eq 1 ]; then
                        snap_sha="$(printf '%s' "$snap" | _go_sha256)" && signed="${signed:+$signed }$qid/$name:$snap_sha"
                    fi
                fi
            fi
            case "$word" in
                "GO "[0-9a-f]*)
                    if [ "$mac_ok" -eq 1 ] && [ -z "$l9" ]; then
                        case "$l10" in
                            'pr: '*)
                                if snap_sha="$(printf '%s' "$snap" | _go_sha256)"; then
                                    go_pend="$go_pend$qid/$name:$snap_sha$go_tab$l10$go_tab$l11
"
                                fi ;;
                        esac
                    fi ;;
            esac
        done
        if [ "$bad" -eq 0 ] && [ -n "$hit" ] && [ -n "$go_pend" ]; then
            go_pr_save="$pr_want"
            while IFS="$go_tab" read -r go_rec go_l10 go_l11; do
                [ -n "$go_rec" ] || continue
                if record_binds "" "$go_l10" "$go_l11"; then go_signed="${go_signed:+$go_signed }$go_rec"; fi
            done <<EOF_GO
$go_pend
EOF_GO
            pr_want="$go_pr_save"
        fi
        [ "$snapfail" -eq 0 ] || check_hits="${check_hits:+$check_hits }$qid/unreadable"
        if [ "$bad" -eq 0 ] && [ -n "$hit" ]; then
            check_hits="${check_hits:+$check_hits }$hit"
            if [ "$consumed" -eq 0 ] && [ "$macbad" -eq 0 ] && [ -n "$bound" ]; then hits="${hits:+$hits }$bound"; fi
        fi
    done
    [ -n "$check_hits" ] || exit 1
    if [ -n "$go_signed" ] && [ -n "${2:-}" ]; then
        if go_vs="$(verdict_select "$dir" "$2" scope)"; then
            go_sel=""
            while read -r go_k go_q _; do
                [ "$go_k" != S ] || go_sel="$go_sel $go_q"
            done <<EOF_GS
$go_vs
EOF_GS
            if go_hn="$(head_nogo_scan "$dir" "$2" "$go_sel" "$scope")"; then
                case "$go_hn" in
                    "unreadable "*) echo "review-round: ${go_hn#unreadable } cannot be read whole - a GO layer-decision at $2 is not honoured" >&2 ;;
                    *) echo "review-round: ${go_hn#nogo } rules NO-GO for $2 - a GO layer-decision there is not honoured" >&2 ;;
                esac
            else
                signed="${signed:+$signed }$go_signed"
            fi
        else
            echo "review-round: cannot list the records naming $2 - a GO layer-decision there is not honoured" >&2
        fi
    fi
    judge_class_check "$check_hits" "$want" "$signed" "$alt" "$dir" "${2:-}" || exit 8
    [ "$pr_want" != "-" ] || exit 8
    [ -n "$hits" ] || exit 1
    printf '%s\n' "$hits"
)

round_grant_record() (
    rr_phase round-grant
    g_from="$1" g_to="$2"
    lib="$HIMMEL_ROOT/scripts/lib"
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    . "$lib/handover-path.sh" 2>/dev/null || exit 1
    # shellcheck source=/dev/null
    # shellcheck disable=SC1091
    . "$lib/go-gate.sh" 2>/dev/null || exit 1
    g_root="$(go_resolve_root "$HIMMEL_ROOT")" && [ -n "$g_root" ] || exit 1
    g_scope="$(go_verdict_scope "$HIMMEL_ROOT" "$(pr_repo_nwo)")" && [ -n "$g_scope" ] || exit 1
    g_dir="$g_root/${g_scope%%/*}/${g_scope#*/}/round-grants"
    [ -d "$g_dir" ] && [ ! -L "$g_dir" ] || exit 1
    g_re_written='^written-at: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    g_re_pr='^pr: [1-9][0-9]*$'
    g_re_reason='^reason: [^[:space:]]'
    g_re_mac='^mac: [0-9a-f]{64}$'
    for g_f in "$g_dir"/*-"${g_from:0:12}"-"${g_to:0:12}".md; do
        [ -f "$g_f" ] && [ ! -L "$g_f" ] || continue
        g_name="${g_f##*/}"; g_name="${g_name%.md}"
        case "$g_name" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) continue ;; esac
        go_verdict_snapshot "$g_f" || continue
        g_snap=$GO_VERDICT_SNAP
        g1="" g2="" g3="" g4="" g5="" g6="" g7="" g8="" g9=""
        { IFS= read -r g1; IFS= read -r g2; IFS= read -r g3; IFS= read -r g4
          IFS= read -r g5; IFS= read -r g6; IFS= read -r g7; IFS= read -r g8
          IFS= read -r g9; } <<EOF_GRANT 2>/dev/null
$g_snap
EOF_GRANT
        [ "$g1" = "# ROUND-GRANT $g_name" ] && writer_session_line_ok "$g2" && [[ $g3 =~ $g_re_written ]] \
            && [[ $g4 =~ $g_re_pr ]] && [ "$g5" = "branch: $branch" ] \
            && [ "$g6" = "from: $g_from" ] && [ "$g7" = "to: $g_to" ] \
            && [[ $g8 =~ $g_re_reason ]] && [[ $g9 =~ $g_re_mac ]] || continue
        g_hash="$(printf '%s' "$g_snap" | sed '$d' | _go_sha256)" || continue
        g_want="$(go_msg_mac himmel-round-grant-v1 "$g_scope|$g_name|$g_hash")" || continue
        [ "${g9#mac: }" = "$g_want" ] || { echo "review-round: round grant $g_name has a bad signature - ignored" >&2; continue; }
        if [ -e "$verdict_state" ] || [ -L "$verdict_state" ]; then
            g_scan=0
            grep -qsF " round-grant/$g_name" "$verdict_state" 2>/dev/null || g_scan=$?
            [ "$g_scan" -eq 1 ] || continue
        fi
        printf 'round-grant/%s\n' "$g_name"
        exit 0
    done
    exit 1
)

nogo_superseded_by_go() {
    local dir="$1" want="$2" scope="$3" nf="$4" sel="$5" only="${6:-}" rel nq nn npr gd gq nr gf gn gsha sset out
    NSG_SET="" NSG_GO=""
    rel="${nf#"$dir"/}"; nq="${rel%%/*}"; nn="${rel#*/}"; nn="${nn%.md}"
    go_verdict_snapshot "$nf" || return 1
    npr="$(printf '%s\n' "${GO_VERDICT_SNAP//$'\r'/}" | go_header_lines /dev/stdin | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)"
    [ -n "$npr" ] || return 1
    for gd in "$dir"/*/; do
        gq="${gd%/}"; gq="${gq##*/}"
        case "$gq" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*|go-pr-*|lane-pr*) continue ;; esac
        [ ! -L "${gd%/}" ] || continue
        if verdict_skip "$gq" "$sel"; then continue; fi
        nr="$(go_newest_real_go "${gd%/}" "$want" "$scope" "$npr")" || continue
        [ -n "$nr" ] && [ "${nr##* }" = single ] || continue
        gf="${nr#* }"; gf="${gf% *}"
        go_verdict_snapshot "$gf" || continue
        sset="$(go_supersede_from_snap "$GO_VERDICT_SNAP" "$gf")" || continue
        [ -n "$sset" ] || continue
        gn="${gf##*/}"; gn="${gn%.md}"
        gsha="$(printf '%s' "$GO_VERDICT_SNAP" | _go_sha256)" || continue
        case $'\n'"$only" in $'\n'|*$'\n'"$gq/$gn:$gsha"$'\n'*) ;; *) continue ;; esac
        out="$(go_nogo_after "$dir" "$npr" "$PWD" "$want" "$sset" "$scope")" || continue
        case $'\n'"$out" in
            *$'\n'"superseded $nq $nn $want "*)
                NSG_SET="$sset" NSG_GO="$gq/$gn:$gsha"
                return 0 ;;
        esac
    done
    return 1
}

head_nogo_scan() {
    local dir="$1" want="$2" sel="$3" scope="${4:-}" nf qid nl8
    for nf in "$dir"/*/*.md; do
        if [ ! -f "$nf" ] || [ -L "$nf" ]; then continue; fi
        qid="${nf#"$dir"/}"; qid="${qid%%/*}"
        if verdict_skip "$qid" "$sel"; then continue; fi
        if ! go_verdict_snapshot "$nf"; then
            printf 'unreadable %s\n' "${nf#"$dir"/}"
            return 0
        fi
        nl8=$(printf '%s' "$GO_VERDICT_SNAP" | sed -n '8p' | tr -d '\r')
        case "$nl8" in
            "**NO-GO** for head \`$want\`"|"**NO-GO** for head \`$want\`.")
                if [ -n "$scope" ] && nogo_superseded_by_go "$dir" "$want" "$scope" "$nf" "$sel"; then continue; fi
                printf 'nogo %s\n' "${nf#"$dir"/}"
                return 0 ;;
        esac
    done
    return 1
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
judge_scope_record() (
    rr_phase judge-scope
    from="$1" want="$2"
    lib="$HIMMEL_ROOT/scripts/lib"
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    . "$lib/handover-path.sh" 2>/dev/null || exit 1
    # shellcheck source=/dev/null
    # shellcheck disable=SC1091
    . "$lib/go-gate.sh" 2>/dev/null || exit 1
    root="$(go_resolve_root "$HIMMEL_ROOT")" && [ -n "$root" ] || exit 1
    scope="$(go_verdict_scope "$HIMMEL_ROOT" "$(pr_repo_nwo)")" && [ -n "$scope" ] || exit 1
    dir="$root"
    [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    for seg in "${scope%%/*}" "${scope#*/}" verdicts; do
        dir="$dir/$seg"
        [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    done
    re_written='^written-at: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    pr_want=""
    vs_out="$(verdict_select "$dir" "$want" scope)"; vs_rc=$?
    if [ "$vs_rc" -ne 0 ]; then
        echo "review-round: verdict selection failed (rc $vs_rc) - the scope round is refused" >&2
        exit 8
    fi
    verdict_sel_read "$vs_out"
    if [ -d "$git_dir/cr-review-rounds" ]; then
        vs_scan=0
        grep -rqsF --include='*.verdicts' ' ./' "$git_dir/cr-review-rounds" 2>/dev/null || vs_scan=$?
        if [ "$vs_scan" -ne 1 ]; then
            echo "review-round: cannot scan $git_dir/cr-review-rounds (grep rc $vs_scan) - the scope record is refused" >&2
            exit 8
        fi
    fi
    if [ -n "$vs_probe" ] && ! go_verdict_snapshot "$dir/$vs_probe"; then
        echo "review-round: $vs_probe cannot be read whole (unreadable, empty or NUL) - the scope round is refused" >&2
        exit 8
    fi
    if hn_out="$(head_nogo_scan "$dir" "$want" "$sel" "$scope")"; then
        case "$hn_out" in
            "unreadable "*) echo "review-round: ${hn_out#unreadable } cannot be read whole (unreadable, empty or NUL) - the scope round is refused" >&2 ;;
            *) echo "review-round: ${hn_out#nogo } rules NO-GO for $want - the scope round is refused" >&2 ;;
        esac
        exit 8
    fi
    for qdir in "$dir"/*/; do
        qdir="${qdir%/}"
        qid="${qdir##*/}"
        if [ ! -d "$qdir" ] || [ -L "$qdir" ]; then continue; fi
        case "$qid" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) continue ;; esac
        if verdict_skip "$qid" "$sel"; then continue; fi
        if [ -d "$git_dir/cr-review-rounds" ]; then
            scan=0
            grep -rqsF --include='*.verdicts' " $qid/" "$git_dir/cr-review-rounds" 2>/dev/null || scan=$?
            [ "$scan" -ne 0 ] || continue
            if [ "$scan" -ne 1 ]; then
                echo "review-round: cannot scan $git_dir/cr-review-rounds for a consumed $qid (grep rc $scan) - the scope record is refused" >&2
                exit 8
            fi
        fi
        hit="" bad=0
        for f in "$qdir"/*.md; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            if [ -L "$f" ] || [ ! -f "$f" ]; then bad=1; break; fi
            name="${f##*/}"; name="${name%.md}"
            case "$name" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) bad=1; break ;; esac
            if ! go_verdict_snapshot "$f"; then
                echo "review-round: ${f#"$dir"/} cannot be read whole (unreadable, empty or NUL) - the scope round is refused" >&2
                exit 8
            fi
            snap=$GO_VERDICT_SNAP
            l1="" l2="" l3="" l4="" l5="" l6="" l7="" l8="" l9="" l10="" l11=""
            { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3; IFS= read -r l4
              IFS= read -r l5; IFS= read -r l6; IFS= read -r l7; IFS= read -r l8
              IFS= read -r l9; IFS= read -r l10; IFS= read -r l11; } <<EOF_SNAP 2>/dev/null
$snap
EOF_SNAP
            if [ "$l1" != "# VERDICT $qid - $name" ] || [ -n "$l2$l5$l7" ] || [ "$l6" != "## Verdict" ] \
                || ! writer_session_line_ok "$l3" || ! [[ $l4 =~ $re_written ]]; then
                bad=1; break
            fi
            word="$(printf '%s\n' "$l8" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\1 \2/p')"
            [ -n "$word" ] || { bad=1; break; }
            if [ "$word" = "NO-GO $want" ]; then
                echo "review-round: ${f#"$dir"/} rules NO-GO for $want - the scope round is refused" >&2
                exit 8
            fi
            go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name" || { bad=1; break; }
            if [ -n "$hit" ] || [ "$word" != "GO $want" ]; then continue; fi
            if ! record_binds "" "$l10" "$l11"; then
                [ "$pr_want" != "-" ] || exit 8
                continue
            fi
            evidence="$(printf '%s\n' "$snap" | sed -n '9,$p')"
            n_from="$(printf '%s\n' "$evidence" | grep -cE '^delta-from: ')"
            n_from_ok="$(printf '%s\n' "$evidence" | grep -cFx "delta-from: $from")"
            n_scope="$(printf '%s\n' "$evidence" | grep -cE '^delta-scope: ')"
            if [ "$n_from" -eq 1 ] && [ "$n_from_ok" -eq 1 ] && [ "$n_scope" -eq 1 ]; then
                kind="$(printf '%s\n' "$evidence" | sed -nE 's/^delta-scope: (test-only|lint-only|merge-resolution)$/\1/p')"
                [ -z "$kind" ] || hit="$qid/$name $kind"
            fi
        done
        if [ "$bad" -ne 0 ] || [ -z "$hit" ]; then continue; fi
        if [ "${hit#* }" = "test-only" ]; then
            while IFS= read -r changed; do
                if ! test_path_p "$changed"; then
                    echo "review-round: scope record ${hit%% *} is test-only but $from..$want changes non-test path $changed - delta round refused" >&2
                    exit 8
                fi
            done <<EOF
$(git -c core.quotepath=off diff --no-renames --name-only "$from" "$want" 2>/dev/null)
EOF
        fi
        if [ "${hit#* }" = "merge-resolution" ] && ! merge_forward_shape "$from" "$want"; then
            echo "review-round: scope record ${hit%% *} is merge-resolution but $want is not a merge of the base into $from - delta round refused" >&2
            exit 8
        fi
        printf '%s\n' "$hit"
        exit 0
    done
    exit 1
)

outside_readings() {
    local paper="$1" hdr why
    grep -q '^outside-reading:' <<< "$paper" || return 1
    hdr="$(printf '%s' "$paper" | go_header_lines /dev/stdin)" || return 1
    if ! grep -qxE 'effort: (high|xhigh)' <<< "$hdr"; then
        echo "review-round: $2/$3 names outside readings but its judge did not read at high effort" >&2
        return 1
    fi
    why="$(go_verdict_route_id "$paper")" || why=none
    if [ "$why" = none ]; then
        echo "review-round: $2/$3 names outside readings but carries no route_id" >&2
        return 1
    fi
    if ! why="$(go_check_verdict_route "$paper" "$HIMMEL_ROOT" "$4" "$2" "" "$PWD")"; then
        printf 'review-round: %s/%s names outside readings but its route does not hold: %s\n' "$2" "$3" "$why" >&2
        return 1
    fi
    printf '%s\n' "$paper" | PAPER="$2/$3" TIP="$4" LEDGER="$git_dir/cr-critic-scores.jsonl" BRANCH="$branch" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" LINES="$SCRIPT_DIR/ledger-lines.js" node -e '
const fs = require("fs"), cp = require("child_process"), e = process.env;
const refuse = (why) => { console.error("review-round: " + e.PAPER + ": " + why); process.exit(1); };
const paper = fs.readFileSync(0, "utf8").replace(/\r/g, "").split("\n");
const named = paper.filter((l) => l.startsWith("outside-reading:"));
const pairs = named.map((l) => /^outside-reading: ([0-9a-f]{40}) ([^\s"\\]+)$/.exec(l));
if (pairs.includes(null)) refuse("a line is not of the form outside-reading: <full head> <branch it was read under>");
const heads = [...new Set(pairs.map((p) => p[1]))];
if (heads.length < 3) refuse(heads.length + " different head(s) named as outside readings, 3 are needed");
for (const head of heads) {
  if (cp.spawnSync("git", ["merge-base", "--is-ancestor", head, e.TIP], { stdio: "ignore" }).status === 0) continue;
  if (!paper.some((l) => l.startsWith("same-work: " + head + " ") && l.slice(52).trim())) refuse(head + " lies outside the final head, and no line same-work: <full head> <how the paper shows it> names it");
}
const names = [...new Set([e.BRANCH, ...pairs.map((p) => p[2])])];
const rows = [];
let pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
try { pick = require(e.LINES); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
try {
  const lines = pick(e.LEDGER, { values: [...names, ...heads, e.TIP], branchless: true, cutover: true });
  for (const line of require(e.AMEND_AUTH).filterLines(lines)) {
    rows.push(JSON.parse(line));
  }
} catch (err) { refuse("the ledger cannot be read: " + err.message); }
const text = (v) => String(v || "").trim();
const inside = ["", "claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv", "coderabbit"];
for (const [, head, branch] of pairs) {
  const read = new Set();
  for (const o of rows) {
    if (o.kind !== "avail" || o.head !== head) continue;
    const model = text(o.model).toLowerCase();
    if (o.status !== "ok") {
      const why = text(o.reason).toLowerCase();
      if (why === "certify-refused") refuse("the reading at " + head + " under " + branch + " was not certified");
      if (why === "record-failed") read.delete(model);
    } else if (o.branch === branch && !inside.includes(model) && !text(o.detail).startsWith("trivial-descendant")) read.add(model);
  }
  if (read.size === 0) refuse("the ledger holds no outside reading at " + head + " under " + branch);
}
const key = (branch, head, o) => [branch || "", head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join("\u001f");
const sets = new Map(), findings = new Map();
for (const o of rows) {
  if (o.kind !== "amend" || !o.set || typeof o.set !== "object") continue;
  const k = key(o.branch, o.target_head, o);
  sets.set(k, Object.assign({}, sets.get(k), o.set.verdict === "deferred" && o.reason ? { reason: o.reason } : {}, o.set));
}
for (const o of rows) {
  if (o.kind !== "finding" || !(names.includes(o.branch) || o.head === e.TIP || heads.includes(o.head))) continue;
  const k = key(o.branch, o.head, o);
  findings.set(k, Object.assign({}, o, sets.get(key("", o.head, o)), sets.get(k), { at: text(o.head).slice(0, 8) }));
}
const settled = (o) => ["fixed", "disproved"].includes(o.verdict)
  || (o.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(text(o.deferred_to)) && text(o.reason) !== "");
const open = [...findings.values()].filter((o) => ["crit", "critical", "imp", "important"].includes(text(o.severity).toLowerCase()) && !settled(o));
if (open.length) refuse("open Critical or Important finding(s): " + open.map((o) => o.finding_id + "@" + o.at).join(", "));
process.stdout.write(JSON.stringify(heads));
'
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
judge_go_record() (
    want="$1" need_ruling="${2:-}${3:-}" repeat="${2:-}" need_readings="${3:-}" ruled="" reads=""
    lib="$HIMMEL_ROOT/scripts/lib"
    # shellcheck source=scripts/lib/handover-path.sh
    # shellcheck disable=SC1091
    . "$lib/handover-path.sh" 2>/dev/null || exit 1
    # shellcheck source=/dev/null
    # shellcheck disable=SC1091
    . "$lib/go-gate.sh" 2>/dev/null || exit 1
    root="$(go_resolve_root "$HIMMEL_ROOT")" && [ -n "$root" ] || exit 1
    scope="$(go_verdict_scope "$HIMMEL_ROOT" "$(pr_repo_nwo)")" && [ -n "$scope" ] || exit 1
    dir="$root"
    [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    for seg in "${scope%%/*}" "${scope#*/}" verdicts; do
        dir="$dir/$seg"
        [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1
    done
    re_written='^written-at: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    vs_out="$(verdict_select "$dir" "$want" scope)"; vs_rc=$?
    if [ "$vs_rc" -ne 0 ]; then
        echo "review-round: verdict selection failed (rc $vs_rc) - the judge GO is refused" >&2
        exit 8
    fi
    verdict_sel_read "$vs_out"
    if [ -n "$vs_probe" ] && ! go_verdict_snapshot "$dir/$vs_probe"; then
        echo "review-round: $vs_probe cannot be read whole - the judge GO is refused" >&2
        exit 8
    fi
    pr_want="" pr_none=""
    hit="" gos="" sup_hit="" sup_set="" sup_nogos="" sup_unruled=""
    for f in "$dir"/*/*.md; do
        if [ ! -f "$f" ] || [ -L "$f" ]; then continue; fi
        qid="${f#"$dir"/}"; qid="${qid%%/*}"
        if verdict_skip "$qid" "$sel"; then continue; fi
        name="${f##*/}"; name="${name%.md}"
        case "$qid" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) continue ;; esac
        case "$name" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) continue ;; esac
        if ! go_verdict_snapshot "$f"; then
            echo "review-round: ${f#"$dir"/} cannot be read whole - the judge GO is refused" >&2
            exit 8
        fi
        snap=$GO_VERDICT_SNAP
        l1="" l2="" l3="" l4="" l5="" l6="" l7="" l8="" l9="" l10="" l11=""
        { IFS= read -r l1; IFS= read -r l2; IFS= read -r l3; IFS= read -r l4
          IFS= read -r l5; IFS= read -r l6; IFS= read -r l7; IFS= read -r l8
          IFS= read -r l9; IFS= read -r l10; IFS= read -r l11; } <<EOF_SNAP 2>/dev/null
$snap
EOF_SNAP
        case "$(printf '%s' "$l8" | tr -d '\r')" in
            "**NO-GO** for head \`$want\`"|"**NO-GO** for head \`$want\`.")
                if ! nogo_superseded_by_go "$dir" "$want" "$scope" "$f" "$sel"; then
                    echo "review-round: ${f#"$dir"/} rules NO-GO for $want - the judge GO is refused" >&2
                    exit 8
                fi
                sup_nogos="$sup_nogos$NSG_GO $f"$'\n' ;;
        esac
        if [ -L "$dir/$qid" ]; then continue; fi
        if [ "$l1" != "# VERDICT $qid - $name" ] || [ -n "$l2$l5$l7" ] || [ "$l6" != "## Verdict" ] \
            || ! writer_session_line_ok "$l3" || ! [[ $l4 =~ $re_written ]]; then
            continue
        fi
        [ "$l8" = "**GO** for head \`$want\`." ] || [ "$l8" = "**GO** for head \`$want\`" ] || continue
        go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name" || continue
        if ! record_binds "" "$l10" "$l11" prepr; then
            [ "$pr_want" != "-" ] || [ -n "$pr_none" ] || exit 8
            continue
        fi
        rec="$qid/$name:$(printf '%s' "$snap" | _go_sha256)" || continue
        gos="$gos$rec"$'\n'
        if [ -n "$need_ruling" ]; then
            if [ -n "$repeat" ]; then
                printf '%s\n' "$snap" | tr -d '\r' | sed -n '9,$p' \
                    | grep -E '^repeat-ruling: (simplify|cut|defer) +[^ ]' >/dev/null || continue
            fi
            if [ -n "$need_readings" ]; then
                named="$(outside_readings "$snap" "$qid" "$name" "$want")" || continue
                reads="$reads$rec $named"$'\n'
            fi
            ruled="$ruled$rec"$'\n'
        fi
        [ -n "$hit" ] || hit="$rec"
    done
    usable="$gos"
    [ -z "$need_ruling" ] || usable="$ruled"
    while read -r sup_hit sup_nogo; do
        [ -n "$sup_hit" ] || continue
        sup_set=""
        if [ -n "$usable" ] && nogo_superseded_by_go "$dir" "$want" "$scope" "$sup_nogo" "$sel" "$usable" </dev/null; then
            sup_hit="$NSG_GO" sup_set="$NSG_SET"
        else
            sup_unruled="$need_ruling"
        fi
        case $'\n'"$gos" in *$'\n'"$sup_hit"$'\n'*) hit="$sup_hit" ;; *) echo "review-round: the GO ${sup_hit%:*} superseding a NO-GO for $want is not a judge GO bound to $branch - the judge GO is refused" >&2; exit 8 ;; esac
    done <<EOF_SUP
$sup_nogos
EOF_SUP
    [ -n "$hit" ] && [ -z "$sup_unruled" ] || exit 1
    if [ -n "$need_ruling" ]; then
        case $'\n'"$ruled" in *$'\n'"$hit"$'\n'*) ;; *) exit 1 ;; esac
    fi
    case "$pr_want" in ''|0*|*[!0-9]*) ;; *)
        if ! go_nogo_after "$dir" "$pr_want" "$PWD" "$want" "$sup_set" "$scope" >/dev/null 2>&1; then
            echo "review-round: a NO-GO for PR $pr_want at or after $want is not superseded by a signed GO - the judge GO is refused" >&2
            exit 8
        fi ;;
    esac
    printf '%s\n' "${hit%:*}"
    [ -z "$need_readings" ] || sed -n "s|^$hit ||p" <<< "$reads"
)

judge_go_threads() {
    local jt_lib="$HIMMEL_ROOT/scripts/lib/open-review-threads.sh" jt_pr
    [ -f "$jt_lib" ] || return 1
    # shellcheck source=scripts/lib/open-review-threads.sh
    # shellcheck disable=SC1091
    . "$jt_lib" || return 1
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    jt_pr="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr list --head "$branch" --state open \
        --json number -q '.[].number' 2>/dev/null)" || return 1
    [ -n "$jt_pr" ] || { printf '0\n'; return 0; }
    case "$jt_pr" in 0* | *[!0-9]*) return 1 ;; esac
    open_review_threads '{owner}' '{repo}' "$jt_pr" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}"
}

ci_red_cap=40
ci_red_unlock() {
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    ci_red_names=""
    _cr_rows="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" api --paginate "repos/{owner}/{repo}/commits/$1/check-runs" \
        --jq '.check_runs[] | [.status, (.conclusion // ""), .name] | @tsv' 2>/dev/null)" || {
        echo "review-round: cannot read the check-runs of $1 (gh api) - no CI-red unlock" >&2
        return 1
    }
    _cr_pending=0
    _cr_tab="$(printf '\t')"
    while IFS="$_cr_tab" read -r _cr_s _cr_c _cr_n; do
        [ -n "$_cr_s" ] || continue
        if [ "$_cr_s" != "completed" ]; then _cr_pending=1; continue; fi
        [ "$_cr_c" != "failure" ] || ci_red_names="${ci_red_names:+$ci_red_names,}$_cr_n"
    done <<EOF
$_cr_rows
EOF
    if [ "$_cr_pending" -eq 1 ]; then
        echo "review-round: a check-run of $1 is still running - no CI-red unlock" >&2
        return 1
    fi
    if [ -z "$ci_red_names" ]; then
        echo "review-round: $1 has no completed failing check-run - no CI-red unlock" >&2
        return 1
    fi
    case "$inc_size" in ''|*[!0-9]*)
        echo "review-round: the increment $1..$2 has no known size (a binary change) - no CI-red unlock" >&2
        return 1 ;;
    esac
    if [ "$inc_size" -gt "$ci_red_cap" ]; then
        echo "review-round: the increment $1..$2 changes $inc_size diff lines, over the $ci_red_cap-line CI-red cap - no CI-red unlock" >&2
        return 1
    fi
    return 0
}

ci_red_record() {
    CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$SCRIPT_DIR/ledger-append.sh" ci-red-unlock \
        --branch "$branch" --head "$delta_from" --reason "$ci_red_names" \
        --detail "round runs on $delta_to" || return 1
    printf '%s %s %s\n' "$delta_from" "$delta_to" "$ci_red_names" > "$cired_tmp" || return 1
}

rethink_prompt() {
    {
        echo "review-round: RETHINK - $branch has used 3 full review rounds; stop patching the same assumption. Answer before any further fix:"
        echo "review-round: RETHINK 1. What assumption did the last 2+ fixes share?"
        echo "review-round: RETHINK 2. What concrete evidence would disprove that assumption?"
        echo "review-round: RETHINK 3. Should this change be simplified, re-cut, or pushed back on with evidence?"
    } >&2
}

delta_check() {
    full_note="a 4th full round is refused"
    delta_reuse=0
    delta_class=""
    delta_used=""
    delta_verdict=""
    if [ "$full_arg" -eq 1 ]; then
        echo "review-round: $branch already ran 3 full rounds - a --full round past the cap is refused; a round past the cap reviews the increment" >&2
        rethink_prompt
        return 8
    fi
    if [ -f "$delta_state" ]; then
        read -r pend_from pend_to pend_trigger < "$delta_state" 2>/dev/null || pend_from=""
        if [ -n "$head_sha" ] && [ -n "$pend_from" ] && [ -n "$pend_to" ] \
            && cur_to="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" \
            && [ "$cur_to" = "$pend_to" ] \
            && [ "$(ledger_query avail "$pend_to")" != "ok" ] \
            && [ "$(ledger_query row "$pend_to")" != "row" ]; then
            run_pid=""
            [ ! -f "$delta_run" ] || read -r run_pid < "$delta_run" || run_pid=""
            case "$run_pid" in
                ''|*[!0-9]*) run_pid="" ;;
            esac
            if [ -n "$run_pid" ] && [ "$run_pid" != "$rr_caller" ] && kill -0 "$run_pid" 2>/dev/null; then
                echo "review-round: the delta round on $branch is already running (start by pid $run_pid) - wait for it" >&2
                return 8
            fi
            delta_from="$pend_from"
            delta_to="$pend_to"
            delta_trigger="${pend_trigger:-fix}"
            delta_reuse=1
            delta_class=work
            # swallow-ok: a pending pair whose increment cannot be read reviews from R, as before
            increment_of "$delta_from" "$delta_to" || inc_l="$delta_from"
            return 0
        fi
        delta_used="$(cat "$delta_state" 2>/dev/null)"
        [ -n "$delta_used" ] || delta_used="unreadable"
    fi
    if [ -z "$head_sha" ]; then
        delta_refuse "review-round: $branch already ran 3 full rounds - $full_note; only a delta round (start --head) can run"
        return 8
    fi
    if ! delta_to="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$delta_to" ]; then
        if [ -n "$delta_used" ]; then
            delta_refuse "review-round: --head $head_sha does not resolve to a commit"
            return 8
        fi
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        return 2
    fi
    last_reviewed="$(cat "$head_state" 2>/dev/null)" || last_reviewed=""
    delta_from=""
    if [ -n "$last_reviewed" ]; then
        delta_from="$(git rev-parse --verify --quiet "$last_reviewed^{commit}" 2>/dev/null)" || delta_from=""
    fi
    if [ -n "$delta_from" ] && ! head_reviewed "$delta_from" \
        && [ "$delta_used" != "unreadable" ] && [ -n "$delta_used" ]; then
        read -r used_from used_to _ <<EOF
$delta_used
EOF
        if [ -n "$used_from" ] && [ "$used_to" = "$delta_from" ] \
            && used_base="$(git rev-parse --verify --quiet "$used_from^{commit}" 2>/dev/null)" \
            && head_reviewed "$used_base"; then
            delta_from="$used_base"
        fi
    fi
    delta_repeat=0
    if [ "$delta_from" = "$delta_to" ] && ! head_reviewed "$delta_from"; then
        # swallow-ok: a missing or unreadable .head.prev is no candidate
        repeat_prev="$(state_sha "$prev_state")" || repeat_prev=""
        if repeat_from="$(anchor_of "$delta_to" "$delta_used" "$repeat_prev")"; then
            delta_from="$repeat_from"
            delta_repeat=1
        fi
    fi
    if [ -z "$delta_from" ] || ! head_reviewed "$delta_from"; then
        delta_refuse "review-round: no critic-reviewed head of the last counted round on $branch to scope a delta round from (${last_reviewed:-none} has no critic avail row) - $full_note"
        return 8
    fi
    if [ "$delta_from" = "$delta_to" ]; then
        delta_refuse "review-round: $delta_to is the last reviewed head on $branch - $full_note"
        return 8
    fi
    if ! git merge-base --is-ancestor "$delta_from" "$delta_to" 2>/dev/null; then
        delta_refuse "review-round: $delta_to does not descend from the last reviewed head $delta_from - $full_note"
        return 8
    fi
    delta_verdict="$(judge_nogo_record "$delta_from" "$delta_to")"
    judge_rc=$?
    rr_phase delta-check
    [ "$judge_rc" -ne 8 ] || return 8
    if ! increment_of "$delta_from" "$delta_to"; then
        delta_refuse "review-round: no increment from $delta_from to $delta_to can be computed (git could not answer or merge-tree failed) - $full_note"
        return 8
    fi
    increment_class "$delta_from" "$delta_to"
    delta_class="$inc_class"
    case "$delta_class" in
        carried|tests|comments|merge-resolution|fix) delta_verdict=""; return 0 ;;
    esac
    if [ "$delta_repeat" -eq 1 ]; then
        delta_refuse "review-round: $delta_to has no outside answer and can only be started again as a free round, which this increment no longer is - $full_note"
        return 8
    fi
    if [ "$inc_empty" -eq 1 ]; then
        delta_refuse "review-round: the increment $delta_from..$delta_to changes nothing - no delta round to run"
        return 8
    fi
    if [ -z "$delta_used" ]; then
        if [ "$(ledger_query finding "$delta_from")" = "finding" ]; then
            delta_trigger="fix"
            return 0
        fi
    fi
    head_scan=1
    if [ -e "$verdict_state" ] || [ -L "$verdict_state" ]; then
        head_scan=0
        grep -q "^$delta_from " "$verdict_state" 2>/dev/null || head_scan=$?
        if [ "$head_scan" -gt 1 ]; then
            echo "review-round: cannot read $verdict_state (grep rc $head_scan) - no judge NO-GO is honoured for $delta_from" >&2
        fi
    fi
    if [ -n "$delta_used" ] && [ "$delta_used" != "unreadable" ] && [ "$head_scan" -eq 1 ]; then
        read -r used_from used_to used_trigger <<EOF
$delta_used
EOF
        if [ -n "$used_from" ] && [ -n "$used_to" ] && free_reaches "$delta_from" "$used_to" \
            && [ "${used_trigger:-}" != "postcap-fixed" ] \
            && [ "${used_trigger:-}" != "postcap-ci-red" ] \
            && [ "$(ledger_query allfixed "$used_to")" = "allfixed" ]; then
            delta_trigger="postcap-fixed"
            delta_verdict=""
            return 0
        fi
    fi
    if [ "$head_scan" -eq 1 ] && [ "$judge_rc" -eq 0 ] && [ -n "$delta_verdict" ]; then
        first_verdict="${delta_verdict%% *}"
        delta_trigger="verdict:${first_verdict%%/*}"
        return 0
    fi
    scope_hit="$(judge_scope_record "$delta_from" "$delta_to")"
    scope_rc=$?
    rr_phase delta-check
    [ "$scope_rc" -ne 8 ] || return 8
    if [ "$scope_rc" -eq 0 ] && [ -n "$scope_hit" ]; then
        scope_hit="${scope_hit%% *}"
        delta_verdict="$scope_hit"
        delta_trigger="scope:${scope_hit%%/*}"
        return 0
    fi
    if grant_hit="$(round_grant_record "$delta_from" "$delta_to")" && [ -n "$grant_hit" ]; then
        delta_verdict="$grant_hit"
        delta_trigger="grant:${grant_hit#round-grant/}"
        return 0
    fi
    delta_verdict=""
    if [ "$delta_used" != "unreadable" ] \
        && [ ! -e "$cired_state" ] && [ ! -L "$cired_state" ] \
        && ci_red_unlock "$delta_from" "$delta_to"; then
        delta_trigger="postcap-ci-red"
        return 0
    fi
    delta_refuse "review-round: new product work after three rounds: split the PR or narrow the change; or ask the chief for a judge NO-GO or a grant. $delta_to neither answers a round-3 finding nor only merges the base into $delta_from, and no judge NO-GO for $delta_from is recorded (chief-kit/write-verdict.sh) - $full_note; new work after the cap goes to the chief, who can grant one more round with chief-kit/grant-delta.sh <pr> $delta_from $delta_to --reason <why> (a signed grant, no verdict)"
    return 8
}

delta_refuse() {
    if [ -n "$delta_used" ]; then
        [ -z "$1" ] || echo "$1" >&2
        echo "review-round: the one delta round was already used on $branch ($delta_used) - a second delta round is refused, and $full_note; only a judge NO-GO on the last reviewed head (chief-kit/write-verdict.sh) or a chief grant (chief-kit/grant-delta.sh) buys another; ask the chief" >&2
    else
        echo "$1" >&2
    fi
    rethink_prompt
}

if [ "$verb" = "judge-go" ]; then
    # swallow-ok: an unresolvable head is refused on the next line (exit 2)
    if ! jg_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$jg_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    case "$branch" in
        *[\"\\]*|*[[:cntrl:]]*)
            echo "review-round: branch name $branch cannot be written into a ledger row - the judge GO is refused" >&2
            exit 2 ;;
    esac
    case "$threads_ok" in
        *[\"\\]*|*[[:cntrl:]]*)
            echo "review-round: the --open-threads-ok reason cannot be written into a ledger row (no quote, backslash or control character) - the judge GO is refused" >&2
            exit 2 ;;
    esac
    if [ "$cross_family" -eq 1 ]; then
        if [ -L "$verdict_arg" ] || [ ! -f "$verdict_arg" ] || [ ! -r "$verdict_arg" ]; then
            echo "review-round: --verdict $verdict_arg is missing, unreadable or a symlink - cross-family judge-go refused" >&2
            exit 8
        fi
        # shellcheck source=scripts/lib/open-review-threads.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/open-review-threads.sh" || { echo "review-round: cannot load open-review-threads.sh - cross-family judge-go refused" >&2; exit 8; }
        # shellcheck source=scripts/lib/timeout-bin.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: timeout binary is optional
        # shellcheck source=scripts/lib/go-gate.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/go-gate.sh" || { echo "review-round: cannot load go-gate.sh - cross-family judge-go refused" >&2; exit 8; }
        # shellcheck source=scripts/lib/handover-path.sh
        # shellcheck disable=SC1091
        . "$HIMMEL_ROOT/scripts/lib/handover-path.sh" || { echo "review-round: cannot load handover-path.sh - cross-family judge-go refused" >&2; exit 8; }
        cf_pr_json="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr view "$pr" --json state,headRefName,headRefOid,url 2>/dev/null)" || cf_pr_json=""  # swallow-ok: empty json fails closed on the next line
        if [ -z "$cf_pr_json" ]; then
            echo "review-round: cannot query open PR #$pr via gh - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_state="$(printf '%s' "$cf_pr_json" | jq -r '.state // empty' 2>/dev/null)"
        cf_head_br="$(printf '%s' "$cf_pr_json" | jq -r '.headRefName // empty' 2>/dev/null)"
        cf_head_oid="$(printf '%s' "$cf_pr_json" | jq -r '.headRefOid // empty' 2>/dev/null)"
        cf_url="$(printf '%s' "$cf_pr_json" | jq -r '.url // empty' 2>/dev/null)"
        if [ "$cf_state" != "OPEN" ] || [ "$cf_head_br" != "$branch" ] || [ "$cf_head_oid" != "$jg_head" ]; then
            echo "review-round: PR #$pr state/branch/head ($cf_state/$cf_head_br/$cf_head_oid) does not match open PR on $branch at $jg_head - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_repo="$(printf '%s' "$cf_url" | sed -nE 's#^https?://[^/]+/([^/]+/[^/]+)/pull/.*$#\1#p' | LC_ALL=C tr '[:upper:]' '[:lower:]')"
        if [ -z "$cf_repo" ]; then
            cf_repo="$(git remote get-url origin 2>/dev/null | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')"  # swallow-ok: empty repo fails closed below
        fi
        [ -n "$cf_repo" ] || { echo "review-round: cannot resolve repo for PR #$pr - cross-family judge-go refused" >&2; exit 8; }
        if ! cf_th="$(open_review_threads '{owner}' '{repo}' "$pr" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" 2>/dev/null)"; then  # swallow-ok: failed thread query fails closed right here
            echo "review-round: cannot read unresolved review threads for PR #$pr - cross-family judge-go refused" >&2
            exit 8
        fi
        if [ "${cf_th%%$'\n'*}" != "0" ]; then
            echo "review-round: PR #$pr has ${cf_th%%$'\n'*} unresolved review thread(s) - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_root="$(go_resolve_root "$HIMMEL_ROOT")" || { echo "review-round: cannot resolve handover root - cross-family judge-go refused" >&2; exit 8; }
        cf_scope="$(go_verdict_scope "$HIMMEL_ROOT" "")" || { echo "review-round: cannot resolve verdict scope - cross-family judge-go refused" >&2; exit 8; }
        cf_vreal="$(cd "$(dirname "$verdict_arg")" 2>/dev/null && pwd -P)/$(basename "$verdict_arg")"
        cf_vdir="$cf_root/$cf_scope/verdicts"
        cf_vdir_real="$(cd "$cf_vdir" 2>/dev/null && pwd -P)" || { echo "review-round: verdicts directory $cf_vdir missing - cross-family judge-go refused" >&2; exit 8; }
        case "$cf_vreal" in
            "$cf_vdir_real"/*/*.md) ;;
            *) echo "review-round: --verdict $verdict_arg is not under $cf_vdir/<qid>/<name>.md - cross-family judge-go refused" >&2; exit 8 ;;
        esac
        cf_rel="${cf_vreal#"$cf_vdir_real"/}"
        cf_qid="${cf_rel%%/*}"
        cf_name="${cf_rel#*/}"; cf_name="${cf_name%.md}"
        case "$cf_qid" in
            go-pr-*|lane-pr*)
                echo "review-round: reserved verdict namespace $cf_qid cannot be admitted as cross-family judge-go" >&2
                exit 8 ;;
        esac
        go_verdict_snapshot "$cf_vreal" || { echo "review-round: cannot read verdict snapshot - cross-family judge-go refused" >&2; exit 8; }
        cf_snap="$GO_VERDICT_SNAP"
        cf_vline="$(printf '%s' "$cf_snap" | go_verdict_line /dev/stdin)"
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        case "$cf_vline" in
            '**GO** for head `'"$jg_head"'`'|'**GO** for head `'"$jg_head"'`.') ;;
            *) echo "review-round: selected verdict $verdict_arg is not **GO** for head $jg_head - cross-family judge-go refused" >&2; exit 8 ;;
        esac
        if ! go_verdict_mac_ok_text "$cf_snap" "$cf_scope" "$cf_qid" "$cf_name"; then
            echo "review-round: selected verdict $verdict_arg carries no valid mac - cross-family judge-go refused" >&2
            exit 8
        fi
        if grep -qE '^delta-(scope|from): ' <<< "$cf_snap"; then
            echo "review-round: selected verdict $verdict_arg is a delta-scope record - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_hdr="$(printf '%s' "$cf_snap" | go_header_lines /dev/stdin)"
        if grep -qx 'delta: no-op' <<< "$cf_hdr"; then
            if [ "$cf_name" != "delta-noop-$jg_head" ]; then
                echo "review-round: no-op name does not match head: $cf_name is not delta-noop-$jg_head - cross-family judge-go refused" >&2
                exit 8
            fi
            if ! cf_proof="$(go_cf_noop_root "$cf_root" "$cf_qid" "$pr" "$branch" "$PWD" "$jg_head" "$HIMMEL_ROOT" 2>&1)"; then
                printf 'review-round: cross-family no-op judge-go refused: %s\n' "$cf_proof" >&2
                exit 8
            fi
            read -r _ cf_n_sha cf_r_name cf_r_sha cf_r_head cf_m_sha <<< "$cf_proof"
            cf_source_sha=$(printf '%s' "$cf_snap" | go_record_sha256) || { echo "review-round: cannot digest the signed verdict snapshot" >&2; exit 5; }
            if [ "$cf_n_sha" != "$cf_source_sha" ]; then
                echo "review-round: no-op digest differs from the proof - cross-family judge-go refused" >&2
                exit 8
            fi
            if ! cf_nogo="$(go_nogo_after "$cf_vdir" "$pr" "$PWD" "$jg_head" "" "$cf_scope" 2>&1)"; then
                printf 'review-round: cross-family judge-go vetoed by judge NO-GO: %s\n' "$cf_nogo" >&2
                exit 8
            fi
            if ! go_verdict_snapshot "$cf_vdir/$cf_qid/$cf_r_name.md" || [ "$(printf '%s' "$GO_VERDICT_SNAP" | go_record_sha256)" != "$cf_r_sha" ]; then
                echo "review-round: the root record changed after the proof - cross-family judge-go refused" >&2
                exit 8
            fi
            cf_rhdr="$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin)"
            cf_model="$(printf '%s\n' "$cf_rhdr" | sed -n 's/^model: //p' | head -n 1)"
            cf_provider="$(printf '%s\n' "$cf_rhdr" | sed -n 's/^provider: //p' | head -n 1)"
            if ! cf_family="$(node -e 'const mf = require(process.argv[1]); process.stdout.write(mf.familyOf(process.argv[2]) || "");' "$HIMMEL_ROOT/scripts/lib/model-family.cjs" "$cf_model")"; then
                cf_family=""
            fi
            if [ -z "$cf_provider" ] || [ -z "$cf_family" ]; then
                echo "review-round: the no-op root verdict lacks a signed provider or a recognized model family - cross-family judge-go refused" >&2
                exit 8
            fi
            jg_hit="$cf_qid/$cf_name"
            jg_ledger="$git_dir/cr-critic-scores.jsonl"
            cf_row="$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg repo "$cf_repo" --argjson pr "$pr" \
                --arg branch "$branch" --arg head "$jg_head" --arg source "judge:$jg_hit" --arg source_sha "$cf_source_sha" \
                --arg jp "$cf_provider" --arg jm "$cf_model" --arg jf "$cf_family" \
                --arg rh "$cf_r_head" --arg rs "judge:$cf_qid/$cf_r_name" --arg rsh "$cf_r_sha" --arg msh "$cf_m_sha" \
                '{kind:"judge-go",cross_family:true,ts:$ts,repo:$repo,pr:$pr,branch:$branch,head:$head,status:"ok",source:$source,source_sha256:$source_sha,judge_provider:$jp,judge_model:$jm,judge_family:$jf,delta:"no-op",root_head:$rh,root_source:$rs,root_source_sha256:$rsh,manifest_sha256:$msh}')" || exit 5
            printf '%s\n' "$cf_row" >> "$jg_ledger" || exit 5
            printf '%s\n' "$jg_hit"
            exit 0
        fi
        cf_vpr="$(printf '%s\n' "$cf_hdr" | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)"
        if [ "$cf_vpr" != "$pr" ]; then
            echo "review-round: selected verdict PR ($cf_vpr) does not match PR #$pr - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_vbr="$(printf '%s\n' "$cf_hdr" | sed -n 's/^branch: //p' | head -n 1)"
        if [ -z "$cf_vbr" ] || [ "$cf_vbr" != "$branch" ]; then
            echo "review-round: selected verdict branch ($cf_vbr) does not match PR branch $branch - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_sess="$(printf '%s' "$cf_snap" | awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: / { print substr($0, 17); exit }')"
        if grep -q '^bound-from: ' <<< "$cf_hdr"; then
            cf_sess="$(printf '%s\n' "$cf_hdr" | sed -n 's/^route-session: //p' | head -n 1)"
        fi
        case "$cf_sess" in
            t3:*) ;;
            *) echo "review-round: cross-family judge-go requires a T3 cross-family verdict (got session ${cf_sess:-<none>})" >&2; exit 8 ;;
        esac
        cf_route="$(go_verdict_route_id "$cf_snap")" || cf_route="none"
        if [ "$cf_route" = "none" ]; then
            echo "review-round: cross-family judge-go requires a non-none route_id" >&2
            exit 8
        fi
        if ! cf_why="$(go_check_verdict_route "$cf_snap" "$HIMMEL_ROOT" "$jg_head" "$cf_qid" cross-family "$PWD")"; then
            printf 'review-round: cross-family judge-go route check refused: %s\n' "$cf_why" >&2
            exit 8
        fi
        if ! cf_why="$(go_trust_verdict "$cf_root" "$cf_qid" "$jg_head" "$HIMMEL_ROOT" "$pr" "" "$PWD")"; then
            printf 'review-round: cross-family judge-go refused: %s\n' "$cf_why" >&2
            exit 8
        fi
        if ! declare -F go_nogo_after >/dev/null 2>&1 || ! declare -F go_supersede_from_snap >/dev/null 2>&1; then
            echo "review-round: go_nogo_after/go_supersede_from_snap missing from go-gate.sh - cross-family judge-go refused" >&2
            exit 8
        fi
        cf_sup=""
        if ! cf_sup="$(go_supersede_from_snap "$cf_snap" "$cf_vreal")"; then
            printf 'review-round: cross-family judge-go cannot read supersession metadata: %s\n' "$cf_sup" >&2
            exit 8
        fi
        cf_nogo=""
        if ! cf_nogo="$(go_nogo_after "$cf_vdir" "$pr" "$PWD" "$jg_head" "$cf_sup" "$cf_scope" 2>&1)"; then
            printf 'review-round: cross-family judge-go vetoed by judge NO-GO: %s\n' "$cf_nogo" >&2
            exit 8
        fi
        cf_model="$(printf '%s\n' "$cf_hdr" | sed -n 's/^model: //p' | head -n 1)"
        cf_provider="$(printf '%s\n' "$cf_hdr" | sed -n 's/^provider: //p' | head -n 1)"
        [ -n "$cf_provider" ] || { echo "review-round: cross-family verdict missing signed provider: header" >&2; exit 8; }
        cf_family="$(node -e 'const mf = require(process.argv[1]); process.stdout.write(mf.familyOf(process.argv[2]) || "");' "$HIMMEL_ROOT/scripts/lib/model-family.cjs" "$cf_model" 2>/dev/null)" || cf_family=""  # swallow-ok: empty family fails closed below
        [ -n "$cf_family" ] || { echo "review-round: verdict model $cf_model has no recognized model family - cross-family judge-go refused" >&2; exit 8; }
        cf_source_sha=$(printf '%s' "$cf_snap" | go_record_sha256) || { echo "review-round: cannot digest the signed verdict snapshot" >&2; exit 5; }
        jg_hit="$cf_qid/$cf_name"
        jg_ledger="$git_dir/cr-critic-scores.jsonl"
        cf_row="$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg repo "$cf_repo" --argjson pr "$pr" \
            --arg branch "$branch" --arg head "$jg_head" --arg source "judge:$jg_hit" --arg source_sha "$cf_source_sha" \
            --arg jp "$cf_provider" --arg jm "$cf_model" --arg jf "$cf_family" \
            '{kind:"judge-go",cross_family:true,ts:$ts,repo:$repo,pr:$pr,branch:$branch,head:$head,status:"ok",source:$source,source_sha256:$source_sha,judge_provider:$jp,judge_model:$jm,judge_family:$jf}')" || exit 5
        printf '%s\n' "$cf_row" >> "$jg_ledger" || exit 5
        printf '%s\n' "$jg_hit"
        exit 0
    fi
    jg_note=""
    # swallow-ok: an unread thread list is named on the next lines and the GO goes on
    if ! jg_th="$(judge_go_threads)"; then
        echo "review-round: WARNING - could not read the review threads of the open PR of $branch; this judge GO is not checked against open threads (check-ci still refuses the merge over one)" >&2
    elif [ "${jg_th%%$'\n'*}" != 0 ]; then
        if [ -z "$threads_ok" ]; then
            printf 'review-round: %s unresolved review thread(s) on the open PR of %s - a judge GO is never taken over an open thread; read, answer and resolve each, or the chief names the override with --open-threads-ok "<reason>":\n%s' \
                "${jg_th%%$'\n'*}" "$branch" "${jg_th#*$'\n'}" >&2
            exit 8
        fi
        printf 'review-round: WARNING - judge GO taken over %s unresolved review thread(s) on the open PR of %s, by the override (%s):\n%s' \
            "${jg_th%%$'\n'*}" "$branch" "$threads_ok" "${jg_th#*$'\n'}" >&2
        jg_note=",\"open_threads_ok\":\"${jg_th%%$'\n'*} open, $threads_ok\""
    fi
    read_round || exit 5
    if ! jg_repeat="$(repeat_keys "$branch")"; then
        echo "review-round: cannot read the panel ledger $ledger_file for the repeat check - the judge GO is refused" >&2
        exit 5
    fi
    jg_short="" jg_short_rc=1
    if [ -z "$jg_repeat" ] && [ "$round" -lt 3 ]; then
        jg_short="review-round: $branch has run $round of 3 full rounds - run /pr-check, a judge GO does not replace an available round"
    else
        # swallow-ok: no critic-reviewed head in the start records leaves jg_from empty, which is refused (exit 8)
        jg_from="$(reviewed_head)" || jg_from=""
        if [ -z "$jg_from" ] || ! git merge-base --is-ancestor "$jg_from" "$jg_head" 2>/dev/null; then
            jg_short="review-round: $jg_head does not descend from a critic-reviewed head of $branch - the judge GO is refused"
            jg_short_rc=8
        fi
    fi
    jg_hit="$(judge_go_record "$jg_head" "$jg_repeat" "$jg_short")"
    jg_rc=$?
    if [ -n "$jg_short" ] && [ "$jg_rc" -ne 0 ]; then
        printf '%s\n' "$jg_short" >&2
        exit "$jg_short_rc"
    fi
    case "$jg_hit" in
        *$'\n'*) jg_note="$jg_note,\"outside_readings\":${jg_hit#*$'\n'}"; jg_hit="${jg_hit%%$'\n'*}" ;;
    esac
    if [ -n "$jg_repeat" ] && [ "$jg_rc" -eq 1 ]; then jg_rc=8; fi
    if [ -n "$jg_repeat" ] && [ "$jg_rc" -eq 8 ]; then
        echo "review-round: $branch is repeat-stopped (${jg_repeat%% *}) - the signed judge GO at $jg_head must carry a line 'repeat-ruling: (simplify|cut|defer) <why>'" >&2
    elif [ "$jg_rc" -eq 1 ]; then
        echo "review-round: no signed judge GO at $jg_head is bound to $branch (a record naming its open PR, or the branch while it has no PR yet) - the judge GO is refused" >&2
    fi
    [ "$jg_rc" -eq 0 ] && [ -n "$jg_hit" ] || exit "$jg_rc"
    jg_ledger="$git_dir/cr-critic-scores.jsonl"
    if ! grep -qsF "\"head\":\"$jg_head\",\"status\":\"ok\",\"source\":\"judge:$jg_hit\"$jg_note" "$jg_ledger"; then
        printf '{"kind":"judge-go","ts":"%s","branch":"%s","head":"%s","status":"ok","source":"judge:%s"%s}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$jg_head" "$jg_hit" "$jg_note" >> "$jg_ledger" || exit 5
    fi
    printf '%s\n' "$jg_hit"
    exit 0
fi

if [ "$verb" = "evidence" ]; then
    # swallow-ok: an unresolvable head is refused on the next line (exit 2)
    if ! ev_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$ev_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    case "$branch" in
        *[\"\\]*|*[[:cntrl:]]*)
            echo "review-round: branch name $branch cannot be written into a ledger row - evidence is refused" >&2
            exit 2 ;;
    esac
    # swallow-ok: no critic-reviewed head in the start records leaves ev_from empty, which is refused (exit 8)
    ev_from="$(reviewed_head)" || ev_from=""
    if [ -z "$ev_from" ] \
        || [ "$(ledger_query finding "$ev_from")" = "finding" ] \
        || ! ( _td_tests_only=1; trivial_descendant "$ev_from" "$ev_head" ); then
        echo "review-round: $ev_head is not a tests-only descendant of a critic-reviewed head of $branch with no open finding - no evidence row (run /pr-check)" >&2
        exit 8
    fi
    ev_ledger="$git_dir/cr-critic-scores.jsonl"
    if ! grep -qsF "\"branch\":\"$branch\",\"head\":\"$ev_head\",\"status\":\"ok\",\"source\":\"evidence\"" "$ev_ledger"; then
        printf '{"kind":"evidence","ts":"%s","branch":"%s","head":"%s","status":"ok","source":"evidence"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$branch" "$ev_head" >> "$ev_ledger" || exit 5
    fi
    printf 'evidence %s\n' "$ev_head"
    exit 0
fi

if [ "$verb" = "settle" ]; then
    # swallow-ok: an unresolvable head is refused on the next line (exit 2)
    if ! st_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$st_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    counter_lock || exit 5
    st_rc=0
    snap_load || st_rc=$?
    case "$st_rc" in
        0) if charged_refuse settle; then st_rc=5
           elif [ "$snap_head" = "$st_head" ] && ! rm -f "$snap_state"; then st_rc=5; fi ;;
        1) st_rc=0 ;;
        *) echo "review-round: cannot read the round snapshot $snap_state" >&2; st_rc=5 ;;
    esac
    SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    exit "$st_rc"
fi

if [ "$verb" = "abort" ] && [ "$unanswered" -eq 1 ]; then
    # swallow-ok: an unresolvable head is refused on the next line (exit 2)
    if ! ab_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$ab_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    counter_lock || exit 5
    ua_rc=0
    ua_fresh=0
    ua_T=""
    snap_rc=0
    snap_load || snap_rc=$?
    gb_line=""
    if [ "$snap_rc" -eq 0 ] && ! charged_line; then
        echo "review-round: cannot read $outage_state - the round on $ab_head is not given back" >&2
        ua_rc=5
    fi
    ua_finish() {
        if ! snap_node refund "$snap_state" "$ua_T" "${snap_list[@]}" || ! rm -f "$snap_state"; then
            echo "review-round: the give-back on $ab_head for $branch is charged but unfinished - re-run review-round.sh abort --unanswered --branch $branch --head $ab_head" >&2
            ua_rc=9
        fi
    }
    if [ "$ua_rc" -ne 0 ]; then
        :
    elif [ -n "$gb_line" ]; then
        read -r _ _ _ _ ua_H ua_T <<EOF
$gb_line
EOF
        [ "$ua_T" != none ] || ua_T=""
        if [ "$snap_head" != "$ua_H" ] || [ "$ua_H" != "$ab_head" ]; then
            echo "review-round: the charged give-back is for ${ua_H:-?}, not $ab_head - nothing is given back" >&2
            ua_rc=8
        else
            case "$(snap_starter)" in
                caller|ended) ;;
                *) echo "review-round: the round on $ab_head is still running (start by pid ${snap_pid:-unknown}) - its charged give-back is not finished by another caller" >&2; ua_rc=8 ;;
            esac
        fi
        if [ "$ua_rc" -eq 0 ]; then
            # swallow-ok: an unreadable round file reads as moved, which exits 9
            ua_chk="$(snap_node check-resume "$snap_state" "$ua_T" "${snap_list[@]}")" || ua_chk=moved
            if [ "$ua_chk" != ok ]; then
                echo "review-round: a round file changed after the give-back on $ab_head was charged; cr-reset.sh moves the snapshot aside" >&2
                ua_rc=9
            fi
        fi
        [ "$ua_rc" -ne 0 ] || ua_finish
    else
        # swallow-ok: a missing or unreadable .head is "not --head" (exit 1)
        ab_cur="$(state_sha "$head_state")" || ab_cur=""
        if [ "$ab_cur" != "$ab_head" ]; then
            echo "review-round: $ab_head is not the head the last counted round on $branch ran on (${ab_cur:-none}) - nothing to give back" >&2
            ua_rc=1
        elif ! give_back_check "$ab_head"; then
            echo "review-round: the round on $ab_head is not given back - $gb_why" >&2
            ua_rc=8
        else
            ua_T="$gb_T"
            ua_tmp="$outage_state.tmp.$$"
            if ! { cat "$outage_state" 2>/dev/null || [ ! -e "$outage_state" ]; } > "$ua_tmp" \
                || ! printf '%s %s %s %s %s %s\n' "$gb_L0" "$gb_fp" "$snap_id" "$gb_R" "$ab_head" "${ua_T:-none}" >> "$ua_tmp" \
                || ! mv "$ua_tmp" "$outage_state"; then  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
                rm -f "$ua_tmp"
                echo "review-round: cannot record the give-back of round $gb_R on $ab_head in $outage_state - nothing was given back" >&2
                ua_rc=5
            else
                ua_fresh=1
                ua_finish
            fi
        fi
    fi
    SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    if [ "$ua_rc" -eq 0 ]; then
        # swallow-ok: a counter file the restore removed reads as zero
        ua_round="$(cat "$state" 2>/dev/null)" || ua_round=""
        [ "$ua_fresh" -eq 0 ] || echo "review-round: gave back round $gb_R at $ab_head for $branch (outage $((gb_n + 1)) of $UNANSWERED_GIVEBACK_MAX)" >&2
        printf '%s %s\n' "${ua_round:-0}" "${ua_T:-none}"
    fi
    exit "$ua_rc"
fi
if [ "$verb" = "abort" ]; then
    # swallow-ok: an unresolvable head is refused on the next line (exit 2)
    if ! ab_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$ab_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    counter_lock || exit 5
    ab_rc=0
    read_round || ab_rc=5
    # swallow-ok: a missing or unreadable .head is "not --head" (exit 1)
    ab_cur="$(state_sha "$head_state")" || ab_cur=""
    ab_snap=0
    snap_rc=0
    snap_load || snap_rc=$?
    [ "$snap_rc" -ne 0 ] || [ "$snap_head" != "$ab_head" ] || ab_snap=1
    run_pid=""
    if [ "$ab_snap" -eq 1 ]; then
        run_pid="$snap_pid"
    else
        [ ! -f "$delta_run" ] || read -r run_pid < "$delta_run" || run_pid=""
    fi
    case "$run_pid" in ''|*[!0-9]*) run_pid="" ;; esac
    run_alive=""
    if [ -n "$pr" ] && [ -f "$delta_run" ]; then
        while read -r run_other; do
            case "$run_other" in ''|*[!0-9]*) continue ;; esac
            if [ "$run_other" != "$PPID" ] && kill -0 "$run_other" 2>/dev/null; then run_alive="$run_other"; fi
        done < "$delta_run"
    fi
    if [ "$ab_rc" -ne 0 ]; then
        :
    elif [ "$ab_cur" != "$ab_head" ]; then
        echo "review-round: $ab_head is not the head the last counted round on $branch ran on (${ab_cur:-none}) - nothing to give back" >&2
        ab_rc=1
    elif ! ab_seen="$(ledger_query seen "$ab_head")"; then
        echo "review-round: cannot read the panel ledger for $ab_head, so the round cannot be shown to have reviewed nothing - it is not given back" >&2
        ab_rc=8
    elif [ "$ab_seen" = "seen" ]; then
        echo "review-round: the round on $ab_head has panel rows, so it reviewed something - it is not given back" >&2
        ab_rc=8
    elif [ "$snap_rc" -eq 5 ]; then
        echo "review-round: cannot read the round snapshot $snap_state, so the round's starter and bytes are unknown - it is not given back" >&2
        ab_rc=8
    elif [ -z "$run_pid" ]; then
        echo "review-round: no start caller is recorded for the round on $ab_head, so it cannot be shown to have ended - it is not given back" >&2
        ab_rc=8
    elif [ -n "$run_alive" ] || { [ "$run_pid" != "$PPID" ] && kill -0 "$run_pid" 2>/dev/null; }; then
        echo "review-round: the round on $ab_head is still running (start by pid ${run_alive:-$run_pid}) - it is not given back" >&2
        ab_rc=8
    elif [ "$ab_snap" -eq 1 ] && [ "$snap_complete" = 1 ] \
        && { [ "$run_pid" != "$PPID" ] || [ "$snap_continued" = 1 ]; } && snap_young; then
        echo "review-round: a dead round at $ab_head is younger than two hours ($snap_left min left) - it is not given back" >&2
        ab_rc=8
    elif [ "$ab_snap" -eq 1 ]; then
        restore_snapshot
        case $? in
            0) ;;
            1) ab_rc=8 ;;
            *) echo "review-round: cannot give back the round on $ab_head for $branch from its snapshot" >&2; ab_rc=5 ;;
        esac
        # swallow-ok: a missing counter file after the restore reads as zero
        ab_round="$(cat "$state" 2>/dev/null)" || ab_round=""
        ab_round="${ab_round:-0}"
        # swallow-ok: no .head after the restore prints none
        ab_back="$(state_sha "$head_state")" || ab_back=""
    else
        # swallow-ok: no critic-reviewed head in the start records removes .head below
        ab_back="$(reviewed_head)" || ab_back=""
        ab_to=""
        if [ -f "$delta_state" ] && [ ! -L "$delta_state" ]; then
            read -r _ ab_to _ < "$delta_state" 2>/dev/null || ab_to=""
        fi
        ab_round="$round"
        [ "$ab_to" = "$ab_head" ] || [ "$round" -eq 0 ] || ab_round=$((round - 1))
        tmp_head="$head_state.tmp.$$"
        tmp_state="$state.tmp.$$"
        if [ -n "$ab_back" ]; then
            { printf '%s\n' "$ab_back" > "$tmp_head" && mv "$tmp_head" "$head_state"; } || ab_rc=5  # prim-ok: start's tmp-then-mv idiom under the counter lock; this script does not source prim.sh
        else
            rm -f "$head_state" || ab_rc=5
        fi
        if [ "$ab_rc" -eq 0 ] && [ "$ab_round" != "$round" ]; then
            { printf '%s\n' "$ab_round" > "$tmp_state" && mv "$tmp_state" "$state"; } || ab_rc=5  # prim-ok: start's tmp-then-mv idiom under the counter lock; this script does not source prim.sh
        fi
        rm -f "$tmp_head" "$tmp_state"
        [ "$ab_rc" -eq 0 ] || echo "review-round: cannot give back the round on $ab_head for $branch" >&2
    fi
    SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    [ "$ab_rc" -ne 0 ] || printf '%s %s\n' "$ab_round" "${ab_back:-none}"
    exit "$ab_rc"
fi

if [ "$verb" = "repair-11815" ]; then
    counter_lock || exit 5
    rp_unlock() {
        SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    }
    rp_view="$(LEDGER="$ledger_file" BRANCH="$branch" P="$rp_p" PFP="$rp_pfp" FILES="$rp_files" \
        H1="$rp_h1" H2="$rp_h2" H3="$rp_h3" OUTAGE="$outage_state" SNAP="$snap_state" node -e '
const fs = require("fs"), crypto = require("crypto"), e = process.env;
const sha = (b) => crypto.createHash("sha256").update(b).digest("hex");
const out = (l) => { process.stdout.write(l.join("\n") + "\n"); process.exit(0); };
let buf;
try { buf = fs.readFileSync(e.LEDGER); } catch (err) { process.exit(2); }
const P = Number(e.P), L0 = buf.length;
if (!(P <= L0)) out(["mismatch the ledger is shorter than the captured " + P + " bytes"]);
const hP = crypto.createHash("sha256").update(buf.subarray(0, P));
if (hP.copy().digest("hex") !== e.PFP) out(["mismatch the first " + P + " bytes of the ledger differ from the capture"]);
const fpL0 = hP.update(buf.subarray(P)).digest("hex");
const names = ["round", "free", "scope", "head", "prev", "delta", "cired", "verdicts"];
const want = {};
for (const kv of e.FILES.split(" ")) { const i = kv.indexOf("="); want[kv.slice(0, i)] = kv.slice(i + 1); }
const paths = process.argv.slice(1), have = {};
names.forEach((n, i) => { try { have[n] = sha(fs.readFileSync(paths[i])); } catch (err) { if (err.code !== "ENOENT") process.exit(2); have[n] = "absent"; } });
const show = { prev: "head.prev" };
const one = sha("1\n"), h1 = sha(e.H1 + "\n");
if (fs.existsSync(e.SNAP)) out(["mismatch .start.bak is present"]);
for (const n of names) {
  const ok = have[n] === want[n] || (n === "round" && have[n] === one) || (n === "head" && have[n] === h1 && have.round === one);
  if (!ok) out(["mismatch ." + (show[n] || n) + " does not match the captured 11815 state"]);
}
const stage = have.round === want.round ? "pre" : have.head === h1 ? "I2" : "I1";
let lines = null;
try { lines = fs.readFileSync(e.OUTAGE, "utf8"); } catch (err) { if (err.code !== "ENOENT") process.exit(2); }
if (lines !== null) {
  const f = lines.split("\n").filter(Boolean).map((l) => l.split(" "));
  const good = stage === "I2" && f.length === 2 && f.every((x) => x.length === 6) && f[0][0] === f[1][0] && f[0][1] === f[1][1]
    && /^[0-9]+$/.test(f[0][0]) && Number(f[0][0]) >= P && Number(f[0][0]) <= L0
    && sha(buf.subarray(0, Number(f[0][0]))) === f[0][1]
    && f[0].slice(2).join(" ") === ["repair-11815:3", "3", e.H3, e.H1].join(" ")
    && f[1].slice(2).join(" ") === ["repair-11815:2", "2", e.H2, e.H1].join(" ");
  if (!good) out(["mismatch .outage does not hold exactly the two repair lines"]);
  out(["state final"]);
}
const kinds = new Set(["avail", "finding", "round-scope", "judge-go", "attempt"]);
for (let s = P; s < L0; ) {
  const n = buf.indexOf(0x0a, s), end = n < 0 ? L0 : n + 1;
  const line = buf.subarray(s, n < 0 ? L0 : n);
  let o = null;
  if ([JSON.stringify(e.BRANCH), "\\u", "\\/"].some((t) => line.includes(t))) try { o = JSON.parse(line.toString("utf8")); } catch (err) {}
  if (o && o.branch === e.BRANCH && kinds.has(o.kind)) out(["mismatch a newer round-bearing row of the branch (" + o.kind + ") at byte " + s]);
  s = end;
}
out(["state " + stage, "L0 " + L0, "fp " + fpL0]);
' "$state" "$free_state" "$scope_state" "$head_state" "$prev_state" "$delta_state" "$cired_state" "$verdict_state")" || {
        rp_unlock
        echo "review-round: cannot read the ledger or the round files of $branch" >&2
        exit 5
    }
    rp_get() { printf '%s\n' "$rp_view" | sed -n "s/^$1 //p"; }
    rp_stage="$(rp_get state)"
    if [ -z "$rp_stage" ]; then
        rp_unlock
        echo "review-round: repair-11815 refused - $(rp_get mismatch); nothing was written" >&2
        exit 8
    fi
    if [ "$rp_stage" = final ]; then
        rp_unlock
        echo "already repaired"
        exit 0
    fi
    rp_verb="would give back"
    [ "$apply_arg" -eq 0 ] || rp_verb="gave back"
    rp_rc=0
    if [ "$apply_arg" -eq 1 ]; then
        rp_write() {
            { printf '%s' "$2" > "$1.tmp.$$" && mv "$1.tmp.$$" "$1"; } && return 0  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
            rm -f "$1.tmp.$$"
            return 5
        }
        [ "$rp_stage" != pre ] || rp_write "$state" "1
" || rp_rc=5
        [ "$rp_rc" -ne 0 ] || [ "$rp_stage" = I2 ] || rp_write "$head_state" "$rp_h1
" || rp_rc=5
        [ "$rp_rc" -ne 0 ] || rp_write "$outage_state" "$(rp_get L0) $(rp_get fp) repair-11815:3 3 $rp_h3 $rp_h1
$(rp_get L0) $(rp_get fp) repair-11815:2 2 $rp_h2 $rp_h1
" || rp_rc=5
    fi
    rp_unlock
    if [ "$rp_rc" -ne 0 ]; then
        echo "review-round: repair-11815 could not write the round files of $branch - re-run review-round.sh repair-11815 --apply" >&2
        exit 5
    fi
    printf '%s 3@%s\n%s 2@%s\nround 3 to 1, head %s\n' "$rp_verb" "${rp_h3:0:8}" "$rp_verb" "${rp_h2:0:8}" "${rp_h1:0:8}"
    exit 0
fi

if [ -n "$pr" ]; then
    # shellcheck source=scripts/lib/outside-contributors.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/outside-contributors.sh" || {
        echo "review-round: cannot load scripts/lib/outside-contributors.sh - a --pr round is refused" >&2
        exit 5
    }
    pr_unlock() {
        [ "$verb" != "start" ] || SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    }
    if [ "$verb" = "start" ]; then rr_phase lock; counter_lock || exit 5; fi
    read_round || { pr_unlock; exit 5; }
    pr_used="$round"
    pr_reuse=0
    # swallow-ok: a missing or unreadable .head is "a new head"
    pr_rec="$(cat "$head_state" 2>/dev/null)" || pr_rec=""
    if [ "$round" -ge 1 ] && [ "$pr_rec" = "$head_sha" ]; then
        pr_reuse=1
        pr_used=$((round - 1))
    fi
    rr_phase authorize
    if ! pr_auth="$(outside_pr_authorize "$pr" "$head_sha" "$pr_used")"; then
        pr_unlock
        echo "review-round: PR #$pr at $head_sha is not authorized for a no-checkout review (author not on the allowlist, no recorded approval for exactly this head, the full-round cap used, or the forge could not be read) - nothing was recorded" >&2
        exit 5
    fi
    if [ "$pr_reuse" -eq 1 ]; then
        [ "$verb" != "start" ] || { [ -f "$delta_run" ] && printf '%s\n' "$rr_caller" >> "$delta_run" 2>/dev/null; } || rm -f "$delta_run" 2>/dev/null
        pr_unlock
        if [ "$verb" = "check" ]; then printf '%s %s\n' "$round" "$pr_auth"; else printf '%s\n' "$round"; fi
        exit 0
    fi
    pr_next=$((round + 1))
    if [ "$verb" = "check" ]; then
        printf '%s %s\n' "$pr_next" "$pr_auth"
        exit 0
    fi
    rr_phase persist
    pr_tmp_state="$state.tmp.$$"
    pr_tmp_head="$head_state.tmp.$$"
    # swallow-ok: an unreadable lock status reads as "not the owner", which refuses the write below
    pr_owner="$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$lock_lib" status "." "$branch" 2>/dev/null || true)"
    if [ "$pr_owner" != "$lock_owner" ] \
        || ! printf '%s\n' "$pr_next" > "$pr_tmp_state" \
        || ! printf '%s\n' "$head_sha" > "$pr_tmp_head" \
        || ! { mv "$pr_tmp_state" "$state" && mv "$pr_tmp_head" "$head_state"; }; then  # prim-ok: tmp-then-mv under the counter lock, like start; fixture copies of this script have no scripts/lib
        rm -f "$pr_tmp_state" "$pr_tmp_head"
        pr_unlock
        echo "review-round: cannot persist round $pr_next for PR #$pr under the counter lock" >&2
        exit 5
    fi
    printf '%s\n' "$rr_caller" > "$delta_run" 2>/dev/null || rm -f "$delta_run" 2>/dev/null
    if ! SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1; then
        echo "review-round: persisted round $pr_next for PR #$pr but could not release its counter lock" >&2
        exit 5
    fi
    printf '%s\n' "$pr_next"
    exit 0
fi

if [ "$verb" = "start" ]; then
    rr_phase lock
    counter_lock || exit 5
    start_unlock() {
        SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
            bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
    }
    if ! read_round; then
        start_unlock
        exit 5
    fi
    start_head=""
    if [ -n "$head_sha" ]; then
        # swallow-ok: an unresolvable head takes today's path and writes no snapshot
        start_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || start_head=""
    fi
    rr_phase repeat-keys
    if ! start_repeat="$(repeat_keys "$branch")"; then
        start_unlock
        echo "review-round: cannot read the panel ledger $ledger_file for the repeat check - refusing" >&2
        exit 5
    fi
    if [ -n "$start_repeat" ]; then
        if [ "$full_arg" -eq 0 ] && [ "$round" -ge 1 ] && [ -n "$start_head" ] \
            && start_r="$(reviewed_head)" && increment_of "$start_r" "$start_head" \
            && [ "$inc_merge" -eq 1 ] && [ "$inc_empty" -eq 1 ] && inc_no_markers; then
            start_unlock
            printf '%s carried %s\n' "$round" "$start_r"
            exit 0
        fi
        rs_line="${start_repeat%%$'\n'*}"
        rs_key="${rs_line% *}"
        rs_heads="${rs_line##* }"
        IFS=, read -r -a rs_list <<< "$rs_heads"
        rs_shown=""
        for rs_h in "${rs_list[@]}"; do rs_shown="$rs_shown${rs_shown:+ }${rs_h:0:12}"; done
        rs_head="${start_head:-$(git rev-parse HEAD 2>/dev/null)}"
        CR_LEDGER="$ledger_file" bash "$SCRIPT_DIR/ledger-append.sh" loop-stop --branch "$branch" --head "$rs_head" \
            --stop repeat --key "$rs_key" --heads "$rs_heads" >/dev/null \
            || echo "review-round: NOTE: loop-stop row not recorded" >&2
        start_unlock
        printf 'review-round: REPEAT-STOP - %s was flagged at %s reviewed heads (%s). Escalate to a judge: simplify, cut or defer. No further panel round runs on this branch.\n' \
            "$rs_key" "${#rs_list[@]}" "$rs_shown" >&2
        exit 10
    fi
    snap_wrote=0
    snap_rc=1
    rr_phase snapshot
    [ -z "$start_head" ] || { snap_rc=0; snap_load || snap_rc=$?; }
    if [ "$snap_rc" -eq 5 ]; then
        start_unlock
        echo "review-round: cannot read the round snapshot $snap_state - refusing (cr-reset.sh moves it aside)" >&2
        exit 5
    fi
    if [ "$snap_rc" -eq 0 ] && charged_refuse start; then
        start_unlock
        exit 5
    fi
    if [ "$snap_rc" -eq 0 ]; then
        if ! snap_seen="$(ledger_query seen "$snap_head")"; then
            start_unlock
            echo "review-round: cannot read the panel ledger for $snap_head, the head of the last round's snapshot - refusing" >&2
            exit 8
        fi
        snap_who="$(snap_starter)"
        # swallow-ok: an unreadable round file reads as moved, which never restores
        snap_files="$(snap_node check "$snap_state" "${snap_list[@]}")" || snap_files=moved
        snap_rc=0
        if [ "$snap_seen" = "seen" ]; then
            rm -f "$snap_state" || snap_rc=5
        elif [ "$snap_who" = alive ]; then
            start_unlock
            echo "review-round: the round on $branch at $snap_head is already running (start by pid $snap_pid) - wait for it" >&2
            exit 8
        elif [ "$snap_files" = moved ]; then
            restore_snapshot || [ $? -eq 1 ] || snap_rc=5
        elif [ "$snap_files" = allowed ]; then
            restore_snapshot || snap_rc=5
        elif [ "$snap_head" = "$start_head" ] && [ "$snap_complete" = 1 ] \
            && { [ "$snap_who" = caller ] || [ "$snap_who" = ended ]; }; then
            if ! snap_write continue "$rr_caller"; then
                start_unlock
                echo "review-round: cannot record the restart in the round snapshot $snap_state" >&2
                exit 5
            fi
            printf '%s\n' "$rr_caller" > "$delta_run" 2>/dev/null || rm -f "$delta_run" 2>/dev/null
            start_unlock
            printf '%s\n' "$snap_answer"
            exit 0
        elif [ "$snap_complete" = 1 ] && snap_young; then
            start_unlock
            echo "review-round: a dead round at $snap_head is younger than two hours ($snap_left min left) - a start at another head waits, a restart at $snap_head continues it" >&2
            exit 8
        else
            restore_snapshot || snap_rc=5
        fi
        if [ "$snap_rc" -ne 0 ] || ! read_round; then
            start_unlock
            echo "review-round: cannot give back the round in the snapshot $snap_state" >&2
            exit 5
        fi
    fi
    if [ "$round" -ge 1 ] && [ "$round" -lt 3 ] && [ -n "$head_sha" ]; then
        # swallow-ok: an unresolvable or unrecorded head just takes the normal count
        same_cur="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || same_cur=""
        # swallow-ok: same as above
        same_rec="$(cat "$head_state" 2>/dev/null)" || same_rec=""
        if [ -n "$same_cur" ] && [ "$same_cur" = "$same_rec" ]; then
            SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
                bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1 || true
            printf '%s\n' "$round"
            exit 0
        fi
    fi
    delta_from=""
    delta_reuse=0
    free_count=0
    if [ -e "$free_state" ] || [ -L "$free_state" ]; then
        if [ ! -f "$free_state" ] || [ -L "$free_state" ] \
            || ! free_count="$(awk 'NF { n++ } END { print n + 0 }' "$free_state" 2>/dev/null)"; then
            start_unlock
            echo "review-round: cannot read the free-round record $free_state - refusing (cr-reset.sh moves it aside)" >&2
            exit 5
        fi
    fi
    postcap=0
    [ "$round" -lt 3 ] || postcap=1
    start_class=full
    start_r=""
    inc_l=""
    if [ "$postcap" -eq 0 ]; then
        if [ "$full_arg" -eq 0 ] && [ "$round" -ge 1 ] && [ -n "$start_head" ] \
            && start_r="$(reviewed_head)" && increment_of "$start_r" "$start_head"; then
            increment_class "$start_r" "$start_head"
            start_class="$inc_class"
        fi
    else
        if r8_head="$(reviewed_head)" && [ "$(ledger_query open-blocking "$r8_head")" = open ]; then
            cat >&2 <<'EOF_R8'
review-round: ROUND-3 CAP — rethink before the next fix. Three full rounds did not converge.
Before another delta, send your chief a three-line approach note:
  1. keep, split or redo
  2. why: the finding class that kept coming back
  3. what the next change does differently
A delta that patches the same class again is the loop this cap exists to stop.
EOF_R8
        fi
        rr_phase delta-check
        delta_check
        delta_rc=$?
        if [ "$delta_rc" -ne 0 ]; then
            start_unlock
            exit "$delta_rc"
        fi
        start_class="$delta_class"
        start_r="$delta_from"
    fi
    if [ "$start_class" = carried ]; then
        start_unlock
        printf '%s carried %s\n' "$round" "$start_r"
        exit 0
    fi
    rr_phase real-use
    ru_head="${start_head:-$(git rev-parse HEAD)}"
    if git cat-file -e "$ru_head:scripts/cr/real-use.py" 2>/dev/null \
        && ! python3 -I "$SCRIPT_DIR/real-use.py" --head "$ru_head" --branch "$branch"; then
        start_unlock
        exit 8
    fi
    size0_write=0
    size0_seed=0
    start_size=""
    if [ -n "$start_head" ] && [ -n "$base_sha" ]; then
        rr_phase size
        if ! start_size="$(nontest_size "$start_head")" || [ -z "$start_size" ]; then
            start_unlock
            echo "review-round: cannot size the diff of $branch at $start_head against $base_sha" >&2
            exit 5
        fi
        if [ "$round" -eq 0 ]; then
            size0_write=1
        elif [ -L "$size0_state" ] || { [ -e "$size0_state" ] && [ ! -f "$size0_state" ]; }; then
            start_unlock
            echo "review-round: cannot read the size baseline $size0_state - refusing (cr-reset.sh moves it aside)" >&2
            exit 5
        elif [ ! -e "$size0_state" ]; then
            size0_write=1
            size0_seed=1
        else
            size0_line="$(cat "$size0_state" 2>/dev/null)" || size0_line=""
            size0_re_hex='[0-9a-f]{40}([0-9a-f]{24})?'
            size0_re_armed="^([0-9]+) ($size0_re_hex)\$"
            size0_re_rebase="^rebase ($size0_re_hex) [A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*\$"
            if [[ $size0_line =~ $size0_re_armed ]]; then
                size0_s0="$((10#${BASH_REMATCH[1]}))"
                size0_h0="${BASH_REMATCH[2]}"
                if [ $((2 * start_size)) -ge $((3 * size0_s0)) ] && [ $((start_size - size0_s0)) -ge "$growth_floor" ]; then
                    CR_LEDGER="$ledger_file" bash "$SCRIPT_DIR/ledger-append.sh" loop-stop --branch "$branch" --head "$start_head" \
                        --stop growth --size0 "$size0_s0" --size "$start_size" --ratio "$growth_ratio" --floor "$growth_floor" >/dev/null \
                        || echo "review-round: NOTE: loop-stop row not recorded" >&2
                    start_unlock
                    printf 'review-round: SCOPE-GROWTH BREAKER - %s diff is %s lines (tests and fixtures excluded), %s at round 1 (%s); the limit is %sx and +%s.\n' \
                        "$branch" "$start_size" "$size0_s0" "${size0_h0:0:12}" "$growth_ratio" "$growth_floor" >&2
                    echo "Revert the out-of-scope additions or split the PR. If a judge rules the growth in scope, the chief re-baselines with grant-round.sh --rebaseline." >&2
                    exit 8
                fi
            elif [[ $size0_line =~ $size0_re_rebase ]]; then
                if [ "${BASH_REMATCH[1]}" = "$start_head" ]; then
                    size0_write=1
                else
                    start_unlock
                    echo "review-round: the size re-baseline for $branch was granted for ${BASH_REMATCH[1]:0:12}, not ${start_head:0:12}" >&2
                    exit 8
                fi
            else
                start_unlock
                echo "review-round: cannot parse the size baseline $size0_state - refusing (cr-reset.sh moves it aside)" >&2
                exit 5
            fi
        fi
    fi
    snap_start() {
        [ -n "$start_head" ] || return 0
        rr_phase snapshot-write
        if ! snap_write before "$start_head" "$rr_caller" "$(date +%s)" "$ledger_file" "${snap_list[@]}"; then
            echo "review-round: cannot write the round snapshot $snap_state - no round is started" >&2
            return 5
        fi
        snap_wrote=1
    }
    snap_drop() { [ "$snap_wrote" -eq 0 ] || rm -f "$snap_state"; }
    if ! snap_start; then
        start_unlock
        exit 5
    fi
    if [ "$postcap" -eq 1 ]; then
        delta_rc=0
        if [ "$start_class" = work ] && [ "${delta_reuse:-0}" -eq 0 ]; then
            rr_phase delta-write
            tmp_delta="$delta_state.tmp.$$"
            cired_tmp="$cired_state.tmp.$$"
            bak_delta="$delta_state.bak.$$"
            had_delta=0
            if { [ -n "$delta_verdict" ] || [ "$delta_trigger" = "postcap-ci-red" ]; } && [ -f "$delta_state" ]; then
                had_delta=1
                cp -p "$delta_state" "$bak_delta" 2>/dev/null || delta_rc=5
            fi
            if [ "$delta_rc" -eq 0 ] && [ "$delta_trigger" = "postcap-ci-red" ] && ! ci_red_record; then
                echo "review-round: cannot record the CI-red unlock for $branch" >&2
                delta_rc=5
            fi
            if [ "$delta_rc" -ne 0 ] \
                || ! printf '%s %s %s\n' "$delta_from" "$delta_to" "$delta_trigger" > "$tmp_delta" \
                || ! mv "$tmp_delta" "$delta_state" || # prim-ok: the delta and CI-red files are one rolled-back record, and test-pr-check-rounds copies this script without scripts/lib
                ! { [ "$delta_trigger" != "postcap-ci-red" ] || mv "$cired_tmp" "$cired_state"; }; then
                if [ "$delta_trigger" = "postcap-ci-red" ] && [ -f "$bak_delta" ]; then
                    mv -f "$bak_delta" "$delta_state" 2>/dev/null || true
                elif [ "$delta_trigger" = "postcap-ci-red" ] && [ "$had_delta" -eq 0 ]; then
                    rm -f "$delta_state"
                fi
                rm -f "$tmp_delta" "$bak_delta" "$cired_tmp"
                echo "review-round: cannot record the delta round for $branch" >&2
                delta_rc=5
            elif [ -n "$delta_verdict" ]; then
                tmp_verdicts="$verdict_state.tmp.$$"
                if ! { cat "$verdict_state" 2>/dev/null || [ ! -e "$verdict_state" ]; } > "$tmp_verdicts" \
                    || ! ( for record in $delta_verdict; do
                        printf '%s %s %s\n' "$delta_from" "$delta_to" "$record" || exit 1
                    done ) >> "$tmp_verdicts" \
                    || ! mv "$tmp_verdicts" "$verdict_state"; then  # prim-ok: tmp-then-mv under the counter lock with a restore of .delta; fixture copies of this script have no scripts/lib
                    rm -f "$tmp_verdicts"
                    if [ "$had_delta" -eq 1 ]; then
                        mv -f "$bak_delta" "$delta_state" 2>/dev/null || true
                    else
                        rm -f "$delta_state"
                    fi
                    echo "review-round: cannot record the judge record $delta_verdict for $branch" >&2
                    delta_rc=5
                fi
                rm -f "$bak_delta"
            fi
            rm -f "$bak_delta" "$cired_tmp"
        fi
        if [ "$delta_rc" -ne 0 ]; then
            snap_drop
            start_unlock
            exit "$delta_rc"
        fi
    fi
    rr_phase persist
    counted=1
    case "$start_class" in tests|comments|merge-resolution|fix) counted=0 ;; esac
    [ "${delta_reuse:-0}" -eq 1 ] || [ "$counted" -eq 0 ] || round=$((round + 1))
    if [ "$round" -eq 1 ] && [ "$counted" -eq 1 ] && ! rm -f "$deferred_to_state"; then
        snap_drop
        start_unlock
        echo "review-round: cannot remove $deferred_to_state for a new round 1" >&2
        exit 5
    fi
    if [ "$size0_write" -eq 1 ]; then
        tmp_size0="$size0_state.tmp.$$"
        if ! printf '%s %s\n' "$start_size" "$start_head" > "$tmp_size0" \
            || ! mv "$tmp_size0" "$size0_state"; then  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
            rm -f "$tmp_size0"
            snap_drop
            start_unlock
            echo "review-round: cannot record the size baseline $size0_state for $branch" >&2
            exit 5
        fi
        [ "$size0_seed" -eq 0 ] || echo "review-round: no size baseline for $branch; seeded at $start_size lines" >&2
    fi
    current_owner=$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" status "." "$branch" 2>/dev/null || true)
    if [ "$counted" -eq 0 ]; then
        tmp_free="$free_state.tmp.$$"
        if [ "$current_owner" != "$lock_owner" ] \
            || ! { cat "$free_state" 2>/dev/null || [ ! -e "$free_state" ]; } > "$tmp_free" \
            || ! printf '%s %s %s\n' "$start_r" "$start_head" "$start_class" >> "$tmp_free" \
            || ! mv "$tmp_free" "$free_state"; then  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
            rm -f "$tmp_free"
            snap_drop
            start_unlock
            echo "review-round: cannot record the free $start_class round for $branch under the counter lock" >&2
            exit 5
        fi
    else
        tmp_state="$state.tmp.$$"
        if [ "$current_owner" != "$lock_owner" ] \
            || ! printf '%s\n' "$round" > "$tmp_state" \
            || ! mv "$tmp_state" "$state"; then  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
            rm -f "$tmp_state"
            snap_drop
            start_unlock
            echo "review-round: cannot persist round $round for $branch under the counter lock" >&2
            exit 5
        fi
    fi
    round_head=""
    if [ -n "$head_sha" ]; then
        round_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || round_head=""
    fi
    tmp_prev="$prev_state.tmp.$$"
    if [ "$round" -eq 1 ] && [ "$counted" -eq 1 ]; then
        rm -f "$prev_state"
    elif old_head="$(state_sha "$head_state")" && head_reviewed "$old_head"; then
        { printf '%s\n' "$old_head" > "$tmp_prev" && mv "$tmp_prev" "$prev_state"; } || rm -f "$tmp_prev" "$prev_state"  # prim-ok: start's tmp-then-mv idiom under the counter lock; this script does not source prim.sh
    fi
    tmp_head="$head_state.tmp.$$"
    if [ -z "$round_head" ] \
        || ! printf '%s\n' "$round_head" > "$tmp_head" \
        || ! mv "$tmp_head" "$head_state"; then  # prim-ok: tmp-then-mv under the counter lock; fixture copies of this script have no scripts/lib
        rm -f "$tmp_head" "$head_state" "$prev_state"
    fi
    tmp_scope="$scope_state.tmp.$$"
    if [ -z "$round_head" ] \
        || ! printf '%s %s %s\n' "$round_head" "$start_class" "$postcap" > "$tmp_scope" \
        || ! mv "$tmp_scope" "$scope_state"; then  # prim-ok: start's tmp-then-mv idiom under the counter lock; this script does not source prim.sh
        rm -f "$tmp_scope" "$scope_state"
    fi
    printf '%s\n' "$rr_caller" > "$delta_run" 2>/dev/null || rm -f "$delta_run" 2>/dev/null
    if [ "$postcap" -eq 1 ]; then
        start_answer="$round delta $inc_l"
    elif [ "$start_class" != full ] && [ "$inc_empty" -eq 0 ]; then
        start_answer="$round increment $inc_l"
    else
        start_answer="$round"
    fi
    if [ "$snap_wrote" -eq 1 ] && ! snap_write after "$start_answer" "${snap_list[@]}"; then
        snap_drop
        start_unlock
        echo "review-round: persisted round $round for $branch but could not complete its snapshot - the round stays counted" >&2
        exit 5
    fi
    if ! SHARED_BRANCH_LOCK_NS=himmel-cr-review-round \
        bash "$lock_lib" release-if-owner "." "$branch" "$lock_owner" >/dev/null 2>&1; then
        snap_drop
        echo "review-round: persisted round $round for $branch but could not release its counter lock" >&2
        exit 5
    fi
    printf '%s\n' "$start_answer"
    exit 0
fi

ledger_reader_js='
const fs = require("fs"), cp = require("child_process"), e = process.env;
const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
const SEP = String.fromCharCode(31);
let malformed = 0;
const rows = [];
for (const line of lines) {
  let o;
  try { o = JSON.parse(line); } catch { malformed++; continue; }
  rows.push(o);
}
if (malformed !== 0) {
  process.stdout.write(JSON.stringify({malformed}));
  process.exit(0);
}
const commitCache = new Map();
function isCommit(value) {
  const h = String(value || "");
  if (!commitCache.has(h)) {
    let ok = false;
    try {
      cp.execFileSync("git", ["rev-parse", "--verify", "--quiet", h + "^{commit}"], {stdio: "ignore"});
      ok = true;
    } catch { ok = false; }
    commitCache.set(h, ok);
  }
  return commitCache.get(h);
}
const resolveCache = new Map();
function resolveCommit(value) {
  const h = String(value || "");
  if (h === e.FULL_HEAD) return h;
  if (!/^[0-9a-f]{7,64}$/i.test(h)) return "";
  if (!resolveCache.has(h)) {
    let resolved = "";
    try {
      resolved = cp.execFileSync("git", ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
        {encoding: "utf8", stdio: ["ignore", "pipe", "ignore"]}).trim();
    } catch { resolved = ""; }
    resolveCache.set(h, resolved);
  }
  return resolveCache.get(h);
}
const resolvesToHead = (value) => resolveCommit(value) === e.FULL_HEAD;
// "not re-raised at --head" is only
// meaningful evidence of a fix when --head actually descends from the
// finding own commit — otherwise an unrelated or divergent clean head
// (a stale/incomparable --head) would let a later, never-reviewed commit
// findings get marked fixed with no real evidence either way.
const ancestorCache = new Map();
function isAncestorOfHead(commit, head = e.FULL_HEAD) {
  const h = String(commit || "");
  if (!h) return false;
  if (h === head) return true;
  const key = [h, head].join(SEP);
  if (!ancestorCache.has(key)) {
    let ok = false;
    try {
      cp.execFileSync("git", ["merge-base", "--is-ancestor", h, head], {stdio: "ignore"});
      ok = true;
    } catch { ok = false; }
    ancestorCache.set(key, ok);
  }
  return ancestorCache.get(key);
}
// Merge every amend.set for a (branch, target_head, finding_id, artifact,
// perspective) key in ledger (chronological) order — a later amend field
// wins, a field a later amend never touched keeps its earlier value. Same
// shape as ledger-append.shs own amendsByKey/effective().
// The key gains branch, matching ledger-append.sh,
// clear-review-marker.sh and handover-bridge.sh byte-for-byte. Two
// branches can legitimately sit at the same head, and finding
// ids are minted in per-producer stream order (not globally unique), so an
// amend recorded while judging one branch must never leak into this gate
// judgment of another. A legacy amend row with an empty branch (written
// before branches were stamped) still applies to ANY branch — looked up
// through the same "" bucket every branch checks, merged under whatever
// branch-specific amend exists (branch-specific merges LAST and wins field
// conflicts, since every branch-specific amend post-dates the legacy ones).
const amendsByKey = new Map();
// Past the cutover only a signed lowering amend counts (ledger-amend-auth.js).
for (const o of require(e.AMEND_AUTH).filterRows(rows)) {
  if (o.kind !== "amend" || !o.set || typeof o.set !== "object") continue;
  const k = [o.branch || "", o.target_head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
  amendsByKey.set(k, Object.assign({}, amendsByKey.get(k) || {}, o.set));
}
const amendSetFor = (branch, head, id, artifact, perspective) => {
  const legacy = amendsByKey.get(["", head, id, artifact, perspective].join(SEP));
  const scoped = amendsByKey.get([branch || "", head, id, artifact, perspective].join(SEP));
  return (legacy || scoped) ? Object.assign({}, legacy || {}, scoped || {}) : null;
};
const findingRows = rows.filter((o) => o.kind === "finding" && o.branch === e.BRANCH);
const effectiveFinding = (row) => Object.assign({}, row,
  amendSetFor(row.branch, row.head, row.finding_id, row.artifact || "diff", row.perspective || "off") || {});
const polishSeverity = (severity) => severity === "sug" || severity === "nit";
const upheldKeys = new Map(String(e.UPHELD || "").split("\n").filter((l) => l.startsWith("upheld ")).map((l) => {
  const cut = l.lastIndexOf(" ");
  return [l.slice(7, cut), l.slice(cut + 1)];
}));
const upheldBy = (row) => upheldKeys.get(row.finding_id + "@" + row.head) || "";
const isDisputable = (row, effective) =>
  [row.severity, effective.severity].some((s) => /^(crit|critical|imp|important)$/i.test(String(s || "").trim()));
function earlierPolishRefusal(row, effective) {
  const head = resolveCommit(row.head);
  if (!head) return "unresolvable head";
  if (!isAncestorOfHead(head)) return "non-ancestor head";
  if (row.head !== effective.head) return "re-keyed finding";
  if (!polishSeverity(row.severity) || !polishSeverity(effective.severity)) return "severity requires a decision";
  const fuClass = String(effective.fu_class || "").trim();
  if ((fuClass && fuClass !== "polish") || effective.deferred_to) return "follow-up requires a decision";
  return "";
}
'

upheld_pushbacks() {
    local at="$1" keys key
    # shellcheck disable=SC2016  # JavaScript source is literal here
    keys="$(FULL_HEAD="$at" LEDGER="$ledger" BRANCH="$branch" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" node -e "$ledger_reader_js"'
for (const row of findingRows) {
  const effective = effectiveFinding(row);
  if (String(effective.verdict || "").trim() !== "pushback" || !isDisputable(row, effective)) continue;
  if (row.finding_id && /^[0-9a-f]{40}$/.test(String(row.head || ""))) console.log(row.finding_id + "@" + row.head);
}
' 2>/dev/null)" || return 0
    set --
    while IFS= read -r key; do
        case "$key" in ?*@*) set -- "$@" "$key" ;; esac
    done <<<"$keys"
    [ "$#" -gt 0 ] || return 0
    bash "$HIMMEL_ROOT/scripts/handover/chief-kit/cr-disposition.sh" ruled "branch:$branch" "$at" "$@" 2>/dev/null || return 0
}

_cr_fields_decision() {
    local _rec _n
    for _n in action id row_head row_branch row_artifact row_perspective row_verdict row_polish row_blocking; do
        printf -v "F_$_n" '%s' ''
    done
    while IFS= read -r -d '' _rec; do
        printf -v "F_${_rec%%=*}" '%s' "${_rec#*=}"
    done < <(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{let j;try{j=JSON.parse(s)}catch(e){return}
const w=v=>{if(typeof v!=="string")throw new TypeError("not a string");return v};
const f={
action:()=>w(j.action),
id:()=>w(j.id),
row_head:()=>w(j.head),
row_branch:()=>w(j.branch),
row_artifact:()=>w(j.artifact),
row_perspective:()=>w(j.perspective),
row_verdict:()=>w(j.verdict),
row_polish:()=>j.earlierPolish?" [earlier polish]":"",
row_blocking:()=>j.blocking?"1":""};
for(const k in f){try{process.stdout.write(k+"="+f[k]().replace(/\u0000/g,"").replace(/\n+$/,"")+"\u0000")}catch(e){}}})' 2>/dev/null)
}

if [ "$verb" = "promote" ]; then
    if ! full_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$full_head" ]; then
        echo "review-round: --head $head_sha does not resolve to a commit" >&2
        exit 2
    fi
    full_review="$full_head"
    if [ -n "$review_head_arg" ]; then
        if ! full_review="$(git rev-parse --verify --quiet "$review_head_arg^{commit}" 2>/dev/null)" || [ -z "$full_review" ]; then
            echo "review-round: --review-head $review_head_arg does not resolve to a commit" >&2
            exit 2
        fi
        if [ "$full_review" != "$full_head" ] && ! git merge-base --is-ancestor "$full_review" "$full_head" 2>/dev/null; then
            echo "review-round: --review-head $review_head_arg is not --head or an ancestor of it" >&2
            exit 2
        fi
    fi
    ledger="$git_dir/cr-critic-scores.jsonl"
    if [ ! -f "$ledger" ]; then
        echo "review-round: CR ledger is missing at $ledger" >&2
        exit 5
    fi
    decisions_tmp="$(mktemp -t cr-promote-decisions.XXXXXX)" || { echo "review-round: cannot create scratch state" >&2; exit 1; }
    analysis="$(UPHELD="$(upheld_pushbacks "$full_head")" FULL_HEAD="$full_head" REVIEW_HEAD="$full_review" CHECK_ONLY="$check_only" LEDGER="$ledger" BRANCH="$branch" DECISIONS_FILE="$decisions_tmp" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" node -e "$ledger_reader_js"'
const atHead = findingRows.filter((o) => resolvesToHead(o.head));
// Only a LIVE occurrence at --head is a genuine re-raise: a matching finding at --head that is itself already
// fixed/disproved is a DISPOSITIONED instance, not an open one, and must not
// keep an older agreed row still-open forever just because its fingerprint
// once reappeared. deferred stays LIVE:
// deferred means the issue is REAL and tracked, never fixed, so a deferred
// reappearance must not let an older agreed occurrence of the SAME issue be
// promoted to fixed — that would be a false claim the code changed.
const liveVerdicts = new Set(["", "agreed", "conflict", "unaddressed", "deferred", "pushback"]);
const fpAtHead = new Map();
for (const o of atHead) {
  if (!o.fingerprint) continue;
  const idKey = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
  const effectiveAtHead = effectiveFinding(o);
  if (!liveVerdicts.has(String(effectiveAtHead.verdict || "").trim())) continue;
  if (!fpAtHead.has(o.fingerprint)) fpAtHead.set(o.fingerprint, new Set());
  fpAtHead.get(o.fingerprint).add(idKey);
}
const outLines = [];
const blankRefused = [];
for (let ri = 0; ri < findingRows.length; ri++) {
  const row = findingRows[ri];
  if (!String(row.head || "").trim()) {
    // A row written with no head cannot be amended (amend finds a
    // row by head) and no later commit relates to it. It is skipped only when
    // a row that looks like its retry exists: written later in the ledger, on
    // this branch, at a head that names a commit here, with the same finding id, model,
    // severity, file, artifact and perspective. That row is judged on its own
    // below. Finding ids recur across PRs, so the id alone proves nothing, and
    // even this match is a heuristic: it can pass a blank row that was not a
    // retry. With no such row there is nothing to judge it by, and promote
    // refuses rather than guess.
    const hasTwin = !!row.finding_id && findingRows.some((t, ti) => ti > ri && /^[0-9a-f]{7,64}$/i.test(String(t.head || "")) && isCommit(t.head) &&
      t.finding_id === row.finding_id && (t.artifact || "diff") === (row.artifact || "diff") &&
      (t.perspective || "off") === (row.perspective || "off") && (t.model || "") === (row.model || "") &&
      (t.severity || "") === (row.severity || "") && (t.file || "") === (row.file || ""));
    if (hasTwin) outLines.push(JSON.stringify({action: "skip-blank-head", id: row.finding_id, head: "", branch: row.branch}));
    else blankRefused.push(row.finding_id || "(no id)");
    continue;
  }
  const idKey = [row.head, row.finding_id, row.artifact || "diff", row.perspective || "off"].join(SEP);
  const effective = effectiveFinding(row);
  const verdict = String(effective.verdict || "").trim();
  const isBlocking = isDisputable(row, effective);
  const upheldJudge = isBlocking && verdict === "pushback" ? upheldBy(row) : "";
  let action;
  if (verdict === "fixed" || verdict === "disproved" || verdict === "deferred") action = "skip-terminal";
  else if (verdict === "conflict" || verdict === "unaddressed") action = "warn-unadjudicated";
  else if (verdict === "") action = "still-open-unadjudicated";
  else if (verdict === "pushback") action = isBlocking && !upheldJudge ? "still-open-pushback" : "skip-terminal";
  else if (verdict !== "agreed") continue;
  else if ((row.artifact === "spec" || row.artifact === "plan") && effective.head && !/^[0-9a-f]{7,64}$/i.test(String(effective.head))) {
    // A design-skill finding (artifact exactly spec or plan, head not a commit
    // hex) edits a document outside the tree: no later commit could fix it, so
    // it can never be promoted. The head is the amended one, as in the sweep
    // gate, so a row re-keyed onto a commit stays open. An amend cannot set the
    // artifact, so it cannot relabel a code finding into this case.
    continue;
  } else if (resolvesToHead(row.head)) {
    // A finding raised (and agreed) AT the
    // very head being asserted clean has had no later commit that could have
    // fixed it — promoting it here would stamp an untouched, still-present
    // issue as resolved on zero evidence. Leave it agreed; it needs a real
    // disposition (a follow-up fix at a fresh head, or a deferral), the same
    // way the round-4 cap defers a same-head pending suggestion instead of
    // fabricating a fix for it.
    action = "still-open";
  } else if (!isAncestorOfHead(row.head)) {
    // Not an ancestor of --head: the clean round at --head never actually
    // reviewed past this commit, so its absence there proves nothing.
    action = "still-open";
  } else {
    const fp = effective.fingerprint || "";
    const present = fp ? fpAtHead.get(fp) : null;
    const reraised = !fp || (present && [...present].some((k) => k !== idKey));
    action = reraised ? "still-open" : "promote";
  }
  outLines.push(JSON.stringify({
    action, id: row.finding_id, head: row.head, branch: row.branch,
    artifact: row.artifact || "diff", perspective: row.perspective || "off",
    verdict: upheldJudge ? verdict + ", upheld by judge " + upheldJudge : verdict,
    earlierPolish: action === "still-open-unadjudicated" &&
      !resolvesToHead(row.head) && !earlierPolishRefusal(row, effective),
    blocking: isBlocking,
  }));
}
fs.writeFileSync(e.DECISIONS_FILE, outLines.length ? outLines.join("\n") + "\n" : "");
let refuse = "", blockers = [];
if (e.CHECK_ONLY !== "1") {
  const criticModels = new Set();
  let certifyRefused = false;
  for (const o of rows) {
    if (o.kind !== "avail" || resolveCommit(o.head) !== e.REVIEW_HEAD) continue;
    const model = String(o.model || "").trim().toLowerCase();
    const reason = String(o.reason || "").trim().toLowerCase();
    if (o.status === "ok") criticModels.add(model);
    else if (o.status === "unavailable" && reason === "record-failed") criticModels.delete(model);
    else if (o.status === "unavailable" && reason === "certify-refused") certifyRefused = true;
  }
  const judged = rows.some((o) => o.kind === "judge-go" && o.status === "ok" && Array.isArray(o.outside_readings) && o.branch === e.BRANCH && o.head === e.REVIEW_HEAD);
  const criticOk = !certifyRefused && (criticModels.size > 0 || judged);
  const blockingVerdicts = new Set(["", "agreed", "conflict", "unaddressed", "pushback"]);
  for (const row of findingRows) {
    const eff = effectiveFinding(row);
    if (resolveCommit(eff.head) !== e.REVIEW_HEAD) continue;
    if (eff.severity !== "crit" && eff.severity !== "imp") continue;
    const blockVerdict = String(eff.verdict || "").trim();
    if (!blockingVerdicts.has(blockVerdict) || (blockVerdict === "pushback" && upheldBy(row))) continue;
    blockers.push(String(row.finding_id || "(no id)").trim());
  }
  refuse = criticOk ? (blockers.length ? "blockers" : "") : "critic";
}
process.stdout.write(JSON.stringify({malformed: 0, blank: blankRefused.join(", "), refuse, count: blockers.length, blockers: blockers.join(", ")}));
' 2>/dev/null)"
    node_rc=$?
    malformed="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).malformed)))' 2>/dev/null)" || malformed=""
    if [ "$node_rc" -ne 0 ] || [ -z "$malformed" ]; then
        rm -f "$decisions_tmp"
        echo "review-round: could not evaluate the ledger for promotion" >&2
        exit 1
    fi
    if [ "$malformed" -ne 0 ]; then
        rm -f "$decisions_tmp"
        echo "review-round: malformed CR ledger row(s) — refusing automatic promotion" >&2
        exit 1
    fi
    if ! refusal="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const a=JSON.parse(s);process.stdout.write([a.refuse||"",a.count||0,a.blockers||""].join("|"))})')"; then
        rm -f "$decisions_tmp"
        echo "review-round: could not evaluate the ledger for promotion" >&2
        exit 1
    fi
    IFS="|" read -r refuse_kind refuse_count refuse_ids <<<"$refusal"
    review8="$(printf '%s' "$full_review" | cut -c1-8)"
    if [ "$refuse_kind" = "critic" ]; then
        rm -f "$decisions_tmp"
        echo "review-round: promote refused: no critic row at $review8 - the ledger has no usable availability-ok row at $full_review (a record-failed row cancels its model, a certify-refused row cancels all); run the review round at this head first. Nothing was promoted." >&2
        exit 4
    fi
    if [ "$refuse_kind" = "blockers" ]; then
        rm -f "$decisions_tmp"
        echo "review-round: promote refused: $refuse_count open blocker(s) at $review8: $refuse_ids - fix, defer or disprove each (a pushback needs a judge ruling), then re-run. Nothing was promoted." >&2
        exit 4
    fi
    if ! blank_refused="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).blank||"")))')"; then
        rm -f "$decisions_tmp"
        echo "review-round: could not evaluate the ledger for promotion" >&2
        exit 1
    fi
    if [ -n "$blank_refused" ]; then
        rm -f "$decisions_tmp"
        echo "review-round: finding row(s) with a blank head and no later row on $branch that looks like their retry (same finding id, model, severity, file, artifact and perspective, at a commit that exists here): $blank_refused - the ledger is append-only, so record each again with ledger-append.sh finding --head <sha>; nothing was promoted" >&2
        exit 1
    fi
    head8="$(printf '%s' "$full_head" | cut -c1-8)"
    promoted=0 still_open=0 skip_terminal=0 warn_count=0 blank_skipped=0 write_fail=0
    # shellcheck disable=SC2154
    while IFS= read -r decision || [ -n "$decision" ]; do
        [ -n "$decision" ] || continue
        _cr_fields_decision <<<"$decision" || { write_fail=1; break; }
        action=$F_action
        id=$F_id
        row_head=$F_row_head
        row_branch=$F_row_branch
        row_artifact=$F_row_artifact
        row_perspective=$F_row_perspective
        row_verdict=$F_row_verdict
        if [ "$action" = "skip-blank-head" ] && [ -n "$id" ]; then
            echo "skip-blank-head ${id} (blank head; the row at a real head decides)"
            blank_skipped=$((blank_skipped + 1))
            continue
        fi
        if [ -z "$action" ] || [ -z "$id" ] || [ -z "$row_head" ]; then
            write_fail=1
            break
        fi
        row_head8="$(printf '%s' "$row_head" | cut -c1-8)"
        case "$action" in
            promote)
                sc_rc=0
                [ -n "$F_row_blocking" ] || CR_LEDGER="$ledger" bash "$SCRIPT_DIR/ledger-append.sh" suggestion-check \
                    --branch "$row_branch" --head "$row_head" --id "$id" \
                    --artifact "$row_artifact" --perspective "$row_perspective" >/dev/null 2>&1 || sc_rc=$?
                if [ "$sc_rc" -eq 3 ]; then
                    echo "not-promoted (Suggestion) ${id}@${row_head8}"
                    continue
                fi
                if [ "$sc_rc" -ne 0 ]; then
                    echo "review-round: suggestion-check failed (exit $sc_rc) for ${id}@${row_head8} - promotion stopped" >&2
                    write_fail=5
                    break
                fi
                if [ "$check_only" -eq 1 ]; then
                    echo "would-promote ${id}@${row_head8}"
                    promoted=$((promoted + 1))
                    continue
                fi
                if ! CR_LEDGER="$ledger" bash "$SCRIPT_DIR/ledger-append.sh" amend \
                    --branch "$row_branch" --head "$row_head" --id "$id" \
                    --artifact "$row_artifact" --perspective "$row_perspective" \
                    --set verdict=fixed \
                    --reason "Promoted from agreed: no re-raise at clean round head $head8"; then
                    write_fail=1
                    break
                fi
                echo "promoted ${id}@${row_head8}"
                promoted=$((promoted + 1))
                ;;
            still-open)
                echo "still-open ${id}@${row_head8}"
                still_open=$((still_open + 1))
                ;;
            still-open-unadjudicated)
                row_polish=$F_row_polish
                echo "still-open ${id}@${row_head8} (unadjudicated)$row_polish"
                still_open=$((still_open + 1))
                ;;
            still-open-pushback)
                echo "still-open ${id}@${row_head8} (pushback awaits a judge ruling)"
                still_open=$((still_open + 1))
                ;;
            skip-terminal)
                echo "skip-terminal ${id}@${row_head8} (verdict=${row_verdict})"
                skip_terminal=$((skip_terminal + 1))
                ;;
            warn-unadjudicated)
                echo "WARN unadjudicated ${id}@${row_head8} (verdict=${row_verdict})"
                warn_count=$((warn_count + 1))
                ;;
        esac
    done < "$decisions_tmp"
    rm -f "$decisions_tmp"
    [ "$write_fail" -ne 5 ] || exit 5
    if [ "$write_fail" -ne 0 ]; then
        echo "review-round: ledger write failed during promotion" >&2
        exit 1
    fi
    echo "review-round promote: $promoted promoted, $still_open still-open, $skip_terminal skip-terminal, $warn_count warn, $blank_skipped blank-head skipped (head $head8)"
    [ "$still_open" -eq 0 ] || exit 3
    exit 0
fi

read_round || exit $?

if [ "$round" -lt 1 ]; then
    echo "review-round: $branch is at round $round; automatic deferral starts at round 1 on a change that touches no CI trust path, round 4 otherwise" >&2
    exit 2
fi
if ! full_head="$(git rev-parse --verify --quiet "$head_sha^{commit}" 2>/dev/null)" || [ -z "$full_head" ]; then
    echo "review-round: --head $head_sha does not resolve to a commit" >&2
    exit 2
fi
ledger="$git_dir/cr-critic-scores.jsonl"
if [ ! -f "$ledger" ]; then
    echo "review-round: CR ledger is missing at $ledger" >&2
    exit 5
fi
scope_head="" scope_class="" scope_post=""
if [ -f "$scope_state" ] && [ ! -L "$scope_state" ]; then
    # swallow-ok: an unreadable .scope names no head, so the .delta and .round tests decide
    read -r scope_head scope_class scope_post _ < "$scope_state" 2>/dev/null || scope_head=""
fi
scope_known=0
if [ "$scope_head" = "$full_head" ] && { [ "$scope_post" = 0 ] || [ "$scope_post" = 1 ]; }; then scope_known=1; fi
delta_mode=0
if [ "$scope_known" -eq 1 ]; then
    [ "$scope_post" != 1 ] || delta_mode=1
elif [ "$round" -ge 4 ] && [ -f "$delta_state" ]; then
    delta_reviewed="$(awk '{print $2; exit}' "$delta_state" 2>/dev/null)" || delta_reviewed=""
    [ "$delta_reviewed" = "$full_head" ] && delta_mode=1
fi
early_close=0
if [ "$round" -lt 4 ] && [ "$delta_mode" -eq 0 ]; then early_close=1; fi
if [ "$early_close" -eq 1 ]; then
    early_refuse() {
        echo "review-round: $branch is at round $round; an early close needs $1 - automatic deferral starts at round 4" >&2
        exit 2
    }
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    early_pr="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr list --head "$branch" --state open \
        --json number -q 'if length == 1 then .[0].number else "" end' 2>/dev/null)" || early_pr=""
    case "$early_pr" in
        ''|*[!0-9]*) early_pr="" ;;
    esac
    early_repo="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" repo view --json owner,name,defaultBranchRef \
        --jq '"\(.owner.login)/\(.name) \(.defaultBranchRef.name // "")"' 2>/dev/null)" || early_repo=""
    early_nwo="${early_repo%% *}"
    early_default="${early_repo#* }"
    case "$early_repo" in
        *" "*) ;;
        *) early_refuse "the repository and its default branch, and gh could not read them" ;;
    esac
    [ -n "$early_nwo" ] && [ -n "$early_default" ] \
        || early_refuse "the repository and its default branch, and gh could not read them"
    unset -f trust_path_check 2>/dev/null || true
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if ! . "$HIMMEL_ROOT/scripts/lib/go-gate.sh" 2>/dev/null || ! declare -F trust_path_check >/dev/null 2>&1; then
        early_refuse "the trust-path check, and scripts/lib/go-gate.sh could not be loaded"
    fi
    if [ -n "$early_pr" ]; then
        early_what="PR #$early_pr"
        early_trust="$(trust_path_check "$early_nwo" "$early_pr" "$full_head" "$early_default" "$HIMMEL_ROOT")" || early_trust="refused ${early_trust:-with no reason}"
    else
        early_what="branch $branch"
        # swallow-ok: an empty common dir is refused on the next line (exit 2)
        early_common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || early_common=""
        [ -n "$early_common" ] \
            || early_refuse "the local trust-path check, and git could not resolve the common directory"
        early_trust="$(trust_path_check "local:$early_common" "br-$branch" "$full_head" "$early_default" "$HIMMEL_ROOT")" || early_trust="refused ${early_trust:-with no reason}"
    fi
    case "$early_trust" in
        none) ;;
        "hit "*) early_refuse "a PR that touches no CI trust path, and $early_what touches trust path ${early_trust#hit }" ;;
        *) early_refuse "a trust-path answer of none for $early_what, and the check said: $early_trust" ;;
    esac
fi
cap_reason='Suggestion deferred after the three-round /pr-check cap.'
delta_reason='Finding deferred in the one delta round after the three-round /pr-check cap.'
early_reason='Suggestion deferred: a Suggestions-only round 2 or later closes the review loop on a PR that touches no CI trust path.'
pre_reason='Important finding deferred: the cited code is older than this PR (tagged pre-existing).'
note_reason='Polish finding noted in the PR body: no ticket filed (decisions 746, 762).'
earlier_note_prefix="$note_reason Reviewed through "
earlier_note_reason="$earlier_note_prefix$full_head"
amend_why='deferred by review-round.sh after the three-round cap'
if [ "$delta_mode" -eq 1 ]; then
    defer_reason="$delta_reason"
    round_label="the delta round"
elif [ "$round" -lt 4 ]; then
    defer_reason="$early_reason"
    round_label="round $round"
    amend_why='deferred by review-round.sh: a Suggestions-only round closes the loop on a non-trust PR'
else
    defer_reason="$cap_reason"
    round_label="round $round"
fi

pre_ok=0
if [ "$scope_known" -eq 1 ]; then
    if [ "$scope_post" = 0 ] && { [ "$scope_class" != full ] || [ "$round" -ge 2 ]; }; then pre_ok=1; fi
elif [ "$delta_mode" -eq 0 ] && { [ "$round" -eq 2 ] || [ "$round" -eq 3 ]; }; then pre_ok=1; fi
# shellcheck source=scripts/lib/load-dotenv.sh
# shellcheck disable=SC1091
if ! . "$HIMMEL_ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null \
    || ! . "$HIMMEL_ROOT/scripts/lib/project-mode.sh" 2>/dev/null; then
    echo "review-round: could not load the tracker resolver (scripts/lib/load-dotenv.sh, scripts/lib/project-mode.sh); marker remains pending" >&2
    exit 6
fi
load_dotenv JIRA_PROJECT_KEY >/dev/null 2>&1 || true
if ! defer_tracker="$(project_mode_tracker)"; then
    echo "review-round: the tracker setting could not be resolved (see above); marker remains pending, nothing amended" >&2
    exit 6
fi
tracker_jira=0
if [ "$defer_tracker" = jira ]; then tracker_jira=1; fi
explicit_defer=0
if [[ $defer_to =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then explicit_defer=1; fi
if [ "$explicit_defer" -eq 1 ]; then
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    own_title="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr list --head "$branch" --state open \
        --json title -q 'if length == 1 then .[0].title else "" end' 2>/dev/null)" || own_title=""
    own_proj="${defer_to%-*}" own_num="${defer_to##*-}"
    own_num="${own_num#"${own_num%%[!0]*}"}"
    own_keys="$(printf '%s\n' "$own_title" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | grep "^$own_proj-" | sed -n '1p')" || own_keys=""
    own_keys="$own_keys"$'\n'"$(printf '%s\n' "$branch" | grep -oE '[A-Za-z][A-Za-z0-9]*-[0-9]+' | tr '[:lower:]' '[:upper:]')"
    if printf '%s\n' "$own_keys" | grep -E "^$own_proj-0*$own_num\$" >/dev/null; then
        echo "review-round: --defer-to $defer_to is the PR's own ticket (read from its title or the branch name); ready-check item 7 refuses a coverage line that defers to it. When only polish is left, rerun with neither --defer-to nor CR_DEFER_TO set, which records it with no ticket; a finding that needs a ticket gets a plain follow-up ticket; marker remains pending, nothing amended" >&2
        exit 6
    fi
fi
analysis="$(FULL_HEAD="$full_head" LEDGER="$ledger" BRANCH="$branch" DELTA="$delta_mode" PRE_OK="$pre_ok" PRE_REASON="$pre_reason" CAP_REASON="$cap_reason" DEFER_REASON="$defer_reason" DELTA_REASON="$delta_reason" NOTE_REASON="$note_reason" EARLIER_NOTE_PREFIX="$earlier_note_prefix" EARLIER_NOTE_REASON="$earlier_note_reason" TRACKER_JIRA="$tracker_jira" EXPLICIT_DEFER="$explicit_defer" CR_LEDGER="$ledger" LEDGER_APPEND="$SCRIPT_DIR/ledger-append.sh" AMEND_AUTH="$SCRIPT_DIR/ledger-amend-auth.js" node -e "$ledger_reader_js"'
const findings = new Map(), origSeverities = new Map();
const pending = [], capDeferred = [], blocking = [], unclassified = [], otherOpen = [];
let earlierBlocking = false;
const CAP_REASONS = [e.CAP_REASON, e.DELTA_REASON];
const RANK = {nit: 0, sug: 1, imp: 2, crit: 3};
const rankOf = (s) => (s in RANK ? RANK[s] : -1);
const severityRaisedWithWhenLowered = (raisedAs, effective) =>
  (raisedAs === "crit" || raisedAs === "imp") && rankOf(effective) < rankOf(raisedAs) ? raisedAs : effective;
function suggestionAlone(row) {
  const r = require("child_process").spawnSync("bash", [e.LEDGER_APPEND, "suggestion-check",
    "--branch", row.branch, "--head", row.head, "--id", String(row.finding_id),
    "--artifact", row.artifact || "diff", "--perspective", row.perspective || "off"], {stdio: "ignore"});
  if (r.status === 3) return true;
  if (r.status === 0) return false;
  process.exit(2);
}
function sugClass(fuClass) {
  if (fuClass === "escape") return {fu_class: "escape", class_source: "ledger"};
  if (fuClass === "hardening") return e.TRACKER_JIRA === "1" ? {fu_class: "hardening", class_source: "ledger"} : {fu_class: "polish", class_source: "default"};
  return {fu_class: "polish", class_source: fuClass === "polish" ? "ledger" : "default"};
}
function pendingRow(o, id, severity, fuClass, classSource, extra) {
  return Object.assign({
    id,
    head: e.FULL_HEAD,
    note_head: e.FULL_HEAD,
    artifact: o.artifact || "diff",
    perspective: o.perspective || "off",
    severity,
    fu_class: fuClass,
    fu_why: typeof o.fu_why === "string" ? o.fu_why.trim() : "",
    class: typeof o.class === "string" ? o.class.trim() : "",
    class_source: classSource,
    file: typeof o.file === "string" ? o.file : "",
    line: o.line === undefined || o.line === null ? "" : String(o.line),
    text: typeof o.text === "string" ? o.text.replace(/\s+/g, " ").trim() : ""
  }, extra || {});
}
for (const row of findingRows) {
  const o = effectiveFinding(row);
  const atHead = resolvesToHead(o.head);
  // A design row re-keyed onto this commit can still be a current finding.
  // A prior commit row uses the earlier-round rules and its original tuple.
  if (atHead && (resolvesToHead(row.head) || !resolveCommit(row.head))) {
    const key = [o.finding_id || "?", o.artifact || "diff", o.perspective || "off"].join(SEP);
    if (!origSeverities.has(key)) origSeverities.set(key, String(row.severity || ""));
    findings.set(key, o);
    continue;
  }
  if (!row.head || resolvesToHead(row.head)) continue;
  let verdict = String(o.verdict || "").trim();
  if (verdict === "agreed" && Math.max(rankOf(row.severity), rankOf(o.severity)) === RANK.sug && !earlierPolishRefusal(row, o)
      && suggestionAlone(row)) verdict = "";
  const alreadyNoted = verdict === "deferred" && o.reason === e.EARLIER_NOTE_REASON && o.fu_class === "polish";
  if (verdict && !alreadyNoted) continue;
  const refusal = earlierPolishRefusal(row, o);
  if (refusal) {
    if (!verdict) {
      const later = refusal === "non-ancestor head" && isAncestorOfHead(e.FULL_HEAD, resolveCommit(row.head));
      otherOpen.push(row.finding_id + "@" + row.head + " (" + (later ? "later head" : refusal) + ")");
      if (!later) earlierBlocking = true;
    }
    continue;
  }
  if (alreadyNoted) {
    capDeferred.push({id: row.finding_id, ticket: ""});
    continue;
  }
  pending.push(pendingRow(o, row.finding_id, o.severity, "polish", o.fu_class === "polish" ? "ledger" : "default", {
    head: row.head, note_head: resolveCommit(row.head), noted: true,
    artifact: row.artifact || "diff", perspective: row.perspective || "off",
  }));
}
for (const [key, o] of findings) {
  const id = String(o.finding_id || "?");
  const origSeverity = origSeverities.get(key) || "";
  const severity = severityRaisedWithWhenLowered(origSeverity, String(o.severity || ""));
  const verdict = typeof o.verdict === "string" ? o.verdict.trim() : "";
  const ticket = typeof o.deferred_to === "string" ? o.deferred_to.trim() : "";
  const reason = typeof o.reason === "string" ? o.reason.trim() : "";
  const trackedDeferred = verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket) && reason;
  const carriedNote = reason.startsWith(e.EARLIER_NOTE_PREFIX) &&
    /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/.test(reason.slice(e.EARLIER_NOTE_PREFIX.length));
  const notedPolish = verdict === "deferred" && !ticket && (reason === e.NOTE_REASON || carriedNote) &&
    (severity === "sug" || severity === "nit") && (origSeverity === "sug" || origSeverity === "nit") &&
    String(o.fu_class || "").trim() === "polish";
  const resolved = verdict === "disproved" || trackedDeferred || notedPolish;
  const settled = resolved || verdict === "fixed";
  if (e.DELTA === "1") {
    // The delta round blocks only on Critical or escape-class;
    // every other open finding is deferred. An Important needs an explicit
    // fu_class amend from the adjudicator first: an escape-class Important
    // is fixed in the PR, so it is never deferred by default.
    const fuClass = typeof o.fu_class === "string" ? o.fu_class.trim() : "";
    if ((severity === "crit" || fuClass === "escape") && !resolved) blocking.push(id);
    else if (!resolved && (!verdict || verdict === "agreed") && severity === "imp" && fuClass !== "hardening") unclassified.push(id);
    else if (!resolved && (!verdict || verdict === "agreed")) {
      const c = severity === "imp" ? {fu_class: fuClass, class_source: "ledger"} : sugClass(fuClass);
      pending.push(pendingRow(o, id, severity, c.fu_class, c.class_source));
    }
    else if (trackedDeferred && CAP_REASONS.includes(reason)) capDeferred.push({id, ticket});
    else if (notedPolish && !carriedNote) capDeferred.push({id, ticket: ""});
    else if (!settled) blocking.push(id);
    continue;
  }
  // I1: a Critical is never deferred by the pre_existing field. Only the
  // boolean true on the effective row counts, never a [pre-existing] in text.
  const preExisting = e.PRE_OK === "1" && severity === "imp" && o.pre_existing === true;
  // The finding keeps its own class and none is forced: an escape-class Important
  // is fixed in the PR, and one with no class cannot be told from it, so only a
  // hardening or polish class from the adjudicator defers it.
  const preClass = typeof o.fu_class === "string" ? o.fu_class.trim() : "";
  if (preExisting && !resolved && (!verdict || verdict === "agreed")) {
    if (preClass === "hardening" || preClass === "polish") pending.push(pendingRow(o, id, severity, preClass, "ledger", {reason: e.PRE_REASON}));
    else if (preClass === "escape") blocking.push(id);
    else unclassified.push(id);
  }
  else if (preExisting && trackedDeferred && reason === e.PRE_REASON) capDeferred.push({id, ticket});
  else if ((severity === "crit" || severity === "imp") && !settled) blocking.push(id);
  else if ((severity === "sug" || severity === "nit") &&
           (!verdict || (verdict === "agreed" && (preClass === "escape" || preClass === "hardening")))) {
    const c = sugClass(preClass);
    if (c.fu_class === "escape") blocking.push(id);
    else if (!verdict || c.fu_class === "hardening") pending.push(pendingRow(o, id, severity, c.fu_class, c.class_source));
  }
  else if ((severity === "sug" || severity === "nit") && trackedDeferred &&
           reason === e.DEFER_REASON) {
    capDeferred.push({id, ticket});
  }
  else if (notedPolish && !carriedNote) capDeferred.push({id, ticket: ""});
  else if (!verdict) blocking.push(id);
}
for (const f of pending) f.noted = !!f.noted || (e.EXPLICIT_DEFER !== "1" && f.fu_class === "polish" && polishSeverity(f.severity));
process.stdout.write(JSON.stringify({malformed, pending, capDeferred, blocking, unclassified, otherOpen, earlierBlocking}));
' 2>/dev/null)"
if [ -z "$analysis" ]; then
    echo "review-round: could not evaluate findings at $full_head" >&2
    exit 5
fi
malformed="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).malformed)))' 2>/dev/null)" || malformed=""
if [ -n "$malformed" ] && [ "$malformed" -ne 0 ]; then
    echo "review-round: malformed CR ledger row(s) — refusing automatic disposition" >&2
    exit 5
fi
blocking="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).blocking.join(" ")))' 2>/dev/null)" || blocking=""
pending_count="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).pending.length)))' 2>/dev/null)" || pending_count=""
cap_deferred_count="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).capDeferred.length)))' 2>/dev/null)" || cap_deferred_count=""
if [ -z "$malformed" ] || [ -z "$pending_count" ] || [ -z "$cap_deferred_count" ]; then
    echo "review-round: could not parse the ledger evaluation" >&2
    exit 5
fi
other_open="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).otherOpen.join("\n  ")))')" || exit 5
if [ -n "$other_open" ]; then
    printf 'review-round: open findings outside the earlier-round polish route:\n  %s\n' "$other_open" >&2
fi
if [ -n "$blocking" ] && [ "$delta_mode" -eq 1 ]; then
    echo "review-round: Critical or escape-class finding(s) remain blocking in the delta round: $blocking" >&2
    exit 4
fi
unclassified="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).unclassified.join(" ")))' 2>/dev/null)" || unclassified=""
if [ -n "$unclassified" ] && [ "$delta_mode" -eq 0 ]; then
    echo "review-round: pre-existing Important finding(s) need an explicit fu_class amend before they can be deferred: $unclassified - amend each with --set fu_class=escape (fix it in this PR), --set fu_class=hardening (with its fu_why) or --set fu_class=polish, then re-run defer" >&2
    exit 4
fi
if [ -n "$unclassified" ]; then
    echo "review-round: Important finding(s) in the delta round need an explicit fu_class amend before they can be deferred: $unclassified - amend each with --set fu_class=escape (fix it in this PR) or --set fu_class=hardening (exactly; polish or any other class does not qualify), then re-run defer" >&2
    exit 4
fi
if [ -n "$blocking" ]; then
    echo "review-round: Critical, Important or escape-class finding(s) remain blocking at round $round: $blocking" >&2
    exit 4
fi
if [ "$pending_count" -eq 0 ] && [ "$cap_deferred_count" -eq 0 ]; then
    if [ -n "$other_open" ]; then
        earlier_blocking="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).earlierBlocking)))')" || exit 5
        [ "$earlier_blocking" = false ] || exit 4
    fi
    exit 0
fi

hardening_unreasoned="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const ok=/^(unseen-failure|no-check|vacuous-check|no-recovery|silent-rot)$/;process.stdout.write(JSON.parse(s).pending.filter(f=>f.fu_class==="hardening"&&!ok.test(f.fu_why||"")).map(f=>f.id).join(" "))})')" || exit 5
if [ -n "$hardening_unreasoned" ]; then
    case "$fu_why_arg" in
        unseen-failure|no-check|vacuous-check|no-recovery|silent-rot) ;;
        *)
            echo "review-round: hardening finding(s) with no valid fu_why: $hardening_unreasoned; marker remains pending" >&2
            echo "review-round: supply --fu-why <unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> to recover without rerunning the panel" >&2
            exit 6
            ;;
    esac
fi

ticketed_analysis="$analysis"
ticketed_count="$pending_count"
if [ "$pending_count" -gt 0 ]; then
    ticketed_analysis="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const a=JSON.parse(s);a.pending=a.pending.filter(f=>!f.noted);process.stdout.write(JSON.stringify(a))})')" || exit 5
    ticketed_count="$(printf '%s' "$ticketed_analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(String(JSON.parse(s).pending.length)))')" || exit 5
fi
if [ "$explicit_defer" -eq 0 ] && [ "$ticketed_count" -gt 0 ]; then
    polish_unnotable="$(printf '%s' "$ticketed_analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).pending.filter(f=>f.fu_class==="polish").map(f=>f.id).join(" ")))')" || exit 5
    if [ -n "$polish_unnotable" ]; then
        echo "review-round: pre-existing Important finding(s) classed polish cannot be noted without a ticket: $polish_unnotable; marker remains pending" >&2
        echo "review-round: polish is not filed (decisions 746, 762). Reclassify each with ledger-append.sh amend --set fu_class=hardening --set fu_why=<code> (then supply --fu-override <judge verdict id|decision-N>), or file a plain ticket someone will work, link it from the PR ticket with jira link <PR ticket> <plain ticket>, and supply --defer-to <plain ticket>" >&2
        exit 6
    fi
    if [ "$ticketed_count" -gt 0 ] && ! [[ $fu_override_arg =~ ^(decision-[0-9]+|[A-Z]{2}-j[0-9]+-[0-9]+)$ ]]; then
        echo "review-round: hardening finding(s) are filed only with a named override (decisions 746, 762); marker remains pending" >&2
        echo "review-round: supply --fu-override <judge verdict id of the form XX-jNNNN-N|decision-N> to file them (the id is printed into the ticket and not verified), or file a plain ticket, link it from the PR ticket with jira link <PR ticket> <plain ticket>, and supply --defer-to <plain ticket>; no ticket was filed" >&2
        exit 6
    fi
fi
batch_reused=0
if [ "$early_close" -eq 1 ] && ! [[ $defer_to =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
    # swallow-ok: an unreadable key is not reused; a new batch residual is filed instead
    batch_key="$(sed -n '1p' "$deferred_to_state" 2>/dev/null)" || batch_key=""
    if [[ $batch_key =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
        defer_to="$batch_key"
        batch_reused=1
    fi
fi
pending_list_js='let s="";process.stdin.on("data",d=>s+=d).on("end",()=>JSON.parse(s).pending.forEach((f,i)=>process.stdout.write((i+1)+". "+f.id+" (class: "+(f.class||"unclassified")+")\n"+(f.text?"   "+f.text+"\n":""))))'
primary_root="$HIMMEL_ROOT"
if [ "$pending_count" -gt 0 ]; then
    himmel_common="$(git -C "$HIMMEL_ROOT" rev-parse --git-common-dir 2>/dev/null)" || himmel_common=""
    if [ -n "$himmel_common" ]; then
        case "$himmel_common" in
            /*) ;;
            *) himmel_common="$HIMMEL_ROOT/$himmel_common" ;;
        esac
        resolved_primary="$(cd "$himmel_common/.." 2>/dev/null && pwd)" || resolved_primary=""
        [ -n "$resolved_primary" ] && primary_root="$resolved_primary"
    fi
fi
if [ "$batch_reused" -eq 1 ] && [ "$ticketed_count" -gt 0 ]; then
    batch_comment="$(mktemp -t cr-batch-comment.XXXXXX)" || exit 5
    if ! { printf 'Findings deferred on %s at %s:\n' "$branch" "$full_head" \
            && printf '%s' "$ticketed_analysis" | node -e "$pending_list_js"; } > "$batch_comment"; then
        rm -f "$batch_comment"
        exit 5
    fi
    comment_rc=0
    comment_out="$(JIRA_PROJECT_KEY=${defer_to%%-*} node "$primary_root/scripts/jira/dist/index.js" comment \
        "$defer_to" --comment-file "$batch_comment" 2>&1)" || comment_rc=$?
    rm -f "$batch_comment"
    if [ "$comment_rc" -ne 0 ]; then
        echo "review-round: could not add this round's findings to the batch residual $defer_to; marker remains pending. ${comment_out}" >&2
        echo "review-round: rerun the same command to retry the comment without filing another residual" >&2
        exit 6
    fi
fi
auto_defer=0
if [ "$ticketed_count" -gt 0 ] && ! printf '%s' "$defer_to" | grep -qE '^[A-Z][A-Z0-9]*-[0-9]+$'; then  # pipefail-ok: bounded small input, see comment above
    auto_defer=1
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    pr_title="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 30} "${_RR_GH[@]}" pr list --head "$branch" --state open \
        --json title -q 'if length == 1 then .[0].title else "" end' 2>/dev/null)" || pr_title=""
    residual_parent="$(printf '%s\n' "$pr_title" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | sed -n '1p')" || residual_parent=""
    if [ -z "$residual_parent" ] && [ "$early_close" -eq 1 ]; then
        residual_parent="$(git log --reverse --format=%s "refs/heads/$early_default..$full_head" 2>/dev/null \
            | grep -oE '\[[A-Z][A-Z0-9]*-[0-9]+\]' | sed -n '1{s/^\[//;s/\]$//;p;}')" || residual_parent=""
    fi
    if [ -z "$residual_parent" ]; then
        echo "review-round: $round_label cannot file residuals: no parent ticket in the one open PR title (or, before round 4, the branch's commit subjects); supply --defer-to <ticket> to resume without rerunning the panel" >&2
        exit 6
    fi
fi
if [ "$auto_defer" -eq 1 ] && [ "$early_close" -eq 1 ]; then
    batch_body="$(mktemp -t cr-batch-body.XXXXXX)" || exit 5
    if ! { cat "$HIMMEL_ROOT/scripts/cr/deferred-ticket-body.md" \
            && printf '\nFindings deferred on %s at %s:\n' "$branch" "$full_head" \
            && printf '%s' "$ticketed_analysis" | node -e "$pending_list_js"; } > "$batch_body"; then
        rm -f "$batch_body"
        exit 5
    fi
    if ! batch_why="$(printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const h=JSON.parse(s).pending.filter(f=>f.fu_class==="hardening");const ok=h.map(f=>f.fu_why).find(w=>/^(unseen-failure|no-check|vacuous-check|no-recovery|silent-rot)$/.test(w));process.stdout.write(h.length?(ok||"invalid"):"")})')"; then
        rm -f "$batch_body"
        exit 5
    fi
    batch_class=polish
    batch_why_args=()
    if [ -n "$batch_why" ]; then
        batch_class=hardening
        if [ "$batch_why" = invalid ]; then batch_why="$fu_why_arg"; fi
        case "$batch_why" in
            unseen-failure|no-check|vacuous-check|no-recovery|silent-rot) batch_why_args=(--fu-why "$batch_why" --fu-override "$fu_override_arg") ;;
            *)
                rm -f "$batch_body"
                echo "review-round: the batch holds a hardening finding but none has a valid fu_why; marker remains pending" >&2
                echo "review-round: supply --fu-why <unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> to recover without rerunning the panel" >&2
                exit 6
                ;;
        esac
    fi
    create_rc=0
    created="$(JIRA_PROJECT_KEY=${residual_parent%%-*} node "$primary_root/scripts/jira/dist/index.js" create \
        --type Task --title "Review follow-ups for $branch" --sector 'Ship loop' --labels standalone \
        --desc-file "$batch_body" --residual-of "$residual_parent" --fu-class "$batch_class" ${batch_why_args[@]+"${batch_why_args[@]}"} \
        --new-reason "review-round: early-close batch residual for ${branch} at ${full_head}; no batch key was remembered for this branch")" || create_rc=$?
    rm -f "$batch_body"
    defer_to="$(printf '%s\n' "$created" | sed -nE 's/^Created ([A-Z][A-Z0-9]*-[0-9]+)$/\1/p')"
    if [ "$create_rc" -ne 0 ] || ! [[ $defer_to =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
        echo "review-round: could not file the batch residual for $branch; marker remains pending. ${created}" >&2
        echo "review-round: supply --defer-to <ticket> to recover without rerunning the panel" >&2
        exit 6
    fi
    if ! printf '%s\n' "$defer_to" > "$deferred_to_state.tmp.$$" \
        || ! mv "$deferred_to_state.tmp.$$" "$deferred_to_state"; then  # prim-ok: tmp-then-mv; fixture copies of this script have no scripts/lib
        rm -f "$deferred_to_state.tmp.$$"
        echo "review-round: filed $defer_to but could not record it in $deferred_to_state; marker remains pending" >&2
        echo "review-round: supply --defer-to $defer_to to recover without filing another residual" >&2
        exit 5
    fi
    auto_defer=0
fi

_cr_fields_pending() {
    local _rec _n
    for _n in finding_id artifact perspective fu_class finding_reason finding_noted finding_head fu_why finding_class finding_text; do
        printf -v "F_$_n" '%s' ''
        printf -v "F_${_n}_seen" '%s' ''
    done
    while IFS= read -r -d '' _rec; do
        printf -v "F_${_rec%%=*}" '%s' "${_rec#*=}"
        printf -v "F_${_rec%%=*}_seen" '%s' 1
    done < <(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{let j;try{j=JSON.parse(s)}catch(e){return}
const w=v=>{if(typeof v!=="string")throw new TypeError("not a string");return v};
const f={
finding_id:()=>w(j.id),
artifact:()=>w(j.artifact),
perspective:()=>w(j.perspective),
fu_class:()=>w(j.fu_class),
finding_reason:()=>w(j.reason||""),
finding_noted:()=>w(j.noted?"1":"0"),
finding_head:()=>w(j.head),
fu_why:()=>w(j.fu_why||""),
finding_class:()=>w(j.class),
finding_text:()=>w(j.text||"")};
for(const k in f){try{process.stdout.write(k+"="+f[k]().replace(/\u0000/g,"").replace(/\n+$/,"")+"\u0000")}catch(e){}}})' 2>/dev/null)
}

ids_tmp="$(mktemp -t cr-round-ids.XXXXXX)" || exit 5
verdicts_tmp="$(mktemp -t cr-round-verdicts.XXXXXX)" || { rm -f "$ids_tmp"; exit 5; }
if ! printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const finding of JSON.parse(s).pending) process.stdout.write(JSON.stringify(finding)+"\n")})' > "$ids_tmp" \
    || ! printf '%s' "$analysis" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const finding of JSON.parse(s).capDeferred) if(finding.ticket) process.stdout.write("VERDICT ["+finding.id+"] = deferred -> "+finding.ticket+"\n")})' > "$verdicts_tmp"; then
    rm -f "$ids_tmp" "$verdicts_tmp"
    echo "review-round: could not prepare the deferred finding recovery state" >&2
    exit 5
fi
amend_rc=0
# shellcheck disable=SC2154
while IFS= read -r finding_identity || [ -n "$finding_identity" ]; do
    [ -n "$finding_identity" ] || continue
    _cr_fields_pending <<<"$finding_identity" || { amend_rc=5; break; }
    finding_id=$F_finding_id
    artifact=$F_artifact
    perspective=$F_perspective
    fu_class=$F_fu_class
    finding_reason=$F_finding_reason
    if [ -z "$finding_id" ] || [ -z "$artifact" ] || [ -z "$perspective" ] || [ -z "$fu_class" ]; then
        amend_rc=5
        break
    fi
    finding_noted=$F_finding_noted
    if [ "$finding_noted" != 0 ] && [ "$finding_noted" != 1 ]; then
        amend_rc=5
        break
    fi
    if [ "$finding_noted" = 1 ]; then
        finding_head=$F_finding_head; [ -n "$F_finding_head_seen" ] || { amend_rc=5; break; }
        finding_note_reason="$note_reason"
        [ "$finding_head" = "$full_head" ] || finding_note_reason="$earlier_note_reason"
        if ! bash "$SCRIPT_DIR/ledger-append.sh" amend \
            --branch "$branch" --head "$finding_head" --id "$finding_id" \
            --artifact "$artifact" --perspective "$perspective" \
            --set verdict=deferred --set fu_class=polish --set reason_code=polish \
            --set class=unattributed --set "reason=$finding_note_reason" \
            --reason "$amend_why"; then
            amend_rc=5
            break
        fi
        continue
    fi
    fu_why=""
    fu_why_args=()
    if [ "$fu_class" = "hardening" ]; then
        fu_why=$F_fu_why
        case "$fu_why" in
            unseen-failure|no-check|vacuous-check|no-recovery|silent-rot) ;;
            *) fu_why="$fu_why_arg" ;;
        esac
        case "$fu_why" in
            unseen-failure|no-check|vacuous-check|no-recovery|silent-rot) fu_why_args=(--fu-why "$fu_why" --fu-override "$fu_override_arg") ;;
            *)
                echo "review-round: finding $finding_id is hardening but has no valid fu_why; marker remains pending" >&2
                echo "review-round: supply --fu-why <unseen-failure|no-check|vacuous-check|no-recovery|silent-rot> to recover without rerunning the panel" >&2
                amend_rc=6
                break
                ;;
        esac
    fi
    if [ "$auto_defer" -eq 1 ]; then
        finding_class=$F_finding_class
        finding_text=$F_finding_text
        if [ -z "$F_finding_class_seen" ]; then
            amend_rc=5
            break
        fi
        if [ -z "$F_finding_text_seen" ]; then
            amend_rc=5
            break
        fi
        class_args=()
        body_file="$HIMMEL_ROOT/scripts/cr/deferred-ticket-body.md"
        body_tmp=""
        class_line=""
        if [ -n "$finding_class" ]; then
            class_args=(--class "$finding_class")
        else
            echo "review-round: finding $finding_id has no class id; omitting --class" >&2
            class_line='class: unclassified'
        fi
        if [ -n "$class_line" ] || [ -n "$finding_text" ]; then
            if ! body_tmp="$(mktemp -t cr-residual-body.XXXXXX)"; then
                amend_rc=5
                break
            fi
            if ! { cat "$body_file" \
                    && { [ -z "$class_line" ] || printf '\n%s\n' "$class_line"; } \
                    && { [ -z "$finding_text" ] || printf '\nFinding on %s at %s:\n%s\n' "$branch" "$full_head" "$finding_text"; }; } > "$body_tmp"; then
                rm -f "$body_tmp"
                amend_rc=5
                break
            fi
            body_file="$body_tmp"
        fi
        create_rc=0
        created="$(JIRA_PROJECT_KEY=${residual_parent%%-*} node "$primary_root/scripts/jira/dist/index.js" create \
            --type Task --title "Deferred /pr-check finding $finding_id" --sector 'Ship loop' --labels standalone \
            --desc-file "$body_file" \
            --residual-of "$residual_parent" --fu-class "$fu_class" ${fu_why_args[@]+"${fu_why_args[@]}"} ${class_args[@]+"${class_args[@]}"} \
            --new-reason "review-round: deferred finding ${finding_id} on ${branch} at ${full_head}; one residual per finding")" || create_rc=$?
        if [ -n "$body_tmp" ]; then rm -f "$body_tmp"; fi
        defer_to="$(printf '%s\n' "$created" | sed -nE 's/^Created ([A-Z][A-Z0-9]*-[0-9]+)$/\1/p')"
        if [ "$create_rc" -ne 0 ] || ! [[ $defer_to =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
            echo "review-round: could not file residual for $finding_id; marker remains pending. ${created}" >&2
            echo "review-round: supply --defer-to <ticket> to recover without rerunning the panel" >&2
            amend_rc=6
            break
        fi
    fi
    defer_why="${finding_reason:-$defer_reason}"
    case "$defer_why" in
        "$pre_reason") defer_code='pre-existing' ;;
        "$early_reason") defer_code='polish' ;;
        *) defer_code='post-cap' ;;
    esac
    if ! bash "$SCRIPT_DIR/ledger-append.sh" amend \
        --branch "$branch" --head "$full_head" --id "$finding_id" \
        --artifact "$artifact" --perspective "$perspective" \
        --set verdict=deferred --set "deferred_to=$defer_to" --set "fu_class=$fu_class" ${fu_why:+--set "fu_why=$fu_why"} \
        --set "reason_code=$defer_code" \
        --set class=unattributed --set "reason=$defer_why" \
        --reason "$amend_why"; then
        amend_rc=5
        break
    fi
    printf 'VERDICT [%s] = deferred -> %s\n' "$finding_id" "$defer_to" >> "$verdicts_tmp"
done < "$ids_tmp"
rm -f "$ids_tmp"
if [ "$amend_rc" -ne 0 ]; then
    rm -f "$verdicts_tmp"
    exit "$amend_rc"
fi

write_recovered_verdicts() {
    verdict_mode="$1"
    existing_verdicts="$2"
    merged_tmp="$(mktemp -t cr-round-merged.XXXXXX)" || return 5
    dedup_tmp="$(mktemp -t cr-round-dedup.XXXXXX)" || { rm -f "$merged_tmp"; return 5; }
    : > "$merged_tmp"
    if [ -f "$existing_verdicts" ] && ! cat "$existing_verdicts" >> "$merged_tmp"; then
        rm -f "$merged_tmp" "$dedup_tmp"
        return 5
    fi
    if ! cat "$verdicts_tmp" >> "$merged_tmp" \
        || ! awk 'NF && !seen[$0]++' "$merged_tmp" > "$dedup_tmp" \
        || ! bash "$SCRIPT_DIR/write-verdicts.sh" "$verdict_mode" --branch "$branch" < "$dedup_tmp"; then
        rm -f "$merged_tmp" "$dedup_tmp"
        return 5
    fi
    rm -f "$merged_tmp" "$dedup_tmp"
    return 0
}

if ! write_recovered_verdicts prior-blocking "$git_dir/cr-prior-blocking/$branch" \
    || ! write_recovered_verdicts aggregate "$git_dir/cr-aggregate-verdicts/$branch"; then
    rm -f "$verdicts_tmp"
    exit 5
fi
rm -f "$verdicts_tmp"
bash "$SCRIPT_DIR/clear-review-marker.sh" "$branch"

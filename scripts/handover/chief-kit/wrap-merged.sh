#!/usr/bin/env bash
# scripts/handover/chief-kit/wrap-merged.sh - a worker's MERGED and
# WRAPPED in one call. Replaces the chief's separate turns: check the merge,
# drop the worker from the fleet, pull the primary, log it, re-render the board.
#
# Usage: wrap-merged.sh --doc <chief doc> --fleet <manifest> <worker doc> [--pr <n>]
#        wrap-merged.sh --doc <chief doc> --fleet <manifest> --unmerged <worker doc>
# --unmerged retires a WRAPPED worker with no merged PR: step retire, then the board.
#
# Steps, in order; the first failure stops the run, names the step on stderr and
# exits with the rc shown. A failure after pr-state proved the merge still re-renders
# the board (its rc ignored), so a stopped wrap never leaves the board stale:
#   1. pr-state   the PR must be MERGED, read through close-facts.sh's pr_merged_commit (rc 3 if not or
#                 unreadable; rc 2 if no PR can be found). <n> is --pr, else the newest `READY <n>` / `PR <n>`
#                 in the worker doc. The sha recorded is mergeCommit.oid - never
#                 the head a worker's own READY bullet names, which is the PR head.
#   2. retire     the queue lock on <worker doc> is free (rc 3); its newest `## Results` marker-bullet (the
#                 `## Chief Rulings` / `## Console Rulings` sections count) is WRAPPED or HALTED (rc 4); no
#                 session-scratchpad clone the doc names holds a commit on no remote (rc 8;
#                 WM_FETCH_TIMEOUT, default 30 s); proof-validate.py records the proof handoff (rc 9); an owed
#                 proof of a merged PR is woken (PROOF-ESCAPED) or refuses (rc 11); ended launch attempts are
#                 settled; `fleet-manifest.sh remove` (rc 1). <worker doc> is resolved to its absolute
#                 physical path.
#   3. pull       git -C <primary> fetch origin main into refs/remotes/origin/main, then merge --ff-only that ref (rc 5).
#   4. log        one chief-doc bullet, skipped when `MERGED #<n> → <sha8>`
#                 is already in the doc (rc 6):
#                 MERGED #<n> → <sha8> (<label>, <ticket> <status>). <label> WRAPPED.
#                 <status> is read with the Jira CLI `get`; this script never
#                 transitions a ticket. An unreadable status is `?`.
#   4b. worktree  best effort, never fails the wrap: the worker doc's resume_cwd, when it is a
#                 `<repo>/.claude/worktrees/<name>` path, goes through `worktree.sh prune --only`
#                 (run from <repo>; a dirty, unmerged, locked or in-use tree and the primary
#                 checkout are refused there; an `in use` refusal is retried 3 times, WM_PRUNE_WAIT
#                 2 s apart). Prints worktree=pruned|gone|kept:<reason> <path>|skip:<why>.
#                 Seam: WM_WORKTREE (one executable, else worktree.sh beside this kit).
#   5. board      board.mjs --doc <chief doc> --changed (rc 7); its output is
#                 passed through. board.mjs rc 3 (its tick stalled) is a warning,
#                 not a failure: the chief's board timer re-renders the board.
#   5. tracker    best effort, never fails the wrap: when the chief doc has a
#                 `tracker:` line, jira mirror + jira versions (snapshot next to the
#                 mirror) + tracker.py render, each under WM_TRACKER_TIMEOUT (120 s).
#                 Prints tracker=CHANGED|UNCHANGED|failed:<why>|skip. Publishing the
#                 artifact stays the chief's job. Seam: WM_TRACKER_PY. With a
#                 `focus-version:` line (or `auto`, or none beside a `release:` line) the page belongs to focus-refresh.sh (step 5c):
#                 mirror + versions still run, the render does not (tracker=skip:focus).
#   5b. remaining the chief doc's `remaining-board: <version>` line renders that version's open tickets,
#                 grouped by the plan's priority line, to <doc dir>/roadmap-remaining-<version>.md from the
#                 mirror step 5 just refreshed. Prints remaining=CHANGED|UNCHANGED|failed:<why>|skip[:<why>].
#   5c. focus     best effort, never fails the wrap: the chief doc's `focus-version:` line (a version, `auto`,
#                 or no line beside `release: <R>`; `none` skips) runs focus-refresh.sh under WM_FOCUS_TIMEOUT (default FOCUS_REFRESH_BUDGET + 30 s) and prints focus=ok|busy|DIRTY:<age>|
#                 FAILED:<stage>|skip. Seam: WM_FOCUS. After focus=ok each line of
#                 <doc dir>/focus-drift.txt is printed as `drift: <line>`.
#   6. board      (as above)
# A re-run therefore finishes whatever an earlier run stopped before, and writes
# nothing twice. Calls the existing chief-kit scripts and modifies none.
#
# Test seams (env): WM_GH WM_GIT WM_BOARD WM_JIRA WM_PRIMARY WM_FETCH_TIMEOUT PROOF_WAKE_PYTHON.
# Platform guard: Linux bash 3.2+ (fleet-manifest.sh needs flock + jq).
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "wrap-merged: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/wrap-merged.sh || exit 96

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh"
# shellcheck source=scripts/lib/flock.sh
. "$HERE/../../lib/flock.sh" || exit 2
git_env_scrub
# shellcheck source=scripts/lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh" || exit 2
# shellcheck source=scripts/lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh"
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
GH="${WM_GH:-$GH_READ_BIN}"
GIT="${WM_GIT:-git}"
if [ -n "${WM_BOARD:-}" ]; then BOARD=("$WM_BOARD"); else BOARD=(node "$HERE/board.mjs"); fi
if [ -n "${WM_TRACKER_PY:-}" ]; then TRACKER=("$WM_TRACKER_PY"); else TRACKER=(python3 "$HERE/tracker.py"); fi
if [ -n "${WM_FOCUS:-}" ]; then FOCUS=("$WM_FOCUS"); else FOCUS=(bash "$HERE/focus-refresh.sh"); fi
if [ -n "${WM_WORKTREE:-}" ]; then WORKTREE=("$WM_WORKTREE"); else WORKTREE=(bash "$HERE/../../worktree.sh"); fi

usage() { echo "usage: wrap-merged.sh --doc <chief doc> --fleet <manifest> <worker doc> [--pr <n>] | --unmerged <worker doc>" >&2; exit 2; }
BOARD_ON_FAIL=""
fail()  {
    echo "wrap-merged: step $1 failed: $2" >&2
    [ -z "$BOARD_ON_FAIL" ] || "${BOARD[@]}" --doc "$DOC" --changed >&2 || true
    exit "$3"
}

DOC=""; FLEET=""; WORKER=""; PR=""; UNMERGED=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --doc|--fleet|--pr) [ "$#" -ge 2 ] || usage
            case "$1" in --doc) DOC="$2" ;; --fleet) FLEET="$2" ;; --pr) PR="$2" ;; esac
            shift 2 ;;
        --unmerged) UNMERGED=1; shift ;;
        -*) usage ;;
        *) [ -z "$WORKER" ] || usage; WORKER="$1"; shift ;;
    esac
done
{ [ -n "$DOC" ] && [ -n "$FLEET" ] && [ -n "$WORKER" ]; } || usage
{ [ -f "$DOC" ] && [ -f "$WORKER" ]; } || { echo "wrap-merged: chief doc or worker doc is not a file" >&2; exit 2; }
WORKER="$(cd "$(dirname "$WORKER")" && pwd -P)/${WORKER##*/}"
# shellcheck source=scripts/handover/chief-kit/close-facts.sh
. "$HERE/close-facts.sh" || fail retire "cannot load close-facts.sh" 3

results_tail_status() {
    local tmp out
    if ! grep -qE '^## Results( |$)' "$1"; then worker_tail_status "$1"; return; fi
    tmp="$(mktemp "${TMPDIR:-/tmp}/wrap-merged-results.XXXXXX")" || return 1
    awk '/^## Results( |$)/ { seen = 1; keep = 1; next } /^## / { keep = seen && ($0 ~ /^## (Chief|Console) Rulings( |$)/); next } keep' "$1" > "$tmp" \
        || { rm -f "$tmp"; return 1; }
    out="$(worker_tail_status "$tmp")"
    rm -f "$tmp"
    printf '%s' "$out"
}

scratch_clone_check() {
    local raw paths clones="" orig stripped path root d up below g dir remotes remote out err unpushed
    local rc=0 tmo="${WM_FETCH_TIMEOUT:-30}"
    raw="$(grep -oE '[^[:space:]`"'"'"'()<>,;*]*/claude-[0-9]+/[^/[:space:]]+/[^/[:space:]]+/scratchpad/[^[:space:]`"'"'"'()<>,;*]+' "$WORKER")" || rc=$?
    [ "$rc" -le 1 ] || fail retire "cannot scan $WORKER for session-scratchpad clones (grep rc=$rc)" 8
    paths="$(printf '%s\n' "$raw" | sort -u)" || fail retire "cannot sort the session-scratchpad paths named in $WORKER" 8
    while IFS= read -r orig; do
        [ -n "$orig" ] || continue
        stripped="$orig"
        while :; do case "$stripped" in *[.:!?]) stripped="${stripped%?}" ;; *) break ;; esac; done
        for path in "$orig" "$stripped"; do
            root="${path%%/scratchpad/*}/scratchpad"
            d="$path"
            while [ "$d" != "$root" ] && [ ! -d "$d" ]; do d="${d%/*}"; done
            [ "$d" != "$root" ] || continue
            up="$d"
            while [ "$up" != "$root" ] && [ -n "$up" ]; do
                if [ -e "$up/.git" ]; then clones="$clones$up"$'\n'; break; fi
                up="${up%/*}"
            done
            below="$(find "$d" -maxdepth 3 -type d -name .git -prune)" \
                || fail retire "cannot scan $d, named by the doc, for session-scratchpad clones; fix its permissions or move the clones under ~/.himmel/scratch" 8
            while IFS= read -r g; do
                [ -n "$g" ] && clones="$clones${g%/.git}"$'\n'
            done <<EOF
$below
EOF
        done
    done <<EOF
$paths
EOF
    clones="$(printf '%s' "$clones" | sort -u)" || fail retire "cannot sort the session-scratchpad clones named in $WORKER" 8
    while IFS= read -r dir; do
        [ -n "$dir" ] || continue
        case "$tmo" in ''|*[!0-9]*) tmo=0 ;; esac
        [ "$tmo" -gt 0 ] || fail retire "WM_FETCH_TIMEOUT must be a positive integer (seconds); it bounds the remote refresh of $dir" 8
        err=""
        if ! remotes="$(git_clean -C "$dir" remote 2>&1)"; then
            err="cannot list remotes: $remotes"
        else
            while IFS= read -r remote; do
                [ -n "$remote" ] || continue
                if ! out="$(GIT_TERMINAL_PROMPT=0 timeout -k 5 "$tmo" git -c core.hooksPath=/dev/null -C "$dir" fetch --prune --quiet -- "$remote" 2>&1)"; then  # gnu-ok: Linux-only kit
                    err="remote $remote: $out"
                    break
                fi
            done <<EOF
$remotes
EOF
        fi
        [ -z "$err" ] || fail retire "cannot inspect the session-scratchpad clone $dir the doc names: cannot refresh its remote branches first (git failed: $err); fix the remote or move the clone under ~/.himmel/scratch" 8
        unpushed="$(git_clean -C "$dir" rev-list -n 1 --all --not --remotes 2>&1)" \
            || fail retire "cannot inspect the session-scratchpad clone $dir the doc names (git failed: $unpushed); fix it or move the clone under ~/.himmel/scratch" 8
        [ -z "$unpushed" ] \
            || fail retire "the doc names the session-scratchpad clone $dir, which holds commits on no remote (e.g. $unpushed); push them to a staging branch or move the clone under ~/.himmel/scratch" 8
    done <<EOF
$clones
EOF
}

proof_backstop() {
    local label="$1" bucket="$2" repo merged nwo spool pr sha ts rc out ids="" id line first_pr="" unsettled=""
    local -a pr_args=()
    local py="${PROOF_WAKE_PYTHON:-python3}"
    [[ $label =~ ^N[0-9]+[a-z]*$ ]] || return 0
    [ -n "$(doc_ready_prs "$WORKER")" ] || return 0
    repo="$(doc_repo "$WORKER")"
    [ -n "$repo" ] || fail retire "owed proof state not settled: cannot resolve the repo for $WORKER: no named worktree resolves and the bucket has no registry repo; add the bucket to the handover registry or name the worktree in the doc" 11
    merged="$(CLOSE_FACTS_GH="$GH" doc_merged_prs "$repo" "$WORKER")" \
        || fail retire "owed proof state not settled: cannot read the merge state of the PRs in $WORKER (gh could not be read or timed out); retry shortly" 11
    [ -n "$merged" ] || return 0
    nwo="$(origin_nwo "$repo")" || fail retire "owed proof state not settled: cannot resolve the GitHub repo of $WORKER" 11
    spool="$(. "$HERE/../../lib/ticket-status.sh" && ts_state_dir)/owe-spool.jsonl" \
        || fail retire "owed proof state not settled: cannot resolve the spool path of $WORKER" 11
    while read -r pr sha ts; do
        [ -n "$pr" ] || continue
        [ -n "$first_pr" ] || first_pr="$pr"
        pr_args+=(--pr "$pr" --merge-sha "$sha" --merge-ts "$ts")
    done <<EOF
$merged
EOF
    out="$("$py" "$HERE/proof_wake.py" check --backstop --pull --label "$label" --bucket "$bucket" --doc "$WORKER" --repo "$nwo" --spool "$spool" "${pr_args[@]}" 2>&1)"; rc=$?
    case "$rc" in
        0) return 0 ;;
        12) ;;
        *) printf '%s\n' "$out" >&2
           fail retire "owed proof state not settled: the owed-proof state of $WORKER could not be read (rc $rc); run it, rewake it, or rebuild it from PR #$first_pr's body" 11 ;;
    esac
    while IFS= read -r line; do
        case "$line" in
            "BLOCKING "*)
                id="$(printf '%s' "$line" | awk '{print $2}')"
                if [[ $id =~ ^o[1-9][0-9]*$ ]]; then ids="$ids $id"; else unsettled="${unsettled:-${line#BLOCKING }}"; fi ;;
        esac
    done <<EOF
$out
EOF
    if [ -n "$unsettled" ]; then
        printf '%s\n' "$out" >&2
        fail retire "owed proof state not settled: $unsettled; run it, rewake it, or rebuild it from PR #$first_pr's body" 11
    fi
    for id in $ids; do
        bash "$HERE/owe.sh" rewake --bucket "$bucket" --id "$id" --wake now --reason "escaped the wrap gate ($label)" >/dev/null \
            || fail retire "owed proof state not settled: $id; run it, rewake it, or rebuild it from PR #$first_pr's body (owe.sh rewake refused it)" 11
    done
    if ! out="$("$py" "$HERE/proof_wake.py" check --backstop --bucket "$bucket" --doc "$WORKER" --repo "$nwo" --spool "$spool" "${pr_args[@]}" 2>&1)"; then
        printf '%s\n' "$out" >&2
        fail retire "owed proof state not settled:${ids:- none named}; run it, rewake it, or rebuild it from PR #$first_pr's body" 11
    fi
    echo "PROOF-ESCAPED $label${ids} → wake now"
}

retire_worker() {
    local label marker settled id
    label="$(worker_label "$WORKER")"
    bash "$HERE/../queue-lock.sh" status "$WORKER" >/dev/null 2>&1 \
        || fail retire "the queue lock on $WORKER is not free" 3
    marker="$(results_tail_status "$WORKER")" || fail retire "cannot read the ## Results section of $WORKER" 4
    worker_terminal_tail "$marker" free \
        || fail retire "the last Results marker-bullet of $WORKER is '${marker:-<none>}', not WRAPPED" 4
    scratch_clone_check
    python3 "$HERE/proof-validate.py" --bucket "$(dirname "$FLEET")" --doc "$WORKER" --label "$label" \
        || fail retire "proof-handoff persistence failed" 9
    proof_backstop "$label" "$(dirname "$WORKER")"
    settled="$(python3 -I "$HERE/../../lib/fleet_runtime.py" ended-attempts --doc "$WORKER" --manifest "$FLEET")" || settled=""
    for id in $(printf '%s' "$settled" | jq -r '.settled[]?'); do echo "wrap-merged: settled attempt $id"; done
    bash "$HERE/fleet-manifest.sh" remove "$FLEET" "$WORKER" >/dev/null \
        || fail retire "fleet-manifest.sh remove failed - run: fleet-manifest.sh remove $FLEET $label" 1
}

if [ "$UNMERGED" -eq 1 ]; then
    retire_worker
    board_rc=0
    "${BOARD[@]}" --doc "$DOC" --changed || board_rc=$?
    case "$board_rc" in 0|3) ;; *) fail board "board.mjs --doc $DOC --changed" 7 ;; esac
    echo "wrap-merged: retired $WORKER without a merge"
    exit 0
fi


if [ -z "$PR" ]; then
    PR="$(grep -E '^- .*(READY|PR) #?[0-9]+' "$WORKER" | tail -n 1 | grep -oE '(READY|PR) #?[0-9]+' | tail -n 1 | grep -oE '[0-9]+')" || PR=""
fi
case "$PR" in ''|*[!0-9]*) echo "wrap-merged: no PR in $WORKER and no --pr given" >&2; exit 2 ;; esac

PRIMARY="${WM_PRIMARY:-}"
if [ -z "$PRIMARY" ]; then
    common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    [ -n "$common" ] && PRIMARY="$(dirname "$common")"
fi
[ -n "$PRIMARY" ] || fail primary "cannot resolve the primary checkout" 5
if [ -n "${WM_JIRA:-}" ]; then jira=("$WM_JIRA"); else jira=(node "$PRIMARY/scripts/jira/dist/index.js"); fi

merged="$(CLOSE_FACTS_GH="$GH" pr_merged_commit "$PRIMARY" "$PR")" || fail pr-state "cannot read PR #$PR (gh could not be read or timed out)" 3
if [ -z "$merged" ]; then
    state="$(cd "$PRIMARY" && GH_READ_QUIET=1 "$GH" pr view "$PR" --json state 2>/dev/null | jq -r '.state // empty' 2>/dev/null)"
    fail pr-state "PR #$PR is '${state:-unreadable}', not MERGED" 3
fi
sha="${merged%% *}"
sha8="${sha:0:8}"
BOARD_ON_FAIL=1
echo "wrap-merged: merged pr=$PR sha=$sha8"

base="${WORKER##*/}"
ticket=""; label=""
[[ $base =~ ^([A-Za-z][A-Za-z]*-[0-9]+)- ]] && ticket="${BASH_REMATCH[1]}"
[[ $base =~ -(N[0-9]+)- ]] && label="${BASH_REMATCH[1]}"
[ -n "$label" ] || label="${base%.md}"

retire_worker

{ "$GIT" -C "$PRIMARY" fetch origin +refs/heads/main:refs/remotes/origin/main && "$GIT" -C "$PRIMARY" merge --ff-only refs/remotes/origin/main; } \
    || fail pull "git -C $PRIMARY fetch origin +refs/heads/main:refs/remotes/origin/main, then merge --ff-only refs/remotes/origin/main" 5

if grep -Fq "MERGED #$PR → $sha8" "$DOC"; then
    echo "wrap-merged: MERGED #$PR → $sha8 already logged"
else
    status="?"
    if [ -n "$ticket" ]; then
        got="$(JIRA_PROJECT_KEY="${ticket%%-*}" "${jira[@]}" get "$ticket" 2>/dev/null | head -n 1 | cut -f3)" && [ -n "$got" ] && status="$got"
    fi
    text="MERGED #$PR → $sha8 ($label, ${ticket:-no-ticket} $status). $label WRAPPED."
    bash "$HERE/append-results.sh" "$DOC" "$text" || fail log "append-results.sh" 6
fi

worktree_prune() {
    local wt repo out rc try=0 reason
    wt="$(awk '/^---[[:space:]]*$/ { n++; next } n == 1 && /^resume_cwd:/ { sub(/^resume_cwd:[[:space:]]*/, ""); print; exit } n >= 2 { exit }' "$WORKER")"
    wt="${wt%\"}"; wt="${wt#\"}"
    [ -n "$wt" ] || { echo "worktree=skip:no-resume_cwd"; return 0; }
    case "$wt" in
        */.claude/worktrees/?*) ;;
        *) echo "worktree=skip:not-a-worktree-path $wt"; return 0 ;;
    esac
    case "${wt#*/.claude/worktrees/}" in */*) echo "worktree=skip:not-a-worktree-path $wt"; return 0 ;; esac
    [ -d "$wt" ] || { echo "worktree=gone"; return 0; }
    repo="${wt%/.claude/worktrees/*}"
    while :; do
        out="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; cd "$repo" && timeout -k 5 "${WM_PRUNE_TIMEOUT:-120}" "${WORKTREE[@]}" prune --only "$wt" 2>&1 </dev/null)"; rc=$?  # gnu-ok: Linux-only kit
        [ "$rc" -ne 0 ] || break
        case "$out" in *'in use'*) ;; *) break ;; esac
        [ "$try" -lt 3 ] || break
        try=$((try + 1)); sleep "${WM_PRUNE_WAIT:-2}"
    done
    if [ "$rc" -eq 0 ]; then echo "worktree=pruned"; return 0; fi
    if [ ! -d "$wt" ]; then echo "worktree=gone"; return 0; fi
    reason="$(printf '%s\n' "$out" | sed -n -e '/keep-rule: \|uncommitted\|in use\|is locked\|PR not merged\|not a prune candidate/{p;q;}')"
    [ -n "$reason" ] || reason="$(printf '%s\n' "$out" | tail -n 1)"
    echo "worktree=kept:${reason:-worktree.sh exited $rc} $wt"
    return 0
}
worktree_prune

focus_owned() {
    local f r
    f="$(sed -n 's/^focus-version:[[:space:]]*//p' "$DOC" | head -n 1)"
    r="$(sed -n 's/^release:[[:space:]]*//p' "$DOC" | head -n 1)"
    case "$f" in none*) return 1 ;; '') case "$r" in ''|none*) return 1 ;; esac ;; esac
    return 0
}
tracker_refresh() {
    local url dir plan out tmo mir pk rc want durl furl out_done out_future split
    url="$(sed -n 's/^tracker:[[:space:]]*//p' "$DOC" | head -n 1)"
    case "$url" in ''|none*) echo "tracker=skip"; return 0 ;; esac
    dir="${DOC%/*}"
    plan="$(sed -n 's/^tracker-plan:[[:space:]]*//p' "$DOC" | head -n 1)"
    [ -n "$plan" ] || plan="$dir/specs/plan/$(jira_project_key)-3882"
    out="$dir/roadmap-tracker.html"
    durl="$(sed -n 's/^tracker-done:[[:space:]]*//p' "$DOC" | head -n 1)"
    furl="$(sed -n 's/^tracker-future:[[:space:]]*//p' "$DOC" | head -n 1)"
    out_done="$dir/roadmap-tracker-done.html"
    out_future="$dir/roadmap-tracker-future.html"
    tmo="${WM_TRACKER_TIMEOUT:-120}"
    pk="${JIRA_PROJECT_KEY:-HIMMEL}"
    mir="${TICK_TRACKER_MIRROR_DIR:-$HOME/.himmel/state/jira-mirror/$pk}"
    mkdir -p "${mir%/*}" 2>/dev/null
    JIRA_PROJECT_KEY="$pk" timeout -k 5 "$tmo" "${jira[@]}" mirror --root "$mir" >/dev/null 2>&1; rc=$?  # gnu-ok: Linux-only kit
    [ "$rc" -eq 0 ] || { echo "tracker=failed:mirror-rc$rc"; return 0; }
    JIRA_PROJECT_KEY="$pk" timeout -k 5 "$tmo" "${jira[@]}" versions > "$mir.versions.tsv.tmp.$$" 2>/dev/null; rc=$?  # gnu-ok: Linux-only kit
    if [ "$rc" -ne 0 ]; then rm -f "$mir.versions.tsv.tmp.$$"; echo "tracker=failed:versions-rc$rc"; return 0; fi
    (
        himmel_flock -w "$tmo" 9 || exit 3  # prim-ok: the wait is bounded by WM_TRACKER_TIMEOUT; with_lock waits without limit
        if [ -f "$mir.versions.tsv" ]; then
            old="$(wc -l < "$mir.versions.tsv")" && new="$(wc -l < "$mir.versions.tsv.tmp.$$")" || exit 4
            [ $((new * 2)) -ge "$old" ] || exit 5
        fi
        mv -f "$mir.versions.tsv.tmp.$$" "$mir.versions.tsv" || exit 6
    ) 9> "$mir.versions.lock"; rc=$?
    case "$rc" in
        0) ;;
        3) rm -f "$mir.versions.tsv.tmp.$$"; echo "tracker=failed:versions-lock"; return 0 ;;
        4) rm -f "$mir.versions.tsv.tmp.$$"; echo "tracker=failed:versions-read"; return 0 ;;
        5) rm -f "$mir.versions.tsv.tmp.$$"; echo "tracker=failed:versions-shrunk"; return 0 ;;
        *) rm -f "$mir.versions.tsv.tmp.$$"; echo "tracker=failed:versions-write"; return 0 ;;
    esac
    MIRROR_FRESH="$mir"
    ! focus_owned || { echo "tracker=skip:focus"; return 0; }
    set -- --plan-dir "$plan" --out "$out" --luna-map "$dir/roadmap-luna-map.json" --mirror-dir "$mir"
    split=""
    if [ -n "$durl" ] || [ -n "$furl" ]; then
        split=1
        set -- "$@" --out-done "$out_done" --out-future "$out_future" --focus-url "$url" --done-url "$durl" --future-url "$furl"
    fi
    want="$(timeout -k 5 "$tmo" "${TRACKER[@]}" --emit-fp "$@" 2>/dev/null)" || want=""  # gnu-ok: Linux-only kit
    if [ -n "$want" ] && [ -f "$out" ] && [ "$(cat "$out.fp" 2>/dev/null)" = "$want" ] \
        && { [ -z "$split" ] || { [ -f "$out_done" ] && [ -f "$out_future" ]; }; }; then
        echo "tracker=UNCHANGED"; return 0
    fi
    timeout -k 5 "$tmo" "${TRACKER[@]}" "$@" >/dev/null 2>&1; rc=$?  # gnu-ok: Linux-only kit
    if [ "$rc" -eq 0 ]; then echo "tracker=CHANGED"; else echo "tracker=failed:render-rc$rc"; fi
    return 0
}
MIRROR_FRESH=""
tracker_refresh

remaining_refresh() {
    local ver dir plan out tmp tmo rc
    ver="$(sed -n 's/^remaining-board:[[:space:]]*//p' "$DOC" | head -n 1)"
    case "$ver" in ''|none*) echo "remaining=skip"; return 0 ;; esac
    [ -n "$MIRROR_FRESH" ] || { echo "remaining=skip:no-fresh-mirror"; return 0; }
    dir="${DOC%/*}"
    plan="$(sed -n 's/^remaining-plan:[[:space:]]*//p' "$DOC" | head -n 1)"
    if [ -z "$plan" ]; then
        for f in "$dir/specs/plans/$ver"-approved-plan-*.md; do [ -f "$f" ] && plan="$f"; done
        [ -n "$plan" ] || { [ -f "$dir/specs/plans/$ver-approved-plan.md" ] && plan="$dir/specs/plans/$ver-approved-plan.md"; } || true
    fi
    out="$dir/roadmap-remaining-$ver.md"
    tmp="$out.tmp.$$"
    tmo="${WM_TRACKER_TIMEOUT:-120}"
    timeout -k 5 "$tmo" "${TRACKER[@]}" --remaining "$ver" --mirror-dir "$MIRROR_FRESH" ${plan:+--priority-file "$plan"} --out "$tmp" >/dev/null 2>&1; rc=$?  # gnu-ok: Linux-only kit
    if [ "$rc" -ne 0 ]; then rm -f "$tmp"; echo "remaining=failed:render-rc$rc"; return 0; fi
    if [ -f "$out" ] && cmp -s "$tmp" "$out"; then rm -f "$tmp"; echo "remaining=UNCHANGED"; return 0; fi
    # prim-ok: the renderer writes $tmp itself via --out, so there is no stdin stream for atomic_write
    mv -f "$tmp" "$out" && echo "remaining=CHANGED" || echo "remaining=failed:write"
    return 0
}
remaining_refresh

focus_refresh() {
    local tmo got rc budget
    focus_owned || { echo "focus=skip"; return 0; }
    budget="${FOCUS_REFRESH_BUDGET:-480}"
    case "$budget" in '' | *[!0-9]*) budget=480 ;; esac
    tmo="${WM_FOCUS_TIMEOUT:-$((10#$budget + 30))}"
    # swallow-ok: only the focus= line and the exit code decide; a missing line prints FAILED:rc<n>
    got="$(timeout -k 5 "$tmo" "${FOCUS[@]}" --doc "$DOC" ${MIRROR_FRESH:+--mirror-fresh "$MIRROR_FRESH"} 2>/dev/null)"; rc=$?  # gnu-ok: Linux-only kit
    case "$rc" in 124|137) echo "focus=FAILED:timeout"; return 0 ;; esac
    got="$(printf '%s\n' "$got" | tail -n 1)"
    case "$got" in focus=*) echo "$got" ;; *) echo "focus=FAILED:rc$rc" ;; esac
    [ "$got" = focus=ok ] || return 0
    sed 's/^/drift: /' "${DOC%/*}/focus-drift.txt" 2>/dev/null
    return 0
}
focus_refresh

BOARD_ON_FAIL=""
board_rc=0
"${BOARD[@]}" --doc "$DOC" --changed || board_rc=$?
case "$board_rc" in
    0) ;;
    3) echo "wrap-merged: WARN step board stalled (board.mjs rc 3): the board was not refreshed, the board timer will repair it" >&2 ;;
    *) fail board "board.mjs --doc $DOC --changed" 7 ;;
esac

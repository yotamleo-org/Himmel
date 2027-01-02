#!/usr/bin/env bash
# close-wrapped-worker.sh - closes a wrapped worker's window, only once the worker is proven done.
# Usage: close-wrapped-worker.sh [--check] [--finished] [--chief | --fleet <manifest>] <worker-doc> | [--check] --sweep --fleet <manifest> | [--check] --reap-window <pid>
# Exit: 0 closed, already closed or safe to close, 1 plumbing or signal failure, 2 usage, 3 queue lock held, 4 not WRAPPED, 5 no single session, 6 live child process, 7 live subagent, 8 unpushed scratch clone, 9 proof handoff not saved, 10 --finished work not proven, 11 owed proof not settled, 12 window still in use, 13 not a himmel window or recycled
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/git-clean.sh
. "$HERE/../lib/git-clean.sh"
# shellcheck source=chief-kit/session-pid.sh
. "$HERE/chief-kit/session-pid.sh"
# shellcheck source=../lib/detach-drain.sh
. "$HERE/../lib/detach-drain.sh"
JQ_W='def W: .workers;'
KILL="${KILL_BIN:-kill}"
WRAP_SUBTREE_CHECK="${WRAP_SUBTREE_CHECK_BIN:-$HERE/wrap-subtree-check.sh}"
LIVE_SUBAGENTS="${LIVE_SUBAGENTS_BIN:-$HERE/chief-kit/live-subagents.sh}"
CLOSE_SWEEP="${CLOSE_SWEEP_BIN:-$HERE/chief-kit/close-sweep.sh}"
CLOSE_SWEEP_STATE="${CLOSE_SWEEP_STATE_DIR:-$HOME/.himmel/state/close-sweep}"

usage() {
    echo "usage: close-wrapped-worker.sh [--check] [--finished] [--chief | --fleet <manifest>] <doc> | [--check] --sweep --fleet <manifest> | [--check] --reap-window <pid>" >&2
}

FLEET_MANIFEST=""
CHIEF_MODE=0
CHECK_MODE=0
SWEEP_MODE=0
FINISHED_MODE=0
while [ "${1:-}" = --check ] || [ "${1:-}" = --finished ]; do
    if [ "$1" = --check ]; then CHECK_MODE=1; else FINISHED_MODE=1; fi
    shift
done

if [ "${1:-}" = --reap-window ]; then
    if [ "$FINISHED_MODE" -eq 1 ] || [ "$#" -ne 2 ]; then usage; exit 2; fi
    REAP_PID="$2"
    case "$REAP_PID" in [1-9]*) ;; *) usage; exit 2 ;; esac
    case "$REAP_PID" in *[!0-9]*) usage; exit 2 ;; esac
    if [ "${#REAP_PID}" -gt 10 ] || [ "$REAP_PID" -le 1 ]; then usage; exit 2; fi
    # shellcheck source=scripts/lanes/lib/claude-sessions.sh
    # shellcheck disable=SC1091
    if ! . "$HERE/../lanes/lib/claude-sessions.sh"; then
        echo "close-wrapped-worker: cannot load scripts/lanes/lib/claude-sessions.sh" >&2
        exit 1
    fi
    # shellcheck source=scripts/lib/proc-descendants.sh
    # shellcheck disable=SC1091
    if ! . "$HERE/../lib/proc-descendants.sh"; then
        echo "close-wrapped-worker: cannot load scripts/lib/proc-descendants.sh" >&2
        exit 1
    fi
    REAP_PROC="${CLAUDE_SESSIONS_PROC:-/proc}"
    REAP_HOOK="${CLOSE_WRAPPED_WORKER_REAP_HOOK:-}"
    REAP_START=""

    reap_argv() {
        local a out=""
        while IFS= read -r -d '' a; do out="$out${out:+ }$a"; done 2>/dev/null < "$REAP_PROC/$1/cmdline"
        printf '%s' "${out:0:100}"
    }

    reap_read() {
        local stat="$REAP_PROC/$REAP_PID/stat" line rest comm a hit=0 desc sessions rc list pid cname name cmd cline claude_lines="" other_lines=""
        if ! IFS= read -r line 2>/dev/null < "$stat"; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID is gone" >&2
            return 13
        fi
        case "$line" in
            *"("*")"*) ;;
            *) echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID has no readable stat" >&2; return 13 ;;
        esac
        rest="${line#*\(}"
        comm="${rest%\)*}"
        REAP_START=$(proc_start_time "$stat")
        if [ -z "$REAP_START" ]; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID has no readable start time" >&2
            return 13
        fi
        if [ -n "${1:-}" ] && [ "$REAP_START" != "$1" ]; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID was recycled (start time changed between the reads)" >&2
            return 13
        fi
        while IFS= read -r -d '' a; do
            case "$a" in tabtitle=HIMMEL-*) hit=1 ;; esac
        done 2>/dev/null < "$REAP_PROC/$REAP_PID/cmdline"
        if [ "$comm" != konsole ] || [ "$hit" -ne 1 ]; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID is not a himmel konsole window" >&2
            return 13
        fi
        sessions=$(claude_sessions); rc=$?
        if [ "$rc" -ne 0 ]; then
            echo "close-wrapped-worker: cannot read the live claude sessions (rc=$rc) - nothing signalled" >&2
            return 1
        fi
        desc=$(proc_descendants_live "$REAP_PID"); rc=$?
        if [ "$rc" -ne 0 ] && [ ! -e "$stat" ]; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID is gone" >&2
            return 13
        fi
        if [ "$rc" -ne 0 ]; then
            echo "close-wrapped-worker: cannot read the process table under $REAP_PROC (rc=$rc) - nothing signalled" >&2
            return 1
        fi
        list=$(printf '%s\t%s\n' "$REAP_PID" "$comm"; printf '%s\n' "$desc")
        while IFS=$'\t' read -r pid cname; do
            [ -n "$pid" ] || continue
            if name=$(printf '%s\n' "$sessions" | awk -F'\t' -v p="$pid" '$1 == p { print $2; found = 1; exit } END { exit !found }'); then
                cline="claude pid=$pid session=$name"
                claude_lines="$claude_lines$cline"$'\n'
                continue
            fi
            [ "$pid" = "$REAP_PID" ] && continue
            cmd=$(reap_argv "$pid")
            other_lines="${other_lines}pid=$pid cmd=${cmd:-$cname}"$'\n'
        done <<< "$list"
        if [ -n "$claude_lines$other_lines" ]; then
            echo "close-wrapped-worker: refusing --reap-window - pid $REAP_PID still holds live processes:" >&2
            printf '%s%s' "$claude_lines" "$other_lines" >&2
            return 12
        fi
        return 0
    }

    reap_rc=0
    reap_read || reap_rc=$?
    [ "$reap_rc" -eq 0 ] || exit "$reap_rc"
    reap_first_start="$REAP_START"
    if [ "$CHECK_MODE" -eq 1 ]; then
        echo "SAFE-TO-REAP $REAP_PID"
        exit 0
    fi
    [ -z "$REAP_HOOK" ] || "$REAP_HOOK"
    reap_read "$reap_first_start" || reap_rc=$?
    [ "$reap_rc" -eq 0 ] || exit "$reap_rc"
    if ! "$KILL" -TERM "$REAP_PID"; then
        echo "close-wrapped-worker: TERM to window pid $REAP_PID failed" >&2
        exit 1
    fi
    echo "REAPED $REAP_PID"
    exit 0
fi

if [ "${1:-}" = --sweep ]; then
    SWEEP_MODE=1; shift
fi
if [ "$FINISHED_MODE" -eq 1 ] && { [ "$SWEEP_MODE" -eq 1 ] || [ "${1:-}" = --chief ]; }; then usage; exit 2; fi
if [ "${1:-}" = --fleet ]; then
    if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then usage; exit 2; fi
    FLEET_MANIFEST="$2"; shift 2
elif [ "${1:-}" = --chief ]; then
    CHIEF_MODE=1; shift
fi

close_success() {
    if [ -n "$FLEET_MANIFEST" ] && ! bash "$HERE/chief-kit/fleet-manifest.sh" remove "$FLEET_MANIFEST" "$DOC"; then
        echo "close-wrapped-worker: session closed but fleet manifest update failed: $FLEET_MANIFEST" >&2
        exit 1
    fi
    exit 0
}

if [ "$SWEEP_MODE" -eq 1 ]; then
    if [ -z "$FLEET_MANIFEST" ] || [ "$#" -ne 0 ] || [ ! -r "$FLEET_MANIFEST" ]; then
        usage
        exit 2
    fi
    sweep_docs=$(jq -r "$JQ_W"'W[]?.doc // empty' "$FLEET_MANIFEST" 2>/dev/null) || { echo "close-wrapped-worker: cannot read fleet manifest $FLEET_MANIFEST" >&2; exit 1; }
    sw_check=""
    [ "$CHECK_MODE" -eq 1 ] && sw_check="--check"
    sw_closed=0; sw_refused=0; sw_skipped=0
    while IFS= read -r sw_doc; do
        [ -n "$sw_doc" ] || continue
        sw_out=$(bash "$HERE/close-wrapped-worker.sh" $sw_check --fleet "$FLEET_MANIFEST" "$sw_doc" 2>&1); sw_rc=$?
        case "$sw_rc" in
            0) sw_closed=$((sw_closed + 1))
               if [ "$CHECK_MODE" -eq 1 ]; then echo "sweep: would close $sw_doc"; else echo "sweep: closed $sw_doc"; fi ;;
            3|4) sw_skipped=$((sw_skipped + 1))
                 case "$sw_out" in *"not the worker's tail"*) echo "sweep: skipped $sw_doc (rc=$sw_rc): $(printf '%s\n' "$sw_out" | tail -n 1)" ;; esac ;;
            *) sw_refused=$((sw_refused + 1)); echo "sweep: refused $sw_doc (rc=$sw_rc): $(printf '%s\n' "$sw_out" | tail -n 1)" ;;
        esac
    done <<EOF
$sweep_docs
EOF
    echo "sweep: closed=$sw_closed refused=$sw_refused skipped=$sw_skipped"
    exit 0
fi

if [ "$#" -ne 1 ]; then
    usage
    exit 2
fi
DOC="$1"
if [ ! -f "$DOC" ] || [ ! -r "$DOC" ]; then
    usage
    echo "close-wrapped-worker: cannot read doc '$DOC'" >&2
    exit 2
fi

# shellcheck source=scripts/handover/chief-kit/close-facts.sh
# shellcheck disable=SC1091
if ! . "$HERE/chief-kit/close-facts.sh"; then
    echo "close-wrapped-worker: cannot load scripts/handover/chief-kit/close-facts.sh" >&2
    exit 1
fi

finished_gate() {
    local pr wts wt merged fhead repo first="" wt_head wt_dirty
    pr=$(grep -E '^- .*(READY|PR) #?[0-9]+' "$DOC" | tail -n 1 | grep -oE '(READY|PR) #?[0-9]+' | tail -n 1 | grep -oE '[0-9]+') || pr=""
    if [ -z "$pr" ]; then
        echo "close-wrapped-worker: refusing --finished - $DOC names no PR (a READY <n> or PR <n> bullet)" >&2
        exit 10
    fi
    wts=$(grep -oE "/[^\` ]*/\.claude/worktrees/[^\` )]+" "$DOC" | sort -u) || wts=""
    while IFS= read -r wt; do
        wt="${wt%[.,;:]}"
        if [ -n "$wt" ] && [ -d "$wt" ] && [ -z "$first" ]; then first="$wt"; fi
    done <<EOF
$wts
EOF
    if [ -z "$first" ]; then
        echo "close-wrapped-worker: refusing --finished - no worktree named in $DOC exists, so none can be proven clean" >&2
        exit 10
    fi
    repo="$(doc_repo "$DOC")"
    [ -n "$repo" ] || repo="$first"
    if ! merged=$(pr_merged_commit "$repo" "$pr"); then
        echo "close-wrapped-worker: refusing --finished - cannot read PR #$pr (gh could not be read or timed out)" >&2
        exit 10
    fi
    fhead="${merged##* }"
    if [ -z "$merged" ] || [ -z "$fhead" ]; then
        echo "close-wrapped-worker: refusing --finished - PR #$pr is not MERGED" >&2
        exit 10
    fi
    while IFS= read -r wt; do
        wt="${wt%[.,;:]}"
        [ -n "$wt" ] && [ -d "$wt" ] || continue
        if ! wt_head=$(git_clean -C "$wt" rev-parse HEAD 2>&1) \
            || ! wt_dirty=$(git_clean -C "$wt" status --porcelain 2>&1); then
            echo "close-wrapped-worker: refusing --finished - git cannot read the worktree $wt" >&2
            exit 10
        fi
        if [ -n "$wt_dirty" ]; then
            echo "close-wrapped-worker: refusing --finished - the worktree $wt is not clean (git status --porcelain lists changes)" >&2
            exit 10
        fi
        if [ "$wt_head" != "$fhead" ]; then
            echo "close-wrapped-worker: refusing --finished - the worktree $wt is at $wt_head, not PR #$pr's merged head $fhead" >&2
            exit 10
        fi
    done <<EOF
$wts
EOF
    echo "close-wrapped-worker: --finished - PR #$pr is MERGED and every named worktree is clean at $fhead"
}
if [ "$FINISHED_MODE" -eq 1 ]; then
    finished_gate
elif ! bash "$HERE/queue-lock.sh" status "$DOC" >/dev/null 2>&1; then
    echo "close-wrapped-worker: refusing - the queue lock on $DOC is not free" >&2
    exit 3
fi

# shellcheck source=scripts/lib/worker-identity.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/worker-identity.sh"; then
    echo "close-wrapped-worker: cannot load scripts/lib/worker-identity.sh" >&2
    exit 1
fi
# shellcheck source=scripts/lib/worker-successor.sh
. "$HERE/../lib/worker-successor.sh"
NAMED_SUCCESSOR=$(worker_named_successor "$DOC") || exit 1
SIB_DOC=""
sib_dir="$(dirname "$DOC")"
sib_base="$(basename "$DOC" .md)"
sib_label="$(worker_label "$DOC")"
if [ -n "$NAMED_SUCCESSOR" ]; then
    SIB_DOC="$NAMED_SUCCESSOR"
elif [[ $DOC == *-RESUME.md ]]; then
    sib_stem="${sib_base%-RESUME}"
    sib_cands="$sib_dir/$sib_stem.md"
    if [[ $sib_label =~ ^(N[0-9]+)[a-z]+$ ]]; then
        sib_dropped="$(printf '%s' "$sib_stem" | sed -E "s/-(leg)?${sib_label}(-|\$)/-\\1${BASH_REMATCH[1]}\\2/")"
        sib_cands="$sib_cands"$'\n'"$sib_dir/$sib_dropped.md"$'\n'"$sib_dir/$sib_dropped-RESUME.md"
    fi
    while IFS= read -r sib_c; do
        [ -f "$sib_c" ] && [ "$sib_c" != "$DOC" ] && { SIB_DOC="$sib_c"; break; }
    done <<EOF
$sib_cands
EOF
    if [ -z "$SIB_DOC" ] && [[ $sib_label =~ ^(N[0-9]+)[a-z]+$ ]]; then
        sib_orig_label="${BASH_REMATCH[1]}"
        sib_ticket="$(printf '%s' "$sib_base" | cut -d- -f1-2)"
        sib_hits=0
        for sib_c in "$sib_dir/$sib_ticket"-*.md; do
            [ -f "$sib_c" ] && [[ $sib_c != *-RESUME.md ]] || continue
            [[ $(basename "$sib_c") =~ ^${sib_ticket}-(leg)?${sib_orig_label}- ]] || continue
            grep -qF -- "$(basename "$DOC")" "$sib_c" || continue
            SIB_DOC="$sib_c"; sib_hits=$((sib_hits + 1))
        done
        if [ "$sib_hits" -gt 1 ]; then
            echo "close-wrapped-worker: refusing - $sib_hits original docs of $sib_orig_label name $DOC; close the right one by name" >&2
            exit 5
        fi
    fi
elif [ -f "$sib_dir/$sib_base-RESUME.md" ]; then
    SIB_DOC="$sib_dir/$sib_base-RESUME.md"
else
    sib_pat="$(printf '%s' "$sib_base" | sed -E "s/(-(leg)?)${sib_label}(-|\$)/\\1${sib_label}[a-z]\\3/")"
    if [ "$sib_pat" != "$sib_base" ]; then
        sib_found="$(find "$sib_dir" -maxdepth 1 -type f -name "$sib_pat-RESUME.md")" || {
            echo "close-wrapped-worker: cannot list $sib_dir for successor -RESUME docs" >&2
            exit 1
        }
        sib_n="$(printf '%s' "$sib_found" | grep -c .)"
        if [ "$sib_n" -gt 1 ]; then
            echo "close-wrapped-worker: refusing - $sib_n successor -RESUME docs match $DOC; close the right one by name" >&2
            exit 5
        fi
        SIB_DOC="$sib_found"
    fi
fi
if [ "$FINISHED_MODE" -eq 1 ]; then SIB_DOC=""; NAMED_SUCCESSOR=""; fi
if [ -n "$SIB_DOC" ] && [ "$SIB_DOC" != "$NAMED_SUCCESSOR" ] && ! bash "$HERE/queue-lock.sh" status "$SIB_DOC" >/dev/null 2>&1; then
    echo "close-wrapped-worker: refusing - the queue lock on its sibling doc $SIB_DOC is not free" >&2
    exit 3
fi

# shellcheck source=scripts/lib/worker-tail-status.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/worker-tail-status.sh"; then
    echo "close-wrapped-worker: cannot load scripts/lib/worker-tail-status.sh" >&2
    exit 1
fi

resume_evidence() {
    local stem lab
    stem=$(basename "$2" .md)
    lab=$(worker_label "$2")
    [[ $lab =~ [0-9][a-z]+$ ]] || lab=""
    awk -v stem="$stem" -v lab="$lab" '
        /^## Results( |$)/ { seen = 1; inres = 1; next }
        /^## / { inres = seen && ($0 ~ /^## (Chief|Console) Rulings( |$)/); next }
        !inres || !/^- / { next }
        {
            mk = ""; tok = ""
            if (match($0, /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-BANK|PARKED-USAGE|RESUMED)([^A-Za-z0-9_]|$)/)) {
                mk = substr($0, RSTART, RLENGTH)
                sub(/^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?/, "", mk)
                sub(/[^A-Za-z0-9_]$/, "", mk)
            }
            if (mk == "LIVE" && match($0, /release-token[: \t]+`?[A-Za-z0-9_.-]+-pid[0-9]+`?/)) {
                tok = substr($0, RSTART, RLENGTH)
                sub(/^release-token[: \t]+/, "", tok); gsub(/`/, "", tok)
            }
            if (!named && (index($0, stem) || (lab != "" && match($0, "(^|[^A-Za-z0-9])" lab "([^A-Za-z0-9]|$)")))) named = 1
            if (named && !hand && (mk == "WRAPPED" || (mk == "BLOCKED" && $0 ~ /([Hh]and-?off|RESUME written:)/))) { hand = 1; next }
            if (!hand) { if (tok != "") pred = tok; next }
            if (!live && tok != "" && tok != pred) { live = 1; next }
            if (live && mk != "") tailmk = mk
            if (live && mk == "WRAPPED") wrapped = 1
        }
        END { exit !(wrapped && tailmk == "WRAPPED") }' <(worker_doc_lines "$1")
}

successor_own_evidence() {
    awk '
        /^## Results( |$)/ { seen = 1; inres = 1; next }
        /^## / { inres = seen && ($0 ~ /^## (Chief|Console) Rulings( |$)/); next }
        !inres || !/^- / { next }
        /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?LIVE([^A-Za-z0-9_]|$)/ && /release-token[: \t]+`?[A-Za-z0-9_.-]+-pid[0-9]+`?/ { live = 1 }
        END { exit !live }' <(worker_doc_lines "$1") && [ "$(doc_tail_status "$1")" = WRAPPED ]
}

results_tail_status() {
    local doc
    doc=$(worker_doc_lines "$1" 2>/dev/null) || return 1
    case $'\n'$doc$'\n' in
        *$'\n## Results'[[:space:]]*) worker_tail_status "$1" ;;
        *) printf 'nosection' ;;
    esac
}

doc_tail_status() {
    local rt
    rt=$(results_tail_status "$1") || return 1
    if [ "$rt" = nosection ]; then worker_tail_status "$1"; else printf '%s' "$rt"; fi
}

tail_marker_minutes() {
    awk '
        /^## Results( |$)/ { seen = 1; inres = 1; next }
        /^## / { inres = seen && ($0 ~ /^## (Chief|Console) Rulings( |$)/); next }
        !inres || !/^- / { next }
        match($0, /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-BANK|PARKED-USAGE|RESUMED)([^A-Za-z0-9_]|$)/) {
            last = ($2 ~ /^[0-9]?[0-9]:[0-9][0-9]$/) ? $2 : ""
        }
        END { if (last != "") { split(last, p, ":"); print p[1] * 60 + p[2] } }' <(worker_doc_lines "$1")
}

resumed_wrapped_newer() {
    local o r gap half_day=720
    resume_evidence "$1" "$2" || return 1
    [ "$(doc_tail_status "$1")" = WRAPPED ] || return 1
    o=$(tail_marker_minutes "$1"); r=$(tail_marker_minutes "$2")
    [ -n "$o" ] && [ -n "$r" ] || return 1
    gap=$((o - r))
    [ "$gap" -gt 0 ] && [ "$gap" -lt "$half_day" ]
}

if ! last_marker=$(doc_tail_status "$DOC"); then
    echo "close-wrapped-worker: refusing - cannot read the ## Results section of $DOC" >&2
    exit 4
fi
[ "$FINISHED_MODE" -eq 0 ] || last_marker=WRAPPED
if [ -z "$NAMED_SUCCESSOR" ] && [ "$CHIEF_MODE" -eq 0 ] && worker_terminal_tail "$last_marker" free; then last_marker=WRAPPED; fi
tail_doc="$DOC"
PREDECESSOR=0
ORPHAN_RESUME=0
if [ -n "$NAMED_SUCCESSOR" ]; then
    case "$last_marker" in
        WRAPPED) PREDECESSOR=1 ;;
        BLOCKED)
            if worker_handoff_tail "$DOC"; then PREDECESSOR=1; fi ;;
    esac
fi
if [ -n "$SIB_DOC" ] && [ "$PREDECESSOR" -eq 0 ]; then
    if [[ $DOC == *-RESUME.md ]]; then sib_res="$DOC"; sib_orig="$SIB_DOC"; else sib_res="$SIB_DOC"; sib_orig="$DOC"; fi
    if ! res_marker=$(results_tail_status "$sib_res"); then
        echo "close-wrapped-worker: refusing - cannot read the ## Results section of $sib_res" >&2
        exit 4
    fi
    [ "$res_marker" != nosection ] || res_marker=""
    if [ -z "$res_marker" ]; then
        if ! resume_evidence "$sib_orig" "$sib_res"; then
            if [[ $DOC != *-RESUME.md ]] && [ "$last_marker" = WRAPPED ]; then
                ORPHAN_RESUME=1
            else
                echo "close-wrapped-worker: refusing - $sib_res has no marker-bullet of its own and $sib_orig holds no successor LIVE (new release token) then WRAPPED after the hand-off (no hand-off evidence)" >&2
                exit 4
            fi
        fi
        if [[ $DOC == *-RESUME.md ]]; then
            tail_doc="$sib_orig"
            if ! last_marker=$(doc_tail_status "$sib_orig"); then
                echo "close-wrapped-worker: refusing - cannot read the ## Results section of $sib_orig" >&2
                exit 4
            fi
        fi
    elif [ "$res_marker" = "READY" ] && resumed_wrapped_newer "$sib_orig" "$sib_res"; then
        if [[ $DOC == *-RESUME.md ]]; then
            tail_doc="$sib_orig"
            last_marker=WRAPPED
        fi
    elif [ "$res_marker" != "WRAPPED" ] && [[ $DOC != *-RESUME.md ]]; then
        echo "close-wrapped-worker: refusing - the sibling doc $SIB_DOC last Results marker-bullet is '$res_marker', not WRAPPED" >&2
        exit 4
    fi
fi
if [ "$last_marker" != "WRAPPED" ] && [ "$PREDECESSOR" -eq 0 ]; then
    if [ "$(worker_tail_status "$tail_doc" whole)" = WRAPPED ]; then
        echo "close-wrapped-worker: refusing - the ## Results tail of $tail_doc (with its Chief/Console Rulings sections) is '${last_marker:-<none>}', not WRAPPED: a WRAPPED in any other later section is not the worker's tail" >&2
        exit 4
    fi
    echo "close-wrapped-worker: refusing - the doc's last Results marker-bullet is '${last_marker:-<none>}', not WRAPPED" >&2
    exit 4
fi

if [ "$CHIEF_MODE" -eq 0 ] && [ "$FINISHED_MODE" -eq 0 ]; then
    proof_args=(--bucket "$(dirname "${FLEET_MANIFEST:-$DOC}")" --doc "$tail_doc" --label "$(worker_label "$tail_doc")")
    [ "$CHECK_MODE" -eq 0 ] || proof_args+=(--dry-run)
    if ! python3 "$HERE/chief-kit/proof-validate.py" "${proof_args[@]}"; then
        echo "close-wrapped-worker: refusing - proof-handoff persistence failed" >&2
        exit 9
    fi
fi

# git-env-ok: every git call below goes through sc_git, which runs under env -u GIT_DIR/GIT_WORK_TREE/GIT_COMMON_DIR/GIT_INDEX_FILE
sc_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"; }
sc_grep_rc=0
scratch_raw=$(grep -oE '[^[:space:]`"'"'"'()<>,;*]*/claude-[0-9]+/[^/[:space:]]+/[^/[:space:]]+/scratchpad/[^[:space:]`"'"'"'()<>,;*]+' "$DOC") || sc_grep_rc=$?
if [ "$sc_grep_rc" -gt 1 ]; then
    echo "close-wrapped-worker: refusing - cannot scan $DOC for session-scratchpad clones (grep rc=$sc_grep_rc)" >&2
    exit 8
fi
if ! scratch_paths=$(printf '%s\n' "$scratch_raw" | sort -u); then
    echo "close-wrapped-worker: refusing - cannot sort the session-scratchpad paths named in $DOC" >&2
    exit 8
fi
scratch_clones=""
while IFS= read -r sc_orig; do
    [ -n "$sc_orig" ] || continue
    sc_stripped="$sc_orig"
    while :; do case "$sc_stripped" in *[.:!?]) sc_stripped="${sc_stripped%?}" ;; *) break ;; esac; done
    for sc_path in "$sc_orig" "$sc_stripped"; do
    sc_root="${sc_path%%/scratchpad/*}/scratchpad"
    sc_d="$sc_path"
    while [ "$sc_d" != "$sc_root" ] && [ ! -d "$sc_d" ]; do sc_d="${sc_d%/*}"; done
    [ "$sc_d" != "$sc_root" ] || continue
    sc_up="$sc_d"
    while [ "$sc_up" != "$sc_root" ] && [ -n "$sc_up" ]; do
        if [ -e "$sc_up/.git" ]; then scratch_clones="$scratch_clones$sc_up"$'\n'; break; fi
        sc_up="${sc_up%/*}"
    done
    if ! sc_below=$(find "$sc_d" -maxdepth 3 -type d -name .git -prune); then
        echo "close-wrapped-worker: refusing - cannot scan $sc_d, named by the doc, for session-scratchpad clones; fix its permissions or move the clones under ~/.himmel/scratch before the close" >&2
        exit 8
    fi
    while IFS= read -r sc_g; do
        [ -n "$sc_g" ] && scratch_clones="$scratch_clones${sc_g%/.git}"$'\n'
    done <<EOF
$sc_below
EOF
    done
done <<EOF
$scratch_paths
EOF
if ! scratch_clones=$(printf '%s' "$scratch_clones" | sort -u); then
    echo "close-wrapped-worker: refusing - cannot sort the session-scratchpad clones named in $DOC" >&2
    exit 8
fi
while IFS= read -r sc_dir; do
    [ -n "$sc_dir" ] || continue
    sc_fetch_err=""
    sc_fetch_timeout="${CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT:-30}"
    case "$sc_fetch_timeout" in
        ''|*[!0-9]*) sc_fetch_timeout=0 ;;
    esac
    if [ "$sc_fetch_timeout" -le 0 ]; then
        echo "close-wrapped-worker: refusing - CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT must be a positive integer (seconds), got '${CLOSE_WRAPPED_WORKER_FETCH_TIMEOUT:-}'; it bounds the remote refresh of $sc_dir" >&2
        exit 8
    fi
    if ! sc_remotes=$(sc_git -C "$sc_dir" remote 2>&1); then
        sc_fetch_err="cannot list remotes: $sc_remotes"
    else
        while IFS= read -r sc_remote; do
            [ -n "$sc_remote" ] || continue
            if ! sc_fetch_out=$(GIT_TERMINAL_PROMPT=0 timeout -k 5 "$sc_fetch_timeout" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -c core.hooksPath=/dev/null -C "$sc_dir" fetch --prune --quiet -- "$sc_remote" 2>&1); then
                sc_fetch_err="remote $sc_remote: $sc_fetch_out"
                break
            fi
        done <<EOF
$sc_remotes
EOF
    fi
    if [ -n "$sc_fetch_err" ]; then
        echo "close-wrapped-worker: refusing - cannot inspect the session-scratchpad clone $sc_dir the doc names: cannot refresh its remote branches first (git failed: $sc_fetch_err); fix the remote or move the clone under ~/.himmel/scratch before the close" >&2
        exit 8
    fi
    if ! sc_unpushed=$(sc_git -C "$sc_dir" rev-list -n 1 --all --not --remotes 2>&1); then
        echo "close-wrapped-worker: refusing - cannot inspect the session-scratchpad clone $sc_dir the doc names (git failed: $sc_unpushed); fix it or move the clone under ~/.himmel/scratch before the close" >&2
        exit 8
    fi
    if [ -n "$sc_unpushed" ]; then
        echo "close-wrapped-worker: refusing - the doc names the session-scratchpad clone $sc_dir, which holds commits on no remote (e.g. $sc_unpushed); push them to a staging branch or move the clone under ~/.himmel/scratch before the close" >&2
        exit 8
    fi
done <<EOF
$scratch_clones
EOF

# shellcheck source=scripts/lib/worker-identity.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/worker-identity.sh"; then
    echo "close-wrapped-worker: cannot load scripts/lib/worker-identity.sh" >&2
    exit 1
fi
# shellcheck source=scripts/lanes/lib/claude-sessions.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lanes/lib/claude-sessions.sh"; then
    echo "close-wrapped-worker: cannot load scripts/lanes/lib/claude-sessions.sh" >&2
    exit 1
fi
# shellcheck source=scripts/handover/chief-kit/worker-transcripts.sh
# shellcheck disable=SC1091
if ! . "$HERE/chief-kit/worker-transcripts.sh"; then
    echo "close-wrapped-worker: cannot load scripts/handover/chief-kit/worker-transcripts.sh" >&2
    exit 1
fi

proof_backstop() {
    local repo merged nwo label bucket spool pr sha ts rc out ids id line first_pr="" unsettled=""
    local -a pr_args
    local py="${PROOF_WAKE_PYTHON:-python3}" kit="$HERE/chief-kit"
    [ "$CHIEF_MODE" -eq 0 ] || return 0
    label="$(worker_label "$DOC")"
    [[ $label =~ ^N[0-9]+[a-z]*$ ]] || return 0
    [ -n "$(doc_ready_prs "$DOC")" ] || return 0
    repo="$(doc_repo "$DOC")"
    if [ -z "$repo" ]; then
        echo "close-wrapped-worker: refusing - owed proof state not settled: cannot resolve the repo for $DOC: no named worktree resolves and the bucket has no registry repo; add the bucket to the handover registry or name the worktree in the doc" >&2
        exit 11
    fi
    if ! merged="$(doc_merged_prs "$repo" "$DOC")"; then
        echo "close-wrapped-worker: refusing - owed proof state not settled: cannot read the merge state of the PRs in $DOC (gh could not be read or timed out); retry shortly" >&2
        exit 11
    fi
    [ -n "$merged" ] || return 0
    if ! nwo="$(origin_nwo "$repo")" || ! spool="$(. "$kit/../../lib/ticket-status.sh" && ts_state_dir)/owe-spool.jsonl"; then
        echo "close-wrapped-worker: refusing - owed proof state not settled: cannot resolve the GitHub repo or the spool path of $DOC" >&2
        exit 11
    fi
    bucket="$(cd "$(dirname "$DOC")" && pwd)"
    pr_args=()
    while read -r pr sha ts; do
        [ -n "$pr" ] || continue
        [ -n "$first_pr" ] || first_pr="$pr"
        pr_args+=(--pr "$pr" --merge-sha "$sha" --merge-ts "$ts")
    done <<EOF
$merged
EOF
    if [ "$CHECK_MODE" -eq 1 ]; then
        "$py" "$kit/proof_wake.py" check --backstop --bucket "$bucket" --doc "$DOC" --repo "$nwo" --spool "$spool" "${pr_args[@]}" >/dev/null 2>&1
        rc=$?
        if [ "$rc" -ne 0 ] && [ "$rc" -ne 12 ]; then
            echo "close-wrapped-worker: refusing - owed proof state not settled: the owed-proof state of $DOC could not be read (rc $rc); a real close would refuse with exit 11" >&2
            exit 11
        fi
        return 0
    fi
    out="$("$py" "$kit/proof_wake.py" check --backstop --pull --label "$label" --bucket "$bucket" --doc "$DOC" --repo "$nwo" --spool "$spool" "${pr_args[@]}" 2>&1)"
    rc=$?
    case "$rc" in
        0) return 0 ;;
        12) ;;
        *)
            printf '%s\n' "$out" >&2
            echo "close-wrapped-worker: refusing - owed proof state not settled: the owed-proof state of $DOC could not be read (rc $rc); run it, rewake it, or rebuild it from PR #$first_pr's body" >&2
            exit 11 ;;
    esac
    ids=""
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
        echo "close-wrapped-worker: refusing - owed proof state not settled: $unsettled; run it, rewake it, or rebuild it from PR #$first_pr's body" >&2
        exit 11
    fi
    for id in $ids; do
        if ! bash "$kit/owe.sh" rewake --bucket "$bucket" --id "$id" --wake now --reason "escaped the wrap gate ($label)" >/dev/null; then
            echo "close-wrapped-worker: refusing - owed proof state not settled: $id; run it, rewake it, or rebuild it from PR #$first_pr's body (owe.sh rewake refused it)" >&2
            exit 11
        fi
    done
    if ! out="$("$py" "$kit/proof_wake.py" check --backstop --bucket "$bucket" --doc "$DOC" --repo "$nwo" --spool "$spool" "${pr_args[@]}" 2>&1)"; then
        printf '%s\n' "$out" >&2
        echo "close-wrapped-worker: refusing - owed proof state not settled:${ids:- none named}; run it, rewake it, or rebuild it from PR #$first_pr's body" >&2
        exit 11
    fi
    echo "PROOF-ESCAPED $label${ids} → wake now"
}

ident=$(worker_identity "$DOC")
doc_stem="$(basename "$DOC" .md)"
names=",${ident#*$'\t'},${doc_stem},"
own_names="$names"
orig_names=""
if [ "$PREDECESSOR" -eq 0 ] && [[ $DOC == *-RESUME.md && ${ident%%$'\t'*} =~ ^(N[0-9]+)[a-z]+$ ]]; then
    orig_label="${BASH_REMATCH[1]}"
    set -f
    for resume_name in ${names//,/ }; do
        orig_names="$orig_names,$(printf '%s' "$resume_name" | sed -E "s/-(leg)?${ident%%$'\t'*}(-|\$)/-\\1${orig_label}\\2/")"
    done
    set +f
    names="$names${orig_names#,},"
fi
if [ "$PREDECESSOR" -eq 0 ] && [[ $DOC != *-RESUME.md ]]; then
    ident_names="${ident#*$'\t'}"
    set -f
    for ident_name in ${ident_names//,/ }; do names="$names${ident_name}-RESUME,"; done
    set +f
fi
if [ -n "$SIB_DOC" ] && [ "$PREDECESSOR" -eq 0 ]; then
    sib_ident=$(worker_identity "$SIB_DOC")
    names="$names${sib_ident#*$'\t'},$(basename "$SIB_DOC" .md),"
fi

sessions=$(claude_sessions)
census_rc=$?
if [ "$census_rc" -gt 1 ]; then
    echo "close-wrapped-worker: claude_sessions census failed (rc=$census_rc)" >&2
    exit 1
fi
sessions=$(printf '%s\n' "$sessions" | tr '\t' '\037')

claim_ids=""
own_claim_ids=""; sib_claim_ids=""
set_claim_ids() {
    local d d_ids
    claim_ids=""; own_claim_ids=""; sib_claim_ids=""
    [ "$CHIEF_MODE" -eq 0 ] || return 0
    for d in "$@"; do
        d_ids="$(doc_session_ids "$d")" || continue
        d_ids="$d_ids"$'\n'
        claim_ids="$claim_ids$d_ids"
        if [ "$d" = "$1" ]; then own_claim_ids="$own_claim_ids$d_ids"; else sib_claim_ids="$sib_claim_ids$d_ids"; fi
    done
}
if [ "$PREDECESSOR" -eq 0 ] && [ -n "$SIB_DOC" ]; then set_claim_ids "$DOC" "$SIB_DOC"; else set_claim_ids "$DOC"; fi

pid_proven_by_id() {
    local pid="$1" ids="${2-$claim_ids}" proc="${CLAUDE_SESSIONS_PROC:-/proc}" cfg=""
    [ -n "$ids" ] || return 1
    if [ -r "$proc/$pid/environ" ]; then
        cfg=$(tr '\0' '\n' < "$proc/$pid/environ" | sed -n 's/^CLAUDE_CONFIG_DIR=//p' | head -n 1)
    fi
    (. "$HERE/chief-kit/session-pid.sh"; pid_proven_by_id "$pid" "$ids" "${cfg:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}" "${CLOSE_WRAPPED_WORKER_SESSIONS_DIR:-}")
}

pid_is_siblings_window() {
    [ -n "$sib_claim_ids" ] && pid_proven_by_id "$1" "$sib_claim_ids" && ! pid_proven_by_id "$1" "$own_claim_ids"
}

match_sessions() {
    matched=""; matched_name=""; match_count=0
    name_count=0; own_count=0; own_pid=""; own_name=""; matched_list=""
    while IFS=$'\037' read -r pid name _model _ac; do
        [ -n "$pid" ] || continue
        case "$name" in '#'*) continue ;; esac
        if pid_is_siblings_window "$pid"; then continue; fi
        base_name=$(printf '%s' "$name" | sed -E 's/-r[0-9]+$//')
        case "$names" in
            *",${name},"*|*",${base_name},"*)
                matched="$pid"; matched_name="$name"
                match_count=$((match_count + 1)); name_count=$((name_count + 1))
                matched_list="$matched_list, $name (pid $pid)"
                case "$own_names" in
                    *",${name},"*|*",${base_name},"*) own_count=$((own_count + 1)); own_pid="$pid"; own_name="$name" ;;
                esac ;;
            *)
                if pid_proven_by_id "$pid"; then
                    matched="$pid"; matched_name="$name"
                    match_count=$((match_count + 1))
                    matched_list="$matched_list, $name (pid $pid, by session id)"
                fi ;;
        esac
    done <<EOF
$sessions
EOF
}

resume_session_live() {
    local pid name _model _ac base
    while IFS=$'\037' read -r pid name _model _ac; do
        [ -n "$pid" ] || continue
        case "$name" in '#'*) continue ;; esac
        if pid_is_siblings_window "$pid"; then return 0; fi
        base=$(printf '%s' "$name" | sed -E 's/-r[0-9]+$//')
        case "$names" in
            *",${name},"*|*",${base},"*)
                case "$own_names" in
                    *",${name},"*|*",${base},"*) ;;
                    *) return 0 ;;
                esac ;;
        esac
    done <<EOF
$sessions
EOF
    return 1
}
if [ "$ORPHAN_RESUME" -eq 1 ] && resume_session_live; then
    echo "close-wrapped-worker: refusing - $sib_res has no marker-bullet of its own, $sib_orig holds no successor LIVE (new release token) then WRAPPED after the hand-off (no hand-off evidence), and a session is live under the RESUME doc's name (a booting successor)" >&2
    exit 4
fi
match_sessions
if [ "$PREDECESSOR" -eq 1 ] && [ "$match_count" -eq 0 ]; then
    if [ "$last_marker" != WRAPPED ] || { ! resume_evidence "$DOC" "$NAMED_SUCCESSOR" && ! successor_own_evidence "$NAMED_SUCCESSOR"; }; then
        echo "close-wrapped-worker: refusing - no predecessor session and no completed successor evidence" >&2
        exit 4
    fi
    if ! bash "$HERE/queue-lock.sh" status "$NAMED_SUCCESSOR" >/dev/null 2>&1; then
        echo "close-wrapped-worker: refusing - the successor queue lock is not free" >&2
        exit 3
    fi
    res_marker=$(doc_tail_status "$NAMED_SUCCESSOR") || exit 4
    if [ -n "$res_marker" ] && [ "$res_marker" != WRAPPED ]; then
        echo "close-wrapped-worker: refusing - the successor is not WRAPPED" >&2
        exit 4
    fi
    sib_ident=$(worker_identity "$NAMED_SUCCESSOR")
    names=",${sib_ident#*$'\t'},$(basename "$NAMED_SUCCESSOR" .md),"
    set_claim_ids "$NAMED_SUCCESSOR"
    match_sessions
fi

if [ "$match_count" -eq 0 ] && [ "$CHIEF_MODE" -eq 0 ]; then
    if [ "$FINISHED_MODE" -eq 1 ] && ! bash "$HERE/queue-lock.sh" status "$DOC" >/dev/null 2>&1; then
        echo "close-wrapped-worker: refusing --finished - no live session matched the worker's names but the queue lock on $DOC is held, so the worker may run under a name this doc does not derive" >&2
        exit 3
    fi
    names_shown="$(printf '%s' "$names" | tr -s ',' | sed -E 's/^,//; s/,$//')"
    echo "CLOSED-ALREADY: $(worker_label "$DOC") has no live session under [$names_shown]; nothing to signal"
    proof_backstop
    [ "$CHECK_MODE" -eq 1 ] && exit 0
    settled_json=$(python3 -I "$HERE/../lib/fleet_runtime.py" ended-attempts --doc "$DOC" ${FLEET_MANIFEST:+--manifest "$FLEET_MANIFEST"}) || settled_json=""
    for settled_id in $(printf '%s' "$settled_json" | jq -r '.settled[]?'); do
        echo "close-wrapped-worker: settled attempt $settled_id"
    done
    close_success
fi

if [ "$match_count" -eq 2 ] && [ "$name_count" -eq 2 ] && [ "$own_count" -eq 1 ]; then
    echo "close-wrapped-worker: 2 live sessions matched; closing $own_name (pid $own_pid), the one under this doc's own label, never the other"
    matched="$own_pid"; matched_name="$own_name"; match_count=1
fi

if [ "$match_count" -ne 1 ]; then
    echo "close-wrapped-worker: refusing - $match_count live session(s) matched worker names [${ident#*$'\t'}] (need exactly 1); live: ${matched_list#, }" >&2
    exit 5
fi

proc_start=$(_sp_proc_start "$matched" "${CLAUDE_SESSIONS_PROC:-/proc}")
matched_row=$(grep "^$matched"$'\037' <<< "$sessions")
signal_matched() {
    local now
    now=$(claude_sessions) || now=""
    if ! grep -qxF -- "$matched_row" <<< "$(tr '\t' '\037' <<< "$now")"; then
        echo "close-wrapped-worker: refusing to signal pid $matched - it is no longer the session that was matched; run the close again" >&2
        return 1
    fi
    if [ "$(_sp_proc_start "$matched" "${CLAUDE_SESSIONS_PROC:-/proc}")" != "$proc_start" ]; then
        echo "close-wrapped-worker: refusing to signal pid $matched - its start time changed since it was matched, so the session ended; run the close again" >&2
        return 1
    fi
    if ! "$KILL" -TERM "$matched"; then
        echo "close-wrapped-worker: failed to send TERM to pid $matched" >&2
        return 1
    fi
}

TRANSCRIPT=""
candidates=$(printf '%s\n%s\n%s\n' "${ident#*$'\t'}" "$doc_stem" "$matched_name" | tr ',' '\n' | sed '/^$/d')
worker_cfg=""
if [ -r "${CLAUDE_SESSIONS_PROC:-/proc}/$matched/environ" ]; then
    worker_cfg=$(tr '\0' '\n' < "${CLAUDE_SESSIONS_PROC:-/proc}/$matched/environ" 2>/dev/null \
        | sed -n 's/^CLAUDE_CONFIG_DIR=//p' | head -n 1)
fi
if [ -z "$worker_cfg" ] && [ -n "$FLEET_MANIFEST" ] && [ -r "$FLEET_MANIFEST" ] \
    && [ "$(jq -r --arg d "$DOC" "$JQ_W"'[W[]? | select(.doc == $d) | .lane // "unknown"] | first // empty' "$FLEET_MANIFEST" 2>/dev/null)" = claudex ]; then
    worker_cfg="$HOME/.claude-codex"
fi
WORKER_SESSION_CONFIG_DIR="${worker_cfg:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"
PROJECTS_DIR="${CLOSE_WRAPPED_WORKER_PROJECTS_DIR:-$WORKER_SESSION_CONFIG_DIR/projects}"

subtree_out=$(bash "$WRAP_SUBTREE_CHECK" "$matched" 2>&1)
subtree_rc=$?
if [ "$subtree_rc" -ne 0 ]; then
    echo "$subtree_out"
    echo "close-wrapped-worker: refusing to signal pid $matched - wrap-subtree-check.sh did not report CLOSABLE (see above); retry shortly" >&2
    exit 6
fi

digest_sid=""
sessions_json="${CLOSE_WRAPPED_WORKER_SESSIONS_DIR:-$WORKER_SESSION_CONFIG_DIR/sessions}/$matched.json"
digest_sid=$(jq -r '.sessionId // empty' "$sessions_json" 2>/dev/null)
case "$digest_sid" in
    ????????-????-????-????-????????????) ;;
    *)
        if [ "$CHECK_MODE" -eq 0 ] && [ -d "$PROJECTS_DIR" ]; then
            transcript_matches=$(resolve_worker_transcripts "$PROJECTS_DIR" "$candidates" \
                "${CLOSE_WRAPPED_WORKER_MTIME_DAYS:-1}" "${CLOSE_WRAPPED_WORKER_CUSTOMTITLE_HEAD:-40}")
            tcount=$(printf '%s\n' "$transcript_matches" | grep -c . || true)
            if [ "$tcount" -eq 1 ]; then
                TRANSCRIPT="$transcript_matches"
            else
                echo "close-wrapped-worker: no session id in $sessions_json and $tcount transcript(s) matched worker names [${ident#*$'\t'}] - cannot resolve unambiguously, never guessing" >&2
            fi
        fi
        digest_sid="$(transcript_sid "${TRANSCRIPT:-none}")" ;;
esac

subagents_out=$(bash "$LIVE_SUBAGENTS" --session "$digest_sid" --projects "$PROJECTS_DIR" 2>&1)
subagents_rc=$?
if [ "$subagents_rc" -ne 0 ]; then
    echo "$subagents_out"
    if [ "$subagents_rc" -eq 1 ]; then
        echo "close-wrapped-worker: refusing to signal pid $matched - session $digest_sid has live subagents (above); retry once they finish" >&2
    else
        echo "close-wrapped-worker: refusing to signal pid $matched - cannot prove session '$digest_sid' has no live subagents (above); retry shortly" >&2
    fi
    exit 7
fi

if [ "$CHIEF_MODE" -eq 0 ]; then proof_backstop; fi

if [ "$CHECK_MODE" -eq 1 ]; then
    echo "SAFE-TO-CLOSE: pid $matched ($(worker_label "$DOC")) has no live subtree or subagent; nothing was signalled"
    exit 0
fi

if [ "$CHIEF_MODE" -eq 1 ]; then
    signal_matched || exit 1
    echo "close-wrapped-worker: sent TERM to pid $matched (chief $(worker_label "$DOC"))"
    exit 0
fi

signal_matched || exit 1
echo "close-wrapped-worker: sent TERM to pid $matched (worker $(worker_label "$DOC"))"

DOC_WORKTREES=$(grep -oE "/[^\` ]*/\.claude/worktrees/[^\`) ]+" "$DOC" | sort -u)
rec_repo="$(doc_repo "$DOC")"
rec_label=$(worker_label "$DOC")
rec_sid=""
case "$digest_sid" in ????????-????-????-????-????????????) rec_sid="$digest_sid" ;; esac
closed_at=$(date +%s)
rec_name="$closed_at-$(printf '%s' "${rec_label:-$doc_stem}" | tr -c 'A-Za-z0-9_.-' '_')-$matched"
rec_doc="$(cd "$(dirname "$DOC")" && pwd)/$(basename "$DOC")"
rec_succ=""
[ -z "$NAMED_SUCCESSOR" ] || rec_succ="$(cd "$(dirname "$NAMED_SUCCESSOR")" && pwd)/$(basename "$NAMED_SUCCESSOR")"
rec_file="$CLOSE_SWEEP_STATE/pending/$rec_name.json"

queue_record() {
    local tmp="$CLOSE_SWEEP_STATE/pending/.tmp/$rec_name"
    mkdir -p "$CLOSE_SWEEP_STATE/pending/.tmp" 2>/dev/null || return 1
    if ! jq -n --arg doc "$rec_doc" --arg label "$rec_label" --argjson pid "$matched" --arg ps "$proc_start" \
        --arg sid "$rec_sid" --arg tr "$TRANSCRIPT" --arg names "$candidates" \
        --arg cfg "$WORKER_SESSION_CONFIG_DIR" --arg pd "$PROJECTS_DIR" --arg wts "$DOC_WORKTREES" \
        --arg repo "$rec_repo" --argjson pred "$PREDECESSOR" --arg succ "$rec_succ" --argjson closed "$closed_at" \
        '{doc: $doc, label: $label, pid: $pid, proc_start: $ps, sid: $sid, transcript: $tr,
          names: ($names | split("\n") | map(select(. != ""))), config_dir: $cfg, projects_dir: $pd,
          worktrees: ($wts | split("\n") | map(select(. != ""))), repo: $repo, predecessor: $pred,
          named_successor: $succ, closed_at: $closed, sweeps_seen: 0}' > "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        return 1
    fi
    mv "$tmp" "$rec_file" 2>/dev/null && return 0 # prim-ok: tmp is pending/.tmp/ on the same filesystem, outside the sweep's pending/*.json glob, so the mv is the atomic publish
    rm -f "$tmp"
    return 1
}

start_sweep() { detach_drain "$CLOSE_SWEEP" "$CLOSE_SWEEP_STATE/sweep.log"; }

if queue_record; then
    start_sweep || echo "close-wrapped-worker: WARN cannot start the close sweep - the record waits in $CLOSE_SWEEP_STATE/pending/ for the next drain" >&2
    echo "sweep=queued $rec_file"
else
    echo "close-wrapped-worker: WARN cannot queue the close sweep record" >&2
fi
close_success

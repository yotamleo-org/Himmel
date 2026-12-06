#!/usr/bin/env bash
# action-zero.sh — The incoming chief's mechanical ACTION ZERO
# probes (chief-template.md steps 2-6 and 8) in ONE command that prints one
# summary, instead of six or seven Bash turns that each re-read the context.
#
#   action-zero.sh --doc <this chief doc> --root <handover root> [--repo <path>]
#                  [--prefix <P>] [--acquire] [--render-workers] [--lock-only]
#
#   LOCKS   queue-lock.sh status --sweep at the ROOT (never the bucket); a
#           flagged lock (sweep exit 20) is listed, not read as a failure
#   HEAD    primary head sha + remote
#   BANK    usage-preflight.sh output
#   PROCS   the worker processes (pgrep -af 'claude .*-n <prefix>-'), one
#           `<pid> <command> <session name>` row each, never the full argv
#   C29     himmel-doctor.sh --only C29 (a session that inherited CHILD_SESSION=1)
#   LOAD    uptime
#   DOC     read-only Live state digest via live-state.sh --digest (under 60 lines),
#           status and open ruling titles only, never the full document body
#   LOCK    this document's lock state; with --acquire and state `free`, acquires
#           it, prints the release token and writes it over the doc's
#           `none yet — acquire your own` line. `held` is never taken over.
#   WORKERS    only with --render-workers: rewrites the doc's `## Live state` workers: line
#           from the fleet manifest through live-state.sh (lock tokens from the
#           held locks, nonces kept) instead of a hand edit, bounded by
#           ACTION_ZERO_WORKERS_TIMEOUT (default 60s); `unavailable` and exit 1 when
#           it cannot render (no manifest next to the doc, a failure or a timeout) and
#           when this document's lock is held (by this or another session): the workers: line is not
#           rewritten. A chief already holding its lock re-renders with live-state.sh.
#   CARRY   once, right after --acquire took this doc's lock, and only when its fleet
#           manifest names the predecessor's it was copied from (carried_from,
#           carried_at, written by chief.sh next): each predecessor row added at or
#           after the copy whose doc this manifest lacks (a launch that landed after
#           the copy) is saved to the predecessor's <stem>.fleet.moved.json, removed from
#           its manifest and added through fleet-manifest.sh add, lane, lockless and arm
#           kept (a failed add puts it back), one `carried <label> <doc>` line each. <manifest>.carried records
#           that every row was carried, so a row removed later is never carried
#           back; a failed add leaves no record, and the next --acquire retries it.
#
# --lock-only runs the LOCK section (and CARRY) alone: the successor's one call once
# `chief.sh next` has pre-computed the other sections into its doc.
#
# Everything is read-only except --acquire and --render-workers. What it leaves to the chief, on
# purpose (they need its own turn and its own authority): ListAgents (step 1),
# the relays and each worker's quote-back (step 9), sending LIVE, and starting the
# waiter (step 10). A section that fails prints `unavailable` and the rest run.
#
# Seams (tests): ACTION_ZERO_BANK, ACTION_ZERO_DOCTOR replace those commands.
# BANK and C29 run under a timeout (ACTION_ZERO_BANK_TIMEOUT,
# default 60s; ACTION_ZERO_DOCTOR_TIMEOUT, default 120s). A hung probe prints
# `TIMEOUT <bank|doctor> after <n>s` in its section and the summary carries on.
# No timeout binary: the probes run unbounded, with a WARN line.
# Exit: 0; 1 if --render-workers could not render; 2 usage. PLATFORM GUARD: Linux-only kit, bash 3.2-safe.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$HERE/../../.." && pwd)"
doc=""; root=""; prefix=""; acquire=0; render=0; render_rc=0; lockonly=0; summary=""; inner=()
usage() { echo "usage: action-zero.sh --doc <chief doc> --root <handover root> [--repo <path>] [--prefix <P>] [--acquire] [--render-workers] [--lock-only] [--summary <file>]" >&2; exit 2; }
while [ "$#" -gt 0 ]; do
    case "$1" in
        --doc) [ "$#" -ge 2 ] || usage; doc="$2"; inner+=("$1" "$2"); shift 2 ;;
        --root) [ "$#" -ge 2 ] || usage; root="$2"; inner+=("$1" "$2"); shift 2 ;;
        --repo) [ "$#" -ge 2 ] || usage; repo="$2"; inner+=("$1" "$2"); shift 2 ;;
        --prefix) [ "$#" -ge 2 ] || usage; prefix="$2"; inner+=("$1" "$2"); shift 2 ;;
        --summary) [ "$#" -ge 2 ] || usage; summary="$2"; shift 2 ;;
        --acquire) acquire=1; inner+=("$1"); shift ;;
        --render-workers) render=1; inner+=("$1"); shift ;;
        --lock-only) lockonly=1; inner+=("$1"); shift ;;
        *) usage ;;
    esac
done
if [ -z "$doc" ] || [ -z "$root" ]; then usage; fi

az_section() { awk -v s="$1" '/^== / { f = ($2 == s); next } f' "$2"; }
az_cap() {
    awk -v lim=10 'NF { n++; if (n <= lim) printf " | %s", $0 } END { if (n > lim) printf " | +%d more", n - lim }'
}
az_match() { case "$1" in *"-$2-"*|*"-$2"|"$2"|"$2"-*) return 0 ;; esac; return 1; }
az_verdicts() {
    local cap="$1" manifest="${doc%.md}.fleet.json" stems="" mf=0 sec rows held items n nolock stem sess sessions load_avg
    if [ -f "$manifest" ]; then
        mf=1
        jq -e 'type == "object" and ((.workers // []) | type == "array")' "$manifest" >/dev/null 2>&1 || mf=2
        stems="$(jq -r '(.workers // [])[]? | objects | .doc // empty' "$manifest" 2>/dev/null | sed 's|.*/||; s|\.md$||' | grep -v -e '-nextleg-' || :)"  # swallow-ok: an unreadable manifest names no row
    fi
    if grep -q '^== LOCKS' "$cap"; then
        sec="$(az_section LOCKS "$cap")"
        rows="$(printf '%s\n' "$sec" | grep '^slug=' || :)"  # swallow-ok: no row is the empty list
        held="$(printf '%s' "$rows" | grep -c '^slug=' || :)"  # swallow-ok: grep -c exits 1 on a count of 0
        items="$(printf '%s\n' "$rows" | awk 'NF { st = $0; sub(/.* status=/, "", st); sub(/ .*/, "", st); sl = $1; sub(/^slug=/, "", sl); if (st != "OK" && st != "INDETERMINATE") print st " " sl }')"
        nolock=""
        [ "$mf" -ne 2 ] || items="${items:+$items
}manifest unreadable"
        for stem in $stems; do grep -qF -- "$stem" <<< "$rows" || nolock="$nolock$stem
"; done
        n="$(printf '%s\n%s' "$items" "$nolock" | grep -c . || :)"  # swallow-ok: grep -c exits 1 on a count of 0
        if grep -q '^unavailable' <<< "$sec"; then echo "locks: unavailable"
        elif [ "$n" -eq 0 ]; then echo "locks: ok | $held held at the root"
        else
            printf 'locks: %s not ok | %s held at the root%s' "$n" "$held" "$(printf '%s\n' "$items" | az_cap)"
            [ -z "$nolock" ] || printf ' | manifest rows with no lock: %s' "$(printf '%s' "$nolock" | awk 'NF { n++; if (n <= 10) printf "%s%s", (n > 1 ? ", " : ""), $0 } END { if (n > 10) printf ", +%d more", n - 10 }')"
            echo
        fi
    fi
    if grep -q '^== HEAD' "$cap"; then
        sec="$(az_section HEAD "$cap")"
        echo "head: $(printf '%s\n' "$sec" | awk '/^[0-9a-f]{40}$/ { sha = $0 } /^[^ \t]+[ \t]/ && !url { url = $2 } END { if (sha == "") print "unavailable"; else print sha (url == "" ? "" : " " url) }')"
    fi
    if grep -q '^== BANK' "$cap"; then
        sec="$(az_section BANK "$cap")"
        if grep -q -e '^unavailable' -e '^TIMEOUT' <<< "$sec"; then echo "bank: unavailable"
        else printf '%s\n' "$sec" | awk 'NF { last = $0 } /^bank-preflight: worker=/ { s = $0; sub(/^bank-preflight: /, "", s) } END { printf "bank: %s%s\n", (last == "" ? "unavailable" : last), (s == "" ? "" : " | " s) }'
        fi
    fi
    if grep -q '^== PROCS' "$cap"; then
        sec="$(az_section PROCS "$cap")"
        sessions="$(printf '%s\n' "$sec" | awk '/^[0-9]+ / { print $3 }' | grep -v -e '-nextleg-' || :)"  # swallow-ok: no row is the empty list
        n="$(printf '%s\n' "$sec" | grep -c '^[0-9][0-9]* ' || :)"  # swallow-ok: grep -c exits 1 on a count of 0
        items=""
        [ "$mf" -ne 2 ] || items="manifest unreadable
"
        if [ "$mf" -eq 1 ]; then
            for sess in $sessions; do
                for stem in $stems; do az_match "$stem" "$sess" && continue 2; done
                items="${items}no manifest row: $sess
"
            done
            for stem in $stems; do
                for sess in $sessions; do az_match "$stem" "$sess" && continue 2; done
                items="${items}manifest row with no process: $stem
"
            done
        fi
        case "$sec" in
            skipped*) echo "procs: $(printf '%s\n' "$sec" | head -n 1)" ;;
            *)  if [ -z "$items" ]; then echo "procs: ok | $n sessions match ${prefix}-$([ "$mf" -eq 1 ] || echo ' | manifest: none')"
                else printf 'procs: %s not ok | %s sessions match %s-%s\n' "$(printf '%s' "$items" | grep -c .)" "$n" "$prefix" "$(printf '%s' "$items" | az_cap)"; fi ;;
        esac
    fi
    if grep -q '^== C29' "$cap"; then
        sec="$(az_section C29 "$cap")"
        case "$sec" in
            none) echo "c29: ok" ;;
            unavailable*) echo "c29: unavailable" ;;
            *) echo "c29: not ok$(printf '%s\n' "$sec" | az_cap)" ;;
        esac
    fi
    if grep -q '^== LOAD' "$cap"; then
        load_avg="$(az_section LOAD "$cap" | sed -n 's/.*load averages*: *//p' | head -n 1)"
        echo "load: ${load_avg:-unavailable}"
    fi
    if grep -q '^== DOC' "$cap"; then echo "doc: $(az_section DOC "$cap" | head -n 1)"; fi
    sec="$(az_section LOCK "$cap")"
    echo "lock: $(printf '%s\n' "$sec" | head -n 1)"
    printf '%s\n' "$sec" | sed '1d'
    az_section CARRY "$cap" | sed '1i\
carry:'
    az_section WORKERS "$cap" | sed '1i\
workers:'
}
if [ -n "$summary" ] && [ -z "${AZ_SUMMARY_INNER:-}" ]; then
    # shellcheck source=../../lib/himmel-tmp.sh
    . "$HERE/../../lib/himmel-tmp.sh"
    # shellcheck source=../../lib/prim.sh
    . "$HERE/../../lib/prim.sh"
    capdir="$(himmel_tmp_mkdir action-zero)" || { echo "action-zero: no scratch folder, --summary skipped" >&2; exit 2; }
    capfile="$capdir/capture"
    trap 'rm -rf "$capdir"' EXIT
    if ! { : > "$capfile" && chmod 600 "$capfile"; }; then echo "action-zero: no private capture file, --summary skipped" >&2; exit 2; fi
    AZ_SUMMARY_INNER=1 bash "${BASH_SOURCE[0]}" "${inner[@]}" > "$capfile" 2>&1; irc=$?
    if atomic_write "$summary" < "$capfile" 2>/dev/null; then
        az_verdicts "$capfile"
        echo "full output: $summary"
    else
        cat "$capfile"
        echo "warning: could not write $summary; the output above is the whole run" >&2
    fi
    rm -f "$capfile"
    exit "$irc"
fi
ql="$repo/scripts/handover/queue-lock.sh"

tb_lib="$repo/scripts/lib/timeout-bin.sh"
_TIMEOUT_BIN="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$tb_lib" 2>/dev/null)"
bank_t="${ACTION_ZERO_BANK_TIMEOUT:-60}"; doctor_t="${ACTION_ZERO_DOCTOR_TIMEOUT:-120}"; workers_t="${ACTION_ZERO_WORKERS_TIMEOUT:-60}"
bounded() {
    local name="$1" secs="$2" brc; shift 2
    if [ -z "${_TIMEOUT_BIN:-}" ]; then
        echo "WARN no timeout binary: $name probe runs unbounded"
        "$@" 2>&1; return $?
    fi
    "$_TIMEOUT_BIN" -k 2 "$secs" "$@" 2>&1; brc=$?
    if [ "$brc" -eq 124 ] || [ "$brc" -eq 137 ]; then echo "TIMEOUT $name after ${secs}s"; fi
    return "$brc"
}

save_row() {
    local have="$1"
    [ -f "$have" ] || have=/dev/null
    if ! { jq -n --arg d "$3" --slurpfile h "$have" --slurpfile p "$2" '{schema: 1, workers: ([($h[0].workers // [])[] | select(.doc != $d)] + [$p[0].workers[] | objects | select(.doc == $d)])}' > "$1.tmp" && mv -f "$1.tmp" "$1"; }; then
        rm -f "$1.tmp"; return 1
    fi
}
drop_row() {
    jq --arg d "$2" '.workers |= map(select(.doc != $d))' "$1" > "$1.tmp" && mv -f "$1.tmp" "$1"
}
take_late_row() {
    local moved="${1%.json}.moved.json" listed
    listed="$(jq --arg d "$2" '[.workers[] | objects | select(.doc == $d)] | length' "$1")" || return 1
    if [ "$listed" = 0 ]; then
        jq -e --arg d "$2" 'any(.workers[]; .doc == $d)' "$moved.pending" >/dev/null 2>&1
        return
    fi
    save_row "$moved" "$1" "$2" && save_row "$moved.pending" "$1" "$2" || return 1
    bash "$HERE/fleet-manifest.sh" remove "$1" "$2" >/dev/null 2>&1 && return 0
    drop_row "$moved.pending" "$2"
    return 1
}
put_back_late_row() (
    # prim-ok: the manifest writers' own bounded lock on fd 9
    exec 9>>"$1.lock" && flock -x -w 30 9 || exit 1
    moved="${1%.json}.moved.json"
    jq --arg d "$2" --slurpfile m "$moved" '(.workers // []) as $cur | .workers = $cur + [$m[0].workers[] | select(.doc == $d and (any($cur[]; .doc == $d) | not))]' "$1" > "$1.restore" \
        && mv -f "$1.restore" "$1" \
        && drop_row "$moved" "$2" && drop_row "$moved.pending" "$2"
)

carry_late_rows() {
    local smanifest="${doc%.md}.fleet.json" pmanifest="" pmoved carried_at late ncarry nfail cdoc clabel clane cll carm cargs
    [ -f "$smanifest" ] && [ ! -e "$smanifest.carried" ] || return 0
    pmanifest="$(jq -r '.carried_from // empty' "$smanifest" 2>/dev/null)" || pmanifest=""  # swallow-ok: an unreadable manifest names no predecessor, the CARRY section is skipped
    [ -n "$pmanifest" ] || return 0
    echo "== CARRY (rows the predecessor's manifest gained after the copy)"
    pmoved="${pmanifest%.json}.moved.json.pending"; [ -f "$pmoved" ] || pmoved=/dev/null
    if [ "$pmoved" != /dev/null ]; then
        if ! { jq --slurpfile s "$smanifest" '($s[0].workers // [] | map(.doc)) as $have | .workers |= map(select(.doc as $x | any($have[]; . == $x) | not))' "$pmoved" > "$pmoved.tmp" && mv -f "$pmoved.tmp" "$pmoved"; }; then
            echo "warning: could not clear the rows $smanifest already lists from $pmoved"
        fi
    fi
    if carried_at="$(jq -er '.carried_at | strings' "$smanifest")" && late="$(jq -r --slurpfile s "$smanifest" --slurpfile m "$pmoved" --arg t "$carried_at" '
            ($s[0].workers // [] | map(.doc)) as $have
            | (.workers // []) as $p
            | ($p + [($m[0].workers // [])[] | select(.doc as $x | any($p[] | objects; .doc == $x) | not)])[] | objects
            | select($t != "" and (.added // "") >= $t and ((.doc // "") as $d | $d != "" and (any($have[]; . == $d) | not)))
            | [.doc, .label // "-", .lane // "native", (if .lockless == true then "1" else "0" end), .arm // "-"] | @tsv' "$pmanifest" 2>/dev/null)"; then
        ncarry=0; nfail=0
        while IFS=$'\t' read -r cdoc clabel clane cll carm; do
            [ -n "$cdoc" ] || continue
            cargs=(add "$smanifest" "$cdoc" --lane "$clane")
            [ "$cll" != 1 ] || cargs+=(--lockless)
            [ "$carm" = - ] || cargs+=(--arm "$carm")
            if ! take_late_row "$pmanifest" "$cdoc"; then
                echo "NOT carried $clabel $cdoc: it could not be taken out of $pmanifest, so it was not added"
                nfail=$((nfail + 1))
            elif bash "$HERE/fleet-manifest.sh" "${cargs[@]}" >/dev/null 2>&1; then
                echo "carried $clabel $cdoc"
                [ ! -f "${pmanifest%.json}.moved.json.pending" ] || drop_row "${pmanifest%.json}.moved.json.pending" "$cdoc" \
                    || echo "warning: $cdoc stays in ${pmanifest%.json}.moved.json.pending"
            elif put_back_late_row "$pmanifest" "$cdoc"; then
                echo "NOT carried $clabel $cdoc: add it with fleet-manifest.sh add --lane $clane"
                nfail=$((nfail + 1))
            else
                echo "NOT carried $clabel $cdoc: it is only in ${pmanifest%.json}.moved.json, add it with fleet-manifest.sh add --lane $clane"
                nfail=$((nfail + 1))
            fi
            ncarry=$((ncarry + 1))
        done <<EOF
$late
EOF
        [ "$ncarry" -gt 0 ] || echo "none"
        if [ "$nfail" -eq 0 ]; then
            date -u +%Y-%m-%dT%H:%M:%SZ > "$smanifest.carried" || echo "warning: could not write $smanifest.carried; a later --acquire would carry again"
        fi
        [ "$ncarry" -eq 0 ] || echo "re-render the workers: line with live-state.sh to list them"
    else
        echo "unavailable (cannot read $pmanifest or the carried_at of $smanifest): diff them by hand"
    fi
}

if [ "$lockonly" -eq 0 ]; then
    echo "== LOCKS (swept at the root)"
    env HANDOVER_DIR="$root" bash "$ql" status --sweep "$root" 2>&1; swrc=$?
    [ "$swrc" -eq 0 ] || [ "$swrc" -eq 20 ] || echo "unavailable"

    echo "== HEAD"
    git -C "$repo" log -1 --format=%H 2>&1 || echo "unavailable"
    git -C "$repo" remote -v 2>&1 | head -n 2

    echo "== BANK"
    bank_cmd="${ACTION_ZERO_BANK:-$repo/scripts/lib/usage-preflight.sh}"
    bout="$(bounded bank "$bank_t" bash "$bank_cmd")"; brc=$?
    printf '%s\n' "$bout"
    if [ "$brc" -ne 0 ]; then
        case "$bout" in
            *"TIMEOUT bank after"*) ;;
            *) echo "unavailable" ;;
        esac
    fi

    echo "== PROCS"
    if [ -n "$prefix" ]; then
        pgrep -af "claude .*-n ${prefix}-" 2>/dev/null \
            | awk '{ for (i = 2; i < NF; i++) if ($i == "-n") { b = $2; sub(/.*\//, "", b); print $1, b, $(i + 1); next }
                     print $1, substr($0, length($1) + 2, 80) }' || echo "none"
    else echo "skipped (no --prefix)"; fi

    echo "== C29"
    doctor_cmd="${ACTION_ZERO_DOCTOR:-$repo/scripts/himmel-doctor.sh}"
    out="$(bounded doctor "$doctor_t" bash "$doctor_cmd" --only C29)"; drc=$?
    dwarn="$(printf '%s\n' "$out" | grep '^WARN no timeout')"
    [ -z "$dwarn" ] || printf '%s\n' "$dwarn"
    c29="$(printf '%s\n' "$out" | grep -E 'C29|^TIMEOUT doctor')"
    if [ -n "$c29" ]; then printf '%s\n' "$c29"
    elif [ "$drc" -ne 0 ]; then echo "unavailable (doctor exited $drc)"
    else echo "none"; fi

    echo "== LOAD"
    uptime 2>&1 || echo "unavailable"

    if [ "$render" -eq 1 ]; then
        echo "== WORKERS"
        pre_state="$(env HANDOVER_DIR="$root" bash "$ql" status "$doc" 2>&1)"; pre_rc=$?
        if [ "$pre_rc" -ne 0 ] || [ "$pre_state" != free ]; then
            render_rc=1; echo "unavailable (this document's lock is not free: held by this or another session, workers: left unchanged)"
        elif [ -f "${doc%.md}.fleet.json" ]; then
            if bounded workers "$workers_t" env HANDOVER_DIR="$root" bash "$HERE/live-state.sh" "$doc"; then echo "workers: line rendered"; else render_rc=1; echo "unavailable"; fi
        else
            render_rc=1; echo "unavailable (no fleet manifest next to the doc)"
        fi
    fi

    echo "== DOC"
    if digest_out="$(bash "$HERE/live-state.sh" "$doc" --digest)"; then
        printf '%s\n' "$digest_out"
    else
        echo "DOC unavailable"
    fi
fi

echo "== LOCK (this document)"
state="$(env HANDOVER_DIR="$root" bash "$ql" status "$doc" 2>&1)"; src=$?
printf '%s\n' "$state"
if [ "$acquire" -eq 1 ]; then
    if [ "$src" -eq 0 ] && [ "$state" = free ]; then
        aout="$(env HANDOVER_DIR="$root" bash "$ql" acquire "$doc" 2>&1)"
        printf '%s\n' "$aout"
        # shellcheck disable=SC2016 # the backticks are literal in the token line
        tok="$(printf '%s\n' "$aout" | sed -n 's/^release-token: `\(.*\)`$/\1/p' | tail -n 1)"
        if [ -n "$tok" ] && grep -q '^   none yet — acquire your own' "$doc"; then
            rec="$(awk -v t="   $tok" '!d && /^   none yet — acquire your own/ { print t; d = 1; next } { print }' "$doc")" \
                && printf '%s\n' "$rec" > "$doc.tok" && mv "$doc.tok" "$doc" && echo "token recorded in the doc"
        elif [ -n "$tok" ]; then
            echo "token not recorded: the doc has no none-yet line, write it in step 8"
        fi
        [ -z "$tok" ] || carry_late_rows
    else
        tok="$(awk '/^8\. \*\*The queue lock/ { s = 1; next }
            s == 1 && /^   ```text$/ { s = 2; next }
            s == 2 { sub(/^   /, ""); if ($0 != "" && $0 !~ /^none yet/) print; exit }' "$doc" 2>/dev/null)"
        if [ -n "$tok" ] && adopt_out="$(env HANDOVER_DIR="$root" bash "$ql" adopt "$doc" "$tok" 2>&1)"; then
            printf '%s\n' "$adopt_out"
            echo "lock adopted with the token in the doc"
            carry_late_rows
        else
            [ -z "${adopt_out:-}" ] || printf '%s\n' "$adopt_out"
            echo "NOT ACQUIRED — the lock is not free: find its holder, do not take it over"
        fi
    fi
fi
exit "$render_rc"

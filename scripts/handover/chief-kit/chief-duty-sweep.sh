#!/usr/bin/env bash
# chief-duty-sweep.sh — one line per chief action still owed, nothing when none is.
#
#   chief-duty-sweep.sh --doc <chief doc> --workers-from <fleet manifest> [--bucket <dir>]
#
# This reads the fleet manifest, the worker docs' Results tails, the open PRs, the CI runs cache, the
# verdicts, the Jira mirror (through the dispatcher's dispositions) and owed.jsonl, and prints
#   DUTY <kind> <id> :: <why> :: next: <command>
# for each of fifteen kinds:
#   go-owed        a standing READY (no FINDING, HALTED, BLOCKED, PARKED-*, WRAPPED or MERGED after
#                  it) at the PR's current head, with no GO file
#   merge-owed     the GO file exists (10 min old or more), the PR is open at that head, and the
#                  worker's lane is not native (a native worker merges itself)
#   answer-owed    a BLOCKED, or a FINDING, with no RESOLVED, READY, HALTED, WRAPPED or MERGED after it
#   ci-masked      an open non-draft same-repo PR to main whose newest CI run at its head is cancelled
#                  or failed while an older CI run at that head succeeded
#   judge-owed     a standing READY at a head with no verdict, where the PR has a verdict at another
#                  head and delta-class.sh says the push needs a judge
#   judge-stale    a standing READY at the PR's head, with no GO file, while a judge-pending marker
#                  for that PR and head (gen-judge-brief.py --dispatch-json writes it, go-gate.sh's
#                  go_judge_pending reads it in the GO scope dir) has had no verdict for
#                  GO_JUDGE_PENDING_STALE_SECS (60 min) or more; auto-go refuses that head until the
#                  verdict lands. A younger open marker prints judge-running instead, which never
#                  wakes; either replaces judge-owed and go-owed for that PR
#   dispatch-owed  an operator-directed To Do ticket the dispatcher lists LOCAL, CLOUD, DESIGN or SERIES
#   unstamped      an unsettled T3 thread whose worktree branch has no lineage row from its source (t3:<threadId>),
#                  read through model-family.cjs source-state in the worktree's own repository; a detached,
#                  default-branch or pruned worktree is left out. The line is
#                  `DUTY unstamped <threadId> :: <branch> has no lineage :: next: bash scripts/t3/impl-family-sweep.sh`;
#                  the sweep only reads, the chief runs impl-family-sweep.sh. It reads thread-list.sh with the process
#                  walk, because that is what gives a thread its worktreePath
#   owed-stale     an owed.jsonl row open for OWED_STALE_SECS (default 14400) or more
#   proof-wake     a woken proof row whose wake fired (proof_wake.py fired), staged rows left out: the line names the key
#                  and its row ids and is printed only; proof-launch.sh launches them and chief-wait.sh never wakes on it
#   stalled-pr     an open, non-draft PR whose head sha and whose owner's last Results bullet have both been
#                  unchanged for CHIEF_DUTY_STALL_SECS (default 3600), with owner, last marker, age and the
#                  one thing it waits on (a ruling, a judge or GO, CI, an operator ask, a launcher state)
#   dead-wake      a HELD queue entry with wake=done:<KEY> where KEY has no live worker and no dispatchable
#                  row, or an open PR with no live owner that no hold names: a chief defect to re-rule
#   silent-owed    a `SILENT-ACT <worker> live-silent` bullet in the chief doc's Results with no
#                  `SILENT-ACTED <worker> unblocked|relaunched|closed` bullet after it; the row quotes the
#                  worker's last words. `--silent-only --doc <chief doc>` prints only these rows, reading
#                  nothing but the doc (chief.sh next refuses on one)
#   guard-refusal  a new (guard, rule, instance) class in the guard-refusals ledger. The line names those
#                  three fields only (a field that is not a plain token prints as non-token, an empty one
#                  as -). It is printed once; a row of the same class dated inside 24 h of that wake folds
#                  into it, and a later one wakes again
#   resume-unowned an open RESUME doc (an open-resume-notes.sh NOTE row) whose ticket has no live worker, no
#                  open PR and no Live state `pool-disposition:` line with a wake=pr:<n> or a wake=done:<KEY>
#                  whose KEY has a live owner (the grammar of chief-sections/live-state.md; the queue: line
#                  is not read; an unreadable chief doc is unread). A wake=proof:<KEY> (the work is
#                  finished, its proof is owed), wake=operator or wake=upstream:<what> (an outside event) or
#                  wake=chief:<what> (an action only the chief can do, <what> a word with no space or comma)
#                  also owns the note: it raises no duty and prints its own non-blocking
#                  `NOTE resume-waits <KEY> <doc> <age> :: <why>` row naming the event (a chief: row says the
#                  chief does it); wake=date: and wake=file: still hold nothing. A duty is printed as
#                  `DUTY resume-unowned <KEY> <doc> <age> :: <why>`; a wake=done:<label> on a worker in no
#                  fleet manifest, and a wake=done:<own key> (a self-wait), are named stale in <why>. The notes are a copy refreshed in the background
#                  (CHIEF_DUTY_SWEEP_RESUME_NOTES in tests), read only when its trailer says complete and it is
#                  1800 s old or less. `--resume-only --doc <chief doc> --workers-from <manifest> --notes <file>`
#                  prints only these rows from that notes output (chief.sh next refuses on one)
# A clean fleet prints nothing and exits 0. An input that cannot be read prints one
#   DUTY? <source> unread
# line and the kinds that depend on it are left out: an unread input never adds an item. The one
# exception: judge-pending markers that cannot be read print `DUTY? judge-pending unread` once, and
# the PR still lists the judge-owed or go-owed it would list without them.
#
# Two acts are done here, both reserved in a file before they happen so a kill never repeats one:
#   DUTY-RAN ci-masked <pr>@<head7> rerun <run id> rc=<rc>
#       one `gh run rerun <id> --failed` for a cancelled first-attempt run that masks a green one;
#       never for a failure, an attempt 2 or more, a draft, a fork, a base other than main, a run
#       already tried, within 60 min of a cancel-runs.sh stamp, more than 2 per sweep or 10 per hour;
#       CHIEF_DUTY_AUTORUN=0 turns it off.
#   <state>/chief-duty-judge/<pr>-<head7>.json
#       a spec for gen-judge-brief.py (--dispatch-json), written once and never rewritten.
#   <state>/chief-duty-sweep-stall.tsv
#       the clock of each open PR: head, owner-tail checksum and the epoch they were first seen unchanged.
#   <state>/chief-duty-sweep-refusals.tsv
#       the last-woken epoch of each refusal class, written after its line is printed.
# It writes nothing else: no GO, verdict, message, bucket file or Jira row.
#
# Seams (tests): CHIEF_DUTY_SWEEP_NOW (epoch), _PRS (a `gh pr list` JSON file), _RUNS (the CI runs
# cache), _GO_ROOT, _MIRROR, _DISPOSITIONS (dispatcher output), _RESUME_NOTES (open-resume-notes.sh output), _GH, _DELTA (delta-class.sh), _OWE,
# TICK_STATE_DIR, CANCEL_RUNS_PACE_STATE, HIMMEL_GUARD_REFUSALS_LOG, HIMMEL_LEDGERS_JSON.
# Exit 0, or 2 on a usage error. Linux-only kit; bash 3.2-safe apart from flock.
# shellcheck disable=SC2031  # bucket, anchor and gh_bin are assigned once in the main shell; the pipelines below only read them
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=../../lib/git-clean.sh
. "$REPO/scripts/lib/git-clean.sh" || exit 2
git_env_scrub

usage() { echo "usage: chief-duty-sweep.sh --doc <chief doc> --workers-from <fleet manifest> [--bucket <dir>]
       chief-duty-sweep.sh --silent-only --doc <chief doc>
       chief-duty-sweep.sh --resume-only --doc <chief doc> --workers-from <fleet manifest> --notes <open-resume-notes output>" >&2; exit 2; }
doc="" from="" bucket="" silent_only=0 resume_only=0 notes_file=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --silent-only) silent_only=1; shift ;;
        --resume-only) resume_only=1; shift ;;
        --notes) [ "$#" -ge 2 ] || usage; notes_file="$2"; shift 2 ;;
        --doc) [ "$#" -ge 2 ] || usage; doc="$2"; shift 2 ;;
        --workers-from) [ "$#" -ge 2 ] || usage; from="$2"; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] || usage; bucket="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$doc" ] || usage
[ -n "$from" ] || [ "$silent_only" = 1 ] || usage
[ "$resume_only" = 0 ] || [ -n "$notes_file" ] || usage
[ -n "$bucket" ] || bucket="$(dirname "$doc")"
if [ -d "$bucket" ]; then bucket="$(cd "$bucket" && pwd)"; fi
q() { printf '%q' "$1"; }

now="${CHIEF_DUTY_SWEEP_NOW:-$(date +%s)}"
state="${TICK_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"
[ "$silent_only" = 1 ] || mkdir -p "$state" 2>/dev/null || true
gh_bin="${CHIEF_DUTY_SWEEP_GH:-gh}"
GH_READ_BIN="$REPO/scripts/lib/gh-read.sh"; [ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
pr_read_bin="${CHIEF_DUTY_SWEEP_GH:-$GH_READ_BIN}"
delta_bin="${CHIEF_DUTY_SWEEP_DELTA:-$HERE/delta-class.sh}"
owe_bin="${CHIEF_DUTY_SWEEP_OWE:-$HERE/owe.sh}"
kit="$HERE"
anchor="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && anchor="${anchor%/.git}" || anchor="$REPO"  # swallow-ok: no repo means this checkout stands in for the anchor in the printed commands

silent_owed_rows() {
    local label text
    while IFS=$'\t' read -r label text; do
        [ -n "$label" ] || continue
        printf 'DUTY silent-owed %s :: a live silent worker, no act recorded; its last words: %s :: next: check its blocked step against its brief, do it from this session, then bash %s/append-results.sh %s "SILENT-ACTED %s unblocked|relaunched|closed: <what you did>"\n' "$label" "$text" "$(q "$kit")" "$(q "$doc")" "$label"
    done < <(sed -n '/^## Results/,$p' "$doc" 2>/dev/null | awk '
        /^- / {
            line = $0; sub(/^- ([0-9]+:[0-9][0-9][ \t]+)?/, "", line)
            if (line ~ /^SILENT-ACT [A-Za-z0-9._#+-]+ / && index(line, " live-silent (pid ")) {
                split(line, f, " "); lbl = f[2]
                text = "none read"
                if (match(line, /last="[^"]*"/)) text = "\"" substr(line, RSTART + 6, RLENGTH - 7) "\""
                gsub(/::/, ":", text); gsub(/\t/, " ", text)
                if (!(lbl in open)) order[++n] = lbl
                open[lbl] = text
            } else if (line ~ /^SILENT-ACTED [A-Za-z0-9._#+-]+ (unblocked|relaunched|closed)(:| |$)/) {
                split(line, f, " "); delete open[f[2]]
            }
        }
        END { for (i = 1; i <= n; i++) if ((order[i] in open) && !(order[i] in p)) { p[order[i]] = 1; print order[i] "\t" open[order[i]] } }')
}
if [ "$silent_only" = 1 ]; then
    if [ -r "$doc" ]; then silent_owed_rows | LC_ALL=C sort; else echo "DUTY? chief-doc unread"; fi
    exit 0
fi

items=""
ran=""
add() { items="$items$1"$'\n'; }
unread() { add "DUTY? $1 unread"; }
short() { printf '%s' "${1:0:7}"; }

fleet_ok=1
fleet_rows=$(jq -r '(.workers // [])[]? | [(.label // ""), (.doc // ""), (.lane // "unknown")] | @tsv' "$from" 2>/dev/null) || fleet_rows=""  # swallow-ok: an unreadable manifest reads as no workers, named below
if ! jq -e '.workers | type == "array" and all(.[]; type == "object" and all((.label, .doc, .lane); . == null or type == "string"))' "$from" >/dev/null 2>&1; then
    unread "fleet"
    fleet_rows=""
    fleet_ok=0
fi

ticket_key() { printf '%s' "$1" | grep -oiE '[a-z]+-[0-9]+' | head -n 1 | tr '[:lower:]' '[:upper:]'; }  # swallow-ok: a name with no key reads as no key
last_bullet() {
    local body
    body=$(sed -n '/^## Results/,$p' "$1" 2>/dev/null)  # swallow-ok: an unreadable doc reads as no bullet
    [ -n "$body" ] || body=$(sed -n 'p' "$1" 2>/dev/null)  # swallow-ok: a doc with no Results heading is scanned whole
    printf '%s\n' "$body" | sed -nE '/^- /p' | tail -n 1 | tr '\t' ' '
}
bullet_marker() {
    printf '%s' "$1" | sed -nE 's/^- ([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-[A-Z]+|RESUMED|MERGED)([^A-Za-z0-9-].*)?$/\3/p'  # swallow-ok: a bullet with no marker reads as none
}
owners=""
while IFS=$'\t' read -r label ldoc lane; do
    [ -n "$label" ] || continue
    okey=$(ticket_key "$(basename "$ldoc")")
    if [ -f "$ldoc" ] && [ -r "$ldoc" ]; then
        lb=$(last_bullet "$ldoc"); om=$(bullet_marker "$lb")
    else
        lb=""; om=""
    fi
    owners="$owners$(printf '%s\t%s\t%s\t%s\t%s' "$okey" "$label" "$ldoc" "${om:--}" "$lb")"$'\n'
done <<< "$fleet_rows"
live_owner() {
    printf '%s' "$owners" | awk -F'\t' -v k="$1" '$1 == k && $4 !~ /^(WRAPPED|HALTED|MERGED)$/ { print; exit }'
}
any_owner() {
    printf '%s' "$owners" | awk -F'\t' -v k="$1" '$1 == k { print; exit }'
}

proj_repo="$REPO"
if [ -f "$doc" ]; then
    # shellcheck disable=SC2016
    doc_project="$(sed -n 's/.*The project this console is FOR is \*\*`\([^`]*\)`\*\*.*/\1/p' "$doc" 2>/dev/null | head -n 1)"  # swallow-ok: an unreadable doc names no project, so this checkout stands in
    case "$doc_project" in /*) proj_repo="$doc_project" ;; esac
fi
origin_slug() {
    local s
    s=$(git -C "$1" remote get-url origin 2>/dev/null | sed -nE 's#^(git@github\.com:|https?://([^@/]+@)?github\.com/|ssh://([^@/]+@)?github\.com/)(.*)$#\4#; T; s#\.git$##; p')  # swallow-ok: no origin means no slug, so the rerun is held
    case "$s" in ''|*[!A-Za-z0-9_./-]*|/*|*/|*/*/*) return 0 ;; */*) printf '%s' "$s" ;; esac
}
pr_pin=$(origin_slug "$proj_repo")
slug="$pr_pin"
proj_key=$(printf '%s\n%s\n' "$proj_repo" "$pr_pin" | cksum | cut -d' ' -f1)

prs_ok=0; prs_tsv=""
read_prs() {
    local raw="" cache="$state/chief-duty-sweep-prs-$proj_key.json" age
    if [ -n "${CHIEF_DUTY_SWEEP_PRS:-}" ]; then
        raw=$(cat "$CHIEF_DUTY_SWEEP_PRS" 2>/dev/null) || return 1  # read-sink-ok: a test seam set by the invoking process, a JSON fixture read once; swallow-ok: an unreadable seam file is an unread input
    else
        [ -n "$pr_pin" ] || return 1
        if [ -s "$cache" ]; then
            age=$(( $(date +%s) - $(stat -c %Y "$cache" 2>/dev/null || stat -f %m "$cache" 2>/dev/null || echo 0) ))  # gnu-ok: Linux-only kit; swallow-ok: an unreadable cache reads as old, so the list is read live
            [ "$age" -lt 300 ] && raw=$(cat "$cache" 2>/dev/null)  # swallow-ok: a failed cache read falls through to a live read
        fi
        if [ -z "$raw" ]; then
            raw=$(cd "$proj_repo" && GH_HOST=github.com GH_REPO="$pr_pin" timeout -k 2 30 "$pr_read_bin" pr list --limit 200 --json number,headRefName,headRefOid,isDraft,isCrossRepository,baseRefName 2>/dev/null) || return 1  # swallow-ok: a failed read is an unread input
            ( . "$REPO/scripts/lib/prim.sh" && printf '%s\n' "$raw" | atomic_write "$cache" ) 2>/dev/null
        fi
    fi
    printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1 || return 1
    prs_tsv=$(printf '%s' "$raw" | jq -r '.[] | [.number, .headRefName, .headRefOid, .isDraft, .isCrossRepository, .baseRefName] | @tsv' 2>/dev/null) || return 1  # swallow-ok: a parse failure is an unread input
    return 0
}
if read_prs; then prs_ok=1; else unread "prs"; fi

notes_complete() {
    printf '%s\n' "$1" | awk -F'\t' '
        index($0, "# open-notes: ") == 1 { tr++; at = NR; line = $0 }
        $1 == "NOTE" { n++ }
        $1 == "UNVERIFIED" { u++ }
        { last = NR }
        END {
            if (tr != 1 || at != last) exit 1
            if (line !~ /^# open-notes: complete n=[0-9]+ unverified=[0-9]+ merge_hidden=[0-9]+ mirror_cursor_age_min=([0-9]+|-)$/) exit 1
            split(line, f, " "); if (f[4] != "n=" (n + 0) || f[5] != "unverified=" (u + 0)) exit 1
        }'
}
resume_wake_why() {
    printf '%s\n' "$2" | awk -v k="$1" -v labels=" $3 " -v owned="$4" '
        $1 == k {
            seen = 1
            if ($2 !~ /^(slice|close|question|hold|park)$/) { r = r "; its pool-disposition line has no slice|close|question|hold|park verb"; next }
            for (i = 3; i <= NF; i++) {
                if ($i !~ /^wake=/) continue
                n = split(substr($i, 6), ev, ",")
                for (j = 1; j <= n; j++) {
                    e = ev[j]
                    if (e == "") continue
                    if (e ~ /^pr:[0-9]+$/ || e ~ /^pr-[0-9]+-merge$/) ok = 1
                    else if (e ~ /^done:[A-Z]+-[0-9]+$/) {
                        if (index(owned, " " substr(e, 6) " ")) ok = 1
                        else if (substr(e, 6) == k) r = r "; wake=" e " is stale: it waits on its own ticket; name what it waits on, or use wake=chief:<what> when only the chief can act"
                        else r = r "; wake=" e " has no live owner: no live worker and no open PR on " substr(e, 6)
                    } else if (e ~ /^done:./) {
                        l = substr(e, 6)
                        if (index(labels, " " l " ")) r = r "; wake=" e " is not a wake: done: takes a ticket key, not a worker label"
                        else r = r "; wake=" e " is stale: no worker " l " in the fleet manifest"
                    } else if (e ~ /^proof:[A-Z]+-[0-9]+$/ || e == "operator" || e ~ /^upstream:./ || e ~ /^chief:./) {
                        w = w ", " e
                        ok = 1
                    } else if (e ~ /^(date|file):/) r = r "; wake=" e " holds nothing (decisions 1281, 1282)"
                    else r = r "; wake=" e " is not pr:<n>, done:<KEY>, proof:<KEY>, operator, upstream:<what> or chief:<what>"
                }
            }
        }
        END {
            if (ok) { if (w != "") print "OWNED " substr(w, 3); exit }
            if (!seen) print "no pool-disposition line with a wake in the Live state"
            else if (r == "") print "its pool-disposition line names no wake"
            else print substr(r, 3)
        }'
}
resume_unowned_rows() {
    local pools labels owned tag key path at st t secs age why br
    pools=$(awk '/^## / { live = ($0 == "## Live state") } live && index($0, "pool-disposition:") == 1 { sub(/^pool-disposition:[ \t]*/, ""); print }' "$doc" 2>/dev/null) || return 1  # swallow-ok: the caller names an unreadable doc as unread
    labels=$(printf '%s\n' "$fleet_rows" | cut -f1 | tr '\n' ' ')
    owned=" "
    while IFS=$'\t' read -r _ br _; do
        [ -z "$br" ] || owned="$owned$(ticket_key "$br") "
    done <<< "$prs_tsv"
    owned="$owned$(printf '%s' "$owners" | awk -F'\t' '$1 != "" && $4 !~ /^(WRAPPED|HALTED|MERGED)$/ { printf "%s ", $1 }')"
    while IFS=$'\t' read -r tag key path at st _; do
        [ "$tag" = NOTE ] && [ -n "$key" ] || continue
        case "$owned" in *" $key "*) continue ;; esac
        why=$(resume_wake_why "$key" "$pools" "$labels" "$owned")
        [ -n "$why" ] || continue
        age="?"
        if t=$(date -u -d "$at" +%s 2>/dev/null || date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$at" +%s 2>/dev/null); then  # gnu-ok: Linux-only kit; swallow-ok: an unparseable note_at prints age ?
            secs=$(( now - t )); [ "$secs" -ge 0 ] || secs=0
            if [ "$secs" -lt 3600 ]; then age="$((secs / 60))m"
            elif [ "$secs" -lt 172800 ]; then age="$((secs / 3600))h"
            else age="$((secs / 86400))d"; fi
        fi
        case "$why" in
            "OWNED chief:"*|"OWNED "*", chief:"*)
                printf 'NOTE resume-waits %s %s %s :: an open RESUME doc (%s), no live worker, no open PR; waits on %s :: next: the chief does it (no worker owns this wait): act on it from this session, then relaunch the note or close %s\n' \
                    "$key" "$path" "$age" "${st:-status=?}" "${why#OWNED }" "$key"
                continue ;;
            "OWNED "*)
                printf 'NOTE resume-waits %s %s %s :: an open RESUME doc (%s), no live worker, no open PR; waits on %s :: next: no worker action owed (no worker owns this wait); the wake holds the note until that event lands, then relaunch it or close %s\n' \
                    "$key" "$path" "$age" "${st:-status=?}" "${why#OWNED }" "$key"
                continue ;;
        esac
        printf 'DUTY resume-unowned %s %s %s :: an open RESUME doc (%s), no live worker, no open PR; %s :: next: relaunch it from %s, or give it a wake on its own line in the Live state of %s: pool-disposition: %s hold <what it waits on> wake=pr:<n>|done:<KEY>|proof:<KEY>|operator|upstream:<what>|chief:<what>\n' \
            "$key" "$path" "$age" "${st:-status=?}" "${why//::/:}" "$(q "$path")" "$(q "$doc")" "$key"
    done <<< "$1"
}
emit_items() {
    local out
    out=$(printf '%s' "$items" | sed '/^$/d')
    [ -n "$out" ] || return 0
    printf '%s\n' "$out" | grep '^DUTY? ' | sort -u
    printf '%s\n' "$out" | grep '^DUTY ' | LC_ALL=C sort
    printf '%s\n' "$out" | grep '^NOTE resume-waits ' | LC_ALL=C sort
}
if [ "$resume_only" = 1 ]; then
    if [ "$fleet_ok" = 1 ] && [ "$prs_ok" = 1 ]; then
        notes=$(cat "$notes_file" 2>/dev/null) || notes=""  # swallow-ok: an unreadable notes file fails the trailer check below
        if ! notes_complete "$notes"; then unread "resume-notes"
        elif rows=$(resume_unowned_rows "$notes"); then add "$rows"
        else unread "chief-doc"; fi
    fi
    emit_items
    exit 0
fi
pr_field() {
    printf '%s\n' "$prs_tsv" | awk -F'\t' -v p="$1" -v c="$2" '$1 == p { print $c; exit }'
}

# shellcheck source=../../lib/chief-owed.sh
. "$REPO/scripts/lib/chief-owed.sh" || exit 2

go_root="${CHIEF_DUTY_SWEEP_GO_ROOT:-}"
if [ -z "$go_root" ]; then
    go_root="$(chief_owed_go_root "$REPO")" || go_root=""
fi
[ -n "$go_root" ] || unread "go-root"

verdict_heads() {
    local f q h
    [ -d "$bucket/verdicts" ] || return 0
    grep -rlE --include='*.md' "^pr: $1\$" "$bucket/verdicts" 2>/dev/null | while IFS= read -r f; do
        q="${f#"$bucket"/verdicts/}"; q="${q%%/*}"
        case "$q" in go-pr-*|dsk[0-9]*) continue ;; esac
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        h=$(sed -nE 's/.*for head `([0-9a-f]{40})`.*/\1/p' "$f" 2>/dev/null | head -n 1)  # swallow-ok: a record that names no head is skipped
        [ -n "$h" ] && printf '%s %s %s\n' "$q" "$h" "$f"
    done
}

judge_prs=""
legitems=""
jp_scope_read=0 jp_scope="" jp_unread=0
while IFS=$'\t' read -r label ldoc lane; do
    [ -n "$label" ] || continue
    { [ -f "$ldoc" ] && [ -r "$ldoc" ]; } || { add "DUTY? worker $label unread"; continue; }
    st=$(chief_owed_state "$ldoc")
    ask=$(printf '%s\n' "$st" | sed -n 's/^ask //p')
    rd=$(printf '%s\n' "$st" | sed -n 's/^ready //p')
    if [ -n "$ask" ]; then
        legitems="$legitems$(printf 'DUTY answer-owed %s :: %s is the newest open ask in %s :: next: read %s, then reply by SendMessage, the bus, or t3-send.sh for a t3 lane' "$label" "$ask" "$(basename "$ldoc")" "$(q "$ldoc")")"$'\n'
    fi
    [ -n "$rd" ] && [ "$prs_ok" = 1 ] || continue
    pr="${rd%% *}"; head="${rd#* }"
    [ "$(pr_field "$pr" 3)" = "$head" ] || continue
    id="$pr@$(short "$head")"
    gofile="$go_root/.locks/go/$pr.$head"
    if [ -n "$go_root" ] && [ -e "$gofile" ]; then
        [ "$lane" != native ] || continue
        gm=$(stat -c %Y "$gofile" 2>/dev/null || stat -f %m "$gofile" 2>/dev/null) || continue  # gnu-ok: Linux-only kit; swallow-ok: an unreadable GO file reads as not there
        age=$(( now - gm )); [ "$age" -ge 0 ] || age=0
        [ "$age" -ge 600 ] || continue
        flag=""; grep -qiE '^>? ?\*{0,2}completes[ -]ticket:?\*{0,2} *yes' "$ldoc" 2>/dev/null && flag=" --jira-transition"
        legitems="$legitems$(printf 'DUTY merge-owed %s :: GO file %sm old, PR open at this head, lane %s so the chief merges :: next: bash %s/scripts/handover/merge-on-green.sh %s%s --worker-doc %s --go %s' "$id" "$((age / 60))" "$lane" "$(q "$anchor")" "$pr" "$flag" "$(q "$ldoc")" "$(q "$gofile")")"$'\n'
        continue
    fi
    [ -n "$go_root" ] || continue
    if [ "$jp_scope_read" = 0 ]; then
        jp_scope_read=1
        jp_scope=$(go_verdict_scope "$REPO" "") || jp_scope=""
    fi
    jp_rc=0; jp=""
    if [ -n "$jp_scope" ]; then
        jp=$(go_judge_pending "$go_root/$jp_scope" "$pr" "$head" "$now") || jp_rc=$?
    else
        jp_rc=2
    fi
    if [ "$jp_rc" -ne 0 ]; then
        [ "$jp_unread" = 1 ] || { jp_unread=1; unread "judge-pending"; }
    elif [ -n "$jp" ]; then
        read -r jpq _ jpage jpspec <<< "$(printf '%s\n' "$jp" | sort -k3,3nr | head -n 1)"
        if [ "$jpage" -lt "$GO_JUDGE_PENDING_STALE_SECS" ]; then
            legitems="$legitems$(printf 'DUTY judge-running %s :: judge %s was dispatched %sm ago :: next: wait for its verdict at this head' "$id" "$jpq" "$((jpage / 60))")"$'\n'
        else
            legitems="$legitems$(printf 'DUTY judge-stale %s :: judge %s was dispatched %sm ago and has no verdict at %s; auto-go refuses this head until it has one :: next: read the judge'"'"'s return, then re-dispatch it with python3 -I %s/gen-judge-brief.py %s --chief <your session> --dispatch-json and one Agent call, or give the GO by hand with verdict-go.sh or go.sh' "$id" "$jpq" "$((jpage / 60))" "$(short "$head")" "$(q "$kit")" "$(q "$jpspec")")"$'\n'
        fi
        continue
    fi
    vh=$(verdict_heads "$pr")
    if [ -n "$vh" ] && ! printf '%s\n' "$vh" | awk -v h="$head" '$2 == h { f = 1 } END { exit !f }'; then
        newest=$(printf '%s\n' "$vh" | while read -r q h f; do printf '%s %s %s %s\n' "$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)" "$q" "$h" "$f"; done | sort -rn | head -n 1)  # gnu-ok: Linux-only kit; swallow-ok: an unreadable record sorts last
        jq_q=$(printf '%s' "$newest" | cut -d' ' -f2); jh=$(printf '%s' "$newest" | cut -d' ' -f3); jf=$(printf '%s' "$newest" | cut -d' ' -f4-)
        dj=$(sed -nE 's/^delta-judged: ([0-9a-f]{40})\r?$/\1/p' "$jf" 2>/dev/null | head -n 1)  # swallow-ok: a record with no delta-judged line is a real record
        noop_open=0
        if [ -n "$dj" ]; then
            real=$(printf '%s\n' "$vh" | awk -v d="$dj" '$2 == d { print; exit }')
            if [ -n "$real" ]; then
                jq_q=$(printf '%s' "$real" | cut -d' ' -f1); jh="$dj"; jf=$(printf '%s' "$real" | cut -d' ' -f3-)
            else
                noop_open=1
            fi
        fi
        if [ "$noop_open" = 1 ]; then
            cls=trust
        elif [ -z "${CHIEF_DUTY_SWEEP_DELTA:-}" ] && ! { git -C "$REPO" cat-file -e "$jh^{commit}" && git -C "$REPO" cat-file -e "$head^{commit}"; } 2>/dev/null; then
            cls="?"
        else
            cls=$(cd "$REPO" && timeout -k 1 5 "$delta_bin" --verdict-file "$jf" "$jh" "$head" 2>/dev/null | head -n 1) || cls=""  # swallow-ok: a failed call fails closed to trust below
            case "$cls" in none|finding|trust) ;; *) cls=trust ;; esac
        fi
        case "$cls" in
            none) ;;
            "?")
                judge_prs="$judge_prs $pr"
                legitems="$legitems$(printf 'DUTY judge-owed %s :: judge-pending: a head is not in this checkout, so the delta class is unknown :: next: git -C %s fetch origin, then bash %s/delta-class.sh --qid %s %s %s' "$id" "$(q "$anchor")" "$(q "$kit")" "$jq_q" "$jh" "$head")"$'\n'
                continue ;;
            *)
                judge_prs="$judge_prs $pr"
                spec_dir="$state/chief-duty-judge"; spec="$spec_dir/$pr-$(short "$head").json"
                branch=$(pr_field "$pr" 2)
                tkt=$(printf '%s' "$branch" | sed -nE 's/.*[a-z]+-([0-9]+).*/\1/p' | head -n 1)
                tkt_key=""; [ -z "$tkt" ] || tkt_key="HIMMEL-$tkt"
                if [ ! -e "$spec" ] && [ -n "$tkt_key" ]; then
                    mkdir -p "$spec_dir" 2>/dev/null || true
                    ( flock -w 5 9 || exit 1  # prim-ok: Linux-only kit, flock serialises the qid pick and spec write
                      [ ! -e "$spec" ] || exit 0
                      sfx=""; for c in a b c d e f g h i j k l m n o p q r s t u v w x y z; do
                          [ ! -e "$bucket/verdicts/j$pr$c" ] || continue
                          ! grep -qs "\"qid\": \"j$pr$c\"" "$spec_dir"/*.json 2>/dev/null || continue
                          sfx="$c"; break
                      done
                      [ -n "$sfx" ] || exit 1
                      if [ "$cls" = finding ]; then
                          jq -n --arg q "j$pr$sfx" --arg t "$tkt_key" --arg pr "$pr" --arg h "$head" --arg j7 "$(short "$jh")" --arg h7 "$(short "$head")" \
                             --arg pq "$jq_q" --arg ad "$ldoc" --arg ev "$jf" \
                             '{qid:$q, ticket:$t, pr:($pr|tonumber), head:$h, author_doc:$ad, delta_class:"finding",
                               question:("Does the push " + $j7 + ".." + $h7 + " on PR " + $pr + " resolve the prior judge'"'"'s findings and add no new defect?"),
                               reason:("re-judge after a push (prior verdict " + $pq + " at " + $j7 + ", delta finding)"),
                               prior:("the prior judge " + $pq + " at " + $j7),
                               evidence:[{item:$ev, for:("the prior judge'"'"'s findings at " + $j7)}]}' > "$spec.tmp" \
                          && mv "$spec.tmp" "$spec"
                      else
                          jq -n --arg q "j$pr$sfx" --arg t "$tkt_key" --arg pr "$pr" --arg h "$head" --arg j7 "$(short "$jh")" --arg h7 "$(short "$head")" \
                             --arg pq "$jq_q" --arg ad "$ldoc" --arg ev "$jf" \
                             '{qid:$q, ticket:$t, pr:($pr|tonumber), head:$h, author_doc:$ad, delta_class:"trust",
                               question:("Does the push " + $j7 + ".." + $h7 + " on PR " + $pr + " resolve the prior judge'"'"'s findings and add no new defect?"),
                               reason:("re-judge after a push (prior verdict " + $pq + " at " + $j7 + ", delta touches a trust path or could not be classified)"),
                               prior:("the prior judge " + $pq + " at " + $j7),
                               tier:{category:"unverified-finding", reason:"the delta needs a judge and delta-class.sh printed trust"},
                               evidence:[{item:$ev, for:("the prior judge'"'"'s findings at " + $j7)}]}' > "$spec.tmp" \
                          && mv "$spec.tmp" "$spec"
                      fi
                    ) 9> "$state/chief-duty-qids.lock" 2>/dev/null || true
                fi
                if [ -s "$spec" ]; then
                    legitems="$legitems$(printf 'DUTY judge-owed %s :: the push after prior verdict %s at %s is a %s delta :: next: python3 -I %s/gen-judge-brief.py %s --chief <your session> --dispatch-json and one Agent call with its output' "$id" "$jq_q" "$(short "$jh")" "$cls" "$(q "$kit")" "$(q "$spec")")"$'\n'
                else
                    legitems="$legitems$(printf 'DUTY judge-owed %s :: the push after prior verdict %s at %s is a %s delta (no spec: the branch names no ticket) :: next: write a judge spec by hand for PR %s' "$id" "$jq_q" "$(short "$jh")" "$cls" "$pr")"$'\n'
                fi
                continue ;;
        esac
    fi
    qkit=$(q "$kit")
    if [ "$lane" = native ]; then
        nx="bash $qkit/auto-go.sh --dry-run --doc $(q "$doc") --fleet $(q "$from") --worker $label $pr $head"
    else
        nx="bash $qkit/ready-check.sh $pr $head, then the judge or trust review, then bash $qkit/go.sh $pr $head (merges.md)"
    fi
    legitems="$legitems$(printf 'DUTY go-owed %s :: READY holds at the PR head with no GO file (lane %s) :: next: %s' "$id" "$lane" "$nx")"$'\n'
done <<< "$fleet_rows"
items="$items$legitems"
silent_rows="$(silent_owed_rows)"
[ -z "$silent_rows" ] || items="$items$silent_rows"$'\n'

runs_file="${CHIEF_DUTY_SWEEP_RUNS:-$state/tick-ciguard-runs.json}"
runs_ok=0
if [ -f "$runs_file" ] && jq -e 'type == "array"' "$runs_file" >/dev/null 2>&1; then
    runs_ok=1
    if [ -z "${CHIEF_DUTY_SWEEP_RUNS:-}" ] && [ $(( $(date +%s) - $(stat -c %Y "$runs_file" 2>/dev/null || stat -f %m "$runs_file" 2>/dev/null || echo 0) )) -gt 1800 ]; then runs_ok=0; fi  # gnu-ok: Linux-only kit; swallow-ok: an unreadable cache reads as old, which is reported as unread
fi
if [ -z "${CHIEF_DUTY_SWEEP_RUNS:-}" ] && [ "$pr_pin" != "$(origin_slug "$REPO")" ]; then runs_ok=0; fi
if [ "$runs_ok" = 0 ]; then unread "ciguard"; fi
reruns="$state/chief-duty-sweep-reruns"
if [ "$prs_ok" = 1 ] && [ "$runs_ok" = 1 ]; then
    rerun_count=0
    while IFS=$'\t' read -r pr branch head draft fork base; do
        [ -n "$pr" ] || continue
        [ "$draft" = false ] && [ "$fork" = false ] && [ "$base" = main ] || continue
        case "$pr" in ''|*[!0-9]*) continue ;; esac
        printf '%s' "$head" | grep -qE '^[0-9a-f]{40}$' || continue
        row=$(jq -r --arg h "$head" '
            [ .[] | select(.name == "CI" and .event == "pull_request" and .head_sha == $h) ] | sort_by(.created_at) as $r
            | if ($r | length) < 2 then empty
              else ($r[-1]) as $n
                | if $n.status == "completed" and ($n.conclusion == "cancelled" or $n.conclusion == "failure") and ([ $r[:-1][] | select(.status == "completed" and .conclusion == "success") ] | length) > 0
                  then [$n.id, $n.conclusion, ($n.run_attempt // 1)] | @tsv else empty end
              end' "$runs_file" 2>/dev/null) || continue
        [ -n "$row" ] || continue
        rid=$(printf '%s' "$row" | cut -f1); concl=$(printf '%s' "$row" | cut -f2); att=$(printf '%s' "$row" | cut -f3)
        case "$rid$att" in *[!0-9]*|'') continue ;; esac
        id="$pr@$(short "$head")"
        if [ "$concl" = failure ]; then
            add "$(printf 'DUTY ci-masked %s :: CI run %s failed at this head after an earlier green run :: next: gh run view %s --log-failed' "$id" "$rid" "$rid")"
            continue
        fi
        if [ "$att" -ge 2 ]; then
            add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled x%s at this head after a green run :: next: gh run view %s --attempt %s; who cancelled: the cancel-runs pace file' "$id" "$rid" "$att" "$rid" "$att")"
            continue
        fi
        rc_line=$(awk -v r="$rid" '$1 == "result" && $2 == r { print $3 }' "$reruns" 2>/dev/null | tail -n 1)  # swallow-ok: no reruns file is no rerun
        if grep -qs "^reserve [0-9]* $pr $head $rid\$" "$reruns"; then
            if [ -z "$rc_line" ]; then
                add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; a rerun is reserved with no result yet, outcome unknown :: next: gh run view %s, then gh run rerun %s -R %s if no rerun started' "$id" "$rid" "$rid" "$rid" "$slug")"
            elif [ "$rc_line" != 0 ]; then
                add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; the rerun failed rc=%s :: next: gh run rerun %s -R %s' "$id" "$rid" "$rc_line" "$rid" "$slug")"
            else
                add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; rerun sent :: next: gh run view %s once the rerun finishes' "$id" "$rid" "$rid")"
            fi
            continue
        fi
        hold=""
        pace="${CANCEL_RUNS_PACE_STATE:-$(git -C "$proj_repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/cancel-runs-pace}"  # swallow-ok: no git dir means no pace file, so nothing is held back for a drain
        if [ -z "$hold" ] && [ -r "$pace" ]; then
            newest=$(awk '/^[0-9]+$/ && $1 > m { m = $1 } END { print m + 0 }' "$pace" 2>/dev/null)  # swallow-ok: an unreadable pace file holds nothing back
            if [ "${newest:-0}" -gt 0 ] && [ $(( now - newest )) -lt 3600 ]; then hold="drain $(( (now - newest) / 60 ))m ago"; fi
        fi
        [ -n "$hold" ] || [ "${CHIEF_DUTY_AUTORUN:-1}" != 0 ] || hold="autorun off"
        [ -n "$hold" ] || [ -n "$pr_pin" ] || hold="no repo slug"
        if [ -z "$hold" ] && [ "$rerun_count" -ge 2 ]; then hold="two reruns this sweep"; fi
        if [ -z "$hold" ]; then
            ( flock -w 5 9 || exit 3  # prim-ok: Linux-only kit, flock serialises the reserve row
              ! grep -qs "^reserve [0-9]* $pr $head $rid\$" "$reruns" || exit 6
              hour=$(awk -v n="$now" '$1 == "reserve" && $2 > n - 3600 { c++ } END { print c + 0 }' "$reruns" 2>/dev/null)  # swallow-ok: no reruns file counts zero reruns
              [ "${hour:-0}" -lt 10 ] || exit 4
              printf 'reserve %s %s %s %s\n' "$now" "$pr" "$head" "$rid" >> "$reruns" || exit 5
            ) 9> "$state/chief-duty-sweep.lock" 2>/dev/null
            lrc=$?
            case "$lrc" in
                0) ;;
                4) hold="hourly cap" ;;
                6)
                    add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; a rerun is reserved by another sweep, outcome unknown :: next: gh run view %s once the rerun finishes' "$id" "$rid" "$rid")"
                    continue ;;
                *) hold="rerun lock busy" ;;
            esac
        fi
        if [ -n "$hold" ]; then
            add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; held: %s :: next: gh run rerun %s --failed -R %s' "$id" "$rid" "$hold" "$rid" "$slug")"
            continue
        fi
        rerun_count=$((rerun_count + 1))
        GH_HOST=github.com timeout -k 1 10 "$gh_bin" run rerun "$rid" --failed -R "$slug" >/dev/null 2>&1; rrc=$?
        printf 'result %s %s\n' "$rid" "$rrc" >> "$reruns" 2>/dev/null || true
        ran="$ran$(printf 'DUTY-RAN ci-masked %s rerun %s rc=%s' "$id" "$rid" "$rrc")"$'\n'
        if [ "$rrc" = 0 ]; then
            add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; rerun sent :: next: gh run view %s once the rerun finishes' "$id" "$rid" "$rid")"
        else
            add "$(printf 'DUTY ci-masked %s :: CI run %s cancelled at this head after a green run; the rerun failed rc=%s :: next: gh run rerun %s -R %s' "$id" "$rid" "$rrc" "$rid" "$slug")"
        fi
    done <<< "$prs_tsv"
fi

dispo=""
dispo_path="${CHIEF_DUTY_SWEEP_DISPOSITIONS:-}"
if [ -z "$dispo_path" ]; then
    cache_key=$(printf '%s\n%s\n' "$doc" "$from" | cksum | cut -d' ' -f1)
    cache="$state/chief-duty-sweep-dispositions-$cache_key.txt"
    if [ ! -s "$cache" ] || [ $(( $(date +%s) - $(stat -c %Y "$cache" 2>/dev/null || stat -f %m "$cache" 2>/dev/null || echo 0) )) -gt 1800 ]; then  # gnu-ok: Linux-only kit; swallow-ok: an unreadable cache reads as old, so it is refreshed
        if mkdir "$state/chief-duty-sweep-pool-$cache_key.lock" 2>/dev/null; then  # prim-ok: Linux-only kit; one background refresh at a time, a dead one is dropped after 10 min below
            ( timeout -k 5 300 bash "$HERE/next-dispatchable.sh" --dispositions --doc "$doc" --workers-from "$from" > "$cache.tmp" 2>/dev/null && mv "$cache.tmp" "$cache"; rmdir "$state/chief-duty-sweep-pool-$cache_key.lock" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
            disown 2>/dev/null || true
        else
            [ -z "$(find "$state/chief-duty-sweep-pool-$cache_key.lock" -maxdepth 0 -mmin +10 2>/dev/null)" ] || rmdir "$state/chief-duty-sweep-pool-$cache_key.lock" 2>/dev/null  # swallow-ok: losing the race to another sweep is fine
        fi
    fi
    dispo_path="$cache"
fi
dispo=$(cat "$dispo_path" 2>/dev/null) || dispo=""  # swallow-ok: an unreadable copy reads as unread below
if [ -n "$dispo" ]; then
    dispo_age=$(( $(date +%s) - $(stat -c %Y "$dispo_path" 2>/dev/null || stat -f %m "$dispo_path" 2>/dev/null || echo 0) ))  # gnu-ok: Linux-only kit; swallow-ok: an unreadable copy reads as old, which is unread below
    if [ "$dispo_age" -gt 1800 ] || printf '%s\n' "$dispo" | grep -qE 'open PRs unknown|core-check failed'; then dispo=""; fi
fi
[ -n "$dispo" ] || unread "pool"
if [ -n "$dispo" ]; then
    mirror="${CHIEF_DUTY_SWEEP_MIRROR:-}"
    if [ -z "$mirror" ]; then
        mirror=$( . "$REPO/scripts/lib/jira-project.sh" 2>/dev/null && jira_mirror_dir 2>/dev/null ) || mirror=""  # swallow-ok: no mirror dir reads as unread below
    fi
    if [ ! -d "$mirror" ]; then
        unread "mirror"
    else
        t3_live=" "
        t3_rows=""
        [ "$fleet_ok" = 1 ] && t3_rows=$(jq -r '(.workers // [])[] | select(.lane == "t3" and (.t3_thread | type == "string") and .t3_thread != "pending" and (.doc | type == "string")) | [.t3_thread, .doc] | @tsv' "$from" 2>/dev/null)  # swallow-ok: unreadable rows name no T3 owner, so the tickets stay listed
        if [ -n "$t3_rows" ]; then
            t3_json=$(timeout -k 2 20 bash "${CHIEF_DUTY_SWEEP_T3_LIST:-$REPO/scripts/t3/thread-list.sh}" --no-procs 2>/dev/null) || t3_json=""  # gnu-ok: Linux-only kit, GNU timeout; swallow-ok: an unreadable thread list proves no owner live
            t3_ids=$(jq -er '(.threads | arrays)[] | select(.state | IN("running", "waiting", "blocked")) | .threadId | strings' <<<"$t3_json" 2>/dev/null) || t3_ids=""  # swallow-ok: an unreadable list proves no owner live
            while IFS=$'\t' read -r t3_id t3_doc; do
                [ -n "$t3_id" ] || continue
                printf '%s\n' "$t3_ids" | grep -qxF -- "$t3_id" || continue
                case "$(basename "$t3_doc")" in [A-Za-z]*-[0-9]*-N[0-9]*-t3-*) ;; *) continue ;; esac
                t3_live="$t3_live$(ticket_key "$(basename "$t3_doc")") "
            done <<< "$t3_rows"
        fi
        dispatch_lines=$(printf '%s\n' "$dispo" | sed -nE 's/^# disposition ([A-Z]+-[0-9]+) (listed (LOCAL|CLOUD|DESIGN|SERIES).*)$/\1 \2/p' | while read -r key rest; do
            case "$t3_live" in *" $key "*) continue ;; esac
            mf="$mirror/$key.md"
            [ -f "$mf" ] || continue
            grep -qE '^status: "To Do"' "$mf" 2>/dev/null || continue
            grep -E '^labels:' "$mf" 2>/dev/null | grep -q '"operator-directed"' || continue
            printf 'DUTY dispatch-owed %s :: operator-directed To Do ticket, the dispatcher says %s :: next: bash %s/next-dispatchable.sh --doc %s --workers-from %s --why, then dispatch it\n' "$key" "$rest" "$(q "$kit")" "$(q "$doc")" "$(q "$from")"
        done)
        items="$items$dispatch_lines"$'\n'
    fi
fi

unst_rc=0
unst_json=$(timeout -k 2 "${CHIEF_DUTY_SWEEP_T3_TIMEOUT:-15}" bash "${CHIEF_DUTY_SWEEP_T3_LIST:-$REPO/scripts/t3/thread-list.sh}" 2>/dev/null) || { unst_rc=$?; unst_json=""; }  # gnu-ok: Linux-only kit, GNU timeout; swallow-ok: an unreadable thread list adds no item
case "$unst_rc" in 124|137) add "DUTY unstamped ? :: the thread list timed out or was killed, so no thread was checked :: next: bash scripts/t3/impl-family-sweep.sh" ;; esac
unst_rows=$(jq -r '(.threads | arrays)[] | select(.state != "settled" and (.worktreePath | strings | length > 0)) | [.threadId, .worktreePath] | @tsv' <<<"$unst_json" 2>/dev/null) || unst_rows=""  # swallow-ok: an unparseable list adds no item
while IFS=$'\t' read -r unst_id unst_wt; do
    [ -n "$unst_id" ] || continue
    unst_gd=$(git -C "$unst_wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue  # swallow-ok: a pruned worktree cannot be stamped; impl-family-sweep.sh names it STALE-WORKTREE
    unst_br=$(git -C "$unst_wt" symbolic-ref --quiet --short HEAD 2>/dev/null) || continue  # swallow-ok: a detached HEAD cannot be stamped
    unst_def=$( . "$REPO/scripts/guardrails/lib.sh" 2>/dev/null && default_branch "$unst_wt" 2>/dev/null ) || continue  # swallow-ok: no default branch means no verdict on this worktree
    [ "$unst_br" != "$unst_def" ] || continue
    unst_state=$(CR_LEDGER="$unst_gd/cr-critic-scores.jsonl" node "$REPO/scripts/lib/model-family.cjs" source-state "$unst_br" 2>/dev/null </dev/null) || continue  # swallow-ok: an unreadable ledger adds no item
    jq -e --arg s "t3:$unst_id" 'has($s)' <<<"$unst_state" >/dev/null 2>&1 && continue
    add "$(printf 'DUTY unstamped %s :: %s has no lineage :: next: bash scripts/t3/impl-family-sweep.sh' "$unst_id" "$unst_br")"
done <<< "$unst_rows"

sc_handoff=$(sed -n '/^## Results/,$p' "$doc" 2>/dev/null | awk '
    /^- / {
        line = $0; sub(/^- ([0-9]+:[0-9][0-9][ \t]+)?/, "", line)
        if (line ~ /^SUBCHIEF-RETIRING handoff=[^ ]+/) { match(line, /handoff=[^ ]+/); h = substr(line, RSTART + 8, RLENGTH - 8); open = 1 }
        else if (line ~ /^SUBCHIEF-STARTED( |$)/) open = 0
    }
    END { if (open) print h }')  # swallow-ok: an unreadable doc reads as no retire line
if [ -n "$sc_handoff" ]; then
    if [ "$unst_rc" != 0 ] || [ -z "$unst_json" ]; then
        [ "$unst_rc" = 124 ] || [ "$unst_rc" = 137 ] || unread "subchief-threads"
    else
        sc_since=$(stat -c %Y "$sc_handoff" 2>/dev/null || stat -f %m "$sc_handoff" 2>/dev/null) || sc_since=9999999999  # gnu-ok: Linux-only kit; swallow-ok: an unreadable handoff predates no thread, so only a SUBCHIEF-STARTED bullet clears the duty
        sc_live=$(jq -r --arg re "${CHIEF_DUTY_SWEEP_SUBCHIEF_TITLE:-sub-?chief|lane-chief}" --argjson since "$sc_since" '[(.threads | arrays)[] | select(.state != "settled" and ((.title | strings) | test($re; "i")) and ((.createdAt | strings | sub("\\.[0-9]+"; "") | fromdateiso8601) > $since))] | length' <<<"$unst_json" 2>/dev/null) || sc_live=""  # swallow-ok: an unparseable list is named unread below
        case "$sc_live" in
            0) add "$(printf 'DUTY subchief-successor-owed subchief :: the sub-chief retired (handoff=%s) and no running thread with a sub-chief title was created since :: next: launch the successor from that handoff (docs/handover/t3-lane-chief-brief-template.md), then bash %s/append-results.sh %s "SUBCHIEF-STARTED <thread id>"' "$sc_handoff" "$(q "$kit")" "$(q "$doc")")" ;;
            ''|*[!0-9]*) unread "subchief-threads" ;;
        esac
    fi
fi

notes_path="${CHIEF_DUTY_SWEEP_RESUME_NOTES:-}"
if [ -z "$notes_path" ]; then
    notes_path="$state/chief-duty-sweep-notes-$(printf '%s\n' "$bucket" | cksum | cut -d' ' -f1).txt"
    if [ ! -s "$notes_path" ] || [ $(( $(date +%s) - $(stat -c %Y "$notes_path" 2>/dev/null || stat -f %m "$notes_path" 2>/dev/null || echo 0) )) -gt 600 ]; then  # gnu-ok: Linux-only kit; swallow-ok: an unreadable copy reads as old, so it is refreshed
        if mkdir "$notes_path.lock" 2>/dev/null; then  # prim-ok: Linux-only kit
            ( timeout -k 5 120 bash "$HERE/open-resume-notes.sh" --bucket "$bucket" > "$notes_path.tmp" 2>/dev/null && mv "$notes_path.tmp" "$notes_path"; rmdir "$notes_path.lock" 2>/dev/null ) </dev/null >/dev/null 2>&1 &  # gnu-ok: Linux-only kit, GNU timeout
            disown 2>/dev/null || true
        else
            [ -z "$(find "$notes_path.lock" -maxdepth 0 -mmin +10 2>/dev/null)" ] || rmdir "$notes_path.lock" 2>/dev/null  # gnu-ok: Linux-only kit; swallow-ok: losing the race to another sweep is fine
        fi
    fi
fi
if [ "$fleet_ok" = 1 ] && [ "$prs_ok" = 1 ]; then
    notes=$(cat "$notes_path" 2>/dev/null) || notes=""  # swallow-ok: an unreadable copy is unread below
    if [ -n "$notes" ] && [ $(( $(date +%s) - $(stat -c %Y "$notes_path" 2>/dev/null || stat -f %m "$notes_path" 2>/dev/null || echo 0) )) -le 1800 ] && notes_complete "$notes"; then  # gnu-ok: Linux-only kit; swallow-ok: an unreadable copy reads as old, which is unread
        if rows=$(resume_unowned_rows "$notes"); then add "$rows"; else unread "chief-doc"; fi
    else
        unread "resume-notes"
    fi
fi

launcher_note() {
    local cause
    if [ -e "$bucket/bypass-queue/.hold" ]; then
        cause=$(sed -n 's/^cause=//p' "$bucket/bypass-queue/.hold" 2>/dev/null | head -n 1)  # swallow-ok: an unreadable hold file still names the hold, without its cause
        printf '; bypass launcher STALE hold (%s)' "$cause"
    elif [ -e "$bucket/bypass-queue/stop" ]; then
        printf '; bypass launcher stop file'
    fi
}
held=""; held_ok=0
if held=$(bash "$HERE/orphan-pr-check.sh" --held --doc "$doc" 2>/dev/null); then held_ok=1; else unread "holds"; fi  # swallow-ok: a failed hold read is named as unread

stall_secs="${CHIEF_DUTY_STALL_SECS:-3600}"
case "$stall_secs" in ''|*[!0-9]*) stall_secs=3600 ;; esac
if [ "$prs_ok" = 1 ] && [ "$fleet_ok" = 1 ]; then
    stall_file="$state/chief-duty-sweep-stall.tsv"
    stall_new=""
    while IFS=$'\t' read -r pr branch head draft fork base; do
        [ -n "$pr" ] || continue
        [ "$draft" = false ] && [ "$fork" = false ] || continue
        case "$branch" in dependabot/*) continue ;; esac
        pkey=$(ticket_key "$branch")
        orow=""; [ -z "$pkey" ] || orow=$(live_owner "$pkey")
        label=none; omark=-; lb=""; odoc=""
        if [ -n "$orow" ]; then
            label=$(printf '%s' "$orow" | cut -f2); odoc=$(printf '%s' "$orow" | cut -f3); omark=$(printf '%s' "$orow" | cut -f4); lb=$(printf '%s' "$orow" | cut -f5-)
        elif [ -n "$pkey" ]; then
            orow=$(any_owner "$pkey")
            if [ -n "$orow" ]; then omark=$(printf '%s' "$orow" | cut -f4); label=$(printf '%s' "$orow" | cut -f2); odoc=$(printf '%s' "$orow" | cut -f3); lb=$(printf '%s' "$orow" | cut -f5-); fi
        fi
        sum=$(printf '%s %s' "$label" "$lb" | cksum | cut -d' ' -f1)
        since=$(awk -F'\t' -v p="$pr" -v h="$head" -v s="$sum" '$1 == p && $2 == h && $3 == s { print $4; exit }' "$stall_file" 2>/dev/null)  # swallow-ok: no stall file means nothing was seen before
        case "$since" in ''|*[!0-9]*) since="$now" ;; esac
        stall_new="$stall_new$(printf '%s\t%s\t%s\t%s' "$pr" "$head" "$sum" "$since")"$'\n'
        age=$(( now - since ))
        [ "$age" -ge "$stall_secs" ] || continue
        blocker=""
        if [ -z "$odoc" ] || [ "$label" = none ]; then
            blocker="no owner"; nx="relaunch the leg or name an owner; gh pr view $pr"
        else
            st=$(chief_owed_state "$odoc")
            ask=$(printf '%s\n' "$st" | sed -n 's/^ask //p')
            rd=$(printf '%s\n' "$st" | sed -n 's/^ready //p')
            nx="read $(q "$odoc"), then reply or relaunch $label"
            cirow=$([ "$runs_ok" = 1 ] && jq -r --arg h "$head" '[ .[] | select(.name == "CI" and .event == "pull_request" and .head_sha == $h) ] | sort_by(.created_at) | if length == 0 then empty else (.[-1] | [.status, (.conclusion // "")] | @tsv) end' "$runs_file" 2>/dev/null)  # swallow-ok: an unreadable runs cache names no CI blocker
            if [ -n "$ask" ]; then blocker="a ruling owed (open $ask)"
            elif [ -n "$rd" ] && [ "${rd#* }" = "$head" ]; then
                if [ -n "$go_root" ] && [ -e "$go_root/.locks/go/$pr.$head" ]; then blocker="the merge (GO given at this head)"
                elif verdict_heads "$pr" | awk -v h="$head" '$2 == h { f = 1 } END { exit !f }'; then blocker="a GO owed (READY at this head, judged)"; else blocker="a judge or GO owed (READY at this head)"; fi
            elif [ -n "$cirow" ] && [ "$(printf '%s' "$cirow" | cut -f1)" != completed ]; then blocker="CI running"
            elif [ -n "$cirow" ] && [ "$(printf '%s' "$cirow" | cut -f2)" = failure ]; then blocker="CI red"
            else
                case "$omark" in
                    WRAPPED|HALTED|MERGED)
                        blocker="owner ended ($omark) with the PR open$(launcher_note)" ;;
                    PARKED-*)
                        blocker="owner parked ($omark)$(launcher_note)" ;;
                    *)
                        if printf '%s' "$lb" | grep -qi 'operator'; then blocker="an operator ask"
                        elif [ "$omark" = LIVE ]; then blocker="worker idle (last marker LIVE)"
                        else blocker="none named (last marker $omark)"; fi ;;
                esac
            fi
        fi
        add "$(printf 'DUTY stalled-pr %s@%s :: owner %s, last %s, %sm unchanged (head and owner tail), waiting on %s :: next: %s' "$pr" "$(short "$head")" "$label" "$omark" "$((age / 60))" "$blocker" "$nx")"
    done <<< "$prs_tsv"
    ( . "$REPO/scripts/lib/prim.sh" && printf '%s' "$stall_new" | atomic_write "$stall_file" ) 2>/dev/null  # swallow-ok: an unwritten stall file restarts every clock, which only delays a row
fi

if [ "$held_ok" = 1 ] && [ "$fleet_ok" = 1 ]; then
    if [ -n "$dispo" ]; then
        while IFS=$'\t' read -r hsubj htrig _ _ hseg; do
            case "$htrig" in done:?*) ;; *) continue ;; esac
            hkey="${htrig#done:}"
            [ -z "$(live_owner "$hkey")" ] || continue
            printf '%s\n' "$dispo" | grep -qE "^# disposition $hkey listed " && continue
            [ -d "${mirror:-}" ] || continue
            [ ! -e "$mirror/$hkey.md" ] || [ -r "$mirror/$hkey.md" ] || continue
            ! grep -qs '^statusCategory: "Done"' "$mirror/$hkey.md" || continue
            add "$(printf 'DUTY dead-wake %s :: hold wake=done:%s can never fire: no live worker and no dispatchable row for %s :: next: re-rule the hold (dispatch %s, change its wake, or drop it) in the chief doc queue: %s' "$hsubj" "$hkey" "$hkey" "$hkey" "$(printf '%s' "$hseg" | sed -E 's/^ +| +$//g')")"
        done <<< "$held"
    fi
    if [ "$prs_ok" = 1 ]; then
        while IFS=$'\t' read -r pr branch head draft fork base; do
            [ -n "$pr" ] || continue
            [ "$draft" = false ] && [ "$fork" = false ] || continue
            case "$branch" in dependabot/*) continue ;; esac
            pkey=$(ticket_key "$branch")
            [ -z "$pkey" ] || [ -z "$(live_owner "$pkey")" ] || continue
            printf '%s\n' "$held" | awk -F'\t' -v p="$pr" -v k="$pkey" '{ n = split($4, a, ","); for (i = 1; i <= n; i++) if (a[i] == p || (k != "" && a[i] == k)) f = 1 } END { exit !f }' && continue
            add "$(printf 'DUTY dead-wake #%s :: open PR with no owner: no live worker for %s and no hold names it :: next: re-rule PR %s: relaunch an owner, hold it with a wake, or close it' "$pr" "${pkey:-its branch}" "$pr")"
        done <<< "$prs_tsv"
    fi
fi

stale_secs="${OWED_STALE_SECS:-14400}"
case "$stale_secs" in ''|*[!0-9]*) stale_secs=14400 ;; esac
if [ -s "$bucket/owed.jsonl" ]; then
    if rows=$(bash "$owe_bin" list --bucket "$bucket" 2>/dev/null); then  # swallow-ok: a failed list is reported as unread in the else branch
        proof_json="$(bash "$owe_bin" list --bucket "$bucket" --json)" || proof_json='[]'
        proof_ids=" $(printf '%s' "$proof_json" | python3 "$kit/proof_wake.py" proof-row-ids | tr '\n' ' ') "
        while IFS=$'\t' read -r oid okind oepoch okey _ otext; do
            [ -n "$oid" ] || continue
            case "$oepoch" in ''|*[!0-9]*) continue ;; esac
            [ $(( now - oepoch )) -ge "$stale_secs" ] || continue
            case "$okey" in [A-Za-z]*-[0-9]*) okey_arg="$(q "$okey")" ;; *) okey_arg="<KEY>" ;; esac
            case "$proof_ids" in
                *" $oid "*)
                    add "$(printf 'DUTY owed-stale %s :: %s row open %sh: %s :: next: run it: bash %s/owe.sh close --bucket %s --id %s --key %s --proof-result PASS|FAIL --proof-artifact <path|doc:line> --ticket %s; or name what it waits on: bash %s/owe.sh rewake --bucket %s --id %s --wake date:<YYYY-MM-DD>|merged:<KEY>|merges:<n>|run:<workflow file>|load:<n> --reason <why it cannot run now> --since-sha <merge sha> --since-ts <merge time>' \
                        "$oid" "$okind" "$(( (now - oepoch) / 3600 ))" "$otext" "$(q "$kit")" "$(q "$bucket")" "$oid" "$okey_arg" "$okey_arg" "$(q "$kit")" "$(q "$bucket")" "$oid")" ;;
                *)
                    add "$(printf 'DUTY owed-stale %s :: %s row open %sh: %s :: next: bash %s/owe.sh close --bucket %s --id %s --key <the ticket, sha or decision that settles it>' "$oid" "$okind" "$(( (now - oepoch) / 3600 ))" "$otext" "$(q "$kit")" "$(q "$bucket")" "$oid")" ;;
            esac
        done <<< "$rows"
        if proof_fired="$(python3 "$kit/proof_wake.py" fired --bucket "$bucket" --repo "$proj_repo" --now "$now" 2>/dev/null)"; then  # swallow-ok: an unread fire list adds no line, the owed-stale rows above still stand
            while IFS=$'\t' read -r pkey pids; do
                [ -n "$pkey" ] || continue
                add "$(printf 'DUTY proof-wake %s %s :: woken proof rows, launched by proof-launch.sh (chief-wait.sh starts it every 30 min); run by hand: bash %s/proof-launch.sh --bucket %s --doc %s --workers-from %s' \
                    "$pkey" "$pids" "$(q "$kit")" "$(q "$bucket")" "$(q "${doc:-<chief doc>}")" "$(q "$from")")"
            done < <(printf '%s' "$proof_fired" | jq -r '.[] | [.key, ([.rows[] | select(.staged | not) | .id] | join(","))] | @tsv | select(split("\t")[1] != "")' 2>/dev/null)  # swallow-ok: an unparseable list adds no line
        fi
    else
        unread "owed"
    fi
fi

refusal_stamps="$state/chief-duty-sweep-refusals.tsv"
refusal_woken=""
refusal_file="${HIMMEL_GUARD_REFUSALS_LOG:-}"
if [ -z "$refusal_file" ]; then
    refusal_file=$(jq -er '.ledgers[] | select(.id == "guard-refusals") | .default_path' "${HIMMEL_LEDGERS_JSON:-$REPO/scripts/observability/ledgers.json}" 2>/dev/null) || refusal_file=""  # swallow-ok: an unreadable registry is named unread below
    case "$refusal_file" in \~/*) refusal_file="${HOME:-}/${refusal_file#\~/}" ;; esac
fi
if [ -z "$refusal_file" ]; then
    unread "guard-refusals"
elif [ -e "$refusal_file" ]; then
    if [ -f "$refusal_file" ] && refusal_rows=$(jq -rR '
        def token: if type != "string" then "non-token" elif . == "" then "-" elif test("\\A[A-Za-z0-9_.,:-]{1,120}\\z") then . else "non-token" end;
        fromjson? | objects | select(.kind == "refusal" and has("guard") and has("rule"))
        | [(.guard | token), (.rule | token), (.instance // "" | token), (.ts | try fromdateiso8601 catch 0), ([.guard, .rule, .instance // ""] | tojson | @base64)] | @tsv' "$refusal_file" 2>/dev/null); then  # swallow-ok: a failed read is named unread
        refusal_classes=$(printf '%s\n' "$refusal_rows" | awk -F'\t' '
            NF == 5 { if (!($5 in last) || $4 + 0 > last[$5]) last[$5] = $4 + 0; shown[$5] = $1 FS $2 FS $3 }
            END { for (k in last) print shown[k] FS last[k] FS k }')
        while IFS=$'\t' read -r rguard rrule rinst rlast rkey; do
            [ -n "$rguard" ] || continue
            rsum=$(printf '%s' "$rkey" | git hash-object --stdin) || rsum=""  # swallow-ok: with no digest the class wakes and is not stamped
            rwoke=""
            [ -z "$rsum" ] || rwoke=$(awk -F'\t' -v k="$rsum" '$1 == k { print $2; exit }' "$refusal_stamps" 2>/dev/null)  # swallow-ok: no stamp file means no class was woken
            case "$rwoke" in ''|*[!0-9]*) ;; *) [ "${rlast%.*}" -ge $(( rwoke + 86400 )) ] || continue ;; esac
            [ -z "$rsum" ] || refusal_woken="$refusal_woken$(printf '%s\t%s' "$rsum" "$now")"$'\n'
            add "DUTY guard-refusal guard=$rguard rule=$rrule instance=$rinst :: a new guard refusal class :: next: find the open ticket that owns this guard and rule, or file one"
        done <<< "$refusal_classes"
    else
        unread "guard-refusals"
    fi
fi

emit_items
[ -z "$ran" ] || printf '%s' "$ran"
if [ -n "$refusal_woken" ]; then
    ( . "$REPO/scripts/lib/prim.sh" && { printf '%s' "$refusal_woken"; cat "$refusal_stamps" 2>/dev/null; } | awk -F'\t' '!seen[$1]++' | atomic_write "$refusal_stamps" ) 2>/dev/null  # swallow-ok: an unwritten stamp repeats the wake, never loses one
fi
exit 0

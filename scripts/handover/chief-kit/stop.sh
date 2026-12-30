#!/usr/bin/env bash
# standalone-cli: chief — when merging must stop
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../../.." && pwd -P)"
SEND="$ROOT/scripts/t3/t3-send.sh"
TAB="$(printf '\t')"
CHILDREN="not in the list: threads started by other threads (sub-chiefs, workers); none of them was told"
. "$ROOT/scripts/lib/prim.sh" || { echo "stop: cannot load scripts/lib/prim.sh; nothing done" >&2; exit 1; }
. "$ROOT/scripts/lib/git-clean.sh" || { echo "stop: cannot load scripts/lib/git-clean.sh; nothing done" >&2; exit 1; }
git_env_scrub

say() { printf '%s\n' "$*"; }
die() { printf 'stop: %s\n' "$2" >&2; exit "$1"; }
usage() {
    cat >&2 <<'EOF'
usage:
  stop.sh merge "<reason>" [--tell <thread>]...         stop merging
  stop.sh pr <n> "<reason>" [--tell <thread>]...        stop one PR
  stop.sh ticket <KEY> "<reason>" [--tell <thread>]...  stop the open PRs whose branch names the ticket
  stop.sh status                                        what is in force, and who has read it
  stop.sh off merge|pr <n>|ticket <KEY> ["<reason>"]    lift a stop this command set

It holds merges made by merge-on-green.sh and the merge runner. It does NOT hold
dependabot-go.sh --sweep, pr-merge.sh or merge-fork-pr.sh, which read no stop file.
Signing, pushing, judges and work in progress go on.
`merge` tells the threads that are running or waiting and the --tell targets, and names the other open
ones; `pr` and `ticket` tell only the --tell targets. Threads started by other threads are not listed.
A thread that waits for an answer to a question or an approval is never written to, named or not: a
message would reach it as the answer.
A thread in the middle of a turn reads the notice when that turn ends; `status` says who has.
An existing stop file is never overwritten, and `off` removes only files this command wrote.
Each stop of a file is an entry of its own: `off` removes yours, and merges stay stopped until the last
entry is lifted. With no entry of your own, a reason lifts them all. A file touched by hand opens only with a reason.
rc 0 done; 1 refused, nothing changed (status: somebody has not read, or a stop is aside or empty); 2 usage;
3 the stop holds or is lifted, T3 cannot be read (status: cannot check reads);
4 it holds or is lifted, somebody not reached.
EOF
    exit 2
}
oneline() { printf '%s' "$1" | tr '\t\r\n' '   '; }

[ -n "${HOME:-}" ] || die 1 "HOME is unset; nothing done"
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
CP="$HOME/.himmel/state/cp"
RECORDS="$HOME/.himmel/state/line/stops"
ME="${T3_THREAD_ID:-}"
case "$ME" in *[!A-Za-z0-9:%_.-]*) ME="" ;; esac
LIMIT="${STOP_LIMIT_SECS:-90}"
case "$LIMIT" in ''|*[!0-9]*) LIMIT=90 ;; esac
LIMIT=$((10#$LIMIT))
[ "$LIMIT" -le 90 ] || LIMIT=90
T0=$SECONDS
remaining() { local r=$((LIMIT - (SECONDS - T0))); [ "$r" -gt 0 ] || r=0; printf '%s' "$r"; }

TMP="$(tmpdir)" || die 1 "mktemp failed"
trap 'rm -rf "$TMP"' EXIT

killtree() {
    local c
    for c in $(pgrep -P "$1"); do killtree "$c"; done
    kill "$1" 2>/dev/null
}

capped() {
    local secs="$1" pid ticks=0
    shift
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((secs * 5)) ]; then killtree "$pid"; break; fi
        sleep 0.2; ticks=$((ticks + 1))
    done
    wait "$pid" 2>/dev/null
}

list_threads() {
    local bin project common secs
    if [ -n "${T3_SEND_BIN:-}" ]; then bin=("$T3_SEND_BIN")
    elif [ -x "${T3_ACP_MCP_NODE:-}" ] && [ -r "${T3_ACP_MCP_ENTRYPOINT:-}" ]; then
        bin=(env ELECTRON_RUN_AS_NODE=1 "$T3_ACP_MCP_NODE" "$T3_ACP_MCP_ENTRYPOINT")
    else bin=("$HOME/.t3/bin/t3"); fi
    common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)" || common=""
    case "$common" in */.git) project="${common%/.git}" ;; *) project="$ROOT" ;; esac
    project="${T3_SEND_PROJECT:-$project}"
    secs="$(remaining)"
    [ "$secs" -le 60 ] || secs=60
    capped "$secs" "${bin[@]}" thread list --json --project "$project" > "$TMP/list.json" 2>/dev/null || return 1
    jq -r '.[] | [.threadId,
        (if .waitingForInput == true then "asked" elif (.status // "") | IN("idle", "completed", "failed", "cancelled", "interrupted") then "idle" else "busy" end),
        (.settled == true | tostring),
        ((.title // "") | gsub("[\t\r\n]"; " ") | gsub("^ +| +$"; ""))] | @tsv' "$TMP/list.json" > "$TMP/threads" 2>/dev/null || return 1
    mark_asked
}

run_db() { printf '%s' "${T3_SEND_DB:-${T3CODE_HOME:-$HOME/.t3}/userdata/statev2.sqlite}"; }

mark_asked() {
    local db
    db="$(run_db)"
    if [ -f "$db" ] && command -v sqlite3 >/dev/null 2>&1 &&
        sqlite3 -readonly -cmd ".timeout 2000" "$db" \
            "SELECT DISTINCT thread_id FROM orchestration_v2_projection_runtime_requests WHERE status = 'pending'" > "$TMP/pending" 2>/dev/null; then
        awk -F '\t' -v OFS='\t' 'FILENAME == ARGV[1] { p[$1] = 1; next } $1 in p { $2 = "asked" } { print }' \
            "$TMP/pending" "$TMP/threads" > "$TMP/marked" && cat "$TMP/marked" > "$TMP/threads"
    else
        say "WARNING: cannot read T3's pending approvals; only the thread list says who waits for an answer"
    fi
}

send_all() {
    local key="$1" n=0 i id state title pids running rc why secs p
    pids=()
    while IFS="$TAB" read -r id state title; do
        n=$((n + 1))
        while :; do
            running=0
            for p in ${pids[@]+"${pids[@]}"}; do kill -0 "$p" 2>/dev/null && running=$((running + 1)); done
            [ "$running" -ge 8 ] && [ "$(remaining)" -gt 0 ] || break
            sleep 0.2
        done
        secs="$(remaining)"
        [ "$secs" -gt 0 ] || continue
        [ "$secs" -le 20 ] || secs=20
        (
            T3_SEND_TIMEOUT="$secs" bash "$SEND" --refuse-settled --idempotency-key "$key" "$id" "$TMP/msg" > "$TMP/out.$n" 2>&1
            echo "$?" > "$TMP/rc.$n"
        ) < /dev/null &
        pids[n]=$!
    done < "$TMP/targets"
    while :; do
        running=0
        for p in ${pids[@]+"${pids[@]}"}; do kill -0 "$p" 2>/dev/null && running=$((running + 1)); done
        [ "$running" -gt 0 ] && [ "$(remaining)" -gt 0 ] || break
        sleep 0.2
    done
    for p in ${pids[@]+"${pids[@]}"}; do kill -0 "$p" 2>/dev/null && killtree "$p"; done
    wait 2>/dev/null
    : > "$TMP/results"
    : > "$TMP/errors"
    i=0
    while IFS="$TAB" read -r id state title; do
        i=$((i + 1))
        rc=""; [ ! -f "$TMP/rc.$i" ] || rc="$(cat "$TMP/rc.$i")"
        why="-"
        case "$rc" in
            0) case "$state" in idle) rc=started ;; *) rc=queued ;; esac ;;
            5) why="maintainer or unknown instance" ;;
            6) why="settled" ;;
            "") why="not sent or unfinished inside ${LIMIT}s; it may still arrive" ;;
            *) why="$(oneline "$(tail -n 1 "$TMP/out.$i")")" ;;
        esac
        case "$rc" in started|queued) ;; *) rc="not reached"
            [ ! -s "$TMP/out.$i" ] || printf '#error\t%s\t%s\n' "$id" "$(oneline "$(cat "$TMP/out.$i")")" >> "$TMP/errors" ;;
        esac
        printf '%s\t%s\t%s\t%s\n' "$id" "${title:-$id}" "$rc" "${why:--}" >> "$TMP/results"
    done < "$TMP/targets"
}

print_results() {
    local id title res why
    while IFS="$TAB" read -r id title res why; do
        case "$res" in
            started) say "started      $title ($id): was idle when listed" ;;
            queued) say "queued       $title ($id): reads it when its turn ends" ;;
            *) say "not reached  $title ($id): $why" ;;
        esac
    done < "$TMP/results"
}

print_open() {
    local tag id why title
    while IFS="$TAB" read -r tag id why title; do
        [ "$tag" != "#open" ] || say "$2not told, $why  $title ($id)"
    done < "$1" # read-sink-ok: every caller passes this script's own temp or record file
}

not_reached() { awk -F '\t' -v why="$1" '$3 == "not reached" && (why == "" || $4 != why) { printf "%s%s", sep, $2; sep = ", " }' "$TMP/results"; }

add_target() {
    local hit id state title
    hit="$(awk -F '\t' -v k="$1" '$1 == k || $4 == k { n++; line = $1 "\t" $2 "\t" $4 } END { if (n == 1) print line }' "$TMP/threads")"
    if [ -n "$hit" ]; then IFS="$TAB" read -r id state title <<< "$hit"
    else id="$1"; state=unknown; title="$1"; fi
    [ -n "$id" ] && [ "$id" != "$ME" ] || return 0
    local into="$TMP/targets"
    [ "$state" != asked ] || into="$TMP/asked"
    awk -F '\t' -v k="$id" '$1 == k { f = 1 } END { exit !f }' "$into" && return 0
    printf '%s\t%s\t%s\n' "$id" "$state" "${title:-$id}" >> "$into"
}

mine() { [ ! -L "$1" ] && [ -f "$1" ] && [ -r "$1" ] && [ "$(sed -n 1p "$1")" = "stop.sh v1" ]; }
entries() {
    awk '{ i = index($0, "="); if (!i) next; k = substr($0, 1, i - 1); v = substr($0, i + 1) }
        k == "setter" { s = v } k == "at" { a = v } k == "scope" { c = v } k == "reason" { r = v }
        k == "id" { n++; id[n] = v; S[n] = s; A[n] = a; C[n] = c; R[n] = r }
        k == "lifted" { gone[v] = 1 }
        END { for (x = 1; x <= n; x++) if (!(id[x] in gone)) printf "%s\t%s\t%s\t%s\t%s\n", id[x], S[x], C[x], A[x], R[x] }' "$1" 2>/dev/null
}
touched() { [ "$2" -nt "$CP/.seen.$1" ]; }
seen() { touch -r "$CP/$1" "$CP/.seen.$1"; }
add_line() {
    local hand=""
    ! touched "$1" "$CP/$1" || hand=1
    printf '%s\n' "$2" >> "$CP/$1" || return 1
    [ -n "$hand" ] || seen "$1"
}

restore() {
    local f name
    for f in "$CP"/.lifting.off.*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        name="${f#"$CP/.lifting."}"
        if [ ! -e "$CP/$name" ] && [ ! -L "$CP/$name" ]; then
            mv "$f" "$CP/$name" || die 1 "PUT BACK BY HAND: mv $f $CP/$name"
            say "put back: $CP/$name, a lift broke off before removing it"
        elif mine "$f" && mine "$CP/$name"; then
            add_line "$name" "$(sed 1d "$f")" || die 1 "cannot put the entries of $f back into $CP/$name"
            rm -f "$f"
            say "put back: the entries of $f into $CP/$name"
        else
            say "WARNING: $f is left aside; $CP/$name, which holds now, is not stop.sh's to add it to"
        fi
    done
}

ticket_files() {
    local f
    for f in "$CP"/off.pr-*; do
        if [ ! -e "$f" ] || ! mine "$f"; then continue; fi
        if [ -z "$(entries "$f")" ]; then grep -qxF "scope=ticket $1" "$f" || continue
        else entries "$f" | awk -F '\t' -v s="ticket $1" '$3 == s { h = 1 } END { exit !h }' || continue; fi
        printf '%s\n' "${f##*/}"
    done
}

lifted_only() {
    local n gone=1
    for n in $2; do
        [ -f "$CP/$n" ] || continue
        entries "$CP/$n" | awk -F '\t' -v i="$1" '$1 == i { f = 1 } END { exit !f }' && return 1
        ! grep -qxF "lifted=$1" "$CP/$n" 2>/dev/null || gone=0
    done
    return "$gone"
}

parse_scope() {
    KIND="${1:-}"; ARG=""; SHIFT=2
    case "$KIND" in
        merge) SHIFT=1 ;;
        pr) ARG="${2:-}"; [[ "$ARG" =~ ^[1-9][0-9]*$ ]] || die 2 "pr needs a PR number" ;;
        ticket) ARG="${2:-}"; [[ "$ARG" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || die 2 "ticket needs a ticket key" ;;
        *) usage ;;
    esac
}

legacy_retry() {
    local old="$1" id="$2" name entry why
    [ "$(head_of "$old" scope)" = "$scope" ] && [ "$(head_of "$old" files)" = "$files" ] &&
        [ "$(head_of "$old" setter)" = "${ME:-unknown}" ] || return 1
    why="$(head_of "$old" untold)"
    if [ -n "$why" ]; then
        [ "$why" = "T3 could not be read${tell[*]+; named with --tell: ${tell[*]}}" ] || return 1
    else
        awk -F '\t' '$1 == "#target" && $2 != "" { has_recipient = 1 }
            $1 ~ /^[^#]/ && NF >= 3 { has_recipient = 1 }
            END { exit !has_recipient }' "$old" || return 1
    fi
    entry="$(printf '%s\t%s\t%s\t%s\t%s' "$id" "${ME:-unknown}" "$scope" "$(head_of "$old" at)" "$reason")"
    for name in $files; do
        mine "$CP/$name" || continue
        entries "$CP/$name" | grep -Fx -- "$entry" > /dev/null && return 0
    done
    return 1
}

create_files() {
    local name block request old pid id
    block="$(printf 'setter=%s\nat=%s\nscope=%s\nreason=%s\nid=%s' "${ME:-unknown}" "$at" "$scope" "$reason" "$stamp")"
    restore
    for name in $files; do
        if mine "$CP/$name"; then
            add_line "$name" "$block" \
                || die 1 "cannot write $CP/$name; it holds merges, but YOUR stop has no entry in it"
            say "stopped: $CP/$name, now held by $(entries "$CP/$name" | grep -c .) stops"
        elif [ -e "$CP/$name" ] || [ -L "$CP/$name" ]; then
            say "already in force, left as it is: $CP/$name; it has no entry for this stop and opens when that file goes"
        elif (set -C; printf 'stop.sh v1\n%s\n' "$block" > "$CP/$name") 2>/dev/null; then
            seen "$name"
            say "stopped: $CP/$name"
        else
            die 1 "cannot create $CP/$name; this merge stop is NOT in force"
        fi
    done
    mkdir -p "$RECORDS" 2>/dev/null || die 4 "the stop holds, but $RECORDS cannot be created; nobody was told"
    request="$(jq -cn --args '$ARGS.positional' -- "$scope" "$files" "$ME" "$reason" ${tell[@]+"${tell[@]}"})" \
        || die 4 "the stop holds, but its request cannot be recorded; nobody was told"
    : > "$TMP/retries" || die 4 "the stop holds, but the retry list cannot be created; nobody was told"
    for old in "$RECORDS"/*.tsv; do
        id="${old##*/}"; id="${id%.tsv}"
        [[ "$id" =~ ^[0-9]{8}T[0-9]{6}Z-[1-9][0-9]*$ ]] || continue
        [ -f "$old" ] && [ ! -L "$old" ] || continue
        grep -qE '^#(sent|retried|lifted)' "$old" && continue
        if grep -q '^#request' "$old"; then
            grep -qxF "#request$TAB$request" "$old" || continue
        else
            legacy_retry "$old" "$id" || continue
        fi
        pid="${id##*-}"
        kill -0 "$pid" 2>/dev/null && continue
        printf '%s\n' "$old" >> "$TMP/retries" || die 4 "the stop holds, but the retry list cannot be written; nobody was told"
    done
    printf '#scope\t%s\n#files\t%s\n#setter\t%s\n#at\t%s\n#marker\t%s\n#request\t%s\n' "$scope" "$files" "${ME:-unknown}" "$at" "$marker" "$request" > "$rec" \
        || die 4 "the stop holds, but $rec cannot be written; nobody was told"
}

finish_retries() {
    local old
    while IFS= read -r old; do
        awk -F '\t' 'FILENAME == ARGV[1] { sent[$1] = 1; next }
            $1 == "#target" && !($2 in sent) { exit 1 }
            $1 !~ /^#/ && !($1 in sent) { exit 1 }' "$TMP/results" "$old" || continue
        printf '#retried\t%s\n' "$stamp" >> "$old" || say "WARNING: could not record retry in $old"
    done < "$TMP/retries"
}

do_set() {
    local reason="" tell scope stamp at rec marker name files="" prs n rc=0
    parse_scope "$@"
    shift "$SHIFT"
    tell=()
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --tell) [ -n "${2:-}" ] || die 2 "--tell needs a thread"; tell+=("$2"); shift 2 ;;
            *) [ -z "$reason" ] || usage; reason="$(oneline "$1")"; shift ;;
        esac
    done
    [ -n "${reason// /}" ] || die 2 "a stop needs a reason"
    case "$KIND" in
        merge) files="off.merge"; scope="merge" ;;
        pr) files="off.pr-$ARG"; scope="pr $ARG" ;;
        ticket)
            scope="ticket $ARG"
            if ! prs="$(cd "$ROOT" && capped 30 "${GH:-gh}" pr list --state open --limit 1000 --json number,headRefName)" ||
                ! prs="$(printf '%s' "$prs" | jq -r --arg k "$ARG" 'if length >= 1000 then error("cut off") else
                    .[] | select(.headRefName | test("(^|[^A-Za-z0-9])" + $k + "([^A-Za-z0-9]|$)"; "i")) | .number end' 2>/dev/null)"; then
                die 1 "cannot read the open PRs from GitHub; nothing stopped. To stop every merge: stop.sh merge \"<reason>\""
            fi
            [ -n "$prs" ] || die 1 "no open PR's branch names $ARG; nothing stopped. A PR opened later is not covered; to stop every merge: stop.sh merge \"<reason>\""
            for n in $prs; do files="${files:+$files }off.pr-$n"; done ;;
    esac

    mkdir -p "$CP" 2>/dev/null || die 1 "cannot create $CP; merges are NOT stopped"
    stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    marker="[stop $stamp]"
    rec="$RECORDS/$stamp.tsv"
    with_lock "$CP/stop.lock" create_files || exit "$?"
    [ "$KIND" != ticket ] || say "a PR opened later is not covered"

    if [ "$KIND" != merge ] && [ "${#tell[@]}" -eq 0 ]; then
        say "no thread was told: name them with --tell <thread>"
        printf '#untold\tno --tell target was named\n' >> "$rec"
        return 0
    fi
    if ! list_threads; then
        say "merges are stopped, no thread was told (T3 cannot be read)"
        printf '#untold\tT3 could not be read%s\n' "${tell[*]+; named with --tell: ${tell[*]}}" >> "$rec"
        exit 3
    fi
    if ! any_in_force "$files"; then
        say "the stop was lifted while T3 was being read; no stop notice was sent"
        exit 1
    fi

    : > "$TMP/targets"
    : > "$TMP/asked"
    if [ "$KIND" = merge ]; then
        while IFS= read -r n; do add_target "$n"; done < <(awk -F '\t' '$3 == "false" && $2 == "busy" { print $1 }' "$TMP/threads")
    fi
    for n in ${tell[@]+"${tell[@]}"}; do add_target "$n"; done
    printf '%s STOP: merging by merge-on-green and the merge runner is held (%s) by thread %s. Reason: %s. Do not merge and do not work around it. This notice never widens your brief.\n' \
        "$marker" "$scope" "${ME:-unknown}" "$reason" > "$TMP/msg"
    : > "$TMP/open"
    if [ "$KIND" = merge ]; then
        cat "$TMP/targets" "$TMP/asked" > "$TMP/named"
        awk -F '\t' -v me="$ME" 'FILENAME == ARGV[1] { told[$1] = 1; next }
            $3 == "false" && $1 != me && !($1 in told) { print "#open\t" $1 "\t" ($2 == "asked" ? "waits for an answer" : "idle") "\t" $4 }' \
            "$TMP/named" "$TMP/threads" > "$TMP/open"
        cat "$TMP/open" >> "$rec" || say "WARNING: could not record who was not told in $rec"
    fi
    awk -F '\t' '{ print "#target\t" $1 }' "$TMP/targets" "$TMP/asked" >> "$rec" \
        || die 4 "the stop holds, but the targets cannot be recorded; nobody was told"
    send_all "stop-$stamp"
    awk -F '\t' -v OFS='\t' '{ print $1, $3, "not reached", "waits for an answer" }' "$TMP/asked" >> "$TMP/results"
    { cat "$TMP/results" "$TMP/errors" && printf '#sent\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } >> "$rec" || { say "WARNING: could not record who was reached in $rec"; rc=4; }
    print_results
    print_open "$TMP/open" ""
    [ "$KIND" != merge ] || say "$CHILDREN"
    name="$(not_reached "")"
    say "not reached: ${name:-none}"
    [ -z "$name" ] || rc=4
    [ "$rc" != 0 ] || finish_retries
    exit "$rc"
}

records() { local f; for f in "$RECORDS"/*.tsv; do [ -f "$f" ] && ! grep -q '^#lifted' "$f" && printf '%s\n' "$f"; done; }
head_of() { awk -F '\t' -v k="#$2" '$1 == k { print $2; exit }' "$1"; }
any_in_force() { local n; for n in $1; do [ -e "$CP/$n" ] || [ -L "$CP/$n" ] && return 0; done; return 1; }

any_mine() { local n; for n in $1; do mine "$CP/$n" && return 0; done; return 1; }

has_read() {
    local db id n
    db="$(run_db)"
    [ -f "$db" ] && command -v sqlite3 >/dev/null 2>&1 || return 2
    id="$(printf '%s' "$1" | sed "s/'/''/g")"
    n="$(sqlite3 -readonly -cmd ".timeout 2000" "$db" \
        "SELECT COUNT(*) FROM orchestration_v2_projection_messages m
         JOIN orchestration_v2_projection_runs r ON r.run_id = m.run_id AND r.thread_id = m.thread_id
         WHERE m.thread_id = '$id' AND m.role = 'user'
           AND instr(json_extract(m.payload_json, '\$.text'), '$2') > 0
           AND json_extract(r.payload_json, '\$.startedAt') IS NOT NULL" 2>/dev/null)" || return 2
    [ "$n" != 0 ]
}

do_status() {
    local f held=0 rec marker id title res why by at unread="" blind=0 n=0 odd=0 open retried
    for f in "$CP"/.lifting.off.*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        odd=1
        if [ -e "$CP/${f##*/.lifting.}" ]; then
            say "left aside, its entries are not listed below: $f"
        else
            say "NOT in force: ${f##*/.lifting.}, moved aside by a lift that is running or broke off ($f); the next stop or off puts it back"
        fi
    done
    for f in "$CP"/off.*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        held=1
        if mine "$f"; then
            open=0
            while IFS="$TAB" read -r id by res at why; do
                open=1
                say "in force: ${f##*/}, set by $by at $at: $why"
                [ -f "$RECORDS/$id.tsv" ] && continue
                say "  nobody was told: this stop has no record"
                n=$((n + 1))
                unread="${unread:+$unread, }nobody was told"
            done < <(entries "$f")
            [ "$open" = 1 ] || { odd=1; say "in force: ${f##*/}, no open entry (a lift broke off, or a hand changed it); off with a reason opens it"; }
        else say "in force: ${f##*/}, not written by stop.sh (setter unknown)"; fi
    done
    if [ "$held" = 0 ]; then
        [ "$odd" = 1 ] || say "no stop is in force"
        return "$odd"
    fi
    while IFS= read -r rec <&3; do
        any_in_force "$(head_of "$rec" files)" || continue
        id="${rec##*/}"
        ! lifted_only "${id%.tsv}" "$(head_of "$rec" files)" || continue
        marker="$(head_of "$rec" marker)"
        say "stop of $(head_of "$rec" at) ($(head_of "$rec" scope)):"
        why="$(head_of "$rec" untold)"
        retried="$(head_of "$rec" retried)"
        if [ -n "$retried" ]; then
            say "  retried: $retried${why:+ (nobody was told: $why)}"
            continue
        fi
        if [ -n "$why" ]; then
            say "  nobody was told: $why"
            [ "$why" != "no --tell target was named" ] || continue
            n=$((n + 1))
            unread="${unread:+$unread, }nobody was told"
        elif [ -z "$(head_of "$rec" sent)" ]; then
            say "  the notices are still being sent, or that run broke off"
            n=$((n + 1))
            unread="${unread:+$unread, }notices not sent"
        fi
        while IFS="$TAB" read -r id title res why; do
            case "$id" in '#'*) continue ;; esac
            n=$((n + 1))
            has_read "$id" "$marker"
            case "$?" in
                0) say "  read         $title ($id)"; continue ;;
                2) blind=1 ;;
            esac
            case "$res" in
                queued) say "  queued       $title ($id): not read yet" ;;
                started) say "  sent         $title ($id): not read yet" ;;
                *) say "  not reached  $title ($id): $why" ;;
            esac
            unread="${unread:+$unread, }$title"
        done < "$rec"
        print_open "$rec" "  "
        case " $(head_of "$rec" files) " in *" off.merge "*) say "  $CHILDREN" ;; esac
    done 3< <(records)
    [ "$n" -gt 0 ] || say "no record of a thread told about a stop in force"
    if [ "$blind" = 1 ]; then say "cannot read T3's run record; nobody unread above is counted as stopped"; return 3; fi
    say "not read: ${unread:-none}"
    [ -z "$unread" ] && [ "$odd" = 0 ]
}

lift_files() {
    local reason="$1" files="$2" name id by scope at why list cand take left removed="" hit="" lifted="" want aside
    restore
    [ "$KIND" != ticket ] || files="$(ticket_files "$ARG")"
    case "$KIND" in merge) want=merge ;; *) want="$KIND $ARG" ;; esac
    for name in $files; do
        [ -e "$CP/$name" ] || [ -L "$CP/$name" ] || continue
        if ! mine "$CP/$name"; then
            say "left in place: $CP/$name was not written by stop.sh; its owner removes it"
            continue
        fi
        [ ! -e "$CP/.lifting.$name" ] || die 1 "$CP/.lifting.$name is in the way; nothing lifted"
        list="$(entries "$CP/$name")"
        while IFS="$TAB" read -r id by scope at why; do
            [ -z "$id" ] || say "$name was set by $by at $at: $why"
        done <<< "$list"
        cand="$(awk -F '\t' -v k="$KIND" -v w="$want" '$1 != "" && (k != "ticket" || $3 == w)' <<< "$list")"
        take="$(awk -F '\t' -v me="$ME" -v w="$want" 'me != "" && $2 == me && $3 == w' <<< "$cand")"
        if [ -z "$take" ]; then
            [ -n "${reason// /}" ] || die 1 "that stop is not yours to lift without a reason; nothing lifted: stop.sh off $KIND${ARG:+ $ARG} \"<reason>\""
            take="$cand"
        fi
        left="$(awk -F '\t' 'FILENAME == ARGV[1] { t[$1]; next } $1 != "" && !($1 in t)' <(printf '%s\n' "$take") <(printf '%s\n' "$list"))"
        if [ -z "$left" ] && [ -z "${reason// /}" ] && touched "$name" "$CP/$name"; then
            die 1 "$name was touched by hand; nothing lifted: stop.sh off $KIND${ARG:+ $ARG} \"<reason>\""
        fi
        awk -F '\t' '$1 != "" { print $1 }' <<< "$take" > "$TMP/take.$name"
        hit="${hit:+$hit }$name"
    done
    [ -n "$hit" ] || die 1 "nothing lifted: no stop written by stop.sh for $KIND${ARG:+ $ARG}"
    for name in $hit; do
        while read -r id; do
            add_line "$name" "lifted=$id" || die 1 "cannot write $CP/$name; it is still in force"
        done < "$TMP/take.$name"
        left="$(entries "$CP/$name")"
        if [ -n "$left" ]; then
            lifted=1
            while IFS="$TAB" read -r id by scope at why; do
                say "your lift of $name is done, merges are still stopped by $by ($scope): $why"
            done <<< "$left"
            continue
        fi
        aside="$CP/.lifting.$name"
        mv -f "$CP/$name" "$aside" || die 1 "cannot remove $CP/$name; it is still in force"
        if ! mine "$aside" || { [ -z "${reason// /}" ] && touched "$name" "$aside"; }; then
            [ -e "$CP/$name" ] || [ -L "$CP/$name" ] || mv "$aside" "$CP/$name" || die 1 "PUT BACK BY HAND: mv $aside $CP/$name"
            say "left in place: $CP/$name was replaced by hand meanwhile; its owner removes it"
            continue
        fi
        rm -f "$aside" "$CP/.seen.$name"
        say "lifted: $CP/$name"
        removed="${removed:+$removed }$name"
    done
    [ -n "$removed$lifted" ] || die 1 "nothing lifted"
    printf '%s' "$removed" > "$TMP/removed"
}

do_off() {
    local reason name files="" removed others="" stamp rec rfiles n id state title chiefs
    parse_scope "$@"
    shift "$SHIFT"
    [ "$#" -le 1 ] || usage
    reason="$(oneline "${1:-}")"
    case "$KIND" in
        merge) files="off.merge" ;;
        pr) files="off.pr-$ARG" ;;
    esac
    [ -d "$CP" ] || die 1 "nothing lifted: no stop written by stop.sh for $KIND${ARG:+ $ARG}"
    with_lock "$CP/stop.lock" lift_files "$reason" "$files" || exit "$?"
    removed="$(cat "$TMP/removed")"
    for name in "$CP"/off.*; do
        [ -e "$name" ] || [ -L "$name" ] || continue
        others="${others:+$others }${name##*/}"
    done
    [ -z "$others" ] || say "still in force: $others"
    [ -n "$removed" ] || return 0

    : > "$TMP/recorded"
    while IFS= read -r rec <&3; do
        rfiles="$(head_of "$rec" files)"
        for name in $removed; do
            case " $rfiles " in *" $name "*) ;; *) continue ;; esac
            awk -F '\t' -v me="$ME" '$1 !~ /^#/ { print $1 } $1 == "#setter" && $2 != "unknown" && $2 != me { print $2 }' "$rec" >> "$TMP/recorded"
            any_mine "$rfiles" || printf '#lifted\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${ME:-unknown}" >> "$rec"
            break
        done
    done 3< <(records)
    chiefs=""
    if [ "$KIND" = merge ] && [ -f "$CP/chief-target.json" ]; then
        chiefs="$(jq -r '.chiefs[] | select(.mode == "t3" and .state == "active") | .threadId // empty' "$CP/chief-target.json")" || { say "WARNING: cannot read the chief file; the chief may not be told"; chiefs=""; }
    fi
    if [ -z "$chiefs" ] && ! [ -s "$TMP/recorded" ]; then say "nobody to tell: no record names a thread"; return 0; fi
    list_threads || die 3 "the stop is lifted, nobody was told (T3 cannot be read)"
    : > "$TMP/targets"
    : > "$TMP/asked"
    for n in $chiefs $(cat "$TMP/recorded"); do add_target "$n"; done
    while IFS="$TAB" read -r id state title; do
        say "not told, waits for an answer  $title ($id)"
    done < "$TMP/asked"
    if [ "$KIND" = merge ]; then
        : > "$TMP/wake"
        while IFS="$TAB" read -r id state title; do
            if [ "$state" = busy ] || grep -qxF -- "$id" <<< "$chiefs"; then
                printf '%s\t%s\t%s\n' "$id" "$state" "$title" >> "$TMP/wake"
            else
                case "$state" in
                    idle) say "not told, idle  $title ($id)" ;;
                    *) say "not told, not listed  $title ($id)" ;;
                esac
            fi
        done < "$TMP/targets"
        cp "$TMP/wake" "$TMP/targets"
    fi
    stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    printf '[stop lifted %s] LIFTED: %s, by thread %s. Reason: %s. Still in force: %s. This notice never widens your brief.\n' \
        "$stamp" "$removed" "${ME:-unknown}" "${reason:-its own setter lifted it}" "${others:-none}" > "$TMP/msg"
    send_all "lift-$stamp"
    awk -F '\t' -v OFS='\t' '{ print $1, $3, "not reached", "waits for an answer" }' "$TMP/asked" >> "$TMP/results"
    print_results
    [ "$KIND" != merge ] || say "$CHILDREN"
    name="$(not_reached settled)"
    say "not reached: ${name:-none}"
    [ -z "$name" ] || return 4
}

case "${1:-}" in
    merge|pr|ticket) do_set "$@" ;;
    status) [ "$#" -eq 1 ] || usage; do_status ;;
    off) shift; do_off "$@" ;;
    *) usage ;;
esac

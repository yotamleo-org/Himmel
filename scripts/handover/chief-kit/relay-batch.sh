#!/usr/bin/env bash
# relay-batch.sh — The outgoing chief's succession relay to every
# inherited worker in ONE command instead of one hand-written message per worker.
#
#   relay-batch.sh <chief doc> --successor <session> [--claudex <label>[,<label>...]]
#                  [--fresh <label>]...
#
# Reads the chief doc's `## Live state` `workers:` entries (`<label>:<nonce>:<lock>:<pid>`)
# and its fleet manifest plus the rows `chief.sh next` moved out of it (<chief doc stem>.fleet.moved.json)
# (label -> worker doc -> worker name). Per worker it builds
# ONE relay message — "your chief is now <successor>; token `<nonce>`; quote back
# to <successor>" — which is exactly the S1 relay of docs/handover/worker-preface.md
# ("Chief succession"): sent by the outgoing chief, naming its successor and
# quoting the worker's CURRENT token: the token record's (`worker-token.sh current
# <worker doc>`), or the span nonce when the record has none (exit 1) or was not
# consulted (exit 3) and the nonce is usable. Where a token must be quoted and none
# is usable: `UNRESOLVED <label> (no usable token)`; any other record exit:
# `UNRESOLVED <label> (token record unreadable: rc=<exit> <worker-token's last line>)`, or
# `rc=- cannot write <file>` when worker-token's stderr cannot be captured, so it never ran.
# Both send nothing. A worker left to a hand relay (no live session, or not in Live state)
# has its line end `, quoting `<token>`` when the record (or a usable span) gives one.
#   claudex workers (--claudex): delivered now through inbox-send.sh --token, the
#     chief's existing authorised channel (it refuses outside a chief).
#   native workers, when the chief has a bus identity (HIMMEL_BUS_NAME): the relay IS
#     a token-free himmel-bus record. The bus proves the sender, so a trusted record
#     from the worker's named chief is an S1 relay with no token; the worker quotes back
#     in a Results bullet, so the chief sends nothing per worker (`BUS-RELAY <label> ok`).
#     A record that fails (`BUS-RELAY-FAIL <label> (<reason>)`, never an error) falls
#     back to the printed SendMessage below, after every bus send. A manifest worker the
#     Live state does not list needs no token this way, so it is bus-relayed too.
#   native workers with no bus identity, or a failed record: the SendMessage payload is
#     PRINTED, one `SENDMESSAGE to=<worker> :: <text>` line per worker, for the
#     chief to send. A SendMessage cannot be issued from a script; the chief's
#     `from` is what authenticates it.
#   claudex workers also get a token-free bus record naming the successor, sent right after
#     their inbox relay lands: their `bus adopt` needs it while the outgoing chief is still
#     live (a fast worker adopts on its first tool round); a hand relay leaves none.
# --fresh <label> (repeatable): the successor issues that worker a fresh token. At the send,
#   and only for a resolved worker, `worker-token.sh rotate <doc> --to <successor>` makes
#   it; a refused rotation prints `FRESH-REFUSED <label> (<reason>)` and the worker is
#   relayed as with no --fresh. It is quoted next to the current one in the native
#   SENDMESSAGE line and the claudex inbox relay; a bus record is token-free, so a native
#   worker owed one is sent the SENDMESSAGE instead of a bus record. A label no relayed
#   worker carries prints `FRESH-UNUSED <label>`. Without --fresh a relay keeps the
#   worker's token (valid and complete).
#   A rotation already pending to this successor is offered again the same way, with or
#   without the flag, for a worker in Live state or only in the manifest.
# A worker whose brief's RETASK token is none of the record's minted tokens, with the record
#   still at generation 1, holds a token the record cannot produce (a relaunch rewrote its brief).
#   The relay then quotes that held token as current, offers a fresh one as with --fresh, and is
#   sent by SendMessage or inbox, never as a token-free bus record: the quote-back confirms the
#   fresh generation, so the record names what the worker holds. A hand relay still quotes the record's.
# What it never does: mint a token by hand, adopt one, write a worker's Live state entry,
# or send LIVE.
# A worker with no manifest row has no doc to resolve: it is listed as
# `SKIPPED <label> (no manifest row)` for a hand relay. A worker whose session is not
# exactly one live `claude -n <name>` process (candidates: its full doc stem, then
# worker_identity's names) is `UNRESOLVED <label> (candidates: ...)`: nothing is sent
# and SENT / SENDMESSAGE are never printed without a resolved session.
#
# A WRAPPED worker (queue lock free and its newest marker bullet WRAPPED) is finished: it is
# neither relayed nor counted, whether or not the Live state still lists it. The run ends
# with `RELAYED <n> of <m>`: n workers delivered, m the manifest's non-lockless, non-wrapped
# workers (the live fleet), so a tick can flag drift. When scripts/t3/waiting-threads.sh --doc <chief doc> lists
# idle T3 work threads that name a ticket and that no manifest watches, the last line ends
# ` t3-waiting=<TICKET>@<threadId>[,<TICKET>@<threadId>...]`: a snapshot at the hand-over with no idle floor, and
# n and m never count threads. A failed or timed-out read prints `T3-WAITING-UNREAD rc=<n>` before the last line.
#
# Seams (tests): INBOX_SEND replaces inbox-send.sh; RELAY_BATCH_CENSUS is a script
# printing claude_sessions-format census lines; RELAY_BATCH_BUS replaces the bus CLI;
# RELAY_BATCH_BUS_TIMEOUT is the one deadline for all bus sends (seconds, default 15).
# The waiting-threads read: RELAY_BATCH_T3_WAITING replaces the helper, RELAY_BATCH_T3_TIMEOUT bounds it (default 15 s)
# and RELAY_BATCH_T3_BUDGET (default 55) minus the seconds already spent caps that bound; under 2 s it is skipped as rc 124.
# The context read uses RELAY_BATCH_T3_CTX and RELAY_BATCH_T3_CTX_TIMEOUT (default 5 s) within that same budget,
# reserving its 2 s termination grace. It reports T3-CTX-SKIPPED rc=124 if there is no time left to probe.
# Exit: 0 ok (skips are not errors); 1 a claudex delivery failed; 2 usage.
# PLATFORM GUARD: Linux-only kit, bash 3.2-safe; needs jq.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() { echo "usage: relay-batch.sh <chief doc> --successor <session> [--claudex <label>[,<label>...]] [--fresh <label>]..." >&2; exit 2; }
[ "$#" -ge 3 ] || usage
doc="$1"; shift
successor=""; claudex=""; fresh=""; fresh_used=","
while [ "$#" -gt 0 ]; do
    case "$1" in
        --successor) [ "$#" -ge 2 ] || usage; successor="$2"; shift 2 ;;
        --claudex) [ "$#" -ge 2 ] || usage; claudex=",$2,"; shift 2 ;;
        --fresh) [ "$#" -ge 2 ] || usage
            case "$2" in
                *=*) echo "relay-batch: the --fresh <label>=<token> form is gone: pass --fresh <label>; the token comes from worker-token.sh rotate" >&2; exit 2 ;;
                ''|*[!A-Za-z0-9_.-]*) usage ;;
            esac
            case $'\n'"$fresh" in *$'\n'"$2"$'\n'*) usage ;; esac
            fresh="${fresh}$2"$'\n'; shift 2 ;;
        *) usage ;;
    esac
done
if [ -z "$successor" ] || [ ! -f "$doc" ]; then usage; fi
# A chief's session is its doc stem, so a successor given as its doc path is named by that.
case "$successor" in */*|*.md) successor="$(basename "$successor" .md)" ;; esac
sender="$(basename "$doc" .md)"
# This run IS the relay, whoever started it: disarm the chief's relay-on-live marker for this
# successor so the waiter never runs the batch a second time (a retry would resend).
rol="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${sender}.md.relay-on-live"
[ "$(sed -n 1p "$rol" 2>/dev/null)" = "$successor" ] && rm -f "$rol"  # swallow-ok: no marker, nothing to disarm
send="${INBOX_SEND:-$HERE/inbox-send.sh}"
# shellcheck source=go-deliver.sh
. "$HERE/go-deliver.sh" || { echo "relay-batch: cannot load go-deliver.sh" >&2; exit 1; }
# the manifest worker array is `workers`; a manifest not yet rewritten holds the pre-rename `legs`, read only while legacy names are on
# shellcheck source=../../lib/legacy-names.sh
. "$HERE/../../lib/legacy-names.sh"
if legacy_names_on; then JQ_W='def W: (.workers // .legs);'; else JQ_W='def W: .workers;'; fi
# shellcheck source=../../lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh"
# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh"
# shellcheck source=../../lib/worker-successor.sh
. "$HERE/../../lib/worker-successor.sh"
# Finished and explicitly replaced workers receive no further succession relays.
wrapped() {
    # replaced needs the doc's queue lock free: a held lock is a live session, never a replaced one
    [ -n "$(worker_named_successor "$1")" ] && bash "$HERE/../queue-lock.sh" status "$1" >/dev/null 2>&1 && return 0
    bash "$HERE/../queue-lock.sh" status "$1" >/dev/null 2>&1 && [ "$(worker_tail_status "$1")" = WRAPPED ]
}
manifest="${doc%.md}.fleet.json"
moved="${manifest%.json}.moved.json"
rb_dir="$(tmpdir)" || { echo "relay-batch: mktemp failed, nothing sent" >&2; exit 1; }
trap 'rm -rf "$rb_dir"' EXIT
if [ -f "$moved" ]; then
    own="$manifest"; [ -f "$own" ] || own="$moved"
    if jq --slurpfile m "$moved" "$JQ_W"'(W // []) as $o | .workers = $o + [$m[0].workers[] | select(.doc as $x | any($o[]; .doc == $x) | not)] | del(.legs)' "$own" > "$rb_dir/fleet.json"; then
        manifest="$rb_dir/fleet.json"
    else
        echo "relay-batch: cannot merge $moved into $own, nothing sent" >&2; exit 1
    fi
fi
bus="${RELAY_BATCH_BUS:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}"
fresh_wanted() {
    case $'\n'"$fresh" in *$'\n'"$1"$'\n'*) fresh_used="${fresh_used}$1,"; return 0 ;; esac
    return 1
}
wtoken="$HERE/worker-token.sh"
wt_why=""
wt_err() {
    local e
    e="$(tail -n 1 "$rb_dir/err" 2>/dev/null)" || e=""  # swallow-ok: no stderr falls back to the stdout line
    [ -n "$e" ] || e="$(printf '%s\n' "$1" | tail -n 1)"
    printf '%s' "$e"
}
wt_ready() { : 2>/dev/null > "$rb_dir/err"; }
record_token() {
    local t trc=0 e
    wt_ready || { qtok=""; wt_why="rc=- cannot write $rb_dir/err"; return 1; }
    t="$(bash "$wtoken" current "$1" 2>"$rb_dir/err")" || trc=$?  # swallow-ok: every exit is handled below
    case "$trc" in
        0) qtok="$t" ;;
        1|3) qtok=""; if gd_token_usable "$2"; then qtok="$2"; fi ;;
        *) qtok=""; e="$(wt_err "$t")"; wt_why="rc=$trc${e:+ $e}"; return 1 ;;
    esac
}
record_pending() {
    local out trc=0 e
    wt_ready || { wt_why="rc=- cannot write $rb_dir/err"; return 2; }
    out="$(bash "$wtoken" gen "$1" 2>"$rb_dir/err")" || trc=$?  # swallow-ok: every exit is handled below
    case "$trc" in
        0) case "$out" in *" pending="[0-9]*":$successor state=ok") return 0 ;; esac; return 1 ;;
        1|3) return 1 ;;
        *) e="$(wt_err "$out")"; wt_why="rc=$trc${e:+ $e}"; return 2 ;;
    esac
}
held_unknown() {
    local b g t
    b="$(gd_brief_token "$1")"; gd_token_usable "$b" || return 1
    wt_ready || return 1
    g="$(bash "$wtoken" gen "$1" 2>"$rb_dir/err")" || return 1  # swallow-ok: any failure reads as a known token
    case "$g" in "current=1 pending="*" state=ok") ;; *) return 1 ;; esac
    t="$(bash "$wtoken" tokens "$1" 2>"$rb_dir/err")" || return 1  # swallow-ok: any failure reads as a known token
    case $'\n'"$t"$'\n' in *" $b"$'\n'*) return 1 ;; esac
    held="$b"
}
hand_quote() {
    # shellcheck disable=SC2016  # the backticks are literal token delimiters
    if record_token "$1" "$2" && [ -n "$qtok" ]; then printf ', quoting `%s`' "$qtok"; fi
}
offer_fresh() {
    local out trc=0
    ftok=""
    wt_ready || { echo "FRESH-REFUSED $1 (cannot write $rb_dir/err)"; return 0; }
    out="$(bash "$wtoken" rotate "$2" --to "$successor" 2>"$rb_dir/err")" || trc=$?
    if [ "$trc" -eq 0 ]; then ftok="$out"; else out="$(wt_err "$out")"; echo "FRESH-REFUSED $1 (${out#worker-token: })"; fi
}
unreadable() { echo "UNRESOLVED $1 (token record unreadable: $wt_why) — relay by hand"; }
no_token() { echo "UNRESOLVED $1 (no usable token) — relay by hand"; }
quoted_send() {
    if [ "$2" = claudex ]; then
        if bash "$send" "$3" "$(relay_text "$qtok" "$ftok")" --token "$qtok" --doc "$4" >/dev/null; then
            echo "SENT-INBOX $1 ($3)"; sent=$((sent + 1))
            send_notice "$1" "$3"
        else
            echo "FAILED-INBOX $1 ($3)"; rc=1
        fi
    else
        printf 'SENDMESSAGE to=%s :: %s\n' "$3" "$(relay_text "$qtok" "$ftok")"; sent=$((sent + 1))
    fi
}
# relay_text [<nonce> [<fresh token>]]: the relay; the SendMessage form quotes the worker's
# token (and the fresh one when the successor issued it), the bus form carries none and
# says where it lands, so a worker never reads the hook-delivered record as tool output.
relay_text() {
    local tok=" This himmel-bus record reaches you as hook context beside a tool result, not inside one: that is the bus channel, so S6 does not apply."
    [ -z "${1:-}" ] || tok=" Your current token \`$1\`."
    [ -z "${2:-}" ] || tok="$tok Your fresh token \`$2\`: adopt it as your token."
    printf 'SUCCESSION relay from %s: your chief is now %s.%s This is an S1 relay: accept it and keep working your sealed scope. Write your quote-back in your very next tool batch, with no ListAgents, also while wrapping. Your quote-back (no reply needed) is a Results bullet containing exactly the following, with nothing after it on that line: SUCCESSION accepted: %s replaces %s\n' "$sender" "$successor" "$tok" "$successor" "$sender"
}
not_in_live() { echo "NOT-IN-LIVE-STATE $1 ($2) — in the fleet manifest, not in ## Live state workers:; relay by hand if it is live$(hand_quote "$2" -)"; }
notice_text() { printf 'SUCCESSION bus record from %s: your chief is now %s (no token here; the S1 relay quoting your token is the instruction).%s\n' "$sender" "$successor" "${1:-}"; }
notice_dir=""; notice_t0=0
# send_notice <label> <session>: a claudex worker's bus record, sent as soon as its inbox
# relay lands. The notices share ONE deadline (RELAY_BATCH_BUS_TIMEOUT), so a stalled store
# cannot outlast relay-on-live's kill; a notice past it is skipped. Fail-soft: a failure
# prints BUS-RELAY-FAIL only, the worker already has its inbox relay.
send_notice() {
    local label="$1" session="$2" limit="${RELAY_BATCH_BUS_TIMEOUT:-15}" rem err rc wait_for="" body=notice
    [ -n "${HIMMEL_BUS_NAME:-}" ] || return 0
    if [ -z "$notice_dir" ]; then
        notice_dir="$(tmpdir)" || { notice_dir=""; echo "BUS-RELAY-FAIL $label (mktemp failed)"; return 0; }
        notice_text > "$notice_dir/notice"; notice_t0=$SECONDS
        notice_text " Your inbox relay also carries a fresh token: read it before you write your quote-back." > "$notice_dir/notice-fresh"
    fi
    [ -z "${ftok:-}" ] || body=notice-fresh
    rem=$((10#$limit - (SECONDS - notice_t0)))
    [ "$rem" -ge 1 ] || { echo "BUS-RELAY-FAIL $label (bus deadline spent)"; return 0; }
    command -v timeout >/dev/null 2>&1 && wait_for="timeout $rem"
    if err="$($wait_for "$bus" send "$session" "$notice_dir/$body" 2>&1 >/dev/null)"; then
        echo "BUS-RELAY $label ok"
    else
        rc=$?
        [ "$rc" -eq 124 ] && [ -n "$wait_for" ] && err="timed out after ${rem}s"
        echo "BUS-RELAY-FAIL $label (${err%%$'\n'*})"
    fi
}
# relay_bus: sends each queued `<kind> <label> <session> <nonce> <worker doc>` line's bus
# record: kind relay (a Live-state native worker) and offlive (a native worker missing from
# Live state) get the relay itself. The sends run together under one deadline, so
# a stalled store cannot outlast relay-on-live's kill. Fail-soft: a failed relay record
# prints the SendMessage fallback; a failed offlive record is left for a hand relay.
relay_bus() {
    local dir="" kind label session nonce ldoc res i=0 n=0 wait_for="" limit="${RELAY_BATCH_BUS_TIMEOUT:-15}"
    [ -n "$bus_queue" ] || return 0
    command -v timeout >/dev/null 2>&1 && wait_for="timeout $limit"
    if dir="$(tmpdir)"; then
        relay_text "" > "$dir/relay"; cp "$dir/relay" "$dir/offlive"
        while read -r kind label session nonce ldoc; do
            [ -n "$label" ] || continue
            i=$((i + 1))
            (
                if err="$($wait_for "$bus" send "$session" "$dir/$kind" 2>&1 >/dev/null)"; then
                    echo "BUS-RELAY $label ok"
                else
                    [ "$?" -eq 124 ] && [ -n "$wait_for" ] && err="timed out after ${limit}s"
                    echo "BUS-RELAY-FAIL $label (${err%%$'\n'*})"
                fi
            ) > "$dir/$i" &
        done <<EOB
$bus_queue
EOB
        wait
    else
        dir=""; echo "BUS-RELAY-FAIL all (mktemp failed)"
    fi
    while read -r kind label session nonce ldoc; do
        [ -n "$label" ] || continue
        n=$((n + 1)); res=""
        [ -z "$dir" ] || res="$(cat "$dir/$n")"
        [ -z "$res" ] || echo "$res"
        case "$res:$kind" in
            "BUS-RELAY $label ok:relay" | "BUS-RELAY $label ok:offlive") sent=$((sent + 1)) ;;
            *:relay)
                if [ "$nonce" = - ]; then no_token "$label"
                else printf 'SENDMESSAGE to=%s :: %s\n' "$session" "$(relay_text "$nonce")"; sent=$((sent + 1)); fi ;;
            *:offlive) not_in_live "$label" "$ldoc" ;;
        esac
    done <<EOB
$bus_queue
EOB
    [ -z "$dir" ] || rm -rf "$dir"
}
resolve_session() {
    gd_session "$1" "$census_lines"
    lsession="$GD_SESSION"; hits="$GD_HITS"; cands="$GD_CANDS"
}
bus_queue=""
# The live process census (pid<TAB>name<TAB>model<TAB>autocompact), taken once.
if [ -n "${RELAY_BATCH_CENSUS:-}" ]; then
    census_lines="$(bash "$RELAY_BATCH_CENSUS")" || { echo "relay-batch: census failed" >&2; exit 1; }
else
    # shellcheck source=../../lanes/lib/claude-sessions.sh
    . "$HERE/../../lanes/lib/claude-sessions.sh"
    census_lines="$(claude_sessions)"; crc=$?
    [ "$crc" -le 1 ] || { echo "relay-batch: process census failed (rc=$crc)" >&2; exit 1; }
fi

# The worker block of ## Live state: the `workers:` line plus the lines wrapped under it. The
# pre-rename `legs:` line is read only while legacy names are on; `workers:` wins when both exist.
live_key=workers
if ! awk '$0 == "## Live state" { s = 1; next } s && /^## / { exit } s && /^workers:/ { f = 1 } END { exit !f }' "$doc" && legacy_names_on; then live_key=legs; fi
# shellcheck disable=SC2016  # the backticks are literal markers in the Live state
entries="$(awk -v k="$live_key" '
    $0 == "## Live state" { s = 1; next }
    s && /^## / { exit }
    s && index($0, k ":") == 1 { b = 1; print; next }
    b && (/^[[:space:]]*$/ || /^[0-9]+\. / || /^[A-Za-z][A-Za-z ]*:/ || /^[-*+>#]/) { b = 0 }
    b { print }
' "$doc" | grep -oE '`[A-Za-z0-9_.-]+:[^`:[:space:]]+:[^`:[:space:]]+:[^`:[:space:]]+`' | tr -d '`')"
if [ -z "$entries" ]; then
    echo "relay-batch: no worker entries in $doc ## Live state" >&2
    # manifest workers missing from Live state are still relayed or reported below.
    if [ -f "$manifest" ] && jq -e "$JQ_W"'W | length > 0' "$manifest" >/dev/null 2>&1; then :; else exit 0; fi
fi

# the claudex set comes from the manifest's per-worker lane. --claudex, when
# given, must name exactly the Live-state workers the manifest marks claudex (lockless
# rows are listed below, never relayed), or the relay refuses before sending anything.
if [ -n "$claudex" ]; then
    live_labels="$(printf '%s\n' "$entries" | cut -d: -f1)"
    mclaudex=""
    if [ -f "$manifest" ]; then
        mclaudex="$(jq -r "$JQ_W"'W[] | select(.lane == "claudex" and (.lockless == true | not)) | .label' "$manifest" 2>/dev/null \
            | grep -Fx -f <(printf '%s\n' "$live_labels") | sort -u | tr '\n' ',')"
    fi
    given="$(printf '%s\n' "${claudex//,/$'\n'}" | awk 'NF' | sort -u | tr '\n' ',')"
    if [ "$given" != "$mclaudex" ]; then
        echo "relay-batch: --claudex (${given%,}) disagrees with the fleet manifest's claudex workers (${mclaudex%,}); nothing sent" >&2
        exit 1
    fi
fi

rc=0; sent=0
while IFS=: read -r label nonce _lock _pid; do
    [ -n "$label" ] || continue
    ldoc=""; lane=unknown
    if [ -f "$manifest" ]; then
        # A live, locked worker is never a lockless row: the label is matched against the
        # locked rows only (lockless is the boolean true; anything else is locked and
        # visible). Two locked rows under one label are ambiguous, so nothing is sent.
        mrows="$(jq -r --arg l "$label" "$JQ_W"'W[] | select(.label == $l and (.lockless == true | not)) | [.doc, ((.lane // "") | if . == "" then "unknown" else . end)] | @tsv' "$manifest" 2>/dev/null)"
        nrows=0; [ -z "$mrows" ] || nrows="$(printf '%s\n' "$mrows" | wc -l | tr -d ' ')"
        if [ "$nrows" -gt 1 ]; then
            echo "UNRESOLVED $label ($nrows manifest rows share the label, nothing sent) — relay by hand"
            continue
        fi
        IFS=$'\t' read -r ldoc lane <<EOR
$mrows
EOR
        if [ -z "$ldoc" ] && jq -e --arg l "$label" "$JQ_W"'any(W[]; .label == $l)' "$manifest" >/dev/null 2>&1; then
            echo "UNRESOLVED $label (the only manifest row for the label is lockless, nothing sent) — relay by hand"
            continue
        fi
    fi
    if [ -z "$ldoc" ]; then echo "SKIPPED $label (no manifest row)"; continue; fi
    if wrapped "$ldoc"; then continue; fi
    case "$lane" in
        native|claudex) ;;
        unknown)
            echo "UNRESOLVED-LANE $label (manifest lane unknown, nothing sent) — fleet-manifest.sh remove it, then add it with --lane, or relay by hand"
            continue ;;
        *)
            echo "UNRESOLVED-LANE $label (lane $lane has no relay path, nothing sent) — relay by hand"
            continue ;;
    esac
    if [ "$lane" = claudex ]; then
        # A claudex worker is not a `claude -n` process, so the census cannot resolve it:
        # its inbox is named for its doc stem.
        lstem="$(basename "$ldoc" .md)"; hits=1; lsession="$lstem"
    else
        resolve_session "$ldoc"
    fi
    if [ "$hits" -ne 1 ]; then
        echo "UNRESOLVED $label (candidates: ${cands#,}; $hits live match(es), nothing sent) — relay by hand$(hand_quote "$ldoc" "$nonce")"
        continue
    fi
    wanted=0; if fresh_wanted "$label"; then wanted=1; fi
    pending=0; record_pending "$ldoc" || pending=$?
    if [ "$pending" -eq 2 ] || ! record_token "$ldoc" "$nonce"; then unreadable "$label"; continue; fi
    ftok=""
    unk=0; if held_unknown "$ldoc"; then unk=1; fi
    if [ "$wanted" -eq 1 ] || [ "$pending" -eq 0 ] || [ "$unk" -eq 1 ]; then
        offer_fresh "$label" "$ldoc"
        if ! record_token "$ldoc" "$nonce"; then unreadable "$label"; continue; fi
    fi
    if [ "$unk" -eq 1 ]; then qtok="$held"; fi
    if [ "$lane" = native ] && [ -n "${HIMMEL_BUS_NAME:-}" ] && [ -z "$ftok" ] && [ "$unk" -eq 0 ]; then
        bus_queue="${bus_queue}relay $label $lsession ${qtok:--} $ldoc"$'\n'
    elif [ -z "$qtok" ]; then
        no_token "$label"
    else
        quoted_send "$label" "$lane" "$lsession" "$ldoc"
    fi
done <<EOF
$entries
EOF
# A manifest worker the Live state does not list is bus-relayed when it is a live native
# worker and the chief has a bus identity, else reported, never silently dropped.
total="$(printf '%s\n' "$entries" | awk 'NF' | wc -l | tr -d ' ')"
if [ -f "$manifest" ]; then
    total=0
    mrows="$(jq -r "$JQ_W"'W[] | select(.lockless == true | not) | [.label, ((.lane // "") | if . == "" then "unknown" else . end), .doc] | @tsv' "$manifest" 2>/dev/null)"
    while IFS=$'\t' read -r mlabel mlane mdoc; do
        [ -n "$mlabel" ] || continue
        if wrapped "$mdoc"; then continue; fi
        total=$((total + 1))
        if ! printf '%s\n' "$entries" | cut -d: -f1 | grep -Fxq -- "$mlabel"; then
            pending=1; wanted=0
            case "$mlane" in
                native|claudex)
                    pending=0; record_pending "$mdoc" || pending=$?
                    if fresh_wanted "$mlabel"; then wanted=1; fi ;;
            esac
            if [ "$pending" -eq 0 ] || { [ "$wanted" -eq 1 ] && [ "$pending" -eq 1 ]; }; then
                if [ "$mlane" = claudex ]; then lsession="$(basename "$mdoc" .md)"; hits=1; else resolve_session "$mdoc"; fi
                if [ "$hits" -ne 1 ]; then not_in_live "$mlabel" "$mdoc"; continue; fi
                unk=0; if held_unknown "$mdoc"; then unk=1; fi
                offer_fresh "$mlabel" "$mdoc"
                if [ -n "$ftok" ] || [ "$pending" -eq 0 ] || [ "$unk" -eq 1 ]; then
                    if ! record_token "$mdoc" -; then unreadable "$mlabel"
                    else
                        if [ "$unk" -eq 1 ]; then qtok="$held"; fi
                        if [ -z "$qtok" ]; then no_token "$mlabel"
                        else quoted_send "$mlabel" "$mlane" "$lsession" "$mdoc"; fi
                    fi
                    continue
                fi
            fi
            if [ -n "${HIMMEL_BUS_NAME:-}" ] && [ "$mlane" = native ] && resolve_session "$mdoc" && [ "$hits" -eq 1 ]; then
                if [ "$pending" -eq 2 ]; then unreadable "$mlabel"
                elif held_unknown "$mdoc"; then
                    offer_fresh "$mlabel" "$mdoc"
                    if record_token "$mdoc" -; then qtok="$held"; quoted_send "$mlabel" "$mlane" "$lsession" "$mdoc"; else unreadable "$mlabel"; fi
                else bus_queue="${bus_queue}offlive $mlabel $lsession - $mdoc"$'\n'; fi
            else
                not_in_live "$mlabel" "$mdoc"
            fi
        fi
    done <<EOF3
$mrows
EOF3
fi
relay_bus
[ -z "$notice_dir" ] || rm -rf "$notice_dir"
while read -r flabel; do
    [ -n "$flabel" ] || continue
    case "$fresh_used" in *",$flabel,"*) ;; *) echo "FRESH-UNUSED $flabel (no relayed worker carries this --fresh label; relay it by hand)" ;; esac
done <<EOFR
$fresh
EOFR
if [ -f "$manifest" ]; then
    # lockless watched rows hold no queue lock and no token, so there is
    # nothing to relay; they are listed so the successor watches them by mechanism.
    lrows="$(jq -r "$JQ_W"'W[] | select(.lockless == true) | "LOCKLESS \(.label) lane=\((.lane // "") | if . == "" then "unknown" else . end) doc=\(.doc)"' "$manifest" 2>/dev/null)"
    if [ -n "$lrows" ]; then
        echo "== lockless watched rows (no relay; the successor's tick judges them by tail marker) =="
        printf '%s\n' "$lrows"
    fi
fi
t3w_budget="${RELAY_BATCH_T3_BUDGET:-55}"; case "$t3w_budget" in ''|*[!0-9]*) t3w_budget=55 ;; esac
t3w_cap="${RELAY_BATCH_T3_TIMEOUT:-15}"; case "$t3w_cap" in ''|*[!0-9]*) t3w_cap=15 ;; esac
t3w_t=$(( 10#$t3w_budget - SECONDS ))
[ "$t3w_t" -le "$((10#$t3w_cap))" ] || t3w_t="$((10#$t3w_cap))"
t3w_out=""; t3w_rc=124
if [ "$t3w_t" -ge 2 ]; then
    t3w_out="$(timeout -k 2 "$t3w_t" bash "${RELAY_BATCH_T3_WAITING:-$HERE/../../t3/waiting-threads.sh}" --doc "$doc" </dev/null 2>/dev/null)"; t3w_rc=$?  # gnu-ok: Linux-only kit; swallow-ok: the helper's exit code is read below, stderr carries no list text by design
fi
t3w_suffix=""
t3w_unread=""
case "$t3w_rc" in
    0)
        while IFS=$'\t' read -r t3w_tk t3w_id t3w_run t3w_upd; do
            [ -n "$t3w_tk" ] || continue
            case "$t3w_tk$t3w_id$t3w_run$t3w_upd" in *[!A-Za-z0-9:%._-]*) continue ;; esac
            t3w_suffix="${t3w_suffix:+$t3w_suffix,}$t3w_tk@$t3w_id"
        done <<EOF
$t3w_out
EOF
        ;;
    3|4) ;;
    *) t3w_unread="T3-WAITING-UNREAD rc=$t3w_rc" ;;
esac
. "$HERE/../../lib/context-defaults-switch.sh"
if ! context_defaults_off; then
    t3ctx_tmo="${RELAY_BATCH_T3_CTX_TIMEOUT:-5}"
    case "$t3ctx_tmo" in ''|*[!0-9]*) t3ctx_tmo=5 ;; esac
    [ "$t3ctx_tmo" -gt 0 ] || t3ctx_tmo=5
    t3ctx_t=$((10#$t3w_budget - SECONDS - 2))
    [ "$t3ctx_t" -le "$((10#$t3ctx_tmo))" ] || t3ctx_t="$((10#$t3ctx_tmo))"
    t3ctx_rc=124
    if [ "$t3ctx_t" -ge 1 ]; then
        t3ctx_rc=0
        t3ctx_out="$(timeout -k 2 "$t3ctx_t" bash "${RELAY_BATCH_T3_CTX:-$HERE/../../t3/thread-context-table.sh}" --doc "$doc" --over-limit </dev/null)" || t3ctx_rc=$?  # gnu-ok: Linux-only kit
    fi
    case "$t3ctx_rc" in
        0)
            while IFS= read -r row; do
                [ -z "$row" ] || printf 'T3-CTX %s\n' "$row"
            done <<< "$t3ctx_out"
            ;;
        3|4) ;;
        *) printf 'T3-CTX-SKIPPED rc=%s\n' "$t3ctx_rc" ;;
    esac
fi
[ -z "$t3w_unread" ] || printf '%s\n' "$t3w_unread"
if [ -n "$t3w_suffix" ]; then
    echo "RELAYED $sent of $total t3-waiting=$t3w_suffix"
else
    echo "RELAYED $sent of $total"
fi
exit "$rc"

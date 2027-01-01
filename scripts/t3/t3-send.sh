#!/usr/bin/env bash
# scripts/t3/t3-send.sh - send a message to a T3 Code thread by title or threadId.
# Platform: POSIX bash 3.2+, jq, sqlite3 (project check, else the list is read; failed-send verify), sha256sum or shasum.
# shellcheck disable=SC2329  # the helpers run inside with_lock's subshell, which shellcheck cannot follow
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "t3-send.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/t3/t3-send.sh || exit 96

usage() {
    cat <<'EOF'
t3-send.sh — send a message to a T3 Code thread by title or threadId.

WARNING: Sends a live user message via `t3 thread send <id> -`, which starts a
turn (queued if busy) and unsettles the thread. A per-thread lock serializes
sends. Most status/error output is redacted for high-precision secrets
(escalation-policy stderr and direct diagnostic lines are not).

Usage:
  t3-send.sh [options] <title|threadId> <msg-file|->

Options:
  --idempotency-key <key>      skip send if this key is in the thread's last
                               200 ledger rows within 10 minutes (honoured even
                               if HIMMEL_T3_SEND_DEDUPE_OFF=1)
  --exact-id                   take the target as a threadId only: never look
                               for a title (exit 4 if this project has no such
                               thread)
  --refuse-settled             refuse (exit 6) if target thread is settled
                               (repeats still print ALREADY_SENT and exit 0)
  --refuse-retired             refuse (exit 6) if any assistant reply in the
                               fetched window (10 messages) starts with RETIRED
                               (without flag, warns if latest starts with RETIRED)
  --halt-if-exists <path>      halt (exit 9) right before send if path exists
  --halt-if-newer <path>       halt (exit 9) if path changed after start or
                               --halt-since (repeatable)
  --halt-unless-readable <p>   halt (exit 9) if path is not readable
  --halt-since <path>          reference file timestamp for --halt-if-newer
  --repeat-of <iso-time>       check thread messages since ISO timestamp; if
                               present print ALREADY_SENT (exit 0), if
                               unreadable refuse (exit 10)
  --mcp-fallback <none|unknown>  consult scripts/lanes/escalation-policy.mjs
                               first (requires --caller and --harness)
  --caller <role>              caller role for --mcp-fallback
  --harness <id>               harness id for --mcp-fallback
  --touches <tag,...>          optional comma-separated tags for --mcp-fallback
  -h, --help                   show this help and exit 0 (must come first; pass
                               threadId for a thread titled -h or --help)

Dedupe & read-back:
  Without --idempotency-key, skips duplicate (thread, sha256) sends in the
  thread's last 200 ledger rows within 10 minutes when latestRunId matches or
  the started run is still active. Set HIMMEL_T3_SEND_DEDUPE_OFF=1 to disable
  keyless dedupe. On send failure or timeout, reads back the SQLite DB and
  prints WRITE_STATE: sent|none|unknown to stderr (`sent` exits 0).

Environment:
  T3_SEND_BIN             t3 CLI binary (default: $HOME/.t3/bin/t3, or
                          T3_ACP_MCP_NODE + T3_ACP_MCP_ENTRYPOINT when set)
  T3_SEND_PROJECT         project root or id (default: this repo's root)
  T3_SEND_LEDGER          dedupe ledger path (default:
                          ${XDG_STATE_HOME:-~/.local/state}/himmel/t3-send-ledger.jsonl)
  T3_SEND_LOCKDIR         per-thread lock dir (default:
                          ${XDG_STATE_HOME:-~/.local/state}/himmel/t3-send-locks)
  T3_SEND_DB              SQLite state DB (default:
                          ${T3CODE_HOME:-~/.t3}/userdata/statev2.sqlite)
  T3_SEND_TIMEOUT         timeout in whole seconds (default: 20; 5 for post-send
                          run-id check)
  HIMMEL_T3_SEND_DEDUPE_OFF  set to 1 to disable keyless dedupe

Exit codes:
  0   sent (`sent <id> (<title>)`) or already sent (`ALREADY_SENT <id> (<title>)`)
  1   t3 CLI failed, send timed out, or lock/temp dir error
  2   usage error, unreadable msg-file/stdin, or missing required tool
  3   title matches multiple threads (every match printed, nothing sent)
  4   no thread has that title
  5   maintainer-instance, unknown-instance, or missing maintainer lib
  6   --refuse-settled on settled thread or --refuse-retired on retired thread
  7   --mcp-fallback fail_closed, policy error, or missing --caller/--harness
  8   --mcp-fallback escalation policy answered ask (nothing sent)
  9   halted by --halt-if-exists, --halt-unless-readable, or --halt-if-newer
  10  --repeat-of could not read thread messages (nothing sent)
  96  chokepoint seam guard refused
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [ -n "${T3_SEND_BIN:-}" ]; then
    BIN="$T3_SEND_BIN"; T3CMD=("$BIN")
elif [ -x "${T3_ACP_MCP_NODE:-}" ] && [ -r "${T3_ACP_MCP_ENTRYPOINT:-}" ]; then
    BIN="$T3_ACP_MCP_NODE"; T3CMD=(env ELECTRON_RUN_AS_NODE=1 "$BIN" "$T3_ACP_MCP_ENTRYPOINT")
else
    BIN="$HOME/.t3/bin/t3"; T3CMD=("$BIN")
fi
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/himmel"
LEDGER="${T3_SEND_LEDGER:-$STATE/t3-send-ledger.jsonl}"
LOCKDIR="${T3_SEND_LOCKDIR:-$STATE/t3-send-locks}"
DB="${T3_SEND_DB:-${T3CODE_HOME:-$HOME/.t3}/userdata/statev2.sqlite}"
SEND_TIMEOUT="${T3_SEND_TIMEOUT:-20}"
case "$SEND_TIMEOUT" in ''|*[!0-9]*) SEND_TIMEOUT=20 ;; *) SEND_TIMEOUT=$((10#$SEND_TIMEOUT)) ;; esac
[ "$SEND_TIMEOUT" -gt 0 ] || SEND_TIMEOUT=20
WINDOW=600
CAP=""
LISTED=0
die() { echo "t3-send: $2" >&2; exit "$1"; }

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die 2 "cannot load scripts/lib/prim.sh"
# shellcheck source=../lib/redact.sh
. "$HERE/../lib/redact.sh" || die 2 "cannot load scripts/lib/redact.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""

say() { printf '%s\n' "$(redact_high "$1")"; }
warn() { printf '%s\n' "$(redact_high "$1")" >&2; }
die() { warn "t3-send: $2"; exit "$1"; }

IDEM=""; EXACT_ID=0; FB_STATE=""; FB_CALLER=""; FB_HARNESS=""; FB_TOUCHES=""
REFUSE_SETTLED=0; REFUSE_RETIRED=0; HALT_EXISTS=""; HALT_NEWER=(); HALT_UNREADABLE=""; HALT_SINCE=""; REPEAT_OF=""
ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --idempotency-key) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--idempotency-key needs a non-empty value"; IDEM="$2"; shift 2 ;;
        --exact-id) EXACT_ID=1; shift ;;
        --refuse-settled) REFUSE_SETTLED=1; shift ;;
        --refuse-retired) REFUSE_RETIRED=1; shift ;;
        --halt-if-exists) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--halt-if-exists needs a path"; HALT_EXISTS="$2"; shift 2 ;;
        --halt-if-newer) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--halt-if-newer needs a path"; HALT_NEWER+=("$2"); shift 2 ;;
        --halt-unless-readable) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--halt-unless-readable needs a path"; HALT_UNREADABLE="$2"; shift 2 ;;
        --halt-since) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--halt-since needs a path"; HALT_SINCE="$2"; shift 2 ;;
        --repeat-of) case "${2:-}" in ''|*[!0-9TZ:.-]*) die 2 "--repeat-of needs an ISO time" ;; *) REPEAT_OF="$2"; shift 2 ;; esac ;;
        --mcp-fallback) case "${2:-}" in none|unknown) FB_STATE="$2"; shift 2 ;; *) die 2 "--mcp-fallback needs none or unknown" ;; esac ;;
        --caller) [ $# -ge 2 ] || die 2 "--caller needs a value"; FB_CALLER="$2"; shift 2 ;;
        --harness) [ $# -ge 2 ] || die 2 "--harness needs a value"; FB_HARNESS="$2"; shift 2 ;;
        --touches) [ $# -ge 2 ] || die 2 "--touches needs a value"; FB_TOUCHES="$2"; shift 2 ;;
        *) ARGS+=("$1"); shift ;;
    esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}
[ $# -eq 2 ] || die 2 "usage: t3-send.sh [--idempotency-key <key>] [--refuse-settled] [--mcp-fallback <none|unknown> --caller <role> --harness <id> [--touches <tag,...>]] <title|threadId> <msg-file|->"
[ -n "$FB_STATE" ] || [ -z "$FB_CALLER$FB_HARNESS$FB_TOUCHES" ] || die 2 "--caller, --harness and --touches need --mcp-fallback"
[ -z "$FB_STATE" ] || { [ -n "$FB_CALLER" ] && [ -n "$FB_HARNESS" ]; } || die 7 "--mcp-fallback needs --caller and --harness; nothing sent"
KEY="$(printf '%s' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
MSG="$2"
[ -n "$KEY" ] || die 2 "empty thread title"
if [ "$MSG" != "-" ] && { [ ! -f "$MSG" ] || [ ! -r "$MSG" ]; }; then die 2 "msg-file not readable: $MSG"; fi
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then die 2 "sha256sum or shasum is required"; fi

sha256_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1; }

TMP="$(tmpdir)" || die 1 "mktemp failed"
trap 'rm -rf "$TMP"' EXIT
: > "$TMP/started" || die 1 "cannot write under $TMP"
if [ "$MSG" = "-" ]; then cat > "$TMP/msg" || die 2 "cannot read the message"; else cp "$MSG" "$TMP/msg" || die 2 "cannot read the message"; fi

capped() {
    local pid ticks=0 secs="${CAP:-$SEND_TIMEOUT}"
    if [ -n "$_TIMEOUT_BIN" ]; then
        "$_TIMEOUT_BIN" -k 5 "$secs" "$@"
        return
    fi
    "$@" <&0 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((secs * 5)) ]; then
            kill "$pid" 2>/dev/null
            ticks=0
            while kill -0 "$pid" 2>/dev/null && [ "$ticks" -lt 25 ]; do sleep 0.2; ticks=$((ticks + 1)); done
            kill -9 "$pid" 2>/dev/null
            break
        fi
        sleep 0.2; ticks=$((ticks + 1))
    done
    wait "$pid"
}

read_thread() {
    capped "${T3CMD[@]}" thread show "$ID" --messages 10 --json > "$TMP/show" 2> "$TMP/show-err" || {
        grep -q 'no longer available' "$TMP/show-err" && return 3
        return 1
    }
    jq -e --arg k "$ID" '.thread.threadId == $k' "$TMP/show" >/dev/null 2>&1 || return 1
}

parse_run_only() { RUN="$(jq -r '.thread.latestRunId // "none"' "$TMP/show" 2>/dev/null)"; }

parse_thread() {
    parse_run_only || return 1
    ACTIVE="$(jq -r '(.thread.status // "") | test("^(running|starting|active)$")' "$TMP/show" 2>/dev/null)" || return 1
    SETTLED="$(jq -r '.thread.settled == true' "$TMP/show" 2>/dev/null)" || return 1
    TITLE="$(jq -r '.thread.title // ""' "$TMP/show" 2>/dev/null)" || return 1
}

same_project() {
    local here theirs esc
    [ -f "$DB" ] && command -v sqlite3 >/dev/null 2>&1 || return 1
    esc="$(printf '%s' "$PROJECT" | sed "s/'/''/g")"
    here="$(sqlite3 -readonly -cmd ".timeout 2000" "$DB" \
        "SELECT project_id FROM projection_projects WHERE deleted_at IS NULL AND (workspace_root = '$esc' OR project_id = '$esc')" 2>/dev/null)" || return 1
    theirs="$(jq -r '.thread.projectId // ""' "$TMP/show" 2>/dev/null)" || return 1
    [ -n "$here" ] && [ "$here" = "$theirs" ]
}

resolve_key() {
    capped "${T3CMD[@]}" thread list --json --project "$PROJECT" > "$TMP/list" 2> "$TMP/err" \
        || { warn "$(cat "$TMP/err")"; die 1 "thread list failed"; }
    jq -e 'type == "array"' "$TMP/list" >/dev/null 2>&1 || die 1 "thread list did not print a JSON array"
    ID="$(jq -r --arg k "$KEY" '[.[] | select(.threadId == $k)] | first | .threadId // empty' "$TMP/list")" || die 1 "could not read the thread list"
    [ -z "$ID" ] || return 0
    jq -r --arg k "$KEY" '.[] | select((.title // "") | gsub("^\\s+|\\s+$"; "") == $k)
        | [.threadId, .status, .title] | @tsv' "$TMP/list" > "$TMP/matches" || die 1 "could not read the thread list"
    N="$(grep -c . "$TMP/matches")"
    [ "$N" -gt 0 ] || die 4 "no thread titled '$KEY'"
    if [ "$N" -gt 1 ]; then
        warn "t3-send: $N threads are titled '$KEY'; refusing to guess:"
        while IFS="$(printf '\t')" read -r i s t; do warn "  $i  [$s]  $t"; done < "$TMP/matches"
        exit 3
    fi
    ID="$(cut -f1 "$TMP/matches")"
}

maintainer_gate() {
    _t3m_lib="$HERE/../hooks/t3-maintainer-lib.sh"
    # shellcheck source=../hooks/t3-maintainer-lib.sh
    # shellcheck disable=SC1091
    { [ -r "$_t3m_lib" ] && . "$_t3m_lib"; } 2>/dev/null || die 5 "t3-maintainer-lib missing"
    # shellcheck disable=SC2034 # read by the sourced lib
    T3M_DB="$DB"
    if inst="$(t3m_thread_instance "$ID")"; then
        t3m_instance_is_maintainer "$inst"
        case $? in
            0) die 5 "target thread runs on a maintainer instance" ;;
            1) ;;
            *) die 5 "target thread instance unknown" ;;
        esac
    else
        t3m_any_maintainer
        [ $? -eq 1 ] || die 5 "target thread instance unknown"
    fi
}

MSGSHA="$(printf '%s' "$(cat "$TMP/msg")" | sha256_stdin)"

ledger_match() {
    [ -f "$LEDGER" ] || return 1
    grep -F -- "\"thread\":\"$ID\"" "$LEDGER" > "$TMP/ledger-thread" 2>/dev/null || return 1
    tail -n 200 "$TMP/ledger-thread" > "$TMP/ledger-tail" 2>/dev/null || return 1
    jq -e -s --arg t "$ID" --arg k "$IDEM" --arg r "$PRE_RUN" --arg s "$MSGSHA" --argjson act "$PRE_ACTIVE" --argjson cut "$(( $(date +%s) - WINDOW ))" '
        any(.[]; .thread == $t and .ts > $cut
            and (if $k != "" then .key == $k
                 else (.sha == $s and (.run == $r or ($act and (.started // "") == $r))) end))' "$TMP/ledger-tail" >/dev/null 2>&1
}

ledger_row() {
    if mkdir -p "$(dirname "$LEDGER")" 2>/dev/null \
        && jq -cn --argjson ts "$(date +%s)" --arg t "$ID" --arg r "$1" --arg s "$MSGSHA" --arg k "$IDEM" --arg st "$2" \
            '{ts: $ts, thread: $t, run: $r, sha: $s, key: $k, started: $st}' >> "$LEDGER" 2>/dev/null; then
        return 0
    fi
    warn "t3-send: WARNING: could not record this send in $LEDGER; a retry of it will not be recognised"
}

ledger_add() {
    ledger_row "$PRE_RUN" ""
    say "sent $ID ($TITLE)"
    if CAP=5 read_thread && parse_run_only && [ "$RUN" != "$PRE_RUN" ]; then ledger_row "$PRE_RUN" "$RUN"; fi
}

user_messages() {
    local esc
    esc="$(printf '%s' "$ID" | sed "s/'/''/g")"
    sqlite3 -readonly -cmd ".timeout 2000" -json "$DB" \
        "SELECT message_id AS id, json_extract(payload_json, '\$.text') AS text FROM orchestration_v2_projection_messages
         WHERE thread_id = '$esc' AND role = 'user' AND created_at >= '$PRE_TS'" 2>/dev/null
}

warn_if_retired() {
    local reply
    reply="$(jq -r '[.messages[]? | select(.role == "assistant")] | last | .text // ""' "$TMP/show" 2>/dev/null)" || return 0
    case "$reply" in
        RETIRED*) echo "t3-send: WARNING: RETIRED - thread $ID's latest reply starts with RETIRED; it has handed off, so this message may sit unread (the chief owes a successor)" >&2 ;;
    esac
}

holds_message() {
    local n i=0 text
    n="$(printf '%s' "$1" | jq -r 'length' 2>/dev/null)" || return 2
    while [ "$i" -lt "$n" ]; do
        text="$(printf '%s' "$1" | jq -j --argjson i "$i" '.[$i].text // ""')"
        [ "$(printf '%s' "$text" | sha256_stdin)" != "$MSGSHA" ] || return 0
        i=$((i + 1))
    done
    return 1
}

arrived_since_repeat() {
    local rows
    [ -f "$DB" ] && command -v sqlite3 >/dev/null 2>&1 || return 2
    rows="$(PRE_TS="$REPEAT_OF" user_messages)" || return 2
    [ -n "$rows" ] || rows="[]"
    holds_message "$rows"
}

halted() {
    if [ -n "$HALT_EXISTS" ] && { [ -e "$HALT_EXISTS" ] || [ -L "$HALT_EXISTS" ]; }; then return 0; fi
    if [ -n "$HALT_UNREADABLE" ] && [ ! -r "$HALT_UNREADABLE" ]; then return 0; fi
    local f
    for f in ${HALT_NEWER[@]+"${HALT_NEWER[@]}"}; do
        if [ -e "$f" ] && ! [ "${HALT_SINCE:-$TMP/started}" -nt "$f" ]; then return 0; fi
    done
    return 1
}

write_state() {
    local rows n i text hit=0 post
    if read_thread && parse_run_only; then post="$RUN"; else post="?"; fi
    if [ "$PRE_OK" != 1 ]; then echo "WRITE_STATE: unknown" >&2; return 1; fi
    rows="$(user_messages)" || { echo "WRITE_STATE: unknown" >&2; return 1; }
    [ -n "$rows" ] || rows="[]"
    rows="$(printf '%s' "$rows" | jq -c --rawfile pre "$TMP/pre-ids" '($pre | split("\n")) as $skip | [.[] | select(.id as $i | $skip | index($i) | not)]' 2>/dev/null)" \
        || { echo "WRITE_STATE: unknown" >&2; return 1; }
    n="$(printf '%s' "$rows" | jq -r 'length' 2>/dev/null)" || { echo "WRITE_STATE: unknown" >&2; return 1; }
    i=0
    while [ "$i" -lt "$n" ]; do
        text="$(printf '%s' "$rows" | jq -j --argjson i "$i" '.[$i].text // ""')"
        if [ "$(printf '%s' "$text" | sha256_stdin)" = "$MSGSHA" ]; then hit=1; break; fi
        i=$((i + 1))
    done
    if [ "$hit" = 1 ]; then echo "WRITE_STATE: sent" >&2; return 0; fi
    if [ "$n" -eq 0 ] && [ "$post" = "$PRE_RUN" ]; then echo "WRITE_STATE: none" >&2; return 1; fi
    echo "WRITE_STATE: unknown" >&2
    return 1
}

fallback_allowed() {
    local rc verdict
    jq -n --arg id "$ID" --arg title "$TITLE" --arg caller "$FB_CALLER" --arg harness "$FB_HARNESS" --arg ws "$FB_STATE" --arg touches "$FB_TOUCHES" \
        '{threadId: $id, ticket: ([$title | match("[A-Z][A-Z0-9]*-[0-9]+").string] | first), caller: $caller, harness: $harness,
          trigger: "mcp-fallback", from: "mcp", to: "t3-send.sh", writeState: $ws, touches: ($touches | split(",") | map(select(. != "")))}' \
        > "$TMP/escalation.json" || die 7 "cannot build the escalation request; nothing sent"
    node "$HERE/../lanes/escalation-policy.mjs" "$TMP/escalation.json" > "$TMP/verdict.json"
    rc=$?
    [ "$rc" -ne 0 ] || return 0
    verdict="$(jq -r '"\(.action) \(.ruleId): \(.reason)"' "$TMP/verdict.json" 2>/dev/null)"
    [ "$rc" -ne 3 ] || die 8 "escalation policy: ${verdict:-ask}; nothing sent"
    die 7 "escalation policy: ${verdict:-could not run (rc $rc)}; nothing sent"
}

locked_send() {
    local rc
    read_thread
    rc=$?
    [ "$rc" != 3 ] || return 44
    if [ "$rc" != 0 ]; then warn "$(cat "$TMP/show-err")"; die 1 "thread show failed"; fi
    parse_thread || die 1 "could not read the thread"
    [ "$LISTED" = 1 ] || same_project || return 44
    maintainer_gate
    PRE_RUN="$RUN"; PRE_ACTIVE="$ACTIVE"
    PRE_TS="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
    : > "$TMP/pre-ids"
    PRE_OK=0
    if [ -f "$DB" ] && command -v sqlite3 >/dev/null 2>&1 \
        && user_messages > "$TMP/pre-rows" 2>/dev/null && jq -r '.[]?.id' "$TMP/pre-rows" > "$TMP/pre-ids" 2>/dev/null; then
        PRE_OK=1
    fi
    if { [ -n "$IDEM" ] || [ "${HIMMEL_T3_SEND_DEDUPE_OFF:-}" != 1 ]; } && ledger_match; then
        say "ALREADY_SENT $ID ($TITLE)"
        return 0
    fi
    if [ -n "$REPEAT_OF" ]; then
        arrived_since_repeat
        case $? in
            0) ledger_row "$PRE_RUN" ""; say "ALREADY_SENT $ID ($TITLE)"; return 0 ;;
            1) ;;
            *) die 10 "the thread's messages cannot be read, so this repeat is not sent" ;;
        esac
    fi
    if [ "$REFUSE_SETTLED" = 1 ] && [ "$SETTLED" = true ]; then
        die 6 "thread $ID ($TITLE) is settled; nothing sent"
    fi
    [ -z "$FB_STATE" ] || fallback_allowed
    if [ "$REFUSE_RETIRED" = 1 ]; then
        jq -e 'any(.messages[]?; .role == "assistant" and ((.text // "") | startswith("RETIRED")))' "$TMP/show" >/dev/null && die 6 "thread $ID has retired; nothing sent"
    else
        warn_if_retired
    fi
    halted && die 9 "halted; nothing sent"
    capped "${T3CMD[@]}" thread send "$ID" - < "$TMP/msg" 2> "$TMP/err" >/dev/null
    rc=$?
    if [ "$rc" -eq 0 ]; then
        ledger_add
        return 0
    fi
    warn "$(cat "$TMP/err")"
    if write_state; then
        ledger_add
        return 0
    fi
    echo "t3-send: thread send failed for $ID" >&2
    return 1
}

t3_id_shaped() { [[ "$1" =~ ^[A-Za-z0-9:%_.-]+$ ]] && [ "${1#-}" = "$1" ] && [ "${#1}" -le 512 ]; }

send_locked() {
    with_lock "$LOCKDIR/$(printf '%s' "$ID" | sha256_stdin).lock" locked_send
}

mkdir -p "$LOCKDIR" 2>/dev/null || die 1 "cannot create $LOCKDIR"
if t3_id_shaped "$KEY"; then
    ID="$KEY"
    send_locked
    rc=$?
    [ "$rc" = 44 ] || exit "$rc"
fi
[ "$EXACT_ID" = 0 ] || die 4 "no thread with the id '$KEY' in this project; nothing sent"
resolve_key
LISTED=1
send_locked
rc=$?
[ "$rc" != 44 ] || die 1 "thread $ID cannot be read"
exit "$rc"

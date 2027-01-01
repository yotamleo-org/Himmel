#!/usr/bin/env bash
# launch-guard-ok-file: folder checked by launch-guard-check.sh in chief.sh
# scripts/handover/chief/chief.sh — start or hand over a chief session
#
# A chief is a long-running headed Claude session that holds a queue lock
# on its own handover document, runs monitors, dispatches implementation
# workers, acts on the rulings on their questions, merges on GO, and arms its own
# successor when its context fills. This script packages what an operator used to do
# by hand:
#   chief.sh new  — write the chief doc + acquire its queue lock, print
#                     the launch line.
#   chief.sh next — write the successor's doc stub, write the predecessor's
#                     HANDOFF skeleton, print the launch line.
#   chief.sh wrap — the predecessor's WRAPPED + lock release, refused while
#                     it has live subagents.
#
# Env seams: HANDOVER_DIR / USER_SLUG / JIRA_PROJECT_KEY (via .env, see
# load-dotenv.sh); CHIEF_BUCKET, CHIEF_DOC, CHIEF_MODEL,
# CHIEF_FILL_PERCENT, CHIEF_TEMPLATE_DIR, CHIEF_WORK_DIR (default:
# $XDG_RUNTIME_DIR/himmel-chief when set and owned by this uid, else
# ${TMPDIR:-/tmp}/himmel-chief-<uid>; an override is validated the same as
# the default — see below), ACTION_ZERO_SCRIPT (the
# action-zero.sh that `next` pre-computes into the successor doc),
# ACTION_ZERO_SECS (its bound, default 300).
# Each CHIEF_* env seam above, and CHIEF_CONTEXT and CHIEF_BUS_*, still reads
# its old name, CONSOLE_*.
# Flag seams: --name (both commands; on next it selects which chief
# succession to continue) --dry-run --model --bucket --prefix --project
# --doc
# --project (both commands; plugin /chief from any repo -- points at a repo
# that is NOT this himmel checkout, e.g. run from ~/Websites: bucket/prefix
# derive from it instead of himmel's own repo basename/JIRA_PROJECT_KEY)
# --date (next only; overrides the day used for the SUCCESSOR's own name --
# letting a 23:5x chief pre-mint tomorrow's A without
# waiting for midnight; passing --date always starts that day's succession at A,
# while omitting it continues the predecessor's own bijective sequence (Z ->
# AA -> ... -> ZZ) regardless of whether the calendar day rolled over since).
# See `-h`/`--help` for the full surface.
#
# Exit codes: 0 ok; 1 usage/state error (letters A-Z, AA-ZZ exhausted (past
# ZZ), no predecessor found, an unresolved {{PLACEHOLDER}} survived a
# render); 2 unresolved handover root / user slug / a missing template file
# / no sha256 hasher available to derive the per-chain digest
# / a malformed --date value; 3
# the work dir (default or CHIEF_WORK_DIR) exists but is a symlink, is not
# owned by this user, is group/other-writable, or could not be created; 4 `wrap` refused: this session has a live in-process
# subagent, or live-subagents.sh could not prove it has none; 5 `wrap` refused:
# this session has a live non-harness process (wrap-subtree-check.sh WITHHELD),
# other than its own chief-wait.sh waiter, or that check could not run;
# 6 `next` refused: a Results bullet quotes an operator ruling (verbatim) that
# the decisions: line does not hold; 7 `next` refused: the outgoing doc has no
# real `## Current direction` block; 10 `next` refused: a launch still writes to the
# predecessor's fleet manifest after the CHIEF_NEXT_LAUNCH_WAIT wait, or that manifest
# is unreadable; 11 `next` or `wrap` refused: the HANDOFF cannot be read, or a numbered
# item of it carries no owed-row id (o<N>) and no (closed) mark; 12 `next` refused: a live-silent
# worker has no SILENT-ACTED bullet after its SILENT-ACT bullet in the outgoing doc; 18 `--project` refused: the project folder would not load the
# himmel guard hooks (UNGUARDED_LAUNCH_OK=1 in the launching shell starts it with one WARN).
#
# Platform guard: POSIX bash 3.2+. chief.sh starts no session itself: the
# chief starts in T3, or by hand with the printed launch line.
set -Eeuo pipefail
CHIEF_LAST_ERR=""; NEXT_STUB_DOC=""; NEXT_STUB_STAGED=""; NEXT_STUB_MANIFEST=""; RECOVER_LOCK_DOC=""; RECOVER_LOCK_TOKEN=""; RECOVER_MARKER=""
trap 'CHIEF_LAST_ERR="line $LINENO (exit $?): $BASH_COMMAND"' ERR
_chief_exit() {
    local rc=$? f
    set +e
    [ "$rc" -eq 0 ] || [ -z "${CHIEF_LAST_ERR:-}" ] || printf 'chief.sh: failed at %s\n' "$CHIEF_LAST_ERR" >&2
    if [ -n "${RECOVER_LOCK_DOC:-}" ] && [ -n "${RECOVER_LOCK_TOKEN:-}" ] && [ -n "${repo:-}" ]; then
        HANDOVER_DIR="${root:-}" bash "$repo/scripts/handover/queue-lock.sh" release "$RECOVER_LOCK_DOC" "$RECOVER_LOCK_TOKEN" >/dev/null 2>&1 || true
    fi
    for f in "${NEXT_STUB_DOC:-}" "${NEXT_STUB_STAGED:-}" "${NEXT_STUB_MANIFEST:-}" "${RECOVER_MARKER:-}"; do [ -z "$f" ] || rm -f "$f"; done
}
trap _chief_exit EXIT

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/worker-tail-status.sh
. "$HERE/../../lib/worker-tail-status.sh"
# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh"
# shellcheck source=../../lib/flock.sh
. "$HERE/../../lib/flock.sh" || exit 2
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
JQ_W='def W: .workers;'

# shellcheck source=../../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/load-dotenv.sh"
# shellcheck source=../../lib/user-slug.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/user-slug.sh"
# shellcheck source=../../lib/handover-path.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/handover-path.sh"
. "$HERE/../../lib/chief-context.sh"
# shellcheck source=../../lib/claude-version.sh
. "$HERE/../../lib/claude-version.sh"
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh"
load_dotenv --root "$(_load_dotenv_primary_for "$HERE/../../..")" HANDOVER_DIR USER_SLUG JIRA_PROJECT_KEY

ALPHABET="ABCDEFGHIJKLMNOPQRSTUVWXYZ"

usage() {
    cat <<'USAGE'
usage: chief.sh new     [--name <slug>] [--dry-run] [--model <m>]
                          [--bucket <b>] [--prefix <P>] [--project <dir>]
                          [--context <1m|standard>]
       chief.sh start   [--doc] <path> [--dry-run] [--model <m>]
                          [--project <dir>] [--context <1m|standard>]
       chief.sh recover [[--doc] <path>] [--date <YYYY-MM-DD>] [--name <slug>]
                          [--dry-run] [--model <m>] [--bucket <b>]
                          [--prefix <P>] [--project <dir>]
                          [--context <1m|standard>]
       chief.sh next    [--doc <path>] [--date <YYYY-MM-DD>] [--name <slug>]
                          [--dry-run] [--model <m>] [--bucket <b>]
                          [--prefix <P>] [--project <dir>]
                          [--context <1m|standard>] [--no-relay-on-live]
                          [--reason <text>]
       chief.sh wrap <chief-doc> <release-token> [<text>]
       chief.sh overflow --doc <chief-doc>
       chief.sh -h|--help

start attaches to an existing handover page, acquires its queue lock (refusing
a second chief on the same page), keeps the recorded project and handover
folder, and prints the launch line.
recover carries open work (Live state and Current direction) and running
workers from an existing handover page into a fresh page in the same handover
folder, acquires its queue lock, and prints the launch line.

overflow (read-only) lists the queue: segments that next shortened or moved out of the
doc, and that queue-prune.sh dropped, from the history files beside the doc.

wrap (the predecessor's last step, run from its own session) writes the
WRAPPED bullet and releases the lock, and refuses (exit 4, nothing written)
while this session has a live in-process subagent. next and wrap refuse
(exit 11) while a numbered item of the chief's -HANDOFF.md carries neither an
owed-row id (o<N>, printed by owe.sh add) nor the mark (closed). next also refuses
(exit 12) while the chief doc holds a SILENT-ACT <worker> live-silent bullet with no
SILENT-ACTED <worker> unblocked|relaunched|closed bullet after it, and (exit 13)
while an open RESUME doc's ticket has no live worker, no open PR and no
`pool-disposition: <KEY> ... wake=pr:<n>|done:<KEY>` line in the Live state.
next writes the local branches with unshipped work and no running owner into the
successor doc and the HANDOFF as a first task (scripts/handover/branch-owners.py); that list
never refuses a hand-over.

Chiefs (consoles) default to 1m. --context overrides CHIEF_CONTEXT and the default;
--context standard or CHIEF_CONTEXT=standard opts down to the standard context.

next leaves a marker beside the outgoing console's inbox; its chief-wait.sh waiter
then wakes the outgoing console ONCE, when the successor holds its queue lock, with
relay-batch.sh's SENDMESSAGE lines, so the outgoing console need not ask before
relaying. It sends nothing itself. --no-relay-on-live (next only) leaves no marker;
--relay-on-live is the default and stays accepted.
next appends the outgoing shift's load row to the bucket's load record
(scripts/handover/chief-load-row.sh); --reason (next only) is the handover reason it records.
chief-kit/chief-load-report.py <bucket> prints tokens per live worker-hour and T(N) from it.
--name on next selects which chief succession to continue; defaults to the name
implied by --doc's own basename when --doc is given and --name is not,
else "chief". A name must be "chief" or end in "-chief".
--date on next overrides the day used for the successor's own name and
starts that day's succession at letter A; without --date the successor
continues the predecessor's own bijective letter sequence (rolling past Z
into AA, AB, ... as needed) regardless of whether the calendar day has
rolled over since.
--project points chief.sh at a repo that is NOT this himmel checkout
(plugin /chief from any repo); bucket/prefix derive from it instead of
himmel's own repo basename/JIRA_PROJECT_KEY. The console session itself
always stays in this himmel checkout -- --project is recorded as data in
the console doc, and a worker for the project is dispatched into it explicitly
with WORKER_SESSION_REPO=<path>.
--bucket/--prefix still override it when given.
USAGE
}

err() { CHIEF_LAST_ERR=""; echo "console: $*" >&2; }

slugify() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

resolve_repo() {
    local common
    if common="$(git_clean -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; then
        (cd "$(dirname "$common")" && pwd)
        return 0
    fi
    (cd "$HERE/../../.." && pwd)
}

next_letter() {
    local cur="$1"
    [ "$cur" = "ZZ" ] && return 1
    if [ "${#cur}" -eq 1 ]; then
        if [ "$cur" = "Z" ]; then
            printf '%s' "AA"
            return 0
        fi
        local before="${ALPHABET%%"$cur"*}"
        printf '%s' "${ALPHABET:$((${#before} + 1)):1}"
        return 0
    fi
    local first="${cur:0:1}" second="${cur:1:1}" before
    if [ "$second" = "Z" ]; then
        before="${ALPHABET%%"$first"*}"
        printf '%s' "${ALPHABET:$((${#before} + 1)):1}A"
    else
        before="${ALPHABET%%"$second"*}"
        printf '%s' "$first${ALPHABET:$((${#before} + 1)):1}"
    fi
}

letter_value() {
    local s="$1" p
    if [ "${#s}" -eq 1 ]; then
        p="${ALPHABET%%"$s"*}"
        printf '%s' $(( ${#p} + 1 ))
        return 0
    fi
    local a="${s:0:1}" b="${s:1:1}" pa pb
    pa="${ALPHABET%%"$a"*}"
    pb="${ALPHABET%%"$b"*}"
    printf '%s' $(( 26 + ${#pa} * 26 + ${#pb} + 1 ))
}
letter_key() {
    local s="$2" p pa pb v
    if [ "${#s}" -eq 1 ]; then
        p="${ALPHABET%%"$s"*}"; v=$(( ${#p} + 1 ))
    else
        pa="${ALPHABET%%"${s:0:1}"*}"; pb="${ALPHABET%%"${s:1:1}"*}"
        v=$(( 26 + ${#pa} * 26 + ${#pb} + 1 ))
    fi
    printf -v REPLY '%s-%03d' "$1" "$v"
}

render_template() {
    local template="$1" out="$2" leftover n=0
    shift 2
    while [ "$#" -gt 0 ]; do
        export "RT_K$n=$1" "RT_V$n=$2"
        n=$((n + 1))
        shift 2
    done
    RT_N=$n awk '
        BEGIN { n = ENVIRON["RT_N"] + 0 }
        /^<!-- needed-to-act/ { skip = 1 }
        skip { if ($0 ~ /-->$/) skip = 0; next }
        {
            line = $0
            for (i = 0; i < n; i++) {
                key = "{{" ENVIRON["RT_K" i] "}}"; val = ENVIRON["RT_V" i]
                res = ""
                while ((p = index(line, key)) > 0) {
                    res = res substr(line, 1, p - 1) val
                    line = substr(line, p + length(key))
                }
                line = res line
            }
            print line
        }' "$template" > "$out" || { rm -f "$out"; err "render failed for $template"; exit 1; }
    leftover="$(grep -oE '\{\{[A-Za-z_]+\}\}' "$out" 2>/dev/null | sort -u | head -n 1)" || leftover=""
    if [ -n "$leftover" ]; then
        rm -f "$out"
        err "unresolved placeholder $leftover in $template"
        exit 1
    fi
}

find_free_letter() {
    local l="A"
    while :; do
        [ -e "$state_dir/${prefix}-nextleg-${date}${l}-${name}.md" ] || { printf '%s' "$l"; return 0; }
        l="$(next_letter "$l")" || return 1
    done
}

console_metadata() {
    command -v bun >/dev/null 2>&1 || return 0
    bun "$repo/scripts/telegram/chief-route.ts" register "$1" "$bucket" "${project_dir:-$repo}" >/dev/null 2>&1 || true
}

CHIEF_BUS_PREDECESSOR=""

bus_probe_out=""
console_bus_opted_in() {
    local bus_names
    bus_probe_out=""
    bus_names="$(node "${CHIEF_BUS_PROFILES_MJS:-$HERE/../../lanes/plugin-profiles.mjs}" chief --mcp-servers 2>&1)" || { bus_probe_out="$bus_names"; return 2; }
    case "$bus_names" in
        *'"himmel-bus"'*) return 0 ;;
    esac
    return 1
}

wrap_subtree_gate() {
    local sub src=0 plan kills blocks pid subs sp cmd now
    sub=$(bash "${WRAP_SUBTREE_CHECK_BIN:-$HERE/../wrap-subtree-check.sh}" 2>&1) || src=$?
    [ "$src" -ne 0 ] || return 0
    if [ "$src" -ne 1 ]; then
        printf '%s\n' "$sub" >&2
        err "wrap refused: cannot prove this session has no live processes (above) - run it from the console's own session"
        exit 5
    fi
    plan=$(printf '%s\n' "$sub" | awk '
        /^  pid=/ { n++; for (i = 1; i <= NF; i++) { split($i, kv, "="); if (kv[1] == "pid") p = kv[2]; if (kv[1] == "ppid") q = kv[2] }
                    pid[n] = p; par[n] = q; row[n] = $0 }
        function wrapper(r) { return r ~ /cmd=[^ ]*(bash|zsh|sh) -c (source|\.) [^ ]*shell-snapshots\/snapshot-/ }
        END {
            for (a = 1; a <= n; a++) if (row[a] ~ /cmd=([^ ]*\/)?(bash|sh|zsh) ([^ ]*\/)?chief-wait\.sh( |$)/) { ex[pid[a]] = 1; w[pid[a]] = 1 }
            for (pass = 0; pass < 8; pass++) for (a = 1; a <= n; a++) {
                if (par[a] in ex) ex[pid[a]] = 1
                if (wrapper(row[a])) {
                    kids = 0; bad = 0
                    for (b = 1; b <= n; b++) if (par[b] == pid[a]) { kids++; if (!(pid[b] in ex)) bad++ }
                    if (kids > 0 && !bad) ex[pid[a]] = 1
                }
            }
            for (a = 1; a <= n; a++) if (pid[a] in w) dep[pid[a]] = 0
            for (pass = 0; pass < 8; pass++) for (a = 1; a <= n; a++) if ((par[a] in dep) && !(pid[a] in dep)) dep[pid[a]] = dep[par[a]] + 1
            for (a = 1; a <= n; a++) { if (pid[a] in w) print "KILL " pid[a]; else if (pid[a] in dep) { c = row[a]; sub(/^.*cmd=/, "", c); print "SUB " dep[pid[a]] " " pid[a] " " c } else if (!(pid[a] in ex)) print "BLOCK " row[a] }
        }')
    blocks=$(printf '%s\n' "$plan" | sed -n 's/^BLOCK //p')
    kills=$(printf '%s\n' "$plan" | sed -n 's/^KILL //p')
    subs=$(printf '%s\n' "$plan" | sed -n 's/^SUB //p' | sort -rn)
    if [ -n "$blocks" ] || [ -z "$kills" ]; then
        printf '%s\n' "$sub" >&2
        err "wrap refused: this session has live non-harness processes (above) - stop them or let them finish, then re-run"
        exit 5
    fi
    for pid in $kills; do
        if { ps -ww -o args= -p "$pid" 2>/dev/null || ps -o args= -p "$pid" 2>/dev/null; } | grep -Eq '^([^ ]*/)?(bash|sh|zsh) ([^ ]*/)?chief-wait\.sh( |$)'; then
            while read -r _ sp cmd; do
                now=$(ps -ww -o args= -p "$sp" 2>/dev/null || ps -o args= -p "$sp" 2>/dev/null) || now=""
                [ -n "$now" ] || continue
                case "$now" in "$cmd"*) [ -n "$cmd" ] || { err "wrap refused: descendant $sp of the chief-wait waiter has no recorded command - waiter left running, re-run"; exit 5; } ;; *)
                    err "wrap refused: descendant $sp of the chief-wait waiter changed since the check (now: $now) - waiter left running, re-run"
                    exit 5 ;;
                esac
                kill -TERM "$sp" 2>/dev/null || true
                for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$sp" 2>/dev/null || break; sleep 0.2; done
                if kill -0 "$sp" 2>/dev/null; then
                    kill -KILL "$sp" 2>/dev/null || true
                    sleep 0.2
                fi
                if kill -0 "$sp" 2>/dev/null; then
                    err "wrap refused: descendant $sp of the chief-wait waiter survived TERM and KILL - waiter left running, re-run once it exits"
                    exit 5
                fi
            done <<EOS
$subs
EOS
            kill -TERM "$pid" 2>/dev/null || true
        fi
    done
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        src=0; sub=$(bash "${WRAP_SUBTREE_CHECK_BIN:-$HERE/../wrap-subtree-check.sh}" 2>&1) || src=$?
        [ "$src" -ne 0 ] || return 0
        sleep 0.5
    done
    printf '%s\n' "$sub" >&2
    err "wrap refused: processes are still alive after stopping the chief-wait waiter (above) - re-run once they exit"
    exit 5
}

check_handoff_items_owed() {
    local unowed known check_ids=1
    [ -e "$1" ] || [ -L "$1" ] || return 0
    [ -f "$1" ] && [ -r "$1" ] || { err "refusing to hand over: cannot read $1"; return 1; }
    if known="$(bash "$HERE/../chief-kit/owe.sh" list --bucket "$2" --all)"; then
        known="$(printf '%s\n' "$known" | cut -f1 | tr '\n' ' ')"
    else
        check_ids=0
        err "warning: the owed ledger $2/owed.jsonl is unreadable: a HANDOFF item's o<N> is not checked against it"
    fi
    unowed="$(KNOWN=" $known " CHECK_IDS="$check_ids" awk '
        function covered(s,   t, id) {
            t = tolower(s)
            if (t ~ /\(closed\)[ \t.]*$/) return 1
            while (match(t, /(^|[^a-z0-9_])o[1-9][0-9]*([^a-z0-9_]|$)/)) {
                id = substr(t, RSTART, RLENGTH); gsub(/[^o0-9]/, "", id)
                if (ENVIRON["CHECK_IDS"] != 1 || index(ENVIRON["KNOWN"], " " id " ")) return 1
                t = substr(t, RSTART + RLENGTH - 1)
            }
            return 0
        }
        function flush() { if (num != "" && !covered(item)) printf "  item %s: %s\n", num, substr(first, 1, 160); num = "" }
        /^[ \t]*(\*\*)?[0-9]+[.):](\*\*)?[ \t]/ { flush(); match($0, /^[ \t]*/); ind = RLENGTH; first = $0; sub(/^[ \t]*(\*\*)?/, "", first); num = first; sub(/[^0-9].*/, "", num); sub(/^[0-9]+[.):](\*\*)?[ \t]+/, "", first); item = first; next }
        /^[ \t]*$/ || /^#/ { flush(); next }
        /^[ \t]*[-*+][ \t]/ { match($0, /^[ \t]*/); if (RLENGTH <= ind) { flush(); next } }
        num != "" { item = item " " $0 }
        END { flush() }' "$1")" || { err "refusing to hand over: cannot read $1"; return 1; }
    [ -n "$unowed" ] || return 0
    err "refusing to hand over: a numbered item of $1 carries no (closed) mark and no owed-row id (o<N>) that $2/owed.jsonl holds:"
    printf '%s\n' "$unowed" >&2
    err "  write a row for each, put the o<N> it prints in the item (or mark it (closed)), and retry: bash $HERE/../chief-kit/owe.sh add --bucket $2 --chief <letter> --kind ticket|proof|ruling|step --text \"<the item>\""
    return 1
}

cmd_wrap() {
    if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
        echo "usage: chief.sh wrap <chief-doc> <release-token> [<text>]" >&2
        exit 1
    fi
    local doc="$1" token="$2" text="${3:-handed over}" out rc=0
    out=$(bash "${LIVE_SUBAGENTS_BIN:-$HERE/../chief-kit/live-subagents.sh}" 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$out" >&2
        if [ "$rc" -eq 1 ]; then
            err "wrap refused: this session has live subagents (above) - wait for their results, then re-run"
        else
            err "wrap refused: cannot prove this session has no live subagents (above) - run it from the console's own session"
        fi
        exit 4
    fi
    check_handoff_items_owed "${doc%.md}-HANDOFF.md" "$(dirname "$doc")" || exit 11
    bash "$HERE/../queue-lock.sh" heartbeat "$doc" "$token" >/dev/null || exit 1
    wrap_subtree_gate
    bash "$HERE/../chief-kit/append-results.sh" "$doc" "WRAPPED — $text" || exit 1
    bash "$HERE/../queue-lock.sh" release "$doc" "$token" || exit 1
}

judge_calls_now() {
    local out rc=0
    out=$(bash "$HERE/../chief-kit/live-subagents.sh" 2>&1) || rc=$?
    case "$rc" in
        0) echo "none running" ;;
        1) printf '%s\n' "$out" | sed -n 's/^LIVE-SUBAGENT /- /p' ;;
        *) echo "unavailable ($(printf '%s\n' "$out" | head -n 1))" ;;
    esac
}

verdict_written_since_dispatch() {
    local qid_dir="$1" dispatch_meta="$2" f
    for f in "$qid_dir"/*.md; do
        [ -f "$f" ] && ! [ "$dispatch_meta" -nt "$f" ] && return 0
    done
    return 1
}

judges_owed_now() {
    local sid="${CLAUDE_CODE_SESSION_ID:-}" projects="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
    local vdir meta fields atype desc aid qid n=0 parent=""
    case "$sid" in
        [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
        *) echo "JUDGE-OWED: unavailable (no session id)"; return 0 ;;
    esac
    for meta in "$projects"/*/"$sid".jsonl; do
        [ -f "$meta" ] || continue
        [ -z "$parent" ] || { echo "JUDGE-OWED: unavailable (more than one transcript for session $sid)"; return 0; }
        parent="$meta"
    done
    [ -n "$parent" ] || { echo "JUDGE-OWED: unavailable (no transcript for session $sid under $projects)"; return 0; }
    vdir="$(. "$HERE/../../lib/go-gate.sh" && r="$(go_resolve_root "$repo")" && s="$(go_verdict_scope "$repo")" && printf '%s/%s/verdicts' "$r" "$s")" \
        || { echo "JUDGE-OWED: unavailable (cannot resolve the verdicts directory for $repo)"; return 0; }
    for meta in "${parent%.jsonl}"/subagents/agent-*.meta.json; do
        [ -f "$meta" ] || continue
        # swallow-ok: a failed read prints the unavailable line below, never a value
        fields="$(jq -r '[.agentType // "", .description // ""] | @tsv' "$meta" 2>/dev/null)" \
            || { echo "JUDGE-OWED: unavailable (unreadable registry entry $meta)"; return 0; }
        IFS="$(printf '\t')" read -r atype desc <<EOF_META
$fields
EOF_META
        [ "$atype" = judge-ro ] || continue
        aid="$(basename "$meta" .meta.json)"; aid="${aid#agent-}"
        qid="$(printf '%s\n' "$desc" | sed -n 's/^Judge \([A-Za-z0-9][A-Za-z0-9._-]*\) on [A-Z][A-Z0-9]*-[0-9][0-9]*$/\1/p')"
        if [ -z "$qid" ]; then
            printf 'JUDGE-OWED unknown (%s: %s) — brief: %s\n' "$aid" "$desc" "${meta%.meta.json}.jsonl"
            n=$((n + 1))
            continue
        fi
        verdict_written_since_dispatch "$vdir/$qid" "$meta" && continue
        printf 'JUDGE-OWED %s — %s — brief: %s\n' "$qid" "$desc" "${meta%.meta.json}.jsonl"
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || echo "JUDGE-OWED: none"
}

repoint_resume_rows() {
    local m="$1" doc sib cur docs moved=""
    cur="$(cat "$m")" || return 0
    docs="$(jq -r "$JQ_W"'W[]? | objects | .doc // empty' "$m" 2>/dev/null)" || return 0  # swallow-ok: an unreadable manifest has no row to re-point; the copy stays as it was
    while IFS= read -r doc; do
        case "$doc" in *-RESUME.md) ;; *) continue ;; esac
        sib="${doc%-RESUME.md}.md"
        [ -f "$doc" ] && [ -f "$sib" ] && [ "$sib" -nt "$doc" ] || continue
        [ -z "$(worker_tail_status "$doc")" ] && [ -n "$(worker_tail_status "$sib")" ] || continue
        cur="$(printf '%s\n' "$cur" | jq --arg d "$doc" --arg s "$sib" --arg l "$(worker_label "$sib")" \
            '.workers |= map(if (type == "object") and .doc == $d then .doc = $s | .label = $l else . end)')" \
            || { err "warning: could not re-point $doc to $sib in $m"; return 0; }
        moved=1
    done <<EOF
$docs
EOF
    [ -n "$moved" ] || return 0
    { printf '%s\n' "$cur" > "$m.tmp" && mv -f "$m.tmp" "$m"; } || err "warning: could not rewrite $m"
}

wrapped_open_prs_section() {
    local doc="$1" manifest="${1%.md}.fleet.json" facts="$HERE/../chief-kit/handoff-facts.sh"
    local open rows label ldoc n found=0 mtime lookup_failed=""
    printf '## Wrapped with open PR\n\n'
    printf 'The successor dispositions each entry below (relaunch, GO or close) BEFORE its first dispatch.\n\n'
    open="$(bash "$facts" prs "$doc" --repo "$repo" 2>/dev/null | sed -n 's/^#\([0-9][0-9]*\) .*/\1/p')" || { open=""; lookup_failed=1; }
    if [ -f "$manifest" ] && [ -n "$open" ] && rows="$(jq -r "$JQ_W"'W[] | "\(.label)\t\(.doc)"' "$manifest" 2>/dev/null)"; then
        while IFS="$(printf '\t')" read -r label ldoc; do
            [ -f "$ldoc" ] || continue
            [ "$(worker_tail_status "$ldoc")" = WRAPPED ] || continue
            # shellcheck disable=SC2013 # the words are bare digits
            for n in $(grep -oE '(READY|PR|#)[ #]*[0-9]+' "$ldoc" | grep -oE '[0-9]+$' | sort -u); do
                grep -qx "$n" < <(printf '%s\n' "$open") || continue
                mtime="$(date -r "$ldoc" '+%Y-%m-%d %H:%M' 2>/dev/null)" || mtime="unknown"
                printf -- '- PR #%s (%s), orphan since %s: %s\n' "$n" "$label" "$mtime" "$ldoc"
                found=1
            done
        done <<EOF_ROWS
$rows
EOF_ROWS
    fi
    if [ -n "$lookup_failed" ]; then
        printf 'unknown — the open-PR lookup failed, so check the open PRs against the WRAPPED workers by hand.\n'
    elif [ "$found" -ne 1 ]; then
        printf 'none — no WRAPPED worker in the fleet manifest names a PR that is still open.\n'
    fi
}

cmd_overflow() {
    local doc dir files
    { [ "${1:-}" = --doc ] && [ -n "${2:-}" ]; } || { echo "usage: chief.sh overflow --doc <chief doc>" >&2; exit 1; }
    doc="$2"
    [ -f "$doc" ] || { echo "console: no chief doc $doc" >&2; exit 1; }
    dir="$(dirname "$doc")"
    files="$(ls -1t "$dir"/specs/decisions/chief-history-*.md "$dir"/specs/history/chief-live-state-*.md 2>/dev/null || :)"  # swallow-ok: no history file lists nothing
    [ -n "$files" ] || { echo "no queue segments were shortened, moved or pruned beside $doc"; return 0; }
    # shellcheck disable=SC2016
    printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 awk '
        FNR == 1 { on = 0 }
        /^#+ / { on = ($0 ~ /^## queue: / || $0 ~ /^# Live state pruned by queue-prune\.sh/); if (on) { print ""; print $0; print "(" FILENAME ")" } next }
        on && NF && !seen[$0]++ { print }'
}

CMD="${1:-}"
case "$CMD" in
    -h|--help) usage; exit 0 ;;
    wrap) shift; cmd_wrap "$@"; exit 0 ;;
    overflow) shift; cmd_overflow "$@"; exit 0 ;;
    new|next|start|recover) shift ;;
    "") usage >&2; exit 1 ;;
    *) err "unknown command: $CMD"; usage >&2; exit 1 ;;
esac

NAME="chief"
NAME_GIVEN=0
RELAY_ON_LIVE=1
DRY_RUN=0
MODEL=""
CONTEXT=""
CONTEXT_GIVEN=0
BUCKET=""
BUCKET_GIVEN=0
PREFIX=""
PROJECT_ARG=""
PROJECT_GIVEN=0
DOC_ARG=""
DATE_ARG=""
REASON=""
DATE_GIVEN=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --name)
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            NAME="$2"; NAME_GIVEN=1; shift 2 ;;
        --name=*)
            NAME="${1#--name=}"; NAME_GIVEN=1; shift ;;
        --doc)
            case "$CMD" in next|start|recover) ;; *) err "--doc is only valid for 'next', 'start', or 'recover'"; usage >&2; exit 1 ;; esac
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            DOC_ARG="$2"; shift 2 ;;
        --doc=*)
            case "$CMD" in next|start|recover) ;; *) err "--doc is only valid for 'next', 'start', or 'recover'"; usage >&2; exit 1 ;; esac
            DOC_ARG="${1#--doc=}"; shift ;;
        --date)
            case "$CMD" in next|recover) ;; *) err "--date is only valid for 'next' or 'recover'"; usage >&2; exit 1 ;; esac
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            DATE_ARG="$2"; DATE_GIVEN=1; shift 2 ;;
        --date=*)
            case "$CMD" in next|recover) ;; *) err "--date is only valid for 'next' or 'recover'"; usage >&2; exit 1 ;; esac
            DATE_ARG="${1#--date=}"; DATE_GIVEN=1; shift ;;
        --reason)
            [ "$CMD" = next ] || { err "--reason is only valid for 'next'"; usage >&2; exit 1; }
            [ "$#" -ge 2 ] || { usage >&2; exit 1; }
            REASON="$2"; shift 2 ;;
        --relay-on-live)
            [ "$CMD" = next ] || { err "--relay-on-live is only valid for 'next'"; usage >&2; exit 1; }
            RELAY_ON_LIVE=1; shift ;;
        --no-relay-on-live)
            [ "$CMD" = next ] || { err "--no-relay-on-live is only valid for 'next'"; usage >&2; exit 1; }
            RELAY_ON_LIVE=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --model) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; MODEL="$2"; shift 2 ;;
        --model=*) MODEL="${1#--model=}"; shift ;;
        --context)
            if [ "$#" -lt 2 ] || ! chief_context_valid "$2"; then
                err "--context must be 1m or standard"; exit 2
            fi
            CONTEXT="$2"; CONTEXT_GIVEN=1; shift 2 ;;
        --context=*)
            CONTEXT="${1#--context=}"
            chief_context_valid "$CONTEXT" || { err "--context must be 1m or standard"; exit 2; }
            CONTEXT_GIVEN=1; shift ;;
        --bucket) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; BUCKET="$2"; BUCKET_GIVEN=1; shift 2 ;;
        --bucket=*) BUCKET="${1#--bucket=}"; BUCKET_GIVEN=1; shift ;;
        --prefix) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; PREFIX="$2"; shift 2 ;;
        --prefix=*) PREFIX="${1#--prefix=}"; shift ;;
        --project) [ "$#" -ge 2 ] || { usage >&2; exit 1; }; PROJECT_ARG="$2"; PROJECT_GIVEN=1; shift 2 ;;
        --project=*) PROJECT_ARG="${1#--project=}"; PROJECT_GIVEN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) err "unknown arg: $1"; usage >&2; exit 1 ;;
        *)
            if [ "$CMD" = start ] || [ "$CMD" = recover ]; then
                [ -z "$DOC_ARG" ] || { err "unexpected extra arg: $1"; usage >&2; exit 1; }
                DOC_ARG="$1"; shift
            else
                err "unknown arg: $1"; usage >&2; exit 1
            fi ;;
    esac
done

[ "$DRY_RUN" -ne 1 ] || export SUBAGENT_CAPS_LAZY=1
# shellcheck source=../../lib/subagent-caps.sh
. "$HERE/../../lib/subagent-caps.sh"
CHIEF_LAUNCH_ENV="env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN -u CLAUDE_JOB_DIR -u NO_COLOR ${SUBAGENT_CAPS_ENV[*]} CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1"

if ! root="$(handover_root)"; then
    err "set HANDOVER_DIR or run /handover-setup."
    exit 2
fi
if ! slug="$(cd "$HERE/../../.." && git_env_scrub && user_slug)"; then
    err "cannot resolve USER_SLUG. Set USER_SLUG or configure your forge login / git user.name."
    exit 2
fi
repo="$(resolve_repo)"

if { [ "$CMD" = next ] || [ "$CMD" = recover ]; } && [ -z "$PROJECT_ARG" ] && [ -z "$DOC_ARG" ] && [ -z "${CHIEF_DOC:-}" ] && [ -z "$BUCKET" ] && [ -z "${CHIEF_BUCKET:-}" ] && [ -z "$PREFIX" ]; then
    _auto_name="$(slugify "$NAME")"
    if [ -n "$_auto_name" ]; then
        _auto_newest="" _auto_newest_key=""
        for _auto_cand in "$root/$slug/"*/*"-nextleg-"*"-${_auto_name}.md"; do
            [ -f "$_auto_cand" ] || continue
            _auto_base="${_auto_cand##*/}"
            _auto_stem="${_auto_base%.md}"
            _auto_prefix_part="${_auto_stem%-"$_auto_name"}"
            [ "$_auto_prefix_part" = "$_auto_stem" ] && continue
            if [[ "$_auto_prefix_part" =~ ^[A-Z0-9]+-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})$ ]]; then
                _auto_cdate="${BASH_REMATCH[1]}"
                _auto_cletter="${BASH_REMATCH[2]}"
            else
                continue
            fi
            letter_key "$_auto_cdate" "$_auto_cletter"; _auto_key="$REPLY"
            if [ -z "$_auto_newest_key" ] || [[ "$_auto_key" > "$_auto_newest_key" ]]; then
                _auto_newest_key="$_auto_key"
                _auto_newest="$_auto_cand"
            fi
        done
        if [ "$NAME_GIVEN" -ne 1 ]; then
            _auto_newer=""
            for _auto_cand in "$root/$slug/"*/*"-nextleg-"*.md; do
                [ -f "$_auto_cand" ] || continue
                _auto_stem="${_auto_cand##*/}"; _auto_stem="${_auto_stem%.md}"
                case "$_auto_stem" in *HANDOFF*|*LINEAGE*) continue ;; esac
                if [[ "$_auto_stem" =~ ^[A-Z0-9]+-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})-.+$ ]]; then
                    letter_key "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; _auto_key="$REPLY"
                else
                    continue
                fi
                if [ -z "$_auto_newest_key" ] || [[ "$_auto_key" > "$_auto_newest_key" ]]; then
                    _auto_newer="${_auto_newer}${_auto_key} ${_auto_cand}"$'\n'
                fi
            done
            if [ -n "$_auto_newer" ]; then
                err "the newest nextleg doc under $root/$slug is not named '$_auto_name', so a bare next would take an older chain; pass --name or --doc. Newer candidates:"
                printf '%s' "$_auto_newer" | sort -r | head -n 5 | sed 's/^[^ ]* /  /' >&2
                exit 1
            fi
        fi
        [ -n "$_auto_newest" ] && DOC_ARG="$_auto_newest"
        unset _auto_cand _auto_base _auto_stem _auto_prefix_part _auto_cdate _auto_cletter _auto_key _auto_newest _auto_newest_key _auto_newer
    fi
    unset _auto_name
fi

if { [ "$CMD" = next ] || [ "$CMD" = start ] || [ "$CMD" = recover ]; } && { [ -z "$PROJECT_ARG" ] || [ -z "$BUCKET" ]; }; then
    _predecessor_doc_early="${DOC_ARG:-${CHIEF_DOC:-}}"
    if [ -n "$_predecessor_doc_early" ] && [ -f "$_predecessor_doc_early" ]; then
        if [ -z "$PROJECT_ARG" ]; then
            # shellcheck disable=SC2016  # single-quoted sed pattern; no expansion wanted
            _predecessor_project_early="$(sed -n 's/.*The project this console is FOR is \*\*`\([^`]*\)`\*\*.*/\1/p' "$_predecessor_doc_early" | head -n1)"
            case "$_predecessor_project_early" in
                ''|none*) _predecessor_project_early="" ;;
            esac
            if [ -n "$_predecessor_project_early" ]; then
                case "$_predecessor_project_early" in
                    /*) [ -d "$_predecessor_project_early" ] || _predecessor_project_bad=1 ;;
                    *) _predecessor_project_bad=1 ;;
                esac
                if [ -n "${_predecessor_project_bad:-}" ]; then
                    err "--project must be an existing directory, got '$_predecessor_project_early'"
                    err "(recorded as the project in the predecessor doc $_predecessor_doc_early)"
                    exit 1
                fi
                PROJECT_ARG="$_predecessor_project_early"
            fi
        fi
        if [ "$PROJECT_GIVEN" -ne 1 ] && [ -z "$BUCKET" ] && { [ "$CMD" = start ] || [ "$CMD" = recover ]; }; then
            _bt="$(printf '\140')"
            _predecessor_bucket_early="$(sed -n "s/.*bucket \*\*${_bt}\([^${_bt}]*\)${_bt}\*\*.*/\1/p" "$_predecessor_doc_early" | head -n1)"
            [ -z "$_predecessor_bucket_early" ] || BUCKET="$_predecessor_bucket_early"
            unset _bt
        fi
    fi
    unset _predecessor_doc_early _predecessor_project_early _predecessor_bucket_early
fi
project_dir=""
if [ -n "$PROJECT_ARG" ]; then
    [ -d "$PROJECT_ARG" ] || { err "--project must be an existing directory, got '$PROJECT_ARG'"; exit 1; }
    project_canon="$(cd "$PROJECT_ARG" && pwd -P)"
    if [ "$project_canon" != "$repo" ]; then
        project_dir="$project_canon"
    fi
fi
enforce_project_launch_guard() {
    local pdir="$1" _lg_rc=0 _lg_reason="" _lg_name _lg_phys
    _lg_reason="$(bash "$HERE/../../lib/launch-guard-check.sh" "$pdir")" || _lg_rc=$?
    if [ "$_lg_rc" -ne 0 ]; then
        case "$_lg_rc" in
            1) ;;
            2) _lg_reason="folder cannot be resolved" ;;
            *) _lg_reason="launch-guard-check failed (rc $_lg_rc)" ;;
        esac
        _lg_name="$(basename "$pdir")"
        _lg_phys="$(cd -P -- "$pdir" 2>/dev/null && pwd -P)" || _lg_phys="$pdir"  # swallow-ok: an unresolvable folder is named raw in the message
        if [ "${UNGUARDED_LAUNCH_OK:-}" = "1" ]; then
            echo "WARN unguarded launch of $_lg_name in $_lg_phys ($_lg_reason; UNGUARDED_LAUNCH_OK=1)" >&2
        else
            echo "chief: refusing to launch $_lg_name: $_lg_phys does not load the himmel guard hooks ($_lg_reason). Launch from a himmel checkout or worktree, give himmel the project (himmelctl migrate-scopes --adopt <dir>, or adopt it at project scope), or set UNGUARDED_LAUNCH_OK=1 in the launching shell to launch it unguarded." >&2
            exit 18
        fi
    fi
}

inherit_project_from_doc() {
    local src_doc="$1" _p="" _bt _p_canon
    [ -f "$src_doc" ] || return 0
    _bt="$(printf '\140')"
    _p="$(sed -n "s/.*The project this console is FOR is \*\*${_bt}\([^${_bt}]*\)${_bt}\*\*.*/\1/p" "$src_doc" | head -n1)"
    case "$_p" in
        ''|none*) return 0 ;;
    esac
    case "$_p" in
        /*) [ -d "$_p" ] || { err "--project must be an existing directory, got '$_p'"; err "(recorded as the project in the predecessor doc $src_doc)"; exit 1; } ;;
        *) err "--project must be an existing directory, got '$_p'"; err "(recorded as the project in the predecessor doc $src_doc)"; exit 1 ;;
    esac
    _p_canon="$(cd "$_p" && pwd -P)"
    if [ "$_p_canon" != "$repo" ]; then
        project_dir="$_p_canon"
        enforce_project_launch_guard "$project_dir"
        project_doc_value="$project_dir"
    fi
}

if [ -n "$project_dir" ]; then
    enforce_project_launch_guard "$project_dir"
fi
project_doc_value="none — this console runs in the himmel checkout itself"
[ -n "$project_dir" ] && project_doc_value="$project_dir"

registry_lookup_for_project() {
    local dir="$1" reg rr_canon bn_slug out rc
    reg="${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
    [ -f "$reg" ] || return 1
    # shellcheck disable=SC1003  # '\\' is a literal backslash for tr, not a quote escape
    rr_canon="$(printf '%s' "$dir" | tr '\\' '/' | sed 's:/*$::' | tr '[:upper:]' '[:lower:]')"
    bn_slug="$(slugify "$(basename "$dir")")"
    out="$(REG="$reg" RR="$rr_canon" BN="$bn_slug" node -e '
        const fs = require("fs"), e = process.env;
        let j;
        try { j = JSON.parse(fs.readFileSync(e.REG, "utf8")); } catch (err) { process.exit(2); }
        const repos = (j && j.repos) || {};
        const norm = p => String(p || "").replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase();
        for (const k of Object.keys(repos)) {
            if (norm(repos[k].path) === e.RR) {
                process.stdout.write([k, repos[k].jira_project || ""].join("\t"));
                process.exit(0);
            }
        }
        // A key-NAME or ALIAS match (no path confirmation) is only a
        // coincidence unless it is the registered projects own path too --
        // checked above and already returned. Treat it as a collision, not a
        // match: an unrelated project sharing a basename (a repo named
        // himmel, internal or docs at another path) must not silently inherit
        // another projects bucket/prefix.
        const display = p => String(p || "").replace(/\\/g, "/").replace(/\/+$/, "");
        for (const k of Object.keys(repos)) {
            const aliases = (repos[k].aliases || []).map(a => String(a).toLowerCase());
            if (k.toLowerCase() === e.BN || aliases.includes(e.BN)) {
                process.stdout.write([k, display(repos[k].path)].join("\t"));
                process.exit(3);
            }
        }
        process.exit(1);
    ')"
    rc=$?
    printf '%s' "$out"
    return "$rc"
}
project_registry_key=""
project_registry_jira=""
if [ -n "$project_dir" ]; then
    if _reg_match="$(registry_lookup_for_project "$project_dir")"; then
        _reg_rc=0
    else
        _reg_rc=$?
    fi
    case "$_reg_rc" in
        0)
            project_registry_key="${_reg_match%%$'\t'*}"
            project_registry_jira="${_reg_match#*$'\t'}"
            ;;
        2)
            err "handover registry unreadable (${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json})"
            exit 2
            ;;
        3)
            if [ -z "$BUCKET" ]; then
                err "resolved bucket '$(slugify "$(basename "$project_dir")")' for --project '$project_dir' collides with the registered project at '${_reg_match#*$'\t'}' — pass --bucket to disambiguate, or register this path: /handover register"
                exit 1
            fi
            ;;
        *)
            err "'$project_dir' is not in the handover registry — using its basename for bucket/prefix. Register it for stable naming: /handover register"
            ;;
    esac
fi

if [ -n "$BUCKET" ]; then
    bucket="$(slugify "$BUCKET")"
elif [ -n "${CHIEF_BUCKET:-}" ]; then
    bucket="$(slugify "$CHIEF_BUCKET")"
elif [ -n "$project_registry_key" ]; then
    bucket="$(slugify "$project_registry_key")"
elif [ -n "$project_dir" ]; then
    bucket="$(slugify "$(basename "$project_dir")")"
else
    bucket="$(slugify "$(basename "$repo")")"
fi
if [ -z "$bucket" ]; then
    err "resolved --bucket is empty after slugifying — pass an explicit --bucket with at least one alphanumeric character"
    exit 1
fi
if [ -n "$PREFIX" ]; then
    prefix="$PREFIX"
    prefix_source="--prefix"
elif [ -n "$project_registry_jira" ]; then
    prefix="$project_registry_jira"
    prefix_source="registry jira_project"
elif [ -z "$project_dir" ] && [ -n "${JIRA_PROJECT_KEY:-}" ]; then
    prefix="$JIRA_PROJECT_KEY"
    prefix_source="JIRA_PROJECT_KEY"
else
    prefix="$(printf '%s' "$bucket" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9')"
    prefix_source="derived from --bucket"
fi
case "$prefix" in
    ''|*[!A-Z0-9]*)
        err "resolved prefix ($prefix_source) must be non-empty uppercase alphanumeric (A-Z0-9), got '$prefix'"
        exit 1
        ;;
esac
if { [ "$CMD" = next ] || [ "$CMD" = recover ]; } && [ "$NAME_GIVEN" -ne 1 ]; then
    _doc_for_name="${DOC_ARG:-${CHIEF_DOC:-}}"
    if [ -n "$_doc_for_name" ]; then
        _stem_for_name="$(basename "$_doc_for_name")"
        _stem_for_name="${_stem_for_name%.md}"
        if [[ "$_stem_for_name" =~ ^[A-Z0-9]+-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2}[A-Z]{1,2}-(.+)$ ]]; then
            NAME="${BASH_REMATCH[1]}"
        fi
    fi
fi

name="$(slugify "$NAME")"
if [ -z "$name" ]; then
    err "--name resolved to an empty slug (got '$NAME')"
    exit 1
fi
case "$name" in
    chief|*-chief) ;;
    *)
        err "--name '$NAME' (slug '$name') must be 'chief' or end in '-chief' (the chief guards key on that suffix)"
        exit 1 ;;
esac
date="$(date +%F)"
successor_date="$date"
if [ "$DATE_GIVEN" -eq 1 ]; then
    case "$DATE_ARG" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
            _date_round_trip="$(date -d "$DATE_ARG" +%F 2>/dev/null)" || _date_round_trip="$(date -j -f %Y-%m-%d "$DATE_ARG" +%F 2>/dev/null)" || _date_round_trip=""
            [ "$_date_round_trip" = "$DATE_ARG" ] || { err "--date must be a real calendar date, got '$DATE_ARG'"; usage >&2; exit 2; }
            successor_date="$DATE_ARG"
            ;;
        *) err "--date must be YYYY-MM-DD, got '$DATE_ARG'"; usage >&2; exit 2 ;;
    esac
fi
state_dir="$root/$slug/$bucket"
if [ -n "${MODEL:-}" ]; then
    model="$MODEL"
elif [ -n "${CHIEF_MODEL:-}" ]; then
    model="$CHIEF_MODEL"
elif ! model="$(node "$HERE/../../lanes/route.mjs" ask --kind chief --no-lanes 2>/dev/null | jq -er 'select(.refusal == null) | .model | strings' 2>/dev/null)" || [ -z "$model" ]; then  # swallow-ok: no route refuses the launch on the next line
    err "scripts/lanes/route.mjs gave no route for kind chief, so this chief has no model; fix the router, or pass --model <name> (or CHIEF_MODEL) to launch on a named model"
    exit 2
fi
fill_percent="${CHIEF_FILL_PERCENT:-45}"
if [ "$CONTEXT_GIVEN" -eq 1 ]; then
    CHIEF_CONTEXT_RESOLVED_MODE="$CONTEXT"
else
    chief_context_default 1 "${CHIEF_CONTEXT:-}"
fi
console_autocompact="$(chief_context_autocompact "$CHIEF_CONTEXT_RESOLVED_MODE")"
launch_model="$(chief_context_strip_1m_suffix "$model")"
if [ "$CHIEF_CONTEXT_RESOLVED_MODE" = 1m ] && ! chief_context_model_is_fable "$launch_model" \
    && chief_context_model_takes_1m_suffix "$launch_model"; then
    launch_model="${launch_model}[1m]"
fi
claude_floor_gate chief.sh 1 claude || exit 2

launch_cmd() {
    local console_settings
    console_settings=$(bash "$HERE/../../lanes/profile-settings.sh" chief) \
        || { err "the console plugin profile did not resolve; refusing to print a full-plugin-set console launch"; exit 2; }
    local console_mcp mcp_flags=""
    console_mcp=$(bash "$HERE/../../lanes/profile-settings.sh" chief --mcp-config) \
        || { err "the console MCP allowlist did not resolve; refusing to print a console launch with every user-level MCP server"; exit 2; }
    [ -z "$console_mcp" ] || mcp_flags="$(printf -- '--mcp-config %q --strict-mcp-config ' "$console_mcp")"
    local chief_brief
    chief_brief="$(cd "$HERE/../../.." && pwd)/docs/handover/chief-adhd-brief.md"
    [ -f "$chief_brief" ] || { err "the chief brief $chief_brief is missing; refusing to print a chief launch without it"; exit 2; }
    local claude_cmd
    # launch-guard-ok: printed hint, not an exec
    claude_cmd="$(printf '%s claude --settings %q --model %q %s--append-system-prompt-file %q --autocompact %s -n %s "load %s and continue"' \
        "$CHIEF_LAUNCH_ENV" "$console_settings" "$launch_model" "$mcp_flags" "$chief_brief" "$console_autocompact" "$1" "$2")"
    local bus_opt=0
    console_bus_opted_in || bus_opt=$?
    [ "$bus_opt" -ne 2 ] || err "WARN the console bus profile probe failed ($bus_probe_out); the printed console line runs claude unbound"
    if [ "$bus_opt" -eq 0 ]; then
        local bus_exec
        bus_exec="$(printf 'bash %q %q ' "$HERE/chief-bus-exec.sh" "$1")"
        [ -z "$CHIEF_BUS_PREDECESSOR" ] || bus_exec+="$(printf -- '--predecessor %q ' "$CHIEF_BUS_PREDECESSOR")"
        claude_cmd="$(printf 'if [ -f %q ]; then %s-- %s; else %s; fi' "$HERE/chief-bus-exec.sh" "$bus_exec" "$claude_cmd" "$claude_cmd")"
    fi
    printf 'cd %q && { bash %q %s %s %s %s; %s; }' \
        "$repo" "$HERE/record-launch.sh" "$1" "$CHIEF_CONTEXT_RESOLVED_MODE" "$(chief_context_source_label "$CONTEXT_GIVEN")" "$console_autocompact" \
        "$claude_cmd"
}



_console_group_or_world_writable() {
    local mode
    mode=$(stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$mode" ] || return 0
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*) return 0 ;;
        *) return 1 ;;
    esac
}

if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ -O "$XDG_RUNTIME_DIR" ] \
    && ! _console_group_or_world_writable "$XDG_RUNTIME_DIR"; then
    _console_default_workdir="$XDG_RUNTIME_DIR/himmel-chief"
else
    _console_default_workdir="${TMPDIR:-/tmp}/himmel-chief-$(id -u)"
fi
workdir="${CHIEF_WORK_DIR:-$_console_default_workdir}"

_console_dir_component_unsafe() {
    local owner
    owner=$(stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$owner" ] || return 0
    if [ "$owner" != "0" ] && [ "$owner" != "$(id -u)" ]; then
        return 0
    fi
    local mode
    mode=$(stat -c %a "$1" 2>/dev/null || stat -f %Mp%Lp "$1" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    [ -n "$mode" ] || return 0
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*) : ;;
        *) return 1 ;;
    esac
    local sticky=0
    if [ "${#mode}" -ge 4 ]; then
        case "${mode:0:1}" in
            1|3|5|7) sticky=1 ;;
        esac
    fi
    [ "$sticky" -eq 1 ] && return 1
    return 0
}
_console_ancestor_unsafe() {
    local d="$1" prev=""
    while [ "$d" != "$prev" ]; do
        if [ -d "$d" ] && _console_dir_component_unsafe "$d"; then
            return 0
        fi
        prev="$d"
        d="$(dirname "$d")"
    done
    return 1
}
_console_workdir_abs="$(_arm_realpath "$workdir")"
_console_workdir_parent="$(dirname "$_console_workdir_abs")"
if _console_ancestor_unsafe "$_console_workdir_parent"; then
    err "refusing to use work dir '$workdir' — its parent directory '$_console_workdir_parent' (or an ancestor of it) is group- or world-writable without adequate sticky-bit/ownership protection, so another local user could replace it out from under this process"
    exit 3
fi
if [ -L "$workdir" ]; then
    err "refusing to use work dir '$workdir' — it is a SYMLINK, so this process does not control what it actually resolves to"
    exit 3
fi
workdir="$_console_workdir_abs"

_console_mkdir_chain_safe() {
    local target="$1" prefix="$1" p
    local -a missing=()
    while [ ! -e "$prefix" ]; do
        missing=("$prefix" ${missing[@]+"${missing[@]}"})
        prefix="$(dirname "$prefix")"
        [ "$prefix" = "/" ] && break
    done
    if _console_ancestor_unsafe "$prefix"; then
        err "refusing to use work dir '$target' — its ancestor '$prefix' (or one above it) is unsafe, and appeared after the initial check ran"
        exit 3
    fi
    for p in ${missing[@]+"${missing[@]}"}; do
        # shellcheck disable=SC2174
        if ! mkdir -m 0700 "$p" 2>/dev/null; then
            if [ -L "$p" ] || [ ! -d "$p" ] || _console_dir_component_unsafe "$p"; then
                err "refusing to use work dir '$target' — could not safely create ancestor '$p': it was raced into existence by something this process does not control"
                exit 3
            fi
        fi
    done
}
console_workdir_ensure() {
    local d="$1"
    if [ ! -e "$d" ] && [ ! -L "$d" ]; then
        _console_mkdir_chain_safe "$d"
    fi
    if [ -L "$d" ]; then
        err "refusing to use work dir '$d' — it is a SYMLINK, so this process does not control what it actually resolves to"
        exit 3
    fi
    if [ ! -d "$d" ]; then
        err "refusing to use work dir '$d' — it is not a directory"
        exit 3
    fi
    if [ ! -O "$d" ]; then
        err "refusing to use work dir '$d' — it is not owned by this user"
        exit 3
    fi
    local mode
    mode=$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d" 2>/dev/null)  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
    if [ -z "$mode" ]; then
        err "refusing to use work dir '$d' — could not read its permission bits"
        exit 3
    fi
    local oth="${mode: -1}" grp="${mode%?}"
    grp="${grp: -1}"
    case "$oth$grp" in
        *2*|*3*|*6*|*7*)
            err "refusing to use work dir '$d' — it is group- or world-writable"
            exit 3
            ;;
    esac
}
if [ "$DRY_RUN" -ne 1 ] || { [ "$CMD" != start ] && [ "$CMD" != recover ]; }; then
    console_workdir_ensure "$workdir"
fi

template_dir="${CHIEF_TEMPLATE_DIR:-$repo/docs/handover}"
console_template="$template_dir/chief-template.md"
handoff_template="$template_dir/chief-handoff-template.md"
kit="$repo/scripts/handover/chief-kit"
standing_rules_template="$template_dir/standing-rules-template.md"

seed_standing_rules() {
    local f="$state_dir/specs/standing-rules.md" tmp
    { [ -e "$f" ] || [ -L "$f" ]; } && return 0
    [ -f "$standing_rules_template" ] || { err "WARNING missing $standing_rules_template, $f not seeded"; return 0; }
    if ! { mkdir -p "$state_dir/specs" && tmp=$(mktemp "$state_dir/specs/.standing-rules.XXXXXX"); }; then
        err "WARNING could not seed $f"
        return 0
    fi
    if cp "$standing_rules_template" "$tmp" && chmod 644 "$tmp" && ln "$tmp" "$f"; then
        echo "standing-rules: seeded $f"
    elif ! [ -e "$f" ]; then
        err "WARNING could not seed $f"
    fi
    rm -f "$tmp"
}

cmd_new() {
    [ -f "$console_template" ] || { err "missing template $console_template"; exit 2; }

    if [ "$DRY_RUN" -eq 1 ]; then
        local letter
        letter="$(find_free_letter)" || { err "all letters A-Z, AA-ZZ (past ZZ) are taken for today's '$name' console in $state_dir"; exit 1; }
        local doc="$state_dir/${prefix}-nextleg-${date}${letter}-${name}.md"
        local session="${prefix}-nextleg-${date}${letter}-${name}"
        echo "would-doc: $doc"
        echo "would-session: $session"
        echo "would-kit: $kit"
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        launch_line=$(launch_cmd "$session" "$doc") || exit $?
        echo "would-launch: $launch_line"
        return 0
    fi

    mkdir -p "$state_dir"
    seed_standing_rules
    local letter="A" doc create_error claimed=0
    set -C
    while :; do
        doc="$state_dir/${prefix}-nextleg-${date}${letter}-${name}.md"
        if create_error="$( { : > "$doc"; } 2>&1 )"; then
            claimed=1
            break
        fi
        if [ ! -f "$doc" ] && [ ! -L "$doc" ]; then
            set +C
            err "could not create console doc $doc: $create_error"
            exit 1
        fi
        letter="$(next_letter "$letter")" || break
    done
    set +C
    [ "$claimed" -eq 1 ] || { err "all letters A-Z, AA-ZZ (past ZZ) are taken for today's '$name' console in $state_dir"; exit 1; }
    local session="${prefix}-nextleg-${date}${letter}-${name}"
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"

    local launch_rc=0
    launch_line=$(launch_cmd "$session" "$doc") || launch_rc=$?
    if [ "$launch_rc" -ne 0 ]; then
        rm -f "$doc"
        exit "$launch_rc"
    fi

    echo "doc: $doc"
    echo "session: $session"
    echo "kit: $kit"

    local lock_out release_token
    if ! lock_out="$(HANDOVER_DIR="$root" QUEUE_LOCK_ON_BEHALF=1 bash "$repo/scripts/handover/queue-lock.sh" acquire "$doc")"; then
        err "WARNING queue-lock acquire failed for $doc — refusing to launch without the lock (doc left in place)"
        exit 1
    fi
    release_token="$(printf '%s\n' "$lock_out" | sed -n 's/^release-token: //p')"
    release_token="${release_token#\`}"
    release_token="${release_token%\`}"
    if [ -z "$release_token" ]; then
        err "queue-lock acquire for $doc reported success but printed no release-token line — refusing to render a document with an empty or bogus token"
        exit 1
    fi

    render_template "$console_template" "$doc" \
        FLEET_MANIFEST "${doc%.md}.fleet.json" \
        FLEET_MANIFEST_NOTE "none carried (first console of the chain); create it with fleet-manifest.sh add <manifest> <worker doc> --lane <lane>" \
        AZ_FLAGS "--acquire --render-workers --summary \"${doc%.md}.action-zero.txt\"" \
        LETTER "$letter" \
        PREDECESSOR "none — first console of the chain" \
        PREDECESSOR_HANDOFF "none" \
        SESSION_NAME "$session" \
        INBOX "$inbox" \
        HANDOVER_ROOT "$root" \
        STATE_DIR "$state_dir" \
        REPO "$repo" \
        PREFIX "$prefix" \
        BUCKET "$bucket" \
        KIT "$kit" \
        FILL_PERCENT "$fill_percent" \
        RELEASE_TOKEN "$release_token" \
        BOARD_URL "none yet — render it locally at ACTION ZERO step 12" \
        TRACKER_URL "none" \
        CARRIED_LIVE_STATE "epics: none
decisions: none
$(declared_release_line)" \
        CARRIED_DIRECTION "Chain order: none yet (first console of the chain). In work: nothing. Waits on the operator: nothing." \
        MODEL "$model" \
        PROJECT "$project_doc_value"
    rulings_inbox_paragraph "$state_dir" | put_before_direction "$doc" "words handed in"
    doc_budget_report "$doc"

    console_metadata "$inbox"
    printf '%s\n' "$lock_out"

    echo "launch: $launch_line"
}

resolve_predecessor() {
    if [ -n "$DOC_ARG" ]; then
        printf '%s' "$DOC_ARG"
        return 0
    fi
    if [ -n "${CHIEF_DOC:-}" ]; then
        printf '%s' "$CHIEF_DOC"
        return 0
    fi
    local cand best_cand="" best_val=0 base stem letter_part val
    for cand in "$state_dir/${prefix}-nextleg-${date}"*"-${name}.md"; do
        [ -f "$cand" ] || continue
        base="$(basename "$cand")"
        stem="${base%.md}"
        letter_part="${stem%-"$name"}"
        [ "$letter_part" = "$stem" ] && continue
        letter_part="${letter_part#"${prefix}-nextleg-${date}"}"
        case "$letter_part" in
            [A-Z]|[A-Z][A-Z]) ;;
            *) continue ;;
        esac
        val="$(letter_value "$letter_part")"
        if [ "$val" -gt "$best_val" ]; then
            best_val="$val"
            best_cand="$cand"
        fi
    done
    [ -n "$best_cand" ] && { printf '%s' "$best_cand"; return 0; }
    local newest="" newest_key="" prefix_part cdate cletter key
    for cand in "$state_dir/${prefix}-nextleg-"*"-${name}.md"; do
        [ -f "$cand" ] || continue
        base="$(basename "$cand")"
        stem="${base%.md}"
        prefix_part="${stem%-"$name"}"
        [ "$prefix_part" = "$stem" ] && continue
        if [[ "$prefix_part" =~ ^.*-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})$ ]]; then
            cdate="${BASH_REMATCH[1]}"
            cletter="${BASH_REMATCH[2]}"
        else
            continue
        fi
        key="${cdate}-$(printf '%03d' "$(letter_value "$cletter")")"
        if [ -z "$newest_key" ] || [[ "$key" > "$newest_key" ]]; then
            newest_key="$key"
            newest="$cand"
        fi
    done
    [ -n "$newest" ] || return 1
    printf '%s' "$newest"
}

decisions_files_text() {
    local line="$1" dir="$2" f n=0
    while IFS= read -r f; do
        [ -f "$dir/$f" ] && [ -r "$dir/$f" ] || return 1
        cat "$dir/$f" || return 1
        n=$((n + 1))
    done < <(printf '%s\n' "$line" | grep -oE 'specs/decisions/(chief|console)-decisions-[0-9-]*\.md')
    [ "$n" -gt 0 ]
}

decisions_kept_verbatim() {
    local prev="$1" out="$2" dir="$3" have need
    have="$(decisions_files_text "$out" "$dir")" || return 1
    [ "$prev" != "$out" ] || return 0
    printf '%s\n' "$have" | sed -n 's/^decisions:[[:space:]]*//p' | grep -Fx -e "$prev" >/dev/null && return 0
    need="$prev"
    case "$prev" in
        *specs/decisions/chief-decisions-*|*specs/decisions/console-decisions-*)
            need="$need"$'\n'"$(decisions_files_text "$prev" "$dir")" || return 1 ;;
    esac
    awk '
        function entries(line,    rest, len, entry, k) {
            rest = line; k = 0
            while (match(rest, /\([0-9]+\) /)) {
                rest = substr(rest, RSTART); len = RLENGTH
                if (match(substr(rest, len + 1), /\([0-9]+\) /)) {
                    entry = substr(rest, 1, len + RSTART - 1); rest = substr(rest, len + RSTART)
                } else { entry = rest; rest = "" }
                sub(/[[:space:]]+$/, "", entry); got[++k] = entry
            }
            return k
        }
        FNR == NR { for (i = entries($0); i > 0; i--) have[got[i]] = 1; next }
        {
            k = entries($0)
            for (i = 1; i <= k; i++) {
                n++
                if (!(got[i] in have)) { print "  not found verbatim: " substr(got[i], 1, 100) > "/dev/stderr"; bad = 1; exit 1 }
            }
        }
        END { if (!bad && !n) { print "  no numbered (N) entry in the predecessor decisions" > "/dev/stderr"; exit 1 } }
        ' <(printf '%s\n%s\n' "$out" "$have") <(printf '%s\n' "$need")
}

check_live_line_kept() {
    local field="$1" marker="$2" outgoing="$3" live="$4" prev_name prev_doc prev_line out_line why="" prune=""
    [ "$field" != priority ] || prune="|PRIORITY-PRUNE"
    prev_name="$(sed -n '1s/^.* successor to \([^ ]*\.md\).*$/\1/p' "$outgoing")"
    [ -n "$prev_name" ] || return 0
    prev_doc="$(dirname "$outgoing")/$prev_name"
    [ -f "$prev_doc" ] || return 0
    prev_line="$(awk -v k="$field:" '
        $0 == "## Live state" { f = 1; next }
        f && /^## / { exit }
        f && index($0, k) == 1 { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }
    ' "$prev_doc")"
    case "$prev_line" in ""|none|"none "*|"<"*) return 0 ;; esac
    out_line="$(printf '%s\n' "$live" | sed -n "s/^$field:[[:space:]]*//p" | head -n 1)"
    case "$out_line" in
        ""|none|"none "*|"<"*) ;;
        *) case "$field:$prev_line" in decisions:*specs/decisions/chief-decisions-*|decisions:*specs/decisions/console-decisions-*) ;;
               *) { [ "$field" != decisions ] || [ "${#out_line}" -ge "${#prev_line}" ]; } && return 0 ;; esac
           if [ "$field" = decisions ]; then
               why="$(decisions_kept_verbatim "$prev_line" "$out_line" "$(dirname "$outgoing")" 2>&1 >/dev/null)" && return 0
           fi ;;
    esac
    grep -Eq "^- .*($marker$prune):[[:space:]]*[^[:space:]<]" <<< "$(awk '$0 == "## Results" { f = 1; next } f && /^## / { f = 0 } f' "$outgoing")" && return 0
    err "refusing to hand over: the $field: line in $outgoing is missing, a placeholder, shorter than its predecessor's or drops one of its rulings ($prev_name):"
    err "  predecessor: $field: $prev_line"
    [ -z "$why" ] || err "$why"
    err "  restore it, or record a Results bullet '$marker: <reason>' and retry"
    [ "$field" != decisions ] || err "  or move rulings verbatim to specs/decisions/chief-decisions-<date>.md in the bucket and name that file on the line"
    return 1
}

direction_block() {
    awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f && !/^>/' "$1"
}

check_direction_real() {
    local body first
    body="$(direction_block "$1")"
    first="$(printf '%s\n' "$body" | sed -n '/[^[:space:]]/{p;q;}' | sed 's/^[[:space:]]*//')"
    case "$first" in
        ""|none|"none "*|"<"*) ;;
        *) return 0 ;;
    esac
    err "refusing to hand over: $1 has no real '## Current direction' block (absent, empty or a placeholder)."
    err "  write the chain order, what is in work and what waits on the operator, then retry"
    return 1
}

check_direction_companions() {
    local doc="$1" base body results pointer rel f bad="" listed="" found=0
    body="$(direction_block "$doc")"
    grep -Eq '^(OPERATOR|CHIEF) [^(]*, decisions? [0-9]+(, [0-9]+)*( \((carry|standing|not marked binding)\))?: ' <<< "$body" || return 0
    results="$(awk '$0 == "## Results" { f = 1; next } f && /^## / { f = 0 } f' "$doc")"
    ! grep -Eq "^- .*DIRECTION-COMPANION-LOST:[[:space:]]*[^[:space:]<]" <<< "$results" || return 0
    base="$(dirname "$doc")"
    pointer="$(grep -m 1 '^Full original text' <<< "$body")" || pointer=""
    if [ -z "$pointer" ]; then
        for f in "$base"/specs/decisions/chief-direction-*.md; do
            if [ -e "$f" ]; then listed="$listed ${f#"$base"/}"; fi
        done
        err "refusing to hand over: the Current direction in $doc was shortened to one-line readings, but the line beginning 'Full original text' that names the full text of every ruling is gone."
        if [ -n "$listed" ]; then listed="the bucket holds${listed}"; else listed="the bucket holds no chief-direction file, so the full text is lost"; fi
        err "  repair: put the 'Full original text' line back in the block, naming the companion files ($listed), or record a Results bullet 'DIRECTION-COMPANION-LOST: <reason>' and retry"
        return 1
    fi
    for rel in $(printf '%s\n' "$pointer" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md'); do
        found=1
        if [ ! -r "$base/$rel" ]; then
            bad="$bad $rel (missing)"
        elif ! grep -Eqv '^(# Current direction, full text.*|[[:space:]]*)$' "$base/$rel"; then
            bad="$bad $rel (empty)"
        fi
    done
    [ "$found" -eq 1 ] || bad=" (the pointer line names no companion file)"
    [ -n "$bad" ] || return 0
    err "refusing to hand over: the Current direction in $doc names direction companion files that are not whole:${bad}"
    err "  repair: restore${bad} from a snapshot or git (each holds the byte for byte text of its rulings), or record a Results bullet 'DIRECTION-COMPANION-LOST: <reason>' and retry"
    return 1
}

check_workers_listed() {
    local doc="$1" live="$2" key=workers value rows label ldoc rc named="" cmd="" NL=$'\n'
    printf '%s\n' "$live" | awk -v k="$key:" 'index($0, k) == 1 { f = 1 } END { exit !f }' || return 0
    value="$(seeded_live_field "$live" "$key")"
    case "$value" in "<"*) return 0 ;; esac
    # shellcheck disable=SC2016  # the backticks in the span pattern are literal
    printf '%s\n' "$value" | awk '/`[A-Za-z0-9_.-]+:[^` \t:]+:[^` \t:]+:[^` \t:]+`/ { f = 1 } END { exit f }' || return 0
    [ -f "${doc%.md}.fleet.json" ] || return 0
    rows="$(jq -r "$JQ_W"'W[] | select(.lockless != true) | [.label // "", .doc // ""] | @tsv' "${doc%.md}.fleet.json" 2>/dev/null)" || return 0  # swallow-ok: an unreadable manifest leaves the open set unknown, as open_legs_block does
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$label" ] && [ -n "$ldoc" ] || continue
        rc=0
        HANDOVER_DIR="$root" bash "$repo/scripts/handover/queue-lock.sh" status "$ldoc" >/dev/null 2>&1 || rc=$?
        case "$rc" in 11|12) ;; *) continue ;; esac
        ldoc="${ldoc##*/}"
        named="$named  $label ${ldoc%.md}$NL"
        cmd="$cmd --nonce $label=<nonce>"
    done <<EOF
$rows
EOF
    [ -n "$named" ] || return 0
    err "refusing to hand over: the $key: line in $doc lists no worker, but these open workers hold a queue lock:"
    printf '%s' "$named" >&2
    err "  fill the line from the fleet manifest with the nonce you hold for each, then retry:"
    err "  bash $kit/live-state.sh $doc$cmd"
    return 1
}

orphan_gate_note=""
check_no_orphan_pr() {
    local orphans rc=0
    orphan_gate_note=""
    orphans="$(bash "$HERE/../orphan-pr-check.sh" --doc "$1" --repo "${project_dir:-$repo}")" || rc=$?  # swallow-ok: the rc is kept and only the check's exit 1 refuses
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        err "orphan-pr check unavailable (rc=$rc): handover not gated"
        orphan_gate_note="orphan-pr check unavailable (rc=$rc): this handover was not gated on unowned open PRs; run orphan-pr-check.sh"
    fi
    [ "$rc" -eq 1 ] || return 0
    err "refusing to hand over: an open PR is unowned (its ticket's worker record reads wrapped or none, or is absent) and no queue: segment holds it:"
    printf '%s\n' "$orphans" | while IFS= read -r line; do err "  $line"; done
    err "  relaunch a worker on it, or give it a | segment holding its PR number or ticket key, the word HELD, a trigger (wake=pr:<n>, wake=done:<KEY> or wake=file:<absolute path>) and resume=<absolute resume doc> (before any ||) on the queue: line of $1, then retry"
    return 1
}

branch_list_section() {
    local again
    python3 "$HERE/../branch-owners.py" report --repo "${project_dir:-$repo}" --names "$1" && return 0
    again="$(printf 'python3 %q report --repo %q --names %q' "$HERE/../branch-owners.py" "${project_dir:-$repo}" "$1")"
    err "warning: the list of local branches could not be made: $again"
    printf '## First task: give these branches an owner\n\nThe list could not be made. Run it again:\n\n    %s\n' "$again"
}

check_silent_workers_acted() {
    local rows
    rows="$(bash "$kit/chief-duty-sweep.sh" --silent-only --doc "$1" 2>/dev/null)" || { err "warning: the silent-worker check could not run on $1: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable check never refuses
    rows="$(printf '%s\n' "$rows" | awk '/^DUTY silent-owed /')"
    [ -n "$rows" ] || return 0
    err "refusing to hand over: a live silent worker has no act recorded in $1:"
    printf '%s\n' "$rows" | sed 's/^/  /' >&2
    err "  check its blocked step against its brief, do it, record it with the SILENT-ACTED bullet named above, and retry"
    return 1
}

check_resume_docs_woken() {
    local rows
    open_notes_read "$(dirname "$1")" "$(must_mirror)"
    rows="$(printf '%s\n' "$OPEN_NOTES_OUT" | bash "$kit/chief-duty-sweep.sh" --resume-only --doc "$1" --workers-from "${1%.md}.fleet.json" --notes /dev/stdin 2>/dev/null)" || { err "warning: the resume-doc check could not run on $1: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable check never refuses
    if grep -q '^DUTY? ' <<< "$rows"; then
        err "warning: the resume-doc check read only part of its inputs ($(printf '%s\n' "$rows" | sed -n 's/^DUTY? //p' | tr '\n' ' ')): handover not gated on them"
    fi
    rows="$(printf '%s\n' "$rows" | awk '/^DUTY resume-unowned /')"
    [ -n "$rows" ] || return 0
    err "refusing to hand over: an open RESUME doc has no live worker, no open PR and no wake in $1:"
    printf '%s\n' "$rows" | sed 's/^/  /' >&2
    err "  relaunch each, or give each key its own pool-disposition: <KEY> hold <what it waits on> wake=pr:<n>|done:<KEY> line in ## Live state, and retry"
    return 1
}

check_owed_ledger() {
    local default_shift_secs=21600 rows shift_secs named
    shift_secs="${OWED_SHIFT_SECS:-$default_shift_secs}"
    case "$shift_secs" in ''|*[!0-9]*) shift_secs=$default_shift_secs ;; esac
    shift_secs=$((10#$shift_secs))
    rows="$(bash "$kit/owe.sh" list --bucket "$1" 2>/dev/null)" || { err "warning: the owed ledger $1/owed.jsonl is unreadable: handover not gated on it"; return 0; }  # swallow-ok: said on stderr, and an unreadable ledger never refuses
    named="$(printf '%s\n' "$rows" | awk -F'\t' -v now="$(date +%s)" -v lim="$shift_secs" '$2 == "ticket" && $4 == "" && now - $3 > lim { printf "  %s (chief %s, %d h): %s\n", $1, $5, (now - $3) / 3600, $6 }')"
    [ -n "$named" ] || return 0
    err "refusing to hand over: a ticket you owe has no key after $(( shift_secs / 3600 )) h:"
    printf '%s\n' "$named" >&2
    err "  file each ticket, then close its row, and retry: bash $kit/owe.sh close --bucket $1 --id <id> --key <KEY>"
    return 1
}

owed_section() {
    local rows id kind epoch key chief text
    [ -s "$1/owed.jsonl" ] || return 0
    printf '## Owed\n\n'
    if ! rows="$(bash "$kit/owe.sh" list --bucket "$1" 2>/dev/null)"; then  # swallow-ok: the branch writes that the ledger could not be read
        printf 'The owed ledger %s/owed.jsonl could not be read: read it yourself before you act (chief-sections/owed.md).\n' "$1"
        return 0
    fi
    [ -n "$rows" ] || { printf 'Every row of %s/owed.jsonl is closed.\n' "$1"; return 0; }
    printf 'Open rows of %s/owed.jsonl; close each with a key, sha or decision id (chief-sections/owed.md):\n\n' "$1"
    while IFS=$'\037' read -r id kind epoch key chief text; do
        printf -- '- %s %s, owed since %s by %s%s: %s\n' "$id" "$kind" "$(date -u -d "@$epoch" +%Y-%m-%dT%H:%MZ 2>/dev/null || printf '%s' "$epoch")" "$chief" "${key:+ (key $key)}" "$text"  # gnu-ok: the chief kit is Linux-only; swallow-ok: an epoch date cannot format prints the epoch itself
    done < <(printf '%s\n' "$rows" | awk -F'\t' -v OFS=$'\037' '{ $1 = $1; print }')
}

untracked_section() {
    local manifest="${1%.md}.fleet.json" scan="${CHIEF_ORPHAN_SCAN:-$kit/orphan-scan.sh}" out lines rc=0
    [ -f "$manifest" ] && [ -f "$scan" ] || return 0
    out="$(timeout -k 2 "${CHIEF_ORPHAN_SCAN_TIMEOUT:-60}" bash "$scan" --fleet "$manifest" --self "$2" --repo "${project_dir:-$repo}" </dev/null 2>/dev/null)" || rc=$?  # swallow-ok: the rc is kept and a nonzero one is written into the section; gnu-ok: Linux-only kit
    lines="$(printf '%s\n' "$out" | grep '^# orphan ')" || lines=""  # swallow-ok: no orphan line is grep's no-match rc
    [ -n "$lines" ] || [ "$rc" -eq 0 ] || { printf '## Untracked sessions and PRs\n\nThe orphan scan did not complete (exit %s) and found nothing: run orphan-scan.sh --fleet %s yourself.\n' "$rc" "$manifest"; return 0; }
    [ -n "$lines" ] || return 0
    printf '## Untracked sessions and PRs\n\nWhat orphan-scan.sh found when this hand-over was written; the successor dispositions each BEFORE its first dispatch (adopt, relaunch, close or ignore).\n\n'
    printf '%s\n' "$lines" | sed 's/^/- /'
    [ "$rc" -eq 0 ] || printf '\nThe scan did not complete (exit %s): the list may be missing entries.\n' "$rc"
}

verbatim_rulings() {
    awk '
        $0 == "## Results" { f = 1; next }
        f && /^## / { f = 0 }
        f && /^- / {
            i = index($0, "(verbatim):"); if (!i || substr($0, 1, i - 1) !~ /OPERATOR/) next
            rest = substr($0, i + 11); sub(/^[ \t]+/, "", rest); q = substr(rest, 1, 1)
            if (q != "\"" && q != "\047") next
            rest = substr(rest, 2); n = length(rest)
            for (k = 1; k <= n; k++)
                if (substr(rest, k, 1) == q && substr(rest, k + 1, 1) !~ /[A-Za-z0-9]/) { print substr(rest, 1, k - 1); break }
        }' "$1"
}

check_rulings_recorded() {
    local outgoing="$1" live="$2" line hay q absent=""
    line="$(printf '%s\n' "$live" | sed -n 's/^decisions:[[:space:]]*//p' | head -n 1)"
    hay="$line"$'\n'"$(decisions_files_text "$line" "$(dirname "$outgoing")" 2>/dev/null)" || true  # swallow-ok: no readable decisions file leaves the line itself as the only record
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        case "$hay" in *"$q"*) ;; *) absent="$absent  $q"$'\n' ;; esac
    done < <(verbatim_rulings "$outgoing")
    [ -n "$absent" ] || return 0
    err "refusing to hand over: $outgoing carries operator rulings (verbatim) that the decisions: line does not hold:"
    printf '%s' "$absent" >&2
    err "  add each to the decisions: line, or to the decisions file it names, then retry"
    return 1
}

chain_order_line() {
    [ -f "$1/focus-chains.json" ] || return 0
    python3 -I -c '
import json, sys
names = [c.get("name", "") for c in json.load(open(sys.argv[1], encoding="utf-8"))]
print("Chain order (focus-chains.json): " + "; ".join(n for n in names if n))' "$1/focus-chains.json" 2>/dev/null || true  # swallow-ok: an unreadable chains file leaves the block as the console wrote it
}

cap_lines() {
    awk -v max="$1" -v w="$2" -v ptr="$3" '
        NF == 0 { next }
        n < max { if (length($0) > w) { cut++; print substr($0, 1, w) " …" } else print $0 }
        { n++ }
        END { if (n > max) print "… +" (n - max) " more — " ptr; else if (cut) print "… " cut " line(s) cut — " ptr }'
}

report_handoff_placeholders() {
    local left
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    left="$(grep -n '`<[^`]*>`' "$1" 2>/dev/null)" || return 0  # swallow-ok: no match (or no file) means no placeholder to report
    err "warning: HANDOFF still has template placeholders ($1):"
    printf '%s\n' "$left" | sed 's/^/  /' >&2
}

spill_decisions() {
    local line="$1" dir="$2" from="$3" base rel n=1 bytes names
    bytes="$(printf '%s' "$line" | wc -c | tr -d ' ')"
    [ "$bytes" -gt "${CHIEF_DECISIONS_SPILL_BYTES:-4096}" ] || { printf '%s\n' "$line"; return 0; }
    base="specs/decisions/chief-decisions-$(date +%F)"
    rel="$base.md"
    while [ -e "$dir/$rel" ]; do n=$((n + 1)); rel="$base-$n.md"; done
    if mkdir -p "$dir/specs/decisions" && (set -C; printf '%s\n' "$line" > "$dir/$rel") 2>/dev/null; then
        names="$(printf '%s\n' "$line" | grep -oE 'specs/decisions/(chief|console)-decisions-[0-9-]*\.md' | sort -u | tr '\n' ' ')"
        printf 'decisions: carried verbatim in %s (%s bytes from %s; read it before ruling)%s\n' "$rel" "$bytes" "$from" "${names:+; it names ${names% }}"
    else
        err "warning: could not spill the decisions: line to $dir/$rel; carried it unchanged"
        printf '%s\n' "$line"
    fi
}

HIST_REL=""
hist_file_append() {
    local dir="$1" title="$2" text="$3" base rel n=1
    if [ -z "$HIST_REL" ]; then
        base="specs/decisions/chief-history-$(date +%F)"
        rel="$base.md"
        while [ -e "$dir/$rel" ]; do n=$((n + 1)); rel="$base-$n.md"; done
        { mkdir -p "$dir/specs/decisions" && (set -C; : > "$dir/$rel"); } 2>/dev/null || return 1
        HIST_REL="$rel"
    fi
    printf '## %s\n\n%s\n\n' "$title" "$text" >> "$dir/$HIST_REL" 2>/dev/null
}

queue_newest_segment() {
    printf '%s\n' "$1" | awk '{ if (match($0, / \|\| (\([A-Z][A-Z]?[ )]|prior [A-Z][A-Z]? queue:)/)) print substr($0, 1, RSTART - 1); else print }'
}

queue_older_segments() {
    printf '%s\n' "$1" | awk '{
        s = $0
        while (length(s) > 0) {
            t = substr(s, 2)
            if (match(t, / \|\| (\([A-Z][A-Z]?[ )]|prior [A-Z][A-Z]? queue:)/)) { print substr(s, 1, RSTART); s = substr(s, RSTART + 1) }
            else { print s; s = "" }
        }
    }'
}

queue_segment_owed() {
    local lc
    case "$1" in *HOLD*) return 0 ;; esac
    lc="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    case "$lc" in *owed*|*"to file"*) return 0 ;; esac
    return 1
}

tracker_head() {
    printf '%s\n' "$1" | awk '{
        a = index($0, " — older:"); b = index($0, " — was:")
        if (a == 0 || (b > 0 && b < a)) a = b
        if (a > 0) print substr($0, 1, a - 1); else print
    }'
}

rulings_report_paragraph() {
    local rep
    [ -d "$1/specs/decisions" ] || return 0
    rep="$(bash "$kit/rulings-in-force.sh" report --bucket "$1")" || { err "warning: could not read the rulings record report of $1; the successor doc carries none"; return 0; }
    [ -n "$rep" ] || return 0
    # shellcheck disable=SC2016
    printf 'Rulings record report: %s (the first 10 lines of `rulings-in-force.sh report --bucket %s`):\n' "$(printf '%s\n' "$rep" | sed -n '$s/^report: //p')" "$1"
    printf '%s\n' "$rep" | sed '$d' | sed -n '1,10p'
}

closed_above_inbox() {
    local dir
    for dir in "$1" "$1/specs" "$1/specs/decisions"; do [ -d "$dir" ] && [ ! -x "$dir" ] && return 0; done
    return 1
}

rulings_inbox_paragraph() {
    local dir real seen="" words="" n=0 head="Handed in as the operator's words, not checked yet"
    for dir in "$@"; do
        [ -d "$dir/specs/decisions/inbox" ] || closed_above_inbox "$dir" || continue
        real="$(cd -P "$dir/specs/decisions/inbox" && pwd -P)" || real="$dir"
        [ "$real" != "$seen" ] || continue
        seen="$real"
        add_inbox_words_from_fd8 "$dir" 8< "$dir/specs/decisions/inbox" || add_inbox_words_from_fd8 "$dir" 8<&-
    done
    [ "$n" -gt 0 ] || return 0
    printf '%s: %s\n%s' "$head" "$n" "$words"
}

add_inbox_words_from_fd8() {
    local more
    more="$(bash "$repo/scripts/handover/rulings-inbox.sh" list --bucket "$1")" || { err "warning: could not list the words handed in to $1"; printf '%s: unknown in %s, rulings-inbox.sh list failed\n' "$head" "$1"; return 0; }
    [ -n "$more" ] || return 0
    n=$((n + $(printf '%s\n' "$more" | wc -l)))
    words="$words$(printf '%s\n' "$more" | python3 -I -c '
import os, stat, sys
def out(s): sys.stdout.buffer.write((s + "\n").encode("utf-8", "surrogateescape"))
for path in sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\n")[:-1]:
    out(path)
    try:
        with open(os.open(os.path.basename(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=8), "rb") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode): raise OSError(0, "it is not a file")
            text = f.read().decode("utf-8", "replace")
    except OSError as e:
        text = "could not be read: %s" % e.strerror
    for line in text.replace("\0", "").splitlines(): out("> " + line)
')"$'\n' || err "warning: could not print the words handed in to $1; read them with rulings-inbox.sh list"
    return 0
}

put_before_direction() {
    python3 -I -c '
import os, re, sys, tempfile
doc, words = sys.argv[1], sys.stdin.buffer.read().rstrip(b"\n")
if not words: sys.exit()
with open(doc, "rb") as f: mode, old = os.fstat(f.fileno()).st_mode & 0o7777, f.read()
place = re.search(rb"^## Current direction", old, re.M)
if not place: sys.exit()
fd, new = tempfile.mkstemp(prefix=os.path.basename(doc) + ".", dir=os.path.dirname(doc) or ".")
try:
    with open(fd, "wb") as f:
        os.fchmod(fd, mode)
        f.write(old[:place.start()] + words + b"\n\n" + old[place.start():])
    os.replace(new, doc)
except BaseException:
    os.unlink(new)
    raise
' "$1" || err "warning: could not write the $2 into $1"
}

compress_direction() {
    python3 -I -c '
import glob, hashlib, os, re, sys
bucket, budget, partmax, today = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
HEAD = re.compile(r"^((?:OPERATOR|CHIEF)[^(]*?) \(([^()]*(?:\{[^{}]*\}[^()]*)*)\)[.:]?\s*(.*)$")
DONE = re.compile(r"^(?:(?:OPERATOR|CHIEF)(?:[^:(]|(?<=\d):(?=\d))*(?:, decisions? \d[\d, ]*)?(?: \((?:carry|standing|not marked binding)\))?: |Full original text)")
NOTE = re.compile(r"^Full original text")
QUOTE = re.compile(r"Verbatim[^:\"\x27]{0,40}:\s*(\"[^\"]*\"|\x27[^\x27]*\x27)\.?\s*")
LISTP = re.compile(r"\bdecisions?\s+(\d+(?:\s*(?:,\s*and|,|and|to|-|–)\s*\d+)*)", re.I)
INDEXP = "Rulings in force ("
def expand(s):
    res, toks, i = [], re.findall(r"\d+|to|-|–", s), 0
    while i < len(toks):
        if toks[i].isdigit():
            if i + 2 < len(toks) and toks[i + 1] in ("to", "-", "–") and toks[i + 2].isdigit():
                a, b = int(toks[i]), int(toks[i + 2])
                res += list(range(a, b + 1)) if a <= b and b - a <= 50 else [a, b]
                i += 3
                continue
            res.append(int(toks[i]))
        i += 1
    return res
def numbers(par):
    out = []
    for m in LISTP.finditer(par):
        for n in expand(m.group(1)):
            if n not in out: out.append(n)
    return out
BODYN = re.compile(r"(?<![\w/.:#-])(\d{3})(?::\s|, verbatim in specs/)")
def body_numbers(t):
    out = numbers(t)
    for m in BODYN.finditer(t):
        n = int(m.group(1))
        if n not in out: out.append(n)
    return out
def resolvable(n):
    return bool(glob.glob(os.path.join(bucket, "specs/decisions/verbatim-decision-%d-*" % n)))
src = sys.stdin.read().split("\n")
def headed(l):
    return l.startswith(("OPERATOR ", "CHIEF ")) or bool(DONE.match(l))
units, index, i, para = [], set(), 0, False
while i < len(src):
    para = bool(src[i].strip()) and (para or src[i].startswith(INDEXP))
    if para and not src[i].startswith(("OPERATOR ", "CHIEF ")):
        index.add(len(units))
    u = [src[i]]; i += 1
    if u[0].strip() and not u[0].startswith(">") and not DONE.match(u[0]) and u[0].startswith(("OPERATOR ", "CHIEF ")):
        while not para and i < len(src) and src[i].strip() and not src[i].startswith((">", INDEXP)) and not headed(src[i]):
            u.append(src[i]); i += 1
    units.append(u)
rows = []
for ui, u in enumerate(units):
    ln = u[0]
    cont = " / ".join(x.strip() for x in u[1:])
    whole = "\n".join(u)
    if not ln.strip() or ln.startswith(">") or NOTE.match(ln) or ui in index:
        rows.append((ln, None, ln)); continue
    dm = DONE.match(ln)
    if dm:
        rows.append((ln, ln[:dm.end()], ln[dm.end():])); continue
    m = HEAD.match(ln) if ln.startswith(("OPERATOR ", "CHIEF ")) else None
    if m:
        par = m.group(2)
        nums = numbers(par)
        ok = bool(nums) and len(nums) <= 12 and all(resolvable(n) for n in nums)
        reading = m.group(3)
        if ok: reading = QUOTE.sub("", reading, count=1)
        reading = reading.strip().lstrip(" ;:,.").strip()
        if cont: reading = (reading + " / " + cont) if reading else cont
        head = m.group(1)
        shown = nums + [x for x in body_numbers(m.group(3) + " " + cont) if x not in nums]
        if shown: head += (", decisions " + ", ".join(map(str, shown))) if len(shown) > 1 else ", decision %d" % shown[0]
        if "BINDING" not in par:
            head += " (carry)" if "carry" in par else " (standing)" if ("STANDING" in par or "STANDING" in reading) else " (not marked binding)"
        rows.append((whole, head + ": ", reading or "verbatim only"))
    else:
        rows.append((whole, "", ln + (" / " + cont if cont else "")))
short = [r for r in rows if r[1] is not None]
n = len(short)
fixed = sum(len(r[1].encode()) for r in short) + sum(len(r[0].encode()) for r in rows if r[1] is None and r[0].strip() and not r[0].startswith(">") and not NOTE.match(r[0])) + 5 * n
top = min(n, 40)
def room(head, cap, least):
    return cap if head else max(cap * 2, least)
def spent(base, top_cap, least):
    return fixed + sum(room(r[1], top_cap if i < 40 else base, least) for i, r in enumerate(short))
least = 0 if spent(40, 40, 100) > budget >= spent(40, 40, 0) else 100
base = next((b for b in range((budget - fixed) // max(n + top, 1), 40, -1) if spent(b, 2 * b, least) <= budget), 40)
top_cap = next((t for t in range(2 * base, 40, -1) if spent(base, t, least) <= budget), 40)
def cut(t, cap):
    if len(t.encode()) <= cap: return t
    t = t.encode()[:cap].decode("utf-8", "ignore")
    s = max(t.rfind(". "), t.rfind("; "))
    sp = t.rsplit(" ", 1)[0] if " " in t else ""
    t = t[:s + 1] if s >= cap // 2 else (sp if len(sp.encode()) >= cap // 2 else t)
    return t.rstrip(",;: ") + " …"
out, changed, k, used = [], 0, 0, 0
for ln, head, reading in rows:
    if head is None:
        if not NOTE.match(ln): out.append(ln)
        continue
    cap = top_cap if k < 40 else base
    k += 1
    line = head + cut(reading, room(head, cap, least))
    if line != ln:
        changed += 1
    used += len(line.encode()) + 1
    out.append(line)
if used > budget:
    sys.stderr.write("warning: the Current direction index is %d bytes for %d rulings, over its %d-byte budget (CHIEF_DIRECTION_BUDGET_BYTES): each ruling keeps a head and a reading cut to a cap of at least 40 bytes (a line with no head, 100), so it cannot be cut further; the full text is in the companion files\n" % (used, k, budget))
if not changed: sys.exit(1)
def split(u):
    if sum(len(x.encode()) + 1 for x in u) + 161 <= partmax: return [u]
    most, groups = max(partmax - 320, 4), []
    for x in u:
        b, mid = x.encode(), False
        while b:
            k = min(len(b), most)
            while k < len(b) and b[k] & 0xC0 == 0x80: k -= 1
            if mid or not groups or groups[-1][1] + k + 1 > most:
                groups.append([mid, 0, []])
            groups[-1][1] += k + 1
            groups[-1][2].append(b[:k].decode())
            b, mid = b[k:], True
    tag = hashlib.sha1("\n".join(u).encode()).hexdigest()[:12]
    pieces = []
    for i, (mid, _, lines) in enumerate(groups, 1):
        mark = "[piece %d of %d of ruling %s, split at the size bound%s]" % (i, len(groups), tag, "; first line continues the piece before it, no break" if mid else "")
        pieces.append(lines + [mark] if i == 1 else [mark] + lines)
    return pieces
full = []
def keep(u):
    for p in split(u):
        if p not in full: full.append(p)
for ln in src:
    if NOTE.match(ln):
        for rel in re.findall(r"specs/decisions/chief-direction-[A-Za-z0-9._-]+\.md", ln):
            try:
                body = open(os.path.join(bucket, rel), encoding="utf-8").read().split("\n")
            except OSError:
                sys.stderr.write("warning: could not read the earlier direction companion %s; the Current direction is carried as it is, with its pointer\n" % rel)
                sys.exit(2)
            if body and body[0].startswith("# Current direction, full text"): body = body[1:]
            for blk in "\n".join(body).split("\n\n"):
                us = [b for b in blk.split("\n") if b.strip()]
                if us: keep(us)
for u in units:
    if u[0].strip() and not u[0].startswith(">") and not NOTE.match(u[0]): keep(u)
parts, cur, size = [], [], 160
for u in full:
    need = sum(len(x.encode()) + 1 for x in u) + 1
    if cur and size + need > partmax:
        parts.append(cur); cur, size = [], 160
    cur.append(u); size += need
if cur: parts.append(cur)
stem = "specs/decisions/chief-direction-" + today
suffix, names = "", []
try:
    os.makedirs(os.path.join(bucket, "specs", "decisions"), exist_ok=True)
    i = 1
    while glob.glob(os.path.join(bucket, stem + suffix + "-p[0-9]*.md")):
        i += 1; suffix = "-%d" % i
    for j, p in enumerate(parts, 1):
        rel = "%s%s-p%d.md" % (stem, suffix, j)
        with open(os.path.join(bucket, rel), "x", encoding="utf-8") as f:
            f.write("# Current direction, full text (part %d of %d), byte for byte, written by chief.sh next\n\n%s\n" % (j, len(parts), "\n\n".join("\n".join(u) for u in p)))
        names.append(rel)
except OSError as e:
    sys.stderr.write("warning: could not write the direction companion files: %s\n" % e)
    sys.exit(2)
note = "Full original text of every ruling below, byte for byte, is in %d file%s under the bucket (%s). READ ALL OF THEM in your first turn, in the same batch as this document: the lines below are one-line readings and a clause cut from a reading is in them. The operator words of a numbered ruling: specs/decisions/verbatim-decision-<N>-*.txt. Every line headed OPERATOR or CHIEF, with the lines directly under it, is BINDING unless it says otherwise; any other line is context, not a ruling." % (len(names), "" if len(names) == 1 else "s", " ".join(names))
sys.stdout.write(note + "\n\n" + "\n".join(out))
' "$1" "${CHIEF_DIRECTION_BUDGET_BYTES:-12000}" "${CHIEF_DIRECTION_PART_BYTES:-48000}" "$2"
}

declared_release_line() {
    [ -z "$project_dir" ] || return 0
    local release_root="${HIMMEL_RELEASE_STATE_DIR:-$root/$slug/${repo##*/}/release}" path name="" count=0
    for path in "$release_root"/*/release.json; do
        [ -f "$path" ] || continue
        count=$((count + 1))
        name="${path%/release.json}"; name="${name##*/}"
    done
    [ "$count" -eq 1 ] || return 0
    case "$name" in ''|*[!A-Za-z0-9._-]*|[!A-Za-z0-9]*) return 0 ;; esac
    printf 'release: %s\n' "$name"
}

carried_live_state() {
    local live="$1" field line
    for field in epics decisions priority versions tracker-plan release rm focus-version focus-plan; do
        line="$(grep -m 1 "^$field:" <<< "$live")" || line=""
        case "$field" in
            epics|decisions) [ -n "$line" ] || line="$field: none" ;;
            release) [ -n "$line" ] || line="$(declared_release_line)" ;;
        esac
        [ "$field" != decisions ] || line="$(spill_decisions "$line" "$2" "$3")"
        [ -z "$line" ] || printf '%s\n' "$line"
    done
}

carried_residual_must() {
    sed -nE 's/^[[:space:]]*([-*][[:space:]]+)?([0-9]{1,2}:[0-9]{2}[[:space:]]+)?(residual-must[[:space:]]+(HIMMEL-)?[0-9]{3,5}([^0-9].*)?)$/\3/p' "$1" | awk '!seen[$0]++'
}

seeded_live_field() {
    printf '%s\n' "$1" | awk -v k="$2:" -v block="$([ "$2" = workers ] && echo 1)" '
        !f && !done && index($0, k) == 1 { f = 1; sub(/^[^:]*:[[:space:]]*/, ""); print; if (!block) { f = 0; done = 1 } next }
        f && (/^[[:space:]]*$/ || /^[A-Za-z][A-Za-z ]*:/ || /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ || /^[[:space:]]*[>#]/) { f = 0; done = 1; next }
        f { print }
    '
}

# shellcheck disable=SC2016  # the backticks in the span pattern are literal
entry_re='^`[A-Za-z0-9_.-]+:[^`:[:space:]]+:[^`:[:space:]]+:[^`:[:space:]]+`$'

open_legs_block() {
    local block="$1" manifest="$2" names spans="" span label pools seen=0 NL=$'\n'
    [ -f "$manifest" ] || { printf '%s\n' "$block"; return 0; }
    names="$(jq -r "$JQ_W"'if any(W[]; (.label // "") == "") then error("row without a label") else W[] | .label, ((.doc // "") | split("/") | last | sub("\\.md$"; "")) end' "$manifest" 2>/dev/null)" \
        || { printf '%s\n' "$block"; return 0; }
    # shellcheck disable=SC2016
    while IFS= read -r span; do
        [ -n "$span" ] || continue
        label="${span#\`}"; label="${label%%:*}"
        case "$NL$names$NL" in *"$NL$label$NL"*) spans="$spans$span "; seen=1 ;; esac
        if [[ "$span" =~ $entry_re ]]; then seen=1; fi
    done < <(printf '%s\n' "$block" | grep -oE '`[A-Za-z0-9_.-]+:[^`[:space:]]*`')
    [ "$seen" -eq 1 ] || { printf '%s\n' "$block"; return 0; }
    pools="$(printf '%s\n' "$block" | grep '^pool-disposition:')" || pools=""  # swallow-ok: no pool-disposition line is the common case
    printf '%s\n' "${spans:-none }" | sed 's/ $//'
    [ -z "$pools" ] || printf '%s\n' "$pools"
}

latest_go_only() {
    local v
    v="$(printf '%s\n' "$1" | sed -E 's/(, | )?\(?prior [`0-9#].*$//')"
    printf '%s\n' "${v%%"; \`"*}"
}

worker_lock_state() {
    local rc=0
    [ "$1" != "${CHIEF_LOCK_STATE_TEST_UNKNOWN:-}" ] || { echo unknown; return 0; }
    HANDOVER_DIR="$root" bash "$repo/scripts/handover/queue-lock.sh" status "$1" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) echo free ;; 11|12) echo held ;; *) echo unknown ;; esac
}

live_worker_rows() {
    local pdoc pdir manifest="${1%.md}.fleet.json" lockdir ldoc sess label pid seen="" NL=$'\n' sessions="" cand="" rows="" row cdoc
    pdoc="$(_arm_realpath "$1")"
    pdir="$(_arm_realpath "$2")"
    for lockdir in "$root"/.locks/queue/*.lock; do
        [ -f "$lockdir/owner.json" ] || continue
        # swallow-ok: an unreadable owner file lists no session, the worker is still listed with unknown-lock
        row="$(jq -r '[.handover // "", .session // ""] | @tsv' "$lockdir/owner.json" 2>/dev/null)" || row=""
        sessions="$sessions$row$NL"
    done
    if [ -f "$manifest" ]; then
        # swallow-ok: an unreadable manifest lists no manifest row; the lock sweep still names the held workers
        cand="$(jq -r "$JQ_W"'W[]? | objects | select(.lockless != true) | [.label // "-", .doc // ""] | @tsv' "$manifest" 2>/dev/null)" || cand=""
    fi
    while IFS=$'\t' read -r ldoc sess; do
        [ -n "$ldoc" ] || continue
        case "${ldoc##*/}" in *-nextleg-*|*-HANDOFF.md) continue ;; esac
        [ -f "$ldoc" ] || continue
        cdoc="$(_arm_realpath "$ldoc")"
        [ "$cdoc" != "$pdoc" ] && [ "$(dirname "$cdoc")" = "$pdir" ] || continue
        cand="$cand$NL-	$ldoc"
    done <<EOF
$sessions
EOF
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        case "$NL$seen$NL" in *"$NL$ldoc$NL"*) continue ;; esac
        seen="$seen$ldoc$NL"
        [ "$(worker_lock_state "$ldoc")" != free ] || continue
        { [ -n "$label" ] && [ "$label" != - ]; } || label="$(worker_label "$ldoc")"
        sess="$(printf '%s\n' "$sessions" | awk -F'\t' -v d="$ldoc" '$1 == d { print $2; exit }')"
        [ -n "$sess" ] || sess="unknown-lock"
        sess="$(printf '%s' "$sess" | tr -c 'A-Za-z0-9_.-' '_')"
        pid=0
        if [[ "$sess" =~ pid([0-9]+)$ ]]; then pid="${BASH_REMATCH[1]}"; fi
        rows="$rows$label	$ldoc	$sess	$pid$NL"
    done <<EOF
$cand
EOF
    printf '%s' "$rows"
}

worker_ever_relayed() {
    local rc=0
    awk '/^## Results/ { r = 1 } r && /SUCCESSION accepted/ { f = 1; exit } END { exit !f }' "$1" 2>/dev/null || rc=$?
    [ "$rc" -ne 1 ]
}

label_spans() {
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    printf '%s\n' "$1" | grep -oE '`[A-Za-z0-9_.-]+:[^`[:space:]]*`' | grep -F -- "\`$2:" || :
}

brief_seed_tokens() (
    letter="$1"; shift
    # shellcheck source=/dev/null
    . "$repo/scripts/handover/chief-kit/go-deliver.sh" || exit 1
    for doc in "$@"; do
        read_out="$(gd_brief_token "$doc" && printf '/ok' || printf '/no')"
        case "$read_out" in
            */ok) token="${read_out%/ok}"; token="${token%$'\n'}" ;;
            */no) continue ;;
            *) exit 1 ;;
        esac
        gd_token_usable "$token" || continue
        case "$token" in "$letter"-*) continue ;; esac
        printf '%s\t%s\n' "$doc" "$token"
    done
    echo '#end'
)

record_usable() {
    local out
    out="$(HANDOVER_DIR="$root" bash "$HERE/../chief-kit/worker-token.sh" gen "$1" 2>/dev/null)" || return 1  # swallow-ok: any state but ok keeps today's NONCE-UNKNOWN or brief seed
    case "$out" in *" state=ok") return 0 ;; esac
    return 1
}
carry_live_workers() {
    local block="$1" rows="$2" whole="$3" letter="$4" label ldoc sess pid span spans where add="" first rest out="" token i
    local p_label=() p_doc=() p_span=() p_where=() p_seed=() p_rec=() seed_docs=()
    while IFS=$'\t' read -r label ldoc sess pid; do
        [ -n "$label" ] || continue
        case " ${CHIEF_SEED_TEST_DROP:-} " in *" $label "*) continue ;; esac
        case "$block" in
            *"\`$label:"*) where=block; spans="$(label_spans "$block" "$label")" ;;
            *)
                where=add; spans="$(label_spans "$whole" "$label")"
                [ -n "$spans" ] || { where=new; spans="\`$label:NONCE-UNKNOWN:$sess:$pid\`"; } ;;
        esac
        span="${spans%%$'\n'*}"
        i=${#p_label[@]}
        p_label[i]="$label"; p_doc[i]="$ldoc"; p_span[i]="$span"; p_where[i]="$where"; p_seed[i]=0; p_rec[i]=0
        [ "$spans" = "$span" ] && [[ "$span" =~ $entry_re ]] && [[ "$span" == "\`$label:NONCE-UNKNOWN:"* ]] || continue
        [ "$where" = new ] || [ "$(printf '%s\n' "$rows" | cut -f1 | grep -cxF -- "$label")" -eq 1 ] || continue
        if record_usable "$ldoc"; then p_rec[i]=1; continue; fi
        [ "$(worker_lock_state "$ldoc")" = held ] || continue
        if [ ! -r "$ldoc" ]; then
            printf 'next: %s kept NONCE-UNKNOWN: its doc could not be read\n' "$label" >&2
        elif worker_ever_relayed "$ldoc"; then
            printf 'next: %s kept NONCE-UNKNOWN: its doc records a SUCCESSION accepted\n' "$label" >&2
        else
            p_seed[i]=1; seed_docs+=("$ldoc")
        fi
    done <<EOF
$rows
EOF
    if [ "${#seed_docs[@]}" -gt 0 ]; then
        if ! out="$(brief_seed_tokens "$letter" "${seed_docs[@]}" </dev/null 2>/dev/null)" || [ "${out##*$'\n'}" != "#end" ]; then  # swallow-ok: library stderr could name a token; the failure is warned below
            out=""
            printf 'next: warning: go-deliver.sh failed; workers without a usable span are carried as NONCE-UNKNOWN\n' >&2
        fi
    fi
    for ((i = 0; i < ${#p_label[@]}; i++)); do
        label="${p_label[i]}"; span="${p_span[i]}"; token=""
        if [ "${p_rec[i]}" -eq 1 ]; then
            token=@record
        elif [ "${p_seed[i]}" -eq 1 ]; then
            token="$(printf '%s\n' "$out" | SEED_DOC="${p_doc[i]}" awk -F'\t' '$1 == ENVIRON["SEED_DOC"] { print $2; exit }')"
        fi
        if [ -n "$token" ]; then
            span="\`$label:$token:${span#"\`$label:NONCE-UNKNOWN:"}"
            [ "${p_where[i]}" != block ] || block="${block%%"${p_span[i]}"*}$span${block#*"${p_span[i]}"}"
            if [ "${p_rec[i]}" -eq 1 ]; then
                printf 'next: %s reads its token from the token record (@record)\n' "$label" >&2
            else
                printf "next: seeded %s from its brief's RETASK line\n" "$label" >&2
            fi
        fi
        case "${p_where[i]}:$add" in block:* | add:*"$span "*) ;; *) add="$add$span " ;; esac
    done
    [ -n "$add" ] || { printf '%s\n' "$block"; return 0; }
    add="${add% }"
    first="$(printf '%s\n' "$block" | sed -n 1p)"
    rest="$(printf '%s\n' "$block" | sed 1d)"
    case "$first" in ""|none|"none "*|"<"*) first="$add" ;; *) first="$first $add" ;; esac
    printf '%s\n' "$first"
    [ -z "$rest" ] || printf '%s\n' "$rest"
}

check_workers_carried() {
    local live label named="" ldoc sess pid
    live="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$1")"
    live="$(seeded_live_field "$live" workers)"
    while IFS=$'\t' read -r label ldoc sess pid; do
        [ -n "$label" ] || continue
        # shellcheck disable=SC2016  # the backticks are literal span delimiters
        case "$live" in *'`'"$label:"*) ;; *) named="$named  $label ${ldoc##*/}"$'\n' ;; esac
    done <<EOF
$2
EOF
    [ -n "$named" ] || return 0
    err "refusing to hand over: the successor's workers: line in $1 drops these live workers (each holds a queue lock):"
    printf '%s' "$named" >&2
    return 1
}

launches_in_flight() {
    local m="$1"
    if [ -f "$m" ]; then
        jq -r "$JQ_W"'W[]? | objects | select((.attempt | type) == "object" and .attempt.phase == "pending") | "attempt pending: \(.label // "-") \(.doc // "")"' "$m" || return 2
    fi
}

wait_launches_settled() {
    local waited=0 limit="${CHIEF_NEXT_LAUNCH_WAIT:-300}" busy unreadable="refusing to hand over: cannot read the fleet manifest $1; repair or restore it, then run next again"
    busy="$(launches_in_flight "$1")" || { err "$unreadable"; return 1; }
    [ -n "$busy" ] || return 0
    err "waiting up to ${limit}s for launches still writing to $1"
    while [ -n "$busy" ] && [ "$waited" -lt "$limit" ]; do
        sleep 1
        waited=$((waited + 1))
        busy="$(launches_in_flight "$1")" || { err "$unreadable"; return 1; }
    done
    [ -n "$busy" ] || return 0
    err "refusing to hand over: these launches still write to $1 after ${limit}s; let them finish (a dead launcher's attempt is settled by hand, see the fleet-manifest.sh header), then run next again:"
    printf '  %s\n' "$busy" >&2
    return 1
}

dead_manifest_rows() {
    local label ldoc rows st
    [ -f "$1" ] || return 0
    # swallow-ok: an unreadable manifest retires nothing
    rows="$(jq -r "$JQ_W"'W[]? | objects | select(.lockless != true and .registration != "pending" and (.attempt == null)) | [.label // "-", .doc // ""] | @tsv' "$1" 2>/dev/null)" || return 0
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        [ "$(worker_lock_state "$ldoc")" = free ] || continue
        st="$(worker_tail_status "$ldoc")"
        [ -n "$st" ] || continue
        [ "$st" = WRAPPED ] || [ -z "$(worker_actionable_bullet "$ldoc")" ] || continue
        printf '%s\t%s\n' "$label" "$ldoc"
    done <<EOF
$rows
EOF
}

retire_manifest_rows() {
    local label ldoc
    [ -f "$1" ] || return 0
    while IFS=$'\t' read -r label ldoc; do
        [ -n "$ldoc" ] || continue
        [ "$(worker_lock_state "$ldoc")" = free ] || continue
        bash "$HERE/../fleet-manifest.sh" remove "$1" "$ldoc" >/dev/null 2>&1 || err "warning: could not retire the dead row $label ($ldoc) from $1"
    done <<EOF
$2
EOF
}

move_manifest_rows() {
    local pred="$1" staged="$2" succ="$3" docs="$4" moved="${1%.json}.moved.json" ldoc
    local gone=()
    while IFS= read -r ldoc; do
        [ -z "$ldoc" ] || gone+=("$ldoc")
    done <<EOF
$docs
EOF
    local pend="$moved.pending" old="$moved" prior="$moved.pending" out
    if [ "${#gone[@]}" -gt 0 ] || [ -f "$pend" ]; then
        [ -f "$old" ] || old=/dev/null
        [ -f "$prior" ] || prior=/dev/null
        if ! { jq --arg d "$docs" --slurpfile q "$prior" "$JQ_W"'($d | split("\n")) as $c | [W[] | objects | select(.doc as $x | any($c[]; . == $x))] as $n | {schema: 1, workers: ($n + [($q[0].workers // [])[] | select(.doc as $x | any($n[]; .doc == $x) | not)])}' "$pred" > "$pend.tmp" \
            && mv -f "$pend.tmp" "$pend" \
            && jq --slurpfile o "$old" '.workers as $n | .workers = $n + [($o[0].workers // [])[] | select(.doc as $x | any($n[]; .doc == $x) | not)]' "$pend" > "$moved.tmp" \
            && mv -f "$moved.tmp" "$moved" \
            && out="$(jq --arg d "$docs" --slurpfile n "$pend" 'def resume: sub("\\.md$"; "-RESUME.md");
                ($d | split("\n")) as $c | $n[0].workers as $p
                | .workers = [.workers[] | . as $r
                    | if type != "object" then $r
                      else ($r.doc | resume) as $o
                      | (first($p[] | select(.doc == $r.doc))
                         // (if any($c[]; . == $r.doc) then empty
                             elif any($c[]; . == $o) then (if any($p[]; .doc == $o) then $r else empty end)
                             else $r end))
                      end]
                | [.workers[] | objects | .doc] as $s
                | .workers += [$p[] | .doc as $x | select((any($c[]; . == $x) or any($s[]; . == $x or resume == $x)) | not)]' "$staged")" \
            && printf '%s\n' "$out" > "$staged"; }; then
            rm -f "$pend.tmp" "$moved.tmp"
            err "could not save the outgoing rows of $pred to $moved; nothing was moved"
            return 1
        fi
        repoint_resume_rows "$staged"
        [ "${#gone[@]}" -eq 0 ] || bash "$HERE/../fleet-manifest.sh" remove "$pred" "${gone[@]}" >/dev/null \
            || {
                drop_listed_rows "$moved" "$pred" || err "warning: could not clear $moved of the rows $pred still lists"
                if drop_listed_rows "$pend" "$pred" && jq -e '.workers == []' "$pend" >/dev/null; then rm -f "$pend"; fi
                err "could not remove the carried rows from $pred; nothing was moved"
                return 1
            }
    fi
    if [ ! -d "$succ" ] && mv -f "$staged" "$succ"; then rm -f "$pend"; return 0; fi
    err "could not write the successor's manifest $succ"
    [ -f "$pend" ] || return 1
    if ! restore_manifest_rows "$pred" "$pend"; then
        err "could not put the rows back into $pred: they are in $pend"
    elif ! { drop_listed_rows "$moved" "$pend" && rm -f "$pend"; }; then
        err "put the rows back into $pred, but could not clear them from $moved and $pend"
    fi
    return 1
}

drop_listed_rows() {
    local out
    out="$(jq --slurpfile l "$2" '($l[0].workers // [] | map(.doc?)) as $has | .workers |= map(select(.doc as $x | any($has[]; . == $x) | not))' "$1")" \
        && printf '%s\n' "$out" > "$1.tmp" && mv -f "$1.tmp" "$1"
}

restore_manifest_rows() (
    # prim-ok: the manifest writers' own bounded lock on fd 9
    exec 9>>"$1.lock" && himmel_flock -x -w 30 9 || exit 1
    jq --slurpfile m "$2" '(.workers // []) as $cur | .workers = [$m[0].workers[] | select(.doc as $x | any($cur[]; .doc == $x) | not)] + $cur' "$1" > "$1.restore" \
        && mv -f "$1.restore" "$1"
)

open_notes_age_text() {
    local at="$1" t now secs
    t="$(date -u -d "$at" +%s 2>/dev/null)" || t="$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$at" +%s 2>/dev/null)" || t=""  # swallow-ok: an unparseable date reads as an unknown age, said below
    [ -n "$t" ] || { printf 'age unknown'; return 0; }
    now="$(date +%s)"; secs=$((now - t)); [ "$secs" -ge 0 ] || secs=0
    if [ "$secs" -lt 3600 ]; then printf '%s min' "$((secs / 60))"
    elif [ "$secs" -lt 172800 ]; then printf '%s h' "$((secs / 3600))"
    else printf '%s d' "$((secs / 86400))"; fi
}

must_mirror() {
    local mirror="${NEXT_DISPATCH_MIRROR:-}"
    [ -n "$mirror" ] || mirror="$(JIRA_PROJECT_KEY="${JIRA_PROJECT_KEY:-HIMMEL}" bash -c '. "$1" && jira_mirror_dir' _ "$HERE/../../lib/jira-project.sh" 2>/dev/null)" || mirror=""  # swallow-ok: no mirror lists no operator-directed row
    printf '%s' "$mirror"
}

OPEN_NOTES_KEY="" OPEN_NOTES_OUT=""
open_notes_read() {
    local tb
    [ "$OPEN_NOTES_KEY" != "$1|$2" ] || return 0
    if [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "${CHIEF_OPEN_NOTES:-}" ]; then
        OPEN_NOTES_OUT="$(bash "$CHIEF_OPEN_NOTES" 2>/dev/null)" || :  # swallow-ok: a failed read is judged by its trailer
    else
        tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh" 2>/dev/null)" || tb=""  # swallow-ok: no timeout binary = an unbounded run
        OPEN_NOTES_OUT="$(${tb:+"$tb" -k 3 90} bash "$kit/open-resume-notes.sh" --bucket "$1" --mirror "$2" 2>/dev/null)" || :  # swallow-ok: a failed read is judged by its trailer
    fi
    OPEN_NOTES_KEY="$1|$2"
}

# shellcheck disable=SC2016  # the backticks are literal markdown code spans
must_open_notes_rows() {
    local pdir="$1" mirror="$2" cap="$3" on_out="" last ntr nrows urows verdict="" reasons="" hidden=0 clause cmd tag key path at st orig rest label marker total=0 tab
    local trailer_re='^# open-notes: (complete|incomplete [^ ]+) n=([0-9]+) unverified=([0-9]+) merge_hidden=([0-9]+) mirror_cursor_age_min=([0-9]+|-)$'
    tab="$(printf '\t')"
    cmd="bash $(printf '%q' "$kit/open-resume-notes.sh") --bucket $(printf '%q' "$pdir") --mirror $(printf '%q' "$mirror")"
    open_notes_read "$pdir" "$mirror"
    on_out="$OPEN_NOTES_OUT"
    last="${on_out##*$'\n'}"
    ntr="$(printf '%s\n' "$on_out" | grep -c '^# open-notes:')" || ntr=0  # swallow-ok: grep -c exits 1 on a count of 0
    nrows="$(printf '%s\n' "$on_out" | grep -c "^NOTE$tab")" || nrows=0  # swallow-ok: grep -c exits 1 on a count of 0
    urows="$(printf '%s\n' "$on_out" | grep -c "^UNVERIFIED$tab")" || urows=0  # swallow-ok: grep -c exits 1 on a count of 0
    if [ "$ntr" -eq 0 ]; then
        verdict="no-trailer"
    elif [ "$ntr" -ne 1 ] || ! [[ "$last" =~ $trailer_re ]] || [ "${BASH_REMATCH[2]}" != "$nrows" ] || [ "${BASH_REMATCH[3]}" != "$urows" ]; then
        verdict="bad-trailer"
    else
        hidden="${BASH_REMATCH[4]}"
        case "${BASH_REMATCH[1]}" in incomplete\ *) reasons="${BASH_REMATCH[1]#incomplete }" ;; esac
    fi
    [ -z "$verdict" ] || reasons="$verdict"
    if [ -n "$reasons" ]; then
        clause=""
        case ",$reasons," in
            *,locks-unknown,*|*,events-unreadable,*|*,merges-partial,*|*,deadline,*|*,mirror-stale,*|*,internal-error,*|*,no-trailer,*|*,bad-trailer,*)
                clause=" and listed notes may be held or superseded: do not relaunch until a complete read" ;;
        esac
        printf -- '- RESUME docs incomplete (%s): some open notes may be missing%s; re-run: %s%s\n' "$reasons" "$clause" "$cmd" "$([ "$hidden" -le 0 ] || printf ' (merge_hidden=%s)' "$hidden")"
    fi
    while IFS=$'\t' read -r tag key path at rest; do
        [ "$tag" = UNVERIFIED ] || continue
        printf -- '- RESUME doc `%s`: ticket %s not checked (%s), check before relaunch\n' "$path" "$key" "${rest#reason=}"
    done <<EOF_UNV
$on_out
EOF_UNV
    while IFS=$'\t' read -r tag key path at st orig; do
        [ "$tag" = NOTE ] || continue
        total=$((total + 1))
        [ "$total" -le "$cap" ] || continue
        label="$(worker_label "$path")"
        orig="${orig#orig=}"
        if [ -n "$orig" ] && [ "$orig" != - ]; then marker="$(worker_tail_status "$orig")"; else marker="$(worker_tail_status "$path")"; fi
        printf -- '- RESUME doc `%s`: %s, last marker %s, open %s\n' "$path" "$label" "${marker:-none}" "$(open_notes_age_text "$at")"
    done <<EOF_NOTES
$on_out
EOF_NOTES
    [ "$total" -le "$cap" ] || printf -- '- +%s more open RESUME docs: list them with %s%s\n' "$((total - cap))" "$cmd" "$([ "$hidden" -le 0 ] || printf ' (merge_hidden=%s)' "$hidden")"
}

OPERATOR_DIRECTED_KEYS=""
must_disposition_section() {
    local pdoc="$1" pdir="$2" live="$3" dead="$4" smanifest="$5" rmanifest="${6:-$5}" prs line n branch title key found rows cap="${CHIEF_MUST_CAP:-30}" total=0 npr=0 nop=0
    local mirror f fm fv st created ver rest_ pstem pdate prio ttl fresh resume_rc
    printf '## Must disposition\n\n'
    printf 'Rule on each row (relaunch, GO, park or close) before dispatching.\n\n'
    mirror="$(must_mirror)"
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    {
        must_open_notes_rows "$pdir" "$mirror" "$cap"
        prs="$(bash "$HERE/../chief-kit/handoff-facts.sh" prs "$pdoc" --repo "$repo" 2>/dev/null)" || prs=""  # swallow-ok: an unreadable PR list names no row; the orphan-PR gate already ran
        while IFS= read -r line; do
            [[ "$line" =~ ^#([0-9]+)[[:space:]] ]] || continue
            n="${BASH_REMATCH[1]}"
            branch="$(printf '%s\n' "$line" | sed -n 's/.*(\([^()]*\))$/\1/p')"
            case "$branch" in dependabot/*) continue ;; esac
            title="${line#\#"$n" }"; title="${title% \("$branch"\)}"
            key=""
            if [[ "$line" =~ \[([A-Za-z][A-Za-z0-9]*-[0-9]+)\] ]]; then key="${BASH_REMATCH[1]}"
            elif [[ "$branch" =~ ([A-Za-z][A-Za-z0-9]*-[0-9]+) ]]; then key="${BASH_REMATCH[1]}"; fi
            found=""
            if [ -n "$key" ]; then
                found="$(printf '%s' "$live" | awk -F'\t' -v k="$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')" '{ d = toupper($2); sub(/.*\//, "", d); if (index(d, k "-") == 1 || index(d, "-" k "-") > 0) { print 1; exit } }')"
            fi
            [ -z "$found" ] || continue
            npr=$((npr + 1))
            [ "$npr" -le "$cap" ] || continue
            printf -- '- PR #%s (%s) has no live worker: %s\n' "$n" "$branch" "$title"
        done <<EOF_PRS
$prs
EOF_PRS
        [ "$npr" -le "$cap" ] || printf -- '- +%s more open PRs with no live worker: list them with gh pr list\n' "$((npr - cap))"
        resume_rc=0
        if [ -n "${CHIEF_MUST_RESUME_ROWS:-}" ]; then
            rows="$(bash "$CHIEF_MUST_RESUME_ROWS" 2>/dev/null)" || resume_rc=$?  # swallow-ok: the failure becomes a Must disposition row below
        else
            rows="$(timeout -k 2 90 bash "$kit/next-dispatchable.sh" --resume-only ${rmanifest:+--workers-from "$rmanifest"} 2>/dev/null)" || resume_rc=$?  # swallow-ok: the failure becomes a Must disposition row below
        fi
        if [ "$resume_rc" -ne 0 ]; then
            printf -- '- RESUME rows unavailable: next-dispatchable.sh --resume-only exited %s (124 is a timeout), so the In Progress tickets with no worker are not listed; re-run: bash %s --resume-only --workers-from %s\n' "$resume_rc" "$kit/next-dispatchable.sh" "$smanifest"
        fi
        while IFS=$'\t' read -r st ver rest_; do
            [ "$st" = RESUME ] || continue
            total=$((total + 1))
            [ "$total" -le "$cap" ] || continue
            printf -- '- RESUME row %s %s\n' "$ver" "$rest_"
        done <<EOF_ROWS
$rows
EOF_ROWS
        [ "$total" -le "$cap" ] || printf -- '- +%s more RESUME rows: list them with next-dispatchable.sh --resume-only\n' "$((total - cap))"
    }
    OPERATOR_DIRECTED_KEYS=""
    pstem="${pdoc##*/}"; pdate="$(printf '%s' "$pstem" | sed -n 's/.*-nextleg-\([0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}\).*/\1/p')"
    fv="$(awk '$0 == "## Live state" { s = 1; next } s && /^## / { exit } s && index($0, "focus-version:") == 1 { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }' "$pdoc" | sed -n 's/^\(v[0-9][0-9.]*\).*/\1/p')"
    fresh=""
    if [ -n "$mirror" ] && [ -d "$mirror" ]; then
        fresh="$(find "$mirror" -maxdepth 1 -name .cursor.json -mmin "-${CHIEF_MUST_MIRROR_MIN:-1440}" -print -quit 2>/dev/null)" || fresh=""  # swallow-ok: an unreadable mirror reads as unavailable, said below
    fi
    if [ -z "$fresh" ]; then
        printf -- '- operator-directed tickets unavailable: the Jira mirror (%s) has no sync stamp (.cursor.json) newer than %s minutes, so no To Do ticket is listed; refresh the mirror, then list the operator-directed To Do tickets of the focus version by hand\n' "${mirror:-no path}" "${CHIEF_MUST_MIRROR_MIN:-1440}"
    else
        while IFS= read -r f; do
            key="${f##*/}"; key="${key%.md}"
            fm="$(sed -n '2,/^---$/p' "$f")"
            grep -q '^statusCategory: "To Do"$' <<< "$fm" || continue
            grep -q '^labels: .*"operator-directed"' <<< "$fm" || continue
            [ -z "$fv" ] || grep -q "^fixVersions: .*\"$fv\"" <<< "$fm" || continue
            printf '%s' "$live" | awk -F'\t' -v k="$key" '{ d = $2; sub(/.*\//, "", d); if (index(d, k "-") == 1 || index(d, "-" k "-") > 0) f = 1 } END { exit !f }' && continue
            created="$(sed -n 's/^created: "\([0-9-]*\)T.*$/\1/p' <<< "$fm")"
            prio="$(sed -n 's/^priority: "\(.*\)"$/\1/p' <<< "$fm")"
            ttl="$(sed -n 's/^# [A-Z][A-Z0-9]*-[0-9]*: //p' "$f" | head -n 1)"
            nop=$((nop + 1))
            if [ "$nop" -le "$cap" ]; then printf -- '- operator-directed %s (%s, no worker): %s\n' "$key" "${prio:-no priority}" "$ttl"; fi
            if { [ -n "$pdate" ] && [ -n "$created" ] && [[ ! "$created" < "$pdate" ]]; }; then
                OPERATOR_DIRECTED_KEYS="$OPERATOR_DIRECTED_KEYS$key "
            fi
        done < <(grep -l '"operator-directed"' "$mirror"/*.md 2>/dev/null | sort)
        [ "$nop" -le "$cap" ] || printf -- '- +%s more operator-directed To Do tickets with no worker: list them from the Jira mirror\n' "$((nop - cap))"
    fi
    for f in "$root"/.locks/queue/*.lock; do
        [ ! -f "$f/owner.json" ] || ! jq -e '.handover | strings | length > 0' "$f/owner.json" >/dev/null 2>&1 || continue
        [ -d "$f" ] || continue
        printf -- '- queue lock %s has no readable owner file, so the worker it holds is not listed; check it: bash %s status --sweep\n' "$(basename "$f" .lock)" "$repo/scripts/handover/queue-lock.sh"
    done
    if [ -n "$dead" ]; then
        printf -- '- retired from the fleet manifests (no live worker, nothing to relaunch from the row): %s\n' "$(printf '%s\n' "$dead" | awk -F'\t' 'NF { printf "%s%s", sep, $1; sep = ", " }')"
    fi
}

must_cap_cut() {
    MCAP="$1" MCUT="$2" MADD="$3" awk '
        function kind_of(l) {
            if (l ~ /not checked \(/) return ""
            if (l ~ /^- RESUME doc `/) return "open RESUME doc"
            if (l ~ /^- PR [#]/) return "open PR"
            if (l ~ /^- RESUME row /) return "RESUME row"
            if (l ~ /^- operator-directed /) return "operator-directed ticket"
            return ""
        }
        { line[++n] = $0; k = kind_of($0); kind[n] = k; if (k != "") total[k]++ }
        END {
            cap = ENVIRON["MCAP"] + 0; cut = ENVIRON["MCUT"] + 0; added = 0
            for (i = 1; i <= n; i++) {
                l = line[i]; k = kind[i]
                if (k != "") {
                    seen[k]++
                    if (seen[k] > cap) {
                        if (seen[k] == cap + 1) print "- +" (total[k] - cap) " more " k " rows (.must.txt)"
                        continue
                    }
                }
                if (cut && l ~ /^- / && length(l) > 140 && l !~ /unavailable|incomplete|bash |re-run:|check it:|check before relaunch|^- \+[0-9]+ more /) l = substr(l, 1, 140) " …"
                print l
                if (!added && i > 1 && line[i] == "" && line[i - 1] ~ /^Rule on each row/) { added = 1; if (ENVIRON["MADD"] != "") print ENVIRON["MADD"] }
            }
        }'
}

carry_operator_priority() {
    local k new="" has
    for k in $2; do
        grep -qwF "$k" <<< "$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && /^priority:/' "$1")" || new="$new$k "
    done
    new="${new% }"
    [ -n "$new" ] || return 0
    has="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && /^priority:/ { print 1; exit }' "$1")"
    if SL_new="$new" SL_has="$has" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && !done && /^priority:/ {
            v = $0; sub(/^priority:[[:space:]]*/, "", v)
            if (v == "" || v == "none" || v ~ /^</) print "priority: " ENVIRON["SL_new"]; else print "priority: " ENVIRON["SL_new"] " | " v
            done = 1; next
        }
        f && !done && ENVIRON["SL_has"] == "" && /^board:/ { print "priority: " ENVIRON["SL_new"]; done = 1 }
        { print }' "$1" > "$1.prio" && mv "$1.prio" "$1"; then :; else
        rm -f "$1.prio"; err "warning: could not carry the operator-directed keys into the priority: line of $1"
    fi
}

superseded_direction_paras() {
    awk -v mode="$1" '
        function flush(   i, sup) {
            if (n == 0) return
            sup = (para[1] ~ /^RECOVERY ADMINISTRATION ONLY/ || para[1] ~ /^OPERATOR 2026-11-22 03:20Z/)
            if ((mode == "drop") == sup) for (i = 1; i <= n; i++) print para[i]
            n = 0; blank = 0
        }
        /^[[:space:]]*$/ { if (n) { para[++n] = $0; blank = 1 }; next }
        { if (blank) flush(); para[++n] = $0 }
        END { flush() }'
}

capq_awk() {
    cat <<'CAPQ_AWK_END'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function balanced(s,   d, i, c) {
    d = 0
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "(") d++
        else if (c == ")") { if (d == 0) return 0; d-- }
    }
    return d == 0
}
function drop_clause(v, marker,   p, rest, q) {
    p = index(v, marker)
    if (!p) return v
    rest = substr(v, p + length(marker))
    q = index(rest, " || ")
    return substr(v, 1, p - 1) (q ? substr(rest, q) : "")
}
function is_hold_tok(tok,   w, n, a, i) {
    w = tok; gsub(/[^A-Za-z0-9_]/, " ", w)
    n = split(w, a, " ")
    for (i = 1; i <= n; i++) if (tolower(a[i]) == "held" || tolower(a[i]) == "hold") return 1
    return 0
}
function hold_end(s,   pos, rest, tok) {
    pos = 0; rest = s
    while (match(rest, /[^ \t]+/)) {
        tok = substr(rest, RSTART, RLENGTH)
        pos = pos + RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
        if (tok ~ /^(wake|resume)=/) continue
        if (is_hold_tok(tok)) return pos
    }
    return 0
}
function is_held(s,   n, a, i) {
    n = split(s, a, /[ \t]+/)
    for (i = 1; i <= n; i++) if (a[i] !~ /^(wake|resume)=/ && is_hold_tok(a[i])) return 1
    return 0
}
BEGIN {
    seglim = ENVIRON["QSEG"] + 0; othlim = ENVIRON["QOTH"] + 0
    owed = "operator[ -](sign-?off|runs?|words|signs?|decides?|on telegram|only)|telegram ask|operator-owed"
    prev_a = 0; prev_m = 0; prev_k = 0
}
{
    v = $0
    if (match(v, / \|\| chief\.sh next queue overflow: older [0-9]+, shortened [0-9]+, moved [0-9]+/)) {
        split(substr(v, RSTART, RLENGTH), nn, /[^0-9]+/)
        prev_a = nn[2] + 0; prev_m = nn[3] + 0; prev_k = nn[4] + 0
        had = 1
        old = substr(v, RSTART)
        rest = old
        while (match(rest, /earlier: chief\.sh overflow --doc [^ ;]+/)) {
            earl[++ne] = substr(rest, RSTART + 33, RLENGTH - 33)
            rest = substr(rest, RSTART + RLENGTH)
        }
        if (match(old, /list: chief\.sh overflow --doc [^ ;]+/)) {
            oldlist = substr(old, RSTART + 30, RLENGTH - 30)
            d_old = oldlist; sub(/\/[^\/]*$/, "", d_old)
            d_new = ENVIRON["QDOC"]; sub(/\/[^\/]*$/, "", d_new)
            if (d_old != d_new) earl[++ne] = oldlist
        }
    }
    v = drop_clause(v, " || chief.sh next queue overflow:")
    if (index(v, " || older segments of this line:")) { had = 1; prev_a = prev_a + ENVIRON["QOLDER"] }
    v = drop_clause(v, " || older segments of this line:")
    t = index(v, "||")
    head = t ? substr(v, 1, t - 1) : v
    sub(/[ \t]+$/, "", head)
    tail = t ? " " substr(v, t) : ""
    n = split(head, seg, "|")
    oth = 0; shorten_n = 0; moved_n = 0; out = ""; hist = ""
    for (i = 1; i <= n; i++) {
        s = seg[i]; tt = trim(s)
        keep = s
        if (tt == "" || tolower(tt) ~ owed || !balanced(tt)) {
        } else if (is_held(tt)) {
            if (length(tt) > seglim && tt !~ / …$/) {
                he = hold_end(tt)
                pre = he ? substr(tt, 1, he) : ""
                if (he && balanced(pre)) {
                    short = pre
                    m = split(tt, tk, /[ \t]+/)
                    for (j = 1; j <= m; j++) if (tk[j] ~ /^(wake|resume)=/ && index(pre, tk[j]) == 0) short = short " " tk[j]
                    short = short " …"
                    if (length(short) < length(tt)) {
                        lead = s; sub(/[^ \t].*$/, "", lead)
                        keep = lead short
                        hist = hist "shortened: " tt "\n"; shorten_n++
                    }
                }
            }
        } else {
            oth += length(tt)
            if (i > 1 && oth > othlim) { hist = hist "moved: " tt "\n"; moved_n++; continue }
        }
        out = out (i == 1 ? "" : "|") keep
    }
    line = out tail
    earlier_clauses = ""
    for (i = 1; i <= ne; i++) earlier_clauses = earlier_clauses "; earlier: chief.sh overflow --doc " earl[i]
    if (had || shorten_n + moved_n > 0) line = line " || chief.sh next queue overflow: older " (prev_a) ", shortened " (prev_m + shorten_n) ", moved " (prev_k + moved_n) "; list: chief.sh overflow --doc " ENVIRON["QDOC"] earlier_clauses
    printf "%s\n", line
    printf "%s", hist > ENVIRON["QHIST"]
    printf "%d %d\n", shorten_n, moved_n > ENVIRON["QCNT"]
}
CAPQ_AWK_END
}
cap_queue_line() {
    local doc="$1" stem="$2" line new tmp
    line="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f && index($0, "queue:") == 1 { print; exit }' "$doc")"
    case "$line" in "queue: "*) ;; *) return 0 ;; esac
    tmp="$doc.cq"
    capq_awk > "$tmp.awk"
    new="$(printf '%s\n' "${line#queue: }" | LC_ALL=C QSEG="${CHIEF_QUEUE_SEGMENT_BYTES:-160}" QOTH="${CHIEF_QUEUE_OTHER_BYTES:-400}" QOLDER="${SEED_QUEUE_OLDER_N:-0}" QDOC="$doc" QHIST="$tmp.hist" QCNT="$tmp.cnt" awk -f "$tmp.awk")" \
        || { rm -f "$tmp.hist" "$tmp.cnt" "$tmp.awk"; err "warning: could not bound the queue: line of $doc; left as seeded"; return 0; }
    rm -f "$tmp.awk"
    if [ -s "$tmp.hist" ]; then
        if ! hist_file_append "$(dirname "$doc")" "queue: segments shortened or moved by chief.sh next from $stem" "$(cat "$tmp.hist")"; then
            rm -f "$tmp.hist" "$tmp.cnt"; err "warning: could not write the queue history; left the queue: line as seeded"; return 0
        fi
    fi
    rm -f "$tmp.hist" "$tmp.cnt"
    [ "$new" != "${line#queue: }" ] || return 0
    if CQ_NEW="queue: $new" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && !d && index($0, "queue:") == 1 { print ENVIRON["CQ_NEW"]; d = 1; next }
        { print }' "$doc" > "$tmp"; then
        atomic_write "$doc" < "$tmp" || err "warning: could not write the bounded queue: line into $doc"
        rm -f "$tmp"
    else
        rm -f "$tmp"; err "warning: could not write the bounded queue: line into $doc"
    fi
}

POOL_KEPT=""
POOL_DROPPED=""
split_pool_lines() {
    local lines="$1" probe="$2.pools" keys done_keys="" merged="" json="" tb split us
    us="$(printf '\037')"
    POOL_KEPT="$lines"; POOL_DROPPED=""
    [ -n "$lines" ] || return 0
    keys="$(printf '%s\n' "$lines" | awk '{
        s = $0; sub(/^pool-disposition:[ \t]*/, "done:", s)
        while (match(s, /done:[A-Z][A-Z0-9_]*-[0-9]+/)) {
            k = substr(s, RSTART + 5, RLENGTH - 5); if (!seen[k]++) print k
            s = substr(s, RSTART + RLENGTH)
        } }')"
    if [ -n "$keys" ]; then
        if { echo '## Live state'; printf '%s\n' "$keys" | sed 's/.*/pool-disposition: & hold probe/'; } > "$probe" &&
            done_keys="$(bash "$HERE/../orphan-pr-check.sh" --stale-report --doc "$probe")"; then
            done_keys="$(printf '%s\n' "$done_keys" | awk -F'\t' '$1 == "DONE-POOL" { print $2 }' | tr '\n' ' ')"
        else
            done_keys=""; err "warning: the Done keys could not be read; no pool-disposition: line is dropped as Done"
        fi
        rm -f "$probe"
    fi
    if grep -qE '[[:space:]]wake=[^[:space:]]*pr[:-][0-9]' <<< "$lines"; then
        if [ -n "${ORPHAN_PR_CHECK_PRS_ALL:-}" ]; then
            json="$(cat "$ORPHAN_PR_CHECK_PRS_ALL")" || json=""  # read-sink-ok: a test seam for the gh output, parsed as JSON and never used as a prompt
        elif [ -z "${ORPHAN_PR_CHECK_PRS:-}" ]; then
            tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh")"
            json="$(cd "${project_dir:-$repo}" && GH_READ_NO_MAIN_FALLBACK=1 ${tb:+"$tb" -k 2 30} "$HERE/../../lib/gh-read.sh" pr list --state merged --limit 1000 --json number,state)" || json=""
        fi
        if [ -z "$json" ] || ! merged="$(jq -r '.[] | select(.state == "MERGED") | .number' <<< "$json")"; then
            merged=""; err "warning: the merged PRs could not be read; no pool-disposition: line is dropped on a wake=pr:"
        fi
        merged="$(printf '%s\n' "$merged" | tr '\n' ' ')"
    fi
    if ! split="$(printf '%s\n' "$lines" | PL_DONE="$done_keys" PL_MERGED="$merged" awk '
        BEGIN {
            n = split(ENVIRON["PL_DONE"], t, " "); for (i = 1; i <= n; i++) isdone[t[i]] = 1
            n = split(ENVIRON["PL_MERGED"], t, " "); for (i = 1; i <= n; i++) ismerged[t[i]] = 1
        }
        {
            v = $0; sub(/^pool-disposition:[ \t]*/, "", v)
            n = split(v, a, /[ \t]+/); why = ""
            if (n >= 3 && a[2] ~ /^(slice|close|question|hold|park)$/) {
                if (a[1] in isdone) why = a[1] " is Done"
                for (i = 3; i <= n && why == ""; i++) {
                    if (a[i] !~ /^wake=/) continue
                    m = split(substr(a[i], 6), e, ",")
                    for (j = 1; j <= m && why == ""; j++) {
                        pr = ""
                        if (e[j] ~ /^pr:[0-9]+$/) pr = substr(e[j], 4)
                        else if (e[j] ~ /^pr-[0-9]+-merge$/) { pr = e[j]; gsub(/[^0-9]/, "", pr) }
                        if ((pr != "" && (pr in ismerged)) || (e[j] ~ /^done:/ && (substr(e[j], 6) in isdone))) why = "wake=" e[j] " fired"
                    }
                }
            }
            if (why == "") print "K\037" $0; else print "D\037" a[1] "\037" why "\037" $0
        }')"; then
        err "warning: could not sort the pool-disposition: lines; carried them all"
        return 0
    fi
    POOL_KEPT="$(printf '%s\n' "$split" | sed -n "s/^K$us//p")"
    POOL_DROPPED="$(printf '%s\n' "$split" | sed -n "s/^D$us//p")"
}

LS_HISTORY_REF=""
SEED_QUEUE_OLDER_N=0
CHAIN_RENAMED=0
seed_live_fields() {
    local doc="$1" live="$2" stem="$3" workers go new_legs new_go hdir hfile sep="" wkey=workers
    workers="$(seeded_live_field "$live" "$wkey")"
    go="$(seeded_live_field "$live" "last GO")"
    new_legs="$(open_legs_block "$workers" "${5:-${doc%.md}.fleet.json}")"
    new_go="$(latest_go_only "$go")"
    [ "$CHAIN_RENAMED" -ne 1 ] || new_go="$(printf '%s\n' "$new_go" | sed -E 's/[;,] earlier [`#]?[0-9]+:[0-9a-f]{7,}.*$//')"
    if [ "$new_legs" != "$workers" ] || [ "$new_go" != "$go" ]; then
        hdir="$(dirname "$doc")/specs/history"
        hfile="$hdir/chief-live-state-$stem.md"
        [ ! -s "$hfile" ] || sep=$'\n'
        if mkdir -p "$hdir" && { printf '%s# Live state trimmed by chief.sh next from %s at %s\n\n%s: %s\nlast GO: %s\n' "$sep" "$stem" "$(date -u +%Y-%m-%dT%H:%MZ)" "$wkey" "$workers" "$go" >> "$hfile"; } 2>/dev/null; then
            LS_HISTORY_REF="$hfile"
        else
            err "warning: could not write the Live state history to $hfile; seeded the workers: and last GO: lines whole"
            new_legs="$workers"; new_go="$go"
        fi
    fi
    LIVE_WORKER_ROWS=""
    if [ -n "${4:-}" ]; then
        LIVE_WORKER_ROWS="$(live_worker_rows "$4" "$(dirname "$4")")"
        new_legs="$(carry_live_workers "$new_legs" "$LIVE_WORKER_ROWS" "$workers" "${6:-}")"
    fi
    local pools key why line
    pools="$(printf '%s\n' "$live" | sed -n '/^pool-disposition:/p')"
    split_pool_lines "$pools" "$doc"
    if [ -n "$POOL_DROPPED" ]; then
        hdir="$(dirname "$doc")/specs/history"
        hfile="$hdir/chief-live-state-$stem.md"
        sep=""; [ ! -s "$hfile" ] || sep=$'\n'
        if mkdir -p "$hdir" && { { printf '%s# Live state trimmed by chief.sh next from %s at %s\n\npool-disposition lines dropped:\n' "$sep" "$stem" "$(date -u +%Y-%m-%dT%H:%MZ)"
                printf '%s\n' "$POOL_DROPPED" | awk -F'\037' '{ print $3 }'; } >> "$hfile"; } 2>/dev/null; then
            LS_HISTORY_REF="$hfile"
            while IFS=$'\037' read -r key why line; do
                printf 'next: dropped pool-disposition line of %s (%s): %s\n' "$key" "$why" "$line" >&2
            done <<< "$POOL_DROPPED"
        else
            err "warning: could not write the Live state history to $hfile; carried every pool-disposition: line"
            POOL_KEPT="$pools"
        fi
    fi
    if [ -n "$pools" ]; then
        new_legs="$(printf '%s\n' "$new_legs" | sed '/^pool-disposition:/d')"
    fi
    local queue newest seg moved kept
    queue="$(seeded_live_field "$live" queue)"
    newest="$(queue_newest_segment "$queue")"
    if [ "$newest" != "$queue" ]; then
        moved=""; kept=""
        SEED_QUEUE_OLDER_N=0
        while IFS= read -r seg; do
            [ -n "$seg" ] || continue
            if queue_segment_owed "$seg"; then kept="$kept$seg"; else moved="$moved$seg"; SEED_QUEUE_OLDER_N=$((SEED_QUEUE_OLDER_N + 1)); fi
        done < <(queue_older_segments "${queue#"$newest"}")
        if [ -z "$moved" ]; then
            queue="$newest$kept"
        elif hist_file_append "$(dirname "$doc")" "queue: older segments, trimmed by chief.sh next from $stem" "$moved"; then
            queue="$newest$kept || older segments of this line: $HIST_REL"
        else
            err "warning: could not write the older queue segments to the history file; seeded the queue: line whole"
        fi
    fi
    local gone
    if [ -n "${4:-}" ] && gone="$(bash "$HERE/../orphan-pr-check.sh" --gone-held --doc "$4" --repo "${project_dir:-$repo}" 2>/dev/null)" && [ -n "$gone" ]; then  # swallow-ok: an unreadable PR list or doc drops nothing, the queue: line seeds as read
        queue="$(SL_gone="$gone" awk '
            BEGIN { n = split(ENVIRON["SL_gone"], g, "\n"); for (i = 1; i <= n; i++) drop[g[i]] = 1 }
            {
                t = index($0, "||"); head = t ? substr($0, 1, t - 1) : $0; tail = t ? substr($0, t) : ""
                m = split(head, seg, "|"); out = ""; sep = ""
                for (i = 1; i <= m; i++) if (!(seg[i] in drop)) { out = out sep seg[i]; sep = "|" }
                sub(/^[ \t]+/, "", out); sub(/[ \t]+$/, "", out)
                if (tail != "") out = (out == "" ? "" : out " ") tail
                print (out == "" ? "none" : out)
            }' <<< "$queue")"
    fi
    SL_workers="$new_legs" SL_queue="$queue" SL_pools="$POOL_KEPT" \
    SL_last_GO="$new_go" SL_acked="$(seeded_live_field "$live" acked)" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && /^(workers|queue|last GO|acked): </ {
            name = substr($0, 1, index($0, ":") - 1); v = ENVIRON["SL_" (name == "last GO" ? "last_GO" : name)]
            if (v != "") print name ": " v; else print
            if (name == "workers" && ENVIRON["SL_pools"] != "") print ENVIRON["SL_pools"]
            next
        }
        { print }' "$doc" > "$doc.seed" || { rm -f "$doc.seed"; err "could not seed the Live state into $doc"; exit 1; }
    mv "$doc.seed" "$doc"
}

precompute_action_zero() {
    local doc="$1" az="${ACTION_ZERO_SCRIPT:-$kit/action-zero.sh}" out arc=0 tb jall jline jn jitems full_note="" sumf
    sumf="${doc%.md}.action-zero.txt"
    tb="$(bash -c '. "$1" >/dev/null 2>&1; printf %s "$_TIMEOUT_BIN"' _ "$HERE/../../lib/timeout-bin.sh" 2>/dev/null)" # swallow-ok: no timeout binary = an unbounded run
    jall="$(judges_owed_now)"
    jline="$jall"
    if [ "${CHIEF_AZ_SUMMARY:-1}" = 0 ]; then
        out="$(${tb:+"$tb" -k 2 "${ACTION_ZERO_SECS:-300}"} bash "$az" --doc "$doc" --root "$root" --prefix "$prefix" --repo "$repo" 2>&1)" || arc=$?
        out="$(printf '%s\n' "$out" | awk '/^== (DOC|C29)$/ { s = 1; next } /^== / { s = 0 } !s')"
    else
        out="$(${tb:+"$tb" -k 2 "${ACTION_ZERO_SECS:-300}"} bash "$az" --doc "$doc" --root "$root" --prefix "$prefix" --repo "$repo" --summary "$sumf" 2>&1)" || arc=$?
        if [ -f "$sumf" ]; then
            if awk '/^== (DOC|C29)$/ { s = 1; next } /^== / { s = 0 } !s' "$sumf" > "$sumf.tmp"; then
                mv "$sumf.tmp" "$sumf" || rm -f "$sumf.tmp"
            else
                rm -f "$sumf.tmp"
            fi
        else
            printf '%s\n' "$out" > "$sumf"
        fi
        out="$(printf '%s\n' "$out" | grep -v -e '^c29:' -e '^doc:' -e '^full output: ' || :)"  # swallow-ok: an empty result is the unavailable line below
        { printf '\n== JUDGES OWED\n'; printf '%s\n' "$jall"; } >> "$sumf" 2>/dev/null || err "warning: could not append the judges owed to $sumf"
        case "$jall" in
            "JUDGE-OWED: "*) ;;
            *) jn="$(printf '%s\n' "$jall" | grep -c '^JUDGE-OWED ' || :)"  # swallow-ok: grep -c exits 1 on a count of 0
               jitems="$(printf '%s\n' "$jall" | awk -F' — ' '/^JUDGE-OWED / { q = $1; sub(/^JUDGE-OWED /, "", q); sub(/ .*/, "", q); k = $2; sub(/.* on /, "", k); if (q == "unknown") k = ""; printf "%s%s%s", (n++ ? ", " : ""), q, (k == "" ? "" : " " k) }')"
               jline="judges owed: $jn | $jitems" ;;
        esac
        full_note=" Everything the call printed, and each judge's brief path, beside this doc: \`${sumf##*/}\`."
    fi
    [ "$arc" -eq 0 ] || out="$out
unavailable (action-zero.sh exited $arc): run it yourself"
    AZ_BLOCK="### Pre-computed by chief.sh next at $(date -u +%Y-%m-%dT%H:%MZ)

Steps 2–6 ran when \`next\` wrote this doc: verify these results, do not re-run them.${full_note}
Re-run action-zero.sh only if they are over 15 minutes old or a line reads unavailable.
C29 is left out (it must see your own session): after the parallel reads, run it as its own call alone in its turn
(auto mode drops a batched call's verdict), never inside the step 1 or step 8 batch, then step 1's call:
\`bash \"$repo/scripts/himmel-doctor.sh\" --only C29\`

\`\`\`text
$out
\`\`\`

Judges owed (chief-sections/judge.md):
$jline" awk '{ print } !d && /^## (Start|ACTION ZERO)/ { print ""; print ENVIRON["AZ_BLOCK"]; d = 1 }
        END { if (!d) { print ""; print ENVIRON["AZ_BLOCK"] } }' "$doc" > "$doc.az" \
        || { rm -f "$doc.az"; err "could not write the pre-computed ACTION ZERO into $doc"; return 0; }
    mv "$doc.az" "$doc"
}

doc_sizes() {
    # shellcheck disable=SC2016  # awk expands its own field references
    env LC_ALL=C awk '
        { b = length($0) + 1; whole += b }
        $0 == "## Current direction" { dir = 1; dirb += b; next }
        dir && /^## / { dir = 0 }
        dir { dirb += b }
        END { print whole, whole - dirb }' "$1"
}

doc_budget_check() {
    [ "$1" -le "${CHIEF_DOC_BUDGET_BYTES:-30720}" ] && [ "$2" -le "${CHIEF_DOC_OUTSIDE_BYTES:-26000}" ]
}

doc_budget_report() {
    local doc="$1" sizes whole outside parts row i=0 budget="${CHIEF_DOC_BUDGET_BYTES:-30720}" limit="${CHIEF_DOC_OUTSIDE_BYTES:-26000}"
    sizes="$(doc_sizes "$doc")"; whole="${sizes% *}"; outside="${sizes#* }"
    doc_budget_check "$whole" "$outside" && return 0
    parts="$(LC_ALL=C awk '
        function flush() { if (name != "") printf "%d\t%s\n", n, name }
        /^## / { flush(); name = substr($0, 4); sub(/ —.*/, "", name); n = 0 }
        { n += length($0) + 1 }
        END { flush() }' "$doc" | sort -rn | sed -n '1,3p' | awk -F'\t' '{ printf "%s%s %s", (NR > 1 ? ", " : ""), $2, $1 }')"
    local pool_note
    pool_note="$(export LC_ALL=C; awk '/^## / { live = ($0 == "## Live state") } live && index($0, "pool-disposition:") == 1 { n++; b += length($0) + 1 } END { if (n) printf "; carried pool-disposition lines: %d, %d bytes", n, b }' "$doc")"
    while [ "$i" -lt 3 ]; do
        i=$((i + 1))
        row="- doc over budget: $whole/$budget bytes, $outside/$limit outside Current direction; largest: $parts$pool_note. Shrink it before the next hand-over."
        if ! DB_ROW="$row" awk '
                function put() { if (!done) { print ENVIRON["DB_ROW"]; done = 1 } }
                /^## / && !/^## Must disposition/ { inm = 0 }
                inm && /^- doc over budget: / { next }
                /^## Must disposition/ { inm = 1; print; next }
                inm && /^Rule on each row/ { print; lead = 1; next }
                inm && lead && /^$/ { print; put(); lead = 0; next }
                /^## Current direction/ && !done && !inm { print "## Must disposition"; print ""; print "Rule on each row (relaunch, GO, park or close) before dispatching."; print ""; print ENVIRON["DB_ROW"]; print ""; done = 1 }
                { print }' "$doc" > "$doc.db"; then
            rm -f "$doc.db"; err "warning: could not write the over-budget row into $doc"; break
        fi
        mv "$doc.db" "$doc" || { err "warning: could not write the over-budget row into $doc"; break; }
        sizes="$(doc_sizes "$doc")"
        [ "$whole $outside" != "$sizes" ] || break
        whole="${sizes% *}"; outside="${sizes#* }"
    done
    echo "chief.sh: doc-over-budget $whole/$budget outside-direction $outside/$limit: $parts" >&2
}

inflight_rows() {
    cd "$1/specs" 2>/dev/null || return 0  # swallow-ok: an unreadable source lists nothing
    find designs design plans plan proposals proposal -maxdepth 1 -type f -name '*.md' ! -name '*.md.*' -mtime "-$2" 2>/dev/null |  # gnu-ok: BSD find has -maxdepth too
        while IFS= read -r path; do printf '%s\t%s\n' "$(date -r "$path" '+%Y-%m-%d %H:%M')" "$path"; done
}
inflight_section() {
    local cap="${CHIEF_INFLIGHT_CAP:-10}" days="${CHIEF_INFLIGHT_DAYS:-2}" rows total stamp path kind key
    rows="$(inflight_rows "$1" "$days" | sort -r)"
    [ -n "$rows" ] || return 0
    total="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
    printf '## Start, plan and design in flight\n\n'
    # shellcheck disable=SC2016  # the backticks are literal markdown code spans
    printf 'Files under `specs/` beside this note, changed in the last %s days, newest first.\n\n' "$days"
    printf '%s\n' "$rows" | sed -n "1,${cap}p" | while IFS="$(printf '\t')" read -r stamp path; do
        case "$path" in
            design*) kind=design ;;
            plan*) kind=plan ;;
            *) kind=start ;;
        esac
        key="no ticket key"
        if [[ "${path##*/}" =~ [A-Z][A-Z0-9]+-[0-9]+ ]]; then key="${BASH_REMATCH[0]}"; fi
        printf -- '- specs/%s — %s, %s, changed %s\n' "$path" "$kind" "$key" "$stamp"
    done
    [ "$total" -le "$cap" ] || printf '+%s more\n' "$((total - cap))"
}

cmd_next() {
    [ -f "$console_template" ] || { err "missing template $console_template"; exit 2; }
    [ -f "$handoff_template" ] || { err "missing template $handoff_template"; exit 2; }

    local predecessor_doc predecessor_base predecessor_stem predecessor_letter predecessor_live_state predecessor_board predecessor_tracker
    predecessor_doc="$(resolve_predecessor)" || { err "no predecessor console doc found under $state_dir for '$name' — pass --doc <path>"; exit 1; }
    if [ ! -f "$predecessor_doc" ]; then
        err "predecessor console doc does not exist: $predecessor_doc"
        exit 1
    fi
    predecessor_live_state="$(awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { exit }
        f { print }
    ' "$predecessor_doc")"
    check_live_line_kept decisions DECISIONS-DROP "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_live_line_kept priority PRIORITY-DROP "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_rulings_recorded "$predecessor_doc" "$predecessor_live_state" || exit 6
    check_direction_real "$predecessor_doc" || exit 7
    check_direction_companions "$predecessor_doc" || exit 7
    check_workers_listed "$predecessor_doc" "$predecessor_live_state" || exit 1
    check_no_orphan_pr "$predecessor_doc" || exit 8
    check_owed_ledger "$(dirname "$predecessor_doc")" || exit 9
    check_silent_workers_acted "$predecessor_doc" || exit 12
    check_resume_docs_woken "$predecessor_doc" || exit 13
    check_handoff_items_owed "${predecessor_doc%.md}-HANDOFF.md" "$(dirname "$predecessor_doc")" || exit 11
    local predecessor_direction
    predecessor_direction="$(direction_block "$predecessor_doc" | sed '/./,$!d')"
    predecessor_board="$(printf '%s\n' "$predecessor_live_state" | sed -n 's/^board:[[:space:]]*//p' | head -n 1)"
    case "$predecessor_board" in
        ""|"none yet"*) predecessor_board="none yet — render it locally at ACTION ZERO step 12" ;;
    esac
    predecessor_tracker="$(printf '%s\n' "$predecessor_live_state" | sed -n 's/^tracker:[[:space:]]*//p' | head -n 1)"
    [ -n "$predecessor_tracker" ] || predecessor_tracker="none"
    predecessor_base="$(basename "$predecessor_doc")"
    predecessor_stem="${predecessor_base%.md}"
    CHIEF_BUS_PREDECESSOR="$predecessor_stem"
    if [[ "$predecessor_stem" =~ ^[A-Z0-9]+-nextleg-[0-9]{4}-[0-9]{2}-[0-9]{2}([A-Z]{1,2})-(.+)$ ]]; then
        predecessor_letter="${BASH_REMATCH[1]}"
        [ "${BASH_REMATCH[2]}" = "$name" ] || CHAIN_RENAMED=1
    else
        err "cannot parse predecessor doc name '$predecessor_base' (expected <prefix>-nextleg-<date><letter>-<name>.md)"
        exit 1
    fi
    local successor_letter
    if [ -n "$DATE_ARG" ]; then
        successor_letter="A"
    else
        successor_letter="$(next_letter "$predecessor_letter")" || { err "predecessor '$predecessor_base' is already at letter ZZ — no successor letter available (past ZZ)"; exit 1; }
    fi

    local doc="$state_dir/${prefix}-nextleg-${successor_date}${successor_letter}-${name}.md"
    local session="${prefix}-nextleg-${successor_date}${successor_letter}-${name}"
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"
    local predecessor_dir predecessor_handoff predecessor_handoff_ref successor_doc_ref
    predecessor_dir="$(dirname "$predecessor_doc")"
    predecessor_dir="$(_arm_realpath "$predecessor_dir")"
    predecessor_handoff="$predecessor_dir/${predecessor_stem}-HANDOFF.md"
    local predecessor_digest="$predecessor_dir/${predecessor_stem}-DIGEST.md" predecessor_digest_ref
    if [ "$predecessor_dir" = "$state_dir" ]; then
        predecessor_handoff_ref="$(basename "$predecessor_handoff")"
        successor_doc_ref="$(basename "$doc")"
    else
        predecessor_handoff_ref="$predecessor_handoff"
        successor_doc_ref="$doc"
    fi
    predecessor_digest_ref="${predecessor_handoff_ref%-HANDOFF.md}-DIGEST.md"

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would-doc: $doc"
        echo "would-session: $session"
        if [ -f "$predecessor_handoff" ]; then
            echo "would-handoff: $predecessor_handoff (exists — left unchanged)"
        else
            echo "would-handoff: $predecessor_handoff"
        fi
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        launch_line=$(launch_cmd "$session" "$doc") || exit $?
        echo "would-launch: $launch_line"
        return 0
    fi

    local pred_inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${predecessor_stem}.md"
    [ "$RELAY_ON_LIVE" -eq 1 ] || rm -f "$pred_inbox.relay-on-live"
    wait_launches_settled "$predecessor_dir/${predecessor_stem}.fleet.json" || exit 10

    mkdir -p "$state_dir"
    seed_standing_rules
    set -C
    if ! : 2>/dev/null > "$doc"; then
        set +C
        err "successor doc already exists, refusing to re-render it: $doc"
        exit 1
    fi
    set +C

    NEXT_STUB_DOC="$doc"

    local predecessor_manifest successor_manifest staged_manifest manifest_note carried_docs=""
    predecessor_manifest="$predecessor_dir/${predecessor_stem}.fleet.json"
    successor_manifest="${doc%.md}.fleet.json"
    staged_manifest="$successor_manifest.staged"
    manifest_note="none carried (the predecessor had no manifest); create it with fleet-manifest.sh add <manifest> <worker doc> --lane <lane>"
    if [ -f "$predecessor_manifest" ]; then
        local carried carried_at
        carried_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        NEXT_STUB_STAGED="$staged_manifest"
        cp "$predecessor_manifest" "$staged_manifest" || { err "could not copy fleet manifest $predecessor_manifest to $staged_manifest"; exit 1; }
        carried_docs="$(jq -r "$JQ_W"'W[]? | objects | .doc // empty' "$staged_manifest")" || { err "cannot read the rows of $predecessor_manifest"; exit 1; }
        local kept_from=""
        if [ -f "$successor_manifest" ]; then
            kept_from="$(jq -r '.carried_from // empty' "$successor_manifest")" || { err "cannot read the leftover $successor_manifest; move it aside and run next again"; exit 1; }
        fi
        if [ "$kept_from" = "$predecessor_manifest" ]; then
            if carried="$(jq --slurpfile e "$successor_manifest" '(.workers // []) as $w | .workers = $w + [($e[0].workers // [])[] | select(.doc as $x | any($w[]; .doc == $x) | not)]' "$staged_manifest")"; then
                printf '%s\n' "$carried" > "$staged_manifest"
            else
                err "could not keep the rows of $successor_manifest"; exit 1
            fi
        fi
        if carried="$(jq --arg p "$predecessor_manifest" --arg t "$carried_at" '. + {carried_from: $p, carried_at: $t}' "$staged_manifest")"; then
            printf '%s\n' "$carried" > "$staged_manifest"
        else
            err "warning: could not record the predecessor's manifest in $successor_manifest; ACTION ZERO will not carry a launch that lands after this copy"
        fi
        repoint_resume_rows "$staged_manifest"
        manifest_note="carried from the predecessor, already in place: start the waiter with --workers-from on it"
    fi
    local tracker_kept dir_short dir_rc
    tracker_kept="$(tracker_head "$predecessor_tracker")"
    if [ "$tracker_kept" != "$predecessor_tracker" ]; then
        if hist_file_append "$state_dir" "tracker: history tail, trimmed by chief.sh next from $predecessor_stem" "${predecessor_tracker#"$tracker_kept"}"; then
            predecessor_tracker="$tracker_kept — history: $HIST_REL"
        else
            err "warning: could not write the tracker history to the history file; seeded the tracker: line whole"
        fi
    fi
    if [ "$predecessor_dir" != "$state_dir" ]; then
        with_lock "$state_dir/.direction-companions.lock" copy_direction_companions "$predecessor_dir" "$state_dir" "$predecessor_direction" || exit 1
    fi
    local ledger="$state_dir/specs/decisions/rulings-in-force.jsonl" dir_in_force
    dir_rc=0
    if [ -f "$ledger" ] || [ "$(printf '%s' "$predecessor_direction" | wc -c | tr -d ' ')" -gt "${CHIEF_DIRECTION_SPILL_BYTES:-12000}" ]; then
        dir_short="$(printf '%s\n' "$predecessor_direction" | compress_direction "$state_dir" "$(date +%F)")" || dir_rc=$?
        case "$dir_rc" in
            0) predecessor_direction="$dir_short" ;;
            1) ;;
            *) err "warning: could not read or write the direction companion files; carried the Current direction as it was, with its pointer" ;;
        esac
    fi
    if [ -f "$ledger" ] && [ "$dir_rc" -le 1 ]; then
        bash "$kit/rulings-in-force.sh" closed-keys --bucket "$state_dir" >&2 || err "warning: could not refresh closed-keys.txt from the Jira mirror; the render reads the file as it was"
        if dir_in_force="$(printf '%s\n' "$predecessor_direction" | bash "$kit/rulings-in-force.sh" render --bucket "$state_dir" --recent 7)" && [ -n "$dir_in_force" ]; then
            predecessor_direction="$dir_in_force"
        else
            err "warning: could not render the rulings in force from $ledger; carried the Current direction as it was"
        fi
    fi
    if [ "$CHAIN_RENAMED" -eq 1 ]; then
        local dir_old dir_left
        dir_old="$(printf '%s\n' "$predecessor_direction" | superseded_direction_paras drop)"
        if [ -n "$dir_old" ]; then
            if hist_file_append "$state_dir" "Current direction: superseded recovery paragraphs, left out by chief.sh next from $predecessor_stem" "$dir_old"; then
                dir_left="$(printf '%s\n' "$predecessor_direction" | superseded_direction_paras keep)"
                predecessor_direction="$dir_left${dir_left:+

}Superseded recovery paragraphs of this direction: $HIST_REL"
            else
                err "warning: could not write the superseded recovery paragraphs to the history file; carried the Current direction whole"
            fi
        fi
    fi
    render_template "$console_template" "$doc" \
        FLEET_MANIFEST "$successor_manifest" \
        FLEET_MANIFEST_NOTE "$manifest_note" \
        AZ_FLAGS "--acquire --lock-only" \
        LETTER "$successor_letter" \
        PREDECESSOR "$predecessor_base" \
        PREDECESSOR_HANDOFF "$predecessor_digest_ref** and the full HANDOFF **$predecessor_handoff_ref" \
        SESSION_NAME "$session" \
        INBOX "$inbox" \
        HANDOVER_ROOT "$root" \
        STATE_DIR "$state_dir" \
        REPO "$repo" \
        PREFIX "$prefix" \
        BUCKET "$bucket" \
        KIT "$kit" \
        FILL_PERCENT "$fill_percent" \
        RELEASE_TOKEN "none yet — acquire your own at ACTION ZERO and record it here" \
        BOARD_URL "$predecessor_board" \
        TRACKER_URL "$predecessor_tracker" \
        CARRIED_LIVE_STATE "$(carried_live_state "$predecessor_live_state" "$(dirname "$doc")" "$predecessor_base"; carried_residual_must "$predecessor_doc")" \
        CARRIED_DIRECTION "$predecessor_direction" \
        MODEL "$model" \
        PROJECT "$project_doc_value"
    local seed_manifest="" read_manifest="$successor_manifest"
    if [ -f "$staged_manifest" ]; then seed_manifest="$staged_manifest"; read_manifest="$predecessor_manifest"; fi
    seed_live_fields "$doc" "$predecessor_live_state" "$predecessor_stem" "$predecessor_doc" "$seed_manifest" "$successor_letter"
    bash "$kit/queue-prune.sh" --doc "$doc" --apply >/dev/null 2>"$doc.qp" || err "warning: queue-prune.sh did not run ($(head -n 1 "$doc.qp" 2>/dev/null)); dead queue segments stay"  # swallow-ok: a failed prune is named on stderr and leaves the line as seeded
    rm -f "$doc.qp"
    cap_queue_line "$doc" "$predecessor_stem"
    check_workers_carried "$doc" "$LIVE_WORKER_ROWS" || exit 1
    local dead_rows
    dead_rows="$(dead_manifest_rows "$predecessor_manifest")"
    local must_txt="${doc%.md}.must.txt" must_added="" prune_count prune_closed prune_total printed_keys
    CHIEF_MUST_CAP=1000000 must_disposition_section "$predecessor_doc" "$(dirname "$predecessor_doc")" "$LIVE_WORKER_ROWS" "$dead_rows" "$successor_manifest" "$read_manifest" > "$doc.must"
    if grep -q '^- ' "$doc.must"; then
        if awk -v p="${must_txt##*/}" '/^Rule on each row/ && !d { print $0 " Every row, uncut, beside this doc: " p; d = 1; next } { print }' "$doc.must" > "$doc.mustfull" && cp "$doc.mustfull" "$must_txt"; then
            if ! prune_count="$(bash "$kit/priority-prune.sh" --doc "$doc" ${NEXT_DISPATCH_MIRROR:+--mirror "$NEXT_DISPATCH_MIRROR"} --count)"; then
                err "warning: priority-prune.sh could not count the closed priority keys; the Must disposition has no prune row"
                prune_count=""
            fi
            prune_closed="${prune_count%/*}"; prune_total="${prune_count#*/}"
            case "$prune_closed" in ''|*[!0-9]*|0) ;; *) must_added="- priority: $prune_closed/$prune_total keys closed; prune with an operator OK: bash $kit/priority-prune.sh --doc \"<this file>\" --apply" ;; esac
            must_cap_cut "${CHIEF_MUST_CAP:-3}" "${CHIEF_MUST_CUT:-1}" "$must_added" < "$doc.mustfull" > "$doc.must"
        else
            err "warning: could not write $must_txt; the Must disposition section carries every row"
        fi
        printed_keys="$(sed -n 's/^- operator-directed \([A-Za-z][A-Za-z0-9]*-[0-9][0-9]*\) .*/\1/p' "$doc.must" | tr '\n' ' ')"
        OPERATOR_DIRECTED_KEYS="$(printf '%s %s\n' "$OPERATOR_DIRECTED_KEYS" "$printed_keys" | tr -s ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ')"
        if awk -v mf="$doc.must" '
            /^## Current direction/ && !d { while ((getline l < mf) > 0) print l; print ""; d = 1 }
            { print }
            END { if (!d) { print ""; while ((getline l < mf) > 0) print l } }' "$doc" > "$doc.m"; then
            mv "$doc.m" "$doc" || err "warning: could not write the Must disposition section into $doc"
        else
            err "warning: could not build the Must disposition section for $doc"
        fi
    fi
    rm -f "$doc.must" "$doc.m" "$doc.mustfull"
    rulings_inbox_paragraph "$state_dir" "$predecessor_dir" | put_before_direction "$doc" "words handed in"
    rulings_report_paragraph "$state_dir" | put_before_direction "$doc" "rulings record report"
    local hf_branches
    hf_branches="$(branch_list_section "$predecessor_dir/${predecessor_stem}-BRANCHES.tsv")"
    if [ -n "$hf_branches" ]; then
        printf '%s\n' "$hf_branches" > "$doc.br"
        if awk -v bf="$doc.br" '
            /^## Current direction/ && !d { while ((getline l < bf) > 0) print l; print ""; d = 1 }
            { print }
            END { if (!d) { print ""; while ((getline l < bf) > 0) print l } }' "$doc" > "$doc.b"; then
            mv "$doc.b" "$doc" || err "warning: could not write the list of local branches into $doc"
        else
            err "warning: could not build the list of local branches for $doc"
        fi
    fi
    rm -f "$doc.br" "$doc.b"
    carry_operator_priority "$doc" "$OPERATOR_DIRECTED_KEYS"
    precompute_action_zero "$doc"
    doc_budget_report "$doc"

    echo "doc: $doc"
    echo "session: $session"

    set -C
    if : 2>/dev/null > "$predecessor_handoff"; then
        set +C
        local facts="$HERE/../chief-kit/handoff-facts.sh"
        local hf_legs hf_prs hf_summary hf_total hf_note hf_budget="${HANDOFF_BUDGET_BYTES:-6000}"
        hf_legs="$(bash "$facts" workers "$predecessor_doc" --repo "$repo" --root "$root")"
        hf_prs="$(bash "$facts" prs "$predecessor_doc" --repo "$repo")"
        hf_summary="$(bash "$facts" summary "$predecessor_doc" --repo "$repo")"
        local hf_pass=1 hf_wrapped hf_wrapped_bytes hf_inflight hf_inflight_bytes hf_owed hf_owed_bytes hf_chain hf_direction hf_lastgo
        hf_chain="$(chain_order_line "$predecessor_dir")"
        hf_direction="${hf_chain:+$hf_chain

}The outgoing direction is carried verbatim in \`$successor_doc_ref\` ## Current direction when it is short; over ${CHIEF_DIRECTION_SPILL_BYTES:-12000} bytes it is carried there as one reading line per ruling, and the full text of every ruling is in the companion files named by the line of that block beginning \`Full original text\`: read them in your first turn."
        hf_lastgo="$(bash "$facts" lastgo "$predecessor_doc" --repo "$repo")"
        hf_wrapped="$(wrapped_open_prs_section "$predecessor_doc")"
        hf_wrapped_bytes="$(printf '%s\n' "$hf_wrapped" | wc -c | tr -d ' ')"
        hf_inflight="$(inflight_section "$predecessor_dir")" || hf_inflight=""  # swallow-ok: the listing fails open, it never stops a hand-over
        hf_inflight_bytes=0
        [ -z "$hf_inflight" ] || hf_inflight_bytes="$(printf '\n%s\n' "$hf_inflight" | wc -c | tr -d ' ')"
        hf_owed="$(owed_section "$predecessor_dir")"
        hf_owed_bytes=0
        [ -z "$hf_owed" ] || hf_owed_bytes="$(printf '\n%s\n' "$hf_owed" | wc -c | tr -d ' ')"
        local hf_untracked hf_untracked_bytes=0
        hf_untracked="$(untracked_section "$predecessor_doc" "$predecessor_stem")"
        [ -z "$hf_untracked" ] || hf_untracked_bytes="$(printf '\n%s\n' "$hf_untracked" | wc -c | tr -d ' ')"
        local hf_tpl="$predecessor_handoff.tpl"
        awk '/^<!-- digest-template:/ { exit } { print }' "$handoff_template" > "$hf_tpl" || { rm -f "$hf_tpl"; err "could not split $handoff_template"; exit 1; }
        while :; do
            render_template "$hf_tpl" "$predecessor_handoff" \
                CURRENT_DIRECTION "$hf_direction" \
                HEAD_LINE "$(bash "$facts" head "$predecessor_doc" --repo "$repo")" \
                BANK_LINE "$(bash "$facts" bank "$predecessor_doc" --repo "$repo")" \
                WORKER_SESSION_LIST "$hf_legs" \
                OPEN_PRS "$hf_prs" \
                SHIFT_SUMMARY "$hf_summary" \
                QUEUE_LINE "$(bash "$facts" queue "$doc" --repo "$repo")" \
                LAST_GO "$hf_lastgo" \
                JUDGE_CALLS "$(judge_calls_now)" \
                PREDECESSOR_LETTER "$predecessor_letter" \
                LETTER "$successor_letter" \
                PREDECESSOR "$predecessor_base" \
                SUCCESSOR_DOC "$successor_doc_ref" \
                REPO "$repo" \
                BUCKET "$bucket" \
                KIT "$kit" \
                LIVE_STATE "Live state: seeded into \`$successor_doc_ref\`${LS_HISTORY_REF:+; the closed workers, prior GOs and shift notes left out of that seed are kept verbatim in \`$LS_HISTORY_REF\`}"
            [ "$hf_pass" -eq 1 ] && [ $(( $(wc -c < "$predecessor_handoff") + hf_wrapped_bytes + hf_inflight_bytes + hf_owed_bytes + hf_untracked_bytes + $(printf '\n%s\n' "$hf_branches" | wc -c) )) -gt "$hf_budget" ] || break
            hf_pass=2
            hf_summary="over the HANDOFF size budget — read the tail of $predecessor_doc ## Results"
            hf_lastgo="over the HANDOFF size budget — read \`last GO:\` in the Live state of \`$successor_doc_ref\`"
        done
        rm -f "$hf_tpl"
        [ -z "$hf_wrapped" ] || printf '%s\n' "$hf_wrapped" >> "$predecessor_handoff"
        [ -z "$hf_inflight" ] || printf '\n%s\n' "$hf_inflight" >> "$predecessor_handoff"
        [ -z "$hf_owed" ] || printf '\n%s\n' "$hf_owed" >> "$predecessor_handoff"
        [ -z "$hf_untracked" ] || printf '\n%s\n' "$hf_untracked" >> "$predecessor_handoff"
        [ -z "$hf_branches" ] || printf '\n%s\n' "$hf_branches" >> "$predecessor_handoff"
        [ -z "$orphan_gate_note" ] || printf '\n> %s\n' "$orphan_gate_note" >> "$predecessor_handoff"
        hf_total="$(wc -c < "$predecessor_handoff" | tr -d ' ')"
        if [ "$hf_total" -gt "$hf_budget" ]; then
            hf_note="HANDOFF over budget: $hf_total bytes (limit $hf_budget); wrapped-PR list $hf_wrapped_bytes bytes${hf_inflight:+, in-flight pointers $hf_inflight_bytes bytes}"
            printf '\n> %s\n' "$hf_note" >> "$predecessor_handoff"
            err "warning: $hf_note"
        fi
        report_handoff_placeholders "$predecessor_handoff"
        echo "handoff: $predecessor_handoff"
    else
        set +C
        if [ -f "$predecessor_handoff" ]; then
            report_handoff_placeholders "$predecessor_handoff"
            echo "handoff: $predecessor_handoff (exists — left unchanged)"
        else
            err "could not create HANDOFF at $predecessor_handoff — this is not a collision (the file does not exist); check permissions on $(dirname "$predecessor_handoff")"
            exit 1
        fi
    fi
    local dg_facts="$HERE/../chief-kit/handoff-facts.sh" dg_budget="${DIGEST_BUDGET_BYTES:-8000}" dg_tpl="$predecessor_digest.tpl.$$" dg_new="$predecessor_digest.new.$$" dg_pass=1
    local dg_workers dg_prs dg_lastgo dg_judges dg_queue dg_total dg_wrapped dg_owed dg_inflight dg_chain
    awk 'f { print } /^<!-- digest-template:/ { f = 1 }' "$handoff_template" > "$dg_tpl" || { rm -f "$dg_tpl"; err "could not split $handoff_template"; exit 1; }
    while :; do
        if [ "$dg_pass" -eq 1 ]; then
            dg_workers="$(bash "$dg_facts" workers "$predecessor_doc" --repo "$repo" --root "$root" | cap_lines 10 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_prs="$(bash "$dg_facts" prs "$predecessor_doc" --repo "$repo" | cap_lines 8 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_lastgo="$(bash "$dg_facts" lastgo "$predecessor_doc" --repo "$repo" | cap_lines 2 200 "the Live state of $successor_doc_ref")"
            dg_judges="$(judge_calls_now | cap_lines 4 160 "the HANDOFF $predecessor_handoff_ref")"
            dg_queue="$(bash "$dg_facts" queue "$doc" --repo "$repo" | cap_lines 2 200 "the Live state of $successor_doc_ref")"
            dg_wrapped="$(wrapped_open_prs_section "$predecessor_doc" | sed '/^## /d' | cap_lines 8 200 "the HANDOFF $predecessor_handoff_ref ## Wrapped with open PR")"
            dg_owed="$(owed_section "$predecessor_dir" | sed '/^## /d' | cap_lines 8 200 "the HANDOFF $predecessor_handoff_ref ## Owed")"
            dg_inflight="$(inflight_section "$predecessor_dir" | sed '/^## /d' | cap_lines 6 200 "the HANDOFF $predecessor_handoff_ref ## Start, plan and design in flight")"
            dg_chain="$(chain_order_line "$predecessor_dir" | cap_lines 2 4000 "the HANDOFF $predecessor_handoff_ref")"
        else
            dg_wrapped="over the digest budget — READ the HANDOFF $predecessor_handoff_ref ## Wrapped with open PR before your first dispatch"
            dg_owed="over the digest budget — READ the HANDOFF $predecessor_handoff_ref ## Owed before your first dispatch"
            dg_inflight="over the digest budget — read the HANDOFF $predecessor_handoff_ref ## Start, plan and design in flight"
            dg_chain="over the digest budget — read the HANDOFF $predecessor_handoff_ref"
            dg_workers="over the digest budget — read the HANDOFF $predecessor_handoff_ref"
            dg_prs="$dg_workers"; dg_judges="$dg_workers"
            dg_lastgo="over the digest budget — read \`last GO:\` in the Live state of $successor_doc_ref"
            dg_queue="over the digest budget — read \`queue:\` in the Live state of $successor_doc_ref"
        fi
        render_template "$dg_tpl" "$dg_new" \
            PREDECESSOR_LETTER "$predecessor_letter" \
            LETTER "$successor_letter" \
            PREDECESSOR "$predecessor_base" \
            SUCCESSOR_DOC "$successor_doc_ref" \
            HANDOFF_REF "$predecessor_handoff_ref" \
            HEAD_LINE "$(bash "$dg_facts" head "$predecessor_doc" --repo "$repo" | head -n 1 | cut -c1-200)" \
            BANK_LINE "$(bash "$dg_facts" bank "$predecessor_doc" --repo "$repo" | head -n 1 | cut -c1-200)" \
            WORKER_SESSION_LIST "$dg_workers" \
            OPEN_PRS "$dg_prs" \
            QUEUE_LINE "$dg_queue" \
            LAST_GO "$dg_lastgo" \
            JUDGE_CALLS "$dg_judges" \
            CHAIN_ORDER "${dg_chain:-none}" \
            WRAPPED_PRS "${dg_wrapped:-none}" \
            OWED "${dg_owed:-none}" \
            INFLIGHT "${dg_inflight:-none}" \
            ORPHAN_NOTE "${orphan_gate_note:-none}"
        [ "$dg_pass" -eq 1 ] && [ "$(wc -c < "$dg_new" | tr -d ' ')" -gt "$dg_budget" ] || break
        dg_pass=2
    done
    rm -f "$dg_tpl"
    dg_total="$(wc -c < "$dg_new" | tr -d ' ')"
    [ "$dg_total" -le "$dg_budget" ] || err "warning: digest over budget after the pointer pass: $dg_total bytes (limit $dg_budget); the fixed fields and paths alone exceed it"
    [ ! -d "$predecessor_digest" ] || { rm -f "$dg_new"; err "the digest destination $predecessor_digest is a directory"; exit 1; }
    if ln "$dg_new" "$predecessor_digest" 2>/dev/null; then
        rm -f "$dg_new"
        echo "digest: $predecessor_digest"
    else
        rm -f "$dg_new"
        [ -f "$predecessor_digest" ] || { err "could not create the digest at $predecessor_digest — this is not a collision (the file does not exist); check permissions on $predecessor_dir"; exit 1; }
        echo "digest: $predecessor_digest (exists — left unchanged)"
    fi
    launch_line=$(launch_cmd "$session" "$doc") || exit $?
    if [ -f "$staged_manifest" ]; then
        with_lock "$predecessor_manifest.next.lock" move_manifest_rows "$predecessor_manifest" "$staged_manifest" "$successor_manifest" "$carried_docs" || exit 1
    fi
    NEXT_STUB_DOC=""; NEXT_STUB_STAGED=""
    local load_window=1000000 load_mode="$CHIEF_CONTEXT_RESOLVED_MODE" load_record load_size=""
    load_record="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/launch-logs/$predecessor_stem.log"
    if [ -f "$load_record" ] && [ -r "$load_record" ]; then
        load_mode="$(sed -n 's/^headed-arm: .* context=\([a-z0-9]*\) .*/\1/p' "$load_record" | tail -n 1)" || load_mode=""
        load_size="$(sed -n 's/^headed-arm: .* autocompact=\([a-z0-9]*\) .*/\1/p' "$load_record" | tail -n 1)" || load_size=""
    fi
    if [ "${load_mode:-$CHIEF_CONTEXT_RESOLVED_MODE}" != 1m ]; then
        load_window=400000
        [ "$load_size" != 200000 ] || load_window=200000
    fi
    bash "$HERE/../chief-load-row.sh" --bucket "$state_dir" --shift "$predecessor_stem" --next-shift "$session" \
        --workers-end "$(printf '%s' "$LIVE_WORKER_ROWS" | grep -c .)" \
        --rulings "$(verbatim_rulings "$predecessor_doc" | grep -c .)" \
        --spans-unknown "$(grep -o ':NONCE-UNKNOWN:' "$doc" | grep -c .)" \
        --reason "$REASON" --fill-percent "$fill_percent" --window "$load_window" \
        || err "warning: could not append the shift's load row to the load record in $state_dir"
    retire_manifest_rows "$predecessor_manifest" "$dead_rows"
    retire_manifest_rows "${predecessor_manifest%.json}.moved.json" "$dead_rows"
    retire_manifest_rows "$successor_manifest" "$dead_rows"
    console_metadata "$inbox"
    echo "launch: $launch_line"
    if mkdir -p "$(dirname "$pred_inbox")" 2>/dev/null && printf '%s\n' "$session" > "$pred_inbox.handover" 2>/dev/null; then
        echo "handover-mode: $pred_inbox.handover"
        if [ "$RELAY_ON_LIVE" -eq 1 ]; then
            if printf '%s\n%s\n' "$session" "$doc" > "$pred_inbox.relay-on-live.tmp" 2>/dev/null \
                && mv -f "$pred_inbox.relay-on-live.tmp" "$pred_inbox.relay-on-live" 2>/dev/null; then
                echo "relay-on-live: $pred_inbox.relay-on-live"
            else
                rm -f "$pred_inbox.relay-on-live"
            fi
        fi
    fi
}

update_release_token_in_doc() {
    local target="$1" tok="$2" tmp="$1.tok.tmp" orig_mode="" arc=0
    # swallow-ok: GNU stat -c falls back to BSD stat -f, then safe 600 if stat is unavailable
    orig_mode="$(stat -c %a "$target" 2>/dev/null || stat -f %Lp "$target" 2>/dev/null || echo 600)"
    ( umask 077 && TOK_VAL="$tok" awk '
        BEGIN { state = 0; replaced = 0 }
        state == 0 && !replaced && /^release_token:[[:space:]]/ {
            print "release_token: " ENVIRON["TOK_VAL"]
            replaced = 1
            next
        }
        state == 0 && !replaced && /[Rr]elease token( is)?:/ { state = 1; print; next }
        state == 1 && /^[[:space:]]*$/ { print; next }
        state == 1 && /^[[:space:]]*```/ { state = 2; print; next }
        state == 1 { state = 0 }
        state == 2 && /^[[:space:]]*```/ { state = 0; print; next }
        state == 2 {
            match($0, /^[[:space:]]*/)
            print substr($0, 1, RLENGTH) ENVIRON["TOK_VAL"]
            state = 3
            replaced = 1
            next
        }
        state == 3 && /^[[:space:]]*```[[:space:]]*$/ { state = 0; print; next }
        state == 3 { exit 2 }
        { print }
        END { if (!replaced || state != 0) exit 2 }
    ' "$target" > "$tmp" ) || arc=$?
    if [ "$arc" -ne 0 ]; then
        rm -f "$tmp"
        return "$arc"
    fi
    atomic_write "$target" < "$tmp" || { arc=$?; rm -f "$tmp"; return "$arc"; }
    rm -f "$tmp"
    chmod "$orig_mode" "$target" 2>/dev/null || true
}

copy_direction_companions() {
    local src_dir="$1" dst_dir="$2" dir_block="$3"
    local pointer comp_rel comp_tmp created=""
    pointer="$(grep -m 1 '^Full original text' <<< "$dir_block")" || return 0
    while IFS= read -r comp_rel; do
        [ -n "$comp_rel" ] || continue
        if [ -f "$src_dir/$comp_rel" ] && { [ -e "$dst_dir/$comp_rel" ] || [ -L "$dst_dir/$comp_rel" ]; }; then
            if [ ! -f "$dst_dir/$comp_rel" ] || [ -L "$dst_dir/$comp_rel" ] || ! cmp -s "$src_dir/$comp_rel" "$dst_dir/$comp_rel"; then
                err "refusing cross-bucket recover: direction companion $dst_dir/$comp_rel already exists with different text than $src_dir/$comp_rel"
                return 1
            fi
        fi
    done < <(printf '%s\n' "$pointer" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md' | sort -u || true)
    while IFS= read -r comp_rel; do
        [ -n "$comp_rel" ] || continue
        if [ -f "$src_dir/$comp_rel" ]; then
            mkdir -p "$(dirname "$dst_dir/$comp_rel")"
            comp_tmp="$dst_dir/$comp_rel.tmp.$$"
            if ! cp "$src_dir/$comp_rel" "$comp_tmp"; then
                rm -f "$comp_tmp"
                if [ -n "$created" ]; then
                    local cf
                    while IFS= read -r cf; do [ -z "$cf" ] || rm -f "$cf"; done <<< "$created"
                fi
                err "could not copy direction companion $src_dir/$comp_rel"
                return 1
            fi
            if [ ! -d "$dst_dir/$comp_rel" ] && [ ! -L "$dst_dir/$comp_rel" ] && ln "$comp_tmp" "$dst_dir/$comp_rel" 2>/dev/null && [ -f "$dst_dir/$comp_rel" ] && [ ! -L "$dst_dir/$comp_rel" ]; then
                rm -f "$comp_tmp"
                created="${created}${created:+$'\n'}${dst_dir}/${comp_rel}"
            else
                rm -f "$comp_tmp" "$dst_dir/$comp_rel/${comp_tmp##*/}" 2>/dev/null || true
                if [ ! -f "$dst_dir/$comp_rel" ] || [ -L "$dst_dir/$comp_rel" ] || ! cmp -s "$src_dir/$comp_rel" "$dst_dir/$comp_rel"; then
                    if [ -n "$created" ]; then
                        local cf
                        while IFS= read -r cf; do [ -z "$cf" ] || rm -f "$cf"; done <<< "$created"
                    fi
                    err "refusing cross-bucket recover: direction companion $dst_dir/$comp_rel already exists with different text than $src_dir/$comp_rel"
                    return 1
                fi
            fi
        fi
    done < <(printf '%s\n' "$pointer" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md' | sort -u || true)
}

recover_pred_lock_ok() {
    local target="$1" lock_rc=0 lock_out=""
    lock_out="$(HANDOVER_DIR="$root" bash "$repo/scripts/handover/queue-lock.sh" status "$target" 2>&1)" || lock_rc=$?
    if [ "$lock_rc" -eq 0 ]; then
        return 0
    fi
    if [ "$lock_rc" -eq 12 ] && grep -q '^status: STALE-DEAD ' <<< "$lock_out"; then
        return 0
    fi
    printf '%s\n' "$lock_out" >&2
    err "refusing to recover $target — its queue lock is still held or not provably dead"
    return 1
}

recovered_marker_note() {
    local doc="$1" fallback="$2" line=""
    if [ -f "${doc}.recovered" ] && [ ! -L "${doc}.recovered" ] && [ -r "${doc}.recovered" ]; then
        IFS= read -r line < "${doc}.recovered" || [ -n "$line" ] || line=""
    fi
    printf '%s\n' "${line:-$fallback}"
}

cmd_start() {
    local start_doc="${DOC_ARG:-${CHIEF_DOC:-}}"
    [ -n "$start_doc" ] || { err "start requires a handover page path (pass <path> or --doc <path>)"; usage >&2; exit 1; }
    [ -f "$start_doc" ] && [ -r "$start_doc" ] || { err "handover page does not exist or is not readable: $start_doc"; exit 1; }
    local doc_dir doc_base doc_abs session
    doc_dir="$(cd "$(dirname "$start_doc")" && pwd -P)"
    doc_base="$(basename "$start_doc")"
    doc_abs="$doc_dir/$doc_base"
    session="${doc_base%.md}"
    case "$session" in
        ''|-*|*[!A-Za-z0-9._-]*)
            err "invalid handover page name '$doc_base' for session id"
            exit 1 ;;
    esac
    if [ -e "${doc_abs}.recovered" ]; then
        err "refusing to start $doc_abs — already recovered ($(recovered_marker_note "$doc_abs" recorded))"
        exit 1
    fi

    local start_pred=""
    start_pred="$(sed -n '1s/^# .*successor to \([^[:space:]]*\)\.md\([[:space:]].*\)\{0,1\}$/\1/p' "$doc_abs")"
    [ -z "$start_pred" ] || CHIEF_BUS_PREDECESSOR="$start_pred"

    local bus_opt=0 bus_cli bus_st
    console_bus_opted_in || bus_opt=$?
    if [ "$bus_opt" -eq 0 ]; then
        bus_cli="${CHIEF_BUS_CLI:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}"
        # swallow-ok: bus status is checked only on exit 0; stderr noise on an uninitialized bus is ignored
        if [ -x "$bus_cli" ] && bus_st="$("$bus_cli" status "$session" 2>/dev/null)" && [ "$bus_st" != "unbound" ]; then
            err "refusing to start $doc_abs — bus session '$session' was already bound ($bus_st); run 'chief.sh recover \"$doc_abs\"' to create the next handover page"
            exit 1
        fi
    fi

    local launch_line
    launch_line=$(launch_cmd "$session" "$doc_abs") || exit $?

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would-doc: $doc_abs"
        echo "would-session: $session"
        echo "would-handover-dir: $doc_dir"
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        echo "would-launch: $launch_line"
        return 0
    fi

    local lock_out release_token
    if ! lock_out="$(HANDOVER_DIR="$root" QUEUE_LOCK_ON_BEHALF=1 bash "$repo/scripts/handover/queue-lock.sh" acquire "$doc_abs" 2>&1)"; then
        printf '%s\n' "$lock_out" >&2
        err "refusing second chief on $doc_abs — queue lock is already held"
        exit 1
    fi
    release_token="$(printf '%s\n' "$lock_out" | sed -n 's/^release-token: //p')"
    release_token="${release_token#\`}"
    release_token="${release_token%\`}"
    if [ -z "$release_token" ]; then
        err "queue-lock acquire for $doc_abs reported success but printed no release-token line"
        exit 1
    fi
    RECOVER_LOCK_DOC="$doc_abs"
    RECOVER_LOCK_TOKEN="$release_token"
    if [ -e "${doc_abs}.recovered" ]; then
        err "refusing to start $doc_abs — already recovered ($(recovered_marker_note "$doc_abs" recorded))"
        exit 1
    fi
    if ! update_release_token_in_doc "$doc_abs" "$release_token"; then
        err "could not record release token in $doc_abs"
        exit 1
    fi
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"
    console_metadata "$inbox"
    RECOVER_LOCK_DOC=""; RECOVER_LOCK_TOKEN=""

    echo "doc: $doc_abs"
    echo "session: $session"
    echo "handover-dir: $doc_dir"
    if [ -n "$project_dir" ]; then
        echo "project: $project_dir"
    fi
    printf '%s\n' "$lock_out"
    echo "launch: $launch_line"
}

cmd_recover() {
    [ -f "$console_template" ] || { err "missing template $console_template"; exit 2; }
    local pred_doc
    pred_doc="$(resolve_predecessor)" || { err "no predecessor handover page found under $state_dir for '$name' — pass <path> or --doc <path>"; exit 1; }
    [ -f "$pred_doc" ] && [ -r "$pred_doc" ] || { err "predecessor handover page does not exist or is not readable: $pred_doc"; exit 1; }

    local pred_dir pred_base pred_abs pred_stem pred_recovered target_dir rec_prefix rec_date rec_name start_letter
    pred_dir="$(cd "$(dirname "$pred_doc")" && pwd -P)"
    pred_base="$(basename "$pred_doc")"
    pred_abs="$pred_dir/$pred_base"
    pred_stem="${pred_base%.md}"
    pred_recovered="${pred_abs}.recovered"
    if [ "$PROJECT_GIVEN" -ne 1 ] && [ -z "$project_dir" ]; then
        inherit_project_from_doc "$pred_abs"
    fi

    if [ -e "$pred_recovered" ]; then
        err "refusing to recover $pred_abs — already recovered ($(recovered_marker_note "$pred_abs" recorded))"
        exit 1
    fi
    recover_pred_lock_ok "$pred_abs" || exit 1

    local rec_bus_cli="${CHIEF_BUS_CLI:-$HERE/../../../marketplace/plugins/himmel-bus/bin/bus}" rec_bus_st=""
    if [ -x "$rec_bus_cli" ] && { [ -n "${CHIEF_BUS_CLI:-}" ] || [ -f "${XDG_STATE_HOME:-$HOME/.local/state}/himmel/bus/peers/${pred_stem}.json" ]; }; then
        # swallow-ok: bus status is checked only on exit 0; stderr noise on an uninitialized bus is ignored
        if rec_bus_st="$("$rec_bus_cli" status "$pred_stem" 2>/dev/null)" && [ "$rec_bus_st" = "live" ]; then
            err "refusing to recover $pred_abs — bus session '$pred_stem' is still live; wait for it to exit or use 'chief.sh next'"
            exit 1
        fi
    fi

    if [ "$BUCKET_GIVEN" -eq 1 ] || [ "$PROJECT_GIVEN" -eq 1 ]; then
        target_dir="$state_dir"
    else
        target_dir="$pred_dir"
    fi
    rec_prefix="$prefix"
    rec_date="$successor_date"
    rec_name="$name"
    start_letter="A"
    if [[ "$pred_stem" =~ ^([A-Z0-9]+)-nextleg-([0-9]{4}-[0-9]{2}-[0-9]{2})([A-Z]{1,2})-(.+)$ ]]; then
        [ -n "$PREFIX" ] || rec_prefix="${BASH_REMATCH[1]}"
        [ "$DATE_GIVEN" -eq 1 ] || rec_date="${BASH_REMATCH[2]}"
        if [ "$NAME_GIVEN" -ne 1 ]; then
            rec_name="$(slugify "${BASH_REMATCH[4]}")"
            case "$rec_name" in
                chief|*-chief) ;;
                *) rec_name="$name" ;;
            esac
        fi
        if [ "$DATE_GIVEN" -ne 1 ]; then
            start_letter="$(next_letter "${BASH_REMATCH[3]}")" || { err "predecessor '$pred_base' is already at letter ZZ — no successor letter available (past ZZ)"; exit 1; }
        fi
    fi

    CHIEF_BUS_PREDECESSOR="$pred_stem"

    local pred_live pred_dir_block pred_board pred_tracker carried_extra field fline
    local rec_workers rec_lockless rec_queue rec_go rec_acked rec_pools
    pred_live="$(awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { exit }
        f { print }
    ' "$pred_abs")"
    pred_dir_block="$(direction_block "$pred_abs" | sed '/./,$!d')"
    [ -n "$pred_dir_block" ] || pred_dir_block="Carried from $pred_base."
    if [ "$target_dir" != "$pred_dir" ]; then
        local comp_pointer="" comp_check
        comp_pointer="$(grep -m 1 '^Full original text' <<< "$pred_dir_block")" || comp_pointer=""
        while IFS= read -r comp_check; do
            [ -n "$comp_check" ] || continue
            if [ -f "$pred_dir/$comp_check" ] && { [ -e "$target_dir/$comp_check" ] || [ -L "$target_dir/$comp_check" ]; }; then
                if [ ! -f "$target_dir/$comp_check" ] || [ -L "$target_dir/$comp_check" ] || ! cmp -s "$pred_dir/$comp_check" "$target_dir/$comp_check"; then
                    err "refusing cross-bucket recover: direction companion $target_dir/$comp_check already exists with different text than $pred_dir/$comp_check"
                    exit 1
                fi
            fi
        done < <(printf '%s\n' "$comp_pointer" | grep -o 'specs/decisions/chief-direction-[A-Za-z0-9._-]*\.md' | sort -u || true)
    fi
    pred_board="$(printf '%s\n' "$pred_live" | sed -n 's/^board:[[:space:]]*//p' | head -n 1)"
    [ -n "$pred_board" ] || pred_board="none"
    pred_tracker="$(printf '%s\n' "$pred_live" | sed -n 's/^tracker:[[:space:]]*//p' | head -n 1)"
    [ -n "$pred_tracker" ] || pred_tracker="none"
    carried_extra=""
    for field in epics decisions priority versions tracker-plan release rm focus-version focus-plan; do
        fline="$(grep -m 1 "^$field:" <<< "$pred_live")" || fline=""
        case "$field" in
            epics|decisions) [ -n "$fline" ] || fline="$field: none" ;;
        esac
        [ -z "$fline" ] || carried_extra="${carried_extra}${carried_extra:+$'\n'}${fline}"
    done
    rec_workers="$(seeded_live_field "$pred_live" workers)"
    rec_lockless="$(printf '%s\n' "$pred_live" | sed -n '/^lockless:/p')"
    rec_queue="$(seeded_live_field "$pred_live" queue)"
    rec_go="$(seeded_live_field "$pred_live" "last GO")"
    rec_acked="$(seeded_live_field "$pred_live" acked)"
    rec_pools="$(printf '%s\n' "$pred_live" | sed -n '/^pool-disposition:/p')"

    if [ "$DRY_RUN" -eq 1 ]; then
        local letter="$start_letter" doc session launch_line
        while [ -e "$target_dir/${rec_prefix}-nextleg-${rec_date}${letter}-${rec_name}.md" ]; do
            letter="$(next_letter "$letter")" || { err "all letters A-Z, AA-ZZ (past ZZ) are taken in $target_dir"; exit 1; }
        done
        doc="$target_dir/${rec_prefix}-nextleg-${rec_date}${letter}-${rec_name}.md"
        session="${rec_prefix}-nextleg-${rec_date}${letter}-${rec_name}"
        launch_line=$(launch_cmd "$session" "$doc") || exit $?
        echo "would-doc: $doc"
        echo "would-session: $session"
        echo "would-handover-dir: $target_dir"
        echo "would-carried-from: $pred_abs"
        if [ -n "$project_dir" ]; then
            echo "would-project: $project_dir"
        fi
        echo "would-launch: $launch_line"
        return 0
    fi

    local create_error
    set -C
    if ! create_error="$( { : > "$pred_recovered"; } 2>&1 )"; then
        set +C
        if [ -f "$pred_recovered" ] || [ -L "$pred_recovered" ]; then
            err "refusing to recover $pred_abs — already recovered ($(recovered_marker_note "$pred_abs" "in progress"))"
        else
            err "could not record recovery marker $pred_recovered: $create_error"
        fi
        exit 1
    fi
    set +C
    RECOVER_MARKER="$pred_recovered"
    recover_pred_lock_ok "$pred_abs" || exit 1

    mkdir -p "$target_dir"
    local letter="$start_letter" doc claimed=0
    set -C
    while :; do
        doc="$target_dir/${rec_prefix}-nextleg-${rec_date}${letter}-${rec_name}.md"
        if create_error="$( { : > "$doc"; } 2>&1 )"; then
            claimed=1
            break
        fi
        if [ ! -f "$doc" ] && [ ! -L "$doc" ]; then
            set +C
            err "could not create handover page $doc: $create_error"
            exit 1
        fi
        letter="$(next_letter "$letter")" || break
    done
    set +C
    [ "$claimed" -eq 1 ] || { err "all letters A-Z, AA-ZZ (past ZZ) are taken in $target_dir"; exit 1; }
    NEXT_STUB_DOC="$doc"

    local session="${rec_prefix}-nextleg-${rec_date}${letter}-${rec_name}"
    local inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${session}.md"
    local launch_line
    launch_line=$(launch_cmd "$session" "$doc") || exit $?

    local lock_out release_token
    if ! lock_out="$(HANDOVER_DIR="$root" QUEUE_LOCK_ON_BEHALF=1 bash "$repo/scripts/handover/queue-lock.sh" acquire "$doc" 2>&1)"; then
        printf '%s\n' "$lock_out" >&2
        err "queue-lock acquire failed for $doc — refusing to recover without the lock"
        exit 1
    fi
    release_token="$(printf '%s\n' "$lock_out" | sed -n 's/^release-token: //p')"
    release_token="${release_token#\`}"
    release_token="${release_token%\`}"
    if [ -z "$release_token" ]; then
        err "queue-lock acquire for $doc reported success but printed no release-token line"
        exit 1
    fi
    RECOVER_LOCK_DOC="$doc"
    RECOVER_LOCK_TOKEN="$release_token"

    render_template "$console_template" "$doc" \
        FLEET_MANIFEST "${doc%.md}.fleet.json" \
        FLEET_MANIFEST_NOTE "none" \
        AZ_FLAGS "" \
        LETTER "$letter" \
        PREDECESSOR "$pred_base" \
        PREDECESSOR_HANDOFF "none" \
        SESSION_NAME "$session" \
        INBOX "$inbox" \
        HANDOVER_ROOT "$root" \
        STATE_DIR "$target_dir" \
        REPO "$repo" \
        PREFIX "$rec_prefix" \
        BUCKET "$bucket" \
        KIT "$kit" \
        FILL_PERCENT "$fill_percent" \
        RELEASE_TOKEN "$release_token" \
        BOARD_URL "$pred_board" \
        TRACKER_URL "$pred_tracker" \
        CARRIED_LIVE_STATE "$carried_extra" \
        CARRIED_DIRECTION "$pred_dir_block" \
        MODEL "$model" \
        PROJECT "$project_doc_value"

    SL_workers="$rec_workers" SL_lockless="$rec_lockless" SL_queue="$rec_queue" SL_pools="$rec_pools" \
    SL_last_GO="$rec_go" SL_acked="$rec_acked" awk '
        $0 == "## Live state" { f = 1; print; next }
        f && /^## / { f = 0 }
        f && /^(workers|queue|last GO|acked): </ {
            name = substr($0, 1, index($0, ":") - 1); v = ENVIRON["SL_" (name == "last GO" ? "last_GO" : name)]
            if (v != "") print name ": " v; else print
            if (name == "workers" && ENVIRON["SL_lockless"] != "") print ENVIRON["SL_lockless"]
            if (name == "workers" && ENVIRON["SL_pools"] != "") print ENVIRON["SL_pools"]
            next
        }
        { print }' "$doc" > "$doc.seed" || { rm -f "$doc.seed"; err "could not seed the Live state into $doc"; exit 1; }
    mv "$doc.seed" "$doc"

    local pred_manifest="${pred_abs%.md}.fleet.json" next_manifest="${doc%.md}.fleet.json"
    if [ -f "$pred_manifest" ] && [ -r "$pred_manifest" ]; then
        if [ -e "$next_manifest" ] || [ -L "$next_manifest" ]; then
            err "refusing to overwrite existing fleet manifest $next_manifest"
            exit 1
        fi
        local next_manifest_tmp="${next_manifest}.tmp.$$"
        cp "$pred_manifest" "$next_manifest_tmp" || { rm -f "$next_manifest_tmp"; err "could not copy fleet manifest $pred_manifest to $next_manifest"; exit 1; }
        if ! ln "$next_manifest_tmp" "$next_manifest" 2>/dev/null || [ ! -f "$next_manifest" ] || [ -L "$next_manifest" ]; then
            rm -f "$next_manifest_tmp" "$next_manifest/${next_manifest_tmp##*/}" 2>/dev/null || true
            err "refusing to overwrite existing fleet manifest $next_manifest"
            exit 1
        fi
        rm -f "$next_manifest_tmp"
        NEXT_STUB_MANIFEST="$next_manifest"
    fi

    if [ "$target_dir" != "$pred_dir" ]; then
        with_lock "$target_dir/.direction-companions.lock" copy_direction_companions "$pred_dir" "$target_dir" "$pred_dir_block" || exit 1
    fi

    printf '%s\n' "$doc" > "$pred_recovered"
    console_metadata "$inbox"
    NEXT_STUB_DOC=""; NEXT_STUB_MANIFEST=""; RECOVER_LOCK_DOC=""; RECOVER_LOCK_TOKEN=""; RECOVER_MARKER=""
    echo "doc: $doc"
    echo "session: $session"
    echo "handover-dir: $target_dir"
    echo "carried-from: $pred_abs"
    if [ -n "$project_dir" ]; then
        echo "project: $project_dir"
    fi
    printf '%s\n' "$lock_out"
    echo "launch: $launch_line"

    local pred_inbox="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/${pred_stem}.md"
    if mkdir -p "$(dirname "$pred_inbox")" 2>/dev/null && printf '%s\n' "$session" > "$pred_inbox.handover" 2>/dev/null; then
        echo "handover-mode: $pred_inbox.handover"
    fi
}

case "$CMD" in
    new) cmd_new ;;
    start) cmd_start ;;
    recover) cmd_recover ;;
    next) cmd_next ;;
esac

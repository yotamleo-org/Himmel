#!/usr/bin/env bash
# queue-lock.sh -- structural one-writer-per-queue lock for armed/overnight
# sessions.
#
# WHY: on 2026-07-10 two armed sessions (fleet-parallel-27 + vm-inflight-s28,
# plus a 3rd sibling) double-fired on the SAME queue and coordinated by
# PROSE (prove-before-start, a coordination markdown file, per-incident
# division locks written mid-flight) -- which failed three ways in one
# night (duplicate dispatch, duplicate shipping, coordination-by-append
# races). Per the enforcement-strength convention: a rule
# that drifts >=2 times escalates to STRUCTURAL. This is that escalation
# for the queue-level collision -- see the design doc for the full
# mechanism and the phase-2/3 rollout this seeds.
#
# USAGE (invoke as a script, one verb per call):
#   bash queue-lock.sh acquire   <handover-path> [session-id]
#   bash queue-lock.sh heartbeat <handover-path> <session-token>
#   bash queue-lock.sh release   <handover-path> <session-token>
#   bash queue-lock.sh status    <handover-path>
#   bash queue-lock.sh status --sweep [<handover-dir>]
#   bash queue-lock.sh adopt     <handover-path> <session-token>
#   bash queue-lock.sh self-heartbeat        (hook verb; hook JSON on stdin)
#
# TOKEN CONTRACT: `acquire` records a session token in
# owner.json (the given session-id, or a generated "<hostname>-pid<pid>")
# and PRINTS it as the last stdout line: "release-token: `<token>`" (the
# token itself backticked -- a bare, unquoted token copy-pasted
# into a handover doc followed by sentence punctuation reads as part of the
# "secret" to gitleaks' generic-api-key rule; the backticks delimit the
# capture so the copy-paste shape is safe by construction). The
# caller must capture that line and pass the token to `heartbeat` and
# `release` -- both REFUSE (rc=2, holder info printed) without it or with
# a token that does not match the current holder. The token is mandatory
# because separate script invocations cannot re-derive a stable
# per-session id (a fresh pid would silently "prove" nothing), and a
# token-less release could rm another session's LIVE lock -- the exact
# incident class this script exists to prevent. `acquire` ALSO persists the
# token to a per-user file (see PER-SESSION TOKEN PERSISTENCE
# below), which a token-less heartbeat/release reads back and names on
# stderr -- the token contract is unchanged, that file just stops a
# mid-session autocompact from being the only thing standing between a worker
# and a clean wrap. Emergency override when the token is lost from BOTH:
# QUEUE_LOCK_FORCE_RELEASE=1 releases regardless, loudly, and logs the
# forced release to the queue-level .locks/queue/takeovers.log.
#
# LOCK LOCATION: a DIRECTORY (mkdir is atomic -- no TOCTOU race between
# "check" and "create", no reliance on O_EXCL)
# at:
#   <handover-root>/.locks/queue/<queue-slug>.lock/
# containing owner.json (current holder), `owner` (the mkdir-CAS arbiter),
# `root` (the handover root this lock lives under) and,
# after any takeover, takeovers.log (append-only trail -- the "loud trail"
# the design principles require instead of failing closed).
# <handover-root> is resolved via scripts/lib/handover-path.sh's
# handover_root_ensure, so this follows the same single-root convention
# every other scripts/handover/*.sh script uses (Mode A inline vs Mode B
# external HANDOVER_DIR) -- see scripts/handover/CLAUDE.md. Because that
# resolution is CWD-dependent, release/heartbeat additionally search the
# other roots this machine knows about -- see the CROSS-ROOT LOCK
# RESOLUTION block below.
#
# QUEUE SLUG: the handover path relativized against the handover root (or
# used as-is if it doesn't fall under the root), with path separators
# folded to "__" and every other non [A-Za-z0-9_-] character replaced by
# "-". Sibling sessions of one epic (different next-session-N.md files)
# get DIFFERENT slugs on purpose -- this lock catches the SAME-queue
# double-fire, not all epic parallelism.
#
# ONE DOC, ONE KEY: the root and slug are properties of the DOC,
# not of how the caller spelled it or what HANDOVER_DIR / the cwd said. The
# doc argument is canonicalized (a bare or relative name is found under the
# known roots, an ambiguous one is refused) and keyed under the DEEPEST known
# handover root that contains it, so `<root>/x/y.md`, `y.md` and an ancestor
# HANDOVER_DIR all name one lock. `status` and `status --sweep` look under
# every known root (and each root's parent, one level), so a lock recorded
# under a legacy key is still reported held, never FREE; `acquire` refuses
# over a FRESH one. A wrong-keyed lock is never moved or deleted by this
# script -- its owner releases it by token as before. See the ONE DOC, ONE KEY
# block below for the derivation.
#
# SELF-HEARTBEAT + LIVENESS PROBE: a long worker acquires at step 0
# and releases at wrap and never heartbeats in between, so after one TTL its
# lock was silently STALE and takeable under a LIVE holder. Two closures, both
# driven by the harness rather than by the worker remembering anything:
#   - `self-heartbeat` runs as a PostToolUse hook (wired by
#     scripts/observability/wire-session-telemetry-hooks.mjs). It finds the
#     locks THIS session acquired (the .doc sidecars in this session's own
#     scope.<digest>/ directory under the token dir -- the hook reads only
#     that directory, so other sessions' sidecars cost it nothing, and it
#     drops a registration whose lock dir is gone), refreshes any whose heartbeat
#     is older than QUEUE_LOCK_SELF_HEARTBEAT_SECONDS (default 300), and
#     records the hook payload's transcript_path in <lock>/liveness. It is
#     silent and always exits 0 -- a hook must never block a tool call.
#   - staleness is a liveness probe: a heartbeat past the TTL whose holder's
#     transcript, on THIS host, was written within the last TTL seconds is a
#     LIVE holder, not a stale one (status reports FRESH, acquire refuses).
#     QUEUE_LOCK_TAKEOVER=1 still forces.
#
# ARMS REGISTRY LIFECYCLE: arm-resume.sh records a
# PENDING record in <handover-root>/.locks/arms.jsonl every time it arms a
# relaunch, and refuses (rc=8) to re-arm a handover that already has a
# PENDING record on another host. Nothing previously retired a record when
# its arm fired, so that refusal was permanent -- ARM_DUP_OK=1 was needed on
# every re-arm forever, even long after the original arm had fired and its
# session finished. A successful `acquire` -- the session actually starting
# on this handover's queue -- is proof this host's PENDING arm(s) for it
# have fired, so `acquire` CONSUMES them (drops the record(s); see
# _ql_arms_registry_retire_fired -- retention: fired records are
# inert, so the registry stays O(active arms) instead of growing forever).
# This closes the gap on the reading side; arm-resume.sh separately prunes
# its OWN host's stale records at re-schedule time (see its
# own comment) so a superseded arm that never fires doesn't linger either.
# Registry rewrites here and in arm-resume.sh are serialized by a
# short-lived OWNER-TOKENED mkdir-CAS mutex at <registry>.lock (rounds 2/3)
# -- the read-filter-rewrite pair is a lost-update race between concurrent
# writers that the original append-only `>>` never had, and the owner token
# stops a holder that outlived the mutex expiry from clobbering its
# reclaimer.
#
# EXIT CODES:
#   acquire:   0  lock acquired (fresh dir, stale takeover, or forced
#                 takeover -- stderr says which); the last stdout line is
#                 "release-token: `<token>`"
#              1  usage error, OR a genuine environment failure (handover
#                 root unresolvable, mkdir failed for a reason other than
#                 "already held", owner.json could not be written -- the
#                 lock dir is removed again, nothing is acquired)
#   heartbeat: 0  heartbeat refreshed
#              1  usage error / environment failure (incl. a failed
#                 owner.json rewrite)
#              2  session token missing, no lock held for this queue, OR
#                 held by a DIFFERENT session than the token -- refused
#   release:   0  released
#              1  usage error (incl. a lone session token in the
#                 handover-path slot: `release <token>`) / environment
#                 failure / rm failed to clear an existing lock dir
#              2  session token missing, mismatched or unverifiable holder,
#                 changed ownership, or a held takeover/release claim --
#                 refused. QUEUE_LOCK_FORCE_RELEASE=1 bypasses token checks,
#                 not a held claim.
#              3  no lock for this queue in ANY known handover root --
#                 nothing was released (this was a silent
#                 rc=0 before, which callers read as "released cleanly").
#                 QUEUE_LOCK_FORCE_RELEASE=1 keeps its old rc=0 here: it
#                 is a cleaner, and its callers loop over locks that may
#                 already be gone.
#   status:    0  free
#              1  usage error / environment failure (incl. more
#                 than one operand -- an unquoted path with a space -- and
#                 a session token in the handover-path slot: nothing on
#                 stdout, never `free`)
#              11 held, FRESH (owner.json printed to stdout; a CORRUPT
#                 lock dir -- owner.json missing/unreadable -- also
#                 reports 11, fail-closed, and SAYS it is corrupt)
#   adopt:     0  registered: this session's self-heartbeat now keeps the
#                 lock fresh (token, sidecar and liveness marker written)
#              1  usage error / environment failure (incl. the token dir or
#                 the registration could not be written: nothing registered,
#                 and no "adopted" line is printed)
#              2  nothing registered: the token is not the holder's, no
#                 session scope exists, or the lock changed hands while
#                 adopt ran
#   self-heartbeat: ALWAYS 0, and silent on stdout and stderr --
#              it is a hook, so every failure (no scope, no registered lock,
#              a refused heartbeat, garbage stdin) degrades to a no-op
#   status --sweep: a SEPARATE code path/exit table, one line
#              per held lock under <root>/.locks/queue/*.lock -- see the
#              queue_lock_status_sweep header comment for the line shape.
#              0  no held locks at all ("sweep: no held locks"), or locks
#                 present but none flagged
#              20 at least one lock is flagged IDLE-HELD?, CORRUPT, or
#                 UNKNOWN (owner.json parsed but its heartbeat did not) -- a
#                 tick script can check this rc alone and not miss a flag
#                 even if it never scans stdout
#              1  usage error (more than one operand); distinct
#                 from 0 / 20, nothing on stdout
#
# CONVENTIONS: bash 3.2-safe (no associative arrays, no ${var,,}, no
# mapfile). `set -uo pipefail`, not -e -- callers care about specific exit
# codes. ASCII only in this file (a non-ASCII char on a line a shellcheck
# finding lands on crashes shellcheck -- repo convention).

set -uo pipefail

_QL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
set +u
if . "$_QL_SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
set -u
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$_QL_SCRIPT_DIR/../lib/handover-path.sh"
command -v _arm_registry_identity_root >/dev/null 2>&1 || _arm_registry_identity_root() { printf '%s' "$1"; }
command -v _arm_registry_identity_path >/dev/null 2>&1 || _arm_registry_identity_path() { printf 'absolute:%s' "$1"; }
_HP_ARMS_MATCH=0
command -v _hp_arms_record_matches_path >/dev/null 2>&1 || _hp_arms_record_matches_path() {
    local _hp_raw_marker
    _HP_ARMS_MATCH=0
    _hp_json_escape "$2"; _hp_raw_marker="\"handover\":\"$_HP_ESC\""
    case "$1" in
        *"$_hp_raw_marker"*) _HP_ARMS_MATCH=1 ;;
    esac
    return 0
}
# shellcheck source=../lib/py-armor.sh
# shellcheck disable=SC1091
. "$_QL_SCRIPT_DIR/../lib/py-armor.sh"
# shellcheck source=../lib/git-clean.sh
# shellcheck disable=SC1091
. "$_QL_SCRIPT_DIR/../lib/git-clean.sh"

_ql_usage() {
    cat <<'EOF'
Usage: queue-lock.sh acquire   <handover-path> [session-id]
       queue-lock.sh heartbeat <handover-path> <session-token>
       queue-lock.sh release   <handover-path> <session-token>
       queue-lock.sh status    <handover-path>
       queue-lock.sh status --sweep [<handover-dir>]
       queue-lock.sh preflight <handover-path> [file...]
       queue-lock.sh slugs     <root> <path>...
       queue-lock.sh adopt    <handover-path> <session-token>
       queue-lock.sh self-heartbeat   (PostToolUse hook; reads hook JSON on stdin)

adopt binds a lock that was acquired ON BEHALF of this session
(QUEUE_LOCK_ON_BEHALF=1, e.g. by a chief launching its successor) to the
calling session, after proving the token against owner.json, so this session's
self-heartbeat keeps it fresh. rc 2 and nothing registered for a token that is
not the holder's or a caller with no session scope; rc 1 if the registration
could not be written.

slugs is read-only: it prints `<slug><TAB><path>` for each path, the slug being
the one acquire names its lock dir with under <root>, so a caller can map docs to
the dirs `status --sweep` lists without its own copy of the slug rule. rc 1 on a
usage error.

acquire never takes a held lock by its age. Past QUEUE_LOCK_TTL_SECONDS
(default 21600) it takes the lock only from an owner that is provably dead (see
STALE-DEAD below); any other held lock, one held on another host included, is
refused with rc 2. QUEUE_LOCK_TAKEOVER=1 takes it anyway and logs reason=forced
in takeovers.log.

preflight is read-only: it prints `COLLISION file=<f> slug=<s>
session=<id>` for each file you declare (or have changed) that another live
held lock's checkout has also changed, and exits 20; 0 when clean.

acquire prints "release-token: `<token>`" (backticked) on
success -- capture it and pass it to heartbeat/release (both refuse without
it, and both accept the token with or without surrounding backticks). Lost
the token to an
autocompact? acquire also persisted it under
<XDG_RUNTIME_DIR>/himmel-queue-lock/, so a heartbeat/release
with NO token on argv reads it back and says so on stderr. Only when THAT
is gone too: QUEUE_LOCK_FORCE_RELEASE=1 queue-lock.sh release <handover-path>

release/heartbeat find the lock even when the cwd resolves a different
handover root than the acquire did -- they search the roots
named by HANDOVER_DIR and ~/.claude/handover/registry.json for a lock
owned by the given token, and WARN naming both roots. A release that finds
no lock anywhere exits 3, not 0.

status --sweep enumerates every held lock under a handover
ROOT's .locks/queue/ in one shot, flagging any whose heartbeat exceeds
QUEUE_LOCK_IDLE_WARN_SECONDS (default 2700s) as IDLE-HELD?.
Exit 20 if anything is flagged, 0 otherwise (including "no held locks").
A lock past the TTL whose owner is provably dead (this host, a
<host>-pid<N> token with no live pid N, no live claude process naming the doc)
reads status=STALE-DEAD -- not a held lock for the chief stop guard or the
tick. `status --sweep --reap-dead [<root>]` releases ONLY those, logging each to
<root>/.locks/queue/takeovers.log; a lock whose owner cannot be proven dead is
never reaped, whatever its age.

self-heartbeat is the hook verb: it refreshes the heartbeat of
the locks the calling session acquired (throttled by
QUEUE_LOCK_SELF_HEARTBEAT_SECONDS, default 300), records the session's
transcript as the lock's liveness marker, prints nothing and always exits 0.
EOF
}

_ql_now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }
_ql_now_epoch() { date -u +%s; }

_ql_epoch_of_iso() {
    local iso="$1" e=""
    e=$(date -u -d "$iso" +%s 2>/dev/null) || e=""
    if [ -z "$e" ]; then
        e=$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$iso" +%s 2>/dev/null) || e=""
    fi
    if [ -z "$e" ]; then
        if py_armor_capture -I -c 'import sys,datetime
d = datetime.datetime.strptime(sys.argv[1], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
print(int(d.timestamp()))' "$iso" 2>/dev/null; then
            e="$PY_ARMOR_OUT"
        fi
    fi
    printf '%s' "$e"
}

_ql_idle_warn_threshold() {
    local v="${QUEUE_LOCK_IDLE_WARN_SECONDS:-2700}"
    case "$v" in ''|*[!0-9]*) v=2700 ;; esac
    printf '%s' "$v"
}

_ql_hostname() {
    local h=""
    h=$(hostname 2>/dev/null) || h=""
    [ -z "$h" ] && h="${COMPUTERNAME:-${HOSTNAME:-unknown-host}}"
    printf '%s' "$h"
}

_ql_token_host() {
    local h
    h=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9][^a-z0-9]*/-/g' -e 's/^-//' -e 's/-$//')
    printf '%s' "${h:-host}"
}

_ql_default_session() { printf '%s-pid%s' "$(_ql_token_host "$(_ql_hostname)")" "$$"; }

_ql_strip_backticks() {
    local t="$1"
    if [ "${#t}" -ge 2 ] && [ "${t#\`}" != "$t" ] && [ "${t%\`}" != "$t" ]; then
        t="${t#\`}"
        t="${t%\`}"
    fi
    printf '%s' "$t"
}

_ql_token_matches() {
    local candidate="$1" owner="$2"
    [ "$candidate" = "$owner" ] && return 0
    [ "$(_ql_strip_backticks "$candidate")" = "$owner" ]
}

_ql_json_escape() {
    _hp_json_escape "$1"
    printf '%s' "$_HP_ESC"
}

_ql_json_field() {
    local _raw=""
    _raw=$(cat "$1" 2>/dev/null) || _raw=""
    _hp_json_field "$_raw" "$2"
    printf '%s' "$_HP_FIELD"
}

_ql_lock_doc() {
    local raw
    raw=$(_ql_json_field "$1/owner.json" handover)
    _hp_json_unescape "$raw"
    if [ "$_HP_UNESC_OK" -eq 1 ]; then printf '%s' "$_HP_UNESC"; else printf '%s' "$raw"; fi
}

_ql_json_field_str() {
    _hp_json_field "$1" "$2"
    printf '%s' "$_HP_FIELD"
}

_ql_slug_for_root() {
    local p="$1" root="${2:-}"
    p="${p%.md}"
    if [ -n "$root" ]; then
        case "$p" in
            "$root"/*) p="${p#"$root"/}" ;;
        esac
    fi
    p=$(printf '%s' "$p" | sed 's#/#__#g')
    printf '%s' "$p" | LC_ALL=C tr -c 'A-Za-z0-9_-' '-'
}

_ql_slug() {
    local root=""
    root=$(handover_root 2>/dev/null) || root=""
    _ql_slug_for_root "$1" "$root"
}

_ql_write_owner() {
    local lockdir="$1" session="$2" host="$3" ho="$4" started="$5" heartbeat="$6"
    local tmp="$lockdir/owner.json.tmp.$$"
    if ! printf '{"session":"%s","host":"%s","handover":"%s","started":"%s","heartbeat":"%s"}\n' \
        "$(_ql_json_escape "$session")" \
        "$(_ql_json_escape "$host")" \
        "$(_ql_json_escape "$ho")" \
        "$started" "$heartbeat" \
        > "$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
    if [ "$#" -ge 7 ] && [ "$(_ql_read_gen "$lockdir")" != "$7" ]; then
        rm -f "$tmp" 2>/dev/null
        return 3
    fi
    if [ "$#" -ge 8 ] && [ "$(_ql_read_arbiter "$lockdir")" != "$8" ]; then
        rm -f "$tmp" 2>/dev/null
        return 3
    fi
    # prim-ok: hooks source this file and hook-integrity cannot resolve lib/prim.sh's dynamic source, so it stays off prim.sh
    if ! mv -f "$tmp" "$lockdir/owner.json" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
    return 0
}

_ql_registry_path() {
    printf '%s' "${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
}

_ql_candidate_roots() {
    if [ -n "${HANDOVER_DIR:-}" ] && [ -d "$HANDOVER_DIR" ]; then
        ( cd "$HANDOVER_DIR" && pwd )
    fi
    local reg
    reg=$(_ql_registry_path)
    [ -f "$reg" ] || return 0
    local repo
    grep -o '"path"[[:space:]]*:[[:space:]]*"\(\\.\|[^"\\]\)*"' "$reg" 2>/dev/null \
        | sed 's/^"path"[[:space:]]*:[[:space:]]*"//; s/"$//' \
        | while IFS= read -r repo; do
            _hp_json_unescape "$repo"
            [ "$_HP_UNESC_OK" -eq 1 ] || continue
            repo="$_HP_UNESC"
            case "$repo" in *$'\n'*) continue ;; esac
            [ -n "$repo" ] || continue
            [ -d "$repo/handovers" ] || continue
            ( cd "$repo/handovers" && pwd )
        done
}

_ql_search_roots() {
    local ho="$1" token="$2"
    [ -n "$token" ] || return 1
    local cwd_root=""
    cwd_root=$(handover_root 2>/dev/null) || cwd_root=""
    local root slug cand recorded
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        [ "$root" = "$cwd_root" ] && continue
        slug=$(_ql_slug_for_root "$ho" "$root")
        cand="$root/.locks/queue/$slug.lock"
        [ -f "$cand/owner.json" ] || continue
        _ql_token_matches "$token" "$(_ql_json_field "$cand/owner.json" session)" || continue
        recorded=""
        [ -f "$cand/root" ] && recorded=$(cat "$cand/root" 2>/dev/null)
        [ -n "$recorded" ] || recorded="$root"
        echo "WARN queue-lock: cwd resolves root ${cwd_root:-<unresolved>}, lock recorded root $recorded -- using $recorded" >&2
        printf '%s' "$cand"
        return 0
    done <<EOF
$(_ql_candidate_roots)
EOF
    return 1
}

_ql_roots_all() {
    {
        _ql_candidate_roots
        handover_root 2>/dev/null
    } | awk 'NF && !seen[$0]++'
}

_ql_lock_roots() {
    {
        _ql_roots_all
        _ql_roots_all | while IFS= read -r _r; do dirname "$_r"; done
    } | awk 'NF && !seen[$0]++'
}

_ql_find_doc() {
    local name="${1%.md}" root
    while IFS= read -r root; do
        [ -d "$root" ] || continue
        find "$root" -maxdepth 6 -type f -path "*/$name.md" \
            -not -path '*/.locks/*' -not -path '*/.git/*' 2>/dev/null
    done <<EOF
$(_ql_roots_all)
EOF
}

_QL_DOC=""
_ql_canon_doc() {
    local d="$1" abs=0 hits n dir base
    case "$d" in /*) abs=1 ;; esac
    if [ "$abs" -eq 0 ]; then
        if [ -f "$d" ]; then
            d="$PWD/$d"; abs=1
        elif [ -f "$d.md" ]; then
            d="$PWD/$d.md"; abs=1
        else
            hits=$(_ql_find_doc "$d" | sort -u)
            n=$(printf '%s' "$hits" | grep -c .)
            if [ "$n" -eq 1 ]; then
                d="$hits"; abs=1
            elif [ "$n" -gt 1 ]; then
                {
                    echo "queue-lock: '$1' is ambiguous -- $n docs under the known handover roots have that name; pass an unambiguous path:"
                    printf '%s\n' "$hits" | sed 's/^/  /'
                } >&2
                return 2
            fi
        fi
    fi
    if [ "$abs" -eq 1 ]; then
        dir="${d%/*}"; base="${d##*/}"
        if [ -n "$dir" ] && [ -d "$dir" ]; then
            dir=$(cd "$dir" 2>/dev/null && pwd) && d="$dir/$base"
        fi
    fi
    _QL_DOC="$d"
    return 0
}

_QL_ROOT=""
_ql_key_root() {
    local doc="$1" root best="" hd=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        case "$doc" in
            "$root"/*) [ "${#root}" -gt "${#best}" ] && best="$root" ;;
        esac
    done <<EOF
$(_ql_roots_all)
EOF
    if [ -z "$best" ]; then
        _QL_ROOT=$(handover_root_ensure 2>/dev/null) || return 1
        return 0
    fi
    _QL_ROOT="$best"
    if [ -n "${HANDOVER_DIR:-}" ] && [ -d "$HANDOVER_DIR" ]; then
        hd=$(cd "$HANDOVER_DIR" 2>/dev/null && pwd) || hd=""
        case "$best" in
            "$hd"/*)
                echo "queue-lock: HANDOVER_DIR=$hd is an ancestor of the registered handover root $best, which contains this doc; keying under the latter (a doc belongs to exactly one handover root: the most specific one containing it)" >&2
                ;;
        esac
    fi
    return 0
}

_QL_SLUG=""
_QL_LOCKDIR=""
_ql_enter() {
    _ql_canon_doc "$1" || return 1
    if ! _ql_key_root "$_QL_DOC"; then
        echo "$2" >&2
        return 1
    fi
    _QL_SLUG=$(_ql_slug_for_root "$_QL_DOC" "$_QL_ROOT")
    _QL_LOCKDIR="$_QL_ROOT/.locks/queue/$_QL_SLUG.lock"
    return 0
}

_ql_doc_matches() {
    local h="$1" d="$2"
    h="${h%.md}"; d="${d%.md}"
    [ -n "$h" ] && [ -n "$d" ] || return 1
    [ "$h" = "$d" ] && return 0
    case "$d" in */"$h") return 0 ;; esac
    case "$h" in */"$d") return 0 ;; esac
    [ -f "$1" ] && [ "$1" -ef "$2" ] && return 0
    return 1
}

_ql_scan_namesakes() {
    local doc="$1" root lk name h s
    s=$(_ql_slug_for_root "${doc##*/}" "")
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        for lk in "$root"/.locks/queue/*.lock; do
            [ -d "$lk" ] || continue
            name=$(basename "$lk" .lock)
            case "$name" in "$s"|*__"$s") ;; *) continue ;; esac
            if [ -f "$lk/owner.json" ]; then
                h=$(_ql_lock_doc "$lk")
                [ -n "$h" ] && [ -f "$h" ] && continue
            fi
            printf '%s\n' "$lk"
        done
    done <<EOF
$(_ql_lock_roots)
EOF
}

_ql_scan_locks() {
    local doc="$1" root lk h exact="" loose=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        for lk in "$root"/.locks/queue/*.lock; do
            [ -f "$lk/owner.json" ] || continue
            h=$(_ql_lock_doc "$lk")
            _ql_doc_matches "$h" "$doc" || continue
            if [ "$h" = "$doc" ]; then
                exact="$exact$lk"$'\n'
            else
                loose="$loose$lk"$'\n'
            fi
        done
    done <<EOF
$(_ql_lock_roots)
EOF
    printf '%s%s' "$exact" "$loose" | awk 'NF && !seen[$0]++'
}

_ql_find_owned() {
    local doc="$1" token="$2" lk h exact="" loose="" ne=0 nl=0 pick=""
    [ -n "$token" ] || return 1
    while IFS= read -r lk; do
        [ -n "$lk" ] || continue
        _ql_owner_matches "$lk" "$token" || continue
        h=$(_ql_lock_doc "$lk")
        if [ "$h" = "$doc" ]; then
            exact="$lk"; ne=$((ne + 1))
        else
            loose="$lk"; nl=$((nl + 1))
        fi
    done <<EOF
$(_ql_scan_locks "$doc")
EOF
    if [ "$ne" -eq 1 ]; then
        pick="$exact"
    elif [ "$ne" -eq 0 ] && [ "$nl" -eq 1 ]; then
        pick="$loose"
    elif [ $((ne + nl)) -gt 1 ]; then
        echo "queue-lock: $((ne + nl)) locks owned by this token record this doc -- refusing to guess which to touch (list: queue-lock.sh status --sweep)" >&2
        return 2
    else
        return 1
    fi
    echo "WARN queue-lock: the lock for this doc is keyed at $pick, not at its canonical key $_QL_LOCKDIR (a mis-keyed lock) -- using it; nothing is moved" >&2
    printf '%s' "$pick"
}

_ql_warn_aging() {
    local age="$1" ttl="$2" sfx="${3:-}"
    case "$age" in ''|*[!0-9]*) return 0 ;; esac
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    if [ "$age" -ge $(( ttl / 2 )) ]; then
        echo "WARN queue-lock: heartbeat age ${age}s exceeds half the TTL (${ttl}s) -- the lock is AGING toward stale; ${sfx:-refresh it (queue-lock.sh heartbeat) on long sessions}" >&2
    fi
    return 0
}

_ql_hb_age() {
    local hb hb_epoch now_epoch age
    hb=$(_ql_json_field "$1/owner.json" heartbeat)
    hb_epoch=$(_ql_epoch_of_iso "$hb")
    now_epoch=$(_ql_now_epoch)
    [ -n "$hb_epoch" ] && [ -n "$now_epoch" ] || return 0
    age=$(( now_epoch - hb_epoch ))
    [ "$age" -lt 0 ] && age=0
    printf '%s' "$age"
}

_ql_holder_live() {
    local lk="$1" ttl="$2" lv_host lv_tr m now age
    _QL_LIVE_AGE=""
    [ -f "$lk/liveness" ] || return 1
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    lv_host=$(sed -n 's/^host=//p' "$lk/liveness" 2>/dev/null | head -n 1)
    lv_tr=$(sed -n 's/^transcript=//p' "$lk/liveness" 2>/dev/null | head -n 1)
    [ -n "$lv_host" ] && [ "$lv_host" = "$(_ql_hostname)" ] || return 1
    [ "$lv_host" = "$(_ql_json_field "$lk/owner.json" host)" ] || return 1
    [ -n "$lv_tr" ] && [ -f "$lv_tr" ] || return 1
    m=$(py_armor_mtime "$lv_tr") || m=""
    case "$m" in ''|*[!0-9]*) return 1 ;; esac
    now=$(_ql_now_epoch)
    case "$now" in ''|*[!0-9]*) return 1 ;; esac
    age=$(( now - m ))
    [ "$age" -lt 0 ] && age=0
    [ "$age" -lt "$ttl" ] || return 1
    _QL_LIVE_AGE="$age"
    return 0
}

_ql_lock_is_fresh() {
    local ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}" hb hb_epoch now_epoch
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    hb=$(_ql_json_field "$1/owner.json" heartbeat)
    hb_epoch=$(_ql_epoch_of_iso "$hb")
    now_epoch=$(_ql_now_epoch)
    [ -n "$hb_epoch" ] && [ -n "$now_epoch" ] || return 0
    [ $((now_epoch - hb_epoch)) -lt "$ttl" ] && return 0
    _ql_holder_live "$1" "$ttl"
}

_ql_ancestors() {
    local p=$$
    while [ "$p" -gt 1 ] 2>/dev/null; do
        p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
        printf '%s ' "$p"
    done
}

_ql_owner_provably_dead() {
    local lk="$1" ttl="$2" host raw session pid doc stem procs line cpid cargs claimants=" $$ "
    [ -f "$lk/owner.json" ] || return 1
    host=$(_ql_json_field "$lk/owner.json" host)
    [ -n "$host" ] && [ "$host" = "$(_ql_hostname)" ] || return 1
    session=$(_ql_json_field "$lk/owner.json" session)
    raw="$host"
    host=$(_ql_token_host "$host")
    case "$session" in
        "$host"-pid*) pid="${session#"$host"-pid}" ;;
        "$raw"-pid*) pid="${session#"$raw"-pid}" ;;
        *) return 1 ;;
    esac
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    command -v ps >/dev/null 2>&1 || return 1
    kill -0 "$pid" 2>/dev/null && return 1
    ps -p "$pid" >/dev/null 2>&1 && return 1
    _ql_holder_live "$lk" "$ttl" && return 1
    doc=$(_ql_lock_doc "$lk")
    stem="${doc##*/}"
    stem="${stem%.md}"
    [ -n "$stem" ] || return 1
    procs=$(ps -ww -eo pid=,args= 2>/dev/null) || procs=$(ps -eo pid=,args= 2>/dev/null) || return 1
    [ -n "$procs" ] || return 1
    [ "${3:-}" != acquire ] || claimants="$claimants$(_ql_ancestors)"
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        cpid="${line%% *}"
        cargs="${line#* }"
        case "$claimants" in *" $cpid "*) continue ;; esac
        case "$cargs" in
            *queue-lock.sh*) continue ;;
            *"$stem"*) return 1 ;;
        esac
        if [ -r "/proc/$cpid/environ" ] && grep -qaF -- "$stem" "/proc/$cpid/environ" 2>/dev/null; then
            return 1
        fi
    done <<EOF
$procs
EOF
    return 0
}

_ql_halted_marker() {
    local doc="$1" session="$2" how="$3" tail=""
    [ -n "$doc" ] && [ -f "$doc" ] || return 0
    tail=$( . "$_QL_SCRIPT_DIR/../lib/worker-tail-status.sh" 2>/dev/null && worker_tail_status "$doc" ) || tail=""  # swallow-ok: an unreadable tail reads as no marker, so no HALTED is written
    case "$tail" in ''|WRAPPED|HALTED) return 0 ;; esac
    local tmo="${QUEUE_LOCK_HALTED_TIMEOUT_SECS:-10}"
    case "$tmo" in ''|*[!0-9]*) tmo=10 ;; esac
    [ "$((10#$tmo))" -gt 0 ] || tmo=10
    # shellcheck source=../lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$_QL_SCRIPT_DIR/../lib/timeout-bin.sh" 2>/dev/null || true  # swallow-ok: no timeout binary leaves _TIMEOUT_BIN empty and the append runs unbounded, as the ponytail below says
    if ! env -u HIMMEL_BUS_NAME ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$tmo"} bash "$_QL_SCRIPT_DIR/chief-kit/append-results.sh" "$doc" \
        "HALTED — its queue lock (session=${session:-unknown}) was freed by $how with the holder provably dead and no wrap marker written" >/dev/null 2>&1; then
        echo "WARN queue-lock: could not append the HALTED bullet to '$doc' (timed out after ${tmo}s or refused; the lock is freed anyway)" >&2
    fi
    return 0
}

_ql_scan_pick() {
    local lk first="" held="" skip="${2:-}" ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    while IFS= read -r lk; do
        [ -n "$lk" ] || continue
        if [ -n "$skip" ] && { [ "$lk" = "$skip" ] || [ "$lk" -ef "$skip" ]; }; then
            continue
        fi
        [ -n "$first" ] || first="$lk"
        if _ql_lock_is_fresh "$lk"; then
            printf '%s' "$lk"
            return 0
        fi
        [ -n "$held" ] || _ql_owner_provably_dead "$lk" "$ttl" "${3:-}" || held="$lk"
    done <<EOF
$(_ql_scan_locks "$1")
EOF
    printf '%s' "${held:-$first}"
}

_ql_token_dir() { printf '%s/himmel-queue-lock' "${XDG_RUNTIME_DIR:-/tmp}"; }

_ql_session_scope() {
    if [ -n "${QUEUE_LOCK_SESSION_SCOPE:-}" ]; then
        printf '%s' "$QUEUE_LOCK_SESSION_SCOPE"
        return 0
    fi
    if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
        printf '%s' "$CLAUDE_CODE_SESSION_ID"
        return 0
    fi
    return 1
}

_ql_digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
    else
        return 1
    fi
}

_ql_token_dir_ensure() {
    local dir="$1"
    [ -L "$dir" ] && return 1
    if [ ! -d "$dir" ]; then
        ( umask 077; mkdir -p "$dir" ) 2>/dev/null || return 1
        chmod 700 "$dir" 2>/dev/null
    fi
    local om uid
    om=$(stat -c '%u %a' "$dir" 2>/dev/null || stat -f '%u %Lp' "$dir" 2>/dev/null)  # gnu-ok: GNU -c paired with BSD -f on this line
    [ -n "$om" ] || return 1
    uid=$(id -u 2>/dev/null) || return 1
    [ "${om%% *}" = "$uid" ] || return 1
    [ "${om##* }" = "700" ] || return 1
    return 0
}

_ql_token_digest() {
    local p="$1" scope
    scope=$(_ql_session_scope) || return 1
    _ql_digest_of "$scope|$p"
}

_ql_token_suffix() {
    case "$1" in
        *[!A-Za-z0-9_-]*|'') _ql_digest_of "$1" ;;
        *) printf '%s' "$1" ;;
    esac
}

_ql_token_file() {
    local dir h suf
    dir=$(_ql_token_dir)
    h=$(_ql_token_digest "$1") || return 1
    [ -n "$h" ] || return 1
    suf=$(_ql_token_suffix "$2") || return 1
    [ -n "$suf" ] || return 1
    printf '%s/%s.%s' "$dir" "$h" "$suf"
}

_ql_token_persist() {
    local f sdir
    _ql_token_dir_ensure "$(_ql_token_dir)" || return 1
    f=$(_ql_token_file "$1" "$2") || return 1
    ( umask 077; printf '%s\n' "$2" > "$f" ) 2>/dev/null || return 1
    if [ -n "${3:-}" ]; then
        sdir=$(_ql_sidecar_dir) || return 1
        ( umask 077; mkdir -p "$sdir" && printf '%s\n%s\n' "$1" "$3" > "$sdir/${f##*/}.doc" ) 2>/dev/null || return 1
    fi
    return 0
}

_ql_sidecar_dir() {
    local s sd
    s=$(_ql_session_scope) || return 1
    sd=$(_ql_digest_of "$s") || return 1
    [ -n "$sd" ] || return 1
    printf '%s/scope.%s' "$(_ql_token_dir)" "$sd"
}

_ql_token_recall() {
    local dir h f newest t
    dir=$(_ql_token_dir)
    _ql_token_dir_ensure "$dir" || return 1
    h=$(_ql_token_digest "$1") || return 1
    [ -n "$h" ] || return 1
    newest=""
    for f in "$dir/$h".*; do
        [ -f "$f" ] || continue
        case "$f" in *.doc) continue ;; esac
        if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
            newest="$f"
        fi
    done
    [ -n "$newest" ] || return 1
    t=$(cat "$newest" 2>/dev/null) || return 1
    [ -n "$t" ] || return 1
    echo "queue-lock: token read from $newest" >&2
    printf '%s' "$t"
}

_ql_token_forget() {
    local f sdir
    f=$(_ql_token_file "$1" "$2") || return 0
    rm -f "$f" 2>/dev/null || true
    sdir=$(_ql_sidecar_dir) && rm -f "$sdir/${f##*/}.doc" 2>/dev/null
    return 0
}

_ql_owner_matches() {
    [ -f "$1/owner.json" ] || return 1
    _QL_VERIFIED_GEN=$(_ql_read_gen "$1")
    _ql_token_matches "$2" "$(_ql_json_field "$1/owner.json" session)"
}

_ql_write_root_marker() {
    printf '%s\n' "$2" > "$1/root" 2>/dev/null || true
}

_ql_arms_registry_retire_fired() {
    local ho="$1" root registry_root reg key host tmp tok cur line l_host host_esc changed=0 failed=0 stolen=0 wfail_err=""
    root="${2:-}"
    [ -n "$root" ] || root=$(handover_root 2>/dev/null) || return 0
    [ -n "$root" ] || return 0
    reg="$root/.locks/arms.jsonl"
    [ -f "$reg" ] || return 0
    registry_root=$(_arm_registry_identity_root "$root")
    key=$(_arm_registry_identity_path "$ho" "$root")
    if ! _ql_arms_mutex_acquire "$reg"; then
        echo "WARN queue-lock: could not lock the arms registry ($reg.lock) -- skipping the consume; this host's arm record stays PENDING (a later acquire or same-host re-arm clears it; a mutex stuck from a crashed writer self-expires after 60s)" >&2
        return 0
    fi
    tok="$_QL_ARMS_MUTEX_TOKEN"
    host=$(_ql_hostname)
    _hp_json_escape "$host"; host_esc="$_HP_ESC"
    tmp="$reg.tmp.$$"
    if wfail_err=$( { : > "$tmp"; } 2>&1 ); then
        while IFS= read -r line || [ -n "$line" ]; do
            [ -z "$line" ] && continue
            case "$line" in
                *'"fired":"true"'*) changed=1; continue ;;
            esac
            _hp_json_field "$line" host; l_host="$_HP_FIELD"
            if [ "$l_host" = "$host_esc" ]; then
                _hp_arms_record_matches_path "$line" "$ho" "$key" "$registry_root"
                if [ "$_HP_ARMS_MATCH" -eq 1 ]; then
                    changed=1
                    continue
                fi
            fi
            printf '%s\n' "$line" >> "$tmp" || failed=1
            [ "$failed" -eq 1 ] && break
        done < "$reg"
    else
        failed=1
    fi
    if [ "$failed" -eq 0 ] && [ "$changed" -eq 1 ]; then
        cur=$(cat "$reg.lock/owner" 2>/dev/null) || cur=""
        if [ "$cur" = "$tok" ]; then
            # prim-ok: hooks source this file and hook-integrity cannot resolve lib/prim.sh's dynamic source, so it stays off prim.sh
            if wfail_err=$(mv -f "$tmp" "$reg" 2>&1); then
                echo "queue-lock: consumed this host's pending arms-registry record(s) for this handover (arm fired)" >&2
            else
                failed=1
            fi
        else
            stolen=1
        fi
    fi
    if [ "$failed" -eq 1 ]; then
        echo "WARN queue-lock: could not rewrite the arms registry ($reg) -- consume skipped; this host's arm record stays PENDING (the lock acquire itself is unaffected)${wfail_err:+ (write error: ${wfail_err%%$'\n'*})}" >&2
    fi
    if [ "$failed" -eq 1 ] || [ "$stolen" -eq 1 ] || [ "$changed" -eq 0 ]; then
        rm -f "$tmp" 2>/dev/null
    fi
    _ql_arms_mutex_release "$reg" "$tok" || true
    return 0
}

_QL_ARMS_MUTEX_STALE_SECS=60
_QL_ARMS_MUTEX_TOKEN=""
_ql_arms_mutex_acquire() {
    local reg="$1" lockd tries=0 m now tok
    lockd="$reg.lock"
    while :; do
        # prim-ok: an owner-branded lease that outlives the call and is reclaimed when stale; with_lock fails closed on a dead owner
        if mkdir "$lockd" 2>/dev/null; then
            tok="pid$$-r$RANDOM"
            if ( set -C; printf '%s' "$tok" > "$lockd/owner" ) 2>/dev/null; then
                _QL_ARMS_MUTEX_TOKEN="$tok"
                return 0
            fi
        fi
        if [ $(( tries % 10 )) -eq 0 ]; then
            m=$(py_armor_mtime "$lockd") || m=""
            now=$(_ql_now_epoch)
            if [ -n "$m" ] && [ -n "$now" ] && [ $(( now - m )) -ge "$_QL_ARMS_MUTEX_STALE_SECS" ]; then
                rm -rf "$lockd" 2>/dev/null
            fi
        fi
        tries=$((tries + 1))
        if [ "$tries" -ge 40 ]; then
            return 1
        fi
        sleep 0.1
    done
}

_ql_arms_mutex_release() {
    local reg="$1" tok="$2" cur=""
    cur=$(cat "$reg.lock/owner" 2>/dev/null) || cur=""
    if [ "$cur" != "$tok" ]; then
        echo "WARN queue-lock: the arms-registry mutex ($reg.lock) was reclaimed by another writer mid-rewrite (owner token mismatch: now '${cur:-none}') -- leaving their lock in place; this rewrite was discarded" >&2
        return 1
    fi
    rm -f "$reg.lock/owner" 2>/dev/null
    rmdir "$reg.lock" 2>/dev/null
    return 0
}

_ql_emit_close_evidence() {
    local timeout_bin
    timeout_bin="$(command -v timeout 2>/dev/null)" || timeout_bin=""
    if [ -n "$timeout_bin" ]; then
        "$timeout_bin" 15 bun "$_QL_SCRIPT_DIR/../observability/session-run-hook.ts" session-close --evidence queue_lock_release \
            </dev/null >/dev/null 2>&1 || true
    else
        bun "$_QL_SCRIPT_DIR/../observability/session-run-hook.ts" session-close --evidence queue_lock_release \
            </dev/null >/dev/null 2>&1 || true
    fi
}

_ql_new_gen() { printf 'g%s-%s-%s%s' "$(_ql_now_epoch)" "$$" "$RANDOM" "$RANDOM"; }

_ql_read_gen() {
    [ -e "$1/gen" ] || return 0
    cat "$1/gen" 2>/dev/null || printf '!unreadable-%s-%s%s' "${BASHPID:-$$}" "$RANDOM" "$RANDOM"
}

_ql_brand_gen() { ( set -C; _ql_new_gen > "$1/gen" ) 2>/dev/null; }

_ql_read_arbiter() {
    [ -e "$1/owner" ] || return 0
    cat "$1/owner" 2>/dev/null || printf '!unreadable-%s-%s%s' "${BASHPID:-$$}" "$RANDOM" "$RANDOM"
}

_ql_gen_unreadable() {
    [ -e "$1/gen" ] && ! cat "$1/gen" >/dev/null 2>&1
}

_ql_with_queue_mutation() (
    local wait="$1" mutation="$2"
    shift 2
    # shellcheck source=../lib/flock.sh
    # shellcheck disable=SC1091
    . "$_QL_SCRIPT_DIR/../lib/flock.sh" || return 1
    [ -n "$HIMMEL_FLOCK_BIN" ] || return 1
    if [ "$wait" = wait ]; then
        himmel_flock 9 || return "$?"
    else
        himmel_flock -w 2 -E 4 9 || return "$?"
    fi
    case "$mutation" in
        _ql_write_owner) _ql_write_owner "$@" ;;
        _ql_takeover_remove_if_unchanged) _ql_takeover_remove_if_unchanged "$@" ;;
        _ql_claim_take) _ql_claim_take "$@" ;;
        _ql_claim_drop) _ql_claim_drop "$@" ;;
        *) return 1 ;;
    esac
) 9<"${3%/*}"

_ql_takeover_remove_if_unchanged() {
    local lockdir="$1" raw="$2" gen="$3" claim_token="$4"
    local current_raw current_claim
    current_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || return 2  # swallow-ok: a missing owner record refuses deletion
    if [ "$current_raw" != "$raw" ] || [ "$(_ql_read_gen "$lockdir")" != "$gen" ]; then
        return 2
    fi
    current_claim=$(cat "$lockdir.claim/owner" 2>/dev/null) || return 2  # swallow-ok: a missing claim refuses deletion
    [ "$current_claim" = "$claim_token" ] || return 2
    rm -rf "$lockdir" 2>/dev/null
}

_ql_test_pause() {
    [ "${QUEUE_LOCK_TEST_PAUSE_AT:-}" = "$1" ] || return 0
    local f="${QUEUE_LOCK_TEST_PAUSE_FILE:-}" i=0
    [ -n "$f" ] || return 0
    : > "$f.reached" 2>/dev/null
    while [ -e "$f" ] && [ "$i" -lt 600 ]; do
        sleep 0.05
        i=$((i + 1))
    done
    return 0
}

_ql_publish() {
    local lockdir="$1" pub="$1.pub.$$-$RANDOM$RANDOM" gen
    mkdir "$pub" 2>/dev/null || return 1
    if ! printf '%s' "$2" 2>/dev/null > "$pub/owner" || ! _ql_brand_gen "$pub" \
        || ! _ql_write_owner "$pub" "$2" "$3" "$4" "$5" "$5"; then
        rm -rf "$pub" 2>/dev/null
        return 1
    fi
    _ql_write_root_marker "$pub" "$6"
    gen=$(_ql_read_gen "$pub")
    _ql_test_pause publish-ready
    # prim-ok: hooks source this file and hook-integrity cannot resolve lib/prim.sh's dynamic source, so it stays off prim.sh
    mv "$pub" "$lockdir" 2>/dev/null
    [ "$(_ql_read_gen "$lockdir")" = "$gen" ] && return 0
    rm -rf "${lockdir:?}/${pub##*/}" "$pub" 2>/dev/null
    rmdir "$lockdir" 2>/dev/null
    [ -e "$lockdir" ] && return 2
    return 1
}

_ql_takeover_claim_release() {
    _ql_with_queue_mutation wait _ql_claim_drop "${1%.claim}" "$2"
}

_ql_claim_drop() {
    local claim="$1.claim" token="$2" current=""
    current=$(cat "$claim/owner" 2>/dev/null) || current=""
    if [ "$current" != "$token" ]; then
        return 1
    fi
    rm -f "$claim/owner" 2>/dev/null
    rmdir "$claim" 2>/dev/null
    return 0
}

_ql_claim_take() {
    local lockdir="$1" claim_token="$2" now_epoch="${3:-}"
    local claim="${lockdir}.claim" created=0
    if [ -n "$now_epoch" ] && [ -d "$claim" ]; then
        local claim_mtime claim_owner
        # swallow-ok: an unreadable brand is release-unverified, so expiry refuses rather than deleting an unknown claim
        claim_owner=$(cat "$claim/owner" 2>/dev/null) || claim_owner="release-unverified"
        case "$claim_owner" in
            ''|release-*)
                echo "WARN queue-lock: a release holds the takeover claim '$claim' -- it cannot be TTL-reclaimed while its delete may still be running. If it crashed, stop all contenders before manual recovery: rm -rf '$claim'" >&2
                return 2
                ;;
        esac
        claim_mtime=$(py_armor_mtime "$claim")
        if [ -n "$claim_mtime" ]; then
            if [ $(( now_epoch - claim_mtime )) -ge 120 ]; then
                rm -rf "$claim" 2>/dev/null
            fi
        else
            echo "WARN queue-lock: cannot age the takeover claim '$claim' (mtime probe failed) -- treating it as fresh. If it is stuck from a crashed taker, remove it manually: rm -rf '$claim'" >&2
        fi
    fi
    # prim-ok: the claim is a cross-process lease; the mutex protects changes to its owner brand
    if mkdir "$claim" 2>/dev/null; then created=1; fi
    if [ "$created" -ne 1 ]; then return 2; fi
    if ! ( set -C; printf '%s' "$claim_token" > "$claim/owner" ) 2>/dev/null; then
        rmdir "$claim" 2>/dev/null || true
        return 2
    fi
}

_ql_force_claim_cleanup() {
    [ -n "${_QL_FORCE_CLAIM:-}" ] || return 0
    _ql_takeover_claim_release "$_QL_FORCE_CLAIM" "${_QL_FORCE_TOKEN:-}" || true  # swallow-ok: a brand that no longer names us means the claim is already gone or another taker's, which is not ours to remove
    return 0
}

_ql_force_trap_reset() {
    _QL_FORCE_CLAIM="" _QL_FORCE_TOKEN="" _QL_FORCE_PREV="" _QL_FORCE_PREV_EXIT="" _QL_FORCE_PREV_INT=""
    trap - EXIT INT TERM HUP
    [ -z "$1" ] || eval "$1"
    return 0
}

_ql_force_on_signal() {
    local sig="$1" code=0 self own_int=0
    [ -z "${_QL_FORCE_PREV_INT:-}" ] || own_int=1
    case "$sig" in INT) code=130 ;; TERM) code=143 ;; HUP) code=129 ;; esac
    _ql_force_claim_cleanup
    _ql_force_trap_reset "${_QL_FORCE_PREV:-}"
    _QL_FORCE_ABORT="$code"
    self=$(exec sh -c 'echo "$PPID"')
    case "$sig:$own_int" in INT:0) trap - INT ;; esac
    kill -s "$sig" "$self"
    case "$sig:$own_int" in INT:0) exit "$code" ;; esac
}

_ql_force_on_exit() {
    local rc=$? prev_exit="${_QL_FORCE_PREV_EXIT:-}"
    _ql_force_claim_cleanup
    [ -n "$prev_exit" ] || return 0
    eval "set -- $prev_exit"
    (exit "$rc")
    eval "${3:-}"
}

_ql_release_claim_take() {
    local lockdir="$1" claim_token="$2"
    local claim="${lockdir}.claim" rc=0
    _ql_with_queue_mutation bounded _ql_claim_take "$lockdir" "$claim_token" || rc=$?
    case "$rc" in
        0) return 0 ;;
        2)
            echo "queue-lock: release refused -- another taker or release holds the claim ($claim); nothing was released. If a release crashed, stop all contenders before manual recovery: rm -rf '$claim'" >&2
            return 2 ;;
        4)
            echo "queue-lock: release refused -- a queue update is in progress; try again shortly" >&2
            return 2 ;;
        *)
            echo "queue-lock: release FAILED -- could not lock the queue directory; nothing was released" >&2
            return 1 ;;
    esac
}

_ql_release_remove() {
    local lockdir="$1" rel_gen="$2" rel_arbiter="$3" force="${4:-0}" held_token="${5:-}"
    local claim="${lockdir}.claim" claim_token="release-pid$$-r$RANDOM" rc=0
    if [ -n "$held_token" ]; then
        claim_token="$held_token"
    else
        _ql_release_claim_take "$lockdir" "$claim_token" || return "$?"
    fi
    if [ "$force" -ne 1 ] && { [ "$(_ql_read_gen "$lockdir")" != "$rel_gen" ] \
        || [ "$(_ql_read_arbiter "$lockdir")" != "$rel_arbiter" ]; }; then
        _ql_takeover_claim_release "$claim" "$claim_token" || true
        echo "queue-lock: release refused -- the lock was taken over after this release verified it (ownership changed; now held by session=$(_ql_json_field "$lockdir/owner.json" session)); nothing was released" >&2
        return 2
    fi
    rm -rf "$lockdir" 2>/dev/null || rc=1
    if [ -d "$lockdir" ]; then
        echo "queue-lock: failed to remove lock dir '$lockdir' -- it still exists (open handle or permission?); NOT released" >&2
        rc=1
    fi
    _ql_takeover_claim_release "$claim" "$claim_token" || true
    return "$rc"
}

_ql_arms_retire_both() {
    _ql_arms_registry_retire_fired "$1" "$3"
    [ "$1" = "$2" ] || _ql_arms_registry_retire_fired "$2" "$3"
}

queue_lock_acquire() {
    local ho="${1:-}" session="${2:-}"
    if [ -z "$ho" ]; then
        _ql_usage >&2
        return 1
    fi
    local lockdir
    local ho_raw="$ho"
    _ql_enter "$ho" "queue-lock: could not resolve handover root (HANDOVER_DIR unset and no inline handovers/ dir?)" || return 1
    lockdir="$_QL_LOCKDIR"
    ho="$_QL_DOC"
    session="${session:-$(_ql_default_session)}"
    local host now lock_root
    host=$(_ql_hostname)
    now=$(_ql_now_iso)
    lock_root="$_QL_ROOT"

    local legacy_lk l_gen l_arbiter l_session l_host
    local ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    while :; do
        legacy_lk=$(_ql_scan_pick "$ho" "$lockdir" acquire)
        [ -n "$legacy_lk" ] && [ "${QUEUE_LOCK_TAKEOVER:-}" = "1" ] || break
        l_gen=$(_ql_read_gen "$legacy_lk")
        l_arbiter=$(_ql_read_arbiter "$legacy_lk")
        l_session=$(_ql_json_field "$legacy_lk/owner.json" session)
        l_host=$(_ql_json_field "$legacy_lk/owner.json" host)
        if _ql_lock_is_fresh "$legacy_lk" || _ql_owner_provably_dead "$legacy_lk" "$ttl" acquire; then break; fi
        _ql_release_remove "$legacy_lk" "$l_gen" "$l_arbiter" || return 2
        printf '%s took over from session=%s host=%s lock=%s reason=forced (QUEUE_LOCK_TAKEOVER=1, non-canonical key, owner not proven dead) new_session=%s new_host=%s\n' \
            "$now" "$l_session" "$l_host" "$legacy_lk" "$session" "$host" >> "$(dirname "$legacy_lk")/takeovers.log"
    done
    if [ -n "$legacy_lk" ] && { _ql_lock_is_fresh "$legacy_lk" || ! _ql_owner_provably_dead "$legacy_lk" "$ttl" acquire; }; then
        echo "queue-lock: held under a non-canonical key by session=$(_ql_json_field "$legacy_lk/owner.json" session) host=$(_ql_json_field "$legacy_lk/owner.json" host) -- $legacy_lk"
        echo "Work is owned elsewhere: one doc, one lock. Its owner releases it by token (release <doc> <token>); check with: queue-lock.sh status <doc>"
        return 2
    fi

    if ! mkdir -p "$(dirname "$lockdir")" 2>/dev/null; then
        echo "queue-lock: cannot create the lock parent dir '$(dirname "$lockdir")' (permissions? a file in the way?)" >&2
        return 1
    fi
    local pub_rc=2
    rmdir "$lockdir" 2>/dev/null
    if [ ! -e "$lockdir" ]; then
        pub_rc=0
        _ql_publish "$lockdir" "$session" "$host" "$ho" "$now" "$lock_root" || pub_rc=$?
    fi
    if [ "$pub_rc" -eq 0 ]; then
        _ql_register_owner "$ho" "$session" "$lockdir"
        echo "queue-lock: acquired (session=$session host=$host)"
        _ql_arms_retire_both "$ho" "$ho_raw" "$_QL_ROOT"
        echo "release-token: \`$session\`"
        return 0
    elif [ "$pub_rc" -eq 1 ]; then
        echo "queue-lock: acquire FAILED -- the lock could not be written and published (disk full? permissions?); nothing is acquired" >&2
        return 1
    fi

    if [ ! -f "$lockdir/owner.json" ]; then
        local _wait_i=0
        while [ "$_wait_i" -lt 20 ] && [ ! -f "$lockdir/owner.json" ]; do
            sleep 0.05
            _wait_i=$((_wait_i + 1))
        done
    fi
    if [ ! -f "$lockdir/owner.json" ]; then
        echo "queue-lock: lock dir exists but owner.json is missing/corrupt -- refusing (manual cleanup needed at $lockdir)" >&2
        return 1
    fi

    local o_raw o_gen o_session o_host o_started o_heartbeat
    o_gen=$(_ql_read_gen "$lockdir")
    o_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || o_raw=""
    o_session=$(_ql_json_field_str "$o_raw" session)
    o_host=$(_ql_json_field_str "$o_raw" host)
    o_started=$(_ql_json_field_str "$o_raw" started)
    o_heartbeat=$(_ql_json_field_str "$o_raw" heartbeat)

    local hb_epoch now_epoch age=-1 stale=0 dead=0
    hb_epoch=$(_ql_epoch_of_iso "$o_heartbeat")
    now_epoch=$(_ql_now_epoch)
    if [ -n "$hb_epoch" ] && [ -n "$now_epoch" ]; then
        age=$(( now_epoch - hb_epoch ))
        [ "$age" -lt 0 ] && age=0
        [ "$age" -ge "$ttl" ] && stale=1
    else
        echo "WARN queue-lock: could not parse heartbeat '$o_heartbeat' -- treating as FRESH (fail-closed on unparsable timestamps)" >&2
    fi
    local holder_live=0
    if [ "$stale" -eq 1 ] && _ql_holder_live "$lockdir" "$ttl"; then
        stale=0
        holder_live=1
        echo "WARN queue-lock: heartbeat age ${age}s is past the TTL (${ttl}s) but the holder's transcript on this host was written ${_QL_LIVE_AGE}s ago -- the holder is LIVE, not stale" >&2
    fi

    if [ "$stale" -eq 1 ] && _ql_owner_provably_dead "$lockdir" "$ttl" acquire; then dead=1; fi

    if [ "$dead" -eq 1 ] || [ "${QUEUE_LOCK_TAKEOVER:-}" = "1" ]; then
        local reason
        if [ "$dead" -eq 1 ]; then
            reason="stale (heartbeat age ${age}s >= ttl ${ttl}s, owner provably dead)"
        elif [ "$stale" -eq 1 ]; then
            reason="forced (QUEUE_LOCK_TAKEOVER=1, heartbeat age ${age}s >= ttl ${ttl}s, owner not proven dead)"
        else
            reason="forced (QUEUE_LOCK_TAKEOVER=1, lock is still FRESH)"
        fi
        local claim="${lockdir}.claim"
        local claim_token="pid$$-r$RANDOM" claim_rc=0
        _ql_with_queue_mutation bounded _ql_claim_take "$lockdir" "$claim_token" "$now_epoch" || claim_rc=$?
        case "$claim_rc" in
            0) ;;
            2)
                echo "queue-lock: held -- another taker holds the takeover claim for this queue right now ($claim). Try again shortly, or check: queue-lock.sh status" >&2
                return 2 ;;
            4)
                echo "queue-lock: takeover refused -- a queue update is in progress; try again shortly" >&2
                return 2 ;;
            *)
                echo "queue-lock: takeover FAILED -- could not lock the queue directory; nothing was deleted" >&2
                return 1 ;;
        esac
        local v_raw
        v_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || v_raw=""
        if [ "$v_raw" != "$o_raw" ] || [ "$(_ql_read_gen "$lockdir")" != "$o_gen" ]; then
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            if [ "$v_raw" = "$o_raw" ] && _ql_gen_unreadable "$lockdir"; then
                echo "queue-lock: takeover aborted -- the lock's generation file is unreadable (permissions?), so ownership could not be re-verified even though nothing else changed; this is NOT a confirmed takeover. If the lock is actually dead: QUEUE_LOCK_FORCE_RELEASE=1 queue-lock.sh release '$ho'" >&2
                return 2
            fi
            local n_session n_host
            n_session=$(_ql_json_field_str "$v_raw" session)
            n_host=$(_ql_json_field_str "$v_raw" host)
            {
                echo "queue-lock: takeover aborted -- the lock changed hands since it was read; now held by session=${n_session:-unknown} host=${n_host:-unknown}"
                echo "Work is owned elsewhere. Pick a different queue, or check again with: queue-lock.sh status"
            } >&2
            return 2
        fi
        _ql_test_pause takeover-verified
        local f_claim f_raw
        f_claim=$(cat "$claim/owner" 2>/dev/null) || f_claim=""
        f_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || f_raw=""
        if [ "$f_claim" != "$claim_token" ] || [ "$f_raw" != "$o_raw" ] \
            || [ "$(_ql_read_gen "$lockdir")" != "$o_gen" ]; then
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            if [ "$f_claim" = "$claim_token" ] && [ "$f_raw" = "$o_raw" ] && _ql_gen_unreadable "$lockdir"; then
                echo "queue-lock: takeover fenced -- the lock's generation file is unreadable (permissions?), so ownership could not be re-verified even though nothing else changed; this is NOT a confirmed takeover. If the lock is actually dead: QUEUE_LOCK_FORCE_RELEASE=1 queue-lock.sh release '$ho'" >&2
                return 2
            fi
            {
                echo "queue-lock: takeover fenced -- this taker stalled and the lock was taken over meanwhile (claim reclaimed or generation changed); now held by session=$(_ql_json_field_str "$f_raw" session). Nothing was deleted."
                echo "Work is owned elsewhere. Pick a different queue, or check again with: queue-lock.sh status"
            } >&2
            return 2
        fi
        local t_doc=""
        if _ql_owner_provably_dead "$lockdir" "$ttl" acquire; then
            t_doc=$(_ql_json_field_str "$o_raw" handover)
        fi
        if [ "$dead" -eq 1 ] && { [ -z "$t_doc" ] || [ "$(cat "$lockdir/owner.json" 2>/dev/null)" != "$o_raw" ]; }; then
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            echo "queue-lock: takeover aborted -- the owner showed a sign of life after it was read as dead; nothing was deleted" >&2
            return 2
        fi
        local remove_rc=0
        _ql_with_queue_mutation bounded _ql_takeover_remove_if_unchanged "$lockdir" "$o_raw" "$o_gen" "$claim_token" || remove_rc=$?
        if [ "$remove_rc" -ne 0 ]; then
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            if [ "$remove_rc" -eq 2 ] || [ "$remove_rc" -eq 4 ]; then
                echo "queue-lock: takeover refused -- ownership changed or a heartbeat is in progress; nothing was deleted" >&2
                return 2
            fi
            echo "queue-lock: takeover FAILED -- could not lock the queue or remove its old lock directory" >&2
            return 1
        fi
        pub_rc=0
        _ql_publish "$lockdir" "$session" "$host" "$ho" "$now" "$lock_root" || pub_rc=$?
        if [ "$pub_rc" -eq 1 ]; then
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            echo "queue-lock: takeover FAILED -- the new lock could not be written and published (disk full? permissions?); nothing is acquired" >&2
            _ql_halted_marker "$t_doc" "$o_session" "a takeover by a new acquire"
            return 1
        fi
        if [ "$pub_rc" -eq 0 ]; then
            printf '%s took over from session=%s host=%s started=%s heartbeat=%s reason=%s new_session=%s new_host=%s\n' \
                "$now" "$o_session" "$o_host" "$o_started" "$o_heartbeat" "$reason" "$session" "$host" \
                >> "$lockdir/takeovers.log"
            _ql_register_owner "$ho" "$session" "$lockdir"
            _ql_takeover_claim_release "$claim" "$claim_token" || true
            echo "queue-lock: took over ($reason) -- previous holder: session=$o_session host=$o_host" >&2
            echo "queue-lock: acquired (session=$session host=$host)"
            _ql_arms_retire_both "$ho" "$ho_raw" "$_QL_ROOT"
            echo "release-token: \`$session\`"
            _ql_halted_marker "$t_doc" "$o_session" "a takeover by a new acquire"
            return 0
        fi
        _ql_takeover_claim_release "$claim" "$claim_token" || true
        local l_session="" l_host=""
        if [ -f "$lockdir/owner.json" ]; then
            l_session=$(_ql_json_field "$lockdir/owner.json" session)
            l_host=$(_ql_json_field "$lockdir/owner.json" host)
        fi
        {
            echo "queue-lock: takeover lost the race -- the queue is now held by session=${l_session:-unknown} host=${l_host:-unknown}"
            echo "Work is owned elsewhere. Pick a different queue, or check again with: queue-lock.sh status"
        } >&2
        return 2
    fi

    {
        if [ "$holder_live" -eq 1 ]; then
            echo "queue-lock: held (FRESH) by session=$o_session host=$o_host started=$o_started heartbeat=$o_heartbeat (age ${age}s >= ttl ${ttl}s, but the holder is LIVE: transcript written ${_QL_LIVE_AGE}s ago)"
        elif [ "$stale" -eq 1 ]; then
            echo "queue-lock: held (STALE) by session=$o_session host=$o_host started=$o_started heartbeat=$o_heartbeat (age ${age}s >= ttl ${ttl}s) -- its owner is not provably dead, and a lock is never taken by age"
        else
            echo "queue-lock: held (FRESH) by session=$o_session host=$o_host started=$o_started heartbeat=$o_heartbeat (age ${age}s < ttl ${ttl}s)"
        fi
        echo "Work is owned elsewhere. Pick a different queue, or override with QUEUE_LOCK_TAKEOVER=1."
    } >&2
    return 2
}

queue_lock_heartbeat() {
    local ho="${1:-}" session="${2:-}"
    if [ -z "$ho" ]; then
        _ql_usage >&2
        return 1
    fi
    local lockdir ho_raw="$ho"
    _ql_enter "$ho" "queue-lock: could not resolve handover root" || return 1
    lockdir="$_QL_LOCKDIR"
    ho="$_QL_DOC"
    if [ -z "$session" ]; then
        session=$(_ql_token_recall "$ho") || session=$(_ql_token_recall "$ho_raw") || session=""
    fi
    if [ -z "$session" ]; then
        {
            echo "queue-lock: heartbeat requires the session token printed by acquire (release-token: \`<token>\`)"
            echo "usage: queue-lock.sh heartbeat <handover-path> <session-token>"
            if [ -f "$lockdir/owner.json" ]; then
                echo "current holder:"
                cat "$lockdir/owner.json"
            else
                echo "current holder: (no lock currently held)"
            fi
        } >&2
        return 2
    fi
    if ! _ql_owner_matches "$lockdir" "$session"; then
        local hb_found hb_rc
        if hb_found=$(_ql_search_roots "$ho" "$session"); then
            lockdir="$hb_found"
        else
            hb_found=$(_ql_find_owned "$ho" "$session"); hb_rc=$?
            if [ "$hb_rc" -eq 0 ]; then
                lockdir="$hb_found"
            elif [ "$hb_rc" -eq 2 ]; then
                return 2
            elif [ ! -d "$lockdir" ] || [ ! -f "$lockdir/owner.json" ]; then
                echo "queue-lock: no lock held for this queue -- nothing to heartbeat" >&2
                return 2
            fi
        fi
    fi
    local o_session o_host o_started hb_gen hb_arbiter hb_rc
    hb_gen=$(_ql_read_gen "$lockdir")
    hb_arbiter=$(_ql_read_arbiter "$lockdir")
    o_session=$(_ql_json_field "$lockdir/owner.json" session)
    o_host=$(_ql_json_field "$lockdir/owner.json" host)
    o_started=$(_ql_json_field "$lockdir/owner.json" started)
    if ! _ql_token_matches "$session" "$o_session"; then
        echo "queue-lock: heartbeat refused -- held by session=$o_session, not '$session'" >&2
        return 2
    fi
    session="$o_session"
    local hb_prev_age hb_ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$hb_ttl" in ''|*[!0-9]*) hb_ttl=21600 ;; esac
    hb_prev_age=$(_ql_hb_age "$lockdir")
    _ql_test_pause heartbeat-verified
    if [ -z "$hb_gen" ] && [ -z "$hb_arbiter" ]; then
        echo "queue-lock: heartbeat refused -- the lock has no generation or owner arbiter to verify; nothing was written" >&2
        return 2
    fi
    _ql_with_queue_mutation bounded _ql_write_owner "$lockdir" "$o_session" "$o_host" "$ho" "$o_started" "$(_ql_now_iso)" "$hb_gen" "$hb_arbiter"
    hb_rc=$?
    if [ "$hb_rc" -eq 4 ]; then
        echo "queue-lock: heartbeat refused -- another queue update is in progress; nothing was written" >&2
        return 2
    fi
    if [ "$hb_rc" -eq 3 ]; then
        echo "queue-lock: heartbeat refused -- the lock was taken over after this heartbeat verified it (ownership changed; now held by session=$(_ql_json_field "$lockdir/owner.json" session)); nothing was written" >&2
        return 2
    fi
    if [ "$hb_rc" -ne 0 ]; then
        echo "queue-lock: heartbeat FAILED -- owner.json could not be rewritten atomically (the previous heartbeat stays in effect)" >&2
        return 1
    fi
    _ql_warn_aging "$hb_prev_age" "$hb_ttl" "it was AGING until this refresh; heartbeat more often on long sessions (the PostToolUse self-heartbeat hook does this; operator: wire the self-heartbeat hook VM-first (wire-session-telemetry-hooks.mjs --on rewrites settings.json); never from a worker)"
    return 0
}

_ql_write_liveness() {
    local lk="$1" tr="$2" want have tmp
    [ -n "$tr" ] && [ -d "$lk" ] || return 0
    want=$(printf 'host=%s\ntranscript=%s\n' "$(_ql_hostname)" "$tr")
    have=$(cat "$lk/liveness" 2>/dev/null) || have=""
    [ "$want" = "$have" ] && return 0
    tmp="$lk/liveness.tmp.$$"
    if printf '%s\n' "$want" 2>/dev/null > "$tmp" && [ "$(_ql_read_gen "$lk")" = "${_QL_VERIFIED_GEN-none}" ]; then
        # prim-ok: hooks source this file and hook-integrity cannot resolve lib/prim.sh's dynamic source, so it stays off prim.sh
        mv -f "$tmp" "$lk/liveness" 2>/dev/null || rm -f "$tmp" 2>/dev/null
    else
        rm -f "$tmp" 2>/dev/null
    fi
    return 0
}

_ql_acquire_liveness() {
    local sid="${CLAUDE_CODE_SESSION_ID:-}" cand
    [ -n "$sid" ] || return 0
    case "$sid" in *[!A-Za-z0-9_-]*) return 0 ;; esac
    for cand in "${CLAUDE_CONFIG_DIR:-${HOME:-/nonexistent}/.claude}"/projects/*/"$sid".jsonl; do
        [ -f "$cand" ] || continue
        _ql_owner_matches "$1" "$2" || return 0
        _ql_write_liveness "$1" "$cand"
        break
    done
    return 0
}

_ql_register_owner() {
    if [ "${QUEUE_LOCK_ON_BEHALF:-}" = "1" ]; then
        echo "queue-lock: acquired on behalf of another session: not registered for this session's self-heartbeat; the owner binds it with 'queue-lock.sh adopt <handover-path> <token>'" >&2
        return 0
    fi
    _ql_token_persist "$1" "$2" "$3" || true
    _ql_acquire_liveness "$3" "$2"
}

queue_lock_adopt() {
    local ho="${1:-}" session="${2:-}" lockdir o_session
    if [ -z "$ho" ] || [ -z "$session" ]; then
        echo "usage: queue-lock.sh adopt <handover-path> <session-token>" >&2
        return 1
    fi
    _ql_enter "$ho" "queue-lock: could not resolve handover root" || return 1
    lockdir="$_QL_LOCKDIR"
    ho="$_QL_DOC"
    if ! _ql_session_scope >/dev/null 2>&1; then
        echo "queue-lock: adopt needs a session scope (CLAUDE_CODE_SESSION_ID or QUEUE_LOCK_SESSION_SCOPE); nothing registered" >&2
        return 2
    fi
    o_session=""
    [ -f "$lockdir/owner.json" ] && o_session=$(_ql_json_field "$lockdir/owner.json" session)
    if [ -z "$o_session" ] || ! _ql_token_matches "$session" "$o_session"; then
        echo "queue-lock: adopt refused -- no lock for this queue is held by that token; nothing registered" >&2
        return 2
    fi
    _ql_test_pause adopt-verified
    if ! _ql_token_persist "$ho" "$o_session" "$lockdir"; then
        _ql_token_forget "$ho" "$o_session"
        echo "queue-lock: adopt failed -- the registration could not be written (token dir unusable or not writable); nothing registered" >&2
        return 1
    fi
    if ! _ql_owner_matches "$lockdir" "$o_session"; then
        _ql_token_forget "$ho" "$o_session"
        echo "queue-lock: adopt refused -- the lock changed hands while adopting; nothing registered" >&2
        return 2
    fi
    _ql_acquire_liveness "$lockdir" "$o_session"
    echo "queue-lock: adopted (session=$o_session): this session's self-heartbeat now keeps it fresh"
}

queue_lock_self_heartbeat() {
    local raw="" session_id="" transcript="" dir sdir sidecar doc lk tokfile token
    local iv="${QUEUE_LOCK_SELF_HEARTBEAT_SECONDS:-300}" age root
    case "$iv" in ''|*[!0-9]*) iv=300 ;; esac
    [ -t 0 ] || raw=$(cat 2>/dev/null) || raw=""
    if [ -n "$raw" ]; then
        _hp_json_field "$raw" session_id; session_id="$_HP_FIELD"
        _hp_json_field "$raw" transcript_path; transcript="$_HP_FIELD"
    fi
    if ! _ql_session_scope >/dev/null 2>&1; then
        [ -n "$session_id" ] || return 0
        QUEUE_LOCK_SESSION_SCOPE="$session_id"
        export QUEUE_LOCK_SESSION_SCOPE
    fi
    _ql_session_scope >/dev/null 2>&1 || return 0
    dir=$(_ql_token_dir)
    _ql_token_dir_ensure "$dir" || return 0
    sdir=$(_ql_sidecar_dir) || return 0
    [ -d "$sdir" ] || return 0
    for sidecar in "$sdir"/*.doc; do
        [ -f "$sidecar" ] || continue
        doc=""; lk=""
        { IFS= read -r doc; IFS= read -r lk; } < "$sidecar" 2>/dev/null
        [ -n "$doc" ] || continue
        [ -n "$lk" ] || continue
        tokfile="$dir/${sidecar##*/}"
        tokfile="${tokfile%.doc}"
        if [ ! -d "$lk" ]; then
            [ -d "${lk%/*}" ] && rm -f "$sidecar" "$tokfile" 2>/dev/null
            continue
        fi
        token=""
        IFS= read -r token < "$tokfile" 2>/dev/null
        [ -n "$token" ] || continue
        _ql_owner_matches "$lk" "$token" || continue
        [ -z "$transcript" ] || _ql_write_liveness "$lk" "$transcript"
        age=$(_ql_hb_age "$lk")
        case "$age" in
            ''|*[!0-9]*) ;;
            *) [ "$age" -lt "$iv" ] && continue ;;
        esac
        root=$(dirname "$(dirname "$(dirname "$lk")")")
        ( HANDOVER_DIR="$root"; export HANDOVER_DIR; queue_lock_heartbeat "$doc" "$token" ) >/dev/null 2>&1
    done
    return 0
}

_ql_operand_is_token() {
    local op
    op="$(_ql_strip_backticks "$1")"
    case "$op" in */*|*\\*|*.md) return 1 ;; esac
    case "$op" in
        *-pid[0-9]*) case "${op##*-pid}" in *[!0-9]*) return 1 ;; esac ;;
        ????????-????-????-????-????????????) case "$op" in *[!0-9a-fA-F-]*) return 1 ;; esac ;;
        *) return 1 ;;
    esac
    [ -e "$op" ] && return 1
    [ -e "$op.md" ] && return 1
    [ -z "$(_ql_find_doc "$op")" ]
}

queue_lock_release() {
    local ho="${1:-}" session="${2:-}"
    if [ -z "$ho" ]; then
        _ql_usage >&2
        return 1
    fi
    if _ql_operand_is_token "$ho"; then
        echo "queue-lock: release takes <handover-path> <session-token>; '$ho' is a session token, not a handover path" >&2
        _ql_usage >&2
        return 1
    fi
    local lockdir ho_raw="$ho"
    _ql_enter "$ho" "queue-lock: could not resolve handover root" || return 1
    lockdir="$_QL_LOCKDIR"
    ho="$_QL_DOC"
    if [ "${QUEUE_LOCK_FORCE_RELEASE:-}" = "1" ]; then
        if [ ! -d "$lockdir" ]; then
            return 0
        fi
        local f_claim_token="release-pid$$-r$RANDOM" f_prev_traps="" f_rc=0
        f_prev_traps=$(trap -p EXIT INT TERM HUP)
        _QL_FORCE_ABORT=""
        _QL_FORCE_PREV="$f_prev_traps" _QL_FORCE_PREV_EXIT=$(trap -p EXIT) _QL_FORCE_PREV_INT=$(trap -p INT)
        _QL_FORCE_CLAIM="${lockdir}.claim" _QL_FORCE_TOKEN="$f_claim_token"
        trap '_ql_force_on_exit' EXIT
        trap '_ql_force_on_signal INT' INT
        trap '_ql_force_on_signal TERM' TERM
        trap '_ql_force_on_signal HUP' HUP
        _ql_release_claim_take "$lockdir" "$f_claim_token" || f_rc=$?
        if [ "$f_rc" -ne 0 ]; then
            _ql_force_trap_reset "$f_prev_traps"
            return "$f_rc"
        fi
        local f_session f_host
        f_session=$(_ql_json_field "$lockdir/owner.json" session)
        f_host=$(_ql_json_field "$lockdir/owner.json" host)
        local f_doc="" f_raw="" f_ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
        case "$f_ttl" in ''|*[!0-9]*) f_ttl=21600 ;; esac
        if _ql_owner_provably_dead "$lockdir" "$f_ttl"; then
            f_doc=$(_ql_json_field "$lockdir/owner.json" handover)
            f_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || f_raw=""  # swallow-ok: an unreadable owner.json leaves f_raw empty, so the re-check below writes no HALTED
        fi
        _ql_test_pause forced-proved
        [ -z "$_QL_FORCE_ABORT" ] || return "$_QL_FORCE_ABORT"
        [ "$(cat "$lockdir/owner.json" 2>/dev/null)" = "$f_raw" ] || f_doc=""  # swallow-ok: an unreadable owner.json differs from f_raw, so no HALTED is written
        _ql_halted_marker "$f_doc" "$f_session" "a forced release (QUEUE_LOCK_FORCE_RELEASE=1)"
        [ -z "$_QL_FORCE_ABORT" ] || return "$_QL_FORCE_ABORT"
        _ql_release_remove "$lockdir" "" "" 1 "$f_claim_token" || f_rc=$?
        _ql_force_trap_reset "$f_prev_traps"
        [ "$f_rc" -eq 0 ] || return "$f_rc"
        printf '%s FORCED RELEASE of session=%s host=%s lock=%s (QUEUE_LOCK_FORCE_RELEASE=1, by pid=%s on host=%s)\n' \
            "$(_ql_now_iso)" "${f_session:-unknown}" "${f_host:-unknown}" "$lockdir" "$$" "$(_ql_hostname)" \
            >> "$(dirname "$lockdir")/takeovers.log" 2>/dev/null || true
        echo "WARN queue-lock: FORCED release of session=${f_session:-unknown} host=${f_host:-unknown} (QUEUE_LOCK_FORCE_RELEASE=1) -- logged to $(dirname "$lockdir")/takeovers.log" >&2
        return 0
    fi
    if [ -z "$session" ]; then
        session=$(_ql_token_recall "$ho") || session=$(_ql_token_recall "$ho_raw") || session=""
    fi
    if [ -z "$session" ]; then
        {
            echo "queue-lock: release requires the session token printed by acquire (release-token: \`<token>\`)"
            echo "usage: queue-lock.sh release <handover-path> <session-token>"
            if [ -f "$lockdir/owner.json" ]; then
                echo "current holder:"
                cat "$lockdir/owner.json"
            else
                echo "current holder: (no lock currently held)"
            fi
            echo "emergency override (token lost): QUEUE_LOCK_FORCE_RELEASE=1 queue-lock.sh release <handover-path>"
        } >&2
        return 2
    fi
    if ! _ql_owner_matches "$lockdir" "$session"; then
        local rel_found rel_rc
        if rel_found=$(_ql_search_roots "$ho" "$session"); then
            lockdir="$rel_found"
        else
            rel_found=$(_ql_find_owned "$ho" "$session"); rel_rc=$?
            if [ "$rel_rc" -eq 0 ]; then
                lockdir="$rel_found"
            elif [ "$rel_rc" -eq 2 ]; then
                return 2
            elif [ ! -d "$lockdir" ]; then
                local rel_other
                rel_other=$(_ql_scan_locks "$ho" | sed -n 1p)
                if [ -n "$rel_other" ] && [ -f "$rel_other/owner.json" ]; then
                    echo "queue-lock: release refused -- held by session=$(_ql_json_field "$rel_other/owner.json" session), not '$session' (recorded under a non-canonical key: $rel_other; nothing was released)" >&2
                    return 2
                fi
                {
                    echo "queue-lock: no lock held for this queue in any known handover root -- nothing was released"
                    echo "searched: $(_ql_lock_roots | tr '\n' ' ')"
                    echo "If a lock IS held elsewhere, re-run with the acquiring root exported: HANDOVER_DIR=<root> queue-lock.sh release <handover-path> <token>"
                } >&2
                return 3
            fi
        fi
    fi
    local rel_gen rel_arbiter o_session=""
    rel_gen=$(_ql_read_gen "$lockdir")
    rel_arbiter=$(_ql_read_arbiter "$lockdir")
    if [ -f "$lockdir/owner.json" ]; then
        o_session=$(_ql_json_field "$lockdir/owner.json" session)
    fi
    local rel_holder="${o_session:-$rel_arbiter}"
    if [ -z "$rel_holder" ]; then
        echo "queue-lock: release refused -- no readable owner; ownership cannot be verified (QUEUE_LOCK_FORCE_RELEASE=1 for manual cleanup after stopping contenders); nothing was released" >&2
        return 2
    fi
    if ! _ql_token_matches "$session" "$rel_holder"; then
        echo "queue-lock: release refused -- held by session=$rel_holder, not '$session' (QUEUE_LOCK_FORCE_RELEASE=1 to force)" >&2
        return 2
    fi
    session="$rel_holder"
    local rel_age rel_ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$rel_ttl" in ''|*[!0-9]*) rel_ttl=21600 ;; esac
    rel_age=$(_ql_hb_age "$lockdir")
    _ql_test_pause release-verified
    _ql_release_remove "$lockdir" "$rel_gen" "$rel_arbiter" || return "$?"
    _ql_warn_aging "$rel_age" "$rel_ttl" "the lock was AGING when released: the worker outran half its TTL without a heartbeat (operator: wire the self-heartbeat hook VM-first (wire-session-telemetry-hooks.mjs --on rewrites settings.json); never from a worker)"
    _ql_token_forget "$ho" "$session"
    [ "$ho_raw" = "$ho" ] || _ql_token_forget "$ho_raw" "$session"
    _ql_emit_close_evidence
    return 0
}

queue_lock_status() {
    local ho="${1:-}"
    if [ "$ho" = "--sweep" ]; then
        shift
        _QL_SW_REAP=0
        if [ "${1:-}" = "--reap-dead" ]; then
            _QL_SW_REAP=1
            shift
        fi
        if [ "$#" -gt 1 ]; then
            echo "queue-lock: status --sweep takes at most one <handover-dir> operand (got $#) -- quote a path containing spaces" >&2
            _ql_usage >&2
            return 1
        fi
        queue_lock_status_sweep "${1:-}"
        return $?
    fi
    if [ "$#" -gt 1 ]; then
        echo "queue-lock: status takes exactly one <handover-path> operand (got $#) -- quote a path containing spaces" >&2
        _ql_usage >&2
        return 1
    fi
    if [ -z "$ho" ]; then
        _ql_usage >&2
        return 1
    fi
    if _ql_operand_is_token "$ho"; then
        echo "queue-lock: status takes a <handover-path>; '$ho' is a session token, not a handover path" >&2
        _ql_usage >&2
        return 1
    fi
    local lockdir ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    _ql_enter "$ho" "queue-lock: could not resolve handover root" || return 1
    lockdir="$_QL_LOCKDIR"
    ho="$_QL_DOC"
    if [ ! -d "$lockdir" ]; then
        local legacy_lk
        legacy_lk=$(_ql_scan_pick "$ho")
        if [ -z "$legacy_lk" ]; then
            local namesake
            namesake=$(_ql_scan_namesakes "$ho" | head -n 1)
            if [ -n "$namesake" ]; then
                echo "held -- UNVERIFIED lock: $namesake is named for this doc but records $(_ql_json_field "$namesake/owner.json" handover 2>/dev/null || true), which does not resolve here -- not reported free; check its owner by hand before treating the doc as free"
                return 11
            fi
            echo "free"
            return 0
        fi
        echo "WARN queue-lock: the lock for this doc is keyed at $legacy_lk, not at its canonical key $lockdir (a mis-keyed lock) -- reporting it; nothing is moved" >&2
        lockdir="$legacy_lk"
    elif ! _ql_lock_is_fresh "$lockdir"; then
        local legacy_fresh
        legacy_fresh=$(_ql_scan_pick "$ho" "$lockdir")
        if [ -n "$legacy_fresh" ] && _ql_lock_is_fresh "$legacy_fresh"; then
            echo "WARN queue-lock: the canonical lock $lockdir is STALE but a FRESH lock for this doc is keyed at $legacy_fresh (a mis-keyed lock) -- reporting it; nothing is moved" >&2
            lockdir="$legacy_fresh"
        elif [ -n "$legacy_fresh" ] && _ql_owner_provably_dead "$lockdir" "$ttl" && ! _ql_owner_provably_dead "$legacy_fresh" "$ttl"; then
            echo "WARN queue-lock: the owner of the canonical lock $lockdir is dead but a lock whose owner is not proven dead is keyed at $legacy_fresh (a mis-keyed lock) -- reporting it; nothing is moved" >&2
            lockdir="$legacy_fresh"
        fi
    fi
    if [ ! -f "$lockdir/owner.json" ]; then
        echo "held -- CORRUPT lock dir (owner.json missing/unreadable): $lockdir"
        echo "manual cleanup once verified dead: rm -rf '$lockdir'"
        return 11
    fi
    cat "$lockdir/owner.json"
    if _ql_gen_unreadable "$lockdir"; then
        echo "WARN queue-lock: this lock's generation file ($lockdir/gen) is unreadable (permissions?) -- every takeover attempt will be refused as if the lock changed hands, even when it did not; recover with QUEUE_LOCK_FORCE_RELEASE=1 queue-lock.sh release '$ho'" >&2
    fi
    local o_heartbeat hb_epoch now_epoch age=-1 stale=0
    o_heartbeat=$(_ql_json_field "$lockdir/owner.json" heartbeat)
    hb_epoch=$(_ql_epoch_of_iso "$o_heartbeat")
    now_epoch=$(_ql_now_epoch)
    if [ -n "$hb_epoch" ] && [ -n "$now_epoch" ]; then
        age=$(( now_epoch - hb_epoch ))
        [ "$age" -lt 0 ] && age=0
        [ "$age" -ge "$ttl" ] && stale=1
    else
        echo "WARN queue-lock: could not parse heartbeat '$o_heartbeat' -- treating as FRESH (fail-closed on unparsable timestamps)" >&2
    fi
    if [ "$stale" -eq 1 ] && _ql_holder_live "$lockdir" "$ttl"; then
        stale=0
        echo "WARN queue-lock: heartbeat age ${age}s is past the TTL (${ttl}s) but the holder's transcript on this host was written ${_QL_LIVE_AGE}s ago -- the holder is LIVE, reporting FRESH" >&2
    fi
    if [ "$stale" -eq 1 ] && _ql_owner_provably_dead "$lockdir" "$ttl"; then
        echo "status: STALE-DEAD (age ${age}s >= ttl ${ttl}s; owner pid gone, no live claude session names this doc)"
        return 12
    fi
    if [ "$stale" -eq 1 ]; then
        echo "status: STALE (age ${age}s >= ttl ${ttl}s)"
        return 12
    fi
    _ql_warn_aging "$age" "$ttl"
    local idle_warn
    idle_warn=$(_ql_idle_warn_threshold)
    if [ "$age" -ge 0 ] && [ "$age" -ge "$idle_warn" ]; then
        echo "WARN queue-lock: heartbeat age ${age}s exceeds idle-warn threshold (${idle_warn}s) -- possibly stuck on a prompt if the session is still listed in ListAgents (docs/internals/environment-gotchas.md)" >&2
    fi
    echo "status: FRESH"
    return 11
}

_QL_SWEEP_CORRUPT_GRACE_SECS=5

_ql_sweep_field() {
    local v
    v=$(printf '%s' "$1" | tr -c 'A-Za-z0-9_.:@+-' '_')
    printf '%.200s' "$v"
}

_ql_sweep_path() {
    local v
    v=$(printf '%s' "$1" | tr -c 'A-Za-z0-9_.:@+/-' '_')
    printf '%.300s' "$v"
}

queue_lock_status_sweep() {
    local root="${1:-}" r
    _QL_SW_FOUND=0
    _QL_SW_FLAGGED=0
    if [ -n "$root" ]; then
        echo "sweep: read only $root (explicit root operand; locks under other handover roots are not listed -- omit the operand for a sweep of every known root)" >&2
        _ql_sweep_one_root "$root" ""
    else
        if ! root=$(handover_root_ensure 2>/dev/null); then
            echo "queue-lock: could not resolve handover root (HANDOVER_DIR unset and no inline handovers/ dir?)" >&2
            return 1
        fi
        _ql_sweep_one_root "$root" ""
        while IFS= read -r r; do
            [ -n "$r" ] || continue
            [ "$r" = "$root" ] && continue
            _ql_sweep_one_root "$r" " root=$(_ql_sweep_path "$r")"
        done <<EOF
$(_ql_lock_roots)
EOF
    fi
    if [ "$_QL_SW_FOUND" -eq 0 ]; then
        echo "sweep: no held locks"
        return 0
    fi
    if [ "$_QL_SW_FLAGGED" -eq 1 ]; then
        return 20
    fi
    return 0
}

_QL_SW_FOUND=0
_QL_SW_FLAGGED=0
_ql_sweep_one_root() {
    local root="$1" sfx="$2"
    local qdir="$root/.locks/queue"
    [ -d "$qdir" ] || return 0
    local idle_warn now_epoch ttl="${QUEUE_LOCK_TTL_SECONDS:-21600}"
    case "$ttl" in ''|*[!0-9]*) ttl=21600 ;; esac
    idle_warn=$(_ql_idle_warn_threshold)
    now_epoch=$(_ql_now_epoch)
    local found=0 flagged=0 lockdir slug
    for lockdir in "$qdir"/*.lock; do
        [ -d "$lockdir" ] || continue
        found=1
        slug=$(basename "$lockdir" .lock)
        slug=$(_ql_sweep_field "$slug")
        if [ ! -f "$lockdir/owner.json" ]; then
            local dir_mtime="" dir_age=0 mtime_ok=0
            dir_mtime=$(py_armor_mtime "$lockdir" 2>/dev/null) || dir_mtime=""
            if [ -n "$dir_mtime" ] && [ -n "$now_epoch" ]; then
                dir_age=$(( now_epoch - dir_mtime ))
                [ "$dir_age" -lt 0 ] && dir_age=0
                mtime_ok=1
            fi
            if [ "$mtime_ok" -eq 1 ] && [ "$dir_age" -lt "$_QL_SWEEP_CORRUPT_GRACE_SECS" ]; then
                echo "slug=$slug status=INDETERMINATE reason=owner.json-missing-recent age=${dir_age}s$sfx"
            else
                echo "slug=$slug status=CORRUPT reason=owner.json-missing$sfx"
                flagged=1
            fi
            continue
        fi
        local o_raw o_gen o_session o_host o_heartbeat hb_epoch age
        o_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || o_raw=""
        o_gen=$(_ql_read_gen "$lockdir")
        o_session=$(_ql_json_field_str "$o_raw" session)
        o_host=$(_ql_json_field_str "$o_raw" host)
        o_heartbeat=$(_ql_json_field_str "$o_raw" heartbeat)
        o_session=$(_ql_sweep_field "$o_session")
        o_host=$(_ql_sweep_field "$o_host")
        if [ -z "$o_session" ] && [ -z "$o_host" ] && [ -z "$o_heartbeat" ]; then
            echo "slug=$slug status=CORRUPT reason=owner.json-unparsable$sfx"
            flagged=1
            continue
        fi
        age=-1
        if [ -n "$o_heartbeat" ]; then
            hb_epoch=$(_ql_epoch_of_iso "$o_heartbeat")
            if [ -n "$hb_epoch" ] && [ -n "$now_epoch" ]; then
                age=$(( now_epoch - hb_epoch ))
                [ "$age" -lt 0 ] && age=0
            fi
        fi
        if [ "$age" -ge 0 ] && [ "$age" -ge "$ttl" ] && _ql_owner_provably_dead "$lockdir" "$ttl"; then
            if [ "${_QL_SW_REAP:-0}" -eq 1 ]; then
                local rclaim="${lockdir}.claim" rtoken="reap-pid$$-r$RANDOM" rclaim_rc=0
                _ql_with_queue_mutation bounded _ql_claim_take "$lockdir" "$rtoken" || rclaim_rc=$?
                if [ "$rclaim_rc" -ne 0 ]; then
                    local reap_reason
                    case "$rclaim_rc" in
                        2) reap_reason='skipped-claimed' ;;
                        4) reap_reason='skipped-busy' ;;
                        *) reap_reason='failed-queue-lock' ;;
                    esac
                    echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=$reap_reason$sfx"
                    flagged=1
                elif [ "$(cat "$lockdir/owner.json" 2>/dev/null)" != "$o_raw" ]; then
                    _ql_takeover_claim_release "$rclaim" "$rtoken" || true
                    echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=skipped-changed$sfx"
                    flagged=1
                elif ! : >> "$qdir/takeovers.log" 2>/dev/null; then
                    _ql_takeover_claim_release "$rclaim" "$rtoken" || true
                    echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=failed-log-unwritable$sfx"
                    flagged=1
                else
                    local remove_rc=0 skipped=""
                    _ql_with_queue_mutation bounded _ql_takeover_remove_if_unchanged "$lockdir" "$o_raw" "$o_gen" "$rtoken" || remove_rc=$?
                    _ql_takeover_claim_release "$rclaim" "$rtoken" || true
                    case "$remove_rc" in
                        2) skipped="skipped-changed" ;;
                        4) skipped="skipped-busy" ;;
                    esac
                    if [ -n "$skipped" ]; then
                        echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=$skipped$sfx"
                        flagged=1
                    elif [ "$remove_rc" -ne 0 ]; then
                        printf '%s REAP-FAILED STALE-DEAD session=%s host=%s lock=%s age=%ss (status --sweep --reap-dead, by pid=%s)\n' \
                            "$(_ql_now_iso)" "${o_session:-unknown}" "${o_host:-unknown}" "$lockdir" "$age" "$$" \
                            >> "$qdir/takeovers.log" 2>/dev/null || true
                        echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=failed$sfx"
                        flagged=1
                    else
                        printf '%s REAPED STALE-DEAD session=%s host=%s lock=%s age=%ss (status --sweep --reap-dead, by pid=%s)\n' \
                            "$(_ql_now_iso)" "${o_session:-unknown}" "${o_host:-unknown}" "$lockdir" "$age" "$$" \
                            >> "$qdir/takeovers.log" 2>/dev/null || true
                        echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD reap=released$sfx"
                        _ql_halted_marker "$(_ql_json_field_str "$o_raw" handover)" "$o_session" "status --sweep --reap-dead"
                    fi
                fi
            else
                echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=STALE-DEAD$sfx"
                flagged=1
            fi
        elif [ "$age" -ge 0 ] && [ "$age" -ge "$idle_warn" ]; then
            echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=IDLE-HELD?$sfx"
            flagged=1
        elif [ "$age" -ge 0 ]; then
            echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=${age}s status=OK$sfx"
        else
            echo "slug=$slug session=${o_session:-unknown} host=${o_host:-unknown} age=unknown status=UNKNOWN$sfx"
            flagged=1
        fi
    done
    [ "$found" -eq 1 ] && _QL_SW_FOUND=1
    [ "$flagged" -eq 1 ] && _QL_SW_FLAGGED=1
    return 0
}

_ql_doc_worktree_changes() {
    local doc="$1" cwd base
    [ -f "$doc" ] || return 0
    cwd=$(sed -n '1,/^---$/{s/^resume_cwd:[[:space:]]*//p;}' "$doc" 2>/dev/null | sed -n '1p')
    [ -n "$cwd" ] && [ -d "$cwd" ] || return 0
    git_clean -C "$cwd" rev-parse --git-dir >/dev/null 2>&1 || return 0
    base=$(git_clean -C "$cwd" merge-base HEAD origin/main 2>/dev/null || git_clean -C "$cwd" merge-base HEAD main 2>/dev/null) || base=""
    {
        [ -n "$base" ] && git_clean -C "$cwd" diff --name-only "$base" HEAD 2>/dev/null
        git_clean -C "$cwd" status --porcelain -uall 2>/dev/null | sed 's/^...//'
    } | sort -u
}

_ql_doc_repo_id() {
    local doc="$1" cwd
    [ -f "$doc" ] || return 0
    cwd=$(sed -n '1,/^---$/{s/^resume_cwd:[[:space:]]*//p;}' "$doc" 2>/dev/null | sed -n '1p')
    [ -n "$cwd" ] && [ -d "$cwd" ] || return 0
    git_clean -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true
}

queue_lock_preflight() {
    local ho="${1:-}"
    if [ -z "$ho" ]; then
        _ql_usage >&2
        return 1
    fi
    shift
    local roots r mine other_files hits=0 lockdir o_raw o_doc o_session slug f
    _ql_enter "$ho" "queue-lock: could not resolve handover root" || return 1
    local own_doc="$_QL_DOC" my_repo o_repo
    my_repo=$(_ql_doc_repo_id "$own_doc")
    mine=$({ for f in "$@"; do printf '%s\n' "$f"; done; _ql_doc_worktree_changes "$own_doc"; } | sort -u)
    [ -n "$mine" ] || { echo "preflight: no files declared and none changed in this session's checkout"; return 0; }
    roots=$({ handover_root_ensure 2>/dev/null; _ql_lock_roots; } | awk 'NF && !seen[$0]++')
    while IFS= read -r r; do
        [ -n "$r" ] && [ -d "$r/.locks/queue" ] || continue
        for lockdir in "$r"/.locks/queue/*.lock; do
            [ -f "$lockdir/owner.json" ] || continue
            o_raw=$(cat "$lockdir/owner.json" 2>/dev/null) || continue
            o_doc=$(_ql_json_field_str "$o_raw" handover)
            o_session=$(_ql_json_field_str "$o_raw" session)
            [ -n "$o_doc" ] && [ "$o_doc" != "$own_doc" ] || continue
            _ql_owner_provably_dead "$lockdir" "${QUEUE_LOCK_TTL_SECONDS:-21600}" && continue
            o_repo=$(_ql_doc_repo_id "$o_doc")
            [ -z "$my_repo" ] || [ -z "$o_repo" ] || [ "$my_repo" = "$o_repo" ] || continue
            slug=$(_ql_sweep_field "$(basename "$lockdir" .lock)")
            other_files=$(_ql_doc_worktree_changes "$o_doc")
            [ -n "$other_files" ] || continue
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                if grep -qxF -- "$f" < <(printf '%s\n' "$other_files"); then
                    echo "COLLISION file=$(_ql_sweep_path "$f") slug=$slug session=$(_ql_sweep_field "$o_session")"
                    hits=1
                fi
            done <<EOF
$mine
EOF
        done
    done <<EOF
$roots
EOF
    [ "$hits" -eq 0 ] || return 20
    return 0
}

queue_lock_slugs() {
    local root="${1:-}" p
    if [ -z "$root" ] || [ $# -lt 2 ]; then
        echo "queue-lock: slugs needs <root> and at least one <path>" >&2
        return 1
    fi
    shift
    root="${root%/}"
    for p in "$@"; do
        printf '%s\t%s\n' "$(_ql_slug_for_root "$p" "$root")" "$p"
    done
}

_ql_main() {
    local verb="${1:-}"
    if [ -n "$verb" ]; then
        shift
    fi
    case "$verb" in
        acquire)   queue_lock_acquire "$@" ;;
        heartbeat) queue_lock_heartbeat "$@" ;;
        adopt)     queue_lock_adopt "$@" ;;
        release)   queue_lock_release "$@" ;;
        status)    queue_lock_status "$@" ;;
        preflight) queue_lock_preflight "$@" ;;
        slugs)     queue_lock_slugs "$@" ;;
        self-heartbeat) queue_lock_self_heartbeat 2>/dev/null; return 0 ;;
        *)
            _ql_usage >&2
            return 1
            ;;
    esac
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
    _ql_main "$@"
    exit $?
fi

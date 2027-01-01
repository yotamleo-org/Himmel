#!/usr/bin/env bash
# qmd-reindex.sh — deterministic qmd index refresh: `qmd update` then
# `qmd embed`, then a completeness assert.
# Exit: 0 ok, 1 usage, 2 no qmd, 3 update failed, 4 embed failed, 5 incomplete, 6 unreadable, 7 model mismatch, 8 cleanup failed, 9 embed busy, 10 switched off or fenced, 75 index busy.
set -euo pipefail

QMD_BIN=""
QMD_JS=""
DRY_RUN=0
USAGE_TRACK=0
USAGE_BEFORE=unknown
CHUNKS_TOTAL=0
NO_CLEANUP=0
ACCEPT_SIZES=0
UPDATE_COLLECTION=""
UPDATE_ARGS=(update)
INDEX_NAME=""
IDX_DESC=""
QMD_INDEX_PATH="${QMD_INDEX_PATH:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}"
export INDEX_PATH="$QMD_INDEX_PATH"
QMD_REFRESH_STAMP="${QMD_REFRESH_STAMP:-$(dirname "$QMD_INDEX_PATH")/refresh-stamp}"
QMD_REINDEX_STATE="${QMD_REINDEX_STATE:-$(dirname "$QMD_INDEX_PATH")/reindex-state}"

QMD_SENTINEL_COMPLETE='All content hashes already have embeddings'
QMD_SENTINEL_COMPLETE_TIERED='(All eligible content hashes already have embeddings|(^|[^0-9])0 eligible hashes need vectors)'
QMD_SENTINEL_DID_WORK='Embedded [0-9]+ chunks?'
QMD_SENTINEL_VERIFIED_AGAINST='qmd 2.6.3'

usage() {
    cat <<'EOF'
Usage: qmd-reindex.sh [--qmd-bin PATH] [--qmd-js PATH] [--index NAME] [--dry-run]

Refresh the qmd index across ALL configured collections: `qmd update`
(re-index changed files) then `qmd embed` (generate missing vectors),
then assert the embed actually finished.

Flags:
  --qmd-bin <PATH>  Absolute path to the qmd executable (default: resolved via
                    scripts/lib/qmd-bin.sh's preference order). Schedulers fire
                    with a minimal PATH that lacks qmd's bin dir, so the cadence
                    always passes this explicitly.
  --qmd-js <PATH>   Optional absolute script path passed as the first argument
                    to --qmd-bin, making the invocation `<bin> <js> update`.
                    This is how a bun-served qmd is pinned (`bun .../qmd.js`).
                    Requires --qmd-bin.
  --index <NAME>    Refresh the named index (qmd --index NAME), e.g. salus, instead
                    of the default one.
  --no-cleanup      Incremental run: skip the final `qmd cleanup` (the 2-hourly
                    cadence; the nightly full run keeps it).
  --update-collection <NAME>
                    Merge-scoped run (the post-merge tick): `qmd update -c NAME`, then
                    the same bare embed and completeness assert, so every pending
                    collection is embedded. Writes no refresh stamp or reindex-state
                    (the update covered one collection), leaves an earlier one alone,
                    and skips cleanup.
  --accept-sizes    Take the present number of documents in each collection as
                    normal, which ends the warning about a collection that lost
                    most of its documents. Refreshes nothing.
  --dry-run         Print what would run; execute nothing.

Exit: 0 ok | 1 usage | 2 qmd unusable | 3 update failed | 4 embed failed
      5 embed incomplete (vectors still pending)
      6 completeness assert could not read its verifier (qmd output reworded)
      7 model mismatch (index vectors from another embed model; nothing run)
      8 qmd cleanup failed (vectors complete; orphaned chunks remain)
     10 notes search switched off, maintenance marker active or unreadable, or egress refused (no qmd call made)
      9 embed BUSY (another process holds the lock after one retry)
     75 index BUSY (another qmd writer held the index past the update wait)

It takes no lock of its own and does not stop a running qmd daemon: a second run
beside it is left to qmd's own locks and ends 9 or 75.

A full refresh remembers how many documents each collection has. A collection that
had 20 or more and now has less than half is reported here, in search, at session
start and by himmel-doctor, until the documents are back or --accept-sizes is run.

Environment (defaults):
  QMD_REINDEX_BUSY_WAIT_SECS (180)     how long the update waits for a busy index
  QMD_REINDEX_EMBED_MAX_SESSIONS (4)   embed sessions of one run
  QMD_REINDEX_EMBED_MAX_SECS (7200)    time for all embed sessions together
EOF
}

run_qmd() {
    local secs
    secs=$(qmd_timeout_secs)
    if [ -n "${EMBED_CAP_SECS:-}" ] && { [ "$secs" -eq 0 ] || [ "$EMBED_CAP_SECS" -lt "$secs" ]; }; then secs="$EMBED_CAP_SECS"; fi
    if [ -n "$INDEX_NAME" ]; then set -- --index "$INDEX_NAME" "$@"; fi
    if [ -n "$QMD_JS" ]; then
        qmd_bounded "$secs" "$QMD_BIN" "$QMD_JS" "$@"
    else
        qmd_bounded "$secs" "$QMD_BIN" "$@"
    fi
}

embed_is_complete() {
    grep -qF -- "$QMD_SENTINEL_COMPLETE" <<<"$1" || grep -qE -- "$QMD_SENTINEL_COMPLETE_TIERED" <<<"$1"
}

relabel_hash_count() {
    sed 's/unique hashes need vectors/unique hashes in qmd scan (not a pending chunk count)/g'
}

run_embed() {
    local out rc attempt
    for attempt in 1 2; do
        rc=0
        if [ "$attempt" -eq 2 ] && [ -n "${EMBED_CAP_SECS:-}" ]; then
            EMBED_CAP_SECS=$((EMBED_MAX_SECS - (SECONDS - EMBED_T0)))
            [ "$EMBED_CAP_SECS" -ge 1 ] || return 124
            EMBED_BUDGET_CUT=0
            if [ "$(qmd_timeout_secs)" -eq 0 ] || [ "$EMBED_CAP_SECS" -le "$(qmd_timeout_secs)" ]; then EMBED_BUDGET_CUT=1; fi
        fi
        out=$(run_qmd embed 2>&1) || rc=$?
        if grep -qF -- 'Another embed process is already running' <<<"$out"; then
            if [ "$attempt" -eq 1 ]; then
                echo "qmd-reindex: embed lock held; retrying once" >&2
                continue
            fi
            echo "ERR qmd-reindex: embed BUSY — another embed process is already running after one retry; completeness NOT verified." >&2
            return 9
        fi
        relabel_hash_count <<<"$out"
        if [ "$rc" -eq 124 ] && [ "${EMBED_BUDGET_CUT:-0}" -eq 1 ]; then return 124; fi
        [ "$rc" -eq 0 ] || return 4
        return 0
    done
}

name_holders() {
    local pid cmd out=""
    for pid in $1; do
        cmd=$(ps -o args= -p "$pid" 2>/dev/null | cut -c1-100 || true)
        out="${out:+$out, }$pid (${cmd:-gone})"
    done
    printf 'pids: %s' "$out"
}

write_lock_holder() {
    local ino
    [ -r /proc/locks ] || return 0
    ino=$(stat -c %i "$QMD_INDEX_PATH-shm" 2>/dev/null) || return 0  # gnu-ok: past the /proc/locks guard, so Linux
    [ -n "$ino" ] || return 0
    awk -v ino="$ino" '$4 == "WRITE" && $7 == 120 && $6 ~ (":" ino "$") { print $5; exit }' /proc/locks 2>/dev/null || true
}

index_holders() {
    local h="" w=""
    w=$(write_lock_holder)
    if [ -n "$w" ]; then
        printf 'write-lock holder: pid %s (%s); open by: ' "$w" "$(ps -o args= -p "$w" 2>/dev/null | cut -c1-100 || true)"
    fi
    if command -v fuser >/dev/null 2>&1; then
        h=$(fuser "$QMD_INDEX_PATH" "$QMD_INDEX_PATH-wal" "$QMD_INDEX_PATH-shm" 2>/dev/null | tr -s ' \n' ' ' || true)
        h="${h# }"; h="${h% }"
        [ -z "$h" ] || { name_holders "$h"; return 0; }
    fi
    if command -v lsof >/dev/null 2>&1; then
        h=$(lsof -t -- "$QMD_INDEX_PATH" "$QMD_INDEX_PATH-wal" "$QMD_INDEX_PATH-shm" 2>/dev/null | sort -u | tr -s ' \n' ' ' || true)
        h="${h# }"; h="${h% }"
        [ -z "$h" ] || { name_holders "$h"; return 0; }
    fi
    printf 'unknown'
}

secs_or_default() {
    case "$1" in
        ''|*[!0-9]*|??????????*)
            [ -z "$1" ] || echo "WARN qmd-reindex: ignoring invalid seconds value '$1'; using $2." >&2
            printf '%s' "$2" ;;
        *) printf '%s' "$((10#$1))" ;;
    esac
}

run_update() {
    local wait_max step waited out rc nap t0="$SECONDS"
    wait_max=$(secs_or_default "${QMD_REINDEX_BUSY_WAIT_SECS:-}" 180)
    step=$(secs_or_default "${QMD_REINDEX_BUSY_RETRY_SECS:-}" 10)
    while :; do
        rc=0
        out=$(run_qmd "${UPDATE_ARGS[@]}" 2>&1) || rc=$?
        if [ "$rc" -eq 0 ]; then
            relabel_hash_count <<<"$out"
            return 0
        fi
        relabel_hash_count <<<"$out" >&2
        [ "$rc" -ne 124 ] || return 124
        if [ "$rc" -gt 128 ] || ! qmd_output_is_busy "$out"; then return 1; fi
        waited=$((SECONDS - t0))
        if [ "$waited" -ge "$wait_max" ]; then
            echo "ERR qmd-reindex: index still busy after ${waited}s (SQLITE_BUSY); lock holder: $(index_holders)" >&2
            return 75
        fi
        nap="$step"
        [ "$nap" -ge 1 ] || nap=1
        [ "$nap" -le $((wait_max - waited)) ] || nap=$((wait_max - waited))
        echo "qmd-reindex: index busy (SQLITE_BUSY; holder: $(index_holders)); retrying in ${nap}s (waited ${waited}s of ${wait_max}s)" >&2
        sleep "$nap"
    done
}

while [ $# -gt 0 ]; do
    case "$1" in
        --qmd-bin)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR qmd-reindex: --qmd-bin requires an absolute path operand" >&2
                usage >&2
                exit 1
            fi
            QMD_BIN="$2"; shift 2 ;;
        --qmd-bin=*)
            QMD_BIN="${1#--qmd-bin=}"
            if [ -z "$QMD_BIN" ]; then
                echo "ERR qmd-reindex: --qmd-bin requires an absolute path operand" >&2
                usage >&2
                exit 1
            fi
            shift ;;
        --qmd-js)
            if [ $# -lt 2 ] || [ -z "$2" ] || [ "${2#-}" != "$2" ]; then
                echo "ERR qmd-reindex: --qmd-js requires an absolute path operand" >&2
                usage >&2
                exit 1
            fi
            QMD_JS="$2"; shift 2 ;;
        --qmd-js=*)
            QMD_JS="${1#--qmd-js=}"
            if [ -z "$QMD_JS" ]; then
                echo "ERR qmd-reindex: --qmd-js requires an absolute path operand" >&2
                usage >&2
                exit 1
            fi
            shift ;;
        --index)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "ERR qmd-reindex: --index requires an index name operand" >&2
                usage >&2
                exit 1
            fi
            INDEX_NAME="$2"; shift 2 ;;
        --index=*)
            INDEX_NAME="${1#--index=}"
            if [ -z "$INDEX_NAME" ]; then
                echo "ERR qmd-reindex: --index requires an index name operand" >&2
                usage >&2
                exit 1
            fi
            shift ;;
        --update-collection)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "ERR qmd-reindex: --update-collection requires a collection name operand" >&2
                usage >&2
                exit 1
            fi
            UPDATE_COLLECTION="$2"; shift 2 ;;
        --update-collection=*)
            UPDATE_COLLECTION="${1#--update-collection=}"
            if [ -z "$UPDATE_COLLECTION" ]; then
                echo "ERR qmd-reindex: --update-collection requires a collection name operand" >&2
                usage >&2
                exit 1
            fi
            shift ;;
        --no-cleanup) NO_CLEANUP=1; shift ;;
        --accept-sizes) ACCEPT_SIZES=1; shift ;;
        --dry-run)   DRY_RUN=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *)
            echo "ERR qmd-reindex: unknown arg: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ "$ACCEPT_SIZES" -eq 1 ] && [ -n "$UPDATE_COLLECTION" ]; then
    echo "ERR qmd-reindex: --accept-sizes covers every collection and does not go with --update-collection" >&2
    exit 1
fi

case "$UPDATE_COLLECTION" in
    '') ;;
    -*|*[!A-Za-z0-9._-]*)
        echo "ERR qmd-reindex: --update-collection takes a plain collection name ([A-Za-z0-9._-], no leading '-'), got '$UPDATE_COLLECTION'" >&2
        exit 1 ;;
    *)
        UPDATE_ARGS=(update -c "$UPDATE_COLLECTION")
        NO_CLEANUP=1 ;;
esac

case "$INDEX_NAME" in
    '') ;;
    -*|*[!A-Za-z0-9._-]*)
        echo "ERR qmd-reindex: --index takes a plain index name ([A-Za-z0-9._-], no leading '-'), got '$INDEX_NAME'" >&2
        exit 1 ;;
    *)
        IDX_DESC=" --index $INDEX_NAME"
        QMD_INDEX_PATH="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/$INDEX_NAME.sqlite"
        export INDEX_PATH="$QMD_INDEX_PATH"
        QMD_REFRESH_STAMP="$(dirname "$QMD_INDEX_PATH")/$INDEX_NAME.refresh-stamp"
        QMD_REINDEX_STATE="$(dirname "$QMD_INDEX_PATH")/$INDEX_NAME.reindex-state" ;;
esac

if [ -n "$QMD_JS" ] && [ -z "$QMD_BIN" ]; then
    echo "ERR qmd-reindex: --qmd-js requires --qmd-bin (the invocation is '<qmd-bin> <qmd-js> …')" >&2
    usage >&2
    exit 1
fi

# shellcheck source=../lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/qmd-bin.sh"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh"

if [ -z "$QMD_BIN" ]; then
    _resolved=""
    if ! _resolved=$(qmd_pinned_invocation 2>/dev/null); then
        {
            echo "ERR qmd-reindex: no usable qmd found and --qmd-bin was not given."
            echo "    Install qmd, or pass the absolute path: --qmd-bin /path/to/qmd"
        } >&2
        exit 2
    fi
    QMD_BIN=$(printf '%s\n' "$_resolved" | sed -n '1p')
    QMD_JS=$(printf '%s\n' "$_resolved" | sed -n '2p')
    unset _resolved
fi

case "$QMD_BIN" in
    /*|[A-Za-z]:[/\\]*) : ;;
    *)
        echo "ERR qmd-reindex: qmd resolved to a non-absolute path ('$QMD_BIN') — a shell function/alias or relative PATH entry cannot be used from a scheduled runner." >&2
        exit 2
        ;;
esac
if [ ! -f "$QMD_BIN" ] || [ ! -x "$QMD_BIN" ]; then
    echo "ERR qmd-reindex: qmd path '$QMD_BIN' is not an executable file." >&2
    exit 2
fi
if [ -n "$QMD_JS" ]; then
    case "$QMD_JS" in
        /*|[A-Za-z]:[/\\]*) : ;;
        *)
            echo "ERR qmd-reindex: --qmd-js is not an absolute path ('$QMD_JS') — it cannot be resolved from a scheduled runner that has cd'd elsewhere." >&2
            exit 2
            ;;
    esac
    if [ ! -f "$QMD_JS" ]; then
        echo "ERR qmd-reindex: --qmd-js path '$QMD_JS' is not a file." >&2
        exit 2
    fi
fi

stamp() { date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?'; }

write_refresh_stamp() {
    local dir tmp
    [ -z "$UPDATE_COLLECTION" ] || return 0
    dir=$(dirname "$QMD_REFRESH_STAMP")
    if ! mkdir -p "$dir" 2>/dev/null; then
        echo "WARN qmd-reindex: could not create $dir for the refresh stamp; qmd-staleness.sh will fall back to its proxy." >&2
        return 0
    fi
    tmp="$QMD_REFRESH_STAMP.tmp.$$"
    if ! printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$(date -u '+%s')" >"$tmp" 2>/dev/null; then
        echo "WARN qmd-reindex: could not write the refresh stamp; qmd-staleness.sh will fall back to its proxy." >&2
        rm -f "$tmp" "$QMD_REFRESH_STAMP" 2>/dev/null || true
        return 0
    fi
    # prim-ok: the temp is named by PID and takes the umask mode; atomic_write would reset it to 0600
    if ! mv -f "$tmp" "$QMD_REFRESH_STAMP" 2>/dev/null; then
        echo "WARN qmd-reindex: could not install the refresh stamp; qmd-staleness.sh will fall back to its proxy." >&2
        rm -f "$tmp" "$QMD_REFRESH_STAMP" 2>/dev/null || true
    fi
    return 0
}

write_reindex_state() {
    local dir tmp summary
    [ -z "$UPDATE_COLLECTION" ] || return 0
    dir=$(dirname "$QMD_REINDEX_STATE")
    mkdir -p "$dir" 2>/dev/null || return 0
    if [ "$2" = unknown ]; then summary="remaining hash count unknown"; else summary="$2 unique hashes still need vectors"; fi
    [ "$1" -eq 0 ] || summary="$summary; last provider error: $3"
    tmp="$QMD_REINDEX_STATE.tmp.$$"
    if ! printf 'ts=%s\nrc=%s\nremaining=%s\nlast_error=%s\nsummary=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1" "$2" "$3" "$summary" >"$tmp" 2>/dev/null; then
        echo "WARN qmd-reindex: could not write $QMD_REINDEX_STATE; himmel-doctor will not show the embed backlog." >&2
        rm -f "$tmp" 2>/dev/null || true
        return 0
    fi
    # prim-ok: the temp is named by PID and takes the umask mode, like the refresh stamp
    if ! mv -f "$tmp" "$QMD_REINDEX_STATE" 2>/dev/null; then
        echo "WARN qmd-reindex: could not install $QMD_REINDEX_STATE; himmel-doctor will not show the embed backlog." >&2
        rm -f "$tmp" 2>/dev/null || true
    fi
    return 0
}

record_sizes() {
    local accept="$1" base="${QMD_INDEX_PATH%.sqlite}" status rows
    status=$(run_qmd status 2>/dev/null) || return 1
    [ -e "$base.sizes" ] || : >"$base.sizes" || return 1
    [ -e "$base.shrunk" ] || : >"$base.shrunk" || return 1
    rows=$(awk -v accept="$accept" '
        part == "old" { if (split($0, f, "\t") == 2) good[f[1]] = f[2]; next }
        part == "told" { if (split($0, f, "\t") == 3) told[f[1]] = $0; next }
        /^[^[:space:]]/ { listed = ($0 ~ /^Collections/); documents = ($0 ~ /^Documents/); next }
        documents && $1 == "Total:" && $2 == "0" { empty = 1 }
        listed && $2 ~ /^\(qmd:/ { name = $1; unread[name] = 1; next }
        listed && name != "" && $1 == "Files:" && $2 ~ /^[0-9]+$/ {
            now = $2 + 0
            was = good[name] + 0
            if (accept == 0 && was >= 20 && now * 2 < was) print "shrunk\t" name "\t" was "\t" now
            else was = now
            print "size\t" name "\t" was
            delete good[name]
            delete unread[name]
            name = ""
            seen = 1
        }
        END {
            for (name in unread) {
                half = 1
                if (name in told) print "shrunk\t" told[name]
                if (name in good) print "size\t" name "\t" good[name]
                delete good[name]
            }
            for (name in good) if (accept == 0 && good[name] >= 20) {
                print "shrunk\t" name "\t" good[name] "\t0"
                print "size\t" name "\t" good[name]
            }
            exit (!(seen || empty) || (accept == 1 && half))
        }' part=old "$base.sizes" part=told "$base.shrunk" part=new - <<<"$status") || return 1
    awk -F'\t' '$1 == "size" { print $2 "\t" $3 }' <<<"$rows" | atomic_write "$base.sizes" || return 1
    awk -F'\t' '$1 == "shrunk" { print $2 "\t" $3 "\t" $4 }' <<<"$rows" | atomic_write "$base.shrunk" || return 1
    awk -F'\t' -v cmd="bash scripts/luna/qmd-reindex.sh --accept-sizes$IDX_DESC" '$1 == "shrunk" {
        printf "WARN qmd-reindex: the search collection \"%s\" had %d documents and %d at the last count. If that is intended: %s\n", $2, $3, $4, cmd
    }' <<<"$rows" >&2
}

if [ "$DRY_RUN" -eq 1 ] && [ "$ACCEPT_SIZES" -eq 1 ]; then
    echo "DRY qmd-reindex: would take the present document counts as normal (no changes made)"
    exit 0
fi
if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY qmd-reindex: would run: $(qmd_bin_desc)$IDX_DESC ${UPDATE_ARGS[*]}"
    echo "DRY qmd-reindex: would run: $(qmd_bin_desc)$IDX_DESC embed"
    echo "DRY qmd-reindex: would re-run: $(qmd_bin_desc)$IDX_DESC embed   (completeness assert; more sessions while each embeds chunks, up to the session bounds)"
    [ "$NO_CLEANUP" -eq 1 ] || echo "DRY qmd-reindex: would run: $(qmd_bin_desc)$IDX_DESC cleanup"
    echo "qmd-reindex: dry-run complete (no changes made)"
    exit 0
fi

[ ! -e "${QMD_DAEMON_OFF_FLAG:-${HOME:-}/.himmel/state/qmd-daemon.off}" ] || { echo "qmd-reindex: the notes search is switched off; nothing indexed, nothing embedded" >&2; exit 10; }  # t13b-ok: reads the operator off flag, starts nothing
echo "qmd-reindex: start $(stamp) (qmd: $(qmd_bin_desc)$IDX_DESC)"

maintenance_refuse() {
    python3 -I -c '
import os, sys
db, lock = sys.argv[1:]
canon = os.path.realpath(db)
for marker in (lock, os.path.join(os.path.dirname(db) or ".", ".maintenance.marker"), os.path.join(os.path.dirname(canon), ".maintenance.marker")):
    try:
        os.lstat(marker)
        print("ERR qmd-reindex: maintenance active (%s); index NOT refreshed, the next run retries." % marker, file=sys.stderr)
        sys.exit(10)
    except FileNotFoundError:
        pass
    except OSError:
        print("ERR qmd-reindex: cannot verify maintenance marker %s; index NOT refreshed." % marker, file=sys.stderr)
        sys.exit(10)
' "$QMD_INDEX_PATH" "${QMD_MAINTENANCE_MARKER:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/.maintenance.lock.marker}"
}
maintenance_refuse || exit 10

if [ "$ACCEPT_SIZES" -eq 1 ]; then
    if ! record_sizes 1; then
        echo "ERR qmd-reindex: the document counts could not be read or saved; run the same command again." >&2
        exit 6
    fi
    echo "qmd-reindex: the present document counts are now taken as normal"
    exit 0
fi

if [ -z "$UPDATE_COLLECTION" ]; then
    rm -f "$QMD_REFRESH_STAMP" 2>/dev/null || true
    rm -f "$QMD_REINDEX_STATE" 2>/dev/null || true
fi

model_rc=0
if [ -z "$INDEX_NAME" ]; then
    bash "$(dirname "${BASH_SOURCE[0]}")/qmd-embed-model.sh" check --index "$QMD_INDEX_PATH" >&2 || model_rc=$?
fi
case "$model_rc" in
    0) ;;
    3) echo "ERR qmd-reindex: MODEL MISMATCH — index NOT refreshed; see docs/internals/qmd-embed-model.md." >&2
       exit 7 ;;
    *) echo "WARN qmd-reindex: could not verify the index's embed model (rc $model_rc); continuing." >&2 ;;
esac

QMD_CFG_FILE="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/${INDEX_NAME:-index}.yml"
remote_model=0
case "${QMD_EMBED_MODEL:-}${QMD_RERANK_MODEL:-}${QMD_GENERATE_MODEL:-}" in *[Oo][Pp][Ee][Nn][Aa][Ii]:*) remote_model=1 ;; esac
if [ "$remote_model" -eq 0 ] && grep -Eiqs '^[^#]*(openai:|\\)' "$QMD_CFG_FILE"; then remote_model=1; fi
if [ "$remote_model" -eq 1 ]; then
    GATE_JS="$(dirname "${BASH_SOURCE[0]}")/../qmd/qmd-jina-gate.mjs"
    if [ ! -f "$GATE_JS" ] || ! command -v node >/dev/null 2>&1; then
        echo "ERR qmd-reindex: a remote model is configured but the egress gate or node is missing — index NOT refreshed." >&2
        exit 10
    fi
    # shellcheck source=../lib/qmd-daemon-env.sh
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/qmd-daemon-env.sh"  # t13b-ok: sources the key loader, starts nothing
    key_rc=0
    qmd_daemon_key_load "$QMD_CFG_FILE" || key_rc=$?  # t13b-ok: calls the key loader, starts nothing
    if [ "$key_rc" -eq 10 ]; then
        echo "ERR qmd-reindex: $QMD_KEY_FILE_PATH holds the provider key but is readable by others - index NOT refreshed (chmod 600 it)." >&2
        exit 10
    fi
    if [ "$key_rc" -eq 11 ]; then
        echo "ERR qmd-reindex: a remote model is configured but no provider key was found - index NOT refreshed." >&2
        echo "    Put a QMD_OPENAI_API_KEY=... line (mode 0600) in $QMD_KEY_FILE_PATH." >&2
        exit 10
    fi
    if ! node "$GATE_JS" "$QMD_CFG_FILE" "$QMD_INDEX_PATH" >&2; then
        echo "ERR qmd-reindex: EGRESS REFUSED — index NOT refreshed; see docs/internals/egress-matrix.md." >&2
        exit 10
    fi
fi

usage_read() {
    local out v provider
    provider=$(node "$GATE_JS" --provider "$QMD_CFG_FILE" 2>/dev/null) || provider=""
    out=$(
        set +x
        if [ -n "${QMD_REINDEX_KEY_USAGE_CMD:-}" ]; then
            "$QMD_REINDEX_KEY_USAGE_CMD" 2>/dev/null
        elif [ "$provider" = openrouter ] && command -v curl >/dev/null 2>&1; then
            printf 'header = "Authorization: Bearer %s"\n' "${QMD_OPENAI_API_KEY:-}" \
                | curl -q -sS --max-time 15 -K - https://openrouter.ai/api/v1/key 2>/dev/null \
                | sed -nE 's/.*"usage"[[:space:]]*:[[:space:]]*([0-9][0-9.eE+-]*).*/\1/p'
        fi
    ) || out=""
    v=${out%%$'\n'*}
    [[ "$v" =~ ^(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$ ]] || v=unknown
    printf '%s' "$v"
}

usage_json() { if [ "$1" = unknown ]; then printf '"unknown"'; else printf '%s' "$1"; fi; }

write_usage_row() {
    local after path host
    [ "$USAGE_TRACK" -eq 1 ] || return 0
    after=$(usage_read)
    path="${HIMMEL_QMD_EMBED_USAGE:-$HOME/.himmel/state/qmd-embed-usage.jsonl}"
    if ! mkdir -p "$(dirname "$path")" 2>/dev/null; then
        echo "WARN qmd-reindex: could not create the directory for the usage row $path." >&2
        return 0
    fi
    host=$(hostname 2>/dev/null || echo unknown)
    host=${host//[^A-Za-z0-9._-]/_}
    printf '{"v":1,"ts":"%s","host":"%s","source":"qmd-reindex","kind":"embed-usage","usage_before":%s,"usage_after":%s,"chunks":%s,"bound":"upper, shared key"}\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$host" "$(usage_json "$USAGE_BEFORE")" "$(usage_json "$after")" "$CHUNKS_TOTAL" \
        >>"$path" 2>/dev/null \
        || echo "WARN qmd-reindex: could not append the usage row to $path." >&2
    return 0
}

if [ "$remote_model" -eq 1 ]; then
    USAGE_BEFORE=$(usage_read)
    USAGE_TRACK=1
    trap 'rc=$?; trap - EXIT; write_usage_row || true; exit "$rc"' EXIT
fi

if [ "$NO_CLEANUP" -eq 0 ] && [ -z "$INDEX_NAME" ] &&
    grep -Eq '^  skills:[[:space:]]*$' "$QMD_CFG_FILE" 2>/dev/null; then
    if ! (script_dir=$(dirname "${BASH_SOURCE[0]}") &&
          skill_dir=$(python3 -I "$script_dir/../lib/qmd-collection-files.py" --config "$QMD_CFG_FILE" skills --root) &&
          cd "$script_dir/../.." &&
          bash scripts/skill-index/build-skill-index.sh --out "$skill_dir"); then
        echo "WARN qmd-reindex: skill index rebuild failed; continuing with qmd update." >&2
    fi
fi

echo "qmd-reindex: [1/3] qmd update"
update_rc=0
run_update || update_rc=$?
if [ "$update_rc" -eq 75 ]; then
    echo "ERR qmd-reindex: index BUSY — another qmd writer held it past the wait; index NOT refreshed, the next run retries." >&2
    exit 75
fi
if [ "$update_rc" -eq 124 ]; then
    echo "ERR qmd-reindex: 'qmd update' cut by the $(qmd_timeout_secs)s deadline (QMD_TIMEOUT_SECS) — index NOT refreshed." >&2
    exit 3
fi
if [ "$update_rc" -ne 0 ]; then
    echo "ERR qmd-reindex: 'qmd update' failed — index NOT refreshed." >&2
    exit 3
fi

EMBED_MAX_SESSIONS=$(secs_or_default "${QMD_REINDEX_EMBED_MAX_SESSIONS:-}" 4)
[ "$EMBED_MAX_SESSIONS" -ge 1 ] || EMBED_MAX_SESSIONS=1
EMBED_MAX_SECS=$(secs_or_default "${QMD_REINDEX_EMBED_MAX_SECS:-}" 7200)

remaining_hashes() {
    local out n
    out=$(run_qmd "${UPDATE_ARGS[@]}" 2>&1) || return 0
    n=$(sed -nE 's/^(.*[^0-9])?([0-9]+) unique hashes need vectors.*/\2/p' <<<"$out")
    printf '%s' "${n%%$'\n'*}"
}

fail_incomplete() {
    local cause="$1" n
    EMBED_CAP_SECS=$(secs_or_default "${QMD_REINDEX_RECOUNT_SECS:-}" 120)
    [ "$EMBED_CAP_SECS" -ge 1 ] || EMBED_CAP_SECS=1
    n=$(remaining_hashes)
    EMBED_CAP_SECS=""
    write_reindex_state 5 "${n:-unknown}" "${LAST_PROVIDER_ERR:-none}"
    {
        echo "ERR qmd-reindex: embed INCOMPLETE — content hashes still need vectors after the embed pass."
        echo "    cause: $cause"
        if [ -n "$n" ]; then echo "    remaining: $n unique hashes still need vectors"; else echo "    remaining: unknown (the recount printed no pending-hash line)"; fi
        echo "    last provider error: ${LAST_PROVIDER_ERR:-none}"
        echo "    Vectors are lagging the lex index, which is the silently-stale state this"
        echo "    runner exists to prevent. Re-run this script, or embed by hand without the"
        echo "    session cap (--timeout, default 30 min):"
        echo "        $(qmd_bin_desc)$IDX_DESC embed --timeout 0"
        echo "    Last session output was:"
        printf '%s\n' "$SESSION_OUT" | sed 's/^/        /'
    } >&2
    exit 5
}

provider_status_list() {
    local s out=""
    # shellcheck disable=SC2086
    for s in $(printf '%s\n' $PROVIDER_STATUSES | sort -un); do
        if [ "$s" = 0 ]; then s="timeout"; else s="HTTP $s"; fi
        out="${out:+$out, }$s"
    done
    printf '%s' "$out"
}

EMBED_T0=$SECONDS
SESSION=0
STALLS=0
PROVIDER_STATUSES=""
LAST_PROVIDER_ERR=""
SESSION_OUT=""
while :; do
    SESSION=$((SESSION + 1))
    case "$SESSION" in
        1) echo "qmd-reindex: [2/3] qmd embed" ;;
        2) echo "qmd-reindex: [3/3] verifying embed completeness" ;;
        *) echo "qmd-reindex: embed session $SESSION (max $EMBED_MAX_SESSIONS)" ;;
    esac
    EMBED_CAP_SECS=$((EMBED_MAX_SECS - (SECONDS - EMBED_T0)))
    [ "$EMBED_CAP_SECS" -ge 1 ] || EMBED_CAP_SECS=1
    EMBED_BUDGET_CUT=0
    if [ "$(qmd_timeout_secs)" -eq 0 ] || [ "$EMBED_CAP_SECS" -le "$(qmd_timeout_secs)" ]; then EMBED_BUDGET_CUT=1; fi
    SESSION_RC=0
    SESSION_OUT=$(run_embed 2>&1) || SESSION_RC=$?
    if [ "$SESSION_RC" -eq 9 ]; then
        printf '%s\n' "$SESSION_OUT" >&2
        exit 9
    fi
    printf '%s\n' "$SESSION_OUT"
    SESSION_ERRS=$(grep -oE -- 'embed: request failed status=[0-9]+ provider=[^[:space:]]+' <<<"$SESSION_OUT" || true)
    if [ -n "$SESSION_ERRS" ]; then
        LAST_PROVIDER_ERR=$(sed -n '$p' <<<"$SESSION_ERRS")
        PROVIDER_STATUSES="$PROVIDER_STATUSES $(sed -E 's/.*status=([0-9]+).*/\1/' <<<"$SESSION_ERRS" | tr '\n' ' ')"
    fi
    if [ "$SESSION_RC" -eq 124 ]; then
        fail_incomplete "embed time budget reached (session $SESSION cut at ${EMBED_MAX_SECS}s; QMD_REINDEX_EMBED_MAX_SECS)"
    fi
    if [ "$SESSION_RC" -ne 0 ]; then
        if [ "$SESSION" -eq 1 ]; then
            echo "ERR qmd-reindex: 'qmd embed' failed — lex index is fresh but vectors are NOT." >&2
        else
            echo "ERR qmd-reindex: completeness re-check ('qmd embed') failed (rc=$SESSION_RC)." >&2
        fi
        exit 4
    fi
    if embed_is_complete "$SESSION_OUT"; then
        [ "$SESSION" -ge 2 ] && break
        continue
    elif grep -qE -- "$QMD_SENTINEL_DID_WORK" <<<"$SESSION_OUT"; then
        CHUNKS=$(sed -nE 's/.*Embedded ([0-9]+) chunks?.*/\1/p' <<<"$SESSION_OUT")
        CHUNKS=${CHUNKS%%$'\n'*}
        CHUNKS_TOTAL=$((CHUNKS_TOTAL + ${CHUNKS:-0}))
        if [ "${CHUNKS:-0}" -gt 0 ]; then STALLS=0; else STALLS=$((STALLS + 1)); fi
    elif grep -qE -- '(^|[^0-9])[1-9][0-9]* eligible hashes need vectors' <<<"$SESSION_OUT"; then
        fail_incomplete "eligible hashes still need vectors"
    else
        break
    fi
    if [ "$STALLS" -ge 2 ]; then
        if [ -n "$PROVIDER_STATUSES" ]; then
            fail_incomplete "provider errors ($(provider_status_list)); $STALLS sessions in a row embedded no chunks"
        fi
        fail_incomplete "no progress ($STALLS sessions in a row embedded no chunks)"
    fi
    if [ "$SESSION" -ge "$EMBED_MAX_SESSIONS" ] || [ $((SECONDS - EMBED_T0)) -ge "$EMBED_MAX_SECS" ]; then
        fail_incomplete "session cap reached ($SESSION of $EMBED_MAX_SESSIONS sessions, $((SECONDS - EMBED_T0))s of ${EMBED_MAX_SECS}s used)"
    fi
done
EMBED_CAP_SECS=""
VERIFY_OUT="$SESSION_OUT"
if embed_is_complete "$VERIFY_OUT"; then
    :
else
    {
        echo "ERR qmd-reindex: completeness assert UNRECOGNIZED verifier output — cannot tell complete from incomplete."
        echo "    This is NOT 'the index is stale' — it is 'this script can no longer read qmd'."
        echo "    Neither known sentinel matched:"
        echo "        complete : $QMD_SENTINEL_COMPLETE"
        echo "        complete (tiered): $QMD_SENTINEL_COMPLETE_TIERED   (regex)"
        echo "        did-work : $QMD_SENTINEL_DID_WORK   (regex)"
        echo "    Most likely cause: a qmd release reworded 'qmd embed' output. Verify by hand"
        echo "    (${QMD_SENTINEL_VERIFIED_AGAINST} is the version these were checked against):"
        echo "        $(qmd_bin_desc)$IDX_DESC embed"
        echo "    then update the sentinels at the top of this script."
        echo "    Verifier output was:"
        printf '%s\n' "$VERIFY_OUT" | sed 's/^/        /'
    } >&2
    exit 6
fi

stamp_then_cleanup() {
    write_refresh_stamp
    write_reindex_state 0 0 none
    echo "qmd-reindex: [4/4] qmd cleanup"
    if ! run_qmd cleanup; then
        echo "ERR qmd-reindex: 'qmd cleanup' failed — vectors are complete but orphaned embedding chunks were NOT removed." >&2
        exit 8
    fi
}
if [ -z "$UPDATE_COLLECTION" ] && ! record_sizes 0; then
    echo "WARN qmd-reindex: the document counts could not be read or saved; a collection that lost documents would go unnoticed." >&2
fi
if [ "$NO_CLEANUP" -eq 1 ]; then write_refresh_stamp; write_reindex_state 0 0 none; else stamp_then_cleanup; fi
echo "qmd-reindex: OK $(stamp) — index refreshed, all content hashes embedded"

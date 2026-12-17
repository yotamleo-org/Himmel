#!/usr/bin/env bash
# qmd-staleness.sh — report whether the LOCAL qmd index is fresh and complete
# enough to be trusted, and say so LOUDLY when it is not.
#
# WHY: the index degrades silently, and the degradation is invisible at query
# time. In one incident the luna collection sat five days stale while notes
# written that week were simply not searchable. Measured 2026-07-26 a second
# station was 23h stale, missing an entire collection, and carrying 2722
# un-embedded chunks — semantic search there was quietly degraded and NOTHING
# signalled it. scripts/luna/qmd-reindex.sh refreshes the local index;
# what was missing is the cheap READ
# that tells a session its substrate cannot be trusted before it answers off it.
# This is that read.
#
# Fail loud beats fail quiet: a session that KNOWS the index is stale can treat
# misses as unproven. A session that does not know reports a confident absence.
# A qmd miss is not evidence a fact is absent — that is only true when the index
# is current, which is exactly what this script establishes.
#
# THIS SCRIPT NEVER WRITES. It runs `qmd status` and parses it. It does not
# reindex or embed — deliberately. The notice points to the local refresh
# runner; this read never starts it.
#
# SHAPE: a deterministic script, like its sibling qmd-reindex.sh — no claude
# session, no NUL stdin, no settings fragment.
# Headless-claude billing does not apply; nothing here invokes
# claude.
#
# WHAT `Updated:` ACTUALLY MEASURES — READ THIS BEFORE TRUSTING IT.
# It is NOT "when the index was last refreshed". qmd computes it as
#   SELECT MAX(modified_at) FROM documents WHERE active = 1     (cli/qmd.ts)
# and `modified_at` is written from `statSync(filepath).mtime` (store.ts), i.e.
# the SOURCE FILE's mtime. So the field means:
#
#   "the newest document this index KNOWS ABOUT was edited <n> ago"
#
# That is a proxy for index freshness, not a measurement of it, and the two
# directions are not symmetric:
#
#   * A CORPUS THAT HAS BEEN QUIET reads as old even when the index was rebuilt
#     minutes ago. The age is real; the staleness inference is not. This is why
#     the notice below states the observation and both of its readings instead
#     of asserting "the index is stale" — on a slow-moving corpus that assertion
#     would be wrong daily, and a warning that is wrong daily is one the reader
#     learns to skip, taking the real warning with it.
#   * ONE ACTIVE COLLECTION CAN MASK ANOTHER. The MAX is global, so a busy
#     collection keeps the number recent while a second collection's new files
#     sit un-indexed. This direction is the dangerous one and this field cannot
#     see it at all; --require-collections covers only total ABSENCE, not
#     partial coverage.
#
# The honest fix is a durable timestamp written ONLY after a verified refresh
# (qmd-reindex.sh): this script prefers that stamp (QMD_REFRESH_STAMP) when one
# is present and readable, and falls back to the MAX(mtime) proxy below when it
# is absent or malformed — printing which source it used either way, since the
# two are not equally trustworthy. The signal is still worth having on the
# fallback path: an index that stopped refreshing while the source corpus
# kept moving is exactly the case the proxy detects correctly.
#
# PARSING IS COUPLED TO HUMAN-READABLE OUTPUT, ON PURPOSE AND UNDER PROTEST:
# `qmd status` has no machine format. `--format json` is a SEARCH option; there
# is no `qmd status --format json` (verified 2026-07-27 — it prints the ordinary
# report and exits 0, so a caller cannot even detect the unsupported flag). That
# is the same coupling qmd-reindex.sh has, so this script takes the same
# precaution: it ANCHORS on the block's required fields and
# exits 6 when it cannot recognise them, rather than treating an unparseable
# report as healthy. A rewording upstream must surface as a loud "I can no
# longer read this", never as a silent all-clear.
#
# Two specimens this parser was written against (2026-07-27):
#
#   host — fresh, complete            second station — stale, incomplete
#     Documents                         Documents
#       Total:    17141 files indexed     Total:    14918 files indexed
#       Vectors:  76055 embedded          Vectors:  72898 embedded
#       Updated:  2h ago                  Pending:  1193 need embedding (run 'qmd embed')
#                                         Updated:  1d ago
#
# Note the shape difference: `Pending:` is present ONLY when non-zero. Its
# absence is therefore the healthy case, NOT a parse failure — but that
# inference is only safe once the block has been positively identified, which
# is why Total/Vectors/Updated are all required before absence is read as zero.
#
# WHY 36h DEFAULT: the reindex cadence fires daily at 05:00 local,
# so a healthy index is at most ~24h old plus the run's own duration. 36h is one
# missed cadence fire plus headroom — it trips on a cadence that has actually
# stopped, not on the ordinary trough of a daily rhythm.
#
# WHAT 36h CAN ACTUALLY CERTIFY, given qmd's output granularity: `qmd status`
# reports ages under a day to the hour but everything above it as whole DAYS
# (formatTimeAgo floors), so once an index crosses 24h the finest available
# reading is "1d ago" = somewhere in [24h, 48h). This guard resolves a floored
# label to its WORST case (see age_hours), so nothing at or above 24h is
# certifiable under 36h — the practical effect of the default is "warn once the
# index crosses a day". That is not the headroom the paragraph above describes,
# and the honest reason is that the headroom is unusable: qmd simply does not
# report finely enough up there to tell 25h from 47h. The daily rhythm never
# reaches it (05:00 to 04:59 stays hour-granular), so the default still does not
# trip on a healthy cadence — only on one that has actually missed a fire, which
# is a touch earlier than "36h" suggests and never later. An operator who wants
# the literal one-missed-fire-plus-headroom behaviour sets --max-age-hours 47,
# the largest age a "1d ago" reading can represent.
#
# Usage:
#   bash scripts/luna/qmd-staleness.sh [--max-age-hours N] [--quiet]
#       [--require-collections a,b] [--qmd-bin <path>] [--qmd-js <path>]
#       [--index NAME]
#
#   --index NAME       check the NAMED index NAME (e.g. salus) instead of the
#                      default one: file-based, no qmd call. STALE (rc 3) when
#                      the index's last refresh is older than the budget AND a
#                      note in its collection paths is newer than that refresh.
#                      A default run does this for salus on its own when
#                      ~/.config/qmd/salus.yml exists. Counts only, never names.
#   --max-age-hours N  staleness budget in hours        (default: 36)
#   --quiet            suppress the all-clear line; the STALE/INCOMPLETE
#                      notice and every error still print
#   --require-collections a,b
#                      comma-separated collections that MUST be registered.
#                      Opt-in: without it, the collection set is not checked.
#   --qmd-bin <path>   absolute qmd (schedulers fire with a minimal PATH)
#   --qmd-js <path>    script arg for --qmd-bin, when qmd is bun-served
#
# Exit codes (chosen to mirror qmd-reindex.sh, whose 6 means the same thing):
#   0  index is fresh AND complete (and carries every required collection)
#   1  usage / input error
#   2  qmd executable not found or not usable — NOT a claim about the index.
#      This is the "adopter never installed qmd" case, and it is the ONLY
#      not-an-index-verdict code a caller may treat as silence.
#   3  STALE — last update is older than the budget; or, for a named index
#      (--index NAME, and salus on every default run when salus.yml exists),
#      notes are newer than its last refresh while that refresh is older than
#      the budget. A default run keeps its own non-zero code over this one.
#   4  INCOMPLETE — chunks are still pending embedding
#   5  STALE and INCOMPLETE
#   6  (also: a named index whose config yields no readable collection path)
#      could not READ `qmd status` (qmd reworded its output) — fail-closed,
#      deliberately distinct from 0 so an unreadable report is never an
#      all-clear
#   7  `qmd status` itself FAILED — qmd is installed but could not answer (a
#      corrupt or locked index, a crashed or wedged process). Split out of 2
#      deliberately: a caller that silences 2 to spare adopters without qmd
#      was silencing THIS too, so the one shape the guard exists to catch —
#      a substrate that stopped answering — produced no warning at all.
#   8  a REQUIRED collection is ABSENT (needs --require-collections). Takes
#      precedence over 3/4/5 when several conditions hold; the banner names
#      every one of them.
set -euo pipefail

MAX_AGE_HOURS=36
QUIET=0
INDEX_NAME=""
QMD_BIN=""
QMD_JS=""
REQUIRE_COLLECTIONS=""
QMD_INDEX_PATH_DEFAULT="${QMD_INDEX_PATH:-$HOME/.cache/qmd/index.sqlite}"
QMD_REFRESH_STAMP="${QMD_REFRESH_STAMP:-$(dirname "$QMD_INDEX_PATH_DEFAULT")/refresh-stamp}"

usage() {
    sed -n '/^# Usage:/,/^set -euo /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --max-age-hours)
            [ $# -ge 2 ] || { echo "ERR qmd-staleness: --max-age-hours needs a value." >&2; exit 1; }
            MAX_AGE_HOURS="$2"; shift 2 ;;
        --qmd-bin)
            [ $# -ge 2 ] || { echo "ERR qmd-staleness: --qmd-bin needs a value." >&2; exit 1; }
            [ -n "$2" ] || { echo "ERR qmd-staleness: --qmd-bin needs a non-empty path." >&2; exit 1; }
            QMD_BIN="$2"; shift 2 ;;
        --qmd-js)
            [ $# -ge 2 ] || { echo "ERR qmd-staleness: --qmd-js needs a value." >&2; exit 1; }
            [ -n "$2" ] || { echo "ERR qmd-staleness: --qmd-js needs a non-empty path." >&2; exit 1; }
            QMD_JS="$2"; shift 2 ;;
        --require-collections)
            [ $# -ge 2 ] || { echo "ERR qmd-staleness: --require-collections needs a value." >&2; exit 1; }
            [ -n "$2" ] || { echo "ERR qmd-staleness: --require-collections needs a non-empty list." >&2; exit 1; }
            REQUIRE_COLLECTIONS="$2"; shift 2 ;;
        --index)
            [ $# -ge 2 ] || { echo "ERR qmd-staleness: --index needs a value." >&2; exit 1; }
            [ -n "$2" ] || { echo "ERR qmd-staleness: --index needs a non-empty name." >&2; exit 1; }
            INDEX_NAME="$2"; shift 2 ;;
        --quiet) QUIET=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERR qmd-staleness: unknown argument '$1'." >&2; usage >&2; exit 1 ;;
    esac
done

case "$MAX_AGE_HOURS" in
    ''|*[!0-9]*)
        echo "ERR qmd-staleness: --max-age-hours must be a non-negative integer (got '$MAX_AGE_HOURS')." >&2
        exit 1 ;;
esac

if [ -n "$REQUIRE_COLLECTIONS" ]; then
    case "$REQUIRE_COLLECTIONS" in
        ,*|*,|*,,*|*[!A-Za-z0-9._,-]*)
            {
                echo "ERR qmd-staleness: --require-collections must be a comma-separated list of"
                echo "    collection names ([A-Za-z0-9._-]), with no empty entries (got '$REQUIRE_COLLECTIONS')."
            } >&2
            exit 1 ;;
    esac
fi

QS_CFG_DIR="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}"
QS_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/qmd"
QS_FILES="$(dirname "${BASH_SOURCE[0]}")/../lib/qmd-collection-files.py"

curated_count() {
    python3 -I "$QS_FILES" --curated-count "$1" "$2"
}

named_index_check() {
    local name="$1" cfg ref="" p n=0 seen=0 ref_desc curated
    cfg="$QS_CFG_DIR/$name.yml"
    if [ -f "$QS_CACHE_DIR/$name.refresh-stamp" ]; then ref="$QS_CACHE_DIR/$name.refresh-stamp"
    elif [ -f "$QS_CACHE_DIR/$name.sqlite" ]; then ref="$QS_CACHE_DIR/$name.sqlite"; fi
    curated="$(curated_count "$cfg" "$ref")" || return 6
    if [ "$curated" -ge 0 ]; then
        n="$curated"; seen=1
    else
    while IFS= read -r p; do
        [ -n "$p" ] && [ -d "$p" ] || continue
        seen=$(( seen + 1 ))
        if [ -n "$ref" ]; then
            n=$(( n + $(find "$p" -type f -name '*.md' -newer "$ref" 2>/dev/null | wc -l) ))
        else
            n=$(( n + $(find "$p" -type f -name '*.md' 2>/dev/null | wc -l) ))
        fi
    done <<EOF
$(awk '/^[[:space:]]+path:/ { v = $0; sub(/^[[:space:]]+path:[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v); gsub(/^["\047]|["\047]$/, "", v); sub(/^~/, ENVIRON["HOME"], v); print v }' "$cfg")
EOF
    fi
    if [ "$seen" -eq 0 ]; then
        echo "qmd index [$name] could not be read — no readable collection path in $cfg; treat qmd MISSES against it AS UNPROVEN." >&2
        return 6
    fi
    [ "$n" -gt 0 ] || return 0
    if [ -z "$ref" ]; then
        ref_desc="never refreshed"
    elif [ -z "$(find "$ref" -mmin "+$(( 10#$MAX_AGE_HOURS * 60 ))" 2>/dev/null)" ]; then
        return 0
    else
        ref_desc="last refreshed over ${MAX_AGE_HOURS}h ago"
    fi
    {
        echo "=============================================================================="
        echo "  qmd index [$name] may be STALE — $n note(s) newer than its last refresh ($ref_desc)"
        echo
        echo "  $name is a separate index (--index $name); the default index refresh does"
        echo "  not cover it. Treat qmd MISSES against it AS UNPROVEN."
        echo
        echo "  Refresh it: bash scripts/luna/qmd-reindex.sh --index $name"
        echo "=============================================================================="
    } >&2
    return 3
}

if [ -n "$INDEX_NAME" ]; then
    case "$INDEX_NAME" in
        -*|*[!A-Za-z0-9._-]*)
            echo "ERR qmd-staleness: --index takes a plain index name ([A-Za-z0-9._-], no leading '-'), got '$INDEX_NAME'." >&2
            exit 1 ;;
    esac
    if [ ! -f "$QS_CFG_DIR/$INDEX_NAME.yml" ]; then
        echo "ERR qmd-staleness: no config for index '$INDEX_NAME' at $QS_CFG_DIR/$INDEX_NAME.yml." >&2
        exit 1
    fi
    named_rc=0; named_index_check "$INDEX_NAME" || named_rc=$?
    if [ "$named_rc" -eq 0 ] && [ "$QUIET" -ne 1 ]; then
        echo "OK qmd-staleness: index [$INDEX_NAME] has no notes newer than its refresh (or was refreshed within ${MAX_AGE_HOURS}h)."
    fi
    exit "$named_rc"
fi

if [ -f "$QS_CFG_DIR/salus.yml" ]; then
    SALUS_RC=0; SALUS_OUT=$(named_index_check salus 2>&1) || SALUS_RC=$?
    # shellcheck disable=SC2329,SC2317  # runs via the EXIT trap below
    salus_report() {
        local rc=$?
        trap - EXIT
        if [ "$SALUS_RC" -ne 0 ]; then
            printf '%s\n' "$SALUS_OUT" >&2
            [ "$rc" -ne 0 ] || rc="$SALUS_RC"
        fi
        exit "$rc"
    }
    trap salus_report EXIT
fi

# shellcheck source=../lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/qmd-bin.sh"

if [ -n "$QMD_JS" ] && [ -z "$QMD_BIN" ]; then
    echo "ERR qmd-staleness: --qmd-js requires --qmd-bin (the invocation is '<qmd-bin> <qmd-js> …')" >&2
    exit 1
fi

if [ -z "$QMD_BIN" ]; then
    _resolved=""
    if ! _resolved=$(qmd_pinned_invocation 2>/dev/null); then
        {
            echo "ERR qmd-staleness: no usable qmd found and --qmd-bin was not given."
            echo "    Install qmd, or pass the absolute path: --qmd-bin /path/to/qmd"
        } >&2
        exit 2
    fi
    QMD_BIN=$(printf '%s\n' "$_resolved" | sed -n '1p')
    QMD_JS=$(printf '%s\n' "$_resolved" | sed -n '2p')
    unset _resolved
fi

if [ ! -f "$QMD_BIN" ] || [ ! -x "$QMD_BIN" ]; then
    {
        echo "ERR qmd-staleness: qmd path '$QMD_BIN' is not an executable file."
        echo "    Install qmd, or pass the absolute path: --qmd-bin /path/to/qmd"
    } >&2
    exit 2
fi
if [ -n "$QMD_JS" ] && [ ! -f "$QMD_JS" ]; then
    echo "ERR qmd-staleness: --qmd-js path '$QMD_JS' is not a file." >&2
    exit 2
fi

run_qmd() {
    if [ -n "$QMD_JS" ]; then
        qmd_bounded "$(qmd_timeout_secs)" "$QMD_BIN" "$QMD_JS" "$@"
    else
        qmd_bounded "$(qmd_timeout_secs)" "$QMD_BIN" "$@"
    fi
}

STATUS_OUT=""
QMD_RC=0
STATUS_OUT=$(run_qmd status 2>/dev/null) || QMD_RC=$?
if [ "$QMD_RC" -ne 0 ]; then
    {
        echo "ERR qmd-staleness: '$(qmd_bin_desc) status' failed (exit $QMD_RC) — cannot assess the index."
        echo "    qmd IS installed here, so this is not an absent-tool case: the index may be"
        echo "    corrupt or locked, or a qmd process may be wedged."
        echo "    Treat the index as UNVERIFIED until this is resolved."
    } >&2
    exit 7
fi

field() {
    awk -v key="$1" '
        /^[^[:space:]]/ { inblk = ($0 ~ /^Documents([[:space:]]|$)/) ? 1 : 0; next }
        inblk && $0 ~ ("^[[:space:]]+" key ":") {
            sub("^[[:space:]]*" key ":[[:space:]]*", "")
            print; exit
        }' <<<"$STATUS_OUT"
}

TOTAL_RAW=$(field 'Total')
VECTORS_RAW=$(field 'Vectors')
UPDATED_RAW=$(field 'Updated')
PENDING_RAW=$(field 'Pending')

if [ -z "$TOTAL_RAW" ] || [ -z "$VECTORS_RAW" ] || [ -z "$UPDATED_RAW" ]; then
    {
        echo "ERR qmd-staleness: could not read the Documents block of 'qmd status'."
        echo "    Expected Total:/Vectors:/Updated: lines; qmd may have reworded its output."
        echo "    Treat the index as UNVERIFIED until this parser is updated."
    } >&2
    exit 6
fi

age_hours() {
    local raw="$1" num unit
    case "$raw" in
        'just now') echo 0; return 0 ;;
    esac
    local age_re='^[0-9]+[[:space:]]*[a-zA-Z]+[[:space:]]+ago$'
    [[ $raw =~ $age_re ]] || return 1
    num=$(expr "$raw" : '[^0-9]*\([0-9][0-9]*\)' 2>/dev/null || true)
    unit=$(expr "$raw" : '[^0-9]*[0-9][0-9]*[[:space:]]*\([a-zA-Z][a-zA-Z]*\)' 2>/dev/null || true)
    [ -n "$num" ] && [ -n "$unit" ] || return 1
    num=$((10#$num))
    case "$unit" in
        s|S|sec|secs|second|seconds)            echo 0 ;;
        m|M|min|mins|minute|minutes)            echo $(( num / 60 )) ;;
        h|H|hr|hrs|hour|hours)                  echo "$num" ;;
        d|D|day|days)                           echo $(( num * 24 + 23 )) ;;
        w|W|wk|wks|week|weeks)                  echo $(( num * 168 + 167 )) ;;
        mo|MO|Mo|month|months)                  echo $(( num * 720 + 719 )) ;;
        y|Y|yr|yrs|year|years)                  echo $(( num * 8760 + 8759 )) ;;
        *) return 1 ;;
    esac
}

_qs_iso_to_epoch() {
    TZ=UTC date -d "$1" +%s 2>/dev/null \
        || TZ=UTC date -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null  # gnu-ok: GNU date -d is paired with the BSD date -j fallback on this same line
}

AGE_HOURS=""
AGE_SOURCE="proxy"
if [ -r "$QMD_REFRESH_STAMP" ]; then
    stamp_line=$(cat "$QMD_REFRESH_STAMP" 2>/dev/null || true)
    stamp_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z [0-9]+$'
    if [[ $stamp_line =~ $stamp_re ]]; then
        stamp_iso="${stamp_line%% *}"
        stamp_epoch="${stamp_line##* }"
        now_epoch=$(date -u +%s)
        stamp_epoch_dec=$(( 10#$stamp_epoch ))
        iso_epoch=$(_qs_iso_to_epoch "$stamp_iso") || iso_epoch=""
        skew=$(( stamp_epoch_dec - iso_epoch ))
        [ "$skew" -ge 0 ] || skew=$(( -skew ))
        if [ -n "$iso_epoch" ] && [ "$skew" -le 3600 ]; then
            older_epoch=$stamp_epoch_dec
            [ "$iso_epoch" -lt "$older_epoch" ] && older_epoch=$iso_epoch
            AGE_HOURS=$(( (now_epoch - older_epoch) / 3600 ))
            [ "$AGE_HOURS" -ge 0 ] || AGE_HOURS=0
            AGE_SOURCE="stamp"
        fi
    fi
fi

if [ "$AGE_SOURCE" != "stamp" ]; then
    if ! AGE_HOURS=$(age_hours "$UPDATED_RAW"); then
        {
            echo "ERR qmd-staleness: could not parse the index age from 'Updated: $UPDATED_RAW'."
            echo "    Treat the index as UNVERIFIED until this parser is updated."
        } >&2
        exit 6
    fi
fi

PENDING=0
if [ -n "$PENDING_RAW" ]; then
    PENDING=$(expr "$PENDING_RAW" : '[[:space:]]*\([0-9][0-9]*\)' 2>/dev/null || true)
    if [ -z "$PENDING" ]; then
        {
            echo "ERR qmd-staleness: could not parse the pending count from 'Pending: $PENDING_RAW'."
            echo "    Treat the index as UNVERIFIED until this parser is updated."
        } >&2
        exit 6
    fi
fi

collections() {
    awk '
        /^[^[:space:]]/ { inblk = ($0 ~ /^Collections([[:space:]]|$)/) ? 1 : 0; next }
        inblk && $0 ~ /^[[:space:]]+[A-Za-z0-9._-]+[[:space:]]+\(qmd:\/\// {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+\(qmd:.*$/, "", line)
            print line
        }' <<<"$STATUS_OUT"
}

MISSING_COLLECTIONS=""
if [ -n "$REQUIRE_COLLECTIONS" ]; then
    FOUND_COLLECTIONS=$(collections)
    if [ -z "$FOUND_COLLECTIONS" ]; then
        {
            echo "ERR qmd-staleness: --require-collections was given but no Collections block"
            echo "    could be read from 'qmd status'; qmd may have reworded its output."
            echo "    Treat the index as UNVERIFIED until this parser is updated."
        } >&2
        exit 6
    fi
    while IFS= read -r _want; do
        [ -n "$_want" ] || continue
        if ! grep -qxF -- "$_want" <<<"$FOUND_COLLECTIONS"; then
            MISSING_COLLECTIONS="${MISSING_COLLECTIONS:+$MISSING_COLLECTIONS, }$_want"
        fi
    done <<EOF
$(printf '%s' "$REQUIRE_COLLECTIONS" | tr ',' '\n')
EOF
    unset _want
fi

EMBED_MODEL="$(bash "$(dirname "${BASH_SOURCE[0]}")/qmd-embed-model.sh" show 2>/dev/null || true)"
STALE=0; CURATED_QUIET=0
if [ "$AGE_HOURS" -gt "$MAX_AGE_HOURS" ]; then STALE=1; fi
if [ -f "$QS_CFG_DIR/index.yml" ]; then
    ref=""
    if [ "$AGE_SOURCE" = stamp ]; then ref="@$older_epoch"
    elif [ -f "$QMD_INDEX_PATH_DEFAULT" ]; then ref="$QMD_INDEX_PATH_DEFAULT"; fi
    curated="$(curated_count "$QS_CFG_DIR/index.yml" "$ref")" || exit 6
    if [ "$curated" -eq 0 ] && [ "$STALE" -eq 1 ]; then
        active="$(NO_COLOR=1 run_qmd ls luna 2>/dev/null)" || exit 6
        compare_rc=0
        python3 -I "$QS_FILES" --compare-active "$QS_CFG_DIR/index.yml" luna <<<"$active" || compare_rc=$?
        case "$compare_rc" in
            0) STALE=0; CURATED_QUIET=1 ;;
            1) : ;;
            *) exit 6 ;;
        esac
    fi
fi
INCOMPLETE=0
if [ "$PENDING" -gt 0 ]; then INCOMPLETE=1; fi
MISSING=0
if [ -n "$MISSING_COLLECTIONS" ]; then MISSING=1; fi

if [ "$STALE" -eq 0 ] && [ "$INCOMPLETE" -eq 0 ] && [ "$MISSING" -eq 0 ]; then
    if [ "$AGE_SOURCE" = "stamp" ]; then
        AGE_DESC="refresh stamp ${AGE_HOURS}h old"
    else
        AGE_DESC="newest indexed doc edited ${UPDATED_RAW}"
    fi
    if [ "$CURATED_QUIET" -eq 1 ]; then
        [ "$QUIET" -eq 1 ] || echo "OK qmd-staleness: admitted Luna paths match the active index, with no edits after its refresh; complete (${TOTAL_RAW}, ${VECTORS_RAW})."
    else
        [ "$QUIET" -eq 1 ] || echo "OK qmd-staleness: ${AGE_DESC} (within ${MAX_AGE_HOURS}h), complete (${TOTAL_RAW}, ${VECTORS_RAW}) (source: ${AGE_SOURCE}), embed-model=${EMBED_MODEL:-unknown}."
    fi
    exit 0
fi

{
    echo "=============================================================================="
    if [ "$STALE" -eq 1 ] && [ "$INCOMPLETE" -eq 1 ]; then
        echo "  qmd index may be STALE (${UPDATED_RAW}) and IS INCOMPLETE (${PENDING} chunks pending)"
    elif [ "$STALE" -eq 1 ]; then
        echo "  qmd index may be STALE — budget ${MAX_AGE_HOURS}h"
    elif [ "$INCOMPLETE" -eq 1 ]; then
        echo "  qmd index is INCOMPLETE — ${PENDING} chunks still need embedding"
    fi
    if [ "$STALE" -eq 1 ]; then
        echo "  age source: ${AGE_SOURCE}"
    fi
    if [ "$MISSING" -eq 1 ]; then
        echo "  qmd is MISSING required collection(s): ${MISSING_COLLECTIONS}"
    fi
    echo "  embed-model=${EMBED_MODEL:-unknown}"
    echo
    if [ "$MISSING" -eq 1 ]; then
        echo "  Those collections are NOT SEARCHABLE here at all — a miss against them"
        echo "  is meaningless, not an absence. Register them (qmd collection add) on"
        echo "  this station, then have the host ship an index that covers them."
    fi
    if [ "$STALE" -eq 1 ]; then
        echo "  The newest document this index knows about was edited ${UPDATED_RAW}."
        echo "  That means EITHER the index stopped being refreshed, OR the corpus"
        echo "  has simply been quiet. qmd cannot distinguish the two: the figure is"
        echo "  MAX(source-file mtime) over indexed docs, not a refresh timestamp."
        echo
        echo "  Until you know which, treat qmd MISSES AS UNPROVEN: a miss is only"
        echo "  evidence of absence when the index is current, and that is unproven."
    fi
    if [ "$INCOMPLETE" -eq 1 ]; then
        echo "  Semantic (vec) search is DEGRADED for the pending chunks; lexical"
        echo "  (lex) search over them still works."
    fi
    echo
    echo "  Refresh the local index: bash scripts/luna/qmd-reindex.sh"
    echo "=============================================================================="
} >&2

if [ "$MISSING" -eq 1 ]; then exit 8; fi
if [ "$STALE" -eq 1 ] && [ "$INCOMPLETE" -eq 1 ]; then exit 5; fi
if [ "$STALE" -eq 1 ]; then exit 3; fi
exit 4

#!/usr/bin/env bash
# Conformance test for the deny-guard x lane sub-table in
# docs/internals/lane-parity.md.
#
# Parses the markdown table inside the stable anchor
#   <!-- BEGIN guard-lane-conformance --> ... <!-- END guard-lane-conformance -->
# and asserts:
#   (i)  the anchor is present (FAIL LOUDLY if absent -- Task 3 and Task 6 both
#        rewrite this file, so a reformat must not silently void the parser);
#   (ii) every lane x deny-guard cell carries a valid Task-0 token:
#          tested:<path>  -> the path resolves via [ -f <path> ] from the
#                            repo root;
#          GAP            -> accepted literal;
#          pending:TaskN  -> accepted literal (N a run of digits);
#          n/a            -> accepted literal: an explicit out-of-scope
#                            contract (the lane's guard is not an in-repo
#                            artifact, so there is nothing to prove here). The
#                            doc note for the lane must say why. An n/a cell is
#                            not tested, so its column is never tested-green.
#        Anything else, or an empty cell, FAILS.
#   (iii) no lane column that is "tested-green" (EVERY one of its cells is a
#        tested cell -- across the six deny-guards AND the write-authority
#        dimension row) contains any GAP or pending: cell. A consistency guard
#        against parser-classification drift. The write-authority row counts
#        toward tested-green because write-authority is the load-bearing parity
#        dimension (Task 0): a lane is fully guard-tested only once its
#        write-fence is also tested, so a column with a pending/GAP write-fence
#        cell is honestly NOT tested-green.
#
# Platform guard: any POSIX bash. The parser relies on
# GNU sed/grep POSIX-E regex + [ -f ] over a POSIX path tree.
#
# Usage:
#   bash scripts/parity/test-guard-conformance.sh [--doc <path>]
#     --doc <path>   parse a different doc (defaults to
#                    docs/internals/lane-parity.md at the repo root). Used by
#                    the negative test: a tmp copy with the anchor removed must
#                    make this script exit non-zero.
#
# Exit codes: 0 = PASS, 1 = FAIL.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
DOC="${REPO}/docs/internals/lane-parity.md"

while [ $# -gt 0 ]; do
    case "$1" in
        --doc)
            if [ $# -lt 2 ]; then
                echo "FAIL: --doc requires a path argument" >&2
                exit 1
            fi
            DOC="$2"
            shift 2
            ;;
        *)
            echo "FAIL: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

if [ ! -f "$DOC" ]; then
    echo "FAIL: doc not found: $DOC" >&2
    exit 1
fi

FAIL=0
CELLS=0
TABLE="$(mktemp)"
trap 'rm -f "$TABLE"' EXIT

if ! grep -q '<!-- BEGIN guard-lane-conformance -->' "$DOC"; then
    echo "FAIL: anchor missing: <!-- BEGIN guard-lane-conformance --> in $DOC" >&2
    exit 1
fi
if ! grep -q '<!-- END guard-lane-conformance -->' "$DOC"; then
    echo "FAIL: anchor missing: <!-- END guard-lane-conformance --> in $DOC" >&2
    exit 1
fi

awk '
    /<!-- BEGIN guard-lane-conformance -->/ { f = 1; next }
    /<!-- END guard-lane-conformance -->/   { f = 0 }
    f { print }
' "$DOC" | grep -E '^[[:space:]]*\|' > "$TABLE"

if [ ! -s "$TABLE" ]; then
    echo "FAIL: anchor present but contains no markdown table rows in $DOC" >&2
    exit 1
fi

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

row_to_fields() {
    local line="$1" core raw f
    core="$(printf '%s' "$line" | sed 's/^[[:space:]]*|//; s/|[[:space:]]*$//')"
    IFS='|' read -ra raw <<< "$core"
    FIELDS=()
    for f in "${raw[@]}"; do
        FIELDS+=("$(trim "$f")")
    done
}

validate_cell() {
    local cell="$1" label="$2" stripped compact path residual
    CELL_HAS_TESTED=""
    CELL_HAS_GAP=""
    CELL_HAS_PENDING=""
    stripped="$(printf '%s' "$cell" | tr -d '`')"
    compact="$(printf '%s' "$stripped" | tr -d '[:space:]')"
    if [ -z "$compact" ]; then
        echo "FAIL ${label}: empty cell" >&2
        FAIL=$((FAIL + 1))
        return 1
    fi
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        if [ ! -f "${REPO}/${path}" ]; then
            echo "FAIL ${label}: tested path does not resolve: ${path}" >&2
            FAIL=$((FAIL + 1))
            return 1
        fi
        CELL_HAS_TESTED=1
    done < <(printf '%s' "$stripped" | grep -oE 'tested:[A-Za-z0-9_./-]+' | sed 's/^tested://')
    if grepq "$stripped" -E '(^|[[:space:]])GAP([[:space:]]|$)'; then
        CELL_HAS_GAP=1
    fi
    if grepq "$stripped" -E 'pending:Task[0-9]+'; then
        CELL_HAS_PENDING=1
    fi
    residual="$(printf '%s' "$stripped" \
        | sed -E 's/tested:[A-Za-z0-9_./-]+//g; s/pending:Task[0-9]+//g; s/GAP//g; s#(^|[[:space:]])n/a([[:space:]]|$)#\1\2#g' \
        | tr -d '[:space:]')"
    if [ -n "$residual" ]; then
        echo "FAIL ${label}: cell has unknown content: <${residual}>" >&2
        FAIL=$((FAIL + 1))
        return 1
    fi
    return 0
}

LANES=()
COL_ALL_TESTED=()
COL_HAS_GP=()
header_done=0
expected_fields=0
lanecount=0

while IFS= read -r line; do
    if grepq "$line" -E '^[[:space:]|:-]+$'; then
        continue
    fi
    row_to_fields "$line"
    if [ "$header_done" = 0 ]; then
        expected_fields=${#FIELDS[@]}
        lanecount=$((expected_fields - 1))
        if [ "$lanecount" -lt 1 ]; then
            echo "FAIL: header has no lane columns" >&2
            exit 1
        fi
        LANES=()
        COL_ALL_TESTED=()
        COL_HAS_GP=()
        ci=1
        while [ "$ci" -le "$lanecount" ]; do
            LANES+=("${FIELDS[$ci]}")
            COL_ALL_TESTED+=(1)
            COL_HAS_GP+=(0)
            ci=$((ci + 1))
        done
        header_done=1
        continue
    fi
    if [ "${#FIELDS[@]}" -ne "$expected_fields" ]; then
        echo "FAIL: row has ${#FIELDS[@]} column(s), expected ${expected_fields}: ${line}" >&2
        FAIL=$((FAIL + 1))
        continue
    fi
    row_label="${FIELDS[0]}"
    ci=1
    while [ "$ci" -le "$lanecount" ]; do
        cell="${FIELDS[$ci]}"
        lane="${LANES[ci - 1]}"
        CELLS=$((CELLS + 1))
        if validate_cell "$cell" "[${row_label}] x [${lane}]"; then
            if [ "$CELL_HAS_TESTED" = 1 ] && [ "$CELL_HAS_GAP" != 1 ] && [ "$CELL_HAS_PENDING" != 1 ]; then
                :
            else
                COL_ALL_TESTED[ci - 1]=0
            fi
            if [ "$CELL_HAS_GAP" = 1 ] || [ "$CELL_HAS_PENDING" = 1 ]; then
                COL_HAS_GP[ci - 1]=1
            fi
        fi
        ci=$((ci + 1))
    done
done < "$TABLE"

if [ "$header_done" = 0 ]; then
    echo "FAIL: no header row found in anchored table" >&2
    FAIL=$((FAIL + 1))
fi

green=0
idx=0
while [ "$idx" -lt "${#LANES[@]}" ]; do
    lane="${LANES[$idx]}"
    if [ "${COL_ALL_TESTED[$idx]:-0}" = 1 ]; then
        green=$((green + 1))
        if [ "${COL_HAS_GP[$idx]:-0}" = 1 ]; then
            echo "FAIL: lane '${lane}' is tested-green but contains a GAP/pending cell" >&2
            FAIL=$((FAIL + 1))
        else
            echo "PASS lane '${lane}': tested-green (all cells tested, no GAP/pending)"
        fi
    else
        echo "ok lane '${lane}': not tested-green (has GAP/pending cell) -- allowed"
    fi
    idx=$((idx + 1))
done

if [ "$FAIL" -ne 0 ]; then
    echo "FAIL: ${FAIL} conformance failure(s)" >&2
    exit 1
fi
echo "PASS: guard-lane-conformance sub-table parsed (${CELLS} cells, ${green}/${#LANES[@]} lane column(s) tested-green)."
exit 0

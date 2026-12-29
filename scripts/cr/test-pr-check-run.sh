#!/usr/bin/env bash
# test-pr-check-run.sh -- orchestration-level invariants for /pr-check.
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL SKIP_CR CR_PROFILE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLEAR="$SCRIPT_DIR/clear-review-marker.sh"
make_repo() {
    tmp=$(tracked_fixture_dir) || return 1
    (
        fixture_enter_git_init_dir "$tmp" || exit 1
        git init -q -b main .
        git config user.email t@t.t; git config user.name t
        echo hi > f.txt
        git add f.txt
        git commit -qm "base"
        git checkout -qb feat/x
        echo more >> f.txt
        git commit -qam "work"
        git init -q --bare .git/test-origin.git
        git remote add origin .git/test-origin.git
        git push -q -u origin feat/x
    ) >/dev/null 2>&1 || { rm -rf "$tmp"; return 1; }
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x) || { rm -rf "$tmp"; return 1; }
    [ -n "$sha" ] || { rm -rf "$tmp"; return 1; }
    mkdir -p "$tmp/scripts/cr" "$tmp/scripts/lib"
    cp "$CLEAR" "$tmp/scripts/cr/clear-review-marker.sh" || { rm -rf "$tmp"; return 1; }
    cp "$(dirname "$CLEAR")/ledger-amend-auth.js" "$tmp/scripts/cr/ledger-amend-auth.js" || { rm -rf "$tmp"; return 1; }
    cp "$(dirname "$CLEAR")/../lib/chokepoint-seam-guard.sh" "$tmp/scripts/lib/chokepoint-seam-guard.sh" || { rm -rf "$tmp"; return 1; }
    cp "$(dirname "$CLEAR")/../chokepoints.json" "$tmp/scripts/chokepoints.json" || { rm -rf "$tmp"; return 1; }
    cp "$(dirname "$CLEAR")/anchor-handoff.sh" "$tmp/scripts/cr/anchor-handoff.sh" || { rm -rf "$tmp"; return 1; }
}

write_marker() {
    local tmp="$1" sha="$2" lane="${3:-full}" endpoint="${4:-.git/test-origin.git}" base="${5:-}"
    if [ -z "$base" ]; then
        base=$(git -C "$tmp" rev-parse --verify refs/heads/main 2>/dev/null || echo deadbeef)
    fi
    mkdir -p "$tmp/.git/cr-pending/feat"
    printf '2026-07-16T10:00:00+02:00 | %s | %s | origin | refs/heads/feat/x | %s | %s\n' "$sha" "$lane" "$endpoint" "$base" > "$tmp/.git/cr-pending/feat/x"
}

write_ledger() {
    local tmp="$1"; shift
    : > "$tmp/.git/cr-critic-scores.jsonl"
    local l
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-critic-scores.jsonl"; done
}

avail_bad() { printf '{"kind":"avail","head":"%s","model":"coderabbit","status":"unavailable"}' "$1"; }

marker_path() { printf '%s/.git/cr-pending/feat/x' "$1"; }

case_inv1() {
    local tmp sha rc=0 out mp
    if ! make_repo; then
        echo "FAIL: invariant1 -- fixture repo setup failed" >&2
        return 1
    fi
    mp=$(marker_path "$tmp")
    write_marker "$tmp" "$sha"
    write_ledger "$tmp" "$(avail_bad "$sha")"
    out=$(cd "$tmp" && bash "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) || rc=$?
    if [ "$rc" -ne 14 ]; then
        echo "FAIL: invariant1 -- expected exit 14 (fail-closed; sole evidence is status=unavailable), got $rc: $out" >&2
        rm -rf "$tmp"
        return 1
    fi
    if [ ! -f "$mp" ]; then
        echo "FAIL: invariant1 -- marker was removed despite the fail-closed refusal" >&2
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
    echo "PASS: invariant1 (fail-closed on attempted-but-failed lanes -- sole evidence status=unavailable => exit 14, marker intact)"
    return 0
}

case_inv3() {
    local tmp sha rc=0 out mp
    if ! make_repo; then
        echo "FAIL: invariant3 -- fixture repo setup failed" >&2
        return 1
    fi
    mp=$(marker_path "$tmp")
    write_marker "$tmp" "$sha"
    write_ledger "$tmp"
    out=$(cd "$tmp" && bash "$tmp/scripts/cr/clear-review-marker.sh" 2>&1) || rc=$?
    if [ "$rc" -ne 14 ]; then
        echo "FAIL: invariant3 -- expected exit 14 (present-but-empty ledger, zero responders), got $rc: $out" >&2
        rm -rf "$tmp"
        return 1
    fi
    if [ ! -f "$mp" ]; then
        echo "FAIL: invariant3 -- marker was removed despite zero responders" >&2
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
    echo "PASS: invariant3 (zero responders refuses -- present-but-empty ledger => exit 14, marker intact)"
    return 0
}

INV5_DESTRUCTIVE='rm|unlink|shred|-delete|mv'
case_inv5() {
    local f base violation=0 hit
    for f in "$ROOT"/scripts/cr/*.sh; do
        base=$(basename "$f")
        case "$base" in
            clear-review-marker.sh|test-*.sh) continue ;;
        esac
        hit=$(grep -nE "cr-pending" "$f" 2>/dev/null             | grep -E "(^|[^[:alnum:]_])($INV5_DESTRUCTIVE)([^[:alnum:]_]|$)|(^|[[:space:]]):?>[[:space:]]*[^|&]*cr-pending") || true
        if [ -n "$hit" ]; then
            echo "FAIL: invariant5 -- $f names cr-pending/ beside a destructive verb outside clear-review-marker.sh:" >&2
            printf '%s
' "$hit" >&2
            violation=1
        fi
    done
    if [ "$violation" -ne 0 ]; then
        return 1
    fi
    echo "PASS: invariant5 (marker-clear authority stays with clear-review-marker.sh -- no non-test scripts/cr/*.sh names cr-pending/ beside rm/unlink/shred/-delete/mv/truncation)"
    return 0
}

INV7_OWNER='scripts/cr/ledger-append.sh'
INV7_RESOLVES='cr-critic-scores\.jsonl|CR_LEDGER|PANEL_LEDGER'
INV7_APPEND='appendFileSync|>>[[:space:]]*"?\$\{?(CR_LEDGER|PANEL_LEDGER|LEDGER|ledger|led)([^[:alnum:]_]|$)|>>[[:space:]]*[^|&]*cr-critic-scores\.jsonl'
inv7_exempt() {
    case "$1" in
        scripts/cr/test-*.sh|scripts/handover/test-*.sh|scripts/handover/chief-kit/test-*.sh|*.test.mjs) return 0 ;;
        scripts/lib/test-outside-contributors.sh) return 0 ;;
        scripts/handover/chief-kit/tests/testlib-ready-check.sh) return 0 ;;
    esac
    return 1
}
case_inv7x() {
    local rel bad=0
    for rel in scripts/handover/chief-kit/test-ready-check.sh scripts/handover/test-x.sh scripts/cr/test-x.sh scripts/x/y.test.mjs scripts/lib/test-outside-contributors.sh scripts/handover/chief-kit/tests/testlib-ready-check.sh; do
        inv7_exempt "$rel" || { echo "FAIL: invariant7x -- $rel is a test suite and must stay exempt" >&2; bad=1; }
    done
    for rel in scripts/handover/chief-kit/ready-check.sh scripts/handover/chief-kit/lib/test-x.sh scripts/handover/chief-kit/x-test.sh scripts/handover/chief-kit/test-x.mjs scripts/hooks/test-x.sh scripts/handover/ready-check.sh scripts/lib/test-x.sh scripts/handover/chief-kit/tests/other-lib.sh; do
        inv7_exempt "$rel" && { echo "FAIL: invariant7x -- $rel is not a test suite and must still be scanned" >&2; bad=1; }
    done
    [ "$bad" -eq 0 ] || return 1
    echo "PASS: invariant7x (the ledger-append scan exempts test suites only -- a non-test chief-kit script stays scanned)"
    return 0
}
case_inv7() {
    local rel hits listing owner_sites=0 violation=0 dir="${1:-$ROOT}"
    if [ "$#" -eq 1 ]; then
        listing=$(cat) || return 2
    else
        listing=$(cd "$ROOT" && git ls-files -- scripts 2>/dev/null) || return 2
    fi
    if [ "$#" -eq 0 ] && [ -z "$listing" ]; then
        echo "FAIL: invariant7 -- could not list tracked files under scripts/ (not a git checkout?)" >&2
        return 1
    fi
    while IFS= read -r rel; do
        case "$rel" in
            scripts/*.sh|scripts/*.mjs|scripts/*.js) ;;
            *) continue ;;
        esac
        inv7_exempt "$rel" && continue
        if [ ! -f "$dir/$rel" ]; then
            [ "$#" -eq 0 ] && continue
            return 2
        fi
        grep -qE "$INV7_RESOLVES" "$dir/$rel" || { [ "$?" -eq 1 ] && continue; return 2; }
        hits=$(grep -nE "$INV7_APPEND" "$dir/$rel") || { [ "$?" -eq 1 ] && continue; return 2; }
        [ -n "$hits" ] || continue
        if [ "$rel" = "$INV7_OWNER" ]; then
            owner_sites=$(printf '%s\n' "$hits" | wc -l | tr -d '[:space:]')
            continue
        fi
        if [ "$#" -eq 1 ]; then
            printf '%s\t%s\n' "$rel" "$INV7_OWNER"
            continue
        fi
        echo "FAIL: invariant7 -- $rel appends to the CR critic ledger; only $INV7_OWNER may:" >&2
        printf '%s\n' "$hits" >&2
        violation=1
    done <<INV7_LIST
$listing
INV7_LIST
    if [ "$#" -eq 1 ]; then return 0; fi
    if [ "$owner_sites" -eq 0 ]; then
        echo "FAIL: invariant7 -- the append scan matched ZERO sites in $INV7_OWNER. The scan is broken; this is NOT evidence of a single writer." >&2
        violation=1
    fi
    if [ "$violation" -ne 0 ]; then
        return 1
    fi
    echo "PASS: invariant7 (ledger single-writer -- $owner_sites append sites, all in $INV7_OWNER; no other non-test scripts/ source appends to the CR critic ledger)"
    return 0
}

if [ "${1:-}" = --list-new-files ]; then
    [ "$#" -eq 2 ] || exit 2
    case_inv7 "$2"
    exit $?
fi

# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"

# shellcheck source=scripts/lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || exit 1
fixture_base=$(tmpdir) || exit 1
FIXTURE_LIST="$fixture_base/paths"
: > "$FIXTURE_LIST" || exit 1
_d=''
trap 'while IFS= read -r _d; do [ -n "$_d" ] && rm -rf "$_d"; done <"$FIXTURE_LIST"; rm -rf "$fixture_base"' EXIT
tracked_fixture_dir() {
    local d
    d=$(fixture_mktemp_dir) || return 1
    printf '%s\n' "$d" >>"$FIXTURE_LIST"
    printf '%s\n' "$d"
}
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/timeout-bin.sh"

dispatch_case() {
    case "$1" in
        inv1) case_inv1 ;;
        inv3) case_inv3 ;;
        inv5) case_inv5 ;;
        inv7) case_inv7 ;;
        inv7x) case_inv7x ;;
        *) echo "test-pr-check-run: unknown case '$1'" >&2; return 10 ;;
    esac
}

if [ "${1:-}" = "--run-case" ]; then
    if [ -z "${2:-}" ]; then
        echo "test-pr-check-run: --run-case requires a case name" >&2
        exit 10
    fi
    dispatch_case "$2"
    exit $?
fi

CASE_TIMEOUT="${CASE_TIMEOUT_SECS:-120}"
if case "$CASE_TIMEOUT" in ''|*[!0-9]*) true ;; *) [ "$CASE_TIMEOUT" -eq 0 ] ;; esac; then
    echo "test-pr-check-run: CASE_TIMEOUT_SECS must be a positive integer (got '${CASE_TIMEOUT_SECS:-}') -- using default 120" >&2
    CASE_TIMEOUT=120
fi

if [ ! -f "$CLEAR" ]; then
    echo "test-pr-check-run: missing script under test: $CLEAR" >&2
    exit 1
fi

CASES=(inv1 inv3 inv5 inv7 inv7x)

echo "== /pr-check orchestration invariants =="

PASSED=0
FAIL=0

for c in "${CASES[@]}"; do
    rc=0
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 "$CASE_TIMEOUT"} bash "$0" --run-case "$c"
    rc=$?
    case "$rc" in
        0) PASSED=$((PASSED + 1)) ;;
        124|137)
            FAIL=$((FAIL + 1))
            echo "FAIL: $c timed out after ${CASE_TIMEOUT}s" >&2
            ;;
        *)
            FAIL=$((FAIL + 1))
            ;;
    esac
done

echo "test-pr-check-run: $PASSED passed, $FAIL failed"

if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0

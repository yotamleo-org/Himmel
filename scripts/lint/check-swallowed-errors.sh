#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+ / Git Bash on Windows.
# check-swallowed-errors.sh — refuse NEW swallowed errors in gate and hook scripts.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-swallowed-errors.sh - refuses a new failed read that becomes a plausible
value, in the scripts under scripts/hooks, scripts/cr, scripts/handover and scripts/ci.

Usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]
  --root DIR        the tree to scan (default: this checkout)
  --baseline FILE   the accepted counts (default: scripts/lint/swallowed-errors-baseline.txt)
  --write-baseline  write the counts of the tree to the baseline
Shapes:
  cmdsub-devnull   2>/dev/null inside $(...) on one line
  true-after-read  "|| true" or "|| :" after any $(...) or a read on the line
  default-zero     "|| echo 0" or "|| echo []", also with printf
"swallow-ok: <reason>" on the line, or on the comment line above, exempts it.
Exit: 0 clean, or the baseline was written; 1 new findings (path:line: shape: text);
      2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="$(cd "$SELF_DIR/../.." && pwd)"
BASELINE=""
WRITE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --root)           [ $# -ge 2 ] || { echo "check-swallowed-errors: --root needs a dir" >&2; exit 2; }
                          ROOT="$2"; shift 2 ;;
        --baseline)       [ $# -ge 2 ] || { echo "check-swallowed-errors: --baseline needs a file" >&2; exit 2; }
                          BASELINE="$2"; shift 2 ;;
        --write-baseline) WRITE=1; shift ;;
        *) echo "usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]" >&2; exit 2 ;;
    esac
done
[ -d "$ROOT" ] || { echo "check-swallowed-errors: root '$ROOT' is not a directory" >&2; exit 2; }
[ -n "$BASELINE" ] || BASELINE="$SELF_DIR/swallowed-errors-baseline.txt"

# shellcheck source=../lib/prim.sh
. "$SELF_DIR/../lib/prim.sh" || { echo "check-swallowed-errors: cannot load scripts/lib/prim.sh" >&2; exit 2; }
WORK="$(tmpdir)" || { echo "check-swallowed-errors: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

FILES="$WORK/files"
( cd "$ROOT" && find scripts/hooks scripts/cr scripts/handover scripts/ci -type f -name '*.sh' \
    ! -name 'test-*.sh' ! -path '*/fixtures/*' ! -path '*/testdata/*' ) > "$FILES.raw" \
    || { echo "check-swallowed-errors: file listing failed under $ROOT (fail-closed)" >&2; exit 2; }
LC_ALL=C sort "$FILES.raw" > "$FILES" || { echo "check-swallowed-errors: sort failed" >&2; exit 2; }
[ -s "$FILES" ] || { echo "check-swallowed-errors: no scripts found under $ROOT/scripts/{hooks,cr,handover,ci}" >&2; exit 2; }

export P_DEVNULL='\$\(.*2>/dev/null.*\)'
export P_TRUE='(\$\(|(^|[ \t;|&])read[ \t]).*\|\|[ \t]*(true|:)([ \t;)]|$)'
export P_ZERO="\\|\\|[ \\t]*(echo|printf)[ \\t]+(0|\"0\"|'0'|\\[\\]|\"\\[\\]\"|'\\[\\]')([ \\t;)\"'|&]|\$)"

HITS="$WORK/hits"
( cd "$ROOT" && while IFS= read -r f; do
    awk -v F="$f" '
    BEGIN { pd = ENVIRON["P_DEVNULL"]; pt = ENVIRON["P_TRUE"]; pz = ENVIRON["P_ZERO"]; prev_ok = 0 }
    {
        s = $0; sub(/^[ \t]+/, "", s)
        is_comment = (s ~ /^#/)
        ok = (index($0, "swallow-ok:") > 0)
        if (!is_comment && !ok && !prev_ok) {
            if ($0 ~ pd) printf "%s\tcmdsub-devnull\t%d\t%s\n", F, NR, s
            if ($0 ~ pt) printf "%s\ttrue-after-read\t%d\t%s\n", F, NR, s
            if ($0 ~ pz) printf "%s\tdefault-zero\t%d\t%s\n", F, NR, s
        }
        prev_ok = (is_comment && ok)
    }' "$f" || exit 2
done < "$FILES" ) > "$HITS" || { echo "check-swallowed-errors: scan failed" >&2; exit 2; }

if [ "$WRITE" -eq 1 ]; then
    awk -F'\t' '{ c[$1 "\t" $2]++ } END { for (k in c) printf "%s\t%d\n", k, c[k] }' "$HITS" | LC_ALL=C sort > "$BASELINE" \
        || { echo "check-swallowed-errors: cannot write $BASELINE" >&2; exit 2; }
    echo "check-swallowed-errors: baseline written to $BASELINE ($(wc -l < "$BASELINE" | tr -d ' ') rows)"
    exit 0
fi

[ -r "$BASELINE" ] || { echo "check-swallowed-errors: baseline '$BASELINE' not readable (fail-closed)" >&2; exit 2; }

awk -F'\t' '
FILENAME == ARGV[1] { base[$1 "\t" $2] = $3 + 0; next }
{ key = $1 "\t" $2; n[key]++; rows[key] = rows[key] sprintf("%s:%s: %s: %s\n", $1, $3, $2, $4) }
END {
    for (k in n) if (n[k] > (k in base ? base[k] : 0)) { printf "%s", rows[k]; bad = 1 }
    exit bad ? 1 : 0
}' "$BASELINE" "$HITS" > "$WORK/out"
rc=$?
if [ "$rc" -eq 1 ]; then
    LC_ALL=C sort "$WORK/out"
    echo "check-swallowed-errors: a failed read became a plausible value (listed above). Use run_or_unknown/require_ok from scripts/lib/result.sh," >&2
    echo "  or mark the line '# swallow-ok: <reason>'. Existing findings are the baseline: scripts/lint/swallowed-errors-baseline.txt." >&2
elif [ "$rc" -ne 0 ]; then
    echo "check-swallowed-errors: awk failed (rc=$rc)" >&2
    rc=2
fi
exit "$rc"

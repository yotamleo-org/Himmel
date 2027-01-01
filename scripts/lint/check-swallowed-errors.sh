#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+ / Git Bash on Windows.
# check-swallowed-errors.sh — refuse NEW swallowed errors in gate and hook scripts.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-swallowed-errors.sh - refuses a new failed read that becomes a plausible
value. Tests and fixtures are not judged.

Usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]
       check-swallowed-errors.sh --range BASE
  --range BASE      the .sh and .mjs files under scripts/ that changed between the
                    merge base of BASE and HEAD; each may hold no more findings than
                    before, and no count in the baseline may grow
  without --range   the .sh files of the whole tree under scripts/hooks, scripts/cr,
                    scripts/handover and scripts/ci, against the baseline
  --root DIR        the tree to scan (default: this checkout)
  --baseline FILE   the accepted counts (default: scripts/lint/swallowed-errors-baseline.txt)
  --write-baseline  write the counts of the tree to the baseline
Shapes:
  cmdsub-devnull   2>/dev/null inside $(...) on one line, when the line does not look at
                   the result: no "|| return 1" or "|| exit 1", no "rc=$?", no "if x=$(...)"
  true-after-read  "|| true" or "|| :" after any $(...) or a read on the line
  default-zero     "|| echo 0" or "|| echo []", also with printf
  catch-value      .mjs: a catch that answers 0, '', [], {}, true or process.exit(0)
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
RANGE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --root)           [ $# -ge 2 ] || { echo "check-swallowed-errors: --root needs a dir" >&2; exit 2; }
                          ROOT="$2"; shift 2 ;;
        --baseline)       [ $# -ge 2 ] || { echo "check-swallowed-errors: --baseline needs a file" >&2; exit 2; }
                          BASELINE="$2"; shift 2 ;;
        --write-baseline) WRITE=1; shift ;;
        --range)          [ $# -eq 2 ] && [ -n "$2" ] && [ -z "$BASELINE" ] && [ "$WRITE" -eq 0 ] || { echo "check-swallowed-errors: --range needs a base and stands alone" >&2; exit 2; }
                          RANGE="$2"; shift 2 ;;
        *) echo "usage: check-swallowed-errors.sh [--root DIR] [--baseline FILE] [--write-baseline]" >&2; exit 2 ;;
    esac
done
[ -d "$ROOT" ] || { echo "check-swallowed-errors: root '$ROOT' is not a directory" >&2; exit 2; }
[ -n "$BASELINE" ] || BASELINE="$SELF_DIR/swallowed-errors-baseline.txt"

# shellcheck source=../lib/prim.sh
. "$SELF_DIR/../lib/prim.sh" || { echo "check-swallowed-errors: cannot load scripts/lib/prim.sh" >&2; exit 2; }
WORK="$(tmpdir)" || { echo "check-swallowed-errors: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

export P_DEVNULL='\$\(.*2>/dev/null.*\)'
export P_TRUE='(\$\(|(^|[ \t;|&])read[ \t]).*\|\|[ \t]*(true|:)([ \t;)]|$)'
export P_ZERO="\\|\\|[ \\t]*(echo|printf)[ \\t]+(0|\"0\"|'0'|\\[\\]|\"\\[\\]\"|'\\[\\]')([ \\t;)\"'|&]|\$)"

export P_HANDLED='\|\|.*(return|exit)[ \t]+([1-9]|"?\$)|\|\|[ \t]*(return|exit)[ \t]*($|[;}])|;[ \t]*[a-z_]*rc=\$\?|^(if|elif|while|until)[ \t]+(![ \t]+)?[A-Za-z_][A-Za-z0-9_]*="?\$\('
OK_VALUE="(return[ \\t]+(0|''|\"\"|\\[\\]|\\{\\}|true)|process\\.exit\\(0\\))[ \\t]*;?"
export P_RETURN="^$OK_VALUE([ \\t]*\\}.*)?\$"
export P_CATCH='(^|[^.A-Za-z0-9_$])catch[ \t]*(\([^)]*\))?[ \t]*\{[ \t]*'
export P_CATCH_VALUE="${P_CATCH}${OK_VALUE}[ \\t]*\\}"
export P_PROMISE="\\.catch\\([ \\t]*(\\([^)]*\\)|[A-Za-z_\$][A-Za-z0-9_\$]*)[ \\t]*=>[ \\t]*(0|''|\"\"|\\[\\]|\\(\\{\\}\\)|true|process\\.exit\\(0\\))[ \\t]*\\)"

scan() {
    awk -v F="$1" '
    BEGIN {
        pd = ENVIRON["P_DEVNULL"]; pt = ENVIRON["P_TRUE"]; pz = ENVIRON["P_ZERO"]; prev_ok = 0
        ph = ENVIRON["P_HANDLED"]; pr = ENVIRON["P_RETURN"]; pc = ENVIRON["P_CATCH"] "$"; pv = ENVIRON["P_CATCH_VALUE"]; pp = ENVIRON["P_PROMISE"]
        js = (F ~ /\.mjs$/)
    }
    {
        s = $0; sub(/^[ \t]+/, "", s); sub(/\r$/, "", s)
        is_comment = js ? (s ~ /^(\/\/|\/\*|\*)/) : (s ~ /^#/)
        ok = (index($0, "swallow-ok:") > 0)
        if (js) {
            if (opened && s != "" && !is_comment) {
                if (!ok && !prev_ok && s ~ pr) printf "%s\tcatch-value\t%d\t%s\n", F, NR, s
                opened = 0
            }
            if (!is_comment) {
                if (!ok && !prev_ok && (s ~ pv || s ~ pp)) printf "%s\tcatch-value\t%d\t%s\n", F, NR, s
                opened = (s ~ pc && !ok && !prev_ok)
            }
        } else if (!is_comment && !ok && !prev_ok) {
            if ($0 ~ pd && s !~ ph) printf "%s\tcmdsub-devnull\t%d\t%s\n", F, NR, s
            if ($0 ~ pt) printf "%s\ttrue-after-read\t%d\t%s\n", F, NR, s
            if ($0 ~ pz) printf "%s\tdefault-zero\t%d\t%s\n", F, NR, s
        }
        prev_ok = (is_comment && ok)
    }'
}

die() { echo "check-swallowed-errors: $1, cannot evaluate" >&2; exit 2; }
at() {
    : > "$3"
    [ -n "$2" ] || return 0
    git cat-file -e "$1:$2" 2>/dev/null || return 0
    git show "$1:$2" > "$3"
}
judge_range() {
    local top before status path old rows=scripts/lint/swallowed-errors-baseline.txt red=0
    { top=$(git rev-parse --show-toplevel) && cd "$top"; } || die "not in a git work tree"
    before=$(git merge-base "$RANGE" HEAD) || die "no common commit with the base $RANGE"
    git -c diff.renameLimit=0 diff -M -C --name-status -z --diff-filter=ACMRT "$before" HEAD -- scripts > "$WORK/changed" || die "git diff failed"
    : > "$WORK/moved"
    : > "$WORK/out"
    while IFS= read -r -d '' status; do
        IFS= read -r -d '' path || die "cannot read the changed paths"
        old=$path
        case "$status" in
            [RC]*) IFS= read -r -d '' path || die "cannot read the changed paths"
                printf '%s\t%s\n' "$old" "$path" >> "$WORK/moved" ;;
            A) old="" ;;
        esac
        case "$path" in */test-*.sh | */test-*.mjs | */testlib-*.sh | */testlib-*.mjs | *.test.mjs | */fixtures/* | */testdata/*) continue ;; *.sh | *.mjs) ;; *) continue ;; esac
        { at "$before" "$old" "$WORK/was" && at HEAD "$path" "$WORK/is"; } || die "cannot read $path"
        { scan "$path" < "$WORK/was" > "$WORK/was.hits" && scan "$path" < "$WORK/is" > "$WORK/is.hits"; } || die "scan of $path failed"
        awk -F'\t' '
        FILENAME == ARGV[1] { was[$2]++; text[$2 "\t" $4] = 1; next }
        { n[$2]++; if (!(($2 "\t" $4) in text)) fresh[$2] = fresh[$2] sprintf("%s:%s: %s: %s\n", $1, $3, $2, $4)
          all[$2] = all[$2] sprintf("%s:%s: %s: %s\n", $1, $3, $2, $4) }
        END { for (k in n) if (n[k] > was[k] + 0) printf "%s", (k in fresh ? fresh[k] : all[k]) }
        ' "$WORK/was.hits" "$WORK/is.hits" >> "$WORK/out" || die "awk failed on $path"
    done < "$WORK/changed"
    { at "$before" "$rows" "$WORK/rows.was" && at HEAD "$rows" "$WORK/rows.is"; } || die "cannot read $rows"
    awk -F'\t' '
    FILENAME == ARGV[1] { from[$2] = $1; next }
    FILENAME == ARGV[2] { was[$1 "\t" $2] = $3 + 0; next }
    { old = ($1 in from) ? from[$1] : $1; if ($3 + 0 > was[old "\t" $2] + 0) print }
    ' "$WORK/moved" "$WORK/rows.was" "$WORK/rows.is" > "$WORK/grown" || die "awk failed on $rows"
    if [ -s "$WORK/out" ]; then
        LC_ALL=C sort "$WORK/out"
        advice
        red=1
    fi
    if [ -s "$WORK/grown" ]; then
        cat "$WORK/grown"
        echo "check-swallowed-errors: the baseline grew (rows above). It only goes down: handle the error, or mark the line '# swallow-ok: <reason>'." >&2
        red=1
    fi
    exit "$red"
}
advice() {
    echo "check-swallowed-errors: a failed read became a plausible value (listed above). Use run_or_unknown/require_ok from scripts/lib/result.sh," >&2
    echo "  or mark the line 'swallow-ok: <reason>' in a comment. Existing findings are the baseline: scripts/lint/swallowed-errors-baseline.txt." >&2
}
[ -z "$RANGE" ] || judge_range

FILES="$WORK/files"
( cd "$ROOT" && find scripts/hooks scripts/cr scripts/handover scripts/ci -type f -name '*.sh' \
    ! -name 'test-*.sh' ! -path '*/fixtures/*' ! -path '*/testdata/*' ) > "$FILES.raw" \
    || { echo "check-swallowed-errors: file listing failed under $ROOT (fail-closed)" >&2; exit 2; }
LC_ALL=C sort "$FILES.raw" > "$FILES" || { echo "check-swallowed-errors: sort failed" >&2; exit 2; }
[ -s "$FILES" ] || { echo "check-swallowed-errors: no scripts found under $ROOT/scripts/{hooks,cr,handover,ci}" >&2; exit 2; }

HITS="$WORK/hits"
( cd "$ROOT" && while IFS= read -r f; do scan "$f" < "./$f" || exit 2; done < "$FILES" ) > "$HITS" || { echo "check-swallowed-errors: scan failed" >&2; exit 2; }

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
    advice
elif [ "$rc" -ne 0 ]; then
    echo "check-swallowed-errors: awk failed (rc=$rc)" >&2
    rc=2
fi
exit "$rc"

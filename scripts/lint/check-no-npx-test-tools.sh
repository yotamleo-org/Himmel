#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# check-no-npx-test-tools.sh — refuse an added line that runs vitest or tsc through npx.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-no-npx-test-tools.sh - refuses an added line under scripts/ or docs/ that
runs vitest or tsc through npx.

Usage: check-no-npx-test-tools.sh --range <base> [--tip <ref>]
  <base> is compared with <ref> (default HEAD).
Exit: 0 clean; 1 findings (path:line: npx test tool: text);
      2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac
export LC_ALL=C

TOOL_RE='(^|[^A-Za-z0-9_.-])npx[ \t]+((-p|--package)[ \t]+[^ \t]+[ \t]+|-[^ \t]+[ \t]+)*(vitest|tsc)([^A-Za-z0-9_.-]|[.]([^A-Za-z0-9_-]|$)|$)'
EXEMPT_RE='^scripts/(lint/test-check-no-npx-test-tools\.sh|eval/retrieval-eval/fixtures/census-labelled-2026-11-26\.jsonl)$'
PLANNER='scripts/cr/impacted-suites.sh'
PLANNER_SUITE='scripts/cr/test-impacted-suites.sh'

usage() { echo "usage: check-no-npx-test-tools.sh --range <base> [--tip <ref>]" >&2; exit 2; }
die() { echo "check-no-npx-test-tools: $1, cannot evaluate" >&2; exit 2; }

base="" tip="HEAD"
while [ $# -gt 0 ]; do
    case "$1" in
        --range) [ $# -ge 2 ] && [ -z "$base" ] || usage; base="$2"; shift 2 ;;
        --tip)   [ $# -ge 2 ] || usage; tip="$2"; shift 2 ;;
        *)       usage ;;
    esac
done
[ -n "$base" ] || usage

top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git work tree"
cd "$top" || die "cannot enter $top"
git rev-parse -q --verify "$base^{commit}" >/dev/null || die "cannot read the base $base"
git rev-parse -q --verify "$tip^{commit}" >/dev/null || die "cannot read the tip $tip"

W="$(mktemp -d "${TMPDIR:-.}/check-no-npx-test-tools.XXXXXX")" || die "mktemp failed"  # prim-ok: runs alone, without scripts/lib
trap 'rm -rf "$W"' EXIT

git -c core.quotePath=false diff "$base" "$tip" --name-only --diff-filter=ACMRT -- scripts docs > "$W/names" || die "git diff failed"
grep -q '"' "$W/names"
case $? in
    0) die "git quotes a changed path (a double quote, backslash or control character in its name)" ;;
    1) ;;
    *) die "grep failed on the changed paths" ;;
esac

git -c core.quotePath=false diff "$base" "$tip" --src-prefix=a/ --dst-prefix=b/ -U0 --inter-hunk-context=0 --text --no-color --no-ext-diff --diff-filter=ACMRT -- scripts docs > "$W/diff" || die "git diff failed"

TOOL_RE="$TOOL_RE" EXEMPT_RE="$EXEMPT_RE" PLANNER="$PLANNER" PLANNER_SUITE="$PLANNER_SUITE" awk '
    BEGIN { toolre = ENVIRON["TOOL_RE"]; exemptre = ENVIRON["EXEMPT_RE"]; planner = ENVIRON["PLANNER"]; plannersuite = ENVIRON["PLANNER_SUITE"] }
    function offending(p, t,   u) {
        if (p ~ exemptre) return 0
        u = t
        if (p == planner) { gsub(/\*"npx[ ]vitest"\*/, "", u); gsub(/npx[ ]vitest[|]bunx[ ]vitest/, "", u) }
        if (p == plannersuite) sub(/^[ \t]*- run: npx[ ]vitest run /, "", u)
        return u ~ toolre
    }
    function span(s,   r) { r = s; sub(/^[^+]*\+/, "", r); sub(/[ ].*/, "", r); return r }
    function count(r,   n, a) { n = split(r, a, ","); return n < 2 ? 1 : a[2] + 0 }
    function first(r,   a) { split(r, a, ","); return a[1] + 0 }
    add > 0 {
        c = substr($0, 1, 1)
        if (c == "-" || c == "\\") next
        if (c == "+") {
            add--
            if (path != "") {
                t = substr($0, 2)
                if (offending(path, t)) { s = t; sub(/^[ \t]+/, "", s); printf "%s:%d: npx test tool: %s\n", path, ln, s; bad = 1 }
            }
            ln++
            next
        }
        add = 0
    }
    /^@@ / {
        o = $0; sub(/^@@ /, "", o)
        add = count(span(o)); ln = first(span(o))
        next
    }
    /^\+\+\+ / {
        path = substr($0, 7); sub(/\t$/, "", path)
        if ($0 == "+++ /dev/null") path = ""
        next
    }
    END { exit bad ? 1 : 0 }
' "$W/diff" > "$W/lines"
rc=$?
case $rc in
    0|1) ;;
    *) die "awk failed (rc=$rc)" ;;
esac

cat "$W/lines"
[ "$rc" -eq 1 ] || exit 0

echo "check-no-npx-test-tools: a new npx call of vitest or tsc in scripts/ or docs/ is refused." >&2
echo "  npx fetches code at run time, so the auto-mode classifier refuses it and pages the operator's phone." >&2
echo "  Use the package's own installed binary: cd <dir> && node_modules/.bin/vitest run <file> (or node_modules/.bin/tsc)." >&2
exit 1

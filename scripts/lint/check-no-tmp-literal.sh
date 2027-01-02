#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# check-no-tmp-literal.sh — refuse an added line that names a literal temp folder.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-no-tmp-literal.sh - refuses an added line under scripts/ that names /tmp,
/var/tmp or /dev/shm in a place that could write there. Markdown files are not judged,
nor is a comment line, a case pattern, a message in quotes, or a quoted text in a test that
is no folder, no redirect and no argument of a command that creates or deletes.

Usage:
  check-no-tmp-literal.sh --range <base> [--tip <ref>]
      the merge base of <base> and <ref> against <ref> (default HEAD)
  check-no-tmp-literal.sh --list-new-files <tree> [--range <base> [--tip <ref>]]
      list the hits in newly added files as path<TAB>line<TAB>text, with the
      allow list of <tree>; without --range it reads the index
Exit: 0 clean, or the list was printed; 1 findings (path:line: literal tmp path: text);
      2 usage error or cannot evaluate.
A file that must name those paths needs a row in scripts/lint/no-tmp-literal-allow.tsv.
EOF
        exit 0 ;;
esac
export LC_ALL=C

PATH_RE='(^|[^A-Za-z0-9_./})])(/tmp|/var/tmp|/dev/shm)([^A-Za-z0-9_-]|$)'

usage() { echo "usage: check-no-tmp-literal.sh --range <base> [--tip <ref>]" >&2; exit 2; }
die() { echo "check-no-tmp-literal: $1, cannot evaluate" >&2; exit 2; }

base="" tip="HEAD" list=""
while [ $# -gt 0 ]; do
    case "$1" in
        --range) [ $# -ge 2 ] && [ -z "$base" ] || usage; base="$2"; shift 2 ;;
        --tip)   [ $# -ge 2 ] || usage; tip="$2"; shift 2 ;;
        --list-new-files) [ $# -ge 2 ] && [ -z "$list" ] || usage; list="$2"; shift 2 ;;
        *)       usage ;;
    esac
done
[ -n "$base" ] || { [ -n "$list" ] && [ "$tip" = HEAD ]; } || usage

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)" || die "cannot find the script folder"
allow="$here/no-tmp-literal-allow.tsv"
[ -z "$list" ] || allow="$list/scripts/lint/no-tmp-literal-allow.tsv"
[ -s "$allow" ] || die "the allow list $allow is missing or empty"
[ -r "$allow" ] || die "the allow list $allow cannot be read"

top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git work tree"
cd "$top" || die "cannot enter $top"
filter=ACMRT renames=-M
if [ -z "$base" ]; then
    revs=(--cached)
else
    git rev-parse -q --verify "$base^{commit}" >/dev/null || die "cannot read the base $base"
    git rev-parse -q --verify "$tip^{commit}" >/dev/null || die "cannot read the tip $tip"
    mb="$(git merge-base "$base" "$tip" 2>/dev/null)"
    case $? in
        0) base="$mb" ;;
        1)
            base="$(git hash-object -t tree /dev/null)" || die "cannot compute the empty tree"
            echo "check-no-tmp-literal: $tip shares no history with the base, scanned in full" >&2
            ;;
        *) die "git merge-base failed for $base and $tip" ;;
    esac
    revs=("$base" "$tip")
fi
[ -z "$list" ] || { filter=A renames=--no-renames; }

W="$(mktemp -d "${TMPDIR:-.}/check-no-tmp-literal.XXXXXX")" || die "mktemp failed"
trap 'rm -rf "$W"' EXIT

git -c core.quotePath=false diff "${revs[@]}" "$renames" --name-only --diff-filter="$filter" -- scripts > "$W/names" || die "git diff failed"
grep -q '"' "$W/names"
case $? in
    0) die "git quotes a changed path (a double quote, backslash or control character in its name)" ;;
    1) ;;
    *) die "grep failed on the changed paths" ;;
esac

git -c core.quotePath=false diff "${revs[@]}" "$renames" --src-prefix=a/ --dst-prefix=b/ -U0 --text --no-color --no-ext-diff --diff-filter="$filter" -- scripts > "$W/diff" || die "git diff failed"

awk -F'\t' -v allowfile="$allow" -v pathre="$PATH_RE" -v list="$list" '
    BEGIN {
        testre = "(^|/)(test[-_][^/]*|[^/]*[.](test|spec)[.][^/]*)$"
        while ((r = getline row < allowfile) > 0) {
            if (row ~ /^[ \t]*(#|$)/) continue
            split(row, f, "\t")
            nrow++; prx[nrow] = f[1]; lrx[nrow] = f[2]
        }
        close(allowfile)
        if (r < 0) unreadable = 1
    }
    function harmless(p, raw, t,   tmp, said) {
        if (raw ~ /^[ \t]*(#([^!]|$)|\/\/|\/?\*+\/?([ \t]+[^ \t)]|[ \t]*$))/ && raw !~ /\*\/[ \t]*[^ \t]/) return 1
        tmp = "(/tmp|/var/tmp|/dev/shm)([^A-Za-z0-9_-]|$)"
        if (match(t, "^[ \t]*[(]?[^ \t=\"\x27$()]*" tmp "[^=\"\x27$()]*[)]")) {
            t = substr(t, RSTART + RLENGTH)
            if (t !~ tmp) return 1
        }
        if (t ~ ("(>[|]?|=|:-)[ \t]*[\"\x27]?" tmp) || t ~ ("(TMP|TEMP|HOME|[Dd]ir|DIR|[Rr]oot|ROOT)[A-Za-z_]*[\"\x27]?[ \t]*[:,][ \t]*[\"\x27]?" tmp)) return 0
        if (t ~ /(mkd?temp|mkdir|touch|tee|cp|mv|ln|install|cd|pushd|write[A-Za-z]*|append[A-Za-z]*|join|resolve|open)[A-Za-z]*[ \t(]/) return 0
        said = t; gsub(/"[^"]*"|\x27[^\x27]*\x27/, "\"\"", said)
        if (said ~ /(^|[^A-Za-z0-9_.-])(rm|rmdir|unlink|trap|eval|curl|wget|rsync|scp|tar|unzip|dd|sh -c|bash -c|git[^;|&]* (clone|worktree|init))[ \t]/) return 0
        if (said ~ /(rm|rmdir|unlink|exec|spawn)[A-Za-z]*\(/ || said ~ /(^|[ \t])(-o|--[a-z-]*(out|output|dir|root|dest|target|prefix|file))[= \t]+""/) return 0
        if (said ~ tmp || t ~ /[$][(]|`/ && p !~ testre) return 0
        return p ~ testre || t ~ /^[ \t]*(echo|fail|pass|die|warn|log)[ \t]+("[^"]* [^"]*"|\x27[^\x27]* [^\x27]*\x27)([ \t]*>&2)?(;[ \t]*(exit|return)[ \t]+[0-9]+)?[ \t]*;?[ \t]*(;;|[}])?[ \t]*$/
    }
    function allowed(p, t,   i) {
        for (i = 1; i <= nrow; i++) if (p ~ prx[i] && (lrx[i] == "" || t ~ lrx[i])) return 1
        return 0
    }
    function span(s,   r) { r = s; sub(/^[^+]*\+/, "", r); sub(/[ ].*/, "", r); return r }
    function count(r,   n, a) { n = split(r, a, ","); return n < 2 ? 1 : a[2] + 0 }
    function first(r,   a) { split(r, a, ","); return a[1] + 0 }
    add > 0 {
        c = substr($0, 1, 1)
        if (c == "-" || c == "\\") next
        if (c == "+") {
            add--
            if (path != "" && path !~ /\.md$/) {
                t = substr($0, 2)
                flat = t; gsub(/\/\/+/, "/", flat)
                if (flat ~ pathre && !harmless(path, t, flat) && !allowed(path, t)) { s = t; sub(/^[ \t]+/, "", s); printf (list == "" ? "%s:%d: literal tmp path: %s\n" : "%s\t%d\t%s\n"), path, ln, s; bad = 1 }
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
    END { exit unreadable ? 3 : (bad ? 1 : 0) }
' "$W/diff" > "$W/lines"
rc=$?
case $rc in
    0|1) ;;
    3) die "the allow list $allow cannot be read" ;;
    *) die "awk failed (rc=$rc)" ;;
esac

cat "$W/lines"
[ "$rc" -eq 1 ] && [ -z "$list" ] || exit 0

echo "check-no-tmp-literal: a literal /tmp, /var/tmp or /dev/shm path in a script or test is refused." >&2
echo "  /tmp is RAM on the station (decision 1672). Take the scratch folder from TMPDIR or scripts/lib/himmel-tmp.sh." >&2
echo "  A file that must name those paths gets a row, with a reason, in scripts/lint/no-tmp-literal-allow.tsv." >&2
exit 1

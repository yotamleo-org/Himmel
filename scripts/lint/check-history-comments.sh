#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
#
# check-history-comments.sh — refuse NEW ticket keys in tracked text, and NEW history comments and release numbers in code.
# Agents copy the lines they read, so a ticket-citing or review-round line spreads; the
# rule is in docs/internals/code-comments.md. Only ADDED lines are judged, so the
# existing lines never trip it.
#
# One classifier (ticket-refs.awk) and one rule list (ticket-ref-allow.tsv) sit beside
# this script and decide every line; the key pattern lives only in the list's `key` row.
#   an added line carrying a key, in any text file, is refused unless a rule row covers
#   it; in a test file a key is data except on a comment line and in four citation shapes
#   an added ceiling marker (the word and a colon), in any text file outside a whole-file row, is refused: the
#   ceiling it records belongs in the ceilings ledger (scripts/ledger/ceiling-add.sh)
# Binary files (index blob `-text`) are skipped; the diff keeps --text so a .gitattributes
# `-diff` entry cannot hide an added text line. history-ok and ticket-ok markers do not exist.
#
# Usage:
#   check-history-comments.sh --staged                       # git diff --cached (pre-commit)
#   check-history-comments.sh --range <base> [--tip <ref>]   # git diff <base> <tip>, tip defaults to HEAD (CI)
#   check-history-comments.sh --diff <file>                  # a unified diff on disk (tests)
#   add --count-comments to print one integer, the added comment lines in code files
# Exit: 0 clean · 1 findings (path:line: <reason>: <text>) · 2 cannot evaluate (fail-closed):
# the classifier or the rule list is missing or unreadable, or git/awk failed

set -uo pipefail

usage() { echo "usage: check-history-comments.sh --staged | --range <base> [--tip <ref>] | --diff <file> [--count-comments]" >&2; exit 2; }
[ $# -ge 1 ] || usage

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
classifier="$here/ticket-refs.awk"
rules="$here/ticket-ref-allow.tsv"

mode="" arg="" tip="HEAD" count=0
while [ $# -gt 0 ]; do
    case "$1" in
        --staged) [ -z "$mode" ] || usage; mode="staged"; shift ;;
        --range)  [ $# -ge 2 ] && [ -z "$mode" ] || usage; mode="range"; arg="$2"; shift 2 ;;
        --diff)   [ $# -ge 2 ] && [ -z "$mode" ] && [ -f "$2" ] || usage; mode="diff"; arg="$2"; shift 2 ;;
        --tip)    [ $# -ge 2 ] || usage; tip="$2"; shift 2 ;;
        --count-comments) count=1; shift ;;
        *)        usage ;;
    esac
done
[ -n "$mode" ] || usage
if [ "$tip" != "HEAD" ] && [ "$mode" != "range" ]; then usage; fi

for f in "$classifier" "$rules"; do
    [ -r "$f" ] || { echo "check-history-comments: cannot read $f, cannot evaluate" >&2; exit 2; }
done

DIFF="$(mktemp "${TMPDIR:-/tmp}/check-history-comments.XXXXXX")" || { echo "check-history-comments: mktemp failed" >&2; exit 2; }
BIN="$DIFF.bin"
trap 'rm -f "$DIFF" "$DIFF.out" "$BIN"' EXIT
: > "$BIN"
paths=()
case "$mode" in
    staged) root=$(git rev-parse --show-toplevel) && cd "$root" || exit 2
            merge_file=$(git rev-parse --git-path MERGE_HEAD) || exit 2
            if [ -f "$merge_file" ]; then
                . "$here/../lib/staged-net-diff.sh" || exit 2
                staged_merge_paths "$merge_file" || exit 2
                if [ "${#STAGED_NET_PATHS[@]}" -eq 0 ]; then
                    [ "$count" = 0 ] || echo 0
                    exit 0
                fi
                paths=("${STAGED_NET_PATHS[@]}")
                for path in "${paths[@]}"; do
                    staged_merge_added_diff --find-renames "$path" HEAD "${STAGED_MERGE_PARENTS[@]}" || exit 2
                done > "$DIFF"
            else
                git diff --cached HEAD -U0 --text --no-color --no-ext-diff --find-renames --diff-filter=ACMRT > "$DIFF" || exit 2
            fi ;;
    range)  git diff -U0 --text --no-color --no-ext-diff --find-renames --diff-filter=ACMRT "$arg" "$tip" > "$DIFF" || { echo "check-history-comments: git diff failed" >&2; exit 2; } ;;
    diff)   cp "$arg" "$DIFF" ;;
esac

if [ "$mode" != "diff" ]; then
    git --literal-pathspecs -c core.quotePath=false ls-files --eol -- ${paths[@]+"${paths[@]}"} 2>/dev/null | awk 'index($0, "i/-text") == 1 { sub(/^[^\t]+\t/, ""); print }' > "$BIN" \
        || { echo "check-history-comments: git ls-files failed" >&2; exit 2; }
fi

release=""
case "$mode" in
    staged) spec=":VERSION" ;;
    range)  spec="$tip:VERSION" ;;
    diff)   spec="" ;;
esac
if [ "$mode" = "diff" ]; then
    if root=$(git rev-parse --show-toplevel 2>/dev/null) && [ -r "$root/VERSION" ]; then
        release=$(head -n 1 "$root/VERSION") || exit 2
    fi
elif git cat-file -e "$spec" 2>/dev/null; then
    release=$(git show "$spec") || exit 2
    release=${release%%$'\n'*}
fi

if [ "$count" -eq 1 ]; then
    LC_ALL=C awk -f "$classifier" -v allow="$rules" -v mode=count -v binlist="$BIN" "$DIFF" > "$DIFF.out"
    rc=$?
    if [ "$rc" -ne 0 ]; then echo "check-history-comments: awk failed (rc=$rc)" >&2; exit 2; fi
    cat "$DIFF.out"
    exit 0
fi

LC_ALL=C awk -f "$classifier" -v allow="$rules" -v mode=diff -v binlist="$BIN" -v release="$release" "$DIFF" > "$DIFF.out"
rc=$?
if [ "$rc" -eq 1 ]; then
    cat "$DIFF.out"
    if grep -q ': ponytail marker: ' "$DIFF.out"; then
        echo "check-history-comments: a ponytail marker is no longer written in code or docs." >&2
        echo "  Record the ceiling with scripts/ledger/ceiling-add.sh add --file <path> --anchor <name> --ceiling <text> --trigger <text>, then delete the marker." >&2
    fi
    if grep -q ':[0-9]*: release number: ' "$DIFF.out"; then
        echo "check-history-comments: a release number is not written into code: read VERSION, or name the thing rather than the release." >&2
    fi
    if grep -v -q -e ': ponytail marker: ' -e ':[0-9]*: release number: ' "$DIFF.out"; then
        echo "check-history-comments: a ticket key in added text, or a review round, CR fix, judge qid, PR number, date or history prose in a code comment, belongs in git and Jira." >&2
        echo "  Write the reason in words; the key belongs in the commit message and PR title. A key a program reads needs a row in scripts/lint/ticket-ref-allow.tsv." >&2
    fi
    echo "  Policy: docs/internals/code-comments.md." >&2
elif [ "$rc" -ne 0 ]; then
    echo "check-history-comments: awk failed (rc=$rc)" >&2
    rc=2
fi
exit "$rc"

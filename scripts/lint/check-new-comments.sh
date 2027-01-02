#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# check-new-comments.sh — refuse a NEW code comment outside the keep list.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-new-comments.sh - refuses a new code comment outside the keep list. The
rule is in docs/internals/code-comments.md.

Usage:
  check-new-comments.sh --staged                      the index against HEAD (during a merge:
                                                      only files that differ from every parent,
                                                      and every raised row of the baseline)
  check-new-comments.sh --range <base> [--tip <ref>]  <base> against <ref> (default HEAD)
  check-new-comments.sh --proposed <path> <file>      judge <file> as the new content of <path>
  check-new-comments.sh --write-baseline              rewrite scripts/lint/comment-baseline.tsv
                                                      from the working tree
  check-new-comments.sh --code-re                     print the regex of the file names it judges
Exit: 0 clean, or the baseline or regex was written; 1 findings;
      2 usage error or cannot evaluate.
EOF
        exit 0 ;;
esac
export LC_ALL=C

usage() { echo "usage: check-new-comments.sh --staged | --range <base> [--tip <ref>] | --write-baseline | --proposed <path> <file> | --code-re" >&2; exit 2; }
die() { echo "check-new-comments: $1, cannot evaluate" >&2; exit 2; }
[ $# -ge 1 ] || usage
count_ok() { case "$1" in ''|*[!0-9]*|??????????*) return 1 ;; esac; }
gt() {
    if ! count_ok "$1" || ! count_ok "$2"; then die "cannot compare the counts '$1' and '$2'"; fi
    test "$1" -gt "$2"
    case $? in
        0) return 0 ;;
        1) return 1 ;;
        *) die "cannot compare the counts '$1' and '$2'" ;;
    esac
}
has_at() {
    if [ -z "$1" ]; then
        git --literal-pathspecs ls-files --cached -- "$2" > "$W/has" || die "cannot list the index"
    else
        git --literal-pathspecs ls-tree -r --name-only "$1" -- "$2" > "$W/has" || die "cannot list $1"
    fi
    [ -s "$W/has" ]
}
listed() {
    local r=0
    grep -qxF -- "$1" "$2" || r=$?
    [ "$r" -le 1 ] || die "grep failed on $2"
    return "$r"
}
keys() {
    local p i=0
    mkdir -p "$W/k" || die "mkdir failed"
    : > "$W/k.list"
    while IFS= read -r p; do
        i=$((i + 1))
        printf '%s' "$p" > "$W/k/$i" || die "cannot write under $W"
        printf '%s\n' "$W/k/$i" >> "$W/k.list"
    done < "$1"  # read-sink-ok: every caller passes a list the gate itself wrote under $W
    git hash-object --no-filters --stdin-paths < "$W/k.list" > "$W/k.out" || die "cannot hash the paths"
    [ "$(awk 'END { print NR }' "$W/k.out")" -eq "$i" ] || die "cannot hash the paths"
    paste "$W/k.out" "$1" > "$2" || die "paste failed"
}
unkey() {
    awk -F'\t' 'FILENAME == ARGV[1] { path[$1] = $2; next } ($1 in path) { print path[$1] "\t" $2 }' "$W/map" "$1" > "$2" || die "awk failed"
}

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
classifier="$here/comment-count.awk"
exempt_awk="$here/ticket-refs.awk"
rules="$here/ticket-ref-allow.tsv"
BL=scripts/lint/comment-baseline.tsv
CODE_RE='\.(sh|bash|zsh|ps1|psm1|py|js|mjs|cjs|ts|tsx|mts|cts|yml|yaml|css|awk)$|(^|/)[^./]+$'

mode="" arg="" tip="HEAD" arg2=""
while [ $# -gt 0 ]; do
    case "$1" in
        --staged) [ -z "$mode" ] || usage; mode="staged"; shift ;;
        --range)  [ $# -ge 2 ] && [ -z "$mode" ] || usage; mode="range"; arg="$2"; shift 2 ;;
        --write-baseline) [ -z "$mode" ] || usage; mode="write"; shift ;;
        --proposed) [ $# -ge 3 ] && [ -z "$mode" ] || usage; mode="proposed"; arg="$2"; arg2="$3"; shift 3 ;;
        --code-re) [ -z "$mode" ] || usage; mode="code-re"; shift ;;
        --tip)    [ $# -ge 2 ] || usage; tip="$2"; shift 2 ;;
        *)        usage ;;
    esac
done
[ -n "$mode" ] || usage
if [ "$tip" != "HEAD" ] && [ "$mode" != "range" ]; then usage; fi
if [ "$mode" = "code-re" ]; then printf '%s\n' "$CODE_RE"; exit 0; fi
case "$arg2" in ""|/*) ;; *) arg2="$PWD/$arg2" ;; esac

for f in "$classifier" "$exempt_awk" "$rules"; do
    [ -s "$f" ] || die "cannot read $f"
done

top="$(git rev-parse --show-toplevel)" || die "not in a git work tree"
cd "$top" || die "cannot enter $top"

W="$(mktemp -d "${TMPDIR:-/tmp}/check-new-comments.XXXXXX")" || die "mktemp failed"  # prim-ok: CI runs a base copy of this script alone, without scripts/lib
trap 'rm -rf "$W"' EXIT

judged() {
    grep -E "$CODE_RE" "$1" > "$W/code"
    [ $? -le 1 ] || die "grep failed"
    awk -f "$exempt_awk" -v allow="$rules" -v mode=comment-exempt "$W/code" > "$W/exempt" || die "the rule list did not load"
    awk 'FILENAME == ARGV[1] { x[$0] = 1; next } !($0 in x)' "$W/exempt" "$W/code" > "$2" || die "awk failed"
}

count_of() {
    local c
    c="$(awk -f "$3" -v mode=count -v path="$1" "$2")" || die "the classifier failed on $1"
    count_ok "$c" || die "the classifier printed no count for $1"
    printf '%s\n' "$c"
}

base_max() {
    local best=0 parent was src src_key budget pm
    for parent in "$base" ${parents[@]+"${parents[@]}"}; do
        was="$(awk -F'\t' -v p="$1" -v parent="$parent" '$1 == p && $3 == parent { print $2; exit }' "$W/renames")" || die "cannot look up rename source"
        src="${was:-$2}"
        if [ "${#parents[@]}" -gt 0 ] && [ -n "$was" ] && [ "${kind-}" = B ] && has_at "$parent" "$BL"; then
            src_key=$(printf '%s' "$was" | git hash-object --stdin) || die "cannot hash $was"
            budget=$(git show "$parent:$BL" | awk -F'\t' -v key="$src_key" '$1 == key { n = $2 } END { print n + 0 }') || die "cannot read rename allowance at $parent"
            if gt "$budget" "$best"; then best=$budget; fi
        fi
        if ! has_at "$parent" "$src"; then
            src="$1"
            has_at "$parent" "$src" || continue
        fi
        git show "$parent:$src" > "$W/blob" || die "cannot read $src at the base"
        pm="$(count_of "$1" "$W/blob" "$3")" || exit 2
        if gt "$pm" "$best"; then best="$pm"; fi
    done
    printf '%s\n' "$best"
}

remedy() {
    echo "check-new-comments: a new code comment outside the keep list is refused." >&2
    echo "  Delete it and let a name, a type or a test say it. A constraint forced by an external" >&2
    echo "  dependency, platform or protocol stays when the comment opens with its link." >&2
    echo "  A rationale goes in the commit message body (or the PR body); a decision worth keeping is a record in the state repo's specs/decisions/." >&2
    if [ "${moved:-0}" -eq 1 ]; then
        echo "  A renamed file's baseline row moves with it, in the PR that renames the file (never in a sweep PR): run bash scripts/lint/check-new-comments.sh --write-baseline." >&2
    fi
    echo "  The baseline only goes down. Policy: docs/internals/code-comments.md." >&2
}

added_ranges() {
    if [ "${#parents[@]}" -gt 0 ] && [ "$mode" != proposed ]; then
        git --literal-pathspecs -c core.quotePath=false diff --cached "$base" -U0 --text --no-color --no-ext-diff --dst-prefix=b/ -- "$1" > "$W/diff" || return 2
    fi
    awk -v want="$1" '
        /^\+\+\+ / { on = (substr($0, 7) == want); next }
        on && /^@@ / {
            r = $0; sub(/^@@ -[0-9,]+ \+/, "", r); sub(/ .*/, "", r)
            n = split(r, ab, ","); if (n < 2) ab[2] = 1
            if (ab[2] > 0) out = out (out == "" ? "" : ",") ab[1] ":" ab[2]
        }
        END { print out }
    ' "$W/diff"
}

proposed() {
    local p="$1" file="$2" src="$1" n m before ranges limit key merge_file
    printf '%s\n' "$p" > "$W/one"
    judged "$W/one" "$W/one.j"
    [ -s "$W/one.j" ] || exit 0
    git rev-parse -q --verify "HEAD^{commit}" >/dev/null || die "cannot read HEAD"
    base=HEAD
    parents=()
    merge_file=$(git rev-parse --git-path MERGE_HEAD) || die "cannot locate MERGE_HEAD"
    if [ -f "$merge_file" ]; then
        while IFS= read -r key || [ -n "$key" ]; do
            case "$key" in ''|*[!0-9a-f]*) die "invalid merge parent in $merge_file" ;; esac
            parents+=("$key")
        done < "$merge_file"
    fi
    git -c core.quotePath=false diff --cached --find-renames --name-status HEAD > "$W/status" || die "git diff failed"
    awk -F'\t' -v p="$p" '$1 ~ /^R/ && $3 == p { print $3 "\t" $2 "\tHEAD"; exit }' "$W/status" > "$W/renames" || die "cannot list renames"
    if [ -s "$W/renames" ]; then src="$(awk -F'\t' '{ print $2 }' "$W/renames")"; fi
    n="$(count_of "$p" "$file" "$classifier")" || exit 2
    if [ -f "$p" ]; then
        before="$(count_of "$p" "$p" "$classifier")" || exit 2
    else
        before=0
    fi
    m="$(base_max "$p" "$src" "$classifier")" || exit 2
    if ! has_at HEAD "$BL"; then
        git show ":$BL" > "$W/index.tsv" 2>/dev/null || die "$BL is absent at HEAD and in the index"
        key="$(printf '%s' "$p" | git hash-object --stdin)" || die "cannot hash $p"
        limit="$(awk -F'\t' -v key="$key" '$1 == key { n = $2 } END { print n + 0 }' "$W/index.tsv")" || die "awk failed"
        if gt "$limit" "$m"; then m="$limit"; fi
    fi
    gt "$n" "$m" || exit 0
    gt "$n" "$before" || exit 0
    mkdir -p "$W/a/$(dirname "$p")" "$W/b/$(dirname "$p")" || die "mkdir failed"
    if [ -f "$p" ]; then cp "$p" "$W/a/$p" || die "cp failed"; else : > "$W/a/$p"; fi
    cp "$file" "$W/b/$p" || die "cp failed"
    (cd "$W" && git diff --no-index -U0 --text --no-color --no-ext-diff --no-prefix "a/$p" "b/$p" > "$W/diff")
    [ $? -le 1 ] || die "cannot diff the proposed content"
    echo "$p: $n comment lines outside the keep list, the base's version of the file holds $m"
    ranges="$(added_ranges "$p")" || die "cannot read added lines"
    if [ -n "$ranges" ]; then
        awk -f "$classifier" -v mode=list -v ranges="$ranges" -v path="$p" "$file" | sed 's/^/  /'
    fi
    remedy
    exit 1
}

if [ "$mode" = "proposed" ]; then proposed "$arg" "$arg2"; fi

if [ "$mode" = "write" ]; then
    git -c core.quotePath=false ls-files > "$W/all" || die "git ls-files failed"
    judged "$W/all" "$W/paths"
    : > "$W/rows"
    while IFS= read -r p; do
        if [ -f "$p" ] && [ ! -L "$p" ]; then printf './%s\0' "$p"; fi
    done < "$W/paths" > "$W/paths0"
    if [ -s "$W/paths0" ]; then
        xargs -0 awk -f "$classifier" -v mode=tree < "$W/paths0" | sed 's|^\./||' > "$W/rows" || die "the classifier failed"
    fi
    awk -F'\t' '{ print $1 }' "$W/rows" > "$W/named" || die "awk failed"
    keys "$W/named" "$W/map"
    awk -F'\t' 'FILENAME == ARGV[1] { key[$2] = $1; next } { print key[$1] "\t" $2 }' "$W/map" "$W/rows" > "$W/keyed" || die "awk failed"
    sort "$W/keyed" > "$BL" || die "cannot write $BL"
    echo "check-new-comments: wrote $BL ($(awk -F'\t' '{ n += $2 } END { print NR " files, " n + 0 " comment lines" }' "$BL"))"
    exit 0
fi

parents=()
case "$mode" in
    staged) base=HEAD
            merge_file=$(git rev-parse --git-path MERGE_HEAD) || die "cannot locate MERGE_HEAD"
            if [ -f "$merge_file" ]; then
                . "$here/../lib/staged-net-diff.sh" || die "cannot load staged-net-diff"
                staged_merge_paths "$merge_file" || die "cannot scope the merge"
                [ "${#STAGED_NET_PATHS[@]}" -gt 0 ] || exit 0
                parents=("${STAGED_MERGE_PARENTS[@]}")
            fi
            tipspec=":" tiprev=""
            set -- --cached "$base" ;;
    range)  base="$arg"
            tipspec="$tip:" tiprev="$tip"
            set -- "$base" "$tip" ;;
esac

if [ "${#parents[@]}" -gt 0 ]; then
    for p in "${STAGED_NET_PATHS[@]}"; do
        case "$p" in *[[:cntrl:]]*|*\"*|*\\*) die "git quotes a changed path" ;; esac
        printf '%s\n' "$p" || die "cannot write changed paths"
    done > "$W/touched"
else
    git -c core.quotePath=false diff "$@" --name-status --find-renames --diff-filter=ACMRT > "$W/status" || die "git diff failed"
    git -c core.quotePath=false diff "$@" -U0 --text --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ --find-renames --diff-filter=ACMRT > "$W/diff" || die "git diff failed"
    grep -q "$(printf '\t')\"" "$W/status"
    case $? in
        0) die "git quotes a changed path (a double quote, backslash or control character in its name)" ;;
        1) ;;
        *) die "grep failed on the changed paths" ;;
    esac
    awk -F'\t' '{ print $NF }' "$W/status" > "$W/touched" || die "cannot list changed paths"
fi
cp "$W/touched" "$W/indiff" || die "cp failed"
recount=0
if listed "scripts/lint/comment-count.awk" "$W/indiff"; then
    git show "${tipspec}scripts/lint/comment-count.awk" > "$W/tip.awk" || die "cannot read the classifier at the tip"
    recount=1
fi
if [ "${#parents[@]}" -eq 0 ]; then
    awk -F'\t' -v parent="$base" '$1 ~ /^R/ { print $3 "\t" $2 "\t" parent }' "$W/status" > "$W/renames" || die "cannot list renames"
else
    : > "$W/renames"
    for parent in "$base" "${parents[@]}"; do
        git -c core.quotePath=false diff --cached --no-renames --diff-filter=AD --name-status "$parent" -- > "$W/changes" || die "cannot list rename candidates at $parent"
        possible=$(awk -F'\t' 'FILENAME == ARGV[1] { net[$0] = 1; next }
            $1 == "D" { source = 1 } $1 == "A" && $2 in net { dest = 1 }
            END { print (source && dest) ? 1 : 0 }
        ' "$W/touched" "$W/changes") || die "cannot check rename candidates"
        [ "$possible" = 1 ] || continue
        git -c core.quotePath=false diff --cached --find-renames -l0 --diff-filter=R --name-status "$parent" -- > "$W/parent.renames" || die "cannot list renames against $parent"
        awk -F'\t' -v parent="$parent" 'FILENAME == ARGV[1] { net[$0] = 1; next }
            $3 in net { if ($2 ~ /^"/) exit 2; print $3 "\t" $2 "\t" parent }
        ' "$W/touched" "$W/parent.renames" >> "$W/renames" || die "cannot read a rename source at $parent"
    done
fi

git show "$tipspec$BL" > "$W/tip.tsv" 2>/dev/null || die "$BL is absent at the tip"
git rev-parse -q --verify "$base^{commit}" >/dev/null || die "cannot read the base $base"
has_base=0
: > "$W/base.tsv"
if has_at "$base" "$BL"; then
    git show "$base:$BL" > "$W/base.tsv" || die "cannot read $BL at the base"
    has_base=1
fi
for other in ${parents[@]+"${parents[@]}"}; do
    has_at "$other" "$BL" || continue
    git show "$other:$BL" >> "$W/base.tsv" || die "cannot read $BL at $other"
    has_base=1
done
for f in tip base; do
    awk -F'\t' '$2 !~ /^[0-9]+$/ || length($2) > 9 { bad = 1 } END { exit bad }' "$W/$f.tsv" || die "a row of $BL at the $f carries no count of at most 9 digits"
done
if [ "${#parents[@]}" -gt 0 ]; then
    awk -F'\t' '!($1 in m) || $2 + 0 > m[$1] + 0 { m[$1] = $2 } END { for (k in m) print k "\t" m[k] }' "$W/base.tsv" > "$W/base.max" || die "awk failed"
    mv "$W/base.max" "$W/base.tsv" || die "mv failed"
fi
awk -F'\t' '{ print $2 }' "$W/renames" > "$W/named" || die "awk failed"
sort -u "$W/named" "$W/touched" > "$W/named.u" || die "sort failed"
keys "$W/named.u" "$W/map"
: > "$W/loose"
if [ "$has_base" -eq 1 ]; then
    raised() {
        awk -F'\t' '
            FILENAME == ARGV[1] { b[$1] = $2; next }
            FILENAME == ARGV[2] { m[$1] = 1; next }
            !($1 in m) && $2 + 0 > b[$1] + 0 { print $1 "\t" $2 "\t" b[$1] + 0 }
        ' "$W/base.tsv" "$W/map" "$W/tip.tsv" > "$W/loose" || die "awk failed"
    }
    raised
    if [ -s "$W/loose" ]; then
        if [ -z "$tiprev" ]; then
            git -c core.quotePath=false ls-files --cached > "$W/tree" || die "cannot list the index"
        else
            git -c core.quotePath=false ls-tree -r --name-only "$tiprev" > "$W/tree" || die "cannot list $tiprev"
        fi
        git -c core.quotePath=false ls-tree -r --name-only "$base" >> "$W/tree" || die "cannot list $base"
        sort -u "$W/tree" > "$W/tree.u" || die "sort failed"
        judged "$W/tree.u" "$W/tree.j"
        keys "$W/tree.j" "$W/map.all"
        cat "$W/map.all" >> "$W/map" || die "cat failed"
        raised
    fi
fi
unkey "$W/tip.tsv" "$W/tip.p"
unkey "$W/base.tsv" "$W/base.p"
if [ "$has_base" -eq 1 ]; then
    awk -F'\t' 'FILENAME == ARGV[1] { b[$1] = $2; next } !($1 in b) || b[$1] != $2 { print $1 }' "$W/base.p" "$W/tip.p" >> "$W/touched" || die "awk failed"
fi
sort -u "$W/touched" > "$W/touched.u" || die "sort failed"
judged "$W/touched.u" "$W/paths"

: > "$W/counts"
awk -v at="$tipspec" '{ print at $0 }' "$W/paths" > "$W/specs" || die "awk failed"
git cat-file --batch < "$W/specs" > "$W/blobs" || die "cannot read the files at the tip"
python3 -I -c '
import os, sys
top, paths, blobs = sys.argv[1:]
with open(paths, encoding="utf-8", errors="surrogateescape") as names, open(blobs, "rb") as packed:
    for name in names:
        name = name.rstrip("\n")
        head = packed.readline().split()
        if head[-1] == b"missing":
            continue
        if head[-2] != b"blob":
            sys.exit(name + " is no file at the tip")
        content = packed.read(int(head[-1]))
        packed.read(1)
        os.makedirs(os.path.join(top, os.path.dirname(name)), exist_ok=True)
        with open(os.path.join(top, name), "wb") as out:
            out.write(content)
' "$W/tip" "$W/paths" "$W/blobs" || die "cannot unpack the files at the tip"
count_of none.sh /dev/null "$classifier" > "$W/none" || exit 2
if [ -d "$W/tip" ]; then
    (cd "$W/tip" && find . -type f -print0 | xargs -0 awk -f "$classifier" -v mode=tree) | sed 's|^\./||' > "$W/found" || die "the classifier failed"
else
    : > "$W/found"
fi
awk -F'\t' 'FILENAME == ARGV[1] { n[$1] = $2; next } { print $1 "\t" n[$1] + 0 }' "$W/found" "$W/paths" > "$W/counts" || die "awk failed"

awk -F'\t' -v has_base="$has_base" -v merge="${#parents[@]}" '
    FILENAME == ARGV[1] { if (!merge) from[$1] = $2; next }
    FILENAME == ARGV[2] { base[$1] = $2 + 0; next }
    FILENAME == ARGV[3] {
        tip[$1] = $2 + 0
        if (!has_base) next
        lim = ($1 in base) ? base[$1] : (($1 in from) && (from[$1] in base)) ? base[from[$1]] : 0
        if ($2 + 0 > lim) printf "B\t%s\t%d\t%d\n", $1, $2, lim
        next
    }
    {
        if ($2 + 0 > tip[$1] + 0) printf "A\t%s\t%d\t%d\n", $1, $2, tip[$1] + 0
        else if (has_base && $2 + 0 > 0) printf "T\t%s\t%d\t%d\n", $1, $2, tip[$1] + 0
    }
' "$W/renames" "$W/base.p" "$W/tip.p" "$W/counts" > "$W/raw" || die "awk failed"
awk -F'\t' '{ printf "B\trow %s, which names no file at the tip or the base,\t%d\t%d\n", $1, $2, $3 }' "$W/loose" >> "$W/raw" || die "awk failed"

: > "$W/findings"
while IFS="$(printf '\t')" read -r kind p n lim; do
    if [ "$kind" != "B" ] && ! listed "$p" "$W/indiff"; then continue; fi
    capper="$classifier"
    if [ "$recount" -eq 1 ] && ! listed "$p" "$W/indiff"; then capper="$W/tip.awk"; fi
    m="$(base_max "$p" "$p" "$capper")" || exit 2
    gt "$n" "$m" || continue
    if [ "$kind" = "B" ] && gt "$m" "$lim"; then lim="$m"; fi
    if [ "$kind" = "T" ]; then lim="$m"; fi
    printf '%s\t%s\t%s\t%s\n' "$kind" "$p" "$n" "$lim" >> "$W/findings"
done < "$W/raw"

[ -s "$W/findings" ] || exit 0

moved=0
while IFS="$(printf '\t')" read -r kind p n lim; do
    if [ "$kind" = "B" ]; then
        echo "$BL: $p raised to $n, the base allows $lim"
        continue
    fi
    if [ "$kind" = "T" ]; then
        echo "$p: $n comment lines outside the keep list, the base's version of the file holds $lim"
    else
        echo "$p: $n comment lines outside the keep list, baseline $lim"
    fi
    r="$(added_ranges "$p")" || die "cannot read added lines"
    git show "$tipspec$p" > "$W/blob" 2>/dev/null || die "cannot read $p at the tip"
    if [ -n "$r" ]; then
        awk -f "$classifier" -v mode=list -v ranges="$r" -v path="$p" "$W/blob" | sed 's/^/  /'
    fi
    if grep -q "^$(printf '%s' "$p" | sed 's/[][\.*^$]/\\&/g')$(printf '\t')" "$W/renames"; then moved=1; fi
done < "$W/findings"

remedy
exit 1

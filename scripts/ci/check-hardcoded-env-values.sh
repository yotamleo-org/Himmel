#!/usr/bin/env bash
# Platform guard: any POSIX bash 3.2+.
#
# check-hardcoded-env-values.sh [<base> | --staged | --tree] — refuse NEW
# hardcoded environment values (repo/owner slugs, Pages URLs, GHCR owner paths,
# absolute home paths, Atlassian hosts, Jira field ids, the Jira project key in a
# jira-mirror path or a `project = <KEY>` JQL clause) in the lines added by
# <base>...HEAD (default origin/main, else main; tip is PRE_COMMIT_TO_REF, else
# HEAD). --staged scans the index instead (the pre-commit hook). --tree scans
# every tracked file at the tip for every class except repo-slug, whose existing
# hits are the inventory in docs/internals/hardcoded-env-values.md, and
# jira-project-key, whose existing hits are the callers still moving onto
# scripts/lib/jira-project.sh.
#
# Skipped: paths matching an ERE in hardcoded-env-values-allow.txt (tests,
# fixtures, docs, templates), comment-only lines, and a line carrying
# `env-literal-ok: <reason>` (a marker with no reason does not count).
# A line in a carried folder also passes when the makers' own file has that exact
# line at the commit pinned in the folder's VENDORED.md; a line of ours does not.
# The pin must lie in the history of the makers' default branch, so a commit of a
# fork does not count. Without an answer from GitHub the line stays refused.
# Values belong in ~/.himmel/config.json via scripts/lib/env-value.sh, or in
# discovery (git origin, gh).
#
# Exit: 0 clean; 1 at least one new literal; 2 usage / git failure.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
allow="$here/hardcoded-env-values-allow.txt"
tip="${PRE_COMMIT_TO_REF:-HEAD}"
mode=range
base=""
for arg in "$@"; do
    case "$arg" in
        --staged) mode=staged ;;
        --tree) mode=tree ;;
        *) base="$arg" ;;
    esac
done

[ -f "$allow" ] || { echo "check-hardcoded-env-values: allowlist missing: $allow" >&2; exit 2; }

diff_args=(-U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --diff-filter=AMR)
case "$mode" in
    staged)
        diff_cmd=(git diff --cached "${diff_args[@]}")
        base=HEAD
        tip=""
        ;;
    tree)
        empty_tree=$(git hash-object -t tree /dev/null) || { echo "check-hardcoded-env-values: cannot name the empty tree" >&2; exit 2; }
        diff_cmd=(git diff "${diff_args[@]}" "$empty_tree" "$tip")
        base="$tip"
        ;;
    *)
        if [ -z "$base" ]; then
            for candidate in origin/main main; do
                if git rev-parse --verify -q "$candidate^{commit}" >/dev/null; then base="$candidate"; break; fi
            done
        fi
        [ -n "$base" ] || { echo "check-hardcoded-env-values: no usable base ref" >&2; exit 2; }
        git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "check-hardcoded-env-values: unknown base '$base'" >&2; exit 2; }
        diff_cmd=(git diff "${diff_args[@]}" "$base...$tip")
        ;;
esac

tree=0
[ "$mode" = tree ] && tree=1

copies=""
trap '[ -z "$copies" ] || rm -rf "$copies"' EXIT

# makers_git <git args>: git without the repo settings a hook exports
makers_git() {
    (
        for v in $(git rev-parse --local-env-vars); do unset "$v"; done
        GIT_TERMINAL_PROMPT=0 git "$@"
    )
}

# carried_line <file> <line text>: is this line in the makers' file at the pinned commit?
# The makers' repo must already be named on the base, so one change cannot bring its own.
# --tree has no earlier commit to compare with; the range scan of the pull request did that.
carried_line() {
    local file="$1" body="$2" dir="$1" record upstream pin known copy theirs
    while :; do
        case "$dir" in */*) dir="${dir%/*}" ;; *) return 1 ;; esac
        record=$(git show "$tip:$dir/VENDORED.md" 2>/dev/null) && break
    done
    upstream=$(awk '$1 == "upstream_repo:" { print $2; exit }' <<< "$record")
    pin=$(awk '$1 == "pinned_commit:" { print $2; exit }' <<< "$record")
    [[ "$upstream" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || return 1
    [[ "$pin" =~ ^[0-9a-f]{40}$ ]] || return 1
    known=$(git show "$base:$dir/VENDORED.md" 2>/dev/null) || return 1
    known=$(awk '$1 == "upstream_repo:" { print $2; exit }' <<< "$known")
    [ "$known" = "$upstream" ] || return 1
    [ -n "$copies" ] || copies=$(mktemp -d "${TMPDIR:-/tmp}/carried.XXXXXX") || return 1
    copy="$copies/${upstream#https://github.com/}"
    [ -d "$copy" ] || makers_git clone -q --bare --single-branch --filter=blob:none "$upstream" "$copy" || return 1
    makers_git -C "$copy" merge-base --is-ancestor "$pin" HEAD || return 1
    theirs=$(makers_git -C "$copy" show "$pin:${file#"$dir"/}") || return 1
    grep -Fxq -- "$body" <<< "$theirs"
}

rc=0
hits=$("${diff_cmd[@]}" | awk -v allowfile="$allow" -v tree="$tree" '
BEGIN {
    n = 0
    while ((getline line < allowfile) > 0) {
        if (line ~ /^[[:space:]]*(#|$)/) continue
        allow[n++] = line
    }
    close(allowfile)
    k = 0
    cls[k] = "repo-slug";     re[k++] = "yotamleo(-org)?/[A-Za-z0-9._-]+"
    cls[k] = "pages-url";     re[k++] = "[A-Za-z0-9-]+\\.github\\.io"
    cls[k] = "ghcr-image";    re[k++] = "ghcr\\.io/[A-Za-z0-9]"
    cls[k] = "home-path";     re[k++] = "(^|[^A-Za-z0-9_.}-])/home/[a-z][a-z0-9_-]*"
    cls[k] = "jira-host";     re[k++] = "[A-Za-z0-9}-]\\.atlassian\\.net"
    cls[k] = "jira-field-id"; re[k++] = "customfield_[0-9]+"
    cls[k] = "jira-project-key"; re[k++] = "jira-mirror/himmel([^a-z0-9_]|$)|project[[:space:]]*=[[:space:]]*[\"\047]?himmel([^a-z0-9_]|$)"
    nclass = k
}
/^diff --git / { inhdr = 1; next }
inhdr && /^\+\+\+ / {
    file = $0; sub(/^\+\+\+ b\//, "", file)
    skip = 0
    for (i = 0; i < n; i++) if (file ~ allow[i]) { skip = 1; break }
    next
}
/^@@ / { inhdr = 0; lineno = $0; sub(/^@@ -[0-9,]+ \+/, "", lineno); sub(/[, ].*/, "", lineno); lineno += 0; next }
/^\+/ {
    body = substr($0, 2)
    cur = lineno++
    if (skip) next
    if (body ~ /^[[:space:]]*(#|\/\/)/) next
    if (body ~ /env-literal-ok:[[:space:]]*[^[:space:]]/) next
    for (c = 0; c < nclass; c++) {
        if (tree && (cls[c] == "repo-slug" || cls[c] == "jira-project-key")) continue
        scan = body
        if (cls[c] == "jira-project-key") scan = tolower(scan)
        if (cls[c] == "home-path") gsub(/\/home\/runner([^a-z0-9_-]|$)/, " ", scan)
        if (scan ~ re[c]) {
            printf "%s:%d: %s: %s\n", file, cur, cls[c], body
            break
        }
    }
}
') || rc=$?
[ "$rc" -eq 0 ] || { echo "check-hardcoded-env-values: git diff failed" >&2; exit 2; }

bad=0
while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    rest="${hit#*: }"
    carried_line "${hit%%:*}" "${rest#*: }" && continue
    printf '%s\n' "$hit"
    bad=$((bad + 1))
done <<< "$hits"
[ "$bad" -eq 0 ] && exit 0
echo "check-hardcoded-env-values: $bad new hardcoded value(s). Read it from config (scripts/lib/env-value.sh) or discover it; if it is an intentional identity, add \`env-literal-ok: <reason>\` on the line." >&2
exit 1

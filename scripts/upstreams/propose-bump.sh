#!/usr/bin/env bash
# scripts/upstreams/propose-bump.sh - turn one outdated skill of the nightly issue into a change of its own.
# Usage: propose-bump.sh rows (issue text on stdin, prints "name<TAB>current<TAB>target" for each row a commit number can repair) |
#        write <name> <current> <target> <body-file> (changes the files of this checkout and writes the pull request's text) |
#        open <scratch folder> (what rows printed on stdin; opens one pull request for each, in a checkout nobody works in)
# Exit 0 done, 1 nothing to change, 2 refused; open: 1 when a row could not be proposed. Needs gh for write and open.
set -uo pipefail

die() { echo "propose-bump: $*" >&2; exit 2; }
root=${PROPOSE_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)} && cd "$root" || exit 2
holds=scripts/upstreams/pin-holds.json

rows() {
    awk -F ' *[|] *' -v OFS='\t' '$3 == "upstream pin" && $2 ~ /^[A-Za-z0-9._-]+$/ && $4 ~ /^[0-9a-f]+$/ && $5 ~ /^[0-9a-f]+$/ && length($4) >= 7 && length($5) >= 7 { print $2, $4, $5 }'
}

pinned() {
    python3 -I - "$1" <<'PY'
import json, sys
name = sys.argv[1]
for p in json.load(open("marketplace/.claude-plugin/marketplace.json"))["plugins"]:
    source = p.get("source")
    if p["name"] == name and isinstance(source, dict) and source.get("sha"):
        url = source.get("repo") or source.get("url") or ""
        print(source["sha"], url.removeprefix("https://github.com/").removesuffix(".git"))
        sys.exit()
entry = json.load(open("scripts/plugin-upstreams.json")).get(name) or {}
if entry.get("track") == "head" and entry.get("ref"):
    print(entry["ref"], entry["upstream_repo"])
PY
}

held() {
    jq -r --arg name "$1" '.holds[] | select(.eco == "plugin" and .key == $name) | .reason' "$holds"
}

write() {
    local name=$1 current=$2 target=$3 body=$4 sha repo new files reason changed count
    read -r sha repo <<< "$(pinned "$name")"
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] && [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "$name has no commit number of its own here"
    case "$sha" in "$target"*) return 1 ;; "$current"*) ;; *) die "$name stands at ${sha:0:7}, not at $current" ;; esac
    new=$(gh api "repos/$repo/commits/$target" --jq .sha) && [[ "$new" =~ ^[0-9a-f]{40}$ ]] || die "$repo does not know $target"
    changed=$(gh api "repos/$repo/compare/$sha...$new" --jq '.files[] | "- \(.status): \(.filename)"') || die "$repo cannot compare the two versions"
    count=$(grep -c . <<< "$changed")
    files=$(git grep -lF -e "${sha:0:10}" -- . ":(exclude)$holds") || die "no file names $sha"
    while IFS= read -r file; do
        OLD=$sha NEW=$new perl -pi -e 's/\b\Q$ENV{OLD}\E\b/$ENV{NEW}/g; my $o = substr($ENV{OLD}, 0, 10); my $n = substr($ENV{NEW}, 0, 10); s/\b$o\b/$n/g' "$file" || die "cannot change $file"
    done <<< "$files"
    reason=$(held "$name") || die "the list of held versions cannot be read"
    {
        printf '## User summary\n\nThe skill %s moves to the newest version its maker published. Nothing else changes for you.\n\n' "$name"
        printf '## Release note\n\n- update: the skill %s is current\n\n' "$name"
        printf '## Read this first\n\nA robot made this pull request. Agents obey the text of a skill, so somebody reads what is new before it goes in: https://github.com/%s/compare/%s...%s\n\n' "$repo" "$sha" "$new"
        [ -z "$reason" ] || printf 'An earlier version was held back, because %s. Check whether that still holds.\n\n' "$reason"
        printf 'Its checks start when the reader closes this pull request and opens it again. If the new version must not go in, give it a row in `%s` and close this.\n\n' "$holds"
        printf 'Files the maker changed (%s):\n\n%s\n\n' "$count" "$(head -n 60 <<< "$changed" | tr -d '`@<>')"
        printf '## Proof\n\nThe checks of this pull request. Before/after: not needed, because only the number of the version changes here.\n'
    } > "$body"
}

open_all() {
    local dir=$1 ticket name current target branch title rc failed=0
    gh pr list --state all --author app/github-actions --limit 300 --json headRefName,state --jq '.[] | [.headRefName, .state] | @tsv' > "$dir/proposed" || die "cannot read the pull requests"
    ticket=$(git log -1 -E --grep='^[a-z]+([(][^)]*[)])?: [[][A-Z]+-[0-9]+[]]' --format=%s origin/main | sed -E 's/^[^[]*([[][A-Z]+-[0-9]+[]]).*/\1/')
    while IFS=$'\t' read -r name current target; do
        branch=chore/update-$name-$target title="chore(deps): $ticket $name moves to $target"
        if awk -F '\t' -v name="chore/update-$name-" -v branch="$branch" '$1 == branch || ($2 == "OPEN" && index($1, name) == 1 && substr($1, length(name) + 1) ~ /^[0-9a-f]+$/) { found = 1 } END { exit !found }' "$dir/proposed"; then
            echo "$name: a pull request is open, or $target was proposed before"
            continue
        fi
        git switch -q --discard-changes -C "$branch" origin/main || die "cannot start from main"
        rc=0; (write "$name" "$current" "$target" "$dir/body.md") || rc=$?
        case "$rc" in
            0) ;;
            1) echo "$name: main has $target already"; continue ;;
            *) failed=1; continue ;;
        esac
        if ! { git commit -qam "$title" && git push -q origin "$branch"; }; then
            failed=1
        elif ! gh pr create --base main --head "$branch" --title "$title" --body-file "$dir/body.md"; then
            git push -q origin --delete "$branch"
            failed=1
        fi
    done
    return "$failed"
}

case "${1:-}:$#" in
    rows:1) rows ;;
    write:5) write "$2" "$3" "$4" "$5" ;;
    open:2) open_all "$2" ;;
    *) die "usage: propose-bump.sh rows | write <name> <current> <target> <body-file> | open <scratch folder>" ;;
esac

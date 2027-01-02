#!/usr/bin/env bash
# A plugin that changed since the last release needs a higher number, or an installed copy never gets the change.
set -uo pipefail

dir=marketplace/plugins
usage() {
    cat <<'USAGE'
usage: plugin-versions.sh check <last release> <commit>   names each changed plugin that still has the old number
       plugin-versions.sh raise <last release>            raises those in this checkout, by one in the last place
exit: 0 every changed plugin has a new number; 1 one has not; 2 usage, or something could not be read
USAGE
}
die() { echo "plugin-versions: $*" >&2; exit 2; }
number() { jq -er '.version | select(type == "string" and test("^[0-9]+[.][0-9]+[.][0-9]+$"))'; }

mode=${1:-} last=${2:-} commit=${3:-HEAD}
case "$mode $#" in
    "check 3" | "raise 2") ;;
    *) usage >&2; exit 2 ;;
esac
cd "$(git rev-parse --show-toplevel)" || exit 2

before=$(git ls-tree "$last" "$dir/") || die "cannot read the plugins of $last"
now=$(git ls-tree "$commit" "$dir/") || die "cannot read the plugins of $commit"
[ -n "$now" ] || die "no plugin in $commit"

owed=0
while read -r _ type tree path; do
    [ "$type" = tree ] || continue
    old_tree=$(awk -v p="$path" '$4 == p { print $3 }' <<<"$before")
    [ -n "$old_tree" ] && [ "$old_tree" != "$tree" ] || continue
    manifest=$path/.claude-plugin/plugin.json
    old=$(git show "$last:$manifest" | number) || die "no number x.y.z in $manifest of $last"
    if [ "$mode" = raise ]; then
        new=$(number <"$manifest") || die "no number x.y.z in $manifest"
    else
        new=$(git show "$commit:$manifest" | number) || die "no number x.y.z in $manifest of $commit"
    fi
    [ "$old" = "$new" ] || continue
    name=${path##*/}
    if [ "$mode" = check ]; then
        echo "$name changed since $last and is still $old"
        owed=1
        continue
    fi
    want=${old%.*}.$((${old##*.} + 1))
    from="\"version\": \"$old\"" to="\"version\": \"$want\""
    text=$(cat "$manifest") || die "cannot read $manifest"
    printf '%s\n' "${text/"$from"/$to}" >"$manifest" || die "cannot write $manifest"
    [ "$(number <"$manifest")" = "$want" ] || die "$manifest did not get the number $want, look at it"
    echo "$name $old -> $want"
done <<<"$now"
exit "$owed"

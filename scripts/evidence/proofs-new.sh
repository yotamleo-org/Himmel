#!/usr/bin/env bash
# proofs-new.sh <failing.tsv> - open one issue for the proofs that fail tonight and did not fail in
# the last good night run on main, and close each issue whose proofs all hold again or are gone.
# Needs GH_TOKEN (actions: read, issues: write), GITHUB_REPOSITORY and GITHUB_RUN_ID.
set -uo pipefail
export LC_ALL=C

[ $# -eq 1 ] && [ -f "$1" ] && [ -n "${GITHUB_REPOSITORY:-}" ] && [ -n "${GITHUB_RUN_ID:-}" ] ||
    { echo "usage: GITHUB_REPOSITORY=owner/repo GITHUB_RUN_ID=<id> proofs-new.sh <failing.tsv>" >&2; exit 2; }
. "${BASH_SOURCE[0]%/*}/../lib/prim.sh" || exit 2
failing=$1 repo=$GITHUB_REPOSITORY label=night-proofs
work=$(tmpdir) || exit 1
trap 'rm -rf "$work"' EXIT
die() { echo "proofs-new: $1" >&2; exit 1; }
names() { cut -f1 "$1" | sed -e 's|.*/||' -e 's|\.sh$||' | sort -u; }

names "$failing" > "$work/now" || die "cannot read $failing"

# shellcheck disable=SC2016 # a jq program
gh api --paginate "repos/$repo/issues?state=open&per_page=100&labels=$label" --jq '.[]
    | select(.user.login == "github-actions[bot]" and .pull_request == null) | .number as $n
    | (.body // "" | rtrimstr("\n") | split("\n") | last // "" | capture("^<!-- night-proofs: (?<p>[^>]*) -->$").p) | split(" ")[] | "\($n)\t\(.)"' > "$work/open" ||
    die "cannot read the open issues"
while IFS= read -r issue; do
    awk -F'\t' -v n="$issue" '$1 == n { print $2 }' "$work/open" | sort > "$work/named"
    [ -z "$(comm -12 "$work/named" "$work/now")" ] || continue
    gh issue close "$issue" -R "$repo" --comment "None of these proofs fails any more." < /dev/null || die "cannot close issue $issue"
done < <(cut -f1 "$work/open" | sort -u)

runs=$(gh run list -R "$repo" --workflow proofs-nightly.yml --branch main --status success --limit 10 --json databaseId --jq '.[].databaseId') ||
    die "cannot read the earlier runs"
before=""
for run in $runs; do
    [ "$run" != "$GITHUB_RUN_ID" ] || continue
    gh run download "$run" -R "$repo" -n proofs-list -D "$work/before" || continue
    before=$run
    break
done
[ -n "$before" ] || { echo "No earlier list of main to compare with."; exit 0; }
names "$work/before/proofs-failing.tsv" > "$work/old" || die "cannot read the list of run $before"
cut -f2 "$work/open" | sort -u - "$work/old" > "$work/known"
comm -23 "$work/now" "$work/known" > "$work/new"
count=$(grep -c . "$work/new")
[ "$count" -gt 0 ] || { echo "No proof newly fails since run $before."; exit 0; }

title="Night proofs: $count newly failing: $(head -n 10 "$work/new" | paste -s -d , - | sed 's/,/, /g')"
[ "$count" -le 10 ] || title="$title and $((count - 10)) more"
{
    echo "These proofs of merged work do not hold in [this night run](https://github.com/$repo/actions/runs/$GITHUB_RUN_ID) and did hold in run $before. The end of each output stands in the log of its job."
    echo
    echo '```'
    awk -F'\t' 'NR == FNR { new[$1]; next } { n = $1; sub(/.*\//, "", n); sub(/\.sh$/, "", n); if (n in new) print }' "$work/new" "$failing" |
        tr -d '`' | head -n 200
    echo '```'
    echo
    echo "Repair the proof, or what it found. The first night run in which none of them fails closes this issue."
    echo "<!-- night-proofs: $(paste -s -d ' ' "$work/new") -->"
} > "$work/body"
gh label create "$label" -R "$repo" --color B60205 --description "Proofs of merged work that newly fail at night" --force || die "cannot make the label"
gh issue create -R "$repo" --title "$title" --label "$label" --body-file "$work/body" || die "cannot open the issue"

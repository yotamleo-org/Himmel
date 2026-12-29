#!/usr/bin/env bash
# evidence: publish-graph-channel.sh publishes graph.json packed with its checksums, drops the plain file once it is above the size limit and still refuses a published file above it before any push; himmel-update.sh checks and unpacks the packed graph, and a wrong checksum leaves the installed graph as it was.
# verify: fix
# mutate: scripts/himmel-update.sh::packed=1
set -uo pipefail
# not-shown: GitHub's own refusal of a large file (https://docs.github.com/en/repositories), a Mac, the pre-push hooks of a real checkout, and the real published map

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
bad=0
export HOME="$w/home" CLAUDE_CONFIG_DIR="$w/no-claude" HIMMELCTL_CACHE_DIR="$w/cache" GIT_CONFIG_NOSYSTEM=1
unset GRAPH_CHANNEL_SIZE_LIMIT GRAPH_CHANNEL_SIZE_WARN GRAPH_CHANNEL_UNPACK_LIMIT GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR HIMMEL_UPDATE_CHANNEL HIMMEL_UPDATE_GRAPH_MAX_BEHIND HIMMEL_UPDATE_GRAPH_MAX_BYTES HIMMEL_UPDATE_GRAPH_REMOTE
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR" || exit 2

git init --quiet --bare "$w/origin.git" && git init --quiet "$w/co" || exit 2
mkdir -p "$w/src" || exit 2
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/stub"
chmod +x "$w/stub" || exit 2
printf '{"nodes": [{"id": "a", "label": "one, two: three"}], "built_at_commit": "abcdef1"}\n' > "$w/src/graph.json"
printf '# report\n' > "$w/src/GRAPH_REPORT.md"
printf '{}\n' > "$w/src/manifest.json"
printf '{"files": {"a": "x"}}\n' > "$w/src/semantic-manifest.json"

publish() {
    GRAPH_CHANNEL_GITLEAKS="$w/stub" GRAPH_CHANNEL_ALERT="$w/stub" \
        bash "$repo/scripts/graphify/publish-graph-channel.sh" --src "$w/src" --repo "$w/co" --remote "$w/origin.git" 2>&1
}
tip() { git -C "$w/origin.git" rev-parse --verify --quiet refs/heads/graph-data || echo none; }

out=$(GRAPH_CHANNEL_SIZE_LIMIT=10 publish)
rc=$?
printf 'above the limit: exit %s, branch %s\n' "$rc" "$(tip)"
printf '%s\n' "$out" | grep -oE 'file=graph\.json(\.gz)? rule=size-limit: [0-9]+ bytes is above the limit of 10 bytes' || bad=1
[ "$rc" = 2 ] && [ "$(tip)" = none ] || bad=1

out=$(GRAPH_CHANNEL_SIZE_WARN=10 publish)
rc=$?
printf 'from the warning size on: exit %s\n' "$rc"
printf '%s\n' "$out" | grep -oE 'WARNING graph\.json is [0-9]+ bytes' || bad=1
[ "$rc" = 0 ] && [ "$(tip)" != none ] || bad=1

git -C "$w/origin.git" cat-file blob refs/heads/graph-data:graph.json > "$w/published.json" || bad=1
printf 'published: %s\n' "$(cat "$w/published.json")"
[ "$(cat "$w/published.json")" = '{"nodes":[{"id":"a","label":"one, two: three"}],"built_at_commit":"abcdef1"}' ] || bad=1

export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test
printf '# alpha\n' > "$w/co/alpha.md"
git -C "$w/co" add -A && git -C "$w/co" commit --quiet -m "chore: seed" || exit 2
git -C "$w/co" push --quiet "$w/origin.git" HEAD:refs/heads/main || exit 2
git -C "$w/origin.git" symbolic-ref HEAD refs/heads/main || exit 2
sha=$(git -C "$w/co" rev-parse HEAD) || exit 2
printf '{"nodes":[{"id":"%s"}],"built_at_commit":"%s"}\n' "$(printf '%02000d' 0)" "$sha" > "$w/src/graph.json"

GRAPH_CHANNEL_SIZE_LIMIT=1000 GRAPH_CHANNEL_GITLEAKS="$w/stub" GRAPH_CHANNEL_ALERT="$w/stub" \
    bash "$repo/scripts/graphify/publish-graph-channel.sh" --src "$w/src" --repo "$w/co" --remote "$w/origin.git" > "$w/publish.log" 2>&1
rc=$?
files=$(git -C "$w/origin.git" ls-tree --name-only refs/heads/graph-data | tr '\n' ' ')
printf 'plain graph above the limit: publish exit %s, branch holds %s\n' "$rc" "$files"
[ "$rc" = 0 ] && [ "$files" = "GRAPH_REPORT.md built_at_commit graph.json.gz graph.json.sha256 manifest.json " ] || bad=1

adopter() {
    rm -rf "$w/ado"
    git clone --quiet --no-local --single-branch --branch main "$w/origin.git" "$w/ado" || return 1
    mkdir -p "$w/ado/scripts/guardrails" "$w/ado/scripts/lib" "$w/ado/scripts/graphify" "$w/ado/scripts/himmelctl/lib" "$w/ado/graphify-out" || return 1
    for f in himmel-update.sh guardrails/lib.sh lib/cadence-format.sh lib/resolve-hermes-py.sh lib/load-dotenv.sh \
             lib/resolve-bun.sh lib/claude-version.sh lib/update-channel.sh graphify/check-graph-freshness.sh \
             graphify/semantic-update.sh graphify/semantic-merge.py himmelctl/lib/graph-choices.js; do
        cp "$repo/scripts/$f" "$w/ado/scripts/$f" || return 1
    done
    printf 'last-good-graph\n' > "$w/ado/graphify-out/graph.json"
}
update() { (cd "$w/ado" && bash scripts/himmel-update.sh --only graph) > "$w/update.log" 2>&1; }

adopter || exit 2
update || { echo "update from the packed graph: exit $?"; bad=1; }
if cmp -s "$w/src/graph.json" "$w/ado/graphify-out/graph.json"; then
    echo 'update from the packed graph: installed, equal to the source'
else
    echo 'update from the packed graph: not installed'; bad=1
fi

git -C "$w/origin.git" ls-tree refs/heads/graph-data > "$w/tree" || exit 2
wrong=$(printf '%064d  graph.json.gz\n' 0 | git -C "$w/origin.git" hash-object -w --stdin) || exit 2
tree=$(awk -v blob="$wrong" -F'\t' '$2 == "graph.json.sha256" { print "100644 blob " blob "\t" $2; next } { print }' "$w/tree" | git -C "$w/origin.git" mktree) || exit 2
commit=$(git -C "$w/origin.git" commit-tree "$tree" -m "chore: wrong checksum") || exit 2
git -C "$w/origin.git" update-ref refs/heads/graph-data "$commit" || exit 2
adopter || exit 2
update || { echo "update with a wrong checksum: exit $?"; bad=1; }
grep -oE 'graph\.json\.gz does not match its checksum' "$w/update.log" || bad=1
[ "$(cat "$w/ado/graphify-out/graph.json")" = last-good-graph ] || bad=1

if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: the graph was not refused above the limit, published packed, installed or rejected as claimed'
    exit 1
fi

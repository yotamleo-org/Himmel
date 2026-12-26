#!/usr/bin/env bash
# evidence: publish-graph-channel.sh publishes graph.json without the blanks after commas and colons with the same data, refuses a published graph above the size limit before any push with the file, its size and the limit, and publishes with a warning from the warning size on.
# verify: fix
# mutate: scripts/graphify/publish-graph-channel.sh::[ "$size" -le "$SIZE_LIMIT" ] ||
set -uo pipefail
# not-shown: GitHub's own refusal of a large file (https://docs.github.com/en/repositories), the pre-push hooks of a real checkout, and the real published map

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
bad=0
unset GRAPH_CHANNEL_SIZE_LIMIT GRAPH_CHANNEL_SIZE_WARN GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR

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

if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: the publisher did not rewrite, refuse or warn as claimed'
    exit 1
fi

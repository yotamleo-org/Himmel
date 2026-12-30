#!/usr/bin/env bash
# evidence: the graph publish goes through when two neighbouring names in a member list read as a key, leaves the member names, not their count, out of the published report, and still refuses a made-up key elsewhere in the report
# verify: fix
# mutate: scripts/graphify/publish-graph-channel.sh::raw = re.sub(rb
# not-shown: a real publish to the hosted graph-data branch, which needs the operator's station and remote write access (https://docs.github.com/en/repositories)
# not-shown: a graph of production size; the fixture report has one community
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
unset GRAPH_CHANNEL_GITLEAKS GRAPH_CHANNEL_SIZE_LIMIT GRAPH_CHANNEL_SIZE_WARN

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
repo=$PWD
command -v gitleaks > /dev/null 2>&1 || setup "no gitleaks"
. scripts/lib/prim.sh || setup "no prim.sh"
w=$(tmpdir) || setup "no scratch directory"
trap 'rm -rf "$w"' EXIT
export HOME="$w"
git init --quiet --bare "$w/origin.git" || setup "no demo remote"
git init --quiet "$w/co" || setup "no demo checkout"
mkdir "$w/src" || setup "no demo graph folder"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/alert"
export GRAPH_CHANNEL_ALERT="$w/alert"
printf '{"nodes": [], "built_at_commit": "abcdef1"}\n' > "$w/src/graph.json"
printf '{}\n' > "$w/src/manifest.json"
printf '{"files": {"a": "x"}}\n' > "$w/src/semantic-manifest.json"
value=$(python3 -c 'import base64,hashlib; print(base64.b32encode(hashlib.sha256(b"neighbour").digest()).decode()[:24])') || setup "no made-up value"
printf '# GRAPH_REPORT\n### Community 0 - "x"\nNodes (2): judge_token_name, %s\n' "$value" > "$w/src/GRAPH_REPORT.md"

publish() {
    out=$(bash "$repo/scripts/graphify/publish-graph-channel.sh" --src "$w/src" --repo "$w/co" --remote "$w/origin.git" 2>&1)
    rc=$?
    said=$(grep -oE 'BLOCKED file=[A-Za-z_.]+ rule=[a-z-]+' <<< "$out")
}
tip() { git -C "$w/origin.git" rev-parse --verify --quiet refs/heads/graph-data; }

echo "1. a report whose member list holds two neighbouring names that read as a key:"
publish
echo "   ${said:+$said, }exit $rc"
[ "$rc" = 0 ] || fail "the publish of the two neighbouring names did not go through"
report=$(git -C "$w/origin.git" cat-file blob refs/heads/graph-data:GRAPH_REPORT.md) || fail "no published report"
rows=$(grep -c '^Nodes (2):$' <<< "$report")
names=$(grep -c 'judge_token_name' <<< "$report")
headings=$(grep -c '^### Community ' <<< "$report")
echo "   published report: $rows count-only member row, $names member names, $headings community heading"
[ "$rows" = 1 ] && [ "$names" = 0 ] && [ "$headings" = 1 ] || fail "the published report is not the report without its member names"
grep -q '^Nodes (' "$w/src/GRAPH_REPORT.md" || fail "the source report changed"
before=$(tip)

echo "2. the same report with a made-up key outside the member rows:"
label="api_key"
printf '%s = "%s"\n' "$label" "$value" >> "$w/src/GRAPH_REPORT.md"
publish
echo "   ${said:+$said, }exit $rc"
[ "$rc" = 3 ] && [ "$said" = "BLOCKED file=GRAPH_REPORT.md rule=generic-api-key" ] || fail "the made-up key was not refused"
[ "$(tip)" = "$before" ] || fail "a refused publish moved the branch"
echo "   the published branch did not move"
echo "EVIDENCE-CLAIM holds"

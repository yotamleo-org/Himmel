#!/usr/bin/env bash
# evidence: a refresh that refuses a much shorter reading of a file drops it from the cache, so the next refresh reads the file again
# verify: fix
# mutate: scripts/graphify/refresh-graph-map.sh::--evict-cache "$OUT_DIR/cache/semantic"
# not-shown: a real graphify run and provider (https://pypi.org/project/graphifyy/). The extractor here is a fixture.
set -uo pipefail
umask 077

src=$PWD
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
script="$src/scripts/graphify/refresh-graph-map.sh"
[ -f "$script" ] || fail "no refresh-graph-map.sh at this commit"
work=$(mktemp -d "${TMPDIR:?}/ev-14178.XXXXXX") || exit 2 # prim-ok: a made-up home, project and vault in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" TMPDIR="$work/tmp" GRAPHIFY_LEDGER="$work/egress.jsonl"
export CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$work/no-bank-cache.json"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@himmel.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@himmel.invalid
unset HIMMEL_CONFIG_DIR GRAPHIFY_OUT
mkdir -p "$HOME/.himmel" "$HOME/.claude" "$TMPDIR" "$work/bin" "$work/maps" || exit 2
printf '{"graphify":{"semantic_api_ok":true}}\n' >"$HOME/.himmel/config.json"
printf 'test-subscription-auth\n' >"$HOME/.claude/.credentials.json"
printf '{}\n' >"$HOME/.claude/settings.json"
printf '%s\n' '# Graph Report - corpus  (2026-01-01)' '' '## Summary' '- 4 nodes, 3 edges, 1 communities (1 shown)' '' \
    '## God Nodes (most connected)' '1. Core - 3 edges' >"$work/report.md"
export EV_REPORT="$work/report.md"
printf '#!/bin/sh\necho "{}"\n' >"$work/bin/claude"
chmod +x "$work/bin/claude"

cat >"$work/bin/graphify" <<'STUB'
#!/usr/bin/env bash
case "$1" in --version) echo "0.9.0"; exit 0 ;; esac
if [ "$1" = cluster-only ]; then target="$2"; else target="$1"; fi
mkdir -p "$target/graphify-out"
python3 - "$target" <<'PY'
import json, os, sys
root = sys.argv[1]
nodes = []
for rel in ("tracked.md", "two.md"):
    cached = os.path.join(root, "graphify-out", "cache", "semantic", rel + ".json")
    if os.path.isfile(cached):
        nodes.extend(json.load(open(cached))["nodes"])
    else:
        nodes.append({"id": "read-" + rel, "label": "read " + rel, "source_file": rel})
json.dump({"nodes": nodes, "links": []}, open(os.path.join(root, "graphify-out", "graph.json"), "w"))
PY
cp "$EV_REPORT" "$target/graphify-out/GRAPH_REPORT.md"
STUB
chmod +x "$work/bin/graphify"

corpus="$work/corpus"
cache="$corpus/graphify-out/cache/semantic"
mkdir -p "$cache" || exit 2
git -C "$corpus" init -q || exit 2
printf '# tracked\ncontent\n' >"$corpus/tracked.md"
printf '# two\n' >"$corpus/two.md"
printf 'x = 1\n' >"$corpus/code.py"
git -C "$corpus" add tracked.md two.md code.py || exit 2
git -C "$corpus" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm corpus || exit 2
python3 - "$corpus/graphify-out/graph.json" <<'PY' || exit 2
import json, sys
nodes = [{"id": "ast-%d" % i, "label": "fn%d" % i, "source_file": "code.py", "_origin": "ast"} for i in range(30)]
nodes += [{"id": "old-%d" % i, "label": "old %d" % i, "source_file": "tracked.md", "_origin": "semantic"} for i in range(3)]
json.dump({"nodes": nodes, "links": []}, open(sys.argv[1], "w"))
PY
printf '%s\n' '{"nodes":[{"id":"short","label":"short","source_file":"tracked.md"}]}' >"$cache/tracked.md.json"
printf '%s\n' '{"nodes":[{"id":"kept","label":"kept","source_file":"two.md"}]}' >"$cache/two.md.json"

refresh() {
    local rc=0
    GRAPHIFY_MAP_BIN="$work/bin/graphify" PATH="$work/bin:$PATH" bash "$script" --name demo --corpus-root "$corpus" \
        --backend claude-cli --merge-into-live --maps-dir "$work/maps" --title Demo --slug demo-map --corpus-tag demo \
        >"$work/$1.log" 2>&1 || rc=$?
    [ "$rc" = 0 ] || {
        sed -e "s|$src/||g" -e "s|$work/||g" "$work/$1.log" | tail -4
        fail "the $1 refresh ended $rc"
    }
}
has() { python3 -c 'import json,sys; print(int(sys.argv[2] in {n["id"] for n in json.load(open(sys.argv[1]))["nodes"]}))' "$corpus/graphify-out/graph.json" "$1"; }

refresh first
grep -qF 'REFUSED tracked.md' "$work/first.log" || fail "the shorter reading was not refused"
[ "$(has old-0)" = 1 ] || fail "the old nodes are gone after the refusal"
echo "first refresh: the shorter reading of tracked.md is refused, the old nodes stay"
[ ! -e "$cache/tracked.md.json" ] || fail "the refused reading is still cached"
[ -s "$cache/two.md.json" ] || fail "an accepted file lost its cache entry"
echo "the refused reading is out of the cache, the accepted file's entry stays"
refresh second
[ "$(has read-tracked.md)" = 1 ] || fail "the second refresh did not read tracked.md again"
echo "second refresh: tracked.md is read again"
echo "EVIDENCE-CLAIM holds"

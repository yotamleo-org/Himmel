#!/usr/bin/env bash
# evidence: with the repo's own .graphifyignore, an 8-day-old docs/internals/secrets.md no longer makes the graph freshness check report a stale semantic layer, and any other old page still does.
# verify: fix
# mutate: scripts/graphify/semantic-merge.py::return any(len(parts) == len(pat)
set -uo pipefail
# not-shown: graphify's own name filter (https://github.com/Graphify-Labs/graphify), which never extracts secrets.md, the doctor's C70 row that prints this check's verdict, and a stuck line left by earlier runs, which clears at the next semantic merge

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
bad=0

corpus() {
    local c="$w/$1/corpus" o="$w/$1/graphify-out"
    mkdir -p "$c/docs/internals" "$o" || exit 2
    printf '# page\n' > "$c/docs/page.md"
    printf '# secrets\n' > "$c/docs/internals/secrets.md"
    cp "$repo/.graphifyignore" "$c/.graphifyignore" || exit 2
    printf '%s\n' "$c" > "$o/.graphify_root"
    printf '{"docs/page.md": {"mtime": 0}}\n' > "$o/manifest.json"
    printf '{"nodes": [], "edges": []}\n' > "$o/graph.json"
    python3 -I - "$c" "$o" "$2" <<'PY' || exit 2
import hashlib, json, os, sys, time
corpus, out, stamped = sys.argv[1:]
page = os.path.join(corpus, "docs/page.md")
files = {"docs/page.md": hashlib.sha256(open(page, "rb").read()).hexdigest()} if stamped == "stamped" else {}
json.dump({"version": 1, "files": files, "stuck": {}}, open(os.path.join(out, "semantic-manifest.json"), "w"))
row = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "name": "t", "batch": 1, "failed": 0, "shrink_refused": 0}
open(os.path.join(out, "semantic-runs.jsonl"), "w").write(json.dumps(row) + "\n")
for rel, days in (("docs/page.md", 9), ("docs/internals/secrets.md", 8)):
    at = time.time() - days * 86400
    os.utime(os.path.join(corpus, rel), (at, at))
PY
}

judge() {
    local name="$1" want="$2" out rc
    out=$(bash scripts/graphify/check-graph-freshness.sh --out "$w/$name/graphify-out" 2>&1)
    rc=$?
    printf '%s: freshness exit %s (want %s)\n' "$name" "$rc" "$want"
    printf '%s\n' "$out" | grep -oE ' unstamped=[0-9]+|oldest content unstamped .*\.md|graph-freshness: OK.*' \
        | sed -E 's/^oldest content unstamped ([^ ]+) \(bound 7d\): (.*)/stale: \2 is unstamped for \1 (bound 7d)/; s/^ */  /'
    [ "$rc" = "$want" ] || bad=1
}

corpus only-secrets-unstamped stamped
corpus page-unstamped-too unstamped
judge only-secrets-unstamped 0
judge page-unstamped-too 3
if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: the freshness check misjudged a page graphify can never extract'
    exit 1
fi

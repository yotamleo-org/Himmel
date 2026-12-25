#!/usr/bin/env bash
# evidence: The answer run's fused route reports every qmd request it sends and sends at most 3 for one question, and no line of an own-folder graph node reaches the graph arm's text (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/eval/retrieval-eval/answer-ab.py::(sent if len(sent) < QMD_REQUESTS_PER_QUESTION else refused).append(1)
# not-shown: a real qmd server or graph, and any model call: both searches are local stubs
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
work="$(HIMMEL_TMP_ROOT="${TMPDIR:?}" tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$work"' EXIT
git init -q "$work/fx" || fail "no fixture repo"

cat > "$work/qmd" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
a = json.load(sys.stdin)
open(os.environ["QMD_URL"] + ".log", "a").write("x\n")
own = ["scripts/eval/retrieval-eval/n%d.md" % i for i in range(a["limit"])]
files = own if os.environ["QMD_URL"].endswith("always") else own[:1] + ["docs/f%d.md" % i for i in range(a["limit"] - 1)]
print(json.dumps([{"file": "qmd://himmel/" + f, "snippet": "x"} for f in files]))
EOF
cat > "$work/graph" <<'EOF'
#!/usr/bin/env bash
printf 'NODE own [src=%s loc=L1] WHY own-first\nown-second\nown-third\n' scripts/eval/retrieval-eval/notes.md
printf 'NODE other [src=docs/other.md loc=L1] WHY other-first\nother-second\n'
EOF
chmod +x "$work/qmd" "$work/graph"

route() {
    printf '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"route","arguments":{"query":"queue lock"}}}\n' |
        QMD_URL="$work/$1" ANSWER_AB_ROUTE_SINK="$work/$1.sink" RETRIEVAL_EVAL_QMD_CMD="$work/qmd" RETRIEVAL_EVAL_GRAPH_CMD="$work/graph" \
        python3 -I "$repo/scripts/eval/retrieval-eval/answer-ab.py" route-server --kind fused-cached --repo "$work/fx" --retrieval-timeout 5 > "$work/$1.out" || fail "the route server failed"
    sent="$(wc -l < "$work/$1.log" | tr -d ' ')"
    counted="$(grep -c '"route": "qmd"' "$work/$1.sink")"
    failed="$(grep -c '"outcome": "failed"' "$work/$1.sink")"
}

echo "1. the first reply holds an own-folder file, so the search is asked again"
route once
echo "   requests sent $sent, counted $counted, failed $failed"
[ "$sent" = 2 ] && [ "$counted" = 2 ] && [ "$failed" = 0 ] || fail "the repeat request is not counted"

echo "2. every reply holds only own-folder files"
route always
echo "   requests sent $sent, counted $counted, failed $failed"
[ "$sent" = 3 ] && [ "$counted" = 3 ] && [ "$failed" = 1 ] || fail "the requests for one question are not limited to 3"

echo "3. a graph node of the own folder with a three-line body"
left="$(grep -o 'own-second\|own-third' "$work/once.out" | sort -u | wc -l | tr -d ' ')"
kept="$(grep -o 'other-second' "$work/once.out" | sort -u | wc -l | tr -d ' ')"
echo "   own body lines in the route text $left, other node's second line $kept"
[ "$left" = 0 ] && [ "$kept" = 1 ] || fail "an own-folder body line reaches the arm's text"
echo "EVIDENCE-CLAIM holds"

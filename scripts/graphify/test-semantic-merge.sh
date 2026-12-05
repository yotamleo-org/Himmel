#!/usr/bin/env bash
# test-semantic-merge.sh — hermetic tests for semantic-merge.py's duplicate-ghost handling.
# Run: bash scripts/graphify/test-semantic-merge.sh
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom (pass/fail echo, always rc 0)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MERGE="$HERE/semantic-merge.py"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }

WS="$(mktemp -d "${TMPDIR:-.}/semantic-merge.XXXXXX")" || exit 1; trap 'rm -rf "$WS"' EXIT

FIXTURE="$WS/fixture.py"
cat > "$FIXTURE" <<'PY'
import json, sys

doc = "docs/migration/renamed-identifiers.md"
tsv = "scripts/lib/rename-aliases.tsv"
out, variant, extracted = sys.argv[1], sys.argv[2], sys.argv[3]


def node(i, label, sf, loc, **extra):
    n = {"id": i, "label": label, "source_file": sf, "source_location": loc, "_origin": "semantic"}
    n.update(extra)
    return n


anchor = node("doc", "doc", "docs/anchor.md", "L1")
ghost = node("ghost", tsv, doc, None)
twin = node("twin", tsv, doc, "N13")
nodes = [anchor, ghost, twin]
if variant == "evidence":
    ghost["rationale"] = "explains the alias table"
elif variant == "alone":
    nodes = [anchor, ghost]
elif variant == "otherfile":
    ghost["source_file"] = "docs/other.md"
elif variant == "restoredtwin":
    twin["_restored"] = True
elif variant == "stub":
    ghost["metadata"] = {"graphify_reference_stub": True}


def edge(s, t, rel):
    return {"source": s, "target": t, "relation": rel, "source_file": doc, "_origin": "semantic"}


if extracted == "-":
    edges = [edge("doc", "ghost", "references"), edge("doc", "twin", "references"), edge("doc", "ghost", "mentions")]
    hyper = [{"id": "h1", "nodes": ["doc", "ghost", "twin"], "_origin": "semantic", "source_file": doc}]
    json.dump({"nodes": nodes, "edges": edges, "hyperedges": hyper}, open(out, "w"))
else:
    kept = [n for n in nodes if n["source_file"] != doc]
    fresh = [n for n in nodes if n["source_file"] == doc]
    json.dump({"nodes": kept, "edges": [], "hyperedges": []}, open(out, "w"))
    edges = [edge("doc", n["id"], "references") for n in fresh] + [edge("doc", "ghost", "mentions")] * (len(fresh) > 1)
    hyper = [{"id": "h1", "nodes": ["doc"] + [n["id"] for n in fresh], "source_file": doc}]
    json.dump({"nodes": fresh, "edges": edges, "hyperedges": hyper}, open(extracted, "w"))
PY

REPORT="$WS/report.py"
cat > "$REPORT" <<'PY'
import json, sys

g = json.load(open(sys.argv[1]))
print(",".join(sorted(n["id"] for n in g["nodes"])),
      "|", ",".join(sorted("%s>%s:%s" % (e["source"], e["target"], e["relation"]) for e in g["edges"])),
      "|", ";".join(",".join(h["nodes"]) for h in g.get("hyperedges", [])))
PY

ids() { python3 "$REPORT" "$1" | cut -d'|' -f1; }

unrestore_case() {
  local d="$WS/u$1"; mkdir -p "$d"
  python3 "$FIXTURE" "$d/graph.json" "$2" -
  python3 "$MERGE" unrestore --out "$d" 2>/dev/null || fail "unrestore $1 exited non-zero"
  UROOT="$d"
}

echo "T1: unrestore sets aside an evidence-free unlocated ghost that has a located twin"
unrestore_case 1 base
got="$(python3 "$REPORT" "$UROOT/graph.json")"
[ "$got" = "doc,twin | doc>twin:mentions,doc>twin:references | doc,twin" ] && pass "T1 ghost folded into its twin, no relationship lost" || fail "T1 got: $got"

echo "T2: unrestore keeps a ghost with independent evidence"
unrestore_case 2 evidence
[ "$(ids "$UROOT/graph.json")" = "doc,ghost,twin " ] && pass "T2 evidence node untouched" || fail "T2 got: $(ids "$UROOT/graph.json")"

echo "T3: unrestore keeps an unlocated node with no located twin"
unrestore_case 3 alone
[ "$(ids "$UROOT/graph.json")" = "doc,ghost " ] && pass "T3 lone unlocated node untouched" || fail "T3 got: $(ids "$UROOT/graph.json")"

echo "T4: unrestore keeps same-label nodes of different source files"
unrestore_case 4 otherfile
[ "$(ids "$UROOT/graph.json")" = "doc,ghost,twin " ] && pass "T4 other-file node untouched" || fail "T4 got: $(ids "$UROOT/graph.json")"

echo "T5: unrestore treats a reference-stub-only metadata node as evidence-free"
unrestore_case 5 stub
[ "$(ids "$UROOT/graph.json")" = "doc,twin " ] && pass "T5 stub-only metadata does not protect the ghost" || fail "T5 got: $(ids "$UROOT/graph.json")"

echo "T10: unrestore never folds a ghost into a twin that restore put back and it sets aside"
unrestore_case 10 restoredtwin
got="$(python3 "$REPORT" "$UROOT/graph.json")"
[ "$got" = "doc,ghost | doc>ghost:mentions,doc>ghost:references | " ] && pass "T10 ghost keeps its relationships" || fail "T10 got: $got"

merge_case() {
  local d="$WS/m$1"
  mkdir -p "$d/out" "$d/scratch/graphify-out" "$d/scratch/docs/migration"
  python3 "$FIXTURE" "$d/out/graph.json" "$2" "$d/scratch/graphify-out/graph.json"
  printf 'doc\n' > "$d/scratch/docs/migration/renamed-identifiers.md"
  printf '{"batch": ["docs/migration/renamed-identifiers.md"], "deleted": [], "changed_total": 1, "backlog": 0}' > "$d/plan.json"
  python3 "$MERGE" merge --name t --out "$d/out" --scratch "$d/scratch" --plan "$d/plan.json" >/dev/null 2>&1 || fail "merge $1 exited non-zero"
  MROOT="$d/out"
}

echo "T6: merge folds the ghost into its located twin and keeps every relationship"
merge_case 6 base
got="$(python3 "$REPORT" "$MROOT/graph.json")"
[ "$got" = "doc,twin | doc>twin:mentions,doc>twin:references | doc,twin" ] && pass "T6 folded, edges redirected and deduplicated" || fail "T6 got: $got"

echo "T7: merge keeps a ghost with independent evidence"
merge_case 7 evidence
[ "$(ids "$MROOT/graph.json")" = "doc,ghost,twin " ] && pass "T7 evidence node kept" || fail "T7 got: $(ids "$MROOT/graph.json")"

echo "T8: merge keeps an unlocated node with no located twin"
merge_case 8 alone
[ "$(ids "$MROOT/graph.json")" = "doc,ghost " ] && pass "T8 lone node kept" || fail "T8 got: $(ids "$MROOT/graph.json")"

echo "T9: merge keeps same-label nodes of different source files"
merge_case 9 otherfile
[ "$(ids "$MROOT/graph.json")" = "doc,ghost,twin " ] && pass "T9 other-file node kept" || fail "T9 got: $(ids "$MROOT/graph.json")"

echo
[ "$FAILS" -eq 0 ] && echo "all passed" || { echo "$FAILS failed"; exit 1; }

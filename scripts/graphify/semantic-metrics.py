#!/usr/bin/env python3
# semantic-metrics.py -- rationale coverage and cross-file semantic edges of a graphify graph.json (the DoD bar is model_made_coverage_pct >= 80).
# Usage: semantic-metrics.py <graph.json> [--files a.md,b.md]; --files restricts both numbers to nodes from those source files.
# coverage = semantic nodes with a non-empty `rationale` / all semantic nodes; model_made_coverage_pct is the same without file-level document nodes.
import argparse
import json
import sys

SEMANTIC_NODE_TYPES = ("document", "concept", "rationale", "paper")
SEMANTIC_RELATIONS = {"documents", "explains", "rationale_for", "references", "conceptually_related_to",
                      "semantically_similar_to", "shares_data_with", "cites"}


def measure(graph, files=None):
    nodes = graph["nodes"]
    edges = graph.get("links") or graph.get("edges") or []
    byid = {n["id"]: n for n in nodes}
    scope = None if files is None else set(files)

    def in_scope(n):
        return scope is None or n.get("source_file") in scope

    sem = [n for n in nodes if n.get("file_type") in SEMANTIC_NODE_TYPES and in_scope(n)]
    rat = [n for n in sem if str(n.get("rationale") or "").strip()]
    cross = [e for e in edges
             if e.get("_origin") != "ast" and e.get("relation") in SEMANTIC_RELATIONS
             and e.get("source") in byid and e.get("target") in byid
             and in_scope(byid[e["source"]])
             and byid[e["source"]].get("source_file") and byid[e["target"]].get("source_file")
             and byid[e["source"]].get("source_file") != byid[e["target"]].get("source_file")]
    made = [n for n in sem if n.get("file_type") != "document"]
    made_rat = [n for n in made if str(n.get("rationale") or "").strip()]
    return {
        "semantic_nodes": len(sem), "with_rationale": len(rat),
        "coverage_pct": round(100 * len(rat) / max(1, len(sem)), 1),
        "model_made_nodes": len(made), "model_made_with_rationale": len(made_rat),
        "model_made_coverage_pct": round(100 * len(made_rat) / max(1, len(made)), 1),
        "cross_file_semantic_edges": len(cross),
        "doc_to_code_edges": sum(1 for e in cross if e["relation"] in ("documents", "explains", "rationale_for")
                                 and byid[e["target"]].get("file_type") == "code"),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("graph")
    ap.add_argument("--files", default="")
    a = ap.parse_args()
    with open(a.graph, encoding="utf-8") as f:
        g = json.load(f)
    files = [x for x in a.files.split(",") if x] if a.files else None
    print(json.dumps(measure(g, files), sort_keys=True))


if __name__ == "__main__":
    sys.exit(main())

"""Evidence gate: refuse a cut whose cited code does not exist in the checkout.

evidence_gate.py --repo R --cuts cuts.tsv

The evidence column of each cut (column 7) names the code that states what the passage said: repo
paths, each with an optional `:line`, `:a-b` or `:a,b` suffix, and quoted text in backticks or
double quotes. A cut passes when it cites at least one existing file other than the page being cut,
every cited path exists (a bare file name must match a tracked file; a glob must match one), every
cited line number is within its file, and every quoted text that is not itself a path occurs in
one of the cited files. Exit 0 when all cuts pass, 1 otherwise.
"""
import argparse
import fnmatch
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402

EXT = r"(?:sh|py|mjs|cjs|js|ts|json|ya?ml|toml|txt|tsv|conf|md|mdc|html|css|cfg|ini|rs|go)"
PATH = re.compile(r"(?<![\w./@-])([\w./@*+-]+\." + EXT + r")(?::(\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*))?(?![\w-])")
QUOTED = re.compile(r"`([^`\n]+)`|\"([^\"\n]+)\"")


def numbers(spec):
    return [int(n) for part in spec.split(",") for n in part.split("-")]


def check_row(f, evidence, files, texts):
    problems, cited = [], []
    names = {}
    for p in files:
        names.setdefault(os.path.basename(p), []).append(p)
    for m in PATH.finditer(evidence):
        ref, spec = m.group(1), m.group(2)
        if "*" in ref:
            hits = [p for p in files if fnmatch.fnmatch(p, ref) or fnmatch.fnmatch(os.path.basename(p), ref)]
        elif "/" in ref:
            hits = [ref] if ref in files else []
        else:
            hits = names.get(ref, [])
        if not hits:
            problems.append(f"cited path not found: {ref}")
            continue
        cited += hits
        if spec:
            n = max(len(pa_lib.body_of(texts(h))) for h in hits)
            if max(numbers(spec)) > n:
                problems.append(f"cited line past the file's {n} lines: {ref}:{spec}")
    code = [c for c in dict.fromkeys(cited) if c != f]
    if not code:
        problems.append("cites no code file other than the page being cut")
    corpus = "\n".join("\n".join(texts(c)) for c in code)
    for m in QUOTED.finditer(evidence):
        q = (m.group(1) or m.group(2)).strip()
        if len(q) >= 3 and not PATH.fullmatch(q) and q not in corpus:
            problems.append(f"quoted text not in any cited file: {q[:60]}")
    return problems


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True)
    ap.add_argument("--cuts", required=True)
    a = ap.parse_args(argv)
    files = set(pa_lib.repo_files(a.repo))
    cache = {}

    def texts(rel):
        if rel not in cache:
            cache[rel] = pa_lib.split_text(pa_lib.read_text(os.path.join(a.repo, rel)))
        return cache[rel]

    bad = n = 0
    with open(a.cuts, encoding="utf-8") as fh:
        for i, raw in enumerate(fh, 1):
            c = raw.rstrip("\n").split("\t")
            if len(c) != 8:
                if raw.strip():
                    print(f"row {i}: {len(c)} columns, want 8")
                    bad += 1
                continue
            n += 1
            for p in check_row(c[0], c[6], files, texts):
                print(f"row {i} ({c[0]} {c[1]}-{c[2]}): {p}")
                bad += 1
    if bad:
        print(f"evidence-gate: REFUSED, {bad} problem(s) in {n} cut(s)")
        return 1
    print(f"evidence-gate: OK, {n} cut(s) cite code that exists")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

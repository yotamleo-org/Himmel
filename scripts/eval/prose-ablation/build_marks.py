"""Write one quote-keyed marks file per lane from the classifier's claim rows.

build_marks.py --claims claims.tsv --repo R --lanes lanes-dir --out marks-dir [--rev REV]
               [--min-bytes 200] [--avoid REGEX ...] [--avoid-file FILE ...]

claims.tsv rows: file, lines (a-b), bytes, class (R restates code, J judgement, E enforceable rule),
enforced flag, code-pointer hint, summary. A passage is a run of lines classed R and covered by no J
or E row. Line numbers in the claims belong to the tree the classifier read: pass that tree as --rev
and each passage is cut out of it, then found again in the checked-out file by its quotes; a passage
edited since is dropped. A file with fewer than --min-bytes marked bytes carries no marks.
A quote is cut before the first match of an --avoid pattern (case-insensitive; --avoid-file reads
the first line that is not blank or a comment), so a marks file does not repeat a term the repo's
text lints refuse to see added. The mark then names a shorter prefix; the text hash still pins it.
"""
import argparse
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402


def read_claims(path):
    per = collections.defaultdict(lambda: {"R": set(), "keep": set(), "rows": []})
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            c = raw.rstrip("\n").split("\t")
            if len(c) < 4 or "-" not in c[1]:
                continue
            try:
                a, b = (int(x) for x in c[1].split("-")[:2])
            except ValueError:
                continue
            d = per[c[0]]
            d["R" if c[3] == "R" else "keep"].update(range(a, b + 1))
            if c[3] == "R":
                d["rows"].append((a, b, c[5] if len(c) > 5 and c[5] != "-" else ""))
    return per


def runs(numbers):
    out = []
    for n in sorted(numbers):
        if out and n == out[-1][1] + 1:
            out[-1][1] = n
        else:
            out.append([n, n])
    return out


def avoid_patterns(a):
    pats = list(a.avoid)
    for path in a.avoid_file:
        with open(path, encoding="utf-8") as fh:
            pats.append(next(x.rstrip("\n") for x in fh if x.strip() and not x.startswith("#")))
    return [re.compile(p, re.I) for p in pats]


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--claims", required=True)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--lanes", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--rev")
    ap.add_argument("--min-bytes", type=int, default=200)
    ap.add_argument("--avoid", action="append", default=[])
    ap.add_argument("--avoid-file", action="append", default=[])
    a = ap.parse_args(argv)
    avoid = avoid_patterns(a)

    claims = read_claims(a.claims)
    os.makedirs(a.out, exist_ok=True)
    for name in sorted(os.listdir(a.lanes)):
        if not name.endswith(".txt"):
            continue
        lane = name[:-4]
        rows, kept, dropped = [], 0, 0
        for f in pa_lib.read_manifest(os.path.join(a.lanes, name)):
            d = claims.get(f)
            now = os.path.join(a.repo, f)
            if not d or not os.path.isfile(now):
                continue
            then = pa_lib.git_show(a.repo, a.rev, f) if a.rev else pa_lib.read_text(now)
            if then is None:
                continue
            old = pa_lib.body_of(pa_lib.split_text(then))
            marks = []
            for s, e in runs(d["R"] - d["keep"]):
                if e > len(old):
                    continue
                hint = ", ".join(sorted({h for (x, y, h) in d["rows"] if h and x <= e and y >= s}))[:160].rstrip()
                marks.append(pa_lib.make_mark(f, old[s - 1:e], hint, avoid))
            if sum(m.nbytes for m in marks) < a.min_bytes:
                continue
            found, lost = pa_lib.resolve(pa_lib.split_text(pa_lib.read_text(now)), marks)
            dropped += len(lost)
            kept += len(found)
            rows += [pa_lib.mark_row(m) for m, _s, _e in found]
        with open(os.path.join(a.out, lane + ".tsv"), "w", encoding="utf-8") as fh:
            fh.write("".join(r + "\n" for r in rows))
        print(f"{lane}: {kept} passages, {dropped} dropped as edited since the claims")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

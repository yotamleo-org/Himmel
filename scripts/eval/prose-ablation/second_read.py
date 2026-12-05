"""Second-read record: its format, and the check the chief runs before a go.

second_read.py --record record.tsv --cuts applied-cuts.tsv [--marks lane.tsv ...]

The stronger-model pass reads every proposed cut and answers one question: was anything lost that
no code states? Its answers are one file in the PR:

    # second-read record v1
    #reviewed-bytes<TAB><marked bytes the first-pass helper has read so far>
    <file><TAB><first 40 characters of the passage's first line><TAB><bytes><TAB>ok|lost<TAB><reviewer model><TAB><note>

One row per proposed cut, including the cuts marked lost and dropped from the PR. The check refuses
a missing or malformed record, an applied cut with no row or a lost row, and a row with no reviewer.
It then prints the two stop rules of the plan: rule 1 (a lane marking 100 KB or more: once 100 KB of
marks have been read, bytes cut under 2% of bytes read) needs --marks, rule 2 (10 or more proposed
cuts, more than one in five lost). Exit 0 when the record is sound, 1 when it is not, 3 when it is
sound and a stop rule has fired.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402

HEADER = "# second-read record v1"
LANE_KB, MIN_YIELD, MIN_CUTS, LOST_SHARE = 100_000, 0.02, 10, 5


def read_record(path):
    rows, reviewed, bad = [], None, []
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    if not lines or lines[0] != HEADER:
        return rows, reviewed, [f"first line is not '{HEADER}'"]
    for i, raw in enumerate(lines[1:], 2):
        if not raw.strip():
            continue
        if raw.startswith("#reviewed-bytes\t"):
            try:
                reviewed = int(raw.split("\t")[1])
            except ValueError:
                bad.append(f"line {i}: reviewed-bytes is not a number")
            continue
        c = raw.split("\t")
        if len(c) != 6 or not c[2].isdigit() or c[3] not in ("ok", "lost") or not c[4].strip():
            bad.append(f"line {i}: want file, first, bytes, ok|lost, reviewer, note (6 columns)")
        else:
            rows.append((pa_lib.unesc(c[0]), pa_lib.unesc(c[1]).rstrip(), int(c[2]), c[3]))
    return rows, reviewed, bad


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--record", required=True)
    ap.add_argument("--cuts", required=True)
    ap.add_argument("--marks", action="append", default=[])
    a = ap.parse_args(argv)
    if not os.path.isfile(a.record):
        print(f"second-read: REFUSED, no record at {a.record}")
        return 1
    rows, reviewed, bad = read_record(a.record)
    verdict = {}
    for f, first, _n, v in rows:
        verdict.setdefault((f, first), set()).add(v)
    applied = 0
    with open(a.cuts, encoding="utf-8") as fh:
        for i, raw in enumerate(fh, 1):
            c = raw.rstrip("\n").split("\t")
            if len(c) != 8:
                continue
            applied += 1
            v = verdict.get((c[0], pa_lib.unesc(c[4]).rstrip()))
            if v is None:
                bad.append(f"cut {i} ({c[0]} {c[1]}-{c[2]}) has no row in the record")
            elif "lost" in v:
                bad.append(f"cut {i} ({c[0]} {c[1]}-{c[2]}) is marked lost and must not be applied")
    lost = sum(1 for r in rows if r[3] == "lost")
    print(f"second-read: proposed={len(rows)} ok={len(rows) - lost} lost={lost} applied={applied}")
    if not rows:
        bad.append("the record holds no rows")
    if bad:
        print("\n".join(bad))
        print(f"second-read: REFUSED, {len(bad)} problem(s)")
        return 1

    tripped = False
    if len(rows) < MIN_CUTS:
        print(f"stop-rule-2: n/a, {len(rows)} proposed cuts, rule starts at {MIN_CUTS}")
    elif lost * LOST_SHARE > len(rows):
        print(f"stop-rule-2: TRIPPED, {lost} of {len(rows)} proposed cuts marked lost")
        tripped = True
    else:
        print(f"stop-rule-2: ok, {lost} of {len(rows)} proposed cuts marked lost")

    marked = sum(m.nbytes for path in a.marks for ms in pa_lib.load_marks(path).values() for m in ms)
    if not a.marks:
        print("stop-rule-1: not checked, pass --marks")
    elif marked < LANE_KB:
        print(f"stop-rule-1: n/a, the lane marks {marked} bytes, rule starts at {LANE_KB}")
    elif reviewed is None or reviewed < LANE_KB:
        print(f"stop-rule-1: not yet, {reviewed or 0} marked bytes read so far, rule reads the first {LANE_KB}")
    else:
        cut = sum(r[2] for r in rows if r[3] == "ok")
        if cut < MIN_YIELD * reviewed:
            print(f"stop-rule-1: TRIPPED, {cut} bytes cut from {reviewed} read ({100 * cut / reviewed:.1f}%, floor {100 * MIN_YIELD:.0f}%)")
            tripped = True
        else:
            print(f"stop-rule-1: ok, {cut} bytes cut from {reviewed} read ({100 * cut / reviewed:.1f}%)")
    print("second-read: OK, no applied cut is marked lost")
    return 3 if tripped else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

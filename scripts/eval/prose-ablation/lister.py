"""List the passages of a lane that may be cut, found again in the files as they are now.

lister.py --repo R --marks lane.tsv [--marks ...] [--file F] [--format marks|ranges] [--pinned]

  marks   (default) the stored mark format: a lane's marks file rewritten for the current text.
          A passage is found by its quotes, so a file that changed elsewhere keeps its passages; a
          passage that was edited, or that a test pins, is left out.
  ranges  file, start, end, first, last, bytes, hint: the 1-based lines for a worker to judge, with
          the first 40 characters of both end lines as the cuts file wants them.
  --pinned  print the pinned passages instead, with the test that pins each (the list the
          pinned-passage lane takes over).
A summary goes to stderr.
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402
import pa_pins  # noqa: E402


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True)
    ap.add_argument("--marks", action="append", required=True)
    ap.add_argument("--file", action="append")
    ap.add_argument("--format", choices=("marks", "ranges"), default="marks")
    ap.add_argument("--pinned", action="store_true")
    ap.add_argument("--allow-script", default=pa_pins.ALLOW_SCRIPT)
    a = ap.parse_args(argv)

    marks = {}
    for path in a.marks:
        for f, ms in pa_lib.load_marks(path).items():
            marks.setdefault(f, []).extend(ms)
    pins = pa_pins.Pins(a.repo, a.allow_script)
    kept = dropped = pinned = 0
    for f in sorted(marks):
        if a.file and f not in a.file:
            continue
        path = os.path.join(a.repo, f)
        if not os.path.isfile(path):
            dropped += len(marks[f])
            print(f"lister: {f}: file is gone, {len(marks[f])} passages dropped", file=sys.stderr)
            continue
        lines = pa_lib.split_text(pa_lib.read_text(path))
        found, lost = pa_lib.resolve(lines, marks[f])
        dropped += len(lost)
        if lost:
            print(f"lister: {f}: {len(lost)} passages edited or removed since marked, dropped", file=sys.stderr)
        for m, s, e in found:
            why = pins.reason(f, lines[s - 1:e])
            pinned += bool(why)
            if bool(why) != a.pinned:
                continue
            kept += 1
            if a.format == "marks" and not a.pinned:
                print(pa_lib.mark_row(m))
                continue
            row = [f, str(s), str(e), pa_lib.esc(pa_lib.quote(lines[s - 1], 40)), pa_lib.esc(pa_lib.quote(lines[e - 1], 40)), str(m.nbytes)]
            print("\t".join(row + [why if a.pinned else pa_lib.esc(m.hint)]))
    print(f"lister: listed {kept}, dropped {dropped}, pinned {pinned}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

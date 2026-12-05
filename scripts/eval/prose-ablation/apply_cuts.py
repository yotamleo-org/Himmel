"""Check a cuts file against the checkout and, with --apply, remove the cut passages.

apply_cuts.py <repo> <cuts.tsv> [--apply]

Row: file, start, end, action (CUT or POINTER), first, last, evidence, replacement
  start and end are 1-based inclusive lines as the file is now; first and last are the first 40
  characters of those two lines. Nothing is written unless every row checks out.
Blank lines are tidied only where a cut leaves two side by side: the pair at that seam becomes one.
A double blank line anywhere else in the file stays as it is.
"""
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402


def anchor_ok(line, want):
    got = pa_lib.quote(line, 40)
    return got == want.rstrip() or got == pa_lib.unesc(want).rstrip()


def read_rows(tsv):
    rows, bad = collections.defaultdict(list), []
    with open(tsv, encoding="utf-8") as fh:
        for i, raw in enumerate(fh, 1):
            raw = raw.rstrip("\n")
            if not raw.strip():
                continue
            c = raw.split("\t")
            if len(c) != 8:
                bad.append(f"row {i}: {len(c)} columns, want 8")
                continue
            f, s, e, action, first, last, _evidence, repl = c
            if action not in ("CUT", "POINTER") or not s.isdigit() or not e.isdigit() or int(s) > int(e):
                bad.append(f"row {i}: bad action or range")
            elif action == "POINTER" and repl in ("", "-"):
                bad.append(f"row {i}: POINTER without replacement")
            else:
                rows[f].append((int(s), int(e), action, first, last, repl, i))
    return rows, bad


def cut_text(lines, rows):
    """The file's lines with every row applied, blank lines tidied at the seams only."""
    lines = list(lines)
    for s, e, action, _first, _last, repl, _i in sorted(rows, reverse=True):
        lines[s - 1:e] = [repl] if action == "POINTER" else []
        if action != "CUT":
            continue
        k = s - 1
        if 0 < k < len(lines) and not lines[k - 1].strip() and not lines[k].strip():
            del lines[k if k < len(lines) - 1 or lines[k] != "" else k - 1]
    return lines


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    repo, tsv, apply = argv[0], argv[1], "--apply" in argv
    rows, bad = read_rows(tsv)
    texts, total = {}, 0
    for f, rs in rows.items():
        path = os.path.join(repo, f)
        if not os.path.isfile(path):
            bad.append(f"{f}: no such file")
            continue
        lines = pa_lib.split_text(pa_lib.read_text(path))
        texts[f] = lines
        prev_end = 0
        for s, e, action, first, last, repl, i in sorted(rs):
            if s <= prev_end:
                bad.append(f"row {i}: overlaps the previous range in {f}")
            prev_end = max(prev_end, e)
            if e > len(pa_lib.body_of(lines)):
                bad.append(f"row {i}: end {e} past the file's {len(pa_lib.body_of(lines))} lines")
            elif not anchor_ok(lines[s - 1], first) or not anchor_ok(lines[e - 1], last):
                bad.append(f"row {i}: anchor mismatch in {f} at {s}-{e}")
            else:
                total += pa_lib.passage_bytes(lines[s - 1:e]) - (len(repl) + 1 if action == "POINTER" else 0)
    if bad:
        print("\n".join(bad))
        print(f"FAILED: {len(bad)} problem(s)")
        return 1
    if apply:
        for f, lines in texts.items():
            with open(os.path.join(repo, f), "w", encoding="utf-8", newline="") as fh:
                fh.write("\n".join(cut_text(lines, rows[f])))
    print(f"OK {'applied' if apply else 'checked'} cut_bytes={total} files={len(rows)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

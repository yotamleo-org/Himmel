"""Cut-bounds gate: refuse any removed line that is not inside a marked passage.

cut_bounds.py --repo R --base BASE [--head HEAD] --marks lane.tsv [--marks ...]

The marks are found again in each file as it was at BASE. For every file BASE and HEAD share:
  - each removed non-blank line must lie in a marked passage;
  - a removed blank line must lie in one or sit against the run of lines removed with one;
  - an added line is allowed only as the one-line pointer that replaces a removed marked passage.
A file added at HEAD holds no removals and is not looked at. Exit 0 when every change is inside a
passage, 1 when one is not, 2 when the diff is empty or cannot be read.
"""
import argparse
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402

HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def diff_hunks(repo, base, head):
    """[(file, old_start, removed_count, added_count)] for every file that exists at BASE."""
    p = subprocess.run(["git", "-C", repo, "diff", "-U0", "--no-renames", "--no-color", "--no-prefix", "--diff-algorithm=patience", base, head],
                       capture_output=True)
    if p.returncode:
        raise ValueError(p.stderr.decode("utf-8", "replace").strip() or "git diff failed")
    out, old, header = [], None, False
    for raw in p.stdout.decode("utf-8", "replace").split("\n"):
        if raw.startswith("diff --git "):
            old, header = None, True
        elif header and raw.startswith("--- "):
            old = None if raw[4:] == "/dev/null" else raw[4:].split("\t")[0]
        elif raw.startswith("@@") and old:
            header = False
            m = HUNK.match(raw)
            if m:
                out.append((old, int(m.group(1)), 1 if m.group(2) is None else int(m.group(2)), 1 if m.group(4) is None else int(m.group(4))))
    return out


def binary_files(repo, base, head):
    """Files whose change has no text hunks, so the line gate cannot see them."""
    p = subprocess.run(["git", "-C", repo, "diff", "--numstat", "--no-renames", base, head], capture_output=True)
    return [r.split("\t", 2)[2] for r in p.stdout.decode("utf-8", "replace").split("\n") if r.startswith("-\t-\t")]


def windows(old, a, b):
    """The removed window [a, a+b-1] and every window it can slide to over equal lines."""
    seen, queue = {a}, [a]
    while queue:
        s = queue.pop()
        if s > 1 and s + b - 2 < len(old) and old[s - 2] == old[s + b - 2] and s - 1 not in seen:
            seen.add(s - 1)
            queue.append(s - 1)
        if s + b - 1 < len(old) and old[s - 1] == old[s + b - 1] and s + 1 not in seen:
            seen.add(s + 1)
            queue.append(s + 1)
    return sorted(seen)


def inside(old, covered, s, b):
    nums = range(s, s + b)
    if any(n not in covered and old[n - 1].strip() for n in nums):
        return False
    return all(n in covered for n in nums) or any(n in covered for n in nums) or (s - 1) in covered or (s + b) in covered


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True)
    ap.add_argument("--base", required=True)
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--marks", action="append", required=True)
    a = ap.parse_args(argv)
    marks = {}
    for path in a.marks:
        for f, ms in pa_lib.load_marks(path).items():
            marks.setdefault(f, []).extend(ms)
    try:
        hunks = diff_hunks(a.repo, a.base, a.head)
    except ValueError as e:
        print(f"cut-bounds: {e}")
        return 2
    if not hunks:
        print("cut-bounds: no changes to files that exist at the base; is the range right?")
        return 2
    bad, removed, files = [f"{f}: binary change cannot be checked against the marks" for f in binary_files(a.repo, a.base, a.head)], 0, set()
    cache = {}
    for f, start, nrem, nadd in hunks:
        if f not in cache:
            text = pa_lib.git_show(a.repo, a.base, f)
            old = pa_lib.body_of(pa_lib.split_text(text or ""))
            found, _lost = pa_lib.resolve(pa_lib.split_text(text or ""), marks.get(f, []))
            cache[f] = (old, {n for _m, s, e in found for n in range(s, e + 1)})
        old, covered = cache[f]
        files.add(f)
        removed += nrem
        if nrem == 0:
            bad.append(f"{f}:{start}: {nadd} line(s) added with nothing removed")
            continue
        if nadd > 1:
            bad.append(f"{f}:{start}: {nadd} lines added where a passage was removed; a pointer is one line")
            continue
        ok = [s for s in windows(old, start, nrem) if inside(old, covered, s, nrem) and (nadd == 0 or any(n in covered for n in range(s, s + nrem)))]
        if not ok:
            first = next((n for n in range(start, start + nrem) if n not in covered and old[n - 1].strip()), start)
            bad.append(f"{f}:{first}: removed line outside a marked passage: {old[first - 1][:60]!r}")
    if bad:
        print("\n".join(bad))
        print(f"cut-bounds: REFUSED, {len(bad)} change(s) outside the marked passages")
        return 1
    print(f"cut-bounds: OK, {removed} removed line(s) in {len(files)} file(s), all inside marked passages")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

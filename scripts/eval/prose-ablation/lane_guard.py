"""Lane guard: refuse a diff that changes a file outside the lane's file list.

lane_guard.py (--lane NAME | --manifest FILE) (--base B --head H [--repo R] | --files FILE|-) [--allow GLOB ...]

The lane's list is lanes/NAME.txt beside this script, or any file whose first column holds paths.
The changed files come from `git diff --name-only B...H` or from a file or stdin, one path per line.
--allow adds a glob for a file the PR may also carry (its second-read record, a plugin version
file). Exit 0 when every changed file is listed, 1 when one is not, 2 on unusable input.
"""
import argparse
import fnmatch
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pa_lib  # noqa: E402


def changed_files(a):
    if a.files:
        text = sys.stdin.read() if a.files == "-" else open(a.files, encoding="utf-8").read()
        return [x.strip() for x in text.split("\n") if x.strip()]
    p = subprocess.run(["git", "-C", a.repo, "diff", "--name-only", "--no-renames", f"{a.base}...{a.head}"], capture_output=True, text=True)
    if p.returncode:
        raise ValueError(p.stderr.strip() or "git diff failed")
    return [x for x in p.stdout.split("\n") if x]


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--lane")
    ap.add_argument("--manifest")
    ap.add_argument("--files")
    ap.add_argument("--base")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--allow", action="append", default=[])
    a = ap.parse_args(argv)
    manifest = a.manifest or (os.path.join(os.path.dirname(os.path.abspath(__file__)), "lanes", a.lane + ".txt") if a.lane else None)
    if not manifest or not os.path.isfile(manifest) or not (a.files or a.base):
        print("lane-guard: need a lane or manifest that exists, and --files or --base")
        return 2
    try:
        files = changed_files(a)
    except (OSError, ValueError) as e:
        print(f"lane-guard: {e}")
        return 2
    if not files:
        print("lane-guard: no changed files; is the range right?")
        return 2
    listed = set(pa_lib.read_manifest(manifest))
    out = [f for f in files if f not in listed and not any(fnmatch.fnmatch(f, g) for g in a.allow)]
    if out:
        print(f"lane-guard: REFUSED, {len(out)} of {len(files)} changed file(s) outside the lane:")
        print("\n".join("  " + f for f in out))
        return 1
    print(f"lane-guard: OK, {len(files)} changed file(s), all in the lane")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

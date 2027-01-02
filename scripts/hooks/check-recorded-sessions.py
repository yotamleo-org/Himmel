#!/usr/bin/env python3
"""check-recorded-sessions.py - refuse recorded sessions in a commit, a push or a pull request.

Usage: check-recorded-sessions.py                  the files the next commit adds or changes
       check-recorded-sessions.py --push           every commit this push sends (pre-commit names the refs)
       check-recorded-sessions.py --range <a> <b>  the files that differ between two commits
A made-up session of a test needs a line in recorded-sessions-allowed.tsv: path, tab, reason.
A file that was a session before the change is a known one and may change.
Exit: 0 none found, 1 refused, 2 could not look.
"""

import importlib.util
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ALLOWED = "scripts/hooks/recorded-sessions-allowed.tsv"
RAW = ["--raw", "-z", "-M100%", "--no-abbrev"]
LINK = (b"120000", b"160000")
GIT_VARS = ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
            "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX", "GIT_IMPLICIT_WORK_TREE", "GIT_GRAFT_FILE",
            "GIT_REPLACE_REF_BASE", "GIT_SHALLOW_FILE", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT")


def recogniser():
    sys.dont_write_bytecode = True
    path = os.path.join(HERE, "..", "vm", "boat", "lib", "session-shape.py")
    spec = importlib.util.spec_from_file_location("session_shape", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def git(*args, given=None, missing_ok=False):
    done = subprocess.run(["git", *args], input=given, capture_output=True)
    if done.returncode and not missing_ok:
        raise RuntimeError("git " + args[0] + ": " + done.stderr.decode("utf-8", "replace").strip())
    return b"" if done.returncode else done.stdout


def changes(raw):
    """Yield (commit, path, blob, blobs before) of each added or changed file; the commit is b"" in a plain diff."""
    fields, commit = iter(raw.split(b"\0")), b""
    for field in fields:
        if not field.startswith(b":"):
            commit = field or commit
            continue
        parents = len(field) - len(field.lstrip(b":"))
        words = field.lstrip(b":").split()
        mode, before, blob, status = words[parents], words[parents + 1:-2], words[-2], words[-1]
        path = next(fields)
        if parents == 1 and status[:1] in b"RC":
            next(fields)
        elif blob.strip(b"0") and mode not in LINK:
            yield commit, path, blob, tuple(b for b in before if b.strip(b"0"))


def staged():
    born = git("rev-parse", "-q", "--verify", "HEAD", missing_ok=True)
    parents = ["HEAD" if born else git("hash-object", "-t", "tree", "--stdin", given=b"").decode().strip()]
    merging = git("rev-parse", "--git-path", "MERGE_HEAD").decode().rstrip("\n")
    if os.path.exists(merging):
        with open(merging) as f:
            parents += f.read().split()
    found = [{f[1:3]: f[3] for f in changes(git("diff", "--cached", *RAW, parent, "--"))} for parent in parents]
    new = sorted(set(found[0]).intersection(*found[1:]))
    return [(b"", *key, tuple(b for side in found for b in side[key])) for key in new], ":"


def pushed():
    tip = os.environ.get("PRE_COMMIT_TO_REF") or os.environ.get("PRE_COMMIT_LOCAL_BRANCH") or "HEAD"
    remote = os.environ.get("PRE_COMMIT_REMOTE_NAME", "")
    fetched = remote and git("for-each-ref", "--count=1", "refs/remotes/" + remote + "/")
    known = "--remotes=" + remote if fetched else "--remotes"
    commits = git("rev-list", "--reverse", tip, "--not", known)
    return list(changes(git("diff-tree", "--stdin", "-r", "-c", "--root", *RAW, given=commits))), tip + ":"


def between(base, tip):
    return list(changes(git("diff", *RAW, base, tip, "--"))), tip + ":"


def allowed(state):
    names = set()
    for row in git("cat-file", "blob", state + ALLOWED, missing_ok=True).splitlines():
        if not row.strip() or row.startswith(b"#"):
            continue
        name, _, reason = row.partition(b"\t")
        if not name or not reason.strip():
            raise RuntimeError(ALLOWED + ": a line needs a path, a tab and a reason: " + row.decode("utf-8", "replace"))
        names.add(name)
    return names


def blobs(ids):
    """Yield (id, content) of each blob, all from one git process."""
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as reader:
        for blob in ids:
            reader.stdin.write(blob + b"\n")
            reader.stdin.flush()
            head = reader.stdout.readline().split()
            if len(head) != 3:
                raise RuntimeError("git cat-file: " + b" ".join(head).decode())
            yield blob, reader.stdout.read(int(head[2]))
            reader.stdout.read(1)


def sessions(suspect, pairs):
    """The pairs (blob, path) that are sessions: the name counts too, so one content under two names is two questions."""
    pairs = sorted(set(pairs))
    read = blobs(blob for blob, _ in pairs)
    return {pair for pair, (_, data) in zip(pairs, read) if suspect(pair[1], lambda data=data: data)}


def main(args):
    index = os.environ.get("GIT_INDEX_FILE")
    for name in GIT_VARS:
        os.environ.pop(name, None)
    if args == []:
        if index:
            os.environ["GIT_INDEX_FILE"] = index
        files, state = staged()
    elif args == ["--push"]:
        files, state = pushed()
    elif len(args) == 3 and args[0] == "--range":
        files, state = between(*args[1:])
    else:
        raise RuntimeError(__doc__)
    names = allowed(state) if files else ()
    files = [f for f in files if f[1] not in names]
    if not files:
        return 0
    suspect = recogniser().suspect
    bad = sessions(suspect, [(blob, path) for _, path, blob, _ in files])
    files = [f for f in files if (f[2], f[1]) in bad]
    known = sessions(suspect, [(blob, path) for _, path, _, before in files for blob in before])
    hits = [(commit, path) for commit, path, _, before in files if not any((blob, path) in known for blob in before)]
    if not hits:
        return 0
    print("Refused: recorded sessions don't belong in a commit.", file=sys.stderr)
    for commit, path in hits:
        where = "  (commit " + commit.decode()[:12] + ")" if commit else ""
        print("  " + path.decode("utf-8", "backslashreplace") + where, file=sys.stderr)
    print("Each of these looks like the record of an agent's session, or is packed so that nobody can look inside.\n"
          "Move the file out of the repository and take it out of the commit: git rm --cached <file>", file=sys.stderr)
    if args == ["--push"]:
        print("Then make the named commit again without it: a later commit that deletes the file still sends it.", file=sys.stderr)
    print("Is it a made-up session for a test? Add its path, a tab and the reason to " + ALLOWED + ".", file=sys.stderr)
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, RuntimeError, ValueError, StopIteration) as error:
        print("check-recorded-sessions: could not look, so nothing goes through: " + str(error), file=sys.stderr)
        sys.exit(2)

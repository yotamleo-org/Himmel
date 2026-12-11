#!/usr/bin/env bash
# librarian.sh — keep the handover bucket's top level short. Dry run by default,
# --apply to move. Moves only (git mv for a tracked file, a plain rename for an
# untracked or ignored one), never deletes, never overwrites.
#
# A GROUP of top-level files moves into <bucket>/archive/YYYY-MM/ (month of its
# newest member) when no member is PINNED. Groups, built once per pass from a
# snapshot of the top level and of every top-level *.fleet.json:
#   chief group  a HIMMEL-nextleg-* doc plus every file starting with its stem + . or -
#   doc group    a worker doc plus <stem>-RESUME*, -HANDOFF*, -judge-*, <stem>.* and,
#                when a fleet row names the doc with a label, that label's launcher
#                and <label>-PR-BODY.md / -PR-TITLE.txt (only when every doc sharing
#                the label moves too and the launcher itself is unpinned)
#   single file  any other regular file at the top level, in launch/ or in cloud-briefs/
# A pass handles chief groups, then doc groups, then single files. A pinned member
# keeps its whole group. Only regular files directly in those three folders are
# read or moved (K7): no symlink, no other folder, no worktree.
#
# Pins (a dry run prints `KEEP <pins> <file>` or `MOVE <file> -> <dir>/` per file):
#   K1  a queue lock is held on the doc (queue-lock.sh status --sweep, in any state)
#   K2  a pending arm row (fire-at later than one day ago) names the doc
#   K3  a live process names the file (argv equal to the path, `load <path>` inside an
#       argument, or -n / --name <doc stem>)
#   K4  a live chief's group, its fleet-row docs, their launchers and its sidecar paths;
#       a launcher whose label a pinned doc carries. A chief is live when its doc holds
#       a queue lock or is named by a process, or has no -HANDOFF.md and changed within
#       1 day, or changed within 6 hours. A chief whose move was skipped or put back
#       counts as live for the rest of the pass
#   K5  a fleet row carries a t3_thread: its doc and its chief group
#   K6  the file changed within 30 minutes (the chief doc within 6 hours: its group)
#   K8  a non-session file whose basename a tracked file of the himmel checkout names
#   K9  a .jsonl, .tsv or .state ledger changed within 7 days
#   K10 a *.lock file another process holds flock on (the librarian holds it for the move)
#   K11 a non-session file whose basename a doc pinned by K1 to K5 names
#   K12 a cloud brief a cloud-route.jsonl row of the last 7 days names
# A check that cannot be read keeps what it could pin and prints `SKIP unreadable K<n>`;
# an unreadable K1, K2 or K3 stops the bucket pass. The bucket pass needs Linux (/proc)
# and util-linux flock, else it prints `SKIP platform` and moves nothing there.
# A group moves whole or is put back; a present .git/index.lock makes it `SKIP busy` (a
# member git mv refused on the lock is retried every second for LIBRARIAN_BUSY_WAIT
# seconds, 60 by default). A destination that exists gets <name>.dup-<n>. Each group's
# _index.md rows (reason wrapped, halted, ticket-done, unfinished, chief, file, duplicate)
# are written right after its move. A pass holds flock on <archive>/.librarian.lock; a
# second pass prints `SKIP running`.
#
# Also moved: <sessions-dir>/*.md older than --sessions-days (30) to
# sessions/_archive/YYYY-MM/ and <root>/auto-arm-status-*.md older than --auto-arm-days
# (7) to <root>/archive/auto-arm-status/YYYY-MM/; an untracked file or an existing
# destination there is skipped with a SKIP line, a held queue lock too.
# With --require-cited DIR (off by default) a worker doc also needs its ticket key cited
# in a compounded note: some *.md under DIR must hold the key as a whole token, else the
# doc stays with a `SKIP uncited` line.
#
# Output: one line per file, `top-level: now=<n> projected=<m>` (the bucket's direct
# entries now, and after the planned moves plus the archive, launch and cloud-briefs
# folders still missing), with --apply `top-level: after=<n>` from a fresh count, and a
# summary line `librarian: <mode> moved|would-move=<n> kept=<n> ...`.
#
# Usage: librarian.sh [--dry-run|--apply] [--root DIR] [--bucket DIR]
#          [--sessions-dir DIR] [--mirror DIR] [--days N] [--sessions-days N]
#          [--auto-arm-days N] [--require-cited DIR]
# Defaults: root = handover_root; bucket = <root>/<user_slug>/himmel; sessions-dir
# = <root>/../sessions; mirror = $HIMMEL_JIRA_MIRROR, else
# ~/.himmel/state/jira-mirror/${JIRA_PROJECT_KEY:-HIMMEL}. --days is accepted and
# ignored by the bucket pass.
# Test seams, each honoured only when LIBRARIAN_TEST_MODE=1: LIBRARIAN_PROC_DIR (/proc),
# LIBRARIAN_HIMMEL_DIR (the primary checkout), LIBRARIAN_PRE_MOVE_HOOK (run as
# `<hook> <group> <point>`: point 0 just before the group's recheck, n just before its
# n-th member move, post after its last move and before its index rows), LIBRARIAN_GIT
# (git), LIBRARIAN_BUSY_WAIT (60 seconds) and LIBRARIAN_NOW (the clock, epoch seconds).
# Exit: 0 ok, 1 a move failed, 2 usage.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/handover-path.sh
. "$HERE/../lib/handover-path.sh"
# shellcheck source=../lib/worker-tail-status.sh
. "$HERE/../lib/worker-tail-status.sh"
# shellcheck source=../lib/git-clean.sh
. "$HERE/../lib/git-clean.sh"
git_env_scrub

ROOT=""; BUCKET=""; SESSIONS=""; MIRROR=""; APPLY=0; DAYS=30; SDAYS=30; ADAYS=7; CITED=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root|--bucket|--sessions-dir|--mirror|--days|--sessions-days|--auto-arm-days|--require-cited)
      [ $# -ge 2 ] || { echo "librarian: $1 needs a value" >&2; exit 2; } ;;
  esac
  case "$1" in
    --root) ROOT="$2"; shift 2 ;;
    --bucket) BUCKET="$2"; shift 2 ;;
    --sessions-dir) SESSIONS="$2"; shift 2 ;;
    --mirror) MIRROR="$2"; shift 2 ;;
    --days) DAYS="$2"; shift 2 ;;
    --sessions-days) SDAYS="$2"; shift 2 ;;
    --auto-arm-days) ADAYS="$2"; shift 2 ;;
    --require-cited) CITED="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --dry-run) APPLY=0; shift ;;
    *) echo "librarian: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
for n in "$DAYS" "$SDAYS" "$ADAYS"; do
  case "$n" in ''|*[!0-9]*) echo "librarian: day counts must be whole numbers" >&2; exit 2 ;; esac
done
if [ "${LIBRARIAN_TEST_MODE:-}" != 1 ]; then
  unset LIBRARIAN_PROC_DIR LIBRARIAN_HIMMEL_DIR LIBRARIAN_PRE_MOVE_HOOK LIBRARIAN_GIT LIBRARIAN_BUSY_WAIT LIBRARIAN_NOW
fi

if [ -z "$ROOT" ]; then ROOT="$(handover_root)" || exit 2; fi
[ -d "$ROOT" ] || { echo "librarian: --root '$ROOT' is not a directory" >&2; exit 2; }
ROOT="$(cd "$ROOT" && pwd -P)"
if [ -z "$BUCKET" ]; then
  # shellcheck source=../lib/user-slug.sh
  . "$HERE/../lib/user-slug.sh"
  slug="$(user_slug)" || { echo "librarian: no --bucket and no user slug" >&2; exit 2; }
  BUCKET="$ROOT/$slug/himmel"
fi
[ -d "$BUCKET" ] || { echo "librarian: --bucket '$BUCKET' is not a directory" >&2; exit 2; }
BUCKET="$(cd "$BUCKET" && pwd -P)"
if [ -n "$CITED" ]; then
  [ -d "$CITED" ] || { echo "librarian: --require-cited '$CITED' is not a directory" >&2; exit 2; }
  CITED="$(cd "$CITED" && pwd -P)"
fi
[ -n "$SESSIONS" ] || SESSIONS="$ROOT/../sessions"
[ -d "$SESSIONS" ] && SESSIONS="$(cd "$SESSIONS" && pwd -P)" || SESSIONS=""
[ -n "$MIRROR" ] || MIRROR="${HIMMEL_JIRA_MIRROR:-$HOME/.himmel/state/jira-mirror/${JIRA_PROJECT_KEY:-HIMMEL}}"

LB_BUCKET_PASS=1
if [ "$(uname -s)" != Linux ] || ! command -v flock >/dev/null 2>&1; then
  LB_BUCKET_PASS=0
  echo "SKIP platform"
fi
LB_ARCHIVE="$(bash "$HERE/../lib/handover-path.sh" subdir "$BUCKET" archive)" || exit 2
LB_LAUNCH="$(bash "$HERE/../lib/handover-path.sh" subdir "$BUCKET" launch)" || exit 2
LB_BRIEF="$(bash "$HERE/../lib/handover-path.sh" subdir "$BUCKET" cloud-brief)" || exit 2
if [ -n "${LIBRARIAN_HIMMEL_DIR:-}" ]; then
  LB_HIMMEL="$LIBRARIAN_HIMMEL_DIR"
else
  LB_HIMMEL="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || LB_HIMMEL=""  # swallow-ok: an empty checkout path makes K8 print SKIP unreadable K8 and keep every non-session file
  LB_HIMMEL="${LB_HIMMEL%/.git}"
fi
export LB_BUCKET_PASS LB_ARCHIVE LB_LAUNCH LB_BRIEF LB_HIMMEL LB_QUEUE_LOCK="$HERE/queue-lock.sh"

if [ -n "${TMPDIR:-}" ]; then TAILS="$(mktemp "${TMPDIR%/}/librarian-tails.XXXXXX")" || exit 1; else TAILS="$(mktemp -t librarian-tails.XXXXXX)" || exit 1; fi
trap 'rm -f "$TAILS"' EXIT
for f in "$BUCKET"/*.md; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  case "${f##*/}" in HIMMEL-nextleg-*) continue ;; esac
  printf '%s\t%s\n' "${f##*/}" "$(worker_tail_status "$f")"
done > "$TAILS"

python3 -I - "$ROOT" "$BUCKET" "$SESSIONS" "$MIRROR" "$APPLY" "$SDAYS" "$ADAYS" "$TAILS" "$CITED" <<'PY'
import calendar, errno, fcntl, json, os, re, string, subprocess, sys, tempfile, time
from urllib.parse import quote, unquote

root, bucket, sessions, mirror, apply, sdays, adays, tails_file, cited_dir = sys.argv[1:10]
apply = apply == "1"
E = os.environ
test_mode = E.get("LIBRARIAN_TEST_MODE") == "1"
bucket_pass = E.get("LB_BUCKET_PASS") == "1"
archive_dir, launch_dir, brief_dir = E["LB_ARCHIVE"], E["LB_LAUNCH"], E["LB_BRIEF"]
queue_lock, himmel_dir = E["LB_QUEUE_LOCK"], E.get("LB_HIMMEL", "")
proc_dir = (E.get("LIBRARIAN_PROC_DIR") if test_mode else None) or "/proc"
git_bin = (E.get("LIBRARIAN_GIT") if test_mode else None) or "git"
hook = (E.get("LIBRARIAN_PRE_MOVE_HOOK") if test_mode else None) or ""
busy_wait = int((E.get("LIBRARIAN_BUSY_WAIT") if test_mode else None) or 60)
fixed_now = float(E["LIBRARIAN_NOW"]) if test_mode and E.get("LIBRARIAN_NOW") else None

GRACE, CHIEF_GRACE, CHIEF_MARGIN, ARM_WINDOW, LEDGER_WINDOW, ROUTE_WINDOW = 1800, 21600, 86400, 86400, 7 * 86400, 7 * 86400
WORKER = re.compile(r"^[A-Z][A-Z0-9]*-[0-9]+-")
MONTH = re.compile(r"^\d{4}-\d{2}$")
UPPER, LOWER = string.ascii_uppercase, string.ascii_lowercase
ascii_lower = lambda s: s.translate(str.maketrans(UPPER, LOWER))

tails = {}
for line in open(tails_file, encoding="utf-8", errors="replace"):
    name, _, tail = line.rstrip("\n").partition("\t")
    tails[name] = tail

counts = {"busy": 0, "uncited": 0, "locked": 0, "young": 0, "untracked": 0, "clash": 0}
pin_counts = {}
moved_map = {}
failed = 0
unreadable_said = set()


class Unreadable(Exception):
    def __init__(self, check):
        Exception.__init__(self, check)
        self.check = check


def say_unreadable(check):
    if check not in unreadable_said:
        unreadable_said.add(check)
        print("SKIP unreadable %s" % check)


def clock():
    return fixed_now if fixed_now is not None else time.time()


def mt(p):
    try:
        return os.lstat(p).st_mtime
    except OSError:
        return None


def month_of(t):
    return time.strftime("%Y-%m", time.localtime(t))


def date_of(t):
    return time.strftime("%Y-%m-%d", time.localtime(t))


def child_env():
    e = dict(E)
    e["HANDOVER_DIR"] = root
    return e


def git(args):
    return subprocess.run([git_bin] + args, capture_output=True, text=True, env=dict(E, LC_ALL="C"))


def tracked_set(d):
    r = git(["-C", d, "ls-files", "-z"])
    if r.returncode != 0:
        if "not a git repository" in git(["-C", d, "rev-parse", "--git-dir"]).stderr:
            return set()
        return None
    return set(x for x in r.stdout.split("\0") if x)


def is_session(name):
    return name.endswith(".md") and (WORKER.match(name) is not None or name.startswith("HIMMEL-nextleg-"))


def ticket_done(name):
    m = re.match(r"([A-Z][A-Z0-9]*-[0-9]+)", name)
    if not m:
        return None
    try:
        for l in open(os.path.join(mirror, m.group(1) + ".md"), encoding="utf-8", errors="replace"):
            if l.startswith("statusCategory:"):
                return m.group(1), "Done" in l
            if l.startswith("# "):
                break
    except OSError:
        pass
    return m.group(1), False


cited_keys = set()
if cited_dir:
    key_re = re.compile(r"(?<![A-Za-z0-9_-])[A-Z][A-Z0-9]*-[0-9]+(?![A-Za-z0-9_])")
    for dp, _, fns in os.walk(cited_dir):
        for fn in fns:
            path = os.path.join(dp, fn)
            if fn.endswith(".md") and os.path.isfile(path) and not os.path.islink(path):
                with open(path, encoding="utf-8", errors="replace") as fh:
                    cited_keys.update(key_re.findall(fh.read()))


def sweep_held():
    r = subprocess.run(["bash", queue_lock, "status", "--sweep", root], capture_output=True, text=True, env=child_env())
    if r.returncode not in (0, 20):
        raise Unreadable("K1")
    held = set()
    for line in r.stdout.splitlines():
        m = re.match(r"slug=(\S+)", line)
        if m:
            held.add(m.group(1))
    return held


def slug_map(paths):
    m = {}
    for i in range(0, len(paths), 500):
        chunk = paths[i:i + 500]
        r = subprocess.run(["bash", queue_lock, "slugs", root] + chunk, capture_output=True, text=True, env=child_env())
        if r.returncode != 0:
            raise Unreadable("K1")
        for line in r.stdout.split("\n"):
            if line:
                slug, _, p = line.partition("\t")
                m[p] = slug
    return m


def lockdir(slug):
    return os.path.join(root, ".locks", "queue", slug + ".lock")


def load_arms(at):
    p = os.path.join(root, ".locks", "arms.jsonl")
    paths, keys = set(), set()
    if not os.path.lexists(p):
        return paths, keys
    try:
        with open(p, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except (OSError, UnicodeDecodeError):
        raise Unreadable("K2")
    for ln in lines:
        if not ln.strip():
            continue
        try:
            row = json.loads(ln)
            fire = time.mktime(time.strptime(row["fire-at"], "%Y%m%d%H%M"))
            handover, key = row.get("handover", ""), row.get("handover-key", "")
            if not isinstance(handover, str) or not isinstance(key, str):
                raise ValueError("field type")
        except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
            raise Unreadable("K2")
        if fire > at - ARM_WINDOW:
            if handover:
                paths.add(os.path.normpath(handover))
            if key:
                keys.add(key)
    return paths, keys


class Procs:
    def __init__(self):
        try:
            names = os.listdir(proc_dir)
        except OSError:
            raise Unreadable("K3")
        self.args, self.loads, self.named = set(), [], set()
        for n in names:
            if not n.isdigit():
                continue
            try:
                with open(os.path.join(proc_dir, n, "cmdline"), "rb") as fh:
                    data = fh.read()
            except OSError as exc:
                if exc.errno in (errno.ENOENT, errno.ESRCH):
                    continue
                raise Unreadable("K3")
            prev = ""
            for a in data.decode("utf-8", "replace").split("\0"):
                self.args.add(a)
                if "load " in a:
                    self.loads.append(a)
                if prev in ("-n", "--name"):
                    self.named.add(a)
                prev = a

    def names(self, path):
        if path in self.args:
            return True
        needle = "load " + path
        if any(needle in a for a in self.loads):
            return True
        return path.endswith(".md") and os.path.basename(path)[:-3] in self.named


def load_routes(at):
    p = os.path.join(bucket, "cloud-route.jsonl")
    names = set()
    if not os.path.lexists(p):
        return names
    try:
        with open(p, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
    except (OSError, UnicodeDecodeError):
        raise Unreadable("K12")
    for ln in lines:
        if not ln.strip():
            continue
        try:
            row = json.loads(ln)
            t = calendar.timegm(time.strptime(row["time"][:19], "%Y-%m-%dT%H:%M:%S"))
            brief = os.path.basename(row["brief"])
        except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
            raise Unreadable("K12")
        if t > at - ROUTE_WINDOW:
            names.add(brief)
    return names


class F:
    __slots__ = ("path", "name", "rel", "mtime", "tracked")

    def __init__(self, path, rel, mtime, tracked):
        self.path, self.name, self.rel, self.mtime, self.tracked = path, os.path.basename(path), rel, mtime, tracked


pass_lock_fd = None
if bucket_pass and any(os.path.realpath(d) != os.path.normpath(d) for d in (archive_dir, launch_dir, brief_dir)):
    say_unreadable("archive")
    bucket_pass = False
if apply:
    if bucket_pass:
        try:
            for d in (archive_dir, launch_dir, brief_dir):
                os.makedirs(d, exist_ok=True)
        except OSError as exc:
            print("FAIL mkdir %s: %s" % (d, exc), file=sys.stderr)
            sys.exit(1)
        pass_lock_fd = os.open(os.path.join(archive_dir, ".librarian.lock"), os.O_RDWR | os.O_CREAT, 0o644)
        try:
            fcntl.flock(pass_lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("SKIP running")
            sys.exit(0)
elif bucket_pass and os.path.exists(os.path.join(archive_dir, ".librarian.lock")):
    try:
        fd = os.open(os.path.join(archive_dir, ".librarian.lock"), os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("SKIP running")
            sys.exit(0)
        os.close(fd)
    except OSError:
        pass

bucket_tracked = tracked_set(bucket)
if bucket_tracked is None:
    say_unreadable("git")
    bucket_pass = False
    bucket_tracked = set()
files, top_links, top_count = {}, [], 0
for e in sorted(os.scandir(bucket), key=lambda e: e.name):
    top_count += 1
    if e.is_symlink():
        top_links.append(e.path)
    elif e.is_file(follow_symlinks=False):
        files[e.path] = F(e.path, e.name, e.stat(follow_symlinks=False).st_mtime, e.name in bucket_tracked)
for d in (launch_dir, brief_dir):
    if os.path.isdir(d) and not os.path.islink(d):
        for e in sorted(os.scandir(d), key=lambda e: e.name):
            if e.is_file(follow_symlinks=False) and not e.is_symlink():
                rel = os.path.relpath(e.path, bucket)
                files[e.path] = F(e.path, rel, e.stat(follow_symlinks=False).st_mtime, rel in bucket_tracked)
top_names = sorted(f.name for f in files.values() if os.path.dirname(f.path) == bucket)
top_set = set(top_names)

manifests = {}      # chief stem -> list of rows, or None when unreadable
for n in top_names:
    if n.endswith(".fleet.json"):
        stem = n[:-len(".fleet.json")]
        try:
            with open(os.path.join(bucket, n), encoding="utf-8") as fh:
                doc = json.load(fh)
            rows = doc.get("workers")
            if not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows):
                raise ValueError
            manifests[stem] = rows
        except (OSError, ValueError, AttributeError, UnicodeDecodeError):
            manifests[stem] = None
row_label, label_docs, t3_docs, t3_stems, doc_labels = {}, {}, set(), set(), {}
for stem, rows in manifests.items():
    for r in rows or []:
        doc = os.path.basename(str(r.get("doc", "")))
        label = r.get("label")
        if doc and label and doc not in row_label:
            row_label[doc] = str(label)
        if doc and label:
            label_docs.setdefault(str(label), set()).add(doc)
            doc_labels.setdefault(doc, set()).add(str(label))
        if r.get("t3_thread"):
            t3_docs.add(os.path.join(bucket, doc))
            t3_stems.add(stem)
bad_manifests = sorted(s for s, rows in manifests.items() if rows is None)

nextleg_md = set(n for n in top_names if n.startswith("HIMMEL-nextleg-") and n.endswith(".md"))


def is_chief_child(n):
    stem = n[:-3]
    return any(stem[:i] + ".md" in nextleg_md for i in range(1, len(stem)) if stem[i] in "-.")


chief_stems = set(n[:-3] for n in nextleg_md if not is_chief_child(n))
worker_docs = set(n for n in top_names if is_session(n) and not n.startswith("HIMMEL-nextleg-"))


def worker_child(n):
    m = re.match(r"(.+?)-(?:RESUME|HANDOFF|judge-)", n)
    if m and m.group(1) + ".md" in worker_docs:
        return True
    dot = n.split(".", 1)[0]
    return dot + ".md" in worker_docs and dot + ".md" != n


primaries = set(n for n in worker_docs if not worker_child(n))
groups = []         # dicts: kind, key, members(paths), stem, label
chief_members, doc_members = {s: [] for s in chief_stems}, {p: [] for p in primaries}
singles = []
for n in top_names:
    path = os.path.join(bucket, n)
    chief = None
    for i in range(len(n) - 1, 0, -1):
        if n[i] in "-." and n[:i] in chief_stems:
            chief = n[:i]
            break
    if chief:
        chief_members[chief].append(path)
        continue
    if n in primaries:
        doc_members[n].append(path)
        continue
    cands = []
    for mk in ("-RESUME", "-HANDOFF", "-judge-"):
        i = n.find(mk)
        if i > 0:
            cands.append(n[:i])
    cands += [n[:i] for i, c in enumerate(n) if c == "." and i > 0]
    owner = next((c + ".md" for c in cands if c + ".md" in primaries), None)
    if owner:
        doc_members[owner].append(path)
    else:
        singles.append(path)
for d in (launch_dir, brief_dir):
    singles += sorted(p for p in files if os.path.dirname(p) == d)

for stem in sorted(chief_stems):
    groups.append({"kind": "chief", "key": stem + ".md", "stem": stem, "members": sorted(chief_members[stem]), "reason": "chief"})
for p in sorted(primaries):
    groups.append({"kind": "doc", "key": p, "stem": p[:-3], "members": sorted(doc_members[p]), "reason": None})
single_groups = []
for p in sorted(singles):
    single_groups.append({"kind": "file", "key": files[p].name, "stem": None, "members": [p], "reason": "file"})


class Ctx:
    def __init__(self, fresh, held=None):
        self.fresh, self.held, self.now = fresh, held, clock()
        self.arm_paths, self.arm_keys = load_arms(self.now)
        self.procs = Procs()

    def k1(self, path):
        s = slugs.get(path)
        if s is None:
            return False
        return os.path.isdir(lockdir(s)) if self.fresh else s in self.held

    def k2(self, path):
        if os.path.normpath(path) in self.arm_paths:
            return True
        if path.startswith(root + os.sep):
            return "root-relative:" + ascii_lower(path[len(root) + 1:]) in self.arm_keys
        return False


slugs = {}
k8_names, k8_unreadable = set(), False
k11_text, k11_tokens, k11_unreadable = "", set(), False
route_names, route_unreadable = set(), False
live_stems, k4_paths = set(), {}
kept_chiefs = set()


def chief_live(stem, ctx):
    if stem in kept_chiefs:
        return True
    doc = os.path.join(bucket, stem + ".md")
    if ctx.k1(doc) or ctx.procs.names(doc):
        return True
    m = mt(doc)
    if m is None:
        return False
    if ctx.now - m < CHIEF_GRACE:
        return True
    return not os.path.exists(os.path.join(bucket, stem + "-HANDOFF.md")) and ctx.now - m < CHIEF_MARGIN


def manifest_paths(stem):
    """Docs, launchers and sidecar paths a live chief's manifest names (K4)."""
    paths = set()
    mpath = os.path.join(bucket, stem + ".fleet.json")
    r = subprocess.run(["bash", os.path.join(os.path.dirname(queue_lock), "chief-kit", "fleet-manifest.sh"), "list", mpath],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise Unreadable("K4")
    for line in r.stdout.splitlines():
        if line:
            paths.add(os.path.normpath(line))
    for row in manifests.get(stem) or []:
        label = row.get("label")
        if label:
            paths.add(os.path.join(launch_dir, "launch-%s.sh" % label))
            paths.add(os.path.join(bucket, "launch-%s.sh" % label))
    side = os.path.join(bucket, stem + ".launchers.sha256")
    try:
        with open(side, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                parts = line.rstrip("\n").split(None, 1)
                if len(parts) == 2:
                    paths.add(os.path.normpath(parts[1].strip()))
    except FileNotFoundError:
        pass
    except OSError:
        raise Unreadable("K4")
    return paths


def keep_chief(stem):
    """A chief whose group stays (pinned, skipped, busy or put back) counts as live: its row docs stay."""
    if stem in kept_chiefs:
        return
    kept_chiefs.add(stem)
    if stem not in k4_paths and manifests.get(stem) is not None:
        try:
            k4_paths[stem] = manifest_paths(stem)
        except Unreadable as u:
            say_unreadable(u.check)
            if "kept" not in bad_manifests:
                bad_manifests.append("kept")


def label_of_aux(name):
    m = re.match(r"^launch-(.+)\.sh$", name)
    if m:
        return m.group(1)
    m = re.match(r"^(.+)-PR-(?:BODY\.md|TITLE\.txt)$", name)
    return m.group(1) if m else None


def own_pins(path, ctx, hold):
    f = files[path]
    name = f.name
    pins = set()
    if name.endswith(".md") and ctx.k1(path):
        pins.add("K1")
    if ctx.k2(path):
        pins.add("K2")
    if ctx.procs.names(path):
        pins.add("K3")
    if path in t3_docs:
        pins.add("K5")
    mtime = mt(path) if ctx.fresh else f.mtime
    if mtime is None:
        mtime = ctx.now
    if ctx.now - mtime < GRACE:
        pins.add("K6")
    if not is_session(name):
        if k8_unreadable or name in k8_names:
            pins.add("K8")
        if k11_unreadable or named_by_live_doc(name):
            pins.add("K11")
    if name.endswith((".jsonl", ".tsv", ".state")) and ctx.now - mtime < LEDGER_WINDOW:
        pins.add("K9")
    if name.startswith("cloud-brief-") and name.endswith(".md") and (route_unreadable or name in route_names):
        pins.add("K12")
    if name.endswith(".lock"):
        try:
            fd = os.open(path, os.O_RDONLY)
        except OSError:
            say_unreadable("K10")
            pins.add("K10")
        else:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                pins.add("K10")
                os.close(fd)
            else:
                if hold is not None:
                    hold.append(fd)
                else:
                    os.close(fd)
    for stem in live_stems | kept_chiefs:
        if path in k4_paths.get(stem, ()):
            pins.add("K4")
    if bad_manifests and (name in worker_docs or label_of_aux(name) is not None and name.startswith("launch-")):
        pins.add("K4")
    return pins


def named_by_live_doc(name):
    if name in k11_tokens:
        return True
    return (not re.fullmatch(r"[^\s\"'`<>()\[\]{},;|]+", name)) and name in k11_text


def group_pins(g, ctx, hold):
    pins = set()
    for m in g["members"]:
        pins |= own_pins(m, ctx, hold)
    if g["kind"] == "chief":
        stem = g["stem"]
        doc = os.path.join(bucket, stem + ".md")
        if chief_live(stem, ctx):
            pins.add("K4")
        m = mt(doc)
        if m is not None and ctx.now - m < CHIEF_GRACE:
            pins.add("K6")
        if stem in t3_stems:
            pins.add("K5")
        if stem in bad_manifests:
            pins.add("K4")
    return pins


def sort_pins(pins):
    return sorted(pins, key=lambda s: (int(re.sub(r"\D", "", s) or 0), s))


def newest_month(g):
    ts = [files[m].mtime for m in g["members"] if m in files]
    return month_of(max(ts)) if ts else month_of(clock())


moves = []          # sessions and auto-arm single moves: (src, dst_dir, reason, ticket)
kept_total = 0

doc_paths = [p for p in files if files[p].name.endswith(".md")]
sess_files = []
if sessions:
    sess_files = [e.path for e in os.scandir(sessions) if e.is_file(follow_symlinks=False) and e.name.endswith(".md") and not e.name.startswith("_")]
aa_files = [e.path for e in os.scandir(root) if e.is_file(follow_symlinks=False) and e.name.startswith("auto-arm-status-") and e.name.endswith(".md")]

plan_ctx = None
k1_ok = True
try:
    held_set = sweep_held()
    slugs.update(slug_map(sorted(doc_paths) + sorted(sess_files) + sorted(aa_files)))
except Unreadable as u:
    k1_ok = False
    say_unreadable(u.check)
    held_set = set()

if bucket_pass and not k1_ok:
    bucket_pass = False

if bucket_pass:
    try:
        plan_ctx = Ctx(False, held_set)
    except Unreadable as u:
        say_unreadable(u.check)
        bucket_pass = False

if bucket_pass:
    try:
        nonsession = sorted(files[p].name for p in files if not is_session(files[p].name) and "\n" not in files[p].name)
        if nonsession:
            if not himmel_dir or not os.path.isdir(himmel_dir):
                raise Unreadable("K8")
            with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".pat", delete=False) as pf:
                pf.write("\n".join(nonsession) + "\n")
            try:
                r = git(["-C", himmel_dir, "grep", "-h", "-o", "-F", "-f", pf.name, "HEAD", "--"])
            finally:
                os.unlink(pf.name)
            if r.returncode not in (0, 1):
                raise Unreadable("K8")
            k8_names = set(r.stdout.split("\n"))
    except Unreadable as u:
        k8_unreadable = True
        say_unreadable(u.check)
    try:
        route_names = load_routes(plan_ctx.now)
    except Unreadable as u:
        route_unreadable = True
        say_unreadable(u.check)
    if bad_manifests:
        say_unreadable("K4")
    try:
        for stem in sorted(chief_stems):
            if chief_live(stem, plan_ctx):
                if manifests.get(stem) is not None:
                    live_stems.add(stem)
                    k4_paths[stem] = manifest_paths(stem)
    except Unreadable as u:
        say_unreadable(u.check)
        bad_manifests.append("live")
    for g in groups:
        if g["kind"] == "chief" and group_pins(g, plan_ctx, None):
            keep_chief(g["stem"])
    live_docs = set()
    for g in groups:
        chief_live_now = g["kind"] == "chief" and (g["stem"] in live_stems or g["stem"] in kept_chiefs or g["stem"] in bad_manifests or g["stem"] in t3_stems)
        for m in g["members"]:
            if m.endswith(".md") and is_session(files[m].name):
                if chief_live_now or own_pins(m, plan_ctx, None) & {"K1", "K2", "K3", "K4", "K5"}:
                    live_docs.add(m)
    texts = []
    for m in sorted(live_docs):
        try:
            with open(m, encoding="utf-8", errors="replace") as fh:
                texts.append(fh.read())
        except OSError:
            k11_unreadable = True
            say_unreadable("K11")
    k11_text = "\n".join(texts)
    for tok in re.findall(r"[^\s\"'`<>()\[\]{},;|]+", k11_text):
        k11_tokens.add(tok)
        for variant in (tok, tok.split("#")[0].split("?")[0]):
            k11_tokens.add(variant.rstrip(".:*"))
            if "/" in variant:
                k11_tokens.add(variant.rsplit("/", 1)[1].rstrip(".:*"))


if bucket_pass:
    for g in groups:
        if g["kind"] == "chief":
            g["pins"] = group_pins(g, plan_ctx, None)
            if g["pins"]:
                keep_chief(g["stem"])
    group_base = {}
    for g in groups:
        if g["kind"] == "doc":
            group_base[g["key"]] = group_pins(g, plan_ctx, None)
    uncited_keys = set()
    if cited_dir:
        for g in groups:
            if g["kind"] == "doc":
                tk = ticket_done(g["key"])
                if not tk or tk[0] not in cited_keys:
                    uncited_keys.add(g["key"])
    joined_by = {}
    for g in groups:
        if g["kind"] != "doc":
            continue
        label = row_label.get(g["key"])
        if not label:
            continue
        sibs = label_docs.get(label, set())
        if not all(s in primaries and not group_base.get(s) and s not in uncited_keys for s in sibs):
            continue
        aux = [p for p in (os.path.join(launch_dir, "launch-%s.sh" % label), os.path.join(bucket, "launch-%s.sh" % label),
                           os.path.join(bucket, "%s-PR-BODY.md" % label), os.path.join(bucket, "%s-PR-TITLE.txt" % label)) if p in files]
        if any(p in joined_by or own_pins(p, plan_ctx, None) for p in aux):
            continue
        for p in aux:
            joined_by[p] = g
        g["members"] = sorted(g["members"] + aux)
    if joined_by:
        single_groups = [sg for sg in single_groups if sg["members"][0] not in joined_by]
    pinned_labels = set()
    for s in primaries:
        if group_base.get(s) or s in uncited_keys:
            pinned_labels |= doc_labels.get(s, set())
    for sg in single_groups:
        path = sg["members"][0]
        lab = label_of_aux(files[path].name)
        sg["extra"] = {"K4"} if lab and lab in pinned_labels and lab in label_docs else set()
    for g in groups:
        if g["kind"] == "doc":
            if g["key"] in tails and tails[g["key"]] in ("WRAPPED", "HALTED"):
                g["reason"] = tails[g["key"]].lower()
            else:
                tk = ticket_done(g["key"])
                g["reason"] = "ticket-done" if tk and tk[1] else "unfinished"
        if g["kind"] == "doc":
            g["pins"] = group_pins(g, plan_ctx, None)
    for sg in single_groups:
        sg["pins"] = group_pins(sg, plan_ctx, None) | sg.get("extra", set())
    all_groups = groups + single_groups
    for g in all_groups:
        g["uncited"] = g["kind"] == "doc" and g["key"] in uncited_keys
        g["will_move"] = not g["pins"] and not g["uncited"]
else:
    all_groups = []

planned_top_moves = sum(1 for g in all_groups if g.get("will_move") for m in g["members"] if os.path.dirname(m) == bucket)
missing = sum(1 for d in (archive_dir, launch_dir, brief_dir) if not os.path.isdir(d))
projected = top_count - planned_top_moves + missing


def print_group_lines(g):
    global kept_total
    pins = ",".join(sort_pins(g["pins"]))
    for m in g["members"]:
        print("KEEP %s %s" % (pins, m))
        kept_total += 1
        for p in g["pins"]:
            pin_counts[p] = pin_counts.get(p, 0) + 1


def print_dry_lines():
    global kept_total
    for g in all_groups:
        if g["uncited"]:
            print("SKIP uncited %s" % os.path.join(bucket, g["key"]))
            counts["uncited"] += 1
        elif g["pins"]:
            print_group_lines(g)
        else:
            dst = os.path.join(archive_dir, newest_month(g))
            for m in g["members"]:
                print("MOVE %s -> %s/" % (m, dst))
                moved_map[m] = os.path.join(dst, os.path.basename(m))
    for l in top_links:
        print("KEEP K7 %s" % l)
        kept_total += 1


LINK = re.compile(r"(\]\()([^)\s]+)(\))")


def rewrite(text, old_dir, new_dir, target_new):
    """Re-point relative links; target_new maps an abs target to where it ends up."""
    def sub(m):
        t = m.group(2)
        if t[0] in "#/[" or "://" in t or t.startswith("mailto:"):
            return m.group(0)
        path, sep, frag = t.partition("#")
        path, qsep, query = path.partition("?")
        if not path:
            return m.group(0)
        encoded = "%" in path
        tgt = os.path.normpath(os.path.join(old_dir, unquote(path)))
        if not (os.path.lexists(tgt) or target_new(tgt) != tgt):
            return m.group(0)
        new = os.path.relpath(target_new(tgt), new_dir)
        old_rel = os.path.relpath(tgt, old_dir)
        if new == old_rel:
            return m.group(0)
        if encoded:
            new = quote(new, safe="/")
        return m.group(1) + new + (qsep + query if qsep else "") + (sep + frag if sep else "") + m.group(3)
    return LINK.sub(sub, text)


def read(p):
    with open(p, encoding="utf-8", errors="surrogateescape", newline="") as fh:
        return fh.read()


def write(p, s):
    with open(p, "w", encoding="utf-8", errors="surrogateescape", newline="") as fh:
        fh.write(s)


done_map = {}
tgt_new = lambda t: done_map.get(t, t)
index_lock = None
r = git(["-C", bucket, "rev-parse", "--absolute-git-dir"])
if r.returncode == 0:
    index_lock = os.path.join(r.stdout.strip(), "index.lock")


def run_hook(g, point):
    if hook:
        subprocess.run([hook, g["key"], str(point)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def git_retry(args):
    r = git(args)
    waited = 0
    while r.returncode != 0 and "index.lock" in r.stderr and waited < busy_wait:
        time.sleep(1)
        waited += 1
        r = git(args)
    if r.returncode == 0:
        return "ok", ""
    if "index.lock" in r.stderr:
        return "busy", r.stderr.strip()
    return "fail", r.stderr.strip()


def rename_noreplace(src, dst):
    os.link(src, dst)
    try:
        os.unlink(src)
    except OSError:
        if os.path.exists(src) and os.path.samestat(os.lstat(src), os.lstat(dst)):
            os.unlink(dst)
        raise


def move_one(src, dst, tracked):
    if tracked:
        return git_retry(["-C", os.path.dirname(src), "mv", "--", os.path.basename(src), dst])
    try:
        rename_noreplace(src, dst)
        return "ok", ""
    except OSError as exc:
        return "fail", str(exc)


def put_back(src, dst, tracked):
    if tracked:
        return git_retry(["-C", os.path.dirname(src), "mv", "--", os.path.relpath(dst, os.path.dirname(src)), os.path.basename(src)])
    try:
        rename_noreplace(dst, src)
        return "ok", ""
    except OSError as exc:
        return "fail", str(exc)


def append_index(idx, rows):
    if os.path.islink(idx) or os.path.islink(os.path.dirname(idx)):
        print("FAIL index %s is a symlink" % idx, file=sys.stderr)
        return False
    new = not os.path.exists(idx)
    with open(idx, "a", encoding="utf-8") as fh:
        if new:
            fh.write("# Archive %s\n\n" % os.path.basename(os.path.dirname(idx)))
        fh.write("\n".join(rows) + "\n")
    st, err = git_retry(["-C", os.path.dirname(idx), "add", "--", idx])
    if st != "ok":
        print("FAIL git add %s: %s" % (idx, err), file=sys.stderr)
        return False
    return True


def recover_unindexed():
    global failed
    if not os.path.isdir(archive_dir):
        return
    for e in sorted(os.scandir(archive_dir), key=lambda e: e.name):
        if not (MONTH.match(e.name) and e.is_dir(follow_symlinks=False)):
            continue
        idx = os.path.join(e.path, "_index.md")
        have = set()
        if os.path.exists(idx):
            for l in read(idx).split("\n"):
                if l.startswith("- "):
                    have.add(l[2:].split(" | ", 1)[0])
        rows = []
        for f in sorted(os.scandir(e.path), key=lambda f: f.name):
            if f.is_file(follow_symlinks=False) and f.name != "_index.md" and f.name != ".librarian.lock" and f.name not in have:
                rows.append("- %s | - | %s | recovered | from unknown" % (f.name, date_of(f.stat(follow_symlinks=False).st_mtime)))
        if rows and not append_index(idx, rows):
            failed += 1


def ticket_of(name):
    m = re.match(r"([A-Z][A-Z0-9]*-[0-9]+)", name)
    return m.group(1) if m else "-"


def process_group(g):
    global failed
    if g["uncited"]:
        print("SKIP uncited %s" % os.path.join(bucket, g["key"]))
        counts["uncited"] += 1
        return
    if g["pins"]:
        print_group_lines(g)
        return
    run_hook(g, 0)
    holds = []
    try:
        ctx = Ctx(True)
        pins = group_pins(g, ctx, holds)
    except Unreadable as u:
        say_unreadable(u.check)
        pins = {u.check}
        ctx = None
    if any(not os.path.lexists(m) for m in g["members"]):
        print("SKIP gone %s" % g["key"])
        for fd in holds:
            os.close(fd)
        if g["kind"] == "chief":
            keep_chief(g["stem"])
        return
    if pins:
        g["pins"] = pins
        print_group_lines(g)
        for fd in holds:
            os.close(fd)
        if g["kind"] == "chief":
            keep_chief(g["stem"])
        return
    if index_lock and os.path.exists(index_lock):
        print("SKIP busy %s" % g["key"])
        counts["busy"] += 1
        for fd in holds:
            os.close(fd)
        if g["kind"] == "chief":
            keep_chief(g["stem"])
        return
    dst_dir = os.path.join(archive_dir, month_of(max(os.lstat(m).st_mtime for m in g["members"])))
    try:
        if os.path.islink(dst_dir):
            raise OSError("is a symlink")
        os.makedirs(dst_dir, exist_ok=True)
    except OSError as exc:
        print("FAIL mkdir %s: %s" % (dst_dir, exc), file=sys.stderr)
        failed += 1
        for fd in holds:
            os.close(fd)
        if g["kind"] == "chief":
            keep_chief(g["stem"])
        return
    for m in g["members"]:
        print("MOVE %s -> %s/" % (m, dst_dir))
    mtimes = {m: os.lstat(m).st_mtime for m in g["members"]}
    done = []       # (src, dst, dup)
    outcome = "ok"
    for idx, src in enumerate(g["members"], 1):
        run_hook(g, idx)
        base = os.path.basename(src)
        dst, dup, n = os.path.join(dst_dir, base), False, 1
        while os.path.lexists(dst):
            dst, dup = os.path.join(dst_dir, "%s.dup-%d" % (base, n)), True
            n += 1
        st, err = move_one(src, dst, files[src].tracked)
        if st == "ok":
            done.append((src, dst, dup))
            continue
        outcome = st
        if st == "fail":
            print("FAIL move %s: %s" % (src, err), file=sys.stderr)
            failed += 1
        break
    if outcome != "ok":
        put_ok = True
        for src, dst, dup in reversed(list(done)):
            st, err = put_back(src, dst, files[src].tracked)
            if st == "ok":
                done.remove((src, dst, dup))
            else:
                put_ok = False
                print("FAIL git mv back %s: %s" % (src, err), file=sys.stderr)
        if not put_ok:
            print("FAIL put-back %s" % g["key"])
            failed += 1
        if outcome == "busy":
            print("SKIP busy %s" % g["key"])
            counts["busy"] += 1
        if g["kind"] == "chief":
            keep_chief(g["stem"])
    run_hook(g, "post")
    rows = []
    for src, dst, dup in done:
        done_map[src] = dst
        reason = "duplicate" if dup else g["reason"]
        row = "- %s | %s | %s | %s | from %s" % (os.path.basename(dst), ticket_of(os.path.basename(src)), date_of(mtimes[src]), reason,
                                                  os.path.relpath(os.path.dirname(src), root))
        if not files[src].tracked:
            row += " | untracked"
        rows.append(row)
    if rows and not append_index(os.path.join(dst_dir, "_index.md"), rows):
        failed += 1
    for src, dst, dup in done:
        if dst.endswith(".md"):
            s = read(dst)
            n = rewrite(s, os.path.dirname(src), dst_dir, tgt_new)
            if n != s:
                write(dst, n)
    for fd in holds:
        os.close(fd)


def locked(p):
    s = slugs.get(p)
    return s is not None and os.path.isdir(lockdir(s))


def plan_flat(d, days_n, dst_root, reason, pat):
    if not d or not k1_ok:
        return
    tr = tracked_set(d)
    if tr is None:
        say_unreadable("git")
        return
    for e in sorted(os.scandir(d), key=lambda e: e.name):
        if not e.is_file(follow_symlinks=False) or not pat(e.name):
            continue
        if locked(e.path):
            print("SKIP locked %s" % e.path)
            counts["locked"] += 1
            continue
        if (clock() - os.stat(e.path).st_mtime) / 86400.0 <= int(days_n):
            counts["young"] += 1
            continue
        dst = os.path.join(dst_root, month_of(os.stat(e.path).st_mtime))
        if e.name not in tr:
            print("SKIP untracked %s" % e.path)
            counts["untracked"] += 1
        elif os.path.lexists(os.path.join(dst, e.name)):
            print("SKIP clash %s" % e.path)
            counts["clash"] += 1
        else:
            moves.append((e.path, dst, reason, "-"))


plan_flat(sessions, sdays, os.path.join(sessions, "_archive") if sessions else "", "session-aged",
          lambda n: n.endswith(".md") and not n.startswith("_"))
plan_flat(root, adays, os.path.join(root, "archive", "auto-arm-status"), "auto-arm-aged",
          lambda n: n.startswith("auto-arm-status-") and n.endswith(".md"))

if not apply:
    print_dry_lines()
for src, dst, reason, ticket in moves:
    moved_map[src] = os.path.join(dst, os.path.basename(src))
    print("MOVE %s -> %s/" % (src, dst + "/"))
print("top-level: now=%d projected=%d" % (top_count, projected))

n_moved = 0
if apply:
    if bucket_pass:
        recover_unindexed()
        for g in all_groups:
            process_group(g)
        for l in top_links:
            print("KEEP K7 %s" % l)
            kept_total += 1
        for src, dst in list(done_map.items()):
            if dst.endswith(".md") and os.path.exists(dst):
                s = read(dst)
                n = rewrite(s, os.path.dirname(dst), os.path.dirname(dst), tgt_new)
                if n != s:
                    write(dst, n)
    n_moved = len(done_map)
    flat_done, flat_rows = {}, {}
    for src, dst, reason, ticket in moves:
        if locked(src):
            print("SKIP locked %s" % src)
            counts["locked"] += 1
            continue
        try:
            os.makedirs(dst, exist_ok=True)
            err = ""
        except OSError as exc:
            err = "mkdir %s: %s" % (dst, exc)
        if not err:
            st, e2 = git_retry(["-C", os.path.dirname(src), "mv", "--", os.path.basename(src), os.path.join(dst, os.path.basename(src))])
            if st == "ok":
                flat_done[src] = moved_map[src]
                flat_rows.setdefault(os.path.join(dst, "_index.md"), []).append(
                    "- %s | %s | %s | %s | from %s" % (os.path.basename(src), ticket, date_of(os.stat(moved_map[src]).st_mtime), reason,
                                                       os.path.relpath(os.path.dirname(src), root)))
                continue
            err = "git mv %s: %s" % (src, e2)
        print("FAIL " + err, file=sys.stderr)
        failed += 1
    for idx, rows in flat_rows.items():
        if not append_index(idx, rows):
            failed += 1
    all_moved = dict(done_map)
    all_moved.update(flat_done)
    all_target = lambda t: all_moved.get(t, t)
    for src, dst in flat_done.items():
        if dst.endswith(".md"):
            s = read(dst)
            n = rewrite(s, os.path.dirname(src), os.path.dirname(dst), all_target)
            if n != s:
                write(dst, n)
    for src, dst in done_map.items():
        if dst.endswith(".md") and os.path.exists(dst):
            s = read(dst)
            n = rewrite(s, os.path.dirname(dst), os.path.dirname(dst), all_target)
            if n != s:
                write(dst, n)
    n_moved += len(flat_done)
    after = len(os.listdir(bucket))
    print("top-level: after=%d" % after)

mode = "apply" if apply else "dry-run"
verb = "moved" if apply else "would-move"
if not apply:
    n_moved = len(moved_map)
pin_text = " ".join("%s=%d" % (k, pin_counts[k]) for k in sort_pins(pin_counts))
print("librarian: %s %s=%d kept=%d%s skipped(busy=%d locked=%d young=%d untracked=%d clash=%d%s) failed=%d"
      % (mode, verb, n_moved, kept_total, " pins(%s)" % pin_text if pin_text else "", counts["busy"], counts["locked"], counts["young"],
         counts["untracked"], counts["clash"], " uncited=%d" % counts["uncited"] if cited_dir else "", failed))
sys.exit(1 if failed else 0)
PY

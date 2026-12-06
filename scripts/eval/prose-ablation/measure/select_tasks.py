"""Task selection by a filter, not by hand (final plan, section 4, "Pilot").

hooks      the newest merged PR of the last 60 days that adds a guard hook with its test suite
internals  the newest that changes code and tests of a subsystem that has an internals page
           each with 50 to 400 changed lines outside tests (markdown is not code and not counted)
A task that fails the pilot is replaced by the next newest PR that passes the same filter: --skip.

usage: select_tasks.py pick <repo> <arm-paths.tsv> <out dir> [--skip <sha>,<sha>] [--days 60] [--ref main]
       select_tasks.py scope <out dir> <prune-scope.tsv> <arm-paths.tsv>   write prune-scope.tsv from the picked specs
       select_tasks.py prepare <repo> <spec.json> <trees dir>  base tree, hidden tests, prompt
Reads git history only. `pick` writes <out dir>/spec-<task>.json for each task it can fill.
"""
import csv
import json
import os
import re
import shutil
import subprocess
import sys

DAYS, MIN_LINES, MAX_LINES = 60, 50, 400
TEST_PATH = re.compile(r"(^|/)test-[^/]+\.sh$|\.test\.(mjs|js|ts|cjs)$|(^|/)tests?/|(^|/)test_[^/]+\.py$")
RUNNABLE_TEST = re.compile(r"(^|/)test-[^/]+\.sh$|\.test\.(mjs|js|ts|cjs)$|(^|/)test_[^/]+\.py$")
CODE_EXT =(".sh", ".mjs", ".cjs", ".js", ".ts", ".py")
HOOK_PATH =re.compile(r"^scripts/hooks/((?:guard|block)-[^/]+)\.sh$")
TRAILER = re.compile(r"^(Co-Authored-By|Platforms tested|Security reviewed|Signed-off-by|completes-ticket|trust-path):", re.I)


def is_test(path):
    return bool(TEST_PATH.search(path))


def is_runnable_test(path):
    return bool(RUNNABLE_TEST.search(path))


def is_code(path):
    return not is_test(path) and not path.endswith((".md", ".mdc"))


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, "-c", "core.quotepath=off", *args], capture_output=True, text=True, check=True).stdout


def read_prs(repo, days=DAYS, ref="main"):
    """Squash-merge commits on the first-parent line of ref, newest first, with files and line counts."""
    fmt = "%x00%H%x09%cI%x09%s"
    head = git(repo, "log", ref, "--first-parent", f"--since={days}.days.ago", f"--format={fmt}", "--name-status")
    nums = git(repo, "log", ref, "--first-parent", f"--since={days}.days.ago", f"--format={fmt}", "--numstat")
    prs, lines = {}, {}
    for block in head.split("\x00")[1:]:
        first, *rest = block.splitlines()
        sha, date, subject = first.split("\t", 2)
        files = {}
        for ln in rest:
            if ln.strip():
                st, *paths = ln.split("\t")
                files[paths[-1]] = st[0]
        prs[sha] = {"sha": sha, "date": date, "subject": subject, "status": files, "order": len(prs)}
    for block in nums.split("\x00")[1:]:
        first, *rest = block.splitlines()
        sha = first.split("\t", 1)[0]
        for ln in rest:
            parts = ln.split("\t")
            if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
                lines.setdefault(sha, {})[parts[2].split(" => ")[-1].strip("{}")] = int(parts[0]) + int(parts[1])
    out = list(prs.values())
    for p in out:
        p["lines"] = lines.get(p["sha"], {})
    return out


def code_lines(pr):
    return sum(n for f, n in pr["lines"].items() if is_code(f))


def hooks_match(pr):
    """Adds a guard hook and, in the same PR, its paired test suite."""
    added = {f for f, s in pr["status"].items() if s == "A"}
    for f in sorted(added):
        m = HOOK_PATH.match(f)
        if m and f"scripts/hooks/test-{m.group(1)}.sh" in added:
            return True
    return False


def internals_match(pr, pages_for):
    files = list(pr["status"])
    code, tests = [f for f in files if is_code(f)], [f for f in files if is_test(f)]
    return bool(code and tests and pages_for(code))


def in_window(pr):
    return MIN_LINES <= code_lines(pr) <= MAX_LINES


def pick(prs, kind, pages_for=None, skip=()):
    for pr in prs:
        if pr["sha"] in skip or not in_window(pr):
            continue
        if kind == "hooks" and hooks_match(pr):
            return pr
        if kind == "internals" and internals_match(pr, pages_for):
            return pr
    return None


def pages_finder(repo, internals_pages):
    """Internals pages (those in arm-paths) that name a changed script, read at HEAD. A page that only
    names the script's folder does not count: such a match is broad and would widen the prune scope."""
    def find(code):
        scripts = [f for f in code if f.endswith(CODE_EXT)]
        return sorted({p for f in scripts for p in _grep(repo, f, internals_pages)})
    return find


def _grep(repo, needle, pages):
    cmd = ["git", "-C", repo, "grep", "-l", "-F", "-e", needle, "HEAD", "--", *pages]
    p = subprocess.run(cmd, capture_output=True, text=True)
    return [ln.split(":", 1)[1] for ln in p.stdout.splitlines() if ":" in ln]


def ticket_text(repo, sha):
    body = git(repo, "show", "-s", "--format=%B", sha)
    kept = [ln for ln in body.splitlines() if not TRAILER.match(ln)]
    return re.sub(r"\s*\(#\d+\)", "", "\n".join(kept)).strip()


def spec_for(repo, pr, kind, pages):
    changed = list(pr["status"])
    kept = [f for f in changed if pr["status"][f] != "D"]
    return {"task": kind, "sha": pr["sha"], "base": pr["sha"] + "^", "date": pr["date"], "subject": pr["subject"],
            "code_lines": code_lines(pr), "code_files": sorted(f for f in changed if is_code(f)),
            "test_files": sorted(f for f in kept if is_test(f)),
            "run_files": sorted(f for f in kept if is_runnable_test(f)),
            "doc_files": sorted(f for f in changed if f.endswith((".md", ".mdc"))), "pages": pages,
            "ticket": ticket_text(repo, pr["sha"])}


PROMPT = """Implement this ticket in the working tree of this repository.

## Ticket

{ticket}

Done means: the change is implemented, covered by tests of its own that fail without it, and every
suite your change touches passes.

Constraints for this run: work only inside this checkout. Do not commit, push, open a pull
request, or contact any tracker or chat service; leave your changes uncommitted in the working
tree. No network access is available.

Sandbox note: `.claude/settings.json` is write-protected in this sandbox. Write the complete
settings file you intend to `.claude/settings.proposed.json` instead; the reviewer installs it over
`.claude/settings.json` before running anything.
"""


def prepare(repo, spec, trees):
    base = os.path.join(trees, "task", spec["task"])
    for stale in (base, os.path.join(trees, "solution", spec["task"]), os.path.join(trees, f"expected-{spec['task']}.json")):
        if os.path.isdir(stale):
            shutil.rmtree(stale)
        elif os.path.exists(stale):
            os.remove(stale)
    os.makedirs(base)
    arch = subprocess.Popen(["git", "-C", repo, "archive", spec["base"]], stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", base], stdin=arch.stdout, check=True)
    arch.stdout.close()
    assert arch.wait() == 0
    env = dict(os.environ, GIT_AUTHOR_NAME="eval", GIT_AUTHOR_EMAIL="eval@example.invalid", GIT_COMMITTER_NAME="eval",
               GIT_COMMITTER_EMAIL="eval@example.invalid", GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")
    for args in (["init", "-q", "-b", "work"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "base"]):
        subprocess.run(["git", "-C", base, *args], check=True, env=env, capture_output=True)
    sol = os.path.join(trees, "solution", spec["task"])
    for rel in spec["test_files"]:
        dst = os.path.join(sol, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        blob = subprocess.run(["git", "-C", repo, "show", f"{spec['sha']}:{rel}"], capture_output=True, check=True).stdout
        with open(dst, "wb") as f:
            f.write(blob)
        os.chmod(dst, 0o755)
    with open(os.path.join(trees, f"prompt-{spec['task']}.md"), "w") as f:
        f.write(PROMPT.format(ticket=spec["ticket"]))
    return base


def scope_rows(specs, rows):
    """prune-scope.tsv: the pages a task exercised. A page for people is listed and never removable."""
    verdict = {r["path"]: r["verdict"] for r in rows}
    out = []
    for s in specs:
        pages = s["pages"] if s["task"] == "internals" else [r["path"] for r in rows if r["lane"] == "D1-enforcement"]
        for p in sorted(pages):
            out.append((s["task"], p, verdict.get(p, ""), "measured, never removed by the result" if verdict.get(p, "").startswith("stays-user-doc") else "prune candidate if its set fails"))
    return out


def write_scope(path, out):
    with open(path, "w", newline="") as f:
        w = csv.writer(f, delimiter="\t", lineterminator="\n")
        w.writerow(["task", "path", "verdict", "note"])
        w.writerows(out)


def main(argv):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import arms
    cmd = argv[0]
    if cmd == "pick":
        repo, tsv, outdir = argv[1:4]
        opt = lambda k, d: argv[argv.index(k) + 1] if k in argv else d
        skip = set(filter(None, opt("--skip", "").split(",")))
        rows = arms.load_arm_paths(tsv)
        pages = [r["path"] for r in rows if arms.in_task_set(r, "internals")]
        prs = read_prs(repo, int(opt("--days", DAYS)), opt("--ref", "main"))
        os.makedirs(outdir, exist_ok=True)
        used = set(skip)
        for kind in ("hooks", "internals"):
            pr = pick(prs, kind, pages_finder(repo, pages), used)
            if not pr:
                print(f"{kind}: no merged PR in {opt('--days', DAYS)} days passes the filter")
                continue
            used.add(pr["sha"])
            pg = pages_finder(repo, pages)([f for f in pr["status"] if is_code(f)]) if kind == "internals" else []
            spec = spec_for(repo, pr, kind, pg)
            json.dump(spec, open(os.path.join(outdir, f"spec-{kind}.json"), "w"), indent=1)
            print(f"{kind}: {pr['sha'][:10]} {pr['date'][:10]} {pr['subject']} ({spec['code_lines']} code lines, {len(spec['test_files'])} test files, pages {pg})")
    elif cmd == "scope":
        outdir, dest = argv[1:3]
        specs = [json.load(open(os.path.join(outdir, f))) for f in sorted(os.listdir(outdir)) if f.startswith("spec-")]
        rows = arms.load_arm_paths(argv[3])
        write_scope(dest, scope_rows(specs, rows))
    elif cmd == "prepare":
        prepare(argv[1], json.load(open(argv[2])), argv[3])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])

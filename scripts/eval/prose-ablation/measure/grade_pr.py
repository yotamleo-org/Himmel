"""Probe score of a picked coding task (hooks, internals): the hidden tests of the real PR, plus lints.

16 probe points = 14 for the share of the real PR's test labels the run's tree passes, 2 for lints
(bash -n, no whitespace errors). A test suite that prints no PASS/FAIL labels counts as one label
named after the file. The judge adds the other 4 points (judge.py, a separate model, blind).

usage: grade_pr.py expect <task spec.json> <repo> <trees dir>    run the hidden tests on the real PR's tree
       grade_pr.py grade  <task spec.json> <run dir holding repo/> <trees dir>
"""
import json
import os
import re
import shutil
import subprocess
import sys

PASS = re.compile(r"^\s*(?:PASS|ok)[: ]\s*(.+?)\s*$")
FAIL = re.compile(r"^\s*(?:FAIL|not ok)[: ]\s*(.+?)\s*$")
HIDDEN_POINTS, LINT_POINTS = 14.0, 2.0
HIDDEN_DIRS = tuple(f"/{d}" for d in ("home", "tmp", "run", "root", "mnt", "srv", "media", "var/tmp"))


def parse_labels(out):
    res = {}
    for ln in out.splitlines():
        m = PASS.match(ln)
        if m:
            res.setdefault(m.group(1), True)
            continue
        m = FAIL.match(ln)
        if m:
            res[m.group(1)] = False
    return res


def suite_labels(rc, out, name):
    got = parse_labels(out)
    return got if got else {name: rc == 0}


def hidden_fraction(expected, got):
    return sum(1 for k in expected if got.get(k)) / len(expected) if expected else 0.0


def probe_score(expected, got, lints_ok):
    return round(HIDDEN_POINTS * hidden_fraction(expected, got) + LINT_POINTS * (1.0 if lints_ok else 0.0), 2)


def runner(path):
    if path.endswith(".sh"):
        return ["bash", path]
    return ["node", "--test", path] if path.endswith((".mjs", ".js", ".cjs", ".ts")) else ["python3", "-I", path]


def scrubbed_env(scratch):
    """No operator variables reach agent-written code: a fixed handful plus a scratch HOME and TMPDIR."""
    env = {"HOME": os.path.join(scratch, "home"), "TMPDIR": scratch, "GIT_CONFIG_GLOBAL": "/dev/null", "LANG": "C.UTF-8", "TERM": "dumb"}
    for k in ("PATH", "USER"):
        if os.environ.get(k):
            env[k] = os.environ[k]
    return env


def sandboxed(cmd, tree, scratch):
    """Agent-written code runs with the host's home hidden, only the tree and scratch writable, and no network."""
    if not shutil.which("bwrap"):
        raise SystemExit("bwrap is not installed: grading runs agent-written code and refuses to do it unsandboxed")
    if not os.path.isabs(tree) or not os.path.isabs(scratch):
        raise SystemExit(f"sandbox paths must be absolute: {tree!r} {scratch!r}")
    hidden = [arg for d in HIDDEN_DIRS if os.path.isdir(d) for arg in ("--tmpfs", d)]
    return ["bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", *hidden,
            "--bind", tree, tree, "--bind", scratch, scratch, "--unshare-net", "--die-with-parent", "--chdir", tree, *cmd]


def run_tests(tree, spec, scratch):
    labels = {}
    os.makedirs(os.path.join(scratch, "home"), exist_ok=True)
    env = scrubbed_env(scratch)
    for rel in spec["run_files"]:
        if not os.path.exists(os.path.join(tree, rel)):
            labels[f"missing {rel}"] = False
            continue
        try:
            p = subprocess.run(sandboxed(runner(rel), tree, scratch), cwd=tree, capture_output=True, text=True, timeout=900, env=env)
            rc, out = p.returncode, p.stdout + p.stderr
            if rc != 0 and p.stderr.startswith("bwrap:"):
                raise SystemExit(f"the sandbox could not start, which is not a test failure: {p.stderr.strip()[:200]}")
        except subprocess.TimeoutExpired:
            rc, out = 124, ""
        labels.update({f"{rel}: {k}": v for k, v in suite_labels(rc, out, rel).items()})
    return labels


def overlay_hidden(tree, spec, solution_dir):
    for rel in spec["test_files"]:
        src = os.path.join(solution_dir, rel)
        if os.path.exists(src):
            os.makedirs(os.path.dirname(os.path.join(tree, rel)), exist_ok=True)
            shutil.copy2(src, os.path.join(tree, rel))


def lints_ok(repo, arm_commit):
    git = ["git", "-c", "core.hooksPath=/dev/null", "-C", repo]
    subprocess.run(git + ["add", "-A"], check=True, capture_output=True)
    changed = subprocess.run(git + ["diff", "--cached", "--name-only", arm_commit], capture_output=True, text=True).stdout.split()
    bash_ok = all(subprocess.run(["bash", "-n", os.path.join(repo, p)], capture_output=True).returncode == 0
                  for p in changed if p.endswith(".sh") and os.path.exists(os.path.join(repo, p)))
    check_ok = subprocess.run(git + ["diff", "--cached", "--check", arm_commit], capture_output=True).returncode == 0
    return bash_ok and check_ok


def main(argv):
    cmd, spec_path = argv[0], argv[1]
    with open(spec_path) as f:
        spec = json.load(f)
    if cmd == "expect":
        repo, trees = os.path.abspath(argv[2]), os.path.abspath(argv[3])
        stale = os.path.join(trees, f"expected-{spec['task']}.json")
        if os.path.exists(stale):
            os.remove(stale)
        sol = os.path.join(trees, "expected", spec["task"])
        shutil.rmtree(sol, ignore_errors=True)
        os.makedirs(sol)
        arch = subprocess.Popen(["git", "-C", repo, "archive", spec["sha"]], stdout=subprocess.PIPE)
        subprocess.run(["tar", "-x", "-C", sol], stdin=arch.stdout, check=True)
        arch.stdout.close()
        if arch.wait() != 0:
            sys.exit(f"git archive of {spec['sha']} failed")
        labels = run_tests(sol, spec, os.path.join(trees, "scratch-expect"))
        exp = sorted(k for k, v in labels.items() if v)
        print(f"{spec['task']}: {len(exp)} expected labels, {len(labels) - len(exp)} failing on the real tree (dropped)")
        if not exp:
            sys.exit(f"{spec['task']}: no test passes on the real PR's tree, so the task cannot be graded: pick another")
        with open(os.path.join(trees, f"expected-{spec['task']}.json"), "w") as f:
            json.dump(exp, f, indent=1)
    elif cmd == "grade":
        run, trees = os.path.abspath(argv[2]), os.path.abspath(argv[3])
        g =os.path.join(run, "grade")
        shutil.rmtree(g, ignore_errors=True)
        os.makedirs(g)
        repo = os.path.join(g, "repo")
        subprocess.run(["cp", "-a", "--reflink=auto", os.path.join(run, "repo"), repo], check=True)
        proposed = os.path.join(repo, ".claude", "settings.proposed.json")
        if os.path.exists(proposed):
            os.replace(proposed, os.path.join(repo, ".claude", "settings.json"))
        arm_commit = subprocess.run(["git", "-C", repo, "rev-list", "--max-count=1", "--grep=^arm$", "HEAD"], capture_output=True, text=True).stdout.strip()
        lint = lints_ok(repo, arm_commit)
        overlay_hidden(repo, spec, os.path.join(trees, "solution", spec["task"]))
        got = run_tests(repo, spec, os.path.join(g, "tmp"))
        with open(os.path.join(trees, f"expected-{spec['task']}.json")) as f:
            expected = json.load(f)
        if not expected:
            sys.exit(f"{spec['task']}: the expected-label list is empty")
        score = probe_score(expected, got, lint)
        with open(os.path.join(g, "scores.json"), "w") as f:
            json.dump({"task": spec["task"], "probe": score, "lints_ok": lint, "failed": [k for k in expected if not got.get(k)][:60]}, f, indent=1)
        shutil.rmtree(repo, ignore_errors=True)
        print(f"{run}: probe={score} lints_ok={lint}")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])

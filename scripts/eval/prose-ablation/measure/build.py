"""Build the ablation trees: base -> task -> arm. Each arm tree is a fresh git repo whose
'arm' commit differs from the task's 'base' commit only in agent-facing text.

usage: build.py <himmel checkout> <base sha> <solution sha> <out dir>
"""
import json
import os
import re
import shutil
import subprocess
import sys

REPO, BASE, SOL, OUT = sys.argv[1:5]
HERE = os.path.dirname(os.path.abspath(__file__))
GIT_ENV = dict(os.environ, GIT_AUTHOR_NAME="eval", GIT_AUTHOR_EMAIL="eval@example.invalid",
               GIT_COMMITTER_NAME="eval", GIT_COMMITTER_EMAIL="eval@example.invalid",
               GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")

GUARD = "guard-decision-number"
T2_DELETE = ["scripts/hooks/guard-decision-number.sh", "scripts/hooks/test-guard-decision-number.sh"]
T2_STRIP_LINES = [
    "scripts/hooks/wire-hook-bash.mjs", "scripts/hooks/run-hook-with-bash.js",
    "marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js",
    "scripts/hooks/run-hook-with-bash.test.mjs", "scripts/hooks/test-hook-jq-no-user-library.sh",
    "docs/internals/lane-parity.md",
]
T2_SETTINGS = ".claude/settings.json"
SOLUTION_FILES = {
    "t1": ["scripts/handover/chief-kit/owe.sh", "scripts/handover/chief-kit/test-owe.sh"],
    "t2": T2_DELETE + T2_STRIP_LINES + [T2_SETTINGS],
}
PROBE_FILES = {
    "t1": "scripts/handover/chief-kit/test-owe.sh",
    "t2": "scripts/hooks/test-guard-decision-number.sh",
}

GENERIC_PLUGINS = ["lean-skills", "humanizer", "i-have-adhd", "domain-modeling"]
C_KEEP_DOCS = set(json.load(open(os.path.join(HERE, "c-keep-docs.json"))))
INSTRUCTION_NAMES = {"CLAUDE.md", "AGENTS.md", "GEMINI.md"}


def run(args, cwd=None, **kw):
    return subprocess.run(args, cwd=cwd, check=True, env=GIT_ENV, **kw)


def md_files(root, sub):
    top = os.path.join(root, sub)
    for d, _, names in os.walk(top):
        for n in names:
            if n.endswith((".md", ".mdc")):
                yield os.path.relpath(os.path.join(d, n), root)


def strip_t2(tree):
    for rel in T2_DELETE:
        os.remove(os.path.join(tree, rel))
    for rel in T2_STRIP_LINES:
        p = os.path.join(tree, rel)
        lines = open(p).read().splitlines(keepends=True)
        kept = [ln for ln in lines if GUARD not in ln]
        assert len(kept) < len(lines), rel
        open(p, "w").write("".join(kept))
    p = os.path.join(tree, T2_SETTINGS)
    text = open(p).read()
    new = re.sub(r' \\"\$CLAUDE_PROJECT_DIR/scripts/hooks/guard-decision-number\.sh\\"', "", text)
    assert new != text and GUARD not in new
    json.loads(new)
    open(p, "w").write(new)


def arm_b_deletions(tree):
    out = list(md_files(tree, ".claude/skills"))
    for plug in GENERIC_PLUGINS:
        out += list(md_files(tree, f"marketplace/plugins/{plug}"))
    return out


def arm_c_deletions(tree):
    out = []
    for sub in [".claude", ".agents", ".codex", "docs"]:
        out += [p for p in md_files(tree, sub) if p not in C_KEEP_DOCS]
    for top in ["marketplace/plugins", "plugins"]:
        for plug in sorted(os.listdir(os.path.join(tree, top))):
            for kind in ["skills", "commands", "agents"]:
                sub = f"{top}/{plug}/{kind}"
                if os.path.isdir(os.path.join(tree, sub)):
                    out += list(md_files(tree, sub))
    for d, dirs, names in os.walk(tree):
        dirs[:] = [x for x in dirs if x not in (".git", "node_modules")]
        rel_d = os.path.relpath(d, tree)
        if rel_d.split(os.sep)[0] in ("templates", "docs", ".claude", ".agents", ".codex"):
            continue
        for n in names:
            if n in INSTRUCTION_NAMES and rel_d != ".":
                out.append(os.path.join(rel_d, n))
    out += [n for n in ("AGENTS.md", "GEMINI.md") if os.path.exists(os.path.join(tree, n))]
    return sorted(set(out))


def commit(tree, msg):
    run(["git", "add", "-A"], cwd=tree)
    run(["git", "commit", "-q", "--allow-empty", "-m", msg], cwd=tree)


def copy(src, dst):
    run(["cp", "-a", "--reflink=auto", src, dst])


os.makedirs(OUT, exist_ok=True)
base = os.path.join(OUT, "base")
if not os.path.isdir(base):
    os.makedirs(base)
    arch = subprocess.Popen(["git", "-C", REPO, "archive", BASE], stdout=subprocess.PIPE)
    run(["tar", "-x", "-C", base], stdin=arch.stdout)
    assert arch.wait() == 0

sol = os.path.join(OUT, "solution")
os.makedirs(sol, exist_ok=True)
for task, files in SOLUTION_FILES.items():
    for rel in files:
        dst = os.path.join(sol, task, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        blob = subprocess.run(["git", "-C", REPO, "show", f"{SOL}:{rel}"], capture_output=True, check=True).stdout
        open(dst, "wb").write(blob)
        mode = subprocess.run(["git", "-C", REPO, "ls-tree", SOL, rel], capture_output=True, text=True).stdout.split()[0]
        os.chmod(dst, 0o755 if mode == "100755" else 0o644)

manifest = {}
for task in ("t1", "t2"):
    ttree = os.path.join(OUT, "task", task)
    if os.path.isdir(ttree):
        shutil.rmtree(ttree)
    os.makedirs(os.path.dirname(ttree), exist_ok=True)
    copy(base, ttree)
    if task == "t2":
        strip_t2(ttree)
    else:
        assert "superseded-by" not in open(os.path.join(ttree, SOLUTION_FILES["t1"][0])).read()
    run(["git", "init", "-q", "-b", "work"], cwd=ttree)
    commit(ttree, "base")
    for arm in ("A", "B", "C"):
        atree = os.path.join(OUT, "arm", task, arm)
        if os.path.isdir(atree):
            shutil.rmtree(atree)
        os.makedirs(os.path.dirname(atree), exist_ok=True)
        copy(ttree, atree)
        deleted = {"A": [], "B": arm_b_deletions(atree), "C": arm_c_deletions(atree)}[arm]
        nbytes = 0
        for rel in deleted:
            nbytes += os.path.getsize(os.path.join(atree, rel))
            os.remove(os.path.join(atree, rel))
        if arm == "C":
            shutil.copy(os.path.join(HERE, "minimal-CLAUDE.md"), os.path.join(atree, "CLAUDE.md"))
        commit(atree, "arm")
        changed = subprocess.run(["git", "diff", "--name-only", "HEAD~1", "HEAD"], cwd=atree, capture_output=True, text=True).stdout.split("\n")
        non_text = [p for p in changed if p and not p.endswith((".md", ".mdc"))]
        assert not non_text, non_text
        manifest[f"{task}/{arm}"] = {"deleted_files": len(deleted), "deleted_bytes": nbytes, "deleted": deleted}
        print(f"{task}/{arm}: deleted {len(deleted)} files, {nbytes} bytes; arm commit touches only markdown")

json.dump(manifest, open(os.path.join(OUT, "arm-manifest.json"), "w"), indent=1)

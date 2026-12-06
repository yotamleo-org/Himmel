"""Arms of the hooks-on measurement (final plan, section 4), built from final/arm-paths.tsv.

A  everything on main, full root file, the plugins main enables
R  everything on main, minimal root file                       (root check, two tasks)
B  minimal root file + the lane files of this task's text set, only the plugin under test
C  minimal root file + no lane file, no plugin                 (the floor)

A lane file is one of the rows of arm-paths.tsv. B and C remove a lane file whatever its verdict.
Everything outside the lanes stays in every arm. A library: scripts import it, nothing runs it.
"""
import csv
import os
import shutil
import subprocess

ARMS = ("A", "B", "C", "R")
TASKS = ("hooks", "internals", "pr-check", "chief", "clip-triage")
ROOT_INSTRUCTION_FILES = ("CLAUDE.md", "AGENTS.md", "GEMINI.md")
TASK_PLUGINS = {"hooks": [], "internals": [], "pr-check": ["himmel-ops"], "chief": ["handover"],
                "clip-triage": ["obsidian-triage"]}
HERE = os.path.dirname(os.path.abspath(__file__))
MINIMAL_ROOT = os.path.join(HERE, "minimal-CLAUDE.md")


def load_arm_paths(tsv):
    with open(tsv, newline="") as f:
        return [r for r in csv.DictReader(f, delimiter="\t") if r.get("path")]


def is_root_file(path):
    return path in ROOT_INSTRUCTION_FILES


def in_task_set(row, task):
    return f"B of the {task} task" in row["arms"]


def removed_files(rows, arm, task):
    """Lane files an arm removes. The root instruction files are swapped, not removed here."""
    if arm not in ARMS:
        raise ValueError(f"unknown arm {arm!r}")
    if arm in ("A", "R"):
        return []
    if task not in TASKS:
        raise ValueError(f"unknown task {task!r}")
    out = []
    for r in rows:
        if is_root_file(r["path"]):
            continue
        if arm == "B" and in_task_set(r, task):
            continue
        out.append(r["path"])
    return sorted(out)


def root_mode(arm):
    return "full" if arm == "A" else "minimal"


def enabled_plugin_names(settings):
    """Plugins the project settings enable, `name@marketplace` reduced to `name`."""
    return sorted(k.split("@")[0] for k, v in (settings.get("enabledPlugins") or {}).items() if v)


def plugins_for(arm, task, enabled):
    if arm in ("A", "R"):
        return sorted(enabled)
    if arm == "B":
        return sorted(p for p in TASK_PLUGINS[task] if p in enabled)
    return []


GIT_ENV = dict(os.environ, GIT_AUTHOR_NAME="eval", GIT_AUTHOR_EMAIL="eval@example.invalid", GIT_COMMITTER_NAME="eval",
               GIT_COMMITTER_EMAIL="eval@example.invalid", GIT_AUTHOR_DATE="2026-01-01T00:00:00Z",
               GIT_COMMITTER_DATE="2026-01-01T00:00:00Z", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")


def commit_arm(tree):
    """A one-commit repo named `arm`: the base history is not copied, so a removed file cannot be read back from it."""
    for args in (["init", "-q", "-b", "work"], ["add", "-A"], ["-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "arm"]):
        subprocess.run(["git", "-C", tree, *args], check=True, env=GIT_ENV, capture_output=True)


def build_arm_tree(src, dst, arm, task, rows):
    """Copy a task tree and make it the arm. Returns the manifest the leak audit reads."""
    if os.path.exists(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    removed, missing, nbytes = [], [], 0
    for rel in removed_files(rows, arm, task):
        p = os.path.join(dst, rel)
        if os.path.isfile(p):
            nbytes += os.path.getsize(p)
            os.remove(p)
            removed.append(rel)
        else:
            missing.append(rel)
    if arm != "A":
        for name in ROOT_INSTRUCTION_FILES:
            p = os.path.join(dst, name)
            if name == "CLAUDE.md":
                shutil.copyfile(MINIMAL_ROOT, p)
            elif os.path.isfile(p):
                nbytes += os.path.getsize(p)
                os.remove(p)
                removed.append(name)
    return {"arm": arm, "task": task, "removed": sorted(removed), "removed_bytes": nbytes,
            "missing_from_tree": sorted(missing), "root": root_mode(arm)}

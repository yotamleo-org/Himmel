#!/usr/bin/env bash
# git-env-ok: pre-commit exports GIT_INDEX_FILE, and the staged index is what this reads
# Only materialize the inputs to affected checks. An unstaged regeneration
# must never make a stale index pass, including after a rename or deletion.
exec python3 -I - <<'PY'
import fnmatch
import io
import json
import os
from pathlib import Path
import posixpath
import re
import subprocess
import sys
import tempfile

def git(*args):
    return subprocess.check_output(["git", *args])

def paths(*args):
    return set(os.fsdecode(git(*args, "-z")).split("\0")) - {""}

changed = paths("diff", "--cached", "--name-only", "--no-renames")
if not changed:
    sys.exit(0)
tracked = paths("ls-files")
deleted = changed - tracked

def staged(path):
    return git("show", ":" + path).decode() if path in tracked else ""

checks = []
inputs = set()
def check(command, sources, args=("--check",), existence=()):
    tool = command[1]
    sources = set(sources) | {tool}
    patterns = {s for s in sources if "*" in s}
    if not (changed & sources or deleted.intersection(existence)
            or any(fnmatch.fnmatchcase(p, pat) for p in changed for pat in patterns)):
        return
    inputs.update(sources | set(existence))
    for pat in patterns:
        inputs.update(fnmatch.filter(tracked, pat))
    checks.append((command, args))

tooling = "scripts/docs/gen-tooling-catalog.sh"
page = "docs/tooling-catalog.md"
headers = re.search(r"^SCRIPTS = \[(.*?)^\]", staged(tooling), re.M | re.S)
scripts = re.findall(r'"(scripts/[^"]+)"', headers[1]) if headers else []
# The catalog also verifies handwritten directory links. Include a tracked
# descendant for each named directory, so those checks see the index layout.
named = {p.rstrip("./") for p in re.findall(r"scripts/[\w./-]+", staged(page))}
directories = named - tracked
for directory in directories:
    prefix = directory + "/"
    child = next((p for p in tracked if p.startswith(prefix)), None)
    if child:
        named.add(child)
    else:
        # Removing the last child also removes the directory from Git.
        named.update(p for p in deleted if p.startswith(prefix))
check(["bash", tooling], [
    page, "marketplace/*", ".claude/settings.json", "scripts/lanes/plugin-profiles.json",
    "scripts/plugin-upstreams.json", "scripts/handover/chief-kit/platform-dropped.re", *scripts,
], existence=named)

profiles = "scripts/docs/gen-profiles-catalog.sh"
if profiles in tracked or profiles in deleted or "docs/profiles-catalog.md" in tracked:
    check(["bash", profiles], [
        "docs/profiles-catalog.md", "docs/setup/profiles/*.install-profile.json",
        "scripts/lanes/plugin-profiles.json", "scripts/lanes/plugin-profiles.mjs",
        "scripts/lib/is-main.mjs", "scripts/lanes/routing-table.json",
        "scripts/t3/antigravity-profiles.json", "scripts/codex/codex-profiles.json", ".claude/agents/*.md",
        "marketplace/plugins/*/agents/*.md",
    ])

team = "scripts/docs/gen-team-page.sh"
check(["bash", team], re.findall(r'"((?:docs|scripts|\.claude)/[^"]+)"', staged(team)))

cadence = "scripts/docs/gen-cadence-table.sh"
if cadence in tracked or cadence in deleted or "docs/cadences.md" in tracked:
    cad_scripts = []
    try:
        cad_data = json.loads(staged("scripts/himmelctl/lib/cadence-registry.json") or "{}")
        cad_rows = cad_data.get("cadences") if isinstance(cad_data, dict) else None
        if isinstance(cad_rows, list):
            cad_scripts = [posixpath.normpath(r["script"]) for r in cad_rows if isinstance(r, dict) and isinstance(r.get("script"), str)]
    except (ValueError, TypeError, AttributeError):
        cad_scripts = []
    check(["bash", cadence], ["docs/cadences.md", "scripts/himmelctl/lib/cadence-registry.json"], existence=cad_scripts)

# commands-catalog-drift already checks staged command edits. Its files filter
# cannot see deletions or changes to the generator itself.
commands = "scripts/lib/gen-commands-catalog.mjs"
if ({commands, "docs/commands-catalog.md", "scripts/lib/is-main.mjs"} & changed
        or fnmatch.filter(deleted, ".claude/commands/*.md")):
    check(["node", commands], [".claude/commands/*.md", "docs/commands-catalog.md",
                               "scripts/lib/is-main.mjs"], ["check"])

graph = "docs/guide/dev-graph/graph.json"
checker = "scripts/docs/check-dev-graph.sh"
if graph in tracked or graph in deleted:
    try:
        data = json.loads(staged(graph))
        refs = [s["file"] for row in data["nodes"] + data["edges"] for s in row.get("sources", [])]
        refs.extend(data["coverage"])
    except (ValueError, KeyError, TypeError, AttributeError):
        sys.exit(f"Repair {graph} and run bash {checker}")
    check(["bash", checker], [graph, "scripts/docs/test-dev-graph.sh", "scripts/lib/prim.sh", *refs], [])

records = "scripts/docs/licence-records.md"
passages = staged(records).partition("<!-- credits-passages:start -->")[2].partition("<!-- credits-passages:end -->")[0]
check(["node", "scripts/docs/generate-credits.mjs"], [
    records, "docs/credits.md", "marketplace/.claude-plugin/marketplace.json",
    "scripts/guardrails/himmel-adapters.json", ".claude/skills/*/SKILL.md",
], existence=[line.split("|")[-2].strip() for line in passages.splitlines() if line.startswith("|")])
check(["node", "site/src/trail/render.mjs"], [
    "site/src/trail/*", "site/src/styles/tokens.css", "scripts/install/manifest.json",
    "docs/assets/flows.svg", "docs/adoption-trail*.html",
])

charts = "scripts/docs/render-readme-charts.py"
assets = ["docs/assets/" + name + ".svg" for name in
          ("safety-layers", "modular-tracks", "measured-metrics", "what-runs-where")]
check(["python3", charts], assets, ["--out-dir", "generated"])
if not checks:
    sys.exit(0)

with tempfile.TemporaryDirectory(prefix="staged-docs-") as work:
    entries = []
    for entry in git("ls-files", "-s", "-z").split(b"\0")[:-1]:
        meta, name = entry.split(b"\t", 1)
        mode, blob, _ = meta.split()
        if os.fsdecode(name) in inputs:
            entries.append((mode, blob, os.fsdecode(name)))
    blobs = io.BytesIO(subprocess.run(["git", "cat-file", "--batch"], stdout=subprocess.PIPE, check=True,
                                      input=b"".join(blob + b"\n" for _, blob, _ in entries)).stdout)
    for mode, _, name in entries:
        target = Path(work) / name
        target.parent.mkdir(parents=True, exist_ok=True)
        data = blobs.read(int(blobs.readline().split()[2]))
        blobs.read(1)
        if mode == b"120000":
            target.symlink_to(os.fsdecode(data))
        else:
            target.write_bytes(data)
            target.chmod(0o755 if mode == b"100755" else 0o644)
    for command, args in checks:
        ok = subprocess.run(command + list(args), cwd=work).returncode == 0
        if ok and command[1] == charts:
            ok = all(p in tracked and (Path(work) / p).read_bytes() ==
                     (Path(work) / "generated" / Path(p).name).read_bytes() for p in assets)
        if not ok:
            if command[1] == checker:
                sys.exit(f"Repair {graph} and run bash {checker}")
            if command[1] == commands:
                command.append("write")
            sys.exit("Regenerate and stage the result: " + " ".join(command))
PY

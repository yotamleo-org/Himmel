#!/usr/bin/env bash
# Promise: the page "First steps" has its five phases, its commands and messages are the program's own, and its links land.
# selector: tree-scan
# Usage: bash scripts/docs/test-first-steps-page.sh [<page>]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PAGE="${1:-$ROOT/docs/getting-started.md}"

python3 -I - "$ROOT" "$PAGE" <<'PY'
import pathlib
import re
import subprocess
import sys

root, page = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
text = page.read_text(encoding="utf-8")
failed = 0


def check(name, wrong):
    global failed
    print(("FAIL " if wrong else "ok   ") + name)
    for w in wrong:
        print("       " + w)
    failed += bool(wrong)


def read(path):
    return (root / path).read_text(encoding="utf-8")


def blocks(md, lang):
    return re.findall(r"^```" + lang + r"\n(.*?)^```$", md, re.M | re.S)


def anchors(md):
    prose = re.sub(r"^```.*?^```$", "", md, flags=re.M | re.S)
    found = set(re.findall(r'<a id="([^"]+)"', prose))
    for head in re.findall(r"^#+ (.+)$", prose, re.M):
        head = re.sub(r"\[([^]]*)\]\([^)]*\)", r"\1", head).strip().lower()
        slug = re.sub(r"[^\w\- ]", "", head).replace(" ", "-")
        n = 0
        while slug + (f"-{n}" if n else "") in found:
            n += 1
        found.add(slug + (f"-{n}" if n else ""))
    return found


phases = ["1. Paste", "2. Choose", "3. See it hold", "4. First change, and a cross-family code review", "5. Go on"]
heads = [h for h in re.findall(r"^## (.+)$", text, re.M) if re.match(r"\d", h)]
check("the page is called First steps and has the five phases in order",
      [] if text.startswith("# First steps\n") and heads == phases else [f"got {heads}"])

install = read("docs/setup/install.md")
known = {line for b in blocks(install, "bash") for line in b.splitlines()}
mine = [line for b in blocks(text, "bash") for line in b.splitlines()]
shared = [c for c in mine if "himmel/scripts/" in c or "yotamleo-org/Himmel" in c or "install-himmel" in c or "install himmel" in c]
check("every install command stands on the install page too",
      [c for c in shared if c not in known] if shared else ["no install command found"])
check("the prompt is linked, not copied",
      (["no link to the prompt"] if "setup/install.md#paste-one-prompt" not in text else [])
      + (["the prompt itself is on the page"] if "Rules for the whole job" in text else []))

copied = set(re.findall(r"^  (scripts/\S+)$", read("scripts/adopt.sh"), re.M))
named = set(re.findall(r"(?<![\w/.~-])scripts/[\w/.-]+\.sh", text))
check("every script the page names is copied into a project",
      sorted(named - copied) if named and copied else ["no script found"])

messages = {
    "block-edit-on-main: refusing to edit": "scripts/hooks/block-edit-on-main.sh",
    "Committing directly on 'main' is not allowed.": "scripts/hooks/check-worktree-isolation.sh",
    "Open codex in this folder once, type /hooks and approve them; until then Codex runs without them.": "scripts/adopt.sh",
}
check("every quoted message is one the program gives",
      [f"{m} ({f})" for m, f in messages.items() if f"`{m}`" not in text or m not in read(f)])

say = blocks(text, "text")
placed = re.search(r"^PROJECT_SKILL_FILES=\((.+)\)$", read("scripts/adopt.sh"), re.M).group(1).split()
asked = [s for b in say for s in re.findall(r"\.agents/skills/(\S+\.md)", b)]
check("the sentences for the code review work with every agent",
      [f"a command of one agent: {b.strip()}" for b in say if re.search(r"(?<!\S)[/$][a-z]", b)]
      + [f"not placed by the install: {s}" for s in asked if s not in placed]
      + [f"not asked for: {s}" for s in ("chief/roles/reader.md", "chief/roles/judge.md") if s not in asked])

types = re.search(r"BRANCH_RE='\^\(([a-z|]+)\)", read("scripts/_new-worktree.sh")).group(1).split("|")
check("the page lists the branch types the program takes", [t for t in types if f"`{t}/`" not in text])

dead = []
for target in re.findall(r"\]\((?!https?:)([^)\s]+)\)", text):
    path, _, frag = target.partition("#")
    dest = (root / "docs" / path).resolve() if path else page
    if not dest.exists() or (frag and frag not in anchors(dest.read_text(encoding="utf-8"))):
        dead.append(target)
check("every link on the page lands", dead)

own = anchors(text)
files = subprocess.run(["git", "-C", str(root), "grep", "-lF", "getting-started", "--", "*.md", "*.html", "*.txt"],
                       capture_output=True, text=True, check=True).stdout.split("\n")
lost = []
for f in filter(None, files):
    lost += [f"{f}: #{a}" for a in re.findall(r"getting-started(?:\.md|/)#([\w-]+)", read(f)) if a not in own]
check("every anchor other pages link to is on the page", lost)
sys.exit(1 if failed else 0)
PY

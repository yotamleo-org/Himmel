#!/usr/bin/env bash
# evidence: the audited Claude instruction files and skills carry no all-caps emphasis words outside code (bar two spans that suites pin), the handover skill triggers only on tracked work, every .agents skill description parses as a YAML scalar, and the stale --admin merge, guard-marker, Haiku-leaf and Opus-default text is gone.
# verify: fix
# mutate: scripts/agents-md/skills-manifest.json::{ "name": "handover", "source":
# not-shown: how Opus 5.6, Sonnet 5.6, Fable 5.2 or Haiku 5.5 behave on the reworded text; that needs a live model run (https://platform.claude.com/docs)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
python3 -I - <<'PY'
import glob, os, re, sys

fails = []


def at(path):
    folder, name = os.path.split(path)
    return f"{name} in {folder or 'the root'}"


# 1. No emphasis caps outside code spans, fences, quotes and frontmatter.
# Left out: the vendored lean-skills bodies and the luna template _CLAUDE.md.
roots = ["docs/internals/claude-md-detail.md"]
roots += [os.path.join(d, "CLAUDE.md") for d in ("", "marketplace/plugins", "marketplace/plugins/claude-hud",
           "scripts/bitbucket", "scripts/handover", "scripts/hooks", "scripts/jira", "templates/luna-second-brain")]
roots += sorted(glob.glob(".claude/commands/*.md"))
for skills in (".agents/skills/*", ".claude/skills/*", "plugins/*/skills/*", "marketplace/plugins/*/skills/*"):
    roots += sorted(p for p in glob.glob(os.path.join(skills, "SKILL.md")) if "/lean-skills/" not in p)
emph = re.compile(r"(?<![A-Za-z0-9_\-/.$`'])(NOT|NEVER|MUST|BEFORE|EVERY|ONCE|BOTH|SAME)(?![A-Za-z0-9_\-/`'(])")
# Suites keep these spans byte for byte: test-steering-cull.sh (row r4-billing) and test-pr-check-pair.sh.
pinned = {"CLAUDE.md": "draws the SAME 5-hour /",
          os.path.join(".agents/skills/pr-check", "SKILL.md"): "relative literal for EVERY scripts/cr call"}
protect = re.compile(r"`[^`]*`|\"[^\"\n]*\"|\]\([^)]*\)|<!--.*?-->")
for path in roots:
    if not os.path.isfile(path):
        fails.append(f"{at(path)}: audited file is missing")
        continue
    lines = open(path, encoding="utf-8").read().split("\n")
    fence = False
    body_from = 0
    if lines and lines[0].strip() == "---":
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                body_from = i + 1
                break
    for n, line in enumerate(lines[body_from:], body_from + 1):
        if re.match(r"\s*(```|~~~)", line):
            fence = not fence
            continue
        if fence:
            continue
        bare = protect.sub("", line.replace(pinned[path], "", 1) if path in pinned else line)
        m = emph.search(bare)
        if m:
            fails.append(f"{at(path)}, line {n}: emphasis caps {m.group(1)!r}")

# 2. Every .agents skill has a description, and an unquoted one holds no ': '.
for path in sorted(glob.glob(os.path.join(".agents/skills/*", "SKILL.md"))):
    head = open(path, encoding="utf-8").read().split("\n")[:8]
    desc = [l for l in head if l.startswith("description:")]
    if not desc:
        fails.append(f"{at(path)}: no description line")
        continue
    value = desc[0][len("description:"):].strip()
    if not value.startswith(("'", '"')) and ": " in value:
        fails.append(f"{at(path)}: unquoted description holds ': ' (invalid YAML)")

# 3. The handover skill's generated description scopes it to tracked work.
import json
rows = [r for r in json.load(open("scripts/agents-md/skills-manifest.json", encoding="utf-8")).get("rows", [])
        if isinstance(r, dict) and r.get("name") == "handover"]
want = rows[0].get("description", "") if rows else ""
if "tracked work" not in want:
    fails.append("scripts/agents-md/skills-manifest.json: no handover row scoped to tracked work")
elif f'description: "{want}"' not in open(os.path.join(".agents/skills/handover", "SKILL.md"), encoding="utf-8").read():
    fails.append("the generated handover skill: description differs from its manifest row")

# 4. The stale lines the audit removed stay removed.
stale = {
    ".claude/commands/check-ci.md": ["--squash --admin --match-head-commit"],
    "docs/internals/claude-md-detail.md": ["`TIER: <reason>`", "Haiku is a leaf and never spawns"],
    ".claude/commands/handover-arm-resume.md": ["an ordinary arm defaults to **opus**"],
    ".claude/commands/lanes.md": ["Opus/Fable still need the Tier line"],
    ".claude/commands/claude-md-audit.md": ["Per the Opus 5 guidance,"],
}
for path, needles in stale.items():
    text = open(path, encoding="utf-8").read()
    for s in needles:
        if s in text:
            fails.append(f"{at(path)}: still says {s!r}")

for f in fails[:40]:
    print(f)
if fails:
    print(f"EVIDENCE-CLAIM fails: {len(fails)} finding(s)")
    sys.exit(1)
print("EVIDENCE-CLAIM holds")
PY

#!/usr/bin/env bash
# evidence: the humanizer and luna-ingest SKILL.md files are each under 20,000 characters and 500 lines, pass skill-lint with no allowlist row, link their moved reference files, and humanizer ships under a bumped plugin version.
# verify: fix
# mutate: marketplace/plugins/humanizer/.claude-plugin/plugin.json::"version": "0.1.6"
# not-shown: whether a live model reads the moved reference files when it runs either skill; that needs a live session (https://docs.claude.com/en/docs/agents-and-tools/agent-skills/best-practices)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
python3 -I - <<'PY'
import json, os, sys

fails = []
plugins = "marketplace/plugins"
skills = {
    "humanizer": (plugins + "/humanizer", "skills/humanizer", "references", 3),
    "luna-ingest": (plugins + "/obsidian-triage", "", "references/luna-ingest", 1),
}
allow = [l.split("\t")[0] for l in open("scripts/lint/skill-size-allowlist.txt", encoding="utf-8") if not l.startswith("#")]
for name, (plugin, ref_base, ref_dir, least) in skills.items():
    path = os.path.join(plugin, "skills", name, "SKILL.md")
    folder = os.path.join(plugin, ref_base, ref_dir)
    found = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
    refs = [f for f in found if f.endswith(".md")]
    text = open(path, encoding="utf-8").read()
    chars, lines = len(text), text.count("\n")
    print(f"{name}: {chars} characters, {lines} lines")
    if chars >= 20000 or lines >= 500:
        fails.append(f"{name}: SKILL.md is over the limit")
    if path in allow:
        fails.append(f"{name}: still on the size allowlist")
    linked = [r for r in refs if f"{ref_dir}/{r}" in text]
    if name == "luna-ingest":
        linked = [r for r in linked if r.startswith("note-")]
    print(f"{name}: moved reference files linked: {'yes' if len(linked) >= least else 'no'}")
    if len(linked) < least:
        fails.append(f"{name}: a moved reference file is missing or not linked")

manifest = json.load(open("marketplace/plugins/humanizer/.claude-plugin/plugin.json", encoding="utf-8"))
version = manifest.get("version", "")
print(f"humanizer plugin version: {version or 'none'}")
if tuple(int(p) for p in version.split(".") if p.isdigit()) < (0, 1, 6):
    fails.append("humanizer: plugin version is not bumped")

for f in fails:
    print(f)
if fails:
    sys.exit(1)
PY
rc=$?

git rev-parse --show-toplevel >/dev/null 2>&1 || git init -q . || exit 2
p=marketplace/plugins
if bash scripts/lint/skill-lint.sh "$p"/humanizer/skills/*/SKILL.md \
    "$p"/obsidian-*/skills/luna-*/SKILL.md >/dev/null 2>&1; then
    echo "skill-lint: clean"
else
    echo "skill-lint: findings"
    rc=1
fi

if [ "$rc" -ne 0 ]; then
    echo "EVIDENCE-CLAIM fails: a skill split check did not pass"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"

#!/usr/bin/env bash
# verify: fix
# evidence: the pstack README section on setup-statechart.sh --check names every item that --check reports (java, jar, env, pele) and plugin.json matches docs/tooling-catalog.md.
# mutate: marketplace/plugins/pstack/.claude-plugin/plugin.json::"version": "0.2.3"
# not-shown: real Java, TLC jar and Pele installations (a stub java binary stands in so setup-statechart.sh --check emits its java line), and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
p="marketplace/plugins/pstack"
sut="scripts/machine-setup/setup-statechart.sh"
readme="$p/README.md"
manifest="$p/.claude-plugin/plugin.json"
catalog="docs/tooling-catalog.md"
[ -f "$sut" ] || fail "setup-statechart.sh is absent."
[ -f "$readme" ] || fail "pstack README is absent."
[ -f "$manifest" ] || fail "pstack plugin.json is absent."
[ -f "$catalog" ] || fail "docs/tooling-catalog.md is absent."
command -v python3 >/dev/null 2>&1 || fail "python3 is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-pstack.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/data" "$w/bin" || fail "cannot build scratch folders."

printf '#!/bin/sh\nprintf '"'"'openjdk version "21.0.12" 2026-08-18\\n'"'"' >&2\n' > "$w/bin/java"
chmod +x "$w/bin/java"

check_out="$(JAVA="$w/bin/java" HOME="$w/home" XDG_DATA_HOME="$w/data" bash "$sut" --check 2>&1)"
names="$(printf '%s\n' "$check_out" | sed -n 's/^\([a-z][a-z]*\):.*/\1/p' | grep -vx 'statechart')"
[ -n "$names" ] || fail "setup-statechart.sh --check reported no check items."
[ "$(printf '%s\n' "$names" | sort | tr '\n' ' ')" = "env jar java pele " ] || fail "setup-statechart.sh --check does not report exactly java, jar, env and pele."

names_csv="$(printf '%s\n' "$names" | paste -sd, - | sed 's/,/, /g')"
echo "1. setup-statechart.sh --check reported items: $names_csv."

python3 -I - "$readme" "$manifest" "$catalog" "$names" <<'PY'
import json
import re
import sys
from pathlib import Path

readme_text = Path(sys.argv[1]).read_text(encoding="utf-8")
manifest_data = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
catalog_text = Path(sys.argv[3]).read_text(encoding="utf-8")
items = [line.strip() for line in sys.argv[4].splitlines() if line.strip()]

paras = re.split(r"\r?\n\r?\n", readme_text)
check_para = next((p for p in paras if "`--check`" in p), "")
if not check_para:
    print("2. README has no paragraph naming --check.")
    print("EVIDENCE-CLAIM fails: pstack README has no --check section.")
    sys.exit(1)

statuses = []
missing = []
for name in items:
    if f"`{name}`" in check_para:
        statuses.append(f"{name} is named")
    else:
        statuses.append(f"{name} is missing")
        missing.append(name)
print("2. README --check section coverage: " + ", ".join(statuses) + ".")

plugin_ver = manifest_data.get("version") if isinstance(manifest_data.get("version"), str) else ""
cat_ver = ""
for line in catalog_text.splitlines():
    if line.startswith("| `pstack` |"):
        m = re.search(r"version `([^`]+)`", line)
        if m:
            cat_ver = m.group(1)
        break
print(f"3. Plugin manifest version is {plugin_ver or 'none'} and tooling catalog version is {cat_ver or 'none'}.")

if missing:
    print("EVIDENCE-CLAIM fails: pstack README --check section does not name " + ", ".join(missing) + ".")
    sys.exit(1)
if not plugin_ver or not cat_ver or plugin_ver != cat_ver:
    print(f"EVIDENCE-CLAIM fails: pstack plugin.json version ({plugin_ver or 'none'}) does not match docs/tooling-catalog.md ({cat_ver or 'none'}).")
    sys.exit(1)
print("EVIDENCE-CLAIM holds")
PY

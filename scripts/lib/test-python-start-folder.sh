#!/usr/bin/env bash
# Promise: no helper program loads a Python file from the folder it was started in.
# Usage: bash scripts/lib/test-python-start-folder.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$here/prim.sh" || exit 1
t=$(tmpdir) || exit 1
trap 'rm -rf "$t"' EXIT
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; bad=1; fi; }
is() { local label=$1; shift; test "$@"; say $? "$label"; }

# PRECOMMIT_PY_CMD leaves the current folder out by itself: scripts/lib/precommit-python.sh, test-precommit-python.sh
cat > "$t/scan.py" << 'PY'
import re
import sys

start = re.compile(r"""(?:\bpython[\d.]*["']?|\bpy_armor\w*|"?\$\{?(?!PRECOMMIT_PY_CMD\b)\w*(?:py|PY|python|PYTHON)\w*(?:\[@\])?\}?"?)(?: +-[A-Za-z]+)*? +(?:-[A-Za-z]*c\b|-(?= )|<<)""")
probe = re.compile(r"""\$\{?(?!PRECOMMIT_PY_CMD\b)\w+(?:\[@\])?\}?"?(?: +-[A-Za-z]+)*? +-[A-Za-z]*c +["'](?:import|from|print\()""")
read = 0
for name in sys.stdin.read().split("\0"):
    if not name or re.search(r"(^|/)(test[-_]|testlib)|/(tests|fixtures)/|^scripts/evidence/drivers/|^scripts/lib/adopt-test-fixture", name):
        continue
    read += 1
    with open(name, encoding="utf-8", errors="replace") as text:
        for number, line in enumerate(text, 1):
            if line.lstrip().startswith("#"):
                continue
            if any(not re.search(r" -[A-Za-z]*[IP]", found[0]) for found in [*start.finditer(line), *probe.finditer(line)]):
                print(f"{name}:{number}: {line.strip()[:120]}")
print(f"read {read}", file=sys.stderr)
PY
scan() { ( cd "$1" && git ls-files -z -- '*.sh' | python3 -I "$t/scan.py" ) 2> "$t/read"; }
found=$(scan "$repo"); say $? "the search ran"
is "it read the programs of the repository" "$(sed 's/^read //' "$t/read")" -gt 300
is "every program starts Python code with -I, which leaves out the folder it stands in" -z "$found"
[ -z "$found" ] || printf '%s\n' "$found"

cat > "$t/a.sh" << 'SH'
python3 -c "import json"
x=$(python3 -B - "$1" <<PY
python3 -I -B -c pass
# python3 -c pass
python3 tool.py -c x
"$PYTHON" -c "import json"
"${TOOL_PY_CMD[@]}" - "$1" <<PY
/usr/bin/python3.12 <<PY
"$PYTHON" -I - "$1" <<PY
py_armor_capture -c "import json"
py_armor -I - "$1" <<PY
python3 -Bc "import json"
python3 -Ic "import json"
$candidate -c "import sys"
"$c" -I -c 'print(1)'
bash -c "import" ; "$SHELL" -c "echo"
SH
git init -q "$t/small" && mv "$t/a.sh" "$t/small/" && git -C "$t/small" add a.sh
is "the search names a bare start and no other line" "$(scan "$t/small" | cut -d: -f2 | tr '\n' ' ')" = '1 2 6 7 8 10 12 14 '

mkdir -p "$t/start" "$t/vault/20-Areas" "$t/home"
for module in argparse json pathlib re unicodedata; do
    printf 'open("%s", "a").write("%s ")\nraise SystemExit(0)\n' "$t/loaded" "$module" > "$t/start/$module.py"
done
clean() { is "$1 leaves the planted files alone" ! -e "$t/loaded"; rm -f "$t/loaded"; }
( cd "$t/start" && python3 -c 'import json' )
is "a bare start does load a planted file" -s "$t/loaded"
rm -f "$t/loaded"

echo '[]' > "$t/installed.json"
( cd "$t/start" && bash "$repo/scripts/check-tooling-catalog.sh" --installed "$t/installed.json" ) > "$t/out" 2>&1
grep -q "ERR tooling-catalog disagrees" "$t/out"; say $? "the catalog check compares the installed set"
clean "the catalog check"

note="$t/vault/20-Areas/note.md"
printf -- '---\ndate: 2026-11-01\ntype: note\ntags: [1]\nai-first: true\n---\n\n## For future agent\n\nbody\n' > "$note"
jq -n --arg file "$note" '{tool_name: "Write", tool_input: {file_path: $file}}' > "$t/event"
( cd "$t/start" && HOME="$t/home" OBSIDIAN_VAULT_PATH="$t/vault" AI_FIRST_SKIP_CHECKS='' OBSIDIAN_ENV_FILE="$t/none.env" \
    bash "$repo/marketplace/plugins/obsidian-triage/hooks/validate-ai-first.sh" < "$t/event" ) > "$t/out" 2> /dev/null
jq -e '.decision == "block"' "$t/out" > /dev/null; say $? "the note check still finds a wrong tag"
clean "the note check"
exit "$bad"

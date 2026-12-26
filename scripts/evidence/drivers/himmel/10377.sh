#!/usr/bin/env bash
# verify: fix
# evidence: the chief-route.ts reply command in docs/handover/chief-sections/owed.md skips empty and whitespace-only draft files, sends a non-empty draft once, and himmel-ops plugin.json matches docs/tooling-catalog.md.
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version": "0.4.299"
# not-shown: live Telegram delivery and real chief-route.ts execution (a stand-in bun on PATH records calls), and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
repo="$(pwd)"
page="docs/handover/chief-sections/owed.md"
p="marketplace/plugins/himmel-ops"
manifest="$p/.claude-plugin/plugin.json"
catalog="docs/tooling-catalog.md"
[ -f "$page" ] || fail "owed.md is absent."
[ -f "$manifest" ] || fail "himmel-ops plugin.json is absent."
[ -f "$catalog" ] || fail "docs/tooling-catalog.md is absent."
command -v python3 >/dev/null 2>&1 || fail "python3 is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-owed.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || fail "cannot build scratch folder."

cat > "$w/bin/bun" <<EOF
#!/usr/bin/env bash
printf 'call\n' >> "$w/bun.calls"
exit 0
EOF
chmod +x "$w/bin/bun"

: > "$w/empty.txt"
printf '   \t\n\n  \n' > "$w/blank.txt"
printf 'Ready for operator review.\n' > "$w/text.txt"
: > "$w/chief.md"

raw_cmd="$(python3 -I - "$page" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
matches = re.findall(r"`([^`\n]*chief-route\.ts reply[^`\n]*)`", text)
if len(matches) != 1:
    sys.exit(1)
print(matches[0])
PY
)" || fail "docs/handover/chief-sections/owed.md has no unique chief-route.ts reply command line."
echo "1. Extracted the chief-route.ts reply command from docs/handover/chief-sections/owed.md."

case_calls=""
run_case() {
  local draft="$1" filled=""
  filled="$(python3 -I - "$raw_cmd" "$repo" "$w/chief.md" "$draft" <<'PY'
import re
import sys

cmd, repo_path, doc_path, draft_path = sys.argv[1:5]
repls = [
    ("<repo>", repo_path),
    ("<chief>", "ev-chief"),
    ("<id>", "OW-1"),
    ("<absolute chief doc>", doc_path),
    ("<text file>", draft_path),
]
for old, new in repls:
    cmd = cmd.replace(old, new)
if re.search(r"<[^<>]+>", cmd):
    sys.exit(1)
print(cmd)
PY
)" || fail "unresolved placeholder remained in extracted command."
  : > "$w/bun.calls"
  PATH="$w/bin:$PATH" bash -c "$filled" >/dev/null 2>&1
  case_calls="$(wc -l < "$w/bun.calls" | tr -d ' ')"
}

run_case "$w/empty.txt"
c_empty="$case_calls"
echo "2. Empty file triggered $c_empty bun calls."
run_case "$w/blank.txt"
c_blank="$case_calls"
echo "3. Whitespace-only file triggered $c_blank bun calls."
run_case "$w/text.txt"
c_text="$case_calls"
echo "4. Sentence file triggered $c_text bun calls."

ver_pair="$(python3 -I - "$manifest" "$catalog" <<'PY'
import json
import re
import sys
from pathlib import Path

m = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
plugin_ver = m.get("version") if isinstance(m.get("version"), str) else ""
cat_ver = ""
for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines():
    if line.startswith("| `himmel-ops` |"):
        hit = re.search(r"version `([^`]+)`", line)
        if hit:
            cat_ver = hit.group(1)
        break
print(f"{plugin_ver}|{cat_ver}")
PY
)" || fail "cannot read plugin version or tooling catalog."
IFS='|' read -r plugin_ver cat_ver <<< "$ver_pair"
echo "5. Plugin manifest version is ${plugin_ver:-none} and tooling catalog version is ${cat_ver:-none}."

if [ "$c_empty" != 0 ] || [ "$c_blank" != 0 ] || [ "$c_text" != 1 ]; then
  fail "expected 0, 0, 1 bun calls for empty, whitespace, and text files, got $c_empty, $c_blank, $c_text."
fi
if [ -z "$plugin_ver" ] || [ -z "$cat_ver" ] || [ "$plugin_ver" != "$cat_ver" ]; then
  fail "himmel-ops plugin.json version (${plugin_ver:-none}) does not match docs/tooling-catalog.md (${cat_ver:-none})."
fi
echo "EVIDENCE-CLAIM holds"

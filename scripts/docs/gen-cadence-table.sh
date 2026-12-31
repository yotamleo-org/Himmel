#!/usr/bin/env bash
# selector: tree-scan
# Platform guard (posix-bash): POSIX bash 3.2+, python3.
# Usage: bash scripts/docs/gen-cadence-table.sh [--check] [--root <dir>] [--help]
set -uo pipefail

usage() {
    cat <<'EOF'
gen-cadence-table.sh — rebuild the generated cadence table in docs/cadences.md from cadence-registry.json.

Usage:
  bash scripts/docs/gen-cadence-table.sh [--check] [--root <dir>] [--help]

Exit: 0 clean or wrote, 1 stale or invalid input, 2 usage or missing dependency.
EOF
}

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode='write'
while [ $# -gt 0 ]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --check) mode=check; shift ;;
        --root) [ $# -ge 2 ] || { echo "gen-cadence-table: --root needs a directory" >&2; exit 2; }; root="$2"; shift 2 ;;
        *) echo "gen-cadence-table: unknown argument '$1'" >&2; exit 2 ;;
    esac
done
[ -d "$root" ] || { echo "gen-cadence-table: no such directory: $root" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "gen-cadence-table: python3 required" >&2; exit 2; }

python3 -I - "$root" "$mode" <<'PY'
import json
import os
import posixpath
import sys
import tempfile

root, mode = sys.argv[1], sys.argv[2]
PAGE = "docs/cadences.md"
REGISTRY = "scripts/himmelctl/lib/cadence-registry.json"
GEN = "scripts/docs/gen-cadence-table.sh"
BEGIN = "<!-- BEGIN GENERATED cadence-table -->"
END = "<!-- END GENERATED cadence-table -->"

problems = []

def cell(text):
    return text.replace("\r\n", " ").replace("\r", " ").replace("\n", " ").replace("|", "\\|").strip()

def capitalize_first(text):
    s = text.strip()
    if s and s[0].islower():
        return s[0].upper() + s[1:]
    return s

def offered_when(row):
    req = row.get("requires")
    needs_git = bool(row.get("needs_git", False))
    if req == "vault":
        base = "a vault exists"
    elif req == "none":
        base = "installed from a git checkout" if needs_git else "always"
        needs_git = False
    elif isinstance(req, str) and req.startswith("env:") and len(req) > 4:
        base = f"`{req[4:]}` is set"
    else:
        problems.append(f"{REGISTRY}: row '{row.get('id', '?')}' has unknown requires '{req}'")
        return ""
    if needs_git:
        return f"{base}, from a git checkout"
    return base

reg_path = os.path.join(root, REGISTRY)
try:
    with open(reg_path, encoding="utf-8") as fh:
        reg = json.load(fh)
except (OSError, ValueError) as exc:
    print(f"gen-cadence-table: cannot read {REGISTRY}: {exc}", file=sys.stderr)
    sys.exit(1)

rows = reg.get("cadences")
if not isinstance(rows, list) or not rows:
    print(f"gen-cadence-table: {REGISTRY} needs a non-empty cadences list", file=sys.stderr)
    sys.exit(1)

seen = set()
lines = [
    f"_Generated from `{REGISTRY}` by `{GEN}`. Edit the registry and run `bash {GEN}`._",
    "",
    "| Id | Label | Script | Offered when | What it does |",
    "|---|---|---|---|---|",
]

for idx, row in enumerate(rows):
    if not isinstance(row, dict):
        problems.append(f"{REGISTRY}: row {idx} is not an object")
        continue
    cid = row.get("id")
    label = row.get("label")
    script = row.get("script")
    desc = row.get("description")
    doc_note = row.get("doc_note")
    recommended = row.get("recommended", False)
    vm_proof = row.get("vm_proof", False)
    if not isinstance(cid, str) or not cid.strip():
        problems.append(f"{REGISTRY}: row {idx} lacks a non-empty string id")
        continue
    if cid in seen:
        problems.append(f"{REGISTRY}: duplicate cadence id '{cid}'")
        continue
    seen.add(cid)
    if not isinstance(label, str) or not label.strip():
        problems.append(f"{REGISTRY}: row '{cid}' lacks a non-empty string label")
        continue
    if not isinstance(script, str) or not script.strip():
        problems.append(f"{REGISTRY}: row '{cid}' lacks a non-empty string script")
        continue
    if not isinstance(desc, str) or not desc.strip():
        problems.append(f"{REGISTRY}: row '{cid}' lacks a non-empty string description")
        continue
    if doc_note is not None and not isinstance(doc_note, str):
        problems.append(f"{REGISTRY}: row '{cid}' doc_note must be a string")
        continue
    if not isinstance(recommended, bool):
        problems.append(f"{REGISTRY}: row '{cid}' recommended must be a boolean")
        continue
    if not isinstance(vm_proof, bool):
        problems.append(f"{REGISTRY}: row '{cid}' vm_proof must be a boolean")
        continue
    norm_script = posixpath.normpath(script)
    if norm_script.startswith("/") or norm_script == ".." or norm_script.startswith("../") or not os.path.isfile(os.path.join(root, norm_script)):
        problems.append(f"{REGISTRY}: row '{cid}' names missing script '{script}'")
    when = offered_when(row)
    summary = capitalize_first(desc)
    if recommended:
        summary = summary.rstrip(".") + ". Marked recommended in the registry"
    if vm_proof:
        summary = summary.rstrip(".") + ". Marked VM-proof gated in the registry"
    if doc_note and doc_note.strip():
        summary = summary.rstrip(".") + ". " + doc_note.strip()
    lines.append(f"| `{cell(cid)}` | {cell(label)} | `{cell(norm_script)}` | {cell(when)} | {cell(summary)} |")

target = os.path.join(root, PAGE)
if os.path.islink(target):
    print(f"gen-cadence-table: {PAGE} is a symlink; refusing to use it", file=sys.stderr)
    sys.exit(1)
try:
    with open(target, encoding="utf-8", newline="") as fh:
        committed = fh.read()
except OSError:
    print(f"gen-cadence-table: missing {PAGE}", file=sys.stderr)
    sys.exit(1)

raw_lines = []
pos = 0
n = len(committed)
cr = committed.find("\r")
lf = committed.find("\n")
while pos < n:
    if cr == -1 and lf == -1:
        raw_lines.append(committed[pos:])
        break
    if cr != -1 and (lf == -1 or cr < lf):
        if cr + 1 == lf:
            end = lf + 1
            cr = committed.find("\r", end)
            lf = committed.find("\n", end)
        else:
            end = cr + 1
            cr = committed.find("\r", end)
    else:
        end = lf + 1
        lf = committed.find("\n", end)
    raw_lines.append(committed[pos:end])
    pos = end
stripped = [l.rstrip("\r\n") for l in raw_lines]
begin_idxs = [i for i, l in enumerate(stripped) if l == BEGIN]
end_idxs = [i for i, l in enumerate(stripped) if l == END]
if len(begin_idxs) != 1 or len(end_idxs) != 1 or committed.count(BEGIN) != 1 or committed.count(END) != 1 or begin_idxs[0] >= end_idxs[0]:
    problems.append(f"{PAGE} needs exactly one standalone '{BEGIN}' line followed by '{END}'")
else:
    inner_lines = stripped[begin_idxs[0] + 1:end_idxs[0]]
    if any("<!-- BEGIN GENERATED" in l or "<!-- END GENERATED" in l for l in inner_lines):
        problems.append(f"{PAGE}: another generated block is nested inside '{BEGIN}'")

if problems:
    for p in problems:
        print(f"gen-cadence-table: {p}", file=sys.stderr)
    sys.exit(1)

begin_nl = raw_lines[begin_idxs[0]][len(BEGIN):] or "\n"
gen_lines = [l + begin_nl for l in lines]
rebuilt = raw_lines[:begin_idxs[0] + 1] + gen_lines + raw_lines[end_idxs[0]:]
page = "".join(rebuilt)

if mode == "check":
    if committed != page:
        print(f"gen-cadence-table: {PAGE} is stale; run bash {GEN}", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)

fd, tmp = tempfile.mkstemp(prefix=".cadence-table.", dir=os.path.dirname(target))
try:
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
        fh.write(page)
    os.chmod(tmp, os.stat(target).st_mode & 0o7777)
    os.replace(tmp, target)
except BaseException:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
print(f"gen-cadence-table: wrote {PAGE}")
PY

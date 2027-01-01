#!/usr/bin/env bash
# Promise: the generated cadence table in docs/cadences.md fails checks on hand edits or registry drift and regenerates cleanly.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-cadence-table.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-cadence-table.sh"
# shellcheck source=../lib/fixture-tempdir.sh
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

fixture() {
    local d="$TMP/$1"
    mkdir -p "$d/docs" "$d/scripts/himmelctl/lib" "$d/scripts/demo" || return 1
    cat > "$d/scripts/demo/job.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat > "$d/scripts/himmelctl/lib/cadence-registry.json" <<'JSON'
{
  "cadences": [
    {
      "id": "demo",
      "label": "demo job",
      "script": "scripts/demo/job.sh",
      "description": "daily demo check",
      "doc_note": "Extra note",
      "requires": "none",
      "recommended": false
    }
  ]
}
JSON
    cat > "$d/docs/cadences.md" <<'MD'
# Cadences reference

Hand-written intro above.

## Registry cadences

<!-- BEGIN GENERATED cadence-table -->
stale
<!-- END GENERATED cadence-table -->

Hand-written text below.
MD
    echo "$d"
}

err=$(bash "$GEN" --check --root "$ROOT" 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then
    ok "1 live repo docs/cadences.md matches cadence-registry.json"
else
    bad "1 live repo check" "rc=$rc: $err"
fi

f=$(fixture regen)
out=$(bash "$GEN" --root "$f" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && bash "$GEN" --check --root "$f" >/dev/null 2>&1 \
    && grep -qF "Hand-written intro above." "$f/docs/cadences.md" \
    && grep -qF "Hand-written text below." "$f/docs/cadences.md" \
    && grep -qF '| `demo` | demo job | `scripts/demo/job.sh` | always | Daily demo check. Extra note |' "$f/docs/cadences.md"; then
    ok "2 regeneration renders table and keeps surrounding prose"
else
    bad "2 regeneration" "rc=$rc out=$out"
fi

python3 -I - "$f/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().replace("Daily demo check", "Hand edited")
open(p, "w", encoding="utf-8").write(s)
PY
err=$(bash "$GEN" --check --root "$f" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "3 hand edit inside generated block fails --check"
else
    bad "3 hand edit" "rc=$rc: $err"
fi

bash "$GEN" --root "$f" >/dev/null 2>&1
python3 -I - "$f/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"][0]["description"] = "hourly demo check"
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
err=$(bash "$GEN" --check --root "$f" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "4 registry edit without regenerating fails --check"
else
    bad "4 registry edit" "rc=$rc: $err"
fi

f_nomark=$(fixture nomark)
cat > "$f_nomark/docs/cadences.md" <<'MD'
# Cadences reference

No markers here.
MD
err=$(bash "$GEN" --check --root "$f_nomark" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"BEGIN GENERATED cadence-table"* ]]; then
    ok "5 missing markers fail --check"
else
    bad "5 missing markers" "rc=$rc: $err"
fi

f_dup=$(fixture dup)
bash "$GEN" --root "$f_dup" >/dev/null 2>&1
python3 -I - "$f_dup/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"].append(dict(data["cadences"][0]))
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
err=$(bash "$GEN" --check --root "$f_dup" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"duplicate cadence id"* ]]; then
    ok "6 duplicate cadence id fails --check"
else
    bad "6 duplicate id" "rc=$rc: $err"
fi

f_omit=$(fixture omit)
bash "$GEN" --root "$f_omit" >/dev/null 2>&1
python3 -I - "$f_omit/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
lines = [l for l in open(p, encoding="utf-8") if "| `demo` |" not in l]
open(p, "w", encoding="utf-8").write("".join(lines))
PY
err=$(bash "$GEN" --check --root "$f_omit" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "7 omitting a registry row from a marked table fails --check"
else
    bad "7 omitted row" "rc=$rc: $err"
fi

f_sym=$(fixture sym)
bash "$GEN" --root "$f_sym" >/dev/null 2>&1
cp "$f_sym/docs/cadences.md" "$f_sym/outside.md"
rm "$f_sym/docs/cadences.md"
ln -s "$f_sym/outside.md" "$f_sym/docs/cadences.md"
err=$(bash "$GEN" --check --root "$f_sym" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"symlink"* ]]; then
    ok "8 symlinked docs/cadences.md fails --check"
else
    bad "8 symlink check" "rc=$rc: $err"
fi

f_crlf=$(fixture crlf)
python3 -I - "$f_crlf/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8", newline="").read().replace("\r\n", "\n").replace("\n", "\r\n")
open(p, "w", encoding="utf-8", newline="").write(s)
PY
bash "$GEN" --root "$f_crlf" >/dev/null 2>&1
rc=$?
has_crlf=$(python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); print("yes" if b"\r\n" in d and b"\n" not in d.replace(b"\r\n",b"") else "no")' "$f_crlf/docs/cadences.md")
if [ "$rc" -eq 0 ] && [ "$has_crlf" = yes ] && bash "$GEN" --check --root "$f_crlf" >/dev/null 2>&1; then
    ok "9 CRLF page preserves CRLF outside and inside markers"
else
    bad "9 CRLF preserve" "rc=$rc has_crlf=$has_crlf"
fi

f_rec=$(fixture rec)
bash "$GEN" --root "$f_rec" >/dev/null 2>&1
python3 -I - "$f_rec/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"][0]["recommended"] = True
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
err=$(bash "$GEN" --check --root "$f_rec" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "10 flipping recommended in registry fails --check"
else
    bad "10 recommended drift" "rc=$rc: $err"
fi
bash "$GEN" --root "$f_rec" >/dev/null 2>&1
if grep -qF "Marked recommended in the registry." "$f_rec/docs/cadences.md" && bash "$GEN" --check --root "$f_rec" >/dev/null 2>&1; then
    ok "11 recommended text is generated from registry recommended field"
else
    bad "11 recommended render" "missing generated recommended phrase"
fi

python3 -I - "$f_rec/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"][0]["label"] = "renamed demo job"
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
err=$(bash "$GEN" --check --root "$f_rec" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "12 changing label in registry fails --check"
else
    bad "12 label drift" "rc=$rc: $err"
fi

bash "$GEN" --root "$f_rec" >/dev/null 2>&1
python3 -I - "$f_rec/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"][0]["vm_proof"] = True
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
err=$(bash "$GEN" --check --root "$f_rec" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"is stale"* ]]; then
    ok "13 flipping vm_proof in registry fails --check"
else
    bad "13 vm_proof drift" "rc=$rc: $err"
fi
bash "$GEN" --root "$f_rec" >/dev/null 2>&1
if grep -qF "Marked VM-proof gated in the registry." "$f_rec/docs/cadences.md" && bash "$GEN" --check --root "$f_rec" >/dev/null 2>&1; then
    ok "14 vm_proof text is generated from registry vm_proof field"
else
    bad "14 vm_proof render" "missing generated vm_proof phrase"
fi

f_inline=$(fixture inline)
cat > "$f_inline/docs/cadences.md" <<'MD'
# Cadences reference

<!-- BEGIN GENERATED cadence-table -->
Hand-written paragraph <!-- END GENERATED cadence-table -->
MD
err=$(bash "$GEN" --check --root "$f_inline" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"standalone"* ]]; then
    ok "15 marker embedded in prose fails instead of truncating text"
else
    bad "15 inline marker" "rc=$rc: $err"
fi

f_dotdot=$(fixture dotdot)
python3 -I - "$f_dotdot/scripts/himmelctl/lib/cadence-registry.json" <<'PY'
import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["cadences"][0]["script"] = "scripts/missing-dir/../demo/job.sh"
data["cadences"][0]["doc_note"] = "Line one\r\nLine two"
json.dump(data, open(p, "w", encoding="utf-8"), indent=2)
PY
bash "$GEN" --root "$f_dotdot" >/dev/null 2>&1
rc=$?
has_cr=$(python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); print("yes" if b"\r" in d else "no")' "$f_dotdot/docs/cadences.md")
if [ "$rc" -eq 0 ] && [ "$has_cr" = no ] && grep -qF "Line one Line two" "$f_dotdot/docs/cadences.md" \
    && grep -qF '| `scripts/demo/job.sh` |' "$f_dotdot/docs/cadences.md" \
    && ! grep -qF "missing-dir" "$f_dotdot/docs/cadences.md" \
    && bash "$GEN" --check --root "$f_dotdot" >/dev/null 2>&1; then
    ok "16 normalized script path is published and CRLF note strips CR"
else
    bad "16 normpath and CRLF cell" "rc=$rc has_cr=$has_cr"
fi

f_mixed=$(fixture mixed)
python3 -I - "$f_mixed/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8", newline="").read().replace("Hand-written intro above.\n", "Hand-written intro above.\r\n", 1)
open(p, "w", encoding="utf-8", newline="").write(s)
PY
bash "$GEN" --root "$f_mixed" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && bash "$GEN" --check --root "$f_mixed" >/dev/null 2>&1 \
    && python3 -I -c 'import sys; d=open(sys.argv[1],"rb").read(); sys.exit(0 if b"Hand-written intro above.\r\n" in d and b"<!-- BEGIN GENERATED cadence-table -->\n" in d else 1)' "$f_mixed/docs/cadences.md"; then
    ok "17 mixed LF/CRLF page regenerates and preserves outer line endings"
else
    bad "17 mixed eol" "rc=$rc"
fi

f_u2028=$(fixture u2028)
python3 -I - "$f_u2028/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
open(p, "w", encoding="utf-8").write("# Cadences\n\nProse\u2028<!-- BEGIN GENERATED cadence-table -->\n<!-- END GENERATED cadence-table -->\n")
PY
err=$(bash "$GEN" --check --root "$f_u2028" 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"standalone"* ]]; then
    ok "18 marker after U+2028 inside prose is rejected"
else
    bad "18 U+2028 inline marker" "rc=$rc: $err"
fi

f_large=$(fixture large)
bash "$GEN" --root "$f_large" >/dev/null 2>&1
python3 -I - "$f_large/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8", newline="").read()
open(p, "w", encoding="utf-8", newline="").write(("x\n" * 200) + s)
PY
f_cr=$(fixture large-cr)
bash "$GEN" --root "$f_cr" >/dev/null 2>&1
python3 -I - "$f_cr/docs/cadences.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8", newline="").read().replace("\r\n", "\n").replace("\n", "\r")
open(p, "w", encoding="utf-8", newline="").write(("x\r" * 200) + s)
PY
err=$(python3 -I - "$GEN" "$f_large" "$f_cr" 2>&1 <<'PY'
import builtins, os, sys
gen_path = sys.argv[1]
src = open(gen_path, encoding="utf-8").read()
py_code = src.split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
real_open = builtins.open
for root_dir in sys.argv[2:]:
    target = os.path.abspath(os.path.join(root_dir, "docs/cadences.md"))
    counts = {"miss": 0}
    class TrackedStr(str):
        def find(self, sub, *args):
            res = super().find(sub, *args)
            if res == -1:
                counts["miss"] += 1
            return res
    def wrapped_open(file, *args, **kwargs):
        fh = real_open(file, *args, **kwargs)
        if os.path.abspath(str(file)) == target:
            data = fh.read()
            fh.close()
            return type("FH", (), {
                "__enter__": lambda self: self,
                "__exit__": lambda self, *a: False,
                "read": lambda self: TrackedStr(data),
            })()
        return fh
    builtins.open = wrapped_open
    sys.argv = ["gen-cadence-table.sh", root_dir, "check"]
    try:
        exec(compile(py_code, gen_path, "exec"), {"__name__": "__main__"})
    except SystemExit as exc:
        if exc.code != 0:
            sys.exit(exc.code)
    finally:
        builtins.open = real_open
    if counts["miss"] < 1 or counts["miss"] > 2:
        sys.stderr.write(f"{root_dir}: expected 1..2 EOF miss scans, got {counts['miss']}\n")
        sys.exit(1)
PY
)
rc=$?
if [ "$rc" -eq 0 ]; then
    ok "19 LF-only and CR-only pages do not rescan to EOF per line"
else
    bad "19 linear EOF scan count" "rc=$rc: $err"
fi

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]

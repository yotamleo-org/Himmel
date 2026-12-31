#!/usr/bin/env bash
# Promise: the generated cadence table in docs/cadences.md fails checks on hand edits or registry drift and regenerates cleanly.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-cadence-table.sh
# Exit: 0 all checks passed, 1 at least one failed.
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
    && grep -qF '| `demo` | `scripts/demo/job.sh` | always | Daily demo check. Extra note |' "$f/docs/cadences.md"; then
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

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]

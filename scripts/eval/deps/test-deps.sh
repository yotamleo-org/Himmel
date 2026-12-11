#!/usr/bin/env bash
# Promise: deps.py is on the CI trust list, and `event` writes one exclusive file per (kind, pr, head, key, blocker), keeps the first on a repeat, and never fails its caller except for kind `override`.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
DEPS="$HERE/deps.py"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "test-deps: cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir deps-test)" || { echo "test-deps: no scratch folder" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: no '$3' in: $2" ;; esac; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-deps: python3 not on PATH"; exit 0; }

cat > "$TMP/trusted.py" <<'PY'
import re, sys
path = "scripts/eval/deps/deps.py"
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#") and re.search(line, path):
        sys.exit(0)
sys.exit(1)
PY
if python3 -I "$TMP/trusted.py" "$REPO/scripts/ci/ci-trust-paths.txt"; then
    pass "ci-trust-paths.txt holds a pattern matching deps.py"
else
    fail "ci-trust-paths.txt holds no pattern matching deps.py"
fi

cat > "$TMP/fields.py" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(d["v"], d["kind"], d["pr"], d["head"], d["key"], d["on"], d["why"], bool(d["recorded_at"]))
PY

L="$TMP/ledger"
H=0123456789abcdef0123456789abcdef01234567
ev() { python3 -I "$DEPS" event "$@" 2>&1; }

ev --kind go-refused --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why open --ledger-dir "$L" >/dev/null; rc=$?
eq "go-refused: exit 0" "$rc" 0
F="$L/deps/go-refused-77-0123456789ab-ACME-1-ACME-2.json"
if [ -f "$F" ]; then pass "go-refused: the file is named kind-pr-head12-key-on"; else fail "go-refused: no $F (have: $(ls "$L/deps" 2>&1))"; fi
eq "go-refused: the row holds its fields" "$(python3 -I "$TMP/fields.py" "$F" 2>&1)" "1 go-refused 77 $H ACME-1 ACME-2 open True"

ev --kind override --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why "wrong link" --ledger-dir "$L" >/dev/null; rc=$?
eq "override: exit 0 on a written row" "$rc" 0
if [ -f "$L/deps/override-77-0123456789ab-ACME-1-ACME-2.json" ]; then pass "override: its own file beside the go-refused one"; else fail "override: no file"; fi

ev --kind found-late --key ACME-3 --on ACME-4 --why "needs unmerged work" --ledger-dir "$L" >/dev/null; rc=$?
eq "found-late: exit 0" "$rc" 0
if [ -f "$L/deps/found-late-ACME-3---ACME-3-ACME-4.json" ]; then pass "found-late: the key stands for the pr, - for the head"; else fail "found-late: no file (have: $(ls "$L/deps" 2>&1))"; fi

ev --kind go-refused --pr 77 --head "$H" --key ACME-9 --on - --why unreadable --ledger-dir "$L" >/dev/null
if [ -f "$L/deps/go-refused-77-0123456789ab-ACME-9--.json" ]; then pass "on '-': a key whose links cannot be read has its own file"; else fail "on '-': no file (have: $(ls "$L/deps" 2>&1))"; fi

before="$(cat "$F")"
ev --kind go-refused --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why different --ledger-dir "$L" >/dev/null; rc=$?
eq "a second run: exit 0" "$rc" 0
eq "a second run: the first row is kept" "$(cat "$F")" "$before"
files() { find "$L/deps" -type f -name "${1:-*}" | wc -l | tr -d ' '; }
eq "a second run: no temp file is left" "$(files '*tmp*')" 0
eq "four events, four files" "$(files)" 4

: > "$TMP/blocked"
out="$(ev --kind go-refused --pr 78 --head "$H" --key ACME-1 --on ACME-2 --why open --ledger-dir "$TMP/blocked")"; rc=$?
eq "go-refused, unwritable ledger: exit 0" "$rc" 0
has "go-refused, unwritable ledger: one line on stderr" "$out" "deps:"
ev --kind found-late --key ACME-3 --on ACME-4 --why x --ledger-dir "$TMP/blocked" >/dev/null; rc=$?
eq "found-late, unwritable ledger: exit 0" "$rc" 0
ev --kind override --pr 78 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$TMP/blocked" >/dev/null; rc=$?
eq "override, unwritable ledger: exit 1" "$rc" 1
ev --kind override --pr 78 --head "$H" --key 'bad key' --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a malformed key: exit 1 and no file" "$rc:$(files)" "1:4"
ev --kind go-refused --pr 78 --head "$H" --key '../x' --on ACME-2 --why open --ledger-dir "$L" >/dev/null; rc=$?
eq "go-refused, a path-shaped key: exit 0 and no file" "$rc:$(files)" "0:4"

mkdir -p "$L/deps/override-79-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 79 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a directory sits at the row's path: exit 1" "$rc" 1
printf 'not json\n' > "$L/deps/override-80-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 80 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a corrupt file sits at the row's path: exit 1" "$rc" 1
ev --kind override --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why again --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the same event already recorded: exit 0" "$rc" 0
planted() {
    printf '{"v":1,"kind":"override","pr":%s,"head":"%s","key":"ACME-1","on":"ACME-2","why":"%s"}\n' "$2" "$H" "$3" > "$1"
}
planted "$L/deps/override-81-0123456789ab-ACME-1-ACME-2.json" 81 ""
ev --kind override --pr 81 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has an empty reason: exit 1" "$rc" 1
planted "$L/deps/override-82-0123456789ab-ACME-1-ACME-2.json" 99 x
ev --kind override --pr 82 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path is another event: exit 1" "$rc" 1
planted "$TMP/elsewhere.json" 83 x
ln -s "$TMP/elsewhere.json" "$L/deps/override-83-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 83 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a symlink sits at the row's path: exit 1" "$rc" 1
ev --kind override --pr 84 --head "$H" --key ACME-1 --on ACME-2 --why '   ' --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a blank reason: exit 1" "$rc" 1
planted "$L/deps/override-85-0123456789ab-ACME-1-ACME-2.json" 85 "   "
ev --kind override --pr 85 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has a blank reason: exit 1" "$rc" 1
printf '{"v":1,"kind":"override","pr":86,"head":"%s","key":"ACME-1","on":"ACME-2","why":5}\n' "$H" > "$L/deps/override-86-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 86 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has a non-string reason: exit 1" "$rc" 1

if [ "$FAIL" -eq 0 ]; then echo "PASS: deps ($PASS)";else echo "FAIL: deps ($FAIL failed, $PASS passed)"; exit 1; fi

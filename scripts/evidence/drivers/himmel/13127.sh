#!/usr/bin/env bash
# evidence: rerun-drivers.sh re-runs a merged driver in its own scratch and sorts it as holds, broken, timeout or obsolete-target, exits 0 when every driver holds and 1 otherwise, and leaves the checkout unchanged.
# verify: feature
# mutate: scripts/evidence/rerun-drivers.sh:119
# not-shown: a sweep over the real driver directory, whose drivers need tools and time outside this sandbox (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:?}" || exit 2

run=scripts/evidence/rerun-drivers.sh
[[ -f $run ]] || fail "no rerun-drivers.sh at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13127.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/good" "$w/mixed"
mk() { printf '#!/usr/bin/env bash\n# evidence: synthetic\n%s\n' "$2" > "$1"; }
mk "$w/good/a.sh" 'echo "EVIDENCE-CLAIM holds"'
mk "$w/mixed/a.sh" 'echo "EVIDENCE-CLAIM holds"'
mk "$w/mixed/b.sh" 'echo "EVIDENCE-CLAIM fails: nope"; exit 1'
mk "$w/mixed/c.sh" 'sleep 30'
mk "$w/mixed/d.sh" '# mutate: scripts/evidence/no-such-file.sh:3
echo "EVIDENCE-CLAIM holds"'

show() { printf '%s\n' "$1" | awk -F'\t' 'NF > 1 { n = split($1, p, "/"); print p[n] "\t" $2; next } { print }'; }

echo "1. a directory of passing drivers"
out=$(bash "$run" --dir "$w/good" 2>&1); rc=$?
show "$out"
[[ $rc -eq 0 ]] || fail "all-holds sweep exited $rc"

echo "2. a mixed directory, strict"
out=$(bash "$run" --dir "$w/mixed" --timeout 1 2>&1); rc=$?
show "$out"
[[ $rc -eq 1 ]] || fail "mixed sweep exited $rc, not 1"
[[ $out == *"RERUN-SUMMARY drivers=4 holds=1 broken=1 timeout=1 obsolete-target=1 skipped=0"* ]] || fail "the classes were not sorted as expected"

echo "3. the same directory, report only"
bash "$run" --dir "$w/mixed" --timeout 1 --report-only > /dev/null 2>&1 || fail "report-only did not exit 0"

echo "EVIDENCE-CLAIM holds"

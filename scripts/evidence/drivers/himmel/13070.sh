#!/usr/bin/env bash
# verify: fix
# mutate: scripts/evidence/required.sh::if (/^scripts\/evidence\/drivers\//.test(p)) return true;
# tools: bun
# evidence: required.sh decide asks no before/after evidence of a change to an evidence driver alone, and the mutation target the 11679 driver declares passes test-mutate-targets.sh while that driver still holds (https://github.com/yotamleo-org/Himmel).
# not-shown: the other drivers test-mutate-targets.sh replays, which its own run over the whole tree covers (https://github.com/yotamleo-org/Himmel)
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13070.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
d="scripts/evidence/drivers/himmel/11679.sh"
t="scripts/evidence/test-mutate-targets.sh"
gb="scripts/handover/chief-kit/gen-briefs.py"
mkdir -p "$w/tree/${d%/*}" "$w/tree/${gb%/*}" "$w/tree/scripts/lib" "$w/tree/scripts/evidence/fixtures"
for f in "$d" "$t" "$gb" scripts/lib/prim.sh scripts/evidence/mutate-resolve.awk scripts/evidence/fixtures/mutate-grammar.tsv scripts/evidence/fixtures/mutate-grammar.txt; do
    cp "$f" "$w/tree/$f" || { echo "setup: cannot copy $f"; exit 2; }
done
[ ! -f scripts/evidence/driver-class.py ] || cp scripts/evidence/driver-class.py "$w/tree/scripts/evidence/" || { echo "setup: cannot copy driver-class.py"; exit 2; }

bad=""
echo "== required.sh decide over a change to one evidence driver"
: > "$w/proof"
printf '%s\n' "$d" > "$w/changed"
out="$(bash scripts/evidence/required.sh decide --proof "$w/proof" --changed "$w/changed" 2>&1)" || { echo "setup: required.sh decide did not answer"; exit 2; }
echo "$out"
[ "$out" = "evidence: not required (exempt: docs/test/chore only)" ] || bad="$bad driver-change-owes-evidence"
echo "== test-mutate-targets.sh over a tree holding only the 11679 driver and its target"
out="$(bash "$w/tree/$t" 2>&1)" || bad="$bad mutate-target-invalid"
echo "${out//"$w"/<scratch>}"
case "$out" in *'Mutation targets: '*) ;; *) echo "setup: test-mutate-targets.sh did not report"; exit 2 ;; esac
echo "== the 11679 driver"
out="$(bash "$d" 2>&1)"
echo "${out//"$w"/<scratch>}"
[ "${out##*$'\n'}" = "EVIDENCE-CLAIM holds" ] || bad="$bad 11679-does-not-hold"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0

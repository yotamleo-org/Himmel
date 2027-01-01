#!/usr/bin/env bash
# evidence: rerun-drivers.sh runs a merged driver whose mutate line is given by its text, with or without an offset, and reports obsolete-target for a text on no line or on two lines and for a comment line, while it still sorts drivers as holds, broken, timeout or obsolete-target.
# verify: fix
# mutate: scripts/evidence/rerun-drivers.sh::line="$(MUT_VALUE=
# not-shown: a sweep over the real driver directory, whose drivers need tools and time outside this sandbox (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:?}" || exit 2

run=scripts/evidence/rerun-drivers.sh
[[ -f $run ]] || fail "no rerun-drivers.sh at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13127.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
fx="$w/fx"
mkdir -p "$fx/scripts/evidence" "$fx/scripts/lib" "$w/good" "$w/mixed"
cp "$run" scripts/evidence/mutate-resolve.awk "$fx/scripts/evidence/" || exit 2
cp scripts/lib/look-timeout.sh scripts/lib/proc-tree.sh "$fx/scripts/lib/" || exit 2
printf '%s\n' '#!/usr/bin/env bash' 'x=1' 'y=2' '# a comment line' 'dup=1' 'dup=1' > "$fx/src.sh"
git -C "$fx" init -q || exit 2
git -C "$fx" add -A || exit 2
git -C "$fx" -c user.name=t -c user.email=t@invalid commit -q -m fixture || exit 2
run="$fx/scripts/evidence/rerun-drivers.sh"

mk() { printf '#!/usr/bin/env bash\n# evidence: synthetic\n%s\n' "$2" > "$1"; }
target() { mk "$1" "# mutate: $2
echo \"EVIDENCE-CLAIM holds\""; }
show() { printf '%s\n' "${1//"$w"/.}" | awk -F'\t' 'NF > 1 { n = split($1, p, "/"); print p[n] "\t" $2; next } { print }'; }

echo "1. mutate lines given by text or by number"
target "$w/good/a.sh" 'src.sh::x=1'
target "$w/good/b.sh" 'src.sh::x=1::+1'
target "$w/good/c.sh" 'src.sh:2'
out=$(bash "$run" --dir "$w/good" 2>&1); rc=$?
show "$out"
[[ $rc -eq 0 && $out == *"RERUN-SUMMARY drivers=3 holds=3 "* ]] || fail "a driver with a resolvable mutate line did not run"

echo "2. mutate lines that name no code line"
target "$w/mixed/a.sh" 'src.sh::no such text'
target "$w/mixed/b.sh" 'src.sh::dup=1'
target "$w/mixed/c.sh" 'src.sh::a comment line'
target "$w/mixed/d.sh" 'src.sh:4'
mk "$w/mixed/e.sh" 'echo "EVIDENCE-CLAIM fails: nope"; exit 1'
mk "$w/mixed/f.sh" 'sleep 30'
out=$(bash "$run" --dir "$w/mixed" --timeout 1 2>&1); rc=$?
show "$out"
[[ $rc -eq 1 ]] || fail "mixed sweep exited $rc, not 1"
[[ $out == *"RERUN-SUMMARY drivers=6 holds=0 broken=1 timeout=1 obsolete-target=4 skipped=0"* ]] || fail "the classes were not sorted as expected"

echo "3. the same directory, report only"
bash "$run" --dir "$w/mixed" --timeout 1 --report-only > /dev/null 2>&1 || fail "report-only did not exit 0"

echo "EVIDENCE-CLAIM holds"

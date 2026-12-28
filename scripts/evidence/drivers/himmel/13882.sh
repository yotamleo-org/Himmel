#!/usr/bin/env bash
# evidence: five merge faults have ticket-to-merge rows, the missing-jq driver is retired, the other four remain, and the clean chain passes while two planted faults fail with the expected text.
# verify: fix
# mutate: scripts/ci/path-faults.tsv::FAIL - b: go.sh refuses a first judge below the strong class
# not-shown: only the faults of the first judge and of the merge guard without jq are planted here, the other three rows are only read, and the check that keeps the whole list honest is not built yet (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
list=scripts/ci/path-faults.tsv
[ -f "$list" ] || fail "no fault list at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13882.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

row() {
    awk -F '\t' -v red="$1" '$1 == "ticket-to-merge" && $4 == red {
        if ($2 != "scripts/handover/test-workflow-chain-e2e.sh" || !$3) exit 1
        print $3
        count++
    } END { if (count != 1) exit 1 }' "$list"
}
judge="FAIL - b: go.sh refuses a first judge below the strong class (exit 10)"
guard="FAIL - e: the merge guard refuses a merge when jq is missing"
for red in "$judge" "$guard" \
    "FAIL - floor: ready-check.sh accepts the same-model floor under the operator's claude-only policy" \
    "FAIL - target: the refusal says why" \
    "FAIL - d: ready-check.sh fails a proof that names an unregistered browser journey"; do
    brk="$(row "$red")" || fail "missing or invalid row for '$red'"
    MUT_VALUE="$brk" awk -f scripts/evidence/mutate-resolve.awk "${brk%%::*}" >/dev/null || fail "invalid break for '$red'"
    if [ "$red" = "$judge" ] || [ "$red" = "$guard" ]; then
        printf '%s\t%s\n' "$brk" "$red" >> "$w/picked" || fail "cannot record fault"
    fi
done
for n in 12939 12999 13043 9296; do
    [ -f "scripts/evidence/drivers/himmel/$n.sh" ] || fail "missing retained driver $n"
done
[ ! -e scripts/evidence/drivers/himmel/13107.sh ] || fail "missing-jq driver is still here"

g=(git -c user.name=ev -c user.email=fixture -c commit.gpgsign=false -c core.hooksPath=/dev/null)
mkdir "$w/base" || fail "scratch tree"
tar --exclude=node_modules --exclude=.git -cf - . | tar -xf - -C "$w/base" || fail "cannot copy the tree"
{ "${g[@]}" -C "$w/base" init -q --initial-branch=main && "${g[@]}" -C "$w/base" add -A &&
    "${g[@]}" -C "$w/base" commit -q -m tree; } >/dev/null 2>&1 || fail "cannot make the scratch repository"

run() {
    mkdir -p "$w/t.$1" || return 1
    (cd "$2" && TMPDIR="$w/t.$1" HIMMEL_TMP_ROOT="$w/t.$1" bash scripts/handover/test-workflow-chain-e2e.sh) > "$w/out.$1" 2>&1
    echo $? > "$w/rc.$1"
}

run 0 "$w/base" &
n=0
while IFS=$'\t' read -r brk red; do
    n=$((n + 1))
    t="$w/fault.$n"
    f="${brk%%::*}"
    "${g[@]}" clone -q --shared "$w/base" "$t" || fail "fault $n: cannot copy the tree"
    line="$(MUT_VALUE="$brk" awk -f scripts/evidence/mutate-resolve.awk "$t/$f")" || fail "fault $n: the break does not resolve in $f"
    { awk -v at="$line" 'NR == at { print ""; next } { print }' "$t/$f" > "$w/blanked" && cat "$w/blanked" > "$t/$f"; } || fail "fault $n: cannot blank the line"
    "${g[@]}" -C "$t" commit -q -a -m fault || fail "fault $n: the break changed nothing"
    printf '%s\n' "$red" > "$w/red.$n"
    printf '%s\n' "$f:$line" > "$w/at.$n"
    run "$n" "$t" &
done < "$w/picked"
wait
[ "$n" = 2 ] || fail "expected two planted faults"

bad=""
rc="$(cat "$w/rc.0" 2>/dev/null)"
echo "clean tree: exit ${rc:-none}, $(grep -E '^workflow chain e2e: ' "$w/out.0")"
[ "$rc" = 0 ] || { bad=" clean-run"; grep -E '^FAIL' "$w/out.0" | head -5; }
i=0
while [ "$i" -lt "$n" ]; do
    i=$((i + 1))
    rc="$(cat "$w/rc.$i" 2>/dev/null)"
    if [ -n "$rc" ] && [ "$rc" != 0 ] && grep -qF -- "$(cat "$w/red.$i")" "$w/out.$i"; then
        echo "fault at $(cat "$w/at.$i"): red, exit $rc, printed '$(cat "$w/red.$i")'"
    else
        echo "fault at $(cat "$w/at.$i"): NOT red as listed, exit ${rc:-none}"
        bad="$bad fault-$i"
    fi
done

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"

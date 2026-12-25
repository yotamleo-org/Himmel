#!/usr/bin/env bash
# evidence: the ticket-to-merge chain suite is in the flow tier, passes as it is, and goes red with its own text for two of the planted faults that scripts/ci/path-faults.tsv does not mark as not caught.
# verify: fix
# mutate: scripts/ci/path-faults.tsv::gate=check-ci:0 prune=
# not-shown: only the first and last caught faults in the list are planted here, the two marked not caught (ready-check.sh checks 1 and 7) stay open, and a docs-only pull request running the suite and the merge classifier's answer only show after the merge (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tier="$(awk -F '\t' '$1 == "scripts/handover/test-workflow-chain-e2e.sh" { print $2 }' scripts/ci/suite-tiers.tsv)"
[ "$tier" = flow ] || fail "the chain suite has no flow tier row at this ref"
list=scripts/ci/path-faults.tsv
[ -f scripts/handover/test-workflow-chain-e2e.sh ] || fail "no chain suite at this ref"
[ -f "$list" ] || fail "no fault list at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13833.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

awk -F '\t' '/^# not caught/ { skip = 1; next } /^#/ || !NF { next }
    !skip && $1 == "ticket-to-merge" {
        if ($2 != "scripts/handover/test-workflow-chain-e2e.sh" || !$3 || !$4) exit 1
        print $3 "\t" $4
    }
    { skip = 0 }' "$list" > "$w/rows" || fail "invalid ticket-to-merge fault row"
grep -qF 'scripts/handover/merge-on-green.sh::gate=check-ci:0 prune=' "$w/rows" || fail "missing merge audit fault"
total="$(grep -c . "$w/rows")"
echo "faults the list calls caught: $total"
[ "$total" -ge 7 ] || fail "the list calls fewer than 7 ticket-to-merge faults caught"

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

awk 'NR == 1 { print } { last = $0 } END { print last }' "$w/rows" > "$w/picked" || fail "cannot pick the faults"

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

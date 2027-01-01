#!/usr/bin/env bash
# evidence: a decision number taken before a review round is refused after its file is rewritten, one taken after the round is accepted.
# verify: fix
# mutate: scripts/telegram/chief-route.ts::if (Number(taken) <= Math.max(since.round, since.seed)) return older;
# tools: bun
# not-shown: a real branch switch (https://git-scm.com/docs/git-switch), and a broken line in the rulings ledger, which chief-route.test.ts covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

route="$PWD/scripts/telegram/chief-route.ts"
seal="$PWD/scripts/handover/critic-seal.sh"
rulings="$PWD/scripts/handover/chief-kit/rulings-in-force.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-filetime.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_CONSOLE=1
bad=""

specs="$(cd "$w" && pwd -P)/state/specs"
mkdir -p "$specs/designs" "$specs/plans" "$specs/decisions" || fail "no specs folder"
bun "$route" round-seed --all "$specs" >/dev/null 2>&1 || fail "round-seed failed"
quote="start this ticket over from scratch"

round() {
    local spec="$specs/designs/$1-a.md" v sum
    v="$spec.critic-spec-r1.md"
    printf -- '---\ntickets: %s\n---\n# %s\n' "$1" "$1" >"$spec"
    sum="$(sha256sum "$spec" | cut -d' ' -f1)"
    printf 'critic return\n%s read %s\n- **M1** (major) still open\nSPEC FINDINGS 1\n' "${v##*/}" "$sum" >"$v"
    bash "$seal" "$v" "$spec" "$sum" >/dev/null 2>&1 || fail "cannot seal the round of $1"
}
number() {
    n="$(bash "$rulings" next-id --bucket "$w/state" 2>"$w/err")" || fail "next-id: $(head -n 1 "$w/err")"
    file="$specs/decisions/verbatim-decision-$n-order.txt"
    printf '%s operator: %s\n' "$1" "$quote" >"$file"
}
reset() { out="$(bun "$route" round-reset "$1" --decision "$n" --quote "$quote" --specs "$specs" 2>&1)"; rc=$?; }

echo "1. a number taken before the round, its file rewritten after it"
number ALPHA-1
round ALPHA-1
sleep 1
printf '%s operator: %s\n' ALPHA-1 "$quote" >"$file" || fail "cannot rewrite the decision file"
reset ALPHA-1
echo "   round-reset: exit $rc"
case "$rc:$out" in
    0:*) bad="$bad old-number-accepted" ;;
    *"is not newer than the latest round of ALPHA-1"*"next-id"*) ;;
    *) fail "refused for another reason: ${out%%$'\n'*}" ;;
esac

echo "2. a number taken after the round"
round BRAVO-2
number BRAVO-2
reset BRAVO-2
echo "   round-reset: exit $rc"
[ "$rc" = 0 ] || { bad="$bad new-number-refused"; echo "   ${out%%$'\n'*}"; }

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"

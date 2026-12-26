#!/usr/bin/env bash
# evidence: a spec kept in specs/design/ takes a closure round: closure-pack (https://github.com/yotamleo-org/Himmel/blob/main/scripts/telegram/chief-route.ts) opens the writer scope with the spec and its estimate editable, and --after-check closes it.
# verify: fix
# mutate: scripts/telegram/chief-route.ts::join(specs, key), join(specs, "design")]
# tools: bun
# not-shown: --restore and isolation (chief-route.test.ts covers them); the write-scope guard still refuses a closure writer here (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

route="$PWD/scripts/telegram/chief-route.ts"
seal="$PWD/scripts/handover/chief-kit/critic-seal.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-design.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
specs="$(cd "$w" && pwd -P)/specs"
mkdir -p "$specs/design" || fail "no specs folder"
bun "$route" round-seed --all "$specs" >/dev/null 2>&1 || fail "round-seed failed"

spec="$specs/design/ALPHA-1-a.md"
estimate="$specs/design/ALPHA-1-a.estimate.json"
printf -- '---\ntickets: ALPHA-1\n---\n# ALPHA-1\n' >"$spec"
echo '{}' >"$estimate"
sum="$(sha256sum "$spec" | cut -d' ' -f1)"
for n in 1 2 3 4 5; do
    v="$spec.critic-spec-r$n.md"
    verdict="SPEC CLEAN"
    [ "$n" = 5 ] && verdict=$'- **M1** (major) still open\nSPEC FINDINGS 1'
    printf 'critic return\n%s read %s\n%s\n' "${v##*/}" "$sum" "$verdict" >"$v"
    bash "$seal" "$v" "$spec" "$sum" >/dev/null 2>&1 || fail "cannot seal round $n"
done

pack() { out="$(bun "$route" closure-pack ALPHA-1 spec --specs "$specs" "$@" 2>&1)"; rc=$?; }
record="$specs/ledgers/spec-rounds/ALPHA-1/closure-scope.json"

pack --writer
echo "1. --writer: exit $rc"
[ "$rc" = 0 ] || { echo "$out"; fail "no writer scope"; }
listed=no; printf '%s\n' "$out" | grep -qxF "$estimate" && listed=yes
echo "2. estimate editable: $listed"
[ "$listed" = yes ] || fail "the estimate is not editable"
echo added >>"$spec"
pack
echo "3. pack of the edit: exit $rc"
[ "$rc" = 0 ] || { echo "$out"; fail "the edit was not counted"; }
case "$out" in *$'\n+added'*) ;; *) echo "$out"; fail "the pack does not show the edit" ;; esac
pack --after-check
live=gone; [ -f "$record" ] && live=live
echo "4. --after-check: exit $rc; scope $live"
[ "$rc:$live" = "0:gone" ] || fail "the scope did not close"
echo "EVIDENCE-CLAIM holds"

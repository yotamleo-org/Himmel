#!/usr/bin/env bash
# evidence: closure-pack writer scopes are per ticket: a second ticket opens its scope while the first is live, the same ticket is still refused, and --restore closes only its own ticket's scope.
# mutate: scripts/telegram/chief-route.ts::if (await readClosureScope(specs, key)) throw new Error(`closure-pack: ${key} has a live closure scope; use --restore`);
# tools: bun
# not-shown: --after-check beside a second live scope (chief-route.test.ts covers it) and two writers started at once (the unchanged lock serialises them, https://linux.die.net/man/2/flock)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

route="$PWD/scripts/telegram/chief-route.ts"
seal="$PWD/scripts/handover/chief-kit/critic-seal.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-closure.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
specs="$(cd "$w" && pwd -P)/specs"
mkdir -p "$specs/designs" "$specs/plans" || fail "no specs folder"
bun "$route" round-seed --all "$specs" >/dev/null 2>&1 || fail "round-seed failed"

tree() {
    local key="$1" spec="$specs/designs/$1-a.md" sum n v verdict
    printf -- '---\ntickets: %s\n---\n# %s\n' "$key" "$key" >"$spec"
    sum="$(sha256sum "$spec" | cut -d' ' -f1)"
    for n in 1 2 3 4 5; do
        v="$spec.critic-spec-r$n.md"
        verdict="SPEC CLEAN"
        [ "$n" = 5 ] && verdict=$'- **M1** (major) still open\nSPEC FINDINGS 1'
        printf 'critic return\n%s read %s\n%s\n' "${v##*/}" "$sum" "$verdict" >"$v"
        bash "$seal" "$v" "$spec" "$sum" >/dev/null 2>&1 || fail "cannot seal $key round $n"
    done
}
tree ALPHA-1
tree BRAVO-2

pack() { out="$(bun "$route" closure-pack "$1" spec --specs "$specs" "$2" 2>&1)"; rc=$?; }
record() { echo "$specs/ledgers/spec-rounds/$1/closure-scope.json"; }
bad=""

echo "1. open the first ticket's writer scope"
pack ALPHA-1 --writer
echo "   ALPHA-1 --writer: exit $rc"
[ "$rc" = 0 ] || fail "the first writer did not open"

echo "2. open the first ticket's writer scope again"
pack ALPHA-1 --writer
echo "   ALPHA-1 --writer: exit $rc"
case "$rc:$out" in 1:*"ALPHA-1 has a live closure scope"*) ;; *) bad="$bad same-ticket-not-refused" ;; esac

echo "3. open a second ticket while the first is live"
pack BRAVO-2 --writer
echo "   BRAVO-2 --writer: exit $rc"
[ "$rc" = 0 ] || { bad="$bad second-ticket-blocked"; echo "   ${out%%$'\n'*}"; }

echo "4. restore the first ticket"
pack ALPHA-1 --restore
a=gone; [ -f "$(record ALPHA-1)" ] && a=live
b=gone; [ -f "$(record BRAVO-2)" ] && b=live
echo "   ALPHA-1 --restore: exit $rc; ALPHA-1 scope $a; BRAVO-2 scope $b"
[ "$rc:$a:$b" = "0:gone:live" ] || bad="$bad restore-scope"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"

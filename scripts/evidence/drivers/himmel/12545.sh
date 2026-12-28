#!/usr/bin/env bash
# evidence: a spec kept in specs/design/ takes a closure round: closure-pack (https://github.com/yotamleo-org/Himmel/blob/main/scripts/telegram/chief-route.ts) opens the scope with the spec and its estimate editable, the write-scope hook lets the closure writer edit both, and no other folder name is taken.
# verify: fix
# mutate: scripts/hooks/guard-judge-write-scope.sh::case "${dir##*/}" in designs|design|plans)
# tools: bun
# not-shown: --restore, the critic helper and the estimate kept to its spec's folder (chief-route.test.ts and test-guard-judge-write-scope.sh cover them) (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

route="$PWD/scripts/telegram/chief-route.ts"
seal="$PWD/scripts/handover/chief-kit/critic-seal.sh"
hook="$PWD/scripts/hooks/guard-judge-write-scope.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-design.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
specs="$(cd "$w" && pwd -P)/specs"
mkdir -p "$specs/design" "$specs/redesign" || fail "no specs folder"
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

edit() {
    jq -cn --arg p "$2" '{agent_type: "closure-writer", agent_id: "writer-1", tool_name: "Edit", tool_input: {file_path: $p}}' \
        | env -u JUDGE_WRITE_SCOPE_OK bash "$hook" >/dev/null 2>&1
    got=$?
    echo "   writer edits $1: exit $got"
}

pack --writer
echo "1. --writer: exit $rc"
[ "$rc" = 0 ] || { echo "$out"; fail "no writer scope"; }
echo "2. the closure writer asks the write-scope hook"
edit "the listed spec in design/" "$spec"
[ "$got" = 0 ] || fail "the writer is refused the listed spec"
edit "the listed estimate in design/" "$estimate"
[ "$got" = 0 ] || fail "the writer is refused the listed estimate"
edit "an unlisted file in design/" "$specs/design/ALPHA-1-b.md"
[ "$got" = 2 ] || fail "an unlisted file is not refused (exit $got)"
jq --arg p "$specs/redesign/ALPHA-1-a.md" '.editable += [$p]' "$record" >"$w/record" || fail "cannot edit the record"
cp "$record" "$w/kept" || fail "cannot keep the record"
cp "$w/record" "$record" || fail "cannot swap the record"
edit "a listed file in redesign/" "$specs/redesign/ALPHA-1-a.md"
[ "$got" = 2 ] || fail "a folder that only ends in design is taken (exit $got)"
cp "$w/kept" "$record" || fail "cannot put the record back"
echo added >>"$spec"
pack
echo "3. pack of the edit: exit $rc"
[ "$rc" = 0 ] || { echo "$out"; fail "the edit was not counted"; }
case "$out" in *$'\n+added'*) ;; *) echo "$out"; fail "the pack does not show the edit" ;; esac
pack --after-check
live=gone; [ -f "$record" ] && live=live
echo "4. --after-check: exit $rc; scope $live"
[ "$rc:$live" = "0:gone" ] || fail "the scope did not close"
edit "the spec after the scope closed" "$spec"
[ "$got" = 2 ] || fail "the writer still writes after the scope closed (exit $got)"
echo "EVIDENCE-CLAIM holds"

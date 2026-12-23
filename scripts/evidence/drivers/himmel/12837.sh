#!/usr/bin/env bash
# evidence: the doctor's memory structure check reads the checkout's own store from any start folder, OK when clean and WARN with kind and count on a seeded fault
# not-shown: the live memory store, the doctor's cron runner and alert path; the stores are temporary fixtures
set -u

tree="$PWD"
. "$tree/scripts/lib/prim.sh"
work="$(tmpdir)" || { echo "EVIDENCE-CLAIM fails: no scratch folder"; exit 1; }
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo" "$work/vault" "$work/home" "$work/claude" "$work/luna"
ln -s "$tree/scripts" "$work/repo/scripts"
git -C "$work/repo" init -q
git -C "$work/vault" init -q
unset MEMDIR CLAUDE_CONFIG_DIR
export HOME="$work/home" CLAUDE_DIR="$work/claude" LUNA_VAULT_PATH="$work/luna"
store="$(cd "$work/repo" && . "$tree/scripts/lib/memory-slug.sh" && memory_resolve_memdir)"
case "$store" in "$HOME"/*) ;; *) echo "EVIDENCE-CLAIM fails: the fixture store is not under the scratch home"; exit 1 ;; esac
mkdir -p "$store"

ok=1
run() {
    local from="$1" want="$2" out
    out="$(cd "$work/$from" && bash "$tree/scripts/himmel-doctor.sh" --root "$work/repo" --only C139 --no-color 2>&1 | grep -E 'C139|himmel-doctor:' | grep -v ' checkout: ')"
    printf 'from the %s folder: %s\n' "$from" "${out%%: memory-capture audit*}"
    case "$out" in *"$want"*) ;; *) ok=0 ;; esac
}

echo "-- clean store"
printf -- '- [a](a.md) - hook\n' > "$store/MEMORY.md"
printf 'body\n' > "$store/a.md"
run home 'OK   C139-memory-structure'
run vault 'OK   C139-memory-structure'

echo "-- one over-length index line and one dead link"
printf -- '- [a](a.md) - %0210d\n' 0 > "$store/MEMORY.md"
printf '[x](gone.md)\n' > "$store/a.md"
run home 'dead links 1, over-length index lines 1'
run vault 'dead links 1, over-length index lines 1'

echo "-- no store"
rm -rf "$store"
run vault 'setup error'

[ "$ok" -eq 1 ] && { echo "EVIDENCE-CLAIM holds"; exit 0; }
echo "EVIDENCE-CLAIM fails: the doctor does not report the checkout's memory structure"
exit 1

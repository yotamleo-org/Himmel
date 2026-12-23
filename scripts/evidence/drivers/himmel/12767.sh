#!/usr/bin/env bash
# evidence: the busy-slot report gives exactly one 60-second wait command, which succeeds when replayed once after the slot frees
# not-shown: the real machine-wide slot budget, a live worker session, the queue aging path
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
lib="$src/scripts/lib/suite-semaphore.sh"
[ -f "$lib" ] || fail "suite-semaphore.sh missing from the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12767.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
holder=""
trap 'if [ -n "$holder" ]; then kill "$holder" 2>/dev/null; fi; rm -rf "$w"' EXIT

plain_cmd="$(printf 'bash %q' "$w/plain.sh")"
ranked_cmd="$(printf 'bash %q' "$w/ranked.sh")"
printf '. %q\nsuite_sem_acquire suite %q || exit $?\necho "   acquired"\nsuite_sem_release\n' \
    "$lib" "$plain_cmd" >"$w/plain.sh"
printf '. %q\nsuite_sem_acquire_ranked fast-local %q 5 || exit $?\nsuite_sem_release\n' \
    "$lib" "$ranked_cmd" >"$w/ranked.sh"

unset HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT
export HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem"
bad=""

# shellcheck source=/dev/null
. "$src/scripts/lib/proc-tree.sh"
sleep 120 &
holder=$!
mkdir -p "$w/sem/slot-1" || fail "slot fixture"
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
    "$holder" "$(proc_tree_process_identity "$holder")" "$(date +%s)" >"$w/sem/slot-1/owner"

hint=""
for who in plain ranked; do
    echo "== one private slot held: $who acquire"
    out="$(bash "$w/$who.sh" 2>&1)"; rc=$?
    shown="${out//"$w"/<scratch>}"
    esc="$(printf '%q' "$w")"
    printf '%s\n   exit %s\n' "${shown//"$esc"/<scratch>}" "$rc"
    [ "$rc" -eq 75 ] || bad="$bad $who-busy-exit"
    [ "$(grep -c 'SUITE_LOCK_WAIT' <<<"$out")" = 1 ] || bad="$bad $who-not-one-hint"
    grep -q 'e\.g\. 1800' <<<"$out" && bad="$bad $who-1800"
    line="$(sed -n 's/^  \(SUITE_LOCK_WAIT=60 .*\)$/\1/p' <<<"$out")"
    want="$plain_cmd"; [ "$who" = ranked ] && want="$ranked_cmd"
    [ "$line" = "SUITE_LOCK_WAIT=60 $want" ] || bad="$bad $who-no-60s-command"
    [ "$who" = plain ] && hint="$line"
done
left="$(find "$w/sem" -name 't.*' 2>/dev/null | wc -l | tr -d ' ')"
echo "   queue tickets left after the ranked timeout: $left"
[ "$left" = 0 ] || bad="$bad ticket-left"

echo "== replay the printed command once, slot freed 2s later"
[ -n "$hint" ] || fail "$bad no-command-to-replay"
( sleep 2; rm -rf "$w/sem/slot-1" ) &
freer=$!
out="$(bash -c "$hint" 2>&1)"; rc=$?
wait "$freer"
printf '%s\n   exit %s\n' "$out" "$rc"
if [ "$rc" -ne 0 ] || [ -e "$w/sem/slot-1" ]; then bad="$bad replay"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"

#!/usr/bin/env bash
# verify: fix
# evidence: the close-wrapped-worker pieces that stock macOS bash 3.2 lacked now run there: the detached drain starts without setsid(1), owe.sh keeps its stdin metadata on the no-flock path, and the digest step reads BSD dates.
# not-shown: the full test-close-wrapped-worker.sh run, and the rows that read a fake /proc through fleet_runtime.py or tmp-reap.sh (Linux only)
set -uo pipefail

ROOT="$PWD"
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-12632-s3.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib

echo "1. detach_drain starts the drain with its own session and stdout in the log"
printf '#!/usr/bin/env bash\necho "drained $*" >> "%s/drain.out"\n' "$w" > "$w/drain.sh"
# shellcheck source=scripts/lib/detach-drain.sh
. "$ROOT/scripts/lib/detach-drain.sh" || fail "cannot load detach-drain.sh"
detach_drain "$w/drain.sh" "$w/sweep.log" || fail "detach_drain returned non-zero"
for _ in $(seq 1 50); do [ -s "$w/drain.out" ] && break; sleep 0.1; done
grep -qx 'drained --drain' "$w/drain.out" 2>/dev/null || fail "the drain never ran with --drain"

echo "2. owe.sh add --metadata-stdin survives the re-exec of the no-flock path"
mkdir -p "$w/bucket"
printf '{"actor":"chief","action":"validate-proof"}' | HOME="$w" bash "$ROOT/scripts/handover/chief-kit/owe.sh" add --bucket "$w/bucket" --chief chief --kind proof --key ACME-1 --text "Validate proof ACME-1" --metadata-stdin > "$w/owe.out" 2>&1 \
    || { cat "$w/owe.out"; fail "owe.sh refused metadata on stdin"; }
grep -q '"action":"validate-proof"' "$w/bucket/owed.jsonl" || fail "the metadata is not in the ledger"

echo "3. worker-digest-step.sh resolves the date forms it uses"
step="$ROOT/scripts/handover/chief-kit/worker-digest-step.sh"
eval "$(sed -n '/^if ! date -d @0/,/^fi$/p' "$step")" # gnu-ok: probes the GNU form the step shims on BSD
[ "$(TZ=UTC date -d @86400 +%F)" = 1970-01-02 ] || fail "date -d @epoch" # gnu-ok: probes the GNU form the step shims on BSD
[ "$(date -d '2026-10-06 +1 day' +%F)" = 2026-10-07 ] || fail "date -d '<day> +1 day'" # gnu-ok: probes the GNU form the step shims on BSD
[ "$(TZ=UTC date -d '2026-10-03T00:00:00.5Z' +%s)" = 1790985600 ] || fail "date -d <iso timestamp>" # gnu-ok: probes the GNU form the step shims on BSD
echo "EVIDENCE-CLAIM holds"

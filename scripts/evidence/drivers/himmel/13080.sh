#!/usr/bin/env bash
# evidence: boat-run.sh refuses `run --plan trial --guard-proof` upfront with an error that names --plan paid20, before it reads the run config, takes a lock, writes any state or sends any request, while `--plan paid20 --guard-proof` is not refused at that step.
# verify: fix
# mutate: scripts/vm/boat/boat-run.sh::--guard-proof requires --plan paid20
# not-shown: a live boat.dev account, real sandboxes and the paid20 T0b run, which the run log records (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-run.sh ] || fail no-boat-run

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13080.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
mkdir -p "$case_dir/state" "$case_dir/evidence" "$case_dir/inputs"

boat_run() {
    env HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_API="http://127.0.0.1:9/api/v1" HIMMEL_BOAT_STATE="$case_dir/state" \
        HIMMEL_BOAT_EVIDENCE="$case_dir/evidence" HIMMEL_BOAT_INPUTS="$case_dir/inputs" \
        bash scripts/vm/boat/boat-run.sh run "$@" --waves 2 --billed --log "$case_dir/run.log" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
}

boat_run --plan trial --guard-proof
echo "trial --guard-proof: exit $rc: $(head -c 200 "$case_dir/err")"
[ "$rc" = 2 ] || fail "trial-guard-proof-exit-$rc"
grep -qF -- "--guard-proof requires --plan paid20" "$case_dir/err" || fail trial-guard-proof-not-named
! grep -qF "run config" "$case_dir/err" || fail trial-guard-proof-read-the-config
[ ! -e "$case_dir/run.log" ] && [ -z "$(ls -A "$case_dir/state")" ] || fail trial-guard-proof-left-state

boat_run --plan paid20 --guard-proof
echo "paid20 --guard-proof: exit $rc: $(head -c 200 "$case_dir/err")"
! grep -qF -- "--guard-proof requires" "$case_dir/err" || fail paid20-guard-proof-refused
grep -qF "run config missing or malformed" "$case_dir/err" || fail paid20-guard-proof-not-past-the-preflight

echo "EVIDENCE-CLAIM holds"

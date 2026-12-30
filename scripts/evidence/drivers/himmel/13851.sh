#!/usr/bin/env bash
# evidence: the Boat pool's watcher is started in a user scope of its own, and a stopped run leaves a watcher that deletes its idle sandbox.
# verify: fix
# mutate: scripts/vm/boat/boat-pool.sh::[ "$WATCHABLE" = 1 ]
# not-shown: a real sandbox and a real session scope being stopped (https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html): a fake Boat program and a stub stand in
set -uo pipefail

repo="${EVIDENCE_REPO:-$PWD}"
cd "$repo" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-13851.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
F="$w/fake" wt="$w/wt"
mkdir -p "$w/bin" "$F" "$w/state" "$w/evidence/gates" "$w/home" "$wt" || exit 2
cp scripts/vm/boat/fixtures/fake-boat-cli.sh "$w/bin/boat" || exit 2
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$*" >>"%s"\nwhile [ "$1" != -- ]; do shift; done\nshift\nexec "$@"\n' "$w/scope.log" >"$w/bin/systemd-run"
chmod +x "$w/bin/boat" "$w/bin/systemd-run"
jq -cn '{account_id: "acct_1", plan: "trial"}' >"$w/state/config.json"
for g in golive:go-live:both oc1:oc1:trial oc4:oc4:both oc5:oc5:both; do
    IFS=: read -r file kind plan <<<"$g"
    jq -cn --arg g "$kind" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z",
        recorded_by: "operator", key_sha256: ("0" * 64), key_id: "key_1", trial_end: "2026-12-27T00:00:00Z"}' >"$w/evidence/gates/$file.json"
done
jq -cn '{canStart: true, billingStatus: "trialing", nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial",
    keepGoing: {mode: "fail"}, trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
    starts: {minute: {limit: 12, used: 0}, hour: {limit: 60, used: 0}, day: {limit: 200, used: 3}}}' >"$F/limits.json"
echo 1797768000 >"$w/clock"
(cd "$wt" && git init -q . && echo alpha >a.txt && git add a.txt && git -c user.name=t -c user.email=t@localhost commit -qm base) || exit 2

env -i PATH="$w/bin:$PATH" HOME="$w/home" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$w/bin/boat" HIMMEL_BOAT_STATE="$w/state" \
    HIMMEL_BOAT_EVIDENCE="$w/evidence" HIMMEL_BOAT_POOL_STATE="$w/pool" HIMMEL_BOAT_CLOCK="$w/clock" HIMMEL_BOAT_POOL_AUTOWATCH=1 \
    bash scripts/vm/boat/boat-pool.sh run --billed --pool default --worktree "$wt" -- sh -c ": >'$w/ready'; n=0; while [ ! -e '$w/go' ] && [ \$n -lt 400 ]; do sleep 0.05; n=\$((n + 1)); done" >"$w/out" 2>"$w/err" &
runner=$!
for _ in $(seq 400); do [ ! -e "$w/ready" ] || break; sleep 0.05; done
holder="$(jq -r '.sandboxes[0].busy.pid' "$w/pool/default/pool.json")"
kill -TERM "$holder" || { echo "EVIDENCE-CLAIM fails: the run was never there to stop"; exit 1; }
: >"$w/go"
wait "$runner"
stopped=$?
[ "$stopped" = 143 ] || { echo "EVIDENCE-CLAIM fails: the run ended $stopped, so it was not stopped"; exit 1; }
deleted=no
for _ in $(seq 150); do
    if grep -q '^delete ' "$F/ended.log" 2>/dev/null; then deleted=yes; break; fi
    sleep 0.1
done
scoped=no
grep -qE -- '--user --scope .* reap --watch ' "$w/scope.log" 2>/dev/null && scoped=yes
fellback=no
grep -qF "the watcher stays in this session's scope" "$w/err"
case "$?" in 0) fellback=yes ;; 1) ;; *) echo "EVIDENCE-CLAIM fails: the run's stderr cannot be read"; exit 1 ;; esac
echo "A stopped run: idle sandbox deleted: $deleted"
echo "Watcher started in a user scope of its own: $scoped"
echo "Fallback to a watcher in the session's scope: $fellback"
if [ "$deleted" = yes ] && [ "$scoped" = yes ] && [ "$fellback" = no ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: the watcher does not outlive its session"
exit 1

#!/usr/bin/env bash
# Promise: poc.sh station run creates one token-owned nested worker, runs first-up, spike and poc in order and tears down only that run's resources on every exit; gcloud is a stateful fake behind the real gcp-worker.sh; Linux only.
# Usage: bash scripts/vm/microvm/test-poc-station.sh   (exit 0 all passed, 1 at least one failed)
# shellcheck disable=SC2015  # `grep && ok || bad` is the pass/fail line; ok never fails
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SUT="$ROOT/scripts/vm/microvm/poc.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

. "$ROOT/scripts/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir poc-station-test)" || exit 1
trap 'rm -rf "$T"' EXIT

cat > "$T/gcloud" <<'STUB'
#!/usr/bin/env bash
printf 'GCLOUD %s\n' "$*" | head -1 >> "$S/log"
flag() { local a; for a in "${@:2}"; do case "$a" in "$1="*) printf '%s' "${a#*=}"; return ;; esac; done; }
case "$1 $2 $3" in
    "secrets add-iam-policy-binding "*) op=bind name="" ;;
    "secrets remove-iam-policy-binding "*) op=unbind name="" ;;
    "secrets describe "*) op=secret name="" ;;
    "iam service-accounts "*) op="sa-$3" name="${4%@*}" ;;
    "compute instances list" | "compute disks list" | "compute addresses list") op=list name="$(flag --filter "$@")"; name="${name#name=}" ;;
    "compute instances "*) op="vm-$3" name="$4" ;;
    "compute ssh "*)
        name="$3"
        case "$*" in
            *openrouter-key*) op=ssh-first-up ;;
            *" spike"*) op=ssh-spike ;;
            *) op=ssh-poc ;;
        esac ;;
    *) op=other name="" ;;
esac
vm="$S/vm_$name" sa="$S/sa_$name"
if [ "${FOREIGN_AT:-}" = "$op" ] && [ ! -e "$S/foreign" ]; then
    : > "$S/foreign"
    if [ "$FOREIGN_KIND" = vm ]; then echo someone-else > "$vm"; else echo himmel-run=someone-else > "$S/sa_hw-${name#hw-}"; fi
fi
if [ "${SIGNAL_AT:-}" = "$op" ] && [ ! -e "$S/signalled" ]; then
    : > "$S/signalled"
    kill "-${SIGNAL:-TERM}" "$(cat "$S/pid")"
    case "$op" in ssh-*) sleep 2; echo FINISHED >> "$S/log" ;; esac
fi
[ "${FAIL_AT:-}" != "$op" ] || { echo "ERROR: injected failure of $op" >&2; exit 1; }
absent() { echo "ERROR: NOT_FOUND: $name was not found" >&2; exit 1; }
case "$op" in
    sa-create)
        [ ! -e "$sa" ] || { echo "ERROR: ALREADY_EXISTS" >&2; exit 1; }
        flag --description "$@" > "$sa" ;;
    sa-describe)
        [ -e "$sa" ] || absent
        cat "$sa" ;;
    sa-delete) rm "$sa" ;;
    vm-create)
        [ ! -e "$vm" ] || { echo "ERROR: ALREADY_EXISTS" >&2; exit 1; }
        labels="$(flag --labels "$@")"
        echo "${labels##*himmel-run=}" > "$vm" ;;
    vm-describe)
        [ -e "$vm" ] || absent
        case "$(flag --format "$@")" in
            *himmel-run*) cat "$vm" ;;
            *scheduling*) printf '%b\n' "${LIFETIME:-43200\tDELETE}" ;;
            *) echo RUNNING ;;
        esac ;;
    vm-delete) rm "$vm" ;;
    list) [ ! -e "$vm" ] || echo "$name" ;;
    ssh-first-up) printf '%s /run/himmel-worker/openrouter-key\nactive\n' "${KEY_MODE:-600}" ;;
esac
exit 0
STUB
chmod +x "$T/gcloud"

n=0
# shellcheck disable=SC2016  # expands in the child shell
sut() {
    n=$((n + 1))
    S="$T/case$n"
    mkdir -p "$S"
    echo labelled > "$S/vm_himmel-proofing-worker"
    echo labelled > "$S/sa_hw-himmel-proofing-worker"
    env -i PATH="$PATH" HOME="$T" TMPDIR="$T" GCLOUD="$T/gcloud" S="$S" GCP_WORKER_PROJECT=demo-proj-123 \
        POC_FIRST_UP_TRIES=2 POC_FIRST_UP_SLEEP=0 "$@" \
        bash -c 'echo $$ > "$S/pid"; exec bash "$0" "$S/scratch" station run' "$SUT" > "$S/out" 2>&1
    rc=$?
    log="$(cat "$S/log" 2> /dev/null)"
    out="$(cat "$S/out")"
    run="$(grep -m1 -oE 'himmel-mvm-[0-9]{8}-[0-9a-f]{4}' <<< "$log")"
}
has() { grep -qF -- "$2" <<< "$1"; }
count() { grep -cE -- "$1" <<< "$log"; }
phases() { grep -E '^PHASE [a-z-]+$' <<< "$out" | cut -d' ' -f2 | paste -sd, -; }
torn() { [ "$(grep -c '^TEARDOWN run=' <<< "$out")" = 1 ]; }
gone() { [ ! -e "$S/vm_$run" ] && [ ! -e "$S/sa_hw-$run" ]; }
empties() { has "$out" "EMPTY instances" && has "$out" "EMPTY disks" && has "$out" "EMPTY addresses"; }
untouched_default() { [ -e "$S/vm_himmel-proofing-worker" ] && [ -e "$S/sa_hw-himmel-proofing-worker" ] && ! grep -Eq 'instances [a-z-]+ himmel-proofing-worker|hw-himmel-proofing-worker' <<< "$log"; }

sut
[ "$rc" = 0 ] && [ -n "$run" ] && ok "a clean run exits 0 under a run-unique name" || bad "clean run rc=$rc out=$out"
create="$(grep -E "instances create $run " <<< "$log")"
[ "$(count 'instances create')" = 1 ] && has "$create" "--machine-type=n2-standard-4" && has "$create" "--enable-nested-virtualization" \
    && has "$create" "--max-run-duration=12h" && has "$create" "--instance-termination-action=DELETE" \
    && ok "one n2-standard-4 create with all three nested flags" || bad "create wrong: $create"
token="$(grep -oE 'himmel-run=[0-9a-f]{32}' <<< "$create" | cut -d= -f2)"
[ -n "$token" ] && has "$log" "--description=himmel-run=$token" && ok "the instance and its account carry one random run token" || bad "run token missing"
[ "$(phases)" = first-up,spike,poc ] && ok "the three phases run in order" || bad "phases: $(phases)"
[ "$(count "instances delete $run ")" = 1 ] && [ "$(count 'remove-iam-policy-binding')" = 1 ] && [ "$(count "service-accounts delete hw-$run@")" = 1 ] \
    && [ "$(count ' delete ')" = 2 ] && torn && gone && ok "one teardown of exactly the run's instance, binding and account" || bad "teardown wrong: $log"
empties && ok "the three empty-list checks are reported" || bad "no empty lists: $out"
untouched_default && ok "the default-name worker gets no call that changes it" || bad "default worker touched: $log"
cmp -s <(grep -E '^(PHASE|TEARDOWN|EMPTY)' <<< "$out") <(grep -E '^(PHASE|TEARDOWN|EMPTY)' "$S/scratch/station.log") \
    && has "$(cat "$S/scratch/station.log")" "600 /run/himmel-worker/openrouter-key" && ok "the station log holds the transcript" || bad "station log incomplete"

for spec in "ssh-first-up first-up" "ssh-spike first-up,spike" "ssh-poc first-up,spike,poc"; do
    read -r at want <<< "$spec"
    sut FAIL_AT="$at"
    [ "$rc" = 1 ] && [ "$(phases)" = "$want" ] && torn && gone && empties && [ "$(count ' delete ')" = 2 ] \
        && ok "a failure at $at runs no later phase and tears down once" || bad "$at failure: rc=$rc phases=$(phases) out=$out"
done
sut KEY_MODE=644
[ "$rc" = 1 ] && [ "$(phases)" = first-up ] && gone && ok "a key file that is not mode 0600 fails first-up" || bad "mode 644 passed first-up (rc=$rc)"
sut LIFETIME='43200\tSTOP'
[ "$rc" = 1 ] && [ "$(phases)" = first-up ] && gone && ok "a missing lifetime flag fails first-up" || bad "lifetime STOP passed first-up (rc=$rc)"

sut SIGNAL_AT=ssh-poc
grep -E 'instances delete|^FINISHED' <<< "$log" | head -1 | grep -q 'instances delete' && early=1 || early=0
[ "$rc" = 143 ] && [ "$(phases)" = first-up,spike,poc ] && torn && gone && [ "$(count ' delete ')" = 2 ] && [ "$early" = 1 ] \
    && ok "SIGTERM mid-poc tears down once, without waiting for the phase" || bad "SIGTERM mid-poc: rc=$rc early=$early log=$log"
sleep 2

sut FAIL_AT=bind
[ "$rc" = 1 ] && [ -z "$(phases)" ] && torn && gone && [ "$(count 'instances create')" = 0 ] && [ "$(count 'service-accounts delete')" = 1 ] \
    && ok "a failed bind removes the account" || bad "failed bind: rc=$rc log=$log"
sut FAIL_AT=vm-create
[ "$rc" = 1 ] && [ -z "$(phases)" ] && torn && gone && [ "$(count 'remove-iam-policy-binding')" = 1 ] && [ "$(count 'service-accounts delete')" = 1 ] \
    && ok "a failed instance create removes the binding and the account" || bad "failed create: rc=$rc log=$log"
sut SIGNAL_AT=vm-create
[ "$rc" = 143 ] && [ -z "$(phases)" ] && torn && gone && [ "$(count "instances delete $run ")" = 1 ] \
    && ok "an interrupt during up removes what exists" || bad "interrupt during up: rc=$rc log=$log"

foreign() {
    sut FOREIGN_KIND="$1" FOREIGN_AT="$2"
    [ "$rc" = 1 ] && [ -z "$(phases)" ] && torn && untouched_default
}
foreign vm vm-describe && [ -e "$S/vm_$run" ] && [ "$(count 'add-iam-policy-binding|remove-iam-policy-binding| delete |service-accounts create')" = 0 ] \
    && ok "a foreign instance present before the run is left alone" || bad "foreign instance before: rc=$rc log=$log"
foreign sa vm-describe && [ -e "$S/sa_hw-$run" ] && [ "$(count 'add-iam-policy-binding|remove-iam-policy-binding| delete |instances create')" = 0 ] \
    && ok "a foreign account present before the run is never bound, unbound or deleted" || bad "foreign account before: rc=$rc log=$log"
foreign sa sa-create && [ -e "$S/sa_hw-$run" ] && [ "$(count 'add-iam-policy-binding|remove-iam-policy-binding| delete |instances create')" = 0 ] \
    && ok "a foreign account appearing mid-up is never bound, unbound or deleted" || bad "foreign account mid-up: rc=$rc log=$log"
foreign vm vm-create && [ -e "$S/vm_$run" ] && [ "$(count 'instances delete')" = 0 ] && [ ! -e "$S/sa_hw-$run" ] && has "$out" "TEARDOWN FAIL" \
    && ok "a foreign instance appearing mid-up is never deleted; the run's account is" || bad "foreign instance mid-up: rc=$rc log=$log"

sut FAIL_AT=vm-delete
[ "$rc" = 1 ] && has "$out" "TEARDOWN FAIL" && [ ! -e "$S/sa_hw-$run" ] && ! has "$out" "EMPTY instances" \
    && ok "a failed delete fails the run and still revokes the key access" || bad "failed delete: rc=$rc out=$out"
sut FAIL_AT=list
[ "$rc" = 1 ] && has "$out" "TEARDOWN FAIL" && ! has "$out" "EMPTY instances" && ok "a failed list is never reported empty" || bad "failed list: rc=$rc out=$out"

env -i PATH="$PATH" HOME="$T" GCLOUD="$T/gcloud" S="$T" bash "$SUT" "$T/nop" station run > "$T/out" 2>&1
[ $? = 2 ] && [ ! -e "$T/log" ] && ok "a run without a project exits 2 before any gcloud call" || bad "no-project run reached gcloud"
env -i PATH="$PATH" HOME="$T" bash "$SUT" "$T/nop" station frob > "$T/out" 2>&1
[ $? = 2 ] && ok "an unknown verb exits 2" || bad "unknown verb accepted"

if command -v shellcheck > /dev/null 2>&1; then
    shellcheck -x "$SUT" > "$T/sc.out" 2>&1 && ok "shellcheck clean" || { bad "shellcheck findings"; cat "$T/sc.out" >&2; }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]

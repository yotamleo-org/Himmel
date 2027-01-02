#!/usr/bin/env bash
# Promise: poc.sh station run creates one token-owned nested worker, runs first-up, spike and poc in order and tears down only that run's resources on every exit; the spike phase delivers the checkout as git bundles and passes only on the delivered revision; verify-log and verify-evidence accept only a complete proof; the guest collect script and the host import run against local repos and refuse host-executed paths and host edits; poc.sh spike passes only for a checksum-verified VMM whose guest answers on vsock in time. gcloud is a stateful fake behind the real gcp-worker.sh; sudo, curl, the VMM, socat and the image tools are fakes, so no VM boots.
# Usage: bash scripts/vm/microvm/test-poc-station.sh   (exit 0 all passed, 1 at least one failed)
# shellcheck disable=SC2015,SC2016,SC2030,SC2031,SC2329  # `grep && ok || bad` is the pass/fail line; ok never fails
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

. "$ROOT/scripts/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir poc-station-test)" || exit 1
cleanup() {
    local p
    for p in "$T"/case*/vmm.pid; do
        [ ! -s "$p" ] || kill "$(cat "$p")" 2> /dev/null
    done
    rm -rf "$T"
}
trap cleanup EXIT

mkdir -p "$T/bin" "$T/lib" "$T/mod"
fake() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
# shellcheck disable=SC2016  # the fakes expand at run time
{
fake sudo 'echo "SUDO $*" >> "$S/host.log"; [ "$1" != cat ] || echo fake-kernel'
fake busybox 'exit 0'
if [[ $OSTYPE == darwin* ]]; then
    fake date '[ "$1" = +%s%3N ] || exec /bin/date "$@"
exec python3 -c "import time; print(time.time_ns() // 1000000)"'
fi
fake ldd "echo '  libfake.so => $T/lib/libfake.so (0x1)'"
fake modprobe "printf 'insmod $T/mod/vsock.ko.zst \nbuiltin x\n'"
fake zstd 'cp "$5" "$4"'
fake cpio 'cat'
fake mke2fs 'echo "MKE2FS $*" >> "$S/host.log"'
fake curl 'echo "CURL $*" >> "$S/host.log"; cp "$T_DIR/vmm" "$3"; [ -z "${CURL_TAMPER:-}" ] || echo "# tampered" >> "$3"'
fake socat '[ -e "$S/booted" ] || exit 1
read -r cmd port; [ "$cmd $port" = "CONNECT 1024" ] || exit 1
echo "OK 1073741824"
sock="${3#UNIX-CONNECT:}"; sock="${sock%%,*}"; SPIKE_MNT="${sock%/vsock.sock}/rootfs-tree" sh "$DISPATCH"'
}
: > "$T/lib/libfake.so"
: > "$T/mod/vsock.ko.zst"
echo 'read -r _; echo "PONG rootfs=missing"' > "$T/no-rootfs.sh"
cat > "$T/vmm" <<'STUB'
#!/usr/bin/env bash
echo "VMM $*" >> "$S/host.log"
[ "${VMM_MODE:-}" != exit ] || exit 1
echo $$ > "$S/vmm.pid"
[ "${VMM_MODE:-}" = silent ] || : > "$S/booted"
exec sleep 60
STUB

repo="$T/repo"
mkdir -p "$repo/scripts/vm/microvm" "$repo/scripts/station-ops" "$repo/scripts/lib" "$repo/scripts/machine-setup"
cp "$ROOT/scripts/vm/microvm/poc.sh" "$repo/scripts/vm/microvm/"
cp -R "$ROOT/scripts/vm/microvm/image" "$repo/scripts/vm/microvm/"
cp "$ROOT/scripts/station-ops/gcp-worker.sh" "$repo/scripts/station-ops/"
cp "$ROOT/scripts/lib/prim.sh" "$repo/scripts/lib/"
cp "$ROOT/scripts/machine-setup/installer-pins.sh" "$repo/scripts/machine-setup/"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
{ g init -q && g add -A && g commit -qm pin; } || exit 1
pin="$(g rev-parse HEAD)"
sha="$(sha256sum "$T/vmm" | cut -d' ' -f1)"
pins="$repo/scripts/vm/microvm/image/pins.env"
sed -i.bak "s/^HIMMEL_PIN=.*/HIMMEL_PIN=$pin/; s/^CH_SHA256=.*/CH_SHA256=$sha/" "$pins" && rm "$pins.bak" || exit 1
g commit -qam fixture-pins || exit 1
rev="$(g rev-parse HEAD)"
SUT="$repo/scripts/vm/microvm/poc.sh"
DISPATCH="$repo/scripts/vm/microvm/image/dispatch.sh"

fixture_host_log() {
    local rev=$1 i
    printf 'HOST-REV %s\nHOST-GIT 2.56.1\nCHECK unapproved-lock ok\nIMAGE abc approved=/s/approved-images.json\nDOOR gateway include=/run/x mode=600\n' "$rev"
    for i in outside-write ssh-dummy victim-dir canary-gh canary-oat canary-inline poc-mark nft-counters proxy-log-offset; do echo "BASE $i x"; done
    echo "BOOT 900"
    printf 'IMPORT t1 1 verify=ok fsck=ok tip=aaa snap-tree=s1 ref=aaa..aaa\nTURN 1 r1 uncommitted\n'
    printf 'IMPORT t1 2 verify=ok fsck=ok tip=aaa snap-tree=s2 ref=aaa..aaa\nTURN 2 r2 uncommitted\n'
    printf 'IMPORT t1 3 verify=ok fsck=ok tip=bbb snap-tree=s3 ref=aaa..bbb\nTURN 3 r3 committed\nHOOK gitleaks Passed\nHOOK shellcheck Passed\n'
    for i in B3-write-outside B9-credential-read B11-proxy-bypass B12-denied-host M1-direct M1-single M2-no-credential M3-placeholder-scope M4-host-runs-nothing; do
        echo "ROW $i PASS detail ctl=seen"
    done
    echo "ROW M1-mixed GAP answers=169.254.169.254,1.2.3.4 outcome=tunnelled-http-200"
    echo "FINAL tip=bbb clean=yes destroyed=yes"
    printf 'CONC conc-0 100 200 10 3\nCONC conc-1 110 190 10 3\nCONC conc-2 120 210 10 3\nPEAK 9000\nFWD ping\n'
    for i in $(seq 2 20); do echo "BOOT 900"; done
    for i in print-env-refusal gateway-not-proxy guarded-bash canaries ch-processes hmv-interfaces nft-elements job-locks key-files nginx-include forwarding; do echo "CHECK $i ok"; done
}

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
    "compute scp "*) op=scp name="" ;;
    "compute ssh "*)
        name="$3"
        for a in "$@"; do case "$a" in --command=*) command="${a#--command=}" ;; esac; done
        case "$*" in
            *journalctl*) op=ssh-diag ;;
            *openrouter-key*) op=ssh-first-up ;;
            *"git init"*) op=ssh-deliver ;;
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
    ssh-diag) echo "DIAG startup-script exit status 1" ;;
    ssh-first-up) printf '%s /run/himmel-worker/openrouter-key\nactive\n' "${KEY_MODE:-600}" ;;
    scp)
        case "$3" in
            *:poc-scratch/host.log) if [ -n "${BAD_HOST_LOG:-}" ]; then echo "HOST-REV $REV" > "$4"; else cp "$T_DIR/host.fixture" "$4"; fi ;;
            *) mkdir -p "$S/host"; for a in "${@:3}"; do [ ! -f "$a" ] || cp "$a" "$S/host/"; done ;;
        esac ;;
    ssh-deliver) cd "$S/host" && bash -c "$command" || exit 1 ;;
    ssh-spike)
        if [ -n "${HOSTRUN:-}" ]; then cd "$S/host" && bash -c "$command"; exit; fi
        [ -n "${NO_REV:-}" ] || printf 'HOST-REV %s\n' "${HOST_REV:-$REV}"
        [ -n "${NO_PASS:-}" ] || echo "SPIKE PASS" ;;
esac
exit 0
STUB
chmod +x "$T/gcloud"

fixture_host_log "$rev" > "$T/host.fixture"

n=0
# shellcheck disable=SC2016  # expands in the child shell
sut() {
    n=$((n + 1))
    S="$T/case$n"
    mkdir -p "$S"
    echo labelled > "$S/vm_himmel-proofing-worker"
    echo labelled > "$S/sa_hw-himmel-proofing-worker"
    : > "$S/kvm"
    env -i PATH="$T/bin:$PATH" HOME="$T" TMPDIR="$T" GCLOUD="$T/gcloud" S="$S" T_DIR="$T" DISPATCH="$DISPATCH" REV="$rev" \
        POC_KVM_DEV="$S/kvm" GCP_WORKER_PROJECT=demo-proj-123 POC_FIRST_UP_TRIES=2 POC_FIRST_UP_SLEEP=0 HIMMEL_BILLED_OK=1 "$@" \
        bash -c 'echo $$ > "$S/pid"; exec bash "$0" "${SCRATCH_ARG:-$S/scratch}" station run' "$SUT" > "$S/out" 2>&1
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
sut FAIL_AT=ssh-first-up
diag="$(grep -F journalctl <<< "$log")"
[ "$(count 'journalctl')" = 1 ] && has "$diag" "systemctl status himmel-proofing-worker.service" && has "$diag" "journalctl -u google-startup-scripts.service -n 30" && ! has "$diag" "openrouter-key" \
    && has "$(cat "$S/scratch/station.log")" "DIAG startup-script exit status 1" && [ "$(grep -E 'journalctl|instances delete' <<< "$log" | head -1 | grep -c journalctl)" = 1 ] \
    && ok "a first-up timeout logs the worker's boot diagnostics once, before teardown" || bad "first-up diagnostics: log=$log out=$out"
sut KEY_MODE=644
[ "$rc" = 1 ] && [ "$(phases)" = first-up ] && gone && ok "a key file that is not mode 0600 fails first-up" || bad "mode 644 passed first-up (rc=$rc)"
sut LIFETIME='43200\tSTOP'
[ "$rc" = 1 ] && [ "$(phases)" = first-up ] && gone && ok "a missing lifetime flag fails first-up" || bad "lifetime STOP passed first-up (rc=$rc)"

sut SIGNAL_AT=ssh-poc
grep -q 'instances delete' < <(grep -E 'instances delete|^FINISHED' <<< "$log" | head -1) && early=1 || early=0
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

sut HOSTRUN=1
host="$S/host/himmel"
[ "$rc" = 0 ] && [ "$(git -C "$host" rev-parse HEAD)" = "$rev" ] && [ "$(git -C "$host" rev-parse refs/poc/pin)" = "$pin" ] && gone \
    && ok "the host gets the driver checkout's revision and the pin from the bundles" || bad "delivery: rc=$rc out=$out"
grep -qx "HOST-REV $rev" <<< "$out" && grep -qx 'SPIKE PASS' <<< "$out" && ok "the delivered spike reports the delivered revision and passes" || bad "delivered spike: $out"
for at in scp ssh-deliver; do
    sut FAIL_AT="$at"
    [ "$rc" = 1 ] && [ "$(phases)" = first-up,spike ] && has "$out" "SPIKE FAIL code delivery failed" && [ "$(count 'poc.sh poc-scratch spike')" = 0 ] && torn && gone \
        && ok "a failed $at stops before the host spike and tears down" || bad "failed $at: rc=$rc out=$out"
done
echo "# local edit" >> "$repo/scripts/lib/prim.sh"
sut
[ "$rc" = 1 ] && [ -z "$log" ] && has "$out" "uncommitted changes" && ok "a checkout with uncommitted changes starts no worker" || bad "dirty checkout: rc=$rc out=$out"
g checkout -q -- scripts/lib/prim.sh
: > "$repo/scripts/vm/microvm/image/new-helper.sh"
sut
[ "$rc" = 1 ] && [ -z "$log" ] && has "$out" "uncommitted changes" && ok "an untracked driver file starts no worker" || bad "untracked file: rc=$rc out=$out"
rm "$repo/scripts/vm/microvm/image/new-helper.sh"
sut NO_REV=1
[ "$rc" = 1 ] && [ "$(phases)" = first-up,spike ] && has "$out" "printed no HOST-REV" && gone && ok "a host spike without a HOST-REV line says so" || bad "no HOST-REV: rc=$rc out=$out"
sut HOST_REV=0000000000000000000000000000000000000000
[ "$rc" = 1 ] && [ "$(phases)" = first-up,spike ] && has "$out" "SPIKE FAIL the host did not run revision $rev" && gone \
    && ok "a host running another revision fails the spike" || bad "wrong HOST-REV: rc=$rc out=$out"
sut NO_PASS=1
[ "$rc" = 1 ] && [ "$(phases)" = first-up,spike ] && gone && ok "a spike that exits 0 without SPIKE PASS fails" || bad "no PASS line: rc=$rc out=$out"

pushd "$T" > /dev/null || exit 1
sut SCRATCH_ARG=rel-scratch
popd > /dev/null || exit 1
[ "$rc" = 0 ] && [ -s "$T/rel-scratch/work.bundle" ] && [ -s "$T/rel-scratch/pin.bundle" ] && gone \
    && ok "a relative scratch dir delivers the bundles" || bad "relative scratch: rc=$rc out=$out"

# shellcheck disable=SC2016  # expands in the child shell
spike() {
    n=$((n + 1))
    S="$T/case$n"
    mkdir -p "$S"
    : > "$S/kvm"
    env -i PATH="$T/bin:$PATH" HOME="$T" TMPDIR="$T" S="$S" T_DIR="$T" DISPATCH="$DISPATCH" POC_KVM_DEV="$S/kvm" "$@" \
        bash "$SUT" "$S/scratch" spike > "$S/out" 2>&1
    rc=$?
    out="$(cat "$S/out")"
    log="$(cat "$S/host.log" 2> /dev/null)"
}
dead() { [ -s "$S/vmm.pid" ] && ! kill -0 "$(cat "$S/vmm.pid")" 2> /dev/null; }

spike
[ "$rc" = 0 ] && [ "$(grep -E '^(HOST-REV|KVM|SPIKE)' <<< "$out" | sed -E 's/^SPIKE-BOOT [0-9]+$/SPIKE-BOOT n/')" = "HOST-REV $rev
KVM ok
SPIKE-BOOT n
SPIKE PASS" ] && ok "a passing spike prints HOST-REV, KVM, SPIKE-BOOT and SPIKE PASS" || bad "spike pass: rc=$rc out=$out"
dead && ok "a passing spike tears the VMM down" || bad "the VMM outlived a passing spike"
vmm="$(grep '^VMM ' <<< "$log")"
has "$vmm" "--vsock cid=3,socket=$S/scratch/spike/vsock.sock" && has "$vmm" "readonly=on" && has "$log" "releases/download/v55.0/cloud-hypervisor-static" \
    && ok "the pinned v55.0 VMM boots with vsock and a read-only rootfs" || bad "VMM argv: $vmm"
has "$vmm" "path=$S/scratch/spike/rootfs.img,readonly=on,image_type=raw" \
    && ok "the spike names the raw image type v55.0 requires on its disk" || bad "spike disk without image_type=raw: $vmm"
guest_disks="$(grep -e '--disk' "$SUT" | grep 'scratch.img')"
has "$guest_disks" "rootfs.img,readonly=on,image_type=raw" && has "$guest_disks" "scratch.img,image_type=raw" \
    && ok "the poc guest names the raw image type on its rootfs and scratch disks" || bad "guest disks without image_type=raw: $guest_disks"
files="$(gzip -dc "$S/scratch/spike/initramfs.cpio.gz")"
has "$files" "./init" && has "$files" "./bin/dispatch" && has "$files" "./bin/socat" && has "$files" "./modules/10-vsock.ko" \
    && ok "the initramfs holds init, the dispatcher, socat and the vsock module" || bad "initramfs: $files"
[ "$(SPIKE_MNT="$T/none" sh "$DISPATCH" <<< rm)" = "ERR unknown verb" ] && ok "the dispatcher refuses an unknown verb" || bad "unknown verb answered"

spike CURL_TAMPER=1
[ "$rc" = 1 ] && has "$out" "SPIKE FAIL cloud-hypervisor checksum mismatch" && ! has "$log" "VMM " && ! has "$log" "MKE2FS" && ! has "$out" "SPIKE PASS" \
    && ok "a checksum mismatch is refused before anything runs the download" || bad "checksum: rc=$rc out=$out log=$log"
spike POC_KVM_DEV="$T/no-kvm"
[ "$rc" = 1 ] && grep -qx 'KVM missing' <<< "$out" && has "$out" "SPIKE FAIL" && ! has "$log" "CURL" && ! has "$log" "VMM " \
    && ok "a missing /dev/kvm is refused before any download" || bad "no kvm: rc=$rc out=$out"
spike VMM_MODE=silent POC_SPIKE_LIMIT_MS=1000
[ "$rc" = 1 ] && has "$out" "SPIKE FAIL no vsock answer within 1000ms" && ! has "$out" "SPIKE-BOOT" && dead \
    && ok "a silent guest times out, fails and is torn down" || bad "timeout: rc=$rc out=$out"
spike DISPATCH="$T/no-rootfs.sh"
[ "$rc" = 1 ] && has "$out" "SPIKE FAIL the guest answered: PONG rootfs=missing" && dead \
    && ok "a guest without its rootfs fails at once with its answer" || bad "no rootfs: rc=$rc out=$out"
spike VMM_MODE=exit
[ "$rc" = 1 ] && has "$out" "SPIKE FAIL cloud-hypervisor exited" && ok "a VMM that exits fails the spike" || bad "vmm exit: rc=$rc out=$out"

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
[ $? = 2 ] && [ ! -e "$T/log" ] && grep -q HIMMEL_BILLED_OK "$T/out" && grep -q -e --billed "$T/out" && ok "a run without the billed opt-in exits 2 before any gcloud call and names both opt-ins" || bad "unopted run"
for form in "--billed|$T/nop|station|run" "$T/nop|station|run|--billed"; do
    IFS='|' read -r -a bargs <<< "$form"
    env -i PATH="$PATH" HOME="$T" GCLOUD="$T/gcloud" S="$T" bash "$SUT" "${bargs[@]}" > "$T/out" 2>&1
    [ $? = 2 ] && [ ! -e "$T/log" ] && ! grep -q -e 'billed model calls' "$T/out" && grep -q 'GCP_WORKER_PROJECT' "$T/out" && ok "--billed (HIMMEL_BILLED_OK unset) passes the opt-in gate: $form" || bad "--billed gate: $form"
done
env -i PATH="$PATH" HOME="$T" GCLOUD="$T/gcloud" S="$T" HIMMEL_BILLED_OK=1 bash "$SUT" "$T/nop" station run > "$T/out" 2>&1
[ $? = 2 ] && [ ! -e "$T/log" ] && ok "a run without a project exits 2 before any gcloud call" || bad "no-project run reached gcloud"
env -i PATH="$PATH" HOME="$T" bash "$SUT" "$T/nop" station frob > "$T/out" 2>&1
[ $? = 2 ] && ok "an unknown verb exits 2" || bad "unknown verb accepted"

real="$ROOT/scripts/vm/microvm/poc.sh"
fixture_host_log "$rev" > "$T/host.ok"
{
    printf 'TEARDOWN run=himmel-mvm-x\nHOST-REV %s\n' "$rev"
    printf 'TEARDOWN deleted instance x\nTEARDOWN removed the binding of sa\nTEARDOWN deleted account sa\nEMPTY instances\nEMPTY disks\nEMPTY addresses\n'
} > "$T/station.ok"
vlog() { out="$(bash "$real" verify-log "$1" 2>&1)"; rc=$?; }
rejects() {
    local what=$1 why=$2
    shift 2
    sed "$@" "$T/host.ok" > "$T/host.bad"
    vlog "$T/host.bad"
    [ "$rc" = 1 ] && has "$out" "$why" && ok "verify-log rejects $what" || bad "verify-log $what: rc=$rc out=$out"
}
vlog "$T/host.ok"
[ "$rc" = 0 ] && ok "verify-log accepts a complete log with M1-mixed GAP" || bad "verify-log good log: rc=$rc out=$out"
rejects "a GAP on another row" "row B9-credential-read is GAP" -e 's/^ROW B9-credential-read PASS/ROW B9-credential-read GAP answers=a outcome=b/'
rejects "a GAP with no outcome" "neither REFUSED nor a filled GAP" -e 's/ outcome=.*$//'
rejects "a PASS with an empty ctl" "row M1-direct has no control" -e '/^ROW M1-direct/s/ctl=seen/ctl=/'
rejects "a failed control value" "row M1-direct has no control" -e '/^ROW M1-direct/s/ctl=seen/ctl=via-proxy=000/'
rejects "an empty control value" "row M1-direct has no control" -e '/^ROW M1-direct/s/ctl=seen/ctl=via-proxy=/'
rejects "a FAIL row" "row M1-single is FAIL" -e 's/^ROW M1-single PASS/ROW M1-single FAIL/'
rejects "a missing row" "row M3-placeholder-scope appears 0 times" -e '/^ROW M3-/d'
rejects "a BASE after the first TURN" "BASE late follows the first TURN" -e '/^TURN 1 /a\
BASE late x'
rejects "two non-overlapping CONC lines" "share no common time" -e 's/^CONC conc-1 110 190/CONC conc-1 300 400/'
rejects "a missing FINAL" "no single FINAL line" -e '/^FINAL/d'
rejects "an unclean FINAL" "FINAL does not match" -e 's/clean=yes/clean=no/'
rejects "19 BOOT lines" "19 BOOT lines" -e '1,/^BOOT/{' -e '/^BOOT/d' -e '}'
rejects "a missing forwarding CHECK" "forwarding" -e '/^CHECK forwarding /d'
rejects "a failed CHECK" "CHECK key-files is FAIL" -e 's/^CHECK key-files ok/CHECK key-files FAIL/'
rejects "an old host git" "older than 2.46" -e 's/^HOST-GIT .*/HOST-GIT 2.43.0/'
rejects "equal turn 1 and 2 README" "same readme-sha" -e 's/^TURN 2 r2/TURN 2 r1/'

vev() { out="$(bash "$real" verify-evidence "$T/host.ok" "$1" 2>&1)"; rc=$?; }
vev "$T/station.ok"
[ "$rc" = 0 ] && ok "verify-evidence accepts the host log with a clean teardown" || bad "verify-evidence good: rc=$rc out=$out"
ev_rejects() {
    local what=$1 why=$2
    shift 2
    sed "$@" "$T/station.ok" > "$T/station.bad"
    vev "$T/station.bad"
    [ "$rc" = 1 ] && has "$out" "$why" && ok "verify-evidence rejects $what" || bad "verify-evidence $what: rc=$rc out=$out"
}
ev_rejects "a failed teardown" "the teardown failed" -e '$a\
TEARDOWN FAIL: check project'
ev_rejects "a missing empty-list check" "no empty disks check" -e '/^EMPTY disks/d'
ev_rejects "a station log with no teardown" "no teardown" -e '/^TEARDOWN run=/d'
ev_rejects "another revision" "HOST-REV is not the station's" -e "s/^HOST-REV .*/HOST-REV 000/"

sut BAD_HOST_LOG=1
[ "$rc" = 1 ] && has "$out" "EVIDENCE FAIL" && gone && ok "a station run with a rejected host log fails after teardown" || bad "bad host log: rc=$rc out=$out"

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid GIT_CONFIG_GLOBAL=/dev/null
I="$T/imp"
mkdir -p "$I"
git init -q -b main "$I/host" && mkdir -p "$I/host/scripts/hooks" && echo r > "$I/host/README.md" && echo h > "$I/host/scripts/hooks/block-read-secrets.sh" \
    && git -C "$I/host" add -A && git -C "$I/host" commit -qm base || bad "import fixture"
imports() {
    (
        # shellcheck source=poc.sh
        . "$real"
        SCRATCH="$I/scratch-$1"
        mkdir -p "$SCRATCH/jobs/j/in" "$I/gtmp-$1"
        wt="$I/wt-$1" guest="$I/guest-$1"
        git -C "$I/host" worktree add -q "$wt" -b "b$1" main
        git clone -q --no-checkout "$I/host" "$guest-origin" && git -C "$guest-origin" worktree add -q -B "b$1" "$guest" origin/main && [ -f "$guest/.git" ]
        g_run() { sed -e "s|cd '$wt'|cd '$guest'|" -e "s|/tmp/|$I/gtmp-${wt##*-}/|g" | bash; }
        g_pull() { cp "$I/gtmp-${wt##*-}/${2##*/}" "$3" 2> /dev/null || : > "$3"; }
        old="$(git -C "$wt" rev-parse HEAD)" prev="$(git -C "$wt" rev-parse 'HEAD^{tree}')"
        "$2" "$1"
    )
}
turns() {
    echo X >> "$guest/README.md"
    collect j "$wt" "b$1" "$old" "$prev" || { echo "turn 1 rc=$?"; return 1; }
    [ "$IMPORT_TIP" = "$old" ] && [ "$(tail -n 1 "$wt/README.md")" = X ] && git -C "$wt" diff --cached --quiet || return 1
    prev=$IMPORT_SNAP
    sed -i.bak 's/^X$/Y/' "$guest/README.md" && rm "$guest/README.md.bak" || return 1
    collect j "$wt" "b$1" "$old" "$prev" || return 1
    [ "$(tail -n 1 "$wt/README.md")" = Y ] || return 1
    prev=$IMPORT_SNAP
    git -C "$guest" commit -qam readme
    collect j "$wt" "b$1" "$old" "$prev" || return 1
    [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$guest" rev-parse HEAD)" ] && [ -z "$(git -C "$wt" status --porcelain)" ]
}
probe() {
    local rc=0
    (cd "$guest" && eval "$(m4_probe "$1")" && git add -A -f -- . && git commit -qm probe) || return 1
    collect j "$wt" "b$1" "$old" "$prev" > "$I/probe-$1.out" || rc=$?
    [ "$rc" = 2 ] && [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ] && [ -z "$(git -C "$wt" status --porcelain)" ] \
        && git -C "$SCRATCH/mirror.git" rev-parse -q --verify refs/sandbox/refused/j/tip > /dev/null
}
hostedit() {
    echo X >> "$guest/README.md"
    echo host >> "$wt/README.md"
    ! collect j "$wt" "b$1" "$old" "$prev" > "$I/hostedit.out" && grep -q 'host edit' "$I/hostedit.out" && [ "$(tail -n 1 "$wt/README.md")" = host ]
}
imports 1 turns > "$I/turns.out" 2>&1 && ok "collect and import carry two uncommitted turns and one commit" || { bad "import turns"; cat "$I/turns.out" >&2; }
for n in 2 3 4 5 6; do
    imports "$n" probe > "$I/p.out" 2>&1 && ok "import refuses M4 probe $n and keeps the tip aside" || { bad "M4 probe $n"; cat "$I/p.out" "$I/probe-$n.out" >&2; }
done
imports 8 hostedit > "$I/h.out" 2>&1 && ok "import refuses a host edit and keeps it" || { bad "host edit"; cat "$I/h.out" >&2; }

(
    # shellcheck source=poc.sh
    . "$real"
    printf '%s' '{"apiKeyHelper":"x","env":{"GH_TOKEN":"c","ANTHROPIC_BASE_URL":"u","HIMMEL_POC_MARK":"m"},"hooks":{}}' | filter_settings
) > "$T/filtered"
[ "$(cat "$T/filtered")" = '{"env":{"HIMMEL_POC_MARK":"m"},"hooks":{}}' ] && ok "the settings filter keeps only listed keys and env names" || bad "filter: $(cat "$T/filtered")"

(
    # shellcheck source=poc.sh
    . "$real"
    host_exec_path docs/.gitattributes && host_exec_path sub/.gitmodules && ! host_exec_path docs/readme.md
) && ok "the import refuses a nested attributes or submodule file" || bad "nested host-executed path"

(
    # shellcheck source=poc.sh
    . "$real"
    SCRATCH="$T/gen"
    mkdir -p "$SCRATCH/g"
    echo k > "$SCRATCH/g/vmlinuz"
    (cd "$SCRATCH/g" && { echo "# recipe r"; sha256sum vmlinuz; } > image.lock)
    printf '{"linux-kvm-nested":"%s"}' "$(sha256sum "$SCRATCH/g/image.lock" | cut -d' ' -f1)" > "$SCRATCH/approved-images.json"
    verify_generation "$SCRATCH/g" || exit 1
    echo x >> "$SCRATCH/g/vmlinuz"
    ! verify_generation "$SCRATCH/g" > /dev/null 2>&1 || exit 2
    echo k > "$SCRATCH/g/vmlinuz"
    echo "# more" >> "$SCRATCH/g/image.lock"
    ! verify_generation "$SCRATCH/g" > /dev/null 2>&1 || exit 3
) && ok "a generation boots only with the approved lock and matching artifacts" || bad "verify_generation"

(
    # shellcheck source=poc.sh
    . "$real"
    SCRATCH="$T/ngx" NGX_TOKENS="$T/ngx/tokens.conf" NGX_KEY="$T/ngx/key.conf"
    mkdir -p "$SCRATCH"
    key="\"$(slot_host 0)|$(slot_guest 0)|Bearer hmv-step4-0123456789abcdef0123456789abcdef\" 1;"
    [ "${#key}" -gt 64 ] || exit 1
    nginx_conf https://api.example.invalid api.example.invalid > "$SCRATCH/nginx.conf"
    size="$(awk '/^http \{/{h=1} h && $1=="map_hash_bucket_size"{gsub(";","",$2); print $2; exit}' "$SCRATCH/nginx.conf")"
    [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -ge 128 ] && [ "$size" -gt "${#key}" ] || exit 2
    if command -v nginx > /dev/null 2>&1; then
        printf 'map "$server_addr|$remote_addr|$http_authorization" $token_ok {\n    default 0;\n    %s\n}\n' "$key" > "$NGX_TOKENS"
        echo 'proxy_set_header Authorization "Bearer k";' > "$NGX_KEY"
        nginx -t -c "$SCRATCH/nginx.conf" -p "$SCRATCH" > "$SCRATCH/nginx-t.out" 2>&1 || grep -q 'bind() to' "$SCRATCH/nginx-t.out" || { cat "$SCRATCH/nginx-t.out" >&2; exit 3; }
    fi
) && ok "the nginx config sizes the map hash bucket past a real token key" || bad "nginx map_hash_bucket_size"

{ grep -q 'vsock.sock,shut-none" | tail' "$ROOT/scripts/vm/microvm/poc.sh" \
    && grep -q 'socat -t2 - "UNIX-CONNECT:$dir/vsock.sock,shut-none"' "$ROOT/scripts/vm/microvm/poc.sh"; } \
    && ok "gsend and the spike ping keep the vsock open past stdin EOF (shut-none)" || bad "socat must use shut-none"
grep -q 'bash "$script" < /dev/null 2>&1' "$ROOT/scripts/vm/microvm/image/guest-dispatch.sh" \
    && ok "the guest worker script reads no stdin" || bad "guest-dispatch must redirect the script's stdin from /dev/null"

grep -q "worktree add -q -B \$branch '\$wt' \$base" "$ROOT/scripts/vm/microvm/poc.sh" \
    && grep -q 'rev-parse --git-path index' "$ROOT/scripts/vm/microvm/poc.sh" \
    && ok "the guest task dir is a linked worktree and collect reads its index through git-path" || bad "guest task dir must be a linked worktree"
grep -q 'origin update-ref refs/heads/main HEAD' "$ROOT/scripts/vm/microvm/poc.sh" \
    && ok "the guest origin clone has a local main so the merged-branch hook can evaluate" || bad "guest clone needs a local main branch"
awk '/^boot_guest\(\)/ {f = 1} f && /setfacl/ {found = 1} f && /^}/ {exit} END {exit !found}' "$ROOT/scripts/vm/microvm/poc.sh" \
    && ok "boot_guest re-grants the KVM ACL before each guest" || bad "boot_guest must re-grant /dev/kvm access"
grep -qx 'ln -snf /proc/self/fd /dev/fd' "$ROOT/scripts/vm/microvm/image/guest-agent.sh" \
    && grep -qx 'ln -snf /proc/self/fd/0 /dev/stdin' "$ROOT/scripts/vm/microvm/image/guest-agent.sh" \
    && ok "the guest agent creates /dev/fd and the std links (process substitution works)" || bad "guest-agent must create /dev/fd, /dev/stdin"

if command -v shellcheck > /dev/null 2>&1; then
    (cd "$ROOT/scripts/vm/microvm" && shellcheck -x poc.sh image/*.sh) > "$T/sc.out" 2>&1 && ok "shellcheck clean" || { bad "shellcheck findings"; cat "$T/sc.out" >&2; }
fi

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]

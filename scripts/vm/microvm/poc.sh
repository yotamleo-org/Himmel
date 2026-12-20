#!/usr/bin/env bash
# poc.sh -- the microVM proof: the station driver (one nested GCP worker per run, removed by the run token on every exit) and the host spike.
# Usage: GCP_WORKER_PROJECT=<project> bash scripts/vm/microvm/poc.sh <scratch-dir> station run (exit 0 passed and torn down, 1 failed, 2 usage, 129/130/143 interrupted); on the GCP host only, poc.sh <scratch-dir> spike boots one guest and exits 0 only on SPIKE PASS
# standalone-cli: operator — run by hand for the live microVM proof
set -uo pipefail

GCLOUD="${GCLOUD:-gcloud}"
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER="$HERE/../../station-ops/gcp-worker.sh"
PROJECT="${GCP_WORKER_PROJECT:-}"
ZONE="${GCP_WORKER_ZONE:-us-central1-a}"
SECRET="${GCP_WORKER_SECRET:-himmel-openrouter-key}"
TRIES="${POC_FIRST_UP_TRIES:-60}"
PAUSE="${POC_FIRST_UP_SLEEP:-15}"
KVM_DEV="${POC_KVM_DEV:-/dev/kvm}"
SPIKE_LIMIT_MS="${POC_SPIKE_LIMIT_MS:-30000}"
CHILD=""
VMM=""

die() { echo "poc: $1" >&2; exit "${2:-1}"; }
say() { printf '%s\n' "$*" | tee -a "$LOG"; }
random_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

look() {
    LOOK="$("$GCLOUD" "$@" 2> "$SCRATCH/gcloud.err")" && return 0
    ! grep -Eq 'NOT_FOUND|was not found|does not exist' "$SCRATCH/gcloud.err" || return 1
    say "$(< "$SCRATCH/gcloud.err")"
    return 2
}

step() {
    local what=$1 out
    shift
    if out="$("$GCLOUD" "$@" 2>&1)"; then say "TEARDOWN $what"; return 0; fi
    ! grep -Eq 'NOT_FOUND|[Nn]ot found|does not exist' <<< "$out" || return 0
    say "$out"
    say "TEARDOWN could not: $what"
    return 1
}

remove_instance() {
    look compute instances describe "$RUN" --project="$PROJECT" --zone="$ZONE" --format='value(labels.himmel-run)'
    case $? in 1) return 0 ;; 2) return 1 ;; esac
    [ "$LOOK" = "$TOKEN" ] || { say "TEARDOWN left instance $RUN: it does not carry this run's token"; return 0; }
    step "deleted instance $RUN" compute instances delete "$RUN" --project="$PROJECT" --zone="$ZONE" --quiet
}

remove_account() {
    local rc=0
    look iam service-accounts describe "$SA" --project="$PROJECT" --format='value(description)'
    case $? in 1) return 0 ;; 2) return 1 ;; esac
    [ "$LOOK" = "himmel-run=$TOKEN" ] || { say "TEARDOWN left account $SA: it does not carry this run's token"; return 0; }
    step "removed the binding of $SA" secrets remove-iam-policy-binding "$SECRET" --project="$PROJECT" --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor || rc=1
    step "deleted account $SA" iam service-accounts delete "$SA" --project="$PROJECT" --quiet || rc=1
    return "$rc"
}

check_empty() {
    local out
    out="$("$GCLOUD" compute "$1" list --project="$PROJECT" --filter="name=$RUN" --format='value(name)' 2> "$SCRATCH/gcloud.err")" \
        || { say "$(< "$SCRATCH/gcloud.err")"; say "TEARDOWN could not: list $1"; return 1; }
    [ -z "$out" ] || { say "TEARDOWN $1 still lists $out"; return 1; }
    say "EMPTY $1"
}

teardown() {
    local rc=$? bad=0 kind
    trap '' INT TERM HUP
    [ -z "$CHILD" ] || kill "$CHILD" 2> /dev/null
    say "TEARDOWN run=$RUN"
    remove_instance || bad=1
    remove_account || bad=1
    for kind in instances disks addresses; do
        check_empty "$kind" || bad=1
    done
    if [ "$bad" -eq 1 ]; then
        say "TEARDOWN FAIL: check project $PROJECT for $RUN and $SA"
        [ "$rc" -ne 0 ] || rc=1
    fi
    exit "$rc"
}

on_host() {
    "$GCLOUD" compute ssh "$RUN" --project="$PROJECT" --zone="$ZONE" --quiet --command="$1"
}

phase_first_up() {
    local i out seconds="" action=""
    for ((i = 1; ; i++)); do
        out="$(on_host 'sudo stat -c "%a %n" /run/himmel-worker/openrouter-key && sudo systemctl is-active himmel-proofing-worker.service' 2>&1)" && break # gnu-ok: the command runs on the Ubuntu VM
        [ "$i" -lt "$TRIES" ] || { echo "$out"; echo "FIRST-UP FAIL the key file or the worker service never came up"; return 1; }
        sleep "$PAUSE"
    done
    echo "$out"
    grep -qx '600 /run/himmel-worker/openrouter-key' <<< "$out" || { echo "FIRST-UP FAIL the key file is not mode 0600"; return 1; }
    out="$("$GCLOUD" compute instances describe "$RUN" --project="$PROJECT" --zone="$ZONE" --format='value(scheduling.maxRunDuration.seconds,scheduling.instanceTerminationAction)')" || return 1
    echo "LIFETIME $out"
    read -r seconds action <<< "$out"
    [ "$seconds" = 43200 ] && [ "$action" = DELETE ] || { echo "FIRST-UP FAIL the instance lacks a lifetime flag"; return 1; }
}

deliver() {
    local objects
    objects="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)/objects" || return 1
    git init -q --bare "$SCRATCH/pin.git" || return 1
    echo "$objects" > "$SCRATCH/pin.git/objects/info/alternates" || return 1
    git -C "$SCRATCH/pin.git" update-ref refs/heads/pin "$HIMMEL_PIN" || return 1
    git -C "$SCRATCH/pin.git" bundle create -q "$SCRATCH/pin.bundle" refs/heads/pin || return 1
    git -C "$HERE" bundle create -q "$SCRATCH/work.bundle" HEAD || return 1
    "$GCLOUD" compute scp "$SCRATCH/work.bundle" "$SCRATCH/pin.bundle" "$RUN:" --project="$PROJECT" --zone="$ZONE" --quiet || return 1
    on_host 'git init -q himmel && git -C himmel fetch -q ../work.bundle HEAD && git -C himmel checkout -q --detach FETCH_HEAD && git -C himmel fetch -q ../pin.bundle refs/heads/pin:refs/poc/pin'
}

phase_spike() {
    local out rc=0
    deliver || { echo "SPIKE FAIL code delivery failed"; return 1; }
    out="$(on_host 'bash himmel/scripts/vm/microvm/poc.sh poc-scratch spike' 2>&1)" || rc=$?
    echo "$out"
    grep -q '^HOST-REV ' <<< "$out" || { echo "SPIKE FAIL the host spike printed no HOST-REV (exit $rc)"; return 1; }
    grep -qx "HOST-REV $REV" <<< "$out" || { echo "SPIKE FAIL the host did not run revision $REV"; return 1; }
    [ "$rc" = 0 ] && grep -qx 'SPIKE PASS' <<< "$out"
}
phase_poc() { on_host 'bash himmel/scripts/vm/microvm/poc.sh poc-scratch all'; }

spike_down() {
    [ -z "$VMM" ] || { kill -KILL "$VMM" 2> /dev/null; wait "$VMM" 2> /dev/null; }
    VMM=""
}

spike_fail() {
    [ ! -s "$SCRATCH/spike/serial.log" ] || tail -n 40 "$SCRATCH/spike/serial.log"
    echo "SPIKE FAIL $1"
    exit 1
}

host_spike() {
    local dir rev got start ms reply url
    rev="$(git -C "$HERE" rev-parse HEAD)" || spike_fail "cannot read the driver checkout's revision"
    echo "HOST-REV $rev"
    mkdir -p "$SCRATCH/spike" || spike_fail "cannot create $SCRATCH/spike"
    SCRATCH="$(CDPATH='' cd "$SCRATCH" && pwd)" || spike_fail "cannot enter $SCRATCH"
    dir="$SCRATCH/spike"
    rm -f "$dir/serial.log" "$dir/vsock.sock" "$dir/cloud-hypervisor"
    [ -e "$KVM_DEV" ] || { echo "KVM missing"; spike_fail "no $KVM_DEV"; }
    { sudo apt-get update -qq && sudo apt-get install -y -qq acl busybox-static cpio curl e2fsprogs socat zstd; } > "$dir/apt.log" 2>&1 \
        || { tail -n 20 "$dir/apt.log"; spike_fail "package install failed"; }
    [ -r "$KVM_DEV" ] && [ -w "$KVM_DEV" ] || sudo setfacl -m "u:$(id -un):rw" "$KVM_DEV"
    [ -r "$KVM_DEV" ] && [ -w "$KVM_DEV" ] || { echo "KVM missing"; spike_fail "cannot open $KVM_DEV"; }
    echo "KVM ok"
    url="https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$CH_VERSION/cloud-hypervisor-static"
    curl -fsSL -o "$dir/cloud-hypervisor" "$url" || spike_fail "cloud-hypervisor download failed"
    got="$(sha256sum "$dir/cloud-hypervisor" | cut -d' ' -f1)"
    [ "$got" = "$CH_SHA256" ] || spike_fail "cloud-hypervisor checksum mismatch: got $got"
    chmod 0755 "$dir/cloud-hypervisor" || spike_fail "cannot make cloud-hypervisor executable"
    bash "$HERE/image/build-spike.sh" "$dir" || spike_fail "spike image build failed"
    trap spike_down EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    start="$(date +%s%3N)" # gnu-ok: host side, runs on the Ubuntu VM
    "$dir/cloud-hypervisor" --kernel "$dir/vmlinuz" --initramfs "$dir/initramfs.cpio.gz" --cmdline "console=ttyS0 panic=1" \
        --disk "path=$dir/rootfs.img,readonly=on" --cpus boot=1 --memory size=512M --vsock "cid=3,socket=$dir/vsock.sock" \
        --serial "file=$dir/serial.log" --console off --seccomp true > "$dir/vmm.log" 2>&1 &
    VMM=$!
    while :; do
        reply="$({ printf 'CONNECT 1024\n'; sleep 0.2; printf 'ping\n'; } 2> /dev/null | timeout 3 socat -t2 - "UNIX-CONNECT:$dir/vsock.sock" 2> /dev/null)"
        ms=$(($(date +%s%3N) - start)) # gnu-ok: host side, runs on the Ubuntu VM
        ! grep -qx 'PONG rootfs=ok' <<< "$reply" || break
        ! grep -q '^PONG ' <<< "$reply" || spike_fail "the guest answered: $(grep -m1 '^PONG ' <<< "$reply")"
        kill -0 "$VMM" 2> /dev/null || { tail -n 5 "$dir/vmm.log"; spike_fail "cloud-hypervisor exited"; }
        [ "$ms" -lt "$SPIKE_LIMIT_MS" ] || spike_fail "no vsock answer within ${SPIKE_LIMIT_MS}ms"
        sleep 0.5
    done
    [ "$ms" -le "$SPIKE_LIMIT_MS" ] || spike_fail "the vsock answer took ${ms}ms"
    echo "SPIKE-BOOT $ms"
    echo "SPIKE PASS"
}

station_run() {
    local phase
    [ -n "$PROJECT" ] || die "set GCP_WORKER_PROJECT" 2
    REV="$(git -C "$HERE" rev-parse HEAD)" || die "cannot read the revision to deliver"
    git -C "$HERE" diff --quiet HEAD && [ -z "$(git -C "$HERE" ls-files --others --exclude-standard -- . ../../station-ops)" ] || die "the checkout has uncommitted changes, which the bundle would not carry"
    mkdir -p "$SCRATCH" || die "cannot create $SCRATCH"
    SCRATCH="$(CDPATH='' cd "$SCRATCH" && pwd)" || die "cannot enter the scratch dir"
    LOG="$SCRATCH/station.log"
    RUN="himmel-mvm-$(date -u +%Y%m%d)-$(random_hex 2)"
    TOKEN="$(random_hex 16)"
    [ "${#RUN}" -eq 24 ] && [ "${#TOKEN}" -eq 32 ] || die "cannot read /dev/urandom"
    SA="hw-$RUN@$PROJECT.iam.gserviceaccount.com"
    trap '' PIPE
    trap teardown EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    bash "$WORKER" --project "$PROJECT" --zone "$ZONE" --secret "$SECRET" --nested --machine n2-standard-4 --name "$RUN" --run-token "$TOKEN" up 2>&1 | tee -a "$LOG" \
        || exit 1
    for phase in first-up spike poc; do
        say "PHASE $phase"
        ( "phase_${phase//-/_}" 2>&1 | tee -a "$LOG" ) &
        CHILD=$!
        wait "$CHILD" || { say "PHASE $phase FAIL"; exit 1; }
        CHILD=""
    done
}

SCRATCH=${1:-}
case "$#:${2:-}:${3:-}" in
    3:station:run) verb=station_run ;;
    2:spike:) verb=host_spike ;;
    *) die "usage: poc.sh <scratch-dir> station run | spike" 2 ;;
esac
# shellcheck source=image/pins.env
. "$HERE/image/pins.env" || die "cannot load image/pins.env"
"$verb"

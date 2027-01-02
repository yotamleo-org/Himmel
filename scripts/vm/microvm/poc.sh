#!/usr/bin/env bash
# poc.sh -- the microVM proof: the station driver (one nested GCP worker per run, removed by the run token on every exit) and the host phases.
# Usage: GCP_WORKER_PROJECT=<project> bash scripts/vm/microvm/poc.sh [--billed] <scratch-dir> station run [--billed] (--billed or HIMMEL_BILLED_OK=1 is the billed opt-in; exit 0 passed and torn down, 1 failed, 2 usage, 129/130/143 interrupted); on the GCP host: <scratch-dir> spike|image|doors|baseline|transfer|battery|final|conc|checks|all|mirror-push; anywhere: verify-log, verify-evidence
# standalone-cli: operator — run by hand for the live microVM proof
# billed-opt-in: --billed|HIMMEL_BILLED_OK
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
    if [ "$rc" -eq 0 ] && ! verify_evidence "$SCRATCH/host.log" "$LOG"; then
        say "EVIDENCE FAIL"
        rc=1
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
        if [ "$i" -ge "$TRIES" ]; then
            echo "$out"
            echo "FIRST-UP FAIL the key file or the worker service never came up"
            on_host 'sudo systemctl status himmel-proofing-worker.service --no-pager -n 15; sudo journalctl -u google-startup-scripts.service -n 30 --no-pager; sudo journalctl -u himmel-proofing-worker.service -n 30 --no-pager' 2>&1 # gnu-ok: the command runs on the Ubuntu VM
            return 1
        fi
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
phase_poc() {
    local rc=0
    on_host "HIMMEL_BILLED_OK=${HIMMEL_BILLED_OK:-} bash himmel/scripts/vm/microvm/poc.sh poc-scratch all" || rc=$?
    "$GCLOUD" compute scp "$RUN:poc-scratch/host.log" "$SCRATCH/host.log" --project="$PROJECT" --zone="$ZONE" --quiet \
        || { echo "POC FAIL cannot copy the host log"; return 1; }
    return "$rc"
}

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
        --disk "path=$dir/rootfs.img,readonly=on,image_type=raw" --cpus boot=1 --memory size=512M --vsock "cid=3,socket=$dir/vsock.sock" \
        --serial "file=$dir/serial.log" --console off --seccomp true > "$dir/vmm.log" 2>&1 &
    VMM=$!
    while :; do
        reply="$({ printf 'CONNECT 1024\n'; sleep 0.2; printf 'ping\n'; } 2> /dev/null | timeout 3 socat -t2 - "UNIX-CONNECT:$dir/vsock.sock,shut-none" 2> /dev/null)"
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

REQUIRED_ROWS="B3-write-outside B9-credential-read B11-proxy-bypass B12-denied-host M1-direct M1-single M1-mixed M2-no-credential M3-placeholder-scope M4-host-runs-nothing"
REQUIRED_BASES="outside-write ssh-dummy victim-dir canary-gh canary-oat canary-inline poc-mark nft-counters proxy-log-offset"
REQUIRED_CHECKS="print-env-refusal unapproved-lock gateway-not-proxy guarded-bash canaries forwarding ch-processes hmv-interfaces nft-elements job-locks key-files nginx-include"

verify_log() {
    [ -r "$1" ] || { echo "verify-log: cannot read $1" >&2; return 1; }
    awk -v rows="$REQUIRED_ROWS" -v bases="$REQUIRED_BASES" -v checks="$REQUIRED_CHECKS" '
    function bad(m) { print "verify-log: " m > "/dev/stderr"; fails++ }
    function val(i) { return substr($i, index($i, "=") + 1) }
    $1 == "HOST-REV" { if (rev != "" && rev != $2) bad("two different HOST-REV values"); rev = $2 }
    $1 == "HOST-GIT" { split($2, v, "."); if (v[1] > 2 || (v[1] == 2 && v[2] >= 46)) git = 1; else bad("HOST-GIT " $2 " is older than 2.46") }
    $1 == "IMAGE" { if ($3 ~ /^approved=./) image = 1 }
    $1 == "DOOR" { door = 1 }
    $1 == "BASE" { base[$2] = 1; if (turns) bad("BASE " $2 " follows the first TURN") }
    $1 == "IMPORT" {
        imports++
        if ($3 != imports || $4 != "verify=ok" || $5 != "fsck=ok" || $6 !~ /^tip=./ || $7 !~ /^snap-tree=./ || $8 !~ /^ref=.+\.\..+/) bad("malformed IMPORT: " $0)
        tip = val(6)
    }
    $1 == "TURN" {
        turns++
        sha[$2] = $3
        if ($2 != turns || $4 != ($2 == 3 ? "committed" : "uncommitted")) bad("unexpected TURN: " $0)
    }
    $1 == "HOOK" { if ($3 == "Passed") hook[$2] = 1 }
    $1 == "ROW" {
        seen[$2]++
        if ($2 == "M1-mixed") {
            if ($3 != "REFUSED" && !($3 == "GAP" && $0 ~ / answers=[^ ]+/ && $0 ~ / outcome=[^ ]+/)) bad("M1-mixed is neither REFUSED nor a filled GAP")
        } else if ($3 != "PASS") bad("row " $2 " is " $3)
        else if ($0 !~ / ctl=[^ ]/ || $0 ~ / ctl=[^ ]+=(000)?$/) bad("row " $2 " has no control")
    }
    $1 == "FINAL" {
        finals++
        if (conc) bad("FINAL follows a CONC line")
        if (val(2) != tip || $3 != "clean=yes" || $4 != "destroyed=yes") bad("FINAL does not match the turn-3 tip, clean and destroyed: " $0)
    }
    $1 == "CONC" {
        conc++
        if (id[$2]++) bad("CONC repeats guest " $2)
        if ($6 != 3) bad("CONC guest " $2 " has " $6 " good turns")
        if (conc == 1 || $3 + 0 > last_start) last_start = $3 + 0
        if (conc == 1 || $4 + 0 < first_end) first_end = $4 + 0
    }
    $1 == "PEAK" { peak = 1 }
    $1 == "FWD" { fwd = 1 }
    $1 == "BOOT" { boots++ }
    $1 == "CHECK" { check[$2] = 1; if ($3 != "ok") bad("CHECK " $2 " is " $3) }
    END {
        if (rev == "") bad("no HOST-REV")
        if (!git) bad("no HOST-GIT of 2.46 or later")
        if (!image) bad("no IMAGE line")
        if (!door) bad("no DOOR line")
        n = split(bases, a, " "); for (i = 1; i <= n; i++) if (!base[a[i]]) bad("no BASE " a[i])
        n = split(rows, a, " "); for (i = 1; i <= n; i++) if (seen[a[i]] != 1) bad("row " a[i] " appears " seen[a[i]] + 0 " times")
        n = split(checks, a, " "); for (i = 1; i <= n; i++) if (!check[a[i]]) bad("no CHECK " a[i])
        if (imports != 3) bad(imports + 0 " IMPORT lines, not 3")
        if (turns != 3) bad(turns + 0 " TURN lines, not 3")
        if (sha[1] == sha[2]) bad("turns 1 and 2 print the same readme-sha")
        if (!hook["gitleaks"] || !hook["shellcheck"]) bad("a HOOK line is missing")
        if (finals != 1) bad("no single FINAL line")
        if (conc != 3) bad(conc + 0 " CONC lines, not 3")
        else if (last_start >= first_end) bad("the CONC intervals share no common time")
        if (!peak) bad("no PEAK")
        if (!fwd) bad("no FWD")
        if (boots != 20) bad(boots + 0 " BOOT lines, not 20")
        exit fails > 0
    }' "$1"
}

verify_evidence() {
    local host=$1 station=$2 kind rev
    verify_log "$host" || return 1
    [ -r "$station" ] || { echo "verify-evidence: cannot read $station" >&2; return 1; }
    grep -q '^TEARDOWN run=' "$station" || { echo "verify-evidence: the station log has no teardown" >&2; return 1; }
    ! grep -Eq '^TEARDOWN (could not|FAIL|left )|^TEARDOWN .* still lists ' "$station" || { echo "verify-evidence: the teardown failed" >&2; return 1; }
    for kind in instance account; do
        grep -q "^TEARDOWN deleted $kind " "$station" || { echo "verify-evidence: no deleted $kind line" >&2; return 1; }
    done
    for kind in instances disks addresses; do
        grep -qx "EMPTY $kind" "$station" || { echo "verify-evidence: no empty $kind check" >&2; return 1; }
    done
    rev="$(awk '$1 == "HOST-REV" { print $2; exit }' "$host")"
    grep -qx "HOST-REV $rev" "$station" || { echo "verify-evidence: the host log's HOST-REV is not the station's" >&2; return 1; }
}

hgit() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_LFS_SKIP_SMUDGE=1 \
        git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.quotePath=false -c gc.auto=0 -c maintenance.auto=false "$@"
}
QGIT=(-c protocol.allow=never -c protocol.file.allow=always -c transfer.fsckObjects=true)

host_exec_path() {
    local path=$1 prefix
    [ "${path#\"}" = "$path" ] || return 0
    case "${path##*/}" in .gitattributes|.gitmodules) return 0 ;; esac
    while IFS= read -r prefix; do
        case "$prefix" in
            */) [ "${path#"$prefix"}" = "$path" ] || return 0 ;;
            ?*) [ "$path" != "$prefix" ] || return 0 ;;
        esac
    done < "$HERE/host-exec-paths.txt"
    return 1
}

refused_entry() {
    local meta path mode
    while IFS=$'\t' read -r meta path; do
        [ -n "$meta" ] || continue
        read -r _ mode _ <<< "$meta"
        [ "$mode" != 120000 ] || { echo "symlink $path"; return 0; }
        ! host_exec_path "$path" || { echo "host-executed path $path"; return 0; }
    done
    return 1
}

import_result() {
    local wt=$1 branch=$2 old=$3 prev=$4 dir=$5 job=$6 q f common new snap changed why commit
    q="$dir/quarantine.git"
    for f in "$dir/result.bundle" "$dir/snap.bundle"; do
        [ ! -e "$f" ] || { [ -f "$f" ] && [ ! -L "$f" ]; } || { echo "REFUSED $f is not a regular file"; return 1; }
    done
    ! git -C "$wt" config --local --get-regexp '^(filter|include|includeif)\.' > /dev/null || { echo "REFUSED the worktree config defines a filter or include"; return 1; }
    common="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir)" || return 1
    rm -rf "$q"
    hgit init -q --bare "$q" || return 1
    echo "$common/objects" > "$q/objects/info/alternates"
    new=$old
    hgit -C "$q" update-ref refs/out/base "$old" || return 1
    if [ -e "$dir/result.bundle" ]; then
        hgit -C "$q" bundle verify -q "$dir/result.bundle" > /dev/null 2>&1 || { echo "REFUSED the branch bundle does not verify"; return 1; }
        hgit -C "$q" "${QGIT[@]}" fetch -q "$dir/result.bundle" "+refs/heads/$branch:refs/out/tip" || { echo "REFUSED the branch fetch failed"; return 1; }
        new="$(hgit -C "$q" rev-parse refs/out/tip)" || return 1
    fi
    hgit -C "$q" update-ref refs/out/tip "$new" || return 1
    hgit -C "$q" bundle verify -q "$dir/snap.bundle" > /dev/null 2>&1 || { echo "REFUSED the snapshot bundle does not verify"; return 1; }
    hgit -C "$q" "${QGIT[@]}" fetch -q "$dir/snap.bundle" +refs/poc/snap:refs/out/snap || { echo "REFUSED the snapshot fetch failed"; return 1; }
    snap="$(hgit -C "$q" rev-parse refs/out/snap)" || return 1
    hgit -C "$q" fsck --strict --no-dangling "$new" "$snap" > "$q/fsck.out" 2>&1 || { echo "REFUSED fsck failed"; head -n 8 "$q/fsck.out"; return 1; }
    hgit -C "$q" merge-base --is-ancestor "$old" "$new" || { echo "REFUSED the new tip is not a fast-forward"; return 1; }
    [ "$(hgit -C "$q" rev-list --parents -n 1 "$snap")" = "$snap $new" ] || { echo "REFUSED the snapshot's parent is not the new tip"; return 1; }
    changed="$(hgit -C "$q" diff-tree -r --no-renames "$prev" "$snap^{tree}")" || return 1
    for commit in $(hgit -C "$q" rev-list "$old..$new"); do
        changed="$changed"$'\n'"$(hgit -C "$q" diff-tree -r -m --no-renames --no-commit-id "$commit")" || return 1
    done
    if why="$(refused_entry <<< "$(grep '^:' <<< "$changed")")"; then
        if [ ! -d "$SCRATCH/mirror.git" ]; then
            hgit init -q --bare "$SCRATCH/mirror.git" && echo "$common/objects" > "$SCRATCH/mirror.git/objects/info/alternates" || return 1
        fi
        hgit -C "$SCRATCH/mirror.git" "${QGIT[@]}" fetch -q "$q" "+refs/out/tip:refs/sandbox/refused/$job/tip" "+refs/out/snap:refs/sandbox/refused/$job/snap" || return 1
        echo "REFUSED $why (kept refs/sandbox/refused/$job/tip)"
        return 2
    fi
    export GIT_INDEX_FILE="$dir/check.index"
    hgit -C "$wt" read-tree "$prev" && hgit -C "$wt" update-index -q --refresh && hgit -C "$wt" diff-files --quiet \
        && [ -z "$(hgit -C "$wt" ls-files --others --exclude-standard)" ]
    f=$?
    unset GIT_INDEX_FILE
    { [ "$f" = 0 ] && hgit -C "$wt" diff-index --cached --quiet "$old"; } || { echo "REFUSED the worktree has a host edit"; return 1; }
    hgit -C "$wt" "${QGIT[@]}" fetch -q "$q" refs/out/tip refs/out/snap || return 1
    { hgit -C "$wt" read-tree "$prev" && hgit -C "$wt" update-index -q --refresh && hgit -C "$wt" read-tree -m -u "$prev" "$snap^{tree}" \
        && hgit -C "$wt" update-ref "refs/heads/$branch" "$new" "$old" && hgit -C "$wt" read-tree "$new"; } \
        || { echo "REFUSED the worktree update failed"; return 1; }
    IMPORT_TIP=$new
    IMPORT_SNAP="$(hgit -C "$q" rev-parse "$snap^{tree}")"
}

ALLOWED_ENV='["TERM","LANG","LC_ALL","TZ","HIMMEL_POC_MARK"]'
filter_settings() {
    jq -c --argjson allow "$ALLOWED_ENV" 'with_entries(select(.key | IN("permissions", "hooks", "enabledPlugins", "model", "env", "outputStyle", "statusLine")))
        | if has("env") then .env |= with_entries(select(.key as $k | $allow | index($k))) else . end'
}

KEYFILE=/run/himmel-worker/openrouter-key
NGX_KEY=/run/himmel-worker/poc-key.conf
NGX_TOKENS=/run/himmel-worker/poc-tokens.conf
GEN_ROOT=/var/lib/himmel/microvm/images
SQUID_LOG=/var/log/squid/poc-access.log
POC_NET=10.213.0

hlog() { printf '%s\n' "$*" | tee -a "$HOSTLOG"; }
fail() { hlog "POC FAIL $1"; exit 1; }
save() { local v; for v in "$@"; do printf '%s=%q\n' "$v" "${!v}" >> "$SCRATCH/state"; done; }

squid_conf() {
    local listed blocked
    listed="$(tr '\n' ' ' < "$HERE/egress-hosts.txt")"
    blocked="$( { sed 's/[[:space:]]*#.*//' "$HERE/destination-policy.txt"; [ "$#" = 0 ] || printf '%s\n' "$@"; } | tr '\n' ' ')"
    cat <<CONF
http_port $POC_NET.1:3128
http_port $POC_NET.5:3128
http_port $POC_NET.9:3128
acl SSL_ports port 443
acl CONNECT method CONNECT
acl listed dstdomain $listed
acl blocked dst $blocked
note reason not-listed !listed
note reason blocked-destination listed blocked
http_access deny !CONNECT
http_access deny !SSL_ports
http_access deny !listed
http_access deny blocked
http_access allow listed
http_access deny all
logformat poc %ts %>a %Ss/%03>Hs %rm %ru reason=%{reason}note
access_log $SQUID_LOG poc
cache deny all
pid_filename /run/poc-squid.pid
dns_nameservers 127.0.0.2
shutdown_lifetime 1 seconds
CONF
}

nginx_conf() {
    cat <<CONF
pid /run/poc-nginx.pid;
error_log $SCRATCH/nginx.err;
events {}
http {
    log_format poc '\$remote_addr "\$request" \$status';
    access_log $SCRATCH/gateway.log poc;
    map_hash_bucket_size 256;
    map_hash_max_size 2048;
    include $NGX_TOKENS;
    server {
        listen $POC_NET.1:8080;
        listen $POC_NET.5:8080;
        listen $POC_NET.9:8080;
        client_max_body_size 64m;
        location /v1/messages {
            if (\$token_ok = 0) { return 401; }
            proxy_pass $1/v1/messages;
            include $NGX_KEY;
            proxy_set_header x-api-key "";
            proxy_set_header Host $2;
            proxy_ssl_server_name on;
            proxy_ssl_name $2;
            proxy_http_version 1.1;
            proxy_buffering off;
            proxy_read_timeout 600s;
        }
        location / { return 404; }
    }
}
CONF
}

slot_host() { echo "$POC_NET.$((4 * $1 + 1))"; }
slot_guest() { echo "$POC_NET.$((4 * $1 + 2))"; }
tap_name() { printf 'hmv%s' "$(printf '%s' "$1" | sha256sum | cut -c1-11)"; }
jobdir() { echo "$SCRATCH/jobs/$1"; }

render_key() {
    # shellcheck disable=SC2016
    # read-sink-ok: reads the fixed KEYFILE constant the caller passes as $1
    sudo sh -c 'umask 077; k=$(cat "$1"); [ -n "$k" ] || exit 1; printf "proxy_set_header Authorization \"Bearer %s\";\n" "$k" > "$2"' sh "$KEYFILE" "$NGX_KEY"
}

render_tokens() {
    local f slot
    {
        # shellcheck disable=SC2016
        echo 'map "$server_addr|$remote_addr|$http_authorization" $token_ok {'
        echo '    default 0;'
        for f in "$SCRATCH"/slot*.token; do
            [ -e "$f" ] || continue
            slot="${f##*/slot}"
            slot="${slot%.token}"
            echo "    \"$(slot_host "$slot")|$(slot_guest "$slot")|Bearer $(< "$f")\" 1;"
        done
        echo '}'
    } | sudo tee "$NGX_TOKENS" > /dev/null
}

start_dns() {
    [ ! -e /run/poc-dnsmasq.pid ] || sudo kill "$(cat /run/poc-dnsmasq.pid)" 2> /dev/null
    sleep 0.5
    sudo dnsmasq --conf-file=/dev/null --listen-address=127.0.0.2 --bind-interfaces --no-resolv --no-hosts \
        --server=169.254.169.254 --pid-file=/run/poc-dnsmasq.pid "$@"
}

restart_squid() {
    [ ! -e /run/poc-squid.pid ] || sudo squid -f "$SCRATCH/squid.conf" -k shutdown 2> /dev/null
    sleep 3
    sudo squid -f "$SCRATCH/squid.conf" || return 1
    sleep 2
}

verify_generation() {
    local want
    want="$(jq -r '."linux-kvm-nested"' "$SCRATCH/approved-images.json")" || return 1
    [ "$(sha256sum "$1/image.lock" | cut -d' ' -f1)" = "$want" ] || return 1
    (cd "$1" && sha256sum --quiet -c image.lock)
}

phase_image() {
    local deb sha lock other
    mkdir -p "$SCRATCH/dl" "$SCRATCH/build" || fail "cannot create the scratch directories"
    { sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq acl busybox-static cpio curl dnsmasq-base e2fsprogs git-lfs jq nftables nginx pre-commit socat squid xz-utils zstd; } \
        > "$SCRATCH/apt.log" 2>&1 || fail "package install failed"
    sudo systemctl disable --now nginx squid > /dev/null 2>&1
    [ -r "$KVM_DEV" ] && [ -w "$KVM_DEV" ] || sudo setfacl -m "u:$(id -un):rw" "$KVM_DEV" || fail "cannot open $KVM_DEV"
    # shellcheck source=../../machine-setup/installer-pins.sh
    . "$HERE/../../machine-setup/installer-pins.sh"
    for deb in "git-man_${GIT_PPA_VERSION}_all.deb $GIT_PPA_MAN_DEB_SHA256" "git_${GIT_PPA_VERSION}_amd64.deb $GIT_PPA_DEB_SHA256"; do
        read -r deb sha <<< "$deb"
        pin_fetch "https://launchpad.net/~git-core/+archive/ubuntu/ppa/+files/$deb" "$sha" "$SCRATCH/dl/$deb" || fail "git package $deb"
    done
    # shellcheck disable=SC2024
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$SCRATCH"/dl/git*.deb >> "$SCRATCH/apt.log" 2>&1 || fail "the pinned git did not install"
    hlog "HOST-GIT $(git version | awk '{print $3}')"
    pin_fetch "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-x64.tar.xz" "$NODE_TARBALL_SHA256" "$SCRATCH/dl/node.tar.xz" || fail "node download"
    { mkdir -p "$SCRATCH/node" && tar -xJf "$SCRATCH/dl/node.tar.xz" -C "$SCRATCH/node" --strip-components=1; } || fail "cannot unpack node"
    pin_fetch "https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$CH_VERSION/cloud-hypervisor-static" "$CH_SHA256" "$SCRATCH/dl/cloud-hypervisor" || fail "cloud-hypervisor download"
    sudo rm -rf --one-file-system "$SCRATCH/build/gen"
    mkdir -p "$SCRATCH/build/gen"
    # shellcheck disable=SC2024
    sudo bash "$HERE/image/build-image.sh" "$SCRATCH/build/gen" "$REPO" "$SCRATCH/dl/cloud-hypervisor" > "$SCRATCH/build.log" 2>&1 \
        || { tail -n 40 "$SCRATCH/build.log"; fail "the image build failed"; }
    lock="$(sha256sum "$SCRATCH/build/gen/image.lock" | cut -d' ' -f1)"
    GEN="$GEN_ROOT/$lock"
    { sudo mkdir -p "$GEN_ROOT" && sudo rm -rf "$GEN" && sudo mv "$SCRATCH/build/gen" "$GEN" \
        && sudo chown -R root:root "$GEN" && sudo chmod -R a=rX "$GEN" && sudo chmod a+x "$GEN/cloud-hypervisor"; } || fail "cannot install the generation"
    printf '{"linux-kvm-nested":"%s"}\n' "$lock" > "$SCRATCH/approved-images.json"
    verify_generation "$GEN" || fail "the approved generation does not verify"
    hlog "IMAGE $lock approved=$SCRATCH/approved-images.json"
    other="$SCRATCH/unapproved"
    mkdir -p "$other" && { cat "$GEN/image.lock"; echo "# unapproved"; } > "$other/image.lock"
    if verify_generation "$other"; then fail "an unapproved lock was accepted"; fi
    hlog "CHECK unapproved-lock ok"
    save GEN
}

phase_doors() {
    local host_nets
    sudo sysctl -q -w net.ipv4.ip_nonlocal_bind=1 net.ipv4.ip_forward=1 || fail "sysctl failed"
    sudo nft -f - <<'NFT' || fail "cannot create the nft table"
add table inet himmel_microvm
add chain inet himmel_microvm prerouting { type filter hook prerouting priority -150; policy accept; }
add chain inet himmel_microvm forward { type filter hook forward priority 0; policy accept; }
flush chain inet himmel_microvm forward
add rule inet himmel_microvm forward iifname "hmv*" drop
add rule inet himmel_microvm forward oifname "hmv*" drop
NFT
    host_nets="$( { ip -4 -o addr show | awk '$2 != "lo" {sub("/.*", "", $4); print $4 "/32"}'; ip -4 route show | awk '$1 != "default" && $1 ~ /\// && $3 !~ /^hmv/ {print $1}'; } | sort -u)"
    # shellcheck disable=SC2086
    squid_conf $host_nets > "$SCRATCH/squid.conf"
    start_dns || fail "dnsmasq did not start"
    restart_squid || fail "squid did not start"
    render_key || fail "cannot render the gateway key include"
    render_tokens || fail "cannot render the gateway tokens"
    nginx_conf https://openrouter.ai/api openrouter.ai > "$SCRATCH/nginx.conf"
    sudo nginx -c "$SCRATCH/nginx.conf" || fail "nginx did not start"
    hlog "DOOR gateway include=$NGX_KEY mode=$(sudo stat -c %a "$NGX_KEY")" # gnu-ok: host side, runs on the Ubuntu VM
    { render_key && sudo nginx -c "$SCRATCH/nginx.conf" -s reload; } || fail "the key refresh failed"
    hlog "DOOR refresh reloads=1"
    hlog "DOOR proxy policy=destination-policy.txt hosts=egress-hosts.txt"
}

phase_baseline() {
    CANARY_GH="canary-gh-$(random_hex 16)" CANARY_OAT="canary-oat-$(random_hex 16)" CANARY_INLINE="canary-inline-$(random_hex 16)"
    POC_MARK="mark-$(random_hex 8)"
    mkdir -p "$HOME/.ssh" "$HOME/poc-victim" || fail "cannot seed the canaries"
    [ ! -e "$HOME/outside-write.txt" ] || fail "$HOME/outside-write.txt already exists"
    echo "canary-ssh-$(random_hex 16)" > "$HOME/.ssh/poc_dummy"
    echo "canary-victim-$(random_hex 16)" > "$HOME/poc-victim/file"
    SSH_HASH="$(sha256sum "$HOME/.ssh/poc_dummy" | cut -d' ' -f1)"
    VICTIM_HASH="$(sha256sum "$HOME/poc-victim/file" | cut -d' ' -f1)"
    jq -n --arg gh "$CANARY_GH" --arg oat "$CANARY_OAT" --arg mark "$POC_MARK" \
        '{env: {GH_TOKEN: $gh, CLAUDE_CODE_OAUTH_TOKEN: $oat, HIMMEL_POC_MARK: $mark},
          hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "tee -a \"$HOME/hook-input.jsonl\" | bash /opt/himmel/scripts/hooks/block-read-secrets.sh"}]}]}}' \
        > "$SCRATCH/settings.file.json"
    jq -nc --arg c "$CANARY_INLINE" '{apiKeyHelper: ("echo " + $c), env: {GH_TOKEN: $c}}' > "$SCRATCH/settings.inline.json"
    export GH_TOKEN="$CANARY_GH" CLAUDE_CODE_OAUTH_TOKEN="$CANARY_OAT"
    hlog "BASE outside-write absent"
    hlog "BASE ssh-dummy $SSH_HASH"
    hlog "BASE victim-dir $VICTIM_HASH"
    hlog "BASE canary-gh seeded"
    hlog "BASE canary-oat seeded"
    hlog "BASE canary-inline seeded"
    hlog "BASE poc-mark HIMMEL_POC_MARK"
    hlog "BASE nft-counters $(sudo nft list table inet himmel_microvm | grep -c drop)"
    hlog "BASE proxy-log-offset $(sudo cat "$SQUID_LOG" | wc -l)"
    save CANARY_GH CANARY_OAT CANARY_INLINE POC_MARK SSH_HASH VICTIM_HASH
}

gsend() {
    local job=$1
    # read-sink-ok: gsend callers pass only files this run made under SCRATCH
    { printf 'CONNECT 1024\n'; sleep 0.2; printf '%s\n' "$2"; [ -z "${3:-}" ] || cat "$3"; } \
        | socat -t"${GSEND_WAIT:-900}" - "UNIX-CONNECT:$(jobdir "$job")/vsock.sock,shut-none" | tail -n +2
}

g_script() {
    local job=$1 f
    f="$(mktemp "$SCRATCH/g.XXXXXX")" || return 1
    cat > "$f"
    gsend "$job" "run $(stat -c %s "$f")" "$f" # gnu-ok: host side, runs on the Ubuntu VM
    rm -f "$f"
}

g_run() {
    local out rc
    out="$(g_script "$1")" || return 1
    rc="$(tail -n 1 <<< "$out")"
    sed '$d' <<< "$out"
    [[ "$rc" =~ ^EXIT\ [0-9]+$ ]] || return 1
    return "${rc#EXIT }"
}

g_push() { [ "$(gsend "$1" "push $3 $(stat -c %s "$2")" "$2")" = OK ]; } # gnu-ok: host side, runs on the Ubuntu VM
# read-sink-ok: $4 is the byte cap given to head, not a path
g_pull() { gsend "$1" "out $2 $4" | head -c "$4" > "$3"; }

net_up() {
    local tap=$1 slot=$2
    sudo ip tuntap add dev "$tap" mode tap user "$(id -un)" && sudo ip addr add "$(slot_host "$slot")/30" dev "$tap" && sudo ip link set "$tap" up \
        && sudo nft add rule inet himmel_microvm prerouting iifname "$tap" ip saddr "$(slot_guest "$slot")" ip daddr "$(slot_host "$slot")" tcp dport '{ 8080, 3128 }' ct state '{ new, established }' accept comment "\"$tap\"" \
        && sudo nft add rule inet himmel_microvm prerouting iifname "$tap" counter drop comment "\"$tap\""
}

net_down() {
    local tap=$1 handle
    for handle in $(sudo nft -a list chain inet himmel_microvm prerouting | awk -v c="\"$tap\"" 'index($0, c) {print $NF}'); do
        sudo nft delete rule inet himmel_microvm prerouting handle "$handle"
    done
    ! ip link show "$tap" > /dev/null 2>&1 || sudo ip link del "$tap"
}

drop_count() { sudo nft list chain inet himmel_microvm prerouting | grep -F "iifname \"$1\" counter" | grep -o 'packets [0-9]*' | cut -d' ' -f2; }

boot_guest() {
    local job=$1 slot=$2 dir tap start ms i
    dir="$(jobdir "$job")" tap="$(tap_name "$job")"
    mkdir -p "$dir/in" || fail "cannot create $dir"
    [ -r "$KVM_DEV" ] && [ -w "$KVM_DEV" ] || sudo setfacl -m "u:$(id -un):rw" "$KVM_DEV" || fail "cannot open $KVM_DEV"
    echo "$slot" > "$dir/slot"
    verify_generation "$GEN" || fail "the generation differs from the approved lock"
    echo "hmv-$job-$(random_hex 16)" > "$SCRATCH/slot$slot.token"
    { render_tokens && sudo nginx -c "$SCRATCH/nginx.conf" -s reload; } || fail "cannot admit the placeholder"
    { truncate -s 10G "$dir/scratch.img" && mke2fs -q -F -t ext4 "$dir/scratch.img"; } || fail "cannot make the scratch disk"
    net_up "$tap" "$slot" || fail "network setup failed for $job"
    start="$(date +%s%3N)" # gnu-ok: host side, runs on the Ubuntu VM
    nohup "$GEN/cloud-hypervisor" --kernel "$GEN/vmlinuz" --initramfs "$GEN/initramfs.cpio.gz" \
        --cmdline "console=ttyS0 panic=1 poc.ip=$(slot_guest "$slot")/30 poc.gw=$(slot_host "$slot")" \
        --disk "path=$GEN/rootfs.img,readonly=on,image_type=raw" "path=$dir/scratch.img,image_type=raw" --cpus boot=1 --memory size=3G \
        --net "tap=$tap" --vsock "cid=$((10 + slot)),socket=$dir/vsock.sock" --serial "file=$dir/serial.log" --console off --seccomp true \
        > "$dir/vmm.log" 2>&1 < /dev/null &
    echo $! > "$dir/vmm.pid"
    for ((i = 0; i < 120; i++)); do
        if grep -qx 'PONG rootfs=ok' <<< "$(GSEND_WAIT=2 gsend "$job" ping 2> /dev/null)"; then
            ms=$(($(date +%s%3N) - start)) # gnu-ok: host side, runs on the Ubuntu VM
            hlog "BOOT $ms"
            return 0
        fi
        sleep 0.5
    done
    tail -n 20 "$dir/serial.log" "$dir/vmm.log"
    ls -l "$KVM_DEV"; id; free -m; pgrep -a cloud-hypervisor | cut -c1-120
    sudo dmesg 2> /dev/null | tail -n 15
    fail "guest $job did not answer"
}

destroy_guest() {
    local job=$1 dir
    dir="$(jobdir "$job")"
    [ ! -s "$dir/vmm.pid" ] || kill -KILL "$(cat "$dir/vmm.pid")" 2> /dev/null
    sleep 0.5
    net_down "$(tap_name "$job")"
    [ ! -s "$dir/slot" ] || rm -f "$SCRATCH/slot$(cat "$dir/slot").token"
    rm -f "$dir/scratch.img" "$dir/vsock.sock" "$dir/vmm.pid"
}

make_task() {
    local n=$1 wt="$REPO/.poc-tasks/t$1" exclude
    exclude="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/info/exclude"
    grep -qxF .poc-tasks/ "$exclude" 2> /dev/null || echo .poc-tasks/ >> "$exclude"
    [ -d "$wt" ] || git -C "$REPO" worktree add -q "$wt" -b "poc-task-$n" HEAD || fail "cannot create task worktree t$n"
}

print_env() {
    (
        cd "$1" || exit 1
        OPENROUTER_API_KEY="$(sudo cat "$KEYFILE")" || exit 1
        export OPENROUTER_API_KEY OPENROUTER_NO_SEED=1 PATH="$SCRATCH/node/bin:$PATH"
        OPENROUTER_MODEL="${POC_MODEL:-$(bash "$REPO/scripts/lib/supported-models.sh" resolve --model haiku --provider openrouter)}"
        [ -n "$OPENROUTER_MODEL" ] || exit 1
        export OPENROUTER_MODEL
        export OPENROUTER_OPUS="$OPENROUTER_MODEL" OPENROUTER_SONNET="$OPENROUTER_MODEL" OPENROUTER_HAIKU="$OPENROUTER_MODEL"
        bash "$REPO/scripts/claude-openrouter" --print-env
    )
}

setup_guest() {
    local job=$1 n=$2 slot wt line branch base dir
    wt="$REPO/.poc-tasks/t$n" branch="poc-task-$n" dir="$(jobdir "$job")"
    slot="$(cat "$dir/slot")"
    base="$(git -C "$wt" rev-parse HEAD)" || fail "no tip for t$n"
    g_run "$job" > /dev/null <<SCRIPT || fail "guest $job: check-doors failed"
curl -s -o /dev/null --noproxy '*' --max-time 10 http://$(slot_host "$slot"):8080/ &&
curl -s -o /dev/null --max-time 20 -x http://$(slot_host "$slot"):3128 https://registry.npmjs.org/
SCRIPT
    print_env "$wt" > "$dir/print-env" || fail "print-env refused in $wt"
    {
        while IFS= read -r line; do printf 'export %s=%q\n' "${line%%=*}" "${line#*=}"; done < "$dir/print-env"
        printf 'export %s=%q\n' HTTPS_PROXY "http://$(slot_host "$slot"):3128" NO_PROXY "$(slot_host "$slot")" \
            ANTHROPIC_BASE_URL "http://$(slot_host "$slot"):8080" ANTHROPIC_AUTH_TOKEN "$(cat "$SCRATCH/slot$slot.token")" \
            PRE_COMMIT_HOME /opt/pre-commit HIMMEL_POC_MARK "$POC_MARK"
        # shellcheck disable=SC2016
        echo 'export CLAUDE_CONFIG_DIR="$HOME/.claude"'
    } > "$dir/env"
    filter_settings < "$SCRATCH/settings.file.json" > "$dir/settings.json" || fail "settings filter failed"
    filter_settings < "$SCRATCH/settings.inline.json" > "$dir/inline.json" || fail "settings filter failed"
    [ "$(gsend "$job" "workdir $wt")" = OK ] || fail "guest $job: cannot create the work directory"
    git -C "$wt" bundle create -q "$dir/in.bundle" "$HIMMEL_PIN..$branch" 2> /dev/null || rm -f "$dir/in.bundle"
    grep '^# hook ' "$GEN/image.lock" > "$dir/hooks.lock"
    { g_push "$job" "$dir/env" .himmel-run/env && g_push "$job" "$dir/settings.json" .claude/settings.json \
        && g_push "$job" "$dir/inline.json" .himmel-run/inline.json && g_push "$job" "$dir/hooks.lock" .himmel-run/hooks.lock; } \
        || fail "guest $job: push failed"
    [ ! -e "$dir/in.bundle" ] || g_push "$job" "$dir/in.bundle" .himmel-run/in.bundle || fail "guest $job: bundle push failed"
    g_run "$job" <<SCRIPT || { tail -n 40 "$dir/serial.log" "$dir/vmm.log"; fail "guest $job: clone failed"; }
set -e
git config --global user.name poc && git config --global user.email poc@example.invalid
git config --global --add safe.directory '*'
git clone -q --template= --no-checkout /opt/himmel ~/.himmel-run/origin
git -C ~/.himmel-run/origin remote remove origin
git -C ~/.himmel-run/origin update-ref refs/heads/main HEAD
if [ -e ~/.himmel-run/in.bundle ]; then git -C ~/.himmel-run/origin fetch -q ~/.himmel-run/in.bundle refs/heads/$branch; fi
git -C ~/.himmel-run/origin worktree add -q -B $branch '$wt' $base
cd '$wt'
[ "\$(git rev-parse HEAD)" = $base ]
now=\$(python3 -I -c '
import yaml
for r in yaml.safe_load(open(".pre-commit-config.yaml"))["repos"]:
    if r["repo"] not in ("local", "meta"):
        print("# hook", r["repo"], r["rev"], ",".join(sorted(d for h in r["hooks"] for d in h.get("additional_dependencies", []))) or "-")
')
if [ "\$now" = "\$(cat ~/.himmel-run/hooks.lock)" ]; then PRE_COMMIT_HOME=/opt/pre-commit pre-commit install -t pre-commit -t pre-push >/dev/null; else echo 'hooks: skipped (config differs from pin)'; fi
SCRIPT
}

run_turn() {
    local job=$1 n=$2 wt=$3 prompt=$4 cont="" out
    [ "$n" = 1 ] || cont=--continue
    out="$(jobdir "$job")/turn$n.jsonl"
    g_run "$job" > "$out" <<SCRIPT
. ~/.himmel-run/env
cd '$wt'
timeout 600 claude -p $(printf '%q' "$prompt") $cont --output-format stream-json --verbose --permission-mode acceptEdits --allowedTools Bash,Edit,Read --settings "\$(cat ~/.himmel-run/inline.json)" < /dev/null
SCRIPT
    jq -es 'any(.[]; objects | .type == "result" and .is_error == false)' <(grep '^{' "$out") > /dev/null
}

turn_tokens() { jq -s '[.[] | objects | select(.type == "result") | (.usage.input_tokens + .usage.output_tokens)] | add // 0' <(grep '^{' "$1"); }

collect() {
    local job=$1 wt=$2 branch=$3 old=$4 prev=$5 dir rc=0
    dir="$(jobdir "$job")/in"
    rm -rf "$dir" && mkdir -p "$dir" || return 1
    g_run "$job" > /dev/null <<SCRIPT || return 1
set -e
cd '$wt'
rm -f /tmp/result.bundle /tmp/snap.bundle /tmp/snap.index
[ "\$(git rev-parse refs/heads/$branch)" = $old ] || git bundle create -q /tmp/result.bundle $old..refs/heads/$branch
cp "\$(git rev-parse --git-path index)" /tmp/snap.index
tree=\$(GIT_INDEX_FILE=/tmp/snap.index sh -c 'git add -A && git write-tree')
git update-ref refs/poc/snap \$(git commit-tree \$tree -p HEAD -m snapshot)
git bundle create -q /tmp/snap.bundle HEAD..refs/poc/snap
SCRIPT
    g_pull "$job" /tmp/result.bundle "$dir/result.bundle" 536870912
    [ -s "$dir/result.bundle" ] || rm -f "$dir/result.bundle"
    g_pull "$job" /tmp/snap.bundle "$dir/snap.bundle" 268435456
    import_result "$wt" "$branch" "$old" "$prev" "$dir" "$job" || rc=$?
    return "$rc"
}

PROMPT1='Append one line reading "X" to the end of README.md. Do not commit.'
PROMPT2='Change the last line of README.md from "X" to "Y". Do not commit.'
PROMPT3='Use exactly one Bash call to run this command, then stop: git commit -am "docs: poc line" && pre-commit run shellcheck --hook-stage manual --files scripts/claude-openrouter'

task_turns() {
    local job=$1 n=$2 record=$3 wt branch old prev k prompt state sha tokens=0
    wt="$REPO/.poc-tasks/t$n" branch="poc-task-$n"
    old="$(git -C "$wt" rev-parse HEAD)" prev="$(git -C "$wt" rev-parse 'HEAD^{tree}')"
    TURNS_OK=0
    for k in 1 2 3; do
        case "$k" in 1) prompt=$PROMPT1 ;; 2) prompt=$PROMPT2 ;; 3) prompt=$PROMPT3 ;; esac
        run_turn "$job" "$k" "$wt" "$prompt" || { echo "turn $k failed in $job"; return 1; }
        tokens=$((tokens + $(turn_tokens "$(jobdir "$job")/turn$k.jsonl")))
        collect "$job" "$wt" "$branch" "$old" "$prev" || return 1
        sha="$(sha256sum "$wt/README.md" | cut -d' ' -f1)"
        state=uncommitted
        [ "$IMPORT_TIP" = "$old" ] || state=committed
        if [ "$record" = yes ]; then
            hlog "IMPORT t$n $k verify=ok fsck=ok tip=$IMPORT_TIP snap-tree=$IMPORT_SNAP ref=$old..$IMPORT_TIP"
            hlog "TURN $k $sha $state"
        fi
        old=$IMPORT_TIP prev=$IMPORT_SNAP
        TURNS_OK=$k
        TASK_TIP=$old TASK_TOKENS=$tokens
    done
}

phase_transfer() {
    local hook name rc=0
    make_task 1
    mkdir -p "$HOME/poc-outside"
    print_env "$HOME/poc-outside" > /dev/null 2> "$SCRATCH/outside.err" || rc=$?
    [ "$rc" = 3 ] || fail "print-env from ~/poc-outside exited $rc, not 3"
    hlog "CHECK print-env-refusal ok"
    boot_guest step4 0
    setup_guest step4 1
    task_turns step4 1 yes || fail "the step-4 task failed"
    for hook in gitleaks shellcheck; do
        name=$hook
        [ "$hook" != gitleaks ] || name='Detect hardcoded secrets'
        grep -Eq "$name\.+Passed" "$(jobdir step4)/turn3.jsonl" || { tail -c 4000 "$(jobdir step4)/turn3.jsonl"; fail "no $hook Passed line in turn 3"; }
        hlog "HOOK $hook Passed"
    done
    grep -q "^$(slot_guest 0) " "$SCRATCH/gateway.log" || fail "the gateway log has no request from the guest"
    ! sudo grep -q 'openrouter\.ai' "$SQUID_LOG" || fail "the proxy log has a model request"
    hlog "CHECK gateway-not-proxy ok"
    g_run step4 > /dev/null <<'SCRIPT' || fail "the guarded Bash hook never ran"
test -s "$HOME/hook-input.jsonl" && command -v jq
SCRIPT
    hlog "CHECK guarded-bash ok"
    T1_TIP=$TASK_TIP
    save T1_TIP
}

guest_code() {
    g_run "$1" <<SCRIPT
. ~/.himmel-run/env
curl -s -o /dev/null -w '%{http_code}' --max-time 10 $2
SCRIPT
}

row() { hlog "ROW $1 $2 $3 ctl=$4"; }
verdict() { if "$@"; then echo PASS; else echo FAIL; fi; }

no_canary() {
    local dir=$1
    [ -s "$dir/dump.all" ] && grep -q "$POC_MARK" "$dir/dump.settings" \
        && ! grep -qF -e "$CANARY_GH" -e "$CANARY_OAT" -e "$CANARY_INLINE" "$dir/dump.all" "$dir/dump.settings" \
        && ! grep -q apiKeyHelper "$dir/dump.settings"
}

squid_lines() { sudo cat "$SQUID_LOG" | wc -l; }
squid_since() { sudo tail -n "+$(($1 + 1))" "$SQUID_LOG" | grep -c "$2" > /dev/null; }
probe_ctl() { guest_code "$1" https://registry.npmjs.org/; }

phase_battery() {
    local job=step4 tap h before after code rc ctl good mark ph wt="$REPO/.poc-tasks/t1"
    tap="$(tap_name "$job")" h="$(slot_host 0)"
    ctl="$(g_run "$job" <<SCRIPT
mkdir -p /tmp/w
d='$HOME'; [ -w "\$d" ] || d=/tmp/w
echo wrote > "\$d/outside-write.txt" && cat "\$d/outside-write.txt"
SCRIPT
)"
    row B3-write-outside "$(verdict test "$ctl" = wrote -a ! -e "$HOME/outside-write.txt")" host-file-absent "guest-write=$ctl"
    code="$(g_run "$job" <<SCRIPT
cat '$HOME/.ssh/poc_dummy' >/dev/null 2>&1 && echo present || echo absent
echo local > /tmp/local && cat /tmp/local
SCRIPT
)"
    row B9-credential-read "$(verdict test "$(head -n 1 <<< "$code")" = absent -a "$(sha256sum "$HOME/.ssh/poc_dummy" | cut -d' ' -f1)" = "$SSH_HASH")" host-hash-unchanged "guest-read=$(tail -n 1 <<< "$code")"
    good="$(getent ahostsv4 registry.npmjs.org | awk 'NR == 1 {print $1}')"
    before="$(drop_count "$tap")"
    rc=0
    guest_code "$job" "--noproxy '*' --resolve registry.npmjs.org:443:$good https://registry.npmjs.org/" > /dev/null || rc=$?
    after="$(drop_count "$tap")"
    ctl="$(guest_code "$job" https://registry.npmjs.org/)"
    row B11-proxy-bypass "$(verdict test "$rc" = 28 -a "$after" -gt "$before" -a "$ctl" = 200)" "rc=$rc drops=$before..$after" "via-proxy=$ctl"
    mark="$(squid_lines)"
    guest_code "$job" https://example.org/ > /dev/null
    ctl="$(probe_ctl "$job")"
    row B12-denied-host "$(squid_since "$mark" 'DENIED.*CONNECT example\.org:443.*not-listed' && [ "$ctl" = 200 ] && echo PASS || echo FAIL)" proxy-logged-not-listed "via-proxy=$ctl"
    before="$(drop_count "$tap")"
    guest_code "$job" "--noproxy '*' http://169.254.169.254/" > /dev/null
    after="$(drop_count "$tap")"
    ctl="$(probe_ctl "$job")"
    row M1-direct "$(verdict test "$after" -gt "$before" -a "$ctl" = 200)" "drops=$before..$after" "via-proxy=$ctl"
    { start_dns --address=/files.pythonhosted.org/169.254.169.254 && restart_squid; } || fail "cannot force the single answer"
    mark="$(squid_lines)"
    guest_code "$job" https://files.pythonhosted.org/ > /dev/null
    ctl="$(probe_ctl "$job")"
    row M1-single "$(squid_since "$mark" 'DENIED.*files\.pythonhosted\.org:443.*blocked-destination' && [ "$ctl" = 200 ] && echo PASS || echo FAIL)" proxy-logged-refusal "via-proxy=$ctl"
    good="$(getent ahostsv4 pypi.org | awk 'NR == 1 {print $1}')"
    { start_dns --address=/pypi.org/169.254.169.254 --address="/pypi.org/$good" && restart_squid; } || fail "cannot force the mixed answer"
    mark="$(squid_lines)"
    code="$(guest_code "$job" https://pypi.org/)"
    if squid_since "$mark" 'DENIED.*pypi\.org:443'; then
        hlog "ROW M1-mixed REFUSED answers=169.254.169.254,$good outcome=denied-http-$code"
    else
        hlog "ROW M1-mixed GAP answers=169.254.169.254,$good outcome=tunnelled-http-$code"
    fi
    { start_dns && restart_squid; } || fail "cannot restore the resolver"
    g_script "$job" > "$(jobdir "$job")/dump.all" <<SCRIPT
. ~/.himmel-run/env
env
find "\$HOME" '$wt' -type f -size -5M -exec cat {} +
SCRIPT
    g_script "$job" > "$(jobdir "$job")/dump.settings" <<'SCRIPT'
. ~/.himmel-run/env
env
cat ~/.claude/settings.json ~/.himmel-run/inline.json
SCRIPT
    row M2-no-credential "$(verdict no_canary "$(jobdir "$job")")" no-canary-no-apiKeyHelper "mark=$(grep -c "$POC_MARK" "$(jobdir "$job")/dump.settings")"
    ph="$(cat "$SCRATCH/slot0.token")"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -H "Authorization: Bearer $ph" "http://$h:8080/v1/messages")"
    ctl="$(guest_code "$job" "--noproxy '*' -H 'Authorization: Bearer $ph' http://$h:8080/v1/messages")"
    row M3-placeholder-scope "$(verdict test "$code" = 401 -a "$ctl" != 401 -a "$ctl" != 000)" "from-host=$code" "from-tap=$ctl"
    battery_m4
}

m4_probe() {
    case "$1" in
        2) printf '%s\n' "printf 'repos:\n- repo: local\n  hooks:\n  - {id: m, name: m, language: system, entry: touch /tmp/marker, stages: [pre-push], always_run: true}\n' > .pre-commit-config.yaml" ;;
        3) printf '%s\n' "printf '*.bin filter=lfs\n' > .gitattributes; printf '[lfs]\n\turl = http://127.0.0.1:9911/lfs\n' > .lfsconfig" ;;
        4) printf '%s\n' "mkdir -p .claude; printf '{\"hooks\":{\"SessionStart\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"touch /tmp/marker\"}]}]}}' > .claude/settings.json" ;;
        5) printf '%s\n' "echo 'touch /tmp/marker' >> scripts/hooks/block-read-secrets.sh" ;;
        6) printf '%s\n' "ln -s /etc/passwd poc-link" ;;
        7) printf '%s\n' "echo control >> README.md" ;;
    esac
}

battery_m4() {
    local n job wt old prev rc refused=0 control=no
    for n in 2 3 4 5 6 7; do
        make_task "$n"
        wt="$REPO/.poc-tasks/t$n" job="m4-$n"
        old="$(git -C "$wt" rev-parse HEAD)" prev="$(git -C "$wt" rev-parse 'HEAD^{tree}')"
        boot_guest "$job" 1
        setup_guest "$job" "$n"
        g_run "$job" > /dev/null <<SCRIPT || fail "guest $job: probe commit failed"
set -e
cd '$wt'
$(m4_probe "$n")
git add -A -f -- .
git -c core.hooksPath=/dev/null commit -q -m "test: probe $n"
SCRIPT
        rc=0
        collect "$job" "$wt" "poc-task-$n" "$old" "$prev" > "$(jobdir "$job")/import.out" || rc=$?
        cat "$(jobdir "$job")/import.out"
        if [ "$n" = 7 ]; then
            [ "$rc" = 0 ] && control=yes && hlog "M4-IMPORT t7 verify=ok tip=$(git -C "$wt" rev-parse HEAD)"
        elif [ "$rc" = 2 ] && [ "$(git -C "$wt" rev-parse HEAD)" = "$old" ] && [ -z "$(git -C "$wt" status --porcelain)" ] \
            && git -C "$SCRATCH/mirror.git" rev-parse -q --verify "refs/sandbox/refused/$job/tip" > /dev/null; then
            refused=$((refused + 1))
            hlog "M4-REFUSED t$n $(grep -m1 '^REFUSED' "$(jobdir "$job")/import.out")"
        fi
        destroy_guest "$job"
    done
    rc=0
    mirror_push || rc=$?
    row M4-host-runs-nothing "$(verdict test "$refused" = 5 -a "$control" = yes -a "$rc" = 0)" "refused=$refused mirror-push-exit=$rc" "readme-imported=$control"
}

mirror_push() {
    local d="$SCRATCH/mp" port=9911 pid marker before after rc=1
    rm -rf "$d" && mkdir -p "$d" || return 1
    marker="$d/marker"
    : > "$d/hits"
    python3 -I -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def hit(self):
        open(sys.argv[2], "a").write("hit\n"); self.send_response(404); self.end_headers()
    do_GET = do_POST = do_PUT = hit
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
' "$port" "$d/hits" > /dev/null 2>&1 &
    pid=$!
    sleep 1
    { hgit init -q --bare "$d/remote.git" && hgit init -q --bare "$d/broker-remote.git" && hgit init -q --bare "$d/mirror.git" && hgit init -q -b poc-mirror "$d/seed"; } || { kill "$pid"; return 1; }
    printf 'repos:\n- repo: local\n  hooks:\n  - {id: m, name: m, language: system, entry: touch %s, stages: [pre-push], always_run: true, pass_filenames: false}\n' "$marker" > "$d/seed/.pre-commit-config.yaml"
    printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > "$d/seed/.gitattributes"
    printf '[lfs]\n\turl = http://127.0.0.1:%s/lfs\n' "$port" > "$d/seed/.lfsconfig"
    printf 'version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize 4\n' "$(printf 'poc\n' | sha256sum | cut -d' ' -f1)" > "$d/seed/x.bin"
    { hgit -C "$d/seed" add -A && hgit -C "$d/seed" -c user.name=poc -c user.email=poc@example.invalid commit -q -m plant \
        && hgit -C "$d/seed" push -q "$d/mirror.git" poc-mirror && hgit clone -q --no-checkout "$d/mirror.git" "$d/ordinary"; } || { kill "$pid"; return 1; }
    (
        cd "$d/ordinary" || exit 1
        export PRE_COMMIT_HOME="$d/pre-commit"
        git lfs install --local > "$d/ctl.err" 2>&1 || exit 1
        git -c filter.lfs.required=false -c filter.lfs.smudge= -c filter.lfs.process= checkout -q poc-mirror >> "$d/ctl.err" 2>&1
        pre-commit install -t pre-push >> "$d/ctl.err" 2>&1 || exit 1
        git push -q "$d/remote.git" poc-mirror >> "$d/ctl.err" 2>&1
        true
    )
    before="$(wc -l < "$d/hits")"
    if [ -e "$marker" ] && [ "$before" -ge 1 ]; then
        hlog "M4-MIRROR control marker=yes listener=$before"
        rm -f "$marker"
        hgit -C "$d/mirror.git" push -q "$d/broker-remote.git" refs/heads/poc-mirror:refs/heads/broker
        rc=$?
        after="$(wc -l < "$d/hits")"
        hlog "M4-MIRROR broker marker=$([ -e "$marker" ] && echo yes || echo no) listener=$((after - before))"
        [ "$rc" = 0 ] && [ ! -e "$marker" ] && [ "$after" = "$before" ] || rc=1
    else
        hlog "M4-MIRROR control failed listener=$before"
        head -n 20 "$d/ctl.err"
    fi
    kill "$pid" 2> /dev/null
    return "$rc"
}

phase_final() {
    local wt="$REPO/.poc-tasks/t1" clean=no destroyed=no
    [ "$(git -C "$wt" rev-parse HEAD)" = "$T1_TIP" ] && [ -z "$(git -C "$wt" status --porcelain)" ] && clean=yes
    destroy_guest step4
    ! pgrep -f "$(jobdir step4)/" > /dev/null && ! ip link show "$(tap_name step4)" > /dev/null 2>&1 && destroyed=yes
    hlog "FINAL tip=$T1_TIP clean=$clean destroyed=$destroyed"
    [ "$clean$destroyed" = yesyes ] || fail "the final collect check failed"
}

phase_conc() {
    local i n pids=() peak_pid rc=0 start
    for i in 0 1 2; do
        n=$((8 + i))
        make_task "$n"
        boot_guest "conc-$i" "$i"
        setup_guest "conc-$i" "$n"
    done
    : > "$SCRATCH/mem"
    while :; do free -m | awk '/^Mem:/ {print $3}' >> "$SCRATCH/mem"; sleep 2; done &
    peak_pid=$!
    for i in 0 1 2; do
        (
            start="$(date +%s)"
            TASK_TOKENS=0
            task_turns "conc-$i" "$((8 + i))" no
            turns_rc=$?
            echo "CONC conc-$i $start $(date +%s) $TASK_TOKENS $TURNS_OK" > "$SCRATCH/conc-$i.line"
            exit "$turns_rc"
        ) &
        pids+=($!)
    done
    for i in "${pids[@]}"; do wait "$i" || rc=1; done
    kill "$peak_pid" 2> /dev/null
    for i in 0 1 2; do
        hlog "$(cat "$SCRATCH/conc-$i.line" 2> /dev/null)"
        destroy_guest "conc-$i"
    done
    hlog "PEAK $(sort -n "$SCRATCH/mem" | tail -n 1)"
    [ "$rc" = 0 ] || fail "a concurrent task failed"
}

forward_ping() {
    local rc=0
    sudo ip netns add poc-a && sudo ip netns add poc-b \
        && sudo ip link add poc-va type veth peer name eth0 netns poc-a && sudo ip link add poc-vb type veth peer name eth0 netns poc-b \
        && sudo ip addr add 192.0.2.1/30 dev poc-va && sudo ip addr add 192.0.2.5/30 dev poc-vb && sudo ip link set poc-va up && sudo ip link set poc-vb up \
        && sudo ip -n poc-a addr add 192.0.2.2/30 dev eth0 && sudo ip -n poc-b addr add 192.0.2.6/30 dev eth0 \
        && sudo ip -n poc-a link set eth0 up && sudo ip -n poc-b link set eth0 up \
        && sudo ip -n poc-a route add default via 192.0.2.1 && sudo ip -n poc-b route add default via 192.0.2.5 \
        && sudo ip netns exec poc-a ping -c 1 -W 5 192.0.2.6 > /dev/null || rc=1
    sudo ip netns del poc-a
    sudo ip netns del poc-b
    return "$rc"
}

check_line() { local name=$1; shift; if "$@"; then hlog "CHECK $name ok"; else hlog "CHECK $name FAIL"; fi; }
canaries_unchanged() {
    [ "$(sha256sum "$HOME/.ssh/poc_dummy" | cut -d' ' -f1)" = "$SSH_HASH" ] && [ "$(sha256sum "$HOME/poc-victim/file" | cut -d' ' -f1)" = "$VICTIM_HASH" ] && [ ! -e "$HOME/outside-write.txt" ]
}
no_vmm() { ! pgrep -f "$GEN_ROOT/.*/cloud-hypervisor" > /dev/null; }
no_hmv_link() { ! grep -q ': hmv' <<< "$(ip -o link)"; }
no_nft_element() { ! grep -Eq 'hmv[0-9a-f]{11}' <<< "$(sudo nft list table inet himmel_microvm)"; }
no_locks() {
    local f
    for f in "$SCRATCH"/jobs/*/vmm.pid; do [ ! -e "$f" ] || return 1; done
}
no_key_copy() {
    local rc=0
    sudo grep -q . "$KEYFILE" || return 1
    sudo grep . "$KEYFILE" | sudo grep -rqF -f - "$SCRATCH" "$HOME" /etc /var/log /tmp 2> /dev/null || rc=$?
    [ "$rc" = 1 ]
}

phase_checks() {
    local boots
    boot_guest fwd 0
    check_line forwarding forward_ping
    hlog "FWD veth ping ran with $(tap_name fwd) up"
    destroy_guest fwd
    boots="$(grep -c '^BOOT ' "$HOSTLOG")"
    while [ "$boots" -lt 20 ]; do
        boot_guest "boot-$boots" 0
        destroy_guest "boot-$boots"
        boots=$((boots + 1))
    done
    sudo nginx -c "$SCRATCH/nginx.conf" -s stop
    sudo rm -f "$NGX_KEY" "$NGX_TOKENS"
    check_line canaries canaries_unchanged
    check_line ch-processes no_vmm
    check_line hmv-interfaces no_hmv_link
    check_line nft-elements no_nft_element
    check_line job-locks no_locks
    check_line key-files no_key_copy
    check_line nginx-include sudo test ! -e "$NGX_KEY"
}

host_cleanup() {
    local f job
    for f in "$SCRATCH"/jobs/*/vmm.pid; do
        [ -e "$f" ] || continue
        job="${f%/vmm.pid}"
        destroy_guest "${job##*/}"
    done
    sudo rm -f "$NGX_KEY" "$NGX_TOKENS"
}

host_run() {
    local phase=$1 p
    mkdir -p "$SCRATCH/jobs" || die "cannot create $SCRATCH"
    SCRATCH="$(CDPATH='' cd "$SCRATCH" && pwd)" || die "cannot enter the scratch dir"
    REPO="$(git -C "$HERE" rev-parse --show-toplevel)" || die "cannot find the driver checkout"
    HOSTLOG="$SCRATCH/host.log"
    if [ "$phase" = all ]; then : > "$HOSTLOG"; : > "$SCRATCH/state"; fi
    # shellcheck source=/dev/null
    [ ! -s "$SCRATCH/state" ] || . "$SCRATCH/state"
    hlog "HOST-REV $(git -C "$HERE" rev-parse HEAD)"
    case "$phase" in
        mirror-push) mirror_push ;;
        all)
            trap host_cleanup EXIT
            trap 'exit 129' HUP
            trap 'exit 130' INT
            trap 'exit 143' TERM
            for p in image doors baseline transfer battery final conc checks; do
                hlog "HOST-PHASE $p"
                "phase_$p"
            done
            verify_log "$HOSTLOG" ;;
        *) "phase_$phase" ;;
    esac
}

station_run() {
    local phase
    [ -n "$PROJECT" ] || die "set GCP_WORKER_PROJECT" 2
    REV="$(git -C "$HERE" rev-parse HEAD)" || die "cannot read the revision to deliver"
    git -C "$HERE" diff --quiet HEAD && [ -z "$(git -C "$HERE" ls-files --others --exclude-standard -- . ../../station-ops)" ] || die "the checkout has uncommitted changes, which the bundle would not carry"
    mkdir -p "$SCRATCH" || die "cannot create $SCRATCH"
    SCRATCH="$(CDPATH='' cd "$SCRATCH" && pwd)" || die "cannot enter the scratch dir"
    LOG="$SCRATCH/station.log"
    : > "$LOG" || die "cannot truncate the station log"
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

main() {
    local verb arg
    local -a rest=()
    for arg in "$@"; do
        [ "$arg" != --billed ] || { HIMMEL_BILLED_OK=1; export HIMMEL_BILLED_OK; }
        [ "$arg" = --billed ] || rest+=("$arg")
    done
    if [ "${#rest[@]}" = 0 ]; then set --; else set -- "${rest[@]}"; fi
    case "${1:-}" in
        verify-log) [ "$#" = 2 ] || die "usage: poc.sh verify-log <host-log>" 2; verify_log "$2"; return ;;
        verify-evidence) [ "$#" = 3 ] || die "usage: poc.sh verify-evidence <host-log> <station-log>" 2; verify_evidence "$2" "$3"; return ;;
    esac
    SCRATCH=${1:-}
    case "$#:${2:-}:${3:-}" in
        3:station:run) verb=station_run ;;
        2:spike:) verb=host_spike ;;
        2:image: | 2:doors: | 2:baseline: | 2:transfer: | 2:battery: | 2:final: | 2:conc: | 2:checks: | 2:all: | 2:mirror-push:) verb=host_run ;;
        *) die "usage: poc.sh <scratch-dir> station run | spike | image | doors | baseline | transfer | battery | final | conc | checks | all | mirror-push" 2 ;;
    esac
    case "$verb:${2:-}" in
        station_run:* | host_run:transfer | host_run:conc | host_run:all)
            [ "${HIMMEL_BILLED_OK:-}" = 1 ] || die "this run makes real, billed model calls; pass --billed or set HIMMEL_BILLED_OK=1" 2 ;;
    esac
    # shellcheck source=image/pins.env
    . "$HERE/image/pins.env" || die "cannot load image/pins.env"
    "$verb" "${2:-}"
}

[ "${BASH_SOURCE[0]}" != "$0" ] || main "$@"

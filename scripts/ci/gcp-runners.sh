#!/usr/bin/env bash
# gcp-runners.sh -- the ephemeral GCP spot CI runner pool.
# Run it on the station.
#
#   bash scripts/ci/gcp-runners.sh up [N]   top the pool back up to N live VMs (default 1, max 1)
#   bash scripts/ci/gcp-runners.sh watch N [--interval 60]   foreground loop: re-run `up N` every interval
#                                           while CI_GCP is on; on CI_GCP off or SIGTERM run `down` and exit
#   bash scripts/ci/gcp-runners.sh down     delete every pool VM, deregister offline gcp runners
#   bash scripts/ci/gcp-runners.sh status   list pool VMs and registered gcp runners
#
# Each VM is a SPOT instance (--max-run-duration, termination action DELETE)
# running gcp-runner-startup.sh: one --ephemeral runner labelled gcp, one job,
# then power off. ci.yml routes shell-unit-shard to [self-hosted, gcp] while
# repo variable CI_GCP is 'on' (dispatch or same-repo pull_request, operator accounts only);
# `gh variable set CI_GCP --body off` is the instant kill switch.
#
# No service-account key exists (org policy): every gcloud call impersonates
# the runner SA from the operator's own gcloud login. The runner VMs get no SA
# and no scopes. Each VM gets its OWN just-in-time runner config (one runner,
# one job, no shared token) as a metadata FILE, never an argv, plus the runner-side
# fork guard scripts/vm/ci-runner/job-started-hook.sh (ACTIONS_RUNNER_HOOK_JOB_STARTED).
# Once a runner is online `up` removes the jit-config key from that VM's metadata, so
# the config does not outlive its read; the proxy env of gcp-net.sh rides along as the
# proxy-env metadata file (the subnet has no other way out).
#
set -u

REPO="${GCP_RUNNERS_REPO:-yotamleo-org/Himmel}" # env-literal-ok: the pool repo, overridable by GCP_RUNNERS_REPO
PROJECT="${GCP_RUNNERS_PROJECT:-himmel-ci}"
SA="${GCP_RUNNERS_SA:-himmel-ci-runner@himmel-ci.iam.gserviceaccount.com}"
ZONE="${GCP_RUNNERS_ZONE:-us-central1-a}"
MACHINE="${GCP_RUNNERS_MACHINE:-e2-standard-4}"
MAX_RUN="75m"
IMAGE_FAMILY="${GCP_RUNNERS_IMAGE_FAMILY:-himmel-ci-runner}"
IMAGE_PROJECT="${GCP_RUNNERS_IMAGE_PROJECT:-$PROJECT}"
ONLINE_WAIT="${GCP_RUNNERS_ONLINE_WAIT:-600}"
ONLINE_POLL="${GCP_RUNNERS_ONLINE_POLL:-10}"
POOL_LABEL="himmel-ci-runner=gcp"
CPU_PIN=8
MAX_N=1
NET="${GCP_RUNNERS_NET:-himmel-ci-net}"
LOCKFILE="${GCP_RUNNERS_LOCK:-${HIMMEL_STATE_DIR:-$HOME/.himmel/state}/gcp-runners.lock}"
GCLOUD="${GCLOUD:-$HOME/google-cloud-sdk/bin/gcloud}"
GH="${GH:-gh}"
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "gcp-runners: $1" >&2; exit "${2:-1}"; }

take_lock() {
    mkdir -p "$(dirname "$LOCKFILE")" || die "cannot create the lock directory for $LOCKFILE"
    exec 9> "$LOCKFILE" || die "cannot open lock $LOCKFILE"
    # prim-ok: a non-blocking try-lock held on fd 9 for the whole command; with_lock blocks and wraps a single command, so a second runner would wait instead of refusing
    flock -n 9 || die "$1: another gcp-runners up or reap is already running, refusing to race it"
}

gc() { "$GCLOUD" "$@" --project="$PROJECT" --impersonate-service-account="$SA"; }

pool_vms() { gc compute instances list --filter="labels.himmel-ci-runner=gcp" --format="value(name,status,zone.basename())"; }

need_net() {
    gc compute networks subnets describe "$NET" --region="${ZONE%-*}" > /dev/null 2>&1 \
        || die "subnet $NET does not exist; create it with scripts/ci/gcp-net.sh first (never the default VPC)"
}

drop_jit() {
    local deadline=$((SECONDS + ONLINE_WAIT)) pending=("$@") left online vm failed=0
    while [ "${#pending[@]}" -gt 0 ]; do
        online="$("$GH" api --paginate "repos/$REPO/actions/runners" --jq '.runners[] | select(.status=="online") | .name')" || online=""
        left=()
        for vm in "${pending[@]}"; do
            if grep -qxF "$vm" <<< "$online" || [ "$SECONDS" -ge "$deadline" ]; then
                if ! gc compute instances remove-metadata "$vm" --zone="$ZONE" --keys=jit-config; then
                    echo "gcp-runners: could not remove jit-config from $vm, deleting it" >&2
                    gc compute instances delete "$vm" --zone="$ZONE" --quiet || echo "gcp-runners: could not delete $vm" >&2
                    failed=1
                fi
            else
                left+=("$vm")
            fi
        done
        pending=(${left[@]+"${left[@]}"})
        [ "${#pending[@]}" -eq 0 ] || sleep "$ONLINE_POLL"
    done
    return "$failed"
}

drop_runner() {
    local id
    id="$("$GH" api --paginate "repos/$REPO/actions/runners" --jq ".runners[] | select(.name==\"$1\") | .id")" || { echo "gcp-runners: could not list runners to delete the registration of $1" >&2; return 1; }
    [ -n "$id" ] || return 0
    "$GH" api -X DELETE "repos/$REPO/actions/runners/$id" || { echo "gcp-runners: could not delete the runner registration of $1 (id $id)" >&2; return 1; }
}

quota_preflight() {
    local q limit usage
    q="$(gc compute regions describe "${ZONE%-*}" --flatten=quotas --format="value(quotas.metric,quotas.limit,quotas.usage)")" || die "up: could not read the regional CPUS quota, refusing to create VMs blind"
    q="$(awk '$1=="CPUS" { print $2, $3 }' <<< "$q")"
    read -r limit usage <<< "$q"
    awk -v l="${limit:-x}" -v u="${usage:-x}" 'BEGIN { exit !(l ~ /^[0-9]+(\.[0-9]+)?$/ && u ~ /^[0-9]+(\.[0-9]+)?$/) }' || die "up: unreadable regional CPUS quota '$q', refusing to create VMs blind"
    awk -v l="$limit" -v u="$usage" -v n="$1" -v pin="$CPU_PIN" 'BEGIN { if (l + 0 > pin + 0) l = pin; exit !(u + n <= l + 0) }' \
        || die "up: regional CPUS quota has no headroom: usage $usage of limit $limit (pinned to $CPU_PIN), $1 more vCPU needed"
}

cmd_up() {
    local n="${1:-1}"
    case "$n" in ''|*[!0-9]*) die "up: N must be a positive integer, got '$n'" 2 ;; esac
    [ "$n" -ge 1 ] || die "up: N must be at least 1" 2
    [ "$n" -le "$MAX_N" ] || die "up: N=$n exceeds the hard max $MAX_N (the trial caps 8 vCPUs)" 2

    [ "${GCP_RUNNERS_UNAME:-$(uname -s)}" = Linux ] || die "up: Linux only (the pool lock needs flock)"
    need_net
    take_lock up

    local live=0 name status zone vms
    vms="$(pool_vms)" || die "pool discovery failed, refusing to create VMs for an unknown pool"
    while read -r name status zone; do
        [ -n "$name" ] || continue
        case "$status" in
            TERMINATED|STOPPED|SUSPENDED) gc compute instances delete "$name" --zone="${zone:-$ZONE}" --quiet || die "could not delete stopped VM $name" ;;
            *) live=$((live + 1)) ;;
        esac
    done <<< "$vms"

    local need=$((n - live))
    [ "$need" -gt 0 ] || { echo "gcp-runners: pool already has $live live VM(s), nothing to create"; return 0; }

    local vcpus="${MACHINE##*-}" shape="${MACHINE%-ext}"
    case "$shape" in *custom-*-*) vcpus="${shape%-*}"; vcpus="${vcpus##*-}" ;; esac
    case "$vcpus" in ''|*[!0-9]*) die "up: cannot derive the vCPU count from machine type $MACHINE" ;; esac
    quota_preflight $((need * 10#$vcpus))

    if [ -z "${GCP_RUNNERS_IMAGE_FAMILY:-}${GCP_RUNNERS_IMAGE_PROJECT:-}" ] \
        && ! gc compute images describe-from-family "$IMAGE_FAMILY" > /dev/null; then
        echo "gcp-runners: WARNING: no usable image family $IMAGE_FAMILY in $PROJECT, falling back to stock ubuntu-2404-lts-amd64; bake it: scripts/ci/gcp-image.sh bake" >&2
        IMAGE_FAMILY=ubuntu-2404-lts-amd64 IMAGE_PROJECT=ubuntu-os-cloud
    fi

    local tmpd i stamp vm probe created=()
    up_fail() { [ "${#created[@]}" -eq 0 ] || ONLINE_WAIT=0 drop_jit "${created[@]}"; die "$1"; }
    # shellcheck source=../lib/prim.sh
    . "$HERE/../lib/prim.sh" || die "cannot load scripts/lib/prim.sh"
    tmpd="$(tmpdir)" || die "mktemp failed"
    # shellcheck disable=SC2064  # expand now: tmpd is local and gone when the trap fires
    trap "rm -rf '$tmpd'" EXIT
    chmod 700 "$tmpd"
    bash "$HERE/gcp-net.sh" proxy-env > "$tmpd/proxy-env" || die "gcp-net.sh proxy-env failed"
    [ -s "$tmpd/proxy-env" ] || die "empty proxy env"
    stamp="$(date +%m%d%H%M%S)"
    for i in $(seq 1 "$need"); do
        vm="himmel-ci-$stamp-$i"
        "$GH" api -X POST "repos/$REPO/actions/runners/generate-jitconfig" \
            -f "name=$vm" -F runner_group_id=1 -f 'labels[]=self-hosted' -f 'labels[]=gcp' --jq .encoded_jit_config > "$tmpd/$vm.jit" \
            || up_fail "JIT config request failed for $vm"
        [ -s "$tmpd/$vm.jit" ] || up_fail "empty JIT config for $vm"
        if ! gc compute instances create "$vm" \
            --zone="$ZONE" --machine-type="$MACHINE" \
            --image-family="$IMAGE_FAMILY" --image-project="$IMAGE_PROJECT" \
            --boot-disk-size=50GB --boot-disk-type=pd-balanced \
            --provisioning-model=SPOT --max-run-duration="$MAX_RUN" --instance-termination-action=DELETE \
            --labels="$POOL_LABEL" \
            --network="$NET" --subnet="$NET" --no-address \
            --no-service-account --no-scopes \
            --metadata="runner-repo=$REPO" \
            --metadata-from-file="startup-script=$HERE/gcp-runner-startup.sh,job-started-hook=$HERE/../vm/ci-runner/job-started-hook.sh,check25-tools=$HERE/../vm/ci-runner/check25-tools.sh,proxy-env=$tmpd/proxy-env,jit-config=$tmpd/$vm.jit" \
            ; then
            if probe="$(gc compute instances describe "$vm" --zone="$ZONE" 2>&1)" || ! grep -qF "zones/$ZONE/instances/$vm' was not found" <<< "$probe"; then
                created+=("$vm")
            else
                drop_runner "$vm"
            fi
            up_fail "instances create failed for $vm (image family $IMAGE_FAMILY in $IMAGE_PROJECT; if it does not exist, bake it: scripts/ci/gcp-image.sh bake)"
        fi
        created+=("$vm")
    done
    drop_jit "${created[@]}" || die "jit-config cleanup failed, deleting the affected VM(s) was attempted; check 'status' for leftovers"
    echo "gcp-runners: created $need VM(s); pool target $n"
}

cmd_down() {
    local name status
    local zone vms ids id failed=0
    vms="$(pool_vms)" || die "pool discovery failed"
    while read -r name status zone; do
        [ -n "$name" ] || continue
        gc compute instances delete "$name" --zone="${zone:-$ZONE}" --quiet || failed=1
    done <<< "$vms"
    ids="$("$GH" api --paginate "repos/$REPO/actions/runners" --jq '.runners[] | select(.status=="offline" and any(.labels[]; .name=="gcp")) | .id')" || die "runner listing failed"
    while read -r id; do
        [ -n "$id" ] || continue
        "$GH" api -X DELETE "repos/$REPO/actions/runners/$id" || failed=1
    done <<< "$ids"
    [ "$failed" -eq 0 ] || die "down: at least one delete failed, the pool is not clean"
    echo "gcp-runners: pool deleted"
}

cmd_watch() {
    local n="${1:-1}" interval=60
    case "$n" in ''|*[!0-9]*) die "watch: N must be a positive integer, got '$n'" 2 ;; esac
    if [ "$n" -lt 1 ] || [ "$n" -gt "$MAX_N" ]; then die "watch: N must be 1..$MAX_N" 2; fi
    shift
    if [ "${1:-}" = "--interval" ]; then interval="${2:-}"; fi
    case "$interval" in ''|*[!0-9]*) die "watch: --interval must be a positive integer" 2 ;; esac
    [ "$interval" -ge 1 ] || die "watch: --interval must be at least 1" 2

    need_net
    local stop=0 var
    trap 'stop=1' TERM INT
    while [ "$stop" -eq 0 ]; do
        if var="$("$GH" variable get CI_GCP --repo "$REPO")"; then
            [ "$var" = "on" ] || { echo "gcp-runners: CI_GCP is '$var', stopping"; break; }
            ( cmd_up "$n" ) || echo "gcp-runners: top-up failed, retrying next interval" >&2
        else
            echo "gcp-runners: could not read CI_GCP, skipping this interval" >&2
        fi
        sleep "$interval" & wait $!
    done
    ( cmd_down )
}

epoch_of() {
    date -d "$1" +%s 2> /dev/null && return 0 # gnu-ok: BSD/macOS falls through to python3 below
    python3 -I -c 'import sys,datetime; print(int(datetime.datetime.fromisoformat(sys.argv[1]).timestamp()))' "$1" 2> /dev/null
}

cmd_reap() {
    local max_age=80 dry=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --max-age-min) [ $# -ge 2 ] || die "reap: --max-age-min needs a value" 2; max_age="$2"; shift 2 ;;
            --dry-run) dry=1; shift ;;
            *) die "reap: unknown argument '$1'" 2 ;;
        esac
    done
    case "$max_age" in ''|*[!0-9]*) die "reap: --max-age-min must be a positive integer, got '$max_age'" 2 ;; esac
    max_age=$((10#$max_age))
    [ "$max_age" -gt "${MAX_RUN%m}" ] || die "reap: --max-age-min must exceed the $MAX_RUN VM run limit, or a running job's VM would be reaped" 2
    if [ "$dry" -eq 0 ]; then
        [ "${GCP_RUNNERS_UNAME:-$(uname -s)}" = Linux ] || die "reap: Linux only (the pool lock needs flock)"
        take_lock reap
    fi

    local now="${GCP_RUNNERS_NOW:-$(date +%s)}" failed=0 name status zone created born vms ids id rname disks reason live=" "
    run_mut() {
        if [ "$dry" -eq 1 ]; then echo "DRY-RUN $*"; else "$@"; fi
    }
    vms="$(gc compute instances list --filter="labels.himmel-ci-runner=gcp" --format="value(name,status,zone.basename(),creationTimestamp)")" || die "reap: pool discovery failed"
    while read -r name status zone created; do
        [ -n "$name" ] || continue
        reason=""
        case "$status" in TERMINATED|STOPPED|SUSPENDED) reason="status $status" ;; esac
        if [ -z "$reason" ] && [ -n "$created" ]; then
            born="$(epoch_of "$created")" || born=""
            case "$born" in
                ''|*[!0-9]*) echo "gcp-runners: reap: unreadable creationTimestamp '$created' for $name, keeping it" >&2 ;;
                *) [ $((now - born)) -gt $((max_age * 60)) ] && reason="older than ${max_age}m" ;;
            esac
        fi
        [ -n "$reason" ] || { live="$live$name "; continue; }
        echo "gcp-runners: reap: deleting $name ($reason)"
        run_mut gc compute instances delete "$name" --zone="${zone:-$ZONE}" --quiet || { echo "gcp-runners: reap: could not delete $name" >&2; failed=1; }
    done <<< "$vms"
    disks="$(gc compute disks list --filter="name~^himmel-ci- AND -users:*" --format="value(name,zone.basename())")" || die "reap: disk discovery failed"
    while read -r name zone; do
        [ -n "$name" ] || continue
        echo "gcp-runners: reap: deleting unattached disk $name"
        run_mut gc compute disks delete "$name" --zone="${zone:-$ZONE}" --quiet || { echo "gcp-runners: reap: could not delete disk $name" >&2; failed=1; }
    done <<< "$disks"
    ids="$("$GH" api --paginate "repos/$REPO/actions/runners" --jq '.runners[] | select(.status=="offline" and any(.labels[]; .name=="gcp")) | "\(.id) \(.name)"')" || die "reap: runner listing failed"
    while read -r id rname; do
        [ -n "$id" ] || continue
        case "$live" in *" $rname "*) echo "gcp-runners: reap: keeping offline runner $rname, its VM is still booting or running"; continue ;; esac
        echo "gcp-runners: reap: deregistering offline runner $id"
        run_mut "$GH" api -X DELETE "repos/$REPO/actions/runners/$id" || { echo "gcp-runners: reap: could not deregister runner $id" >&2; failed=1; }
    done <<< "$ids"
    [ "$failed" -eq 0 ] || die "reap: at least one delete failed, orphans may remain"
    echo "gcp-runners: reap done"
}

cmd_status() {
    pool_vms || die "pool discovery failed"
    "$GH" api --paginate "repos/$REPO/actions/runners" --jq '.runners[] | select(any(.labels[]; .name=="gcp")) | "\(.name) \(.status)"'
}

case "${1:-}" in
    up) shift; cmd_up "$@" ;;
    down) cmd_down ;;
    watch) shift; cmd_watch "$@" ;;
    status) cmd_status ;;
    reap) shift; cmd_reap "$@" ;;
    *) die "usage: gcp-runners.sh up [N] | watch N [--interval S] | down | status | reap [--max-age-min M] [--dry-run]" 2 ;;
esac

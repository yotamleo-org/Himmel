#!/usr/bin/env bash
# gcp-image.sh -- bake the GCP CI runner image that carries the Check 25 prerequisites.
# Run on the station: gcp-image.sh bake [--dry-run] [--name NAME]. --dry-run prints each mutating gcloud call and runs none.
set -u

PROJECT="${GCP_RUNNERS_PROJECT:-himmel-ci}"
SA="${GCP_RUNNERS_SA:-himmel-ci-runner@himmel-ci.iam.gserviceaccount.com}"
ZONE="${GCP_RUNNERS_ZONE:-us-central1-a}"
NET="${GCP_RUNNERS_NET:-himmel-ci-net}"
FAMILY="${GCP_IMAGE_FAMILY:-himmel-ci-runner}"
BAKE_WAIT="${GCP_IMAGE_BAKE_WAIT:-900}"
BAKE_POLL="${GCP_IMAGE_BAKE_POLL:-15}"
GCLOUD="${GCLOUD:-$HOME/google-cloud-sdk/bin/gcloud}"
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "gcp-image: $1" >&2; exit "${2:-1}"; }

gc() { "$GCLOUD" "$@" --project="$PROJECT" --impersonate-service-account="$SA"; }

cmd_bake() {
    local dry=0 name="" stamp vm tmpd status="" serial waited=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1; shift ;;
            --name) [ $# -ge 2 ] || die "bake: --name needs a value" 2; name="$2"; shift 2 ;;
            *) die "bake: unknown argument '$1'" 2 ;;
        esac
    done
    stamp="$(date +%Y%m%d%H%M%S)"
    vm="himmel-ci-bake-$stamp"
    [ -n "$name" ] || name="himmel-ci-runner-$stamp"
    case "$name" in [a-z]*) ;; *) die "bake: image name '$name' must start with a lowercase letter" 2 ;; esac
    case "$name" in *[!a-z0-9-]*|*-) die "bake: image name '$name' must be lowercase letters, digits and dashes, not ending in a dash" 2 ;; esac
    [ "${#name}" -le 63 ] || die "bake: image name '$name' is over 63 characters" 2

    mut() { if [ "$dry" -eq 1 ]; then echo "DRY-RUN gcloud $*"; else gc "$@"; fi; }
    drop_build() { gc compute instances delete "$vm" --zone="$ZONE" --quiet || echo "gcp-image: could not delete build VM $vm, delete it by hand" >&2; gc compute disks delete "$vm" --zone="$ZONE" --quiet || echo "gcp-image: could not delete build disk $vm, delete it by hand" >&2; }

    # shellcheck source=../lib/prim.sh
    . "$HERE/../lib/prim.sh" || die "cannot load scripts/lib/prim.sh"
    tmpd="$(tmpdir)" || die "mktemp failed"
    # shellcheck disable=SC2064  # expand now: tmpd is local and gone when the trap fires
    trap "rm -rf '$tmpd'" EXIT
    chmod 700 "$tmpd"
    if [ "$dry" -eq 1 ]; then printf 'HTTPS_PROXY=http://PROXY:3128\n' > "$tmpd/proxy-env"
    else bash "$HERE/gcp-net.sh" proxy-env > "$tmpd/proxy-env" || die "gcp-net.sh proxy-env failed"; fi
    [ -s "$tmpd/proxy-env" ] || die "empty proxy env"
    cat > "$tmpd/bake-startup.sh" <<'BAKE'
#!/usr/bin/env bash
set -uo pipefail
md() { curl -fsS -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"; }
trap 'poweroff' EXIT
export DEBIAN_FRONTEND=noninteractive
while IFS='=' read -r k v; do
    case "$k" in HTTPS_PROXY|HTTP_PROXY|NO_PROXY|https_proxy|http_proxy|no_proxy) export "$k=$v" ;; esac
done <<< "$(md proxy-env)"
printf 'Acquire::http::Proxy "%s";\nAcquire::https::Proxy "%s";\n' "${http_proxy:-${HTTP_PROXY:-}}" "${https_proxy:-${HTTPS_PROXY:-}}" > /etc/apt/apt.conf.d/95ci-proxy
apt-get update -qq || exit 1
md check25-tools > /root/check25-tools.sh || exit 1
bash /root/check25-tools.sh && bash /root/check25-tools.sh --verify && rm -f /root/check25-tools.sh /etc/apt/apt.conf.d/95ci-proxy && echo "GCP-IMAGE-BAKE-OK" > /dev/ttyS0
BAKE

    mut compute instances create "$vm" --zone="$ZONE" --machine-type=e2-standard-4 \
        --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
        --boot-disk-size=50GB --boot-disk-type=pd-balanced --no-boot-disk-auto-delete \
        --network="$NET" --subnet="$NET" --no-address --no-service-account --no-scopes \
        --labels=himmel-ci-bake=1 \
        --metadata-from-file="startup-script=$tmpd/bake-startup.sh,check25-tools=$HERE/../vm/ci-runner/check25-tools.sh,proxy-env=$tmpd/proxy-env" \
        || { drop_build; die "bake: could not create the build VM"; }
    if [ "$dry" -eq 0 ]; then
        while [ "$waited" -lt "$BAKE_WAIT" ]; do
            status="$(gc compute instances describe "$vm" --zone="$ZONE" --format="value(status)")" || status=""
            [ "$status" = TERMINATED ] && break
            sleep "$BAKE_POLL"; waited=$((waited + BAKE_POLL))
        done
        [ "$status" = TERMINATED ] || { drop_build; die "bake: build VM did not power off in ${BAKE_WAIT}s"; }
        serial="$(gc compute instances get-serial-port-output "$vm" --zone="$ZONE" 2> /dev/null)" || serial=""
        grep -q 'GCP-IMAGE-BAKE-OK' <<< "$serial" \
            || { drop_build; die "bake: the provision did not report GCP-IMAGE-BAKE-OK"; }
    else
        echo "DRY-RUN wait for $vm TERMINATED and GCP-IMAGE-BAKE-OK on its serial port"
    fi
    mut compute images create "$name" --source-disk="$vm" --source-disk-zone="$ZONE" --family="$FAMILY" || { drop_build; die "bake: image create failed"; }
    mut compute instances delete "$vm" --zone="$ZONE" --quiet || die "bake: could not delete the build VM $vm"
    mut compute disks delete "$vm" --zone="$ZONE" --quiet || die "bake: could not delete the build disk $vm"
    echo "gcp-image: baked $name in family $FAMILY"
}

case "${1:-}" in
    bake) shift; cmd_bake "$@" ;;
    *) die "usage: gcp-image.sh bake [--dry-run] [--name NAME]" 2 ;;
esac

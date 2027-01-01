#!/usr/bin/env bash
# build-image.sh -- builds one microVM image generation on the GCP host or a test VM: kernel, initramfs, Ubuntu rootfs and image.lock.
# Usage: sudo bash scripts/vm/microvm/image/build-image.sh <out-dir> <himmel-repo-holding-refs/poc/pin> <cloud-hypervisor-binary>
set -uo pipefail
set -E
trap 'echo "build-image: failed at line $LINENO" >&2; exit 1' ERR

die() { echo "build-image: $1" >&2; exit "${2:-1}"; }

[ $# -eq 3 ] || die "usage: build-image.sh <out-dir> <himmel-repo> <cloud-hypervisor>" 2
out=$1 repo=$2 vmm=$3
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(CDPATH='' cd "$HERE/../../../.." && pwd)"
# shellcheck source=../../../machine-setup/installer-pins.sh
. "$ROOT/scripts/machine-setup/installer-pins.sh"
# shellcheck source=pins.env
. "$HERE/pins.env"
nvmrc="$(tr -d '[:space:]' < "$ROOT/.nvmrc")"
[ "${NODE_VERSION%%.*}" = "${nvmrc%%.*}" ] || die "the pinned node $NODE_VERSION does not match .nvmrc $nvmrc"
bun="$(tr -d '[:space:]' < "$ROOT/.bun-version")"
[[ "$bun" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die ".bun-version is not a plain version"

fs="$out/rootfs-tree" tree="$out/initramfs" dl="$out/downloads"
[ ! -e "$fs" ] || die "$fs exists; give an empty out dir"
mkdir -p "$fs" "$tree" "$dl"

unmount() { local m; for m in dev/pts dev proc sys; do ! mountpoint -q "$fs/$m" || umount "$fs/$m"; done; }
trap unmount EXIT

pin_fetch "https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-$UBUNTU_BASE_VERSION-base-amd64.tar.gz" \
    "$UBUNTU_BASE_SHA256" "$dl/base.tar.gz"
tar -xzf "$dl/base.tar.gz" -C "$fs" --numeric-owner
mount -t proc proc "$fs/proc"
mount -t sysfs sys "$fs/sys"
mount --bind /dev "$fs/dev"
mount --bind /dev/pts "$fs/dev/pts"
rm -f "$fs/etc/resolv.conf"
cp -L /etc/resolv.conf "$fs/etc/resolv.conf"
in_fs() { chroot "$fs" /usr/bin/env -i PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root DEBIAN_FRONTEND=noninteractive "$@"; }
in_fs apt-get update -qq
in_fs apt-get install -y -qq --no-install-recommends bash git jq python3 python3-yaml bubblewrap shellcheck pre-commit curl unzip ca-certificates socat iproute2 xz-utils

pin_fetch "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-x64.tar.xz" "$NODE_TARBALL_SHA256" "$dl/node.tar.xz"
tar -xJf "$dl/node.tar.xz" -C "$fs/usr/local" --strip-components=1 --no-same-owner
pin_fetch "https://downloads.claude.ai/claude-code-releases/$CLAUDE_VERSION/linux-x64/claude" "$CLAUDE_LINUX_X64_SHA256" "$dl/claude"
install -m 0755 "$dl/claude" "$fs/usr/local/bin/claude"
rel="https://github.com/oven-sh/bun/releases/download/bun-v$bun"
pin_fetch "$rel/bun-linux-x64.zip" "$(bun_sha256 "$bun")" "$dl/bun-linux-x64.zip"
curl -fsSL --proto '=https' -o "$dl/SHASUMS256.txt" "$rel/SHASUMS256.txt"
(cd "$dl" && grep ' bun-linux-x64.zip$' SHASUMS256.txt | sha256sum -c -) || die "bun does not match the upstream SHASUMS"
python3 -m zipfile -e "$dl/bun-linux-x64.zip" "$dl/bun-x"
install -m 0755 "$dl/bun-x/bun-linux-x64/bun" "$fs/usr/local/bin/bun"

in_fs useradd --uid 1000 --create-home --shell /bin/bash worker
git init -q "$fs/opt/himmel"
git -C "$fs/opt/himmel" -c safe.directory='*' -c protocol.file.allow=always fetch -q "$repo" refs/poc/pin
git -C "$fs/opt/himmel" checkout -q --detach FETCH_HEAD
[ "$(git -C "$fs/opt/himmel" rev-parse HEAD)" = "$HIMMEL_PIN" ] || die "the himmel clone is not at the pin $HIMMEL_PIN"
in_fs git config --system --add safe.directory '*'
in_fs bash -c 'cd /opt/himmel && PRE_COMMIT_HOME=/opt/pre-commit pre-commit install-hooks'
hooks="$(in_fs python3 -I -c '
import yaml
for r in yaml.safe_load(open("/opt/himmel/.pre-commit-config.yaml"))["repos"]:
    if r["repo"] in ("local", "meta"):
        continue
    deps = sorted(d for h in r["hooks"] for d in h.get("additional_dependencies", []))
    print("# hook", r["repo"], r["rev"], ",".join(deps) or "-")
')"
in_fs chown -R worker:worker /opt/pre-commit
in_fs chown -R worker:worker /opt/himmel
install -m 0755 "$HERE/guest-agent.sh" "$fs/usr/local/sbin/guest-agent"
install -m 0755 "$HERE/guest-dispatch.sh" "$fs/usr/local/sbin/guest-dispatch"
unmount
: > "$fs/etc/resolv.conf"

kver="$(uname -r)"
mkdir -p "$tree/bin" "$tree/dev" "$tree/proc" "$tree/lower" "$tree/scratch" "$tree/newroot" "$tree/modules"
install -m 0755 "$(command -v busybox)" "$tree/bin/busybox"
install -m 0755 "$HERE/guest-init.sh" "$tree/init"
deps="$(for m in virtio_pci virtio_blk virtio_net ext4 overlay vmw_vsock_virtio_transport; do modprobe -S "$kver" --show-depends "$m" || exit 1; done)"
n=10
while read -r verb ko _; do
    [ "$verb" = insmod ] || continue
    name="$(basename "$ko")"
    name="${name%%.ko*}"
    ! compgen -G "$tree/modules/[0-9][0-9]-$name.ko" > /dev/null || continue
    case "$ko" in
        *.zst) zstd -q -d -o "$tree/modules/$n-$name.ko" "$ko" ;;
        *) cp "$ko" "$tree/modules/$n-$name.ko" ;;
    esac
    n=$((n + 1))
done <<< "$deps"
(cd "$tree" && find . | cpio -o -H newc --quiet | gzip) > "$out/initramfs.cpio.gz"
cp "/boot/vmlinuz-$kver" "$out/vmlinuz"
size_mb=$(($(du -sm "$fs" | cut -f1) * 5 / 4 + 512)) # gnu-ok: host side, runs on the Ubuntu VM
mke2fs -q -t ext4 -d "$fs" "$out/rootfs.img" "${size_mb}M"
install -m 0755 "$vmm" "$out/cloud-hypervisor"

{
    echo "# recipe $(git -c safe.directory='*' -C "$ROOT" rev-parse HEAD)"
    echo "# himmel-pin $HIMMEL_PIN"
    echo "# ubuntu-base $UBUNTU_BASE_VERSION $UBUNTU_BASE_SHA256"
    echo "# claude $CLAUDE_VERSION"
    echo "# node $NODE_VERSION"
    echo "# bun $bun"
    echo "# cloud-hypervisor $CH_VERSION $CH_SHA256"
    printf '%s\n' "$hooks"
    (cd "$out" && sha256sum vmlinuz initramfs.cpio.gz rootfs.img cloud-hypervisor)
} > "$out/image.lock"
rm -rf --one-file-system "$fs" "$tree" "$dl"

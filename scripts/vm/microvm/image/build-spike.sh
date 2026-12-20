#!/usr/bin/env bash
# build-spike.sh -- builds the spike image on the GCP host: the running kernel, an initramfs with the socat dispatcher and a small ext4 rootfs.
# Usage: bash scripts/vm/microvm/image/build-spike.sh <out-dir>   (writes vmlinuz, initramfs.cpio.gz, rootfs.img; needs sudo to read the kernel)
set -uo pipefail

die() { echo "build-spike: $1" >&2; exit "${2:-1}"; }

[ $# -eq 1 ] || die "usage: build-spike.sh <out-dir>" 2
out=$1
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
kver="$(uname -r)"
tree="$out/initramfs" root="$out/rootfs-tree"
rm -rf "$tree" "$root" "$out/rootfs.img" || die "cannot clear $out"
mkdir -p "$tree/bin" "$tree/dev" "$tree/proc" "$tree/mnt" "$tree/modules" "$root" || die "cannot create $tree"

install -m 0755 "$(command -v busybox)" "$tree/bin/busybox" || die "cannot add busybox"
socat="$(command -v socat)" || die "socat is missing"
install -m 0755 "$socat" "$tree/bin/socat" || die "cannot add socat"
libs="$(ldd "$socat" | grep -o '/[^ ]*')" || die "cannot list the libraries of $socat"
for lib in $libs; do
    { mkdir -p "$tree$(dirname "$lib")" && cp "$lib" "$tree$lib"; } || die "cannot copy $lib"
done

deps="$(for m in virtio_pci virtio_blk ext4 vmw_vsock_virtio_transport; do modprobe -S "$kver" --show-depends "$m" || exit 1; done)" || die "modprobe failed"
n=10
while read -r verb ko _; do
    [ "$verb" = insmod ] || continue
    name="$(basename "$ko")"
    name="${name%%.ko*}"
    ! compgen -G "$tree/modules/[0-9][0-9]-$name.ko" > /dev/null || continue
    case "$ko" in
        *.zst) zstd -q -d -o "$tree/modules/$n-$name.ko" "$ko" || die "cannot unpack $ko" ;;
        *) cp "$ko" "$tree/modules/$n-$name.ko" || die "cannot copy $ko" ;;
    esac
    n=$((n + 1))
done <<< "$deps"

install -m 0755 "$HERE/init.sh" "$tree/init" || die "cannot add init"
install -m 0755 "$HERE/dispatch.sh" "$tree/bin/dispatch" || die "cannot add the dispatcher"
(cd "$tree" && find . | cpio -o -H newc --quiet | gzip) > "$out/initramfs.cpio.gz" || die "cannot pack the initramfs"

# shellcheck disable=SC2024
sudo cat "/boot/vmlinuz-$kver" > "$out/vmlinuz" || die "cannot read the kernel"

echo himmel-spike > "$root/spike-root" || die "cannot write the rootfs marker"
mke2fs -q -t ext4 -d "$root" "$out/rootfs.img" 16M || die "cannot make the rootfs"

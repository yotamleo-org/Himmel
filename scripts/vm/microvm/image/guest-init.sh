#!/bin/busybox sh
# guest-init.sh -- /init of the full image: mounts the read-only rootfs under an overlay on the per-run scratch disk and starts the agent.
# shellcheck shell=sh
bb=/bin/busybox
$bb mount -t devtmpfs devtmpfs /dev
$bb mount -t proc proc /proc
for m in /modules/*.ko; do
    [ ! -e "$m" ] || $bb insmod "$m"
done
i=0
while { [ ! -b /dev/vda ] || [ ! -b /dev/vdb ]; } && [ "$i" -lt 50 ]; do
    $bb sleep 0.1
    i=$((i + 1))
done
$bb mount -t ext4 -o ro /dev/vda /lower || echo "init: cannot mount /dev/vda" > /dev/console
$bb mount -t ext4 /dev/vdb /scratch || echo "init: cannot mount /dev/vdb" > /dev/console
$bb mkdir -p /scratch/upper /scratch/work
$bb mount -t overlay -o lowerdir=/lower,upperdir=/scratch/upper,workdir=/scratch/work overlay /newroot
$bb mount --move /dev /newroot/dev
$bb mount --move /proc /newroot/proc
exec $bb switch_root /newroot /usr/local/sbin/guest-agent

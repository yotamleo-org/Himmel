#!/bin/busybox sh
# init.sh -- /init of the spike initramfs: loads the modules, mounts the rootfs read-only and serves the vsock dispatcher.
# shellcheck shell=sh
bb=/bin/busybox
$bb mount -t devtmpfs devtmpfs /dev
$bb mount -t proc proc /proc
for m in /modules/*.ko; do
    [ ! -e "$m" ] || $bb insmod "$m"
done
i=0
while [ ! -b /dev/vda ] && [ "$i" -lt 50 ]; do
    $bb sleep 0.1
    i=$((i + 1))
done
$bb mount -t ext4 -o ro /dev/vda /mnt || echo "init: cannot mount /dev/vda" > /dev/console
exec /bin/socat VSOCK-LISTEN:1024,fork,reuseaddr EXEC:/bin/dispatch

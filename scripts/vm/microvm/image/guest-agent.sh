#!/bin/bash
# guest-agent.sh -- the guest's pid 1: configures the one interface from the kernel command line and serves the vsock dispatcher.
export PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
mount -t sysfs sysfs /sys
mount -t tmpfs tmpfs /run
mount -t tmpfs tmpfs /tmp
mkdir -p /dev/pts /dev/shm
mount -t devpts devpts /dev/pts
mount -t tmpfs tmpfs /dev/shm
ln -snf /proc/self/fd /dev/fd
ln -snf /proc/self/fd/0 /dev/stdin
ln -snf /proc/self/fd/1 /dev/stdout
ln -snf /proc/self/fd/2 /dev/stderr
read -r cmdline < /proc/cmdline
ip_cidr="" gateway=""
for word in $cmdline; do
    case "$word" in
        poc.ip=*) ip_cidr="${word#poc.ip=}" ;;
        poc.gw=*) gateway="${word#poc.gw=}" ;;
    esac
done
ip link set lo up
ip link set eth0 up
ip addr add "$ip_cidr" dev eth0
ip route add default via "$gateway"
exec socat VSOCK-LISTEN:1024,fork,reuseaddr EXEC:/usr/local/sbin/guest-dispatch

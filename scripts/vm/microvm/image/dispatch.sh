#!/bin/busybox sh
# dispatch.sh -- one vsock connection: reads one verb line and answers it (the spike knows `ping` only).
# shellcheck shell=sh
read -r verb
case "$verb" in
    ping)
        if [ -e "${SPIKE_MNT:-/mnt}/spike-root" ]; then
            echo "PONG rootfs=ok"
        else
            echo "PONG rootfs=missing"
        fi ;;
    *) echo "ERR unknown verb" ;;
esac

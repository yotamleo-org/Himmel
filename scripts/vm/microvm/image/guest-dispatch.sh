#!/bin/bash
# guest-dispatch.sh -- one vsock connection, one verb: ping, workdir <path>, push <path, relative to the worker home> <bytes>, out <path> <cap>, run <bytes> (a script, run as worker).
export PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
read -r verb a b
home="$(getent passwd worker | cut -d: -f6)"
case "$verb" in
    ping)
        echo "PONG rootfs=ok" ;;
    workdir)
        install -d -o worker -g worker "$a" && echo OK ;;
    push)
        case "$a" in /*) ;; *) a="$home/$a" ;; esac
        install -d -o worker -g worker "$(dirname "$a")"
        head -c "$b" > "$a"
        chown worker:worker "$a"
        [ "$(stat -c %s "$a")" = "$b" ] && echo OK || echo "ERR short push" ;; # gnu-ok: guest side, Ubuntu rootfs
    out)
        { [ -f "$a" ] && [ ! -L "$a" ] && [ "$(stat -c %s "$a")" -le "$b" ]; } || exit 1 # gnu-ok: guest side, Ubuntu rootfs
        cat "$a" ;;
    run)
        script="$(mktemp /tmp/run.XXXXXX)" || exit 1
        head -c "$a" > "$script"
        chmod 0755 "$script"
        rc=0
        setpriv --reuid=worker --regid=worker --init-groups env -i HOME="$home" USER=worker PATH="$PATH" bash "$script" < /dev/null 2>&1 || rc=$?
        rm -f "$script"
        printf '\nEXIT %s\n' "$rc" ;;
    *)
        echo "ERR unknown verb" ;;
esac

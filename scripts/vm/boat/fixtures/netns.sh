#!/usr/bin/env bash
# netns.sh — run one boat test case in a private network and mount namespace.
# Usage: netns.sh <case-dir> <command> [args...]
# Exit: the command's status, or 97 when the isolation itself could not be set up.
# Inside: a private passwd/group, loopback only with every IPv4 address routed to it,
# sinkholes on 22/80/443 logging to <case>/sink/log, and observing wrappers over
# /usr/bin/curl and /usr/bin/ssh logging to <case>/exec.log.
# Synthetic values the observers look for: <case>/observe.key and <case>/observe.body.
set -u

die() { echo "netns: setup failed: $*" >&2; exit 97; }

if [ "${1:-}" != --inner ]; then
    [ "$#" -ge 2 ] || die "usage"
    mkdir -p "$1" || die "case dir"
    exec unshare -rnm bash "$0" --inner "$@"
fi
shift
CASE="$(cd "$1" && pwd -P)" || die "case dir"
shift
mkdir -p "$CASE/bin" "$CASE/sink" "$CASE/home-root" "$CASE/home-user" || die "dirs"
printf 'root:x:0:0:root:%s:/bin/sh\nuser:x:1000:1000:user:%s:/bin/sh\nsshd:x:74:74:sshd:/run/sshd:/usr/bin/nologin\nnobody:x:65534:65534:nobody:/:/usr/bin/nologin\n' \
    "$CASE/home-root" "$CASE/home-user" >"$CASE/passwd" || die "passwd"
printf 'root:x:0:\nuser:x:1000:\nsshd:x:74:\nnobody:x:65534:\n' >"$CASE/group" || die "group"
mount --bind "$CASE/passwd" /etc/passwd || die "bind passwd"
mount --bind "$CASE/group" /etc/group || die "bind group"
ip link set lo up || die "lo"
ip route add local 0.0.0.0/0 dev lo || die "anyip route"

SINK="$CASE/sink/log"
: >"$SINK" || die "sink log"
python3 - "$SINK" "$CASE/sink.ready" <<'PY' &
import os, select, socket, sys
log = open(sys.argv[1], "a", buffering=1)
socks = []
for port in (22, 80, 443):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", port))
    s.listen(16)
    socks.append(s)
open(sys.argv[2], "w").close()
while True:  # t13b-ok: the sinkhole ends when its parent exits
    for s in select.select(socks, [], [], 1)[0]:
        c, _ = s.accept()
        log.write("%s:%d\n" % c.getsockname()[:2])
        c.close()
    if os.getppid() == 1:
        break
PY
SINK_PID=$!
trap 'kill "$SINK_PID" 2>/dev/null' EXIT
for _ in $(seq 100); do [ -e "$CASE/sink.ready" ] && break; sleep 0.05; done
[ -e "$CASE/sink.ready" ] || die "sinkhole"

(exec 3<>/dev/tcp/192.0.2.1/443) 2>/dev/null || die "anyip probe"
for _ in $(seq 40); do grep -qx '192.0.2.1:443' "$SINK" && break; sleep 0.05; done
grep -qx '192.0.2.1:443' "$SINK" || die "sinkhole did not log the probe"
: >"$SINK"

[ -e "$CASE/observe.key" ] || : >"$CASE/observe.key"
[ -e "$CASE/observe.body" ] || : >"$CASE/observe.body"
: >"$CASE/exec.log"
for tool in curl ssh; do
    : >"$CASE/bin/$tool.real" || die "real $tool"
    mount --bind "/usr/bin/$tool" "$CASE/bin/$tool.real" || die "bind real $tool"
    cat >"$CASE/bin/$tool.observe" <<EOF
#!/bin/bash
key="\$(/usr/bin/cat '$CASE/observe.key')" body="\$(/usr/bin/cat '$CASE/observe.body')"
hk=false hb=false
for a in "\$@"; do
    [ -n "\$key" ] && [[ "\$a" == *"\$key"* ]] && hk=true
    [ -n "\$body" ] && [[ "\$a" == *"\$body"* ]] && hb=true
done
names="\$(compgen -e | /usr/bin/grep -vx -e PWD -e SHLVL -e _ -e OLDPWD | /usr/bin/sort | /usr/bin/tr '\n' ,)"
printf 'argv0=%s first=%s env=%s key_in_argv=%s body_in_argv=%s\n' "\$0" "\${1:-}" "\${names%,}" "\$hk" "\$hb" >>'$CASE/exec.log'
exec -a "\$0" '$CASE/bin/$tool.real' "\$@"
EOF
    chmod 755 "$CASE/bin/$tool.observe" || die "chmod $tool"
    mount --bind "$CASE/bin/$tool.observe" "/usr/bin/$tool" || die "bind observer $tool"
done

"$@"

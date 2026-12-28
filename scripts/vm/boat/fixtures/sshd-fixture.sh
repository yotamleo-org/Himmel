#!/usr/bin/env bash
# sshd-fixture.sh — an unprivileged sshd on the test namespace's loopback.
# Usage (inside netns.sh): sshd-fixture.sh start <dir> <port> <guest-port>
#   starts sshd for user "user" (uid 1000 of the private passwd), keys in <dir>:
#   job (client key), known_hosts, known_hosts.wrong, sshd.pid.
# Exit: 0 listening, 97 setup failure.
set -u
die() { echo "sshd-fixture: setup failed: $*" >&2; exit 97; }
[ "${1:-}" = start ] && [ "$#" -eq 4 ] || die "usage"
DIR="$2" PORT="$3" GUEST="$4"
SSHD="$(PATH="$PATH:/usr/sbin" command -v sshd)" || die "no sshd"
mkdir -p "$DIR" || die "dir"
for k in host job other; do
    ssh-keygen -q -t ed25519 -N '' -C "$k" -f "$DIR/$k" || die "keygen $k"
done
cp "$DIR/job.pub" "$DIR/authorized_keys" || die "authorized_keys"
printf '[127.0.0.1]:%s %s\n' "$PORT" "$(cut -d' ' -f1,2 "$DIR/host.pub")" >"$DIR/known_hosts"
printf '[127.0.0.1]:%s %s\n' "$PORT" "$(cut -d' ' -f1,2 "$DIR/other.pub")" >"$DIR/known_hosts.wrong"
cat >"$DIR/sshd_config" <<EOF
ListenAddress 127.0.0.1
Port $PORT
HostKey $DIR/host
PidFile $DIR/sshd.pid
AuthorizedKeysFile $DIR/authorized_keys
StrictModes no
UsePAM no
PasswordAuthentication no
AllowTcpForwarding remote
PermitListen 127.0.0.1:$GUEST
PermitTTY no
AllowUsers user
EOF
unshare --user --map-user=1000 --map-group=1000 "$SSHD" -D -e -f "$DIR/sshd_config" >"$DIR/sshd.log" 2>&1 &
echo $! >"$DIR/launcher.pid"
for _ in $(seq 100); do
    (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && exit 0
    sleep 0.05
done
die "sshd did not listen: $(cat "$DIR/sshd.log")"

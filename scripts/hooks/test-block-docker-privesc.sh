#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-docker-privesc.sh.
#
# Usage: bash scripts/hooks/test-block-docker-privesc.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
#
# The paired test IS the spec: every row mirrors the BLOCK/ALLOW matrix in
# specs/design/2026-06-20-block-docker-privesc-design.md.
#
# SC2016: many rows pass a LITERAL $HOME / $PWD into the JSON command on purpose
# (the hook does its own expansion), so single quotes around them are intentional.
# shellcheck disable=SC2016
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-docker-privesc.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK" 2>/dev/null || true

FAILED=0

run_case() {
    local input="$1"
    local env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        printf '%s' "$input" | env "$env_assign" bash "$HOOK" >/dev/null 2>&1
    else
        printf '%s' "$input" | bash "$HOOK" >/dev/null 2>&1
    fi
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

j_bash()  { printf '{"tool_name":"Bash","tool_input":{"command":%s}}'  "$(printf '%s' "$1" | jq -Rs .)"; }

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
assert_rc "14008 every check starts with a language" 'C|en_US.UTF-8|unset|' "$lang_seen"

assert_rc "motivating: -v /etc:/host-etc:rw + install" 2 "$(run_case "$(j_bash 'docker run --rm --pull=never -v /etc:/host-etc:rw ubuntu:22.04 /usr/bin/install -m 0644 -o 0 -g 0 /host-etc/sddm.conf.bak /host-etc/sddm.conf')")"
assert_rc "-v /:/host (root, any mode)"        2 "$(run_case "$(j_bash 'docker run -v /:/host alpine cat /host/etc/shadow')")"
assert_rc "-v /root:/r"                         2 "$(run_case "$(j_bash 'docker run -v /root:/r img sh')")"
assert_rc "-v ~/.ssh:/k (tilde expand)"        2 "$(run_case "$(j_bash 'docker run -v ~/.ssh:/k img sh')")"
assert_rc "-v \$HOME/.ssh:/k (HOME expand)"     2 "$(run_case "$(j_bash 'docker run -v $HOME/.ssh:/k img sh')")"
assert_rc "--mount source=/etc"                2 "$(run_case "$(j_bash 'docker run --mount type=bind,source=/etc,target=/h img sh')")"
assert_rc "-v docker.sock"                      2 "$(run_case "$(j_bash 'docker run -v /var/run/docker.sock:/s img sh')")"
assert_rc "--privileged"                        2 "$(run_case "$(j_bash 'docker run --privileged img sh')")"
assert_rc "--pid=host"                          2 "$(run_case "$(j_bash 'docker run --pid=host img sh')")"
assert_rc "--pid host (space)"                  2 "$(run_case "$(j_bash 'docker run --pid host img sh')")"
assert_rc "--user 0"                            2 "$(run_case "$(j_bash 'docker run --user 0 img sh')")"
assert_rc "-u0 (glued)"                         2 "$(run_case "$(j_bash 'docker run -u0 img sh')")"
assert_rc "--user=root"                         2 "$(run_case "$(j_bash 'docker run --user=root img sh')")"
assert_rc "--cap-add=DAC_READ_SEARCH"          2 "$(run_case "$(j_bash 'docker run --cap-add=DAC_READ_SEARCH img sh')")"
assert_rc "--cap-add SYS_ADMIN (space)"        2 "$(run_case "$(j_bash 'docker run --cap-add SYS_ADMIN img sh')")"
assert_rc "--volumes-from"                      2 "$(run_case "$(j_bash 'docker run --volumes-from other img sh')")"
assert_rc "--device /dev/sda (block device)"   2 "$(run_case "$(j_bash 'docker run --device /dev/sda img sh')")"
assert_rc "-v /usr:/u:rw (sys-integrity rw)"   2 "$(run_case "$(j_bash 'docker run -v /usr:/u:rw img sh')")"
assert_rc "-v /usr:/u (no mode = writable)"    2 "$(run_case "$(j_bash 'docker run -v /usr:/u img sh')")"
assert_rc "-v /etc/../etc (normalise)"         2 "$(run_case "$(j_bash 'docker run -v /etc/../etc:/h img sh')")"
assert_rc "Windows C:\\Users\\me (drive-colon)" 2 "$(run_case "$(j_bash 'docker run -v C:\Users\me:/d img sh')")"
assert_rc "docker cp /etc/shadow (host src)"   2 "$(run_case "$(j_bash 'docker cp /etc/shadow ctr:/x')")"
assert_rc "podman run -v /etc:/h:rw"           2 "$(run_case "$(j_bash 'podman run -v /etc:/h:rw img sh')")"
assert_rc "sudo docker run --privileged"       2 "$(run_case "$(j_bash 'sudo docker run --privileged img sh')")"
assert_rc "docker container run --privileged" 2 "$(run_case "$(j_bash 'docker container run --privileged img sh')")"
assert_rc "docker container cp /etc/shadow"    2 "$(run_case "$(j_bash 'docker container cp /etc/shadow ctr:/x')")"
assert_rc "--privileged=true"                  2 "$(run_case "$(j_bash 'docker run --privileged=true img sh')")"
assert_rc "--privileged=1"                     2 "$(run_case "$(j_bash 'docker run --privileged=1 img sh')")"
assert_rc "--privileged=false"                 0 "$(run_case "$(j_bash 'docker run --privileged=false img sh')")"
assert_rc "flag after image is a container arg" 0 "$(run_case "$(j_bash 'docker run --rm alpine echo --privileged')")"
assert_rc "flag after container name (exec)"   0 "$(run_case "$(j_bash 'docker exec -it ctr id -u 0')")"
assert_rc "value flags before --privileged"    2 "$(run_case "$(j_bash 'docker run --name web -e A=1 --privileged img')")"
assert_rc "unknown bool before --privileged"   2 "$(run_case "$(j_bash 'docker run --newbool --privileged img')")"
assert_rc "quoted spaced value then flag"      2 "$(run_case "$(j_bash 'docker run -e "A=x y" --privileged img')")"
assert_rc "unreadable word then flag"          2 "$(run_case "$(j_bash 'docker run $OPTS --privileged img')")"
assert_rc "PowerShell splat then flag"         2 "$(run_case "$(printf '{"tool_name":"PowerShell","tool_input":{"command":"docker run @opts --privileged img"}}')")"
assert_rc "PowerShell flag after image"         0 "$(run_case "$(printf '{"tool_name":"PowerShell","tool_input":{"command":"docker run --rm alpine echo --privileged"}}')")"
assert_rc "redirect then flag"                 2 "$(run_case "$(j_bash 'docker run >log --privileged img')")"

assert_rc "docker ps"                          0 "$(run_case "$(j_bash 'docker ps')")"
assert_rc "docker build ."                     0 "$(run_case "$(j_bash 'docker build .')")"
assert_rc "docker run --rm alpine echo hi"     0 "$(run_case "$(j_bash 'docker run --rm alpine echo hi')")"
assert_rc "docker logs x"                      0 "$(run_case "$(j_bash 'docker logs x')")"
assert_rc "docker compose up"                  0 "$(run_case "$(j_bash 'docker compose up')")"
assert_rc "compose run --privileged"           2 "$(run_case "$(j_bash 'docker compose run --privileged web sh')")"
assert_rc "compose run --privileged=true"      2 "$(run_case "$(j_bash 'docker compose run --privileged=true web sh')")"
assert_rc "compose exec --privileged"          2 "$(run_case "$(j_bash 'docker compose exec --privileged web sh')")"
assert_rc "compose run -v /etc:/h"             2 "$(run_case "$(j_bash 'docker compose run -v /etc:/h web sh')")"
assert_rc "compose run --user root"            2 "$(run_case "$(j_bash 'docker compose run --rm --user root web sh')")"
assert_rc "compose options before run"         2 "$(run_case "$(j_bash 'docker compose -f a.yml -p demo --profile dev run --privileged web sh')")"
assert_rc "docker options, then compose run"   2 "$(run_case "$(j_bash 'docker --context foo compose --env-file=x run --privileged web sh')")"
assert_rc "compose booleans before the flag"   2 "$(run_case "$(j_bash 'docker compose run -T --no-deps --privileged web sh')")"
assert_rc "docker-compose run --privileged"    2 "$(run_case "$(j_bash 'docker-compose run --privileged web sh')")"
assert_rc "podman compose run --privileged"    2 "$(run_case "$(j_bash 'podman compose run --privileged web sh')")"
assert_rc "compose file named run"             0 "$(run_case "$(j_bash 'docker compose -f run up --privileged')")"
assert_rc "compose run --privileged=false"     0 "$(run_case "$(j_bash 'docker compose run --privileged=false web sh')")"
assert_rc "compose run of a service"           0 "$(run_case "$(j_bash 'docker compose run --rm web npm test')")"
assert_rc "compose: flag after the service"    0 "$(run_case "$(j_bash 'docker compose run --no-deps web id -u 0')")"
assert_rc "compose -T: flag after the service"  0 "$(run_case "$(j_bash 'docker compose exec -T web id -u 0')")"
assert_rc "compose run -v: container folder"   0 "$(run_case "$(j_bash 'docker compose run -v /var/lib/postgresql/data db')")"
assert_rc "compose run --volume=: same"        0 "$(run_case "$(j_bash 'docker compose run --volume=/var/lib/postgresql/data db')")"
assert_rc "compose run -v: then --privileged"  2 "$(run_case "$(j_bash 'docker compose run -v /var/lib/data --privileged db')")"
assert_rc "compose run -v /var/lib:/h"         2 "$(run_case "$(j_bash 'docker compose run -v /var/lib:/h db')")"
assert_rc "compose run --volume=/etc:/h"       2 "$(run_case "$(j_bash 'docker compose run --volume=/etc:/h db')")"
assert_rc "compose run -v /{etc:/h,x}"         2 "$(run_case "$(j_bash 'docker compose run -v /{etc:/h,x} db')")"
assert_rc "docker run -v of one folder stays"  2 "$(run_case "$(j_bash 'docker run -v /var/lib/data img')")"
assert_rc "docker-compose up -d"               0 "$(run_case "$(j_bash 'docker-compose up -d')")"
assert_rc "compose logs -f"                    0 "$(run_case "$(j_bash 'docker compose logs -f web')")"
assert_rc "compose build"                      0 "$(run_case "$(j_bash 'docker compose build --pull web')")"
assert_rc "-v ./data:/d (relative)"            0 "$(run_case "$(j_bash 'docker run -v ./data:/d img app')")"
assert_rc "-v data:/d (named volume)"          0 "$(run_case "$(j_bash 'docker run -v data:/d img app')")"
assert_rc "-v /tmp/build:/b"                   0 "$(run_case "$(j_bash 'docker run -v /tmp/build:/b img app')")"
assert_rc "-v \$HOME/Documents/proj:/p"        0 "$(run_case "$(j_bash 'docker run -v $HOME/Documents/proj:/p img app')")"
assert_rc "-v /usr/share/fonts:/f:ro (sys ro)" 0 "$(run_case "$(j_bash 'docker run -v /usr/share/fonts:/f:ro img app')")"
assert_rc "-v /etc/localtime:ro (safe ro)"     0 "$(run_case "$(j_bash 'docker run -v /etc/localtime:/etc/localtime:ro img app')")"
assert_rc "-v /etc/resolv.conf:ro (safe ro)"   0 "$(run_case "$(j_bash 'docker run -v /etc/resolv.conf:/etc/resolv.conf:ro img app')")"
assert_rc "-v /opt/data:/d (non-sensitive)"    0 "$(run_case "$(j_bash 'docker run -v /opt/data:/d img app')")"
assert_rc "--user 1000 (non-root)"             0 "$(run_case "$(j_bash 'docker run --user 1000 img app')")"
assert_rc "--cap-add NET_ADMIN (non-root cap)" 0 "$(run_case "$(j_bash 'docker run --cap-add NET_ADMIN img app')")"
assert_rc "non-docker command (git status)"    0 "$(run_case "$(j_bash 'git status')")"
assert_rc "Unknown tool passthrough"           0 "$(run_case '{"tool_name":"Read","tool_input":{"file_path":"/etc/x"}}')"
assert_rc "Empty input passthrough"            0 "$(run_case '{}')"

assert_rc "sudo -E docker run -v /etc:/h:rw"   2 "$(run_case "$(j_bash 'sudo -E docker run -v /etc:/host-etc:rw ubuntu /usr/bin/install x y')")"
assert_rc "sudo -u root docker --privileged"   2 "$(run_case "$(j_bash 'sudo -u root docker run --privileged img sh')")"
assert_rc "nice -n 5 docker run --privileged"  2 "$(run_case "$(j_bash 'nice -n 5 docker run --privileged img sh')")"
assert_rc "timeout 10 docker run --privileged" 2 "$(run_case "$(j_bash 'timeout 10 docker run --privileged img sh')")"
assert_rc "env -i docker run --privileged"     2 "$(run_case "$(j_bash 'env -i docker run --privileged img sh')")"
assert_rc "docker --context foo run --priv"    2 "$(run_case "$(j_bash 'docker --context foo run --privileged img sh')")"
assert_rc "-v /etc*:/h:rw (glob)"              2 "$(run_case "$(j_bash 'docker run -v /etc*:/h:rw img sh')")"
assert_rc "-v /et[c]:/h:rw (glob class)"       2 "$(run_case "$(j_bash 'docker run -v /et[c]:/h:rw img sh')")"
assert_rc "-v ~/.ss?:/k (glob ?)"              2 "$(run_case "$(j_bash 'docker run -v ~/.ss?:/k img sh')")"
assert_rc "--mount source=/etc? (glob)"        2 "$(run_case "$(j_bash 'docker run --mount type=bind,source=/etc?,target=/h img sh')")"
assert_rc "docker cp /etc?/shadow (glob)"      2 "$(run_case "$(j_bash 'docker cp /etc?/shadow ctr:/x')")"
assert_rc "--user root (space+name)"           2 "$(run_case "$(j_bash 'docker run --user root img sh')")"
assert_rc "-u 0 (space short)"                 2 "$(run_case "$(j_bash 'docker run -u 0 img sh')")"
assert_rc "--user 0:0 (uid:gid)"               2 "$(run_case "$(j_bash 'docker run --user 0:0 img sh')")"
assert_rc "--volume /etc:/h:rw (long form)"    2 "$(run_case "$(j_bash 'docker run --volume /etc:/h:rw img sh')")"
assert_rc "--volume=/etc:/h:rw (long glued)"   2 "$(run_case "$(j_bash 'docker run --volume=/etc:/h:rw img sh')")"
assert_rc "--mount src=/etc (alias)"           2 "$(run_case "$(j_bash 'docker run --mount type=bind,src=/etc,target=/h img sh')")"
assert_rc "--device=/dev/sda (glued)"          2 "$(run_case "$(j_bash 'docker run --device=/dev/sda img sh')")"
assert_rc "docker exec --privileged"           2 "$(run_case "$(j_bash 'docker exec --privileged ctr sh')")"
assert_rc "docker create -v /etc:/h"           2 "$(run_case "$(j_bash 'docker create -v /etc:/h img')")"
assert_rc "cd /tmp && docker run --priv"       2 "$(run_case "$(j_bash 'cd /tmp && docker run --privileged img sh')")"
assert_rc "quoted \"-v\" /etc:/h:rw"           2 "$(run_case "$(j_bash 'docker run "-v" /etc:/h:rw img sh')")"
assert_rc "quoted \"--privileged\""            2 "$(run_case "$(j_bash 'docker run "--privileged" img sh')")"
assert_rc "docker cp ctr:/x /etc/passwd (dst)" 2 "$(run_case "$(j_bash 'docker cp ctr:/x /etc/passwd')")"
assert_rc "--device /dev/fuse (char dev)"      0 "$(run_case "$(j_bash 'docker run --device /dev/fuse img app')")"
assert_rc "--mount source=/usr,readonly (ro)"  0 "$(run_case "$(j_bash 'docker run --mount type=bind,source=/usr,target=/u,readonly img app')")"
assert_rc "docker cp ctr:/x ./local (dst ok)"  0 "$(run_case "$(j_bash 'docker cp ctr:/x ./local')")"

assert_rc "echo string naming docker run --privileged keeps the regex verdict" 2 "$(run_case "$(j_bash 'echo "docker run --privileged img sh"')")"
assert_rc "grep pattern naming a docker bind mount keeps the regex verdict" 2 "$(run_case "$(j_bash "grep -n 'docker run -v /etc:/h' notes.txt")")"
assert_rc "heredoc body naming docker run --privileged keeps the regex verdict" 2 "$(run_case "$(j_bash "cat <<'EOF' > notes.txt
docker run --privileged img sh
EOF")")"
assert_rc "jq string naming docker run --privileged keeps the regex verdict" 2 "$(run_case "$(j_bash "jq '.[] | docker run --privileged' notes.json")")"
assert_rc "quote-split program (dock'er' run --privileged)" 2 "$(run_case "$(j_bash "dock'er' run --privileged img sh")")"
assert_rc "backslash-split program (d\\ocker run --privileged)" 2 "$(run_case "$(j_bash 'd\ocker run --privileged img sh')")"
assert_rc "quote-split program (pod\"man\" run -v /etc:/h:rw)" 2 "$(run_case "$(j_bash 'pod"man" run -v /etc:/h:rw img sh')")"
assert_rc "line continuation before the flag" 2 "$(run_case "$(j_bash "docker run \\
  --privileged img sh")")"
assert_rc "line continuation inside the subcommand (ru\\<newline>n)" 2 "$(run_case "$(j_bash "docker ru\\
n --privileged img sh")")"
assert_rc "line continuation inside the program (dock\\<newline>er)" 2 "$(run_case "$(j_bash "dock\\
er run --privileged img sh")")"
assert_rc "mount source with a space is one word" 2 "$(run_case "$(j_bash 'docker run -v "/etc:/h dir:rw" img sh')")"
assert_rc "command substitution runs docker run --privileged" 2 "$(run_case "$(j_bash 'echo $(docker run --privileged img sh)')")"
assert_rc "sudo -E docker run --privileged still reaches the program" 2 "$(run_case "$(j_bash 'sudo -E docker run --privileged img sh')")"
assert_rc "bash -c body runs docker run --privileged" 2 "$(run_case "$(j_bash "bash -c 'docker run --privileged img sh'")")"
assert_rc "heredoc fed to bash is a script" 2 "$(run_case "$(j_bash "bash <<'EOF'
docker run --privileged img sh
EOF")")"
assert_rc "ssh to a host naming docker run --privileged stays denied" 2 "$(run_case "$(j_bash "ssh host 'docker run --privileged img sh'")")"
assert_rc "docker run of a safe image after data naming a privilege flag" 0 "$(run_case "$(j_bash 'echo "--privileged"; docker run --rm img sh')")"
assert_rc "sudo -u docker docker run --privileged: the user name is not the program" 2 "$(run_case "$(j_bash 'sudo -u docker docker run --privileged img sh')")"
assert_rc "sudo -u podman podman run --privileged: the user name is not the program" 2 "$(run_case "$(j_bash 'sudo -u podman podman run --privileged img sh')")"
assert_rc "ssh docker docker run --privileged: the host name is not the program" 2 "$(run_case "$(j_bash 'ssh docker docker run --privileged img sh')")"
assert_rc "sudo -u docker docker run of a safe image" 0 "$(run_case "$(j_bash 'sudo -u docker docker run --rm img sh')")"
assert_rc "numactl -N 0 docker run --privileged" 2 "$(run_case "$(j_bash 'numactl -N 0 docker run --privileged img sh')")"
assert_rc "prlimit --nproc=10 docker run -v /etc:/h:rw" 2 "$(run_case "$(j_bash 'prlimit --nproc=10 docker run -v /etc:/h:rw img sh')")"
assert_rc "tmux new-session 'docker run --privileged'" 2 "$(run_case "$(j_bash "tmux new-session 'docker run --privileged img sh'")")"
assert_rc "screen -dm docker run --privileged" 2 "$(run_case "$(j_bash 'screen -dm docker run --privileged img sh')")"
assert_rc "systemd-inhibit docker run --privileged" 2 "$(run_case "$(j_bash 'systemd-inhibit docker run --privileged img sh')")"
assert_rc "setpriv --reuid 0 docker run --privileged" 2 "$(run_case "$(j_bash 'setpriv --reuid 0 docker run --privileged img sh')")"
assert_rc "rtk proxy docker run --privileged" 2 "$(run_case "$(j_bash 'rtk proxy docker run --privileged img sh')")"
assert_rc "git rebase -x runs docker run --privileged" 2 "$(run_case "$(j_bash 'git rebase -x "true; docker run --privileged img sh" HEAD~1')")"
assert_rc "numactl -N 0 docker run of a safe image" 0 "$(run_case "$(j_bash 'numactl -N 0 docker run --rm img sh')")"
assert_rc "git log --grep naming docker run --privileged keeps the regex verdict" 0 "$(run_case "$(j_bash 'git log --grep="docker run --privileged" --oneline')")"
assert_rc "git bisect run docker run --privileged" 2 "$(run_case "$(j_bash 'git bisect run docker run --privileged img sh')")"
assert_rc "git filter-branch --tree-filter runs docker run --privileged" 2 "$(run_case "$(j_bash 'git filter-branch --tree-filter "docker run --privileged img sh" HEAD')")"
assert_rc "git send-email --to-cmd runs docker run --privileged" 2 "$(run_case "$(j_bash 'git send-email --to-cmd "docker run --privileged img sh" p')")"
assert_rc "git rebase --exe (abbreviated --exec) runs docker run --privileged" 2 "$(run_case "$(j_bash 'git rebase --exe "docker run --privileged img sh" HEAD~1')")"
assert_rc "GIT_SSH_COMMAND value runs docker run --privileged" 2 "$(run_case "$(j_bash "GIT_SSH_COMMAND='true; docker run --privileged -v /:/h img sh' git fetch origin")")"
assert_rc "at now heredoc carries docker run --privileged" 2 "$(run_case "$(j_bash "at now <<EOF
docker run --privileged img sh
EOF")")"
assert_rc "at now here-string carries docker run --privileged" 2 "$(run_case "$(j_bash 'at now <<< "docker run --privileged img sh"')")"
assert_rc "crontab - here-string carries docker run --privileged" 2 "$(run_case "$(j_bash 'crontab - <<< "* * * * * docker run --privileged img sh"')")"
assert_rc "bash -c at now with a here-string carries docker run --privileged" 2 "$(run_case "$(j_bash "bash -c 'at now' <<< \"docker run --privileged img sh\"")")"
assert_rc "xargs docker run with the flags in a here-string" 2 "$(run_case "$(j_bash "xargs docker run <<< '--privileged -v /:/h img'")")"
assert_rc "ssh heredoc runs docker run --privileged on the host" 2 "$(run_case "$(j_bash "ssh host <<'EOF'
docker run --privileged img sh
EOF")")"

NOSH=$(mktemp -d "${TMPDIR:-/tmp}/block-docker-privesc-nosh.XXXXXX") || exit 1
trap 'rm -rf "$NOSH"' EXIT
oifs=$IFS; IFS=:
for d in $PATH; do
    for t in "$d"/*; do
        case "${t##*/}" in shfmt) ;; *) [ -e "$NOSH/${t##*/}" ] || ln -s "$t" "$NOSH/${t##*/}" 2>/dev/null ;; esac
    done
done
IFS=$oifs
[ -x "$NOSH/jq" ] && [ ! -e "$NOSH/shfmt" ] || { echo "FAIL no shfmt fixture is wrong (jq must be present, shfmt absent)"; exit 1; }
# shellcheck disable=SC2069
nosh_case() { printf '%s' "$(j_bash "$1")" | PATH="$NOSH" bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?"; }
out=$(nosh_case 'docker run --rm img sh')
case "$out" in *shfmt*"rc=2") echo "PASS no shfmt: a docker command is denied and the message names shfmt" ;; *) echo "FAIL no shfmt: a docker command is denied and the message names shfmt - $out"; FAILED=$((FAILED + 1)) ;; esac
out=$(nosh_case 'git status')
case "$out" in "rc=0") echo "PASS no shfmt: a command without docker/podman is not denied" ;; *) echo "FAIL no shfmt: a command without docker/podman is not denied - $out"; FAILED=$((FAILED + 1)) ;; esac
out=$(printf '%s' "$(j_bash 'docker run --rm img sh')" | PATH="$NOSH" DOCKER_PRIVESC_OK=1 bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?")
case "$out" in *"rc=0") echo "PASS no shfmt: the bypass still allows" ;; *) echo "FAIL no shfmt: the bypass still allows - $out"; FAILED=$((FAILED + 1)) ;; esac

mkdir -p "$NOSH/slow-model" && printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\ncase "$5" in jq) exit 124 ;; esac\nexit 0\n' >"$NOSH/slow-model/timeout" && chmod +x "$NOSH/slow-model/timeout"
# shellcheck disable=SC2069
out=$(printf '%s' "$(j_bash 'docker ps')" | XDG_STATE_HOME="$NOSH/state" PATH="$NOSH/slow-model:$PATH" bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?")
case "$out" in *"timed out"*"rc=2") echo "PASS a timed-out command model denies a docker command" ;; *) echo "FAIL a timed-out command model denies a docker command - $out"; FAILED=$((FAILED + 1)) ;; esac

mkdir -p "$NOSH/stuck-jq" && printf '#!/usr/bin/env bash\ncase "$*" in *"def positions("*) exec sleep 60 ;; esac\nexec %s "$@"\n' "$(command -v jq)" >"$NOSH/stuck-jq/jq" && chmod +x "$NOSH/stuck-jq/jq"
# shellcheck source=../lib/timeout-bin.sh
. "$(dirname "$HOOK")/../lib/timeout-bin.sh" 2>/dev/null
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    t0=$(date +%s)
    # shellcheck disable=SC2069
    out=$(printf '%s' "$(j_bash "docker ps; echo $(head -c 12288 /dev/zero | tr '\0' x)")" | XDG_STATE_HOME="$NOSH/state" PATH="$NOSH/stuck-jq:$PATH" "$_TIMEOUT_BIN" -k 2 30 bash "$HOOK" 2>&1 >/dev/null; echo "rc=$?")
    el=$(($(date +%s) - t0))
    case "$out" in *"timed out"*"rc=2") if [ "$el" -lt 15 ]; then echo "PASS a large docker command is denied inside the 15 s entry timeout (${el}s)"; else echo "FAIL a large docker command is denied inside the 15 s entry timeout - took ${el}s"; FAILED=$((FAILED + 1)); fi ;; *) echo "FAIL a large docker command is denied inside the 15 s entry timeout - ${el}s $out"; FAILED=$((FAILED + 1)) ;; esac
else
    echo "WARN large docker command row skipped: no timeout(1)"
fi

assert_rc "Bypass --privileged"                0 "$(run_case "$(j_bash 'docker run --privileged img sh')" "DOCKER_PRIVESC_OK=1")"
assert_rc "Bypass -v /etc:/h:rw"               0 "$(run_case "$(j_bash 'docker run -v /etc:/h:rw img sh')" "DOCKER_PRIVESC_OK=1")"

BROKEN=$(mktemp -d "${TMPDIR:-$HOME}/block-docker-privesc-broken.XXXXXX") || exit 1
trap 'rm -rf "${NOSH:-}" "$BROKEN"' EXIT
for prog in jq tr sed cat; do
    mkdir "$BROKEN/$prog"
    printf '#!/bin/sh\nexit 126\n' > "$BROKEN/$prog/$prog"
    chmod +x "$BROKEN/$prog/$prog"
done
j_ps() { local j; j=$(j_bash "$1"); printf '%s' "${j/\"Bash\"/\"PowerShell\"}"; }
broken_rc() {
    printf '%s' "$2" | env PATH="$BROKEN/$1:$PATH" "${3:-DOCKER_PRIVESC_OK=0}" "$BASH" "$HOOK" >/dev/null 2>"$BROKEN/err"
    echo "$?"
}
priv=$(j_bash 'docker run --privileged img sh')
assert_rc "jq cannot run: privileged run refused"            2 "$(broken_rc jq "$priv")"
if grep -q 'jq ended with status 126' "$BROKEN/err"; then echo "PASS the refusal names jq and its status"; else echo "FAIL the refusal does not name jq and its status"; FAILED=$((FAILED + 1)); fi
assert_rc "jq cannot run: quoted program name refused"       2 "$(broken_rc jq "$(j_bash 'do""cker run --privileged img')")"
assert_rc "jq cannot run: continued program name refused"    2 "$(broken_rc jq "$(j_bash $'dock\\\ner run --privileged img')")"
assert_rc "jq cannot run: harmless command allowed"          0 "$(broken_rc jq "$(j_bash 'ls -l')")"
assert_rc "jq cannot run: bypass still works"                0 "$(broken_rc jq "$priv" DOCKER_PRIVESC_OK=1)"
assert_rc "healthy jq: input that is no JSON allowed"        0 "$(run_case 'docker not json')"
assert_rc "tr cannot run: privileged run refused"            2 "$(broken_rc tr "$priv")"
assert_rc "tr cannot run: harmless command allowed"          0 "$(broken_rc tr "$(j_bash 'ls -l')")"
assert_rc "sed cannot run: PowerShell privileged run refused" 2 "$(broken_rc sed "$(j_ps 'docker ps; docker run --privileged img sh')")"
assert_rc "sed cannot run: PowerShell harmless run allowed"  0 "$(broken_rc sed "$(j_ps 'docker ps')")"
assert_rc "cat cannot run: privileged run refused"           2 "$(broken_rc cat "$priv")"
assert_rc "cat cannot run: harmless command allowed"         0 "$(broken_rc cat "$(j_bash 'ls -l')")"
mkdir "$BROKEN/cat-eats" "$BROKEN/jq-once"
printf '#!/bin/sh\nhead -c 40 >/dev/null\nexit 1\n' > "$BROKEN/cat-eats/cat"
printf '#!/bin/sh\nif [ -e "%s/used" ]; then exit 126; fi\ncase "$*" in *.tool_input.command*) : > "%s/used" ;; esac\nexec %s "$@"\n' "$BROKEN" "$BROKEN" "$(command -v jq)" > "$BROKEN/jq-once/jq"
chmod +x "$BROKEN/cat-eats/cat" "$BROKEN/jq-once/jq"
assert_rc "cat loses part of the input: refused"             2 "$(broken_rc cat-eats "$priv")"
assert_rc "jq stops after the input is read: refused"        2 "$(broken_rc jq-once "$(j_bash 'docker ps')")"
if grep -q 'jq ended with status 126' "$BROKEN/err"; then echo "PASS the late refusal is the one about jq"; else echo "FAIL the late refusal is not the one about jq"; FAILED=$((FAILED + 1)); fi
mkdir "$BROKEN/cat-cuts"
printf '#!/bin/sh\nprintf %%s %s\ncommand -p cat >/dev/null\nexit 1\n' "'{\"tool_name\":\"Bash\",\"tool_input\":{}'" > "$BROKEN/cat-cuts/cat"
chmod +x "$BROKEN/cat-cuts/cat"
assert_rc "cat cuts the input at an inner brace: refused"    2 "$(broken_rc cat-cuts "$priv")"
if grep -q 'cat ended with status 1 ' "$BROKEN/err"; then echo "PASS the refusal names cat and its status"; else echo "FAIL the refusal does not name cat and its status"; FAILED=$((FAILED + 1)); fi
mkdir "$BROKEN/cat-jq"
cp "$BROKEN/cat/cat" "$BROKEN/jq/jq" "$BROKEN/cat-jq/"
assert_rc "cat and jq cannot run: privileged run refused"    2 "$(broken_rc cat-jq "$priv")"
if grep -q 'jq ended with status 126' "$BROKEN/err"; then echo "PASS with both broken the refusal is the one about jq"; else echo "FAIL with both broken the refusal is not the one about jq"; FAILED=$((FAILED + 1)); fi
assert_rc "cat and jq cannot run: harmless command allowed"  0 "$(broken_rc cat-jq "$(j_bash 'ls -l')")"
assert_rc "lower-case --cap-add=cap_sys_admin refused"       2 "$(run_case "$(j_bash 'docker run --cap-add=cap_sys_admin img sh')")"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi

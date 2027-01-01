#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell.
#
# Blocks container invocations that grant root-equivalent host access. Membership
# in the `docker` group is root-equivalent: a user/agent in it can start a
# container as root and bind-mount any host path WRITABLE, bypassing file
# permissions, block-read-secrets, AND block-edit-on-main. Motivating example
# (operator, 2026-06-20) — writes /etc as root with no sudo and no reader cmd:
#   docker run --rm --pull=never -v /etc:/host-etc:rw ubuntu:22.04 \
#     /usr/bin/install -m 0644 -o 0 -g 0 /host-etc/sddm.conf.bak /host-etc/sddm.conf
# The danger is the `-v /etc:…:rw` MOUNT (and privilege flags), not the command —
# so this guard is mount/flag-shaped, a SEPARATE concern from block-read-secrets
# (command-position + reader-list shaped). It therefore has its OWN bypass var.
#
# Detection model (docker|podman run|exec|create, plus `docker cp`):
#   * Bind-mount of a SECRET-BEARING host path → block in ANY mode (:ro or :rw):
#       /  /etc  /root  the docker socket  $HOME (itself)  $HOME dotdirs
#       (.ssh .aws .gnupg .kube .docker .config)  C:\Users\<user> (Windows home).
#     /home is NOT a blanket prefix — $HOME/Documents/proj is allowed.
#   * Bind-mount of a SYSTEM-INTEGRITY host path → block only when WRITABLE:
#       /usr /bin /sbin /lib /lib64 /boot /var /sys /proc /dev
#     (read-only mounts leak no secret — -v /etc/localtime:…:ro, -v /usr/share/
#     fonts:…:ro are common + legit; a small read-only allowlist under /etc is
#     carved out: localtime, timezone, resolv.conf, hosts, ssl/certs, ca-certs).
#   * Privilege flags: --privileged, --pid=host/--pid host, --user 0|root /
#     -u 0|0:* / -u0 / --user=0|root, --cap-add of a root-equivalent cap
#     (SYS_ADMIN SYS_PTRACE DAC_OVERRIDE DAC_READ_SEARCH ALL), --device of a host
#     BLOCK device (/dev/sd* nvme* vd* xvd* hd* loop* dm-* mapper/* disk/* md*),
#     --volumes-from.
#   * docker cp <hostpath> …  → block when a host-path arg is secret-bearing.
#
# Path is NORMALISED before matching: leading ~ and literal $HOME/${HOME} expand
# to $HOME; $PWD/${PWD} and relative paths are project-local (allowed); Windows
# `C:\…` backslashes → `/` and the drive colon is preserved when splitting
# `-v HOST:CTR[:opts]`; /./ , /../ , // and trailing / are collapsed.
#
# Accepted limitations (gate = common privesc shapes, not a determined attacker):
#   * docker exec into an ALREADY-privileged container (prior state, invisible).
#   * --volumes-from re-mounting another container's bind.
#   * Env-substituted host paths the hook cannot resolve ($SOMEVAR/etc).
#   * /proc/self/root and symlink-based host access.
#   * Rootless podman is not actually root-equivalent but is treated the same
#     (binary block; a 0/2-exit hook has no severity channel).
#   * A container COMMAND arg that literally equals a privesc flag (e.g.
#     `docker run img tool --privileged`) may false-positive — use the bypass.
#
# Hook input arrives on stdin as JSON. Exit codes:
#   0 — allow (default)
#   2 — block; stderr is shown to Claude and the user
#
# Bypass: set DOCKER_PRIVESC_OK=1 in the shell that launched Claude Code (Claude
# cannot inject env vars into hooks). Session-sticky; restart to re-enable.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail
set -f

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-docker-privesc.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-docker-privesc: jq not on PATH — refusing to evaluate; install jq or disable the hook" >&2
    exit 2
fi

cat_rc=0
input=$(cat) || cat_rc=$? # swallow-ok: the rc is read next
if [ "$cat_rc" -ne 0 ]; then
    rest=""
    # swallow-ok: read -d '' returns 1 at EOF
    IFS= read -r -d '' rest || true
    input+=$rest
    parse_rc=0
    printf '%s' "$input" | jq -e . >/dev/null 2>&1 || parse_rc=$? # swallow-ok: the rc is read next
    if [ "$parse_rc" -ne 0 ] && [ "$parse_rc" -lt 124 ]; then
        [ "${DOCKER_PRIVESC_OK:-0}" = "1" ] && exit 0
        echo "block-docker-privesc: cat ended with status $cat_rc and this call could not be read whole; refusing. Try again. If it stays, run 'cat --version' in your own terminal and repair cat, or bypass with DOCKER_PRIVESC_OK=1 in the shell that launched the session." >&2
        exit 2
    fi
fi

refuse_unread() {
    [ "$1" -ge 124 ] || return 0
    local raw=${input//\\\\\\n/}
    raw=${raw//[\"\'\\]/}
    case "$raw" in
        *docker* | *podman*) ;;
        *) exit 0 ;;
    esac
    [ "${DOCKER_PRIVESC_OK:-0}" = "1" ] && exit 0
    echo "block-docker-privesc: jq ended with status $1, so this call that names docker or podman was not checked; refusing. Try again. If it stays, run 'jq --version' in your own terminal and repair jq, or bypass with DOCKER_PRIVESC_OK=1 in the shell that launched the session." >&2
    exit 2
}

jq_rc=0
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || jq_rc=$?
refuse_unread "$jq_rc"
case "$tool" in
    Bash|PowerShell) ;;
    *) exit 0 ;;
esac
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || jq_rc=$?
refuse_unread "$jq_rc"
[ -z "$cmd" ] && exit 0
has_special_blank() {
    local LC_ALL=C
    case "$1" in
        *[$'\v\f']* | *$'\xc2'[$'\x85\xa0']* | *$'\xe1\x9a\x80'* | *$'\xe2\x80'[$'\x80'-$'\x8a\xa8\xa9\xaf']* | *$'\xe2\x81\x9f'* | *$'\xe3\x80\x80'*) return 0 ;;
    esac
    return 1
}
if has_special_blank "$cmd"; then
    case "${BASH_SOURCE[0]}" in */*) _gu_lib=${BASH_SOURCE[0]%/*}/lib/guard-unwrap.sh ;; *) _gu_lib=lib/guard-unwrap.sh ;; esac
    # shellcheck source=lib/guard-unwrap.sh
    if ! { [ -r "$_gu_lib" ] && . "$_gu_lib"; } 2>/dev/null; then echo "block-docker-privesc: cannot load $_gu_lib - failing closed" >&2; exit 2; fi
    guard_plain_blanks "${BASH_SOURCE[0]}" "$tool" "$cmd" || exit 2
fi

HOME_RESOLVED="${HOME:-}"
HOME_RESOLVED="${HOME_RESOLVED//\\//}"
HOME_RESOLVED="${HOME_RESOLVED%/}"

strip_quotes() {
    local p="${1#\"}"; p="${p#\'}"; p="${p%\"}"; p="${p%\'}"
    printf '%s' "$p"
}

collapse_path() {
    local p="$1" prefix="" comp stack=""
    case "$p" in
        [A-Za-z]:/*) prefix="${p%%:*}:"; p="${p#*:}" ;;
    esac
    local oldIFS="$IFS"; IFS='/'
    for comp in $p; do
        case "$comp" in
            ''|.) ;;
            ..) stack="${stack%/*}" ;;
            *) stack="$stack/$comp" ;;
        esac
    done
    IFS="$oldIFS"
    [ -z "$stack" ] && stack="/"
    printf '%s%s' "$prefix" "$stack"
}

normalise_path() {
    local p
    p=$(strip_quotes "$1")
    p="${p//\\//}"
    # shellcheck disable=SC2088,SC2016
    case "$p" in
        '~')          p="$HOME_RESOLVED" ;;
        '~/'*)        p="$HOME_RESOLVED/${p#\~/}" ;;
        '$HOME')      p="$HOME_RESOLVED" ;;
        '$HOME/'*)    p="$HOME_RESOLVED/${p#\$HOME/}" ;;
        '${HOME}')    p="$HOME_RESOLVED" ;;
        '${HOME}/'*)  p="$HOME_RESOLVED/${p#\$\{HOME\}/}" ;;
        '$PWD'|'$PWD/'*|'${PWD}'|'${PWD}/'*) printf '%s' "__PROJECTLOCAL__"; return ;;
    esac
    case "$p" in
        /*) ;;
        [A-Za-z]:/*) ;;
        *) printf '%s' "__PROJECTLOCAL__"; return ;;
    esac
    collapse_path "$p"
}

classify_path() {
    local p="$1" mode="$2"
    case "$p" in *'*'*|*'?'*|*'['*) return 0 ;; esac
    case "$p" in */docker.sock) return 0 ;; esac
    if [ "$mode" = "ro" ]; then
        case "$p" in
            /etc/localtime|/etc/timezone|/etc/resolv.conf|/etc/hosts|/etc/ssl/certs|/etc/ssl/certs/*|/etc/ca-certificates|/etc/ca-certificates/*) return 1 ;;
        esac
    fi
    case "$p" in
        /) return 0 ;;
        /etc|/etc/*) return 0 ;;
        /root|/root/*) return 0 ;;
    esac
    if [ -n "$HOME_RESOLVED" ]; then
        [ "$p" = "$HOME_RESOLVED" ] && return 0
        case "$p" in
            "$HOME_RESOLVED"/.ssh|"$HOME_RESOLVED"/.ssh/*|\
            "$HOME_RESOLVED"/.aws|"$HOME_RESOLVED"/.aws/*|\
            "$HOME_RESOLVED"/.gnupg|"$HOME_RESOLVED"/.gnupg/*|\
            "$HOME_RESOLVED"/.kube|"$HOME_RESOLVED"/.kube/*|\
            "$HOME_RESOLVED"/.docker|"$HOME_RESOLVED"/.docker/*|\
            "$HOME_RESOLVED"/.config|"$HOME_RESOLVED"/.config/*) return 0 ;;
        esac
    fi
    case "$p" in
        [A-Za-z]:/[Uu]sers/*)
            local rest="${p#*:/[Uu]sers/}"
            case "$rest" in
                */*) ;;
                *) return 0 ;;
            esac
            case "$rest" in
                */.ssh|*/.ssh/*|*/.aws|*/.aws/*|*/.gnupg|*/.gnupg/*|*/.kube|*/.kube/*|*/.docker|*/.docker/*|*/.config|*/.config/*) return 0 ;;
            esac
            ;;
    esac
    case "$p" in
        /usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*|/boot|/boot/*|/var|/var/*|/sys|/sys/*|/proc|/proc/*|/dev|/dev/*)
            [ "$mode" = "rw" ] && return 0
            return 1 ;;
    esac
    return 1
}

host_is_path() {
    case "$1" in
        /*|'~'*|'$'*|[A-Za-z]:[\\/]*) return 0 ;;
        './'*|'../'*|.) return 0 ;;
    esac
    return 1
}

HOST=""; MODE="rw"
parse_v_spec() {
    local spec; spec=$(strip_quotes "$1")
    HOST=""; MODE="rw"
    local tail="" f2rest="" opts=""
    case "$spec" in
        [A-Za-z]:[\\/]*)
            local drive="${spec%%:*}"; tail="${spec#*:}"
            HOST="${drive}:${tail%%:*}"
            case "$tail" in *:*) f2rest="${tail#*:}" ;; esac
            ;;
        *)
            HOST="${spec%%:*}"
            case "$spec" in *:*) f2rest="${spec#*:}" ;; esac
            ;;
    esac
    case "$f2rest" in *:*) opts="${f2rest#*:}" ;; esac
    case ",$opts," in *,ro,*|*,readonly,*) MODE="ro" ;; esac
}

check_v() {
    parse_v_spec "$1"
    [ -z "$HOST" ] && return 1
    host_is_path "$HOST" || return 1
    local norm; norm=$(normalise_path "$HOST")
    [ "$norm" = "__PROJECTLOCAL__" ] && return 1
    classify_path "$norm" "$MODE"
}

check_mount() {
    local ms; ms=$(strip_quotes "$1")
    local src="" mode="rw" kv
    local oldIFS="$IFS"; IFS=','
    for kv in $ms; do
        case "$kv" in
            source=*) src="${kv#source=}" ;;
            src=*)    src="${kv#src=}" ;;
            readonly|readonly=true|ro) mode="ro" ;;
        esac
    done
    IFS="$oldIFS"
    [ -z "$src" ] && return 1
    host_is_path "$src" || return 1
    local norm; norm=$(normalise_path "$src")
    [ "$norm" = "__PROJECTLOCAL__" ] && return 1
    classify_path "$norm" "$mode"
}

is_root_user() {
    case "$1" in
        0|root|0:*|root:*) return 0 ;;
    esac
    return 1
}

is_dangerous_cap() {
    local rc=1
    shopt -s nocasematch
    case "${1#[Cc][Aa][Pp]_}" in
        SYS_ADMIN|SYS_PTRACE|DAC_OVERRIDE|DAC_READ_SEARCH|ALL) rc=0 ;;
    esac
    shopt -u nocasematch
    return "$rc"
}

is_block_device() {
    local p; p=$(strip_quotes "$1")
    p="${p//\\//}"
    case "$p" in
        /dev/sd*|/dev/nvme*|/dev/vd*|/dev/xvd*|/dev/hd*|/dev/loop*|/dev/dm-*|/dev/mapper/*|/dev/disk/*|/dev/md*) return 0 ;;
    esac
    return 1
}

scan_cp() {
    local tok seensub=0
    for tok in "$@"; do
        tok=$(strip_quotes "$tok")
        if [ "$seensub" = "0" ]; then
            [ "$tok" = "cp" ] && seensub=1
            continue
        fi
        case "$tok" in -*) continue ;; esac
        if host_is_path "$tok"; then
            local norm; norm=$(normalise_path "$tok")
            [ "$norm" = "__PROJECTLOCAL__" ] && continue
            classify_path "$norm" "ro" && return 0
        fi
    done
    return 1
}

is_anonymous_volume() {
    case "$1" in *[\$\`:*?\[\{]*) return 1 ;; /*) return 0 ;; esac
    return 1
}

scan_docker_words() {
    local tok cmdtok="" sub="" expectsub=0 skipval=0 compose=0 at=0
    for tok in "$@"; do
        at=$((at + 1))
        tok=$(strip_quotes "$tok")
        if [ "$expectsub" = "0" ]; then
            case "${tok##*/}" in
                docker|podman) cmdtok="$tok"; expectsub=1 ;;
                docker-compose|podman-compose) cmdtok="$tok"; expectsub=1 compose=1 ;;
            esac
            continue
        fi
        if [ "$skipval" = "1" ]; then skipval=0; continue; fi
        case "$tok" in
            -H|--host|--context|--config|-l|--log-level|--tlscacert|--tlscert|--tlskey)
                skipval=1 ;;
            -f|--file|-p|--project-name|--project-directory|--profile|--env-file|--ansi|--parallel|--progress)
                skipval=$compose ;;
            compose) compose=1 ;;
            -*|container) ;;
            *) sub="$tok"; break ;;
        esac
    done
    [ -z "$cmdtok" ] && return 1
    case "$sub" in
        cp) scan_cp "$@"; return $? ;;
        run|exec|create) ;;
        *) return 1 ;;
    esac

    local pending="" stop="${IMAGE_STOP:-0}"
    shift "$at"
    for tok in "$@"; do
        tok=$(strip_quotes "$tok")
        if [ "$pending" = skip ]; then
            pending=""
            case "$tok" in -*) ;; *) continue ;; esac
        fi
        if [ -n "$pending" ]; then
            case "$pending" in
                v)      { [ "$compose" = 1 ] && is_anonymous_volume "$tok"; } || { check_v "$tok" && return 0; } ;;
                mount)  check_mount "$tok" && return 0 ;;
                user)   is_root_user "$tok" && return 0 ;;
                cap)    is_dangerous_cap "$tok" && return 0 ;;
                device) is_block_device "$tok" && return 0 ;;
                pid)    [ "$tok" = "host" ] && return 0 ;;
            esac
            pending=""
            continue
        fi
        case "$tok" in
            -v|--volume)        pending=v ;;
            -v*)                { [ "$compose" = 1 ] && is_anonymous_volume "${tok#-v}"; } || { check_v "${tok#-v}" && return 0; } ;;
            --volume=*)         { [ "$compose" = 1 ] && is_anonymous_volume "${tok#--volume=}"; } || { check_v "${tok#--volume=}" && return 0; } ;;
            --mount)            pending=mount ;;
            --mount=*)          check_mount "${tok#--mount=}" && return 0 ;;
            --privileged)       return 0 ;;
            --privileged=*)     case "${tok#*=}" in 0|f|F|false|FALSE|False) ;; *) return 0 ;; esac ;;
            --pid=host)         return 0 ;;
            --pid)              pending=pid ;;
            --user)             pending=user ;;
            --user=*)           is_root_user "${tok#--user=}" && return 0 ;;
            -u)                 pending=user ;;
            -u*)                is_root_user "${tok#-u}" && return 0 ;;
            --cap-add)          pending=cap ;;
            --cap-add=*)        is_dangerous_cap "${tok#--cap-add=}" && return 0 ;;
            --device)           pending=device ;;
            --device=*)         is_block_device "${tok#--device=}" && return 0 ;;
            --volumes-from|--volumes-from=*) return 0 ;;
            --rm|--detach|--interactive|--tty|--init|--read-only|--publish-all|--no-healthcheck|--oom-kill-disable|--sig-proxy|--quiet|--disable-content-trust|--*=*) ;;
            -T|--no-TTY|--no-deps|--build|--service-ports|--use-aliases|--remove-orphans|--quiet-build|--quiet-pull)
                                [ "$compose" = 1 ] || pending=skip ;;
            --*|-*[!ditPq]*)    pending=skip ;;
            -*) ;;
            *'$'*|*'`'*|*'<'*|*'>'*) stop=0 ;;
            *) [ "$stop" = 1 ] && break ;;
        esac
    done
    return 1
}

scan_docker_clause() {
    local -a w=()
    read -ra w <<<"$1"
    scan_docker_words ${w[@]+"${w[@]}"}
}

legacy_blocked() {
    local normalized clause hit=1
    normalized=$(printf '%s' "$1" | sed -e 's/[;|&()`]/\
/g') || normalized=${1//[;|&()\`]/$'\n'}
    while IFS= read -r clause; do
        [ -z "$clause" ] && continue
        if scan_docker_clause "$clause"; then hit=0; fi
    done <<EOF
$normalized
EOF
    return "$hit"
}

deny_priv() {
    [ "${DOCKER_PRIVESC_OK:-0}" = "1" ] && exit 0
    echo "⛔ block-docker-privesc: refusing $tool command — root-equivalent container access" >&2
    echo "    $cmd" >&2
    echo "" >&2
    echo "A docker/podman bind-mount of a sensitive host path or a privilege flag was" >&2
    echo "detected (docker-group access is root-equivalent). To bypass intentionally," >&2
    echo "set DOCKER_PRIVESC_OK=1 in the shell that launched Claude Code:" >&2
    echo "    DOCKER_PRIVESC_OK=1 claude" >&2
    echo "Session-sticky. Restart Claude without it to re-enable the guard." >&2
    exit 2
}

# swallow-ok: read -d '' on a literal heredoc always returns 1 at EOF
IFS= read -r -d '' DP_JQ <<'DP_JQ_EOF' || true
def b: (. // "") | sub("^.*[/\\\\]"; "");
def w: if .t == "lit" then .v else (.raw // "") end;
def d: b | IN("docker", "podman", "docker-compose", "podman-compose");
def isd: .t == "lit" and (.v | d);
def words: map(w) | if any(test("[\u001f\n]")) then empty else join("\u001f") end;
.[]
| if (.prog | d) then (.argv | words)
  elif .opaque != null then
    .argv as $a
    | ([range(0; $a | length) | select($a[.] | isd)] | .[]) as $g
    | $a[$g:] | words
  else empty end
DP_JQ_EOF

cmd_nq=$(printf '%s' "${cmd//\\$'\n'/}" | LC_ALL=C tr -d "'\"\\\\") || { cmd_nq=${cmd//\\$'\n'/}; cmd_nq=${cmd_nq//[\"\'\\]/}; }
case "$cmd_nq" in
    *docker* | *podman*) ;;
    *) exit 0 ;;
esac

if [ "$tool" != PowerShell ]; then
    lib=${BASH_SOURCE[0]%/*}/../lib/bash-ast.sh
    # shellcheck source=../lib/bash-ast.sh
    if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        echo "block-docker-privesc: cannot load $lib - refusing to evaluate" >&2
        exit 2
    fi
    ast_rc=0
    pos=$(BASH_AST_MAX_S=10 bash_ast_positions "$cmd" 2>/dev/null) || ast_rc=$? # swallow-ok: the rc is read next
    case "$ast_rc" in
        0)
            # swallow-ok: a jq that cannot run refuses below; any other failure falls through to the regex verdict
            if verdict=$(printf '%s' "$pos" | jq -r "$DP_JQ" 2>/dev/null); then
                blocked=0
                while IFS= read -r line; do
                    [ -n "$line" ] || continue
                    toks=()
                    IFS=$'\037' read -r -a toks <<<"$line"
                    if IMAGE_STOP=1 scan_docker_words "${toks[@]}"; then blocked=1; fi
                done <<<"$verdict"
                [ "$blocked" = 1 ] && deny_priv
            else
                refuse_unread "$?"
            fi
            ;;
        2)
            [ "${DOCKER_PRIVESC_OK:-0}" = "1" ] && exit 0
            echo "block-docker-privesc: shfmt not on PATH, so this command that names docker or podman cannot be read; refusing. Install shfmt (a station install goes to a test VM first) or bypass with DOCKER_PRIVESC_OK=1." >&2
            exit 2
            ;;
        5)
            [ "${DOCKER_PRIVESC_OK:-0}" = "1" ] && exit 0
            echo "block-docker-privesc: the command model timed out, so this command that names docker or podman cannot be read; refusing. Split the command, or bypass with DOCKER_PRIVESC_OK=1." >&2
            exit 2
            ;;
        *)
            jq_rc=0
            jq -n 1 >/dev/null 2>&1 || jq_rc=$? # swallow-ok: the rc is read next
            refuse_unread "$jq_rc"
            ;;
    esac
fi

IMAGE_STOP=1
case "$cmd" in *[!A-Za-z0-9._:/=\;\&\|[:space:]-]*) IMAGE_STOP=0 ;; esac
legacy_blocked "$cmd" && deny_priv
legacy_blocked "$cmd_nq" && deny_priv
exit 0

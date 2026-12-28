#!/usr/bin/env bash
# scripts/lib/detach-drain.sh - SOURCED. detach_drain <script> <log>: start `bash <script> --drain` in its own
# session with every inherited descriptor above 2 closed, stdout/stderr appended to <log>.
# Linux has setsid(1); stock macOS has not, so a perl fork + POSIX::setsid stands in for `setsid -f`.
detach_drain() {
    # shellcheck disable=SC2016  # the child shell expands $$ and $0 itself
    local child='cd / || exit 1; d=/proc/$$/fd; [ -d "$d" ] || d=/dev/fd; for fd in "$d"/*; do fd=${fd##*/}; case $fd in ""|*[!0-9]*) continue ;; esac; [ "$fd" -le 2 ] || eval "exec $fd>&-"; done; exec bash "$0" --drain'
    if command -v setsid >/dev/null 2>&1; then
        setsid -f bash -c "$child" "$1" < /dev/null >> "$2" 2>&1
    elif command -v perl >/dev/null 2>&1; then
        perl -MPOSIX -e 'my $p = fork; exit 127 unless defined $p; exit 0 if $p; POSIX::setsid(); exec @ARGV or exit 127' bash -c "$child" "$1" < /dev/null >> "$2" 2>&1
    else
        return 1
    fi
}

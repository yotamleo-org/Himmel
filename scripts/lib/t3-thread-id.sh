# shellcheck shell=bash
# t3_thread_id_ok <id>: rc 0 for a T3 thread id of 1-256 chars, an alphanumeric first char, then [A-Za-z0-9._:-] or %XX.
# It refuses '..' and an encoded . / \ or NUL (%2e %2f %5c %00). verify-judge-route.mjs holds the same rule.
t3_thread_id_ok() {
    local LC_ALL=C
    case "$1" in *..*|*%2[eEfF]*|*%5[cC]*|*%00*) return 1 ;; esac
    [ "${#1}" -ge 1 ] && [ "${#1}" -le 256 ] || return 1
    [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9._:-]|%[0-9A-Fa-f][0-9A-Fa-f])*$ ]]
}

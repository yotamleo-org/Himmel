# shellcheck shell=bash
# secret_named <file name>: a note whose name says it holds a secret; its text is not read. Sourced, bash 3.2-safe.
secret_named() {
    local re='secret|token|credential|password|passwd|keyring|private|(^|[-_.])(keys?|env)([-_.]|$)' rc=0
    shopt -s nocasematch
    [[ $1 =~ $re ]] || rc=1
    shopt -u nocasematch
    return "$rc"
}

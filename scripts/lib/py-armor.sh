# shellcheck shell=bash
# scripts/lib/py-armor.sh — hang armor for python3 calls.

_PY_ARMOR_HAVE_GNU_TIMEOUT=""

_py_armor_have_gnu_timeout() {
    if [ -z "$_PY_ARMOR_HAVE_GNU_TIMEOUT" ]; then
        if timeout --version 2>/dev/null | grep -qi coreutils; then
            _PY_ARMOR_HAVE_GNU_TIMEOUT=yes
        else
            _PY_ARMOR_HAVE_GNU_TIMEOUT=no
        fi
    fi
    [ "$_PY_ARMOR_HAVE_GNU_TIMEOUT" = "yes" ]
}

py_armor() {
    if _py_armor_have_gnu_timeout; then
        timeout -k "${PY_ARMOR_KILL_AFTER:-5}" "${PY_ARMOR_TIMEOUT:-10}" \
            "${PY_ARMOR_BIN:-python3}" "$@"
    else
        "${PY_ARMOR_BIN:-python3}" "$@"
    fi
}

py_armor_capture() {
    PY_ARMOR_OUT=""
    local _out_file _err_file _rc=0
    if ! _out_file=$(mktemp -t py-armor.out.XXXXXX 2>/dev/null); then
        echo "WARN py-armor: mktemp failed — cannot create temp file for py_armor_capture output" >&2
        return 1
    fi
    _err_file=$(mktemp -t py-armor.err.XXXXXX 2>/dev/null) || _err_file=""
    if [ -n "$_err_file" ]; then
        py_armor "$@" >"$_out_file" 2>"$_err_file" || _rc=$?
        cat "$_err_file" >&2 2>/dev/null || true
        rm -f "$_err_file" 2>/dev/null || true
    else
        py_armor "$@" >"$_out_file" || _rc=$?
    fi
    PY_ARMOR_OUT=$(cat "$_out_file" 2>/dev/null) || PY_ARMOR_OUT=""
    rm -f "$_out_file" 2>/dev/null || true
    return "$_rc"
}

py_armor_mtime() {
    local _m=""
    _m=$(stat -c %Y "$1" 2>/dev/null) || _m=""
    if [ -z "$_m" ]; then
        _m=$(stat -f %m "$1" 2>/dev/null) || _m=""
    fi
    if [ -z "$_m" ]; then
        if py_armor_capture -I -c 'import os,sys; print(int(os.path.getmtime(sys.argv[1])))' "$1" 2>/dev/null; then
            _m="$PY_ARMOR_OUT"
        fi
    fi
    printf '%s\n' "$_m"
}

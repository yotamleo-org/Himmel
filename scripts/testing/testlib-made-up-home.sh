# shellcheck shell=bash
# testlib-made-up-home.sh: source it; the one made-up home every path test builds (decision 2543), all of it under TMPDIR.
# Calls: muh_need TOOL.. | muh_new NAME | muh_keep VAR.. | muh_run CMD.. | muh_stub TOOL [STATUS] [FILE] | muh_calls TOOL | muh_no_calls TOOL.. | muh_repo FOLDER.. | muh_fenced
# muh_new sets an EXIT trap (call it in the test's own shell, never in $(...)); muh_fenced watches the real home's .gitconfig.

MUH_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 1
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$MUH_SRC/scripts/lib/fixture-tempdir.sh" || exit 1
_muh_roots=()

muh_need() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || {
            echo "made-up-home: missing tool: $tool" >&2
            exit 1
        }
    done
}

_muh_cleanup() {
    local root
    for root in ${_muh_roots[@]+"${_muh_roots[@]}"}; do rm -rf "$root"; done
}

_muh_marker() {
    if [ -e "$_muh_real_home/.gitconfig" ]; then
        cksum <"$_muh_real_home/.gitconfig"
    else
        echo absent
    fi
}

_muh_keyring_stubs() {
    cat >"$MUH_BIN/secret-tool" <<'STUB' || return 1
#!/usr/bin/env bash
root="${0%/bin/*}"
printf 'secret-tool %s\n' "$*" >>"$root/calls.log"
verb="${1:-}"; shift
[ "${1:-}" != --label ] || shift 2
case "$verb" in
    store) IFS= read -r val || true; printf '%s\t%s\n' "$*" "$val" >>"$root/home/keyring.tsv" ;;
    lookup)
        [ -f "$root/home/keyring.tsv" ] || exit 1
        awk -F'\t' -v k="$*" '$1 == k { v = $2; hit = 1 } END { if (hit) printf "%s", v; exit !hit }' "$root/home/keyring.tsv" ;;
esac
STUB
    cat >"$MUH_BIN/busctl" <<'STUB' || return 1
#!/usr/bin/env bash
printf 'busctl %s\n' "$*" >>"${0%/bin/*}/calls.log"
echo 'b false'
STUB
    cat >"$MUH_BIN/security" <<'STUB' || return 1
#!/usr/bin/env bash
root="${0%/bin/*}"
printf 'security %s\n' "$*" >>"$root/calls.log"
case "${1:-}" in
    -i) cat >>"$root/home/keyring.tsv" ;;
    add-generic-password) printf '%s\n' "$*" >>"$root/home/keyring.tsv" ;;
    find-generic-password) exit 44 ;;
esac
STUB
    chmod +x "$MUH_BIN/secret-tool" "$MUH_BIN/busctl" "$MUH_BIN/security"
}

muh_new() {
    local base
    [ "$BASH_SUBSHELL" -eq 0 ] || { echo "made-up-home: muh_new called in a subshell; call it in the test's own shell" >&2; exit 1; }
    base="$(fixture_mktemp_dir)" || exit 1
    _muh_roots+=("$base")
    trap _muh_cleanup EXIT
    _muh_real_home="${HOME:-}"
    _muh_marker_before="$(_muh_marker)"
    _muh_kept=()
    MUH_ROOT="$base/$1"
    MUH_HOME="$MUH_ROOT/home"
    MUH_TMP="$MUH_ROOT/tmp"
    MUH_BIN="$MUH_ROOT/bin"
    MUH_CALLS="$MUH_ROOT/calls.log"
    MUH_REPO=""
    MUH_ORIGIN=""
    mkdir -p "$MUH_HOME" "$MUH_TMP" "$MUH_BIN" "$MUH_ROOT/git-template" || exit 1
    : >"$MUH_CALLS" || exit 1
    printf '[user]\n\tname = Made Up\n\temail = made-up@example.invalid\n[init]\n\tdefaultBranch = main\n' \
        >"$MUH_ROOT/gitconfig" || exit 1
    _muh_keyring_stubs || exit 1
}

muh_keep() {
    _muh_kept+=("$@")
}

muh_run() {
    local name kept=()
    for name in ${_muh_kept[@]+"${_muh_kept[@]}"}; do
        if [ -n "${!name+x}" ]; then kept+=("$name=${!name}"); fi
    done
    env -i ${kept[@]+"${kept[@]}"} \
        PATH="$MUH_BIN:$PATH" \
        HOME="$MUH_HOME" \
        TMPDIR="$MUH_TMP" \
        XDG_CONFIG_HOME="$MUH_HOME/.config" \
        XDG_STATE_HOME="$MUH_HOME/.local/state" \
        XDG_CACHE_HOME="$MUH_HOME/.cache" \
        HIMMEL_CONFIG_DIR="$MUH_HOME/.himmel" \
        CLAUDE_CONFIG_DIR="$MUH_HOME/.claude" \
        PRE_COMMIT_HOME="$MUH_HOME/.pre-commit" \
        GIT_CONFIG_GLOBAL="$MUH_ROOT/gitconfig" \
        GIT_CONFIG_NOSYSTEM=1 \
        GIT_ALLOW_PROTOCOL=file \
        GIT_TEMPLATE_DIR="$MUH_ROOT/git-template" \
        HEADED_ARM_CPUSLICE=off \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$MUH_ROOT/no-bus" \
        XDG_RUNTIME_DIR="$MUH_ROOT/runtime" \
        HIMMEL_SECRETS_RUNTIME_DIR="$MUH_ROOT/runtime" \
        "$@"
}

muh_stub() {
    local tool="$1" status="${2:-0}" print="${3:-}" file="$MUH_BIN/$1"
    if [ -n "$print" ]; then
        cp "$print" "$MUH_ROOT/stub-$tool.out" || return 1
    fi
    {
        printf '#!/usr/bin/env bash\n'
        printf '{ printf %%s %q; [ "$#" -eq 0 ] || printf " %%q" "$@"; echo; } >>%q\n' "$tool" "$MUH_CALLS"
        if [ -n "$print" ]; then printf 'cat %q\n' "$MUH_ROOT/stub-$tool.out"; fi
        printf 'exit %q\n' "$status"
    } >"$file" || return 1
    chmod +x "$file"
}

muh_calls() {
    awk -v tool="$1" '$1 == tool { n++ } END { print n + 0 }' "$MUH_CALLS"
}

muh_no_calls() {
    local tool n rc=0
    for tool in "$@"; do
        n="$(muh_calls "$tool")" || return 1
        if [ "$n" != 0 ]; then
            echo "made-up-home: stand-in $tool was called $n time(s):" >&2
            grep -E "^$tool( |\$)" "$MUH_CALLS" >&2
            rc=1
        fi
    done
    return "$rc"
}

muh_repo() {
    MUH_REPO="$MUH_ROOT/repo"
    MUH_ORIGIN="$MUH_ROOT/origin.git"
    mkdir "$MUH_REPO" || return 1
    muh_run git -C "$MUH_SRC" -c safe.directory="$MUH_SRC" archive -o "$MUH_ROOT/seed.tar" HEAD -- "$@" || return 1
    tar -xf "$MUH_ROOT/seed.tar" -C "$MUH_REPO" || return 1
    rm -f "$MUH_ROOT/seed.tar"
    muh_run git init -q "$MUH_REPO" &&
        muh_run git init -q --bare "$MUH_ORIGIN" &&
        muh_run git -C "$MUH_REPO" add -A -f &&
        muh_run git -C "$MUH_REPO" commit -q -m seed &&
        muh_run git -C "$MUH_REPO" remote add origin "$MUH_ORIGIN" &&
        muh_run git -C "$MUH_REPO" push -q origin main &&
        muh_run git -C "$MUH_REPO" remote set-head origin main
}

muh_fenced() {
    local home url
    case "$MUH_HOME" in
        "$MUH_ROOT"/*) ;;
        *) echo "made-up-home: HOME is not under the root: $MUH_HOME" >&2; return 1 ;;
    esac
    home="$(muh_run printenv HOME)" || return 1
    [ "$home" = "$MUH_HOME" ] || { echo "made-up-home: HOME inside is $home" >&2; return 1; }
    if [ -n "$MUH_REPO" ]; then
        url="$(muh_run git -C "$MUH_REPO" remote get-url --all origin)
$(muh_run git -C "$MUH_REPO" remote get-url --push --all origin)" || return 1
        [ "$url" = "$MUH_ORIGIN
$MUH_ORIGIN" ] || { echo "made-up-home: origin is not the scratch path: $url" >&2; return 1; }
    fi
    [ "$(_muh_marker)" = "$_muh_marker_before" ] || {
        echo "made-up-home: the real home changed: $_muh_real_home/.gitconfig" >&2
        return 1
    }
}

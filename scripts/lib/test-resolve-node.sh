#!/usr/bin/env bash
# Smoke test for scripts/lib/resolve-node.sh.
# Usage: bash scripts/lib/test-resolve-node.sh
# Exit 0 if all cases pass, 1 otherwise.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
LIB="$REPO_ROOT/scripts/lib/resolve-node.sh"

[ -f "$LIB" ] || { echo "FAIL: $LIB not found"; exit 1; }
# shellcheck source=/dev/null
. "$LIB"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

UTILS_ROOT="$(mktemp -d)"
trap 'rm -rf "$UTILS_ROOT"' EXIT
REAL_VOLTA="${VOLTA_HOME:-${HOME:-}/.volta}"
REAL_ASDF="${ASDF_DATA_DIR:-${HOME:-}/.asdf}"
REAL_MISE="${MISE_DATA_DIR:-${HOME:-}/.local/share/mise}"
export VOLTA_HOME="$UTILS_ROOT/no-volta" ASDF_DATA_DIR="$UTILS_ROOT/no-asdf" MISE_DATA_DIR="$UTILS_ROOT/no-mise"
UTILS_DIR="$UTILS_ROOT/utils"
mkdir -p "$UTILS_DIR"
for _t in sort tail; do
    _p="$(command -v "$_t" 2>/dev/null)" && ln -s "$_p" "$UTILS_DIR/$_t" 2>/dev/null
done

make_fake_node() {
    local dir="$1" name="${2:-node}"
    mkdir -p "$dir"
    printf '#!/bin/sh\necho fake\n' > "$dir/$name"
    chmod +x "$dir/$name"
}

echo "== resolve_node: PATH wins over a former nvm-windows install =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/resolve-node-test.XXXXXX")" || exit 1
make_fake_node "$tmp/c/nvm4w/nodejs"
make_fake_node "$tmp/chosen-on-path"
out="$(PATH="$tmp/chosen-on-path:$UTILS_DIR" NVM_SYMLINK="$tmp/c/nvm4w/nodejs" RESOLVE_NODE_NVM4W_DIR="$tmp/c/nvm4w/nodejs" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$tmp/chosen-on-path/node" ]; then
    pass "PATH node beats the former nvm4w node"
else
    fail "PATH priority: rc=$rc out='$out' (want $tmp/chosen-on-path/node)"
fi
rm -rf "$tmp"
echo "== resolve_node: a node inside the project folder ranks last =="
tmp="$(mktemp -d)" || exit 1
make_fake_node "$tmp/project/bin"
make_fake_node "$tmp/tools"
for row in "$tmp/project/bin:$tmp/tools|$tmp/tools/node" "$tmp/project/bin|$tmp/project/bin/node"; do
    dirs="${row%|*}" want="${row#*|}"
    out="$(PATH="$dirs:$UTILS_DIR" CLAUDE_PROJECT_DIR="$tmp/project" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then pass "project folder on PATH -> '$out'"; else fail "project folder on PATH: rc=$rc out='$out' (want $want)"; fi
done
rm -rf "$tmp"
if [ "${1:-}" = --posix-defaults-only ]; then
    [ "$failures" -eq 0 ] || exit 1
    echo "ALL PASS (POSIX defaults)"
    exit 0
fi

echo "== resolve_node: real node on PATH =="
if command -v node >/dev/null 2>&1; then
    out="$(resolve_node)"; rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$out" ]; then pass "PATH node -> '$out' rc0"; else fail "PATH node -> rc=$rc out='$out'"; fi
else
    pass "PATH node -> (skipped: no node on PATH here)"
fi

echo "== resolve_node: found in an injected probe dir (PATH cleared) =="
tmp="$(mktemp -d)" || exit 1; make_fake_node "$tmp/bin"
out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/bin" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$tmp/bin/node" ]; then pass "probe dir -> '$out'"; else fail "probe dir -> rc=$rc out='$out' (want $tmp/bin/node)"; fi
rm -rf "$tmp"

echo "== resolve_node: node.exe variant in probe dir =="
tmp="$(mktemp -d)" || exit 1; make_fake_node "$tmp/bin" "node.exe"
out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/bin" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "node.exe is not a POSIX candidate"; else fail "node.exe -> rc=$rc out='$out' (want rc1 empty)"; fi
rm -rf "$tmp"

echo "== resolve_node: a generic OTHER absolute location does NOT beat a chosen PATH node =="
tmp="$(mktemp -d "${TMPDIR:-/tmp}/resolve-node-test.XXXXXX")"
make_fake_node "$tmp/chosen-on-path"
make_fake_node "$tmp/generic-other-location"
out="$(PATH="$tmp/chosen-on-path:$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/generic-other-location" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$tmp/chosen-on-path/node" ]; then
    pass "chosen PATH node beats a generic other-location node -> '$out'"
else
    fail "chosen PATH node beats a generic other-location node -> rc=$rc out='$out' (want $tmp/chosen-on-path/node, NOT $tmp/generic-other-location/node)"
fi
rm -rf "$tmp"

echo "== resolve_node: no node anywhere -> rc1, empty =="
tmp="$(mktemp -d)"
out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "no node -> rc1 empty"; else fail "no node -> rc=$rc out='$out'"; fi
rm -rf "$tmp"

echo "== resolve_node: nvm picks newest (sort -V, not lexical) =="
tmp="$(mktemp -d)"; nvm="$tmp/nvm"
make_fake_node "$nvm/v8.9.0/bin"
make_fake_node "$nvm/v20.5.0/bin"
make_fake_node "$nvm/v18.0.0/bin"
out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$nvm" FNM_DIR="$tmp/none" resolve_node)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$nvm/v20.5.0/bin/node" ]; then pass "nvm newest -> '$out'"; else fail "nvm newest -> rc=$rc out='$out' (want v20.5.0; lexical bug would give v8.9.0)"; fi
rm -rf "$tmp"

echo "== resolve_node: POSIX-safe scoping, no \`local\` =="
PLUGIN_LIB="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/resolve-node.sh"
for _f in "$LIB" "$PLUGIN_LIB"; do
    _hits="$(grep -nE '(^|[[:space:];&|(])local([[:space:]]|$)' "$_f" | grep -vE '^[0-9]+:[[:space:]]*#')"
    if [ -z "$_hits" ]; then pass "no \`local\` keyword in ${_f#"$REPO_ROOT"/}"; else fail "\`local\` still used in ${_f#"$REPO_ROOT"/}: $_hits"; fi
done
if cmp -s "$LIB" "$PLUGIN_LIB"; then pass "plugin copy byte-identical to scripts/lib copy"; else fail "plugin copy differs from scripts/lib copy"; fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/resolve-node-test.XXXXXX")" || exit 1
make_fake_node "$tmp/probe"
out="$(
    # shellcheck disable=SC2317,SC2329 # the stub is what the sourced function calls
    local() { return 127; }
    set +u
    PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/probe" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node
)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$tmp/probe/node" ]; then pass "probe-dir node found with the \`local\` builtin unavailable"; else fail "no-\`local\` shell, probe dir: rc=$rc out='$out' (want $tmp/probe/node)"; fi
nvm="$tmp/nvm"; make_fake_node "$nvm/v20.5.0/bin"
out="$(
    # shellcheck disable=SC2317,SC2329 # the stub is what the sourced function calls
    local() { return 127; }
    set +u
    PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$nvm" FNM_DIR="$tmp/none" resolve_node
)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "$nvm/v20.5.0/bin/node" ]; then pass "nvm node found with the \`local\` builtin unavailable"; else fail "no-\`local\` shell, nvm: rc=$rc out='$out' (want $nvm/v20.5.0/bin/node)"; fi
out="$(
    # shellcheck disable=SC2317,SC2329 # the stub is what the sourced function calls
    local() { return 127; }
    set +u
    PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node
)"; rc=$?
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "no node -> rc1 empty with the \`local\` builtin unavailable"; else fail "no-\`local\` shell, no node: rc=$rc out='$out'"; fi
rm -rf "$tmp"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/resolve-node-test.XXXXXX")"; make_fake_node "$tmp/probe"
d=keep-d; dirs=keep-dirs; newest=keep-newest; save_ifs=keep-ifs; nvm_root=keep-root; fnm_root=keep-fnm; fnm_newest=keep-fn
PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="$tmp/probe" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" resolve_node >/dev/null
_got="$d $dirs $newest $save_ifs $nvm_root $fnm_root $fnm_newest"
if [ "$_got" = "keep-d keep-dirs keep-newest keep-ifs keep-root keep-fnm keep-fn" ]; then pass "caller's same-named variables untouched by an in-shell call"; else fail "caller variables clobbered: '$_got'"; fi
rm -rf "$tmp"

echo "== 14007: volta, asdf and mise, in a made-up home =="
tmp="$(mktemp -d "$UTILS_ROOT/resolve-node-test.XXXXXX")" || exit 1
found() {
    env -u VOLTA_HOME -u ASDF_DATA_DIR -u MISE_DATA_DIR -u FNM_DIR HOME="$tmp/home" PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="${PROBE:-}" RESOLVE_NODE_NVM_ROOT="${NVM:-$tmp/none}" \
        "$BASH" -c ". \"$LIB\"; resolve_node"
}
for manager in volta asdf mise; do
    case "$manager" in
        volta) root="$tmp/home/.volta/tools/image/node" shim="$tmp/home/.volta/bin" var=VOLTA_HOME ;;
        asdf) root="$tmp/home/.asdf/installs/nodejs" shim="$tmp/home/.asdf/shims" var=ASDF_DATA_DIR ;;
        mise) root="$tmp/home/.local/share/mise/installs/node" shim="$tmp/home/.local/share/mise/shims" var=MISE_DATA_DIR ;;
    esac
    rm -rf "${tmp:?}/home"
    make_fake_node "$shim"
    out="$(found)"; rc=$?
    if [ "$rc" -eq 1 ] && [ -z "$out" ]; then pass "14007 $manager stand-in alone is not taken"; else fail "14007 $manager stand-in alone is not taken -> rc=$rc out='$out'"; fi
    make_fake_node "$root/lts-jod/bin"
    out="$(found)"
    if [ "$out" = "$root/lts-jod/bin/node" ]; then pass "14007 $manager: a folder named after a release line is taken when there is no other"; else fail "14007 $manager: a folder named after a release line is taken when there is no other -> out='$out'"; fi
    mkdir -p "$root/23.0.0/bin/node"
    out="$(found)"
    if [ "$out" = "$root/lts-jod/bin/node" ]; then pass "14007 $manager: a folder in the place of node does not hide a working one"; else fail "14007 $manager: a folder in the place of node does not hide a working one -> out='$out'"; fi
    rm -rf "$root/lts-jod" "$root/23.0.0"
    make_fake_node "$root/8.9.0/bin"
    make_fake_node "$root/20.5.0/bin"
    out="$(found)"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "$root/20.5.0/bin/node" ]; then pass "14007 $manager found in a made-up home, newest first"; else fail "14007 $manager found in a made-up home, newest first -> rc=$rc out='$out'"; fi
    make_fake_node "$root/lts-jod/bin"
    out="$(found)"; rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = "$root/20.5.0/bin/node" ]; then pass "14007 $manager: a folder named after a release line does not hide the newest version"; else fail "14007 $manager: a folder named after a release line does not hide the newest version -> rc=$rc out='$out'"; fi
    make_fake_node "$tmp/probe"
    out="$(PROBE="$tmp/probe" found)"
    make_fake_node "$tmp/nvm/v18.0.0/bin"
    after_nvm="$(NVM="$tmp/nvm" found)"
    if [ "$out" = "$tmp/probe/node" ] && [ "$after_nvm" = "$tmp/nvm/v18.0.0/bin/node" ]; then pass "14007 $manager comes after the known places"; else fail "14007 $manager comes after the known places -> probe='$out' nvm='$after_nvm'"; fi
    moved="$tmp/moved-$manager"
    case "$manager" in
        volta) make_fake_node "$moved/tools/image/node/22.0.0/bin"; want="$moved/tools/image/node/22.0.0/bin/node" ;;
        asdf) make_fake_node "$moved/installs/nodejs/22.0.0/bin"; want="$moved/installs/nodejs/22.0.0/bin/node" ;;
        mise) make_fake_node "$moved/installs/node/22.0.0/bin"; want="$moved/installs/node/22.0.0/bin/node" ;;
    esac
    out="$(PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$tmp/none" FNM_DIR="$tmp/none" "$BASH" -c "$var=\"$moved\"; . \"$LIB\"; resolve_node")"
    if [ "$out" = "$want" ]; then pass "14007 $manager folder follows $var"; else fail "14007 $manager folder follows $var -> out='$out'"; fi
done
rm -rf "$tmp"

if [ -n "${RESOLVE_NODE_REAL_MANAGER:-}" ]; then
    case "$RESOLVE_NODE_REAL_MANAGER" in
        volta) home="$REAL_VOLTA" var=VOLTA_HOME ;;
        asdf) home="$REAL_ASDF" var=ASDF_DATA_DIR ;;
        mise) home="$REAL_MISE" var=MISE_DATA_DIR ;;
        *) home='' var=VOLTA_HOME; fail "unknown RESOLVE_NODE_REAL_MANAGER" ;;
    esac
    bare="$UTILS_ROOT/bare"; mkdir -p "$bare"
    out="$(cd "$bare" && PATH="$UTILS_DIR" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$UTILS_ROOT/none" FNM_DIR="$UTILS_ROOT/none" "$BASH" -c "$var=\"$home\"; . \"$LIB\"; resolve_node")"
    if [ -n "$out" ] && version="$(cd "$bare" && PATH="$UTILS_DIR" "$out" --version)"; then
        case "$out" in
            "$home"/*) pass "14007 real $RESOLVE_NODE_REAL_MANAGER is found without its folder on PATH ($out $version)" ;;
            *) fail "14007 real $RESOLVE_NODE_REAL_MANAGER is found without its folder on PATH -> outside its folder: '$out'" ;;
        esac
    else
        fail "14007 real $RESOLVE_NODE_REAL_MANAGER is found without its folder on PATH -> '$out' does not run"
    fi
fi

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi

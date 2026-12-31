#!/usr/bin/env bash
# evidence: Setup stops and names shfmt or the time limit program with the command that installs it, and passes a machine that has only gtimeout.
# not-shown: a real package install; every program on the search path here is a stand-in, and no package manager is on it.
# mutate: scripts/setup/ensure-tools.sh::shfmt)      echo shfmt ;;
set -uo pipefail

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

setup="$PWD/scripts/setup.sh"

machine() {
    local dir="$1" os="$2" t left
    shift 2; left=" $* "
    mkdir -p "$dir/user"
    for t in bash dirname basename mkdir; do ln -s "$(command -v "$t")" "$dir/$t"; done
    for t in node npm bun python3 jq gh mktemp shfmt timeout gtimeout true; do
        case "$left" in *" $t "*) continue ;; esac
        printf '#!/bin/sh\nexit 0\n' > "$dir/$t"; chmod +x "$dir/$t"
    done
    printf '#!/bin/sh\nexit 1\n' > "$dir/git"
    printf '#!/bin/sh\necho 1000\n' > "$dir/id"
    printf '#!/bin/sh\necho %s\n' "$os" > "$dir/uname"
    chmod +x "$dir/git" "$dir/id" "$dir/uname"
}

run() { env -i HOME="$1/user" PATH="$1" "$1/bash" "$setup" </dev/null 2>&1; }

echo "1. a machine without shfmt"
machine "$w/a" Linux shfmt
a="$(run "$w/a")"; printf '%s\n' "$a"

echo "2. a machine with neither timeout nor gtimeout"
machine "$w/b" Linux timeout gtimeout
b="$(run "$w/b")"; printf '%s\n' "$b"

echo "3. a Mac with only gtimeout"
machine "$w/c" Darwin timeout
c="$(run "$w/c")"; printf '%s\n' "$c"

grep -q 'missing required tools: shfmt' <<< "$a" || fail "setup does not name a missing shfmt"
grep -q 'sudo apt-get install -y shfmt' <<< "$a" || fail "setup does not give the command for shfmt"
grep -q 'missing required tools: timeout' <<< "$b" || fail "setup does not name a missing time limit program"
grep -q 'sudo apt-get install -y coreutils' <<< "$b" || fail "setup does not give the command for it"
grep -q 'All foundational tools present' <<< "$c" || fail "setup refuses a machine that has gtimeout"
echo "EVIDENCE-CLAIM holds"

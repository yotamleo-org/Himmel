#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/testlib-stand-in-program.sh
. "$HERE/testlib-stand-in-program.sh" || exit 1

T="$(mktemp -d -t test-stand-in.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mac" "$T/other"
printf '#!/bin/sh\necho Darwin\n' > "$T/mac/uname"
printf '#!/bin/sh\necho Linux\n' > "$T/other/uname"
printf '#!/bin/sh\necho ran\n' > "$T/program"
chmod +x "$T/mac/uname" "$T/other/uname" "$T/program"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi
}
kind() {
    if [ -L "$1" ]; then echo link; elif [ -f "$1" ]; then echo file; else echo missing; fi
}

PATH="$T/mac:$PATH" stand_in_program "$T/program" "$T/on-mac"
check "on macOS the stand-in is a link" "$(kind "$T/on-mac")" link
PATH="$T/other:$PATH" stand_in_program "$T/program" "$T/elsewhere"
check "elsewhere the stand-in is a file of its own" "$(kind "$T/elsewhere")" file
check "the macOS stand-in runs the program" "$("$T/on-mac")" ran
check "elsewhere the stand-in runs the program" "$("$T/elsewhere")" ran
(cd "$T" && PATH="$T/mac:$PATH" stand_in_program program "$T/mac/from-relative")
check "a macOS stand-in of a relative source runs the program" "$("$T/mac/from-relative")" ran

[ "$fails" -eq 0 ]

#!/usr/bin/env bash
# Promise: block-bare-qmd-query.sh refuses a hidden tmux start on every run, also where no language is set.
# Homebrew's bash on a Mac can crash in a forked shell when it undoes a language setting and none was set before;
# the check read that crash as "nothing to look at". On a Mac the case runs 100 times, because not every run crashes.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
hook=$here/block-bare-qmd-query.sh
tmp=$(mktemp -d "${TMPDIR:-$HOME}/bare-qmd.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails + 1)); fi
}
unset QMD_UNBOUNDED_OK

cat > "$tmp/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -n "${lang_told:-}" ] || { printf "lang-seen:%s\n" "$(printenv LANG || echo unset)" >&2; lang_told=1; } ;; esac' DEBUG
PROBE
seen=''
for set_to in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    out=$(env -u LC_ALL -u LANG -u LC_CTYPE ${set_to:+"$set_to"} BASH_ENV="$tmp/lang-probe.sh" "$BASH" "$hook" 2>&1 </dev/null) || :
    seen="$seen$(sed -n 's/^lang-seen://p' <<< "$out" | sed -n 1p)|"
done
check "14008 every check starts with a language" "$seen" 'C|en_US.UTF-8|unset|'

ask() {
    jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' > "$tmp/call"
    env -u LC_ALL -u LANG -u LC_CTYPE "$BASH" "$hook" < "$tmp/call" > /dev/null 2>&1
    echo "$?"
}
runs=1
[ "$(uname)" != Darwin ] || runs=100
for cmd in 't*x new -d x' '/usr/bin/s*n -dm x'; do
    through=0
    for ((i = 0; i < runs; i++)); do [ "$(ask "$cmd")" = 2 ] || through=$((through + 1)); done
    check "14303 no language: '$cmd' let through in $runs runs" "$through" 0
done
check "a harmless command passes" "$(ask 'ls docs')" 0

[ "$fails" -eq 0 ]

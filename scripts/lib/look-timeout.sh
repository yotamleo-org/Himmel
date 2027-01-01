#!/usr/bin/env bash
# look-timeout.sh — run a command and look at it before it is stopped for time.
set -uo pipefail
case "$0" in */*) here=${0%/*} ;; *) here=. ;; esac
# shellcheck source=proc-tree.sh
. "$here/proc-tree.sh" || exit 2

usage() {
    cat <<'EOF' >&2
look-timeout.sh: run a command and look at it before it is stopped for time.
Usage: look-timeout.sh --name <text> --log <file> --report <file> --limit <s> --most <s> --grace <s> -- <command...>
  --log     the file that takes the command's output; its growth counts as progress
  --report  takes the [LOOK] lines; never the same file as --log
  --limit   from here on the command is looked at and goes on only while it works
  --most    it ends here in any case (never less than --limit)
  --grace   seconds between TERM and KILL
Exit: 124 when it was stopped, 2 usage, else the command's own code.
EOF
    exit 2
}
name='' log='' report='' limit='' most='' grace=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        --) shift; break ;;
        --name|--log|--report|--limit|--most|--grace) [ "$#" -ge 2 ] || usage; printf -v "${1#--}" '%s' "$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ "$#" -gt 0 ] && [ -n "$log" ] && [ -n "$report" ] && [ "$log" != "$report" ] || usage
for n in "$limit" "$most" "$grace"; do case "$n" in ''|*[!0-9]*) usage ;; esac; done
[ "$limit" -ge 1 ] || usage

done_file=$report.rc
{ : > "$report" && : > "$done_file"; } || exit 2
set -m
{ "$@"; printf '%s\n' "$?" > "$done_file"; } <&0 &
pid=$!
(
    proc_tree_watch "$name" "$pid" "$log" "$done_file" "$limit" "$most" > "$report"
    [ "$?" -ne 1 ] || exit 0
    proc_tree_terminate "$pid" "$grace"
) &
watch=$!
set +m
trap 'kill -TERM -"$pid" -"$watch" 2>/dev/null; rm -f "$done_file"; exit 143' TERM INT HUP

wait "$pid" 2>/dev/null
rc=$?
if [ -s "$done_file" ]; then
    read -r rc < "$done_file"
elif grep -q ', stopping it\. Its processes:$' "$report"; then
    wait "$watch" 2>/dev/null
    rc=124
fi
kill -TERM -"$watch" 2>/dev/null
wait "$watch" 2>/dev/null
rm -f "$done_file"
exit "$rc"

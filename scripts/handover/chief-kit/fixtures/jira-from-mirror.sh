#!/usr/bin/env bash
[ "$1" = get ] || exit 2
st="$(sed -n 's/^status: "\(.*\)"$/\1/p' "$ND_MIRROR/$2.md")" || exit 1
[ -n "$st" ] || exit 1
case " ${JIRA_DONE:-} " in *" $2 "*) st=Done ;; esac
printf '%s\tTask\t%s\tstub\n' "$2" "$st"

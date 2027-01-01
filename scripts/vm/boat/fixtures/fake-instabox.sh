#!/usr/bin/env bash
# fake-instabox.sh — offline provider for the pool suite. No network or guest command.
set -uo pipefail
f="$HOME/../fake"
printf '%s\n' "$*" >>"$f/second"
case "$1" in
    usage | workspace) cat "$f/$1" ;;
    snapshot) cat "$f/snapshots" 2>/dev/null || echo '[]' ;;
    create)
        [ "$2" = --name ] || exit 2
        if [ -f "$f/unclear" ]; then echo '{}'; exit 0; fi
        if [ -f "$f/limited" ]; then
            jq -cn --arg name "$3" '[{name: $name}]' >"$f/left"
            [ ! -f "$f/after" ] || cp "$f/after" "$f/usage"
            jq -cn --arg message "$(cat "$f/message")" '{error: {code: "rate_limited", $message, status: 429, retryable: true, retryAt: "2027-01-02T00:00:00Z"}}'
            exit 5
        fi
        if [ -f "$f/signal" ]; then
            p=$PPID top=""
            while [ "$p" -gt 1 ]; do
                case "$(ps -o args= -p "$p")" in */boat-pool.sh\ *) top=$p ;; esac
                p=$(ps -o ppid= -p "$p" | tr -d ' ')
            done
            kill -TERM "$top"
        fi
        state=running
        [ ! -f "$f/starting" ] || state=starting
        jq -cn --arg name "$3" --arg state "$state" '{id:"i_demo",name:$name,state:$state,deleteAt:"later"}'
        [ ! -f "$f/failed" ] || exit 1 ;;
    exec)
        [ ! -f "$f/no-copy" ] || exit 1
        case " $* " in
            *" --background "*) echo '{"jobId":"one"}' ;;
            *" -- sh -s "*)
                script=$(cat)
                case "$script" in
                    *"git init"*) printf '%s\n' "$script" >"$f/copy" ;;
                    *16777216*) [ ! -f "$f/big" ] || echo cut:stdout ;;
                esac ;;
            *" --stdin "*) tar -tf - >"$f/received" && printf '%s\n' "${!#}" >"$f/copy" ;;
        esac ;;
    jobs)
        rc=0
        [ ! -f "$f/exit" ] || read -r rc <"$f/exit"
        jq -cn --argjson rc "$rc" '{jobId:"one",exitCode:$rc}'
        exit "$rc" ;;
    pull)
        case "$3" in
            */stdout) echo ok-suite >"$4" ;;
            */stderr) : >"$4" ;;
            *) exit 2 ;;
        esac ;;
    ls)
        case "$(cat "$f/limited")" in
            gone) echo '[{"name":"other"}]' ;;
            left) cat "$f/left" ;;
            nameless) echo '[{}]' ;;
            *) echo '{"error":{"code":"internal"}}'; exit 1 ;;
        esac ;;
    rm) [[ "$2" = i_demo || "$2" = pool-* ]] && [ "$3" = --yes ] ;;
    *) exit 2 ;;
esac

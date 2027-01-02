#!/usr/bin/env bash
# fake-instabox.sh — offline provider for the pool suite. No network or guest command.
set -uo pipefail
f="$HOME/../fake"
runs() {
    local n=0
    while [ -f "$f/crowd" ] && [ "$(grep -c '^create ' "$f/second")" -lt "$(cat "$f/crowd")" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    [ "$n" -lt 100 ] || touch "$f/alone"
}
printf '%s\n' "$*" >>"$f/second"
case "$1" in
    usage | workspace) cat "$f/$1" ;;
    snapshot) cat "$f/snapshots" 2>/dev/null || echo '[]' ;;
    create)
        if [ "$2" = --help ]; then cat "$f/help"; exit; fi
        [ "$2" = --name ] || exit 2
        if [ -f "$f/none-free" ]; then echo '{"error":{"code":"no_capacity"}}'; exit 75; fi
        n=0
        while [ -f "$f/both" ] && [ "$(grep -c '^usage ' "$f/second")" -lt "$(cat "$f/both")" ] && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
        if [ -f "$f/unclear-once" ]; then mv "$f/unclear-once" "$f/slow"; echo '{}'; exit 0; fi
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
        if [[ " $* " == *" --no-wait "* ]]; then
            id=i_demo
            [ ! -f "$f/crowd" ] || id="i_$3"
            echo "$3" >"$f/name-$id"
            jq -cn --arg id "$id" '{id:"op_demo",type:"create",machineId:$id,state:"queued"}'
        else runs; jq -cn --arg name "$3" '{id:"i_demo",name:$name,state:"running"}'; fi
        [ ! -f "$f/failed" ] || exit 1 ;;
    wait)
        if [ -f "$f/refused" ] || { [ -f "$f/late" ] && [ "$(grep -c '^wait ' "$f/second")" -le "$(cat "$f/late")" ]; }; then echo '{"error":{"code":"cli_error","message":"it is stopped and not queued"}}'; exit 1; fi
        if [ -f "$f/crowd" ] && [ ! -f "$f/asked-$2" ]; then touch "$f/asked-$2"; echo '{"error":{"code":"cli_error","message":"it is stopped and not queued"}}'; exit 1; fi
        runs
        state=running
        [ ! -f "$f/starting" ] || state=starting
        jq -cn --arg id "$2" --arg name "$(cat "$f/name-$2")" --arg state "$state" '{$id,$name,$state,deleteAt:"later"}' ;;
    exec)
        [ ! -f "$f/no-copy" ] || exit 1
        case " $* " in
            *" -- pwd "*) echo /mac-home ;;
            *" --background "*) echo '{"jobId":"one"}' ;;
            *" -- sh -s "*)
                script=$(cat)
                case "$script" in
                    *"git init"*) printf '%s\n' "$script" >"$f/copy" ;;
                    *16777216*) [ ! -f "$f/big" ] || echo cut:stdout ;;
                esac ;;
            *" index-pack "*) cat >"$f/received.pack" && printf '%s\n' "${!#}" >"$f/copy"
                if [ -f "$f/no-github" ]; then echo no-github; exit 1; fi ;;
            *" --stdin "*) tar -tf - >"$f/received" ;;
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
    delete-after) [ -f "$f/there" ] && [ "$*" = "delete-after $(cat "$f/there") 12m --yes" ] ;;
    rm)
        if [ -f "$f/slow" ]; then rm "$f/slow"; runs; fi
        if [ -f "$f/kept" ]; then echo '{"error":{"code":"internal"}}'; exit 1; fi
        if [ -f "$f/busy" ]; then
            [ "$(grep -c '^rm ' "$f/second")" -lt "$(cat "$f/busy")" ] || rm "$f/busy"
            echo '{"error":{"code":"operation_conflict","message":"machine has an active create operation"}}'
            exit 1
        fi
        [[ "$2" = i_demo || "$2" = i_pool-* || "$2" = pool-* || "$2" = shellcheck-* ]] && [ "$3" = --yes ] ;;
    secrets) cat "$f/secrets" ;;
    *) exit 2 ;;
esac

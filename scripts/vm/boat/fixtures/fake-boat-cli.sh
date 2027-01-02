#!/usr/bin/env bash
# fake-boat-cli.sh — an offline stand-in for the boat CLI (https://docs.boat.dev/cli-reference.md): a sandbox is a local folder.
# Usage: copy to <case>/bin/boat; state lives in <case>/fake (limits.json, calls.log, pushed.log, sandboxes/, fail-<verb>, fail-git, list-garbage and list-bare and always-json switches, on-new, on-exec and rewrite-exec hooks, cuts, the number of times a run's reader breaks off, lost, json for a guest that answers in one object, and frames for one that answers a limit over 600 s line by line).
set -uo pipefail
F="$(cd "$(dirname "$0")/.." && pwd)/fake"
mkdir -p "$F/sandboxes"
printf '%s\n' "$*" >>"$F/calls.log"
compgen -e | tr '\n' ' ' >>"$F/env.log"
printf '\n' >>"$F/env.log"

verb="${1:-}"
[ "$#" -eq 0 ] || shift
refused() { [ ! -e "$F/fail-$verb" ] || { cat "$F/fail-$verb" >&2; exit 1; }; }
box() { [ -f "$F/sandboxes/$1/running" ] || { echo "sandbox $1 is not running" >&2; exit 1; }; }
local_path() { case "$2" in /*) printf '%s/sandboxes/%s/root%s' "$F" "$1" "$2" ;; *) printf '%s' "$2" ;; esac; }
read_run() {
    local cuts
    cuts="$(cat "$F/cuts" 2>/dev/null || echo 0)"
    if [ "$cuts" -gt 0 ]; then
        echo $((cuts - 1)) >"$F/cuts"
        head -n 2 "$F/run.$1"
        printf '{"type":"std'
        exit 141
    fi
    cat "$F/run.$1"
    exit "$2"
}
guest_output() {
    local rc o="$F/exec.$$"
    "$@" >"$o.out" 2>"$o.err"
    rc=$?
    if [ -x "$F/rewrite-exec" ]; then
        "$F/rewrite-exec" "$rc" <"$o.out" >"$o.new"
        rc=$?
        mv "$o.new" "$o.out"
    fi
    if [ -e "$F/frames" ] && [ "$secs" -gt 600 ]; then
        {
            jq -cn --argjson pid "$$" '{processId: $pid, stderrOffset: 0, stdoutOffset: 0, type: "attached"}'
            jq -Rsc '{type: "stdout", data: (scan("(?s).{1,1000}"))}' "$o.out"
            jq -Rsc '{type: "stderr", data: .}' "$o.err"
            jq -cn --argjson rc "$rc" '{exitCode: $rc, signal: null, status: "exited", type: "exit"}'
        } >"$F/run.$$"
        read_run "$$" "$rc"
    else
        jq -cn --rawfile out "$o.out" --rawfile err "$o.err" --argjson rc "$rc" '{stdout: $out, stderr: $err, exitCode: $rc, stdoutTruncated: false}'
    fi
    mv -f "$o.out" "$F/exec.out"
    mv -f "$o.err" "$F/exec.err"
    exit "$rc"
}

case "$verb" in
    snapshots)
        refused
        cat "$F/snapshots" 2>/dev/null || echo '{"named":[]}' ;;
    limits)
        refused
        cat "$F/limits.json" ;;
    new)
        refused
        n=$(($(cat "$F/count" 2>/dev/null || echo 0) + 1))
        echo "$n" >"$F/count"
        id="bx_fake$n" labels='{}'
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --label) labels="$(jq -c --arg k "${2%%=*}" --arg v "${2#*=}" '. + {($k): $v}' <<<"$labels")"; shift 2 ;;
                --type | --ttl | --environment | --from) shift 2 ;;
                *) shift ;;
            esac
        done
        mkdir -p "$F/sandboxes/$id/root"
        : >"$F/sandboxes/$id/running"
        jq -cn --arg id "$id" --argjson l "$labels" '{id: $id, state: "idle", labels: $l}' >"$F/sandboxes/$id/meta.json"
        [ ! -x "$F/on-new" ] || "$F/on-new"
        if [ -e "$F/new-garbage" ]; then echo "created, see dashboard"; exit 0; fi
        printf '{"event":"creating","id":"%s"}\n{"event":"ready","id":"%s","ip":"203.0.113.7","state":"idle"}\n' "$id" "$id" ;;
    exec)
        refused
        id="$1" cwd="" envelope="" secs=30
        shift
        box "$id"
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --cwd) cwd="$(local_path "$id" "$2")"; shift 2 ;;
                --timeout) secs="$2"; shift 2 ;;
                --json) envelope=1; shift ;;
                --attach)
                    if [ -f "$F/run.$2" ] && [ ! -e "$F/lost" ]; then read_run "$2" "$(tail -n 1 "$F/run.$2" | jq .exitCode)"; fi
                    printf '{"processId":%s,"type":"attached"}\n{"exitCode":null,"signal":null,"status":"lost","type":"exit"}\n' "$2"
                    exit 1 ;;
                --) shift; break ;;
                *) break ;;
            esac
        done
        [ "$#" -gt 0 ] || { echo "no command" >&2; exit 2; }
        case "$*" in *git*) [ ! -e "$F/fail-git" ] || exit 1 ;; esac
        [ ! -x "$F/on-exec" ] || "$F/on-exec"
        args=()
        for a in "$@"; do args+=("$(local_path "$id" "$a")"); done
        if [ -n "$cwd" ]; then cd "$cwd" 2>/dev/null || { echo "no such directory" >&2; exit 1; }; fi
        [ "${#args[@]}" -gt 1 ] || args=(sh -c "${args[0]}")
        case "$*" in *guest.sh*) [ ! -e "$F/json" ] || guest_output "${args[@]}" ;; esac
        [ -z "$envelope" ] && [ ! -e "$F/always-json" ] && [ ! -e "$F/frames" ] || guest_output "${args[@]}"
        exec "${args[@]}" ;;
    push)
        refused
        id="$1" src="$2" to="$(local_path "$id" "$4")"
        box "$id"
        mkdir -p "$to" && cp -R "$src/." "$to/" || exit 1
        (cd "$src" && find . -type f | sed "s|^\./|$id |") >>"$F/pushed.log" ;;
    extend)
        refused
        box "$1"
        printf '%s\n' "$3" >"$F/sandboxes/$1/ttl" ;;
    delete | stop)
        refused
        [ "${2:-}" = --yes ] || { echo "confirmation needed" >&2; exit 1; }
        [ -d "$F/sandboxes/$1" ] || { echo "no such sandbox" >&2; exit 1; }
        if [ "$verb" = delete ]; then rm -rf "$F/sandboxes/$1"; else rm -f "$F/sandboxes/$1/running"; fi
        printf '%s %s\n' "$verb" "$1" >>"$F/ended.log" ;;
    list)
        refused
        if [ -e "$F/list-garbage" ]; then echo '{"message":"moved"}'; exit 0; fi
        want=""
        while [ "$#" -gt 0 ]; do
            case "$1" in --label) want="$2"; shift 2 ;; *) shift ;; esac
        done
        for m in "$F"/sandboxes/*/meta.json; do [ ! -f "$m" ] || cat "$m"; done |
            jq -cs --arg k "${want%%=*}" --arg v "${want#*=}" --arg bare "$([ -e "$F/list-bare" ] && echo 1)" 'map(select($k == "" or .labels[$k] == $v)) | if $bare == "1" then map(del(.labels)) else . end' ;;
    *) echo "unknown command" >&2; exit 2 ;;
esac

#!/usr/bin/env bash
# scripts/evidence/record-sides.sh - run record.sh once per side in parallel and collect each side's evidence under one out-root.
# standalone-cli: operator — runs record.sh --mode verify sides in parallel for Check 25
set -uo pipefail

usage() {
    printf 'usage: record-sides.sh --record <record.sh> --out-root <dir> --ticket <KEY> --driver-ref <sha> [--pin-ref <ref>] [--jobs <N>] <side,expect,ref[,base,path::text[::+k] or path:line]>...\n' >&2
    exit 2
}

record="" out_root="" ticket="" driver_ref="" pin_ref="" jobs="${EVIDENCE_PARALLEL_SIDES:-}"
specs=()
while [ $# -gt 0 ]; do
    case "$1" in
        --record) [ $# -ge 2 ] || usage; record="$2"; shift 2 ;;
        --out-root) [ $# -ge 2 ] || usage; out_root="$2"; shift 2 ;;
        --ticket) [ $# -ge 2 ] || usage; ticket="$2"; shift 2 ;;
        --driver-ref) [ $# -ge 2 ] || usage; driver_ref="$2"; shift 2 ;;
        --pin-ref) [ $# -ge 2 ] || usage; pin_ref="$2"; shift 2 ;;
        --jobs) [ $# -ge 2 ] || usage; jobs="$2"; shift 2 ;;
        --*) usage ;;
        *) specs+=("$1"); shift ;;
    esac
done
[ -f "$record" ] && [ -n "$out_root" ] && [ -n "$ticket" ] && [ -n "$driver_ref" ] && [ "${#specs[@]}" -gt 0 ] || usage
if [ -z "$jobs" ]; then
    jobs=1
    [ "${CI:-}" != true ] || jobs=3
fi
case "$jobs" in ""|*[!0-9]*) usage ;; esac
jobs=$((10#$jobs))
[ "$jobs" -ge 1 ] || usage
mkdir -p "$out_root" || exit 2

sides=()
pids=()
# shellcheck disable=SC2329
kill_tree() {
    local c
    for c in $(pgrep -P "$1"); do kill_tree "$c"; done
    kill "$1" 2>/dev/null
}
# shellcheck disable=SC2329
reap() {
    local p
    for p in ${pids[@]+"${pids[@]}"}; do
        [ -z "$p" ] || kill_tree "$p"
    done
    # Only now: in this trap, bash's wait for a side that is already dead can last until the next side ends.
    wait 2>/dev/null
}
trap 'reap' EXIT
trap 'exit 130' INT TERM HUP

run_one() {
    local spec="$1" side expect ref base mutate d rc=0
    IFS=, read -r side expect ref base _ <<<"$spec"
    case $spec in *,*,*,*,*) mutate=${spec#*,*,*,*,} ;; *) mutate= ;; esac
    case "$side" in before|after|mutant) ;; *) return 2 ;; esac
    d="$out_root/$side"
    rm -f "$d/out/side.json" "$d/rc"
    mkdir -p "$d" || return 2
    local args=(--mode verify --ticket "$ticket" --side "$side" --ref "$ref" --driver-ref "$driver_ref" --expect "$expect" --out "$d/out")
    [ -z "$pin_ref" ] || args+=(--pin-ref "$pin_ref")
    [ "$side" != mutant ] || args+=(--base "$base" --mutate "$mutate")
    bash "$record" "${args[@]}" > "$d/stdout" 2> "$d/stderr" < /dev/null || rc=$?
    if [ "$rc" -eq 0 ] && [ ! -s "$d/out/side.json" ]; then
        echo "EVIDENCE-REFUSED receipt-missing side=$side" >> "$d/stderr"
        rc=2
    fi
    echo "$rc" > "$d/rc"
    return 0
}

seen_sides=" "
for spec in "${specs[@]}"; do
    side="${spec%%,*}"
    case "$seen_sides" in *" $side "*) echo "record-sides: duplicate side '$side'" >&2; exit 2 ;; esac
    seen_sides="$seen_sides$side "
done

repo="$(dirname "$record")"
for spec in "${specs[@]}"; do
    IFS=, read -r side _ ref base _ <<<"$spec"
    [ "$side" = mutant ] || base="$driver_ref"
    for c in "$driver_ref" "$ref" "$base"; do
        if ! [[ $c =~ ^[0-9a-f]{40}$ ]] || ! git -C "$repo" cat-file -e "$c^{commit}" 2>/dev/null; then
            echo "record-sides: not a commit: '$c'" >&2
            exit 2
        fi
    done
    if [ -L "$out_root/$side" ] || [ -L "$out_root/$side/out" ]; then
        echo "record-sides: the folder of side '$side' is a symlink" >&2
        exit 2
    fi
done

i=0
for spec in "${specs[@]}"; do
    side="${spec%%,*}"
    sides+=("$side")
    if [ "$jobs" -le 1 ]; then
        run_one "$spec"
    else
        run_one "$spec" &
        pids+=("$!")
        i=$((i + 1))
        if [ $((i % jobs)) -eq 0 ]; then
            for p in "${pids[@]}"; do wait "$p" 2>/dev/null; done
            pids=()
        fi
    fi
done
for p in ${pids[@]+"${pids[@]}"}; do wait "$p" 2>/dev/null; done
pids=()

final=0
for side in "${sides[@]}"; do
    d="$out_root/$side"
    rc=$(cat "$d/rc" 2>/dev/null) || rc=2
    printf 'record-sides: side=%s rc=%s\n' "$side" "$rc"
    cat "$d/stdout" 2>/dev/null
    cat "$d/stderr" >&2 2>/dev/null
    [ "$final" -ne 0 ] || final="$rc"
done
exit "$final"

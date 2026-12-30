#!/usr/bin/env bash
# Launch every (task, arm, rep) replicate, at most ABL_JOBS at once, then grade each.
# usage: run_all.sh [--billed] <trees dir> <runs dir> [reps]
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
billed=(); args=()
for a in "$@"; do if [ "$a" = --billed ]; then billed=(--billed); else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
trees=$1; runs=$2; reps=${3:-3}
mkdir -p "$runs"
: >"$runs/launch.log"
n=0
for rep in $(seq 1 "$reps"); do
    for task in t1 t2; do
        for arm in A B C; do
            (
                bash "$here/run_rep.sh" ${billed[@]+"${billed[@]}"} "$task" "$arm" "$rep" "$trees" "$runs" >>"$runs/launch.log" 2>&1
                python3 -I "$here/grade.py" "$task" "$runs/$task/$arm/$rep" "$trees" >>"$runs/grade.log" 2>&1
            ) &
            n=$((n + 1))
            if [ $((n % ${ABL_JOBS:-9})) = 0 ]; then wait; fi
        done
    done
done
wait
echo "all runs finished"
cat "$runs/launch.log"

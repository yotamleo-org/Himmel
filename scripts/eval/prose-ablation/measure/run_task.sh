#!/usr/bin/env bash
# Launch every (arm, rep) replicate of one task in parallel, then grade each.
# usage: run_task.sh [--billed] <task> <trees dir> <runs dir> [reps]
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
billed=(); args=()
for a in "$@"; do if [ "$a" = --billed ]; then billed=(--billed); else args+=("$a"); fi; done
set -- ${args[@]+"${args[@]}"}
task=$1; trees=$2; runs=$3; reps=${4:-3}
mkdir -p "$runs"
for rep in $(seq 1 "$reps"); do
    for arm in A B C; do
        (
            bash "$here/run_rep.sh" ${billed[@]+"${billed[@]}"} "$task" "$arm" "$rep" "$trees" "$runs" >>"$runs/launch.log" 2>&1
            python3 -I "$here/grade.py" "$task" "$runs/$task/$arm/$rep" "$trees" >>"$runs/grade.log" 2>&1
        ) &
    done
done
wait
echo "all $task runs finished"
sort "$runs/launch.log"

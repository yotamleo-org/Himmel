#!/usr/bin/env bash
# poc.sh -- station driver of the microVM proof: one nested GCP worker per run, removed by the run token on every exit.
# Usage: GCP_WORKER_PROJECT=<project> bash scripts/vm/microvm/poc.sh <scratch-dir> station run (exit 0 passed and torn down, 1 failed, 2 usage, 129/130/143 interrupted)
# standalone-cli: operator — run by hand for the live microVM proof
set -uo pipefail

GCLOUD="${GCLOUD:-gcloud}"
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER="$HERE/../../station-ops/gcp-worker.sh"
PROJECT="${GCP_WORKER_PROJECT:-}"
ZONE="${GCP_WORKER_ZONE:-us-central1-a}"
SECRET="${GCP_WORKER_SECRET:-himmel-openrouter-key}"
TRIES="${POC_FIRST_UP_TRIES:-60}"
PAUSE="${POC_FIRST_UP_SLEEP:-15}"
CHILD=""

die() { echo "poc: $1" >&2; exit "${2:-1}"; }
say() { printf '%s\n' "$*" | tee -a "$LOG"; }
random_hex() { od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; }

look() {
    LOOK="$("$GCLOUD" "$@" 2> "$SCRATCH/gcloud.err")" && return 0
    ! grep -Eq 'NOT_FOUND|was not found|does not exist' "$SCRATCH/gcloud.err" || return 1
    say "$(< "$SCRATCH/gcloud.err")"
    return 2
}

step() {
    local what=$1 out
    shift
    if out="$("$GCLOUD" "$@" 2>&1)"; then say "TEARDOWN $what"; return 0; fi
    ! grep -Eq 'NOT_FOUND|[Nn]ot found|does not exist' <<< "$out" || return 0
    say "$out"
    say "TEARDOWN could not: $what"
    return 1
}

remove_instance() {
    look compute instances describe "$RUN" --project="$PROJECT" --zone="$ZONE" --format='value(labels.himmel-run)'
    case $? in 1) return 0 ;; 2) return 1 ;; esac
    [ "$LOOK" = "$TOKEN" ] || { say "TEARDOWN left instance $RUN: it does not carry this run's token"; return 0; }
    step "deleted instance $RUN" compute instances delete "$RUN" --project="$PROJECT" --zone="$ZONE" --quiet
}

remove_account() {
    local rc=0
    look iam service-accounts describe "$SA" --project="$PROJECT" --format='value(description)'
    case $? in 1) return 0 ;; 2) return 1 ;; esac
    [ "$LOOK" = "himmel-run=$TOKEN" ] || { say "TEARDOWN left account $SA: it does not carry this run's token"; return 0; }
    step "removed the binding of $SA" secrets remove-iam-policy-binding "$SECRET" --project="$PROJECT" --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor || rc=1
    step "deleted account $SA" iam service-accounts delete "$SA" --project="$PROJECT" --quiet || rc=1
    return "$rc"
}

check_empty() {
    local out
    out="$("$GCLOUD" compute "$1" list --project="$PROJECT" --filter="name=$RUN" --format='value(name)' 2> "$SCRATCH/gcloud.err")" \
        || { say "$(< "$SCRATCH/gcloud.err")"; say "TEARDOWN could not: list $1"; return 1; }
    [ -z "$out" ] || { say "TEARDOWN $1 still lists $out"; return 1; }
    say "EMPTY $1"
}

teardown() {
    local rc=$? bad=0 kind
    trap '' INT TERM HUP
    [ -z "$CHILD" ] || kill "$CHILD" 2> /dev/null
    say "TEARDOWN run=$RUN"
    remove_instance || bad=1
    remove_account || bad=1
    for kind in instances disks addresses; do
        check_empty "$kind" || bad=1
    done
    if [ "$bad" -eq 1 ]; then
        say "TEARDOWN FAIL: check project $PROJECT for $RUN and $SA"
        [ "$rc" -ne 0 ] || rc=1
    fi
    exit "$rc"
}

on_host() {
    "$GCLOUD" compute ssh "$RUN" --project="$PROJECT" --zone="$ZONE" --quiet --command="$1"
}

phase_first_up() {
    local i out seconds="" action=""
    for ((i = 1; ; i++)); do
        out="$(on_host 'sudo stat -c "%a %n" /run/himmel-worker/openrouter-key && sudo systemctl is-active himmel-proofing-worker.service' 2>&1)" && break # gnu-ok: the command runs on the Ubuntu VM
        [ "$i" -lt "$TRIES" ] || { echo "$out"; echo "FIRST-UP FAIL the key file or the worker service never came up"; return 1; }
        sleep "$PAUSE"
    done
    echo "$out"
    grep -qx '600 /run/himmel-worker/openrouter-key' <<< "$out" || { echo "FIRST-UP FAIL the key file is not mode 0600"; return 1; }
    out="$("$GCLOUD" compute instances describe "$RUN" --project="$PROJECT" --zone="$ZONE" --format='value(scheduling.maxRunDuration.seconds,scheduling.instanceTerminationAction)')" || return 1
    echo "LIFETIME $out"
    read -r seconds action <<< "$out"
    [ "$seconds" = 43200 ] && [ "$action" = DELETE ] || { echo "FIRST-UP FAIL the instance lacks a lifetime flag"; return 1; }
}

phase_spike() { on_host 'bash himmel/scripts/vm/microvm/poc.sh poc-scratch spike'; }
phase_poc() { on_host 'bash himmel/scripts/vm/microvm/poc.sh poc-scratch all'; }

station_run() {
    local phase
    [ -n "$PROJECT" ] || die "set GCP_WORKER_PROJECT" 2
    mkdir -p "$SCRATCH" || die "cannot create $SCRATCH"
    LOG="$SCRATCH/station.log"
    RUN="himmel-mvm-$(date -u +%Y%m%d)-$(random_hex 2)"
    TOKEN="$(random_hex 16)"
    [ "${#RUN}" -eq 24 ] && [ "${#TOKEN}" -eq 32 ] || die "cannot read /dev/urandom"
    SA="hw-$RUN@$PROJECT.iam.gserviceaccount.com"
    trap '' PIPE
    trap teardown EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    bash "$WORKER" --project "$PROJECT" --zone "$ZONE" --secret "$SECRET" --nested --machine n2-standard-4 --name "$RUN" --run-token "$TOKEN" up 2>&1 | tee -a "$LOG" \
        || exit 1
    for phase in first-up spike poc; do
        say "PHASE $phase"
        ( "phase_${phase//-/_}" 2>&1 | tee -a "$LOG" ) &
        CHILD=$!
        wait "$CHILD" || { say "PHASE $phase FAIL"; exit 1; }
        CHILD=""
    done
}

[ $# -eq 3 ] && [ "$2 $3" = "station run" ] || die "usage: poc.sh <scratch-dir> station run" 2
SCRATCH=$1
station_run

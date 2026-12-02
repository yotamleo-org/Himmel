#!/usr/bin/env bash
# Managed launch bridge. Every operation revalidates persisted state and identity.
_FLEET_LAUNCH_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fleet_launch_op() {
    python3 -I "$_FLEET_LAUNCH_LIB/fleet_runtime.py" "$1" --doc "$FLEET_LAUNCH_DOC" \
        --manifest "$FLEET_LAUNCH_MANIFEST" --name "$FLEET_LAUNCH_NAME" \
        --attempt-id "$FLEET_LAUNCH_ATTEMPT" --pid "$$" --lane "${FLEET_LAUNCH_LANE:-native}" "${@:2}"
}

fleet_launch_prepare() {
    local scope begun
    FLEET_LAUNCH_DOC="$1" FLEET_LAUNCH_NAME="$2"
    FLEET_LAUNCH_LANE="${5:-${FLEET_LAUNCH_LANE:-${WORKER_SESSION_LANE:-native}}}"
    scope=$(python3 -I "$_FLEET_LAUNCH_LIB/fleet_runtime.py" resolve --doc "$1" --manifest "${3:-}") || return 10
    FLEET_LAUNCH_MANAGED=$(printf '%s\n' "$scope" | jq -r .managed) || return 10
    [ "$FLEET_LAUNCH_MANAGED" = true ] || return 0
    FLEET_LAUNCH_MANIFEST=$(printf '%s\n' "$scope" | jq -r .manifest) || return 10
    FLEET_LAUNCH_ATTEMPT="${4:-$(cat /proc/sys/kernel/random/uuid)}" || return 10
    begun=$(fleet_launch_op begin --join-attempt "${6:-}") || return 10
    if [ -n "$(printf '%s\n' "$begun" | jq -r '.joined // empty')" ]; then
        FLEET_LAUNCH_MANAGED=false
        unset FLEET_LAUNCH_ATTEMPT
        return 0
    fi
    export FLEET_LAUNCH_DOC FLEET_LAUNCH_NAME FLEET_LAUNCH_MANIFEST FLEET_LAUNCH_ATTEMPT
    export FLEET_LAUNCH_LANE WORKER_SESSION_DOC="$1" WORKER_SESSION_ATTEMPT_ID="$FLEET_LAUNCH_ATTEMPT"
    fleet_launch_op check >/dev/null
}

FLEET_BRAKE_LIFT_OWN_MARKER=HIMMEL_CONSOLE_LEG

fleet_brake_lift_env() {
    FLEET_BRAKE_LIFT_ENV=(env -u "$FLEET_BRAKE_LIFT_OWN_MARKER" CADENCE_USAGE_BURST_CAP=off)
}

fleet_brake_hop_clean() {
    local kv seen=1
    local -a copy=()
    declare -F _csg_has_marker >/dev/null && [ -n "${FLEET_BRAKE_LIFT_OWN_MARKER:-}" ] && [ -r "$1" ] || return 1
    case "$1" in /proc/[0-9]*/environ) ;; *) return 1 ;; esac
    while IFS= read -r -d '' kv; do
        case "$kv" in "$FLEET_BRAKE_LIFT_OWN_MARKER"=*) continue ;; esac
        copy+=("$kv"); [ "$kv" != HEADED_ARM_BRAKE_OFF=1 ] || seen=0
    done < "$1"
    [ "$seen" -eq 0 ] || return 1
    ! _csg_has_marker <(printf '%s\0' "${copy[@]}")
}

fleet_launch_commit() {
    [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] || return 0
    local token
    if [ "${1:-}" = --brake-off ]; then
        fleet_brake_lift_env
        token=$("${FLEET_BRAKE_LIFT_ENV[@]}" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$FLEET_LAUNCH_NAME" CADENCE_USAGE_CALLER_PID="$$" \
            CADENCE_USAGE_RECHECK_ATTEMPT="$FLEET_LAUNCH_ATTEMPT" bash "$_FLEET_LAUNCH_LIB/usage-preflight.sh") || return 10
    else
    token=$(CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER="$FLEET_LAUNCH_NAME" CADENCE_USAGE_CALLER_PID="$$" \
        CADENCE_USAGE_RECHECK_ATTEMPT="$FLEET_LAUNCH_ATTEMPT" bash "$_FLEET_LAUNCH_LIB/usage-preflight.sh") || return 10
    fi
    case "$token" in PROCEED|BANK-STALE|BANK-UNKNOWN) ;; *) return 10 ;; esac
    fleet_launch_op commit >/dev/null
}

fleet_launch_outcome() {
    [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] || return 0
    fleet_launch_op outcome --phase "$1" >/dev/null
}

fleet_launch_finish() {
    [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] || return 0
    local result
    result=$(fleet_launch_op finish) || return 10
    if [ "$(printf '%s\n' "$result" | jq -r .phase)" = refused ]; then fleet_launch_release; fi
}

fleet_launch_release() {
    [ "${FLEET_LAUNCH_MANAGED:-false}" = true ] || return 0
    python3 -I "$_FLEET_LAUNCH_LIB/fleet_runtime.py" release --attempt-id "$FLEET_LAUNCH_ATTEMPT" --pid "$$" >/dev/null
}

# fleet_launch_runtime_line <runtime path> <doc> <name> <manifest> <launch text>
# prints the shell text a scheduled body runs to hand <launch text> to the fleet
# runtime. The runtime supervises the launch from its commit to its terminal
# outcome, so it runs as long as the session does: the line carries no time bound
# (the python armor's bound would end every managed session).
fleet_launch_runtime_line() {
    printf 'python3 -I %s run --doc %s --name %s --manifest %s -- bash -c %s' \
        "$(fleet_launch_sh_quote "$1")" "$(fleet_launch_sh_quote "$2")" "$(fleet_launch_sh_quote "$3")" \
        "$(fleet_launch_sh_quote "$4")" "$(fleet_launch_sh_quote "$5")"
}

fleet_launch_fire_check_open() {
    local q_runtime q_doc
    q_runtime=$(printf '%q' "$1")
    q_doc=$(printf '%q' "$2")
    printf '%s\n' "if _arm_fire_scope=\$(python3 -I $q_runtime resolve --doc $q_doc) && printf '%s\\n' \"\$_arm_fire_scope\" | jq -e '.managed == false' >/dev/null 2>&1; then"
}

# fleet_launch_sh_quote <text>
# prints <text> as one shell word that a plain POSIX sh reads back byte for byte. printf %q
# is used while it stays in the backslash form; for text with a newline or another control
# byte it writes the ANSI-C form ($'...'), which a POSIX sh without that form (dash before
# 0.5.13) reads as a literal dollar and a single-quoted string, so that text is single-quoted.
fleet_launch_sh_quote() {
    local q sq="'" esc="'\\''"
    q=$(printf '%q' "$1")
    case "$q" in
        "\$'"*) printf "'%s'" "${1//$sq/$esc}" ;;
        *) printf '%s' "$q" ;;
    esac
}

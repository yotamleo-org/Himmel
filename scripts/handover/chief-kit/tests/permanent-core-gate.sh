# shellcheck shell=bash

check_permanent_core_gate() {
    local default_output retired_output called=0
    : > "$CG/calls.log" || return 1
    default_output=$(unset HIMMEL_FLAG_CORE_GATE && runcg "$1") || return 1
    if [ -s "$CG/calls.log" ]; then called=1; fi
    retired_output=$(HIMMEL_FLAG_CORE_GATE=0 runcg "$1") || return 1

    has "(8592) no flag set: a core ticket with no signed spec is a DESIGN row" "$default_output" "DESIGN${TAB}HIMMEL-901${TAB}NO-SPEC${TAB}"
    if [ "$(without_age "$default_output")" = "$(without_age "$retired_output")" ]; then
        pass "(8592) the old flag variable set to 0 changes nothing (the gate is permanent)"
    else
        fail "(8592) HIMMEL_FLAG_CORE_GATE=0 changed the output: $(diff <(printf '%s\n' "$default_output") <(printf '%s\n' "$retired_output") | head -5)"
    fi
    if [ "$called" = 1 ]; then
        pass "(8592) the CLI is asked with no flag set"
    else
        fail "(8592) the CLI was never asked with no flag set"
    fi
}

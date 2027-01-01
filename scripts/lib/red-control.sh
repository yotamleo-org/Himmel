#!/usr/bin/env bash
# scripts/lib/red-control.sh -- the RED-control contract.
# Platform guard: POSIX bash 3.2+.
RED_CONTROL_RC_PASS=0
RED_CONTROL_RC_CRASHED=1
RED_CONTROL_RC_EMPTY=2
RED_CONTROL_RC_WRONG_MUTATION=3
RED_CONTROL_RC_NOT_RED=4
RED_CONTROL_RC_BROKEN=5

red_control_run() {
    local cwd="" errfile=""
    local envs=()
    RED_CONTROL_RAN=0
    RED_CONTROL_OUT=""
    RED_CONTROL_RC=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --cwd|--env|--stderr)
                if [ $# -lt 2 ]; then
                    printf 'red_control_run: option %s requires a value\n' "$1" >&2
                    return "$RED_CONTROL_RC_BROKEN"
                fi
                ;;
        esac
        case "$1" in
            --cwd)    cwd="$2"; shift 2 ;;
            --env)    envs+=("$2"); shift 2 ;;
            --stderr) errfile="$2"; shift 2 ;;
            --)       shift; break ;;
            *)
                printf 'red_control_run: unknown option %s\n' "$1" >&2
                return "$RED_CONTROL_RC_BROKEN"
                ;;
        esac
    done
    if [ $# -eq 0 ]; then
        printf 'red_control_run: no command given (did you forget --?)\n' >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi
    [ -n "$cwd" ] || cwd="$PWD"
    if [ -z "$errfile" ]; then
        errfile="${RED_CONTROL_TMPDIR:-${TMPDIR:-/tmp}}/red-control-stderr.$$"
    fi
    if ! : > "$errfile" 2>/dev/null; then
        printf 'red_control_run: cannot write the stderr capture %s\n' "$errfile" >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi
    RED_CONTROL_ERRFILE="$errfile"
    RED_CONTROL_OUT="$(cd "$cwd" && env ${envs[@]+"${envs[@]}"} "$@" 2>"$errfile")"
    RED_CONTROL_RC=$?
    RED_CONTROL_RAN=1
    return 0
}

red_control_assert() {
    local label="" observed="" wrong="" correct="" note=""
    local expect_rc=0 have_observed=0 have_wrong=0 have_correct=0

    local ran="${RED_CONTROL_RAN:-0}"
    RED_CONTROL_RAN=0

    while [ $# -gt 0 ]; do
        case "$1" in
            --label|--observed|--expect-wrong|--correct|--expect-rc|--note)
                if [ $# -lt 2 ]; then
                    printf 'FAIL: red_control_assert RED-control broken: option %s requires a value\n' "$1" >&2
                    return "$RED_CONTROL_RC_BROKEN"
                fi
                ;;
        esac
        case "$1" in
            --label)        label="$2"; shift 2 ;;
            --observed)     observed="$2"; have_observed=1; shift 2 ;;
            --expect-wrong) wrong="$2"; have_wrong=1; shift 2 ;;
            --correct)      correct="$2"; have_correct=1; shift 2 ;;
            --expect-rc)    expect_rc="$2"; shift 2 ;;
            --note)         note="$2"; shift 2 ;;
            *)
                printf 'FAIL: red_control_assert RED-control broken: unknown option %s\n' "$1" >&2
                return "$RED_CONTROL_RC_BROKEN"
                ;;
        esac
    done

    [ -n "$label" ] || label="(unlabelled)"

    if [ "$ran" != "1" ]; then
        printf 'FAIL: %s RED-control broken: assert called without a preceding red_control_run (nothing ran, so nothing is proved)\n' "$label" >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi
    if [ "$have_observed" -ne 1 ] || [ "$have_wrong" -ne 1 ]; then
        printf 'FAIL: %s RED-control broken: --observed and --expect-wrong are both required (point 3 of the contract has no meaning without the specific predicted value)\n' "$label" >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi
    if [ -z "$wrong" ]; then
        printf 'FAIL: %s RED-control broken: --expect-wrong is empty; the empty string is what a crashed mutant produces, so it can never BE the predicted wrong value\n' "$label" >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi
    if [ "$have_correct" -eq 1 ] && [ "$correct" = "$wrong" ]; then
        printf 'FAIL: %s RED-control broken: --correct and --expect-wrong are the same value (%s); this control could never distinguish red from green\n' "$label" "$wrong" >&2
        return "$RED_CONTROL_RC_BROKEN"
    fi

    if [ "$RED_CONTROL_RC" != "$expect_rc" ]; then
        printf 'FAIL: %s RED-control crashed: the mutant exited %s, expected %s - a mutant that died before reaching the mutated line proves nothing%s\n' \
            "$label" "$RED_CONTROL_RC" "$expect_rc" "$(_red_control_stderr_tail)" >&2
        return "$RED_CONTROL_RC_CRASHED"
    fi

    if [ -z "$RED_CONTROL_OUT" ]; then
        printf 'FAIL: %s RED-control empty: the mutant exited %s but produced NO output; an empty value differs from every correct value, so this control would pass vacuously\n' \
            "$label" "$RED_CONTROL_RC" >&2
        return "$RED_CONTROL_RC_EMPTY"
    fi
    if [ -z "$observed" ]; then
        printf 'FAIL: %s RED-control empty: the mutant ran and printed output, but the observed value extracted from it is empty - the extraction, not the mutation, is what this control is testing\n' \
            "$label" >&2
        return "$RED_CONTROL_RC_EMPTY"
    fi

    if [ "$have_correct" -eq 1 ] && [ "$observed" = "$correct" ]; then
        printf 'FAIL: %s RED-control genuinely-not-red: the mutant produced the CORRECT value (%s) - the assertion this control claims to protect cannot tell the mutant from the real script, so it is vacuous\n' \
            "$label" "$correct" >&2
        return "$RED_CONTROL_RC_NOT_RED"
    fi
    if [ "$observed" != "$wrong" ]; then
        printf 'FAIL: %s RED-control wrong-mutation: the mutant produced %s, but the predicted wrong value was %s - this mutation is not exercising the failure mode the control claims to\n' \
            "$label" "$observed" "$wrong" >&2
        return "$RED_CONTROL_RC_WRONG_MUTATION"
    fi

    printf '%s RED confirmed: the mutant ran (rc=%s) and produced the predicted wrong value %s (the real script produces %s)%s\n' \
        "$label" "$RED_CONTROL_RC" "$observed" \
        "$([ "$have_correct" -eq 1 ] && printf '%s' "$correct" || printf 'something else')" \
        "$([ -n "$note" ] && printf ' - %s' "$note")"
    return "$RED_CONTROL_RC_PASS"
}

_red_control_stderr_tail() {
    local f="${RED_CONTROL_ERRFILE:-}"
    [ -n "$f" ] && [ -s "$f" ] || return 0
    printf ' - its stderr: %s' "$(tail -n 3 "$f" | tr '\n' '|')"
}

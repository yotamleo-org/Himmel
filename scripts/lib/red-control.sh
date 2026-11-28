#!/usr/bin/env bash
# scripts/lib/red-control.sh -- the RED-control contract.
#
# A mutation control proves a test assertion is non-vacuous: build a scratch
# copy of the script under test with one line changed, run the real fixture
# against the mutant, and assert the case would have gone RED. The pattern has
# a silent failure mode -- controls written as inequality/absence checks
# ("the mutant's value differs from the correct one") are SATISFIED by a mutant
# that crashed, exited early or emitted nothing, because the empty string
# differs from everything. Such a control prints "RED confirmed" while proving
# nothing, and looks identical to one that genuinely exercised the mutation.
# Confirmed twice on 2026-09-05 (T7 in scripts/cr/test-pr-check-context.sh,
# fixed in PR #2135; case 18m, now in scripts/ci/test-run-shell-tests-
# discovery.sh, which was split out of test-run-shell-tests.sh).
#
# The contract a valid control must establish, all four points:
#   (a) the mutant RAN         -- its exit status is captured and asserted
#   (b) it PRODUCED a value    -- empty output is a control failure, not evidence
#   (c) the value is the SPECIFIC wrong one predicted, not merely != correct
#   (d) distinct failure messages per mode, so the next reader can tell which
#       happened: crashed / empty / wrong-mutation / genuinely-not-red
#
# Usage (two phases -- the split is deliberate: red_control_run is the only way
# to record an exit status, so point (a) cannot be skipped by forgetting to
# capture it, and the recorded run is consumed by exactly one assert):
#
#   RED_CONTROL_TMPDIR="$tmp"        # optional; where stderr capture files land
#   . "$DIR/../lib/red-control.sh"
#
#   rows_before=$(...)
#   red_control_run --cwd "$wt" --env HIMMEL_REPO="$anchor" -- bash "$mutant"
#   rows_after=$(...)
#   red_control_assert \
#     --label "T26" \
#     --observed     "delegated=$(get_kv "$RED_CONTROL_OUT" delegated) rows=$((rows_after - rows_before))" \
#     --expect-wrong "delegated=yes rows=0" \
#     --correct      "delegated=yes rows=1" \
#     --note "WITHOUT head-binding the stale-head capability IS silently accepted" \
#     || fail=1
#
# The discipline is the caller's: mutants live in mktemp scratch copies
# only. This library never repoints a path a destructive trap consumes -- it
# creates exactly one file (the stderr capture) and never removes a directory.
#
# Platform guard: POSIX bash 3.2+.
# Pure shell -- command substitution, `env`, string compare; the only
# consumers are shell test suites.
#
# Sourced, never executed. Sets no `set -e`/`set -u` of its own and exits
# nothing: every function RETURNS, so a control failure cannot abort a suite
# mid-fixture and leave scratch state behind.

# Exit statuses returned by red_control_assert -- one per contract failure
# mode, so a caller (and this library's own test) can assert WHICH mode fired
# rather than merely that something failed.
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

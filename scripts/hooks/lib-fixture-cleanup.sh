# Self-cleaning fixture folder for suites that sit in the real home. SOURCED, not a suite.
# fixture_make_dir <root> <prefix> <suite-file-name> [legacy-entry] sets FIXTURE_DIR (<prefix>-<pid>-XXXXXX, marked with the suite name), removed on EXIT, INT and TERM.
# fixture_sweep_stale takes the same arguments and removes this suite's folders whose pid no longer runs the suite; it keeps a folder whenever it cannot tell.
# shellcheck shell=bash

_fixture_pid_runs_suite() {
    local args
    kill -0 "$1" 2>/dev/null || return 1  # swallow-ok: a dead pid is the answer, not an error
    args="$(ps -p "$1" -o args= 2>/dev/null)"  # swallow-ok: an empty answer reads as alive below
    [ -n "$args" ] || return 0
    case "$args" in *"$2"*) return 0 ;; esac
    return 1
}

fixture_sweep_stale() {
    local root="$1" prefix="$2" suite="$3" legacy_entry="${4:-}" d rest pid empty
    for d in "$root/$prefix"-*; do
        empty=""
        { [ -d "$d" ] && [ ! -L "$d" ] && [ -O "$d" ]; } || continue
        rest="${d##*/}"
        rest="${rest#"$prefix"-}"
        case "$rest" in
            [0-9]*-??????)
                pid="${rest%%-*}"
                case "$pid" in *[!0-9]*) continue ;; esac
                if [ -f "$d/.fixture-suite" ] && [ -r "$d/.fixture-suite" ] && [ "$(<"$d/.fixture-suite")" = "$suite" ]; then
                    :
                elif [ -z "$(ls -A "$d" 2>/dev/null)" ]; then  # swallow-ok: an unlistable folder reads as empty and only rmdir touches it
                    empty=1
                else
                    continue
                fi
                _fixture_pid_runs_suite "$pid" "$suite" && continue
                ;;
            ??????)
                { [ -n "$legacy_entry" ] && [ -d "$d/$legacy_entry" ]; } || continue
                [ -n "$(find "$d" -maxdepth 0 -mmin +60 2>/dev/null)" ] || continue  # swallow-ok: a failed find leaves the folder in place
                ;;
            *) continue ;;
        esac
        if [ -n "$empty" ]; then rmdir "$d"; else rm -rf -- "$d"; fi
    done
}

fixture_make_dir() {
    FIXTURE_DIR=""
    trap 'rm -rf -- "$FIXTURE_DIR"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    fixture_sweep_stale "$@"
    FIXTURE_DIR="$(mktemp -d "$1/$2-$$-XXXXXX")" || return 1 # prim-ok: the fixture must sit outside every temp path or the main-checkout fence exempts it
    printf '%s\n' "$3" > "$FIXTURE_DIR/.fixture-suite"
}

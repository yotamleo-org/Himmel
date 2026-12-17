# Self-cleaning fixture folder for suites that sit in the real home. SOURCED, not a suite.
# fixture_make_dir <root> <prefix> <suite-file-name> sets FIXTURE_DIR, named <prefix>-<pid>-XXXXXX, removed on EXIT, INT and TERM.
# fixture_sweep_stale takes the same arguments and removes this suite's folders whose pid no longer runs the suite.
# shellcheck shell=bash

_fixture_pid_runs_suite() {
    kill -0 "$1" 2>/dev/null || return 1  # swallow-ok: a dead pid is the answer, not an error
    case "$(ps -p "$1" -o args= 2>/dev/null)" in *"$2"*) return 0 ;; esac  # swallow-ok: no ps row means not the suite
    return 1
}

fixture_sweep_stale() {
    local root="$1" prefix="$2" suite="$3" d rest pid
    for d in "$root/$prefix"-*; do
        { [ -d "$d" ] && [ ! -L "$d" ] && [ -O "$d" ]; } || continue
        rest="${d##*/}"
        rest="${rest#"$prefix"-}"
        case "$rest" in
            [0-9]*-*)
                pid="${rest%%-*}"
                case "$pid" in *[!0-9]*) continue ;; esac
                _fixture_pid_runs_suite "$pid" "$suite" && continue
                ;;
            *)
                [ -z "$(find "$d" -maxdepth 0 -mmin -60 2>/dev/null)" ] || continue  # swallow-ok: a failed find leaves the folder in place
                ;;
        esac
        rm -rf -- "$d"
    done
}

fixture_make_dir() {
    FIXTURE_DIR=""
    trap 'rm -rf -- "$FIXTURE_DIR"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    fixture_sweep_stale "$1" "$2" "$3"
    FIXTURE_DIR="$(mktemp -d "$1/$2-$$-XXXXXX")" || return 1 # prim-ok: the fixture must sit outside every temp path or the main-checkout fence exempts it
}

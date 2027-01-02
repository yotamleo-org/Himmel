#!/usr/bin/env bash
# run-one-test.sh <test file>: starts one test file of the checkout it is called in, with the program that fits it.
# Exit: the test's own; 2 usage; 127 when nothing here can start it.
set -uo pipefail
case "${1:-}" in
-h|--help|'') echo 'usage: run-one-test.sh <test file>' >&2; exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd) || exit 127
t="$1"
case "$t" in
    *.e2e.*) echo "run-one-test: no runner here for $t" >&2; exit 127 ;;
    marketplace/plugins/obsidian-triage/*.py) bash marketplace/plugins/obsidian-triage/tools/ensure-deps.sh && exec python3 "$t" ;;
    *.py) exec python3 "$t" ;;
    *_test.go)
        module="${t%/*}"
        while [ ! -f "$module/go.mod" ]; do
            case "$module" in */*) module="${module%/*}" ;; *) echo "run-one-test: no go.mod above $t" >&2; exit 127 ;; esac
        done
        package="${t%/*}"; package="${package#"$module"}"
        cd "$module" && exec go test -count=1 ".$package" ;;
    *.test.ts|*.test.js|*.test.mjs)
        bash "$here/../cr/impacted-suites.sh" --runner "$t" > /dev/null || exit 127
        exec bash "$here/../cr/impacted-suites.sh" --run "$t" ;;
    *.sh|*.mjs|*.js) exec bash "$here/../cr/impacted-suites.sh" --run "$t" ;;
    *) echo "run-one-test: no runner here for $t" >&2; exit 127 ;;
esac

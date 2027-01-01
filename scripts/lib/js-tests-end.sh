#!/usr/bin/env bash
# Starts JavaScript tests and is red when a test file stops before the end of its tests, also with exit code 0.
# Usage: js-tests-end.sh -- node [option...] --test [option...] <file>... | js-tests-end.sh -- bun test [argument...] | js-tests-end.sh -- npm test
# Exit: the code of node, bun or npm, 1 when that was 0 and an end is missing, 2 usage.
set -uo pipefail
reporter="$(cd "$(dirname "${BASH_SOURCE[0]}")/../ci" && pwd)/node-suite-reporter.mjs"
[ "${1:-}" = -- ] && shift
# shellcheck source=scripts/lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || exit 1
tmp=$(tmpdir) || exit 1
trap 'rm -rf "$tmp"' EXIT
unset NODE_TEST_CONTEXT FORCE_COLOR CLICOLOR_FORCE
case "${1:-}" in
    node)
        args=() seen=0
        for a in "$@"; do
            args+=("$a")
            [ "$a" = --test ] || continue
            seen=1
            args+=("--test-reporter=$reporter" "--test-reporter-destination=$tmp/events" --test-reporter=spec --test-reporter-destination=stdout)
        done
        if [ "$seen" = 1 ]; then
            trap 'kill "$child"; wait "$child"; exit 143' INT TERM
            "${args[@]}" &
            child=$!
            wait "$child"
            exit
        fi ;;
    bun)
        if [ "${2:-}" = test ]; then
            bun test --reporter=junit "--reporter-outfile=$tmp/ended.xml" "${@:3}" 2>&1 | tee "$tmp/said"
            rc=${PIPESTATUS[0]}
            if [ "$rc" = 0 ] && ! { [ -s "$tmp/ended.xml" ] && grep -qE '^Ran [0-9]+ tests? across [0-9]+ files?\.' "$tmp/said"; }; then
                echo "js-tests-end: bun did not report the end of its run: a test file ended the process early" >&2
                rc=1
            fi
            exit "$rc"
        fi ;;
    npm)
        if [ "$*" = "npm test" ]; then
            commands=$(npm pkg get scripts) || exit 1
            asked=0
            if grep -qE -e '--test([^-[:alnum:]]|$)' <<< "$commands"; then
                asked=1
                if [[ "$commands" == *NODE_OPTIONS* ]]; then
                    echo "js-tests-end: the scripts of this package set NODE_OPTIONS, which drops the question for the end of node's tests; give node the option itself" >&2
                    exit 1
                fi
                export NODE_OPTIONS="${NODE_OPTIONS:-} --test-reporter=$reporter --test-reporter-destination=$tmp/events --test-reporter=spec --test-reporter-destination=stdout"
            fi
            npm test
            rc=$?
            if [ "$rc" = 0 ] && [ "$asked" = 1 ] && ! grep -qaF '{"complete":true}' "$tmp/events" 2> /dev/null; then
                echo "js-tests-end: node --test stands in the scripts of this package, but no run of it reported its end" >&2
                rc=1
            fi
            exit "$rc"
        fi ;;
esac
echo "usage: js-tests-end.sh -- node [option...] --test [option...] <file>... | js-tests-end.sh -- bun test [argument...] | js-tests-end.sh -- npm test" >&2
exit 2

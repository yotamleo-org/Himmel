#!/usr/bin/env bash
# evidence: On GitHub, a Node run the reporter refuses ends with a line that names the test file and why.
# verify: fix
# mutate: scripts/ci/node-suite-reporter.mjs::for (const why of refused) writeNow(
# not-shown: a finished GitHub run with this change (https://github.com/yotamleo-org/Himmel)
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
reporter="$PWD/scripts/ci/node-suite-reporter.mjs"
[ -f "$reporter" ] || { echo "setup: the reporter is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14454.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cd "$w" || { echo "setup: no scratch directory"; exit 2; }

rc=0
echo "import test from 'node:test'; test('a', () => {});" > whole.test.mjs
echo "console.log('ok');" > plain.test.mjs
env GITHUB_ACTIONS=true node --test --test-reporter="$reporter" --test-reporter-destination=report.jsonl \
    --test-reporter=spec --test-reporter-destination=stdout whole.test.mjs plain.test.mjs > out 2>&1 || rc=$?
last="$(tail -n 1 out | sed -E 's/duration_ms [0-9.]+/duration_ms N/')"
here="$(pwd -P)/"
last="${last//"$here"/}"

echo "A run with whole.test.mjs and plain.test.mjs, which never imports node:test"
echo "exit $rc"
echo "last line: $last"
want='::error title=node-suite-reporter::plain.test.mjs did not report the end of its run: it ran no node:test test, or its process ended early'
if [ "$rc" = 1 ] && [ "$last" = "$want" ]; then echo "EVIDENCE-CLAIM holds"; else echo "EVIDENCE-CLAIM fails: the last line does not name the file and why"; exit 1; fi

#!/usr/bin/env bash
# evidence: The Status page shows a path under /data as "(file)", and leaves a route such as /api/data as it is. (its rows: https://bun.sh/docs/cli/test)
# not-shown: the page in a real browser on a machine that keeps its work under /data (https://developer.mozilla.org)
# verify: fix
# tools: bun
# mutate: scripts/config-ui/status-reader.ts::etc|data|usr
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"

echo "text: a file under /data, then the route /api/data"
got="$(MASKER="$PWD/scripts/config-ui/status-reader.ts" bun -e 'const { noPaths } = await import(process.env.MASKER); console.log(noPaths("Read /data/work/a.txt, then /api/data"));' 2>/dev/null)" || fail "the masker could not be loaded"
case "$got" in
    "Read (file), then /api/data") echo "shown: $got" ;;
    */data/work*) fail "a path under /data is shown in full" ;;
    *) fail "the answer is not the text with the path replaced and the route kept" ;;
esac
echo "EVIDENCE-CLAIM holds"

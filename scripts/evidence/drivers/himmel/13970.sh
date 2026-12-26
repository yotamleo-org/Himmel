#!/usr/bin/env bash
# evidence: a test could read the settings of the main checkout; with the switch the test setup sets, the Jira tool looks up no install settings file inside a test (https://vitest.dev/config/setupfiles)
# verify: fix
# mutate: scripts/jira/src/env-file.ts::return join(here, 'no-install-env');
# tools: bun
# not-shown: the Jira tool's own test run, which the pull request's checks run; no settings file is opened here, only which one would be looked up (https://vitest.dev/config/setupfiles)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f scripts/jira/src/env-file.ts ] || { echo "setup: no settings lookup in this checkout"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13970.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
cat > "$w/ask.ts" <<'TS'
const { basename } = await import('node:path');
const { envFilePath } = await import(`${process.env.SRC}/scripts/jira/src/env-file.ts`);
console.log(basename(envFilePath()) === 'no-install-env' ? 'no' : 'yes');
TS
export SRC="$src" HOME="$w" NODE_ENV=test JIRA_TEST_NO_INSTALL_ENV=1
unset HIMMEL_REPO

looked="$(cd "$w" && bun run ask.ts)" || { echo "setup: the lookup did not run"; exit 2; }
echo "an install settings file is looked up inside a test: $looked"
[ "$looked" = no ] || fail "a test still reaches the install settings file"
echo "EVIDENCE-CLAIM holds"

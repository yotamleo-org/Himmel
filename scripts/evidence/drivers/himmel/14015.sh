#!/usr/bin/env bash
# evidence: the command runner cleans a large output like a small one, within a bounded time (https://bun.sh)
# verify: fix
# mutate: scripts/himmel-run/src/redact.ts::out = out.replace(re, '[REDACTED]');
# tools: bun
# not-shown: the written log files through the runner itself, which the package tests cover, and a run of a real command (https://vitest.dev)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-14015.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
cat > "$w/probe.ts" <<'TS'
const { redact, DEFAULT_REDACT_PATTERNS } = await import(process.argv[2]);
const text = "token=madeupvalue123 " + "a".repeat(2_000_000) + " password=crossingvalue456 " + "eyJ0eXAiOiJhIn0".repeat(1_400_000);
// A thrown error prints these source lines, so a failure only names its reason.
const fail = (why: string) => { console.log(why); process.exit(1); };
const start = Date.now();
const out = redact(text, DEFAULT_REDACT_PATTERNS);
const ms = Date.now() - start;
console.log("in " + text.length + " characters, out " + out.length + ", " + ms + " ms");
if (out.includes("madeupvalue123")) fail("the first value stayed");
if (out.includes("crossingvalue456")) fail("the second value stayed");
if (!out.includes("password=[REDACTED]")) fail("the output was not cleaned value by value");
if (!out.endsWith("eyJ0eXAiOiJhIn0")) fail("the end of the output is missing");
if (ms >= 20000) fail("too slow");
TS
[ -s "$w/probe.ts" ] || fail "the probe file was not written"
timeout -s KILL 120 bun "$w/probe.ts" "$src/scripts/himmel-run/src/redact.ts" || fail "the large output was not cleaned in time"
echo "EVIDENCE-CLAIM holds"
exit 0

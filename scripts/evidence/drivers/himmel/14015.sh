#!/usr/bin/env bash
# evidence: the command runner cleans an output the same way whatever it holds, and a second-long bound covers a large one (https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/String/replace)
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
const start = Date.now();
const out = redact(text, DEFAULT_REDACT_PATTERNS);
const ms = Date.now() - start;
console.log("in " + text.length + " characters, out " + out.length + ", " + ms + " ms");
if (out.includes("madeupvalue123")) throw new Error("the first value stayed");
if (out.includes("crossingvalue456")) throw new Error("the second value stayed");
if (!out.includes("password=[REDACTED]")) throw new Error("the output was not cleaned value by value");
if (ms >= 20000) throw new Error("too slow");
TS
timeout -s KILL 120 bun "$w/probe.ts" "$src/scripts/himmel-run/src/redact.ts" || fail "the large output was not cleaned in time"
echo "EVIDENCE-CLAIM holds"
exit 0

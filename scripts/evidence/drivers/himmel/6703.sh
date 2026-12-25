#!/usr/bin/env bash
# evidence: h1Of in site/src/loaders/docs-loader.mjs matches whole backtick delimiter runs so a code span holding a double backtick does not close early.
# verify: fix
# mutate: site/src/loaders/docs-loader.mjs::(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)
# not-shown: full Astro site build (https://astro.build), covered by scripts/docs-site/test-site-build.sh
# shellcheck disable=SC2016  # backticks are literal Markdown inside the JS test string
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f site/src/loaders/docs-loader.mjs ] || fail "docs-loader.mjs missing"

out="$(node --input-type=module -e '
import { pathToFileURL } from "node:url";
const { h1Of } = await import(pathToFileURL(process.argv[1]).href);
const a = h1Of("# The `a``b*c*` span");
const b = h1Of("# The ```a``b*c*``` span");
const c = h1Of("# The ``a`b`` span");
console.log(JSON.stringify({ a, b, c }));
if (a !== "The a``b*c* span" || b !== "The a``b*c* span" || c !== "The a`b span") process.exit(1);
' "$PWD/site/src/loaders/docs-loader.mjs" 2>&1)" || fail "$out"

echo "$out"
echo "EVIDENCE-CLAIM holds"

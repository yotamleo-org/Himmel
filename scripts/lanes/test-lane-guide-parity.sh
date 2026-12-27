#!/usr/bin/env bash
# Promise: a lane guide whose model, default, quota pool, status or row differs from the lane registry fails and names the lane, and an unreadable guide never passes.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECK="$ROOT/scripts/lanes/lane-guide-parity.mjs"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
WORK="$(himmel_tmp_mkdir lane-parity)" || exit 1
trap 'rm -rf "$WORK"' EXIT
FAILED=0
GUIDE=docs/internals/lane-calibration.md

seed() {
    rm -rf "$WORK/t"
    mkdir -p "$WORK/t/scripts/lanes" "$WORK/t/scripts/cr" "$WORK/t/docs/internals" || exit 1
    local f
    for f in scripts/lanes/lanes.json scripts/cr/critics.json scripts/claude-openrouter "$GUIDE"; do
        cp "$ROOT/$f" "$WORK/t/$f" || exit 1
    done
}

sub_first() {
    # shellcheck disable=SC2016
    node -e '
const fs = require("fs");
const [file, pattern, value] = process.argv.slice(1);
const text = fs.readFileSync(file, "utf8");
const re = new RegExp(pattern, "m");
if (!re.test(text)) process.exit(1);
fs.writeFileSync(file, text.replace(re, (...m) => value.replace("$1", () => m[1])));
' "$WORK/t/$1" "$2" "$3" || { echo "FAIL: seed pattern not found in $1: $2"; FAILED=1; }
}

cell() {
    local before="^(\\| \`$1\` \\|" i=2
    while [ "$i" -lt "$2" ]; do before+="[^|]*\\|"; i=$((i + 1)); done
    sub_first "$GUIDE" "$before)[^|]*" "\$1 $3 "
}

expect() {
    local name="$1" want_rc="$2" want="$3" out rc
    out="$(node "$CHECK" --root "$WORK/t" 2>&1)"
    rc=$?
    if [ "$rc" -eq "$want_rc" ] && [[ "$out" == *"$want"* ]]; then
        echo "ok: $name"
    else
        echo "FAIL: $name (rc=$rc, want $want_rc with '$want')"
        printf '%s\n' "$out"
        FAILED=1
    fi
}

seed
expect "the tree agrees" 0 "lane-guide-parity: OK"

seed
cell haiku 2 seeded
expect "models" 1 "haiku models:"

seed
cell codex 3 seeded
expect "default model" 1 "codex default model:"

seed
cell antigravity-t3 4 seeded
expect "quota pool" 1 "antigravity-t3 quota pool:"

seed
cell openrouter-claude 5 seeded
expect "status" 1 "openrouter-claude status:"

seed
sub_first "$GUIDE" "^(\\| \`codex\` \\(paid)" "\$1, pins gpt-0.1-seeded,"
expect "unquoted model id in the lane table" 1 "codex models: the guide's lane table names gpt-0.1-seeded"

seed
sub_first "$GUIDE" "^(\\| \`codex\` \\(paid)" "\$1, pins openai/gpt-6.2-sol,"
expect "provider-prefixed id the lane does not list" 1 "codex models: the guide's lane table names openai/gpt-6.2-sol"

seed
sub_first "$GUIDE" "^(\\| \`codex\` \\(paid)" "\$1, pins OpenAI/gpt-6.2-sol,"
expect "provider prefix the list does not use" 1 "codex models: the guide's lane table names OpenAI/gpt-6.2-sol"

seed
sub_first scripts/claude-openrouter '^(OPENROUTER_MODEL="\$\{OPENROUTER_MODEL:-)[^}]+' "\$1anthropic/seeded"
expect "launcher default moved" 1 "scripts/claude-openrouter says anthropic/seeded"

seed
sub_first scripts/cr/critics.json '("slug": "codex",\s+"model": ")[^"]+' "\$1gpt-0.1-seeded"
expect "critic pin moved" 1 "hermes-critics default model:"

seed
sub_first "$GUIDE" "^\\| \`ollama-cloud\` \\| \`?—.*\\n" ""
expect "lane missing from the guide" 1 "ollama-cloud: no row"

seed
sub_first "$GUIDE" "^(\\| \`ollama-cloud\` \\| —.*\\n)" "\$1| \`ollama-cloud\` | - | - | - | live |
"
expect "duplicate row" 1 "more than one row"

seed
sub_first "$GUIDE" '^\| Lane \| Models \| Default model \|' "| Lane | Default model | Models |"
expect "swapped headings" 1 "table header is not"

seed
sub_first "$GUIDE" '^(\| Lane \| Models \|.*\n)\| --- ' "\$1"
expect "separator one cell short" 1 "separator row"

seed
sub_first "$GUIDE" '^(\| Lane \| Models \|.*\n\|.*\|)$' "\$1 extra"
expect "text after the separator row" 1 "separator row"

seed
sub_first "$GUIDE" '(<!-- lane-facts:end -->)' "\$1
<!-- lane-facts:end -->"
expect "closing marker twice" 1 "exactly one"

seed
sub_first "$GUIDE" "^\\| Lane \\(\`lanes\\.json\` id\\) \\|" "| Lane id |"
expect "prose table heading renamed" 1 "no lane table headed"

seed
sub_first "$GUIDE" '<!-- lane-facts:start -->' ""
expect "block missing" 1 "the guide has no"

seed
rm "$WORK/t/$GUIDE"
expect "unreadable guide" 2 "cannot read"

[ "$FAILED" -eq 0 ] || exit 1
echo "PASS: test-lane-guide-parity"

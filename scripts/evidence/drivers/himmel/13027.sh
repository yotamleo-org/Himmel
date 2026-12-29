#!/usr/bin/env bash
# evidence: The telegram plugin's start command runs under Bun's shell (https://bun.com/docs/runtime/shell), launches the server script and leaves stdout to the server alone.
# verify: fix
# mutate: marketplace/plugins/telegram-himmel/package.json::"start": "bun install --frozen-lockfile --no-summary 1>&2 && bun server.ts"
# tools: bun
# not-shown: The real Telegram server and its dependencies (a stub server.ts stands in with none to install), live Telegram, and Bun 1.4.5 itself when the station's bun is newer (https://bun.com/docs/runtime/shell).
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Telegram start fixture setup failed' >&2; exit 2; }

manifest=marketplace/plugins/telegram-himmel/package.json
[[ -f $manifest ]] || setup_error
command -v bun >/dev/null 2>&1 || setup_error

work=$(mktemp -d "${TMPDIR:?}/tgstart.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT

bun -e 'const [src, out] = process.argv.slice(1)
const { start } = (await Bun.file(src).json()).scripts ?? {}
await Bun.write(out, JSON.stringify({ name: "start-probe", scripts: start ? { start } : {} }))' \
    "$manifest" "$work/package.json" || setup_error
printf '%s\n' 'process.stdout.write("SERVER-OUTPUT\n")' > "$work/server.ts" || setup_error

rc=0
bun run --cwd "$work" --shell=bun --silent start >"$work/out" 2>"$work/err" || rc=$?
echo "bun run start: exit $rc"
echo "stdout: $(<"$work/out")"
[[ $rc == 0 ]] || { sed -n '1,3p' "$work/err"; fail "the start command did not run"; }
[[ $(<"$work/out") == SERVER-OUTPUT ]] || fail "stdout carries more than the server's output"
echo 'EVIDENCE-CLAIM holds'

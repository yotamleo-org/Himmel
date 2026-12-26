#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/board.ts::else if (r?.op !== "correct") damaged++;
# tools: bun, jq
# evidence: the Status page's ledger reader, run under Bun (https://bun.com), and the ask drift check both count a line without a text id or ref as damaged
# not-shown: the owe.sh part, which stays on the ticket, and the look of the page in a real browser (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/board.ts ] || fail "no ledger reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13270.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir "$w/add" "$w/close" || fail "no scratch directory"
printf '%s\n' '{"op":"add","kind":"step","actor":"operator","text":"t"}' >"$w/add/owed.jsonl"
printf '%s\n' '{"op":"close","key":"PROJ-1"}' >"$w/close/owed.jsonl"

cat >"$w/check.mjs" <<'EOF'
const [repo, dir] = process.argv.slice(2);
const { readLedger } = await import(`${repo}/scripts/config-ui/board.ts`);
for (const n of ["add", "close"]) console.log(`${n}: damaged ${readLedger(`${dir}/${n}`).damaged}`);
process.exit(0);
EOF
seen="$(bun "$w/check.mjs" "$repo" "$w")" || fail "the ledger reader did not load"
echo "$seen"
[ "$seen" = "add: damaged 1
close: damaged 1" ] || fail "a line without its id or ref is dropped without a word"

printf '%s\n' '# chief' >"$w/doc.md"
out="$(bash scripts/handover/chief-kit/waiting-ask-drift.sh --doc "$w/doc.md" --bucket "$w/add" 2>"$w/err")"
rc=$?
echo "ask drift over a row without an id: exit $rc"
{ [ "$rc" -eq 2 ] && [ -z "$out" ]; } || fail "a ledger line without a text id is read as sound"
echo "EVIDENCE-CLAIM holds"

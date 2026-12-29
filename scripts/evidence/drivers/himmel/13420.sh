#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/status-reader.ts::const MORE =
# tools: bun
# evidence: the Status page's path rule, run under Bun (https://bun.com), shows a path with a space in a folder or disk name as (file) whole and leaves an address as it is
# not-shown: the rarer forms the test file names as still shown in part, and the look in a real browser (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-reader.ts ] || fail "no status reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13420.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/check.mjs" <<'EOF'
const { noPaths } = await import(`${process.argv[2]}/scripts/config-ui/status-reader.ts`);
console.log(noPaths("Read /opt/My Docs/a.pdf now"));
console.log(noPaths("/Volumes/Backup (2)/Finance/payroll.pdf"));
console.log(noPaths("Open /api/status and read it"));
process.exit(0);
EOF
seen="$(bun "$w/check.mjs" "$repo")" || fail "the reader did not load"
echo "$seen"
[ "$seen" = "Read (file) now
(file)
Open /api/status and read it" ] || fail "part of a path is shown, or an address is hidden"
echo "EVIDENCE-CLAIM holds"

#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/status-reader.ts::out += s.slice(pos, pathStart) + "(file)"
# tools: bun
# evidence: the Status page's path rule, run under Bun (https://bun.com), hides double-, single-, and backtick-quoted paths with spaces whole (keeping apostrophes inside single quotes), masks /srv paths, and falls back to the unquoted rule when unclosed
# not-shown: the whole page server, which test-status-page-flow.sh reads, and a live browser page (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-reader.ts ] || fail "no status reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-quoted.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/check.mjs" <<'EOF'
const { noPaths } = await import(`${process.argv[2]}/scripts/config-ui/status-reader.ts`);
console.log(noPaths('Read "/opt/My Docs/Salary Letter" first'));
console.log(noPaths('Read "/opt/Project \\"Atlas\\"/budget.pdf" first'));
console.log(noPaths('Read \\"/opt/My Docs/Salary Letter.pdf\\"'));
console.log(noPaths('Read \\"/opt/Project \\\\\\"Atlas\\\\\\"/budget.pdf\\"'));
console.log(noPaths("Read '/Volumes/Anna's SSD/a b' now"));
console.log(noPaths("Read \\'/Volumes/Anna\\'s SSD/Finance/payroll.pdf\\'"));
console.log(noPaths("Read `/opt/My Docs/Salary Letter` first"));
console.log(noPaths("Read \\`/opt/My Docs/Salary Letter.pdf\\`"));
console.log(noPaths("Read /srv/app/config.yaml now"));
console.log(noPaths('Read "/opt/My Docs/Salary Letter'));
console.log(noPaths("Open '/opt/me/notes' and CPU/RAM"));
process.exit(0);
EOF
seen="$(bun "$w/check.mjs" "$repo")" || fail "the reader did not load"
echo "$seen"
cat >"$w/want" <<'EOF'
Read "(file)" first
Read "(file)" first
Read \"(file)\"
Read \"(file)\"
Read '(file)' now
Read \'(file)\'
Read `(file)` first
Read \`(file)\`
Read (file) now
Read "(file) Letter
Open '(file)' and CPU/RAM
EOF
[ "$seen" = "$(cat "$w/want")" ] || fail "quoted path or /srv output did not match"
echo "EVIDENCE-CLAIM holds"

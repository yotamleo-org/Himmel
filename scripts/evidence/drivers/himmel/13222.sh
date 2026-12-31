#!/usr/bin/env bash
# evidence: With a dotenv file the lane resolver is not allowed to read, the lane list still prints with exit 0 and the one stderr line names the skipped file; with a config file it cannot read, it still fails.
# verify: fix
# mutate: scripts/lanes/resolve.mjs::if (!optional || !
# not-shown: a real permission error from the suite sandbox's /dev/null cover; the read error is injected because root reads a mode-000 file (https://man7.org/linux/man-pages/man7/capabilities.7.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lanes/resolve.mjs ] || fail "the resolver is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/dotenv-13222.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/home"

cat > "$tmp/fault.mjs" <<'EOF'
import fs from 'node:fs';
import { basename, dirname } from 'node:path';
import { syncBuiltinESMExports } from 'node:module';
const { appendFileSync, existsSync, readFileSync } = fs;
const { FAULT, REFUSED } = process.env;
const isDotenv = (path) => dirname(path) === process.cwd();
const hit = (path) => typeof path === 'string' && (FAULT === 'dotenv' ? isDotenv(path) : basename(path) === FAULT);
fs.existsSync = (path) => hit(path) || existsSync(path);
fs.readFileSync = (path, ...args) => {
  if (hit(path)) {
    appendFileSync(REFUSED, `lanes: skipping unreadable ${path} (EACCES)\n`);
    throw Object.assign(new Error('EACCES: injected'), { code: 'EACCES' });
  }
  return readFileSync(path, ...args);
};
syncBuiltinESMExports();
EOF

lanes() {
  : > "$tmp/refused"
  HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 USERPROFILE="$tmp/home" HIMMELCTL_CACHE_DIR="$tmp/cache" FAULT="$1" REFUSED="$tmp/refused" \
    node --import "file://$tmp/fault.mjs" scripts/lanes/resolve.mjs --json > "$tmp/out" 2> "$tmp/err"
}

lanes dotenv
rc=$?
echo "unreadable dotenv file: exit $rc, files refused: $(grep -c . "$tmp/refused")"
[ "$rc" -eq 0 ] || fail "an unreadable dotenv file stops the lane list"
jq -e 'length > 0 and all(.[]; .id)' "$tmp/out" >/dev/null || fail "no lane was listed"
[ -s "$tmp/refused" ] || fail "no read was refused"
cmp -s "$tmp/refused" "$tmp/err" || fail "stderr does not name exactly the refused file"
echo "   lanes listed, stderr names exactly the refused file"

lanes himmel.conf
rc=$?
echo "unreadable himmel.conf: exit $rc"
[ "$rc" -ne 0 ] || fail "an unreadable himmel.conf is skipped"
grep -q 'EACCES: injected' "$tmp/err" || fail "the failure is not the injected read error"
echo "EVIDENCE-CLAIM holds"

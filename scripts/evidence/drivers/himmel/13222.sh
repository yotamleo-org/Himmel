#!/usr/bin/env bash
# evidence: With a .env the lane resolver is not allowed to read, the lane list still prints with exit 0 and one stderr line names the skipped file; with a himmel.conf it cannot read, it still fails.
# verify: fix
# mutate: scripts/lanes/resolve.mjs::if (!optional || !
# not-shown: a real permission error from the suite sandbox's /dev/null cover; the read error is injected because root reads a mode-000 file (https://man7.org/linux/man-pages/man7/capabilities.7.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13222.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir -p "$w/repo/scripts/himmelctl" "$w/home/.himmel" || fail "no fixture tree"
cp -R "$src/scripts/lanes" "$src/scripts/lib" "$w/repo/scripts/" || fail "cannot copy the resolver"
cp -R "$src/scripts/himmelctl/lib" "$w/repo/scripts/himmelctl/" || fail "cannot copy the config keys"
rm -f "$w/repo/scripts/lanes/lanes.local.json"
git -C "$w/repo" init -q || fail "no fixture repo"
printf 'FIXTURE_NAME=fixture-value\n' > "$w/repo/.env"
printf 'FIXTURE_NAME=x\n' > "$w/home/.himmel/himmel.conf"
cat > "$w/fault.cjs" <<'EOF'
const fs = require('node:fs');
const real = fs.readFileSync;
fs.readFileSync = (path, ...args) => {
  if (path === process.env.FAULT_PATH) throw Object.assign(new Error('EACCES: injected, open ' + path), { code: 'EACCES' });
  return real(path, ...args);
};
require('node:module').syncBuiltinESMExports();
EOF
run() {
  env HOME="$w/home" HIMMELCTL_CACHE_DIR="$w/home/cache" FAULT_PATH="$1" \
    node --require "$w/fault.cjs" "$w/repo/scripts/lanes/resolve.mjs" --json > "$w/out" 2> "$w/err"
}

echo "1. the lane list with an unreadable .env"
run "$w/repo/.env"
rc=$?
echo "   exit $rc"
grep -E 'skipping|EACCES' "$w/err" | sed "s#$w#SCRATCH#g" | head -n 2
[ "$rc" = 0 ] || fail "the resolver exits $rc on an unreadable .env"
node -e 'const l = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); if (!l.length) process.exit(1)' "$w/out" || fail "stdout is not a lane list"
[ "$(cat "$w/err")" = "lanes: skipping unreadable $w/repo/.env (EACCES)" ] || fail "stderr is not the one line naming the skipped file"

echo "2. the same with an unreadable himmel.conf"
run "$w/home/.himmel/himmel.conf"
rc=$?
echo "   exit $rc"
[ "$rc" != 0 ] || fail "an unreadable himmel.conf was ignored"
grep -Fq "injected, open $w/home/.himmel/himmel.conf" "$w/err" || fail "the failure is not the himmel.conf read"
echo "EVIDENCE-CLAIM holds"

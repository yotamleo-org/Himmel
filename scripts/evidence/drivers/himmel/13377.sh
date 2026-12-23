#!/usr/bin/env bash
# evidence: a settings write in a scratch home backs up no .env that lies outside it, and a .env the caller names is still backed up.
# verify: fix
# mutate: scripts/lib/config-audit.sh:244
# not-shown: the account's own home, which this driver never writes; that row is in scripts/lib/test-config-audit.sh (https://github.com/yotamleo-org/Himmel/blob/main/scripts/lib/test-config-audit.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
command -v node >/dev/null 2>&1 || fail "no node"
: "${TMPDIR:?}"
. "$src/scripts/lib/prim.sh" || fail "no prim.sh at this ref"
t="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$t"' EXIT
unset HIMMEL_REPO HIMMEL_CONFIG_AUDIT_DIR HIMMEL_CONFIG_AUDIT_ENV_FILE GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
repo="$t/checkout"
mkdir -p "$repo/scripts/lib" "$t/home/.himmel" || fail "no scratch folder"
for f in config-audit.sh load-dotenv.sh dir-lock.mjs; do cp "$src/scripts/lib/$f" "$repo/scripts/lib/" || fail "no $f"; done
[ ! -f "$src/scripts/lib/env-copy-scope.cjs" ] || cp "$src/scripts/lib/env-copy-scope.cjs" "$repo/scripts/lib/"
git init -q "$repo" || fail "no scratch repository"
printf 'FAKE_KEY=made-up\n' > "$repo/.env"
printf '{"version":1}\n' > "$t/home/.himmel/config.json"
export HOME="$t/home" HIMMEL_CONFIG_DIR="$t/home/.himmel" HIMMELCTL_CACHE_DIR="$t/none"
cd "$repo" || fail "no scratch repository"

got="$(bash -c '. scripts/lib/config-audit.sh; _ca_env_file')"
[ "$got" -ef "$repo/.env" ] || fail "the .env that would be copied is not the made-up one; nothing was written"

backup() { bash scripts/lib/config-audit.sh pre "$HIMMEL_CONFIG_DIR/config.json" --script evidence 2>/dev/null; }
held() { [ -f "$HIMMEL_CONFIG_DIR/state/config-audit/backups/$1/.env" ]; }

id="$(backup)"
[ -f "$HIMMEL_CONFIG_DIR/state/config-audit/backups/$id/manifest.json" ] || fail "no backup was made"
if held "$id"; then fail "a scratch home's backup holds the .env"; fi
echo "scratch home, .env of a checkout outside it: not in the backup"
export HIMMEL_CONFIG_AUDIT_ENV_FILE="$repo/.env"
id="$(backup)"
held "$id" || fail "a named .env is missing from the backup"
echo "scratch home, .env named by the caller: in the backup"
echo "EVIDENCE-CLAIM holds"

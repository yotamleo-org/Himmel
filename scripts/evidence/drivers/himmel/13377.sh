#!/usr/bin/env bash
# evidence: a settings write in a scratch home backs up no private settings file that lies outside it, and one the caller names is still backed up.
# verify: fix
# mutate: scripts/lib/env-copy-scope.cjs::return !home || !under(real(envFile), real(home));
# not-shown: the account's own home, which this driver never writes; its row is in the suite (https://github.com/yotamleo-org/Himmel/tree/main/scripts/lib)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
command -v node >/dev/null 2>&1 || fail "no node"
: "${TMPDIR:?}"
lib="$src/scripts/lib"
. "$lib/prim.sh" || fail "no prim.sh at this ref"
t="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$t"' EXIT
unset HIMMEL_REPO HIMMEL_CONFIG_AUDIT_DIR HIMMEL_CONFIG_AUDIT_ENV_FILE GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
repo="$t/checkout"
to="$repo/scripts/lib"
cfg="$t/fh/station"
mkdir -p "$to" "$cfg" || fail "no scratch folder"
for f in config-audit.sh load-dotenv.sh dir-lock.mjs; do cp "$lib/$f" "$to/" || fail "no $f"; done
f=env-copy-scope.cjs
[ ! -f "$lib/$f" ] || cp "$lib/$f" "$to/" || fail "no $f"
git init -q "$repo" || fail "no scratch repository"
printf '{"version":1}\n' > "$cfg/config.json"
export HOME="$t/fh" HIMMEL_CONFIG_DIR="$cfg" HIMMELCTL_CACHE_DIR="$t/none"
cd "$repo" || fail "no scratch repository"

picked="$(bash -c '. scripts/lib/config-audit.sh; _ca_env_file')"
[ "$(dirname "$picked")" -ef "$repo" ] || fail "the file to be copied is not in the scratch checkout; nothing was written"
[ ! -e "$picked" ] || fail "the file to be copied exists already; nothing was written"
made="MARK=made-up"
printf '%s\n' "$made" > "$picked"

backup() { bash scripts/lib/config-audit.sh pre "$cfg/config.json" --script evidence 2>/dev/null; }
store="$cfg/state/config-audit/backups"
held() { grep -rqF "$made" "$store/$1"; }

id="$(backup)"
[ -f "$store/$id/manifest.json" ] || fail "no backup was made"
if held "$id"; then fail "a scratch home's backup holds the private file"; fi
echo "scratch home, private file of a checkout outside it: not in the backup"
export HIMMEL_CONFIG_AUDIT_ENV_FILE="$picked"
id="$(backup)"
held "$id" || fail "a named file is missing from the backup"
echo "scratch home, file named by the caller: in the backup"
echo "EVIDENCE-CLAIM holds"

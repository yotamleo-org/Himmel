#!/usr/bin/env bash
# evidence: an install whose adopt step fails leaves no install record, and a successful one writes it (https://nodejs.org/api/fs.html)
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (rc === 0 && !args.dryRun) writeCache(answers);
# not-shown: the real adopt.sh and a real machine; adopt is a stand-in in a made-up home (https://nodejs.org/api/fs.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-2456.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/proj" "$w/fx/scripts" || fail "fixture folders"
cat > "$w/profile.json" <<'JSON'
{ "role": "adopter", "tier": "standard", "scope": "user",
  "vault": { "mode": "none", "path": "" }, "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean", "lanes": [], "lanesMeaningful": true, "alwaysOn": false }
JSON

install() {
    printf '#!/usr/bin/env bash\nexit %s\n' "$1" > "$w/fx/scripts/adopt.sh"
    (cd "$w/proj" && env -i PATH="$PATH" HOME="$w/home" USERPROFILE="$w/home" TMPDIR="$w" \
        HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0 HIMMELCTL_BASH=bash HIMMELCTL_REPO_ROOT="$w/fx" \
        HIMMELCTL_CACHE_DIR="$w/cache-$1" HIMMELCTL_BIN_DIR="$w/bin" \
        HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no-dotenv" \
        CLAUDE_GLM_CONFIG_DIR="$w/glm" HIMMEL_PROVENANCE_DIR="$w/prov" \
        bash -c '
export HIMMEL_SECRETS_KEYRING=off
exec "$@"
' _ node "$repo/scripts/himmelctl/bin.js" install --from-profile "$w/profile.json" </dev/null >"$w/out-$1" 2>&1)
}

install 1
bad=$?
echo "failing install: exit $bad, record: $([ -e "$w/cache-1/install-profile.json" ] && echo written || echo none)"
[ "$bad" -ne 0 ] || fail "the failing install exited 0"
[ ! -e "$w/cache-1/install-profile.json" ] || fail "a failed install was written down as installed"
install 0
good=$?
if grep -qF 'HIMMEL_POLICY_FOLLOWS_HOME refused' "$w/out-1" "$w/out-0"; then fail "the fixture home was refused"; fi
echo "successful install: exit $good, record: $([ -e "$w/cache-0/install-profile.json" ] && echo written || echo none)"
[ "$good" -eq 0 ] || fail "the successful install exited $good: $(tail -n 5 "$w/out-0")"
[ -e "$w/cache-0/install-profile.json" ] || fail "a successful install was not written down"
echo "EVIDENCE-CLAIM holds"

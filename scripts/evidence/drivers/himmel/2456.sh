#!/usr/bin/env bash
# evidence: an install whose adopt step fails leaves no install record, and a successful one writes it (https://nodejs.org/api/fs.html)
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (rc === 0 && !args.dryRun && !args.declined) writeCache(answers);
# not-shown: the real adopt.sh and a real machine; adopt is a stand-in in a made-up home (https://nodejs.org/api/fs.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
unavailable() { echo "Cannot verify install: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || unavailable "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-2456.XXXXXX")" || unavailable "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/proj" "$w/fx/scripts" || unavailable "fixture folders"
cat > "$w/profile.json" <<'JSON' || unavailable "fixture profile"
{ "role": "adopter", "tier": "standard", "scope": "user",
  "vault": { "mode": "none", "path": "" }, "handover": { "mode": "inline", "path": "" },
  "pluginSet": "lean", "lanes": [], "lanesMeaningful": true, "alwaysOn": false }
JSON

install() {
    printf '#!/usr/bin/env bash\necho "adopt started"\nexit %s\n' "$1" > "$w/fx/scripts/adopt.sh" || unavailable "adopt fixture"
    (cd "$w/proj" && env -i PATH="$PATH" HOME="$w/home" USERPROFILE="$w/home" TMPDIR="$w" \
        HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0 HIMMELCTL_BASH=bash HIMMELCTL_REPO_ROOT="$w/fx" \
        HIMMELCTL_CACHE_DIR="$w/cache-$1" HIMMELCTL_BIN_DIR="$w/bin" \
        HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no-dotenv" \
        CLAUDE_GLM_CONFIG_DIR="$w/glm" HIMMEL_PROVENANCE_DIR="$w/prov" \
        HIMMEL_USER_SCOPE_INSTALL=1 \
        bash -c '
export HIMMEL_SECRETS_KEYRING=off
exec "$@"
' _ node "$repo/scripts/himmelctl/bin.js" install --from-profile "$w/profile.json" </dev/null >"$w/out-$1" 2>&1)
}

check_output() {
    [ -s "$1" ] || unavailable "missing or empty install output"
    grep -Fxq 'adopt started' "$1" || unavailable "adopt did not start"
    if grep -F 'HIMMEL_POLICY_FOLLOWS_HOME refused' "$1" >/dev/null; then
        unavailable "the fixture home was refused"
    else
        [ "$?" -eq 1 ] || unavailable "could not read install output"
    fi
}

install 1
bad=$?
check_output "$w/out-1"
echo "failing install: exit $bad, record: $([ -e "$w/cache-1/install-profile.json" ] && echo written || echo none)"
[ "$bad" -eq 1 ] || unavailable "unexpected exit from the failing install"
[ ! -e "$w/cache-1/install-profile.json" ] || fail "a failed install was written down as installed"
install 0
good=$?
check_output "$w/out-0"
echo "successful install: exit $good, record: $([ -e "$w/cache-0/install-profile.json" ] && echo written || echo none)"
[ "$good" -eq 0 ] || unavailable "the second install did not succeed"
[ -e "$w/cache-0/install-profile.json" ] || fail "a successful install was not written down"
echo "EVIDENCE-CLAIM holds"

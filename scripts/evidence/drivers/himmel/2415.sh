#!/usr/bin/env bash
# evidence: an install without our vault is asked for the private folder and plans its phi-roots entry (https://docs.python.org/3/library/pty.html)
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (disarmCadence || phi.phiVaultPath) luna =
# not-shown: a wet run writing phi-roots; the run here is a dry run in a made-up home (https://docs.python.org/3/library/pty.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-2415.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/proj" "$w/fx/scripts" "$w/private" || fail "fixture folders"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/fx/scripts/adopt.sh"
printf '%s\n' '[["vault \\[none[|]default-template[|]existing", "none"],["do you keep a personal/medical vault", "yes"],["personal/medical vault path", "'"$w/private"'"],["salus marker", "no"]]' > "$w/rules.json"

(cd "$w/proj" && env -i PATH="$PATH" HOME="$w/home" USERPROFILE="$w/home" TMPDIR="$w" \
    HIMMELCTL_INTERACTIVE=1 HIMMELCTL_BASH=bash HIMMELCTL_REPO_ROOT="$w/fx" HIMMELCTL_CACHE_DIR="$w/cache" \
    HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no-dotenv" \
    CLAUDE_GLM_CONFIG_DIR="$w/glm" HIMMEL_PROVENANCE_DIR="$w/prov" \
    bash -c '
export HIMMEL_SECRETS_KEYRING=off
exec "$@"
' _ python3 "$repo/scripts/himmelctl/test/pty-drive.py" "$w/transcript" "$w/rules.json" -- \
    node "$repo/scripts/himmelctl/bin.js" install --dry-run >/dev/null 2>&1)
rc=$?
if grep -qF 'HIMMEL_POLICY_FOLLOWS_HOME refused' "$w/transcript"; then fail "the fixture home was refused"; fi
echo "dry run without our vault: exit $rc"
grep -F 'personal/medical vault' "$w/transcript" | sed "s|$w|<scratch>|g" | head -n 2
grep -F 'DRY: phi-roots' "$w/transcript" | sed "s|$w|<scratch>|g"
[ "$rc" -eq 0 ] || fail "the dry run exited $rc"
grep -qF "DRY: phi-roots -> append $w/private" "$w/transcript" || fail "the private folder was not asked for or not planned"
echo "EVIDENCE-CLAIM holds"

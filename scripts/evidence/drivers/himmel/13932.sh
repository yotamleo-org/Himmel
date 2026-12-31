#!/usr/bin/env bash
# evidence: with a Claude Code that is too old, or gives no version, himmelctl install changes no file in either scope and ends by naming the same install command.
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (!args.dryRun && which('bash') && !claudeVersionOk()) return 1;
# not-shown: the wizard's questions, macOS, the finished install with a new enough version, and a real Claude Code (https://code.claude.com/docs/en/setup)
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE "WORKSPACE_TRUST_CONFIG"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/himmelctl/bin.js" ] || fail "no himmelctl"
command -v node >/dev/null 2>&1 || fail "node is not on PATH"
w="$(mktemp -d "${TMPDIR:?}/ev-ctl-floor.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
mkdir -p "$w/bin" || fail "cannot build fixtures"
for t in pre-commit systemctl npm; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then [ -z "$STAND_IN_VERSION" ] || echo "$STAND_IN_VERSION (Claude Code)"; fi
exit 0
STUB
chmod +x "$w/bin/claude"
export PATH="$w/bin:$PATH"
git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || git -C "$src" init -q || fail "cannot make the checkout a repository"

state() { ( cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort -k3 ); }
why=""
run() {
    local label="$1" scope="$2" version="$3" says="$4" d="$w/$1" rc changed=yes last
    mkdir -p "$d/u/.claude" "$d/project" || fail "cannot build fixtures"
    git init -q "$d/project" || fail "cannot make the target project"
    state "$d" > "$w/$label.before" || fail "$label: the files cannot be listed"
    (cd "$d/project" && env -u HIMMEL_REPO -u HANDOVER_DIR -u HIMMELCTL_REPO_ROOT -u CLAUDE_USER_SETTINGS -u HIMMEL_CONFIG_DIR \
        HIMMEL_USER_SCOPE_INSTALL=1 HOME="$d/u" CLAUDE_CONFIG_DIR="$d/u/.claude" HIMMELCTL_CACHE_DIR="$d/u/.claude/himmel" \
        HIMMEL_PROVENANCE_DIR="$d/u/prov" HIMMEL_LUNA_CONFIG_PATH="$d/u/config.json" HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0 \
        GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$d/u/.gitconfig" STAND_IN_VERSION="$version" \
        node "$src/scripts/himmelctl/bin.js" install --scope "$scope" > "$w/$label.out" 2>&1 </dev/null)
    rc=$?
    state "$d" > "$w/$label.after" || fail "$label: the files cannot be listed"
    cmp -s "$w/$label.before" "$w/$label.after" && changed=no
    echo "$label: himmelctl install exit $rc, any file changed: $changed"
    [ "$rc" != 0 ] || why="${why:-$label: the install did not stop}"
    [ "$changed" = no ] || why="${why:-$label: files changed before the install stopped}"
    last="$(tail -n 1 "$w/$label.out")"
    if grep -q "himmelctl install changed nothing.*$says.*run the same install command again" <<<"$last" && ! grep -q 'himmelctl ensure' "$w/$label.out"; then
        echo "$label: the last line says: $(grep -o "$says" <<<"$last"), run the same install command again"
    else
        echo "$label: the last line does not name the version and the same command"
        why="${why:-$label: the last line does not name the version and the same command}"
    fi
}

for scope in user project; do
    run "$scope-too-old" "$scope" 2.1.294 'Claude Code 2\.1\.294 is too old for himmel-ops, which needs 2\.1\.295 or newer'
    run "$scope-no-version" "$scope" "" 'The version of Claude Code cannot be read, and himmel-ops needs 2\.1\.295 or newer'
done
[ -z "$why" ] || fail "$why"
echo "EVIDENCE-CLAIM holds"

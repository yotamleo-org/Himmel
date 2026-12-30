#!/usr/bin/env bash
# feature: install
# evidence: after an install that stopped at the plugin step, the next run of adopt.sh still offers the install commit.
# verify: fix
# mutate: scripts/adopt.sh::    save_install_marker .claude/settings.json scripts/ci/ci-trust-paths.txt
# not-shown: user scope, a shared file the user edited, and a real Claude Code (https://code.claude.com/docs/en/setup)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS STAND_IN_FAIL

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/adopt.sh" ] || fail "no adopt.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-again.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
mkdir -p "$w/bin" "$w/u/.claude" "$w/project" "$w/prov" || fail "cannot build fixtures"
for t in pre-commit systemctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "${1:-} ${2:-}" = "plugin install" ] && [ -n "${STAND_IN_FAIL:-}" ]; then : > "$STAND_IN_HIT"; exit 1; fi
if [ "${1:-} ${2:-}" = "plugin list" ] && [ -z "${STAND_IN_FAIL:-}" ]; then
    jq -r '.enabledPlugins | keys[]' "$STAND_IN_TEMPLATE"
fi
exit 0
STUB
chmod +x "$w/bin/claude"
export STAND_IN_HIT="$w/failed-install" PATH="$w/bin:$PATH" STAND_IN_TEMPLATE="$src/docs/setup/settings-template.json"
export HOME="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMEL_PROVENANCE_DIR="$w/prov"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
if ! git -C "$src" rev-parse --git-dir >/dev/null 2>&1; then
    mkdir "$w/source" || fail "cannot create the source directory"
    cp -R "$src/." "$w/source/" || fail "cannot copy the source"
    src="$w/source"
    git -C "$src" init -q || fail "cannot make the scratch copy a repository"
fi
git init -q "$w/project" || fail "cannot make the target project"
git -C "$w/project" symbolic-ref HEAD refs/heads/main || fail "cannot name the branch"
git -C "$w/project" -c user.name=ev -c user.email=t commit -q --allow-empty -m start || fail "cannot commit"

run() { (cd "$w/project" && bash "$src/scripts/adopt.sh" --profile core --scope project --target "$w/project" 2>&1 </dev/null); }
out="$(STAND_IN_FAIL=1 run)"
rc=$?
echo "first run: adopt.sh exit $rc"
[ "$rc" != 0 ] && [ -e "$STAND_IN_HIT" ] || fail "the first run did not stop at the plugin step: $(tail -n 3 <<<"$out")"
out="$(run)"
rc=$?
echo "second run: adopt.sh exit $rc, the text says: $(grep -Eo 'Commit it once with:|already had uncommitted edits' <<<"$out" | head -n 1)"
[ "$rc" = 0 ] || fail "the second run failed: $(tail -n 3 <<<"$out")"
grep -q 'Commit it once with:' <<<"$out" || fail "the second run offers no install commit"
echo "EVIDENCE-CLAIM holds"

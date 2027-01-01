#!/usr/bin/env bash
# evidence: adopt.sh --with-guard-plugin enables himmel-guard only in the project's settings.local.json, records that enablement in the provenance ledger, and uninstall.sh removes it again!
# not-shown: the wizard question, the --with-qmd / --with-jira opt-ins (unit suite) and a real claude plugin install (claude is a stub)
# mutate: scripts/adopt.sh::--unit /enabledPlugins/himmel-guard@himmel --scope project
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/adopt.sh" ] || fail "no adopt.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13009.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd -P "$w" && pwd)" || fail "cannot resolve the scratch directory"

export HOME="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMEL_PROVENANCE_DIR="$w/u/prov"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
mkdir -p "$CLAUDE_CONFIG_DIR" "$w/bin" "$HOME/target" || fail "cannot build fixtures"
for t in pre-commit systemctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "2.1.357 (Claude Code)"; fi
if [ "\$1 \$2" = "plugin list" ]; then
    jq -r '.enabledPlugins | keys[]' "$src/docs/setup/settings-template.json"
    echo himmel-guard@himmel
fi
exit 0
STUB
chmod +x "$w/bin/claude"
export PATH="$w/bin:$PATH"
git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || git -C "$src" init -q || fail "cannot make the checkout a repository"
git init -q "$HOME/target" || fail "cannot make the target project"
target="$(cd -P "$HOME/target" && pwd)"
local_settings="$target/.claude/settings.local.json"
unit=/enabledPlugins/himmel-guard@himmel
guard() { jq -r '.enabledPlugins["himmel-guard@himmel"] | tostring' "$1" 2>/dev/null || echo nofile; }

out="$(bash "$src/scripts/adopt.sh" --profile core --scope project --target "$target" --with-guard-plugin 2>&1)"; rc=$?
echo "1. adopt --with-guard-plugin -> rc $rc; settings.local.json: $(guard "$local_settings"); shared settings.json: $(guard "$target/.claude/settings.json")"
[ "$rc" = 0 ] || fail "adopt did not succeed: $(tail -n 1 <<<"$out")"
[ "$(guard "$local_settings")" = true ] || fail "himmel-guard not enabled in settings.local.json"
[ "$(guard "$target/.claude/settings.json")" != true ] || fail "himmel-guard written to the shared settings.json"
[ "$(guard "$w/u/.claude/settings.json")" != true ] || fail "himmel-guard written to the user settings"

n="$(jq -s --arg p "$local_settings" --arg u "$unit" \
    '[.[] | select(.path == $p and .unit == $u and .kind == "json-key" and .manifest_row == "project-settings" and .pre.state == "absent")] | length' \
    "$w/u/prov/provenance.jsonl" 2>/dev/null)"
echo "2. provenance records for $unit -> ${n:-0}"
[ "${n:-0}" -ge 1 ] || fail "the enablement was not recorded in the provenance ledger"

out="$(cd "$target" && bash "$src/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins </dev/null 2>&1)"; rc=$?
echo "3. uninstall -> rc $rc; settings.local.json: $(guard "$local_settings")"
[ "$rc" = 0 ] || fail "uninstall did not succeed: $(tail -n 1 <<<"$out")"
[ "$(guard "$local_settings")" != true ] || fail "uninstall left himmel-guard enabled"

echo "EVIDENCE-CLAIM holds"

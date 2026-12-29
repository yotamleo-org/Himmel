#!/usr/bin/env bash
# evidence: On a computer with no earlier himmel install, the wizard refuses a user-scope install and asks only the few real choices.
# verify: fix
# mutate: scripts/himmelctl/bin.js::if (args.scope === 'user' || (profileAnswers && profileAnswers.scope === 'user')) {::+2
# not-shown: a real install (both runs are --dry-run, claude is a stub), a computer that already has himmel for every project
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/himmelctl/bin.js" ] || fail "no wizard"
w="$(mktemp -d "${TMPDIR:?}/ev-12608.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/u/.claude" "$w/project" "$w/bin" || fail "cannot build fixtures"
for t in pre-commit systemctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then echo "2.1.357 (Claude Code)"; fi
exit 0
STUB
chmod +x "$w/bin/claude"

unset HIMMEL_USER_SCOPE_INSTALL
[ -z "${HIMMEL_USER_SCOPE_INSTALL:-}" ] || fail "the existing-computer switch is still set"
export HOME="$w/u" USERPROFILE="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMELCTL_CACHE_DIR="$w/u/.claude/himmel"
export HIMMEL_LUNA_CONFIG_PATH="$w/u/luna-config.json" HIMMEL_PROVENANCE_DIR="$w/prov"
export HIMMELCTL_UI_HANDOFF=0 HIMMELCTL_OPERATOR_PROC="$PWD/scripts/himmelctl/test/fixtures/operator-proc-clean"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
export PATH="$w/bin:$PATH"
git init -q "$w/project" || fail "cannot make the project"
cd "$w/project" || fail "cannot enter the project"

HIMMELCTL_INTERACTIVE=0 node "$src/scripts/himmelctl/bin.js" install --dry-run --scope user </dev/null >"$w/user.out" 2>&1
user_rc=$?
echo "1. new computer, install --scope user -> exit $user_rc"
HIMMELCTL_INTERACTIVE=1 node "$src/scripts/himmelctl/bin.js" install --dry-run </dev/null >"$w/plain.out" 2>&1
plain_rc=$?
asked="$(grep -oE '(^|> )\? ' "$w/plain.out" | wc -l | tr -d ' ')"
echo "2. new computer, plain install -> exit $plain_rc, questions asked: $asked"

[ "$user_rc" = 2 ] || fail "a user-scope install was not refused"
grep -qi 'a new install is per project' "$w/user.out" || fail "the refusal does not say why"
[ "$plain_rc" = 0 ] || fail "the plain install did not end well"
[ "$asked" -ge 1 ] && [ "$asked" -le 10 ] || fail "a new computer is not asked only the real choices"

echo "EVIDENCE-CLAIM holds"

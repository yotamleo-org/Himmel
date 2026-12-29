#!/usr/bin/env bash
# evidence: a bare adopt.sh re-run over an existing qmd himmel collection and jira CLI build names --with-qmd and --with-jira and runs neither step, and a machine with neither gets no note.
# verify: fix
# mutate: scripts/adopt.sh::then wire_qmd_core; fi::+1
# not-shown: a real claude plugin install, stubbed here (https://code.claude.com/docs/en/plugins); the --with-guard-plugin opt-in is driver 13009's and the docs wording is not exercised
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/adopt.sh" ] || fail "no adopt.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13044.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMEL_PROVENANCE_DIR="$w/prov"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
export QMD_CONFIG_DIR="$w/qmd"
mkdir -p "$CLAUDE_CONFIG_DIR" "$QMD_CONFIG_DIR" "$w/bin" "$w/target" "$w/himmel" || fail "cannot build fixtures"
for t in pre-commit systemctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "2.1.357 (Claude Code)"; fi
if [ "\$1 \$2" = "plugin list" ]; then
    jq -r '.enabledPlugins | keys[]' "$w/himmel/docs/setup/settings-template.json"
fi
exit 0
STUB
chmod +x "$w/bin/claude"
export PATH="$w/bin:$PATH"
cp -R "$src/." "$w/himmel/" || fail "cannot copy the checkout"
rm -rf "$w/himmel/.git" "$w/himmel/scripts/jira/dist"
git init -q "$w/himmel" || fail "cannot make the clone a repository"
git init -q "$w/target" || fail "cannot make the target project"
target="$(cd -P "$w/target" && pwd)"
adopt() { bash "$w/himmel/scripts/adopt.sh" --profile core --scope project --target "$target" 2>&1; }

out="$(adopt)"; rc=$?
n="$(grep -c 'add --with-' <<<"$out")"
echo "1. fresh machine, bare adopt -> rc $rc; opt-in notes: $n"
[ "$rc" = 0 ] || fail "adopt did not succeed: $(tail -n 1 <<<"$out")"
[ "$n" = 0 ] || fail "a note was printed with nothing installed"

qmd_index="${QMD_CONFIG_DIR}/index.yml"
printf '%s\n' 'collections:' '  himmel:' '    path: /x' > "$qmd_index"
mkdir -p "$w/himmel/scripts/jira/dist"
: > "$w/himmel/scripts/jira/dist/index.js"
out="$(adopt)"; rc=$?
echo "2. collection and build present, bare re-run -> rc $rc"
grep -E 'add --with-(qmd|jira)|Wiring qmd search|Building jira CLI' <<<"$out"
[ "$rc" = 0 ] || fail "re-run did not succeed: $(tail -n 1 <<<"$out")"
grep -q 'add --with-qmd' <<<"$out" || fail "the re-run does not name --with-qmd"
grep -q 'add --with-jira' <<<"$out" || fail "the re-run does not name --with-jira"
! grep -qE 'Wiring qmd search|Building jira CLI' <<<"$out" || fail "the re-run ran an opt-in step unasked"

echo "EVIDENCE-CLAIM holds"

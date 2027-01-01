#!/usr/bin/env bash
# evidence: himmel-update --skip leaves the named steps out and runs the others, and an unknown name is refused before anything runs.
# verify: feature
# mutate: scripts/himmel-update.sh::skipped() { case " $UPD_SKIP " in
# not-shown: a real Claude installation or environment migration
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_fail() { echo "Cannot record: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup_fail "no checkout"
src="$PWD"
[ -f "$src/scripts/himmel-update.sh" ] || setup_fail "no updater"
w="$(mktemp -d "${TMPDIR:?}/ev-13865.XXXXXX")" || setup_fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/u"
export GIT_CONFIG_NOSYSTEM="1"
export GIT_CONFIG_GLOBAL="/dev/null"
export GIT_ALLOW_PROTOCOL="file"
export GIT_AUTHOR_NAME="ev" GIT_COMMITTER_NAME="ev"
export GIT_AUTHOR_EMAIL="ev@localhost"
export GIT_COMMITTER_EMAIL="ev@localhost"
mkdir -p "$HOME/.claude" "$w/bin" || setup_fail "cannot build fixtures"

for t in bash sh env git sed awk grep cat cp mv rm mkdir rmdir ln ls head tail sort uniq cut tr wc date mktemp dirname basename readlink find stat chmod touch tee paste sleep id uname timeout; do
    p="$(command -v "$t")" || setup_fail "missing tool $t"
    ln -s "$p" "$w/bin/$t" || setup_fail "cannot link $t"
done
calls="$w/calls"
cat > "$w/bin/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then echo '9.9.9 (Claude Code)'; exit 0; fi
echo "claude \$*" >> "$calls"
STUB
chmod +x "$w/bin/claude" || setup_fail "cannot make the claude stand-in"

export TMP="$w"
export SCRIPT="$src/scripts/himmel-update.sh"
# shellcheck disable=SC1091
. "$src/scripts/lib/himmel-update-fixtures.sh" || setup_fail "cannot load the checkout fixture"
make_repo_channel || setup_fail "cannot make the checkout fixture"
clone="$CHECKOUT_DIR"
channel_commit newer || setup_fail "cannot advance the fixture"
git -C "$clone" reset --hard --quiet HEAD~1 || setup_fail "cannot put the checkout behind"
old="$(git -C "$clone" rev-parse HEAD)" || setup_fail "cannot read the checkout head"

mkdir -p "$clone/scripts/setup" || setup_fail "cannot make the migration fixture"
printf '#!/usr/bin/env bash\necho migrator >> "%s"\necho "nothing to move"\n' "$calls" > "$clone/scripts/setup/migrate-env.sh" || setup_fail "cannot write the migration fixture"

guest=(HOME="$HOME" PATH="$w/bin" TMPDIR="$w" LANG=C USERPROFILE=''
    XDG_STATE_HOME="$HOME/state" XDG_CONFIG_HOME="$HOME/config" XDG_CACHE_HOME="$HOME/cache"
    CLAUDE_CONFIG_DIR="$HOME/.claude" HIMMELCTL_CACHE_DIR="$HOME/himmelctl"
    HIMMEL_UPDATE_CLAUDE_BIN="$w/bin/claude" CLAUDE_BIN="$w/bin/claude" CODEX_BIN="$w/absent"
    HIMMEL_UPDATE_NO_SUDO=1 HIMMEL_UPDATE_INTERACTIVE=0 HIMMEL_POLICY_FOLLOWS_HOME=1
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file)
update() {
    : > "$calls" || setup_fail "cannot reset the call log"
    out="$(env -i "${guest[@]}" bash "$clone/scripts/himmel-update.sh" -v "$@" 2>&1)"
    rc=$?
}
himmel_head() { git -C "$clone" rev-parse HEAD; }
left_out() { grep -Eq "^ +$1 +left out +asked for with --skip" <<<"$out"; }
luna_attempted() { grep -Fq 'luna template upgrade (LUNA_VAULT_PATH)' <<<"$out"; }

update --skip luna_template,nosuch
echo "1. --skip with an unknown name -> rc $rc"
[ "$rc" = 2 ] || fail "an unknown name did not end with a usage error"
grep -q "unknown item 'nosuch'" <<<"$out" || fail "the refusal does not name the unknown item"
[ ! -s "$calls" ] || fail "something was started before the refusal"
[ "$(himmel_head)" = "$old" ] || fail "the checkout moved before the refusal"
echo "   refused: no program started, checkout stayed put"

update --skip luna_template,env_migration
echo "2. --skip luna_template,env_migration -> rc $rc"
[ "$rc" = 0 ] || fail "the update with --skip did not succeed"
! luna_attempted || fail "the skipped Luna template step was attempted"
! grep -q '^migrator' "$calls" || fail "the skipped env migration was started"
for s in luna_template env_migration; do
    left_out "$s" || fail "the status table does not say $s was left out"
done
[ "$(himmel_head)" != "$old" ] || fail "the pull, which was not named, did not run"
grep -q '^claude plugin marketplace update himmel' "$calls" || fail "the marketplace step, which was not named, did not run"
echo "   left out: luna_template, env_migration; ran: pull, marketplace"

git -C "$clone" reset --hard --quiet "$old" || setup_fail "cannot put the checkout behind again"
update
echo "3. control without --skip -> rc $rc"
[ "$rc" = 0 ] || fail "the update without --skip did not succeed"
luna_attempted || fail "without --skip the Luna template step was not attempted"
grep -q '^migrator' "$calls" || fail "without --skip the env migration did not run"
echo "   Luna template step attempted, env migration ran"

echo "EVIDENCE-CLAIM holds"

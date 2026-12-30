#!/usr/bin/env bash
# evidence: himmel-update --skip leaves the named steps out and runs the others, and an unknown name is refused before anything runs.
# verify: feature
# mutate: scripts/himmel-update.sh::skipped() { case " $UPD_SKIP " in
# not-shown: a real Hermes, claude and env migrator, stand-ins here (https://github.com/NousResearch/hermes-agent); the drift read and gap audit under --skip hermes are rows of scripts/test-himmel-update-migrations.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/himmel-update.sh" ] || fail "no updater"
w="$(mktemp -d "${TMPDIR:?}/ev-13865.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/u"
export GIT_CONFIG_NOSYSTEM="1"
export GIT_CONFIG_GLOBAL="/dev/null"
export GIT_ALLOW_PROTOCOL="file"
export GIT_AUTHOR_NAME="ev" GIT_COMMITTER_NAME="ev"
export GIT_AUTHOR_EMAIL="ev@localhost"
export GIT_COMMITTER_EMAIL="ev@localhost"
mkdir -p "$HOME/.claude" "$w/bin" "$w/NousResearch" "$w/hermes" || fail "cannot build fixtures"

for t in bash sh env git sed awk grep cat cp mv rm mkdir rmdir ln ls head tail sort uniq cut tr wc date mktemp dirname basename readlink find stat chmod touch tee paste sleep id uname timeout; do
    p="$(command -v "$t")" || fail "missing tool $t"
    ln -s "$p" "$w/bin/$t" || fail "cannot link $t"
done
calls="$w/calls"
cat > "$w/bin/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = --version ]; then echo '9.9.9 (Claude Code)'; exit 0; fi
echo "claude \$*" >> "$calls"
STUB
chmod +x "$w/bin/claude" || fail "cannot make the claude stand-in"

export TMP="$w"
export SCRIPT="$src/scripts/himmel-update.sh"
# shellcheck disable=SC1091
. "$src/scripts/lib/himmel-update-fixtures.sh"
make_repo_channel
clone="$CHECKOUT_DIR"
channel_commit newer
git -C "$clone" reset --hard --quiet HEAD~1 || fail "cannot put the checkout behind"
old="$(git -C "$clone" rev-parse HEAD)"

mkdir -p "$clone/scripts/setup"
printf '#!/usr/bin/env bash\necho migrator >> "%s"\necho "nothing to move"\n' "$calls" > "$clone/scripts/setup/migrate-env.sh"

hbare="$w/NousResearch/hermes-agent.git"
hsrc="$w/hermes/hermes-agent"
git init --quiet --bare "$hbare" || fail "cannot make the hermes origin"
git clone --quiet "$hbare" "$w/hseed" 2>/dev/null || fail "cannot seed hermes"
hermes_commit() {
    printf '%s\n' "$1" > "$w/hseed/f.txt"
    git -C "$w/hseed" add f.txt && git -C "$w/hseed" commit --quiet -m "$1" && git -C "$w/hseed" push --quiet origin HEAD:main 2>/dev/null
}
hermes_commit v1 || fail "cannot commit to hermes"
git -C "$hbare" symbolic-ref HEAD refs/heads/main
git clone --quiet "$hbare" "$hsrc" || fail "cannot clone hermes"
mkdir -p "$hsrc/.hermes/bin"
printf '#!/bin/sh\necho "hermes $*" >> "%s"\nexit 1\n' "$calls" > "$hsrc/.hermes/bin/hermes"
chmod +x "$hsrc/.hermes/bin/hermes" || fail "cannot make the hermes stand-in"
hermes_commit v2 || fail "cannot commit to hermes"
hold="$(git -C "$hsrc" rev-parse HEAD)"

guest=(HOME="$HOME" PATH="$w/bin" TMPDIR="$w" LANG=C USERPROFILE=''
    XDG_STATE_HOME="$HOME/state" XDG_CONFIG_HOME="$HOME/config" XDG_CACHE_HOME="$HOME/cache"
    CLAUDE_CONFIG_DIR="$HOME/.claude" HERMES_HOME="$w/hermes" HIMMELCTL_CACHE_DIR="$HOME/himmelctl"
    HIMMEL_UPDATE_CLAUDE_BIN="$w/bin/claude" CLAUDE_BIN="$w/bin/claude" CODEX_BIN="$w/absent"
    HIMMEL_UPDATE_NO_SUDO=1 HIMMEL_UPDATE_INTERACTIVE=0 HIMMEL_POLICY_FOLLOWS_HOME=1
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file)
update() {
    : > "$calls"
    out="$(env -i "${guest[@]}" bash "$clone/scripts/himmel-update.sh" -v "$@" 2>&1)"
    rc=$?
}
hermes_head() { git -C "$hsrc" rev-parse HEAD; }
himmel_head() { git -C "$clone" rev-parse HEAD; }
left_out() { grep -Eq "^ +$1 +left out +asked for with --skip" <<<"$out"; }
no_call() { ! grep -q "^$1" "$calls"; }

update --skip hermes,nosuch
echo "1. --skip with an unknown name -> rc $rc"
[ "$rc" = 2 ] || fail "an unknown name did not end with a usage error"
grep -q "unknown item 'nosuch'" <<<"$out" || fail "the refusal does not name the unknown item"
[ ! -s "$calls" ] || fail "something was started before the refusal"
[ "$(himmel_head)" = "$old" ] && [ "$(hermes_head)" = "$hold" ] || fail "a checkout moved before the refusal"
echo "   refused: no program started, no checkout moved"

update --skip hermes,env_migration
echo "2. --skip hermes,env_migration -> rc $rc"
[ "$rc" = 0 ] || fail "the update with --skip did not succeed"
[ "$(hermes_head)" = "$hold" ] || fail "the skipped hermes checkout moved"
no_call hermes || fail "the skipped hermes was started"
no_call migrator || fail "the skipped env migration was started"
for s in hermes env_migration; do
    left_out "$s" || fail "the status table does not say $s was left out"
done
[ "$(himmel_head)" != "$old" ] || fail "the pull, which was not named, did not run"
grep -q '^claude plugin marketplace update himmel' "$calls" || fail "the marketplace step, which was not named, did not run"
echo "   left out: hermes, env_migration; ran: pull, marketplace"

git -C "$clone" reset --hard --quiet "$old" || fail "cannot put the checkout behind again"
update
echo "3. control without --skip -> rc $rc"
[ "$rc" = 0 ] || fail "the update without --skip did not succeed"
[ "$(hermes_head)" != "$hold" ] || fail "without --skip the hermes checkout did not move"
grep -q '^migrator' "$calls" || fail "without --skip the env migration did not run"
echo "   hermes moved, env migration ran"

echo "EVIDENCE-CLAIM holds"

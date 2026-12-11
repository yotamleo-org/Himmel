#!/usr/bin/env bash
# evidence: a luna vault upgrade on a machine whose git is present but not runnable reports the error and leaves no migrated _CLAUDE.md temp file behind.
# not-shown: a real broken git install, which a git stub that fails only on --version stands in for
# not-shown: the later upgrade steps, which this error path never reaches
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-6084.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/nogit" "$w/scratch" "$w/vault"
export HOME="$w/fh" GIT_CONFIG_NOSYSTEM=1

for t in bash env grep sed awk cat cp mv rm mkdir chmod dirname basename mktemp readlink find sort head cut tr uname date wc ln ls diff cmp touch printf python3 jq sha256sum shasum; do
    p="$(command -v "$t")" && ln -sf "$p" "$w/nogit/$t"
done
real_git="$(command -v git)" || fail "setup: no git on the station"
# shellcheck disable=SC2016  # the single-quoted lines are the git stub's source
printf '%s\n' '#!/bin/sh' '[ "$1" = "--version" ] && exit 1' "exec $real_git \"\$@\"" > "$w/nogit/git"
chmod +x "$w/nogit/git"

cp -R "$src/templates/luna-second-brain" "$w/tmpl"
rm -rf "$w/tmpl/.git"
printf '# My Own Vault Title\n\nline-a\n\n---\n\n## Vault Identity\n\nidentity-body\n' > "$w/vault/_CLAUDE.md"
printf '{"template":"luna-second-brain","version":"0.3.6","upgraded_at":"2026-01-01T00:00:00Z"}\n' > "$w/vault/.vault-template.json"
grep -q '^## Retrieval Routing' "$w/tmpl/_CLAUDE.md" || fail "setup: the template has no Retrieval Routing section"

echo "== 1. the temp directory before the upgrade"
echo "   entries: $(find "$w/scratch" -mindepth 1 | wc -l | tr -d ' ')"

echo
echo "== 2. the real upgrade.sh, with a git whose --version fails"
env PATH="$w/nogit" TMPDIR="$w/scratch" bash "$w/tmpl/scripts/upgrade.sh" --template-dir "$w/tmpl" --vault-dir "$w/vault" --yes > "$w/up.log" 2>&1
echo "   exit $?"
grep -m 1 'git is missing or not runnable' "$w/up.log" | sed -e 's#^ *#   #' -e "s#$w#<w>#g"

echo
echo "== 3. the temp directory after the upgrade"
left="$(find "$w/scratch" -mindepth 1 | wc -l | tr -d ' ')"
echo "   entries: $left"
find "$w/scratch" -mindepth 1 | sed 's#.*/#   #'

echo
if ! grep -q 'git is missing or not runnable' "$w/up.log"; then
    echo "EVIDENCE-CLAIM fails: the git preflight error never ran"
    exit 1
fi
if [ "$left" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $left temp file(s) left behind"
exit 1

#!/usr/bin/env bash
# evidence: after an install on a host with no uv, pipx or pip, doctor reports the native git gates as a warning that names the remedy instead of a failure, and a stub hook still fails.
# not-shown: a real Arch or Ubuntu guest, which the T3 lifecycle run covers
# not-shown: the uninstall stage and the CodeRabbit and branch-protection rows of the same check
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12664.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/nopy"
export HOME="$w/home" CLAUDE_DIR="$w/home/claude" HIMMEL_PROVENANCE_DIR="$w/prov" GIT_CONFIG_GLOBAL="$w/home/.gitconfig" GIT_CONFIG_SYSTEM=/dev/null
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main

for t in bash env git grep sed awk cat cp mv rm mkdir chmod dirname basename mktemp readlink find sort head cut tr uname date wc ln jq node sha256sum shasum; do
    p="$(command -v "$t")" && ln -sf "$p" "$w/nopy/$t"
done
printf '%s\n' '#!/bin/sh' 'echo "No module named pip" >&2' 'exit 1' > "$w/nopy/python3"
chmod +x "$w/nopy/python3"

repo="$w/repo"
git init -q "$repo" || fail "setup: repo"
: > "$repo/.pre-commit-config.yaml"

echo "== 1. adopt places the git gates with uv, pipx and pip all missing"
env PATH="$w/nopy" bash "$src/scripts/adopt.sh" --profile core --scope user --target "$repo" --only-hooks > "$w/adopt.log" 2>&1
adopt_rc=$?
echo "   adopt exit $adopt_rc"
[ "$adopt_rc" -eq 0 ] || fail "setup: adopt.sh exited $adopt_rc"
grep -E 'falling back to native gates|git gate hooks — placed' "$w/adopt.log" | sed -e 's#^ *#   #' -e "s#$w#<w>#g" | sort -u

doctor_row() {
    env -u CI -u DOCTOR_C65_SKIP bash "$src/scripts/himmel-doctor.sh" --no-color --root "$repo" --only C65 2>&1 | grep -m 1 'C65-git-hooks' | sed "s#$w#<w>#g" | cut -c1-230
}

echo
echo "== 2. doctor check C65 on that install"
row="$(doctor_row)"
echo "   $row"

echo
echo "== 3. a hook that only carries the native marker is still a failure"
printf '%s\n' '#!/bin/sh' '# native invariant gate; lint hooks require pre-commit.' 'exit 0' > "$repo/.git/hooks/commit-msg"
stub="$(doctor_row)"
echo "   $stub"

bad=""
case "$row" in WARN*native*) ;; *) bad="$bad native-gates-not-warn" ;; esac
case "$stub" in FAIL*) ;; *) bad="$bad stub-not-fail" ;; esac

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

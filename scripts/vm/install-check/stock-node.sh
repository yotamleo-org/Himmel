#!/usr/bin/env bash
# The computer of a new user: Ubuntu's own Node and npm. A fresh install leaves the download unchanged, and somebody on the last release can update twice.
set -u
[ $# -eq 1 ] || { echo "usage: stock-node.sh <main commit>; a throwaway Ubuntu machine only"; exit 2; }
commit=$1 fails=0
. "$(dirname "$0")/lib.sh" || exit 2
export PATH="/usr/bin:$PATH" DISABLE_AUTOUPDATER=1
throwaway_machine_only
need_claude
step "machine"
grep PRETTY /etc/os-release
for t in node npm claude; do printf '%s: %s (%s)\n' "$t" "$($t --version 2>&1 | head -1)" "$(command -v "$t")"; done
[ "$(command -v node) $(command -v npm)" = "/usr/bin/node /usr/bin/npm" ] || { echo "not Ubuntu's own Node and npm"; exit 125; }

git config --global user.name >/dev/null || git config --global user.name "New User"
git config --global user.email >/dev/null || git config --global user.email "new@example.invalid"
O=$T/origin.git
git clone -q --bare "${HIMMEL_SRC:?the folder with the version to try}" "$O" || exit 125
git -C "$O" update-ref refs/heads/main "$commit" && git -C "$O" symbolic-ref HEAD refs/heads/main || exit 125
last=$(git -C "$O" -c versionsort.suffix=-pre tag --merged "$commit" --sort=-v:refname --list 'v[0-9]*' | head -n 1)
[ -n "$last" ] || { echo "no release tag before $commit"; exit 125; }

install_at() {
    git clone -q "$O" "$1/himmel" && git -C "$1/himmel" checkout -q "$2" || exit 125
    mkdir -p "$1/project" && git -C "$1/project" init -q -b main && git -C "$1/project" commit -q --allow-empty -m "chore: start" || exit 125
    (cd "$1/project" && HOME=$1 limit 900 node "$1/himmel/scripts/himmelctl/bin.js" install --scope project --without-search </dev/null >"$T/install-${1##*/}.log" 2>&1)
}
new_home() { mkdir -p "$1/.local/bin" "$1/.t3" && cp "$HOME/.gitconfig" "$1/" && ln -s "$(command -v claude)" "$1/.local/bin/claude" || exit 125; }
changed() { git -C "$1/himmel" status --porcelain; }

step "a fresh install of this commit"
N=$T/new-user
new_home "$N"
install_at "$N" main; check $? "the install ran to its end"
changed "$N"
same "$(changed "$N")" ""; check $? "git status in the download is empty"

step "an install of the last release, $last, then two updates"
L=$T/last-release
new_home "$L"
install_at "$L" "$last"; check $? "the install of $last ran to its end"
update_to() {
    git -C "$O" tag "$1" "$2" || exit 125
    (cd "$L/himmel" && HOME=$L HIMMEL_UPDATE_CHANNEL=pre limit 900 bash scripts/himmel-update.sh </dev/null >"$T/update-$1.log" 2>&1)
    check $? "the update to $1 ran to its end"
    grep -E 'uncommitted changes|put scripts/jira' "$T/update-$1.log"
    same "$(git -C "$L/himmel" rev-parse HEAD)" "$(git -C "$O" rev-parse "$2^{commit}")"; check $? "the download is at $1"
    changed "$L"
}
update_to v999.0.0-pre.1 main
later=$(git -C "$O" commit-tree "main^{tree}" -p main -m "a later version") || exit 125
update_to v999.0.0-pre.2 "$later"
same "$(changed "$L")" ""; check $? "git status in the download is empty after the second update"

echo "fails=$fails"
[ "$fails" = 0 ]

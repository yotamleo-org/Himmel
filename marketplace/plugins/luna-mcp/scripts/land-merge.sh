#!/usr/bin/env bash
# land-merge.sh <vault> <land-repo> <commit>: fast-forwards the vault to a landing under its writer lock.
# Exit: 0 landed, 2 bad call or fault, 3 not now (busy lock, other branch, unsaved or clashing files, main moved), 4 main is not the landing,
# 5 the merge stopped half way and left changed files, or git cannot tell.
set -uo pipefail

[ "$#" -eq 3 ] || exit 2
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
# shellcheck source=../../../../scripts/lib/flock.sh
. "$here/../../../../scripts/lib/flock.sh" || exit 2
repo="$2"
commit="$3"
node="${NODE:-node}"
cd "$1" || exit 2
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR

gitdir="$(git rev-parse --git-common-dir)" || exit 2
git fetch -q --no-tags --no-write-fetch-head "$repo" landing || exit 2
git cat-file -e "$commit^{commit}" 2>/dev/null || exit 2

exec 9>"$gitdir/vault-writer.lock" || exit 2
himmel_flock -w 20 9 || exit 3

[ "$(git symbolic-ref -q HEAD)" = refs/heads/main ] || exit 3
! git rev-parse -q --verify MERGE_HEAD >/dev/null || exit 3
[ "$(git rev-parse HEAD)" = "$(git rev-parse -q --verify "$commit^1")" ] || exit 3

listing="$gitdir/luna-land-paths"
git diff --name-only --no-renames -z "$commit^1" "$commit" >"$listing" || exit 2
paths=()
while IFS= read -r -d '' path; do paths+=("$path"); done <"$listing" || exit 2
rm -f "$listing"
state() {
    [ "${#paths[@]}" -eq 0 ] || git --no-optional-locks --literal-pathspecs status --porcelain --no-renames --untracked-files=all -- "${paths[@]}"
}
if [ "${#paths[@]}" -gt 0 ]; then
    git --literal-pathspecs diff --quiet --no-renames HEAD -- "${paths[@]}" || exit 3
fi

git diff --name-only --no-renames --diff-filter=A -z "$commit^1" "$commit" | "$node" -e '
const { readdirSync, readFileSync } = require("node:fs");
const { join } = require("node:path");
const fold = (s) => s.normalize("NFD").replaceAll("\u017f", "s").normalize("NFC").toLowerCase();
for (const path of readFileSync(0, "utf8").split("\0").filter(Boolean)) {
  let dir = ".";
  for (const name of path.split("/")) {
    let names;
    try {
      names = readdirSync(dir);
    } catch (e) {
      if (e.code === "ENOENT" || e.code === "ENOTDIR") break;
      throw e;
    }
    if (!names.includes(name)) {
      if (names.some((n) => fold(n) === fold(name))) process.exit(3);
      break;
    }
    dir = join(dir, name);
  }
}
'
case $? in
    0) ;;
    3) exit 3 ;;
    *) exit 2 ;;
esac

before="$(state)" || exit 2
if ! git merge -q --ff-only --no-overwrite-ignore "$commit" 9>&-; then
    after="$(state)" || exit 5
    [ "$before" = "$after" ] || exit 5
    exit 3
fi
[ "$(git rev-parse refs/heads/main)" = "$commit" ] || exit 4

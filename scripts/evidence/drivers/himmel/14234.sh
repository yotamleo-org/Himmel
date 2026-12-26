#!/usr/bin/env bash
# evidence: record-on-boat.sh accepts a pull request with 101 commits whose head is the last one, and refuses the same pull request when commit 101 alone names a ticket that may not go to Boat.
# verify: fix
# mutate: scripts/evidence/record-on-boat.sh::gh api --paginate
# not-shown: GitHub itself, the Boat sandbox and the recording, which are stand-ins that stop where a sandbox is asked for; a list shorter than the pull request's count, which test-record-on-boat.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

setup() { echo "setup: $1"; exit 2; }
ROOT="$(cd "${EVIDENCE_REPO:-$PWD}" && pwd -P)" || setup "no tree under test"
for t in git jq node; do command -v "$t" >/dev/null 2>&1 || setup "no $t"; done
work="$(mktemp -d "${TMPDIR:?}/ev-14234.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
work="$(cd "$work" && pwd -P)" || setup "no scratch directory"
export WORK="$work" HOME="$work/home"
repo="$work/repo"
mkdir -p "$HOME" "$work/bin" "$repo/scripts/evidence" "$repo/scripts/vm/boat" "$repo/scripts/vm/google" || setup "no folders"
cp "$ROOT/scripts/evidence/record-on-boat.sh" "$ROOT/scripts/evidence/compose.mjs" "$repo/scripts/evidence/" || setup "no recorder"
cat > "$repo/scripts/vm/boat/boat-pool.sh" <<'SH' || setup "no stand-in pool"
echo "$*" >> "$WORK/pool"
exit 1
SH
printf 'echo 999\n' > "$repo/scripts/vm/google/google-pool.sh" || setup "no stand-in list"
{ git -C "$repo" init -q -b main && git -C "$repo" add -A && git -C "$repo" commit -qm base && git -C "$repo" update-ref refs/remotes/origin/main HEAD; } || setup "no fixture repository"
BASE="$(git -C "$repo" rev-parse HEAD)" || setup "no base"
HEAD101="$(git -C "$repo" commit-tree 'HEAD^{tree}' -p HEAD -m head)" || setup "no head"
kind=HIMMEL branch_kind=himmel
BRANCH="feat/$branch_kind-100-fixture" TITLE="feat: [$kind-100] fixture"
export BASE HEAD101 BRANCH TITLE

printf '#!/bin/sh\nexit 1\n' > "$work/bin/boat" || setup "no stand-in boat"
cat > "$work/bin/gh" <<'SH' || setup "no stand-in gh"
#!/usr/bin/env bash
list() {
    jq -cn --argjson a "$1" --argjson b "$2" --arg h "$HEAD101" --arg s "$(cat "$WORK/last")" \
        '[range($a; $b + 1) | if . == 101 then {sha: $h, commit: {message: $s}} else {sha: ("0" * 40), commit: {message: "chore: step"}} end]'
}
case "$*" in
    "pr view "*)
        list 1 100 | jq -c --arg b "$BASE" --arg h "$HEAD101" --arg n "$BRANCH" --arg t "$TITLE" '{number: 7, url: "https://github.com/fixture-org/fixture-repo/pull/7", state: "OPEN", isCrossRepository: false,
            baseRefOid: $b, headRefOid: $h, mergeCommit: null, headRefName: $n, title: $t, commits: map({oid: .sha, messageHeadline: .commit.message})}' ;;
    "api repos/"*"/pulls/7") echo '{"commits":101}' ;;
    "api --paginate repos/"*"/pulls/7/commits?per_page=100") list 1 100; list 101 101 ;;
    *) exit 1 ;;
esac
SH
chmod +x "$work/bin/gh" "$work/bin/boat" || setup "no stand-ins"

record() {
    printf '%s' "$1" > "$work/last" || setup "no commit line"
    rm -rf "$work/pool" "$work/out"
    out="$(cd "$repo" && PATH="$work/bin:$PATH" bash scripts/evidence/record-on-boat.sh --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --out "$work/out" 2>&1)"
    asked=no
    ! grep -q '^acquire ' "$work/pool" 2>/dev/null || asked=yes
    refused="$(sed -n 's/^EVIDENCE-REFUSED //p' <<<"$out")"
}
no() { tail -n 5 <<<"$out"; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

record "feat: [$kind-100] the head"
echo "101 commits, the head last: sandbox asked for: $asked (then: $refused)"
[ "$asked:$refused" = yes:no-sandbox-available ] || no "the pull request with 101 commits was not accepted"
record "feat: [$kind-999] the head"
echo "commit 101 names a ticket on the list: sandbox asked for: $asked (refused: $refused)"
[ "$asked:$refused" = 'no:never-boat this-change-may-not-go-there' ] || no "the listed ticket in commit 101 was not refused as one that may not go"

echo "EVIDENCE-CLAIM holds"

#!/usr/bin/env bash
# evidence: the doctor warns with a count and a size for T3 worktree folders git does not list, says OK when every folder is listed, and changes nothing on disk
# verify: feature
# mutate: scripts/himmel-doctor.sh::emit "$(jq -r '.sev' <<< "$row")" "$(jq -r '.id' <<< "$row")" "$(jq -r '.msg' <<< "$row")" "$(jq -r '.remedy' <<< "$row")"
# not-shown: a real T3 worktrees folder with live sessions, and git worktree prune, which the check never runs (https://git-scm.com/docs/git-worktree)
set -u

tree="$PWD"
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
[ -f "$tree/scripts/himmel-doctor.sh" ] || fail "no doctor in this checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12910.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/proj" "$w/h" "$w/claude"
ln -s "$tree/scripts" "$w/proj/scripts"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q "$w/proj" || fail "git init"
git -C "$w/proj" commit -q --allow-empty -m base || fail "base commit"
dir="$w/h/.t3/worktrees/proj"
mkdir -p "$dir"
git -C "$w/proj" worktree add -q --detach "$dir/listed" HEAD || fail "listed worktree"

run() { HOME="$w/h" CLAUDE_DIR="$w/claude" bash "$tree/scripts/himmel-doctor.sh" --root "$w/proj" --only C141 --no-color 2>&1 | awk '/C141|himmel-doctor:/ { print; if ((getline nxt) > 0 && nxt ~ /→/) print nxt }'; }
snap() { { find "$w/h" "$w/proj/.git" -print | LC_ALL=C sort; ls -lRA "$w/h" "$w/proj/.git"; git -C "$w/proj" worktree list --porcelain; } 2>&1; }

echo "-- one listed folder only"
out="$(run)"
printf '%s\n' "$out"
case "$out" in *'OK   C141-unlisted-t3-worktrees'*) ;; *) fail "a folder git lists was not reported OK" ;; esac

echo "-- plus one folder with a dangling .git and one without .git"
mkdir -p "$dir/dangling" "$dir/no-git"
printf 'gitdir: %s/proj/.git/worktrees/gone\n' "$w" > "$dir/dangling/.git"
head -c 1048576 /dev/zero > "$dir/dangling/blob"
head -c 1048576 /dev/zero > "$dir/no-git/blob"
before="$(snap)"
out="$(run)"
after="$(snap)"
printf '%s\n' "$out"
case "$out" in *'WARN C141-unlisted-t3-worktrees: 2 folders'*) ;; *) fail "the two unlisted folders were not counted" ;; esac
case "$out" in *'2.0M in total'*) ;; *) fail "the total size is not 2.0M" ;; esac
case "$out" in *dangling*no-git* | *no-git*dangling*) ;; *) fail "the unlisted folders are not named" ;; esac
case "$out" in *'compare each folder with its branch'*) ;; *) fail "the remedy does not say to compare with the branch" ;; esac
case "$out" in *'listed ('*) fail "the listed folder is reported" ;; esac
echo "-- listing before and after the check"
if [ "$before" = "$after" ]; then echo "identical"; else fail "the check changed the disk"; fi
echo 'EVIDENCE-CLAIM holds'

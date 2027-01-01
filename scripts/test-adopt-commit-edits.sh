#!/usr/bin/env bash
# test-adopt-commit-edits.sh: an edit made while the installer runs or commits stays out of the install commit.
# Promise: a file you edit, save or delete while the installer runs or commits never lands in its commit, and the installer names it.
# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -uo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
# shellcheck source=lib/adopt-commit-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-commit-fixture.sh"
unset HIMMEL_CONFIG_DIR

for mode in commit later stopped; do
  tw="$work/trial-while-$mode"; mkdir -p "$tw"
  git -C "$tw" init -q -b main
  git -C "$tw" config user.email t@t; git -C "$tw" config user.name t
  git -C "$tw" config commit.gpgsign false
  printf 'notes.txt\n' > "$tw/.worktreeinclude"
  git -C "$tw" add .worktreeinclude
  git -C "$tw" commit -q -m "chore: initial commit"
  cat > "$work/editbin/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-$mode" ]; then
  : > "$work/edited-$mode"
  echo '# my line' >> "$tw/scripts/worktree.sh"
  echo my-notes.txt >> "$tw/.worktreeinclude"
  jq '.env.MINE = "1"' "$tw/.claude/settings.json" > "$work/edited.json" && cp "$work/edited.json" "$tw/.claude/settings.json"
fi
[ "$mode:\${1:-} \${2:-}" != "stopped:plugin list" ] || exit 1
exec bash "$work/bin/claude" "\$@"
STUB
  chmod +x "$work/editbin/claude"
  flag=(); [ "$mode" != commit ] || flag=(--commit-install)
  rc_tw=0
  out_tw=$(PATH="$work/editbin:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw" ${flag[@]+"${flag[@]}"} 2>&1) || rc_tw=$?
  [ -e "$work/edited-$mode" ] || fail "fixture: the edit during the install did not happen ($mode): $out_tw"
  if [ "$mode" = stopped ]; then
    [ "$rc_tw" -ne 0 ] || fail "fixture: a failing plugin step did not stop the install (while)"
  else
    [ "$rc_tw" -eq 0 ] || fail "the install failed after an edit during its run ($mode): $out_tw"
  fi
  if [ "$mode" = commit ]; then
    [ "$(git -C "$tw" log --oneline | wc -l)" -eq 2 ] || fail "an edit during the run stopped the whole install commit: $out_tw"
    committed=$(git -C "$tw" show --name-only --format= HEAD)
    grepq "$committed" -x scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file"
    for f in scripts/worktree.sh .worktreeinclude .claude/settings.json; do
      if grepq "$committed" -xF "$f"; then fail "the install commit swept in $f, edited while the installer ran"; fi
      grepq "$out_tw" "left out of the install commit.* $f" || fail "the output does not name $f: $out_tw"
    done
  else
    out_tw=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw" --commit-install 2>&1) || fail "the repeat failed ($mode): $out_tw"
    [ "$(git -C "$tw" log --oneline | wc -l)" -eq 1 ] || fail "the repeat committed an edit made while the first run was going ($mode)"
    grepq "$out_tw" -F "replaced scripts/worktree.sh (backed up to" || fail "the repeat replaced the edited scripts/worktree.sh without naming its backup ($mode): $out_tw"
    grepq "$out_tw" "sweep them in):.* .claude/settings.json" || fail "the repeat does not name .claude/settings.json ($mode): $out_tw"
  fi
  [ "$(jq -r .env.MINE "$tw/.claude/settings.json")" = 1 ] || fail "the user's settings edit is gone ($mode)"
  grep -qx my-notes.txt "$tw/.worktreeinclude" || fail "the user's .worktreeinclude edit is gone ($mode)"
done
echo "ok: a file edited while the installer ran stays out of its commit and is named"

for mode in first unborn only busy moved overtaken; do
  tl="$work/trial-late-$mode"; new_trial "$tl" "git-$mode"
  if [ "$mode" = unborn ]; then git -C "$tl" update-ref -d HEAD; fi
  if [ "$mode" = only ]; then
    HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tl" --commit-install >/dev/null 2>&1 || fail "fixture: the first install failed"
    git -C "$tl" rm -q .worktreeinclude; git -C "$tl" commit -q --no-verify -m "chore: drop it"
  fi
  if [ "$mode" = first ]; then
    mkdir -p "$tl/.git/hooks"
    cat > "$tl/.git/hooks/prepare-commit-msg" <<'HOOK'
#!/bin/sh
echo >> "$1"
echo "Kept: yes" >> "$1"
echo hooked > hooked.txt
git add hooked.txt
HOOK
    printf '#!/bin/sh\necho ran >> "%s"\n' "$work/post-commit.log" > "$tl/.git/hooks/post-commit"
    chmod +x "$tl/.git/hooks/prepare-commit-msg" "$tl/.git/hooks/post-commit"
  fi
  before=$(git -C "$tl" rev-parse -q --verify HEAD || true)
  if [ "$mode" = moved ]; then
    echo extra > "$tl/extra.txt"; git -C "$tl" add extra.txt; git -C "$tl" commit -q -m "chore: extra"
  fi
  cat > "$work/late-git-$mode/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *" update-ref "*"chore: add himmel"*)
  echo late-notes.txt >> "$tl/.worktreeinclude"
  if [ "$mode" = busy ]; then
    ( unset GIT_INDEX_FILE
      echo theirs > "$tl/theirs.txt"
      "$real_git" -C "$tl" add theirs.txt && echo added
      "$real_git" -C "$tl" commit -q --allow-empty -m "chore: theirs" && echo committed ) > "$work/busy.log" 2>&1
  fi
  if [ "$mode" = moved ]; then ( unset GIT_INDEX_FILE; "$real_git" -C "$tl" reset -q --soft "$before" ); fi
  if [ "$mode" = overtaken ]; then
    "$real_git" "\$@" || exit 1
    made=\$("$real_git" -C "$tl" rev-parse HEAD)
    exec "$real_git" -C "$tl" update-ref HEAD "\$("$real_git" -C "$tl" commit-tree -p "\$made" -m "chore: theirs" "\$made^{tree}")"
  fi ;;
esac
exec "$real_git" "\$@"
STUB
  chmod +x "$work/late-git-$mode/git"
  out_tl=$(PATH="$work/late-git-$mode:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tl" --commit-install 2>&1) || fail "the install failed (late, $mode): $out_tl"
  grep -qx late-notes.txt "$tl/.worktreeinclude" || fail "fixture: the edit right before the commit did not happen ($mode): $out_tl"
  [ ! -e "$tl/.git/index.lock" ] || fail "the installer left its lock on the index ($mode)"
  if [ "$mode" = moved ]; then
    [ "$(git -C "$tl" rev-parse HEAD)" = "$before" ] || fail "the install commit stays on a branch that moved meanwhile: $(git -C "$tl" log --oneline)"
    grepq "$(git -C "$tl" diff --cached --name-only)" -x extra.txt || fail "what the user's reset left staged is gone"
    grepq "$out_tl" "the branch moved while the install was being committed" || fail "the output does not say that the branch moved: $out_tl"
    continue
  fi
  if [ "$mode" = overtaken ]; then
    [ "$(git -C "$tl" log -2 --format=%s | tr '\n' '|')" = "chore: theirs|chore: add himmel|" ] || fail "a commit made right after the install commit is gone: $(git -C "$tl" log --oneline)"
    grepq "$out_tl" "the install commit holds the installer's version of: .worktreeinclude" || fail "the output does not name the file when another commit followed: $out_tl"
    continue
  fi
  if git -C "$tl" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "a file edited while git commit runs is in the install commit ($mode)"; fi
  git -C "$tl" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file ($mode): $out_tl"
  case "$mode" in
    first)
      [ "$(git -C "$tl" rev-parse HEAD^)" = "$before" ] || fail "the install is not one commit on top of the user's"
      grepq "$(git -C "$tl" log -1 --format=%B)" -x "Kept: yes" || fail "the install commit lacks the line the project's hook added"
      [ -e "$tl/hooked.txt" ] || fail "fixture: the project's hook staged nothing"
      if git -C "$tl" cat-file -e HEAD:hooked.txt 2>/dev/null; then fail "the install commit holds a file the project's hook staged"; fi
      [ "$(cat "$work/post-commit.log")" = ran ] || fail "the project's post-commit hook did not run once" ;;
    busy)
      [ "$(git -C "$tl" rev-parse HEAD^)" = "$before" ] || fail "the install is not one commit on top of the user's (busy)"
      grep -q index.lock "$work/busy.log" || fail "fixture: the other Git program did not meet the lock: $(cat "$work/busy.log")"
      if grep -qE '^(added|committed)$' "$work/busy.log"; then fail "another Git program staged or committed while the install was committed"; fi
      git -C "$tl" add theirs.txt || fail "the user cannot stage after the install"
      [ "$(git -C "$tl" diff --cached --name-only)" = theirs.txt ] || fail "more than the user's own file is staged after the install"
      git -C "$tl" reset -q -- theirs.txt ;;
    unborn) [ "$(git -C "$tl" rev-list --count HEAD)" -eq 1 ] || fail "the install is not the one first commit" ;;
    only) [ "$(git -C "$tl" rev-parse HEAD)" = "$before" ] || fail "an install with nothing left to commit leaves a commit" ;;
  esac
  [ "$(git -C "$tl" status --porcelain -- .worktreeinclude)" = "?? .worktreeinclude" ] || fail "the late edit is not left as the user's own file ($mode)"
  [ -z "$(git -C "$tl" diff --cached --name-only)" ] || fail "the install left something staged ($mode)"
  grepq "$out_tl" "left out of the install commit.* .worktreeinclude" || fail "the output does not name the late edit ($mode): $out_tl"
done
echo "ok: an edit made while git commit runs stays out of the install commit and is named"

tb="$work/trial-before"; new_trial "$tb" before
cat > "$work/late-before/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*"hash-object --path"*) [ -e "$work/edited-before" ] || { : > "$work/edited-before"; echo before-notes.txt >> "$tb/.worktreeinclude"; } ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-before/git"
out_tb=$(PATH="$work/late-before:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tb" --commit-install 2>&1) || fail "the install failed (before): $out_tb"
grep -qx before-notes.txt "$tb/.worktreeinclude" || fail "fixture: the edit after staging did not happen: $out_tb"
git -C "$tb" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (before): $out_tb"
if git -C "$tb" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "a file edited between staging and git commit is in the install commit"; fi
grepq "$out_tb" "left out of the install commit.* .worktreeinclude" || fail "the output does not name the file edited after staging: $out_tb"
echo "ok: a file edited between staging and git commit is not in the install commit and is named"

tm="$work/trial-merge"; new_trial "$tm" merge
git -C "$tm" checkout -q -b side; echo side > "$tm/story.txt"; git -C "$tm" add story.txt; git -C "$tm" commit -q -m "chore: side"
git -C "$tm" checkout -q main; echo main > "$tm/story.txt"; git -C "$tm" add story.txt; git -C "$tm" commit -q -m "chore: main"
if git -C "$tm" merge -q side >/dev/null 2>&1; then fail "fixture: the merge has no conflict"; fi
merge_head=$(git -C "$tm" rev-parse MERGE_HEAD); merge_base=$(git -C "$tm" rev-parse HEAD)
out_tm=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm" --commit-install 2>&1) || true
[ "$(git -C "$tm" rev-parse HEAD)" = "$merge_base" ] || fail "the install committed in the middle of the user's merge: $out_tm"
[ "$(git -C "$tm" rev-parse -q --verify MERGE_HEAD)" = "$merge_head" ] || fail "the install ended the user's merge: $out_tm"
grepq "$out_tm" "finish it first" || fail "the output does not say that a merge is going on: $out_tm"
echo "ok: an install in the middle of a merge commits nothing and leaves the merge as it was"

tx="$work/trial-deleted"; new_trial "$tx" deleted
printf 'notes.txt\n' > "$tx/.worktreeinclude"; git -C "$tx" add .worktreeinclude; git -C "$tx" commit -q -m "chore: notes"
git -C "$tx" config core.autocrlf true
cat > "$work/late-deleted/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*read-tree*) : > "$work/edited-deleted"; rm -f "$tx/.worktreeinclude" ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-deleted/git"
out_tx=$(PATH="$work/late-deleted:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tx" --commit-install 2>&1) || fail "the install failed (deleted): $out_tx"
[ -e "$work/edited-deleted" ] || fail "fixture: the deletion during the commit did not happen: $out_tx"
git -C "$tx" cat-file -e HEAD:.worktreeinclude 2>/dev/null || fail "the install commit deleted a file the user removed while the installer ran: $out_tx"
git -C "$tx" cat-file -e HEAD:scripts/guardrails/lib.sh 2>/dev/null || fail "with core.autocrlf an untouched installed file is left out of the install commit: $out_tx"
[ "$(grep -F 'left out of the install commit' <<< "$out_tx" | sed 's/.*ran: //')" = .worktreeinclude ] || fail "the output does not name just the deleted file: $out_tx"
echo "ok: a file deleted while the installer runs is named and stays in git, and core.autocrlf leaves nothing else out"
echo "ok: with another Git program at work the install is not committed, that program keeps its lock, and a repeat commits the install"

#!/usr/bin/env bash
# test-adopt-commit-staged.sh: what the user stages, deletes or changes the mode of stays out of the install commit.
# Promise: what you have staged, and a file mode you changed, stays as it is and out of the install commit.
# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -uo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
# shellcheck source=lib/adopt-commit-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-commit-fixture.sh"
unset HIMMEL_CONFIG_DIR

tg="$work/trial-gone"; new_trial "$tg" gone
cat > "$work/late-gone/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-gone" ] && [ -e "$tg/scripts/worktree.sh" ] && grep -qxF .claude/settings.local.json "$tg/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-gone"; rm -f "$tg/scripts/worktree.sh" "$tg/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-gone/git"
out_tg=$(PATH="$work/late-gone:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1) || fail "the install failed (gone): $out_tg"
[ -e "$work/edited-gone" ] || fail "fixture: the deletion right before the commit did not happen: $out_tg"
git -C "$tg" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (gone): $out_tg"
for gone in scripts/worktree.sh .worktreeinclude; do
  if git -C "$tg" cat-file -e "HEAD:$gone" 2>/dev/null; then fail "a file deleted before the commit is in it ($gone)"; fi
  grepq "$out_tg" "left out of the install commit.* $gone" || fail "the output does not name the deleted $gone: $out_tg"
done
echo "ok: files deleted after they were installed and before the commit are named"

tq="$work/trial-staged-own"; new_trial "$tq" staged-own
cat > "$work/late-staged-own/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-staged-own" ] && grep -qxF .claude/settings.local.json "$tq/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-staged-own"
      cp "$tq/.worktreeinclude" "$work/before-staged"; echo staged-notes.txt >> "$tq/.worktreeinclude"
      "$real_git" -C "$tq" add .worktreeinclude; cp "$work/before-staged" "$tq/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-staged-own/git"
out_tq=$(PATH="$work/late-staged-own:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" --commit-install 2>&1) || fail "the install failed (staged): $out_tq"
[ -e "$work/edited-staged-own" ] || fail "fixture: the edit was not staged: $out_tq"
git -C "$tq" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (staged): $out_tq"
if grepq "$(git -C "$tq" show HEAD:.worktreeinclude 2>/dev/null)" staged-notes; then fail "the install commit swept in what the user staged"; fi
grepq "$(git -C "$tq" show :.worktreeinclude)" -x staged-notes.txt || fail "what the user staged while the installer ran is no longer staged"
echo "ok: what the user stages while the installer runs stays staged and out of the install commit"

ty="$work/trial-locked"; new_trial "$ty" locked
before=$(git -C "$ty" rev-parse HEAD); : > "$ty/.git/index.lock"
out_ty=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ty" --commit-install 2>&1) || fail "the install failed (locked): $out_ty"
[ "$(git -C "$ty" rev-parse HEAD)" = "$before" ] || fail "the install committed while another Git program held the index"
[ -e "$ty/.git/index.lock" ] || fail "the installer removed another Git program's lock"
grepq "$out_ty" "another Git program is working in" || fail "the output does not say why the install is not committed: $out_ty"
rm -f "$ty/.git/index.lock"
out_ty=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$ty" --commit-install 2>&1) || fail "the repeat failed (locked): $out_ty"
git -C "$ty" cat-file -e HEAD:.claude/settings.json 2>/dev/null || fail "the repeat after the other Git program ended does not commit the install: $out_ty"
tm2="$work/trial-gate"; new_trial "$tm2" gate
cat > "$work/late-gate/jq" <<STUB
#!/usr/bin/env bash
"$real_jq" "\$@"; rc=\$?
case "\$*" in
  *"--argjson specs"*block-unresolved-cr-merge*)
    if [ ! -e "$work/edited-gate" ]; then
      : > "$work/edited-gate"
      "$real_jq" '.env.MINE = "1"' "$tm2/.claude/settings.json" > "$work/gate.json" && cp "$work/gate.json" "$tm2/.claude/settings.json"
    fi ;;
esac
exit "\$rc"
STUB
chmod +x "$work/late-gate/jq"
rc_tm2=0
out_tm2=$(PATH="$work/late-gate:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm2" --commit-install 2>&1) || rc_tm2=$?
[ -e "$work/edited-gate" ] || fail "fixture: the edit before the merge gate is wired did not happen: $out_tm2"
[ "$(jq -r .env.MINE "$tm2/.claude/settings.json")" = 1 ] || fail "the user's edit to the settings is gone (gate): $out_tm2"
[ "$rc_tm2" -ne 0 ] || fail "an install that could not wire the merge gate says it is done: $out_tm2"
grepq "$out_tm2" "your version stays; run the install again" || fail "the output does not say what to do (gate): $out_tm2"
echo "ok: settings saved while the installer is about to rewrite them stay, and the installer says so"

tv="$work/trial-modes"; new_trial "$tv" modes
cat > "$work/late-modes/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*)
    if [ ! -e "$work/edited-modes" ] && grep -qxF .claude/settings.local.json "$tv/.worktreeinclude" 2>/dev/null; then
      : > "$work/edited-modes"; chmod -x "$tv/scripts/worktree.sh"; chmod +x "$tv/.worktreeinclude"
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-modes/git"
out_tv=$(PATH="$work/late-modes:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tv" --commit-install 2>&1) || fail "the install failed (modes): $out_tv"
[ -e "$work/edited-modes" ] || fail "fixture: the modes were not changed: $out_tv"
for f in scripts/worktree.sh .worktreeinclude; do
  if git -C "$tv" cat-file -e "HEAD:$f" 2>/dev/null; then fail "a file whose mode the user changed is in the install commit ($f)"; fi
done
[ "$(grep -F 'left out of the install commit' <<< "$out_tv" | sed 's/.*ran: //' | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" = ".worktreeinclude scripts/worktree.sh " ] || fail "the output does not name just the two files with a changed mode: $out_tv"
tv2="$work/trial-mode-early"; new_trial "$tv2" mode-early
cat > "$work/late-mode-early/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-mode-early" ] && [ -x "$tv2/scripts/worktree.sh" ]; then : > "$work/edited-mode-early"; chmod -x "$tv2/scripts/worktree.sh"; fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-mode-early/jq"
out_tv2=$(PATH="$work/late-mode-early:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tv2" --commit-install 2>&1) || fail "the install failed (early mode): $out_tv2"
[ -e "$work/edited-mode-early" ] || fail "fixture: the mode was not changed right after the copy: $out_tv2"
if git -C "$tv2" cat-file -e HEAD:scripts/worktree.sh 2>/dev/null; then fail "a file whose mode the user changed right after the copy is in the install commit"; fi
grepq "$out_tv2" "left out of the install commit.* scripts/worktree.sh" || fail "the output does not name the file whose mode changed right after the copy: $out_tv2"
echo "ok: a file whose executable bit the user changes stays out of the install commit and is named"

tw2="$work/trial-staged-mode"; new_trial "$tw2" staged-mode
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw2" --commit-install >/dev/null 2>&1 || fail "fixture: the first install failed (staged mode)"
git -C "$tw2" rm -q --cached scripts/guardrails/lib.sh
git -C "$tw2" update-ref HEAD "$(git -C "$tw2" commit-tree -p HEAD -m "chore: without it" "$(git -C "$tw2" write-tree)")"
cat > "$work/late-staged-mode/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"symbolic-ref --short -q HEAD"*) "$real_git" -C "$tw2" update-index --chmod=-x scripts/worktree.sh ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-staged-mode/git"
out_tw2=$(PATH="$work/late-staged-mode:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tw2" --commit-install 2>&1) || fail "the install failed (staged mode): $out_tw2"
git -C "$tw2" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the repeat does not commit the missing file: $out_tw2"
case "$(git -C "$tw2" ls-files -s -- scripts/worktree.sh)" in "100644 "*) ;; *) fail "the mode the user staged is no longer staged" ;; esac
case "$(git -C "$tw2" ls-tree HEAD -- scripts/worktree.sh)" in "100755 "*) ;; *) fail "the install commit holds the mode the user staged" ;; esac
echo "ok: a mode the user stages while the installer runs stays staged and out of the install commit"

tr="$work/trial-reverted"; new_trial "$tr" reverted
cat > "$work/late-reverted/git" <<STUB
#!/usr/bin/env bash
case "\${GIT_INDEX_FILE:-}:\$*" in
  *adopt-index.*" add "*)
    : > "$work/edited-reverted"
    cp "$tr/.worktreeinclude" "$work/before-revert"; echo reverted-notes.txt >> "$tr/.worktreeinclude"
    "$real_git" "\$@"; rc=\$?
    cp "$work/before-revert" "$tr/.worktreeinclude"; exit "\$rc" ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-reverted/git"
out_tr=$(PATH="$work/late-reverted:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tr" --commit-install 2>&1) || fail "the install failed (reverted): $out_tr"
[ -e "$work/edited-reverted" ] || fail "fixture: the edit while the installer staged its files did not happen: $out_tr"
git -C "$tr" cat-file -e HEAD:scripts/guardrails/lib.sh || fail "the install commit lacks an untouched installed file (reverted): $out_tr"
if grepq "$(git -C "$tr" show HEAD:.worktreeinclude 2>/dev/null)" reverted-notes; then fail "the install commit swept in an edit that was staged and then taken back"; fi
echo "ok: an edit that was staged and then taken back stays out of the install commit"

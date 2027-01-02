#!/usr/bin/env bash
# test-adopt-commit-repeat.sh: a repeat after an unfinished install commits only what the installer wrote.
# Promise: a second run after an unfinished install commits only what the installer wrote, and says so when it cannot commit.
# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -uo pipefail

PART=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b|c) PART="$2" ;;
    *) echo "test-adopt-commit-repeat.sh: --part takes a, b or c" >&2; exit 1 ;;
  esac
fi
_part() { [ "$PART" = "$1" ]; }

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
# shellcheck source=lib/adopt-commit-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-commit-fixture.sh"
unset HIMMEL_CONFIG_DIR

if _part a; then
te="$work/trial-empty-message"; new_trial "$te" empty-message
mkdir -p "$te/.git/hooks"; cat > "$te/.git/hooks/prepare-commit-msg" <<'HOOK'
#!/bin/sh
: > "$1"
HOOK
chmod +x "$te/.git/hooks/prepare-commit-msg"
before=$(git -C "$te" rev-parse HEAD)
out_te=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$te" --commit-install 2>&1) || fail "the install failed (empty message): $out_te"
[ "$(git -C "$te" rev-parse HEAD)" = "$before" ] || fail "the install made a commit with an empty message"
grepq "$out_te" "left the commit message empty" || fail "the output does not say why the install is not committed (empty message): $out_te"
for when in first second; do
  tq="$work/trial-refused-$when"; new_trial "$tq" "refused-$when"; mkdir -p "$tq/.git/hooks"
  [ "$when" = second ] || : > "$work/refuse-first"
  cat > "$tq/.git/hooks/reference-transaction" <<HOOK
#!/bin/sh
case "\$1" in
  prepared) [ ! -e "$work/refuse-$when" ] || exit 1 ;;
  committed) [ -e "$work/refuse-$when" ] || { : > "$work/refuse-$when"; echo my-late-notes.txt >> "$tq/.worktreeinclude"; } ;;
esac
HOOK
  chmod +x "$tq/.git/hooks/reference-transaction"
  out_tq=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tq" --commit-install 2>&1) || fail "the install failed (refused $when): $out_tq"
  grepq "$out_tq" "Git refused to" || fail "the output does not say that Git refused the commit ($when): $out_tq"
  if grepq "$out_tq" "branch moved\|another commit followed"; then fail "the output blames another commit for a refusal ($when): $out_tq"; fi
done
[ "$(git -C "$work/trial-refused-first" log --oneline | wc -l)" -eq 1 ] || fail "a refused install commit is on the branch"
grepq "$(git -C "$work/trial-refused-second" log --oneline)" "add himmel" || fail "fixture: the first update was refused too"
grep -qx my-late-notes.txt "$work/trial-refused-second/.worktreeinclude" || fail "the user's edit is gone after a refused update"
echo "ok: when Git itself refuses the install commit, the installer says so and blames nobody else"
fi
if _part b; then
tf="$work/trial-wire-fails"; new_trial "$tf" wire-fails; mkdir -p "$tf/.claude"
echo '{"env":{"OLD":"1"}}' > "$tf/.claude/settings.json"; git -C "$tf" add .claude; git -C "$tf" commit -q -m "chore: settings"
cat > "$work/late-wire-fails/cat" <<STUB
#!/usr/bin/env bash
if [ "\$*" = "$tf/.claude/settings.json" ] && [ ! -e "$work/edited-wire-fails" ]; then
  : > "$work/edited-wire-fails"
  echo '{"env":{"OLD":"1","MINE":"1"}}' > "$tf/.claude/settings.json"
  echo broken; exit 0
fi
exec "$(command -v cat)" "\$@"
STUB
chmod +x "$work/late-wire-fails/cat"
if out_tf=$(PATH="$work/late-wire-fails:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tf" --commit-install 2>&1); then fail "fixture: the failing hook wiring did not stop the install: $out_tf"; fi
[ -e "$work/edited-wire-fails" ] || fail "fixture: the edit before the failing hook wiring did not happen: $out_tf"
out_tf=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tf" --commit-install 2>&1) || fail "the repeat failed (wire-fails): $out_tf"
if grepq "$(git -C "$tf" show HEAD:.claude/settings.json)" MINE; then fail "the repeat committed an edit made before the hook wiring failed: $out_tf"; fi
grepq "$out_tf" "sweep them in): .*.claude/settings.json" || fail "the repeat does not name the settings (wire-fails): $out_tf"
echo "ok: settings saved right before the hook wiring fails are named by the repeat and stay out of the install commit"
tg="$work/trial-fails-written"; new_trial "$tg" fails-written; mkdir -p "$tg/.claude"
echo '{"env":{"OLD":"1"}}' > "$tg/.claude/settings.json"; git -C "$tg" add .claude; git -C "$tg" commit -q -m "chore: settings"
cat > "$work/late-fails-written/mv" <<STUB
#!/usr/bin/env bash
"$(command -v mv)" "\$@" || exit 1
if [ "\${!#}" = "$tg/.claude/settings.json" ]; then : > "$work/moved-fails-written"; exit 1; fi
STUB
cat > "$work/late-fails-written/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"hash-object -- .claude/settings.json")
    if [ -e "$work/moved-fails-written" ] && [ ! -e "$work/edited-fails-written" ]; then
      "$real_git" "\$@"; : > "$work/edited-fails-written"
      echo '{"env":{"OLD":"1","MINE":"1"}}' > "$tg/.claude/settings.json"; exit 0
    fi ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-fails-written/mv" "$work/late-fails-written/git"
if out_tg=$(PATH="$work/late-fails-written:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1); then fail "fixture: the hook wiring that fails after its write did not stop the install: $out_tg"; fi
[ -e "$work/edited-fails-written" ] || fail "fixture: the edit after the written settings were checked did not happen: $out_tg"
out_tg=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tg" --commit-install 2>&1) || fail "the repeat failed (fails-written): $out_tg"
if grepq "$(git -C "$tg" show HEAD:.claude/settings.json)" MINE; then fail "the repeat committed an edit made right after the written settings were checked: $out_tg"; fi
grepq "$out_tg" "sweep them in): .*.claude/settings.json" || fail "the repeat does not name the settings (fails-written): $out_tg"
echo "ok: settings saved right after a failed hook wiring is checked are named by the repeat and stay out of the install commit"
tn2="$work/trial-late-note"; new_trial "$tn2" late-note; mkdir -p "$tn2/.git/hooks"
echo node_modules/ > "$tn2/.gitignore"; git -C "$tn2" add .gitignore; git -C "$tn2" commit -q -m "chore: ignore"
cat > "$tn2/.git/hooks/reference-transaction" <<'HOOK'
#!/bin/sh
[ "$1" != prepared ] || exit 1
HOOK
chmod +x "$tn2/.git/hooks/reference-transaction"
cat > "$work/late-late-note/git" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"hash-object -- .gitignore") [ -e "$work/edited-late-note" ] || { : > "$work/edited-late-note"; echo my-late-notes.txt >> "$tn2/.worktreeinclude"; } ;;
esac
exec "$real_git" "\$@"
STUB
chmod +x "$work/late-late-note/git"
out_tn2=$(PATH="$work/late-late-note:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn2" --commit-install 2>&1) || fail "the install failed (late note): $out_tn2"
[ -e "$work/edited-late-note" ] || fail "fixture: the edit while the installer writes its note did not happen: $out_tn2"
rm -f "$tn2/.git/hooks/reference-transaction"
out_tn2=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn2" --commit-install 2>&1) || fail "the repeat failed (late note): $out_tn2"
if grepq "$(git -C "$tn2" log --oneline)" "add himmel"; then fail "the repeat committed although a file was edited while the installer wrote its note: $out_tn2"; fi
grepq "$out_tn2" "sweep them in): .*.worktreeinclude" || fail "the repeat does not name .worktreeinclude (late note): $out_tn2"
echo "ok: a file saved while the installer writes its note is named by the repeat and stays out of the install commit"
fi
if _part c; then
for note in new old; do
  tm3="$work/trial-mode-$note"; new_trial "$tm3" mode-$note
  HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" >/dev/null 2>&1 || fail "fixture: the first install failed (mode, $note note)"
  if [ "$note" = old ]; then
    sed 's/ .*//' "$tm3/.git/himmel-install-pending" > "$work/old-note"; cp "$work/old-note" "$tm3/.git/himmel-install-pending"
  fi
  chmod +x "$tm3/.worktreeinclude"
  out_tm3=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" --commit-install 2>&1) || fail "the repeat failed (mode, $note note): $out_tm3"
  if grepq "$(git -C "$tm3" log --oneline)" "add himmel"; then fail "the repeat committed a mode changed between two runs: $out_tm3"; fi
  grepq "$out_tm3" "sweep them in): .worktreeinclude *$" || fail "the repeat does not name just .worktreeinclude (mode, $note note): $out_tm3"
  chmod -x "$tm3/.worktreeinclude"
  out_tm3=$(HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tm3" --commit-install 2>&1) || fail "the third run failed (mode, $note note): $out_tm3"
  grepq "$(git -C "$tm3" log --oneline)" "add himmel" || fail "the install is not committed once the mode is back: $out_tm3"
done
echo "ok: a file made executable between two runs is named and stays out of the install commit, also with the note of an older version"
fi
if _part a; then
tc="$work/trial-copy-fails"; new_trial "$tc" copy-fails
cat > "$work/late-copy-fails/cat" <<STUB
#!/usr/bin/env bash
case "\$*" in
  "$tc/"*|"$base_home/"*) ;;
  /*/settings.json) : > "$work/refused-copy-fails"; exit 1 ;;
esac
exec "$(command -v cat)" "\$@"
STUB
chmod +x "$work/late-copy-fails/cat"
out_tc=$(PATH="$work/late-copy-fails:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" --commit-install 2>&1) || fail "a failed trial on a copy stopped the install: $out_tc"
[ -e "$work/refused-copy-fails" ] || fail "fixture: no copy of the settings was read: $out_tc"
grepq "$out_tc" "could not be tried on a copy first" || fail "the installer does not say that the trial on a copy failed: $out_tc"
grepq "$out_tc" "left out of the install commit.* .claude/settings.json" || fail "the output does not name the settings (copy-fails): $out_tc"
echo "ok: when the settings change cannot be tried on a copy, the installer says so, goes on and leaves the file out of the commit"
te2="$work/trial-no-marker"; new_trial "$te2" no-marker
mkdir -p "$te2/.git/hooks"; printf '#!/bin/sh\nmkdir -p "%s"\nexit 1\n' "$te2/.git/himmel-install-pending" > "$te2/.git/hooks/prepare-commit-msg"; chmod +x "$te2/.git/hooks/prepare-commit-msg"
HOME="$base_home" bash "$adopt" --profile core --scope project --target "$te2" --commit-install >/dev/null 2>&1 || true
[ -d "$te2/.git/himmel-install-pending" ] || fail "fixture: the hook did not run"
[ ! -e "$te2/.git/index.lock" ] || fail "the installer left its lock on the index when it could not write its note"
echo "ok: an empty commit message commits nothing, and the lock is released also when the installer cannot write its note"
fi

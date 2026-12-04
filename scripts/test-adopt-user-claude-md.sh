#!/usr/bin/env bash
# Smoke test for scripts/lib/user-claude-md.sh's wire_user_claude_md
# (the user-scope "working principles" CLAUDE.md installer
# wired into adopt.sh's do_core(), user-scope branch only).
#
# Every case runs against its own TEMP HOME fixture (mktemp -d) and an
# explicit --target path under it -- this NEVER reads or writes the real
# ~/.claude/CLAUDE.md.
#
# Usage: bash scripts/test-adopt-user-claude-md.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline, so a match under `set -o pipefail` can't be reported as a
# pipeline failure (same helper as test-check-no-secrets.sh).
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LIB="$SCRIPT_DIR/lib/user-claude-md.sh"
TEMPLATE="$REPO_ROOT/docs/setup/user-scope-claude-md-template.md"
MARKER="HIMMEL:working-principles"

if [ ! -f "$LIB" ]; then
  echo "FAIL: lib not found at $LIB"
  exit 1
fi
if [ ! -f "$TEMPLATE" ]; then
  echo "FAIL: template not found at $TEMPLATE"
  exit 1
fi

# shellcheck source=lib/user-claude-md.sh
# shellcheck disable=SC1091
. "$LIB"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

# ── Case 1: fresh HOME (no target file) → created, both markers + payload ──
echo "== Case 1: fresh HOME, no target file =="
home1="$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")"
target1="$home1/.claude/CLAUDE.md"
out1="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target1" 2>&1)"

if [ -f "$target1" ]; then pass "target created"; else fail "target NOT created"; fi
if grep -q -- "<!-- BEGIN $MARKER -->" "$target1" 2>/dev/null \
   && grep -q -- "<!-- END $MARKER -->" "$target1" 2>/dev/null; then
  pass "both marker lines present"
else
  fail "marker lines missing in created file"
fi
if grep -qi "simplicity first" "$target1" 2>/dev/null; then
  pass "payload text present"
else
  fail "payload text missing"
fi
if grepq "$out1" -F "created"; then pass "create status line printed"; else fail "no create status line, got: $out1"; fi
rm -rf "$home1"

# ── Case 2: existing file, unrelated content → payload appended, original
#            content preserved as an exact byte-for-byte prefix ──
echo "== Case 2: existing file, unrelated content =="
home2="$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")"
mkdir -p "$home2/.claude"
target2="$home2/.claude/CLAUDE.md"
orig2="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"
printf '# my own notes\nsome unrelated content\n' > "$orig2"
cp "$orig2" "$target2"
orig2_bytes="$(wc -c < "$orig2" | tr -d '[:space:]')"

out2="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target2" 2>&1)"

prefix2="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"
head -c "$orig2_bytes" "$target2" > "$prefix2"
if cmp -s "$orig2" "$prefix2"; then
  pass "original content preserved as exact prefix"
else
  fail "original content prefix does NOT match"
fi
if grep -q -- "<!-- BEGIN $MARKER -->" "$target2" 2>/dev/null; then
  pass "marker appended"
else
  fail "marker not appended"
fi
if grepq "$out2" -F "appended"; then pass "append status line printed"; else fail "no append status line, got: $out2"; fi
rm -f "$orig2" "$prefix2"

# ── Case 3: re-run over case 2's result → byte-identical, skip line printed ──
echo "== Case 3: re-run over an already-wired file =="
before3="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"
cp "$target2" "$before3"

out3="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target2" 2>&1)"

if cmp -s "$before3" "$target2"; then
  pass "file unchanged (byte-identical) on re-run"
else
  fail "file CHANGED on a re-run — not idempotent"
fi
if grepq "$out3" -F "already present"; then
  pass "skip line printed"
else
  fail "no skip line on re-run, got: $out3"
fi
rm -f "$before3"
rm -rf "$home2"

# ── Case 4: heuristic — existing file has "Simplicity first" but no marker
#            → left unchanged, heuristic skip line printed ──
echo "== Case 4: heuristic match (hand-written principles, no marker) =="
home4="$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")"
mkdir -p "$home4/.claude"
target4="$home4/.claude/CLAUDE.md"
printf '# My principles\n\n1. Simplicity first — do the minimum.\n' > "$target4"
before4="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"
cp "$target4" "$before4"

out4="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target4" 2>&1)"

if cmp -s "$before4" "$target4"; then
  pass "file unchanged (heuristic match — no marker duplicated)"
else
  fail "file CHANGED despite heuristic match"
fi
if grepq "$out4" -F "heuristic"; then
  pass "heuristic skip line printed"
else
  fail "no heuristic skip line, got: $out4"
fi
rm -f "$before4"
rm -rf "$home4"

# ── Case 5: template has a BEGIN marker but no END marker → refuse.
#            A sed range with an unmatched END address prints through EOF, so
#            without the guard the whole rest of the template would be appended
#            to the user's CLAUDE.md. ──
echo "== Case 5: unterminated marker range is refused =="
home5="$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")"
bad_template="$home5/bad-template.md"
printf '# doc\n\n<!-- BEGIN HIMMEL:working-principles -->\npayload line\n\nunrelated trailing prose that must NOT be installed\n' > "$bad_template"
target5="$home5/.claude/CLAUDE.md"

out5="$(DRY_RUN=0 wire_user_claude_md "$bad_template" "$target5" 2>&1)"

if [ ! -e "$target5" ]; then
  pass "target NOT created from an unterminated marker range"
else
  fail "target was created from an unterminated marker range: $(cat "$target5")"
fi
if grepq "$out5" -F "no END marker"; then
  pass "unterminated-range refusal line printed"
else
  fail "no unterminated-range refusal line, got: $out5"
fi
rm -rf "$home5"

# ── Case 6: two-target install -- adopt.sh calls
#            wire_user_claude_md once per user-scope rule file (Claude Code's
#            ~/.claude/CLAUDE.md AND Codex's ~/.codex/AGENTS.md) so a Codex
#            adopter isn't left with the principles nowhere. Fresh HOME -> both
#            created with the marker; re-run -> both byte-identical ──
echo "== Case 6: two-target install (Claude CLAUDE.md + Codex AGENTS.md) =="
home6="$(mktemp -d "${TMPDIR:-/tmp}/h2038.XXXXXX")"
claude_target6="$home6/.claude/CLAUDE.md"
codex_target6="$home6/.codex/AGENTS.md"

out6a="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$claude_target6" 2>&1)"
out6b="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$codex_target6" 2>&1)"

if [ -f "$claude_target6" ]; then pass "Claude target created"; else fail "Claude target NOT created"; fi
if [ -f "$codex_target6" ]; then pass "Codex target created"; else fail "Codex target NOT created"; fi
if grep -q -- "<!-- BEGIN $MARKER -->" "$claude_target6" 2>/dev/null \
   && grep -q -- "<!-- END $MARKER -->" "$claude_target6" 2>/dev/null; then
  pass "Claude target has both marker lines"
else
  fail "Claude target missing marker lines"
fi
if grep -q -- "<!-- BEGIN $MARKER -->" "$codex_target6" 2>/dev/null \
   && grep -q -- "<!-- END $MARKER -->" "$codex_target6" 2>/dev/null; then
  pass "Codex target has both marker lines"
else
  fail "Codex target missing marker lines"
fi
if grepq "$out6a" -F "created"; then pass "Claude create status line printed"; else fail "no Claude create status line, got: $out6a"; fi
if grepq "$out6b" -F "created"; then pass "Codex create status line printed"; else fail "no Codex create status line, got: $out6b"; fi

before6a="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"; cp "$claude_target6" "$before6a"
before6b="$(mktemp "${TMPDIR:-/tmp}/h2038.XXXXXX")"; cp "$codex_target6" "$before6b"

DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$claude_target6" >/dev/null 2>&1
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$codex_target6" >/dev/null 2>&1

if cmp -s "$before6a" "$claude_target6"; then
  pass "Claude target unchanged (byte-identical) on re-run"
else
  fail "Claude target CHANGED on a re-run — not idempotent"
fi
if cmp -s "$before6b" "$codex_target6"; then
  pass "Codex target unchanged (byte-identical) on re-run"
else
  fail "Codex target CHANGED on a re-run — not idempotent"
fi
rm -f "$before6a" "$before6b"
rm -rf "$home6"

# ── Case 7: a real install records a provenance block row ──
# Only a write that happened is recorded: not a dry run, not an idempotent
# re-run. Runs in a subshell so the sourced provenance lib does not leak.
echo "== Case 7: provenance block row =="
home7="$(mktemp -d "${TMPDIR:-/tmp}/h3787.XXXXXX")"
ledger7="$home7/prov/provenance.jsonl"
rows7() { jq -c 'select(.kind=="block")' "$ledger7" 2>/dev/null | grep -c .; }
(
  # shellcheck disable=SC2030  # the ledger dir is deliberately subshell-local
  export HIMMEL_PROVENANCE_DIR="$home7/prov"
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/lib/provenance.sh"
  prov_begin --writer adopt.sh -- case7 >/dev/null
  DRY_RUN=1 wire_user_claude_md "$TEMPLATE" "$home7/.claude/CLAUDE.md" >/dev/null 2>&1
  prov_end ok >/dev/null
)
if [ "$(rows7)" = "0" ] && [ ! -e "$home7/.claude/CLAUDE.md" ]; then pass "dry run: no file, no block row"; else fail "dry run wrote a file or a row"; fi
(
  # shellcheck disable=SC2031  # the ledger dir is deliberately subshell-local
  export HIMMEL_PROVENANCE_DIR="$home7/prov"
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/lib/provenance.sh"
  prov_begin --writer adopt.sh -- case7 >/dev/null
  wire_user_claude_md "$TEMPLATE" "$home7/.claude/CLAUDE.md" >/dev/null 2>&1
  wire_user_claude_md "$TEMPLATE" "$home7/.claude/CLAUDE.md" >/dev/null 2>&1
  prov_end ok >/dev/null
)
if [ "$(rows7)" = "1" ]; then pass "create + idempotent re-run: exactly one block row"; else fail "expected 1 block row, got $(rows7)"; fi
row7="$(jq -c 'select(.kind=="block")' "$ledger7" 2>/dev/null | head -n 1)"
if [ "$(jq -r '[.op,.manifest_row,.marker,(.file_created|tostring)]|join(" ")' <<< "$row7")" = "insert user-claude-md $MARKER true" ]; then
  pass "row: insert / user-claude-md / marker id / file_created=true"; else fail "row shape wrong: $row7"; fi
rm -rf "$home7"

echo "== Case 8: keep personalized marked text across repeated opt-in runs =="
home8="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
target8="$home8/CLAUDE.md"
printf 'my notes\n<!-- BEGIN %s -->\nmy edited principle\n<!-- END %s -->\nmy footer\n' "$MARKER" "$MARKER" > "$target8"
cp "$target8" "$home8/original"
for dry in 1 0 0; do
  out8=$(DRY_RUN="$dry" wire_user_claude_md "$TEMPLATE" "$target8" 2>&1)
  if cmp -s "$target8" "$home8/original" && grepq "$out8" -F "$TEMPLATE"; then
    pass "personalized block retained; template available to compare"
  else
    fail "opt-in replaced personal wording or did not name the template"
  fi
done
rm -rf "$home8"

# ── Case 9: heuristic-only target (u3) stays unchanged; the one advisory
#            names the template path ──
echo "== Case 9: heuristic-only target, advisory names the template =="
home9="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home9/.claude"
target9="$home9/.claude/CLAUDE.md"
printf '# My principles\n\n1. Simplicity first — do the minimum.\n' > "$target9"
before9="$home9/before.txt"; cp "$target9" "$before9"
out9="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target9" 2>&1)"
if cmp -s "$before9" "$target9"; then pass "u3: heuristic-only target unchanged"; else fail "u3: heuristic-only target CHANGED"; fi
if grepq "$out9" -F "$TEMPLATE"; then pass "u3: advisory names the template path"; else fail "u3: advisory does not name the template, got: $out9"; fi
rm -rf "$home9"

# ── Case 10: BEGIN without END (u4) is left unchanged ──
echo "== Case 10: BEGIN marker with no END marker =="
home10="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home10/.claude"
target10="$home10/.claude/CLAUDE.md"
printf 'intro\n<!-- BEGIN %s -->\nan older principle line\ntrailing operator text\n' "$MARKER" > "$target10"
before10="$home10/before.txt"; cp "$target10" "$before10"
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target10" >/dev/null 2>&1
rc10=$?
if [ "$rc10" -eq 0 ] && cmp -s "$before10" "$target10"; then pass "u4: BEGIN-without-END target unchanged"; else fail "u4: BEGIN-without-END target CHANGED or rc $rc10"; fi
rm -rf "$home10"

# ── Case 11: the callers (adopt.sh, himmel-update.sh) run under
#             `set -euo pipefail`, so the append path of a marker-less target
#             must survive errexit ──
echo "== Case 11: marker-less target under set -euo pipefail =="
home11="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home11/.claude"
target11="$home11/.claude/CLAUDE.md"
printf '# my own notes\nsome unrelated content\n' > "$target11"
# shellcheck source=lib/user-claude-md.sh
# shellcheck disable=SC1091
( set -euo pipefail; . "$LIB"; wire_user_claude_md "$TEMPLATE" "$target11" ) >/dev/null 2>&1
rc11=$?
if [ "$rc11" -eq 0 ] && grep -q -- "<!-- BEGIN $MARKER -->" "$target11"; then
  pass "append path survives errexit (rc 0, block appended)"
else
  fail "append path died under errexit (rc $rc11)"
fi
sed -i.bak 's/^Use judgement on trivial tasks\.$/Use an older line./' "$target11" && rm -f "$target11.bak"
grep -q "Use an older line" "$target11" || fail "case 11 setup: the older line was not seeded (template wording changed?)"
# shellcheck source=lib/user-claude-md.sh
# shellcheck disable=SC1091
( set -euo pipefail; . "$LIB"; wire_user_claude_md "$TEMPLATE" "$target11" ) >/dev/null 2>&1
rc11=$?
if [ "$rc11" -eq 0 ] && grep -q "Use an older line" "$target11"; then
  pass "personal edit survives a repeat opt-in under errexit"
else
  fail "repeat opt-in changed personal text or failed under errexit (rc $rc11)"
fi
rm -rf "$home11"

# ── Case 12: prose that merely quotes the marker text inside a line is not a
#             marker line -- the refresh must not overwrite it ──
echo "== Case 12: quoted marker text in prose is not a block =="
home12="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home12/.claude"
target12="$home12/.claude/CLAUDE.md"
orig12="$home12/orig.txt"
printf "Notes: wrap it as '<!-- BEGIN %s -->' ... '<!-- END %s -->'.\nkeep this operator line\n" "$MARKER" "$MARKER" > "$orig12"
cp "$orig12" "$target12"
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target12" >/dev/null 2>&1
prefix12="$home12/prefix.txt"
head -c "$(wc -c < "$orig12" | tr -d '[:space:]')" "$target12" > "$prefix12"
if cmp -s "$orig12" "$prefix12"; then pass "quoting prose kept byte-identical"; else fail "prose quoting the markers was overwritten"; fi
if grep -qx "<!-- BEGIN $MARKER -->" "$target12" && grep -qx "<!-- END $MARKER -->" "$target12"; then pass "the block was still appended after the quoting prose"; else fail "quoting prose suppressed the install"; fi
rm -rf "$home12"

# ── Case 13: a read-only target is the operator's choice -- the refresh
#             refuses, loudly, and leaves it exactly as it was ──
echo "== Case 13: read-only target is refused and left unchanged =="
home13="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home13/.claude"
target13="$home13/.claude/CLAUDE.md"
printf 'my read-only instructions\n' > "$target13"
before13="$home13/before.txt"; cp "$target13" "$before13"
chmod 444 "$target13"
if [ -w "$target13" ]; then
  pass "running as a user that ignores file modes: unwritable-target row not applicable"
else
  out13="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target13" 2>&1)"
  rc13=$?
  chmod 644 "$target13"
  if [ "$rc13" -eq 0 ] && cmp -s "$before13" "$target13"; then pass "unwritable target: personal file kept, target unchanged"; else fail "unwritable target: rc $rc13 or target changed"; fi
  if grepq "$out13" -F "$target13"; then pass "the refusal names the target"; else fail "no message naming the target, got: $out13"; fi
fi
chmod 644 "$target13"
rm -rf "$home13"

# ── Cases 14-16: the block is only refreshed when the SAME grammar the uninstall
#                 side uses (unwire-user-claude-md.sh) can tell it from text; any
#                 doubt leaves the file byte-identical and prints one advisory ──
refuse_row() { # <label> <printf-format> <args...>: the target must stay byte-identical
  local label="$1" fmt="$2" h t o out rc; shift 2
  h="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
  mkdir -p "$h/.claude"; t="$h/.claude/CLAUDE.md"; o="$h/orig.txt"
  # shellcheck disable=SC2059
  printf "$fmt" "$@" > "$o"
  cp "$o" "$t"
  out="$(DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$t" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && cmp -s "$o" "$t"; then pass "$label: unchanged"; else fail "$label: rc $rc or the target changed"; fi
  if grepq "$out" -F "$t"; then pass "$label: advisory names the target"; else fail "$label: no advisory, got: $out"; fi
  rm -rf "$h"
}
echo "== Case 14: duplicate BEGIN marker is refused =="
refuse_row "duplicate BEGIN" 'top\n<!-- BEGIN %s -->\nmy own text\n<!-- BEGIN %s -->\nold\n<!-- END %s -->\nbottom\n' "$MARKER" "$MARKER" "$MARKER"
echo "== Case 15: both markers quoted inside a fence that never closes =="
refuse_row "unclosed fence quote" 'intro\n```\n<!-- BEGIN %s -->\nquoted\n<!-- END %s -->\n' "$MARKER" "$MARKER"
echo "== Case 16: CRLF marker lines are refused =="
refuse_row "CRLF markers" 'top\r\n<!-- BEGIN %s -->\r\nold\r\n<!-- END %s -->\r\nbottom\r\n' "$MARKER" "$MARKER"

# ── Case 17: a closed fence quoting both markers BEFORE the real block: the quote
#             and the personal block are both kept ──
echo "== Case 17: closed fenced quote before the personal block =="
home17="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home17/.claude"
target17="$home17/.claude/CLAUDE.md"
# shellcheck disable=SC2016 # the backticks are literal fence characters
printf 'how to wire it:\n```\n<!-- BEGIN %s -->\nquoted\n<!-- END %s -->\n```\n<!-- BEGIN %s -->\nold\n<!-- END %s -->\nbottom\n' "$MARKER" "$MARKER" "$MARKER" "$MARKER" > "$target17"
cp "$target17" "$home17/before" || exit 1
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target17" >/dev/null 2>&1
if cmp -s "$home17/before" "$target17"; then
  pass "fenced quote kept, personal block kept, text below kept"
else
  fail "fenced-quote target not handled as expected"
fi
rm -rf "$home17"

# ── Case 18: opt-in keeps the target's mode and a symlink to it ──
echo "== Case 18: mode and symlink survive opt-in =="
home18="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home18/.claude" "$home18/dotfiles"
real18="$home18/dotfiles/CLAUDE.md"
link18="$home18/.claude/CLAUDE.md"
printf 'My private dotfile rules.\n' > "$real18"
chmod 640 "$real18"
ln -s "$real18" "$link18"
cp "$real18" "$home18/before" || exit 1
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$link18" >/dev/null 2>&1
if [ "$(readlink "$link18")" = "$real18" ] && cmp -s "$home18/before" "$real18"; then pass "symlink kept, the file it points at is unchanged"; else fail "symlink or original text changed"; fi
if [ -n "$(find "$real18" -prune -perm 640)" ]; then pass "mode 640 preserved"; else fail "mode changed"; fi
rm -rf "$home18"

# ── Case 19: a target that is only the block (BEGIN on line 1) is refreshed ──
echo "== Case 19: block starts on line 1 =="
home19="$(mktemp -d "${TMPDIR:-/tmp}/h8010.XXXXXX")" || exit 1
mkdir -p "$home19/.claude"
target19="$home19/.claude/CLAUDE.md"
printf '<!-- BEGIN %s -->\nold\n<!-- END %s -->\ntail\n' "$MARKER" "$MARKER" > "$target19"
cp "$target19" "$home19/before" || exit 1
DRY_RUN=0 wire_user_claude_md "$TEMPLATE" "$target19" >/dev/null 2>&1
rc19=$?
if [ "$rc19" -eq 0 ] && cmp -s "$home19/before" "$target19"; then
  pass "line-1 block kept, text below kept"
else
  fail "line-1 block changed (rc $rc19)"
fi
rm -rf "$home19"

gemini_home_cases() (
  local fixture gemini_tpl target
  fixture=$(. "$SCRIPT_DIR/lib/himmel-tmp.sh" && himmel_tmp_mkdir user-gemini-md) || exit 1
  trap 'rm -rf "$fixture"' EXIT
  export HOME="$fixture/home" T3CODE_HOME="$fixture/t3" PATH="$fixture/bin:/usr/bin:/bin"
  mkdir -p "$HOME" "$fixture/bin" || exit 1
  gemini_tpl="$TEMPLATE"
  target="$HOME/.gemini/GEMINI.md"
  wire_user_gemini_md "$gemini_tpl" && [ ! -e "$HOME/.gemini" ] || exit 1
  printf '#!/bin/sh\nexit 0\n' > "$fixture/bin/gemini" && chmod +x "$fixture/bin/gemini" || exit 1
  DRY_RUN=1 wire_user_gemini_md "$gemini_tpl" && [ ! -e "$target" ] || exit 1
  mkdir "$HOME/.gemini" && echo 'personal preference' > "$target" || exit 1
  DRY_RUN=0 wire_user_gemini_md "$gemini_tpl" && cp "$target" "$fixture/installed" || exit 1
  DRY_RUN=0 wire_user_gemini_md "$gemini_tpl" && cmp -s "$target" "$fixture/installed" || exit 1
  [ "$(grep -c "<!-- BEGIN $MARKER -->" "$target")" = 1 ] && grep -Fxq 'personal preference' "$target" || exit 1
  . "$REPO_ROOT/scripts/t3/harness-setup.sh"
  if harness_setup antigravity; then exit 1; fi
  mkdir -p "$T3CODE_HOME/userdata/providers/antigravity" && harness_setup antigravity || exit 1
  mv "$target" "$HOME/.gemini/AGENTS.md" && wire_user_gemini_md "$gemini_tpl" && [ ! -e "$target" ] || exit 1
  rm "$HOME/.gemini/AGENTS.md" && ln -s "$fixture/missing" "$target" || exit 1
  wire_user_gemini_md "$gemini_tpl" && [ ! -e "$fixture/missing" ] && [ -L "$target" ]
)
if gemini_home_cases; then pass "Gemini user install detects its host and preserves personal files"; else fail "Gemini user install"; fi

partial_write_cases() (
  local work target
  work=$(. "$SCRIPT_DIR/lib/himmel-tmp.sh" && himmel_tmp_mkdir user-rule-write) || exit 1
  trap 'rm -rf "$work"' EXIT
  target="$work/GEMINI.md"
  # shellcheck disable=SC2329,SC2059  # the writer invokes this short-write stub; other calls forward to the builtin
  printf() {
    if [[ "${2:-}" == "<!-- BEGIN $MARKER -->"* ]]; then
      builtin printf 'partial block'
      return 1
    fi
    builtin printf "$@"
  }
  if wire_user_claude_md "$TEMPLATE" "$target" || [ -e "$target" ]; then exit 1; fi
  echo 'personal preference' > "$target"
  cp "$target" "$work/before" || exit 1
  if wire_user_claude_md "$TEMPLATE" "$target"; then exit 1; fi
  cmp -s "$target" "$work/before" || exit 1
  unset -f printf
  { cat "$work/before" && printf '\n' && sed -n "/<!-- BEGIN $MARKER -->/,/<!-- END $MARKER -->/p" "$TEMPLATE"; } > "$work/expected" || exit 1
  wire_user_claude_md "$TEMPLATE" "$target" && cmp -s "$work/expected" "$target"
)
if partial_write_cases; then pass "a failed write leaves creation and append retryable"; else fail "partial user-rule write reached the destination"; fi

# Final tally
if [ "$failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $failures case(s) failed"
  exit 1
fi

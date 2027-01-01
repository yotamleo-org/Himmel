#!/usr/bin/env bash
# test-adopt-commit-settings.sh: an edit to the settings or the reviewer file stays out of the install commit.
# Promise: an edit to the settings or the reviewer file while the installer rewrites them is kept, named and not committed.
# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -uo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
# shellcheck source=lib/adopt-commit-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-commit-fixture.sh"
unset HIMMEL_CONFIG_DIR

ts="$work/trial-hooks"; new_trial "$ts" hooks
cat > "$work/late-hooks/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-hooks" ] && grep -q '"PreToolUse"' "$ts/.claude/settings.json" 2>/dev/null; then
  : > "$work/edited-hooks"
  "$real_jq" '.env.MINE = "1"' "$ts/.claude/settings.json" > "$work/hooks.json" && cp "$work/hooks.json" "$ts/.claude/settings.json"
fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-hooks/jq"
tk="$work/trial-plugin-key"; new_trial "$tk" key
cat > "$work/late-key/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-key" ]; then
  : > "$work/edited-key"
  "$real_jq" '.enabledPlugins["mine@elsewhere"] = true' "$tk/.claude/settings.json" > "$work/key.json" && cp "$work/key.json" "$tk/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-key/claude"
tu="$work/trial-url"; new_trial "$tu" url
cat > "$work/late-url/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-url" ]; then
  : > "$work/edited-url"
  "$real_jq" '.extraKnownMarketplaces["openai-codex"] = {source: {source: "url", url: "https://example.invalid/mine.git"}, autoUpdate: true}' "$tu/.claude/settings.json" > "$work/url.json" && cp "$work/url.json" "$tu/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-url/claude"
tz="$work/trial-off"; new_trial "$tz" off
cat > "$work/late-off/claude" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = plugin ] && [ ! -e "$work/edited-off" ]; then
  : > "$work/edited-off"
  "$real_jq" '.enabledPlugins["codex@openai-codex"] = false' "$tz/.claude/settings.json" > "$work/off.json" && cp "$work/off.json" "$tz/.claude/settings.json"
fi
exec bash "$work/bin/claude" "\$@"
STUB
chmod +x "$work/late-off/claude"
to="$work/trial-own-key"; new_trial "$to" own
cat > "$work/late-own/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *onDemandPlugins*to_entries*)
    if [ ! -e "$work/edited-own" ] && "$real_jq" -e '.enabledPlugins["himmel-ops@himmel"] == true' "$to/.claude/settings.json" >/dev/null 2>&1; then
      : > "$work/edited-own"
      "$real_jq" '.enabledPlugins["himmel-ops@himmel"] = false' "$to/.claude/settings.json" > "$work/own.json" && cp "$work/own.json" "$to/.claude/settings.json"
    fi ;;
esac
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-own/jq"
tp2="$work/trial-strip"; new_trial "$tp2" strip
cat > "$work/late-strip/jq" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"end-session-wiki[.]sh"*)
    if [ ! -e "$work/edited-strip" ] && [ -s "$tp2/.claude/settings.json" ]; then
      : > "$work/edited-strip"
      "$real_jq" '.env.MINE = "1"' "$tp2/.claude/settings.json" > "$work/strip.json" && cp "$work/strip.json" "$tp2/.claude/settings.json"
    fi ;;
esac
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-strip/jq"
tp3="$work/trial-replaced"; new_trial "$tp3" replaced
tp4="$work/trial-wired"; new_trial "$tp4" wired
for late in "replaced:$tp3:.unwiresl." "wired:$tp4:.settings-write."; do
  dir=${late#*:}; temp=${dir#*:}; dir=${dir%%:*}; late=${late%%:*}
  cat > "$work/late-$late/mv" <<STUB
#!/usr/bin/env bash
"$real_mv" "\$@" || exit 1
case "\$*" in *"$temp"*) : > "$work/seen-$late" ;; esac
case "\$*" in
  *" $dir/.claude/settings.json")
    if [ -e "$work/seen-$late" ] && [ ! -e "$work/edited-$late" ]; then
      : > "$work/edited-$late"
      "$real_jq" '.env.MINE = "1"' "$dir/.claude/settings.json" > "$work/$late.json" && cp "$work/$late.json" "$dir/.claude/settings.json"
    fi ;;
esac
STUB
  chmod +x "$work/late-$late/mv"
done
tp5="$work/trial-read"; new_trial "$tp5" read
tp6="$work/trial-stripped"; new_trial "$tp6" stripped
for late in "read:$tp5:arg re " "stripped:$tp6:slurpfile loc "; do
  dir=${late#*:}; asked=${dir#*:}; dir=${dir%%:*}; late=${late%%:*}
  cat > "$work/late-$late/jq" <<STUB
#!/usr/bin/env bash
"$real_jq" "\$@"; rc=\$?
case "\$*" in
  *"--$asked"*)
    if [ ! -e "$work/edited-$late" ] && [ -s "$dir/.claude/settings.json" ]; then
      : > "$work/edited-$late"
      "$real_jq" '.env.MINE = "1"' "$dir/.claude/settings.json" > "$work/$late.json" && cp "$work/$late.json" "$dir/.claude/settings.json"
    fi ;;
esac
exit "\$rc"
STUB
  chmod +x "$work/late-$late/jq"
done
for late in read:"$tp5" stripped:"$tp6" replaced:"$tp3" wired:"$tp4" hooks:"$ts" key:"$tk" url:"$tu" off:"$tz" own:"$to" strip:"$tp2"; do
  dir=${late#*:}; late=${late%%:*}
  out_ts=$(PATH="$work/late-$late:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$dir" --commit-install 2>&1) || fail "the install failed ($late): $out_ts"
  [ -e "$work/edited-$late" ] || fail "fixture: the edit to the settings did not happen ($late): $out_ts"
  if git -C "$dir" cat-file -e HEAD:.claude/settings.json 2>/dev/null; then fail "the install commit swept in an edit to the settings ($late)"; fi
  grepq "$out_ts" "left out of the install commit.* .claude/settings.json" || fail "the output does not name the settings ($late): $out_ts"
  case "$late" in read|stripped|replaced|wired|hooks|strip) [ "$(jq -r .env.MINE "$dir/.claude/settings.json")" = 1 ] || fail "the user's edit to the settings is gone ($late): $out_ts" ;; esac
done
jq -e '.enabledPlugins["mine@elsewhere"]' "$tk/.claude/settings.json" >/dev/null || fail "the user's own plugin is gone from the settings"
echo "ok: an edit to the settings while the hooks are recorded or cleaned up, or to a plugin key of the user's or of Himmel's or a marketplace address, stays out of the install commit"

tn="$work/trial-record"; new_trial "$tn" jq
cat > "$work/late-jq/jq" <<STUB
#!/usr/bin/env bash
if [ ! -e "$work/edited-record" ] && grep -qxF .claude/settings.local.json "$tn/.worktreeinclude" 2>/dev/null; then
  : > "$work/edited-record"; echo record-notes.txt >> "$tn/.worktreeinclude"
fi
exec "$real_jq" "\$@"
STUB
chmod +x "$work/late-jq/jq"
out_tn=$(PATH="$work/late-jq:$PATH" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tn" --commit-install 2>&1) || fail "the install failed (record): $out_tn"
[ -e "$work/edited-record" ] || fail "fixture: the edit while the installer recorded its write did not happen: $out_tn"
if git -C "$tn" cat-file -e HEAD:.worktreeinclude 2>/dev/null; then fail "the install commit swept in an edit made while the installer recorded its own write"; fi
grepq "$out_tn" "left out of the install commit.* .worktreeinclude" || fail "the output does not name .worktreeinclude: $out_tn"
echo "ok: an edit made while the installer records its own write stays out of the install commit"

tc="$work/trial-critics"; new_trial "$tc" critics
nocodex=$(scrub_path "$PATH" codex)
PATH="$nocodex" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" >/dev/null 2>&1 || fail "the install failed (critics)"
overlay="$tc/scripts/cr/critics.local.json"
[ -f "$overlay" ] || fail "fixture: no reviewer file was written without codex"
jq '.mine = 1' "$overlay" > "$work/overlay.json" && cp "$work/overlay.json" "$overlay"
out_tc=$(PATH="$nocodex" HOME="$base_home" bash "$adopt" --profile core --scope project --target "$tc" --commit-install 2>&1) || fail "the repeat failed (critics): $out_tc"
[ "$(git -C "$tc" log --oneline | wc -l)" -eq 1 ] || fail "the repeat committed the user's edit to the reviewer file: $out_tc"
grepq "$out_tc" "sweep them in):.*scripts/cr/critics.local.json" || fail "the repeat does not name the reviewer file: $out_tc"
echo "ok: an edit to the seeded reviewer file between two runs is the user's"

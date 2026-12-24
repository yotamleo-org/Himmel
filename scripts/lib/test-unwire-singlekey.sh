#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-unwire-singlekey.sh -- hermetic tests for the single-key unwire helpers
# (unwire-statusline.sh, unwire-himmel-repo.sh, unwire-luna-vault.sh,
# unwire-handover-dir.sh; SC6). Each: removes only its
# key/stanza, preserves siblings, idempotent, absent -> no-op, refuses
# invalid JSON. statusLine removal is conditional (himmel binary only).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
sl="$here/unwire-statusline.sh"
hr="$here/unwire-himmel-repo.sh"
lv="$here/unwire-luna-vault.sh"
hd="$here/unwire-handover-dir.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
td="$(mktemp -d)"

s="$td/sl1.json"
printf '%s' '{"statusLine":{"type":"command","command":"bash \"C:/h/scripts/statusline/bin/statusline.sh\""},"env":{"X":"1"}}' > "$s"
bash "$sl" "$s" >/dev/null
check "statusLine removed"      "$(jq -r 'has("statusLine")' "$s")" "false"
check "statusLine sibling kept" "$(jq -r '.env.X' "$s")" "1"
s="$td/sl1b.json"
printf '%s' '{"statusLine":{"type":"command","command":"bash \"C:/h/scripts/where-are-we/statusline.sh\""},"env":{"X":"1"}}' > "$s"
bash "$sl" "$s" >/dev/null
check "wrapper statusLine removed" "$(jq -r 'has("statusLine")' "$s")" "false"
s="$td/sl1c.json"
printf '%s' '{"statusLine":{"type":"command","command":"node \"C:/h/marketplace/plugins/claude-hud/dist/index.js\""},"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"}}' > "$s"
bash "$sl" "$s" >/dev/null
check "hud statusLine removed" "$(jq -r 'has("statusLine")' "$s")" "false"
s="$td/sl1d.json"
printf '%s' '{"statusLine":{"type":"command","command":"node \"C:/h/marketplace/plugins/claude-hud/dist/index.js\""},"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"}}' > "$s"
bash "$sl" "$s" "C:/h" >/dev/null
check "repointed to bash bar" "$(jq -r '.statusLine.command' "$s")" 'bash "C:/h/scripts/where-are-we/statusline.sh"'
check "repoint keeps type"    "$(jq -r '.statusLine.type' "$s")" "command"
check "repoint keeps gate"    "$(jq -r '.env.CLAUDE_HUD_ALLOW_EXTRA_CMD' "$s")" "1"
s="$td/sl1e.json"
printf '%s' '{"statusLine":{"type":"command","command":"node \"C:/h/marketplace/plugins/claude-hud/dist/index.js\""}}' > "$s"
bash "$sl" "$s" 'C:\h' >/dev/null
check "repoint backslash normalized" "$(jq -r '.statusLine.command' "$s")" 'bash "C:/h/scripts/where-are-we/statusline.sh"'
s="$td/sl2.json"
printf '%s' '{"statusLine":{"type":"command","command":"bash /opt/my-own-statusline.sh"}}' > "$s"
bash "$sl" "$s" >/dev/null
check "custom statusLine preserved" "$(jq -r '.statusLine.command' "$s")" "bash /opt/my-own-statusline.sh"
bash "$sl" "$s" "C:/h" >/dev/null
check "custom statusLine preserved (repoint mode)" "$(jq -r '.statusLine.command' "$s")" "bash /opt/my-own-statusline.sh"

s="$td/hr1.json"
printf '%s' '{"env":{"HIMMEL_REPO":"C:/h","HIMMEL_INITIATIVE":"all"}}' > "$s"
bash "$hr" "$s" >/dev/null
check "HIMMEL_REPO removed"     "$(jq -r '.env.HIMMEL_REPO // "ABSENT"' "$s")" "ABSENT"
check "HIMMEL_INITIATIVE kept"  "$(jq -r '.env.HIMMEL_INITIATIVE' "$s")" "all"
s="$td/hr2.json"
printf '%s' '{"statusLine":{"x":1},"env":{"HIMMEL_REPO":"C:/h"}}' > "$s"
bash "$hr" "$s" >/dev/null
check "empty env pruned"        "$(jq -r 'has("env")' "$s")" "false"
check "non-env sibling kept"    "$(jq -r '.statusLine.x' "$s")" "1"

s="$td/lv1.json"
printf '%s' '{"env":{"LUNA_VAULT_PATH":"C:/v","HIMMEL_REPO":"C:/h"}}' > "$s"
bash "$lv" "$s" >/dev/null
check "LUNA_VAULT_PATH removed"  "$(jq -r '.env.LUNA_VAULT_PATH // "ABSENT"' "$s")" "ABSENT"
check "HIMMEL_REPO kept"         "$(jq -r '.env.HIMMEL_REPO' "$s")" "C:/h"

s="$td/hd1.json"
printf '%s' '{"env":{"HANDOVER_DIR":"C:/v/handovers","HIMMEL_REPO":"C:/h"}}' > "$s"
bash "$hd" "$s" >/dev/null
check "HANDOVER_DIR removed"     "$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$s")" "ABSENT"
check "HIMMEL_REPO kept (hd)"    "$(jq -r '.env.HIMMEL_REPO' "$s")" "C:/h"

for h in "$sl" "$hr" "$lv" "$hd"; do
  n="$(basename "$h")"
  m="$td/missing-$n.json"
  bash "$h" "$m" >/dev/null 2>&1; check "$n absent -> rc0" "$?" "0"
  check "$n absent -> not created" "$([ -f "$m" ] && echo yes || echo no)" "no"
  k="$td/nokey-$n.json"; printf '%s' '{"permissions":{"allow":[]}}' > "$k"; kb="$(jq -S . "$k")"
  bash "$h" "$k" >/dev/null; check "$n absent-key idempotent" "$(jq -S . "$k")" "$kb"
  v="$td/bad-$n.json"; printf '%s' 'nope {' > "$v"
  if bash "$h" "$v" >/dev/null 2>&1; then echo "FAIL: $n didn't refuse invalid JSON"; fails=$((fails+1)); else echo "ok - $n refuses invalid JSON"; fi
  check "$n invalid unchanged" "$(cat "$v")" "nope {"
  printf '%s' '{"env":{"X":"1"}}' > "$td/real-$n.json"; ln -s "$td/real-$n.json" "$td/link-$n.json"
  err="$(bash "$h" "$td/link-$n.json" 2>&1 >/dev/null)"; rc=$?
  check "$n linked settings refused" "$([ "$rc" -ne 0 ] && echo refused || echo written)" "refused"
  check "$n linked settings: link kept" "$([ -L "$td/link-$n.json" ] && echo link || echo replaced)" "link"
  case "$err" in *"link to $td/real-$n.json"*"Run this step against"*"turn the link into a file"*) got=named ;; *) got="$err" ;; esac
  check "$n linked settings: target and both ways on are named" "$got" "named"
done

for t in "$hr:unwirehr:HIMMEL_REPO" "$lv:unwirelv:LUNA_VAULT_PATH" "$hd:unwirehd:HANDOVER_DIR"; do
  h="${t%%:*}"; rest="${t#*:}"; tag="${rest%%:*}"; key="${rest#*:}"; n="$(basename "$h")"
  s="$td/mode-$n.json"; jq -n --arg k "$key" '{env: {($k): "v", KEEP: "1"}}' > "$s"; chmod 640 "$s"
  printf 'keep' > "$td/victim-$n"; ln -s "$td/victim-$n" "$s.$tag.tmp"
  bash "$h" "$s" >/dev/null 2>&1
  check "$n keeps the mode" "$(stat -c %a "$s" 2>/dev/null || stat -f %Lp "$s")" "640"
  check "$n: a link at the old temp name is not written through" "$(cat "$td/victim-$n")" "keep"
  check "$n: a link at the old temp name does not stop the write" "$(jq -c .env "$s")" '{"KEEP":"1"}'
  s="$td/badenv-$n.json"; printf '%s' '{"env":"x"}' > "$s"
  out="$(bash "$h" "$s" 2>"$td/err-$n")"; rc=$?
  check "$n: a filter that fails is a failure, without a success line" "$([ "$rc" -ne 0 ] && echo failed || echo rc0):$out" "failed:"
  check "$n: a filter that fails leaves the file unchanged" "$(cat "$s")" '{"env":"x"}'
  check "$n: a filter that fails is reported as such" "$(grep -c "no usable JSON was produced for $s; the file is unchanged" "$td/err-$n")" "1"
done

s="$td/idem.json"
printf '%s' '{"statusLine":{"type":"command","command":"bash \"C:/h/scripts/statusline/bin/statusline.sh\""},"env":{"HIMMEL_REPO":"C:/h"}}' > "$s"
bash "$sl" "$s" >/dev/null; ba="$(cat "$s")"; bash "$sl" "$s" >/dev/null
check "statusline idempotent" "$(cat "$s")" "$ba"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }

#!/usr/bin/env bash
# Promise: a security fault that a maker published in something Himmel carries would stay unknown, or its issue would close while the fault is still there
# shellcheck disable=SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SCRIPT="$ROOT/scripts/ci/maker-advisories.py"
. "$ROOT/scripts/lib/prim.sh" || exit 1
W="$(tmpdir)" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
yes() { if eval "$2"; then echo "ok - $1"; else echo "FAIL - $1: rc=$rc"; cat "$W/out" "$W/writes"; fails=$((fails + 1)); fi; }

R="$W/repo"
HUD="$R/marketplace/plugins/claude-hud"
OLD=83e98cf000000000000000000000000000000000
NEW=932c5de9578b182f025b781665eb745c1b4cd6f0
mkdir -p "$W/bin" "$W/answers" "$R/scripts/upstreams" "$R/marketplace/.claude-plugin" "$HUD"
cat > "$W/bin/gh" <<'SH'
#!/usr/bin/env bash
words="$*"
if [ "$1" = api ]; then
  maker="${words#*repos/}"
  if [[ "$words" = */security-advisories\?state=published* ]]; then
    maker="${maker%%/security-advisories*}"
    file="$STAND/answers/${maker//\//_}"
    if [ -e "$file" ]; then cat "$file"; else echo '[[]]'; fi
    [ ! -e "$file.fails" ] || { echo "gh: private words (HTTP 403)" >&2; exit 1; }
  elif [[ "$words" = *"/git/trees/v0.14.1:skills/"*"?recursive=1" ]]; then cat "$STAND/tree"
  elif [[ "$words" = *"/commits/$OLD_COMMIT"* ]]; then echo '[{"commit": {"committer": {"date": "2026-07-01T00:00:00Z"}}}]'
  elif [[ "$words" = *"/commits/"* ]]; then echo '[{"commit": {"committer": {"date": "2026-12-20T00:00:00Z"}}}]'
  else exit 1; fi
  exit
fi
if [ "$1 $2" = "issue list" ]; then
  [[ "$words" = *"--app github-actions"* ]] && [ ! -e "$STAND/list-fails" ] && cat "$STAND/open"
  exit
fi
printf '%s|' "$@" >> "$STAND/writes"
echo >> "$STAND/writes"
[ "$1 $2" != "issue create" ] || printf '%s' "${!#}" > "$STAND/body"
SH
cat > "$W/bin/curl" <<'SH'
#!/usr/bin/env bash
[[ "$*" = --disable*"https://api.github.com/repos/jarrodwatts/claude-hud/security-advisories?state=published"* ]] && [ -e "$STAND/open-answer" ] && cat "$STAND/open-answer"
SH
chmod +x "$W/bin/gh" "$W/bin/curl"
export STAND="$W" OLD_COMMIT="$OLD" PATH="$W/bin:$PATH"
git -C "$R" init -q
carry() {
  jq -n --arg pin "$1" '{entries: [{name: "claude-hud", tracked_repo: "jarrodwatts/claude-hud", pinned_commit: $pin}]}' > "$R/scripts/upstreams.json"
  printf 'Source: `jarrodwatts/claude-hud` at %s\n' "$1" > "$HUD/VENDORED.md"
}
version() { jq -n --arg v "$1" '{"claude-hud": {upstream_repo: "jarrodwatts/claude-hud", synced_base: $v}}' > "$R/scripts/plugin-upstreams.json"; }
fault() { jq -nc --arg id "$1" --arg range "$2" --arg state "${3:-published}" --arg fixed "${4:-0.15.0}" '{ghsa_id: $id, state: $state, severity: "high", published_at: "2026-11-02T10:00:00Z", vulnerabilities: [{vulnerable_version_range: $range, patched_versions: $fixed}]}'; }
answer() { jq -sc '[.]' > "$W/answers/jarrodwatts_claude-hud"; }
both() { { fault GHSA-f7gq-pcm8-rxr4 '< 0.15.0'; fault GHSA-25hg-g83m-4w35 '>= 0.9.0, <= 0.14.1'; } | answer; }
ask() { : > "$W/writes"; python3 "$SCRIPT" "$R" > "$W/out" 2>&1; rc=$?; }
writes() { grep -c "^issue|$1" "$W/writes"; }
none_open() { echo '[]' > "$W/open"; }
still_open() { jq -n --rawfile body "$W/body" '[{number: 7, body: $body}]' > "$W/open"; }

echo '{"plugins": []}' > "$R/marketplace/.claude-plugin/marketplace.json"
echo '{"reads": []}' > "$R/scripts/upstreams/advisory-reads.json"
echo '{"holds": [{"name": "claude-hud", "reason": "held back"}]}' > "$R/scripts/upstreams/pin-holds.json"
none_open
both
carry "$OLD"
git -C "$R" add .

echo '{}' > "$R/scripts/plugin-upstreams.json"
ask
yes "a commit older than both advisories names both in one issue, held back or not" '[ "$rc" = 0 ] && [ "$(writes create)" = 1 ] && grep -q "^issue|create|.*|--label|maker-security|" "$W/writes" && grep -q "GHSA-f7gq-pcm8-rxr4.*please read" "$W/body" && grep -q "GHSA-25hg-g83m-4w35.*please read" "$W/body"'
still_open
ask
yes "the same answer leaves the open issue as it is" '[ "$rc" = 0 ] && [ ! -s "$W/writes" ]'
fault GHSA-f7gq-pcm8-rxr4 '< 0.15.0' | answer
ask
yes "another answer refreshes the same issue and opens no second one" '[ "$rc" = 0 ] && [ "$(writes edit.7)" = 1 ] && [ "$(writes create)" = 0 ]'
still_open
jq '.[0].body |= gsub("GHSA-25hg-g83m-4w35"; "")' "$W/open" > "$W/open.new"
mv "$W/open.new" "$W/open"
both
ask
yes "a fault the open issue does not name opens a fresh issue with all of them, then closes the old one" '[ "$rc" = 0 ] && [ "$(writes edit)" = 0 ] && [ "$(grep "^issue" "$W/writes" | cut -d"|" -f2 | paste -sd" " -)" = "create close" ] && [ "$(writes close.7)" = 1 ] && grep -q GHSA-25hg "$W/body" && grep -q GHSA-f7gq "$W/body"'
both
carry "$NEW"
ask
yes "a commit newer than both advisories names none and closes the issue" '[ "$rc" = 0 ] && ! grep -q GHSA "$W/out" && [ "$(writes close.7)" = 1 ]'

none_open
version v0.14.1
ask
yes "version 0.14.1 lies in both ranges" '[ "$rc" = 0 ] && [ "$(grep -c "^FAULT.*v0.14.1.*0.15.0.*yes$" "$W/out")" = 2 ]'
version v0.23.1
ask
yes "version 0.23.1 lies in none" '[ "$rc" = 0 ] && ! grep -q GHSA "$W/out" && [ ! -s "$W/writes" ]'
fault GHSA-f7gq-pcm8-rxr4 '0.1 and 0.2 @someone [x](http://y) www.example.com' published 'none yet' | answer
ask
yes "a range nobody can compare asks for a reader, mentions nobody and links nowhere" '[ "$rc" = 0 ] && grep -q "GHSA-f7gq-pcm8-rxr4.*please read" "$W/body" && ! grep -Eq "@|\[|\(http" "$W/body" && grep -q "\`[^\`]*www.example.com\`" "$W/body"'
fault GHSA-f7gq-pcm8-rxr4 '0.1 and 0.2' published '0.15.0 [Beta] and above' | answer
ask
yes "a fault repaired in an older version than ours raises nothing, also with an unreadable range" '[ "$rc" = 0 ] && ! grep -q "^FAULT" "$W/out" && [ ! -s "$W/writes" ]'
fault GHSA-f7gq-pcm8-rxr4 '0.1 and 0.2' published 'not repaired in 0.15.0' | answer
ask
yes "a text that only mentions a version quiets nothing" '[ "$rc" = 0 ] && grep -q "^FAULT.*GHSA-f7gq-pcm8-rxr4" "$W/out"'
fault GHSA-f7gq-pcm8-rxr4 '0.1 and 0.2' published '0.15.0 and above' | answer
version v0.14.9
ask
yes "and it speaks when we carry a version below the repaired one" '[ "$rc" = 0 ] && grep -q "^FAULT.*GHSA-f7gq-pcm8-rxr4" "$W/out"'
echo '{}' > "$R/scripts/plugin-upstreams.json"
echo 'HUD_VERSION="0.14.1"' > "$R/pins.sh"
jq '.entries[0] |= (del(.pinned_commit) + {installed_pin: {file: "pins.sh", template: "HUD_VERSION=\"{version}\""}})' "$R/scripts/upstreams.json" > "$W/upstreams"
mv "$W/upstreams" "$R/scripts/upstreams.json"
both
ask
yes "a tool without a recorded version is compared by the version the installer takes" '[ "$rc" = 0 ] && [ "$(grep -c "^FAULT: claude-hud .*0.14.1.*yes$" "$W/out")" = 2 ]'
carry "$NEW"
for pair in 'v2026.9.24|<= 0.23.3' 'v0.14.5|<= 0.14.x' 'v0.15.0-beta.1|< 0.15.0' '|< 0.15.0'; do
  version "${pair%%|*}"
  fault GHSA-f7gq-pcm8-rxr4 "${pair#*|}" | answer
  ask
  yes "version '${pair%%|*}' against '${pair#*|}' asks for a reader" '[ "$rc" = 0 ] && grep -q "^FAULT.*GHSA-f7gq-pcm8-rxr4.*please read$" "$W/out" && [ "$(writes create)" = 1 ]'
done
carry "$NEW"
echo '{}' > "$R/scripts/plugin-upstreams.json"
echo 'vendored_from=jarrodwatts/claude-hud@0.15.0-beta.1' > "$HUD/VENDORED.md"
fault GHSA-f7gq-pcm8-rxr4 '< 0.15.0' | answer
ask
yes "a beta in the note of a carried folder asks for a reader" '[ "$rc" = 0 ] && grep -q "^FAULT.*0.15.0-beta.1.*please read$" "$W/out"'
carry "$NEW"
version v0.23.1
fault GHSA-f7gq-pcm8-rxr4 '< 99' draft | answer
ask
yes "an unpublished report is never named" '[ "$rc" = 0 ] && ! grep -q GHSA "$W/out" "$W/writes"'

version v0.14.1
both
echo '{"reads": [{"advisory": "GHSA-f7gq-pcm8-rxr4", "reason": "that part is not carried", "carried": ["claude-hud", "marketplace/plugins/claude-hud/VENDORED.md"]}]}' > "$R/scripts/upstreams/advisory-reads.json"
ask
yes "an advisory that somebody read alerts no more, the other one still does" '[ "$rc" = 0 ] && grep -q "read before: GHSA-f7gq" "$W/out" && ! grep -q GHSA-f7gq "$W/body" && grep -q GHSA-25hg "$W/body"'
touch "$HUD/new.js"
git -C "$R" add .
ask
yes "a file more from that maker, and the same advisory alerts again" '[ "$rc" = 0 ] && grep -q "read before, but that list is not what we carry now: GHSA-f7gq" "$W/out" && grep -q GHSA-f7gq "$W/body"'
git -C "$R" rm -q --cached marketplace/plugins/claude-hud/new.js
rm "$HUD/new.js"
jq -n '{plugins: [{name: "hud-skill", source: {source: "git-subdir", url: "https://github.com/jarrodwatts/claude-hud.git", path: "skills/hud", ref: "v0.14.1"}}]}' > "$R/marketplace/.claude-plugin/marketplace.json"
echo '{"truncated": false, "tree": [{"type": "blob", "path": "SKILL.md"}]}' | jq -s . > "$W/tree"
jq '.reads[0].carried += ["hud-skill: skills/hud/SKILL.md"]' "$R/scripts/upstreams/advisory-reads.json" > "$W/reads"
mv "$W/reads" "$R/scripts/upstreams/advisory-reads.json"
ask
yes "a skill taken from the maker counts with its files" '[ "$rc" = 0 ] && grep -q "read before: GHSA-f7gq" "$W/out" && ! grep -q "^FAULT.*GHSA-f7gq" "$W/out"'
market="$R/marketplace/.claude-plugin/marketplace.json"
sed -i.hud 's|skills/hud|skills/other|' "$market"
ask
yes "the same file from another folder of the maker, and the advisory alerts again" '[ "$rc" = 0 ] && grep -q "^FAULT.*GHSA-f7gq" "$W/out"'
mv "$market.hud" "$market"
echo '{"truncated": false, "tree": [{"type": "blob", "path": "SKILL.md"}, {"type": "blob", "path": "run.py"}]}' | jq -s . > "$W/tree"
ask
yes "a file more in that skill, and the advisory alerts again" '[ "$rc" = 0 ] && grep -q "^FAULT.*GHSA-f7gq" "$W/out"'
echo no > "$W/tree"
ask
yes "files that GitHub does not list read not checked, and the advisory alerts" '[ "$rc" = 1 ] && grep -q "^not checked: jarrodwatts/claude-hud: GitHub does not list" "$W/out" && grep -q "^FAULT.*GHSA-f7gq" "$W/out"'
echo '{"plugins": []}' > "$R/marketplace/.claude-plugin/marketplace.json"
echo '{"reads": [{"advisory": "GHSA-f7gq-pcm8-rxr4", "reason": " ", "carried": ["claude-hud"]}]}' > "$R/scripts/upstreams/advisory-reads.json"
ask
yes "a row without a reason is an error" '[ "$rc" = 2 ] && [ ! -s "$W/writes" ]'
echo '{"reads": []}' > "$R/scripts/upstreams/advisory-reads.json"

still_open
touch "$W/answers/jarrodwatts_claude-hud.fails"
ask
yes "a failed answer reads not checked and closes nothing" '[ "$rc" = 1 ] && grep -q "^not checked: .*claude-hud" "$W/out" && [ ! -s "$W/writes" ]'
jq -c '.[0]' "$W/answers/jarrodwatts_claude-hud" > "$W/open-answer"
none_open
ask
yes "a maker that refuses the token is asked without one" '[ "$rc" = 0 ] && grep -q "without a token.*: HTTP 403$" "$W/out" && ! grep -q private "$W/out" && [ "$(grep -c "^FAULT" "$W/out")" = 2 ] && [ "$(writes create)" = 1 ]'
rm "$W/open-answer"
still_open
echo '[{"message": "no"}]' > "$W/answers/jarrodwatts_claude-hud"
rm "$W/answers/jarrodwatts_claude-hud.fails"
ask
yes "an answer of another shape reads not checked as well" '[ "$rc" = 1 ] && grep -q "^not checked: .*claude-hud" "$W/out" && [ ! -s "$W/writes" ]'
both
touch "$W/list-fails"
ask
yes "a failed read of the open issue writes nothing" '[ "$rc" = 1 ] && [ ! -s "$W/writes" ]'
rm "$W/list-fails"
echo 'Copied from somewhere.' > "$HUD/VENDORED.md"
ask
yes "a carried folder that names no maker is reported" '[ "$rc" = 1 ] && grep -q "^not checked: marketplace/plugins/claude-hud/VENDORED.md: names no maker" "$W/out"'
yes "with something not checked and nothing new, the same issue says so" '[ "$rc" = 1 ] && [ "$(writes edit.7)" = 1 ] && [ "$(writes create)" = 0 ] && grep -q "Not checked: marketplace" "$W/writes"'
row() { printf '| %s | high | https://github.com/%s/security/advisories/%s | 1.0 | `< 2` | `2` | yes |\n' "$1" "$2" "$3"; }
{ row other some/other GHSA-aaaa-bbbb-cccc; row claude-hud jarrodwatts/claude-hud GHSA-dddd-eeee-ffff; row marketplace/plugins/claude-hud old/maker GHSA-gggg-hhhh-jjjj; } > "$W/body"
still_open
jq '.entries += [{name: "other", tracked_repo: "some/other", pinned_commit: "1.0"}]' "$R/scripts/upstreams.json" > "$W/upstreams"
mv "$W/upstreams" "$R/scripts/upstreams.json"
touch "$W/answers/some_other" "$W/answers/some_other.fails"
ask
yes "a fresh issue keeps the faults of a maker and of a folder that were not checked" '[ "$rc" = 1 ] && [ "$(writes create)" = 1 ] && [ "$(writes close.7)" = 1 ] && grep -q "^| other | high | .*GHSA-aaaa-bbbb-cccc" "$W/body" && grep -q GHSA-gggg-hhhh-jjjj "$W/body" && grep -q GHSA-25hg "$W/body"'
yes "and drops the one of a maker that answered and names it no more" '! grep -q GHSA-dddd-eeee-ffff "$W/body"'

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all cases passed"

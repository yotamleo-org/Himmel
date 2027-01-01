#!/usr/bin/env bash
# test-install-fast-program.sh: an install also brings the fast program of the safety checks, and never stops or warns when it cannot.
# Promise: a new install would stay on the slow scripts, or would stop or warn because a download failed.

set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fails=0
check() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }

node_bin=$(command -v node)
export HIMMELCTL_BASH=bash
# shellcheck source=../../lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"
# shellcheck source=../../lib/prim.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/prim.sh"

work=$(tmpdir) || { echo "FAIL: no scratch folder" >&2; exit 1; }
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/cwd"; cd "$work/cwd" || exit 1
export HIMMELCTL_BIN_DIR="$work/isolated-bin"

stub="$work/stub"; mkdir -p "$stub"
link_hermetic_tool bash "$stub"; link_hermetic_tool jq "$stub"; link_hermetic_tool python3 "$stub"; link_hermetic_tool npm "$stub"
tpath="$stub:$(scrub_path "$PATH" graphify claude codex)"
cat > "$stub/claude" <<'CLAUDE'
#!/bin/sh
[ "$1" != --version ] || echo "99.0.0 (Claude Code)"
CLAUDE
cat > "$stub/curl" <<'CURL'
#!/bin/sh
echo asked >> "$ASKED"
while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
[ -n "$SERVED" ] || { echo "curl: (6) no network" >&2; exit 6; }
cat "$SERVED" > "$out"
CURL
chmod +x "$stub/curl" "$stub/claude"
export ASKED="$work/asked"

fixture="$work/fixture"; mkdir -p "$fixture/scripts/himmel" "$fixture/scripts/hooks/lib" "$fixture/scripts/lib"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture/scripts/adopt.sh"
cp "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"
chmod +x "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"
cp "$repo_root/scripts/himmel/phase-program.sh" "$fixture/scripts/himmel/"
cp "$repo_root/scripts/lib/release-check.sh" "$fixture/scripts/lib/"
echo "the program" > "$work/program"
if command -v sha256sum >/dev/null 2>&1; then sum=$(sha256sum < "$work/program"); else sum=$(shasum -a 256 < "$work/program"); fi
sum=${sum%% *}
{
  echo '# shellcheck shell=bash'
  echo "export PHASE_PIN_PROGRAM=$sum"
  for system in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do echo "export PHASE_PIN_PROGRAM_$system=$sum"; done
  echo "export PHASE_PIN_WRAPPER=$sum"
  echo "export PHASE_PIN_ENTRY='shell-chain $sum $sum'"
} > "$fixture/scripts/hooks/lib/phase-pin.sh"
git -C "$fixture" init -q -b main
git -C "$fixture" -c user.name=t -c user.email=t@invalid add -A
git -C "$fixture" -c user.name=t -c user.email=t@invalid commit -q -m first
git -C "$fixture" update-ref refs/remotes/origin/main HEAD

printf '{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable"}\n' > "$work/profile.json"
install() {
  local home="$work/$1" served="$2"; shift 2
  : > "$ASKED"; mkdir -p "$home"
  out=$(PATH="$tpath" HOME="$home" SERVED="$served" HIMMELCTL_CACHE_DIR="$home.cache" \
    HIMMEL_LUNA_CONFIG_PATH="$home.cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 HIMMELCTL_REPO_ROOT="$fixture" \
    "$node_bin" "$wizard" install --from-profile "$work/profile.json" "$@" </dev/null 2>&1); rc=$?
  placed=$(cat "$home/.himmel/phase/himmel" 2>/dev/null) || placed=nothing
  named=$(grep -ciE 'fast program|phase program|curl' <<< "$out")
  asked=$(wc -l < "$ASKED" | tr -d ' ')
}

install h1 "$work/program"
check "an install places the program" "$rc $placed $named" "0 the program 1"
install h2 ""
check "no network: the install ends well, without a word about it" "$rc $placed $named $asked" "0 nothing 0 1"
install h3 "$work/program" --dry-run
check "a preview asks for nothing and places nothing" "$rc $placed $asked $([ -e "$work/h3/.himmel/phase" ] && echo folder || echo none)" "0 nothing 0 none"
pin="$fixture/scripts/hooks/lib/phase-pin.sh"
system=$(uname -sm | tr '[:upper:] ' '[:lower:]_' | sed -e 's/x86_64$/amd64/' -e 's/aarch64$/arm64/')
grep -v "PHASE_PIN_PROGRAM_$system=" "$pin" > "$work/pin"
check "the pin file had a line for this computer" "$(($(wc -l < "$pin") - $(wc -l < "$work/pin")))" "1"
cat "$work/pin" > "$pin"
git -C "$fixture" -c user.name=t -c user.email=t@invalid commit -q -a -m second
git -C "$fixture" update-ref refs/remotes/origin/main HEAD
install h5 "$work/program"
check "no program for this computer: the install ends well, without a word about it" "$rc $placed $named $asked" "0 nothing 0 0"
mv "$fixture/.git" "$work/git-away"
# shellcheck disable=SC2016
echo 'echo started >> "$ASKED"' > "$fixture/scripts/himmel/phase-program.sh"
install h4 "$work/program"
check "an install without a git folder: the step is not even started" "$rc $placed $asked" "0 nothing 0"

[ "$fails" -eq 0 ] || exit 1
echo "ok: all"

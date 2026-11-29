#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016 # cond && ok || bad: ok and bad always return 0; the snippets hold literal $ variables
# test-minerva-scripts-resolution.sh — minerva SKILL.md carries one himmel
# resolver block at three sites (Mode, the critic seal, Terminal), each followed
# by its own line. The block takes the himmel checkout from HIMMEL_REPO only and
# stops with a setup hint when it is unset, empty, relative or not a himmel clone.
# This test EXTRACTS each site's text from SKILL.md (single source of truth, so
# the test cannot drift from the prose) and runs it, with stdout, stderr and rc
# captured apart. Needs git. Mirrors test-himmel-update-cmd-resolution.sh.
set -u
unset CLAUDE_PLUGIN_ROOT HIMMEL_REPO 2>/dev/null || true
here="$(cd "$(dirname "$0")" && pwd)"
skill="$here/../skills/minerva/SKILL.md"
[ -f "$skill" ] || { echo "FATAL: $skill not found"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "FATAL: git required for the unset-in-repo case"; exit 2; }
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has(){ case "$3" in *"$2"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] lacks [$2]"; fails=$((fails+1)) ;; esac; }

site_text(){ awk -v n="$1" '
  /# >>> himmel resolver/ { c++; if (c == n) f = 1 }
  f && g { print; exit }
  f { print }
  f && /# <<< himmel resolver/ { g = 1 }' "$skill"; }
block_of(){ site_text "$1" | sed '$d'; }
last_of(){ site_text "$1" | tail -n 1; }

for n in 1 2 3; do
  [ -n "$(site_text "$n")" ] || { echo "FATAL: could not extract resolver site $n from $skill"; exit 2; }
done

td="$(mktemp -d)"
trap 'rm -rf "$td"' EXIT
mk_scripts(){ mkdir -p "$1"; : > "$1/autonomy-mode.sh"; }            # the S sentinel
mk_repo(){ mkdir -p "$1/scripts/lib"; : > "$1/scripts/lib/initiative-workers.sh"; mk_scripts "$1/marketplace/plugins/himmel-ops/scripts"; }

run_in(){
  local sh="$1" cwd="$2" text="$3"; shift 3
  ( cd "$cwd" && env "$@" "$sh" ${ZSHFLAGS:+-f} -c "$text" ) >"$td/out" 2>"$td/err"; rc=$?
  out="$(cat "$td/out")"; err="$(cat "$td/err")"
}
run_s(){ local sh="$1" cwd="$2" n="$3"; shift 3; run_in "$sh" "$cwd" "$(block_of "$n")"$'\n''printf "%s" "$S"' "$@"; }

outside="$td/outside"; mkdir -p "$outside"
none="$td/none"; mkdir -p "$none"
repo="$td/repo"; mk_repo "$repo"
rscripts="$repo/marketplace/plugins/himmel-ops/scripts"
homefx="$td/homefx"; mk_repo "$homefx/Documents/github/himmel"
gitrepo="$td/gitrepo"; git init -q "$gitrepo"; mk_repo "$gitrepo"

# site-lines: the line after each end marker, in order Mode, seal, Terminal.
check "site-lines: Mode line" 'bash "$S/autonomy-mode.sh" 2>/dev/null || echo interactive' "$(last_of 1)"
check "site-lines: seal line" 'echo "$R"' "$(last_of 2)"
check "site-lines: Terminal line" 'bash "$S/workers.sh" 2>/dev/null || true' "$(last_of 3)"
[ "$(last_of 1)" != "$(last_of 2)" ] && [ "$(last_of 2)" != "$(last_of 3)" ] && [ "$(last_of 1)" != "$(last_of 3)" ] \
  && echo "ok - site-lines: the three site lines are distinct" || { echo "FAIL - site-lines: the three site lines are distinct"; fails=$((fails+1)); }

# set-temp (D2): HIMMEL_REPO = a fixture checkout, CLAUDE_PLUGIN_ROOT unset.
for n in 1 2 3; do
  run_s bash "$outside" "$n" HOME="$none" HIMMEL_REPO="$repo"
  check "set-temp: site $n rc 0" "0" "$rc"
  check "set-temp: site $n S is the fixture scripts dir" "$rscripts" "$out"
  check "set-temp: site $n stderr empty" "" "$err"
  run_in bash "$outside" "$(site_text "$n")" HOME="$none" HIMMEL_REPO="$repo"
  check "set-temp: site $n literal text rc 0" "0" "$rc"
done
run_in bash "$outside" "$(site_text 2)" HOME="$none" HIMMEL_REPO="$repo"
check "set-temp (D2): the seal site prints the path" "$repo" "$out"

for n in 1 2 3; do
  run_s bash "$outside" "$n" HOME="$none" HIMMEL_REPO="$repo/"
  check "set-slash: site $n S is the same" "$rscripts" "$out"
done
run_in bash "$outside" "$(site_text 2)" HOME="$none" HIMMEL_REPO="$repo/"
check "set-slash: the seal site prints the path without the slash" "$repo" "$out"

# stops: rc 1, the hint on stderr, nothing on stdout.
stops(){
  local name="$1" cwd="$2"; shift 2
  local n
  for n in 1 2 3; do
    run_in bash "$cwd" "$(site_text "$n")" "$@"
    check "$name: site $n rc 1" "1" "$rc"
    has "$name: site $n stderr has the hint" "minerva: HIMMEL_REPO is unset" "$err"
    check "$name: site $n stdout empty" "" "$out"
  done
}
# unset and empty (D3): HOME holds Documents/github/himmel, which is never taken.
stops unset "$outside" HOME="$homefx"
stops empty "$outside" HOME="$homefx" HIMMEL_REPO=
# unset-in-repo: the cwd sits inside a himmel checkout, which is never taken.
stops unset-in-repo "$gitrepo" HOME="$homefx"
# invalid: a missing dir. relative: a bare relative name of a fixture checkout.
stops invalid "$outside" HOME="$homefx" HIMMEL_REPO="$td/missing"
stops relative "$td" HOME="$homefx" HIMMEL_REPO="repo"
# cpr-no-anchor: a valid CLAUDE_PLUGIN_ROOT alone does not stand in for HIMMEL_REPO.
cpr="$td/cpr"; mk_scripts "$cpr/scripts"
stops cpr-no-anchor "$outside" HOME="$homefx" CLAUDE_PLUGIN_ROOT="$cpr"
stops cpr-no-anchor-empty "$outside" HOME="$homefx" CLAUDE_PLUGIN_ROOT="$cpr" HIMMEL_REPO=

# cpr-wins (I4): a valid CLAUDE_PLUGIN_ROOT and a valid HIMMEL_REPO: the plugin's scripts dir.
for n in 1 2 3; do
  run_s bash "$outside" "$n" HOME="$none" HIMMEL_REPO="$repo" CLAUDE_PLUGIN_ROOT="$cpr"
  check "cpr-wins: site $n S is the plugin's scripts dir" "$cpr/scripts" "$out"
done
# cpr-invalid: a CLAUDE_PLUGIN_ROOT without autonomy-mode.sh falls to R's copy.
badcpr="$td/badcpr"; mkdir -p "$badcpr/scripts"
for n in 1 2 3; do
  run_s bash "$outside" "$n" HOME="$none" HIMMEL_REPO="$repo" CLAUDE_PLUGIN_ROOT="$badcpr"
  check "cpr-invalid: site $n S is R's scripts dir" "$rscripts" "$out"
done

# codex-cache-only: only the Codex plugin cache holds scripts: the block stops.
cache_home="$td/cachehome"; mk_scripts "$cache_home/.codex/plugins/cache/himmel/himmel-ops/9.9.9/scripts"
stops codex-cache-only "$outside" HOME="$cache_home"

# parity (I2): exactly three copies, byte-identical.
markers="$(grep -c '# >>> himmel resolver' "$skill")"
check "parity: exactly three resolver copies" "3" "$markers"
check "parity: copy 1 = copy 2" "$(block_of 1)" "$(block_of 2)"
check "parity: copy 2 = copy 3" "$(block_of 2)" "$(block_of 3)"

# zsh: the Claude Code Bash tool runs the user's shell; set-temp and unset again under zsh.
if command -v zsh >/dev/null 2>&1; then
  ZSHFLAGS=1
  for n in 1 2 3; do
    run_s zsh "$outside" "$n" HOME="$none" HIMMEL_REPO="$repo"
    check "zsh: set-temp site $n S" "$rscripts" "$out"
    run_in zsh "$outside" "$(site_text "$n")" HOME="$homefx"
    check "zsh: unset site $n rc 1" "1" "$rc"
    has "zsh: unset site $n hint" "minerva: HIMMEL_REPO is unset" "$err"
    check "zsh: unset site $n stdout empty" "" "$out"
  done
  ZSHFLAGS=
elif [ "${CI:-}" = true ]; then
  echo "FAIL - zsh: zsh is absent under CI=true"; fails=$((fails+1))
else
  echo "note - zsh absent, zsh case skipped"
fi

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }

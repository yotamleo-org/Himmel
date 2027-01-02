#!/usr/bin/env bash
# Run the standalone preflight against a private tree. Other suites may need
# the checkout's Jira build even while we simulate a missing build.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
preflight="$repo_root/scripts/preflight-adopter.sh"
lib="$repo_root/scripts/lib/preflight-adopter.sh"
adopt="$repo_root/scripts/adopt.sh"
[ -f "$preflight" ] || { echo "FAIL: $preflight not found" >&2; exit 1; }
[ -f "$lib" ]       || { echo "FAIL: $lib not found" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

work=$(mktemp -d) || fail "cannot create the preflight fixture"
work=$(cd "$work" && pwd -P) || fail "cannot locate the preflight fixture"
trap 'rm -rf "$work"' EXIT

tree="$work/tree"; mkdir -p "$tree/scripts/lib"
cp "$preflight" "$tree/scripts/"
cp "$lib" "$tree/scripts/lib/"
mkdir -p "$tree/scripts/setup"; cp "$repo_root/scripts/setup/ensure-tools.sh" "$tree/scripts/setup/"
preflight="$tree/scripts/preflight-adopter.sh"
jira_dist="$tree/scripts/jira/dist"
jira_node_modules="$tree/scripts/jira/node_modules"

export HOME="$work/home"; mkdir -p "$HOME"
unset TRACKER JIRA_PROJECT_KEY

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

mkdir -p "$work/bin"
for _tool in bash dirname sed git; do
  link_hermetic_tool "$_tool"
done
tool_free_path=$(scrub_path "$PATH" uv pipx node npm bun)
PATH="$work/bin" command -v bash >/dev/null 2>&1 \
  || fail "hermetic stub dir must provide bash even if every scrubbed dir is removed"

c1bin="$work/c1bin"; mkdir -p "$c1bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c1bin/uv"; chmod +x "$c1bin/uv"
mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$c1bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "clean env: expected exit 0, got $rc"
grepq "$out" '0 warnings' || fail "clean env: missing '0 warnings' summary (got: $out)"
if grepq "$out" 'WARN:'; then fail "clean env: unexpected WARN line (got: $out)"; fi
echo "ok: standalone clean env reports 0 warnings, exit 0"

c0bin="$work/c0bin"; mkdir -p "$c0bin" "$jira_dist" "$jira_node_modules"; : > "$jira_dist/index.js"
for _tool in uv apt-get; do printf '#!/usr/bin/env bash\nexit 0\n' > "$c0bin/$_tool"; chmod +x "$c0bin/$_tool"; done
printf '#!/usr/bin/env bash\necho Linux\n' > "$c0bin/uname"; chmod +x "$c0bin/uname"
out=$(PATH="$c0bin:$work/bin" bash "$preflight" --strict 2>&1); rc=$?
[ "$rc" -eq 0 ] || fail "wanted programs: --strict must still exit 0, got $rc (got: $out)"
grepq "$out" -F 'some jobs want them: ffmpeg rg fd shellcheck timeout' || fail "wanted programs: not named (got: $out)"
grepq "$out" -F 'sudo apt-get install -y ffmpeg ripgrep fd-find shellcheck coreutils' || fail "wanted programs: no install command (got: $out)"
for _tool in ffmpeg rg fd shellcheck; do printf '#!/usr/bin/env bash\nexit 0\n' > "$c0bin/$_tool"; chmod +x "$c0bin/$_tool"; done
printf '#!/usr/bin/env bash\necho "timeout (GNU coreutils) 9.4"\n' > "$c0bin/timeout"; chmod +x "$c0bin/timeout"
out=$(PATH="$c0bin:$work/bin" bash "$preflight" 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
if grepq "$out" 'some jobs want them'; then fail "wanted programs: named although present (got: $out)"; fi
echo "ok: programs some jobs want are named with one install command, and do not count as a warning"

c2bin="$work/c2bin"; mkdir -p "$c2bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c2bin/pipx"; chmod +x "$c2bin/pipx"
mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$c2bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "pipx-only: expected exit 0, got $rc"
grepq "$out" '0 warnings' || fail "pipx-only: missing '0 warnings' summary (got: $out)"
if grepq "$out" 'WARN:'; then fail "pipx-only: unexpected WARN line (got: $out)"; fi
echo "ok: pipx present (uv absent) reports 0 warnings, exit 0"

mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "uv/pipx gap: non-strict should exit 0, got $rc"
grepq "$out" "neither 'uv' nor 'pipx' found" || fail "uv/pipx gap: missing WARN text (got: $out)"
grepq "$out" 'warning(s)' || fail "uv/pipx gap: missing warning-count summary (got: $out)"
echo "ok: uv+pipx absent WARNs and exits 0 (non-strict)"

mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$work/bin:$tool_free_path" bash "$preflight" --no-vault 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "--no-vault: expected exit 0, got $rc"
if grepq "$out" "neither 'uv' nor 'pipx' found"; then fail "--no-vault: uv/pipx WARN must not fire for vault=none (got: $out)"; fi
grepq "$out" '0 warnings' || fail "--no-vault: missing '0 warnings' summary (got: $out)"
echo "ok: --no-vault suppresses the uv/pipx WARN"

c4bin="$work/c4bin"; mkdir -p "$c4bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c4bin/uv";   chmod +x "$c4bin/uv"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c4bin/node"; chmod +x "$c4bin/node"
mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$c4bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "node-without-npm: non-strict should exit 0, got $rc"
grepq "$out" "'node' found but 'npm' is missing" || fail "node-without-npm: missing WARN text (got: $out)"
echo "ok: node-without-npm WARNs and exits 0 (non-strict)"

c5bin="$work/c5bin"; mkdir -p "$c5bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c5bin/uv"; chmod +x "$c5bin/uv"
out=$(TRACKER=jira JIRA_PROJECT_KEY=ABC PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
[ "$rc" -eq 0 ] || fail "jira-dist gap: non-strict should exit 0, got $rc"
grepq "$out" 'scripts/jira/dist/index.js not built' || fail "jira-dist gap: missing WARN text (got: $out)"
echo "ok: jira dist+node_modules absent WARNs and exits 0 (non-strict) when Jira is the tracker"

out=$(PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
[ "$rc" -eq 0 ] || fail "starter jira-dist: expected exit 0, got $rc"
if grepq "$out" 'not built'; then fail "starter: the Jira not-built warning must not print without a Jira tracker (got: $out)"; fi
grepq "$out" '0 warnings' || fail "starter: missing '0 warnings' summary (got: $out)"
out=$(TRACKER=none JIRA_PROJECT_KEY=ABC PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1)
if grepq "$out" 'not built'; then fail "TRACKER=none must silence the Jira warning even with a project key (got: $out)"; fi
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=himmel.tracker GIT_CONFIG_VALUE_0=local JIRA_PROJECT_KEY=ABC PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1)
if grepq "$out" 'not built'; then fail "git config himmel.tracker=local must silence the Jira warning even with a project key (got: $out)"; fi
out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=himmel.tracker GIT_CONFIG_VALUE_0=jira JIRA_PROJECT_KEY=ABC PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1)
grepq "$out" 'scripts/jira/dist/index.js not built' || fail "git config himmel.tracker=jira must keep the Jira warning (got: $out)"
echo "ok: no Jira tracker -> no Jira not-built warning (E-02)"

mkdir -p "$HOME/.himmel"; printf 'TRACKER=jira\nJIRA_PROJECT_KEY=ABC\n' > "$HOME/.himmel/himmel.conf"
out=$(PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1)
grepq "$out" 'scripts/jira/dist/index.js not built' || fail "himmel.conf TRACKER=jira must keep the Jira warning (got: $out)"
rm -f "$HOME/.himmel/himmel.conf"
out=$(JIRA_PROJECT_KEY=ABC PATH="$c5bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1)
grepq "$out" 'scripts/jira/dist/index.js not built' || fail "JIRA_PROJECT_KEY alone must keep the Jira warning (got: $out)"
echo "ok: Jira configured -> the not-built warning stays (E-02, operator profile)"

c6bin="$work/c6bin"; mkdir -p "$c6bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c6bin/uv"; chmod +x "$c6bin/uv"
set +e
out=$(TRACKER=jira JIRA_PROJECT_KEY=ABC PATH="$c6bin:$work/bin:$tool_free_path" bash "$preflight" --strict 2>&1); rc=$?
set -e
[ "$rc" -eq 1 ] || fail "--strict with a WARN present should exit 1, got $rc"
grepq "$out" 'Re-run with --strict' || true
echo "ok: --strict exits 1 when any WARN is present"

c7bin="$work/c7bin"; mkdir -p "$c7bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c7bin/uv"; chmod +x "$c7bin/uv"
mkdir -p "$jira_dist"; : > "$jira_dist/index.js"
mkdir -p "$jira_node_modules"
out=$(PATH="$c7bin:$work/bin:$tool_free_path" bash "$preflight" --strict 2>&1); rc=$?
rm -rf "$jira_dist" "$jira_node_modules"
[ "$rc" -eq 0 ] || fail "--strict with a clean env should exit 0, got $rc"
grepq "$out" '0 warnings' || fail "--strict clean env: missing '0 warnings' summary (got: $out)"
echo "ok: --strict exits 0 on a fully clean env"

grep -q 'lib/preflight-adopter\.sh' "$adopt" \
  || fail "structural: adopt.sh does not source scripts/lib/preflight-adopter.sh"
for fn in preflight_check_uv_pipx preflight_check_npm_invocable preflight_check_jira_dist; do
  grep -q "$fn" "$adopt" \
    || fail "structural: adopt.sh's require_tools() does not call $fn (shared lib function)"
done
if grep -q "neither 'uv' nor 'pipx' found" "$adopt"; then
  fail "structural: adopt.sh duplicates the uv/pipx warn text instead of reusing the shared lib"
fi
echo "ok: adopt.sh's require_tools() calls the shared preflight-adopter.sh lib functions (no duplicated logic)"

out=$(bash -c 'unset HIMMEL_ROOT; source "'"$lib"'"; preflight_check_jira_dist; echo "rc=$?"' 2>&1)
grepq "$out" 'HIMMEL_ROOT not set' || fail "F2: missing HIMMEL_ROOT-unset WARN text (got: $out)"
grepq "$out" 'rc=1' || fail "F2: preflight_check_jira_dist should return 1 when HIMMEL_ROOT unset (got: $out)"
echo "ok: preflight_check_jira_dist WARNs + returns 1 when HIMMEL_ROOT is unset (F2)"

mac="$work/mac"; mkdir -p "$mac/bin" "$mac/apple/usr/bin"
printf '#!/bin/sh\necho Darwin\n' > "$mac/bin/uname"
cat > "$mac/bin/xcode-select" <<'E'
#!/bin/sh
[ -n "$APPLE" ] && echo "$APPLE"
E
chmod +x "$mac/bin/uname" "$mac/bin/xcode-select"
for _tool in git python3; do ln -s "/usr/bin/$_tool" "$mac/apple/usr/bin/$_tool"; done
have() { PATH="$mac/bin:/usr/bin:/bin" APPLE="$1" bash -c '. "$1"; preflight_have "$2"' _ "$lib" "$2"; }
for _tool in git python3; do
  for _folder in "" "$mac/gone"; do
    if have "$_folder" "$_tool"; then fail "a Mac without Apple's tools (folder '$_folder'): $_tool must count as missing"; fi
  done
  have "$mac/apple" "$_tool" || fail "a Mac with Apple's tools: $_tool must count as there"
done
have "" bash || fail "a Mac without Apple's tools: bash must count as there"
printf '#!/bin/sh\nexit 0\n' > "$mac/bin/git"; chmod +x "$mac/bin/git"
have "" git || fail "a Mac with a git of its own: it must count as there"
echo "ok: Apple's git and python3 count only with Apple's developer tools"

if [ "${PREFLIGHT_SUITE_INNER:-}" != 1 ]; then
  # shellcheck source=lib/git-clean.sh
  # shellcheck disable=SC1091
  . "$repo_root/scripts/lib/git-clean.sh"
  fake="$work/fake"; mkdir -p "$fake/scripts/lib" "$fake/scripts/jira/dist" "$fake/scripts/jira/node_modules"
  cp "$repo_root/scripts/test-preflight-adopter.sh" "$repo_root/scripts/preflight-adopter.sh" "$adopt" "$fake/scripts/"
  cp "$lib" "$repo_root/scripts/lib/hermetic-path.sh" "$repo_root/scripts/lib/git-clean.sh" "$fake/scripts/lib/"
  mkdir -p "$fake/scripts/setup"; cp "$repo_root/scripts/setup/ensure-tools.sh" "$fake/scripts/setup/"
  echo keep > "$fake/scripts/jira/dist/index.js"
  echo keep > "$fake/scripts/jira/node_modules/keep"
  printf '[ -s "%s" ] && [ -s "%s" ] || : > "%s"\n' "$fake/scripts/jira/dist/index.js" \
    "$fake/scripts/jira/node_modules/keep" "$work/moved" >> "$fake/scripts/lib/preflight-adopter.sh"
  git_clean -C "$fake" init -q
  ( cd "$fake" && git_env_scrub && PREFLIGHT_SUITE_INNER=1 TMPDIR="$work" bash scripts/test-preflight-adopter.sh ) > "$work/inner.log" 2>&1 \
    || fail "untouched folders: the inner run failed: $(cat "$work/inner.log")"
  [ ! -e "$work/moved" ] || fail "untouched folders: the checkout's jira folders were moved during the run"
  [ -s "$fake/scripts/jira/dist/index.js" ] && [ -s "$fake/scripts/jira/node_modules/keep" ] \
    || fail "untouched folders: the checkout's jira folders are changed after the run"
  echo "ok: the checkout's jira folders are untouched during and after a run"
fi

echo "PASS"

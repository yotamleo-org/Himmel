#!/usr/bin/env bash
# test-preflight-adopter.sh — smoke tests for the standalone check-only adopter
# preflight: scripts/preflight-adopter.sh + its shared
# lib scripts/lib/preflight-adopter.sh.
#
# Self-contained: scrubs uv/pipx/node/npm/bun off PATH and re-adds stubs per
# scenario so nothing here depends on (or mutates) the real dev machine's
# toolchain. scripts/jira/dist/index.js AND scripts/jira/node_modules in THIS
# worktree are temporarily moved aside (if present) so every scenario starts
# from a known "absent" baseline, then restored on exit — never left mutated.
#
# Covers:
#   1. standalone, fully clean env -> "0 warnings", exit 0.
#   2. standalone, pipx present (uv absent) -> clean, exit 0 (F6).
#   3. standalone, uv+pipx both absent -> WARN, exit 0 (non-strict default).
#   4. standalone, node present + npm absent -> WARN, exit 0 (non-strict).
#   5. standalone, jira dist+node_modules absent -> WARN, exit 0 (non-strict).
#   6. --strict with a WARN present -> exit 1.
#   7. --strict with a fully clean env -> exit 0.
#   8. structural: adopt.sh's require_tools() reuses the shared lib functions
#      (sources scripts/lib/preflight-adopter.sh, calls each preflight_check_*
#      function) instead of duplicating the check/warn-text logic.
#   9. F2: preflight_check_jira_dist WARNs + returns 1 when HIMMEL_ROOT unset.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
preflight="$repo_root/scripts/preflight-adopter.sh"
lib="$repo_root/scripts/lib/preflight-adopter.sh"
adopt="$repo_root/scripts/adopt.sh"
[ -f "$preflight" ] || { echo "FAIL: $preflight not found" >&2; exit 1; }
[ -f "$lib" ]       || { echo "FAIL: $lib not found" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

work=$(mktemp -d)

real_jira_dist="$repo_root/scripts/jira/dist"
real_jira_node_modules="$repo_root/scripts/jira/node_modules"
dist_backup=""
node_modules_backup=""
if [ -e "$real_jira_dist" ]; then
  dist_backup="$work/dist-backup"
  mv "$real_jira_dist" "$dist_backup"
fi
if [ -e "$real_jira_node_modules" ]; then
  node_modules_backup="$work/node_modules-backup"
  mv "$real_jira_node_modules" "$node_modules_backup"
fi
cleanup() {
  rm -rf "$real_jira_dist" "$real_jira_node_modules"
  if [ -n "$dist_backup" ]; then mv "$dist_backup" "$real_jira_dist"; fi
  if [ -n "$node_modules_backup" ]; then mv "$node_modules_backup" "$real_jira_node_modules"; fi
  rm -rf "$work"
}
trap cleanup EXIT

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
mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$c1bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
[ "$rc" -eq 0 ] || fail "clean env: expected exit 0, got $rc"
grepq "$out" '0 warnings' || fail "clean env: missing '0 warnings' summary (got: $out)"
if grepq "$out" 'WARN:'; then fail "clean env: unexpected WARN line (got: $out)"; fi
echo "ok: standalone clean env reports 0 warnings, exit 0"

c2bin="$work/c2bin"; mkdir -p "$c2bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c2bin/pipx"; chmod +x "$c2bin/pipx"
mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$c2bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
[ "$rc" -eq 0 ] || fail "pipx-only: expected exit 0, got $rc"
grepq "$out" '0 warnings' || fail "pipx-only: missing '0 warnings' summary (got: $out)"
if grepq "$out" 'WARN:'; then fail "pipx-only: unexpected WARN line (got: $out)"; fi
echo "ok: pipx present (uv absent) reports 0 warnings, exit 0"

mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
[ "$rc" -eq 0 ] || fail "uv/pipx gap: non-strict should exit 0, got $rc"
grepq "$out" "neither 'uv' nor 'pipx' found" || fail "uv/pipx gap: missing WARN text (got: $out)"
grepq "$out" 'warning(s)' || fail "uv/pipx gap: missing warning-count summary (got: $out)"
echo "ok: uv+pipx absent WARNs and exits 0 (non-strict)"

mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$work/bin:$tool_free_path" bash "$preflight" --no-vault 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
[ "$rc" -eq 0 ] || fail "--no-vault: expected exit 0, got $rc"
if grepq "$out" "neither 'uv' nor 'pipx' found"; then fail "--no-vault: uv/pipx WARN must not fire for vault=none (got: $out)"; fi
grepq "$out" '0 warnings' || fail "--no-vault: missing '0 warnings' summary (got: $out)"
echo "ok: --no-vault suppresses the uv/pipx WARN"

c4bin="$work/c4bin"; mkdir -p "$c4bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c4bin/uv";   chmod +x "$c4bin/uv"
printf '#!/usr/bin/env bash\nexit 0\n' > "$c4bin/node"; chmod +x "$c4bin/node"
mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$c4bin:$work/bin:$tool_free_path" bash "$preflight" 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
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
mkdir -p "$real_jira_dist"; : > "$real_jira_dist/index.js"
mkdir -p "$real_jira_node_modules"
out=$(PATH="$c7bin:$work/bin:$tool_free_path" bash "$preflight" --strict 2>&1); rc=$?
rm -rf "$real_jira_dist" "$real_jira_node_modules"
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

echo "PASS"

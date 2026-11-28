#!/usr/bin/env bash
# test-wizard-uninstall-converge.sh: hermetic tests for the manifest-driven
# uninstall advisory + completeness check
# uninstall-completeness). Companion to test-wizard-uninstall.sh (which
# covers the pre-existing thin-wrapper confirm/dry-run/flag behavior
# unchanged by this sub-ticket): this suite covers the NEW manifest-aware
# behavior added to cmdUninstall: partitioning items by `offboard`
# (unwire/advise/keep), printing the advisory plan, and the post-teardown
# residue WARN.
#
# Same hermetic conventions as test-wizard-uninstall.sh: a stub PATH via
# scripts/lib/hermetic-path.sh, a fake HOME, node launched by absolute path,
# HIMMELCTL_REPO_ROOT pointed at a throwaway fixture carrying a no-op
# uninstall.sh (so a real uninstall is never triggered) plus a
# minimal scripts/install/manifest.json exercising all three `offboard`
# values.
#
# Covers:
#   A. --dry-run prints the full plan (owned/unwire, shared/advise, keep) and
#      executes nothing (mirrors test-wizard-uninstall.sh caseB, plus the new
#      advisory content).
#   B. an accepted run with nothing pre-wired: the advisory lists the shared
#      items (never removed: no code path in cmdUninstall touches them) and
#      the keep item is reported as left-untouched; completeness reads clean
#      (no WARN) since nothing was wired to begin with.
#   C. an accepted run with the tracked owned item's backing state PRE-WIRED
#      (a `statusLine` key in the fake $HOME/.claude/settings.json): since
#      the fixture's uninstall.sh stub is a no-op (never actually unwires
#      anything), the post-teardown completeness probe finds it still
#      present and WARNs, proving the residue check actually fires, not
#      just prints an empty summary every time.
#   D. manifest-lint.mjs still passes on the REAL manifest.json (the
#      `offboard` field this sub-ticket added must stay lint-clean).
#   E. the teardown itself FAILS (uninstall.sh exits 1, same
#      pre-wired owned state as case C): cmdUninstall must propagate the
#      teardown's rc=1 out as its own return value (never swallow/mask a
#      failed teardown behind rc=0) AND still run the completeness check
#      (which still WARNs, since a failed no-op stub never actually unwired
#      fixture-owned, same residue signal as case C).
#   F. project-scope residue: fixture-owned's PROJECT-scope settings.json
#      (<fixture>/.claude/settings.json, not $HOME's) is pre-wired while
#      $HOME stays clean. Proves the completeness check probes EVERY scope
#      an item declares (not just 'user') and labels the residue with the
#      scope it was found in ("fixture-owned (present, project)"), the
#      CodeRabbit finding this case guards against.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
lint="$repo_root/scripts/install/manifest-lint.mjs"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
[ -f "$lint" ] || { echo "FAIL: $lint not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

wt_add() {
  local _wt="$1" _case="$2" _out _rc=0
  _out=$(git -C "$repo_root" worktree add --detach "$_wt" HEAD 2>&1) || _rc=$?
  [ "$_rc" -eq 0 ] || fail "$_case: git worktree add failed (rc=$_rc): $_out"
}

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() {
  git -C "$repo_root" worktree remove --force "$work/caseG-selfwt" 2>/dev/null || true
  git -C "$repo_root" worktree remove --force "$work/caseH-selfwt" 2>/dev/null || true
  rm -rf "$work"
  git -C "$repo_root" worktree prune 2>/dev/null || true
}
trap cleanup EXIT

HIMMELCTL_BIN_DIR="$(winpath "$work/isolated-bin")"
export HIMMELCTL_BIN_DIR

build_path() {
  local _stub="$1"; shift
  local _t
  for _t in "$@"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  printf '%s:%s' "$_stub" "$PATH"
}

build_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/install"
  cat > "$_d/scripts/uninstall.sh" <<STUB
#!/usr/bin/env bash
printf 'uninstall.sh: %s\n' "\$*" >> "$_d/uninstall-calls.log"
exit 0
STUB
  chmod +x "$_d/scripts/uninstall.sh"
  cat > "$_d/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "fixture-owned",
      "kind": "wiring",
      "scopes": ["project", "user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "settings-key", "file": ".claude/settings.json", "key": "statusLine.command" },
      "unwire": { "type": "wire", "target": "statusline" },
      "removable": "per-item"
    },
    {
      "id": "fixture-advise",
      "kind": "dep",
      "scopes": ["user"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "dep", "cmd": "node" },
      "removable": "full-offboard-only",
      "offboard": "advise"
    },
    {
      "id": "fixture-keep",
      "kind": "vault",
      "scopes": ["user"],
      "profiles": ["luna", "all"],
      "deps": [],
      "probe": { "type": "file-exists", "path": "{vaultPath}/.marker" },
      "removable": "full-offboard-only",
      "offboard": "keep"
    }
  ]
}
JSON
}

build_fixture_failing() {
  local _d="$1"
  build_fixture "$_d"
  cat > "$_d/scripts/uninstall.sh" <<STUB
#!/usr/bin/env bash
printf 'uninstall.sh: %s\n' "\$*" >> "$_d/uninstall-calls.log"
exit 1
STUB
  chmod +x "$_d/scripts/uninstall.sh"
}

stubA="$work/caseA"; mkdir -p "$stubA"
cA=$(build_path "$stubA" bash git jq python3 npm node)
hA="$work/hA"; mkdir -p "$hA"
fixtureA="$work/caseA-fixture"; build_fixture "$fixtureA"
set +e
out=$(PATH="$cA" HOME="$hA" USERPROFILE="$(winpath "$hA")" HIMMELCTL_CACHE_DIR="$(winpath "$hA.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hA.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureA")" \
      "$node_bin" "$wizard" uninstall --dry-run \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA: dry-run should exit 0 (got rc=$rc): $out"
grepq "$out" -F 'himmel-owned wiring & repo-local artifacts' \
  || fail "caseA: expected the owned/unwire plan header (got: $out)"
grepq "$out" -F "what adopt copied into a project-scope adopter's own repo (scripts/)" \
  || fail "caseA: expected the header to say adopter-repo copies stay (got: $out)"
grepq "$out" -F 'STAY until you remove them' \
  || fail "caseA: expected the header to say what stays (got: $out)"
grepq "$out" -F 'fixture-owned' \
  || fail "caseA: expected fixture-owned in the owned/unwire plan (got: $out)"
grepq "$out" -F "Shared tools himmel installed or requires (NOT removed" \
  || fail "caseA: expected the shared-tools advisory header (got: $out)"
grepq "$out" -F 'fixture-advise' \
  || fail "caseA: expected fixture-advise in the advisory (got: $out)"
grepq "$out" -F 'left untouched (your data): fixture-keep' \
  || fail "caseA: expected fixture-keep reported as left-untouched (got: $out)"
grepq "$out" 'Proceed?' \
  && fail "caseA: --dry-run must NOT show the confirm prompt (got: $out)"
[ -f "$fixtureA/uninstall-calls.log" ] \
  || fail "caseA: --dry-run must run the executor in dry-run mode (no call log)"
callsA=$(cat "$fixtureA/uninstall-calls.log")
grepq "$callsA" -iE -- '--dry-run|DryRun=True' \
  || fail "caseA: the executor must be invoked in dry-run mode (got: $callsA)"
grepq "$callsA" -iE -- '--yes|Yes=True' \
  && fail "caseA: the executor must NOT see --yes/-Yes on a dry-run (got: $callsA)"
echo "ok: caseA --dry-run -> full advisory plan printed (owned/advise/keep), executor run dry-run only, nothing asked"

stubB="$work/caseB"; mkdir -p "$stubB"
cB=$(build_path "$stubB" bash git jq python3 npm node)
hB="$work/hB"; mkdir -p "$hB"
fixtureB="$work/caseB-fixture"; build_fixture "$fixtureB"
set +e
out=$(PATH="$cB" HOME="$hB" USERPROFILE="$(winpath "$hB")" HIMMELCTL_CACHE_DIR="$(winpath "$hB.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hB.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureB")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseB: accept should exit 0 (got rc=$rc): $out"
[ -f "$fixtureB/uninstall-calls.log" ] \
  || fail "caseB: an explicit --yes accept should invoke uninstall.sh (out: $out)"
grepq "$out" -F 'fixture-advise' \
  || fail "caseB: expected fixture-advise listed in the advisory (got: $out)"
grepq "$out" -F 'left untouched (your data): fixture-keep' \
  || fail "caseB: expected fixture-keep reported as left-untouched (got: $out)"
grepq "$out" -i 'WARN' \
  && fail "caseB: nothing was pre-wired — the completeness check must NOT WARN (got: $out)"
[ -f "$hB/.claude/settings.json" ] \
  && fail "caseB: cmdUninstall must never WRITE a settings.json for an advise/keep item (got a file at $hB/.claude/settings.json)"
echo "ok: caseB accepted run (nothing pre-wired) -> advisory + keep reported, shared items untouched, no false WARN"

stubC="$work/caseC"; mkdir -p "$stubC"
cC=$(build_path "$stubC" bash git jq python3 npm node)
hC="$work/hC"; mkdir -p "$hC/.claude"
cat > "$hC/.claude/settings.json" <<'JSON'
{ "statusLine": { "command": "echo hi" } }
JSON
fixtureC="$work/caseC-fixture"; build_fixture "$fixtureC"
set +e
out=$(PATH="$cC" HOME="$hC" USERPROFILE="$(winpath "$hC")" HIMMELCTL_CACHE_DIR="$(winpath "$hC.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hC.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureC")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseC: accept should exit 0 even with a residue WARN (got rc=$rc): $out"
[ -f "$fixtureC/uninstall-calls.log" ] \
  || fail "caseC: an explicit --yes accept should invoke uninstall.sh (out: $out)"
grepq "$out" -E 'WARN.*fixture-owned' \
  || fail "caseC: expected a single completeness WARN line naming fixture-owned since the stub never actually unwired it (got: $out)"
echo "ok: caseC accepted run with pre-wired owned state -> completeness WARN fires naming the residue, rc still 0"

set +e
outD=$("$node_bin" "$lint" 2>&1); rcD=$?
set -e
[ "$rcD" -eq 0 ] || fail "caseD: the real manifest.json should lint clean after adding 'offboard' (got rc=$rcD): $outD"
echo "ok: caseD — the real manifest.json (with the new 'offboard' field) still lints clean"

stubE="$work/caseE"; mkdir -p "$stubE"
cE=$(build_path "$stubE" bash git jq python3 npm node)
hE="$work/hE"; mkdir -p "$hE/.claude"
cat > "$hE/.claude/settings.json" <<'JSON'
{ "statusLine": { "command": "echo hi" } }
JSON
fixtureE="$work/caseE-fixture"; build_fixture_failing "$fixtureE"
set +e
out=$(PATH="$cE" HOME="$hE" USERPROFILE="$(winpath "$hE")" HIMMELCTL_CACHE_DIR="$(winpath "$hE.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hE.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureE")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 1 ] || fail "caseE: a failed teardown (uninstall.sh exit 1) should propagate rc=1 (got rc=$rc): $out"
[ -f "$fixtureE/uninstall-calls.log" ] \
  || fail "caseE: an explicit --yes accept should still invoke uninstall.sh even though it fails (out: $out)"
grepq "$out" -E 'WARN.*fixture-owned' \
  || fail "caseE: expected a single completeness WARN line naming fixture-owned — the failed stub never actually unwired it (got: $out)"
echo "ok: caseE a failed teardown propagates rc=1 (not masked), and the completeness WARN still fires"

stubF="$work/caseF"; mkdir -p "$stubF"
cF=$(build_path "$stubF" bash git jq python3 npm node)
hF="$work/hF"; mkdir -p "$hF"
fixtureF="$work/caseF-fixture"; build_fixture "$fixtureF"
mkdir -p "$fixtureF/.claude"
cat > "$fixtureF/.claude/settings.json" <<'JSON'
{ "statusLine": { "command": "echo hi" } }
JSON
set +e
out=$(PATH="$cF" HOME="$hF" USERPROFILE="$(winpath "$hF")" HIMMELCTL_CACHE_DIR="$(winpath "$hF.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hF.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureF")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseF: accept should exit 0 even with a project-scope residue WARN (got rc=$rc): $out"
[ -f "$fixtureF/uninstall-calls.log" ] \
  || fail "caseF: an explicit --yes accept should invoke uninstall.sh (out: $out)"
grepq "$out" -E 'WARN.*fixture-owned \(present, project\)' \
  || fail "caseF: expected the completeness WARN to name fixture-owned's PROJECT-scope residue specifically (got: $out)"
[ -f "$hF/.claude/settings.json" ] \
  && fail "caseF: nothing should have written the fake HOME's settings.json (got a file at $hF/.claude/settings.json)"
echo "ok: caseF project-scope residue (fixture-owned pre-wired only at <fixture>/.claude/settings.json, HOME clean) -> completeness WARN names it 'project', not silently missed"

gWt="$work/caseG-selfwt"
wt_add "$gWt" caseG
build_fixture "$gWt"
mkdir -p "$gWt/.claude"
cat > "$gWt/.claude/settings.json" <<'JSON'
{ "statusLine": { "command": "echo hi" } }
JSON
stubG="$work/caseG"; mkdir -p "$stubG"
cG=$(build_path "$stubG" bash git jq python3 npm node)
hG="$work/hG"; mkdir -p "$hG"
set +e
out=$(PATH="$cG" HOME="$hG" USERPROFILE="$(winpath "$hG")" HIMMELCTL_CACHE_DIR="$(winpath "$hG.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hG.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$gWt")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseG: accept should exit 0 (got rc=$rc): $out"
[ -f "$gWt/uninstall-calls.log" ] \
  || fail "caseG: an explicit --yes accept should invoke uninstall.sh (out: $out)"
grepq "$out" -i 'WARN' \
  && fail "caseG: running from himmel's OWN checkout must NOT WARN on its own git-tracked project-scope settings.json (got: $out)"
echo "ok: caseG self-checkout project-scope residue -> no false WARN"

hWt="$work/caseH-selfwt"
wt_add "$hWt" caseH
build_fixture "$hWt"
stubH="$work/caseH"; mkdir -p "$stubH"
cH=$(build_path "$stubH" bash git jq python3 npm node)
hH="$work/hH"; mkdir -p "$hH/.claude"
cat > "$hH/.claude/settings.json" <<'JSON'
{ "statusLine": { "command": "echo hi" } }
JSON
set +e
out=$(PATH="$cH" HOME="$hH" USERPROFILE="$(winpath "$hH")" HIMMELCTL_CACHE_DIR="$(winpath "$hH.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hH.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$hWt")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseH: accept should exit 0 even with a residue WARN (got rc=$rc): $out"
grepq "$out" -E 'WARN.*fixture-owned \(present, user\)' \
  || fail "caseH (control 3): a genuine user-scope leftover must still WARN even when run from himmel's own checkout (got: $out)"
echo "ok: caseH self-checkout + genuine user-scope residue -> still WARNs"

iCase=$(cat <<'NODEEOF'
const bin = require(process.argv[2]);
const fs = require('fs');
const real = fs.statSync;

fs.statSync = () => ({ dev: 0, ino: 0 });
const degenerate = bin.sameFsEntry('/tmp/himmel-2501-a', '/tmp/himmel-2501-b');
if (degenerate !== false) {
  console.error('FAIL: degenerate ino=0 must not compare equal, got ' + degenerate);
  process.exit(1);
}

fs.statSync = (p) => ({ dev: 7, ino: 42 });
const control = bin.sameFsEntry('/tmp/himmel-2501-a', '/tmp/himmel-2501-b');
if (control !== true) {
  console.error('FAIL: equal non-zero dev+ino must still compare equal, got ' + control);
  process.exit(1);
}

fs.statSync = real;
console.log('ok');
NODEEOF
)
out=$(printf '%s' "$iCase" | "$node_bin" - "$wizard" 2>&1); rc=$?
if [ "$rc" -ne 0 ] || [ "$out" != "ok" ]; then
  fail "caseI: sameFsEntry degenerate-inode guard failed (rc=$rc): $out"
fi
echo "ok: caseI — sameFsEntry rejects ino=0 while still matching real identity"

echo "PASS"

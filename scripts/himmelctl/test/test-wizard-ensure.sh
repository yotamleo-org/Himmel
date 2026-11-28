#!/usr/bin/env bash
# test-wizard-ensure.sh: hermetic tests for the himmelctl `ensure` subcommand
# converges a target toward its desired manifest state via
# statusReport (pre-check) -> installEngineLib.planInstall/runInstall ->
# statusReport (post-check), fail-closed on anything still not converged that
# HAD a runnable install descriptor. Tests drive bin.js end-to-end (not the
# libs directly) via a HIMMELCTL_REPO_ROOT fixture carrying a small, purpose-
# built manifest.json + STUB primitive scripts (never the real adopt.sh/
# wire-*.sh/install-plugins.sh/qmd-bin.sh) that log their own invocation to a
# shared ENSURE_LOG file: a spy proving invocation count/order without
# depending on any real toolchain. Mirrors sibling test-wizard-*.sh
# conventions: fake HOME + HIMMELCTL_CACHE_DIR/HIMMELCTL_REPO_ROOT, node
# launched by absolute path, winpath for node.exe's MSYS-path blindness,
# scripts/lib/hermetic-path.sh's link_hermetic_tool/scrub_path for a curated
# stub PATH.
#
# Covers:
#   a. bare `ensure` with no install-profile cache -> exit 2 pointing at
#      `himmelctl install`, zero mutation.
#   b. an already-green fixture -> no-op exit 0, byte-identical tree.
#   c. `--profile luna` on a core fixture reconciles then converges the luna
#      work list (stub primitives that create their own marker file) ->
#      post-check green.
#   d. `--dry-run` prints the ordered plan, zero mutation (no primitive
#      invoked, spy log stays empty).
#   e. a 6-red fixture pinned to PER-ITEM install types (wire/wire/plugins/
#      qmd/dep/build, NO adopt/setup) drives EXACTLY 6 primitive invocations
#      in deps[] order (spy log asserted at the verb level).
#   f. a 2-adopt-red fixture coalesces to EXACTLY 1 adopt.sh invocation.
#   g. without --yes the consolidated offer prints ONCE (never per-item);
#      --yes suppresses it. Neither hangs (non-interactive stdin).
#   h. a red config-type item (install:{type:"config"}) AND a red
#      no-install (MCP-shaped) item are hint-only: NOT dispatched (no log
#      entry), and do NOT make ensure fail-close (exit 0).
#   p/q/r. --items must not break dependency closure: item-b deps
#      on item-a. p: `--items item-b` (item-a, its red prereq, excluded) is
#      REJECTED: exit 2, names the excluded prereq, zero mutation (no
#      primitive invoked, state.json never written). q: `--items
#      item-a,item-b` (the full closure) proceeds and converges both in
#      dependency order. r: item-a already GREEN (converged in a prior
#      step) and excluded from a follow-up `--items item-b`: no false
#      rejection, since an already-satisfied dep is exactly what the
#      "excluded == already satisfied" assumption legitimately covers.
#   s. (update, was the manifest-authoring-bug
#      regression test) pre-commit-hooks now carries `install:{type:"adopt"}`
#      in the real manifest (reproduced here). adopt.sh's own
#      install_precommit_hooks() genuinely wires the git-hooks probe's target
#      (pre-commit/commit-msg/pre-push under .git/hooks), so dispatching
#      adopt.sh for a red pre-commit-hooks item is no longer the
#      fail-forever bug (a real adopt.sh converges it; test-adopt.sh proves
#      that end-to-end). This spy-only fixture proves DISPATCH: adopt.sh IS
#      invoked for a red pre-commit-hooks item, mirroring case f's
#      dispatch-only style; the spy stub never touches .git/hooks, so
#      convergence itself is intentionally out of scope here (case f's own
#      rationale) and the exit code is not asserted.
#   t. (the toward-ENABLED mirror of
#      case k's bug in test-wizard-ensure-disable.sh) `--items
#      dependent-item,hint-prereq`, where hint-prereq is desired+red but
#      hint-only (no runnable install descriptor, so it can never actually
#      converge). `itemsSet.has(depId)` membership alone is NOT proof a
#      dep will really be installed this run. REJECTED: exit 2, names
#      both items, zero mutation (dependent.marker never created).
#   u. the same hint-only prerequisite,
#      this time EXCLUDED from --items entirely (`--items dependent-item`
#      alone), must give the SAME "converge it manually" guidance as case
#      t, never the "add it: --items ..." advice (which would resolve
#      nothing, since hint-prereq still could never converge once added).

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
# shellcheck disable=SC1091
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

if command -v sha256sum >/dev/null 2>&1; then
  sha256_hash() { sha256sum "$1"; }
elif command -v shasum >/dev/null 2>&1; then
  sha256_hash() { shasum -a 256 "$1"; }
else
  echo "FAIL: sha256sum or shasum required" >&2
  exit 1
fi

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

write_cache() {
  cat > "$1" <<JSON
{"role":"$2","tier":"standard","scope":"$3","vault":{"mode":"$4","path":"$5"},"handover":{"mode":"$6","path":"$7"},"pluginSet":"$8","lanes":[],"lanesMeaningful":true,"alwaysOn":false}
JSON
}

snapshot_dir() {
  ( cd "$1" && find . \( -type f -o -type d -o -type l \) | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then
        printf 'symlink %s -> %s\n' "$p" "$(readlink "$p")"
      elif [ -d "$p" ]; then
        printf 'dir %s\n' "$p"
      else
        sha256_hash "$p"
      fi
    done )
}

stubBin="$work/stub-bin"; mkdir -p "$stubBin"
link_hermetic_tool bash "$stubBin"
cat > "$stubBin/winget" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "dep-a" >> "$ENSURE_LOG"
exit 0
SH
chmod +x "$stubBin/winget"
cat > "$stubBin/brew" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "dep-a" >> "$ENSURE_LOG"
exit 0
SH
chmod +x "$stubBin/brew"
cat > "$stubBin/sudo" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "dep-a" >> "$ENSURE_LOG"
exit 0
SH
chmod +x "$stubBin/sudo"
cat > "$stubBin/bun" <<'SH'
#!/usr/bin/env bash
if [ "$1" = "run" ] && [ "$2" = "build" ]; then
  [ -n "${ENSURE_LOG:-}" ] && echo "build-a" >> "$ENSURE_LOG"
fi
exit 0
SH
chmod +x "$stubBin/bun"
scrubbedPath=$(scrub_path "$PATH" git)
hermeticPath="$stubBin:$scrubbedPath"

repoA="$work/repoA"; mkdir -p "$repoA/scripts/install"
cat > "$repoA/scripts/install/manifest.json" <<'JSON'
{"schemaVersion":2,"harness":"claude","items":[]}
JSON
targetA="$work/targetA"; mkdir -p "$targetA"
cacheA="$work/cacheA"; mkdir -p "$cacheA"
snapABefore=$(snapshot_dir "$work")
set +e
errA=$( cd "$targetA" && HIMMELCTL_REPO_ROOT="$(winpath "$repoA")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheA")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheA")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
  "$node_bin" "$wizard" ensure 2>&1 )
rcA=$?
set -e
[ "$rcA" -eq 2 ] || fail "case a: bare ensure with no cache should exit 2 (got rc=$rcA): $errA"
grepq "$errA" -F 'run himmelctl install first' || fail "case a: expected the 'run himmelctl install first' message (got: $errA)"
[ ! -f "$cacheA/state.json" ] || fail "case a: state.json must NOT be created when no install-profile cache exists"
snapAAfter=$(snapshot_dir "$work")
[ "$snapABefore" = "$snapAAfter" ] || fail "case a: bare ensure with no cache should make zero mutations"
echo "ok: case a — bare ensure with no install-profile cache exits 2, zero mutation"

repoBDG="$work/repoBDG"; mkdir -p "$repoBDG/scripts/install"
cat > "$repoBDG/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "green-item",
      "kind": "hook",
      "scopes": ["project"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "file-exists", "path": "green.marker" }
    }
  ]
}
JSON

targetB="$work/targetB"; mkdir -p "$targetB"
: > "$targetB/green.marker"
cacheB="$work/cacheB"; mkdir -p "$cacheB"
write_cache "$cacheB/install-profile.json" adopter project none "" inline "" lean

runEnsureB() {
  ( cd "$targetB" && HIMMELCTL_REPO_ROOT="$(winpath "$repoBDG")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheB")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheB")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
      "$node_bin" "$wizard" ensure </dev/null )
}
runEnsureB >/dev/null

snapBBefore=$(snapshot_dir "$work")
set +e
outB=$(runEnsureB); rcB=$?
set -e
[ "$rcB" -eq 0 ] || fail "case b: an already-green fixture should exit 0 (got rc=$rcB): $outB"
grepq "$outB" -F 'already at the desired state' || fail "case b: expected a no-op message (got: $outB)"
snapBAfter=$(snapshot_dir "$work")
[ "$snapBBefore" = "$snapBAfter" ] || fail "case b: an already-green ensure run should leave the fixture tree byte-identical"
echo "ok: case b — an already-green fixture is a no-op, exit 0, byte-identical tree"

repoD="$work/repoD"; mkdir -p "$repoD/scripts/install" "$repoD/scripts/lib"
cat > "$repoD/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "red-item",
      "kind": "wiring",
      "scopes": ["project"],
      "profiles": ["core", "all"],
      "deps": [],
      "probe": { "type": "file-exists", "path": "red.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoD/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "red-item" >> "$ENSURE_LOG"
: > red.marker
exit 0
SH
targetD="$work/targetD"; mkdir -p "$targetD"
cacheD="$work/cacheD"; mkdir -p "$cacheD"
write_cache "$cacheD/install-profile.json" adopter project none "" inline "" lean
logD="$work/ensure-log-d.txt"; : > "$logD"

snapDBefore=$(snapshot_dir "$work")
set +e
outD=$( cd "$targetD" && HIMMELCTL_REPO_ROOT="$(winpath "$repoD")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheD")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheD")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$logD")" \
  "$node_bin" "$wizard" ensure --dry-run </dev/null ); rcD=$?
set -e
[ "$rcD" -eq 0 ] || fail "case d: --dry-run should exit 0 (got rc=$rcD): $outD"
grepq "$outD" 'DRY:' || fail "case d: --dry-run should print the ordered plan as DRY lines (got: $outD)"
[ ! -s "$logD" ] || fail "case d: --dry-run must invoke NOTHING — spy log should stay empty (got: $(cat "$logD")))"
snapDAfter=$(snapshot_dir "$work")
[ "$snapDBefore" = "$snapDAfter" ] || fail "case d: --dry-run should make zero mutations"
echo "ok: case d — --dry-run prints the ordered plan; spy log empty; zero mutation"

logG="$work/ensure-log-g.txt"; : > "$logG"
set +e
outG1=$( cd "$targetD" && HIMMELCTL_REPO_ROOT="$(winpath "$repoD")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheD")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheD")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$logG")" \
  "$node_bin" "$wizard" ensure --dry-run </dev/null ); rcG1=$?
set -e
[ "$rcG1" -eq 0 ] || fail "case g: without --yes should still exit 0 non-interactively (got rc=$rcG1): $outG1"
offerCount=$(echo "$outG1" | grep -c 'about to ' || true)
[ "$offerCount" -eq 1 ] || fail "case g: the consolidated offer should print EXACTLY once (got $offerCount): $outG1"
set +e
outG2=$( cd "$targetD" && HIMMELCTL_REPO_ROOT="$(winpath "$repoD")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheD")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheD")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$logG")" \
  "$node_bin" "$wizard" ensure --dry-run --yes </dev/null ); rcG2=$?
set -e
[ "$rcG2" -eq 0 ] || fail "case g: --yes should exit 0 non-interactively (got rc=$rcG2): $outG2"
grepq "$outG2" -v 'about to ' >/dev/null 2>&1 || true
offerCount2=$(echo "$outG2" | grep -c 'about to ' || true)
[ "$offerCount2" -eq 0 ] || fail "case g: --yes should suppress the consolidated offer entirely (got $offerCount2 lines): $outG2"
echo "ok: case g — the consolidated offer prints exactly once without --yes; --yes suppresses it; neither hangs"

targetJ="$work/targetJ"; mkdir -p "$targetJ"
cacheJ="$work/cacheJ"; mkdir -p "$cacheJ"
write_cache "$cacheJ/install-profile.json" adopter project none "" inline "" lean
logJ="$work/ensure-log-j.txt"; : > "$logJ"

snapJBefore=$(snapshot_dir "$work")
set +e
outJ=$( cd "$targetJ" && HIMMELCTL_REPO_ROOT="$(winpath "$repoD")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheJ")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheJ")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$logJ")" \
    "$node_bin" "$wizard" ensure 2>&1 </dev/null ); rcJ=$?
set -e
[ "$rcJ" -eq 2 ] || fail "case j: a non-interactive ensure without --yes should exit 2 (got rc=$rcJ): $outJ"
grepq "$outJ" -F 'non-interactive ensure requires --yes' || fail "case j: expected the non-interactive-requires---yes message (got: $outJ)"
[ ! -f "$cacheJ/state.json" ] || fail "case j: state.json must NOT be created when ensure is refused for lacking --yes"
[ ! -s "$logJ" ] || fail "case j: no primitive should have been invoked (spy log: $(cat "$logJ"))"
snapJAfter=$(snapshot_dir "$work")
[ "$snapJBefore" = "$snapJAfter" ] || fail "case j: a non-interactive ensure without --yes should make ZERO mutations"
echo "ok: case j — non-interactive ensure without --yes exits 2 before any install/unwire; zero mutation"

targetK="$work/targetK"; mkdir -p "$targetK"
cacheK="$work/cacheK"; mkdir -p "$cacheK"
write_cache "$cacheK/install-profile.json" adopter project none "" inline "" lean
logK="$work/ensure-log-k.txt"; : > "$logK"

snapKBefore=$(snapshot_dir "$work")
set +e
outK=$( cd "$targetK" && HIMMELCTL_REPO_ROOT="$(winpath "$repoD")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheK")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheK")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$logK")" HIMMELCTL_INTERACTIVE=1 \
    "$node_bin" "$wizard" ensure <<<"n" 2>&1 ); rcK=$?
set -e
[ "$rcK" -eq 0 ] || fail "case k: an interactive decline should exit 0 (got rc=$rcK): $outK"
grepq "$outK" -F 'declined; nothing run' || fail "case k: expected the decline message (got: $outK)"
[ ! -f "$cacheK/state.json" ] || fail "case k: state.json must NOT be created after an interactive decline"
[ ! -s "$logK" ] || fail "case k: no primitive should have been invoked after a decline (spy log: $(cat "$logK"))"
snapKAfter=$(snapshot_dir "$work")
[ "$snapKBefore" = "$snapKAfter" ] || fail "case k: an interactive decline should make ZERO mutations"
echo "ok: case k — an interactive decline leaves state.json unwritten; zero mutation"

repoC="$work/repoC"; mkdir -p "$repoC/scripts/install" "$repoC/scripts/lib"
cat > "$repoC/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "luna-item",
      "kind": "vault",
      "scopes": ["project"],
      "profiles": ["luna", "all"],
      "deps": [],
      "probe": { "type": "file-exists", "path": "luna.marker" },
      "install": { "type": "qmd" }
    }
  ]
}
JSON
cat > "$repoC/scripts/lib/qmd-bin.sh" <<'SH'
qmd_install() {
  : > luna.marker
}
# stub mirrors the real qmd-bin.sh contract
# qmd_register_collection <path> <name>. Records each registered NAME ($2; the
# path is $1 and irrelevant to the spy) so the assertions below prove the qmd
# install flow wires BOTH the himmel and luna collections, not just the binary
# (qmd_install alone leaves the qmd-index probe red).
qmd_register_collection() {
  [ -n "${QMD_REG_LOG_C:-}" ] && echo "$2" >> "$QMD_REG_LOG_C"
}
SH
mkdir -p "$repoC/scripts/skill-index"
cat > "$repoC/scripts/skill-index/ensure-skill-index.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${QMD_REG_LOG_C:-}" ] && echo skills >> "$QMD_REG_LOG_C"
exit 0
SH
targetC="$work/targetC"; mkdir -p "$targetC"
cacheC="$work/cacheC"; mkdir -p "$cacheC"
vaultC="$work/vaultC"; mkdir -p "$vaultC"
write_cache "$cacheC/install-profile.json" adopter project existing "$vaultC" inline "" lean
qmdRegLogC="$work/qmd-reg-log-c.txt"; : > "$qmdRegLogC"

runEnsureC() {
  ( cd "$targetC" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheC")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheC")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" QMD_REG_LOG_C="$(winpath "$qmdRegLogC")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}
outC0=$(runEnsureC --yes)
grepq "$outC0" -F 'already at the desired state' || fail "case c setup: under profile core, luna-item should not be desired yet (got: $outC0)"
[ ! -f "$targetC/luna.marker" ] || fail "case c setup: luna.marker should not exist before the --profile luna reconcile"

set +e
outC1=$(runEnsureC --profile luna --yes); rcC1=$?
set -e
[ "$rcC1" -eq 0 ] || fail "case c: ensure --profile luna should converge + exit 0 (got rc=$rcC1): $outC1"
[ -f "$targetC/luna.marker" ] || fail "case c: --profile luna should have run the stub qmd_install primitive (luna.marker missing)"
grep -qxF 'himmel' "$qmdRegLogC" || fail "case c: qmd install should register the himmel collection (spy log: $(cat "$qmdRegLogC"))"
grep -qxF 'luna' "$qmdRegLogC" || fail "case c: qmd install should register the luna collection (spy log: $(cat "$qmdRegLogC"))"
grep -qxF 'skills' "$qmdRegLogC" || fail "case c: qmd install should run ensure-skill-index.sh (spy log: $(cat "$qmdRegLogC"))"

outC2=$( cd "$targetC" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheC")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheC")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    "$node_bin" "$wizard" status --json </dev/null )
echo "$outC2" | jq -e '.items[] | select(.id=="luna-item") | .severity == "green"' >/dev/null \
  || fail "case c: post-reconcile status should read luna-item green (got: $outC2)"
echo "ok: case c — ensure --profile luna reconciles then converges the luna work list; post-check green"

targetI="$work/targetI"; mkdir -p "$targetI"
cacheI="$work/cacheI"; mkdir -p "$cacheI"
vaultI="$work/vaultI"; mkdir -p "$vaultI"
write_cache "$cacheI/install-profile.json" adopter project existing "$vaultI" inline "" lean

runEnsureI() {
  ( cd "$targetI" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheI")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheI")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}
outI0=$(runEnsureI --yes)
grepq "$outI0" -F 'already at the desired state' || fail "case i setup: under profile core, luna-item should not be desired yet (got: $outI0)"

snapIBefore=$(snapshot_dir "$work")
outI1=$(runEnsureI --profile luna --dry-run)
grepq "$outI1" -F 'luna-item' \
  || fail "case i: ensure --profile luna --dry-run should PREVIEW luna-item's convergence (proving the reconcile is reflected) (got: $outI1)"
grepq "$outI1" 'DRY:' || fail "case i: --profile luna --dry-run should print DRY plan lines (got: $outI1)"
[ ! -f "$targetI/luna.marker" ] || fail "case i: --dry-run must NOT have invoked the stub primitive (luna.marker exists)"
snapIAfter=$(snapshot_dir "$work")
[ "$snapIBefore" = "$snapIAfter" ] || fail "case i: ensure --profile luna --dry-run should make ZERO mutations (no state.json write either)"
echo "ok: case i — ensure --profile X --dry-run previews the reconciled profile's work list (not the stale on-disk profile); zero mutation"

targetX="$work/targetX"; mkdir -p "$targetX"
cacheX="$work/cacheX"; mkdir -p "$cacheX"
write_cache "$cacheX/install-profile.json" adopter project none "" inline "" lean
qmdRegLogX="$work/qmd-reg-log-x.txt"; : > "$qmdRegLogX"

set +e
outX=$( cd "$targetX" && HIMMELCTL_REPO_ROOT="$(winpath "$repoC")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheX")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheX")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" QMD_REG_LOG_C="$(winpath "$qmdRegLogX")" \
    "$node_bin" "$wizard" ensure --profile luna --yes 2>&1 </dev/null ); rcX=$?
set -e
[ "$rcX" -ne 0 ] \
  || fail "case x: a no-vault --profile luna run must FAIL CLOSED (nonzero exit) after surfacing the hint — got rc=0 (the hint printed but ensure returned success: a false green). out: $outX"
grepq "$outX" -F 'no luna vault path configured' \
  || fail "case x: a no-vault --profile luna run must surface the 'no luna vault path configured' hint (got: $outX)"
[ ! -s "$qmdRegLogX" ] || fail "case x: qmd_register_collection must NOT be invoked with an empty path (spy log: $(cat "$qmdRegLogX"))"
[ ! -f "$targetX/luna.marker" ] || fail "case x: the unrunnable qmd entry must not have spawned qmd_install (luna.marker exists)"
echo "ok: case x — a no-vault --profile luna run surfaces the hint and never invokes qmd_register_collection with an empty path (rc=$rcX)"

repoE="$work/repoE"
mkdir -p "$repoE/scripts/install" "$repoE/scripts/lib" "$repoE/scripts/machine-setup" "$repoE/scripts/jira"
cat > "$repoE/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "build-a", "kind": "dep", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["dep-a"],
      "probe": { "type": "file-exists", "path": "build-a.marker" },
      "install": { "type": "build", "target": "jira-cli" }
    },
    {
      "id": "dep-a", "kind": "dep", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["qmd-a"],
      "probe": { "type": "dep", "cmd": "git" },
      "install": { "type": "dep" }
    },
    {
      "id": "qmd-a", "kind": "vault", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["plugins-a"],
      "probe": { "type": "file-exists", "path": "qmd-a.marker" },
      "install": { "type": "qmd" }
    },
    {
      "id": "plugins-a", "kind": "plugin", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["wire-b"],
      "probe": { "type": "file-exists", "path": "plugins-a.marker" },
      "install": { "type": "plugins" }
    },
    {
      "id": "wire-b", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["wire-a"],
      "probe": { "type": "file-exists", "path": "wire-b.marker" },
      "install": { "type": "wire", "target": "pretooluse-hooks" }
    },
    {
      "id": "wire-a", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "wire-a.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoE/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "wire-a" >> "$ENSURE_LOG"
exit 0
SH
cat > "$repoE/scripts/lib/wire-pretooluse-hooks.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "wire-b" >> "$ENSURE_LOG"
exit 0
SH
cat > "$repoE/scripts/machine-setup/install-plugins.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "plugins-a" >> "$ENSURE_LOG"
exit 0
SH
cat > "$repoE/scripts/lib/qmd-bin.sh" <<'SH'
qmd_install() {
  [ -n "${ENSURE_LOG:-}" ] && echo "qmd-a" >> "$ENSURE_LOG"
}
# the qmd install flow now also calls
# qmd_register_collection (the real qmd-bin.sh contract). This spy-only stub
# defines it as a no-op so the qmd command stays exit-0; the invocation-ORDER
# assertion (qmd_install logging "qmd-a" 4th of 6) is what this case proves.
qmd_register_collection() { :; }
SH
mkdir -p "$repoE/scripts/skill-index"
printf '#!/usr/bin/env bash\nexit 0\n' > "$repoE/scripts/skill-index/ensure-skill-index.sh"

targetE="$work/targetE"; mkdir -p "$targetE"
cacheE="$work/cacheE"; mkdir -p "$cacheE"
vaultE="$work/vaultE"; mkdir -p "$vaultE"
write_cache "$cacheE/install-profile.json" adopter project existing "$vaultE" inline "" lean
logE="$work/ensure-log-e.txt"; : > "$logE"

outE=$( cd "$targetE" && HIMMELCTL_REPO_ROOT="$(winpath "$repoE")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheE")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheE")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    PATH="$hermeticPath" ENSURE_LOG="$(winpath "$logE")" \
    "$node_bin" "$wizard" ensure --yes </dev/null ) || true
lineCountE=$(wc -l < "$logE" | tr -d ' ')
[ "$lineCountE" -eq 6 ] || fail "case e: expected EXACTLY 6 primitive invocations (got $lineCountE); log: $(cat "$logE"); ensure output: $outE"
logLinesE=()
while IFS= read -r _l; do logLinesE+=("$_l"); done < "$logE"
expectedE=(wire-a wire-b plugins-a qmd-a dep-a build-a)
for i in 0 1 2 3 4 5; do
  [ "${logLinesE[$i]}" = "${expectedE[$i]}" ] || fail "case e: invocation #$((i+1)) should be '${expectedE[$i]}' (got '${logLinesE[$i]}'); full log: $(cat "$logE")"
done
echo "ok: case e — a 6-red per-item-type fixture drives EXACTLY 6 primitive invocations in deps[] order"

repoF="$work/repoF"; mkdir -p "$repoF/scripts/install"
cat > "$repoF/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "adopt-1", "kind": "hook", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "adopt1.marker" },
      "install": { "type": "adopt" }
    },
    {
      "id": "adopt-2", "kind": "hook", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["adopt-1"],
      "probe": { "type": "file-exists", "path": "adopt2.marker" },
      "install": { "type": "adopt" }
    }
  ]
}
JSON
cat > "$repoF/scripts/adopt.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "adopt" >> "$ENSURE_LOG"
exit 0
SH

targetF="$work/targetF"; mkdir -p "$targetF"
cacheF="$work/cacheF"; mkdir -p "$cacheF"
write_cache "$cacheF/install-profile.json" adopter project none "" inline "" lean
logF="$work/ensure-log-f.txt"; : > "$logF"

outF=$( cd "$targetF" && HIMMELCTL_REPO_ROOT="$(winpath "$repoF")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheF")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheF")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    ENSURE_LOG="$(winpath "$logF")" \
    "$node_bin" "$wizard" ensure --yes </dev/null ) || true
lineCountF=$(wc -l < "$logF" | tr -d ' ')
[ "$lineCountF" -eq 1 ] || fail "case f: 2 adopt-type reds should coalesce to EXACTLY 1 invocation (got $lineCountF); log: $(cat "$logF"); ensure output: $outF"
echo "ok: case f — 2 adopt-type red items coalesce to exactly 1 adopt.sh invocation"

repoH="$work/repoH"; mkdir -p "$repoH/scripts/install"
cat > "$repoH/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "config-item", "kind": "dep", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "config.marker" },
      "install": { "type": "config", "key": "SOME_KEY" }
    },
    {
      "id": "mcp-item", "kind": "mcp", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "mcp.marker" }
    }
  ]
}
JSON
targetH="$work/targetH"; mkdir -p "$targetH"
cacheH="$work/cacheH"; mkdir -p "$cacheH"
write_cache "$cacheH/install-profile.json" adopter project none "" inline "" lean
logH="$work/ensure-log-h.txt"; : > "$logH"

set +e
outH=$( cd "$targetH" && HIMMELCTL_REPO_ROOT="$(winpath "$repoH")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheH")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheH")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    ENSURE_LOG="$(winpath "$logH")" \
    "$node_bin" "$wizard" ensure --yes </dev/null ); rcH=$?
set -e
[ "$rcH" -eq 0 ] || fail "case h: hint-only reds must NOT fail-close ensure (got rc=$rcH): $outH"
[ ! -s "$logH" ] || fail "case h: neither config-item nor mcp-item should ever be dispatched (spy log should stay empty; got: $(cat "$logH"))"
grepq "$outH" -F 'config-item' || fail "case h: the hint message should name config-item (got: $outH)"
grepq "$outH" -F 'mcp-item' || fail "case h: the hint message should name mcp-item (got: $outH)"
echo "ok: case h — a red config-type item and a red no-install item are hint-only: not dispatched, do not fail-close ensure"

repoL="$work/repoL"; mkdir -p "$repoL/scripts/install" "$repoL/scripts/lib"
cat > "$repoL/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "coincidence-item", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "external.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoL/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
touch external.marker
exit 1
SH
targetL="$work/targetL"; mkdir -p "$targetL"
cacheL="$work/cacheL"; mkdir -p "$cacheL"
write_cache "$cacheL/install-profile.json" adopter project none "" inline "" lean

set +e
outL=$( cd "$targetL" && HIMMELCTL_REPO_ROOT="$(winpath "$repoL")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheL")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheL")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    "$node_bin" "$wizard" ensure --yes 2>&1 </dev/null ); rcL=$?
set -e
[ -f "$targetL/external.marker" ] || fail "case l setup: the stub should have created the marker before exiting 1 (fixture drift)"
[ "$rcL" -ne 0 ] || fail "case l: a genuinely failed install must fail ensure even though the post-check probe reads green (marker exists) (got rc=0): $outL"
grepq "$outL" -F 'coincidence-item' || fail "case l: the failure should name coincidence-item (got: $outL)"
echo "ok: case l — a failed install fails ensure even when the post-check probe coincidentally passes"

repoM="$work/repoM"; mkdir -p "$repoM/scripts/install" "$repoM/scripts/lib"
cat > "$repoM/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "user-only-item", "kind": "wiring", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "user-only.marker" },
      "install": { "type": "wire", "target": "statusline" },
      "unwire": { "type": "wire", "target": "statusline" },
      "removable": "per-item"
    }
  ]
}
JSON
cat > "$repoM/scripts/lib/unwire-statusline.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${SCOPE_LOG:-}" ] && echo "unwire-invoked" >> "$SCOPE_LOG"
rm -f user-only.marker
exit 0
SH
targetM="$work/targetM"; mkdir -p "$targetM"
: > "$targetM/user-only.marker"
cacheM="$work/cacheM"; mkdir -p "$cacheM"
write_cache "$cacheM/install-profile.json" adopter project none "" inline "" lean
scopeLogM="$work/scope-log-m.txt"; : > "$scopeLogM"

outM=$( cd "$targetM" && HIMMELCTL_REPO_ROOT="$(winpath "$repoM")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheM")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheM")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" SCOPE_LOG="$(winpath "$scopeLogM")" \
    "$node_bin" "$wizard" ensure --yes </dev/null )
grepq "$outM" -F 'already at the desired state' || fail "case m: a project-scope run should see NOTHING to converge (user-only-item is out of scope) (got: $outM)"
[ ! -s "$scopeLogM" ] || fail "case m: user-only-item's unwire must NEVER be invoked from a project-scope run (spy log: $(cat "$scopeLogM"))"
[ -f "$targetM/user-only.marker" ] || fail "case m: user-only-item's marker must be left untouched (scope bleed would have removed it)"
echo "ok: case m — the toward-disabled loop respects item.scopes; a project-scope run never touches a user-only removable item"

repoN="$work/repoN"; mkdir -p "$repoN/scripts/install" "$repoN/scripts/lib"
cat > "$repoN/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "hint-item", "kind": "dep", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "hint.marker" },
      "install": { "type": "config", "key": "SOME_KEY" }
    },
    {
      "id": "real-item", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "real.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoN/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > real.marker
exit 0
SH
targetN="$work/targetN"; mkdir -p "$targetN"
cacheN="$work/cacheN"; mkdir -p "$cacheN"
write_cache "$cacheN/install-profile.json" adopter project none "" inline "" lean

set +e
outN=$( cd "$targetN" && HIMMELCTL_REPO_ROOT="$(winpath "$repoN")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheN")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheN")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    "$node_bin" "$wizard" ensure --yes </dev/null ); rcN=$?
set -e
[ "$rcN" -eq 0 ] || fail "case n: real-item should converge cleanly (got rc=$rcN): $outN"
[ -f "$targetN/real.marker" ] || fail "case n: real-item's stub should have run (marker missing)"
grepq "$outN" -F 'hint-item' || fail "case n: hint-item should STILL be surfaced even though real convergence work also happened (got: $outN)"
echo "ok: case n — hints are surfaced even on a run that also does real convergence work"

repoO="$work/repoO"; mkdir -p "$repoO/scripts/install" "$repoO/scripts/lib"
cat > "$repoO/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "stale-item", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "stale.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoO/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > stale.marker
exit 0
SH
targetO="$work/targetO"; mkdir -p "$targetO"
cacheO="$work/cacheO"; mkdir -p "$cacheO"
homeO="$work/homeO"; mkdir -p "$homeO"
write_cache "$cacheO/install-profile.json" adopter project none "" inline "" lean

runEnsureO() {
  ( cd "$targetO" && HIMMELCTL_REPO_ROOT="$(winpath "$repoO")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheO")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheO")-luna-config.json" HOME="$homeO" USERPROFILE="$(winpath "$homeO")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}
set +e
outO_setup=$(runEnsureO --yes); rcO_setup=$?
set -e
[ "$rcO_setup" -eq 0 ] || fail "case o setup: the initial bootstrap converge should exit 0 (got rc=$rcO_setup): $outO_setup"
[ -f "$targetO/stale.marker" ] || fail "case o setup: stale.marker should exist after the initial bootstrap converge"

STATE_LIB_PATH="$(winpath "$repo_root/scripts/himmelctl/lib/state.js")" \
  HIMMELCTL_CACHE_DIR="$(winpath "$cacheO")" HOME="$homeO" USERPROFILE="$(winpath "$homeO")" "$node_bin" -e "
const state = require(process.env.STATE_LIB_PATH);
const s = state.load();
const key = Object.keys(s.targets)[0];
s.targets[key].items['stale-item'].enabled = false;
s.targets[key].items['stale-item'].overrides = { consent: 'no' };  // a deliberate override suppresses the new additive reconcile too
state.save(s);
"
rm -f "$targetO/stale.marker"

outO0=$(runEnsureO --yes)
grepq "$outO0" -F 'already at the desired state' \
  || fail "case o setup: after corrupting state.json, a plain ensure (no --profile) should see nothing to converge (got: $outO0)"
[ ! -f "$targetO/stale.marker" ] || fail "case o setup: stale.marker should not exist yet (fixture drift)"

set +e
outO1=$(runEnsureO --profile core --yes); rcO1=$?
set -e
[ "$rcO1" -eq 0 ] || fail "case o: ensure --profile core (matching the stored profile) should reconcile + converge (got rc=$rcO1): $outO1"
[ -f "$targetO/stale.marker" ] || fail "case o: --profile core should have reconciled stale-item back to enabled:true and converged it (stale.marker missing)"
echo "ok: case o — an explicit --profile matching the target's stored profile still reconciles and picks up a stale item"

repoPQR="$work/repoPQR"; mkdir -p "$repoPQR/scripts/install" "$repoPQR/scripts/lib"
cat > "$repoPQR/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "item-a", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "item-a.marker" },
      "install": { "type": "wire", "target": "statusline" }
    },
    {
      "id": "item-b", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["item-a"],
      "probe": { "type": "file-exists", "path": "item-b.marker" },
      "install": { "type": "wire", "target": "pretooluse-hooks" }
    }
  ]
}
JSON
cat > "$repoPQR/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > item-a.marker
[ -n "${ENSURE_LOG:-}" ] && echo "item-a" >> "$ENSURE_LOG"
exit 0
SH
cat > "$repoPQR/scripts/lib/wire-pretooluse-hooks.sh" <<'SH'
#!/usr/bin/env bash
: > item-b.marker
[ -n "${ENSURE_LOG:-}" ] && echo "item-b" >> "$ENSURE_LOG"
exit 0
SH

targetP="$work/targetP"; mkdir -p "$targetP"
cacheP="$work/cacheP"; mkdir -p "$cacheP"
homeP="$work/homeP"; mkdir -p "$homeP"
write_cache "$cacheP/install-profile.json" adopter project none "" inline "" lean
logP="$work/ensure-log-p.txt"; : > "$logP"
set +e
outP=$( cd "$targetP" && HIMMELCTL_REPO_ROOT="$(winpath "$repoPQR")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheP")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheP")-luna-config.json" HOME="$homeP" USERPROFILE="$(winpath "$homeP")" ENSURE_LOG="$(winpath "$logP")" \
    "$node_bin" "$wizard" ensure --items item-b --yes 2>&1 </dev/null ); rcP=$?
set -e
[ "$rcP" -eq 2 ] || fail "case p: --items item-b (prereq item-a excluded) should exit 2 (got rc=$rcP): $outP"
grepq "$outP" -F 'item-a' || fail "case p: the rejection should name the excluded prerequisite item-a (got: $outP)"
grepq "$outP" -F 'item-b' || fail "case p: the rejection should name the requesting item item-b (got: $outP)"
[ ! -s "$logP" ] || fail "case p: no primitive should have been invoked (spy log: $(cat "$logP"))"
[ ! -f "$targetP/item-a.marker" ] || fail "case p: item-a.marker must NOT exist (zero mutation)"
[ ! -f "$targetP/item-b.marker" ] || fail "case p: item-b.marker must NOT exist (zero mutation)"
[ ! -f "$cacheP/state.json" ] || fail "case p: state.json must NOT be written — the closure check runs before any save"
echo "ok: case p — --items excluding a red prerequisite is REJECTED (exit 2, names the prereq), zero mutation"

targetQ="$work/targetQ"; mkdir -p "$targetQ"
cacheQ="$work/cacheQ"; mkdir -p "$cacheQ"
homeQ="$work/homeQ"; mkdir -p "$homeQ"
write_cache "$cacheQ/install-profile.json" adopter project none "" inline "" lean
logQ="$work/ensure-log-q.txt"; : > "$logQ"
set +e
outQ=$( cd "$targetQ" && HIMMELCTL_REPO_ROOT="$(winpath "$repoPQR")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheQ")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheQ")-luna-config.json" HOME="$homeQ" USERPROFILE="$(winpath "$homeQ")" ENSURE_LOG="$(winpath "$logQ")" \
    "$node_bin" "$wizard" ensure --items item-a,item-b --yes </dev/null ); rcQ=$?
set -e
[ "$rcQ" -eq 0 ] || fail "case q: --items item-a,item-b (full closure) should converge both and exit 0 (got rc=$rcQ): $outQ"
[ -f "$targetQ/item-a.marker" ] || fail "case q: item-a.marker should exist"
[ -f "$targetQ/item-b.marker" ] || fail "case q: item-b.marker should exist"
logLinesQ=()
while IFS= read -r _l; do logLinesQ+=("$_l"); done < "$logQ"
[ "${#logLinesQ[@]}" -eq 2 ] || fail "case q: expected exactly 2 primitive invocations (got ${#logLinesQ[@]}); log: $(cat "$logQ")"
[ "${logLinesQ[0]}" = "item-a" ] || fail "case q: item-a (the prerequisite) should run FIRST (got: ${logLinesQ[0]})"
[ "${logLinesQ[1]}" = "item-b" ] || fail "case q: item-b (the dependent) should run SECOND (got: ${logLinesQ[1]})"
echo "ok: case q — --items naming the FULL closure proceeds and converges both, in dependency order"

targetR="$work/targetR"; mkdir -p "$targetR"
cacheR="$work/cacheR"; mkdir -p "$cacheR"
homeR="$work/homeR"; mkdir -p "$homeR"
write_cache "$cacheR/install-profile.json" adopter project none "" inline "" lean
logR="$work/ensure-log-r.txt"; : > "$logR"
runEnsureR() {
  ( cd "$targetR" && HIMMELCTL_REPO_ROOT="$(winpath "$repoPQR")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheR")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheR")-luna-config.json" HOME="$homeR" USERPROFILE="$(winpath "$homeR")" ENSURE_LOG="$(winpath "$logR")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}
set +e
outR0=$(runEnsureR --items item-a --yes); rcR0=$?
set -e
[ "$rcR0" -eq 0 ] || fail "case r setup: converging item-a alone should exit 0 (got rc=$rcR0): $outR0"
[ -f "$targetR/item-a.marker" ] || fail "case r setup: item-a.marker should exist after converging item-a alone"
set +e
outR1=$(runEnsureR --items item-b --yes); rcR1=$?
set -e
[ "$rcR1" -eq 0 ] || fail "case r: --items item-b (item-a already green + excluded) should proceed, NOT be rejected (got rc=$rcR1): $outR1"
[ -f "$targetR/item-b.marker" ] || fail "case r: item-b.marker should exist after converging item-b"
logLinesR=()
while IFS= read -r _l; do logLinesR+=("$_l"); done < "$logR"
[ "${#logLinesR[@]}" -eq 2 ] || fail "case r: expected exactly 2 primitive invocations across both steps (got ${#logLinesR[@]}); log: $(cat "$logR")"
[ "${logLinesR[1]}" = "item-b" ] || fail "case r: the second invocation should be item-b (got: ${logLinesR[1]})"
echo "ok: case r — an already-GREEN excluded dep does not trigger a false closure rejection"

repoS="$work/repoS"; mkdir -p "$repoS/scripts/install" "$repoS/scripts"
cat > "$repoS/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "pre-commit-hooks", "kind": "hook", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "git-hooks", "hooks": ["pre-commit", "commit-msg", "pre-push"] },
      "install": { "type": "adopt" },
      "removable": "full-offboard-only"
    }
  ]
}
JSON
cat > "$repoS/scripts/adopt.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "adopt.sh-INVOKED" >> "$ENSURE_LOG"
exit 0
SH
targetS="$work/targetS"; mkdir -p "$targetS"
cacheS="$work/cacheS"; mkdir -p "$cacheS"
write_cache "$cacheS/install-profile.json" adopter project none "" inline "" lean
logS="$work/ensure-log-s.txt"; : > "$logS"

outS=$( cd "$targetS" && HIMMELCTL_REPO_ROOT="$(winpath "$repoS")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheS")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheS")-luna-config.json" HOME="$work/homeS" USERPROFILE="$(winpath "$work/homeS")" \
    ENSURE_LOG="$(winpath "$logS")" \
    "$node_bin" "$wizard" ensure --yes 2>&1 </dev/null ) || true
[ -s "$logS" ] || fail "case s: adopt.sh must be dispatched for a red pre-commit-hooks item under install:{type:\"adopt\"} (spy log is empty; ensure output: $outS)"
grepq "$(cat "$logS")" 'adopt.sh-INVOKED' || fail "case s: spy log missing the adopt.sh-INVOKED marker (got: $(cat "$logS"))"
grepq "$outS" -F 'pre-commit-hooks' || fail "case s: ensure output should name pre-commit-hooks (got: $outS)"
echo "ok: case s — pre-commit-hooks (install:{type:\"adopt\"}) dispatches adopt.sh for a red item"

repoT="$work/repoT"; mkdir -p "$repoT/scripts/install" "$repoT/scripts/lib"
cat > "$repoT/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "hint-prereq", "kind": "dep", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "config.marker" },
      "install": { "type": "config", "key": "SOME_KEY" }
    },
    {
      "id": "dependent-item", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["hint-prereq"],
      "probe": { "type": "file-exists", "path": "dependent.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoT/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > dependent.marker
exit 0
SH
targetT="$work/targetT"; mkdir -p "$targetT"
cacheT="$work/cacheT"; mkdir -p "$cacheT"
homeT="$work/homeT"; mkdir -p "$homeT"
write_cache "$cacheT/install-profile.json" adopter project none "" inline "" lean

set +e
outT=$( cd "$targetT" && HIMMELCTL_REPO_ROOT="$(winpath "$repoT")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheT")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheT")-luna-config.json" HOME="$homeT" USERPROFILE="$(winpath "$homeT")" \
    "$node_bin" "$wizard" ensure --items dependent-item,hint-prereq --yes 2>&1 </dev/null ); rcT=$?
set -e
[ "$rcT" -eq 2 ] || fail "case t: --items dependent-item,hint-prereq (prereq included but hint-only) should exit 2 (got rc=$rcT): $outT"
grepq "$outT" -F 'dependent-item' || fail "case t: the rejection should name dependent-item (got: $outT)"
grepq "$outT" -F 'hint-prereq' || fail "case t: the rejection should name hint-prereq (got: $outT)"
[ ! -f "$targetT/dependent.marker" ] || fail "case t: dependent.marker must NOT exist (zero mutation — dependent-item was never installed)"
echo "ok: case t — --items naming a hint-only prerequisite is REJECTED too (membership alone was never sufficient on the enabled side either), zero mutation"

set +e
outU=$( cd "$targetT" && HIMMELCTL_REPO_ROOT="$(winpath "$repoT")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheT")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheT")-luna-config.json" HOME="$homeT" USERPROFILE="$(winpath "$homeT")" \
    "$node_bin" "$wizard" ensure --items dependent-item --yes 2>&1 </dev/null ); rcU=$?
set -e
[ "$rcU" -eq 2 ] || fail "case u: --items dependent-item (hint-prereq excluded entirely) should exit 2 (got rc=$rcU): $outU"
grepq "$outU" -F 'dependent-item' || fail "case u: the rejection should name dependent-item (got: $outU)"
grepq "$outU" -F 'hint-prereq' || fail "case u: the rejection should name hint-prereq (got: $outU)"
if grepq "$outU" -F 'add it: --items'; then
  fail "case u: the rejection must NOT advise adding hint-prereq to --items -- it's hint-only and would never converge even if added (got: $outU)"
fi
grepq "$outU" -F 'hint-only' || fail "case u: the rejection should say hint-prereq is hint-only (got: $outU)"
[ ! -f "$targetT/dependent.marker" ] || fail "case u: dependent.marker must NOT exist (zero mutation)"
echo "ok: case u — a hint-only prerequisite excluded from --items entirely gets the same 'converge manually' guidance as being named-but-hint-only, never the useless 'add it' advice"

repoV="$work/repoV"; mkdir -p "$repoV/scripts/install" "$repoV/scripts/lib"
cat > "$repoV/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "drift-item", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "drift.marker" },
      "install": { "type": "wire", "target": "statusline" }
    }
  ]
}
JSON
cat > "$repoV/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > drift.marker
exit 0
SH
targetV="$work/targetV"; mkdir -p "$targetV"
cacheV="$work/cacheV"; mkdir -p "$cacheV"
homeV="$work/homeV"; mkdir -p "$homeV"
write_cache "$cacheV/install-profile.json" adopter project none "" inline "" lean

runEnsureV() {
  ( cd "$targetV" && HIMMELCTL_REPO_ROOT="$(winpath "$repoV")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheV")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheV")-luna-config.json" HOME="$homeV" USERPROFILE="$(winpath "$homeV")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}
set +e
outV_setup=$(runEnsureV --yes); rcV_setup=$?
set -e
[ "$rcV_setup" -eq 0 ] || fail "case v setup: the initial bootstrap converge should exit 0 (got rc=$rcV_setup): $outV_setup"
[ -f "$targetV/drift.marker" ] || fail "case v setup: drift.marker should exist after the initial bootstrap converge"

STATE_LIB_PATH="$(winpath "$repo_root/scripts/himmelctl/lib/state.js")" \
  HIMMELCTL_CACHE_DIR="$(winpath "$cacheV")" HOME="$homeV" USERPROFILE="$(winpath "$homeV")" "$node_bin" -e "
const state = require(process.env.STATE_LIB_PATH);
const s = state.load();
const key = Object.keys(s.targets)[0];
s.targets[key].scope = 'user';
s.targets[key].items['drift-item'].enabled = false;
s.targets[key].items['drift-item'].overrides = { consent: 'no' };  // a deliberate override suppresses the new additive reconcile too
state.save(s);
"
rm -f "$targetV/drift.marker"

outV0=$(runEnsureV --yes)
grepq "$outV0" -F 'already at the desired state' \
  || fail "case v setup: after corrupting state.json, a plain ensure (no --profile) should see nothing to converge (got: $outV0)"
[ ! -f "$targetV/drift.marker" ] || fail "case v setup: drift.marker should not exist yet (fixture drift)"

set +e
outV1=$(runEnsureV --profile core --yes); rcV1=$?
set -e
[ "$rcV1" -eq 0 ] || fail "case v: ensure --profile core should reconcile + converge (got rc=$rcV1): $outV1"
[ -f "$targetV/drift.marker" ] \
  || fail "case v: --profile core should have reconciled drift-item back to enabled:true and converged it (drift.marker missing — reconcile wrote to the WRONG entry)"
[ "$(jq '.targets | has("user")' "$cacheV/state.json")" = "false" ] \
  || fail "case v: reconcile must NOT create a 'user' entry (got keys: $(jq -c '.targets | keys' "$cacheV/state.json"))"
[ "$(jq '.targets | length' "$cacheV/state.json")" -eq 1 ] \
  || fail "case v: state.json should carry EXACTLY one target entry (got $(jq '.targets | length' "$cacheV/state.json"))"
echo "ok: case v — --profile reconcile keys off the authoritative scope; the project entry is reconciled and no spurious 'user' entry is created"

repoW="$work/repoW"; mkdir -p "$repoW/scripts/install"
cat > "$repoW/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "adopt-1", "kind": "hook", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "adopt1.marker" },
      "install": { "type": "adopt" }
    },
    {
      "id": "adopt-2", "kind": "hook", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["adopt-1"],
      "probe": { "type": "file-exists", "path": "adopt2.marker" },
      "install": { "type": "adopt" }
    }
  ]
}
JSON
cat > "$repoW/scripts/adopt.sh" <<'SH'
#!/usr/bin/env bash
# Monolithic installer stub: adopt converges the WHOLE core bundle in one
# shot, so a single invocation satisfies BOTH items' markers (the real
# adopt.sh contract planInstall's COALESCE_TYPES relies on).
: > adopt1.marker
: > adopt2.marker
exit 0
SH
targetW="$work/targetW"; mkdir -p "$targetW"
cacheW="$work/cacheW"; mkdir -p "$cacheW"
write_cache "$cacheW/install-profile.json" adopter project none "" inline "" lean

set +e
outW=$( cd "$targetW" && HIMMELCTL_REPO_ROOT="$(winpath "$repoW")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheW")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheW")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" \
    "$node_bin" "$wizard" ensure --yes </dev/null ); rcW=$?
set -e
[ "$rcW" -eq 0 ] || fail "case w: converging both adopt items should exit 0 (got rc=$rcW): $outW"
[ -f "$targetW/adopt1.marker" ] || fail "case w: adopt1.marker should exist (the coalesced adopt.sh converges both)"
[ -f "$targetW/adopt2.marker" ] || fail "case w: adopt2.marker should exist (the coalesced adopt.sh converges both)"
grepq "$outW" -F 'ensure complete (2 converged)' \
  || fail "case w: 2 coalesced adopt items must report '2 converged' (manifest items), not '1 converged' (the single plan entry / ran.length) (got: $outW)"
echo "ok: case w — coalesced adopt items report the manifest-item count (2 converged), not the plan-entry count"

repoY="$work/repoY"; mkdir -p "$repoY/scripts/install" "$repoY/scripts/lib"
cat > "$repoY/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    {
      "id": "item-a", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [],
      "probe": { "type": "file-exists", "path": "a.marker" },
      "install": { "type": "wire", "target": "statusline" }
    },
    {
      "id": "item-b", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["item-a"],
      "probe": { "type": "file-exists", "path": "b.marker" },
      "install": { "type": "wire", "target": "pretooluse-hooks" }
    },
    {
      "id": "item-c", "kind": "plugin", "scopes": ["project"], "profiles": ["core", "all"], "deps": ["item-b"],
      "probe": { "type": "file-exists", "path": "c.marker" },
      "install": { "type": "plugins" }
    }
  ]
}
JSON
cat > "$repoY/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
: > a.marker
exit 0
SH
cat > "$repoY/scripts/lib/wire-pretooluse-hooks.sh" <<'SH'
#!/usr/bin/env bash
: > b.marker
exit 0
SH
mkdir -p "$repoY/scripts/machine-setup"
cat > "$repoY/scripts/machine-setup/install-plugins.sh" <<'SH'
#!/usr/bin/env bash
: > c.marker
exit 0
SH
targetY="$work/targetY"; mkdir -p "$targetY"
cacheY="$work/cacheY"; mkdir -p "$cacheY"
homeY="$work/homeY"; mkdir -p "$homeY"
write_cache "$cacheY/install-profile.json" adopter project none "" inline "" lean

runEnsureY() {
  ( cd "$targetY" && HIMMELCTL_REPO_ROOT="$(winpath "$repoY")" HIMMELCTL_CACHE_DIR="$(winpath "$cacheY")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cacheY")-luna-config.json" HOME="$homeY" USERPROFILE="$(winpath "$homeY")" \
      "$node_bin" "$wizard" ensure "$@" </dev/null )
}

set +e
outY0=$(runEnsureY --items item-a,item-b --yes); rcY0=$?
set -e
[ "$rcY0" -eq 0 ] || fail "case y setup: converging item-a,item-b should exit 0 (got rc=$rcY0): $outY0"
[ -f "$targetY/a.marker" ] || fail "case y setup: a.marker should exist after converging item-a,item-b"
[ -f "$targetY/b.marker" ] || fail "case y setup: b.marker should exist after converging item-a,item-b"

rm -f "$targetY/a.marker"

set +e
outY1=$(runEnsureY --items item-c --yes 2>&1); rcY1=$?
set -e
[ "$rcY1" -eq 2 ] || fail "case y: --items item-c (transitive prereq item-a missing behind green item-b) should exit 2 (got rc=$rcY1): $outY1"
grepq "$outY1" -F 'item-a' || fail "case y: the rejection should name the missing TRANSITIVE prerequisite item-a (got: $outY1)"
grepq "$outY1" -F 'item-c' || fail "case y: the rejection should name the requesting item item-c (got: $outY1)"
[ ! -f "$targetY/c.marker" ] || fail "case y: c.marker must NOT exist (zero mutation — item-c was never installed atop missing item-a)"
echo "ok: case y — a red/desired prerequisite hidden behind a GREEN middle node is still caught by the TRANSITIVE walk (exit 2, names item-a), zero mutation"


repoZ="$work/repoZ"; mkdir -p "$repoZ/scripts/install" "$repoZ/scripts/lib"
cp "$repoD/scripts/install/manifest.json" "$repoZ/scripts/install/manifest.json"
cat > "$repoZ/scripts/lib/wire-statusline.sh" <<'SH'
#!/usr/bin/env bash
[ -n "${ENSURE_LOG:-}" ] && echo "red-item" >> "$ENSURE_LOG"
mkdir -p "$(dirname "$1")"
printf '{"statusLine":{"command":"wired"}}\n' > "$1"
: > red.marker
exit 0
SH
zgit() { git -C "$1" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid "${@:2}"; }
mkTargetZ() {
  local t="$work/target-z-$1"
  mkdir -p "$t/.claude"
  git init -q "$t"
  printf '{"original":true}\n' > "$t/.claude/settings.json"
  if [ "$2" = "1" ]; then
    zgit "$t" add .claude/settings.json
    zgit "$t" commit -q -m seed
  fi
  local c="$work/cache-z-$1"; mkdir -p "$c"
  write_cache "$c/install-profile.json" adopter project none "" inline "" lean
  : > "$work/log-z-$1.txt"
}
runEnsureZ() {
  local n="$1"; shift
  set +e
  outZ=$( cd "$work/target-z-$n" && HIMMELCTL_REPO_ROOT="$(winpath "$repoZ")" HIMMELCTL_CACHE_DIR="$(winpath "$work/cache-z-$n")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/cache-z-$n")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$work/log-z-$n.txt")" \
    "$node_bin" "$wizard" ensure "$@" 2>&1 </dev/null ); rcZ=$?
  set -e
}

mkTargetZ tracked 1
runEnsureZ tracked --yes
[ "$rcZ" -eq 2 ] || fail "case z: a tracked settings file without --write-tracked should exit 2 (got rc=$rcZ): $outZ"
grepq "$outZ" -F 'red-item' || fail "case z: the refusal should list the item id red-item (got: $outZ)"
grepq "$outZ" -F '.claude/settings.json' || fail "case z: the refusal should name the tracked file (got: $outZ)"
grepq "$outZ" -F -- '--write-tracked' || fail "case z: the refusal should name --write-tracked (got: $outZ)"
[ ! -s "$work/log-z-tracked.txt" ] || fail "case z: no primitive may run before the refusal (log: $(cat "$work/log-z-tracked.txt"))"
[ "$(cat "$work/target-z-tracked/.claude/settings.json")" = '{"original":true}' ] || fail "case z: the tracked file must be untouched after the refusal"
[ -z "$(zgit "$work/target-z-tracked" status --porcelain -- .claude/settings.json)" ] || fail "case z: the tracked file must still be clean after the refusal"
echo "ok: case z1 — a tracked settings file is refused before any write (exit 2, names the item and the file)"

mkTargetZ untracked 0
runEnsureZ untracked --yes
[ "$rcZ" -eq 0 ] || fail "case z: an untracked settings file should be written (got rc=$rcZ): $outZ"
[ "$(cat "$work/log-z-untracked.txt")" = "red-item" ] || fail "case z: the writer should run once for an untracked file (log: $(cat "$work/log-z-untracked.txt"))"
grepq "$(cat "$work/target-z-untracked/.claude/settings.local.json")" -F 'wired' || fail "case z: the local settings file should be written (a project statusLine goes there)"
! grepq "$outZ" -F 'tracked settings file' || fail "case z: no tracked-file warning for an untracked file (got: $outZ)"
echo "ok: case z2 — an untracked settings file is written as before"

mkTargetZ flag 1
runEnsureZ flag --yes --write-tracked
[ "$rcZ" -eq 0 ] || fail "case z: --write-tracked should allow the write (got rc=$rcZ): $outZ"
[ "$(cat "$work/log-z-flag.txt")" = "red-item" ] || fail "case z: the writer should run with --write-tracked (log: $(cat "$work/log-z-flag.txt"))"
! grepq "$outZ" -F 'WARNING' || fail "case z: a project statusLine goes to the local file, so no tracked-file warning (got: $outZ)"
[ -z "$(zgit "$work/target-z-flag" status --porcelain -- .claude/settings.json)" ] || fail "case z: the tracked shared file must stay clean when only the local file is written"
echo "ok: case z3 — --write-tracked lets the run through and a project statusLine leaves the tracked file clean"

mkTargetZ dry 1
runEnsureZ dry --dry-run
[ "$rcZ" -eq 0 ] || fail "case z: --dry-run on a tracked file writes nothing and should not refuse (got rc=$rcZ): $outZ"
grepq "$outZ" -F 'DRY:' || fail "case z: --dry-run should still print its plan (got: $outZ)"
[ "$(cat "$work/target-z-dry/.claude/settings.json")" = '{"original":true}' ] || fail "case z: --dry-run must leave the settings file untouched"
[ ! -s "$work/log-z-dry.txt" ] || fail "case z: --dry-run must dispatch nothing (log: $(cat "$work/log-z-dry.txt"))"
[ ! -e "$work/target-z-dry/red.marker" ] || fail "case z: --dry-run must not run the writer"
echo "ok: case z4 — --dry-run does not refuse on a tracked file"

gitErrBin="$work/git-err-bin"; mkdir -p "$gitErrBin"
realGit=$(command -v git)
cat > "$gitErrBin/git" <<SH
#!/usr/bin/env bash
case " \$* " in *" ls-files "*) echo "fatal: simulated git failure" >&2; exit 5 ;; esac
exec "$realGit" "\$@"
SH
chmod +x "$gitErrBin/git"
mkTargetZ giterr 0
set +e
outZ=$( cd "$work/target-z-giterr" && PATH="$gitErrBin:$PATH" HIMMELCTL_REPO_ROOT="$(winpath "$repoZ")" HIMMELCTL_CACHE_DIR="$(winpath "$work/cache-z-giterr")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/cache-z-giterr")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$work/log-z-giterr.txt")" \
  "$node_bin" "$wizard" ensure --yes 2>&1 </dev/null ); rcZ=$?
set -e
[ "$rcZ" -eq 2 ] || fail "case z: a git failure while asking is-it-tracked should refuse, exit 2 (got rc=$rcZ): $outZ"
[ ! -s "$work/log-z-giterr.txt" ] || fail "case z: no primitive may run after a git failure (log: $(cat "$work/log-z-giterr.txt"))"
grepq "$outZ" -F 'red-item' || fail "case z: the git-failure refusal should list the item id (got: $outZ)"
echo "ok: case z5 — a git error (rc other than 0/1) refuses instead of reading as untracked"

mkdir -p "$work/target-z-nogit/.claude"; mkdir -p "$work/cache-z-nogit"
write_cache "$work/cache-z-nogit/install-profile.json" adopter project none "" inline "" lean
: > "$work/log-z-nogit.txt"
runEnsureZ nogit --yes
[ "$rcZ" -eq 0 ] || fail "case z: a settings file outside any git repo is untracked and should be written (got rc=$rcZ): $outZ"
[ "$(cat "$work/log-z-nogit.txt")" = "red-item" ] || fail "case z: the writer should run outside a git repo (log: $(cat "$work/log-z-nogit.txt"))"
echo "ok: case z6 — a project outside any git repository is written as before"

mkTargetZ nogitbin 1
set +e
outZ=$( cd "$work/target-z-nogitbin" && PATH="$hermeticPath" HIMMELCTL_REPO_ROOT="$(winpath "$repoZ")" HIMMELCTL_CACHE_DIR="$(winpath "$work/cache-z-nogitbin")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/cache-z-nogitbin")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$work/log-z-nogitbin.txt")" \
  "$node_bin" "$wizard" ensure --yes 2>&1 </dev/null ); rcZ=$?
set -e
[ "$rcZ" -eq 2 ] || fail "case z7: a settings file inside a git work tree must refuse when the git executable is missing, exit 2 (got rc=$rcZ): $outZ"
[ ! -s "$work/log-z-nogitbin.txt" ] || fail "case z7: no primitive may run when tracking cannot be checked (log: $(cat "$work/log-z-nogitbin.txt"))"
[ "$(cat "$work/target-z-nogitbin/.claude/settings.json")" = '{"original":true}' ] || fail "case z7: the committed settings file must be untouched"
echo "ok: case z7 — a missing git executable inside a git work tree refuses instead of reading as untracked"

mkdir -p "$work/target-z-nogitbin2/.claude"; mkdir -p "$work/cache-z-nogitbin2"
write_cache "$work/cache-z-nogitbin2/install-profile.json" adopter project none "" inline "" lean
: > "$work/log-z-nogitbin2.txt"
set +e
outZ=$( cd "$work/target-z-nogitbin2" && PATH="$hermeticPath" HIMMELCTL_REPO_ROOT="$(winpath "$repoZ")" HIMMELCTL_CACHE_DIR="$(winpath "$work/cache-z-nogitbin2")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/cache-z-nogitbin2")-luna-config.json" HOME="$work/home" USERPROFILE="$(winpath "$work/home")" ENSURE_LOG="$(winpath "$work/log-z-nogitbin2.txt")" \
  "$node_bin" "$wizard" ensure --yes 2>&1 </dev/null ); rcZ=$?
set -e
[ "$rcZ" -eq 0 ] || fail "case z7b: no git executable and no work tree above the settings file is untracked and should be written (got rc=$rcZ): $outZ"
[ "$(cat "$work/log-z-nogitbin2.txt")" = "red-item" ] || fail "case z7b: the writer should run (log: $(cat "$work/log-z-nogitbin2.txt"))"
echo "ok: case z7b — a missing git executable outside any work tree is written as before"
echo "PASS"

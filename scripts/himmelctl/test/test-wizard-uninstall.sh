#!/usr/bin/env bash
# test-wizard-uninstall.sh: hermetic tests for the himmelctl `uninstall` subcommand.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

_wu_tmp="${TMPDIR:-$HOME/himmel_tmp}"; _wu_tmp="${_wu_tmp%/}"
work=$(mktemp -d "$_wu_tmp/wiz-uninst.XXXXXX") || exit 1
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

HIMMELCTL_BIN_DIR="$(winpath "$work/isolated-bin")"
export HIMMELCTL_BIN_DIR

build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  for _t in "${_present[@]}"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

build_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/install"
  cat > "$_d/scripts/uninstall.sh" <<STUB
#!/usr/bin/env bash
printf 'uninstall.sh: %s HIMMEL_UNINSTALL_REAL_HOME=%s\n' "\$*" "\${HIMMEL_UNINSTALL_REAL_HOME:-unset}" >> "$_d/uninstall-calls.log"
exit 0
STUB
  chmod +x "$_d/scripts/uninstall.sh"
  cat > "$_d/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    { "id": "fixture-unwire", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "file-exists", "path": "untracked.marker" }, "removable": "full-offboard-only" },
    { "id": "fixture-advise", "kind": "dep", "scopes": ["user"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "dep", "cmd": "node" }, "removable": "full-offboard-only", "offboard": "advise" },
    { "id": "fixture-keep", "kind": "vault", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [], "probe": { "type": "file-exists", "path": "{vaultPath}/.marker" }, "removable": "full-offboard-only", "offboard": "keep" }
  ]
}
JSON
}

sh_help=$(bash "$repo_root/scripts/uninstall.sh" --help 2>&1)
grepq "$sh_help" -F -- '--yes' \
  || fail "flag-assertion: uninstall.sh --help is missing derivable flag '--yes' (script-flag drift)"
echo "ok: caseA flag-assertion guard -- uninstall.sh usage carries the --yes flag the wizard always derives"

stubB="$work/caseB"; mkdir -p "$stubB"
cB=$(build_path "$stubB" bash git jq python3 npm -- )
hB="$work/hB"; mkdir -p "$hB"
fixtureB="$work/caseB-fixture"; build_fixture "$fixtureB"
set +e
out=$(PATH="$cB" HOME="$hB" USERPROFILE="$(winpath "$hB")" HIMMELCTL_CACHE_DIR="$(winpath "$hB.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hB.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureB")" \
      "$node_bin" "$wizard" uninstall --dry-run \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseB: dry-run should exit 0 (got rc=$rc): $out"
grepq "$out" -E 'derived:.*bash .*uninstall\.sh --dry-run$' \
  || fail "caseB(posix): expected 'bash .../uninstall.sh --dry-run' (got: $out)"
grepq "$out" 'Proceed?' \
  && fail "caseB: --dry-run must NOT show the confirm prompt (got: $out)"
[ -f "$fixtureB/uninstall-calls.log" ] \
  || fail "caseB: --dry-run must run the executor in dry-run mode (no call log)"
callsB=$(cat "$fixtureB/uninstall-calls.log")
grepq "$callsB" -F -- 'uninstall.sh: --dry-run HIMMEL_UNINSTALL_REAL_HOME=unset' \
  || fail "caseB(posix): expected exactly '--dry-run' with the real-home fence unset (got: $callsB)"
echo "ok: caseB --dry-run -> derived plan printed, executor run with --dry-run only, nothing asked, HIMMEL_UNINSTALL_REAL_HOME never set"

stubC="$work/caseC"; mkdir -p "$stubC"
cC=$(build_path "$stubC" bash git jq python3 npm -- )
hC="$work/hC"; mkdir -p "$hC"
fixtureC="$work/caseC-fixture"; build_fixture "$fixtureC"
set +e
out=$(PATH="$cC" HOME="$hC" USERPROFILE="$(winpath "$hC")" HIMMELCTL_CACHE_DIR="$(winpath "$hC.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hC.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureC")" \
      "$node_bin" "$wizard" uninstall \
      <<<"n" 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "caseC: piped n without --yes should refuse with rc=2 (got rc=$rc): $out"
grepq "$out" 'Proceed?' \
  && fail "caseC: non-interactive input must NOT show the confirm prompt (got: $out)"
grepq "$out" -F 'non-interactive run without --yes — aborting (fail-closed)' \
  || fail "caseC: expected the fail-closed refusal message (got: $out)"
grepq "$out" -F 'declined; nothing run' \
  && fail "caseC: piped n must NOT be reported as a human decline (got: $out)"
[ -f "$fixtureC/uninstall-calls.log" ] \
  && fail "caseC: piped n must NOT invoke uninstall.sh (got: $(cat "$fixtureC/uninstall-calls.log"))"
echo "ok: caseC piped n without --yes -> uninstall script not invoked, rc=2"

stubD="$work/caseD"; mkdir -p "$stubD"
cD=$(build_path "$stubD" bash git jq python3 npm -- )
hD="$work/hD"; mkdir -p "$hD"
fixtureD="$work/caseD-fixture"; build_fixture "$fixtureD"
set +e
out=$(PATH="$cD" HOME="$hD" USERPROFILE="$(winpath "$hD")" HIMMELCTL_CACHE_DIR="$(winpath "$hD.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hD.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureD")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseD: accept should exit 0 (got rc=$rc): $out"
[ -f "$fixtureD/uninstall-calls.log" ] \
  || fail "caseD: an explicit --yes accept should invoke uninstall.sh (out: $out)"
grep -q -- '--yes' "$fixtureD/uninstall-calls.log" \
  || fail "caseD(posix): expected uninstall.sh to be called with --yes (got: $(cat "$fixtureD/uninstall-calls.log"))"
grep -q 'HIMMEL_UNINSTALL_REAL_HOME=1' "$fixtureD/uninstall-calls.log" \
  || fail "caseD(posix): expected HIMMEL_UNINSTALL_REAL_HOME=1 in the child env (got: $(cat "$fixtureD/uninstall-calls.log"))"
echo "ok: caseD explicit --yes accept (closed stdin) -> uninstall script invoked with --yes/-Yes, HIMMEL_UNINSTALL_REAL_HOME=1"

stubE="$work/caseE"; mkdir -p "$stubE"
cE=$(build_path "$stubE" bash git jq python3 npm -- )
hE="$work/hE"; mkdir -p "$hE"
fixtureE="$work/caseE-fixture"; build_fixture "$fixtureE"
set +e
out=$(PATH="$cE" HOME="$hE" USERPROFILE="$(winpath "$hE")" HIMMELCTL_CACHE_DIR="$(winpath "$hE.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hE.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureE")" \
      "$node_bin" "$wizard" uninstall \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "caseE: closed stdin without --yes should refuse with rc=2 (got rc=$rc): $out"
grepq "$out" -F 'non-interactive run without --yes — aborting (fail-closed)' \
  || fail "caseE: expected the fail-closed refusal message on EOF (got: $out)"
grepq "$out" -F 'declined; nothing run' \
  && fail "caseE: EOF must NOT be reported as a human decline (got: $out)"
[ -f "$fixtureE/uninstall-calls.log" ] \
  && fail "caseE: a closed stdin (no explicit answer) must NEVER run uninstall unattended (got: $(cat "$fixtureE/uninstall-calls.log"))"
echo "ok: caseE closed stdin (no answer) -> refuses with rc=2, uninstall never runs unattended"

stubF="$work/caseF"; mkdir -p "$stubF"
cF=$(build_path "$stubF" bash git jq python3 npm -- )
hF="$work/hF"; mkdir -p "$hF"
fixtureF="$work/caseF-fixture"; build_fixture "$fixtureF"
binF="$work/caseF-bin"; mkdir -p "$binF"
cat > "$binF/himmelctl" <<'STUB'
#!/usr/bin/env sh
# generated by himmelctl
exec node "/x/himmelctl.js" "$@"
STUB
cat > "$binF/himmelctl.js" <<'STUB'
'use strict';
// generated by himmelctl
require('/x/himmelctl.js');
STUB
printf 'third-party\n' > "$binF/himmelctl.cmd"
set +e
out=$(PATH="$cF" HOME="$hF" USERPROFILE="$(winpath "$hF")" HIMMELCTL_CACHE_DIR="$(winpath "$hF.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hF.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureF")" \
      HIMMELCTL_BIN_DIR="$(winpath "$binF")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseF: accept should exit 0 (got rc=$rc): $out"
[ -f "$fixtureF/uninstall-calls.log" ] \
  || fail "caseF: an explicit --yes accept should invoke the uninstall script (out: $out)"
[ ! -e "$binF/himmelctl" ] || fail "caseF: marked himmelctl launcher should be removed"
[ ! -e "$binF/himmelctl.js" ] || fail "caseF: marked himmelctl.js loader should be removed"
[ -f "$binF/himmelctl.cmd" ] || fail "caseF: unmarked himmelctl.cmd must NOT be removed"
[ "$(cat "$binF/himmelctl.cmd")" = 'third-party' ] || fail "caseF: unmarked himmelctl.cmd was mutated"
echo "ok: caseF uninstall removes marked PATH launchers, leaves unmarked files untouched"

stubG="$work/caseG"; mkdir -p "$stubG"
cG=$(build_path "$stubG" bash git jq python3 npm -- )
hG="$work/hG"; mkdir -p "$hG"
fixtureG="$work/caseG-fixture"; build_fixture "$fixtureG"
cat > "$fixtureG/scripts/uninstall.sh" <<STUB
#!/usr/bin/env bash
printf 'uninstall.sh FAIL: %s\n' "\$*" >> "$fixtureG/uninstall-calls.log"
exit 1
STUB
chmod +x "$fixtureG/scripts/uninstall.sh"
binG="$work/caseG-bin"; mkdir -p "$binG"
cat > "$binG/himmelctl.js" <<'STUB'
'use strict';
// generated by himmelctl
require('/x/himmelctl.js');
STUB
cat > "$binG/himmelctl" <<'STUB'
#!/usr/bin/env sh
# generated by himmelctl
exec node "/x/himmelctl.js" "$@"
STUB
set +e
out=$(PATH="$cG" HOME="$hG" USERPROFILE="$(winpath "$hG")" HIMMELCTL_CACHE_DIR="$(winpath "$hG.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hG.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=1 \
      HIMMELCTL_REPO_ROOT="$(winpath "$fixtureG")" \
      HIMMELCTL_BIN_DIR="$(winpath "$binG")" \
      "$node_bin" "$wizard" uninstall --yes \
      </dev/null 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "caseG: a failed teardown must propagate nonzero rc (got rc=$rc): $out"
[ -f "$fixtureG/uninstall-calls.log" ] \
  || fail "caseG: the teardown stub should still have been invoked (out: $out)"
[ -f "$binG/himmelctl.js" ] || fail "caseG: a failed teardown must NOT remove the marked loader (it strands the machine with no himmelctl for the retry)"
[ -f "$binG/himmelctl" ] || fail "caseG: a failed teardown must NOT remove the marked launcher"
grepq "$out" 'launchers left in place' || fail "caseG: expected a retry warning preserving the launchers (got: $out)"
echo "ok: caseG failed teardown preserves marked PATH launchers + warns (no stranded machine)"

banner_for() {
  local _c="$1" _purge="$2" _sed="$3" _fx="$work/caseH-$1-fixture" _h
  _h=$(mktemp -d "$work/hH.XXXXXX") || exit 1
  build_fixture "$_fx"
  if [ "$_sed" != none ]; then
    if [ -n "$_sed" ]; then sed -e "$_sed" "$repo_root/scripts/install/uninstall-manifest.tsv" > "$_fx/scripts/install/uninstall-manifest.tsv"
    else cp "$repo_root/scripts/install/uninstall-manifest.tsv" "$_fx/scripts/install/uninstall-manifest.tsv"; fi
  fi
  local _stub="$work/caseH-$1-stub"; mkdir -p "$_stub"
  local _p; _p=$(build_path "$_stub" bash git jq python3 npm -- )
  local _args=(uninstall --dry-run); [ "$_purge" = 1 ] && _args+=(--purge-state)
  PATH="$_p" HOME="$_h" USERPROFILE="$(winpath "$_h")" HIMMELCTL_CACHE_DIR="$(winpath "$_h.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$_h.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$(winpath "$_fx")" \
    "$node_bin" "$wizard" "${_args[@]}" </dev/null 2>&1
}
KEEP_CH=$'s/^telegram-channel\tstate/telegram-channel\tkeep/'
outH1=$(banner_for h1 0 "$KEEP_CH")
grepq "$outH1" -F 'telegram pairing (telegram-channel): KEPT (manifest class keep)' \
  || fail "caseH1: a keep-classed telegram-channel must be named KEPT by class (got: $outH1)"
grepq "$outH1" -F 'bridge state (telegram-bridge): KEPT (manifest class state; --purge-state removes it)' \
  || fail "caseH1: the state-classed bridge row must say --purge-state removes it (got: $outH1)"
grepq "$outH1" -F 'is KEPT — pass --purge-state to remove it' \
  && fail "caseH1: the blanket 'pass --purge-state to remove it' claim must not survive a keep row (got: $outH1)"
outH2=$(banner_for h2 1 "$KEEP_CH")
grepq "$outH2" -F 'telegram pairing (telegram-channel): KEPT (manifest class keep)' \
  || fail "caseH2: --purge-state must not claim a keep row is removed (got: $outH2)"
grepq "$outH2" -F 'bridge state (telegram-bridge): REMOVED (--purge-state)' \
  || fail "caseH2: the state row IS removed by --purge-state (got: $outH2)"
grepq "$outH2" -F 'is REMOVED too' \
  && fail "caseH2: the blanket 'REMOVED too' claim must not survive a keep row (got: $outH2)"
outH3=$(banner_for h3 0 $'s/^telegram-bridge\tstate/telegram-bridge\tcode/')
grepq "$outH3" -F 'bridge state (telegram-bridge): REMOVED (manifest class code)' \
  || fail "caseH3: a code-classed row is always removed (got: $outH3)"
outH4=$(banner_for h4 0 "")
grepq "$outH4" -F 'operator state (telegram pairing, bridge state) is KEPT — pass --purge-state to remove it.' \
  || fail "caseH4: shipped default banner (no purge) changed (got: $outH4)"
outH4p=$(banner_for h4p 1 "")
grepq "$outH4p" -F -- '--purge-state: operator state (telegram pairing, bridge state) is REMOVED too.' \
  || fail "caseH4: shipped default banner (--purge-state) changed (got: $outH4p)"
outH5=$(banner_for h5 1 none)
grepq "$outH5" -F 'see the plan uninstall.sh prints' \
  || fail "caseH5: an unreadable manifest must defer to the uninstall.sh plan (got: $outH5)"
grepq "$outH5" -F 'is REMOVED too' \
  && fail "caseH5: an unreadable manifest must not produce a removal claim (got: $outH5)"
echo "ok: caseH banner derives per-row telegram state from the manifest classes (keep/code/state/unreadable)"

build_fixture_qmd() {
  local _d="$1"
  build_fixture "$_d"
  cat > "$_d/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    { "id": "fixture-unwire", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "file-exists", "path": "untracked.marker" }, "removable": "full-offboard-only" },
    { "id": "fixture-advise", "kind": "dep", "scopes": ["user"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "dep", "cmd": "node" }, "removable": "full-offboard-only", "offboard": "advise" },
    { "id": "qmd-binary", "kind": "dep", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [], "probe": { "type": "cmd:has_qmd" }, "removable": "full-offboard-only", "offboard": "advise" },
    { "id": "qmd-index", "kind": "vault", "scopes": ["user"], "profiles": ["luna", "all"], "deps": ["qmd-binary"], "probe": { "type": "qmd-index", "collections": ["himmel"] }, "removable": "full-offboard-only", "offboard": "keep" },
    { "id": "fixture-keep", "kind": "vault", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [], "probe": { "type": "file-exists", "path": "{vaultPath}/.marker" }, "removable": "full-offboard-only", "offboard": "keep" }
  ]
}
JSON
  printf 'qmd-fork\tstate\tqmd\tfile\t-\t{HOME}/.himmel/qmd-fork\t8\tthe qmd fork checkout, its bun-global symlink and its index collection\tsymlink,file,collection\n' \
    > "$_d/scripts/install/uninstall-manifest.tsv"
}

build_fixture_qmd_backslash() {
  local _d="$1"
  build_fixture "$_d"
  cat > "$_d/scripts/install/manifest.json" <<'JSON'
{
  "schemaVersion": 2,
  "harness": "claude",
  "items": [
    { "id": "fixture-unwire", "kind": "wiring", "scopes": ["project"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "file-exists", "path": "untracked.marker" }, "removable": "full-offboard-only" },
    { "id": "fixture-advise", "kind": "dep", "scopes": ["user"], "profiles": ["core", "all"], "deps": [], "probe": { "type": "dep", "cmd": "node" }, "removable": "full-offboard-only", "offboard": "advise" },
    { "id": "qmd-binary", "kind": "dep", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [], "probe": { "type": "cmd:has_qmd" }, "removable": "full-offboard-only", "offboard": "advise" },
    { "id": "qmd-index", "kind": "vault", "scopes": ["user"], "profiles": ["luna", "all"], "deps": ["qmd-binary"], "probe": { "type": "qmd-index", "collections": ["himmel"] }, "removable": "full-offboard-only", "offboard": "keep" },
    { "id": "fixture-keep", "kind": "vault", "scopes": ["user"], "profiles": ["luna", "all"], "deps": [], "probe": { "type": "file-exists", "path": "{vaultPath}/.marker" }, "removable": "full-offboard-only", "offboard": "keep" }
  ]
}
JSON
  printf 'qmd-fork\tstate\tqmd\tfile\t-\t{HOME}\\.himmel\\qmd-fork\t8\tthe qmd fork checkout, its bun-global symlink and its index collection\tsymlink,file,collection\n' \
    > "$_d/scripts/install/uninstall-manifest.tsv"
}

stubI="$work/caseI"; mkdir -p "$stubI"
cI=$(build_path "$stubI" bash git jq python3 npm -- )
hI="$work/hI"; mkdir -p "$hI/.himmel/qmd-fork"
printf '0123456789' > "$hI/.himmel/qmd-fork/payload"
fixtureI="$work/caseI-fixture"; build_fixture_qmd "$fixtureI"
set +e
outI1=$(PATH="$cI" HOME="$hI" USERPROFILE="$(winpath "$hI")" HIMMELCTL_CACHE_DIR="$(winpath "$hI.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hI.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
       HIMMELCTL_REPO_ROOT="$(winpath "$fixtureI")" \
       "$node_bin" "$wizard" uninstall --dry-run \
       </dev/null 2>&1); rcI1=$?
set -e
[ "$rcI1" -eq 0 ] || fail "caseI1: dry-run should exit 0 (got rc=$rcI1): $outI1"
grepq "$outI1" -E -- "qmd-binary \\(${hI}[/\\\\]\\.himmel[/\\\\]qmd-fork, 10 B\\)" \
  || fail "caseI1: expected qmd-binary's resolved path + size (got: $outI1)"
grepq "$outI1" -F -- 'qmd-fork, 10 B) [stays, unless --purge-state asks and you say yes]' \
  || fail "caseI1: the plan must say the search tool stays unless --purge-state asks (got: $outI1)"
grepq "$outI1" -F -- 'left untouched (your data): qmd-index, fixture-keep' \
  || fail "caseI1: the plan must list the index as left untouched, without a path (got: $outI1)"
grepq "$outI1" -F -- 'qmd-index (' \
  && fail "caseI1: the plan must not show the index with the checkout's path (got: $outI1)"
jq -e '[.items[] | select(.id == "qmd-index" or .id == "qmd-himmel-collection") | .offboard] == ["keep", "keep"]' \
  "$repo_root/scripts/install/manifest.json" >/dev/null \
  || fail "caseI1: the shipped manifest must keep both index items on uninstall"
grepq "$outI1" -E -- ': fixture-unwire$' \
  || fail "caseI1: fixture-unwire must print bare, unchanged (got: $outI1)"
grepq "$outI1" -F -- 'fixture-advise' \
  || fail "caseI1: fixture-advise must print bare, unchanged (got: $outI1)"
grepq "$outI1" -F -- 'fixture-advise (' \
  && fail "caseI1: fixture-advise (non-qmd) must NOT gain a resolved-path suffix (got: $outI1)"
echo "ok: caseI1 dry-run advisory plan shows qmd-binary's resolved path + on-disk size and that it stays, the index as left untouched, other items unchanged"

hI2="$work/hI2"; mkdir -p "$hI2"
set +e
outI2=$(PATH="$cI" HOME="$hI2" USERPROFILE="$(winpath "$hI2")" HIMMELCTL_CACHE_DIR="$(winpath "$hI2.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hI2.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
       HIMMELCTL_REPO_ROOT="$(winpath "$fixtureI")" \
       "$node_bin" "$wizard" uninstall --dry-run \
       </dev/null 2>&1); rcI2=$?
set -e
[ "$rcI2" -eq 0 ] || fail "caseI2: dry-run should exit 0 (got rc=$rcI2): $outI2"
grepq "$outI2" -E -- "qmd-binary \\(${hI2}[/\\\\]\\.himmel[/\\\\]qmd-fork, absent\\)" \
  || fail "caseI2: expected qmd-binary to print 'absent' for a missing path (got: $outI2)"
echo "ok: caseI2 dry-run advisory plan prints 'absent' when the qmd-fork path does not exist"

if [ "$(id -u)" = 0 ]; then
  echo "SKIP - caseI3 needs a non-root permission error (root reads mode-000 dirs)"
else
  hI3="$work/hI3"; mkdir -p "$hI3/.himmel/qmd-fork"
  printf '0123456789' > "$hI3/.himmel/qmd-fork/payload"
  chmod 000 "$hI3/.himmel"
  set +e
  outI3=$(PATH="$cI" HOME="$hI3" USERPROFILE="$(winpath "$hI3")" HIMMELCTL_CACHE_DIR="$(winpath "$hI3.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hI3.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
         HIMMELCTL_REPO_ROOT="$(winpath "$fixtureI")" \
         "$node_bin" "$wizard" uninstall --dry-run \
         </dev/null 2>&1); rcI3=$?
  set -e
  chmod 700 "$hI3/.himmel"
  [ "$rcI3" -eq 0 ] || fail "caseI3: dry-run should exit 0 (got rc=$rcI3): $outI3"
  grepq "$outI3" -F -- "qmd-binary ($hI3/.himmel/qmd-fork, size unknown)" \
    || fail "caseI3: expected qmd-binary to print 'size unknown' for a permission error (got: $outI3)"
  grepq "$outI3" -F -- "qmd-binary ($hI3/.himmel/qmd-fork, absent)" \
    && fail "caseI3: a permission error must not print 'absent' (got: $outI3)"
  echo "ok: caseI3 dry-run advisory plan prints 'size unknown' (not 'absent') when the qmd-fork path exists but is unreadable"
fi

hI4="$work/hI4"; mkdir -p "$hI4/.himmel/qmd-fork"
i=0
while [ "$i" -le 5000 ]; do
  : > "$hI4/.himmel/qmd-fork/f$i"
  i=$((i + 1))
done
set +e
outI4=$(PATH="$cI" HOME="$hI4" USERPROFILE="$(winpath "$hI4")" HIMMELCTL_CACHE_DIR="$(winpath "$hI4.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hI4.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
       HIMMELCTL_REPO_ROOT="$(winpath "$fixtureI")" \
       "$node_bin" "$wizard" uninstall --dry-run \
       </dev/null 2>&1); rcI4=$?
set -e
[ "$rcI4" -eq 0 ] || fail "caseI4: dry-run should exit 0 (got rc=$rcI4): $outI4"
grepq "$outI4" -E -- "qmd-binary \\(${hI4}[/\\\\]\\.himmel[/\\\\]qmd-fork, size unknown\\)" \
  || fail "caseI4: expected qmd-binary to print 'size unknown' once the walk exceeds its entry bound (got: $outI4)"
echo "ok: caseI4 dry-run advisory plan prints 'size unknown' (not a byte count) once the qmd-fork tree exceeds the walk's entry bound"

hI5="$work/hI5"; mkdir -p "$hI5/.himmel/qmd-fork"
printf '0123456789' > "$hI5/.himmel/qmd-fork/payload"
fixtureI5="$work/caseI5-fixture"; build_fixture_qmd_backslash "$fixtureI5"
set +e
outI5=$(PATH="$cI" HOME="$hI5" USERPROFILE="$(winpath "$hI5")" HIMMELCTL_CACHE_DIR="$(winpath "$hI5.himmelctl-cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$hI5.himmelctl-cache/luna-config.json")" HIMMELCTL_INTERACTIVE=0 \
       HIMMELCTL_REPO_ROOT="$(winpath "$fixtureI5")" \
       "$node_bin" "$wizard" uninstall --dry-run \
       </dev/null 2>&1); rcI5=$?
set -e
[ "$rcI5" -eq 0 ] || fail "caseI5: dry-run should exit 0 (got rc=$rcI5): $outI5"
grepq "$outI5" -E -- "qmd-binary \\(${hI5}[/\\\\]\\.himmel[/\\\\]qmd-fork, 10 B\\)" \
  || fail "caseI5: expected qmd-binary's backslash-separated {HOME} row to resolve to the real nested path + size (got: $outI5)"
echo "ok: caseI5 dry-run advisory plan resolves a {HOME}\\.himmel\\qmd-fork manifest row (backslash separator) to the real nested path + size, matching the forward-slash row in caseI1"

binJ="$work/caseJ-bin"; mkdir -p "$binJ"
for _t in bash env sed grep awk tr sort head tail cut wc cat ls rm cp mv ln mkdir chmod \
          basename dirname stat readlink mktemp uname date id find xargs jq node git python3; do
  link_hermetic_tool "$_t" "$binJ"
done
printf '#!/usr/bin/env bash\necho "[]"\n' > "$binJ/claude"; chmod +x "$binJ/claude"
hJ="$work/hJ"; cloneJ="$hJ/clone"; git init -q "$cloneJ"
mkdir -p "$cloneJ/scripts" "$cloneJ/docs/setup"
cp -R "$repo_root/scripts/lib" "$repo_root/scripts/machine-setup" "$cloneJ/scripts/"
cp "$repo_root/docs/setup/user-scope-claude-md-template.md" "$cloneJ/docs/setup/"
oldJ="$hJ/.hermes/hermes-agent/.hermes/bin"
cacheJ="$hJ/.claude/himmel"
mkdir -p "$oldJ" "$hJ/.claude" "$cacheJ"
printf '#!/usr/bin/env bash\ntouch "%s"\n' "$work/caseJ-ran" > "$oldJ/hermes"
chmod +x "$oldJ/hermes"
cp "$oldJ/hermes" "$binJ/hermes"
printf '{"providers":{}}\n' > "$hJ/.hermes/auth.json"
printf '{}\n' > "$hJ/.claude/settings.json"
printf '%s\n' '{"role":"adopter","tier":"standard","scope":"user","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":["hermes"],"lanesMeaningful":true,"alwaysOn":false}' > "$cacheJ/install-profile.json"
printf '%s\n' '{"schemaVersion":1,"harness":"claude","targets":{"user":{"items":{"hermes-checkout":{"enabled":true,"overrides":{}},"hermes-lanes":{"enabled":true,"overrides":{}}}}}}' > "$cacheJ/state.json"
snapJ() { (cd "$hJ/.hermes" && find . -exec ls -ld {} + | awk '{print $1, $NF}' | sort && find . -type f -exec cksum {} + | sort); }
beforeJ=$(snapJ)
namesOld() { grepq "${1//hermes-artifact-design/}" -i 'hermes'; }
namesOld 'install: hermes-artifact-design@himmel; hermes not installed' || fail "caseJ: a bare mention beside the plugin name must still be refused"
namesOld 'install: hermes-artifact-design@himmel' && fail "caseJ: the plugin name alone must pass"
for _mode in --dry-run --yes; do
  set +e
  outJ=$(cd "$cloneJ" && PATH="$binJ" HOME="$hJ" USERPROFILE="$hJ" HIMMELCTL_CACHE_DIR="$cacheJ" HIMMEL_PROVENANCE_DIR="$cacheJ/provenance" HIMMEL_LUNA_CONFIG_PATH="$cacheJ/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
         HIMMELCTL_REPO_ROOT="$repo_root" HIMMEL_UNINSTALL_REPO_ROOT="$cloneJ" BRIDGE_ROOT="$hJ/.claude/channels/bridge" TELEGRAM_CHANNEL_DIR="$hJ/.claude/channels/telegram" \
         "$node_bin" "$wizard" uninstall "$_mode" </dev/null 2>&1); rcJ=$?
  set -e
  [ "$rcJ" -eq 0 ] || fail "caseJ $_mode: uninstall should exit 0 (got rc=$rcJ): $outJ"
  namesOld "$outJ" && fail "caseJ $_mode: the retired tool must not be named: $(grep -i hermes <<< "$outJ")"
  [ "$(snapJ)" = "$beforeJ" ] || fail "caseJ $_mode: ~/.hermes changed"
  [ ! -e "$work/caseJ-ran" ] || fail "caseJ $_mode: the old launcher ran"
done
echo "ok: caseJ real uninstall of an old install, dry and wet: the retired tool is not named and its folder is byte-identical"

echo "PASS"

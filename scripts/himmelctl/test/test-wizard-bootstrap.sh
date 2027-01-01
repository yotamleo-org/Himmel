#!/usr/bin/env bash
# test-wizard-bootstrap.sh: hermetic tests for scripts/himmelctl/bootstrap.sh (darwin brew / linux apt) against a throwaway repo-root fixture.

set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

repo_root=$(git rev-parse --show-toplevel)
bootstrap_sh="$repo_root/scripts/himmelctl/bootstrap.sh"
[ -f "$bootstrap_sh" ] || { echo "FAIL: $bootstrap_sh not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v bash >/dev/null 2>&1 || { echo "FAIL: bash required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)
bash_bin=$(command -v bash)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"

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

build_bin_js_fixture() {
  local _d="$1"
  mkdir -p "$_d/scripts/himmelctl"
  cat > "$_d/scripts/himmelctl/bin.js" <<'STUB'
const fs = require('fs');
const path = require('path');
fs.appendFileSync(
  path.join(__dirname, 'bin-js-calls.log'),
  'bin.js: ' + process.argv.slice(2).join(' ') + '\n'
);
STUB
}

build_sudo_stub() {
  local _dir="$1" _restore="$2"
  cat > "$_dir/sudo" <<STUB
#!/usr/bin/env bash
printf 'sudo: %s\n' "\$*" >> "$_dir/install-calls.log"
STUB
  if [ "$_restore" = "1" ]; then
    cat >> "$_dir/sudo" <<STUB
ln -sf "$node_bin" "$_dir/node" 2>/dev/null || cp "$node_bin" "$_dir/node"
chmod +x "$_dir/node" 2>/dev/null || true
STUB
  fi
  echo 'exit 0' >> "$_dir/sudo"
  chmod +x "$_dir/sudo"
  build_brew_stub "$_dir" "$_restore" 0
}

build_brew_stub() {
  local _dir="$1" _restore="$2" _rc="$3"
  cat > "$_dir/brew" <<STUB
#!/usr/bin/env bash
printf 'brew: %s\n' "\$*" >> "$_dir/install-calls.log"
STUB
  if [ "$_restore" = "1" ]; then
    cat >> "$_dir/brew" <<STUB
ln -sf "$node_bin" "$_dir/node" 2>/dev/null || cp "$node_bin" "$_dir/node"
chmod +x "$_dir/node" 2>/dev/null || true
STUB
  fi
  echo "exit $_rc" >> "$_dir/brew"
  chmod +x "$_dir/brew"
}

build_aptget_stub() {
  local _dir="$1"
  cat > "$_dir/apt-get" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$_dir/apt-get"
}

needs="$work/needs"; mkdir -p "$needs"
for t in t3 git codex; do printf '#!/bin/sh\nexit 0\n' > "$needs/$t"; chmod +x "$needs/$t"; done

stubA="$work/shA"; mkdir -p "$stubA"
cA=$(build_path "$stubA" uname node -- )
fixtureA="$work/shA-fixture"; build_bin_js_fixture "$fixtureA"
set +e
out=$(PATH="$cA" HIMMELCTL_REPO_ROOT="$fixtureA" \
      "$bash_bin" "$bootstrap_sh" --default-scope user 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA(sh): node-present should exit 0 (got rc=$rc): $out"
grepq "$out" 'node found' \
  || fail "caseA(sh): expected the node-found hand-off message (got: $out)"
[ -f "$fixtureA/scripts/himmelctl/bin-js-calls.log" ] \
  || fail "caseA(sh): expected bin.js to be invoked (out: $out)"
grep -q '^bin.js: install --default-scope user$' "$fixtureA/scripts/himmelctl/bin-js-calls.log" \
  || fail "caseA(sh): expected bin.js invoked with 'install --default-scope user'"
[ -f "$stubA/install-calls.log" ] \
  && fail "caseA(sh): node-present short-circuit must NOT invoke the platform installer"
echo "ok: caseA(sh) node present -> short-circuits straight to hand-off, installer never invoked"

stubB="$work/shB"; mkdir -p "$stubB"
build_sudo_stub "$stubB" 0
cB=$(build_path "$stubB" uname dirname bash ln cp -- node)
fixtureB="$work/shB-fixture"; build_bin_js_fixture "$fixtureB"
set +e
out=$(PATH="$cB" HIMMELCTL_REPO_ROOT="$fixtureB" \
      "$bash_bin" "$bootstrap_sh" --dry-run 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseB(sh): --dry-run should exit 0 (got rc=$rc): $out"
grepq "$out" 'install plan' \
  || fail "caseB(sh): expected the install-plan line (got: $out)"
grepq "$out" 'hand-off after install' \
  || fail "caseB(sh): expected the hand-off line (got: $out)"
[ -f "$stubB/install-calls.log" ] \
  && fail "caseB(sh): --dry-run must NOT invoke the installer"
[ -f "$fixtureB/scripts/himmelctl/bin-js-calls.log" ] \
  && fail "caseB(sh): --dry-run must NOT invoke bin.js"
echo "ok: caseB(sh) --dry-run node-absent -> plan+hand-off printed, nothing mutated"

stubC="$work/shC"; mkdir -p "$stubC"
build_sudo_stub "$stubC" 0
build_aptget_stub "$stubC"
cC=$(build_path "$stubC" uname dirname bash ln cp -- node)
fixtureC="$work/shC-fixture"; build_bin_js_fixture "$fixtureC"
set +e
out=$(PATH="$needs:$cC" HIMMELCTL_REPO_ROOT="$fixtureC" \
      "$bash_bin" "$bootstrap_sh" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "caseC(sh): node-still-absent-after-install should exit nonzero (got rc=$rc): $out"
[ -f "$stubC/install-calls.log" ] \
  || fail "caseC(sh): expected the installer to have been invoked (out: $out)"
reruns=$(printf '%s' "$out" | grep -c 're-run')
[ "$reruns" -eq 1 ] \
  || fail "caseC(sh): expected exactly ONE re-run line, got $reruns (out: $out)"
[ -f "$fixtureC/scripts/himmelctl/bin-js-calls.log" ] \
  && fail "caseC(sh): must NOT chain to bin.js when node is still unresolvable"
echo "ok: caseC(sh) node absent, install doesn't refresh PATH -> single re-run line, no blind chain"

stubD="$work/shD"; mkdir -p "$stubD"
build_sudo_stub "$stubD" 1
build_aptget_stub "$stubD"
cD=$(build_path "$stubD" uname dirname bash ln cp -- node)
fixtureD="$work/shD-fixture"; build_bin_js_fixture "$fixtureD"
set +e
out=$(PATH="$needs:$cD" HIMMELCTL_REPO_ROOT="$fixtureD" \
      "$bash_bin" "$bootstrap_sh" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseD(sh): should exit 0 once node becomes resolvable (got rc=$rc): $out"
[ -f "$stubD/install-calls.log" ] \
  || fail "caseD(sh): expected the installer to have been invoked (out: $out)"
[ -f "$fixtureD/scripts/himmelctl/bin-js-calls.log" ] \
  || fail "caseD(sh): expected bin.js to be chained to once node is resolvable (out: $out)"
grep -q 'install' "$fixtureD/scripts/himmelctl/bin-js-calls.log" \
  || fail "caseD(sh): expected bin.js invoked with the 'install' arg"
echo "ok: caseD(sh) node absent, install refreshes PATH -> chains to bin.js"

stubF="$work/shF"; mkdir -p "$stubF"
build_sudo_stub "$stubF" 0
cF=$(build_path "$stubF" uname dirname bash ln cp -- node)
fixtureF="$work/shF-fixture"; build_bin_js_fixture "$fixtureF"
set +e
out=$(PATH="$cF" HIMMELCTL_REPO_ROOT="$fixtureF" \
      "$bash_bin" "$bootstrap_sh" --dry-run 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseF(sh): --dry-run should exit 0 (got rc=$rc): $out"
case "$(uname -s)" in
  Darwin)
    grepq "$out" -E 'install plan: brew install node bun' \
      || fail "caseF(sh,darwin): expected 'brew install node bun' in the plan (got: $out)"
    ;;
  *)
    grepq "$out" -E 'install plan: sudo apt-get install -y nodejs npm$' \
      || fail "caseF(sh,non-darwin): expected 'sudo apt-get install -y nodejs npm' in the plan (got: $out)"
    grepq "$out" -i 'bun' \
      && fail "caseF(sh,non-darwin): the apt plan/dry-run preview must NOT mention bun (got: $out)"
    ;;
esac
echo "ok: caseF(sh) install plan no longer asks apt for a nonexistent bun package"

stubG="$work/shG"; mkdir -p "$stubG"
build_aptget_stub "$stubG"
cat > "$stubG/sudo" <<STUB
#!/usr/bin/env bash
printf 'sudo: %s\n' "\$*" >> "$stubG/install-calls.log"
exit 1
STUB
chmod +x "$stubG/sudo"
build_brew_stub "$stubG" 0 1
cG=$(build_path "$stubG" uname dirname bash ln cp -- node)
fixtureG="$work/shG-fixture"; build_bin_js_fixture "$fixtureG"
set +e
out=$(PATH="$needs:$cG" HIMMELCTL_REPO_ROOT="$fixtureG" \
      "$bash_bin" "$bootstrap_sh" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "caseG(sh): a genuinely failed install should exit non-zero (got rc=$rc): $out"
[ -f "$stubG/install-calls.log" ] \
  || fail "caseG(sh): expected the installer to have been invoked (out: $out)"
grepq "$out" 'node install failed' \
  || fail "caseG(sh): expected the 'node install failed' message (got: $out)"
grepq "$out" 're-run' \
  && fail "caseG(sh): a genuine install failure must abort BEFORE the re-run/PATH-refresh message (got: $out)"
[ -f "$fixtureG/scripts/himmelctl/bin-js-calls.log" ] \
  && fail "caseG(sh): a genuine install failure must NOT chain to bin.js"
echo "ok: caseG(sh) a genuinely failed apt/brew install -> 'node install failed' printed, aborts immediately, no chain"

stubH="$work/shH"; mkdir -p "$stubH"
build_sudo_stub "$stubH" 0
cH=$(build_path "$stubH" dirname bash -- node apt-get)
cat > "$stubH/uname" <<STUB
#!/usr/bin/env bash
[ "\$1" = "-s" ] && { echo "Linux"; exit 0; }
[ "\$1" = "-r" ] && { echo "99.0-fake"; exit 0; }
exec /usr/bin/uname "\$@"
STUB
chmod +x "$stubH/uname"
fixtureH="$work/shH-fixture"; build_bin_js_fixture "$fixtureH"
set +e
out=$(PATH="$needs:$cH" HIMMELCTL_REPO_ROOT="$fixtureH" \
      "$bash_bin" "$bootstrap_sh" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "caseH(sh): a non-Darwin host without apt-get should fail closed (got rc=$rc): $out"
grepq "$out" -i 'install Node.js' \
  || fail "caseH(sh): expected the 'install Node.js >=18 manually' pointer (got: $out)"
grepq "$out" -i 'Linux' \
  || fail "caseH(sh): expected the detected platform named in the message (got: $out)"
[ -f "$stubH/install-calls.log" ] \
  && fail "caseH(sh): the installer (sudo apt-get) must NOT be invoked when apt-get is absent (got: $out)"
echo "ok: caseH(sh) non-Darwin host without apt-get -> fail-closed manual-install pointer, no sudo apt-get"

stubI="$work/shI"; mkdir -p "$stubI"
build_sudo_stub "$stubI" 1
build_aptget_stub "$stubI"
cI=$(build_path "$stubI" uname dirname bash ln cp -- node t3 git claude codex agy gemini grok)
fixtureI="$work/shI-fixture"; build_bin_js_fixture "$fixtureI"
set +e
out=$(unset T3CODE_HOME; PATH="$cI" HOME="$work/shI-home" HIMMELCTL_REPO_ROOT="$fixtureI" \
      "$bash_bin" "$bootstrap_sh" 2>&1); rc=$?
set -e
[ "$rc" -eq 1 ] || fail "caseI(sh): without T3 Code, git and an agent it should exit 1 (got rc=$rc): $out"
said=$(sed -n 's/^bootstrap: //p' <<<"$out" | grep '^Himmel needs') || fail "caseI(sh): expected the sentence that names what is missing (got: $out)"
[ -f "$stubI/install-calls.log" ] && fail "caseI(sh): node must NOT be installed first (got: $out)"
[ -f "$fixtureI/scripts/himmelctl/bin-js-calls.log" ] && fail "caseI(sh): must NOT chain to bin.js"
mkdir -p "$work/shI-home" "$work/shI-project"
set +e
ctl=$(unset T3CODE_HOME; cd "$work/shI-project" && PATH="$cI" HOME="$work/shI-home" HIMMELCTL_CACHE_DIR="$work/shI-home/cache" HIMMEL_LUNA_CONFIG_PATH="$work/shI-home/luna-config.json" HIMMEL_USER_SCOPE_INSTALL=0 "$node_bin" "$repo_root/scripts/himmelctl/bin.js" install --scope project </dev/null 2>&1)
set -e
[ "$(sed -n 's/^himmelctl: //p' <<<"$ctl" | grep '^Himmel needs')" = "$said" ] || fail "caseI(sh): the installer and the bootstrap must say the same sentence (got: $ctl)"
echo "ok: caseI(sh) T3 Code, git and every agent missing -> one sentence, the installer's own, nothing installed"
mkdir -p "$work/shI-home/.claude/himmel"; printf '{}' > "$work/shI-home/.claude/himmel/state.json"
set +e
out=$(unset T3CODE_HOME; unset HIMMELCTL_CACHE_DIR; PATH="$cI" HOME="$work/shI-home" HIMMELCTL_REPO_ROOT="$fixtureI" \
      "$bash_bin" "$bootstrap_sh" --dry-run 2>&1); rc=$?
set -e
if [ "$rc" -ne 0 ] || grep -q 'Himmel needs' <<<"$out"; then fail "caseI(sh): a computer that has Himmel must not be stopped here (got rc=$rc): $out"; fi
echo "ok: caseI(sh) a computer that already has Himmel -> the installer decides"

dirW="$(mktemp -d)" || exit 1
preloadW="$dirW/force-platform.js"
printf '%s\n' "Object.defineProperty(process, 'platform', { value: 'freebsd' });" > "$preloadW"
outW=$(node -r "$preloadW" "$repo_root/scripts/himmelctl/bin.js" install --dry-run 2>&1) && rcW=0 || rcW=$?
[ "$rcW" -ne 0 ] || fail "caseW: install on an unsupported platform must exit non-zero (got rc=$rcW: $outW)"
grepq "$outW" -i 'not supported' || fail "caseW: expected an unsupported-platform message (got: $outW)"
[ "$(printf '%s\n' "$outW" | grep -c .)" -eq 1 ] || fail "caseW: expected exactly ONE message line (got: $outW)"
rm -rf "$dirW"
echo "ok: caseW unsupported platform -> install exits non-zero with one unsupported-platform message"

echo "PASS"

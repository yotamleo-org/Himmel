#!/usr/bin/env bash
# test-wizard-bootstrap.sh: hermetic tests for scripts/himmelctl/bootstrap.sh against a throwaway repo-root fixture.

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

build_installer_stubs() {
  local _t
  for _t in "$@"; do
    printf '#!/usr/bin/env bash\nprintf "%s: %%s\\n" "$*" >> "%s/install-calls.log"\n' "$_t" "$stub" > "$stub/$_t"
    chmod +x "$stub/$_t"
  done
}

needs="$work/needs"; mkdir -p "$needs"
for t in t3 git codex jq python3 gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' > "$needs/$t"; chmod +x "$needs/$t"; done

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


set +e
out=$(PATH="$cA" HIMMELCTL_REPO_ROOT="$fixtureA" "$bash_bin" "$bootstrap_sh" --dry-run 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "caseA2: a preview with node should exit 0 (got rc=$rc): $out"
grep -q '^bin.js: install --dry-run$' "$fixtureA/scripts/himmelctl/bin-js-calls.log" \
  || fail "caseA2: the preview must be the installer's own preview"
echo "ok: caseA2 node present, --dry-run -> the installer's own preview"

without_node() {
  local _path="$1"; shift
  set +e
  out=$(T3CODE_HOME="${T3_PLACES-$work/empty-home/.t3}" PATH="$_path" HOME="$work/empty-home" HIMMELCTL_REPO_ROOT="$fixture" "$bash_bin" "$bootstrap_sh" "$@" 2>&1); rc=$?
  set -e
  [ ! -e "$stub/install-calls.log" ] || fail "$label: something was installed: $(cat "$stub/install-calls.log")"
  [ ! -e "$fixture/scripts/himmelctl/bin-js-calls.log" ] || fail "$label: the installer was started without node"
  [ -z "$(find "$work/empty-home" -type f)" ] || fail "$label: a file was written in the home folder"
}
stub="$work/shB"; fixture="$work/shB-fixture"; mkdir -p "$stub" "$work/empty-home"; build_bin_js_fixture "$fixture"
build_installer_stubs sudo brew apt-get
no_node=$(build_path "$stub" uname dirname bash -- node t3 git claude codex agy gemini grok jq python3 gitleaks shfmt)
if [ "$(uname -s)" = Darwin ]; then node_part='node (brew install node)'; all_part='node jq python3 gitleaks shfmt (brew install node jq python3 gitleaks shfmt)'
else node_part='nodejs npm (sudo apt-get install -y nodejs npm)'; all_part='nodejs npm jq python3 gitleaks shfmt (sudo apt-get install -y nodejs npm jq python3 gitleaks shfmt)'; fi
begin='bootstrap: Himmel needs T3 Code, git, at least one agent and a few programs. Nothing was installed. Install '
end='; then open a new terminal and run the same command again.'

label="caseB only node missing"; without_node "$needs:$no_node"
if [ "$rc" -ne 1 ] || [ "$out" != "$begin$node_part$end" ]; then fail "$label: got rc=$rc: $out"; fi
echo "ok: $label -> named with its line, nothing installed"

label="caseC a preview without node"; without_node "$needs:$no_node" --dry-run
if [ "$rc" -ne 0 ] || [ "$out" != "$begin$node_part$end" ]; then fail "$label: got rc=$rc: $out"; fi
echo "ok: $label -> the same sentence"

mkdir -p "$work/empty-home/.claude/himmel"
label="caseD everything missing"; without_node "$no_node"
if [ "$rc" -ne 1 ] || ! grepq "$out" -F "$all_part$end"; then fail "$label: got rc=$rc: $out"; fi
said=$(sed -n 's/^bootstrap: \(Himmel needs.*overview)\).*/\1/p' <<<"$out")
[ -n "$said" ] || fail "$label: no agent named: $out"
mkdir -p "$work/shD-project"
set +e
ctl=$(cd "$work/shD-project" && T3CODE_HOME="$work/empty-home/.t3" PATH="$no_node" HOME="$work/empty-home" HIMMELCTL_CACHE_DIR="$work/shD-cache" HIMMEL_LUNA_CONFIG_PATH="$work/shD-cache/luna-config.json" HIMMEL_USER_SCOPE_INSTALL=0 "$node_bin" "$repo_root/scripts/himmelctl/bin.js" install --scope project </dev/null 2>&1)
set -e
[ "$(sed -n 's/^himmelctl: \(Himmel needs.*overview)\).*/\1/p' <<<"$ctl")" = "$said" ] || fail "$label: the installer and the bootstrap must say the same (got: $ctl)"
echo "ok: $label -> one sentence, the installer's own, nothing installed"

mkdir "$work/empty-home/.t3"
label="caseH the folder of T3 Code"; T3_PLACES='' without_node "$no_node"
if [ "$rc" -ne 1 ] || ! grepq "$out" -F 'Nothing was installed. Install git ('; then fail "$label: got rc=$rc: $out"; fi
rmdir "$work/empty-home/.t3"
echo "ok: $label -> T3 Code is not named as missing"

mkdir -p "$work/empty-home/Applications/T3 Code (Beta).app"
label="caseF the app of T3 Code on a Mac, never opened"; T3_PLACES='' without_node "$no_node"
if [ "$rc" -ne 1 ] || ! grepq "$out" -F 'Nothing was installed. Install git ('; then fail "$label: got rc=$rc: $out"; fi
rmdir "$work/empty-home/Applications/T3 Code (Beta).app" "$work/empty-home/Applications"
echo "ok: $label -> T3 Code is not named as missing"

mkdir "$work/mac"; printf '#!/bin/sh\necho Darwin\n' > "$work/mac/uname"; chmod +x "$work/mac/uname"
label="caseG a Mac without git"; without_node "$work/mac:$no_node"
if [ "$rc" -ne 1 ] || ! grepq "$out" -F 'and git (xcode-select --install), and '; then fail "$label: got rc=$rc: $out"; fi
echo "ok: $label -> Apple's own line for git"

rm "$stub/apt-get" "$stub/brew"
label="caseE no package manager that we know"; without_node "$needs:$(scrub_path "$no_node" apt-get brew)"
if [ "$(uname -s)" = Darwin ]; then want='(Homebrew from https://brew.sh, then brew install node)'; else want='nodejs npm (with the package manager of your computer)'; fi
if [ "$rc" -ne 1 ] || ! grepq "$out" -F "$want"; then fail "$label: got rc=$rc: $out"; fi
echo "ok: $label -> says so"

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

#!/usr/bin/env bash
# test-wizard-noinstall-guard.sh: the "no new install logic" guard; statically asserts bin.js's only side effects.
# Who may add a script to the allow-set below: the operator or the chief, each with the reason in the pull request. A builder asks the chief first.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }

script_exec_files=(
  "$wizard"
  "$repo_root/scripts/himmelctl/lib/launcher.js"
  "$repo_root/scripts/himmelctl/lib/uninstall-wrapper.js"
)
for f in "${script_exec_files[@]}"; do
  [ -f "$f" ] || { echo "FAIL: $f not found" >&2; exit 1; }
done

fail() { echo "FAIL: $1" >&2; exit 1; }

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

allow_full="$work/allow-full.txt"
cat > "$allow_full" <<'NAMES'
check-user-slug.sh
preflight-adopter.sh
claude-version.sh
user-scope-install.sh
setup.sh
adopt.sh
wire-luna-vault.sh
luna-upgrade-all.sh
uninstall.sh
himmel-update.sh
set-lane-override.mjs
wire-trust-hooks.mjs
remove-retired-plugin.sh
plugin-profile.sh
phase-program.sh
ensure-workspace-trust.sh
release-check.sh
vm-mode.sh
register-state.sh
station-env.sh
wire-pretooluse-hooks.sh
unwire-pretooluse-hooks.sh
unwire-statusline.sh
seed-worktree-local.sh
policy.mjs
t3-update-compare.sh
hook-log-rotate.mjs
project-mode.mjs
ticket.sh
minerva.sh
NAMES

extract_script_targets() {
  grep -ohE "['\"][A-Za-z0-9_.-]+\.(sh|mjs)['\"]" "${script_exec_files[@]}" | tr -d "'\"" | sort -u
}

check_allow_set() {
  local allow_file="$1" name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    grep -qxF "$name" "$allow_file" || return 1
  done < <(extract_script_targets)
  return 0
}

if check_allow_set "$allow_full"; then
  echo "ok: caseA bin.js's script-exec surface is fully covered by the documented allow-set"
else
  actual=$(extract_script_targets)
  fail "caseA: bin.js references a script NOT in the allow-set -- got: $actual"
fi

allow_names=()
while IFS= read -r _n; do
  [ -n "$_n" ] && allow_names+=("$_n")
done < "$allow_full"

for name in "${allow_names[@]}"; do
  reduced="$work/allow-reduced-$name.txt"
  : > "$reduced"
  for other in "${allow_names[@]}"; do
    [ "$other" = "$name" ] && continue
    printf '%s\n' "$other" >> "$reduced"
  done
  if check_allow_set "$reduced"; then
    fail "caseB: dropping '$name' from the allow-set should make the guard fail, but it still passed (guard does not constrain)"
  fi
done
echo "ok: caseB dropping any single allow-set name breaks the guard (proves it constrains)"

writes=$(grep -c 'fs\.writeFileSync' "$wizard")
[ "$writes" -eq 6 ] \
  || fail "caseC: expected exactly 6 fs.writeFileSync calls in bin.js (profile cache + install-profile save + phi-roots + .salus marker + the vm.mode resolver probe + the retired-cadence profile rewrite; the PATH-launcher tmp write moved to lib/launcher.js, item 1, and the ~/.himmel/himmel.conf writes to lib/behaviour-config.js), got $writes"
grep -q 'fs.writeFileSync(cfg, JSON.stringify(probe))' "$wizard" \
  || fail "caseC: missing the vm.mode resolver probe write (vmProofRoute), or its call shape changed"
grep -q 'fs.writeFileSync(cachePath()' "$wizard" \
  || fail "caseC: missing the profile-cache write (cachePath())"
grep -q "fs.writeFileSync(tmpDest, bytes, { flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the install-profile save write (offerSaveProfile tmpDest), or its call shape changed"
grep -q "fs.writeFileSync(tmp, contents, 'utf8')" "$repo_root/scripts/himmelctl/lib/launcher.js" \
  || fail "caseC: missing the PATH-launcher shim write (writeMarkedLauncher tmp) in lib/launcher.js"
grep -q "fs.writeFileSync(tmp, lines.join('" "$wizard" \
  || fail "caseC: missing the phi-roots merge write (mergePhiRoot, now via tmp+rename)"
grep -q "fs.writeFileSync(markerPath, '', { flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the .salus marker write, or it is no longer exclusive-create 'wx' (a plain write would truncate an existing marker)"
grep -q "fs.writeFileSync(tmp, serialize(orig) + '\\\\n', { mode, flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the retired-cadence profile rewrite (dropRetiredFromProfileFile tmp), or it is no longer exclusive-create 'wx'"
echo "ok: caseC bin.js's only fs.writeFileSync calls are the profile cache, the install-profile save, the two PHI guard inputs, the vm.mode resolver probe and the retired-cadence profile rewrite; lib/launcher.js's is the PATH-launcher shim"

required=$(grep -oE "require\('[a-zA-Z_/-]+'\)" "$wizard" | sed -E "s/require\('(.*)'\)/\1/" | sort -u)
allow_modules="child_process
fs
os
path
readline
url"
[ "$required" = "$allow_modules" ] \
  || fail "caseD: bin.js requires modules beyond the node-builtin allow-set -- got: $required"
echo "ok: caseD bin.js requires only node builtins (fs/os/path/readline/child_process/url) -- zero npm deps"

started() { grep -hoF "$1" "${script_exec_files[@]}" | grep -c .; }
if [ "$(started ticket.sh)" -ne 2 ] || ! grep -qF "'ticket.sh'), 'list'], {" "$wizard" || ! grep -qF "ticket: 'ticket.sh'" "$wizard"; then
  fail "caseE: bin.js may name ticket.sh twice: to start it with 'list', and as the script behind 'himmelctl ticket'"
fi
asked=$(grep -hoE 'projectMode\([^,)]*' "${script_exec_files[@]}" | sed 's/.*(//' | LC_ALL=C sort -u | tr '\n' ' ')
[ "$asked" = "'commit-rule' 'forge' 'pattern' 'required' verb " ] \
  || fail "caseE: project-mode.mjs may only be asked commit-rule, forge, pattern and required -- got: $asked"
[ "$(started project-mode.mjs)" -eq 1 ] \
  || fail "caseE: bin.js may start project-mode.mjs only through projectMode()"
echo "ok: caseE the installer starts both only to read: 'ticket.sh list' shows whether the local list already holds tickets, project-mode.mjs says whether the project is on GitHub, which ticket numbers fit, whether a commit must name one and whether it has its own commit rule"

echo "PASS"

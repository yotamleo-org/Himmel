#!/usr/bin/env bash
# test-wizard-noinstall-guard.sh: the "no new install logic" guard
# Statically asserts bin.js's ONLY side effects
# are: (a) read answers, (b) write the profile cache, (c) exec the ENUMERATED
# existing scripts, never a NEW script, and never a reimplementation of
# plugin-install / hook-wire / settings-merge logic of its own.
#
# Covers:
#   A. every *.sh script-literal referenced anywhere in bin.js is a
#      member of the documented allow-set (script-target guard).
#   B. NEGATIVE proof the guard actually constrains: removing ANY single name
#      from the allow-set makes case A's checker fail.
#   C. bin.js calls fs.writeFileSync exactly six times: the profile-cache
#      write (writeCache()), the named install-profile save
#      (offerSaveProfile()), the vm.mode resolver probe (vmProofRoute()),
#      the two PHI guard-input writes (mergePhiRoot(), the .salus marker),
#      and the retired-cadence profile rewrite
#      (dropRetiredFromProfileFile()), no other file the wizard itself
#      writes. The PATH-launcher shim write lives in lib/launcher.js and is
#      pinned there.
#   D. bin.js requires ONLY node builtins (fs/os/path/readline/child_process),
#      zero npm deps, and no new lib smuggled in to reimplement
#      plugin-install/hook-wire/settings-merge logic.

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
ensure-workspace-trust.sh
release-check.sh
vm-mode.sh
register-state.sh
graph-choices-cadence.sh
cadence-alert.sh
api-credit-state.mjs
bypass-service.sh
station-env.sh
wire-pretooluse-hooks.sh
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
readline"
[ "$required" = "$allow_modules" ] \
  || fail "caseD: bin.js requires modules beyond the node-builtin allow-set -- got: $required"
echo "ok: caseD bin.js requires only node builtins (fs/os/path/readline/child_process) -- zero npm deps"

echo "PASS"

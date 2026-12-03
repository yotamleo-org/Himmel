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

# 2 extracted the PATH-launcher shim and the
# `uninstall` verb's script-exec (cmdUninstall -> uninstall.sh) out of bin.js
# into these two lib files -- the script-exec surface (cases A/B below) has
# to scan them too, or a name dropped from the allow-set stops constraining
# anything (bin.js's own text no longer references it).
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

# The documented allow-set (brief T6): every script bin.js is permitted to
# shell out to. bin.js's own comments name the non-script exec surfaces this
# guard does NOT enumerate here (the platform pkg-mgr via `bash -c` [T1] and
# the documented `claude plugin ...` commands [T4.5/config]). Those never
# carry a .sh/.mjs literal, so extract_script_targets() below can't
# confuse them with a NEW script reference.
#
# set-lane-override.mjs (the `config` lanes.local.json writer) added, an
# existing-primitive shell-out, not a reimplementation of the write logic
# inline in bin.js. (HIMMEL_INITIATIVE and HANDOVER_DIR are config-class keys
# written to ~/.himmel/himmel.conf in-process, so set-env-var.sh and
# set-handover-dir.sh are no longer shell-out targets.)
#
# himmel-update.sh: the existing dependency-chain update
# engine `himmelctl update` (deriveUpdateCommand) delegates to. Same class:
# an enumerated existing-script shell-out, not new inline logic. It was
# omitted when `update` landed (#1279), leaving this guard red; added here.
#
# wire-trust-hooks.mjs: the `trust on|off|status` verb's
# existing-primitive shell-out (cmdTrust -> scripts/trust/wire-trust-hooks.mjs
# via spawnSync), same class as set-lane-override.mjs above, not a
# reimplementation of the trust-wiring logic inline in bin.js.
#
# remove-retired-plugin.sh shell-out (offerRetiredPluginRemoval)
# was briefly dropped when pluginSet=full's ENABLE step was retired
# then restored decoupled from that step
# [codex-1]): a legacy pluginSet=full --from-profile cache is exactly the
# population most likely to still carry the retired plugin, so
# applyPluginStep() still offers its removal for that answer alone, even
# though the enable step itself stays an unconditional no-op.
#
# check-user-slug.sh: the USER_SLUG step setup.sh's [0.5/9]
# runs, REPLAYED by userSlugState() so the install summary can name the step
# when it was left undone. Same class as the shell-outs above: bin.js invokes
# the existing primitive and reads its exit status; the resolution logic stays
# in scripts/lib/user-slug.sh, none of it reimplemented here.
#
# plugin-profile.sh: the `profile` subcommand's shell-out
# (cmdProfile). A THIN passthrough: bin.js forwards argv verbatim and
# propagates the exit code, same class as the shell-outs above. Every bit of
# the two-tier toggle/resolution logic stays in the script.
#
# ensure-workspace-trust.sh: applyWorkspaceTrust calls the
# existing helper for the install target so the
# permissions.allow/additionalDirectories entries the install just wrote are
# not left silently ignored. Same class as the shell-outs above: bin.js
# invokes the existing primitive and reads its exit status; the
# ~/.claude.json read-modify-write logic stays in scripts/lib/, none of it
# reimplemented here.
#
# release-check.sh: `himmelctl update` on a versioned
# release-tarball install sources the existing release-lookup primitive (the
# same fixed URL, tag grammar and version compare the session nudge and
# himmel-update.sh --check use) instead of reimplementing the lookup in JS.
#
# vm-mode.sh: the `vm_proof` cadence rows ask the vm.mode
# resolver (`vm-mode.sh route`) whether a VM can prove the step, and read its
# rc. Same class as the shell-outs above: bin.js invokes the existing
# primitive; the config parse and validation stay in scripts/lib/vm-mode.sh.
#
# register-state.sh: the wizard's handover step registers the repo's state
# through this single registry writer and reads its rc; the registry write and
# validation stay in scripts/handover/register-state.sh.
#
# graph-choices-cadence.sh, cadence-alert.sh, api-credit-state.mjs: the graph
# step reads the job's status and the API roster, arms the job on a typed yes
# and clears a dropped letter's alert, each through its existing owner.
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

# extract_script_targets: every 'name.sh' / "name.sh" /
# 'name.mjs' quoted literal referenced anywhere in bin.js (source text, so a
# rogue reference even inside a comment still trips the guard, a
# conservative trip-wire)..mjs joined (set-lane-override.mjs).
extract_script_targets() {
  grep -ohE "['\"][A-Za-z0-9_.-]+\.(sh|mjs)['\"]" "${script_exec_files[@]}" | tr -d "'\"" | sort -u
}

# check_allow_set <allow-set-file>: 0 iff every script target bin.js
# references is present in <allow-set-file>; 1 on the first name that isn't.
check_allow_set() {
  local allow_file="$1" name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    grep -qxF "$name" "$allow_file" || return 1
  done < <(extract_script_targets)
  return 0
}

# ── Case A: the guard passes against the full, documented allow-set ────────
if check_allow_set "$allow_full"; then
  echo "ok: caseA bin.js's script-exec surface is fully covered by the documented allow-set"
else
  actual=$(extract_script_targets)
  fail "caseA: bin.js references a script NOT in the allow-set -- got: $actual"
fi

# ── Case B: NEGATIVE -- dropping any single allowed name breaks the guard ──
# Load the allow-set into an array ONCE (bash 3.2-safe: no mapfile) so the
# per-name reduced-set below never re-reads $allow_full inside its own loop.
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

# ── Case C: the only DIRECT file writes are the documented ones ────────────
# The profile cache (writeCache -> cachePath()); the named install-profile
# save (offerSaveProfile -> tmpDest); the vm.mode resolver probe
# (vmProofRoute); the two PHI guard-INPUT writes; and the retired-cadence
# profile rewrite (dropRetiredFromProfileFile). The PATH-launcher shim's
# atomic tmp write (writeMarkedLauncher) lives in lib/launcher.js. No other
# file write, keeps the wizard from reimplementing
# plugin-install/hook-wire/settings-merge logic inline. Every site is pinned
# below so a SEVENTH, undocumented write still trips the guard (count + site
# match).
#
# Why the two writes belong in this allow-set rather than being a
# reason to fail: they are not install/wiring logic reimplemented inline, they
# are the guard inputs themselves. The PHI guards key on
# ~/.config/claude-glm/phi-roots and a `.salus` marker, and NOTHING created
# either, so every launcher PHI guard was silently inert.
# Materializing those two files IS that ticket's structural fix; there is no
# other component to delegate them to. Both are narrow by construction: the
# phi-roots write is append-if-absent and never truncates (a non-ENOENT read
# error throws rather than rewriting), and the marker write is exclusive-
# create ('wx'), so it can never overwrite an existing marker's contents.
#
# Why the offerSaveProfile() tmpDest write also belongs here rather than being
# a reason to fail: it is not install/wiring logic reimplemented inline
# either. It is the wizard saving its OWN output artifact (the named
# `<name>.install-profile.json` a later `--from-profile` run reads back), the
# same class of self-output as the profile cache above. It is narrow by
# construction too: the temp is created exclusively ('wx', fails rather than
# clobbering if it already exists) in the same directory as `dest`, then
# renameSync'd onto `dest` atomically, which cannot be redirected through a
# symlink; the code refuses outright if `dest` is already a symlink; and
# `dest` itself is left untouched until the rename, so a failure at any point
# up to and including the write leaves a previously-saved profile intact.
writes=$(grep -c 'fs\.writeFileSync' "$wizard")
[ "$writes" -eq 6 ] \
  || fail "caseC: expected exactly 6 fs.writeFileSync calls in bin.js (profile cache + install-profile save + phi-roots + .salus marker + the vm.mode resolver probe + the retired-cadence profile rewrite; the PATH-launcher tmp write moved to lib/launcher.js, item 1, and the ~/.himmel/himmel.conf writes to lib/behaviour-config.js), got $writes"
# vmProofRoute writes the doc-with-answer to a
# mkdtemp dir under os.tmpdir() so scripts/lib/vm-mode.sh can resolve it,
# and removes the dir in finally -- a probe, never an install write.
grep -q 'fs.writeFileSync(cfg, JSON.stringify(probe))' "$wizard" \
  || fail "caseC: missing the vm.mode resolver probe write (vmProofRoute), or its call shape changed"
grep -q 'fs.writeFileSync(cachePath()' "$wizard" \
  || fail "caseC: missing the profile-cache write (cachePath())"
# Pinned on the FULL call shape (destination var + bytes var + the exclusive-
# create flag), not a bare `fs.writeFileSync(tmpDest,` prefix -- same
# name-collision reasoning as the PATH-launcher pin below: a prefix-only pin
# would silently re-match if some OTHER write later also targets a variable
# named `tmpDest`.
grep -q "fs.writeFileSync(tmpDest, bytes, { flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the install-profile save write (offerSaveProfile tmpDest), or its call shape changed"
# writeMarkedLauncher (and its tmp+rename PATH-
# launcher shim write) was extracted out of bin.js into lib/launcher.js,
# checked here, not against $wizard, since bin.js's own text no longer
# contains it.
grep -q "fs.writeFileSync(tmp, contents, 'utf8')" "$repo_root/scripts/himmelctl/lib/launcher.js" \
  || fail "caseC: missing the PATH-launcher shim write (writeMarkedLauncher tmp) in lib/launcher.js"
# Pinned on the FULL call shape, not the bare `fs.writeFileSync(tmp,` prefix:
# since fix 3, mergePhiRoot also writes to a variable named
# `tmp`, so the short prefix matched EITHER site and this pin silently stopped
# being site-specific. The count check alone would not cover that. It only
# catches a write disappearing, not two pins collapsing onto one site.
grep -q "fs.writeFileSync(tmp, lines.join('" "$wizard" \
  || fail "caseC: missing the phi-roots merge write (mergePhiRoot, now via tmp+rename)"
grep -q "fs.writeFileSync(markerPath, '', { flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the .salus marker write, or it is no longer exclusive-create 'wx' (a plain write would truncate an existing marker)"
# dropRetiredFromProfileFile rewrites the saved profile without its retired
# cadence ids through a temp file + rename. Pinned on the FULL call shape, with
# the exclusive-create flag, so a plain write can never truncate a leftover temp
# file, and so the pin cannot collapse onto the other writes to a variable `tmp`.
grep -q "fs.writeFileSync(tmp, serialize(orig) + '\\\\n', { mode, flag: 'wx' })" "$wizard" \
  || fail "caseC: missing the retired-cadence profile rewrite (dropRetiredFromProfileFile tmp), or it is no longer exclusive-create 'wx'"
echo "ok: caseC bin.js's only fs.writeFileSync calls are the profile cache, the install-profile save, the two PHI guard inputs, the vm.mode resolver probe and the retired-cadence profile rewrite; lib/launcher.js's is the PATH-launcher shim"

# ── Case D: only node builtins are required -- zero npm deps ───────────────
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

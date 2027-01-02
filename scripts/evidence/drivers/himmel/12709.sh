#!/usr/bin/env bash
# evidence: provider-instances.sh --only codex_design writes that one instance while an unrelated Codex profile's check errors, and a profile whose declared skill (cook) is gone fails the profile E2E gate and himmel doctor naming that skill.
# not-shown: a live T3 Code server or the real Codex and Antigravity profile checks, which are stubbed here.
# mutate: scripts/t3/profile-e2e.sh::if [ "$rc" = 0 ]; then pass "antigravity_$p"; else fail "antigravity_$p" "rc=$rc $(first_line "$(cat "$err")")"; fi
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
work="$(mktemp -d "${TMPDIR:?}/ev-12709.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" || fail "no scratch home"

r="$work/repo"
mkdir -p "$r/scripts/himmelctl" || fail "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || fail "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || fail "fixture checkout: chokepoints.json"
cat >"$r/scripts/codex/codex-profiles.sh" <<'STUB'
#!/usr/bin/env bash
verb="$1"
if [ "$verb" = "--list" ]; then printf '%s\n' design creative; fi
if [ "$verb" = "--purposes" ]; then echo '{}'; fi
if [ "$verb" = "--check" ]; then
  if [ "$3" = creative ]; then echo "creative check blew up" >&2; exit 2; fi
  echo "OK codex_$3"
fi
if [ "$verb" = "--instance" ]; then echo '{"launchArgs":""}'; fi
STUB
printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/t3/antigravity-profiles.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/stable/h/$1.json"\n' >"$r/scripts/lanes/profile-settings.sh"
chmod +x "$r/scripts/lanes/profile-settings.sh"
git -C "$r" init -q || fail "fixture checkout: git init"
printf '{"providerInstances":{}}' >"$work/settings.json"

env -i PATH="$PATH" HOME="$work/home" TMPDIR="$TMPDIR" T3_PI_PROFILES=alpha \
    bash "$r/scripts/t3/provider-instances.sh" --apply --only codex_design --settings-file "$work/settings.json" >"$work/out" 2>"$work/err"
rc=$?
keys="$(jq -c '.providerInstances | keys' "$work/settings.json")"
echo "--only codex_design: exit $rc, instances written $keys"
grep -v '^provider-instances: applied' "$work/err"
[ "$rc" = 0 ] || fail "--only codex_design exited $rc"
[ "$keys" = '["codex_design"]' ] || fail "instances written: $keys"

e2e="$tree/scripts/t3/profile-e2e.sh"
[ -f "$e2e" ] || fail "no profile E2E gate: a declared skill that vanished from a profile passes silently"
mkdir -p "$work/h/.claude/plugins" || fail "no scratch plugin cache"
cat >"$work/agy2.sh" <<'STUB'
#!/usr/bin/env bash
verb="$1"
if [ "$verb" = "--list" ]; then printf '%s\n' design creative; fi
if [ "$verb" = "--resolve" ] && [ "$2" = "--each" ]; then
  echo 0 >"$3/design.rc"
  echo "antigravity-profiles: profile 'creative': skillAllow names with no skill on disk: cook" >"$3/creative.err"; echo 2 >"$3/creative.rc"
fi
STUB
cat >"$work/codex2.sh" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--list" ]; then printf '%s\n' design creative; fi
STUB
printf 'console.log("plugin-profiles: registry valid");\n' >"$work/plugin.mjs"
printf '{"profiles":{}}' >"$work/codex-reg.json"
cat >"$work/e2e-wrap.sh" <<STUB
#!/usr/bin/env bash
T3_PE_PLUGIN_PROFILES="$work/plugin.mjs" T3_PE_AGY="$work/agy2.sh" T3_PE_CODEX="$work/codex2.sh" T3_PE_CODEX_REGISTRY="$work/codex-reg.json" exec bash "$e2e" "\$@"
STUB
out="$(bash "$work/e2e-wrap.sh" 2>&1)"; rc=$?
echo "profile E2E with cook gone: exit $rc"
printf '%s\n' "$out" | grep -E '^(FAIL|profile-e2e)'
[ "$rc" = 1 ] || fail "the E2E gate exited $rc with cook gone"
case "$out" in *"FAIL antigravity_creative"*"no skill on disk: cook"*) ;; *) fail "the E2E gate did not name cook" ;; esac
case "$out" in *"PASS antigravity_design"*) ;; *) fail "the E2E gate failed the healthy profile too" ;; esac
doc="$(HIMMEL_DOCTOR_PROFILE_E2E="$work/e2e-wrap.sh" HOME="$work/h" bash "$tree/scripts/himmel-doctor.sh" --root "$tree" --only C140 --no-color 2>&1)"
printf '%s\n' "$doc" | grep 'C140'
case "$doc" in *"WARN C140-profile-e2e: antigravity_creative"*"cook"*) ;; *) fail "himmel doctor did not report the missing cook skill" ;; esac
echo "EVIDENCE-CLAIM holds"

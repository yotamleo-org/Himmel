#!/usr/bin/env bash
# evidence: provider-instances.sh refuses a settings folder that the caller's environment names, so it writes only what the primary checkout's profiles define.
# verify: fix
# not-shown: the other refused variables, the worktree and git cases, the real profile resolver, and whether T3 Code accepts the written settings (https://github.com/pingdotgg/t3code/blob/c621d5fe/packages/contracts/src/settings.ts)
# mutate: scripts/t3/provider-instances.sh::pin HIMMEL_PROFILE_SETTINGS_DIR
# shellcheck disable=SC2016
set -u
cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || { echo "setup: provider-instances.sh absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev11438.XXXXXX")" || { echo "setup: mktemp failed"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: cannot resolve the scratch folder"; exit 2; }
r="$w/repo"
mkdir -p "$r/scripts/himmelctl" "$w/home" "$w/disk" || { echo "setup: mkdir failed"; exit 2; }
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || { echo "setup: cannot copy scripts/$d"; exit 2; }
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || { echo "setup: cannot copy chokepoints.json"; exit 2; }
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' > "$r/scripts/lanes/profile-settings.sh"
for f in t3/antigravity-profiles.sh codex/codex-profiles.sh; do
    printf '#!/usr/bin/env bash\n[ "$1" != --purposes ] || echo "{}"\nexit 0\n' > "$r/scripts/$f"
done
git -C "$r" init -q || { echo "setup: git init failed"; exit 2; }
printf '{"providerInstances":{}}\n' > "$w/settings.json"
cp "$w/settings.json" "$w/seed.json"
out="$(env -i PATH="$PATH" HOME="$w/home" HIMMEL_TMP_ROOT="$w/disk" HIMMEL_PROFILE_SETTINGS_DIR="$w/other" \
    T3_PI_PROFILES=alpha bash "$r/scripts/t3/provider-instances.sh" --apply --settings-file "$w/settings.json" 2>&1)"; rc=$?
printf 'rc=%s\n' "$rc"
printf '%s\n' "$out" | grep '^provider-instances: ' | head -n 3
if [ "$rc" = 2 ] && grep -q 'REFUSED - HIMMEL_PROFILE_SETTINGS_DIR ' <<<"$out" && cmp -s "$w/settings.json" "$w/seed.json" && [ ! -e "$w/other" ]; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: a settings folder named by the environment was accepted (rc $rc)"
    exit 1
fi

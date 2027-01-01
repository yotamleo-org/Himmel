#!/usr/bin/env bash
# test-adopt-adopted-cmds.sh — adopted check-ci, merge-on-green, usage-preflight, morning-report, review-loop scenarios.
# Promise: the commands and scripts an adopt copies into a project run against that project's own state, and a non-Linux adopt skips the boot unit.

# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
unset HIMMEL_CONFIG_DIR

cittarget="$work/checkci-6977"; citbin="$work/checkci-6977-bin"; cithome="$work/checkci-6977-home"
mkdir -p "$cittarget" "$citbin" "$cithome"
HOME="$pchome" git init -q -b main "$cittarget"
cat > "$citbin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CIT_GH_LOG"
jq_arg=""
a=("$@")
for ((i = 0; i < ${#a[@]}; i++)); do
  [ "${a[$i]}" = "--jq" ] && jq_arg="${a[$((i + 1))]}"
done
emit() { if [ -n "$jq_arg" ]; then printf '%s' "$1" | jq -r "$jq_arg"; else printf '%s\n' "$1"; fi; }
case "$1 ${2:-}" in
  "pr view"|"pr checks") [ "${3:-}" = "7" ] || { echo "unexpected PR selector: $*" >&2; exit 1; } ;;
esac
case "$1 ${2:-}" in
  "pr view")
    emit '{"url":"https://github.com/acme/widgets/pull/7","reviewDecision":"","headRefOid":"abc123","baseRefName":"main","title":"feat: x","mergeStateStatus":"CLEAN"}' ;;
  "pr checks") echo '[{"name":"ci","bucket":"pass","state":"SUCCESS"}]' ;;
  "api graphql")
    emit '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}}' ;;
  "api repos/acme/widgets/rules/branches/main") : ;;
  "api repos/acme/widgets/branches/main/protection/required_status_checks") echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
  "api repos/acme/widgets/commits/abc123/statuses?per_page=100"|"api repos/acme/widgets/pulls/7/reviews") echo '[]' ;;
  "api -i") printf 'X-Ratelimit-Remaining: 4000\nX-Ratelimit-Reset: 9999999999\n' ;;
  *) echo "unhandled: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$citbin/gh"
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$cittarget" 2>&1) \
  || fail "adopt failed: $out"
[ -f "$cittarget/scripts/check-ci.sh" ] \
  || fail "check-ci.sh was not copied into the project"
for cit_lib in non-gating-contexts.sh non-gating-contexts.txt gh-quota.sh open-review-threads.sh; do
  [ -f "$cittarget/scripts/lib/$cit_lib" ] \
    || fail "check-ci.sh sources lib/$cit_lib but it was not copied into the project"
done
set +e
out=$(cd "$cittarget" && PATH="$citbin:$PATH" HOME="$cithome" CIT_GH_LOG="$work/checkci-6977.log" \
      CHECK_CI_POLL_INTERVAL=0 CHECK_CI_SETTLE=0 CHECK_CI_CACHE=0 WORKER_SESSION_JIRA_STATUS=0 \
      bash scripts/check-ci.sh 7 --max-wait 30 --grace 0 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "the project's check-ci.sh did not reach a green verdict (rc=$rc): $out"
grepq "$out" "all checks green + all review threads resolved (PR #7 @ abc123)" \
  || fail "the project's check-ci.sh printed no green verdict: $out"
grep -q 'repos/acme/widgets/' "$work/checkci-6977.log" \
  || fail "check-ci.sh did not query the project's own repo"
if grep -q -i 'yotamleo' "$work/checkci-6977.log" "$cittarget/scripts/check-ci.sh"; then
  fail "the copied check-ci.sh or its gh calls name the himmel repo"
fi
IFS= read -r -d '' cit_before < "$cittarget/scripts/check-ci.sh" || true
HOME="$pchome" PATH="$pcbin:$work/bin:$native_free_path" bash "$adopt" --profile core --scope project --target "$cittarget" >/dev/null 2>&1 \
  || fail "re-adopt failed"
IFS= read -r -d '' cit_after < "$cittarget/scripts/check-ci.sh" || true
[ "$cit_after" = "$cit_before" ] \
  || fail "re-adopt changed the project's check-ci.sh"
echo "ok: the adopted check-ci.sh reaches a green verdict for the project's own repo; re-adopt is idempotent"

for f in scripts/handover/merge-on-green.sh scripts/lib/check-pr-title.sh scripts/lib/ticket-id-internal.sh scripts/ci/ticket-id-internal-authors.txt scripts/chokepoints.json; do
  [ -f "$cittarget/$f" ] || fail "$f was not copied into the project"
  cmp -s "$repo_root/$f" "$cittarget/$f" || fail "the project's $f differs from himmel's"
done
set +e
out=$(cd "$cittarget" && HOME="$cithome" HIMMEL_REPO="$cittarget" bash "$cittarget/scripts/handover/merge-on-green.sh" --help 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "the project's merge-on-green.sh --help failed (rc=$rc): $out"
grepq "$out" "Usage: merge-on-green.sh" \
  || fail "the project's merge-on-green.sh printed no usage: $out"
echo "ok: an adopted project carries merge-on-green.sh and its anchor files"

uptarget="$work/usagepf-6965"; uphome="$work/usagepf-6965-home"
mkdir -p "$uptarget" "$uphome/.himmel"
printf '{"policy":{"HIMMEL_FLEET_CAP":50}}\n' > "$uphome/.himmel/config.json"
HOME="$pchome" git init -q -b main "$uptarget"
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$uptarget" 2>&1) \
  || fail "adopt failed: $out"
[ -f "$uptarget/scripts/lib/usage-preflight.sh" ] || fail "usage-preflight.sh was not copied into the project"
printf '{"oauthAccount":{"accountUuid":"11111111-2222-3333-4444-555555555555"}}\n' > "$uphome/.claude.json"
if command -v sha256sum >/dev/null 2>&1; then
  up_acct=$(printf '%s' "11111111-2222-3333-4444-555555555555" | sha256sum | cut -c1-16)
else
  up_acct=$(printf '%s' "11111111-2222-3333-4444-555555555555" | shasum -a 256 | cut -c1-16)
fi
up_cache() {
  jq -n --argjson five "$1" --argjson seven "$2" --arg acct "$up_acct" --argjson now "$(date +%s)" '{
    five_hour: {utilization: $five, resets_at: "2026-10-22T05:39:59.541164+00:00"},
    seven_day: {utilization: $seven, resets_at: "2026-10-24T08:59:59.541212+00:00"},
    extra_usage: {is_enabled: false, utilization: null},
    oauth_checked_at: $now, derived_at: $now, primaries_refreshed_at: $now, account: $acct}' \
    > "$work/usagepf-6965-cache.json"
}
up_run() {
  (cd "$uptarget" && HOME="$uphome" CADENCE_USAGE_CACHE="$work/usagepf-6965-cache.json" \
     CADENCE_USAGE_LEDGER="$uphome/.himmel/cadence-ledger.jsonl" CADENCE_USAGE_SKIP_REFRESH=1 \
     HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FLEET_SLOTS="$work/usagepf-6965-slots" \
     bash scripts/lib/"$1" 2>"$work/usagepf-6965.err")
}
up_cache 10 20
out=$(up_run usage-preflight.sh) || fail "the project's usage-preflight.sh failed: $(cat "$work/usagepf-6965.err")"
[ "$out" = "PROCEED" ] \
  || fail "the project's usage-preflight.sh did not PROCEED on a low-usage cache: $out $(cat "$work/usagepf-6965.err")"
up_cache 10 100
out=$(up_run usage-preflight.sh) || fail "usage-preflight.sh failed on a high-usage cache"
[ "$out" = "SKIPPED-BANK" ] \
  || fail "the project's usage-preflight.sh did not hold on a 100% seven_day cache: $out"
[ ! -e "$uptarget/scripts/lib/bank-preflight.sh" ] || fail "the retired bank-preflight.sh was copied into the project"
grep -q '"verdict":"PROCEED"' "$uphome/.himmel/cadence-ledger.jsonl" \
  || fail "the preflight did not write its ledger row under the project's HOME"
if grep -q -i 'yotamleo' "$uptarget/scripts/lib/usage-preflight.sh"; then
  fail "the copied usage-preflight.sh names the himmel repo"
fi
echo "ok: the adopted usage-preflight.sh reads the project's cache and print PROCEED / SKIPPED-BANK"

crtarget="$work/crloop-6999"; crclone="$work/crloop-6999-clone"
mkdir -p "$crtarget" "$crclone"
HOME="$pchome" git init -q -b main "$crtarget"
HOME="$pchome" git init -q -b main "$crclone"
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$crtarget" 2>&1) \
  || fail "adopt failed: $out"
for f in .claude/commands/cr-scores.md .claude/commands/cr-tune.md .claude/commands/cr-learnings-refresh.md \
         scripts/cr/cr-scores.sh scripts/cr/cr-tune.sh scripts/cr/known-findings.sh scripts/cr/known-findings.json \
         scripts/cr/standards-cadence.sh scripts/cr/anchor-handoff.sh scripts/lib/handover-path.sh; do
  [ -f "$crtarget/$f" ] || fail "$f was not copied into the project"
  cmp -s "$repo_root/$f" "$crtarget/$f" || fail "the project's $f differs from himmel's"
  case "$f" in
    *.sh) [ -x "$crtarget/$f" ] || fail "the project's $f is not executable" ;;
    *)    [ ! -x "$crtarget/$f" ] || fail "the project's $f (not a script) was made executable" ;;
  esac
done
for f in .claude/commands/morning-report.md scripts/handover/generate-morning-briefing.sh scripts/lib/result.sh; do
  [ -f "$crtarget/$f" ] || fail "$f was not copied into the project"
  cmp -s "$repo_root/$f" "$crtarget/$f" || fail "the project's $f differs from himmel's"
done
echo "ok: the adopted project gets /morning-report and its generator"
for f in .claude/commands/afk-shift.md scripts/afk/build-plan.sh scripts/afk/self-heal.sh \
         scripts/afk/stop-marker.sh scripts/afk/morning-report.sh scripts/afk/morning-report.default.tmpl \
         scripts/afk/project-state.sh .claude/commands/stop.md; do
  [ -f "$crtarget/$f" ] || fail "$f was not copied into the project"
  cmp -s "$repo_root/$f" "$crtarget/$f" || fail "the project's $f differs from himmel's"
done
echo "ok: the adopted project gets /afk-shift and its shift scripts"
for f in scripts/cr/anchor-handoff.sh scripts/cr/cr-scores.sh scripts/cr/known-findings.sh scripts/guardrails/lib.sh scripts/lib/load-dotenv.sh; do
  mkdir -p "$crclone/$(dirname "$f")"; cp "$repo_root/$f" "$crclone/$f"
done
HOME="$pchome" git -C "$crclone" add scripts
{
  echo '{"kind":"finding","ts":"2026-07-01T10:00:00Z","branch":"b1","head":"aaaa111","model":"crloop-modelA","finding_id":"crloop-modelA-1","severity":"imp","file":"scripts/foo.sh","line":10,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-07-01T10:01:00Z","branch":"b1","head":"aaaa111","model":"crloop-modelA","finding_id":"crloop-modelA-2","severity":"crit","file":"scripts/bar.sh","line":5,"verdict":"disproved"}'
} > "$crtarget/.git/cr-critic-scores.jsonl"
crloop_node="$work/crloop-6999-node"; mkdir -p "$crloop_node"
ln -sf "$(PATH="$saved_path" command -v node)" "$crloop_node/node"
cr_run() {
  (cd "$crtarget" && PATH="$crloop_node:$PATH" HOME="$pchome" HIMMEL_REPO="$crclone" bash scripts/cr/"$1" "${@:2}" 2>"$work/crloop-6999.err")
}
out=$(cr_run cr-scores.sh) || fail "the project's cr-scores.sh failed: $(cat "$work/crloop-6999.err")"
grepq "$out" 'crloop-modelA' || fail "cr-scores.sh did not print the project ledger's rows: $out"
out=$(cr_run cr-tune.sh) || fail "the project's cr-tune.sh failed: $(cat "$work/crloop-6999.err")"
grepq "$out" 'crloop-modelA' || fail "cr-tune.sh did not mine the project ledger: $out"
echo "ok: the adopted review-loop commands and scripts read the project's own ledger"

for fallback_case in uv-fails pipx-fails unresolved user-hooks-path skip; do
  ntarget="$work/fallback-$fallback_case"; nbin="$work/fallback-bin-$fallback_case"
  mkdir -p "$ntarget" "$nbin"
  HOME="$pchome" git -C "$ntarget" init -q
  nscope=project; hook_dir="$ntarget/.git/hooks"; extra_flag=""
  printf 'repos: []\n' > "$ntarget/.pre-commit-config.yaml"
  case "$fallback_case" in
    uv-fails|pipx-fails|unresolved)
      installer="${fallback_case%-fails}"; installer_rc=1
      if [ "$fallback_case" = unresolved ]; then installer=uv; installer_rc=0; fi
      printf '#!/usr/bin/env bash\nexit %s\n' "$installer_rc" > "$nbin/$installer"
      chmod +x "$nbin/$installer"
      ;;
    user-hooks-path)
      nscope=user; hook_dir="$ntarget/native hooks"
      HOME="$pchome" git -C "$ntarget" config core.hooksPath 'native hooks'
      ;;
    skip) extra_flag=--skip-hooks ;;
  esac
  out=$(PATH="$nbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
    --profile core --scope "$nscope" --target "$ntarget" ${extra_flag:+"$extra_flag"} 2>&1) \
    || fail "$fallback_case: adoption failed: $out"
  if [ "$fallback_case" = skip ]; then
    [ ! -e "$hook_dir/commit-msg" ] || fail "skip: native hook placed"
  else
    for hook in commit-msg pre-commit pre-push; do
      [ -x "$hook_dir/$hook" ] || fail "$fallback_case: $hook absent"
    done
    printf 'test: ACME-2771 [#2771] native gates\n' > "$ntarget/message"
    ( cd "$ntarget" && HOME="$pchome" bash "$hook_dir/commit-msg" "$ntarget/message" ) \
      || fail "$fallback_case: native message gate failed"
  fi
  echo "ok: $fallback_case"
done

sbin="$work/sbin"; mkdir -p "$sbin"
for _t in bun qmd; do printf '#!/usr/bin/env bash\nexit 0\n' > "$sbin/$_t"; chmod +x "$sbin/$_t"; done
# shellcheck disable=SC2016 # the stub expands its own args at ITS run time
printf '#!/usr/bin/env bash\n[ "$1" = "clone" ] && exit 1\nexit 0\n' > "$sbin/git"; chmod +x "$sbin/git"
cat > "$work/fake-systemctl" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$work/systemctl.calls"
case "\$*" in
  "--user daemon-reload"|"--user enable qmd-daemon.service") ;;
  "--user show -p FragmentPath --value qmd-daemon.service") echo; exit 0 ;;
  *) echo "fake-systemctl: unexpected arguments: \$*" >&2; exit 2 ;;
esac
[ "\${FAKE_SYSTEMCTL_FAIL:-}" = "\$2" ] && exit 1
exit 0
STUB
chmod +x "$work/fake-systemctl"
boot_adopt() {
  local home="$1"; shift
  PATH="$sbin:$work/bin:$qmd_free_path" HOME="$home" QMD_SYSTEMCTL="$work/fake-systemctl" \
    QMD_UNIT_DIR="$home/units" QMD_DAEMON_OFF_FLAG="$home/.himmel/state/qmd-daemon.off" \
    bash "$adopt" --profile core --scope user --target "$work/ign-boot" --with-qmd "$@" 2>&1
}
if [ "$(uname -s)" = "Linux" ]; then
  : > "$work/systemctl.calls"
  bhome="$work/bhome"; mkdir -p "$bhome"
  out=$(boot_adopt "$bhome") || fail "boot-unit adopt exited non-zero: $out"
  grepq "$out" 'qmd install failed' || fail "stub did not exercise the failed fork install"
  if grepq "$out" 'Local search uses'; then fail "failed fork install advertised local models"; fi
  [ -f "$bhome/units/qmd-daemon.service" ] || fail "RED: adopt with qmd present did not write qmd-daemon.service"
  grep -Fxq -- '--user enable qmd-daemon.service' "$work/systemctl.calls" \
    || fail "RED: adopt did not enable qmd-daemon.service"
  ! grep -Fvxq -e '--user daemon-reload' -e '--user enable qmd-daemon.service' \
    -e '--user show -p FragmentPath --value qmd-daemon.service' "$work/systemctl.calls" \
    || fail "adopt passed systemctl an argument the boot unit never uses"
  grepq "$(cat "$bhome/units/qmd-daemon.service")" -F "$repo_root/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" \
    || fail "boot unit does not run this checkout's ensure-qmd-daemon.sh"
  first_unit=$(cat "$bhome/units/qmd-daemon.service")
  out=$(boot_adopt "$bhome") || fail "boot-unit re-adopt exited non-zero: $out"
  [ "$(cat "$bhome/units/qmd-daemon.service")" = "$first_unit" ] || fail "re-adopt changed the boot unit (not idempotent)"
  [ "$(find "$bhome/units" -type f | wc -l)" -eq 1 ] || fail "re-adopt left extra files in the unit dir"
  echo "ok: adopt installs and enables qmd-daemon.service when qmd is present; re-run is idempotent"

  : > "$work/systemctl.calls"
  ohome="$work/ohome"; mkdir -p "$ohome/.himmel/state"; : > "$ohome/.himmel/state/qmd-daemon.off"
  out=$(boot_adopt "$ohome") || fail "off-flag adopt exited non-zero: $out"
  [ ! -e "$ohome/units/qmd-daemon.service" ] || fail "negative control: qmd-daemon.off set but a boot unit was written"
  [ ! -s "$work/systemctl.calls" ] || fail "negative control: qmd-daemon.off set but systemctl was called"
  grepq "$out" 'qmd boot unit: skipped' || fail "off-flag adopt did not say the boot unit was skipped"
  out=$(boot_adopt "$ohome" --dry-run) || fail "off-flag dry run failed: $out"
  if grepq "$out" -F -- '--install-boot-unit'; then fail "disabled boot step appeared in dry run"; fi
  echo "ok: qmd-daemon.off skips the boot unit and never calls systemctl"

  fhome2="$work/bfail"; mkdir -p "$fhome2"
  rc=0
  out=$(FAKE_SYSTEMCTL_FAIL=enable boot_adopt "$fhome2") || rc=$?
  [ "$rc" -eq 0 ] || fail "adopt must exit 0 when the boot unit enable fails (WARN-not-fail), got rc=$rc"
  grepq "$out" -E 'WARNING: qmd boot unit install failed' || fail "missing boot unit install WARNING"
  echo "ok: a failed boot unit enable WARNs and adopt continues"

  : > "$work/systemctl.calls"
  dhome="$work/bdry"; mkdir -p "$dhome"
  out=$(boot_adopt "$dhome" --dry-run) || fail "boot-unit dry-run exited non-zero: $out"
  grepq "$out" 'DRY: bash .*ensure-qmd-daemon.sh --install-boot-unit' || fail "dry-run missing the boot unit DRY line"
  [ ! -e "$dhome/units" ] && [ ! -s "$work/systemctl.calls" ] || fail "dry-run wrote a boot unit or called systemctl"
  echo "ok: dry-run names the boot unit step and writes nothing"

  : > "$qmd_boot_iso/systemctl.calls"
  ihome="$work/biso"; mkdir -p "$ihome"
  out=$(PATH="$sbin:$work/bin:$qmd_free_path" HOME="$ihome" bash "$adopt" \
    --profile core --scope user --target "$work/ign-iso" --with-qmd 2>&1) || fail "isolation adopt exited non-zero: $out"
  [ -f "$qmd_boot_iso/units/qmd-daemon.service" ] \
    || fail "isolation: a stub-qmd adopt with no overrides did not land its unit in the fixture's unit dir"
  grep -Fxq -- '--user enable qmd-daemon.service' "$qmd_boot_iso/systemctl.calls" \
    || fail "isolation: a stub-qmd adopt with no overrides did not reach the fixture's stub systemctl"
  [ ! -e "$ihome/.config/systemd" ] || fail "isolation: a stub-qmd adopt wrote under the home's own systemd dir"
  echo "ok: the fixture routes every adopt's boot unit to a stub systemctl and a unit dir under the temp work dir"

  ln -s "$repo_root" "$work/sp ace"
  mkdir -p "$work/bspace"
  out=$(PATH="$sbin:$work/bin:$qmd_free_path" HOME="$work/bspace" bash "$work/sp ace/scripts/adopt.sh" \
    --profile core --scope user --target "$work/ign-space" --with-qmd --dry-run 2>&1) || fail "spaced-path dry-run exited non-zero: $out"
  want=$(printf 'DRY: bash %q --install-boot-unit' "$work/sp ace/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh")
  grepq "$out" -F "$want" || fail "a checkout path with a space is not shell-escaped in the dry-run command: $out"
  echo "ok: the dry-run boot unit command shell-escapes a checkout path with a space"
fi

# shellcheck disable=SC2016 # the stub expands its own args at ITS run time
printf '#!/usr/bin/env bash\n[ "$1" = "-s" ] && { echo Darwin; exit 0; }\nexec %s "$@"\n' "$(PATH="$saved_path" command -v uname)" > "$sbin/uname"
chmod +x "$sbin/uname"
: > "$work/systemctl.calls"
mhome2="$work/bmac"; mkdir -p "$mhome2"
out=$(boot_adopt "$mhome2") || fail "macOS-shaped boot-unit adopt exited non-zero: $out"
[ ! -e "$mhome2/units/qmd-daemon.service" ] && [ ! -s "$work/systemctl.calls" ] \
  || fail "a non-Linux adopt wrote a boot unit or called systemctl"
echo "ok: a non-Linux adopt skips the boot unit"
out=$(boot_adopt "$mhome2" --dry-run) || fail "non-Linux dry run failed: $out"
if grepq "$out" -F -- '--install-boot-unit'; then fail "non-Linux dry run planned a boot unit"; fi
echo "PASS"

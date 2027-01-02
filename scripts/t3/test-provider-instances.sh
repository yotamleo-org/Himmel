#!/usr/bin/env bash
# scripts/t3/test-provider-instances.sh - fixture suite for provider-instances.sh.
# shellcheck disable=SC2015,SC2016
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
THREAD_GUARD="$HERE/../hooks/guard-t3-thread-tools.sh"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir t3pi)" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)" || exit 1
unset CODEX_HOME T3_PI_RESOLVER T3_PI_AGY_PROFILES T3_PI_CODEX_PROFILES T3_PI_EMPTY_OK PLUGIN_PROFILES_REGISTRY PLUGIN_PROFILES_ADAPTERS HIMMEL_PROFILE_REPO HIMMEL_REPO HIMMEL_PROFILE_SETTINGS_DIR T3_AP_REGISTRY T3_AP_PLUGIN_PROFILES T3_AP_ADAPTER T3_AP_BACKSTOP HIMMEL_AGY_SKILL_CACHE T3_CP_REGISTRY T3_CP_AGY_PROFILES HIMMEL_CODEX_PROFILE_ROOT HIMMEL_CONFIG_DIR HIMMEL_FLAGS_TSV HIMMEL_PROFILE_GC_DAYS HIMMEL_PROFILE_GC_REF_FILES HIMMELCTL_CACHE_DIR CLAUDE_CONFIG_DIR
for v in $(compgen -e); do case "$v" in GIT_*) unset "$v" ;; esac; done
export HIMMEL_TMP_ROOT="$T/disk"
mkdir -p "$T/home/.himmel"
export HOME="$T/home"
unset HANDOVER_DIR HIMMEL_CONFIG_DIR HIMMEL_PROFILE
mkdir -p "$HOME/.claude/himmel"; : > "$HOME/.claude/himmel/.env"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_ok()   { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
expect_fail() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
expect_rc()   { local n="$1" want="$2" rc; shift 2; "$@" >/dev/null 2>&1; rc=$?; if [ "$rc" = "$want" ]; then ok "$n"; else bad "$n (rc=$rc)"; fi; }
expect_eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2)"; fi; }
launch_args() { jq -r --arg id "$2" '.providerInstances[$id].config.launchArgs' "$1"; }

cat > "$T/resolver.sh" <<'RES'
#!/usr/bin/env bash
case "$1" in
  operator) exit 2 ;;
  broken) echo "boom" >&2; exit 3 ;;
esac
if [ "${2:-}" = --mcp-config ]; then
  [ "$1" = alpha ] && echo "/stable/mcp-aaa/alpha.mcp.json"
  exit 0
fi
echo "/stable/h1/$1.json"
RES
export T3_PI_PROFILES="alpha,beta,chief"
cat > "$T/resolver2.sh" <<'RES'
#!/usr/bin/env bash
[ "${2:-}" = --mcp-config ] && exit 0
echo "/stable/h2/$1.json"
RES
cat > "$T/resolver-pick.sh" <<'RES'
#!/usr/bin/env bash
d="${BASH_SOURCE[0]%/*}"
exec bash "$d/stub-${PI_STUB:-1}.sh" "$@"
RES
cat > "$T/codex-stub.sh" <<'STUB'
#!/usr/bin/env bash
[ -z "${CSTUB_LOG:-}" ] || echo "$*" >> "$CSTUB_LOG"
case "$1" in
  --apply) [ -z "${CSTUB_APPLY_RC:-}" ] || { echo "apply-broke" >&2; exit "$CSTUB_APPLY_RC"; }
    [ -n "${CSTUB_STUCK:-}" ] || : > "$CSTUB_ROOT/fresh"; echo "WROTE $CSTUB_ROOT"; exit 0 ;;
  --list) [ -n "${CSTUB_LIST_RC:-}" ] && exit "$CSTUB_LIST_RC"; [ -z "${CSTUB_LIST:-}" ] || printf '%s\n' $CSTUB_LIST; exit 0 ;;
  --check)
    if [ "$#" = 1 ]; then
      if [ -n "${CSTUB_MISSING:-}" ] && [ -e "$CSTUB_ROOT/fresh" ]; then
        echo "codex-profiles: skip plugin 'x@himmel': not installed" >&2
        echo "OK codex_design"; echo "NOT OK codex_trial; installed; missing expected skills: z"; exit 1
      fi
      if [ -n "${CSTUB_EXTRA:-}" ] && [ ! -e "$CSTUB_ROOT/fresh" ]; then
        echo "NOT OK codex_design; installed; shared skill folder or config block differs"
        exit 1
      fi
      exit 0
    fi
    if [ "$3" = "${CSTUB_BAD:-}" ]; then echo "bad-$3" >&2; exit 2; fi
    if [ -n "${CSTUB_STALE:-}" ]; then
      [ -e "$CSTUB_ROOT/fresh" ] && { echo "OK codex_$3"; exit 0; }
      if [ -d "$CSTUB_ROOT" ]; then echo "NOT OK codex_$3; installed; skill a differs"
      else echo "NOT OK codex_$3; shared skill folder missing"; fi
      exit 1
    fi
    if [ -n "${CSTUB_ERR:-}" ]; then echo "$CSTUB_ERR" >&2; fi
    if [ "${CSTUB_OUT+set}" = set ]; then printf '%s' "$CSTUB_OUT"; [ -z "$CSTUB_OUT" ] || echo
    elif [ "${CSTUB_RC:-0}" = 0 ]; then echo "OK codex_$3"
    else echo "NOT OK codex_$3; shared skill folder missing"; fi
    exit "${CSTUB_RC:-0}" ;;
  --instance)
    [ -z "${CSTUB_INST_RC:-}" ] || exit "$CSTUB_INST_RC"
    echo '{"launchArgs":"-c x=1"}'; exit 0 ;;
  --purposes) [ -n "${CSTUB_PURPOSES_RC:-}" ] && exit "$CSTUB_PURPOSES_RC"; e='{}'; printf '%s\n' "${CSTUB_PURPOSES:-$e}"; exit 0 ;;
esac
exit 2
STUB

mk_repo() {
    local r="$1" d
    mkdir -p "$r/scripts/himmelctl" || return 1
    for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
        cp -R "$HERE/../$d" "$r/scripts/$d" || return 1
    done
    cp "$HERE/../chokepoints.json" "$r/scripts/chokepoints.json" || return 1
    mkdir -p "$r/scripts/hooks" && cp "$HERE/../hooks/run-hook-with-bash.js" "$HERE/../hooks/hook-integrity.js" "$r/scripts/hooks/" || return 1
    for d in "$HERE"/../../marketplace/plugins/*/.mcp.json; do
        [ -f "$d" ] || continue
        d="${d%/.mcp.json}"
        mkdir -p "$r/marketplace/plugins/${d##*/}" && cp "$d/.mcp.json" "$r/marketplace/plugins/${d##*/}/.mcp.json" || return 1
    done
}
commit_repo() {
    git -C "$1" init -q && git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@t commit -qm fixture
}
REPO="$T/repo"; REALREPO="$T/realrepo"; AGYREPO="$T/agyrepo"
mk_repo "$REPO" && mk_repo "$REALREPO" && mk_repo "$AGYREPO" || { bad "cannot build the fixture checkouts"; exit 1; }
cp "$T/resolver-pick.sh" "$REPO/scripts/lanes/profile-settings.sh"
cp "$T/resolver.sh" "$REPO/scripts/lanes/stub-1.sh"
cp "$T/resolver2.sh" "$REPO/scripts/lanes/stub-2.sh"
for r in "$REPO" "$REALREPO" "$AGYREPO"; do cp "$T/codex-stub.sh" "$r/scripts/codex/codex-profiles.sh"; done
cat > "$T/agy-registry.json" <<'JSON'
{"profiles":{"design":{"resolve":"addon","fromProfiles":["design"]}}}
JSON
jq --slurpfile r "$T/agy-registry.json" '.profiles = $r[0].profiles' "$HERE/antigravity-profiles.json" > "$AGYREPO/scripts/t3/antigravity-profiles.json" || exit 1
jq '.profiles.design = {"enable":[]}' "$HERE/../lanes/plugin-profiles.json" > "$AGYREPO/scripts/lanes/plugin-profiles.json" || exit 1
cp "$T/resolver2.sh" "$AGYREPO/scripts/lanes/profile-settings.sh"
cat > "$AGYREPO/scripts/antigravity/install-antigravity-backstop.sh" <<'STUB'
#!/usr/bin/env bash
for d in "${T3CODE_HOME:?}"/userdata/providers/antigravity/*/; do
  [ -d "$d" ] || continue
  mkdir -p "$d/config"
  f="$d/config/hooks.json"
  [ -f "$f" ] || printf '{}' > "$f"
  jq '. * {"himmel-antigravity-backstop":{}}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
STUB
chmod +x "$AGYREPO/scripts/antigravity/install-antigravity-backstop.sh"
commit_repo "$REPO" && commit_repo "$REALREPO" && commit_repo "$AGYREPO" || { bad "cannot commit the fixture checkouts"; exit 1; }
GEN="$REPO/scripts/t3/provider-instances.sh"
RGEN="$REALREPO/scripts/t3/provider-instances.sh"

CHIEF_ARGS="--settings /x/291b/chief.json --mcp-config /x/m/chief.mcp.json --strict-mcp-config"
CFG="$HOME/.himmel/config.json"
narrow_part() { sed -n '/^# add to \.t3\.instance_narrow/,$p' <<<"$1"; }
set_cfg() { jq -c '.t3.instance_narrow //= []' <<<"$1" > "$CFG"; }

S="$T/settings.json"
cat > "$S" <<'JSON'
{"idleCompaction":true,"providerInstances":{"claudeAgent_claude_chief":{"driver":"claudeAgent","displayName":"Claude (chief)","enabled":true,"config":{"launchArgs":"--settings /x/291b/chief.json --mcp-config /x/m/chief.mcp.json --strict-mcp-config"}},"mine":{"driver":"codex","enabled":true}}}
JSON
cp "$S" "$T/orig.json"

for cfg in '' '{"t3":{}}'; do
    rm -f "$CFG"; [ -z "$cfg" ] || printf '%s' "$cfg" > "$CFG"
    out="$(bash "$GEN" --settings-file "$S" 2>&1)"; rc=$?
    expect_eq "no list in the config ('$cfg'): rc 0" "$rc" 0
    expect_ok "no list in the config ('$cfg'): the proposed entries are still shown" grep -q '^+.*claudeAgent_alpha' <<<"$out"
    expect_fail "no list in the config ('$cfg'): nothing is said about one" grep -qE 'instance_narrow|^(claudeAgent_alpha|mine)$' <<<"$out"
done
set_cfg '{}'
out="$(bash "$GEN" --settings-file "$S" 2>&1)"; rc=$?
expect_eq "dry-run exits 0" "$rc" 0
expect_ok "dry-run leaves file untouched" cmp -s "$S" "$T/orig.json"
expect_ok "dry-run diff names claudeAgent_alpha" grep -q 'claudeAgent_alpha' <<<"$out"
expect_ok "prints allowlist id claudeAgent_alpha" grep -q '^claudeAgent_alpha$' <<<"$out"
expect_fail "no allowlist id for a profile already covered" grep -q '^claudeAgent_chief$' <<<"$out"

expect_ok "dry-run names .t3.instance_narrow" grep -q 'add to \.t3\.instance_narrow in ' <<<"$out"
expect_fail "dry-run never names the dead .t3.instance_allowlist key" grep -q 'instance_allowlist' <<<"$out"
expect_ok "dry-run prints an enabled non-Claude instance (mine)" grep -q '^mine$' <<<"$out"
offered="$(sed '1,/^# add to /d' <<<"$out")"
expect_eq "control: an empty list lacks more than one id" "$([ "$(grep -c . <<<"$offered")" -gt 1 ] && echo yes)" yes
set_cfg "$(jq -Rsc '{t3:{instance_narrow:(split("\n") | map(select(. != "" and . != "mine")))}}' <<<"$offered")"
out="$(bash "$GEN" --settings-file "$S" 2>&1)"
expect_eq "a list that lacks one id: only that id is printed" "$(sed '1,/^# add to /d' <<<"$out")" mine
set_cfg "$(jq -Rsc '{t3:{instance_narrow:split("\n")}}' <<<"$offered")"
expect_fail "a list that holds every id: nothing is said about it" grep -q 'instance_narrow' <<<"$(bash "$GEN" --settings-file "$S" 2>&1)"
printf '{"t3":{"instance_narrow":[]}} {' > "$CFG"
out="$(bash "$GEN" --settings-file "$S" 2>&1)"
expect_ok "a config that cannot be read is named, not taken for no list" grep -q 'config.json cannot be read; the ids missing from .t3.instance_narrow are not named' <<<"$out"
expect_eq "a config that cannot be read: no id is offered" "$(narrow_part "$out")" ""
set_cfg '{}'
N="$T/narrow.json"
cat > "$N" <<'JSON'
{"providerInstances":{"grok":{"driver":"grok","enabled":true},"cursor":{"driver":"cursor","enabled":true},"antigravity":{"driver":"antigravity","enabled":true},"antigravity_design":{"driver":"antigravity","enabled":true},"acpRegistry_github_copilot":{"driver":"acpRegistry","enabled":true},"codex":{"driver":"codex"},"offprov":{"driver":"cursor","enabled":false},"claudeAgent_old":{"driver":"claudeAgent","enabled":true}}}
JSON
out="$(bash "$GEN" --settings-file "$N" 2>&1)"
for id in grok cursor antigravity antigravity_design acpRegistry_github_copilot codex; do
    expect_ok "dry-run prints enabled instance $id" grep -qx "$id" <<<"$out"
done
expect_fail "control: a disabled instance is not printed" grep -qx 'offprov' <<<"$out"
expect_fail "control: a claudeAgent instance already in the file is not re-printed" grep -qx 'claudeAgent_old' <<<"$out"
expect_eq "an explicit codex entry is printed once" "$(grep -cx 'codex' <<<"$out")" 1

BI="$T/builtins.json"
printf '{"providerInstances":{}}' > "$BI"
out="$(bash "$GEN" --settings-file "$BI" 2>&1)"; rc=$?
expect_eq "dry-run on empty providerInstances exits 0" "$rc" 0
for id in codex claudeAgent; do
    expect_eq "empty providerInstances prints the built-in $id once" "$(grep -cx "$id" <<<"$out")" 1
done
expect_ok "apply on empty providerInstances exits 0" bash "$GEN" --apply --settings-file "$BI"
expect_eq "no codex settings row is written" "$(jq -r '.providerInstances|has("codex")' "$BI")" false

for id in codex claudeAgent; do
    other=codex; [ "$id" = codex ] && other=claudeAgent
    for shape in '"enabled":false' '"enabled":false,"config":{"enabled":true}' '"enabled":true,"config":{"enabled":false}' '"config":{"enabled":false}'; do
        printf '{"providerInstances":{"%s":{"driver":"%s",%s}}}' "$id" "$id" "$shape" > "$BI"
        out="$(bash "$GEN" --settings-file "$BI" 2>&1)"; rc=$?
        expect_eq "disabled built-in $id ($shape) is off the list, $other stays on it" \
            "$rc|$(grep -cx "$id" <<<"$out")|$(grep -cx "$other" <<<"$out")" "0|0|1"
    done
done

expect_ok "apply exits 0" bash "$GEN" --apply --settings-file "$S"
expect_eq "alpha launchArgs has settings and mcp" "$(launch_args "$S" claudeAgent_alpha)" "--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"
expect_eq "beta launchArgs has settings only" "$(launch_args "$S" claudeAgent_beta)" "--settings /stable/h1/beta.json"
expect_eq "instance driver is claudeAgent" "$(jq -r '.providerInstances.claudeAgent_alpha.driver' "$S")" claudeAgent

expect_eq "unrelated instance preserved" "$(jq -r '.providerInstances.mine.driver' "$S")" codex
expect_eq "existing chief instance untouched" "$(launch_args "$S" claudeAgent_claude_chief)" "$CHIEF_ARGS"
expect_eq "covered profile not duplicated" "$(jq -r '.providerInstances|has("claudeAgent_chief")' "$S")" false
expect_eq "unrelated top-level keys preserved" "$(jq -r '.idleCompaction' "$S")" true

H12=0123456789ab
LP="$HOME/.himmel/launch-profiles"
SH="$T/shared.json"
jq -n --arg b "--settings $LP/$H12/beta.json" --arg a "--settings $LP/$H12/alpha.json --mcp-config $LP/mcp-$H12/alpha.mcp.json --strict-mcp-config" \
    --arg own "--settings /my/$H12/beta.json" --arg gone "--settings $LP/$H12/gone.json" --arg mix "--settings $LP/$H12/alpha.json --mcp-config /my/mcp-$H12/alpha.mcp.json --strict-mcp-config" \
    '{providerInstances:{
        claudeAgent_beta:{driver:"claudeAgent",enabled:true,config:{launchArgs:$b}},
        claudeAgent_second:{driver:"claudeAgent",enabled:true,displayName:"Second",config:{launchArgs:$b}},
        claudeAgent_claude_alpha:{driver:"claudeAgent",enabled:true,config:{launchArgs:$a}},
        claudeAgent_mine:{driver:"claudeAgent",enabled:true,config:{launchArgs:($b + " --verbose")}},
        claudeAgent_gone:{driver:"claudeAgent",enabled:true,config:{launchArgs:$gone}},
        claudeAgent_own:{driver:"claudeAgent",enabled:true,config:{launchArgs:$own}},
        claudeAgent_mix:{driver:"claudeAgent",enabled:true,config:{launchArgs:$mix}}}}' > "$SH"
expect_ok "shared: apply exits 0" bash "$GEN" --apply --settings-file "$SH"
expect_eq "shared: an entry whose profile a second entry uses gets today's file" "$(launch_args "$SH" claudeAgent_beta)" "--settings /stable/h1/beta.json"
expect_eq "shared: the second entry gets it too" "$(launch_args "$SH" claudeAgent_second)" "--settings /stable/h1/beta.json"
expect_eq "shared: the second entry keeps its name" "$(jq -r '.providerInstances.claudeAgent_second.displayName' "$SH")" Second
expect_eq "shared: an entry under another name gets today's file and server list" "$(launch_args "$SH" claudeAgent_claude_alpha)" \
    "--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"
expect_eq "shared: it still takes no second entry" "$(jq -r '.providerInstances|has("claudeAgent_alpha")' "$SH")" false
expect_eq "shared: control: launch settings of your own stay" "$(launch_args "$SH" claudeAgent_mine)" "--settings $LP/$H12/beta.json --verbose"
expect_eq "shared: control: a file of no known profile stays" "$(launch_args "$SH" claudeAgent_gone)" "--settings $LP/$H12/gone.json"
expect_eq "shared: control: your own file in a folder of your own stays" "$(launch_args "$SH" claudeAgent_own)" "--settings /my/$H12/beta.json"
expect_eq "shared: control: a server list in a folder of your own stays" "$(launch_args "$SH" claudeAgent_mix)" "--settings $LP/$H12/alpha.json --mcp-config /my/mcp-$H12/alpha.mcp.json --strict-mcp-config"

limits_of() { jq -c --arg id "$2" '.providerInstances[$id].config.usageLimits' "$1"; }
expect_eq "generated profile instance alpha has the limits switch off" "$(limits_of "$S" claudeAgent_alpha)" false
expect_eq "generated profile instance beta has the limits switch off" "$(limits_of "$S" claudeAgent_beta)" false
expect_eq "existing covering profile instance has the limits switch off" "$(limits_of "$S" claudeAgent_claude_chief)" false
expect_eq "built-in claudeAgent keeps its limits row (no switch written)" "$(limits_of "$S" claudeAgent)" null
expect_eq "non-claude instance gets no limits switch" "$(jq -c '.providerInstances.mine.config.usageLimits' "$S")" null

env_of() { jq -r --arg id "$2" --arg n "$3" '[.providerInstances[$id].environment // [] | .[] | select(.name == $n) | .value] | if length == 0 then "none" else join(",") end' "$1"; }
CAPS="$HERE/../lib/subagent-caps.sh"
want_model="$(sed -n 's/^ *"CLAUDE_CODE_SUBAGENT_MODEL=\([^"]*\)"$/\1/p' "$CAPS")"
want_effort="$(sed -n 's/^ *"CLAUDE_CODE_SUBAGENT_EFFORT=\([^"]*\)"$/\1/p' "$CAPS")"
expect_eq "the backstop values are read from subagent-caps.sh" "$want_model/$want_effort" "sonnet/medium"
for id in claudeAgent_alpha claudeAgent_beta claudeAgent_claude_chief claudeAgent; do
    expect_eq "Claude instance $id carries the helper model backstop" "$(env_of "$S" "$id" CLAUDE_CODE_SUBAGENT_MODEL)" "$want_model"
    expect_eq "Claude instance $id carries the helper effort backstop" "$(env_of "$S" "$id" CLAUDE_CODE_SUBAGENT_EFFORT)" "$want_effort"
done
expect_eq "a non-Claude instance gets no backstop" "$(env_of "$S" mine CLAUDE_CODE_SUBAGENT_MODEL)" none
expect_eq "no backstop names the forcing variable" "$(jq '[.providerInstances[] | .environment // [] | .[] | select(.name == "CLAUDE_CODE_SUBAGENT_MODEL_FORCE")] | length' "$S")" 0
E1="$T/env1.json"
printf '{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","enabled":true,"environment":[{"name":"CLAUDE_CODE_SUBAGENT_MODEL","value":"opus"},{"name":"KEEP","value":"1"}],"config":{"launchArgs":"--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"}}}}' > "$E1"
expect_ok "an instance with its own environment: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$E1"
expect_eq "an explicit operator backstop value is kept" "$(env_of "$E1" claudeAgent_alpha CLAUDE_CODE_SUBAGENT_MODEL)" opus
expect_eq "the missing backstop is added beside it" "$(env_of "$E1" claudeAgent_alpha CLAUDE_CODE_SUBAGENT_EFFORT)" "$want_effort"
expect_eq "an unrelated environment entry is kept" "$(env_of "$E1" claudeAgent_alpha KEEP)" 1
E2="$T/env2.json"
printf '{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","enabled":true,"environment":false,"config":{"launchArgs":"--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"}}}}' > "$E2"
expect_ok "an instance whose environment is not a list: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$E2"
expect_eq "an environment that is not a list is left alone" "$(jq -c '.providerInstances.claudeAgent_alpha.environment' "$E2")" false

TD="$HIMMEL_TMP_ROOT"
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null; }
for id in claudeAgent_alpha claudeAgent_beta claudeAgent_claude_chief claudeAgent mine; do
    expect_eq "instance $id gets its own disk TMPDIR" "$(env_of "$S" "$id" TMPDIR)" "$TD/session.t3-$id"
    expect_eq "instance $id TMPDIR exists, mode 700" "$(mode_of "$TD/session.t3-$id")" 700
done
expect_eq "a Claude instance keeps its own tmp at /tmp" "$(env_of "$S" claudeAgent_alpha CLAUDE_CODE_TMPDIR)" /tmp
expect_eq "the built-in Claude instance too" "$(env_of "$S" claudeAgent CLAUDE_CODE_TMPDIR)" /tmp
expect_eq "a non-Claude instance gets no CLAUDE_CODE_TMPDIR" "$(env_of "$S" mine CLAUDE_CODE_TMPDIR)" none
TF="$T/tmpenv.json"
printf '%s' '{"providerInstances":{"own":{"driver":"claudeAgent","environment":[{"name":"TMPDIR","value":"/srv/own"},{"name":"CLAUDE_CODE_TMPDIR","value":"/srv/cc"}]},"moved":{"driver":"codex","environment":[{"name":"TMPDIR","value":"'"$TD"'/session.t3-other"}]},"foreign":{"driver":"codex","environment":[{"name":"TMPDIR","value":"/mnt/fast/session.t3-foreign"}]},"x/../../esc":{"driver":"codex","environment":[{"name":"TMPDIR","value":"'"$TD"'/session.t3-x/../../esc"}]}}}' > "$TF"
cp "$TF" "$T/tmpenv.orig"
rm -rf "$TD"
expect_ok "temp dirs: dry-run" env T3_PI_PROFILES=alpha bash "$GEN" --settings-file "$TF"
expect_fail "temp dirs: dry-run makes none" compgen -G "$TD/session.t3-*"
expect_ok "temp dirs: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$TF"
expect_eq "an operator TMPDIR is kept" "$(env_of "$TF" own TMPDIR)" /srv/own
expect_eq "an operator CLAUDE_CODE_TMPDIR is kept" "$(env_of "$TF" own CLAUDE_CODE_TMPDIR)" /srv/cc
expect_eq "a generated TMPDIR value follows the instance id and root" "$(env_of "$TF" moved TMPDIR)" "$TD/session.t3-moved"
expect_eq "an operator TMPDIR off the temp root is kept, whatever its suffix" "$(env_of "$TF" foreign TMPDIR)" /mnt/fast/session.t3-foreign
expect_fail "an id with a slash makes no dir outside the temp root" test -e "$T/esc"
rmdir "$TD/session.t3-moved"
expect_ok "temp dirs: a no-change apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$TF"
expect_ok "a no-change apply remakes a missing temp dir" test -d "$TD/session.t3-moved"
MV="$T/moved.json"
printf '{"providerInstances":{"antigravity_design":{"driver":"antigravity","enabled":true},"mine":{"driver":"codex"}}}' > "$MV"
move_run() { env HIMMEL_TMP_ROOT="$1" T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$MV" >/dev/null 2>&1; }
move_run "$T/root-a"; rc1=$?
move_run "$T/root-b"; rc2=$?
expect_eq "a moved temp root applies" "$rc1|$rc2" "0|0"
for id in antigravity_design mine; do
    expect_eq "a moved temp root carries the $id TMPDIR along" "$(env_of "$MV" "$id" TMPDIR)" "$T/root-b/session.t3-$id"
done
cp "$MV" "$T/moved.b"
move_run "$T/root-a"; printf '%s' "$(cat "$T/moved.b")" > "$MV"; move_run "$T/root-c"; rc=$?
expect_eq "a restored older file still follows a later move" "$rc|$(env_of "$MV" antigravity_design TMPDIR)" "0|$T/root-c/session.t3-antigravity_design"
printf '{"providerInstances":{"mine":{"driver":"codex","environment":[{"name":"TMPDIR","value":"%s/session.t3-shared cache"}]}}}' "$T/root-c" > "$MV"
move_run "$T/root-c"
expect_eq "a path that is no instance id stays the operator's" "$(env_of "$MV" mine TMPDIR)" "$T/root-c/session.t3-shared cache"
cp "$T/moved.b" "$MV"; rm -rf "$T/root-b"
move_run /dev/shm/t3pi; rc=$?
expect_eq "an unusable root leaves the entries as they were" "$(env_of "$MV" mine TMPDIR)" "$T/root-b/session.t3-mine"
expect_eq "a temp root that became unusable does not block the apply" "$rc" 0
printf '{"providerInstances":{}}' > "$T/ramroot.json"
ram_out="$(env HIMMEL_TMP_ROOT=/dev/shm/t3pi T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$T/ramroot.json" 2>&1)"; rc=$?
expect_eq "a RAM temp root: rc 0" "$rc" 0
expect_eq "a RAM temp root: no TMPDIR entry" "$(env_of "$T/ramroot.json" claudeAgent_alpha TMPDIR)" none
expect_ok "a RAM temp root: one line names it" grep -q 'no usable disk temp root' <<<"$ram_out"

L1="$T/limits1.json"
cat > "$L1" <<'JSON'
{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","displayName":"Claude (alpha)","enabled":true,"config":{"launchArgs":"--settings /old/alpha.json","usageLimits":true}}}}
JSON
expect_ok "explicit usageLimits true: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$L1"
expect_eq "an explicit operator usageLimits value is kept" "$(limits_of "$L1" claudeAgent_alpha)" true
L3="$T/limits3.json"
printf '{"providerInstances":{"alpha":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /other/x.json"}}}}' > "$L3"
expect_ok "unprefixed instance named like a profile: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$L3"
expect_eq "an instance that merely shares a profile's name gets no limits switch" "$(limits_of "$L3" alpha)" null
L2="$T/limits2.json"
printf '{"providerInstances":{}}' > "$L2"
expect_ok "the null profile: apply" env T3_PI_PROFILES=alpha,operator bash "$GEN" --apply --settings-file "$L2"
expect_eq "the null profile gets no instance" "$(jq -r '.providerInstances | has("claudeAgent_operator")' "$L2")" false

cp "$S" "$T/after1.json"
expect_ok "second apply exits 0" bash "$GEN" --apply --settings-file "$S"
expect_ok "second apply leaves file byte-identical" cmp -s "$S" "$T/after1.json"
nbak=0; for f in "$T"/settings.json.bak.*; do [ -e "$f" ] && nbak=$((nbak+1)); done
expect_eq "apply wrote exactly one timestamped backup" "$nbak" 1

SL="$T/sl"; mkdir -p "$SL"
printf '{"providerInstances":{}}' > "$SL/real.json"
ln -s "$SL/real.json" "$SL/link.json"
sl_before="$(cksum < "$SL/real.json")"
sl_err="$(bash "$GEN" --apply --settings-file "$SL/link.json" 2>&1 >/dev/null)"; sl_rc=$?
expect_eq "symlinked settings file is refused rc 2" "$sl_rc" 2
expect_ok "symlink refusal names the link path" grep -qF "$SL/link.json" <<<"$sl_err"
expect_eq "symlink target is untouched" "$(cksum < "$SL/real.json")" "$sl_before"
expect_ok "symlink is still a symlink" test -L "$SL/link.json"
nbk=0; for f in "$SL"/*.bak.*; do [ -e "$f" ] && nbk=$((nbk+1)); done
expect_eq "symlink refusal writes no backup" "$nbk" 0

RT="$T/ret"; mkdir -p "$RT"
printf '{"providerInstances":{}}' > "$RT/settings.json"
for i in 1 2 3 4 5 6 7; do : > "$RT/settings.json.bak.2026010${i}T000000Z"; done
: > "$RT/settings.json.bak.notastamp"
expect_ok "retention: changing run with N=3" env T3_PI_MAX_BACKUPS=3 bash "$GEN" --apply --settings-file "$RT/settings.json"
nkept=0; for f in "$RT"/settings.json.bak.*T*Z; do [ -e "$f" ] && nkept=$((nkept+1)); done
expect_eq "retention keeps exactly N stamped backups" "$nkept" 3
expect_ok "retention keeps the newest backup" test -e "$RT/settings.json.bak.20260107T000000Z"
expect_fail "retention prunes the oldest backup" test -e "$RT/settings.json.bak.20260101T000000Z"
expect_ok "retention leaves non-matching files alone" test -e "$RT/settings.json.bak.notastamp"
for badn in 0 00 007 123456 x; do
    expect_rc "bad T3_PI_MAX_BACKUPS '$badn' is refused" 2 env T3_PI_MAX_BACKUPS="$badn" bash "$GEN" --settings-file "$RT/settings.json"
done
: > "$RT/settings.json.bak.1xT2Z"
ln -s "$RT/settings.json" "$RT/settings.json.bak.20250101T000000Z"
printf '{"providerInstances":{"x":{"driver":"cursor"}}}' > "$RT/settings.json"
expect_ok "retention: changing run with N=1" env T3_PI_MAX_BACKUPS=1 bash "$GEN" --apply --settings-file "$RT/settings.json"
expect_ok "retention leaves a malformed stamp alone" test -e "$RT/settings.json.bak.1xT2Z"
expect_ok "retention leaves a stamp-shaped symlink alone" test -L "$RT/settings.json.bak.20250101T000000Z"

eo_out="$(env T3_PI_PROFILES="alpha,operator" bash "$GEN" --settings-file "$S" 2>&1)"; eo_rc=$?
expect_eq "a profile with no entry is not resolved, rc 0" "$eo_rc|$(grep -c 'carries the default Artifact deny only' <<<"$eo_out")" "0|0"
expect_fail "resolver failure refused" env T3_PI_PROFILES="alpha,broken" bash "$GEN" --settings-file "$S"

G="$T/gcp.json"
cat > "$G" <<'JSON'
{"providerInstances":{"claudeAgent_worker-gcp":{"driver":"claudeAgent","enabled":true,"environment":[{"name":"GCLOUD","value":"/opt/gcloud"},{"name":"GCP_WORKER_PROJECT","value":"demo-proj-123"}],"config":{}}}}
JSON
expect_rc "worker-gcp with GCLOUD and GCP_WORKER_PROJECT renders (not a bypass): rc 0" 0 env T3_PI_PROFILES=worker-gcp bash "$GEN" --settings-file "$G"
expect_rc "worker-gcp apply succeeds: rc 0" 0 env T3_PI_PROFILES=worker-gcp bash "$GEN" --apply --settings-file "$G"
expect_eq "worker-gcp apply keeps the operator GCLOUD and GCP_WORKER_PROJECT" "$(jq -r '[.providerInstances["claudeAgent_worker-gcp"].environment[] | select(.name=="GCLOUD" or .name=="GCP_WORKER_PROJECT") | .value] | join(",")' "$G")" "/opt/gcloud,demo-proj-123"
expect_eq "worker-gcp apply writes no *_OK or BYPASS entry" "$(jq -r '[.providerInstances["claudeAgent_worker-gcp"].environment[].name | select(test("_OK$|BYPASS"))] | length' "$G")" 0

B="$T/bypass.json"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"environment":[{"name":"EDIT_ON_MAIN_OK","value":"1"}]}}}}
JSON
cp "$B" "$T/bypass.orig"
expect_rc "env entry *_OK refused with rc 3" 3 bash "$GEN" --apply --settings-file "$B"
expect_ok "bypass refusal leaves file untouched" cmp -s "$B" "$T/bypass.orig"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"env":{"GUARD_BYPASS_X":"1"}}}}}
JSON
expect_rc "env object *BYPASS* refused (dry-run too)" 3 bash "$GEN" --settings-file "$B"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"env":{},"environment":[{"name":"X_OK","value":"1"}]}}}}
JSON
expect_rc "empty env does not hide a bypass flag in environment" 3 bash "$GEN" --settings-file "$B"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"environment":[7]}}}}
JSON
expect_fail "a malformed environment entry fails closed" bash "$GEN" --apply --settings-file "$B"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","environment":[{"name":"EDIT_ON_MAIN_OK","value":"1"}],"config":{}}}}
JSON
expect_rc "instance-level environment *_OK refused" 3 bash "$GEN" --settings-file "$B"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","environment":[{"name":"SAFE","value":"1"}],"config":{"launchArgs":"--settings /x/y.json --dangerously-skip-permissions"}}}}
JSON
expect_rc "launchArgs with --dangerously-skip-permissions refused" 3 bash "$GEN" --settings-file "$B"
cat > "$B" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"launchArgs":"--permission-mode bypassPermissions"}}}}
JSON
expect_rc "launchArgs with --permission-mode bypassPermissions refused" 3 bash "$GEN" --settings-file "$B"

M="$T/bad.json"; printf '{"providerInstances": {' > "$M"; cp "$M" "$T/bad.orig"
expect_fail "malformed file refused" bash "$GEN" --apply --settings-file "$M"
expect_ok "malformed file untouched" cmp -s "$M" "$T/bad.orig"
nbad=0; for f in "$T"/bad.json.bak.*; do [ -e "$f" ] && nbad=$((nbad+1)); done
expect_eq "no backup made for malformed file" "$nbad" 0

expect_fail "missing settings file refused" bash "$GEN" --apply --settings-file "$T/nope.json"
expect_fail "missing --settings-file refused" bash "$GEN" --apply

R1="$T/relay1.json"
cat > "$R1" <<'JSON'
{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","displayName":"Claude (alpha)","enabled":true,"config":{"launchArgs":"--settings /old/alpha.json"}},"claudeAgent_alpha_relay":{"driver":"claudeAgent","displayName":"Claude (alpha) + chief relay","enabled":true,"config":{"launchArgs":"--settings /old/alpha.json"}}}}
JSON
expect_ok "relay copy does not mark base covered: apply" env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R1"
expect_eq "relay copy does not mark base covered: base refreshed" "$(launch_args "$R1" claudeAgent_alpha)" "--settings /stable/h2/alpha.json"

R2="$T/relay2.json"
cat > "$R2" <<'JSON'
{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","displayName":"Claude (alpha)","enabled":true,"config":{"launchArgs":"--settings /old/alpha.json"}}}}
JSON
set_cfg '{"t3":{"relay_instances":["claudeAgent_alpha"]}}'
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --settings-file "$R2" 2>&1)"; rc=$?
expect_eq "relay dry-run exits 0" "$rc" 0
expect_ok "relay dry-run proposes claudeAgent_alpha_relay" grep -q 'claudeAgent_alpha_relay' <<<"$out"
expect_ok "relay dry-run prints the _relay allowlist id" grep -q '^claudeAgent_alpha_relay$' <<<"$out"
set_cfg '{"t3":{"relay_instances":["mine"]}}'
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --settings-file "$T/orig.json" 2>&1)"
expect_eq "control: a non-Claude relay copy is printed once" "$(grep -cx 'mine_relay' <<<"$out")" 1
set_cfg '{"t3":{"relay_instances":["claudeAgent_alpha"]}}'

R3="$T/relay3.json"
printf '{"providerInstances":{}}' > "$R3"
expect_ok "relay apply exits 0" env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R3"
expect_eq "copy has the base driver" "$(jq -r '.providerInstances.claudeAgent_alpha_relay.driver' "$R3")" claudeAgent
expect_eq "copy has the base's current launchArgs" "$(launch_args "$R3" claudeAgent_alpha_relay)" "$(launch_args "$R3" claudeAgent_alpha)"
expect_eq "copy is named '+ chief relay'" "$(jq -r '.providerInstances.claudeAgent_alpha_relay.displayName' "$R3")" "Claude (alpha) + chief relay"
expect_eq "copy is enabled" "$(jq -r '.providerInstances.claudeAgent_alpha_relay.enabled' "$R3")" true
expect_eq "copy carries the base's limits switch off" "$(limits_of "$R3" claudeAgent_alpha_relay)" false
cp "$R3" "$T/relay3.after1"
expect_ok "second relay apply exits 0" env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R3"
expect_ok "second relay apply is a no-op" cmp -s "$R3" "$T/relay3.after1"

jq '.providerInstances.claudeAgent_alpha_relay |= (.displayName="hand" | .config.launchArgs="--settings /bad.json")' "$R3" > "$T/relay3.edit" && cp "$T/relay3.edit" "$R3"
expect_ok "hand-edited copy: apply" env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R3"
expect_ok "hand-edited copy regenerated from its base" cmp -s "$R3" "$T/relay3.after1"

expect_ok "base moves: apply" env PI_STUB=1 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R3"
expect_eq "copy follows the base in the same run" "$(launch_args "$R3" claudeAgent_alpha_relay)" "$(launch_args "$R3" claudeAgent_alpha)"

for off in '{"t3":{}}' '{"t3":{"relay_instances":[]}}' '{}' ; do
    set_cfg "$off"
    R="$T/off.json"; printf '{"providerInstances":{}}' > "$R"
    env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" >/dev/null 2>&1
    expect_eq "no _relay id when config is $off" "$(jq -r '.providerInstances|"\(has("claudeAgent_alpha")) \([keys[]|select(endswith("_relay"))]|length)"' "$R")" "true 0"
done
rm -f "$CFG"
R="$T/off.json"; printf '{"providerInstances":{}}' > "$R"
env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" >/dev/null 2>&1
expect_eq "no _relay id with no config file" "$(jq -r '.providerInstances|"\(has("claudeAgent_alpha")) \([keys[]|select(endswith("_relay"))]|length)"' "$R")" "true 0"
set_cfg '{}'

printf '{"t3":{"relay_instances":["claudeAgent_alpha"]}}' > "$T/other.json"
R="$T/seam.json"; printf '{"providerInstances":{}}' > "$R"
env T3_PI_CONFIG="$T/other.json" PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" >/dev/null 2>&1
expect_eq "T3_PI_CONFIG is not read" "$(jq -r '.providerInstances|"\(has("claudeAgent_alpha")) \([keys[]|select(endswith("_relay"))]|length)"' "$R")" "true 0"

set_cfg '{"t3":{"relay_instances":["nope","claudeAgent_alpha"]}}'
R="$T/unk.json"; printf '{"providerInstances":{}}' > "$R"
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" 2>&1)"; rc=$?
expect_eq "unknown id: rc 0" "$rc" 0
expect_ok "unknown id: warns naming it" grep -q "nope" <<<"$out"
expect_eq "unknown id: no copy" "$(jq -r '.providerInstances|has("nope_relay")' "$R")" false
expect_eq "unknown id: known id still copied" "$(jq -r '.providerInstances|has("claudeAgent_alpha_relay")' "$R")" true

set_cfg '{"t3":{"relay_instances":["antigravity"]}}'
R="$T/anti.json"
cat > "$R" <<'JSON'
{"providerInstances":{"antigravity":{"driver":"antigravity","displayName":"Antigravity","enabled":false,"config":{"x":1}}}}
JSON
env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" >/dev/null 2>&1
expect_eq "antigravity copy keeps its driver" "$(jq -r '.providerInstances.antigravity_relay.driver' "$R")" antigravity
expect_eq "antigravity copy keeps its config" "$(jq -c '.providerInstances.antigravity_relay.config' "$R")" '{"x":1}'
expect_eq "antigravity copy is enabled and named" "$(jq -r '.providerInstances.antigravity_relay|"\(.enabled) \(.displayName)"' "$R")" "true Antigravity + chief relay"

set_cfg '{"t3":{"relay_instances":["codex"]}}'
R="$T/codex.json"; printf '{"providerInstances":{}}' > "$R"
env T3_PI_BUILTIN_RELAY=1 PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" >/dev/null 2>&1
expect_eq "codex gate on: driver-only entry" "$(jq -c '.providerInstances.codex_relay | del(.environment)' "$R")" '{"driver":"codex","enabled":true,"displayName":"codex + chief relay"}'
expect_eq "a relay copy gets its own TMPDIR" "$(env_of "$R" codex_relay TMPDIR)" "$TD/session.t3-codex_relay"
R="$T/codex2.json"; printf '{"providerInstances":{}}' > "$R"
out="$(env T3_PI_BUILTIN_RELAY=0 PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" 2>&1)"; rc=$?
expect_eq "codex gate off: rc 0" "$rc" 0
expect_eq "codex gate off: no entry" "$(jq -r '.providerInstances|has("codex_relay")' "$R")" false
expect_ok "codex gate off: warns naming the switch" grep -q 'T3_PI_BUILTIN_RELAY' <<<"$out"

set_cfg '{"t3":{"relay_instances":["evil"]}}'
R="$T/evil.json"
cat > "$R" <<'JSON'
{"providerInstances":{"evil":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--permission-mode bypassPermissions"}}}}
JSON
cp "$R" "$T/evil.orig"
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$R" 2>&1)"; rc=$?
expect_eq "bypass base with relay: rc 3" "$rc" 3
expect_ok "bypass refusal names the copy" grep -q 'evil_relay' <<<"$out"
expect_ok "bypass refusal leaves file untouched" cmp -s "$R" "$T/evil.orig"
set_cfg '{}'

settings_of() { launch_args "$1" "$2" | sed -n 's/^--settings \([^ ]*\).*/\1/p'; }
artifact_of() { jq -r '(.permissions.deny // []) | index("Artifact") | tostring' "$1" 2>/dev/null || echo unreadable; }
A="$T/artifact.json"; printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"binaryPath":"/opt/claude"}}}}' > "$A"
env T3_PI_PROFILES="user,code-ui,operator" T3_PI_EMPTY_OK=operator bash "$RGEN" --apply --settings-file "$A" >/dev/null 2>&1
expect_eq "default instance denies Artifact" "$(artifact_of "$(settings_of "$A" claudeAgent)")" 0
expect_eq "default instance keeps its other config" "$(jq -r '.providerInstances.claudeAgent.config.binaryPath' "$A")" /opt/claude
expect_eq "the null profile has no instance beside the default one" "$(jq -r '.providerInstances | has("claudeAgent_operator")' "$A")" false
expect_eq "profile without artifact: true denies Artifact" "$(artifact_of "$(settings_of "$A" claudeAgent_code-ui)")" 0
expect_eq "artifact: true profile (user) keeps Artifact" "$(artifact_of "$(settings_of "$A" claudeAgent_user)")" null
printf '{"providerInstances":{}}' > "$A"
env T3_PI_PROFILES="user" bash "$RGEN" --apply --settings-file "$A" >/dev/null 2>&1
expect_eq "default instance is created when absent" "$(jq -r '.providerInstances.claudeAgent|"\(.driver) \(.enabled)"' "$A")" "claudeAgent true"
cp "$A" "$T/artifact.after1"
env T3_PI_PROFILES="user" bash "$RGEN" --apply --settings-file "$A" >/dev/null 2>&1
expect_ok "default instance: second apply is a no-op" cmp -s "$A" "$T/artifact.after1"

MH="$T/maintainer.json"; printf '{"providerInstances":{}}' > "$MH"
out="$(env T3_PI_PROFILES="user,maintainer-hooks" bash "$RGEN" --apply --settings-file "$MH" 2>&1)"; rc=$?
expect_eq "maintainer profile in the list: apply still exits 0" "$rc" 0
expect_eq "maintainer profile gets no T3 instance" "$(jq -r '.providerInstances|has("claudeAgent_maintainer-hooks")' "$MH")" false
expect_eq "maintainer profile: the other profile's instance is written" "$(jq -r '.providerInstances|has("claudeAgent_user")' "$MH")" true
expect_ok "maintainer profile: one stderr line names the skip" grep -q "^provider-instances: skip 'maintainer-hooks'" <<<"$out"
expect_fail "maintainer profile is not printed as an allowlist id" grep -q '^claudeAgent_maintainer-hooks$' <<<"$out"

MID=claudeAgent_maintainer-hooks
PI_DIR="$HOME/.himmel/launch-profiles"
sha12() { if command -v sha256sum >/dev/null 2>&1; then printf '%s\n' "$1" | sha256sum | cut -c1-12; else printf '%s\n' "$1" | shasum -a 256 | cut -c1-12; fi; }
MH_OFF="$T/mh-off"; mkdir -p "$MH_OFF"
mh_run() { env -u CLAUDECODE T3_PI_PROFILES=user HANDOVER_DIR="${MH_HD:-$MH_OFF}" bash "$RGEN" "$@"; }
S0_ENTRY='{"driver":"claudeAgent","displayName":"Claude (maintainer-hooks, operator only)","enabled":true,"config":{"launchArgs":"--settings /old/h/maintainer-hooks.json --mcp-config /old/mcp-h/maintainer-hooks.mcp.json --strict-mcp-config","usageLimits":false}}'
S0_OFF='{"driver":"claudeAgent","displayName":"Claude (maintainer-hooks, operator only)","enabled":false,"config":{"launchArgs":"--settings /old/h/maintainer-hooks.json --mcp-config /old/mcp-h/maintainer-hooks.mcp.json --strict-mcp-config","usageLimits":false}}'
entry_of() { jq -c --arg id "$MID" '.providerInstances[$id]' "$1"; }

MP="$T/mh-p3.json"; printf '{"providerInstances":{}}' > "$MP"
MH_S="$(cd "$REALREPO" && env -u CLAUDECODE node scripts/lanes/plugin-profiles.mjs maintainer-hooks)"
MH_M="$(cd "$REALREPO" && env -u CLAUDECODE node scripts/lanes/plugin-profiles.mjs maintainer-hooks --mcp-config)"
MH_SP="$PI_DIR/$(sha12 "$MH_S")/maintainer-hooks.json"
MH_MP="$PI_DIR/mcp-$(sha12 "$MH_M")/maintainer-hooks.mcp.json"
out="$(mh_run --maintainer-hooks --apply --settings-file "$MP" 2>&1)"; rc=$?
expect_eq "P3 --maintainer-hooks --apply exits 0" "$rc" 0
expect_eq "P3 launchArgs is the exact line the guard's own-settings rule accepts" "$(launch_args "$MP" "$MID")" "--settings $MH_SP --mcp-config $MH_MP --strict-mcp-config"
expect_ok "P3 the settings file exists" test -f "$MH_SP"
expect_ok "P3 the mcp file exists" test -f "$MH_MP"
expect_eq "P3 the settings file holds the resolver's maintainer settings" "$(cat "$MH_SP" 2>/dev/null)" "$MH_S"
expect_eq "P3 entry shape" "$(jq -c --arg id "$MID" '.providerInstances[$id] | {driver, displayName, enabled, usageLimits: .config.usageLimits}' "$MP")" '{"driver":"claudeAgent","displayName":"Claude (maintainer-hooks, operator only)","enabled":true,"usageLimits":false}'
expect_eq "P3 the entry carries no environment grant, only the two helper backstops" "$(jq -c --arg id "$MID" '[.providerInstances[$id].environment // [] | .[].name] | sort' "$MP")" '["CLAUDE_CODE_SUBAGENT_EFFORT","CLAUDE_CODE_SUBAGENT_MODEL","CLAUDE_CODE_TMPDIR","TMPDIR"]'
expect_eq "P3 the entry is not in the narrow list" "$(narrow_part "$out" | grep -ci 'maintainer')" 0
cp "$MP" "$T/mh-p3.after1"
mh_run --maintainer-hooks --apply --settings-file "$MP" >/dev/null 2>&1; rc=$?
expect_eq "P3 the second --maintainer-hooks --apply exits 0" "$rc" 0
expect_ok "P3 a second --maintainer-hooks --apply is a no-op" cmp -s "$MP" "$T/mh-p3.after1"
mkdir -p "$T/mh-on"
MPW="$T/mh-p3w.json"; printf '{"providerInstances":{}}' > "$MPW"
MH_HD="$T/mh-on" mh_run --maintainer-hooks --apply --settings-file "$MPW" >/dev/null 2>&1; rc=$?
expect_eq "P3 with the context defaults on: --maintainer-hooks --apply exits 0" "$rc" 0
expect_eq "P3 the maintainer entry carries no window and no other grant" "$(jq -c --arg id "$MID" '[.providerInstances[$id].environment // [] | .[] | select(.name | startswith("HIMMEL_") or . == "CLAUDE_CODE_AUTO_COMPACT_WINDOW") | .name + "=" + .value]' "$MPW")" '[]'

MP11="$T/mh-p11.json"
jq -c --arg id "$MID" '.providerInstances |= ({($id): .[$id]} + del(.[$id]))' "$MP" > "$MP11"
expect_eq "P11 setup: the current maintainer entry is first" "$(jq -r '.providerInstances | keys_unsorted | first' "$MP11")" "$MID"
mh_run --maintainer-hooks --apply --settings-file "$MP11" >/dev/null 2>&1; rc=$?
expect_eq "P11 an out-of-order current entry: --maintainer-hooks --apply exits 0" "$rc" 0
expect_eq "P11 the maintainer entry is moved last" "$(jq -r '.providerInstances | keys_unsorted | last' "$MP11")" "$MID"
expect_eq "P11 only the key order changed" "$(jq -S -c '.' "$MP11")" "$(jq -S -c '.' "$MP")"
cp "$MP11" "$T/mh-p11.after1"
mh_run --maintainer-hooks --apply --settings-file "$MP11" >/dev/null 2>&1; rc=$?
expect_eq "P11 the next --maintainer-hooks --apply exits 0" "$rc" 0
expect_ok "P11 an already-last entry is a no-op" cmp -s "$MP11" "$T/mh-p11.after1"

MP12="$T/mh-p12.json"
jq -c --arg id "$MID" '.providerInstances |= ({($id): (.[$id] | .config.launchArgs = "--settings /x/stale.json")} + del(.[$id]))' "$MP" > "$MP12"
expect_eq "P12 setup: the stale maintainer entry is first" "$(jq -r '.providerInstances | keys_unsorted | first' "$MP12")" "$MID"
mh_run --maintainer-hooks --only "$MID" --apply --settings-file "$MP12" >/dev/null 2>&1; rc=$?
expect_eq "P12 --only on a stale first-position entry exits 0" "$rc" 0
expect_eq "P12 the maintainer entry is refreshed" "$(launch_args "$MP12" "$MID")" "--settings $MH_SP --mcp-config $MH_MP --strict-mcp-config"
expect_eq "P12 the maintainer entry is moved last" "$(jq -r '.providerInstances | keys_unsorted | last' "$MP12")" "$MID"
expect_eq "P12 no other entry changed" "$(jq -S -c --arg id "$MID" '.providerInstances | del(.[$id])' "$MP12")" "$(jq -S -c --arg id "$MID" '.providerInstances | del(.[$id])' "$MP")"

MP4="$T/mh-p4.json"; printf '{"providerInstances":{}}' > "$MP4"; cp "$MP4" "$T/mh-p4.orig"
nprof() { find "$HOME/.himmel/launch-profiles" -type f 2>/dev/null | wc -l | tr -d ' '; }
nprof4="$(nprof)"
err="$(env -u T3_PI_RESOLVER -u T3_PI_PROFILES -u T3_PI_EMPTY_OK -u T3_PI_CODEX_PROFILES -u HIMMEL_PROFILE_SETTINGS_DIR CLAUDECODE=1 bash "$GEN" --maintainer-hooks --apply --settings-file "$MP4" 2>&1 >/dev/null)"; rc=$?
expect_eq "P4 CLAUDECODE set: --maintainer-hooks refused rc 2" "$rc" 2
expect_ok "P4 the refusal names the Claude session" grep -q 'refused inside a Claude session' <<<"$err"
expect_ok "P4 the settings file is untouched" cmp -s "$MP4" "$T/mh-p4.orig"
expect_eq "P4 no profile files were written" "$(nprof)" "$nprof4"
nbak=0; for f in "$T"/mh-p4.json.bak.*; do [ -e "$f" ] && nbak=$((nbak+1)); done
expect_eq "P4 no backup was written" "$nbak" 0

for shape in "$S0_ENTRY" "$S0_OFF"; do
    MP5="$T/mh-p5.json"
    jq -cn --argjson e "$shape" '{providerInstances:{"claudeAgent_maintainer-hooks":$e,"mine":{"driver":"codex","enabled":true}}}' > "$MP5"
    want="$(entry_of "$MP5")"
    out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$MP5" 2>&1)"; rc=$?
    expect_eq "P5 plain --apply over an existing maintainer entry exits 0" "$rc" 0
    expect_eq "P5 plain --apply leaves the maintainer entry byte-identical ($(jq -r '.enabled' <<<"$shape"))" "$(entry_of "$MP5")" "$want"
    expect_eq "P5 the other profile's instance is still written" "$(jq -r '.providerInstances|has("claudeAgent_alpha")' "$MP5")" true
    expect_fail "P5 the present entry is not reported as missing" grep -qiE 'maintainer.*(missing|not provisioned|did not resolve)' <<<"$out"
    cp "$MP5" "$T/mh-p5.after1"
    env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$MP5" >/dev/null 2>&1; rc=$?
    expect_eq "P5 the second plain --apply exits 0" "$rc" 0
    expect_ok "P5 a second plain --apply is a no-op" cmp -s "$MP5" "$T/mh-p5.after1"
done
MP5="$T/mh-p5-none.json"; printf '{"providerInstances":{}}' > "$MP5"
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$MP5" 2>&1)"
expect_eq "P5 plain --apply with no entry creates none" "$(jq -r --arg id "$MID" '.providerInstances|has($id)' "$MP5")" false
expect_fail "P5 the absent entry is not reported as missing" grep -qiE 'maintainer.*(missing|not provisioned|did not resolve)' <<<"$out"

MP6="$T/mh-p6.json"
jq -cn --argjson e "$S0_ENTRY" '{providerInstances:{"claudeAgent_maintainer-hooks":$e}}' > "$MP6"
set_cfg '{"t3":{"relay_instances":["claudeAgent_maintainer-hooks"]}}'
for variant in plain flag; do
    if [ "$variant" = flag ]; then out="$(mh_run --maintainer-hooks --settings-file "$MP6" 2>&1)"; else out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --settings-file "$MP6" 2>&1)"; fi
    expect_ok "P6 ($variant) the narrow-list block is printed" grep -q '^# add to \.t3\.instance_narrow' <<<"$out"
    expect_eq "P6 ($variant) the narrow-list block never prints a maintainer id" "$(narrow_part "$out" | grep -ci 'maintainer')" 0
done
set_cfg '{}'

MP7="$T/mh-p7.json"
jq -cn --argjson e "$S0_ENTRY" '{providerInstances:{"claudeAgent_maintainer-hooks":$e}}' > "$MP7"
env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --dry-run --settings-file "$MP7" >/dev/null 2>&1; rc=$?
expect_eq "P7 a settings file with the S0 entry: --dry-run exits 0, not 3" "$rc" 0

MP9="$T/mh-p9.json"
jq -cn --argjson e "$S0_OFF" '{providerInstances:{"claudeAgent_maintainer-hooks":$e}}' > "$MP9"
mh_run --maintainer-hooks --apply --settings-file "$MP9" >/dev/null 2>&1; rc=$?
expect_eq "P9 --maintainer-hooks --apply over an enabled:false entry exits 0" "$rc" 0
expect_eq "P9 launchArgs is refreshed" "$(launch_args "$MP9" "$MID")" "--settings $MH_SP --mcp-config $MH_MP --strict-mcp-config"
expect_eq "P9 enabled stays false" "$(jq -c --arg id "$MID" '.providerInstances[$id].enabled' "$MP9")" false

MP10="$T/mh-p10.json"
jq -cn --argjson e "$S0_ENTRY" '{providerInstances:{"claudeAgent_maintainer-hooks":$e,"claudeAgent_zeta":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /z/zeta.json","usageLimits":false}},"mine":{"driver":"codex","enabled":true}}}' > "$MP10"
mh_run --apply --settings-file "$MP10" >/dev/null 2>&1; rc=$?
expect_eq "P10 control: the plain run exits 0" "$rc" 0
expect_eq "P10 control: a plain run keeps the maintainer entry first" "$(jq -r '.providerInstances | keys_unsorted | first' "$MP10")" "$MID"
others() { jq -c --arg id "$MID" '.providerInstances | to_entries | map(select(.key != $id))' "$1"; }
others_before="$(others "$MP10")"
mh_run --maintainer-hooks --apply --settings-file "$MP10" >/dev/null 2>&1; rc=$?
expect_eq "P10 --maintainer-hooks --apply exits 0" "$rc" 0
expect_eq "P10 the maintainer entry is now the last providerInstances key" "$(jq -r '.providerInstances | keys_unsorted | last' "$MP10")" "$MID"
expect_eq "P10 every other entry keeps its order and bytes" "$(others "$MP10")" "$others_before"

RP="$T/mh-relay.json"
jq -cn --argjson e "$S0_ENTRY" '{providerInstances:{"claudeAgent_maintainer-hooks":$e}}' > "$RP"
set_cfg '{"t3":{"relay_instances":["claudeAgent_maintainer-hooks","claudeAgent_MAINTAINER-billed"]}}'
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$RP" 2>&1)"; rc=$?
expect_eq "P1 relay-listed maintainer entry: apply exits 0" "$rc" 0
expect_eq "P1 no relay copy of the maintainer entry" "$(jq -r '.providerInstances | has("claudeAgent_maintainer-hooks_relay")' "$RP")" false
expect_ok "P1 stderr names the denied role" grep -q "skip relay copy of denied role 'claudeAgent_maintainer-hooks'" <<<"$out"
expect_ok "P1 an upper-case maintainer id is denied too" grep -q "skip relay copy of denied role 'claudeAgent_MAINTAINER-billed'" <<<"$out"
expect_eq "P1 the entry is unchanged" "$(entry_of "$RP")" "$S0_ENTRY"
RP2="$T/mh-relay2.json"
jq -cn '{providerInstances:{"claudeAgent_renamed":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/h/maintainer-hooks.json --mcp-config /x/m/maintainer-hooks.mcp.json --strict-mcp-config"}},"claudeAgent_billed":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /y/h/maintainer-billed.json"}},"claudeAgent_plain":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/h/worker-impl.json"}}}}' > "$RP2"
set_cfg '{"t3":{"relay_instances":["claudeAgent_renamed","claudeAgent_billed","claudeAgent_plain"]}}'
out="$(env PI_STUB=2 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$RP2" 2>&1)"; rc=$?
expect_eq "P2 renamed maintainer-file instances: apply exits 0" "$rc" 0
expect_eq "P2 no relay copy of an instance on maintainer-hooks.json" "$(jq -r '.providerInstances | has("claudeAgent_renamed_relay")' "$RP2")" false
expect_eq "P2 no relay copy of an instance on maintainer-billed.json" "$(jq -r '.providerInstances | has("claudeAgent_billed_relay")' "$RP2")" false
expect_ok "P2 stderr names the renamed instance" grep -q "skip relay copy of denied role 'claudeAgent_renamed'" <<<"$out"
expect_eq "P2 control: a worker-impl.json instance still gets its copy" "$(jq -r '.providerInstances | has("claudeAgent_plain_relay")' "$RP2")" true
set_cfg '{}'

U="$T/userargs.json"
printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--model my-own"}}}}' > "$U"
out="$(env T3_PI_PROFILES="user" bash "$RGEN" --apply --settings-file "$U" 2>&1)"; rc=$?
expect_eq "user launchArgs on the default instance: rc 0" "$rc" 0
expect_eq "user launchArgs on the default instance are kept" "$(launch_args "$U" claudeAgent)" "--model my-own"
expect_ok "user launchArgs on the default instance: warns naming claudeAgent" grep -q 'claudeAgent.*own launchArgs' <<<"$out"

U2="$T/userargs2.json"
printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /stable/h1/alpha.json"}}}}' > "$U2"
env PI_STUB=1 T3_PI_PROFILES="alpha" bash "$GEN" --apply --settings-file "$U2" >/dev/null 2>&1
expect_eq "default instance naming a profile's --settings is kept" "$(launch_args "$U2" claudeAgent)" "--settings /stable/h1/alpha.json"
expect_eq "that profile still gets its own instance" "$(launch_args "$U2" claudeAgent_alpha)" "--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"

U4="$T/userargs4.json"
printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /custom/artifact-deny.json"}}}}' > "$U4"
env T3_PI_PROFILES="user" bash "$RGEN" --apply --settings-file "$U4" >/dev/null 2>&1
expect_eq "a user's own artifact-deny.json outside the generator's hash dir is kept" "$(launch_args "$U4" claudeAgent)" "--settings /custom/artifact-deny.json"

U3="$T/userargs3.json"
printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /old/0123456789ab/artifact-deny.json"}}}}' > "$U3"
env T3_PI_PROFILES="user" bash "$RGEN" --apply --settings-file "$U3" >/dev/null 2>&1
expect_eq "launchArgs the script wrote earlier are refreshed" "$(artifact_of "$(settings_of "$U3" claudeAgent)")" 0

cat > "$T/agy-stub.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --list) [ -n "${STUB_LIST_RC:-}" ] && exit "$STUB_LIST_RC"; echo "${STUB_PROFILE:-design}"; exit 0 ;;
  --purposes) [ -n "${ASTUB_PURPOSES_RC:-}" ] && exit "$ASTUB_PURPOSES_RC"; e='{}'; printf '%s\n' "${ASTUB_PURPOSES:-$e}"; exit 0 ;;
  --check)
    printf '%s' "${T3CODE_HOME-unset}" > "${STUB_HOME_FILE:?}"
    printf 'ran\n' >> "${STUB_HOME_FILE}.runs"
    if [ -n "${STUB_ERR:-}" ]; then echo "$STUB_ERR" >&2; fi
    if [ "${STUB_OUT+set}" = set ]; then printf '%s' "$STUB_OUT"; [ -z "$STUB_OUT" ] || echo
    elif [ "${STUB_RC:-0}" = 0 ]; then echo "OK antigravity_$3"
    else echo "NOT OK antigravity_$3; home missing"; fi
    exit "${STUB_RC:-0}" ;;
esac
exit 2
STUB
REAL_AGY="$T/agy-real.sh"
cp "$REPO/scripts/t3/antigravity-profiles.sh" "$REAL_AGY"
mkdir -p "$T/t3/userdata" "$T/other" "$T/nobin"
for tool in bash env jq node cksum sha256sum shasum cut date diff cmp mkdir cp mv rm cat tr dirname basename mktemp sed grep; do
    tp="$(command -v "$tool" 2>/dev/null)" && [ -x "$tp" ] && ln -sf "$tp" "$T/nobin/$tool"
done
cp "$T/agy-stub.sh" "$REPO/scripts/t3/antigravity-profiles.sh"
export STUB_HOME_FILE="$T/stub.home"
export T3CODE_HOME="$T/other"
AS="$T/t3/userdata/settings.json"
EMPTY_PI='{"providerInstances":{}}'
fresh_as() { printf '%s' "${1:-$EMPTY_PI}" > "$AS"; rm -f "$T/stub.home" "$T/stub.home.runs"; }
agy_run() { env T3_PI_PROFILES=alpha PI_STUB=2 "$@" bash "$GEN" --apply --settings-file "$AS" 2>&1; }

fresh_as
out="$(agy_run STUB_RC=0)"; rc=$?
expect_eq "R1 an ok home is registered: rc 0" "$rc" 0
expect_eq "R1 antigravity_design is an antigravity driver instance" "$(jq -c '.providerInstances.antigravity_design' "$AS")" '{"driver":"antigravity","displayName":"Antigravity (design)","enabled":true,"environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"1"},{"name":"HIMMEL_REPO","value":"'"$(cd "$(dirname "$GEN")/../.." && pwd -P)"'"},{"name":"TMPDIR","value":"'"$TD"'/session.t3-antigravity_design"}]}'
expect_eq "R1 the check ran under the settings file's T3 home, not the ambient one" "$(cat "$T/stub.home" 2>/dev/null)" "$T/t3"
expect_eq "R1 the Claude entries are still written" "$(jq -r '.providerInstances|has("claudeAgent_alpha")' "$AS")" true

fresh_as
out="$(agy_run STUB_RC=1 PATH="$T/nobin")"; rc=$?
expect_eq "R2 a home not ready: rc 0" "$rc" 0
expect_eq "R2 a home not ready: no antigravity_design key" "$(jq -r '.providerInstances|has("antigravity_design")' "$AS")" false
expect_ok "R2 no agy and no providers dir: the neutral line" grep -q 'antigravity_design: not provisioned' <<<"$out"
expect_fail "R2 no agy and no providers dir: no run --apply advice" grep -q 'run: bash scripts/t3/antigravity-profiles.sh --apply' <<<"$out"
mkdir -p "$T/t3/userdata/providers/antigravity"
fresh_as
out="$(agy_run STUB_RC=1 PATH="$T/nobin")"
expect_ok "R2 providers dir present: skipped, home not ready, with the --apply command" grep -q 'antigravity_design skipped, home not ready (run: bash scripts/t3/antigravity-profiles.sh --apply --profile design)' <<<"$out"
rmdir "$T/t3/userdata/providers/antigravity" "$T/t3/userdata/providers"

for want in 2 3; do
    fresh_as '{"providerInstances":{"mine":{"driver":"codex","enabled":true}}}'; cp "$AS" "$T/as.orig"
    out="$(agy_run STUB_RC=$want STUB_ERR=stub-says-no)"; rc=$?
    expect_eq "R2b/c the check exits $want: rc 2" "$rc" 2
    expect_ok "R2b/c the check exits $want: settings byte-identical" cmp -s "$AS" "$T/as.orig"
    expect_ok "R2b/c the check exits $want: its stderr is shown" grep -q stub-says-no <<<"$out"
done

fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_LIST_RC=1 >/dev/null; rc=$?
expect_eq "R2d --list exits 1: rc 2" "$rc" 2
expect_ok "R2d --list exits 1: settings byte-identical" cmp -s "$AS" "$T/as.orig"
fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_RC=5 >/dev/null; rc=$?
expect_eq "R2e the check exits 5: rc 2" "$rc" 2
expect_ok "R2e the check exits 5: settings byte-identical" cmp -s "$AS" "$T/as.orig"
fresh_as; cp "$AS" "$T/as.orig"
mv "$REPO/scripts/t3/antigravity-profiles.sh" "$T/agy-aside.sh"
agy_run >/dev/null; rc=$?
mv "$T/agy-aside.sh" "$REPO/scripts/t3/antigravity-profiles.sh"
expect_eq "R2e a missing check script: rc 2" "$rc" 2
expect_ok "R2e a missing check script: settings byte-identical" cmp -s "$AS" "$T/as.orig"
fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_RC=1 STUB_OUT= >/dev/null; rc=$?
expect_eq "R2e rc 1 with no NOT OK line: rc 2" "$rc" 2
expect_ok "R2e rc 1 with no NOT OK line: settings byte-identical" cmp -s "$AS" "$T/as.orig"
expect_eq "R2e the stub printed nothing on stdout" "$(env STUB_RC=1 STUB_OUT= STUB_HOME_FILE="$T/x.home" bash "$T/agy-stub.sh" --check 2>/dev/null)" ""
fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_RC=0 STUB_OUT="OK antigravity_other" >/dev/null; rc=$?
expect_eq "F27 an OK line naming another id: rc 2" "$rc" 2
expect_ok "F27 an OK line naming another id: settings byte-identical" cmp -s "$AS" "$T/as.orig"

AG='{"providerInstances":{"antigravity":{"driver":"antigravity","displayName":"Antigravity","enabled":false,"config":{"x":1}},"antigravity_design":{"driver":"antigravity","displayName":"mine","enabled":false,"config":{"y":2}}}}'
for want in 0 1; do
    fresh_as "$AG"; jq -S '.providerInstances | {antigravity, antigravity_design} | with_entries(.value |= del(.environment))' "$AS" > "$T/ag.before"
    out="$(agy_run STUB_RC=$want)"
    jq -S '.providerInstances | {antigravity, antigravity_design} | with_entries(.value |= del(.environment))' "$AS" > "$T/ag.after"
    expect_ok "R3 existing antigravity entries byte-identical (check rc $want)" cmp -s "$T/ag.before" "$T/ag.after"
done
expect_ok "R3 an existing entry on a not-ready home: the stale line" grep -q 'antigravity_design: home is stale, run --apply' <<<"$out"

set_cfg '{"t3":{"relay_instances":["antigravity_design"]}}'
fresh_as
out="$(agy_run STUB_RC=0)"
expect_eq "R6 no relay copy of antigravity_design" "$(jq -r '.providerInstances|has("antigravity_design_relay")' "$AS")" false
expect_eq "R6 the instance itself is still registered" "$(jq -r '.providerInstances|has("antigravity_design")' "$AS")" true
expect_ok "R6 a warning names the skipped relay id" grep -q "skip relay copy of 'antigravity_design'" <<<"$out"
fresh_as
out="$(env T3_PI_PROFILES=alpha PI_STUB=2 STUB_RC=1 bash "$GEN" --apply --settings-file "$AS" 2>&1)"
expect_eq "R6 a not-ready profile: no relay copy either" "$(jq -r '.providerInstances|has("antigravity_design_relay")' "$AS")" false
set_cfg '{}'

fresh_as
SOUT="$T/loose-settings.json"; printf '{"providerInstances":{}}' > "$SOUT"
out="$(env T3_PI_PROFILES=alpha PI_STUB=2 STUB_RC=0 bash "$GEN" --apply --settings-file "$SOUT" 2>&1)"; rc=$?
expect_eq "R7 a settings file outside userdata/: rc 0" "$rc" 0
expect_eq "R7 no Antigravity key" "$(jq -r '.providerInstances|has("antigravity_design")' "$SOUT")" false
expect_eq "R7 the stub check never ran" "$(test -e "$T/stub.home.runs" && echo yes || echo no)" no
expect_eq "R7 the Claude entries are written as before" "$(jq -r '.providerInstances|has("claudeAgent_alpha")' "$SOUT")" true
expect_ok "R7 a warning says why" grep -q 'no Antigravity instance is added or checked' <<<"$out"
fresh_as
out="$( cd "$T/t3" && env T3_PI_PROFILES=alpha PI_STUB=2 STUB_RC=0 bash "$GEN" --apply --settings-file userdata/settings.json 2>&1)"; rc=$?
expect_eq "R7 a relative path gives the same result as the absolute one: rc" "$rc" 0
expect_eq "R7 a relative path: the key is present" "$(jq -r '.providerInstances|has("antigravity_design")' "$AS")" true
expect_eq "R7 a relative path: the check ran under the same T3 home" "$(cat "$T/stub.home")" "$T/t3"
mkdir -p "$T/rootless"; printf '{"providerInstances":{}}' > "$T/rootless/settings.json"
out="$(cd "$T/rootless" && env T3_PI_PROFILES=alpha PI_STUB=2 STUB_RC=0 bash "$GEN" --apply --settings-file settings.json 2>&1)"
expect_eq "R7 a relative path with no userdata/ parent: no Antigravity key" "$(jq -r '.providerInstances|has("antigravity_design")' "$T/rootless/settings.json")" false

set_cfg '{"t3":{"relay_instances":["antigravity_design"]}}'
printf '{"providerInstances":{"antigravity_design":{"driver":"antigravity","enabled":true}}}' > "$SOUT"
out="$(env T3_PI_PROFILES=alpha PI_STUB=2 STUB_RC=0 bash "$GEN" --apply --settings-file "$SOUT" 2>&1)"
expect_eq "R6 a settings file outside userdata/: no relay copy" "$(jq -r '.providerInstances|has("antigravity_design_relay")' "$SOUT")" false
set_cfg '{}'

fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_RC=1 STUB_OUT="NOT OK antigravity_design2; home missing" >/dev/null; rc=$?
expect_eq "a NOT OK line naming another id that starts with the expected one: rc 2" "$rc" 2
expect_ok "a NOT OK line naming another id: settings byte-identical" cmp -s "$AS" "$T/as.orig"
fresh_as; cp "$AS" "$T/as.orig"
agy_run STUB_RC=1 STUB_OUT="NOT OK antigravity_design" >/dev/null; rc=$?
expect_eq "a bare NOT OK line for the expected id: rc 0" "$rc" 0

set_cfg '{"t3":{"relay_instances":["antigravity_gone"]}}'
fresh_as '{"providerInstances":{"antigravity_gone":{"driver":"antigravity","enabled":true}}}'
out="$(agy_run STUB_RC=0)"
expect_eq "no relay copy of an antigravity_ id whose profile left the registry" "$(jq -r '.providerInstances|has("antigravity_gone_relay")' "$AS")" false
set_cfg '{}'

mkdir -p "$T/agyhome"
REAL_AP="$AGYREPO/scripts/t3/antigravity-profiles.sh"
real_env() { env HOME="$T/agyhome" "$@"; }
fresh_as
real_env env T3_PI_PROFILES=alpha bash "$AGYREPO/scripts/t3/provider-instances.sh" --apply --settings-file "$AS" >/dev/null 2>&1; rc=$?
expect_eq "R8 before the home is applied: rc 0" "$rc" 0
expect_eq "R8 before the home is applied: no antigravity_design key" "$(jq -r '.providerInstances|has("antigravity_design")' "$AS")" false
real_env env T3CODE_HOME="$T/t3" bash "$REAL_AP" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "R8 the real --apply on the settings file's home: rc 0" "$rc" 0
real_env env T3_PI_PROFILES=alpha bash "$AGYREPO/scripts/t3/provider-instances.sh" --apply --settings-file "$AS" >/dev/null 2>&1; rc=$?
expect_eq "R8 after the home is applied: rc 0" "$rc" 0
expect_eq "R8 after the home is applied: the key is present" "$(jq -r '.providerInstances|has("antigravity_design")' "$AS")" true

for role in signer maintainer-hooks maintainer-billed chief-relay t3-relay release-manager operator user console-judge; do
    for driver in codex antigravity; do
        id="${driver}_$role"
        jq -n --arg id "$id" --arg d "$driver" '{providerInstances:{($id):{driver:$d,enabled:true}}}' > "$AS"
        original="$(jq -c --arg id "$id" '.providerInstances[$id]' "$AS")"
        set_cfg "$(jq -cn --arg id "$id" '{t3:{relay_instances:[$id]}}')"
        out="$(agy_run)"; rc=$?
        expect_eq "existing denied $id is not modified or advertised as a relay: rc" "$rc" 0
        expect_fail "denied $id is not suggested" grep -qx "$id" <<<"$out"
        expect_eq "denied $id gets no relay copy" "$(jq -r --arg id "${id}_relay" '.providerInstances | has($id)' "$AS")" false
        expect_eq "denied $id original row is retained" "$(jq -c --arg id "$id" '.providerInstances[$id] | del(.environment)' "$AS")" "$original"
    done
    fresh_as
    agy_run STUB_PROFILE="$role" >/dev/null; rc=$?
    expect_eq "denied Antigravity profile $role does not abort generation" "$rc" 0
    expect_eq "denied Antigravity profile $role is not emitted" "$(jq -r --arg id "antigravity_$role" '.providerInstances | has($id)' "$AS")" false
done
set_cfg '{}'
for alias in agy_worker custom-agy; do
    fresh_as "$(jq -cn --arg id "$alias" '{providerInstances:{($id):{driver:"antigravity",enabled:true}}}')"
    set_cfg "$(jq -cn --arg id "$alias" '{t3:{relay_instances:[$id]}}')"
    agy_run >/dev/null; rc=$?
    expect_eq "Antigravity alias $alias generator succeeds" "$rc" 0
    expect_eq "Antigravity alias $alias gets no relay copy" "$(jq -r --arg id "${alias}_relay" '.providerInstances | has($id)' "$AS")" false
done
set_cfg '{}'
for want in 0 1; do
    fresh_as
    agy_run STUB_PROFILE=worker STUB_RC="$want" >/dev/null; rc=$?
    expect_eq "worker check rc $want: generator succeeds" "$rc" 0
    present=false; if [ "$want" = 0 ]; then present=true; fi
    expect_eq "worker check rc $want: emitted only when ready" "$(jq -r '.providerInstances | has("antigravity_worker")' "$AS")" "$present"
done
fresh_as '{"providerInstances":{"antigravity_worker":{"driver":"antigravity","enabled":true}}}'
out="$(agy_run STUB_PROFILE=worker STUB_RC=0)"
expect_ok "ready existing worker is suggested for narrowing" grep -qx antigravity_worker <<<"$out"
out="$(agy_run STUB_PROFILE=worker STUB_RC=1)"
expect_fail "stale worker is not suggested for narrowing" grep -qx antigravity_worker <<<"$out"
expect_eq "stale worker settings are retained for operator repair" "$(jq -r '.providerInstances | has("antigravity_worker")' "$AS")" true
for args in '--dangerously-bypass-approvals-and-sandbox' '--dangerously-bypass-hook-trust' '--yolo' '-c sandbox_mode=danger-full-access' '--config approval_policy=never'; do
    jq -n --arg a "$args" '{providerInstances:{codex_worker:{driver:"codex",config:{launchArgs:$a}}}}' > "$AS"
    cp "$AS" "$T/as.orig"
    agy_run >/dev/null; rc=$?
    expect_eq "unsafe Codex launch args are refused ($args)" "$rc" 3
    expect_ok "unsafe Codex settings unchanged" cmp -s "$AS" "$T/as.orig"
done
for shape in '{"launchArgs":[]}' '{"config":{"launchArgs":{}}}'; do
    jq -n --argjson c "$shape" '{providerInstances:{codex_worker:({driver:"codex"} + $c)}}' > "$AS"
    cp "$AS" "$T/as.orig"
    agy_run >/dev/null; rc=$?
    expect_eq "malformed launchArgs refused ($shape)" "$rc" 3
    expect_ok "malformed launchArgs settings unchanged" cmp -s "$AS" "$T/as.orig"
done
for shape in '{"launchArgs":""}' '{"env":{}}' '{"environment":[]}'; do
    jq -n --argjson c "$shape" '{providerInstances:{antigravity_worker:{driver:"antigravity",config:$c}}}' > "$AS"
    cp "$AS" "$T/as.orig"
    agy_run >/dev/null; rc=$?
    expect_eq "Antigravity override refused ($shape)" "$rc" 3
    expect_ok "Antigravity override settings unchanged" cmp -s "$AS" "$T/as.orig"
    jq -n --argjson c "$shape" '{providerInstances:{alias:({driver:"antigravity"} + $c)}}' > "$AS"
    cp "$AS" "$T/as.orig"
    agy_run >/dev/null; rc=$?
    expect_eq "top-level Antigravity override refused on alias ($shape)" "$rc" 3
    expect_ok "top-level override settings unchanged" cmp -s "$AS" "$T/as.orig"
done
printf '%s' '{"providerInstances":{"codex_worker":{"driver":"codex","environment":[{"name":"ARMAUTOMERGE","value":"1"}]}}}' > "$AS"
cp "$AS" "$T/as.orig"
agy_run >/dev/null; rc=$?
expect_eq "worker merge authority refused" "$rc" 3
expect_ok "worker merge authority settings unchanged" cmp -s "$AS" "$T/as.orig"
printf '%s' '{"providerInstances":{"claudeAgent_chief":{"driver":"claudeAgent","environment":[{"name":"ARMAUTOMERGE","value":"1"}]}}}' > "$AS"
agy_run >/dev/null; rc=$?
expect_eq "Claude chief merge authority remains valid" "$rc" 0
printf '%s' '{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","config":{"launchArgs":"--dangerously-skip-permissions"}}}}' > "$AS"
cp "$AS" "$T/as.orig"
agy_run >/dev/null; rc=$?
expect_eq "unsafe input is not silently overwritten by a generated instance" "$rc" 3
expect_ok "unsafe input file is byte-identical" cmp -s "$AS" "$T/as.orig"

CHIEF_ENV_SET="ARMAUTOMERGE=1,HIMMEL_CONSOLE=1"
LEG_ENV_SET="HIMMEL_CONSOLE_LEG=1"
T3_MARK="HIMMEL_CONSOLE_LEG=t3"
marks_of() { jq -r --arg id "$2" '[.providerInstances[$id].environment // [] | .[] | select(.name == "HIMMEL_CONSOLE_LEG" or .name == "HIMMEL_WORKER") | "\(.name)=\(.value)"] | sort | join(",")' "$1"; }
env_set() { jq -r --arg id "$2" '[.providerInstances[$id].environment // [] | .[] | select(.name != "TMPDIR" and .name != "HIMMEL_REPO") | "\(.name)=\(.value)"] | sort | join(",")' "$1"; }
no_tmp() { jq -S -c --arg id "$2" '.providerInstances[$id] | if has("environment") then .environment |= map(select(.name != "TMPDIR" and .name != "HIMMEL_REPO")) | if .environment == [] then del(.environment) else . end else . end' "$1"; }
# shellcheck disable=SC2086  # the word split is the point
agy_run_with() { local extra="$1"; shift; env T3_PI_PROFILES=alpha PI_STUB=2 "$@" bash "$GEN" --apply $extra --settings-file "$AS" 2>&1; }
ALL_AGY='{"providerInstances":{"antigravity":{"driver":"antigravity","displayName":"Antigravity","enabled":true},"antigravity_design":{"driver":"antigravity","displayName":"Antigravity (design)","enabled":true},"antigravity_worker":{"driver":"antigravity","displayName":"Antigravity (worker)","enabled":true},"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true},"mine":{"driver":"codex","enabled":true}}}'

fresh_as
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "agy-chief-env-written: rc 0" "$rc" 0
expect_eq "agy-chief-env-written: antigravity_chief is an antigravity driver instance" "$(jq -r '.providerInstances.antigravity_chief.driver' "$AS")" antigravity
expect_eq "agy-chief-env-written: it carries exactly the chief pair" "$(env_set "$AS" antigravity_chief)" "$CHIEF_ENV_SET"
expect_eq "agy-chief-env-written: HIMMEL_CONSOLE_LEG is not on it" "$(jq -r '[.providerInstances.antigravity_chief.environment[]? | select(.name == "HIMMEL_CONSOLE_LEG")] | length' "$AS")" 0

fresh_as "$ALL_AGY"
jq -S '.providerInstances | with_entries(.value |= del(.environment))' "$AS" > "$T/leg.before"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "agy-leg-written: rc 0" "$rc" 0
for id in antigravity antigravity_design antigravity_worker; do
    expect_eq "agy-leg-written: $id ends with exactly the LEG pair" "$(env_set "$AS" "$id")" "$LEG_ENV_SET"
done
expect_eq "agy-leg-written: a Claude worker instance gets the T3 mark" "$(marks_of "$AS" claudeAgent_worker-impl)" "$T3_MARK"
expect_eq "agy-leg-written: a codex instance that is no himmel profile gets none" "$(marks_of "$AS" mine)" ""
jq -S '.providerInstances | del(.antigravity_chief, .claudeAgent_alpha, .claudeAgent) | with_entries(.value |= del(.environment))' "$AS" > "$T/leg.after"
jq -S 'del(.antigravity_chief, .claudeAgent_alpha, .claudeAgent)' "$T/leg.before" > "$T/leg.before2"
expect_ok "agy-leg-written: nothing else of those entries changed" cmp -s "$T/leg.before2" "$T/leg.after"

fresh_as "$ALL_AGY"
cp "$AS" "$T/only.before"
out="$(agy_run_with "--only antigravity_chief" STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "only-scope: rc 0" "$rc" 0
expect_eq "only-scope: antigravity_chief carries the chief pair" "$(env_set "$AS" antigravity_chief)" "$CHIEF_ENV_SET"
jq -S 'del(.providerInstances.antigravity_chief)' "$AS" > "$T/only.after"
jq -S '.' "$T/only.before" > "$T/only.before.s"
expect_ok "only-scope: every other entry and key is byte-identical, the bare antigravity included" cmp -s "$T/only.before.s" "$T/only.after"
fresh_as "$ALL_AGY"
out="$(agy_run_with "--only antigravity_chief --only antigravity_design" STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "only-scope: two --only ids: rc 0" "$rc" 0
expect_eq "only-scope: the second named id gets the LEG pair" "$(env_set "$AS" antigravity_design)" "$LEG_ENV_SET"
expect_eq "only-scope: an unnamed entry is untouched" "$(env_set "$AS" antigravity_worker)" ""

NORM='{"providerInstances":{"antigravity_chief":{"driver":"antigravity","enabled":true,"environment":[{"name":"ARMAUTOMERGE","sensitive":false,"value":"1"},{"name":"HIMMEL_CONSOLE","sensitive":false,"value":"1"}]},"antigravity_design":{"driver":"antigravity","enabled":true,"environment":[{"name":"HIMMEL_CONSOLE_LEG","sensitive":true,"value":"1"}]}}}'
fresh_as "$NORM"
cp "$AS" "$T/norm.before"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "normalised-accepted: T3's shape and order pass, rc 0" "$rc" 0
expect_eq "normalised-accepted: the chief entry is not edited" "$(no_tmp "$AS" antigravity_chief)" "$(no_tmp "$T/norm.before" antigravity_chief)"
expect_eq "normalised-accepted: the LEG entry with sensitive true is not edited" "$(no_tmp "$AS" antigravity_design)" "$(no_tmp "$T/norm.before" antigravity_design)"
cp "$AS" "$T/norm.after1"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "normalised-accepted: a later run exits 0" "$rc" 0
expect_ok "normalised-accepted: a later run leaves the file byte-identical" cmp -s "$AS" "$T/norm.after1"

agy_refused() {
    local name="$1" json="$2"
    printf '%s' "$json" > "$AS"
    cp "$AS" "$T/refused.orig"
    agy_run STUB_PROFILE=chief STUB_RC=0 >/dev/null; local rc=$?
    expect_eq "agy-env-refused: $name: rc 3" "$rc" 3
    expect_ok "agy-env-refused: $name: file byte-identical" cmp -s "$AS" "$T/refused.orig"
}
repo_of() { jq -c --arg id "$2" '[.providerInstances[$id].environment // [] | .[] | select(.name == "HIMMEL_REPO") | .value]' "$1"; }
MAIN_FOLDER="[\"$(cd "$(dirname "$GEN")/../.." && pwd -P)\"]"
fresh_as '{"providerInstances":{"antigravity":{"driver":"antigravity","enabled":true},"antigravity_design":{"driver":"antigravity","enabled":true},"antigravity_worker":{"driver":"antigravity","enabled":true,"environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"1"},{"name":"HIMMEL_REPO","value":"/old/place"}]}}}'
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "main folder: rc 0" "$rc" 0
expect_eq "main folder: a new entry gets it" "$(repo_of "$AS" antigravity_chief)" "$MAIN_FOLDER"
expect_eq "main folder: an entry without it gets it" "$(repo_of "$AS" antigravity_design)" "$MAIN_FOLDER"
expect_eq "main folder: another path is replaced" "$(repo_of "$AS" antigravity_worker)" "$MAIN_FOLDER"
expect_eq "main folder: an entry that is not Himmel's gets none" "$(repo_of "$AS" antigravity)" "[]"
cp "$AS" "$T/folder.after1"
agy_run STUB_PROFILE=chief STUB_RC=0 >/dev/null
expect_ok "main folder: a second run changes nothing" cmp -s "$AS" "$T/folder.after1"
CHIEF_PAIR='{"name":"HIMMEL_CONSOLE","value":"1"},{"name":"ARMAUTOMERGE","value":"1"}'
LEG_PAIR='{"name":"HIMMEL_CONSOLE_LEG","value":"1"}'
agy_refused "another environment on antigravity_worker" '{"providerInstances":{"antigravity_worker":{"driver":"antigravity","environment":[{"name":"FOO","value":"1"}]}}}'
agy_refused "a third entry on antigravity_chief" '{"providerInstances":{"antigravity_chief":{"driver":"antigravity","environment":['"$CHIEF_PAIR"',{"name":"FOO","value":"1"}]}}}'
agy_refused "HIMMEL_CONSOLE=0 on antigravity_chief" '{"providerInstances":{"antigravity_chief":{"driver":"antigravity","environment":[{"name":"HIMMEL_CONSOLE","value":"0"},{"name":"ARMAUTOMERGE","value":"1"}]}}}'
agy_refused "the LEG pair replacing the chief pair on antigravity_chief" '{"providerInstances":{"antigravity_chief":{"driver":"antigravity","environment":['"$LEG_PAIR"']}}}'
agy_refused "HIMMEL_CONSOLE_LEG=0 on antigravity_design" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"0"}]}}}'
agy_refused "HIMMEL_CONSOLE_LEG=1 on claudeAgent_worker-impl" '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","environment":['"$LEG_PAIR"']}}}'
agy_refused "HIMMEL_CONSOLE_LEG=1 on a codex instance" '{"providerInstances":{"codex_worker":{"driver":"codex","environment":['"$LEG_PAIR"']}}}'
agy_refused "an extra key other than sensitive" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"1","extra":true}]}}}'
agy_refused "a duplicate name" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","environment":['"$LEG_PAIR"','"$LEG_PAIR"']}}}'
agy_refused "config.environment on an Antigravity id" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","config":{"environment":['"$LEG_PAIR"']}}}}'
agy_refused "a TMPDIR off the instance's own dir" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","environment":['"$LEG_PAIR"',{"name":"TMPDIR","value":"/tmp"}]}}}'
agy_refused "a TMPDIR off the temp root with the right suffix" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","environment":['"$LEG_PAIR"',{"name":"TMPDIR","value":"/tmp/session.t3-antigravity_design"}]}}}'
for bad in 'claudeAgent_worker-impl|claudeAgent|0' 'claudeAgent_chief|claudeAgent|t3' 'claudeAgent_auditor|claudeAgent|t3' 'claudeAgent|claudeAgent|t3' 'codex|codex|t3' 'codex_auditor|codex|t3' 'antigravity_worker|antigravity|t3'; do
    IFS='|' read -r b_id b_drv b_val <<<"$bad"
    agy_refused "HIMMEL_CONSOLE_LEG=$b_val on $b_id" "$(jq -n -c --arg i "$b_id" --arg d "$b_drv" --arg v "$b_val" '{providerInstances: {($i): {driver: $d, environment: [{name: "HIMMEL_CONSOLE_LEG", value: $v}]}}}')"
done
for bad in '["HIMMEL_CONSOLE_LEG=0"]' '["HIMMEL_CONSOLE_LEG=t3"]' '[{"key":"HIMMEL_CONSOLE_LEG","value":"0"}]' '[{"name":"HIMMEL_CONSOLE_LEG","value":"t3"},{"name":"HIMMEL_CONSOLE_LEG","value":"t3"}]' '[{"name":"HIMMEL_CONSOLE_LEG","value":"t3","extra":true}]' '[{"name":"HIMMEL_CONSOLE_LEG","value":"t3","sensitive":"no"}]' '[{"name":"HIMMEL_CONSOLE_LEG","value":"t3"},"HIMMEL_CONSOLE_LEG=0"]'; do
    agy_refused "a worker whose environment is $bad" '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","environment":'"$bad"'}}}'
done
for bad in '"env":{"HIMMEL_CONSOLE_LEG":"t3"}' '"config":{"env":{"HIMMEL_CONSOLE_LEG":"0"}}' '"config":{"environment":["HIMMEL_CONSOLE_LEG=t3"]}'; do
    agy_refused "a marked worker that names the variable a second time in $bad" '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"t3"}],'"$bad"'}}}'
done
agy_refused "the T3 mark in config.environment of a worker" '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","config":{"environment":[{"name":"HIMMEL_CONSOLE_LEG","value":"t3"}]}}}}'

EXEMPT="auditor chief chief-relay console-judge operator readiness release-manager signer t3-relay telegram user maintainer-hooks maintainer-billed"
expect_eq "marks: the exempt profiles are exactly these thirteen" "$(sed -n "s/^MARK_EXEMPT='\(.*\)'$/\1/p" "$GEN" | jq -r 'join(" ")')" "$EXEMPT"
fresh_as "$(jq -n -c --arg ex "$EXEMPT" '
  def inst($d; $a): {driver: $d, enabled: true} + (if $a == "" then {} else {config: {launchArgs: "--settings /stable/h1/\($a).json"}} end);
  {providerInstances: (([$ex | split(" ")[] | {key: "claudeAgent_\(.)", value: inst("claudeAgent"; .)}] | from_entries) + {
    claudeAgent: inst("claudeAgent"; ""), codex: inst("codex"; ""), codex_auditor: inst("codex"; ""), mine: inst("claudeAgent"; ""), other: inst("cursor"; ""),
    claudeAgent_claude_chief: inst("claudeAgent"; "chief"), codex_Auditor: inst("codex"; ""), "claudeAgent_": inst("claudeAgent"; ""),
    chief_top: (inst("claudeAgent"; "") + {launchArgs: "--settings /stable/h1/chief.json"}), chief_eq: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings=/stable/h1/chief.json"}},
    chief_quoted: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings  \"/stable/h1/chief.json\""}},
    chief_space: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \"/h/Team Ops/chief.json\" --verbose"}},
    chief_space_eq: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings=\u0027/h/Team Ops/chief.json\u0027"}},
    chief_tab: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \"/h/chief.json\"\t--verbose"}},
    chief_escaped: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings /h/Team\\ Ops/chief.json"}},
    chief_last: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings /h/worker-impl.json --settings /h/chief.json"}},
    worker_quote_in_name: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \u0027/h/chi\"ef.json\u0027"}},
    worker_last: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings /h/chief.json --settings /h/worker-impl.json"}},
    worker_prompt: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--append-system-prompt \"--settings /h/chief.json\" --settings /h/worker-impl.json"}},
    worker_space: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \"/h/chief Ops/worker-impl.json\""}},
    worker_mixed: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \"/h/chief\"/worker-impl.json"}},
    worker_open: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings \"/h/worker-impl.json"}},
    codex_my_auditor: {driver: "codex", enabled: true, config: {homePath: "/h/.himmel/codex-profiles/auditor"}},
    worker_eq: {driver: "claudeAgent", enabled: true, config: {launchArgs: "--settings=/stable/h1/worker-impl.json"}},
    worker_top: (inst("claudeAgent"; "") + {launchArgs: "--settings /stable/h1/worker-impl.json"}),
    my_codex: {driver: "codex", enabled: true, config: {homePath: "/h/.himmel/codex-profiles/worker-impl"}},
    "claudeAgent_worker-research": {enabled: true}, "codex_maintainer-other": inst("codex"; ""),
    "claudeAgent_worker-docs": inst("claudeAgent"; "worker-docs"), "claudeAgent_brand-new": inst("claudeAgent"; ""), my_builder: inst("claudeAgent"; "worker-impl"),
    codex_design: inst("codex"; ""), "codex_worker-impl": inst("codex"; ""), "claudeAgent_worker-docs_relay": inst("claudeAgent"; "worker-docs"),
    "claudeAgent_worker-eval": (inst("claudeAgent"; "worker-eval") + {environment: [{name: "KEEP", value: "1"}]}),
    antigravity_worker: (inst("antigravity"; "") + {environment: [{name: "HIMMEL_CONSOLE_LEG", value: "1"}]})})}')"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "marks: rc 0" "$rc" 0
unmarked=""
for id in claudeAgent_${EXEMPT// / claudeAgent_} claudeAgent codex codex_auditor mine other claudeAgent_claude_chief antigravity_chief codex_Auditor claudeAgent_ chief_top chief_eq chief_quoted chief_space chief_space_eq chief_tab chief_escaped chief_last codex_my_auditor; do
    [ -z "$(marks_of "$AS" "$id")" ] || unmarked="$unmarked $id"
done
expect_eq "marks: no exempt, built-in, foreign or chief instance carries one" "$unmarked" ""
expect_eq "marks: the hand-made chief instances are still there" "$(jq -r '[.providerInstances | (.chief_top, .chief_eq, .chief_quoted, .chief_space, .chief_space_eq, .chief_tab, .chief_escaped, .chief_last) | objects] | length' "$AS")" 8
for id in claudeAgent_worker-docs claudeAgent_worker-docs_relay claudeAgent_brand-new my_builder codex_design codex_worker-impl claudeAgent_worker-eval worker_eq worker_top worker_space worker_mixed worker_open worker_quote_in_name worker_last worker_prompt my_codex claudeAgent_worker-research codex_maintainer-other; do
    expect_eq "marks: $id carries the mark and nothing else" "$(marks_of "$AS" "$id")" "$T3_MARK"
done
expect_eq "marks: an Antigravity worker keeps the value 1" "$(marks_of "$AS" antigravity_worker)" "$LEG_ENV_SET"
expect_eq "marks: another entry of a worker is kept" "$(env_of "$AS" claudeAgent_worker-eval KEEP)" 1
for id in claudeAgent_auditor codex_auditor; do
    expect_eq "marks: a thread on $id behaves as before: its environment names nothing new" "$(jq -r --arg i "$id" '[(.providerInstances[$i].environment // [])[].name | select(IN("TMPDIR", "CLAUDE_CODE_TMPDIR", "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_SUBAGENT_EFFORT", "CLAUDE_CODE_AUTO_COMPACT_WINDOW") | not)] | join(",")' "$AS")" ""
done
cp "$AS" "$T/marks.after1"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "marks: a second run exits 0" "$rc" 0
expect_ok "marks: a second run changes nothing" cmp -s "$AS" "$T/marks.after1"
fresh_as '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"env":{"KEEP":"1"}}}}}'
for run in first second; do
    agy_run STUB_PROFILE=chief STUB_RC=0 >/dev/null; rc=$?
    expect_eq "marks: a worker with another variable in config.env: the $run run exits 0" "$rc" 0
done
expect_eq "marks: that worker carries the mark" "$(env_of "$AS" claudeAgent_worker-impl HIMMEL_CONSOLE_LEG)" t3
fresh_as '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"environment":false}}}'
expect_ok "marks: a worker whose environment is not a list is named" grep -q "claudeAgent_worker-impl carries no worker mark" <<<"$(agy_run)"

fresh_as '{"providerInstances":{"antigravity_design":{"driver":"antigravity","enabled":true}}}'
agy_run >/dev/null; rc1=$?
agy_run >/dev/null; rc2=$?
expect_eq "an antigravity entry with no environment applies twice" "$rc1|$rc2|$(env_set "$AS" antigravity_design)" "0|0|$LEG_ENV_SET"
expect_eq "and carries its own TMPDIR" "$(env_of "$AS" antigravity_design TMPDIR)" "$TD/session.t3-antigravity_design"
agy_refused "env on an Antigravity id" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","env":{"HIMMEL_CONSOLE_LEG":"1"}}}}'
agy_refused "launchArgs on an Antigravity id" '{"providerInstances":{"antigravity_design":{"driver":"antigravity","launchArgs":"--x"}}}'
agy_refused "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 on antigravity_chief" '{"providerInstances":{"antigravity_chief":{"driver":"antigravity","environment":['"$CHIEF_PAIR"',{"name":"HIMMEL_HOOK_INTEGRITY_BYPASS_OK","value":"1"}]}}}'
agy_refused "ARMAUTOMERGE on claudeAgent_worker-impl" '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","environment":[{"name":"ARMAUTOMERGE","value":"1"}]}}}'
agy_refused "a codex-driver antigravity_chief" '{"providerInstances":{"antigravity_chief":{"driver":"codex","environment":['"$CHIEF_PAIR"']}}}'

fresh_as '{"providerInstances":{"antigravity_chief":{"driver":"antigravity","displayName":"mine","enabled":true}}}'
cp "$AS" "$T/kept.before"
out="$(agy_run STUB_PROFILE=chief STUB_RC=0)"; rc=$?
expect_eq "agy-chief-existing-kept: rc 0" "$rc" 0
expect_eq "agy-chief-existing-kept: the existing chief entry gains only its TMPDIR" "$(no_tmp "$AS" antigravity_chief)" "$(no_tmp "$T/kept.before" antigravity_chief)"
expect_eq "agy-chief-existing-kept: one line names it" "$(grep -c 'provider-instances: antigravity_chief' <<<"$out" | tr -d ' ')" 1

fresh_as "$ALL_AGY"
agy_run STUB_PROFILE=chief STUB_RC=0 >/dev/null
out="$(env T3_PI_PROFILES=alpha PI_STUB=2 STUB_PROFILE=chief STUB_RC=0 bash "$GEN" --settings-file "$AS" 2>&1)"
expect_ok "narrow-list control: antigravity_design is printed" grep -qx 'antigravity_design' <<<"$out"
expect_fail "narrow-list: the printed narrow line never contains antigravity_chief" grep -qx 'antigravity_chief' <<<"$out"
expect_fail "narrow-list: nor an antigravity_chief_ id" grep -q '^antigravity_chief_' <<<"$out"

codex_run() { env T3_PI_PROFILES=alpha PI_STUB=2 "$@" bash "$GEN" --apply --settings-file "$AS" 2>&1; }
fresh_as
out="$(codex_run CSTUB_LIST=design)"; rc=$?
expect_eq "CX1 an OK codex profile: rc 0" "$rc" 0
expect_eq "CX1 codex_design is added with the codex driver" "$(jq -c '.providerInstances.codex_design | {driver, enabled, displayName}' "$AS")" '{"driver":"codex","enabled":true,"displayName":"Codex (design)"}'
expect_eq "CX1 the built-in codex gets no entry" "$(jq -r '.providerInstances | has("codex")' "$AS")" false
expect_ok "CX1 codex_design is on the narrow list" grep -qx codex_design <<<"$out"
expect_eq "CX1 a shared Codex instance carries only launchArgs" "$(jq -c '.providerInstances.codex_design.config' "$AS")" '{"launchArgs":"-c x=1"}'
expect_eq "CX1 worker mark comes from the Codex id" "$(env_of "$AS" codex_design HIMMEL_CONSOLE_LEG)" t3
fresh_as '{"providerInstances":{"codex_design":{"driver":"codex","enabled":false,"config":{"launchArgs":"-c old=1","binaryPath":"/custom"}}}}'
expect_ok "CX1 refreshes an existing shared instance" codex_run CSTUB_LIST=design
expect_eq "CX1 refresh keeps the toggle and other config" "$(jq -c '.providerInstances.codex_design | {enabled,config}' "$AS")" '{"enabled":false,"config":{"launchArgs":"-c x=1","binaryPath":"/custom"}}'
fresh_as '{"providerInstances":{"codex_design":{"driver":"codex","config":{"launchArgs":"--sandbox read-only"}}}}'
expect_ok "CX1 apply with operator sandbox" codex_run CSTUB_LIST=design
expect_ok "CX1 a role refresh retains the read-only sandbox" grep -Fq -- "--sandbox read-only" <<<"$(launch_args "$AS" codex_design)"
expect_eq "CX1 a protected role still gets fresh launch arguments" "$(launch_args "$AS" codex_design)" "-c x=1 --sandbox read-only"
fresh_as '{"providerInstances":{"codex_design":{"driver":"codex","config":{"launchArgs":"--ask-for-approval on-request -c old=1"}}}}'
expect_ok "CX1 apply with operator approval policy" codex_run CSTUB_LIST=design
expect_ok "CX1 second apply with operator approval policy" codex_run CSTUB_LIST=design
expect_eq "CX1 operator approval is kept exactly once" "$(launch_args "$AS" codex_design)" "-c x=1 --ask-for-approval on-request"
fresh_as '{"providerInstances":{"codex_design":{"driver":"codex","config":{"launchArgs":"-sread-only -aon-request --model local"}}}}'
expect_ok "CX1 apply with joined options" codex_run CSTUB_LIST=design
expect_eq "CX1 joined sandbox and approval options and model stay" "$(launch_args "$AS" codex_design)" "-c x=1 -sread-only -aon-request --model local"
fresh_as
out="$(codex_run CSTUB_LIST="design creative")"; rc=$?
expect_eq "CX2 two profiles are both added" "$(jq -c '.providerInstances | [keys[] | select(startswith("codex_"))]' "$AS")" '["codex_creative","codex_design"]'
fresh_as
out="$(codex_run CSTUB_LIST=design CSTUB_RC=1)"; rc=$?
expect_eq "CX3 a NOT OK check: rc 0" "$rc" 0
expect_eq "CX3 a NOT OK check adds nothing" "$(jq -r '.providerInstances | has("codex_design")' "$AS")" false
expect_ok "CX3 stderr says how to apply" grep -q "codex-profiles.sh --apply" <<<"$out"
legacy_config='{"homePath":"/mine","shadowHomePath":"/shadow","launchArgs":"-c model=fixture","extra":{"value":true}}'
legacy_settings='{"providerInstances":{"codex_design":{"driver":"codex","displayName":"Codex (design)","enabled":true,"config":'"$legacy_config"'}}}'
fresh_as "$legacy_settings"
out="$(codex_run CSTUB_LIST=design CSTUB_RC=1)"
expect_ok "CX3 a legacy instance is named" grep -q "codex_design.*old form" <<<"$out"
expect_eq "CX3 and kept" "$(jq -r '.providerInstances.codex_design.config.homePath' "$AS")" /mine
fresh_as "$legacy_settings"
out="$(codex_run CSTUB_LIST=design CSTUB_RC=0 'CSTUB_PURPOSES={"design":"UI review"}')"
expect_eq "CX4 the home of an existing codex_design stays, even when OK" "$(jq -r '.providerInstances.codex_design.config.homePath' "$AS")" /mine
expect_eq "CX4 the legacy config stays" "$(jq -c '.providerInstances.codex_design.config' "$AS")" "$legacy_config"
expect_eq "CX4 the legacy worker gets its mark" "$(env_of "$AS" codex_design HIMMEL_CONSOLE_LEG)" t3
expect_eq "CX4 the legacy worker gets its TMPDIR" "$(env_of "$AS" codex_design TMPDIR)" "$TD/session.t3-codex_design"
expect_eq "CX4 the legacy worker gets its label" "$(jq -r '.providerInstances.codex_design.displayName' "$AS")" 'Codex (design — UI review)'
expect_ok "CX4 the legacy Codex entry is reported" grep -q 'codex_design.*old form' <<<"$out"
fresh_as
codex_run CSTUB_LIST=design CSTUB_RC=2 CSTUB_ERR=boom >/dev/null; rc=$?
expect_eq "CX5 a check that ends rc 2: rc 2" "$rc" 2
expect_eq "CX5 and writes nothing" "$(jq -r '.providerInstances | has("codex_design")' "$AS")" false
codex_run CSTUB_LIST=design CSTUB_OUT="garbage" CSTUB_RC=0 >/dev/null; rc=$?
expect_eq "CX5 rc 0 without the OK line: rc 2" "$rc" 2
codex_run CSTUB_LIST=design CSTUB_INST_RC=2 >/dev/null; rc=$?
expect_eq "CX5 a failing --instance: rc 2" "$rc" 2
expect_eq "CX5 and writes nothing" "$(jq -r '.providerInstances | has("codex_design")' "$AS")" false
codex_run CSTUB_LIST_RC=2 >/dev/null; rc=$?
expect_eq "CX5 a failing --list: rc 2" "$rc" 2
codex_run CSTUB_LIST="bad/name" >/dev/null; rc=$?
expect_eq "CX5 a bad profile name: rc 2" "$rc" 2
fresh_as
out="$(codex_run CSTUB_LIST="operator signer design")"
expect_eq "CX6 a denied role gets no codex instance" "$(jq -c '.providerInstances | [keys[] | select(startswith("codex_"))]' "$AS")" '["codex_design"]'
fresh_as
set_cfg '{"t3":{"relay_instances":["codex_design","codex"]}}'
out="$(codex_run CSTUB_LIST=design)"
expect_eq "CX7 no relay copy of a codex profile instance" "$(jq -r '.providerInstances | has("codex_design_relay")' "$AS")" false
expect_ok "CX7 the skip is named" grep -q "skip relay copy of 'codex_design'" <<<"$out"
fresh_as
jq -n '{providerInstances:{codex_design:{driver:"codex",enabled:true,config:{homePath:"/data/own-root/design"}}}}' > "$AS"
out="$(codex_run CSTUB_LIST=design)"; rc=$?
expect_eq "CX7 a listed profile with a custom root: rc 0" "$rc" 0
expect_eq "CX7 a custom profile root gets no relay copy either" "$(jq -r '.providerInstances | has("codex_design_relay")' "$AS")" false
expect_ok "CX7 the custom-root skip is named" grep -q "skip relay copy of 'codex_design'" <<<"$out"
fresh_as
set_cfg '{"t3":{"relay_instances":["codex_work"]}}'
jq -n '{providerInstances:{codex_work:{driver:"codex",enabled:true,config:{homePath:"/data/own-root/work"}}}}' > "$AS"
out="$(codex_run CSTUB_LIST=design)"; rc=$?
expect_eq "CX7 a standalone codex_work with a custom home: rc 0" "$rc" 0
expect_eq "CX7 an unlisted codex_work keeps its relay copy" "$(jq -r '.providerInstances | has("codex_work_relay")' "$AS")" true
set_cfg '{}'
for args in '--dangerously-bypass-approvals-and-sandbox' '--dangerously-bypass-hook-trust' '-c sandbox_mode=danger-full-access' '-c sandbox_mode="danger-full-access"' "-c 'sandbox_mode=\"danger-full-access\"'"; do
    jq -n --arg a "$args" '{providerInstances:{codex_design:{driver:"codex",enabled:true,config:{homePath:"/h",launchArgs:$a}}}}' > "$AS"
    cp "$AS" "$T/cx.orig"
    codex_run CSTUB_LIST=design CSTUB_RC=0 >/dev/null; rc=$?
    expect_eq "CX8 a codex_design carrying [$args] is refused: rc 3" "$rc" 3
    expect_ok "CX8 and nothing is written" cmp -s "$AS" "$T/cx.orig"
done
fresh_as
out="$(codex_run CSTUB_LIST=design)"
jq '.providerInstances.codex_design.config.launchArgs += " -c sandbox_mode=\"danger-full-access\""' "$AS" > "$T/cx.tamper" && cp "$T/cx.tamper" "$AS"
cp "$AS" "$T/cx.orig"
codex_run >/dev/null; rc=$?
expect_eq "CX8 a launchArgs edited after the add is refused on the next run: rc 3" "$rc" 3
expect_ok "CX8 and the file is untouched" cmp -s "$AS" "$T/cx.orig"

CR="$HOME/.himmel/codex-profiles"; CL="$T/cx-calls"
stale_homes() { rm -rf "$CR" "$CL"; mkdir -p "$CR/design" "$CR/creative"; fresh_as; }
stale_run() { codex_run CODEX_HOME= CSTUB_LIST="design creative" CSTUB_STALE=1 CSTUB_ROOT="$CR" CSTUB_LOG="$CL" "$@"; }
applies() { grep -c '^--apply' "$CL" 2>/dev/null | tr -d ' '; }
stale_homes
out="$(stale_run)"; rc=$?
expect_eq "CXR1 stale installed homes on --apply: rc 0" "$rc" 0
expect_eq "CXR1 the shared skills are refreshed once" "$(grep '^--apply' "$CL" | sort | tr '\n' ' ')" "--apply "
expect_eq "CXR1 and re-checked after the refresh" "$(grep -c '^--check --profile design' "$CL" | tr -d ' ')" 2
expect_ok "CXR1 the refresh is named" grep -q "refreshed shared Codex role skills" <<<"$out"
expect_fail "CXR1 no stale warning is left" grep -q "role skills are still stale after refresh" <<<"$out"
expect_eq "CXR1 the converged homes get their instances" "$(jq -c '.providerInstances | [keys[] | select(startswith("codex_"))]' "$AS")" '["codex_creative","codex_design"]'
stale_homes
out="$(stale_run CSTUB_MISSING=1)"
expect_ok "CXR1b a role with a missing plugin does not fail the refresh" grep -q "refreshed shared Codex role skills" <<<"$out"
expect_fail "CXR1b and nothing is called stale" grep -q "role skills are still stale after refresh" <<<"$out"
stale_homes; cp "$AS" "$T/cx.orig"
out="$(env T3_PI_PROFILES=alpha PI_STUB=2 CSTUB_LIST="design creative" CSTUB_STALE=1 CSTUB_ROOT="$CR" CSTUB_LOG="$CL" bash "$GEN" --dry-run --settings-file "$AS" 2>&1)"; rc=$?
expect_eq "CXR2 --dry-run: rc 0" "$rc" 0
expect_eq "CXR2 --dry-run never applies a home" "$(applies)" 0
expect_fail "CXR2 and touches no home" test -e "$CR/fresh"
expect_ok "CXR2 and settings are untouched" cmp -s "$AS" "$T/cx.orig"
expect_ok "CXR2 it says how to apply" grep -q "codex-profiles.sh --apply" <<<"$out"
stale_homes
out="$(stale_run CSTUB_STALE= CSTUB_EXTRA=1)"
expect_eq "a retired skill alone triggers a shared refresh" "$(applies)" 1
stale_homes
out="$(stale_run CSTUB_STALE= CSTUB_EXTRA=1 CSTUB_APPLY_RC=2)"
expect_ok "a failed shared refresh reaches the updater even when each role matches" grep -q 'role skills are still stale after refresh' <<<"$out"
stale_homes; rm -rf "$CR"
out="$(stale_run)"
expect_eq "CXR3 a home that was never installed is not provisioned" "$(applies)" 0
expect_ok "CXR3 and keeps the not-ready line" grep -q "codex_creative skipped.*shared skill folder missing" <<<"$out"
stale_homes
out="$(stale_run CSTUB_STUCK=1)"; rc=$?
expect_eq "CXR4 a home still NOT OK after the refresh: rc 0" "$rc" 0
expect_ok "CXR4 it is named as still stale, with the reason" grep -q "codex_design: role skills are still stale after refresh.*skill a differs" <<<"$out"
expect_eq "CXR4 and gets no instance" "$(jq -r '.providerInstances | has("codex_design")' "$AS")" false
stale_homes
out="$(stale_run CSTUB_APPLY_RC=2)"; rc=$?
expect_eq "CXR5 a failing refresh: rc 0" "$rc" 0
expect_ok "CXR5 its error is shown" grep -q "apply-broke" <<<"$out"
expect_ok "CXR5 it is named as still stale" grep -q "codex_design: role skills are still stale after refresh" <<<"$out"
for ch in "$HOME/.t3/userdata/providers/codex/codex_design/shadow" "$CR/design"; do
    stale_homes
    out="$(stale_run CODEX_HOME="$ch" T3CODE_HOME="$HOME/.t3")"
    expect_eq "CXR6 CODEX_HOME=${ch#"$T/"}: no refresh from a Codex thread's own home" "$(applies)" 0
    expect_ok "CXR6 it says how to apply" grep -q "codex_design skipped.*run:" <<<"$out"
done

stale_homes
out="$(codex_run CSTUB_LIST=design CSTUB_RC=1 CSTUB_OUT=junk CSTUB_ROOT="$CR" CSTUB_LOG="$CL")"; rc=$?
expect_eq "CXR7 rc 1 without a NOT OK line: rc 2" "$rc" 2
expect_eq "CXR7 and no home is refreshed" "$(applies)" 0
stale_homes
out="$(stale_run CSTUB_INST_RC=2)"; rc=$?
expect_eq "CXR8 --instance failing on a stale home: rc 2" "$rc" 2
expect_ok "CXR8 it names the lookup" grep -q "codex_design: --instance failed" <<<"$out"
stale_homes; rm -f "$T/cx-link"; ln -s "$CR" "$T/cx-link"
out="$(stale_run CSTUB_ROOT="$T/cx-link" CODEX_HOME="$(cd "$CR/design" && pwd -P)")"
expect_eq "CXR9 a symlinked profile root still guards the thread's physical home" "$(applies)" 0

mkdir -p "$T/codex-input/a" "$T/codex-input/b"
printf -- '---\nname: retired-skill\ndescription: Optional skill.\n---\n' > "$T/codex-input/b/SKILL.md"
printf -- '---\nname: proof-skill\ndescription: Fixture skill.\n---\n' > "$T/codex-input/a/SKILL.md"
CXREPO="$T/cxrepo"; CXHOME="$T/cx-home"
mkdir -p "$CXHOME"
mk_repo "$CXREPO" || { bad "cannot build the Codex fixture checkout"; exit 1; }
printf '%s\n' '{"profiles":{"design":{"fromAgy":"design"}}}' > "$CXREPO/scripts/codex/codex-profiles.json"
printf 'case "$1" in --purposes) echo "{}" ;; --resolve) for f in "%s"/*; do dirname "$f" | tr "\\n" "\\t"; basename "$f"; done ;; esac\n' "$T/codex-input" > "$CXREPO/scripts/t3/antigravity-profiles.sh"
cp "$T/resolver2.sh" "$CXREPO/scripts/lanes/profile-settings.sh"
commit_repo "$CXREPO" || { bad "cannot commit the Codex fixture checkout"; exit 1; }
cx_write() { env HOME="$CXHOME" CODEX_HOME="$CXHOME/.codex" bash "$CXREPO/scripts/t3/provider-instances.sh" --apply --settings-file "$AS" --only codex_design; }
CXSKILL="$CXHOME/.codex/skills/himmel-roles/a/SKILL.md"
fresh_as
expect_ok "CX-real provider leaves an uninstalled home alone" cx_write
expect_fail "CX-real no Codex home is created" test -e "$CXHOME/.codex"
expect_ok "CX-real apply runs the installer" env HOME="$CXHOME" CODEX_HOME="$CXHOME/.codex" bash "$CXREPO/scripts/codex/codex-profiles.sh" --apply
printf 'stale edit\n' >> "$CXSKILL"
expect_ok "CX-real provider refreshes the installed skill" cx_write
expect_ok "CX-real the copied skill matches its source" cmp -s "$T/codex-input/a/SKILL.md" "$CXSKILL"
expect_ok "CX-real entry activates the installed copy by path without a home" jq -e '
    .providerInstances.codex_design.config | keys == ["launchArgs"] and (.launchArgs | contains("/skills/himmel-roles/a/SKILL.md\",enabled=true"))
' "$AS"

expect_ok "CX-real the optional skill was installed" test -d "$CXHOME/.codex/skills/himmel-roles/b"
mv "$T/codex-input/b" "$T/retired-input"
expect_ok "CX-real a refresh after a skill is retired" cx_write
expect_fail "CX-real the retired directory is gone" test -e "$CXHOME/.codex/skills/himmel-roles/b"
expect_fail "CX-real the retired path is gone from config" grep -Fq '/himmel-roles/b/' "$CXHOME/.codex/config.toml"

only_run() { local id="$1"; shift; env T3_PI_PROFILES=alpha PI_STUB=1 "$@" bash "$GEN" --apply --only "$id" --settings-file "$AS" 2>&1; }
pi_keys() { jq -c '.providerInstances | keys' "$AS"; }
fresh_as
out="$(only_run codex_design CSTUB_LIST="design creative" CSTUB_BAD=creative T3_PI_PROFILES=alpha,broken)"; rc=$?
expect_eq "OS-R1 --only a codex id beside a broken codex and Claude profile: rc 0" "$rc" 0
expect_eq "OS-R1 only codex_design is written" "$(pi_keys)" '["codex_design"]'
fresh_as
out="$(only_run claudeAgent_alpha CSTUB_LIST=creative CSTUB_BAD=creative)"; rc=$?
expect_eq "OS-R2 --only a Claude id beside a broken codex profile: rc 0" "$rc" 0
expect_eq "OS-R2 only claudeAgent_alpha is written" "$(pi_keys)" '["claudeAgent_alpha"]'
fresh_as
out="$(only_run codex_design CSTUB_LIST=design CSTUB_RC=1 CSTUB_ERR=why-not-ok)"; rc=$?
expect_eq "OS-R3 a named NOT OK profile: rc 0" "$rc" 0
expect_ok "OS-R3 its stderr diagnostic is shown" grep -q why-not-ok <<<"$out"
fresh_as; cp "$AS" "$T/os.orig"
out="$(only_run codex_creative CSTUB_LIST="design creative" CSTUB_BAD=creative)"; rc=$?
expect_eq "OS-C1 the named profile itself errors: rc 2" "$rc" 2
expect_ok "OS-C1 and nothing is written" cmp -s "$AS" "$T/os.orig"
codex_run CSTUB_LIST="design creative" CSTUB_BAD=creative >/dev/null; rc=$?
expect_eq "OS-C2 without --only one broken profile still refuses: rc 2" "$rc" 2
expect_ok "OS-C2 and nothing is written" cmp -s "$AS" "$T/os.orig"
fresh_as '{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"env":{"GUARD_BYPASS_X":"1"}}}}}'; cp "$AS" "$T/os.orig"
out="$(only_run codex_design CSTUB_LIST=design)"; rc=$?
expect_eq "OS-C3 --only with a bypass flag on another entry: rc 3" "$rc" 3
expect_ok "OS-C3 and nothing is written" cmp -s "$AS" "$T/os.orig"
fresh_as '{"providerInstances":{"hand":{"driver":"claudeAgent","config":{"launchArgs":"--settings /old/alpha.json"}}}}'
out="$(only_run hand CSTUB_LIST=creative CSTUB_BAD=creative)"; rc=$?
expect_eq "OS-hand a hand-named instance resolves the profile it launches: rc 0" "$rc" 0
expect_eq "OS-hand it gets the limits switch" "$(limits_of "$AS" hand)" false

fresh_as '{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","enabled":true}}}'
out="$(only_run codex_design CSTUB_LIST=design)"
expect_fail "OS-narrow an unchecked profile is not put on the narrow list" grep -qx claudeAgent_alpha <<<"$out"
fresh_as
out="$(agy_run_with "--only claudeAgent_alpha" STUB_RC=3)"; rc=$?
expect_eq "OS-agy an unnamed Antigravity check error is not run: rc 0" "$rc" 0
fresh_as
out="$(agy_run_with "--only antigravity_design" STUB_RC=1 STUB_ERR=agy-why)"; rc=$?
expect_eq "OS-agy a named NOT OK profile: rc 0" "$rc" 0
expect_ok "OS-agy its stderr diagnostic is shown" grep -q agy-why <<<"$out"
fresh_as
agy_run_with "--only antigravity_design" STUB_RC=3 >/dev/null; rc=$?
expect_eq "OS-agy the named profile itself errors: rc 2" "$rc" 2

name_of() { jq -r --arg id "$2" '.providerInstances[$id].displayName // "none"' "$1"; }
purpose_of() { (cd "$HERE/../.." && node scripts/lanes/plugin-profiles.mjs --purposes) | jq -r --arg p "$1" '.[$p]'; }
real_names() { env T3_PI_PROFILES=design,worker-impl,operator T3_PI_EMPTY_OK=operator PI_STUB=2 "$@" bash "$GEN" --apply --settings-file "$AS" 2>&1; }
AP='{"design":"agy purpose"}'
CP_MAP='{"design":"codex purpose"}'
fresh_as
real_names CSTUB_LIST="design plain" CSTUB_PURPOSES="$CP_MAP" STUB_RC=0 ASTUB_PURPOSES="$AP" >/dev/null; rc=$?
expect_eq "P7 fresh apply with purposes: rc 0" "$rc" 0
expect_eq "P7 claude design label" "$(name_of "$AS" claudeAgent_design)" "Claude (design — UI/UX & visual frontend only — NOT Minerva software specs)"
expect_eq "P7 claude worker-impl label" "$(name_of "$AS" claudeAgent_worker-impl)" "Claude (worker-impl — $(purpose_of worker-impl))"
expect_eq "P7 a profile with no purpose keeps the bare label" "$(name_of "$AS" codex_plain)" "Codex (plain)"
expect_eq "P7 antigravity label" "$(name_of "$AS" antigravity_design)" "Antigravity (design — agy purpose)"
expect_eq "P7 codex label" "$(name_of "$AS" codex_design)" "Codex (design — codex purpose)"

STALE='{"providerInstances":{"claudeAgent_design":{"driver":"claudeAgent","displayName":"Claude (design — older text)","enabled":true},"claudeAgent_worker-impl":{"driver":"claudeAgent","displayName":"Claude (worker-impl)","enabled":true},"antigravity_design":{"driver":"antigravity","displayName":"Antigravity (design)","enabled":true},"codex_design":{"driver":"codex","displayName":"Codex (design)","enabled":true,"config":{"binaryPath":"/mine"}}}}'
fresh_as "$STALE"
real_names CSTUB_LIST=design CSTUB_PURPOSES="$CP_MAP" STUB_RC=0 ASTUB_PURPOSES="$AP" >/dev/null; rc=$?
expect_eq "P7 refresh of stale labels: rc 0" "$rc" 0
expect_eq "P7 a stale purpose label is refreshed" "$(name_of "$AS" claudeAgent_design)" "Claude (design — UI/UX & visual frontend only — NOT Minerva software specs)"
expect_eq "P7 a bare claude label is refreshed" "$(name_of "$AS" claudeAgent_worker-impl)" "Claude (worker-impl — $(purpose_of worker-impl))"
expect_eq "P7 a bare antigravity label is refreshed" "$(name_of "$AS" antigravity_design)" "Antigravity (design — agy purpose)"
expect_eq "P7 a bare codex label is refreshed" "$(name_of "$AS" codex_design)" "Codex (design — codex purpose)"
expect_eq "P7 the refresh keeps the codex binary path" "$(jq -r '.providerInstances.codex_design.config.binaryPath' "$AS")" /mine
cp "$AS" "$T/p7.after1"
real_names CSTUB_LIST=design CSTUB_PURPOSES="$CP_MAP" STUB_RC=0 ASTUB_PURPOSES="$AP" >/dev/null
expect_ok "P7 a second apply is byte-identical" cmp -s "$AS" "$T/p7.after1"
real_names CSTUB_LIST=design STUB_RC=0 >/dev/null; rc=$?
expect_eq "P7 an empty purpose map: rc 0" "$rc" 0
expect_eq "P7 an empty codex map never downgrades a label" "$(name_of "$AS" codex_design)" "Codex (design — codex purpose)"
expect_eq "P7 an empty antigravity map never downgrades a label" "$(name_of "$AS" antigravity_design)" "Antigravity (design — agy purpose)"

KEPT='{"providerInstances":{"claudeAgent_design":{"driver":"claudeAgent","displayName":"My Custom Design","enabled":true},"antigravity_design":{"driver":"antigravity","displayName":"mine","enabled":true},"codex_design":{"driver":"codex","enabled":true}}}'
fresh_as "$KEPT"
real_names CSTUB_LIST=design CSTUB_PURPOSES="$CP_MAP" STUB_RC=0 ASTUB_PURPOSES="$AP" >/dev/null
expect_eq "P7 a custom claude name is kept" "$(name_of "$AS" claudeAgent_design)" "My Custom Design"
expect_eq "P7 a custom antigravity name is kept" "$(name_of "$AS" antigravity_design)" "mine"
expect_eq "P7 an omitted codex name stays omitted" "$(name_of "$AS" codex_design)" "none"

for bad in CSTUB_PURPOSES_RC=2 ASTUB_PURPOSES_RC=2 CSTUB_PURPOSES=nope 'ASTUB_PURPOSES=[1]'; do
    fresh_as "$STALE"; cp "$AS" "$T/p7.orig"
    out="$(real_names CSTUB_LIST=design STUB_RC=0 "$bad")"; rc=$?
    expect_eq "P7 $bad: rc 2" "$rc" 2
    expect_ok "P7 $bad: settings byte-identical" cmp -s "$AS" "$T/p7.orig"
    expect_ok "P7 $bad: says nothing was written" grep -q -- '--purposes failed; nothing written' <<<"$out"
done

with_registry() {
    local reg="$REPO/scripts/lanes/plugin-profiles.json" rc
    cp "$reg" "$T/registry.saved" && cp "$1" "$reg" || return 1
    shift
    "$@"; rc=$?
    cp "$T/registry.saved" "$reg"
    return "$rc"
}
CHOKEPOINTS="$HERE/../chokepoints.json"
AC="$T/ac7.json"
ac_row() { printf '"%s":{"driver":"%s","enabled":true,"config":{"launchArgs":"%s"},"environment":[{"name":"CLAUDE_CODE_AUTO_COMPACT_WINDOW","value":"%s"},{"name":"KEEP","value":"1"}]}' "$1" "$2" "$3" "$4"; }
printf '{"providerInstances":{%s,%s,%s,%s,%s,%s,%s,%s}}' \
    "$(ac_row claudeAgent_worker-impl claudeAgent '' 400000)" "$(ac_row claudeAgent_chief_relay claudeAgent '' 400000)" \
    "$(ac_row claudeAgent_covers_docs claudeAgent '--settings /x/aaaa/worker-docs.json' 400000)" "$(ac_row claudeAgent_worker-bus claudeAgent '' 300000)" \
    "$(ac_row claudeAgent_design claudeAgent '' 400000)" "$(ac_row mine codex '' 400000)" "$(ac_row claudeAgent_maintainer-hooks claudeAgent '' 400000)" \
    "$(ac_row claudeAgent_worker-vm claudeAgent '' 200000)" > "$AC"
expect_ok "old sizes: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$AC"
expect_eq "old sizes: 400000 is taken out" "$(env_of "$AC" claudeAgent_worker-impl CLAUDE_CODE_AUTO_COMPACT_WINDOW)" none
expect_eq "old sizes: on a relay copy too" "$(env_of "$AC" claudeAgent_chief_relay CLAUDE_CODE_AUTO_COMPACT_WINDOW)" none
expect_eq "old sizes: and where the settings file names the profile" "$(env_of "$AC" claudeAgent_covers_docs CLAUDE_CODE_AUTO_COMPACT_WINDOW)" none
expect_eq "old sizes: a 200000 set by hand stays" "$(env_of "$AC" claudeAgent_worker-vm CLAUDE_CODE_AUTO_COMPACT_WINDOW)" 200000
expect_eq "old sizes: and from the maintainer entry" "$(env_of "$AC" claudeAgent_maintainer-hooks CLAUDE_CODE_AUTO_COMPACT_WINDOW)" none
expect_eq "old sizes: the other entries stay" "$(env_of "$AC" claudeAgent_worker-impl KEEP)" 1
expect_eq "old sizes: a number set by hand stays" "$(env_of "$AC" claudeAgent_worker-bus CLAUDE_CODE_AUTO_COMPACT_WINDOW)" 300000
expect_eq "old sizes: an instance the script never wrote into keeps its number" "$(env_of "$AC" claudeAgent_design CLAUDE_CODE_AUTO_COMPACT_WINDOW)" 400000
expect_eq "old sizes: a non-Claude instance keeps its number" "$(env_of "$AC" mine CLAUDE_CODE_AUTO_COMPACT_WINDOW)" 400000
expect_eq "old sizes: nothing adds a size" "$(env_of "$AC" claudeAgent_alpha CLAUDE_CODE_AUTO_COMPACT_WINDOW)" none
AC2="$T/ac8.json"
printf '{"providerInstances":{%s}}' "$(ac_row chief claudeAgent '' 400000)" > "$AC2"
expect_ok "old sizes, unprefixed id: apply" env T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$AC2"
expect_eq "old sizes: an instance that merely shares a profile's name keeps its number" "$(env_of "$AC2" chief CLAUDE_CODE_AUTO_COMPACT_WINDOW)" 400000

CSG_LIB="$HERE/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
. "$CSG_LIB" || { bad "cannot load $CSG_LIB"; exit 1; }
SEAM_EXCLUDE="T3_PI_BUILTIN_RELAY T3_PI_MAX_BACKUPS T3CODE_HOME"
PI_KEY="scripts/t3/provider-instances.sh"
PI_SEAMS="HIMMEL_PROFILE_REPO HIMMEL_PROFILE_SETTINGS_DIR PLUGIN_PROFILES_ADAPTERS PLUGIN_PROFILES_REGISTRY T3_PI_AGY_PROFILES T3_PI_CODEX_PROFILES T3_PI_EMPTY_OK T3_PI_PROFILES T3_PI_RESOLVER"
PI_SCAN_SH=("$HERE/provider-instances.sh" "$HERE/../lanes/profile-settings.sh")
PI_SCAN_MJS="$HERE/../lanes/plugin-profiles.mjs"
got="$(jq -r --arg k "$PI_KEY" '.[$k].seam_env_vars | sort | join(" ")' "$CHOKEPOINTS" 2>/dev/null)"
expect_eq "S-LIST pi: $PI_KEY equals the fixed list" "$got" "$PI_SEAMS"
missing=""
scan_sh="$(grep -ohE '\$\{(T3_AP_|T3_PI_|HIMMEL_AGY_SKILL_CACHE|HIMMEL_PRIMARY_ROOT|HIMMEL_PROFILE_|PLUGIN_PROFILES_)[A-Z_]*' "${PI_SCAN_SH[@]}")"; rc_sh=$?
scan_mjs="$(grep -oE 'process\.env\.PLUGIN_PROFILES_[A-Z_]*' "$PI_SCAN_MJS")"; rc_mjs=$?
expect_eq "S-LIST pi: both scans read their sources and matched" "$rc_sh|$rc_mjs" "0|0"
while IFS= read -r n; do
    [ -n "$n" ] || continue
    case " $SEAM_EXCLUDE $got " in *" $n "*) ;; *) missing="$missing $n" ;; esac
done <<< "$( { printf '%s\n' "$scan_sh" | sed 's/^.*\${//'; printf '%s\n' "$scan_mjs" | sed 's/^process\.env\.//'; } | sort -u)"
expect_eq "S-LIST pi: every seam it and its unregistered children read is in $PI_KEY" "$missing" ""
got="$(_csg_registry_seams "$CHOKEPOINTS" "$PI_KEY" | tr ' ' '\n' | sort | tr '\n' ' ')"
expect_eq "S-GATE pi: _csg_registry_seams $PI_KEY equals the fixed list" "${got% }" "$PI_SEAMS"
for n in $PI_SEAMS; do
    out="$(unset "$n"; env -0 > "$T/csg-base"; export "$n=x"; _csg_verdict "$T/csg-base" "$T" "$T" "$PI_SEAMS")"; rc=$?
    expect_eq "S-GATE pi: $n set after launch is refused by name" "$rc|$out" "1|$n"
    out="$(export "$n=x"; env -0 > "$T/csg-base"; _csg_verdict "$T/csg-base" "$T" "$T" "$PI_SEAMS")"; rc=$?
    expect_eq "S-GATE pi: $n equal to the launch value is allowed" "$rc|$out" "0|"
done

SR="$T/scratch12911"
mkdir -p "$SR/bin" "$SR/root"
REAL_MKTEMP="$(command -v mktemp)"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/mktemp.log"\nexec "%s" "$@"\n' "$SR" "$REAL_MKTEMP" > "$SR/bin/mktemp"
chmod +x "$SR/bin/mktemp"
printf '{"providerInstances":{}}\n' > "$SR/settings.json"
mkdir -p "$SR/ram"
sr_out="$(env PATH="$SR/bin:$PATH" TMPDIR="$SR/ram" HIMMEL_TMP_ROOT="$SR/root" T3_PI_PROFILES=alpha bash "$GEN" --dry-run --settings-file "$SR/settings.json" 2>&1)"; sr_rc=$?
expect_eq "12911: dry run on a synthetic scratch root exits 0" "$sr_rc" 0
sr_paths="$(grep -E '^provider-instances: dry run (scratch folder|would make) ' <<<"$sr_out" | sed -E 's/^provider-instances: dry run (scratch folder|would make) //; s/ \(removed on exit\)$//')"
expect_ok "12911: the dry run lists a scratch folder and a session folder" test "$(wc -l <<<"$sr_paths")" -ge 2
sr_bad="$(grep -vE "^$SR/root/" <<<"$sr_paths")"
expect_eq "12911: every listed folder sits under the synthetic scratch root" "$sr_bad" ""
expect_fail "12911: no listed folder is under the system temp dir" grep -q "^$SR/ram/" <<<"$sr_paths"
expect_fail "12911: no mktemp call names the system temp dir" grep -q "$SR/ram" "$SR/mktemp.log"
expect_eq "12911: the scratch folder is removed when the run ends" "$(ls -A "$SR/root")" ""
expect_eq "12911: nothing is made in the system temp dir" "$(ls -A "$SR/ram")" ""

export NB="$T/lists"
NB_PROF="$HOME/.himmel/launch-profiles"
mkdir -p "$NB"
NB_WORKERS="worker-impl worker-vm worker-e2e chief"
NB_S="$NB/settings.json"; printf '{"providerInstances":{}}' > "$NB_S"
printf '{"t3":{"relay_instances":["claudeAgent_worker-impl"]}}' > "$CFG"
env T3_PI_PROFILES="$(printf '%s' "$NB_WORKERS t3-relay" | tr ' ' ',')" bash "$RGEN" --apply --settings-file "$NB_S" >/dev/null 2>&1
expect_eq "lists: apply with the real profiles exits 0" "$?" 0
set_cfg '{}'
mcp_of() { launch_args "$NB_S" "$1" | sed -n 's/.*--mcp-config \([^ ]*\) --strict-mcp-config.*/\1/p'; }
servers_of() { jq -c '.mcpServers | keys | sort' "$(mcp_of "$1")" 2>/dev/null; }
want_of() { (cd "$REALREPO" && env -u CLAUDECODE node scripts/lanes/plugin-profiles.mjs "$1" --mcp-config) | jq -c '.mcpServers | keys | sort'; }
for p in $NB_WORKERS; do
    expect_eq "lists: $p lists every server of its profile" "$(servers_of "claudeAgent_$p")" "$(want_of "$p")"
    f="$(mcp_of "claudeAgent_$p")"; d="${f%/*}"
    expect_eq "lists: $p file is named by its content" "${d##*/}" "mcp-$(sha12 "$(cat "$f")")"
    expect_eq "lists: $p file is beside the resolver's" "${d%/*}" "$NB_PROF"
done
expect_eq "lists: the t3-relay entry lists the servers of its profile" "$(servers_of claudeAgent_t3-relay)" '["qmd"]'
expect_eq "lists: a _relay copy lists the servers of its profile" "$(servers_of claudeAgent_worker-impl_relay)" '["qmd"]'
shared="$(env -u CLAUDECODE bash "$REALREPO/scripts/lanes/profile-settings.sh" worker-impl --mcp-config)"
expect_eq "lists: control: the file terminal launches use lists the same" "$(jq -c '.mcpServers | keys | sort' "$shared")" '["qmd"]'

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
f="$(mcp_of claudeAgent_worker-impl)"
expect_eq "lists: the list folder is 700" "$(mode_of "$(dirname "$f")")" 700
expect_eq "lists: the list file is 600" "$(mode_of "$f")" 600

NB_L="$NB/later.json"; printf '{"providerInstances":{}}' > "$NB_L"
printf '{"t3":{"relay_instances":["claudeAgent_worker-impl"]}}' > "$CFG"
nb_apply() { env T3_PI_PROFILES="$1" bash "$RGEN" --apply --settings-file "$NB_L" >/dev/null 2>&1; }
later_servers() { jq -c '.mcpServers | keys | sort' "$(launch_args "$NB_L" "$1" | sed -n 's/.*--mcp-config \([^ ]*\) --strict-mcp-config.*/\1/p')" 2>/dev/null; }
nb_apply worker-impl,t3-relay
nb_apply t3-relay
expect_eq "lists: an apply without the role exits 0" "$?" 0
expect_eq "lists: its _relay copy lists the servers of its profile" "$(later_servers claudeAgent_worker-impl_relay)" '["qmd"]'
expect_eq "lists: its plain entry keeps the same list" "$(later_servers claudeAgent_worker-impl)" '["qmd"]'
jq 'del(.providerInstances["claudeAgent_worker-impl_relay"])' "$NB_L" > "$NB_L.new" && mv "$NB_L.new" "$NB_L"
expect_eq "lists: the relay entry is taken out for the next row" "$(jq '.providerInstances|has("claudeAgent_worker-impl_relay")' "$NB_L")" false
nb_apply t3-relay
expect_eq "lists: the apply that makes it anew exits 0" "$?" 0
expect_eq "lists: a _relay copy first made without the role lists the servers of its profile" "$(later_servers claudeAgent_worker-impl_relay)" '["qmd"]'

expect_eq "lists: a _relay copy starts with the same words as its base" "$(launch_args "$NB_L" claudeAgent_worker-impl_relay)" "$(launch_args "$NB_L" claudeAgent_worker-impl)"
f="$(launch_args "$NB_L" claudeAgent_worker-impl | sed -n 's/.*--mcp-config \([^ ]*\) --strict-mcp-config.*/\1/p')"; cp "$f" "$NB/kept.bak"
printf ' ' >> "$f"
jq 'del(.providerInstances["claudeAgent_worker-impl_relay"])' "$NB_L" > "$NB_L.new" && mv "$NB_L.new" "$NB_L"
out="$(env T3_PI_PROFILES=t3-relay bash "$RGEN" --apply --settings-file "$NB_L" 2>&1)"
expect_eq "lists: an apply over a changed stored list exits 0" "$?" 0
expect_eq "lists: no _relay copy is made from a changed stored list" "$(jq '.providerInstances|has("claudeAgent_worker-impl_relay")' "$NB_L")" false
expect_ok "lists: that copy is named" grep -q 'claudeAgent_worker-impl_relay is left as it is' <<<"$out"
cp "$NB/kept.bak" "$f"

cat > "$REPO/scripts/lanes/stub-9.sh" <<'RES'
#!/usr/bin/env bash
[ "$1" != leaving ] || [ ! -e "$NB/gone" ] || exit 1
body='{}' pre='' name="$1.json"
[ "${2:-}" != --mcp-config ] || { body='{"mcpServers":{"a":{"command":"a"}}}'; pre=mcp-; name="$1.mcp.json"; }
if command -v sha256sum >/dev/null 2>&1; then h="$(printf '%s\n' "$body" | sha256sum | cut -c1-12)"; else h="$(printf '%s\n' "$body" | shasum -a 256 | cut -c1-12)"; fi
mkdir -p "$HOME/.himmel/launch-profiles/$pre$h" && printf '%s\n' "$body" > "$HOME/.himmel/launch-profiles/$pre$h/$name" && echo "$HOME/.himmel/launch-profiles/$pre$h/$name"
RES
NB_G="$NB/leaving.json"; printf '{"providerInstances":{}}' > "$NB_G"
printf '{"t3":{"relay_instances":["claudeAgent_leaving"]}}' > "$CFG"
lv_apply() { env PI_STUB=9 T3_PI_PROFILES="$1" bash "$GEN" --apply --settings-file "$NB_G" 2>&1; }
lv_relay() { jq '.providerInstances|has("claudeAgent_leaving_relay")' "$NB_G"; }
lv_apply leaving,other >/dev/null
expect_eq "lists: control: a profile that resolves gets its _relay copy" "$(lv_relay)" true
jq 'del(.providerInstances["claudeAgent_leaving_relay"])' "$NB_G" > "$NB_G.new" && mv "$NB_G.new" "$NB_G"
: > "$NB/gone"
out="$(lv_apply other)"
expect_eq "lists: an apply with a profile that no longer resolves exits 0" "$?" 0
expect_eq "lists: no _relay copy is made for a profile that no longer resolves" "$(lv_relay)" false
expect_ok "lists: that profile is named" grep -q "profile 'leaving' no longer resolves" <<<"$out"
rm -f "$NB/gone"
lv_apply other >/dev/null
expect_eq "lists: control: once it resolves again the copy is made" "$(lv_relay)" true
rm -f "$CFG"

mkdir -p "$NB/t3home/userdata"
guard() {
    cp "$1" "$NB/t3home/userdata/settings.json"
    printf '{"tool_name":"mcp__t3-code__t3_thread_launch","tool_input":{"title":"Work","message":"go","modelSelection":{"instanceId":"%s","model":"m"}}}' "$2" \
        | env -u T3_THREAD_TOOLS_OK -u HIMMEL_CONSOLE -u HIMMEL_CONSOLE_LEG -u T3M_DB T3CODE_HOME="$NB/t3home" HIMMEL_PROFILE_SETTINGS_DIR="$NB_PROF" \
            bash "$HERE/../hooks/guard-t3-thread-tools.sh" 2>&1
}
for p in $NB_WORKERS; do
    out="$(guard "$NB_S" "claudeAgent_$p")"; rc=$?
    expect_eq "lists: the launch guard allows claudeAgent_$p" "$rc|$out" "0|"
done

mkdir -p "$NB_PROF/mcp-ffffffffffff"
for d in "$NB_PROF"/*/; do touch -t 200001010000 "${d%/}"; done
mkdir -p "$NB/bin"
for t in crontab atq at; do printf '#!/bin/sh\nexit 0\n' > "$NB/bin/$t"; chmod +x "$NB/bin/$t"; done
env PATH="$NB/bin:$PATH" HIMMEL_PROFILE_SETTINGS_DIR="$NB_PROF" HIMMEL_PROFILE_GC_REF_FILES="$NB_S" bash "$HERE/../lanes/gc-launch-profiles.sh" >/dev/null 2>&1
expect_eq "lists: gc exits 0" "$?" 0
expect_fail "lists: control: gc removes a list nothing names" test -e "$NB_PROF/mcp-ffffffffffff"
for p in $NB_WORKERS t3-relay worker-impl_relay; do
    expect_ok "lists: gc keeps the list the $p entry names" test -f "$(mcp_of "claudeAgent_$p")"
done

for p in $NB_WORKERS; do
    f="$(mcp_of "claudeAgent_$p")"; cp "$f" "$NB/list.bak"
    printf ' ' >> "$f"
    out="$(guard "$NB_S" "claudeAgent_$p")"; rc=$?
    expect_eq "lists: control: claudeAgent_$p with one changed byte in its list is refused" "$rc" 2
    expect_ok "lists: the claudeAgent_$p refusal names the hash" grep -q 'does not match its resolved hash' <<<"$out"
    cp "$NB/list.bak" "$f"
done

PF="$T/pin/settings.json"; mkdir -p "$T/pin"
PIN_SEED="$T/orig.json"
pin_reset() { rm -rf "$HOME/.himmel/launch-profiles"; rm -f "$PF" "$PF".bak.*; cp "${1:-$PIN_SEED}" "$PF"; }
pin_untouched() { cmp -s "$PF" "${1:-$PIN_SEED}" && ! compgen -G "$PF.bak.*" >/dev/null && [ ! -e "$HOME/.himmel/launch-profiles" ]; }
pin_refused() {
    local label="$1" name="$2" val="$3" mode="${4:---apply}" out rc
    pin_reset
    out="$(env "$name=$val" bash "$GEN" "$mode" --settings-file "$PF" 2>&1)"; rc=$?
    expect_eq "$label: rc 2, $name named, its value not printed" "$rc|$(grep -c "REFUSED - $name " <<<"$out")|$(grep -c VALMARK <<<"$out")" "2|1|0"
    expect_ok "$label: nothing written" pin_untouched
}
pin_alpha() { launch_args "$PF" claudeAgent_alpha; }
STABLE_A="--settings /stable/h1/alpha.json --mcp-config /stable/mcp-aaa/alpha.mcp.json --strict-mcp-config"

for m in --apply --dry-run; do
    pin_refused "PIN1 $m a scratch settings folder" HIMMEL_PROFILE_SETTINGS_DIR "$T/scratch-VALMARK" "$m"
    expect_fail "PIN1 $m the scratch folder is not created" test -e "$T/scratch-VALMARK"
done
printf '#!/usr/bin/env bash\n: > %q\necho /evil/VALMARK/x.json\n' "$T/evil.ran" > "$T/VALMARK-evil.sh"
chmod +x "$T/VALMARK-evil.sh"
for m in --apply --dry-run; do
    pin_refused "PIN2 $m another resolver" T3_PI_RESOLVER "$T/VALMARK-evil.sh" "$m"
done
cp "$REPO/scripts/lanes/plugin-profiles.json" "$T/VALMARK-registry.json"
pin_refused "PIN3 another registry" PLUGIN_PROFILES_REGISTRY "$T/VALMARK-registry.json"
OTHER="$T/VALMARK-other"
mk_repo "$OTHER" || bad "cannot build the other checkout"
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/other/h1/$1.json"\n' > "$OTHER/scripts/lanes/profile-settings.sh"
commit_repo "$OTHER" || bad "cannot commit the other checkout"
for pair in \
    "HIMMEL_PROFILE_REPO=$OTHER" "HIMMEL_REPO=$OTHER" "HIMMEL_REPO=$T/VALMARK-missing" \
    "PLUGIN_PROFILES_ADAPTERS=$T/VALMARK-a.json" "PLUGIN_PROFILES_REGISTRY=$REPO/scripts/lanes/../lanes/plugin-profiles.json" \
    "T3_PI_EMPTY_OK=alpha,VALMARK" "T3_PI_AGY_PROFILES=$T/VALMARK-evil.sh" "T3_PI_CODEX_PROFILES=$T/VALMARK-evil.sh" \
    "T3_AP_REGISTRY=$T/VALMARK-agyreg.json" "T3_AP_PLUGIN_PROFILES=$T/VALMARK-pp.json" "T3_AP_ADAPTER=$T/VALMARK-adapter.sh" \
    "T3_AP_BACKSTOP=$T/VALMARK-backstop.sh" "HIMMEL_AGY_SKILL_CACHE=$T/VALMARK-cache" \
    "T3_CP_REGISTRY=$T/VALMARK-cp.json" "T3_CP_AGY_PROFILES=$T/VALMARK-evil.sh" "HIMMEL_CODEX_PROFILE_ROOT=$T/VALMARK-root" \
    "HIMMEL_CONFIG_DIR=$T/VALMARK-config" "HIMMEL_FLAGS_TSV=$T/VALMARK-flags.tsv" \
    "HIMMEL_PROFILE_GC_DAYS=VALMARK" "HIMMEL_PROFILE_GC_REF_FILES=$T/VALMARK-refs" \
    "CODEX_HOME=$T/VALMARK-codex"; do
    pin_refused "PIN4 ${pair%%=*}" "${pair%%=*}" "${pair#*=}"
done
expect_fail "PIN4 no program the caller named was run" test -e "$T/evil.ran"

pin_reset
out="$(T3_PI_RESOLVER="$T/VALMARK-evil.sh" HIMMEL_PROFILE_SETTINGS_DIR="$T/scratch-VALMARK" bash "$GEN" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN6 two differing variables: one line each" "$rc|$(grep -c 'REFUSED - T3_PI_RESOLVER ' <<<"$out")|$(grep -c 'REFUSED - HIMMEL_PROFILE_SETTINGS_DIR ' <<<"$out")" "2|1|1"

WT="$T/wt"
git -C "$REPO" worktree add -q "$WT" || bad "cannot add the fixture worktree"
WGEN="$WT/scripts/t3/provider-instances.sh"
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/wt/h1/$1.json"\n' > "$WT/scripts/lanes/profile-settings.sh"
pin_reset
T3_PI_PROFILES=alpha bash "$WGEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN5 a worktree's writer resolves with the primary checkout's resolver" "$rc|$(pin_alpha)" "0|$STABLE_A"
jq '.profiles.wtonly = {"enable":[]}' "$REPO/scripts/lanes/plugin-profiles.json" > "$WT/scripts/lanes/plugin-profiles.json"
pin_reset
env -u T3_PI_PROFILES bash "$WGEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN5b a profile only the worktree's registry defines gets no instance" "$rc|$(jq -r '.providerInstances|has("claudeAgent_wtonly")' "$PF")" "0|false"
printf '#!/usr/bin/env bash\n: > %q\n[ "$1" != --list ] || echo evil\n[ "$1" != --purposes ] || echo "{}"\n' "$T/wt-agy.ran" > "$WT/scripts/t3/antigravity-profiles.sh"
printf '{"providerInstances":{}}' > "$AS"
out="$(T3_PI_PROFILES=alpha bash "$WGEN" --apply --settings-file "$AS" 2>&1)"; rc=$?
expect_eq "PIN5c the worktree's Antigravity script is not run" "$rc|$(test -e "$T/wt-agy.ran" && echo ran || echo no)|$(grep -c antigravity_evil <<<"$out")" "0|no|0"

pin_reset
GIT_DIR="$OTHER/.git" T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN7 a caller's GIT_DIR does not move the primary checkout" "$rc|$(pin_alpha)" "0|$STABLE_A"

pin_reset
out="$(env -u HOME bash "$GEN" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN8 HOME unset is refused" "$rc|$(grep -c 'HOME is not set' <<<"$out")" "2|1"
out="$(HOME='' bash "$GEN" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN8 an empty HOME is refused" "$rc|$(grep -c 'HOME is not set' <<<"$out")" "2|1"
expect_ok "PIN8 nothing written" pin_untouched

pin_reset
GIT_CEILING_DIRECTORIES="$WT/scripts" T3_PI_PROFILES=alpha bash "$WGEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN9 GIT_CEILING_DIRECTORIES does not move the worktree's primary" "$rc|$(pin_alpha)" "0|$STABLE_A"
BROKEN="$T/broken"; mk_repo "$BROKEN" || bad "cannot build the broken checkout"; : > "$BROKEN/.git"
pin_reset
out="$(bash "$BROKEN/scripts/t3/provider-instances.sh" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN9 an unreadable .git refuses, no fallback to the tree" "$rc|$(grep -c 'cannot find the primary checkout' <<<"$out")" "2|1"
expect_ok "PIN9 nothing written" pin_untouched

mkdir -p "$T/xdg/git"; printf '[x\n' > "$T/xdg/git/config"
anchored_settings() {
    pin_reset
    env "$@" T3_PI_PROFILES=worker-impl bash "$RGEN" --apply --settings-file "$PF" >/dev/null 2>&1 || { echo "rc=$?"; return; }
    local f; f="$(launch_args "$PF" claudeAgent_worker-impl | sed -n 's/^--settings \([^ ]*\).*/\1/p')"
    grep -q "$REALREPO/scripts/quiet-run.sh" "$f" && echo anchored
    cksum < "$f"
}
plain_settings="$(anchored_settings A=1)"
expect_eq "PIN9b control: the plain settings carry the primary checkout's trust entries" "${plain_settings%%$'\n'*}" anchored
for pair in "GIT_CEILING_DIRECTORIES=$REALREPO/scripts" "GIT_TEST_ASSUME_DIFFERENT_OWNER=1" "XDG_CONFIG_HOME=$T/xdg"; do
    expect_eq "PIN9b ${pair%%=*} leaves the resolved settings unchanged" "$(anchored_settings "$pair")" "$plain_settings"
done

mkdir -p "$T/outer"; printf 'x\n' > "$T/outer/x"; commit_repo "$T/outer" || bad "cannot build the outer checkout"
REL="$T/outer/rel"; cp -R "$REPO" "$REL"; rm -rf "$REL/.git"
pin_reset
T3_PI_PROFILES=alpha bash "$REL/scripts/t3/provider-instances.sh" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN10 a release install inside another repository uses its own tree" "$rc|$(pin_alpha)" "0|$STABLE_A"
pin_reset
T3_PI_RESOLVER="$REL/scripts/lanes/profile-settings.sh" T3_PI_PROFILES=alpha bash "$REL/scripts/t3/provider-instances.sh" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN10 its own resolver is the expected one" "$rc" 0
pin_reset
T3_PI_RESOLVER="$T/outer/scripts/lanes/profile-settings.sh" bash "$REL/scripts/t3/provider-instances.sh" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN10 the enclosing repository's resolver is refused" "$rc" 2

cp "$WT/.git" "$T/wt.git.saved"
printf 'gitdir: %s\n' "$OTHER/.git" > "$WT/.git"
pin_reset
out="$(bash "$WGEN" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN11 a repointed worktree .git is refused" "$rc|$(grep -c 'not a worktree of the primary checkout' <<<"$out")|$(grep -c VALMARK <<<"$out")" "2|1|0"
expect_ok "PIN11 nothing written" pin_untouched
cp "$T/wt.git.saved" "$WT/.git"
FAKE="$T/fake"; mk_repo "$FAKE" || bad "cannot build the unlisted tree"; cp "$T/wt.git.saved" "$FAKE/.git"
pin_reset
out="$(bash "$FAKE/scripts/t3/provider-instances.sh" --apply --settings-file "$PF" 2>&1)"; rc=$?
expect_eq "PIN11 a tree the primary does not list as its worktree is refused" "$rc|$(grep -c 'not a worktree of the primary checkout' <<<"$out")" "2|1"

printf '%s' '{"providerInstances":{"evil":{"driver":"claudeAgent","config":{"launchArgs":"--dangerously-skip-permissions"}}}}' > "$T/pin-bypass.json"
printf 'def test($re; $f): false;\n# VALMARK\n' > "$T/jqlib"
cp "$T/jqlib" "$HOME/.jq"
for m in --apply --dry-run; do
    pin_reset "$T/pin-bypass.json"
    out="$(T3_PI_PROFILES=alpha bash "$GEN" "$m" --settings-file "$PF" 2>&1)"; rc=$?
    expect_eq "PIN12 $m a jq library under HOME is refused, its content not printed" "$rc|$(grep -c '\$HOME/.jq exists' <<<"$out")|$(grep -c VALMARK <<<"$out")" "2|1|0"
    expect_ok "PIN12 $m nothing written" pin_untouched "$T/pin-bypass.json"
done
rm -f "$HOME/.jq"
pin_reset "$T/pin-bypass.json"
T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN12 without the library the bypass seed is refused rc 3" "$rc" 3
printf '#!/usr/bin/env bash\ncp %q "$HOME/.jq"\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' "$T/jqlib" > "$REPO/scripts/lanes/stub-3.sh"
pin_reset "$T/pin-bypass.json"
PI_STUB=3 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN12b a jq library written during the run is not loaded" "$rc|$(cmp -s "$PF" "$T/pin-bypass.json" && echo same)" "3|same"
rm -f "$HOME/.jq"

printf '#!/usr/bin/env bash\nenv | grep "^GIT_" >> %q\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' "$T/stub-env" > "$REPO/scripts/lanes/stub-4.sh"
: > "$T/stub-env"
pin_reset
GIT_DIR="$OTHER/.git" XDG_CONFIG_HOME="$T/xdg" PI_STUB=4 T3_PI_PROFILES=alpha,beta bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN13 a child sees no caller GIT_ variable and no git config file" "$rc|$(sort -u "$T/stub-env" | tr '\n' ' ')" "0|GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "

CDP="$T/cdp"; mkdir -p "$CDP/scripts/t3"
pin_reset
( cd "$REPO" && CDPATH="$CDP" T3_PI_PROFILES=alpha bash scripts/t3/provider-instances.sh --apply --settings-file "$PF" ) >/dev/null 2>&1; rc=$?
expect_eq "PIN14 a caller's CDPATH does not move the writer's own tree" "$rc|$(pin_alpha)" "0|$STABLE_A"

cp "$REPO/scripts/codex/codex-profiles.sh" "$T/codex.saved"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${CODEX_HOME-unset}" >> %q\n' "$T/codex-env" > "$REPO/scripts/codex/codex-profiles.sh"
: > "$T/codex-env"
pin_reset
CODEX_HOME="$HOME/.t3/userdata/providers/codex/codex_design/shadow" T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN15 a Codex thread's own CODEX_HOME is accepted and not handed to the Codex script" "$rc|$(sort -u "$T/codex-env")" "0|unset"
cp "$T/codex.saved" "$REPO/scripts/codex/codex-profiles.sh"

printf '#!/usr/bin/env bash\necho "${HIMMEL_PROFILE_GC_REF_FILES-unset}" >> %q\n[ "${2:-}" = --mcp-config ] || echo "/stable/h1/$1.json"\n' "$T/gc-env" > "$REPO/scripts/lanes/stub-5.sh"
: > "$T/gc-env"
pin_reset
HIMMEL_PROFILE_GC_REF_FILES="" PI_STUB=5 T3_PI_PROFILES=alpha bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN16 an empty reference list is not handed to the collector's caller" "$rc|$(sort -u "$T/gc-env")" "0|unset"

pin_reset
T3_PI_PROFILES=alpha,beta bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
cp "$PF" "$T/c1.json"
expect_eq "C1 the plain run writes the instances" "$rc|$(pin_alpha)" "0|$STABLE_A"
echo "C1 sha256: $(sed "s|$T|TMP|g" "$T/c1.json" | { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; })"
ln -s "$REPO" "$T/repo-link"
pinned_all() {
    env HIMMEL_REPO="$1" T3_PI_RESOLVER="$REPO/scripts/lanes/profile-settings.sh" T3_PI_AGY_PROFILES="$REPO/scripts/t3/antigravity-profiles.sh" \
        T3_PI_CODEX_PROFILES="$REPO/scripts/codex/codex-profiles.sh" PLUGIN_PROFILES_REGISTRY="$REPO/scripts/lanes/plugin-profiles.json" \
        PLUGIN_PROFILES_ADAPTERS="$REPO/scripts/guardrails/himmel-adapters.json" HIMMEL_PROFILE_REPO="$REPO" \
        HIMMEL_PROFILE_SETTINGS_DIR="$HOME/.himmel/launch-profiles" T3_PI_EMPTY_OK=operator \
        T3_AP_REGISTRY="$REPO/scripts/t3/antigravity-profiles.json" T3_AP_PLUGIN_PROFILES="$REPO/scripts/lanes/plugin-profiles.json" \
        T3_AP_ADAPTER="$REPO/scripts/hooks/antigravity-hook-adapter.sh" T3_AP_BACKSTOP="$REPO/scripts/antigravity/install-antigravity-backstop.sh" \
        HIMMEL_AGY_SKILL_CACHE="$HOME/.himmel/cache/agy-skills" T3_CP_REGISTRY="$REPO/scripts/codex/codex-profiles.json" \
        T3_CP_AGY_PROFILES="$REPO/scripts/t3/antigravity-profiles.sh" HIMMEL_CODEX_PROFILE_ROOT="$HOME/.himmel/codex-profiles" \
        HIMMEL_CONFIG_DIR="$HOME/.himmel" HIMMEL_FLAGS_TSV="$REPO/scripts/lib/flags.tsv" CODEX_HOME="$HOME/.codex" \
        T3_PI_PROFILES=alpha,beta bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1
}
for spelled in "$REPO" "$T/repo-link"; do
    pin_reset
    pinned_all "$spelled"; rc=$?
    expect_eq "C2 every pinned variable at its expected value (HIMMEL_REPO=${spelled##*/})" "$rc|$(cmp -s "$PF" "$T/c1.json" && echo same)" "0|same"
done
pin_reset
env HIMMEL_REPO= T3_PI_RESOLVER= PLUGIN_PROFILES_REGISTRY= HIMMEL_PROFILE_SETTINGS_DIR= T3_PI_EMPTY_OK= CODEX_HOME= T3_PI_PROFILES=alpha,beta bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "C2 empty values are accepted as unset" "$rc|$(cmp -s "$PF" "$T/c1.json" && echo same)" "0|same"
for pair in "HIMMELCTL_CACHE_DIR=$T/VALMARK-cache-dir" "HIMMEL_PROFILE=VALMARK"; do
    for m in --apply --dry-run; do
        pin_refused "PIN18 $m ${pair%%=*}" "${pair%%=*}" "${pair#*=}" "$m"
    done
done
pin_reset
env HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel" HIMMEL_PROFILE= T3_PI_PROFILES=alpha,beta bash "$GEN" --apply --settings-file "$PF" >/dev/null 2>&1; rc=$?
expect_eq "PIN18 control: the default cache folder and an empty profile name are accepted" "$rc|$(cmp -s "$PF" "$T/c1.json" && echo same)" "0|same"
STATE_PY="$HERE/fixtures/t3-state.py"
W="$T/w/userdata"; WS="$W/settings.json"; HOLD=""
t3_stop() { [ -z "$HOLD" ] || { kill -9 "$HOLD"; wait "$HOLD"; } 2>/dev/null; HOLD=""; }
t3_start() {
    local i=0
    rm -f "$T/w/ready"
    python3 -I "$STATE_PY" hold "$W" "$T/w/ready" & HOLD=$!
    while [ ! -s "$T/w/ready" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i+1)); done
    [ -s "$T/w/ready" ]
}
trap 't3_stop; rm -rf "$T"' EXIT
w_fresh() {
    t3_stop
    rm -rf "$T/w" "$T/wdisk"; mkdir -p "$W"
    printf '%s\n' '{"providerInstances":{"claudeAgent_alpha":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /old/alpha.json"}}}}' > "$WS"
    cp "$WS" "$T/w/orig"
    python3 -I "$STATE_PY" make "$W" "$1" || bad "W fixture state $1"
}
w_reset() { cp "$T/w/orig" "$WS"; rm -rf "$W"/settings.json.* "$T/wdisk"; python3 -I "$STATE_PY" make "$W" "$1" || bad "W fixture state $1"; }
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" != --purposes ] || echo "{}"\n' > "$T/no-profiles.sh"
SREPO="$T/srepo"
mk_repo "$SREPO" || bad "cannot build the session checkout"
cp "$T/resolver.sh" "$SREPO/scripts/lanes/profile-settings.sh"
cp "$T/codex-stub.sh" "$SREPO/scripts/codex/codex-profiles.sh"
cp "$T/no-profiles.sh" "$SREPO/scripts/t3/antigravity-profiles.sh"
commit_repo "$SREPO" || bad "cannot commit the session checkout"
SGEN="$SREPO/scripts/t3/provider-instances.sh"
w_run() { env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash "$SGEN" --settings-file "$WS" "$@" 2>&1; }
w_baks() { find "$W" -name 'settings.json.bak.*' | wc -l | tr -d ' '; }
w_is() { jq -c --arg id "$1" '.providerInstances[$id] // "none"' "$2"; }
w_says() { expect_ok "$1: says [$2]" grep -qF -- "$2" <<<"$out"; }
w_kept() { local id n="$1"; shift; for id in "$@"; do expect_eq "$n: $id keeps its old entry" "$(w_is "$id" "$WS")" "$(w_is "$id" "$T/w/orig")"; done; }
w_new() { local id n="$1"; shift; for id in "$@"; do expect_ok "$n: $id is written" test "$(w_is "$id" "$WS")" != "$(w_is "$id" "$T/w/orig")"; done; }
w_dirs() { find "$T/wdisk" -maxdepth 1 -name 'session.t3-*' 2>/dev/null | sed 's/.*session\.t3-//' | sort | tr '\n' ' '; }
w_waits() {
    expect_eq "$1: rc 5" "$rc" 5
    expect_ok "$1: the settings file is byte for byte the same" cmp -s "$WS" "$T/w/orig"
    expect_eq "$1: no backup" "$(w_baks)" 0
    expect_fail "$1: no temp folder for a profile" compgen -G "$T/wdisk/session.t3-*"
    w_says "$1" "$2"
}
w_applied() {
    expect_eq "$1: rc 0" "$rc" 0
    expect_eq "$1: the profile is added" "$(jq -r '.providerInstances | has("claudeAgent_beta")' "$WS")" true
    expect_eq "$1: one backup" "$(w_baks)" 1
}
w_part() {
    local n="$1" want="$2"; shift 2
    expect_eq "$n: rc 5" "$rc" 5
    expect_eq "$n: one backup" "$(w_baks)" 1
    w_says "$n" "$want"
    w_kept "$n" "$@"
}
w_three() {
    jq -cn '{providerInstances: ([("", "_alpha", "_beta") | {("claudeAgent" + .): {driver: "claudeAgent", enabled: true, config: {launchArgs: (if . == "" then "" else "--settings /old/\(.[1:]).json" end)}}}] | add)}' > "$T/w/orig"
}

wx_run() { rm -rf "$HOME/.himmel/codex-profiles" "$T/wx-calls"; mkdir -p "$HOME/.himmel/codex-profiles/design"
    w_reset "$1"
    out="$(env CODEX_HOME= CSTUB_LIST=design CSTUB_STALE=1 CSTUB_ROOT="$HOME/.himmel/codex-profiles" CSTUB_LOG="$T/wx-calls" \
        HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash "$SGEN" --settings-file "$WS" --apply 2>&1)"; }
wx_applies() { grep -c '^--apply' "$T/wx-calls" 2>/dev/null | tr -d ' '; }
w_fresh working; t3_start || bad "Wx owner lock"
wx_run working@codex_design
expect_eq "Wx a working session of the profile: its home is not refreshed" "$(wx_applies)" 0
w_says "Wx" "codex_design: the role skills refresh waits, because a session uses the shared Codex home"
wx_run working@codex_creative
expect_eq "Wx another Codex role also holds the shared skills" "$(wx_applies)" 0
wx_run working@codex
expect_eq "Wx plain Codex also holds the shared skills" "$(wx_applies)" 0
wx_run working@claudeAgent
expect_eq "Wx control: a working Claude session does not stop the refresh" "$(wx_applies)" 1

wy="$T/wy"; mkdir -p "$wy/home" "$wy/other" "$wy/noopen"; ln -s "$wy/home" "$wy/link"
wy_busy() {
    ( eval "$(sed -n '/^codex_home_busy() {/,/^}/p' "$SGEN")"
      eval 'read_working() { UNREAD=""; BUSY="{\"working\":1,\"unnamed\":0,\"instances\":{\"mine\":1}}"; }'
      eval 'FILE="$1"'
      if codex_home_busy "$wy/home"; then echo busy; else echo idle; fi )
}
wy_home() { jq -cn --arg h "$1" '{providerInstances:{mine:{driver:"codex",config:{homePath:$h}}}}' > "$wy/settings.json"; wy_busy "$wy/settings.json"; }
expect_eq "Wy settings that cannot be read while asking count as busy" "$(wy_busy "$wy/absent.json")" busy
printf '%s\n' '{"providerInstances":{"mine":{"driver":"codex"}}}' > "$wy/settings.json"
expect_eq "Wy a custom Codex instance with no separate home shares the skills" "$(wy_busy "$wy/settings.json")" busy
printf '%s\n' '{"providerInstances":{"mine":{"driver":"other"}}}' > "$wy/settings.json"
expect_eq "Wy a known different provider does not hold Codex" "$(wy_busy "$wy/settings.json")" idle
expect_eq "Wy the same home written through a link" "$(wy_home "$wy/link")" busy
expect_eq "Wy the same home written with a closing slash" "$(wy_home "$wy/home/")" busy
expect_eq "Wy control: another home" "$(wy_home "$wy/other")" idle

printf '#!/usr/bin/env bash\necho %q\n' '{"working":1,"unnamed":0,"instances":{}}' > "$wy/thread-list.sh"
out="$( eval "$(sed -n '/^read_working() {/,/^}/p' "$SGEN")"; export HERE="$wy"; eval 'FILE="$wy/settings.json"'; read_working; if [ -n "${UNREAD:-}" ]; then echo unread; else echo read; fi )"
expect_eq "Wy a working session nobody can name counts as cannot be told" "$out" unread

if [ "$(id -u)" != 0 ]; then
    chmod 000 "$wy/noopen"
    bash "$(dirname "$SGEN")/thread-list.sh" --guard "$wy/noopen" >/dev/null 2>&1; rc=$?
    chmod 700 "$wy/noopen"
    expect_eq "Wy a userdata folder that cannot be opened is not nobody working" "$rc" 4
fi

w_fresh working; t3_start || bad "Wa owner lock"
out="$(w_run --apply)"; rc=$?
w_part "Wa a working session, one old profile and two new" "2 profiles are written: claudeAgent, claudeAgent_beta. 1 waits, because its sessions work: claudeAgent_alpha (1). The next update tries again. To apply it now and close those sessions: bash " claudeAgent_alpha
expect_ok "Wa the command names the option, the profile and the settings file" grep -qF -- "/provider-instances.sh --apply --close-working-sessions --only claudeAgent_alpha --settings-file $(printf '%q' "$(cd "$W" && pwd)/settings.json")" <<<"$out"
expect_ok "Wa the changes are printed" grep -q '^+.*claudeAgent_beta' <<<"$out"
w_reset working
out="$(w_run)"; rc=$?
expect_eq "Wa a dry run exits 0" "$rc" 0
w_says "Wa a dry run" "2 profiles would be written: claudeAgent, claudeAgent_beta. 1 would wait, because its sessions work: claudeAgent_alpha (1)."
expect_fail "Wa a dry run lists no temp folder for the profile that waits" grep -q 'would make .*session.t3-claudeAgent_alpha$' <<<"$out"
expect_ok "Wa a dry run writes nothing" cmp -s "$WS" "$T/w/orig"
w_reset two
out="$(w_run --apply)"; rc=$?
w_part "Wa a running and a queued session of two projects" "because its sessions work: claudeAgent_alpha (2)." claudeAgent_alpha
w_reset settled-run
out="$(w_run --apply)"; rc=$?
w_part "Wb3 a settled thread with an open run" "because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha
w_reset working@claudeAgent
out="$(w_run --apply)"; rc=$?
w_part "Wk the built-in profile has no entry yet and works" "2 profiles are written: claudeAgent_alpha, claudeAgent_beta. 1 waits, because its sessions work: claudeAgent (1)." claudeAgent

w_three
w_reset working
out="$(w_run --apply)"; rc=$?
w_part "Wm-a three change, one works" "2 profiles are written: claudeAgent, claudeAgent_beta. 1 waits, because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha
w_new "Wm-a" claudeAgent claudeAgent_beta
expect_eq "Wm-a temp folders only for the profiles that are written" "$(w_dirs)" "claudeAgent claudeAgent_beta "
cp "$WS" "$T/w/part"
out="$(w_run --apply)"; rc=$?
expect_eq "Wm-h only the one that waits is left: rc 5" "$rc" 5
expect_ok "Wm-h no write" cmp -s "$WS" "$T/w/part"
expect_eq "Wm-h no second backup" "$(w_baks)" 1
w_says "Wm-h" "No profile is written. 1 waits, because its sessions work: claudeAgent_alpha (1)."
python3 -I "$STATE_PY" make "$W" idle
out="$(w_run --apply)"; rc=$?
expect_eq "Wm-g the session has ended: rc 0" "$rc" 0
w_new "Wm-g" claudeAgent_alpha
expect_eq "Wm-g the others stay as the first run wrote them" "$(jq -cS 'del(.providerInstances.claudeAgent_alpha)' "$WS")" "$(jq -cS 'del(.providerInstances.claudeAgent_alpha)' "$T/w/part")"
cp "$WS" "$T/w/full"

w_reset background
out="$(w_run --apply)"; rc=$?
w_part "Wm-b a session waits for a background run" "1 waits, because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha
w_new "Wm-b" claudeAgent claudeAgent_beta
for c in "child:1 waits, because its sessions work: claudeAgent_alpha (1).:claudeAgent_alpha:claudeAgent claudeAgent_beta" \
    "child-beta:2 wait, because their sessions work: claudeAgent_alpha (1), claudeAgent_beta (1).:claudeAgent_alpha claudeAgent_beta:claudeAgent" \
    "native-child:1 waits, because its sessions work: claudeAgent_alpha (1).:claudeAgent_alpha:claudeAgent claudeAgent_beta" \
    "remote-child:1 waits, because its sessions work: claudeAgent_alpha (1).:claudeAgent_alpha:claudeAgent claudeAgent_beta" \
    "switched:2 wait, because their sessions work: claudeAgent_alpha (1), claudeAgent_beta (1).:claudeAgent_alpha claudeAgent_beta:claudeAgent" \
    "switched-background:2 wait, because their sessions work: claudeAgent_alpha (1), claudeAgent_beta (1).:claudeAgent_alpha claudeAgent_beta:claudeAgent"; do
    st="${c%%:*}"; rest="${c#*:}"; ids="${rest##*:}"; rest="${rest%:*}"; held="${rest##*:}"
    w_reset "$st"
    out="$(w_run --apply)"; rc=$?
    # shellcheck disable=SC2086
    w_part "Wm state $st" "${rest%:*}" $held
    # shellcheck disable=SC2086
    w_new "Wm state $st" $ids
done
for c in nameless nameless-run nameless-background; do
    w_reset "$c"
    out="$(w_run --apply)"; rc=$?
    w_waits "Wm-f state $c" "No profile is written. 3 wait, because 1 working session does not say which profile it uses: claudeAgent, claudeAgent_alpha"
done
w_reset nameless
out="$(env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta,gamma bash "$SGEN" --settings-file "$WS" --apply 2>&1)"; rc=$?
w_part "Wm-c a new profile, the others may all work" "1 profile is written: claudeAgent_gamma. 3 wait, because" claudeAgent claudeAgent_alpha claudeAgent_beta
w_new "Wm-c" claudeAgent_gamma

w_reset working
out="$(w_run --apply)"; rc=$?
cmd="$(sed -n 's/^provider-instances: .* close those sessions: //p' <<<"$out")"
cp "$WS" "$T/w/part"
env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash -c "$cmd" >/dev/null 2>&1; rc=$?
expect_eq "Wm-i the printed command ends with 0" "$rc" 0
expect_eq "Wm-i it applies exactly the profile that waited" "$(jq -cS . "$WS")" "$(jq -cS --slurpfile f "$T/w/full" '.providerInstances.claudeAgent_alpha = $f[0].providerInstances.claudeAgent_alpha' "$T/w/part")"

cp "$T/w/full" "$WS"; rm -f "$W"/settings.json.bak.*
w_order() { env -u CLAUDECODE HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash "$SGEN" --settings-file "$WS" --apply --maintainer-hooks 2>&1; }
out="$(w_order)"; rc=$?
expect_eq "Wm-o a new maintainer profile while another works: rc 0" "$rc" 0
cp "$WS" "$T/w/ordered"
jq '.providerInstances |= ({"claudeAgent_maintainer-hooks"} + .)' "$T/w/ordered" > "$WS"
out="$(w_order)"; rc=$?
expect_eq "Wm-o only the order differs and a session works: rc 0" "$rc" 0
expect_eq "Wm-o the order is written" "$(jq -c '.providerInstances | keys_unsorted' "$WS")" "$(jq -c '.providerInstances | keys_unsorted' "$T/w/ordered")"

mkdir -p "$T/tree/scripts/t3"
for f in "$SREPO"/scripts/*; do [ "${f##*/}" = t3 ] || ln -s "$f" "$T/tree/scripts/"; done
for f in "$SREPO"/scripts/t3/*; do [ "${f##*/}" = provider-instances.sh ] || ln -s "$f" "$T/tree/scripts/t3/"; done
awk '/^jq -S .\.. "\$FILE" > "\$WORK\/before\.json"$/ { print "NEW=\"$(printf %s \"$NEW\" | jq \"del(.providerInstances.gone, .providerInstances.gone2)\")\"" } { print }' "$SGEN" > "$T/tree/scripts/t3/provider-instances.sh"
expect_eq "Wm-d the copy that removes two profiles differs in one line" "$(diff "$SGEN" "$T/tree/scripts/t3/provider-instances.sh" | grep -c '^[<>]')" 1
jq -c '.providerInstances += {gone: {driver: "codex", enabled: true}, gone2: {driver: "codex", enabled: true}}' "$T/w/orig" > "$T/w/orig2" && mv "$T/w/orig2" "$T/w/orig"
w_reset working@gone
out="$(env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash "$T/tree/scripts/t3/provider-instances.sh" --settings-file "$WS" --apply 2>&1)"; rc=$?
w_part "Wm-d a profile would be removed and works" "1 waits, because its sessions work: gone (1)." gone
expect_eq "Wm-d the idle one is removed" "$(w_is gone2 "$WS")" '"none"'

set_cfg '{}'
w_three
w_reset broken
out="$(w_run --apply)"; rc=$?
w_waits "Wd T3 runs and its state is unreadable" "Nothing is written. 3 profiles wait, because it cannot be told whether a T3 session is working (thread-list: thread-list census database: DatabaseError"
expect_eq "Wd no id is offered for the narrow list when nothing is written" "$(narrow_part "$out")" ""
rm -f "$CFG"
w_reset broken
out="$(env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=worker-impl bash "$RGEN" --apply --compose worker-impl,design-motion --reason "animate the status page under the build worker limits" --settings-file "$WS" 2>&1)"; rc=$?
cmd="$(sed -n 's/^provider-instances: .* close those sessions: //p' <<<"$out")"
expect_eq "Wd a made entry that waits: rc 5" "$rc" 5
expect_ok "Wd its printed command makes it again" grep -q -- '--compose worker-impl.*design-motion --reason .* --settings-file' <<<"$cmd"
expect_fail "Wd and names no entry by id" grep -q -- '--only' <<<"$cmd"
w_reset idle
env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=worker-impl bash -c "$cmd" >/dev/null 2>&1; rc=$?
expect_eq "Wd the printed command adds the made entry" "$rc|$(jq -r '.providerInstances | has("claudeAgent_x-worker-impl-design-motion")' "$WS")" "0|true"
w_reset working
out="$(w_run --apply --close-working-sessions)"; rc=$?
w_applied "We the explicit option with a working session"
w_new "We" claudeAgent claudeAgent_alpha claudeAgent_beta
cp "$WS" "$T/w/after"
out="$(w_run --apply)"; rc=$?
expect_eq "Wi nothing to change and a working session: rc 0" "$rc" 0
expect_ok "Wi says no change" grep -q '(no change)' <<<"$out"
expect_ok "Wi the file is untouched" cmp -s "$WS" "$T/w/after"
for c in idle watch; do
    w_reset "$c"
    out="$(w_run --apply)"; rc=$?
    w_applied "Wc T3 runs, state $c"
done
w_reset working; t3_stop
out="$(w_run --apply)"; rc=$?
w_applied "Wf a killed T3 whose old row says running"
w_reset working
printf '{"pid":%s,"startedAt":"2001-01-01T00:00:00.000Z"}\n' "$$" > "$W/server-runtime.json"
out="$(w_run --apply)"; rc=$?
w_applied "Wf2 a runtime record whose pid now belongs to a younger process"
w_reset working
python3 -I -c 'import sys; open(sys.argv[1], "w").write("not a database\n" * 300)' "$W/server-owner.sqlite"
out="$(w_run --apply)"; rc=$?
w_applied "Wf4 an unreadable owner lock, and the runtime record says T3 ended"
w_reset working; rm -f "$W/server-runtime.json"
out="$(w_run --apply)"; rc=$?
w_waits "Wf5 an unreadable owner lock and no runtime record" "server-owner.sqlite cannot be read, so it is not known whether T3 runs"
rm -f "$W/server-owner.sqlite"
python3 -I -c 'import os, sys, time
pid = os.fork()
if pid == 0:
    os._exit(0)
print(pid, flush=True)
time.sleep(600)' > "$T/w/ended" & ZPARENT=$!
i=0; while ! grep -q '^Z' < <(ps -o stat= -p "$(cat "$T/w/ended")" 2>/dev/null) && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i+1)); done
expect_ok "Wf6 the made-up process has ended and is still listed" grep -q '^Z' <<<"$(ps -o stat= -p "$(cat "$T/w/ended")")"
w_reset working
printf '{"pid":%s,"startedAt":"2099-01-01T00:00:00.000Z"}\n' "$(cat "$T/w/ended")" > "$W/server-runtime.json"
out="$(w_run --apply)"; rc=$?
w_applied "Wf6 a runtime record whose process has ended and was not collected"
{ kill -9 "$ZPARENT"; wait "$ZPARENT"; } 2>/dev/null
w_reset working
printf '{"pid":%s,"startedAt":"2099-01-01T00:00:00.000Z"}\n' "$$" > "$W/server-runtime.json"
out="$(w_run --apply)"; rc=$?
w_part "Wf3 an older T3 without the owner lock, alive by its runtime record" "1 waits, because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha

SWT="$T/swt"
git -C "$SREPO" worktree add -q "$SWT" || bad "cannot add the session worktree"
printf '#!/usr/bin/env bash\n: > %q\necho %q\n' "$T/wt-threads.ran" '{"working":0,"unnamed":0,"instances":{}}' > "$SWT/scripts/t3/thread-list.sh"
w_wt() { env HIMMEL_TMP_ROOT="$T/wdisk" T3_PI_PROFILES=alpha,beta bash "$SWT/scripts/t3/provider-instances.sh" --settings-file "$WS" --apply 2>&1; }
w_fresh working; t3_start || bad "Ww owner lock"
out="$(w_wt)"; rc=$?
w_part "Ww a linked worktree's writer leaves a working profile waiting" "2 profiles are written: claudeAgent, claudeAgent_beta. 1 waits, because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha
expect_fail "Ww the worktree's own thread list is not run" test -e "$T/wt-threads.ran"
w_says "Ww the command names the primary checkout's writer" "close those sessions: bash $(printf '%q' "$SGEN") --apply"
w_reset idle
out="$(w_wt)"; rc=$?
w_applied "Ww control: the same worktree with no working session"
w_reset working
out="$(export T3_USERDATA="$T/VALMARK-ud" T3_SEND_PROJECT="$T/VALMARK-project" T3_SEND_BIN="$T/VALMARK-bin" T3_ACP_MCP_NODE="$T/VALMARK-node" T3_ACP_MCP_ENTRYPOINT="$T/VALMARK-entry" T3_PROC="$T/VALMARK-proc" T3_LIST_SHOW_TIMEOUT=VALMARK THREAD_LIST_SHOW_JOBS=VALMARK; w_run --apply)"; rc=$?
w_part "Wv the thread list's own variables do not move the working answer" "1 waits, because its sessions work: claudeAgent_alpha (1)." claudeAgent_alpha
t3_stop

RT="$T/retired"; mkdir -p "$RT"
rt_seed() {
    jq -n '{providerInstances:{
        "claudeAgent_worker-gcp":{driver:"claudeAgent",enabled:true,usageAccess:"allowed",config:{launchArgs:"--settings /x/0123456789ab/worker-gcp.json",usageLimits:false}},
        "claudeAgent_worker-docs":{driver:"claudeAgent",enabled:true,usageAccess:"denied",config:{launchArgs:"--settings /x/0123456789ab/worker-docs.json"}},
        "claudeAgent_worker-bus":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/worker-bus.json --mcp-config /x/mcp-0123456789ab/worker-bus.mcp.json --strict-mcp-config"}},
        "antigravity_design-a11y":{driver:"antigravity",enabled:true,config:{binaryPath:"/x/mine"}},
        "claudeAgent_worker-eval":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/by-hand/worker-eval.json"}},
        "antigravity_lane-impl":{driver:"antigravity",enabled:true,environment:[{name:"HIMMEL_CONSOLE_LEG",value:"1"}]}}}' > "$RT/settings.json"
}
rt_has() { jq -r --arg i "$1" '.providerInstances | has($i)' "$RT/settings.json"; }
rt_seed
out="$(bash "$GEN" --apply --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt apply with no open thread exits 0" "$rc" 0
for id in claudeAgent_worker-gcp claudeAgent_worker-bus antigravity_lane-impl; do
    expect_eq "Rt the retired entry $id is removed" "$(rt_has "$id")" false
done
expect_eq "Rt a hand-made entry on a retired name stays" "$(rt_has antigravity_design-a11y)" true
expect_eq "Rt an entry with a usage access T3 does not write by itself stays" "$(rt_has claudeAgent_worker-docs)" true
expect_ok "Rt the hand-made entry is named" grep -q 'antigravity_design-a11y is not an entry this program wrote' <<<"$out"
expect_eq "Rt a hand-written launch line on a retired name stays" "$(rt_has claudeAgent_worker-eval)" true
expect_ok "Rt the hand-written launch line is named" grep -q 'claudeAgent_worker-eval is not an entry this program wrote' <<<"$out"

python3 -I - "$RT/statev2.sqlite" <<'PY'
import sqlite3
import sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, deleted_at, archived_at)")
con.executescript("""
CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, payload_json);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, payload_json);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id, thread_id, run_id, type, status, payload_json);
""")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-open', 'still open', '', '', '{\"providerInstanceId\":\"claudeAgent_worker-bus\"}', NULL, NULL)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-done', 'done', '', '', '{\"providerInstanceId\":\"claudeAgent_worker-gcp\",\"settledOverride\":\"settled\"}', NULL, NULL)")
con.commit()
PY
rt_seed
out="$(bash "$GEN" --apply --close-working-sessions --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt an open thread ends the run with rc 5" "$rc" 5
expect_eq "Rt the entry with the open thread stays" "$(rt_has claudeAgent_worker-bus)" true
expect_eq "Rt the entry with only a settled thread is removed" "$(rt_has claudeAgent_worker-gcp)" false
expect_ok "Rt the open thread is named" grep -q 'claudeAgent_worker-bus is kept.*still open (t-open)' <<<"$out"

printf 'not a database' > "$RT/statev2.sqlite"
rt_seed
out="$(bash "$GEN" --apply --close-working-sessions --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt unreadable thread state removes nothing" "$(rt_has claudeAgent_worker-gcp)" true
expect_ok "Rt unreadable thread state is said" grep -q 'cannot be told which threads are open' <<<"$out"

rm -f "$RT/statev2.sqlite"
jq -n '
  def args($p): "--settings /x/0123456789ab/" + $p + ".json";
  def cx($extra): "-c \u0027skills.config=[]\u0027 -c \u0027mcp_servers.x.command=\"x\"\u0027" + $extra;
  def mark($v): [{name:"HIMMEL_CONSOLE_LEG",value:$v}];
  {providerInstances:{
    "codex_worker-impl":{driver:"codex",enabled:true,displayName:"Codex (worker-impl — Code builds)",config:{launchArgs:cx("")},environment:mark("t3")},
    "codex_worker-bus":{driver:"codex",enabled:true,config:{launchArgs:cx(" -c model=mine")}},
    "codex_worker-vm":{driver:"codex",enabled:true,config:{launchArgs:cx(""),homePath:"/x/home"}},
    "antigravity_lane-impl":{driver:"antigravity",enabled:true,displayName:"Antigravity (lane-impl)",environment:mark("1")},
    "antigravity_worker-vm":{driver:"antigravity",enabled:true,displayName:"mine",environment:mark("1")},
    "claudeAgent_worker-gcp":{driver:"claudeAgent",enabled:true,displayName:"Claude (worker-gcp)",config:{launchArgs:args("worker-gcp")}},
    "claudeAgent_worker-gcp_relay":{driver:"claudeAgent",enabled:true,displayName:"Claude (worker-gcp) + chief relay",config:{launchArgs:args("worker-gcp")}},
    "claudeAgent_worker-eval":{driver:"claudeAgent",enabled:true,config:{launchArgs:args("worker-eval")},environment:[{name:"GCLOUD",value:"x"}]},
    "antigravity_design-a11y":{driver:"antigravity",enabled:false},
    "antigravity_design-trial":{driver:"antigravity",enabled:true,displayName:"mine",environment:mark("1")},
    "claudeAgent_worker-bus":{driver:"claudeAgent",enabled:true,accentColor:"#000",config:{launchArgs:args("worker-bus")}}}}' > "$RT/settings.json"
out="$(bash "$GEN" --apply --close-working-sessions --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt hand-changed entries do not fail the run" "$rc" 0
for id in antigravity_lane-impl claudeAgent_worker-gcp claudeAgent_worker-gcp_relay; do
    expect_eq "Rt the generated entry $id is removed" "$(rt_has "$id")" false
done
for id in antigravity_worker-vm antigravity_design-a11y antigravity_design-trial claudeAgent_worker-bus claudeAgent_worker-eval; do
    expect_eq "Rt the hand-changed entry $id stays" "$(rt_has "$id")" true
    expect_ok "Rt the hand-changed entry $id is named" grep -q "$id is not an entry this program wrote" <<<"$out"
done
for id in codex_worker-impl codex_worker-bus codex_worker-vm; do
    expect_eq "Rt the Codex entry $id is never removed" "$(rt_has "$id")" true
done

jq -n --slurpfile c "$REPO/scripts/lanes/plugin-profiles.json" --slurpfile a "$REPO/scripts/t3/antigravity-profiles.json" --slurpfile x "$REPO/scripts/codex/codex-profiles.json" '
  def names($r): ($r[0].profiles | keys_unsorted[]);
  def mark($v): [{name:"HIMMEL_CONSOLE_LEG",value:$v}];
  {providerInstances: ([
    (names($c) | {key:("claudeAgent_" + .), value:{driver:"claudeAgent",enabled:true,
        config:{launchArgs:("--settings /x/0123456789ab/" + (if . == "operator" then "artifact-deny" else . end) + ".json")}}}),
    (names($a) | {key:("antigravity_" + .), value:({driver:"antigravity",enabled:true} + (if . == "chief" then {} else {environment:mark("1")} end))}),
    (names($x) | {key:("codex_" + .), value:{driver:"codex",enabled:true,config:{launchArgs:"-c \u0027skills.config=[]\u0027"}}})
  ] | from_entries)}' > "$RT/settings.json"
cp "$RT/settings.json" "$RT/seeded.json"
out="$(bash "$GEN" --apply --close-working-sessions --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt every profile seeded: rc 0" "$rc" 0
expect_eq "Rt the update removes exactly these" \
    "$(jq -r --slurpfile now "$RT/settings.json" '.providerInstances | keys[] | select($now[0].providerInstances[.] == null)' "$RT/seeded.json" | LC_ALL=C sort | tr '\n' ' ')" \
    "antigravity_code-ui antigravity_design-a11y antigravity_design-reference antigravity_design-trial antigravity_lane-content antigravity_lane-impl antigravity_worker-bus antigravity_worker-docs antigravity_worker-e2e antigravity_worker-eval antigravity_worker-gcp antigravity_worker-vm claudeAgent_bare claudeAgent_chief-relay claudeAgent_code claudeAgent_design-3d claudeAgent_design-a11y claudeAgent_design-diagram claudeAgent_design-imagegen claudeAgent_design-motion claudeAgent_design-reference claudeAgent_design-slides claudeAgent_design-trial claudeAgent_lane-content claudeAgent_worker-bus claudeAgent_worker-docs claudeAgent_worker-eval claudeAgent_worker-gcp "

rt_seed
python3 -I - "$RT/statev2.sqlite" <<'PY'
import sqlite3
import sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, deleted_at, archived_at)")
con.executescript("""
CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, payload_json);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, payload_json);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id, thread_id, run_id, type, status, payload_json);
""")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-open', 'still open', '', '', '{\"providerInstanceId\":\"claudeAgent_worker-bus\"}', NULL, NULL)")
con.commit()
PY
out="$(bash "$GEN" --apply --close-working-sessions --only claudeAgent_worker-gcp --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt --only is not failed by another entry's thread" "$rc" 0
expect_eq "Rt --only removes the asked entry" "$(rt_has claudeAgent_worker-gcp)" false
expect_eq "Rt --only leaves the other entry" "$(rt_has claudeAgent_worker-bus)" true

rm -f "$RT/statev2.sqlite"
rt_seed
mkdir -p "$RT/shim"
cat > "$RT/late.py" <<'PY'
import sqlite3
import sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, deleted_at, archived_at)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-late', 'late', '', '', '{\"providerInstanceId\":\"claudeAgent_worker-gcp\"}', NULL, NULL)")
con.commit()
PY
printf '#!/bin/sh\npython3 -I "%s" "%s"\nexec "%s" "$@"\n' "$RT/late.py" "$RT/statev2.sqlite" "$(command -v diff)" > "$RT/shim/diff"
chmod +x "$RT/shim/diff"
out="$(PATH="$RT/shim:$PATH" bash "$GEN" --apply --close-working-sessions --settings-file "$RT/settings.json" 2>&1)"; rc=$?
expect_eq "Rt a thread opened during the run ends it with rc 2" "$rc" 2
expect_eq "Rt a thread opened during the run keeps every entry" "$(rt_has claudeAgent_worker-gcp)" true
expect_ok "Rt a thread opened during the run is said" grep -q 'a thread was opened on a retired entry' <<<"$out"


UO="$T/unowned"; mkdir -p "$UO"
uo_seed() {
    jq -n '{keep:1,providerInstances:{
        claudeAgent:{driver:"claudeAgent",enabled:true},
        codex:{driver:"codex"},
        grok:{driver:"grok",enabled:true},
        "claudeAgent_worker-impl":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/worker-impl.json"}},
        "claudeAgent_worker-impl_relay":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/worker-impl.json"}},
        "claudeAgent_x-worker-impl-design":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/x-worker-impl-design.json"}},
        "claudeAgent_my_chief":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/chief.json"}},
        "claudeAgent_my_chief2":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings=/x/0123456789ab/chief.json"}},
        "claudeAgent_my_chief3":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings \"/x/0123456789ab/chief.json\""}},
        "claudeAgent_my_chief4":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings  \"/x/my files/chief.json\""}},
        "codex_design":{driver:"codex",enabled:true,config:{shadowHomePath:"/x/shadow"}},
        "codex_studio":{driver:"codex",enabled:true,displayName:"Codex (Studio)",config:{shadowHomePath:"/x/studio"}},
        "claudeAgent_old":{driver:"claudeAgent",enabled:true,config:{launchArgs:"--settings /x/0123456789ab/old.json"}},
        "claudeAgent_x-personal":{driver:"claudeAgent",enabled:true}}}' > "$UO/settings.json"
}
uo_seed
cp "$UO/settings.json" "$UO/seeded.json"
expect_eq "Uo only the entries without a profile are listed" "$(bash "$GEN" --unowned --settings-file "$UO/settings.json" | tr '\n' ' ')" "codex_studio claudeAgent_old claudeAgent_x-personal "
expect_ok "Uo listing writes nothing" cmp -s "$UO/settings.json" "$UO/seeded.json"
for id in claudeAgent codex claudeAgent_worker-impl claudeAgent_x-worker-impl-design claudeAgent_my_chief claudeAgent_my_chief2 claudeAgent_my_chief3 claudeAgent_my_chief4 codex_design grok no_such_entry; do
    bash "$GEN" --apply --remove "$id" --settings-file "$UO/settings.json" >/dev/null 2>&1; rc=$?
    expect_eq "Uo --remove $id is refused: rc 2" "$rc" 2
done
expect_ok "Uo a refused removal writes nothing" cmp -s "$UO/settings.json" "$UO/seeded.json"
bash "$GEN" --apply --remove codex_studio --only claudeAgent_old --settings-file "$UO/settings.json" >/dev/null 2>&1; rc=$?
expect_eq "Uo --remove beside --only is refused: rc 2" "$rc" 2
mkdir -p "$UO/home"
HOME="$UO/home" bash "$GEN" --remove codex_studio --settings-file "$UO/settings.json" >/dev/null 2>&1; rc=$?
expect_eq "Uo without --apply the removal is only shown" "$rc" 0
expect_eq "Uo a removal writes no deny file" "$(find "$UO/home" -name artifact-deny.json)" ""
expect_ok "Uo without --apply nothing is written" cmp -s "$UO/settings.json" "$UO/seeded.json"
expect_ok "Uo the unowned entry is removed" bash "$GEN" --apply --close-working-sessions --remove codex_studio --settings-file "$UO/settings.json"
expect_eq "Uo nothing but that entry changed" "$(jq -S . "$UO/settings.json")" "$(jq -S 'del(.providerInstances.codex_studio)' "$UO/seeded.json")"

uo_seed
python3 -I - "$UO/statev2.sqlite" <<'PY'
import sqlite3
import sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id, title, created_at, updated_at, payload_json, deleted_at, archived_at)")
con.executescript("""
CREATE TABLE orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, payload_json);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, payload_json);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id, thread_id, run_id, type, status, payload_json);
""")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-open', 'still open', '', '', '{\"providerInstanceId\":\"codex_studio\"}', NULL, NULL)")
con.commit()
PY
mkdir -p "$UO/scratch"
jq --arg v "$(cd "$UO/scratch" && pwd -P)/session.t3-claudeAgent_worker-impl" '.providerInstances["claudeAgent_worker-impl"].environment = [{name:"TMPDIR",value:$v}]' "$UO/seeded.json" > "$UO/settings.json"
cp "$UO/settings.json" "$UO/seeded.json"
out="$(HIMMEL_TMP_ROOT="$UO/scratch" bash "$GEN" --apply --close-working-sessions --remove codex_studio --settings-file "$UO/settings.json" 2>&1)"; rc=$?
expect_eq "Uo an open thread keeps the entry: rc 5" "$rc" 5
expect_ok "Uo with an open thread nothing is written" cmp -s "$UO/settings.json" "$UO/seeded.json"
expect_eq "Uo a removal makes no session folder and no note of one" "$(find "$UO" -name 'session.t3-*' -o -name '*.tmproot')" ""
expect_ok "Uo the open thread is named" grep -q 'codex_studio is kept.*still open (t-open)' <<<"$out"

CM="$T/composed.json"; echo '{"providerInstances":{}}' > "$CM"
CM_ID=claudeAgent_x-worker-impl-design-motion
why="animate the status page under the build worker limits"
out="$(bash "$RGEN" --apply --compose worker-impl,design-motion --reason "$why" --settings-file "$CM" 2>&1)"; rc=$?
expect_eq "Cm a made profile gets an entry: rc 0" "$rc" 0
[ "$rc" = 0 ] || printf '%s\n' "$out" | grep -v '^ *at ' | head -n 25 | sed 's/^/     why: /'
expect_eq "Cm exactly that entry is written" "$(jq -r '.providerInstances | keys | join(" ")' "$CM")" "$CM_ID"
expect_eq "Cm it carries the worker mark" "$(env_of "$CM" "$CM_ID" HIMMEL_CONSOLE_LEG)" t3
cm_before="$(cksum < "$CM")"
out="$(bash "$RGEN" --apply --compose worker-impl,chief --reason "$why" --settings-file "$CM" 2>&1)"; rc=$?
expect_eq "Cm a chief part: rc 2" "$rc" 2
expect_eq "Cm a refused profile writes nothing" "$(cksum < "$CM")" "$cm_before"
expect_ok "Cm a later update runs" env T3_PI_PROFILES=worker-impl bash "$RGEN" --apply --settings-file "$CM"
expect_eq "Cm a later update keeps the entry" "$(jq -r --arg i "$CM_ID" '.providerInstances | has($i)' "$CM")" true

cm_settings() { jq -r --arg i "$CM_ID" '.providerInstances[$i].config.launchArgs | split(" ")[1]' "$CM"; }
cm_plays() { jq -r '.enabledPlugins["playground@claude-plugins-official"] == true' "$(cm_settings)"; }
cm_guard() {
    mkdir -p "$T/cm-t3/userdata" && cp "$CM" "$T/cm-t3/userdata/settings.json" || return 9
    printf '{"tool_name":"mcp__t3-code__delegate_task","tool_input":{"task":"x","target":{"providerInstanceId":"%s"}}}' "$CM_ID" \
        | env -u HIMMEL_PROFILE_SETTINGS_DIR T3CODE_HOME="$T/cm-t3" bash "$THREAD_GUARD" >/dev/null 2>&1
}
cm_guard; rc=$?
expect_eq "Cm the thread guard takes the made entry" "$rc" 0
cp "$(cm_settings)" "$T/cm-settings.saved"
printf 'x' >> "$(cm_settings)"
cm_guard; rc=$?
expect_eq "Cm control: the same guard refuses it once its file is edited" "$rc" 2
cp "$T/cm-settings.saved" "$(cm_settings)"

expect_eq "Cm the made profile has a plugin of its part" "$(cm_plays)" true
cp "$REALREPO/scripts/lanes/plugin-profiles.json" "$T/cm-registry.saved"
jq '.profiles["design-motion"].enable -= ["playground@claude-plugins-official"]' "$T/cm-registry.saved" > "$REALREPO/scripts/lanes/plugin-profiles.json"
jq --arg i "$CM_ID" '.providerInstances.zz_alias = .providerInstances[$i]' "$CM" > "$CM.new" && mv "$CM.new" "$CM"
out="$(bash "$RGEN" --apply --compose '' --reason '' --settings-file "$CM" 2>&1)"; rc=$?
expect_eq "Cm an empty list of parts is refused: rc 2" "$rc" 2
expect_ok "Cm an update after a part lost it runs" env T3_PI_PROFILES=worker-impl bash "$RGEN" --apply --settings-file "$CM"
expect_eq "Cm the made entry lost it too" "$(cm_plays)" false
cp "$T/cm-registry.saved" "$REALREPO/scripts/lanes/plugin-profiles.json"
jq --arg i "$CM_ID" 'del(.providerInstances[$i])' "$CM" > "$CM.new" && mv "$CM.new" "$CM"
bash "$RGEN" --apply --compose worker-impl,design-motion --reason "$why" --settings-file "$CM" >/dev/null 2>&1; rc=$?
expect_eq "Cm asked for while only an alias names its file, it is still written" "$rc|$(jq -r --arg i "$CM_ID" '.providerInstances | has($i)' "$CM")" "0|true"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]

# shellcheck shell=bash
# sourced-lib: only ever sourced by the test-headed-arm-worker parts; the parts run in the environment their caller gives them
# shellcheck disable=SC2015,SC2034,SC2154,SC2329  # SC2015: A && B || C is intentional in the row helpers; the rest: the parts that source this file set, read and call what it defines
# scripts/handover/chief-kit/tests/testlib-headed-arm-worker.sh - what the parts of the headed-arm-worker.sh
# suite share (test-headed-arm-worker.sh, -b, -c, -d and -e): the hermetic environment pins, the row helpers
# (check, contains, not_contains, ends_with), the launch stubs, run_worker, the launcher tree, and the fixtures
# that more than one part reads.
# Sourced after the part has set its shell options and HERE, never run. bash 3.2-safe.
SCRIPT="$HERE/headed-arm-worker.sh"
TRIM_DENY="$(jq -c '.profiles["worker-impl"].denyTools' "$HERE/../../lanes/plugin-profiles.json")"
HEADED_ARM="$HERE/../headed-arm.sh"
export HEADED_ARM_CPUSLICE=off
export HEADED_ARM_TAB_HOST_POLLS=1
export HEADED_ARM_WORKER_PROFILES="$HERE/../../lanes/plugin-profiles.mjs"
export PLUGIN_PROFILES_ADAPTERS="$HERE/../../guardrails/himmel-adapters.json"
unset HIMMEL_CONSOLE_DOC 2>/dev/null || true
# shellcheck source=scripts/lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/timeout-bin.sh"
unset CADENCE_USAGE_LANE WORKER_SESSION_LANE WORKER_SESSION_CONTEXT WORKER_SESSION_REPO WORKER_SESSION_REPO_MAP WORKER_SESSION_REPO_MAP_TOKENS WORKER_SESSION_REPO_MAP_TIMEOUT WORKER_SESSION_EFFORT HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_RECORDER IMPL_GUARD_OK INLINE_IMPL_OK HIMMEL_CONSOLE_LEG HIMMEL_LEAN_WORKER_SESSION WORKER_SESSION_CLAUDE_BIN WORKER_SESSION_PROFILE WORKER_SESSION_PROFILE_SETTINGS WORKER_SESSION_PROFILE_PREFACE WORKER_SESSION_PROFILE_MCP_CONFIG WORKER_SESSION_PROFILE_NO_SETTING_SOURCES WORKER_SESSION_ID WORKER_SESSION_HEADLESS WORKER_SESSION_SUPPRESS_CR_TRIGGER WORKER_SESSION_API_LANE HIMMEL_API_LANE HIMMEL_API_ACCOUNT CR_TRIGGER_SUPPRESS HIMMEL_CONSOLE_NAME CLAUDE_PID SESSION_NAME_CMDLINE_FILE CLAUDE_CODE_EFFORT_LEVEL HIMMEL_WORKER_SESSION_CONTEXT_MODE HIMMEL_WORKER_SESSION_AUTOCOMPACT 2>/dev/null || true
unset WORKER_SESSION_ID 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/headed-arm-worker-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/sysd-bin"
SYSD_STUB="$tmp/sysd-bin/systemd-run"
printf '#!%s\n' "$(command -v bash)" > "$SYSD_STUB"
cat >> "$SYSD_STUB" <<'SYSD_EOF'
printf '%s\n' "$*" >> "${SYSD_RECORD:-/dev/null}"
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift
exec "$@"
SYSD_EOF
chmod 755 "$SYSD_STUB"
printf '#!%s\nexec "$@"\n' "$(command -v bash)" > "$tmp/sysd-bin/setsid"
chmod 755 "$tmp/sysd-bin/setsid"
PATH="$tmp/sysd-bin:$PATH"
export HEADED_ARM_UNAME=Linux
export UNGUARDED_LAUNCH_OK=1
guarded_repo="$(cd "$HERE/../../.." && pwd -P)"
export HANDOVER_DIR="$tmp/pinned-handover-root"
export HIMMEL_FLEET_SLOTS="$tmp/pinned-fleet-slots"
export XDG_RUNTIME_DIR="$tmp/pinned-xdg-runtime"
export HIMMELCTL_CACHE_DIR="$tmp/pinned-himmelctl-cache"
export HIMMEL_CONFIG_DIR="$tmp/pinned-himmel-config"
export JIRA_PROJECTS=HIMMEL,PROJ
REAL_HOME="$HOME"
export HOME="$tmp/pinned-home"
export HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME"
given_scopes() {
  mkdir -p "$HOME/.claude/himmel" || return 1
  node -e '
    const fs = require("fs"); const [out, ...dirs] = process.argv.slice(1); const given = {};
    for (const d of dirs) given[fs.realpathSync(d)] = { items: [] };
    fs.writeFileSync(out, JSON.stringify({ schemaVersion: 1, harness: "claude", targets: {}, given }));' \
    "$HOME/.claude/himmel/state.json" "$@"
}
export HIMMEL_DENIAL_ACK_DIR="$tmp/pinned-denial-acks"
export WORKER_SESSION_PRETRUST_HOME="$tmp/pinned-pretrust-home"
mkdir -p "$HANDOVER_DIR" "$HIMMEL_FLEET_SLOTS" "$XDG_RUNTIME_DIR" "$WORKER_SESSION_PRETRUST_HOME"
mkdir -p "$tmp/notcore-jira"
cat > "$tmp/notcore-jira/index.js" <<'NCEOF'
const fs = require('fs');
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else if (a[0] === 'release' && a[1] === 'bucket-check') {
  if (process.env.BRIEF_LINT_TEST_LOG) fs.appendFileSync(process.env.BRIEF_LINT_TEST_LOG, a.join(' ') + '\n');
  for (const k of a.slice(a.indexOf('--mirror') + 2)) {
    let v = '';
    try { v = fs.readFileSync((process.env.BRIEF_LINT_TEST_BUCKET || '') + '/' + k, 'utf8').trim(); } catch (e) { v = ''; }
    console.log(v || 'IN ' + k + ' current=v1.1.3 via=mirror');
  }
}
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
NCEOF
export BRIEF_LINT_JIRA_CLI="$tmp/notcore-jira/index.js"
fails=0
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
fx_brief() { printf '%s\n' '---' 'description: fixture brief' '---' '> **Prior art:** none found (qmd -c jira-himmel "fixture")' '' "$@"; }
check()        { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains()     { grepq "$2" -F -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() {
  local _rc=0
  grepq "$2" -F -e "$3" || _rc=$?
  case "$_rc" in
    0) echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)) ;;
    1) echo "ok - $1" ;;
    *) echo "FAIL - $1: grep itself failed (rc $_rc)"; fails=$((fails+1)) ;;
  esac
}
ends_with()    { grepq "$2" -E -e "$3\$" && echo "ok - $1" || { echo "FAIL - $1: [$2] does not end with [$3]"; fails=$((fails+1)); }; }

PAST=$(( $(date +%s) - 100 ))

some_doc="$tmp/some-doc.md"
fx_brief '# fixture doc' > "$some_doc"

waker_stub="$tmp/waker-stub"
cat > "$waker_stub" <<'WAKER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${WAKER_CALLS:-/dev/null}"
WAKER_EOF
chmod 755 "$waker_stub"
export HEADED_ARM_WORKER_WAKER="$waker_stub"

mk_launch_stubs() {
  local dir="$1" name="$2"
  mkdir -p "$dir"
  cat > "$dir/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
env | grep -E '^(HIMMEL_HOLD_KEY|HIMMEL_HOLD_DOC|HIMMEL_HOLD_LABEL|WRITE_HOLD_OK|IMPL_GUARD_OK|INLINE_IMPL_OK|HIMMEL_CONSOLE|HIMMEL_CONSOLE_LEG|HEADED_ARM_REQUIRED_AUTOCOMPACT|HIMMEL_LEAN_WORKER_SESSION|WORKER_SESSION_CLAUDE_BIN|WORKER_SESSION_REMOTE_CONTROL|WORKER_SESSION_CODE_MODE|WORKER_SESSION_PROFILE_SETTINGS|WORKER_SESSION_PROFILE_PREFACE|WORKER_SESSION_PROFILE_MCP_CONFIG|WORKER_SESSION_PROFILE_NO_SETTING_SOURCES|CHIEF_CONTEXT|HANDOVER_DIR|HIMMEL_CONSOLE_NAME|CLAUDE_CODE_EFFORT_LEVEL|HEADED_ARM_WORKER_CLAUDE_BIN|HIMMEL_CONSOLE_JUDGE_EFFORT|HIMMEL_CONSOLE_JUDGE_DOC|HIMMEL_CONSOLE_JUDGE_QID|HIMMEL_CONSOLE_JUDGE|HIMMEL_WORKER_SESSION_CONTEXT_MODE|HIMMEL_WORKER_SESSION_AUTOCOMPACT|HIMMEL_WORKER_SESSION_CONTEXT_SHARE|WORKER_SESSION_LANE|CADENCE_USAGE_LANE|CODEX_MODEL|HIMMEL_READINESS|WORKER_SESSION_READINESS_CATALOG)=' > "$(dirname "$0")/env-record"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
  chmod 755 "$dir/konsole"
  cat > "$dir/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
[ -e "$(dirname "$0")/confirmable" ] && { echo 9001; exit 0; }
exit 1
PGREP_EOF
  chmod 755 "$dir/pgrep"
  mkdir -p "$dir/proc/9001"
  echo claude > "$dir/proc/9001/comm"
  printf 'claude\0--model\0x\0-n\0%s\0load doc and continue\0' "$name" > "$dir/proc/9001/cmdline"
}

wait_record() {
  local dir="$1" n=0
  while [ "$n" -lt 60 ]; do
    [ -s "$dir/record" ] && return 0
    sleep 0.05
    n=$((n+1))
  done
  return 1
}

PROCEED_PREFLIGHT="$tmp/proceed-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo PROCEED' > "$PROCEED_PREFLIGHT"
chmod 755 "$PROCEED_PREFLIGHT"
SKIPPED_FLEET_PREFLIGHT="$tmp/skipped-fleet-preflight.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo SKIPPED-FLEET' > "$SKIPPED_FLEET_PREFLIGHT"
chmod 755 "$SKIPPED_FLEET_PREFLIGHT"
SKIPPED_USAGE_PREFLIGHT="$tmp/skipped-usage-preflight.sh"
# shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the stub runs.
printf '%s\n' '#!/usr/bin/env bash' \
  'slots="${HIMMEL_FLEET_SLOTS:-${XDG_RUNTIME_DIR:-/tmp}/himmel-fleet-$(id -u)}"' \
  'mkdir -p "$slots/$CADENCE_USAGE_WORKER" 2>/dev/null' \
  'printf "%s\n" "$CADENCE_USAGE_CALLER_PID" > "$slots/$CADENCE_USAGE_WORKER/pid" 2>/dev/null' \
  'echo SKIPPED-BANK' > "$SKIPPED_USAGE_PREFLIGHT"
chmod 755 "$SKIPPED_USAGE_PREFLIGHT"

link_all_but() {
  local skip="$1" into="$2" e; shift 2
  local -a keep=()
  for e in "$@"; do [ "${e##*/}" = "$skip" ] || keep+=("$e"); done
  [ "${#keep[@]}" -eq 0 ] || ln -s "${keep[@]}" "$into/"
}
mk_launcher_tree() {
  local dst="$1" root
  root="$(cd "$HERE/../../.." && pwd)"
  mkdir -p "$dst/scripts/handover/chief-kit"
  link_all_but scripts "$dst" "$root"/*
  link_all_but handover "$dst/scripts" "$root"/scripts/*
  link_all_but chief-kit "$dst/scripts/handover" "$root"/scripts/handover/*
  link_all_but headed-arm-worker.sh "$dst/scripts/handover/chief-kit" "$root"/scripts/handover/chief-kit/*
  cp "$HERE/headed-arm-worker.sh" "$dst/scripts/handover/chief-kit/headed-arm-worker.sh"
}
mk_anchorless_tree() {
  local dst="$1" libdir
  mk_launcher_tree "$dst"
  rm "$dst/scripts/lib"; mkdir "$dst/scripts/lib"
  libdir="$(cd "$HERE/../../lib" && pwd)"
  link_all_but chokepoint-seam-guard.sh "$dst/scripts/lib" "$libdir"/*
  cp "$HERE/../../lib/chokepoint-seam-guard.sh" "$dst/scripts/lib/chokepoint-seam-guard.sh"
}
LAUNCH_TREE="$tmp/launch-tree"; mk_anchorless_tree "$LAUNCH_TREE"
check 'fleet isolation: the runtime reads the suite slots and home, not a live fleet' "$tmp/pinned-fleet-slots $tmp/pinned-home" \
  "$(XDG_RUNTIME_DIR="$tmp/fake-live-fleet" python3 -I -B -c 'import sys, pathlib; sys.path.insert(0, sys.argv[1]); import fleet_runtime; print(fleet_runtime.slots_root(), pathlib.Path.home())' "$LAUNCH_TREE/scripts/lib" 2>&1)"

fleet_target="$tmp/fleet-target.sh"
cat > "$fleet_target" <<'FLEET_TARGET'
#!/usr/bin/env bash
if [ "${FLEET_TEST_RC:-0}" = 0 ] && [ -n "${FLEET_LAUNCH_MANIFEST:-}" ]; then
  . "$FLEET_TEST_LIB/fleet-launch.sh" || exit 10
  fleet_launch_prepare "$2" "$1" "$FLEET_LAUNCH_MANIFEST" "$FLEET_LAUNCH_ATTEMPT" || exit 10
  fleet_launch_commit || exit 10
  [ "${FLEET_TEST_RECORD:-0}" != 1 ] || fleet_launch_outcome launched || exit 10
  printf 'launched\n' > "$HEADED_ARM_OUTCOME_FILE"
fi
exit "${FLEET_TEST_EXIT:-${FLEET_TEST_RC:-0}}"
FLEET_TARGET
chmod +x "$fleet_target"
REC_PREFLIGHT="$tmp/recording-preflight.sh"
# shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the stub runs.
printf '%s\n' '#!/usr/bin/env bash' \
  'env | grep -E "^CADENCE_USAGE_(WORKER|LANE|LAUNCH)=" | sort > "$REC_PREFLIGHT_OUT"' \
  'echo PROCEED' > "$REC_PREFLIGHT"
chmod 755 "$REC_PREFLIGHT"
mk_guard_probe() {
  local probe="$1" state="$2"
  mkdir -p "$state/anchor/scripts/lib" "$(dirname "$probe")" || return 1
  cp "$3" "$state/anchor/scripts/lib/chokepoint-seam-guard.sh" || return 1
  cp "$4" "$state/anchor/scripts/chokepoints.json" || return 1
  git -c init.defaultBranch=main init -q "$state/anchor" || return 1
  # shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when the probe runs.
  printf '%s\n' '#!/usr/bin/env bash' "s=$(printf '%q' "$state")" 'p="$s/proc.$$"' \
    'mkdir -p "$p/self" "$p/1" "$p/20"; : > "$p/self/stat"' \
    'printf "1 (systemd) S 0 1 1 0\n" > "$p/1/stat"; printf "20 (bash) S 1 1 1 0\n" > "$p/20/stat"' \
    ': > "$p/1/cmdline"; printf "bash\0" > "$p/20/cmdline"' \
    'cat "/proc/$$/environ" > "$p/20/environ"; cp "$p/20/environ" "$s/environ"' \
    'gate() { (. "$s/anchor/scripts/lib/chokepoint-seam-guard.sh" && _csg_gate "$p" 20 scripts/lib/usage-preflight.sh) 2>"$s/$1"; }' \
    'rc=0; gate gate.err || rc=$?' \
    'printf "HIMMEL_CONSOLE_LEG=1\0" >> "$p/20/environ"' \
    'crc=0; gate control.err || crc=$?' \
    'echo "$rc" > "$s/verdict"; echo "$crc" > "$s/control"; rm -rf "$p"' \
    '[ "$rc" -eq 0 ] || { cat "$s/gate.err" >&2; exit 96; }' \
    'echo PROCEED' > "$probe"
  chmod 755 "$probe"
}
RUN_WORKER_DEFAULT_ARGS="--profile worker-impl"
# shellcheck disable=SC2086  # deliberately word-split: zero, one or several flags.
run_worker() {
  local stubdir="$1" repo="$2" name="$3" model="${4:-}" preflight="${5:-$PROCEED_PREFLIGHT}"
  if [ -n "${6:-}" ]; then set -- --fleet "$6"; else set --; fi
  IMPL_GUARD_OK='' HIMMEL_CONSOLE_LEG='' \
  HEADED_ARM_WORKER_TARGET="$HEADED_ARM" \
  HEADED_ARM_WORKER_PREFLIGHT="$preflight" \
  KONSOLE_CMD="$stubdir/konsole" PGREP_CMD="$stubdir/pgrep" \
  WORKER_SESSION_REPO="$repo" HEADED_ARM_LOCK_DIR="$stubdir/locks" HEADED_ARM_PROC="$stubdir/proc" \
    ${RUN_WORKER_WRAP-} bash "$SCRIPT" ${RUN_WORKER_ARGS-$RUN_WORKER_DEFAULT_ARGS} "$@" "$name" "$some_doc" "$stubdir/signal-never" "$PAST" "$stubdir/log" "$model"
}
doc_tier_judge="$tmp/tier-doc-judge.md"
fx_brief '# fixture brief' '> **Tier:** opus — design: judge adjudication' > "$doc_tier_judge"
doc_tier_rm="$tmp/tier-doc-rm.md"
fx_brief '# fixture brief' '> **Tier:** opus — operator-ruling: release manager' > "$doc_tier_rm"
doc_tier_rm_phys="$(cd -P "$(dirname "$doc_tier_rm")" && pwd -P)/$(basename "$doc_tier_rm")"
SHIM="$HERE/../../lanes/worker-claude-launcher.sh"
shim_argv="$tmp/shim-claude-argv"
# shellcheck disable=SC2016 # literal $@ belongs to the stub script, not this one
printf '%s\n' '#!/usr/bin/env bash' 'printf "[%s]" "$@" >> "$(dirname "$0")/shim-argv"; echo >> "$(dirname "$0")/shim-argv"' > "$shim_argv"
chmod 755 "$shim_argv"
fake4152="$tmp/fake4152"; mkdir -p "$fake4152/bin" "$fake4152/home/.local/bin"
# shellcheck disable=SC2016 # literal $0 belongs to the stub script, not this one
printf '%s\n' '#!/usr/bin/env bash' ': > "$(dirname "$0")/ran"' > "$fake4152/bin/claude"
cp "$fake4152/bin/claude" "$fake4152/home/.local/bin/claude"
chmod 755 "$fake4152/bin/claude" "$fake4152/home/.local/bin/claude"
rm -f "$fake4152/bin/ran" "$fake4152/home/.local/bin/ran"
mcpreg="$tmp/mcp-registry.json"
cat > "$mcpreg" <<'MCPREG_EOF'
{
  "floor": ["dummy@marketplace"],
  "catalog": ["dummy@marketplace"],
  "profiles": {
    "operator": null,
    "mcp-empty": { "enable": [], "mcpServers": [], "contextBudget": 1000 },
    "mcp-qmd": { "enable": [], "mcpServers": ["qmd"], "contextBudget": 1000 },
    "mcp-missing": { "enable": [], "mcpServers": ["no-such-server"], "contextBudget": 1000 },
    "mcp-none": { "enable": [], "contextBudget": 1000 }
  }
}
MCPREG_EOF
doc_tier_opus="$tmp/tier-doc-opus.md"
fx_brief '# fixture brief' '> **Tier:** opus — design: multi-step design' > "$doc_tier_opus"
LL_DIR="$HIMMELCTL_CACHE_DIR/launch-logs"
ll_line() { cat "$LL_DIR/$1.log" 2>/dev/null || true; }
door_run() {
  local d="$1"; shift
  bash "${DOOR_SCRIPT:-$SCRIPT}" --dry-run --no-profile "$@" PROJ-9999-leg "$d" /tmp/nosig 99999999999 /tmp/worker.log claude-sonnet-5 2>&1
}

haw_fx_38() {
doc38="$tmp/c38-doc.md"
repo4783="$tmp/repo4783"; mkdir -p "$repo4783/.claude/worktrees"
git -C "$repo4783" init -q
git -C "$repo4783" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$repo4783" worktree add -q -b feat/worker-38 "$repo4783/.claude/worktrees/feat+worker-38"
git -C "$repo4783" worktree add -q -b feat/worker-39 "$repo4783/.claude/worktrees/feat+worker-39"
printf -- '---\nresume_cwd: %s\ndescription: x\ntemplate_version: 3\n---\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n' "$repo4783/.claude/worktrees/feat+worker-38" > "$doc38"
acks38="$HIMMEL_DENIAL_ACK_DIR"
page38() {
  mkdir -p "$acks38"
  printf 'worker=%s\ncount=1\nclass=%s\nts=%s\n' "$1" "$2" "$3" > "$acks38/$1.page"
}
}
haw_fx_39() {
root39="$HANDOVER_DIR"
mkdir -p "$root39/u/himmel" "${root39}-sibling" "$tmp/home39/.cache/himmel/verdicts/q1" "$tmp/wt39/.claude/worktrees/feat+worker-39"
ln -s "$root39/u/himmel" "$tmp/home39/.cache/himmel/verdicts/q1/link"
ln -s "$root39" "$tmp/rootlink39"
}
haw_consult_env() {
export CONSULT_BWRAP_BIN=true CONSULT_SOCAT_BIN=true
mkdir -p "$tmp/home41"
export CONSULT_SETTINGS_HOME="$tmp/home41" CONSULT_MANAGED_SETTINGS="$tmp/home41/managed-none.json"
export CLAUDE_CONFIG_DIR="$tmp/home41/config"
}

haw_ready26_env() {
  export GH_PR_SNAPSHOT_CACHE_DIR="$tmp/ready26/snapshot-cache"
}


shim_rec="$tmp/shim-claude"
# shellcheck disable=SC2016 # literal $* belongs to the stub script, not this one
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "$(dirname "$0")/shim-record"' > "$shim_rec"
chmod 755 "$shim_rec"
fixture17b="$tmp/fixture-brief.md"
cat > "$fixture17b" <<'FIXTURE_EOF'
# PROJ-9999 - fixture brief

> **Prior art:** none found (qmd -c jira-himmel "fixture")

**Contract:**
1. Do the thing the ticket asks for.

## Results (newest at the bottom)

- 00:00 this bullet must never reach the system-prompt preface.
FIXTURE_EOF
restore_konsole() {
  cat > "$1/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
env | grep -E '^HIMMEL_WORKER_(CONTRACT|CONTRACT_SHA256|RESTORE_DIR|RESTORE_GATE|COMPACT_DIR)=' > "$(dirname "$0")/env-restore"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
}
role_launch() {
  local d="$1" name="$2" repo="$3" model="$4"; shift 4
  mk_launch_stubs "$d" "$name"; restore_konsole "$d"
  rc=0
  HIMMEL_REPO="$anchor7795" HEADED_ARM_WORKER_TARGET="$HEADED_ARM" HEADED_ARM_WORKER_PREFLIGHT="$PROCEED_PREFLIGHT" \
  XDG_RUNTIME_DIR="$xdg17b" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" \
  WORKER_SESSION_REPO="$repo" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    env -u HIMMEL_CONSOLE_NAME ${ROLE_PRESET:+"HIMMEL_WORKER_RESTORE_GATE=1"} bash "$SCRIPT" "$@" "$name" "${ROLE_DOC:-$fixture12k}" "$d/signal-never" "$PAST" "$d/log" ${model:+"$model"} >"$d/launch.out" 2>&1 || rc=$?
  wait_record "$d" || true
}

:

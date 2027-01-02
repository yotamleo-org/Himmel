#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# uninstall.sh — offboard the himmel operator surface.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX

REPO_ROOT="${HIMMEL_UNINSTALL_REPO_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"

HOOKS_REPO_ROOT="${HIMMEL_UNINSTALL_REPO_ROOT:-$PWD}"

CLONE_ROOT="$REPO_ROOT"
IS_STANDALONE_BUNDLE=0

DRY_RUN=0
YES=0
ASK_SEARCH_TOOL=0
KEEP_TELEGRAM_STATE=0
PURGE_STATE=0
KEEP_BACKUPS=0
SKIP_PLUGINS=0
SKIP_TASKS=0
SKIP_HOOKS=0
SKIP_SETTINGS=0
SOURCE_ONLY=0
ONLY_PROJECT=0
_ORIG_ARGV=("$@")
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)             DRY_RUN=1 ;;
    --yes)                 YES=1 ;;
    --ask-search-tool)     ASK_SEARCH_TOOL=1 ;;
    --keep-telegram-state) KEEP_TELEGRAM_STATE=1 ;;
    --purge-state)         PURGE_STATE=1 ;;
    --keep-backups)        KEEP_BACKUPS=1 ;;
    --skip-plugins)       SKIP_PLUGINS=1 ;;
    --skip-tasks)          SKIP_TASKS=1 ;;
    --skip-hooks)          SKIP_HOOKS=1 ;;
    --skip-settings)       SKIP_SETTINGS=1 ;;
    --source-only)         SOURCE_ONLY=1 ;;
    --project)             ONLY_PROJECT=1 ;;
    -h|--help)
      cat <<'EOF'
uninstall.sh — offboard the himmel operator surface.
Symmetric teardown of what setup.sh + install-plugins.sh onboard:

  [1/8] stop the telegram bun bridge      (bun supervisor.ts --kill)
  [2/8] remove telegram pairing + bridge state
        (channel dir incl. access.json + bot-token .env; bridge root)
  [3/8] remove HIMMEL-Resume-* scheduled jobs
  [4/8] uninstall installed Claude plugins at their own scope
        (machine-setup/uninstall-plugins.sh --plugins-only; the install
        profile supplies only the fallback scope)
  [5/8] uninstall git hooks (pre-commit/pre-push/commit-msg)
  [6/8] unwire user + current-project settings.json (statusLine, env.HIMMEL_REPO,
        env.LUNA_VAULT_PATH, env.HANDOVER_DIR, the UNIVERSAL hooks — what
        setup.sh/adopt wired; himmel's own project settings are kept)
  [7/8] remove Claude marketplaces (only when no installed plugins remain)
  [8/8] remove the himmelctl cache + state dir ~/.claude/himmel
         (install-profile.json, state.json), the observability registry
         (~/.himmel/observability.json), himmel shims/caches/leftovers,
         and with --purge-state Himmel's configuration files
         (~/.himmel/himmel.conf, himmel.conf.local, config.json), a
         himmel-matching qmd boot unit, the qmd fork (if confirmed),
         provenance ledger/backups, and standalone uninstaller

Two removal choices, never conflated:
  default          himmel's OWN code — plugins, git hooks, settings.json
                   wiring, scheduled jobs, marketplaces, the himmelctl cache,
                   the observability registry, shims, and caches/leftovers.
                   Operator STATE (telegram pairing, bridge state, Himmel's
                   configuration files, himmel-matching qmd boot unit, qmd
                   fork, provenance ledger) is KEPT.
  --purge-state    additionally removes that operator state.
Every surface either choice touches is listed in the path manifest
scripts/install/uninstall-manifest.tsv, which THIS script reads (targets,
code-vs-state class, printed footprint) — see HIMMEL_UNINSTALL_MANIFEST.

Removes ONLY the fixed target set listed in scripts/install/uninstall-manifest.tsv
(no arbitrary discovery/globbing), including:
  $HOME/.claude/channels/telegram  (or $TELEGRAM_CHANNEL_DIR)        [state]
  $HOME/.claude/handover/bridge    (or $BRIDGE_ROOT)                 [state]
  $HOME/.claude/himmel             (or $HIMMELCTL_CACHE_DIR)         [code]
  $HOME/.himmel/observability.json (or $HIMMEL_OBSERVABILITY_CONFIG) [code]
  $HOME/.himmel/{himmel.conf,himmel.conf.local,config.json}          [state]
  $HOME/.himmel/state/settings-history.jsonl                         [state]
  $HOME/.himmel/logs/himmel-update-*.log                             [state]
  plus the other manifest-listed cadence dirs, shims, caches, leftovers,
  himmel-matching qmd boot unit, qmd fork (if confirmed), provenance
  ledger/backups, and standalone uninstaller.
An override pointing INSIDE a protected location (e.g. $HOME/.ssh,
$HOME/Documents) is refused unless it names one of the manifest's allowed
target paths under $HOME.

Destructive. Fail-closed: without --yes an interactive run prompts; a
non-interactive run aborts (rc=2). --dry-run prints every action without
executing anything. A WET run (no --dry-run) additionally refuses to run
at all against what looks like a live operator $HOME unless
HIMMEL_UNINSTALL_REAL_HOME=1 is set (rc=3) — see Env below (
after the 2026-09-03 incident where a mutation-test run swept the
operator's real ~/.claude, ~/.ssh, ~/.gitconfig, ~/.codex, ~/.local).

Usage:
  bash scripts/uninstall.sh [--dry-run] [--yes [--ask-search-tool]]
       [--purge-state] [--keep-backups] [--skip-plugins] [--skip-tasks]
       [--skip-hooks] [--skip-settings] [--project]

Provenance ledger: when scripts/lib/provenance.sh recorded
what install/adopt actually wrote (docs/internals/install-provenance.md),
[4/8], [6/8] and [7/8] use it to tell a pre-existing plugin/marketplace/
statusLine/env.HANDOVER_DIR/hud-config/adopter-script from one himmel itself
put there — the former is kept or restored from its recorded backup, never
blindly removed. With no readable ledger for this $HOME those six rows are
kept with a hand command instead (the conservative pre-S6 behaviour).

Flags:
  --dry-run              Print actions instead of running them.
  --yes                  Skip the confirmation prompt. --ask-search-tool: still ask about the qmd search tool.
  --purge-state          ALSO remove operator state: the telegram channel dir
                         (bot token + access.json), the bridge state, Himmel's
                         configuration files ($HOME/.himmel/himmel.conf,
                         himmel.conf.local, config.json), a qmd boot unit that
                         matches himmel's template (only the ExecStart path to
                         ensure-qmd-daemon.sh may vary; any other unit is kept),
                         the qmd fork (if confirmed), the standalone
                         uninstaller, and the provenance ledger + its backups,
                         last. Without it that state is kept (the conservative
                         default); the bridge process is stopped either way.
  --keep-backups         Keep provenance-backups/ after a clean, ledger-
                         driven run instead of pruning it (backups are kept
                         on a halt regardless). Under --purge-state, retains
                         the ledger AND provenance-backups/ together into a
                         retained-<UTC stamp>/ directory beside them, instead
                         of deleting either. That directory is never cleaned up
                         by itself.
  --keep-telegram-state  Accepted for compatibility; state is already kept by
                         default. Contradicts --purge-state (rc=2).
  --skip-plugins         Keep Claude plugins + marketplaces installed.
  --skip-tasks           Keep HIMMEL-Resume-* scheduled jobs (at / cron).
  --skip-hooks           Keep the repo's pre-commit git hooks.
  --skip-settings        Keep user- and current-project settings.json wiring
                         (statusLine, HIMMEL_REPO, LUNA_VAULT_PATH, hooks).
                         The current project's Codex and Antigravity checks
                         still go together with the scripts they run.
  --project              Take himmel out of the current folder's project only:
                         its git hooks, settings, copied scripts and plugins at
                         project scope. Every other project and the computer's
                         own parts stay. Contradicts --purge-state (rc=2).
  --source-only          Test seam: define the functions, then
                         stop before any action — `. uninstall.sh --source-only`.

Env overrides (tests):
  HIMMEL_UNINSTALL_MANIFEST — default scripts/install/uninstall-manifest.tsv
                         (next to this script); the fixture-manifest seam.
  TELEGRAM_CHANNEL_DIR — default $HOME/.claude/channels/telegram
  BRIDGE_ROOT          — default $HOME/.claude/handover/bridge
                         (same var the bridge's bus.ts honors)
  HIMMEL_USER_SETTINGS — default $HOME/.claude/settings.json (the [6/8] target)
  HIMMELCTL_CACHE_DIR  — default $HOME/.claude/himmel (the [8/8] target;
                         same var himmelctl itself honors)
  HIMMEL_OBSERVABILITY_CONFIG — default $HOME/.himmel/observability.json
                         (the [8/8] observability registry target)
  HIMMEL_PROFILE_SETTINGS_DIR — default $HOME/.himmel/launch-profiles
  HIMMEL_UNINSTALL_REPO_ROOT — fixture repo for scripts (
                         default is this script's repo), and also for
                         HOOKS_REPO_ROOT below (the [5/8] git-hooks target)
                         when set — same fixture-repo seam. When unset,
                         HOOKS_REPO_ROOT instead defaults to $PWD
                         — a REAL project-scope run never
                         sets this var, so [5/8] targets $PWD — the
                         repo adopt.sh actually installed hooks into, not
                         necessarily the checkout providing this script.
  HIMMEL_UNINSTALL_REAL_HOME — must be "1" for a WET (non-dry-run) run to
                         proceed when $HOME carries a live-operator marker
                         set by the operator's own shell, or
                         by the wizard's confirmed teardown spawn
                         (scripts/himmelctl/bin.js), or by the VM harness.

Exit codes: 0 = done (absent items are notes); 2 = aborted
(no confirmation), bad flag, or INCOMPLETE — a step that had to run could
not, e.g. its tool was unresolvable, or a removal was refused/
failed, which halts later steps (another project's file still to restore does not); 3 = a wet run was refused
because $HOME looks like a live operator profile.
"Uninstall complete." is printed only on 0.
EOF
      exit 0
      ;;
    *) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done
if [ "$PURGE_STATE" -eq 1 ] && [ "$KEEP_TELEGRAM_STATE" -eq 1 ]; then
  echo "ERROR: --purge-state and --keep-telegram-state contradict each other — pick one." >&2
  exit 2
fi
if [ "$ONLY_PROJECT" -eq 1 ] && [ "$PURGE_STATE" -eq 1 ]; then
  echo "ERROR: --project and --purge-state contradict each other — pick one." >&2
  exit 2
fi
[ "$ONLY_PROJECT" -eq 0 ] || KEEP_BACKUPS=1
if [ "$ONLY_PROJECT" -eq 1 ]; then
  if _top="$(env LC_ALL=C git rev-parse --show-toplevel 2>&1)"; then
    if ! [ "$(git rev-parse --git-dir)" -ef "$(git rev-parse --git-common-dir)" ]; then
      _top="$(git worktree list --porcelain | sed -n '1s/^worktree //p')"
    fi
    if ! [ "$_top" -ef "$PWD" ]; then
      echo "ERROR: $PWD is not the main folder of this project — nothing was changed. Run it there: cd \"$_top\"" >&2
      exit 2
    fi
  else
    case "$_top" in
      *"not a git repository"*) ;;
      *) echo "ERROR: git cannot read $PWD — nothing was changed: $_top" >&2; exit 2 ;;
    esac
  fi
fi
if [ -z "${HOME:-}" ]; then
  echo "ERROR: refusing to run — real-home check (HOME-unset): \$HOME is unset or empty" >&2
  exit 3
fi

strip_trailing_slash() {
  local _v="$1"
  while [ "$_v" != "/" ] && [ "${_v%/}" != "$_v" ]; do
    _v="${_v%/}"
  done
  printf '%s\n' "$_v"
}

squash_leading_slashes() {
  local _v="$1"
  while [ "${_v#//}" != "$_v" ]; do
    _v="${_v#/}"
  done
  printf '%s\n' "$_v"
}

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_FILE="${HIMMEL_UNINSTALL_MANIFEST:-$SCRIPT_DIR/install/uninstall-manifest.tsv}"
M_ID=(); M_CLASS=(); M_KIND=(); M_ENV=(); M_PATH=(); M_STEP=(); M_WHAT=()
load_manifest() {
  local _id _class _surface _kind _env _path _step _what _record _extra _want _wk _wp _ws _haspath
  [ -r "$MANIFEST_FILE" ] || { echo "ERROR: uninstall manifest unreadable: $MANIFEST_FILE" >&2; return 1; }
  while IFS=$'\t' read -r _id _class _surface _kind _env _path _step _what _record _extra; do
    case "$_id" in ''|'#'*) continue ;; esac
    if [ -z "$_what" ] || [ -n "$_extra" ]; then
      echo "ERROR: malformed row '$_id' in $MANIFEST_FILE (need 8 or 9 tab-separated columns)" >&2
      return 1
    fi
    case "$_class" in
      code|state|keep) ;;
      *) echo "ERROR: row '$_id' has class '$_class' (want code|state|keep) in $MANIFEST_FILE" >&2; return 1 ;;
    esac
    case "$_kind" in
      dir|settings|githooks|process|jobs|plugins|marketplaces|file|tree) ;;
      *) echo "ERROR: row '$_id' has kind '$_kind' in $MANIFEST_FILE" >&2; return 1 ;;
    esac
    case "$_step" in
      [1-8]|-) ;;
      *) echo "ERROR: row '$_id' has step '$_step' (want 1-8 or -) in $MANIFEST_FILE" >&2; return 1 ;;
    esac
    case "$_env" in
      -) ;;
      *[!A-Za-z0-9_]*|[0-9]*|'') echo "ERROR: row '$_id' has env '$_env' (want a shell variable name or -) in $MANIFEST_FILE" >&2; return 1 ;;
    esac
    case "$_id" in
      bridge-process)   _want="process - 1" ;;
      bridge-launchagent) _want="file path 1" ;;
      telegram-channel) _want="dir path 2" ;;
      telegram-bridge)  _want="dir path 2" ;;
      scheduled-jobs)   _want="jobs - 3" ;;
      plugins)          _want="plugins - 4" ;;
      git-hooks)        _want="githooks path 5" ;;
      git-hook-backups) _want="githooks path 5" ;;
      user-settings)    _want="settings path 6" ;;
      project-settings) _want="settings path 6" ;;
      user-claude-md)   _want="file path 6" ;;
      user-agents-md|user-gemini-md|hermes-guard) _want="file path 6" ;;
      hud-config)       _want="file path 6" ;;
      workspace-trust)  _want="file path 6" ;;
      marketplaces)     _want="marketplaces - 7" ;;
      himmelctl-cache)  _want="dir path 8" ;;
      himmel-conf|himmel-conf-local|himmel-config-json|settings-history|project-conf) _want="file path 8" ;;
      *)              _want="" ;;
    esac
    if [ -n "$_want" ]; then
      read -r _wk _wp _ws <<< "$_want"
      _haspath=path; [ "$_path" = "-" ] && _haspath=-
      if [ "$_kind" != "$_wk" ] || [ "$_haspath" != "$_wp" ] || [ "$_step" != "$_ws" ]; then
        echo "ERROR: row '$_id' violates its contract (want kind=$_wk path=$_wp step=$_ws; got kind=$_kind path=$_haspath step=$_step) in $MANIFEST_FILE" >&2
        return 1
      fi
    fi
    case " ${M_ID[*]:-} " in
      *" $_id "*) echo "ERROR: duplicate manifest id '$_id' in $MANIFEST_FILE" >&2; return 1 ;;
    esac
    M_ID+=("$_id"); M_CLASS+=("$_class"); M_KIND+=("$_kind"); M_ENV+=("$_env")
    M_PATH+=("$_path"); M_STEP+=("$_step"); M_WHAT+=("$_what")
  done < "$MANIFEST_FILE"
  [ "${#M_ID[@]}" -gt 0 ] || { echo "ERROR: uninstall manifest has no rows: $MANIFEST_FILE" >&2; return 1; }
}

m_index() {
  local _i
  for _i in "${!M_ID[@]}"; do
    if [ "${M_ID[$_i]}" = "$1" ]; then printf '%s\n' "$_i"; return 0; fi
  done
  echo "ERROR: manifest $MANIFEST_FILE has no row '$1'" >&2
  return 1
}

m_path() {
  local _i="$1" _var="${M_ENV[$1]}" _p _t
  if [ "$_var" != "-" ] && [ -n "${!_var:-}" ]; then
    _p="${!_var}"
    [ "${M_ID[$_i]}" = "standalone-uninstaller" ] && _p="$_p/uninstall"
    [ "${M_ID[$_i]}" = "bridge-launchagent" ] && _p="${_p%/}/com.himmel.telegram-bridge.plist"
    [ "${M_ID[$_i]}" = "hermes-guard" ] && _p="${_p%/}/agent-hooks/parity_guard.py"
    printf '%s\n' "$_p"
    return 0
  fi
  _p="${M_PATH[$_i]}"
  if [ "$_p" = "-" ]; then printf '%s\n' "-"; return 0; fi
  _t='{HOME}';            _p="${_p//"$_t"/$HOME}"
  _t='{PWD}';             _p="${_p//"$_t"/$PWD}"
  _t='{REPO_ROOT}';       _p="${_p//"$_t"/$CLONE_ROOT}"
  _t='{HOOKS_REPO_ROOT}'; _p="${_p//"$_t"/$HOOKS_REPO_ROOT}"
  printf '%s\n' "$_p"
}

say_machine() { [ "$ONLY_PROJECT" -eq 1 ] || echo "$@"; }

m_applies() {
  case "${M_ID[$1]}" in aur-package|hermes-guard) [ -e "$(m_path "$1")" ] || return 1 ;; esac
  return 0
}
m_what() {
  printf '%s\n' "${M_WHAT[$1]}"
}

load_manifest || exit 2
if [ "$ONLY_PROJECT" -eq 1 ]; then
  for _i in "${!M_ID[@]}"; do
    case "${M_ID[$_i]}" in
      git-hooks|git-hook-backups|git-exclude|review-settings|project-settings|project-leftovers|workspace-trust|plugins|marketplaces) ;;
      *) M_CLASS[_i]=keep ;;
    esac
  done
fi
_ix_channel=$(m_index telegram-channel) || exit 2
_ix_bridge=$(m_index telegram-bridge) || exit 2
_ix_settings=$(m_index user-settings) || exit 2
_ix_cache=$(m_index himmelctl-cache) || exit 2
_ix_pset=$(m_index project-settings) || exit 2
_ix_bproc=$(m_index bridge-process) || exit 2
_ix_bagent=$(m_index bridge-launchagent) || exit 2
_ix_jobs=$(m_index scheduled-jobs) || exit 2
_ix_plug=$(m_index plugins) || exit 2
_ix_ghooks=$(m_index git-hooks) || exit 2
_ix_hbak=$(m_index git-hook-backups) || exit 2
_ix_gexcl=$(m_index git-exclude) || exit 2
_ix_review=$(m_index review-settings) || exit 2
_ix_mkt=$(m_index marketplaces) || exit 2
_ix_ucm=$(m_index user-claude-md) || exit 2
_ix_uam=$(m_index user-agents-md) || exit 2
_ix_ugm=$(m_index user-gemini-md) || exit 2
_ix_hermes=$(m_index hermes-guard) || exit 2
_ix_hud=$(m_index hud-config) || exit 2
_ix_trust=$(m_index workspace-trust) || exit 2
_ix_qmd=$(m_index qmd-fork) || exit 2
_ix_cadence_pipeline=$(m_index cadence-pipeline-dir) || exit 2
_ix_cadence_qmd=$(m_index cadence-qmd-dir) || exit 2
_ix_cadence_graphmap=$(m_index cadence-graphmap-dir) || exit 2
_ix_cadence_graphchoices=$(m_index cadence-graph-choices-dir) || exit 2
_ix_graph_choices_graphs=$(m_index graph-choices-graphs) || exit 2
_ix_obs=$(m_index observability-registry) || exit 2
_ix_shims=$(m_index himmelctl-shims) || exit 2
_ix_qmdw=$(m_index qmd-wrapper) || exit 2
_ix_qmdunit=$(m_index qmd-boot-unit) || exit 2
_ix_conf=$(m_index himmel-conf) || exit 2
_ix_conf_local=$(m_index himmel-conf-local) || exit 2
_ix_conf_json=$(m_index himmel-config-json) || exit 2
_ix_history=$(m_index settings-history) || exit 2
_ix_pconf=$(m_index project-conf) || exit 2
_ix_ca_backups=$(m_index config-audit-backups) || exit 2
_ix_agy=$(m_index agy-skills-cache) || exit 2
_ix_hcache=$(m_index himmel-cache) || exit 2
_ix_tlog=$(m_index hook-timeout-log) || exit 2
_ix_calocks=$(m_index config-audit-locks) || exit 2
_ix_htmp=$(m_index himmel-tmp) || exit 2
_ix_stamps=$(m_index update-built-stamps) || exit 2
_ix_reap=$(m_index tmp-reap-files) || exit 2
_ix_phase=$(m_index phase-program) || exit 2
_ix_phase_log=$(m_index phase-program-logs) || exit 2
_ix_update_log=$(m_index update-logs) || exit 2
_ix_phi=$(m_index phi-roots) || exit 2
_ix_profiles=$(m_index launch-profiles) || exit 2

CHANNEL_DIR="$(strip_trailing_slash "$(m_path "$_ix_channel")")"
BRIDGE_ROOT="$(strip_trailing_slash "$(m_path "$_ix_bridge")")"
USER_SETTINGS="$(m_path "$_ix_settings")"
HIMMEL_CACHE_DIR="$(strip_trailing_slash "$(m_path "$_ix_cache")")"
CADENCE_PIPELINE_DIR="$(strip_trailing_slash "$(m_path "$_ix_cadence_pipeline")")"
CADENCE_QMD_DIR="$(strip_trailing_slash "$(m_path "$_ix_cadence_qmd")")"
CADENCE_GRAPHMAP_DIR="$(strip_trailing_slash "$(m_path "$_ix_cadence_graphmap")")"
CADENCE_GRAPH_CHOICES_DIR="$(strip_trailing_slash "$(m_path "$_ix_cadence_graphchoices")")"
GRAPH_CHOICES_GRAPHS_DIR="$(strip_trailing_slash "$(m_path "$_ix_graph_choices_graphs")")"
OBSERVABILITY_REGISTRY="$(m_path "$_ix_obs")"

state_removed() { [ "$PURGE_STATE" -eq 1 ] && [ "$KEEP_TELEGRAM_STATE" -eq 0 ]; }

class_removes() {
  case "${M_CLASS[$1]}" in
    code)  return 0 ;;
    state) state_removed ;;
    *)     return 1 ;;
  esac
}

step_skipped() {
  case "$1" in
    3)   [ "$SKIP_TASKS" -eq 1 ] ;;
    4|7) [ "$SKIP_PLUGINS" -eq 1 ] ;;
    5)   [ "$SKIP_HOOKS" -eq 1 ] ;;
    6)   [ "$SKIP_SETTINGS" -eq 1 ] ;;
    *)   return 1 ;;
  esac
}

PLUGIN_SCOPE="user"
_profile_file="$HIMMEL_CACHE_DIR/install-profile.json"
if [ -f "$_profile_file" ] && command -v jq >/dev/null 2>&1; then
  _recorded_scope="$(jq -r '.scope // empty' "$_profile_file" 2>/dev/null || true)"
  case "$_recorded_scope" in
    user|project|local) PLUGIN_SCOPE="$_recorded_scope" ;;
  esac
fi

STEPS_INCOMPLETE=()

HALTED=0
HALTED_AT=""

fail_step() {
  STEPS_INCOMPLETE+=("$1")
  if [ "$HALTED" -eq 0 ]; then HALTED=1; HALTED_AT="$1"; fi
}

note_step() { echo "  note: $1"; }

drop_empty_block() {
  local step="$1" file="$2" key="$3" rc=0
  shift 3
  prov_read_drop_empty_if_ours "$file" "$key" "$@" || rc=$?
  case "$rc" in
    0) ;;
    "$PROV_READ_BLOCK_NOT_PUT_BACK") STEPS_INCOMPLETE+=("$step ledger: /$key in $file was not put back as it was before himmel: $PROV_READ_BLOCK_WHY") ;;
    *)
      echo "  WARN: could not drop the now-empty /$key from $file" >&2
      fail_step "$step ledger: could not drop the now-empty /$key from $file" ;;
  esac
}

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: $*"
  else
    "$@"
  fi
}

canonicalize_target() {
  local _t="$1" _tail="" _cur _resolved _base
  [ -n "$_t" ] || return 1
  _cur="$_t"
  while [ "$_cur" != "/" ] && [ ! -e "$_cur" ] && [ ! -L "$_cur" ]; do
    _base=$(basename -- "$_cur")
    if [ -z "$_tail" ]; then _tail="$_base"; else _tail="$_base/$_tail"; fi
    _cur=$(dirname -- "$_cur")
  done
  if [ -d "$_cur" ]; then
    _resolved=$(cd -- "$_cur" 2>/dev/null && pwd -P) || return 1
  else
    _base=$(basename -- "$_cur")
    _resolved=$(cd -- "$(dirname -- "$_cur")" 2>/dev/null && pwd -P) || return 1
    _resolved="$_resolved/$_base"
  fi
  _resolved=$(squash_leading_slashes "$_resolved")
  if [ -n "$_tail" ]; then
    printf '%s/%s\n' "$_resolved" "$_tail"
  else
    printf '%s\n' "$_resolved"
  fi
}

normalize_lexical() {
  local _t="$1" _rest _seg _abs=0
  [ -n "$_t" ] || return 1
  case "$_t" in
    /*) _abs=1 ;;
  esac
  local _stack=()
  _rest="$_t"
  while [ -n "$_rest" ]; do
    case "$_rest" in
      */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
      *)   _seg="$_rest"; _rest="" ;;
    esac
    case "$_seg" in
      ""|".") continue ;;
      "..")
        if [ "${#_stack[@]}" -gt 0 ]; then
          unset "_stack[$((${#_stack[@]} - 1))]"
        fi
        ;;
      *) _stack+=("$_seg") ;;
    esac
  done
  local _out="" _s
  for _s in ${_stack[@]+"${_stack[@]}"}; do
    if [ -z "$_out" ]; then _out="$_s"; else _out="$_out/$_s"; fi
  done
  if [ "$_abs" -eq 1 ]; then
    printf '/%s\n' "$_out"
  else
    printf '%s\n' "$_out"
  fi
}

target_has_symlinked_component_below_home() {
  local _t="$1" _rel _cur _seg _rest _norm="" _abs=0
  case "$_t" in /*) _abs=1 ;; esac
  _rest="$_t"
  while [ -n "$_rest" ]; do
    case "$_rest" in
      */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
      *)   _seg="$_rest"; _rest="" ;;
    esac
    case "$_seg" in
      ""|".") continue ;;
      *) if [ -z "$_norm" ]; then _norm="$_seg"; else _norm="$_norm/$_seg"; fi ;;
    esac
  done
  [ "$_abs" -eq 1 ] && _norm="/$_norm"
  case "$_norm" in
    "$HOME"/*) _rel="${_norm#"$HOME"/}" ;;
    *) return 0 ;;
  esac
  _cur="$HOME"
  while [ -n "$_rel" ]; do
    case "$_rel" in
      */*) _seg="${_rel%%/*}"; _rel="${_rel#*/}" ;;
      *)   _seg="$_rel"; _rel="" ;;
    esac
    case "$_seg" in
      ""|".") continue ;;
      "..")
        [ "$_cur" = "$HOME" ] && return 0
        _cur="${_cur%/*}"
        ;;
      *)
        _cur="$_cur/$_seg"
        [ -L "$_cur" ] && return 0
        ;;
    esac
  done
  return 1
}

protected_path() {
  local _target="$1" _t_resolved _t_lexical _p _p_resolved _prefix _p_prefix
  local _lex_prefix _p_lex_prefix
  local _allowed=0 _suffix _cand
  _t_resolved=$(canonicalize_target "$_target") || return 0
  [ -n "$_t_resolved" ] || return 0
  _t_lexical=$(normalize_lexical "$_target") || _t_lexical=""
  local _protected_paths=(
    "/" "$HOME" "$HOME/.claude" "$HOME/.claude.json" "$HOME/.claude/.credentials.json"
    "$HOME/.claude/settings.json" "$HOME/.claude/plugins" "$HOME/.claude/projects"
    "$HOME/.codex" "$HOME/.ssh" "$HOME/.gitconfig" "$HOME/.config" "$HOME/.local"
    "$HOME/.cache" "$HOME/.bashrc" "$HOME/.profile" "$HOME/.zshrc" "$HOME/Documents"
    "/etc" "/usr" "/bin" "/var" "/opt"
  )
  local _allowed_suffixes=(
    ".claude/himmel" ".claude/channels/telegram" ".claude/handover/bridge"
    ".himmel" ".himmel/state/config-audit/backups"
    ".claude/pipeline-cadence" ".claude/qmd-cadence" ".claude/graphmap-cadence"
    ".claude/graph-choices-cadence" ".local/share/himmel/graphify/choices"
    ".himmel/qmd-fork" ".himmel/cache/agy-skills"
  )
  if [ -n "$_t_lexical" ]; then
    for _suffix in "${_allowed_suffixes[@]}"; do
      if [ "$_t_lexical" = "$HOME/$_suffix" ]; then
        _allowed=1
        break
      fi
    done
  fi
  if [ "$_allowed" -eq 0 ]; then
    for _suffix in "${_allowed_suffixes[@]}"; do
      _cand="$HOME/$_suffix"
      [ "$_t_resolved" = "$(canonicalize_target "$_cand" 2>/dev/null)" ] || continue
      case "$_t_lexical" in "$HOME"/*) target_has_symlinked_component_below_home "$_t_lexical" && continue ;; esac
      target_has_symlinked_component_below_home "$_cand" && continue
      _allowed=1
      _target="$_cand"
      break
    done
  fi
  if [ "$_allowed" -eq 1 ]; then
    target_has_symlinked_component_below_home "$_target" && return 0
    return 1
  fi
  _prefix="$_t_resolved/"
  [ -n "$_t_lexical" ] && _lex_prefix="$_t_lexical/"
  for _p in "${_protected_paths[@]}"; do
    _p_resolved=$(canonicalize_target "$_p") || _p_resolved="$_p"
    if [ "$_t_resolved" = "$_p_resolved" ]; then
      return 0
    fi
    if [ "${_p_resolved#"$_prefix"}" != "$_p_resolved" ]; then
      return 0
    fi
    _p_prefix="$_p_resolved/"
    if [ "${_t_resolved#"$_p_prefix"}" != "$_t_resolved" ]; then
      return 0
    fi
    if [ -n "$_t_lexical" ]; then
      if [ "$_t_lexical" = "$_p" ]; then
        return 0
      fi
      if [ "${_p#"$_lex_prefix"}" != "$_p" ]; then
        return 0
      fi
      _p_lex_prefix="$_p/"
      if [ "${_t_lexical#"$_p_lex_prefix"}" != "$_t_lexical" ]; then
        return 0
      fi
    fi
  done
  return 1
}

suspicious_rm_path() {
  local _resolved _home_resolved
  protected_path "$1" && return 0
  case "$1" in
    ""|"/"|"$HOME"|"$HOME/") return 0 ;;
    [A-Za-z]:|[A-Za-z]:/|[A-Za-z]:\\) return 0 ;;
  esac
  if [ -d "$1" ]; then
    _resolved=$(cd -- "$1" 2>/dev/null && pwd -P) || _resolved=""
    _home_resolved=$(cd -- "$HOME" 2>/dev/null && pwd -P) || _home_resolved=""
    [ -n "$_resolved" ] || return 0
    case "$_resolved" in
      "/") return 0 ;;
      //*/*/*) : ;;
      //*/*)  return 0 ;;
      /[A-Za-z]|/[A-Za-z]/) return 0 ;;
    esac
    if [ -n "$_home_resolved" ] && [ "$_resolved" = "$_home_resolved" ]; then
      return 0
    fi
  fi
  return 1
}

index_path_dirs() {
  local rest="$1" cur=/ part to hops=0
  case "$rest" in /*) ;; *) rest="$PWD/$rest" ;; esac
  case "$rest" in *$'\n'*) return 2 ;; esac
  rest="${rest#/}"
  while [ -n "$rest" ]; do
    part="${rest%%/*}"
    case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
    case "$part" in
      ""|.) continue ;;
      ..) printf '%s\n' "$cur"; cur=$(dirname -- "$cur"); continue ;;
    esac
    to="${cur%/}/$part"
    if [ -L "$to" ]; then
      printf '%s\n' "$cur" "$to"
      [ "$hops" -lt 40 ] || return 2
      hops=$((hops + 1))
      to=$(readlink -n -- "$to" && printf x) || return 2
      to="${to%x}"
      case "$to" in *$'\n'*) return 2 ;; esac
      case "$to" in /*) cur=/; to="${to#/}" ;; esac
      rest="$to${rest:+/$rest}"
    elif [ -d "$to" ]; then
      [ -x "$to" ] || return 2
      cur="$to"
    else
      [ -n "$rest" ] || printf '%s\n' "$to"
      break
    fi
  done
  printf '%s\n' "$cur"
}

index_start_paths() {
  local d f out="" rc=0
  for f in "${HOME:-}/.cache/qmd"/*.sqlite ${XDG_CACHE_HOME:+"$XDG_CACHE_HOME/qmd"/*.sqlite}; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    out=$(index_path_dirs "$f") || rc=2
    printf '%s\n' "$out"
  done
  d=$(pwd -P) || return 2
  while :; do
    f="${d%/}/.qmd/index.sqlite"
    if [ -e "$f" ] || [ -L "$f" ]; then
      out=$(index_path_dirs "$f") || rc=2
      printf '%s\n' "$out"
    fi
    [ "$d" != / ] || break
    d=$(dirname -- "$d")
  done
  return "$rc"
}

dir_holds() {
  local d
  d=$(CDPATH='' cd -P -- "$2" 2>/dev/null && pwd -P) || return 1
  while :; do
    [ ! "$d" -ef "$1" ] || return 0
    [ "$d" != / ] || return 1
    d=$(dirname -- "$d")
  done
}

_INDEX_START=""
_INDEX_LOST=1
_INDEX_BY_ENV=""
index_path_inside() {
  local dir="$1" d dirs="" job="" rc="$_INDEX_LOST" by=INDEX_PATH
  [ -z "${INDEX_PATH:-}" ] || dirs=$(index_path_dirs "$INDEX_PATH") || rc=2
  [ -z "${QMD_INDEX_PATH:-}" ] || job=$(index_path_dirs "$QMD_INDEX_PATH") || rc=2
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    case "$d" in =*) by="${d#=}"; continue ;; esac
    if [ "$dir" = "$d" ] || [ "$dir" -ef "$d" ] || dir_holds "$dir" "$d"; then _INDEX_BY_ENV=$by; return 0; fi
  done <<EOD || rc=2
$dirs
=QMD_INDEX_PATH
$job
=
$_INDEX_START
EOD
  return "$rc"
}

_INDEX_KEPT=""
keep_for_index() {
  local rc=0
  index_path_inside "$1" || rc=$?
  case "$rc" in
    0) if [ -n "$_INDEX_BY_ENV" ]; then
         echo "  kept: $1 ($_INDEX_BY_ENV leads into it, and your search index is never deleted)"
       else
         echo "  kept: $1 (your search index is reached through it, and is never deleted)"
       fi ;;
    1) return 1 ;;
    *) echo "  kept: $1 (could not be searched for an index: INDEX_PATH cannot be followed)" ;;
  esac
  _INDEX_KEPT="$_INDEX_KEPT$1"$'\n'
}

tool_candidates() {
  local name="$1"
  command -v "$name" 2>/dev/null || true
  if [ -n "${HOME:-}" ]; then
    printf '%s\n' \
      "$HOME/.local/bin/$name" \
      "$HOME/.bun/bin/$name" \
      "$HOME/.npm-global/bin/$name" \
      "$HOME/.claude/local/$name" \
      "$HOME/.local/share/pipx/venvs/pre-commit/bin/$name"
  fi
  [ -n "${BUN_INSTALL:-}" ] && printf '%s\n' "$BUN_INSTALL/bin/$name"
  return 0
}

resolve_tool() {
  local name="$1" cand
  while IFS= read -r cand; do
    [ -n "$cand" ] || continue
    [ -x "$cand" ] || continue
    local _abs
    _abs=$(cd "$(dirname "$cand")" 2>/dev/null && printf '%s/%s' "$(pwd)" "$(basename "$cand")")
    [ -n "$_abs" ] || continue
    printf '%s\n' "$_abs"
    return 0
  done <<EOF
$(tool_candidates "$name")
EOF
  return 1
}

rerun_command() {
  local cmd
  cmd="HIMMEL_UNINSTALL_REAL_HOME=1 bash $(printf '%q' "$SCRIPT_DIR/uninstall.sh") --yes"
  [ "$DRY_RUN" -eq 1 ] && cmd="$cmd --dry-run"
  [ "$PURGE_STATE" -eq 1 ] && cmd="$cmd --purge-state"
  [ "$ASK_SEARCH_TOOL" -eq 1 ] && cmd="$cmd --ask-search-tool"
  [ "$ONLY_PROJECT" -eq 1 ] && cmd="$cmd --project"
  [ "$KEEP_BACKUPS" -eq 1 ] && [ "$ONLY_PROJECT" -eq 0 ] && cmd="$cmd --keep-backups"
  [ "$KEEP_TELEGRAM_STATE" -eq 1 ] && cmd="$cmd --keep-telegram-state"
  [ "$SKIP_PLUGINS" -eq 1 ] && cmd="$cmd --skip-plugins"
  [ "$SKIP_TASKS" -eq 1 ] && cmd="$cmd --skip-tasks"
  [ "$SKIP_HOOKS" -eq 1 ] && cmd="$cmd --skip-hooks"
  [ "$SKIP_SETTINGS" -eq 1 ] && cmd="$cmd --skip-settings"
  if [ -n "${1:-}" ]; then
    case " $cmd " in *" $1 "*) ;; *) cmd="$cmd $1" ;; esac
  fi
  printf '%s\n' "$cmd"
}

HALT_SKIP_FLAG=""
report_unresolved() {
  local step="$1" tool="$2"
  echo "  ERROR: \`$tool\` not found — this step did NOT run." >&2
  echo "  looked in: $(tool_candidates "$tool" | tr '\n' ' ')" >&2
  [ "$tool" = pre-commit ] && [ -n "${FRAMEWORK_HOOK_TRIGGER:-}" ] && echo "  triggered by: $FRAMEWORK_HOOK_TRIGGER (looks like a pre-commit framework hook)" >&2
  echo "  Put $tool on PATH and re-run, or skip this step (command below)." >&2
  [ -z "$HALT_SKIP_FLAG" ] && HALT_SKIP_FLAG="${3:-}"
  fail_step "$step: \`$tool\` not found"
}

FRAMEWORK_HOOK_HASHES='138fd403232d2ddd5efb44317e38bf03 4d9958c90bc262f47553e2c073f14cfe d8ee923c46731b42cd95cc869add4062 49fd668cb42069aa1b6048464be5d395 79f09a650522a87b0da915d0d983b2de e358c9dae00eac5d06b38dfdb1e33a8c'

repo_has_framework_hooks() {
  local hooks_path f grep_rc hooks_dir="" resolved_hooks_dir hooks_resolved=0 hooks_unreadable=0 h
  local -a hash_args=()
  for h in $FRAMEWORK_HOOK_HASHES; do hash_args+=(-e "$h"); done
  if command -v git >/dev/null 2>&1; then
    hooks_path="$(git -C "$HOOKS_REPO_ROOT" config --get core.hooksPath 2>/dev/null)" || hooks_path=""
    if [ -n "$hooks_path" ]; then FRAMEWORK_HOOK_TRIGGER="core.hooksPath=$hooks_path"; return 0; fi
    if resolved_hooks_dir="$(git -C "$HOOKS_REPO_ROOT" rev-parse --git-path hooks 2>/dev/null)"; then
      hooks_resolved=1
      hooks_dir="$resolved_hooks_dir"
      case "$hooks_dir" in
        ""|/*) ;;
        *) hooks_dir="$HOOKS_REPO_ROOT/$hooks_dir" ;;
      esac
    fi
  fi
  [ -n "$hooks_dir" ] || hooks_dir="$HOOKS_REPO_ROOT/.git/hooks"
  if [ ! -d "$hooks_dir" ]; then
    if [ "$hooks_resolved" -eq 1 ]; then return 1; fi
    return 2
  fi
  if [ ! -r "$hooks_dir" ] || [ ! -x "$hooks_dir" ]; then
    return 2
  fi
  for f in "$hooks_dir"/*; do
    case "$f" in *.sample) continue ;; esac
    case "$f" in *.himmel-backup) continue ;; esac
    if [ ! -f "$f" ]; then continue; fi
    if [ ! -r "$f" ]; then hooks_unreadable=1; continue; fi
    has_native_gate_marker "$f" 2>/dev/null && continue
    grep_rc=0
    grep -qF "${hash_args[@]}" "$f" || grep_rc=$?
    case "$grep_rc" in
      0) FRAMEWORK_HOOK_TRIGGER="$f"; return 0 ;;
      1) continue ;;
      *) hooks_unreadable=1 ;;
    esac
  done
  [ "$hooks_unreadable" -eq 1 ] && return 2
  return 1
}

NATIVE_GATE_MARKER='# native invariant gate; lint hooks require pre-commit.'
PRIOR_NATIVE_GATE_MARKER='-2771: native invariant gate; lint hooks require pre-commit.'

has_native_gate_marker() {
  grep -qF -e "$NATIVE_GATE_MARKER" -e "$PRIOR_NATIVE_GATE_MARKER" "$1"
}

resolve_native_hooks_dir() {
  local resolved hooks_dir=""
  if command -v git >/dev/null 2>&1 && resolved="$(git -C "$HOOKS_REPO_ROOT" rev-parse --git-path hooks 2>/dev/null)"; then
    hooks_dir="$resolved"
    case "$hooks_dir" in
      ""|/*) ;;
      *) hooks_dir="$HOOKS_REPO_ROOT/$hooks_dir" ;;
    esac
  fi
  [ -n "$hooks_dir" ] || hooks_dir="$HOOKS_REPO_ROOT/.git/hooks"
  printf '%s\n' "$hooks_dir"
}

_edited_unit=""
edited_since_install() {
  local post current sums
  [ "$LEDGER_OK" -eq 1 ] && [ ! -L "$1" ] || return 1
  _edited_unit="$(prov_read_units --path "$1" --kind "$2" | tail -n 1)"
  [ -n "$_edited_unit" ] || return 1
  post="$(printf '%s' "$_edited_unit" | jq -r '.eff_post.sha // empty')"
  [ -n "$post" ] || return 1
  if [ "$2" = tree ]; then
    printf '%s' "$_edited_unit" | jq -e '.fields.payload_checksums' >/dev/null || return 1
    sums="$(cd "$1" && find . -type f -print0 | while IFS= read -r -d '' file; do
        digest=$(prov_sha_file "$file") || exit 1
        printf '%s  %s\n' "$digest" "$file"
      done | LC_ALL=C sort)" || return 0
    current="$(prov_sha_text "$sums")" || return 0
  else
    current="$(prov_sha_file "$1")" || return 0
  fi
  [ "$current" != "$post" ]
}

keep_edited() {
  local path="$1" u="$2" aside="$1.himmel-edited"
  local n=0
  while [ -e "$aside" ] || [ -L "$aside" ]; do
    n=$((n + 1))
    aside="$1.himmel-edited.$n"
  done
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  DRY: would keep your edit of $path as $aside"
  elif guarded mv -- "$path" "$aside"; then
    echo "  kept: your edit of $path, as $aside"
  else
    echo "  ERROR: could not move your edited $path aside" >&2
    return 1
  fi
  prov_read_outcome kept "$(printf '%s' "$u" | jq -c --arg p "$aside" '.path = $p')" user-modified
}

remove_native_gate_hooks() {
  local hooks_dir f found=0 rc=0 grep_rc payload_dir hooks_path_configured
  hooks_dir="$(resolve_native_hooks_dir)"
  if [ -d "$hooks_dir" ]; then
    if [ ! -r "$hooks_dir" ] || [ ! -x "$hooks_dir" ]; then
      echo "  ERROR: could not read hooks directory to scan for native gates: $hooks_dir" >&2
      rc=1
    else
      for f in "$hooks_dir"/*; do
        case "$f" in *.sample|*.himmel-edited*) continue ;; esac
        [ -f "$f" ] || continue
        if [ ! -r "$f" ]; then
          echo "  ERROR: could not read hook file to check for native gate marker: $f" >&2
          rc=1
          continue
        fi
        grep_rc=0
        has_native_gate_marker "$f" || grep_rc=$?
        case "$grep_rc" in
          0) ;;
          1) continue ;;
          *)
            echo "  ERROR: could not scan hook file for native gate marker: $f" >&2
            rc=1
            continue
            ;;
        esac
        found=1
        if edited_since_install "$f" file; then
          keep_edited "$f" "$_edited_unit" || rc=1
        elif [ "$DRY_RUN" -eq 1 ]; then
          echo "  DRY: would remove native gate: $f"
        elif guarded rm -f -- "$f"; then
          echo "  removed native gate: $f"
        else
          echo "  ERROR: could not remove native gate hook $f" >&2
          rc=1
        fi
      done
      hooks_path_configured=0
      if command -v git >/dev/null 2>&1 && git -C "$HOOKS_REPO_ROOT" config --get core.hooksPath >/dev/null 2>&1; then
        hooks_path_configured=1
      fi
      payload_dir="$hooks_dir/himmel-payload"
      if [ "$hooks_path_configured" -eq 1 ]; then
        payload_dir="$(git -C "$HOOKS_REPO_ROOT" rev-parse --git-common-dir 2>/dev/null)" || payload_dir=""
        case "$payload_dir" in
          "") ;;
          /*) payload_dir="$payload_dir/himmel-payload" ;;
          *) payload_dir="$HOOKS_REPO_ROOT/$payload_dir/himmel-payload" ;;
        esac
      fi
      if [ -n "$payload_dir" ]; then
        if [ -L "$payload_dir" ]; then
          echo "  ERROR: himmel-payload is a symlink, refusing to remove: $payload_dir" >&2
          rc=1
        elif [ -d "$payload_dir" ] && ! keep_for_index "$payload_dir"; then
          if edited_since_install "$payload_dir" tree; then
            keep_edited "$payload_dir" "$_edited_unit" || rc=1
          elif [ "$DRY_RUN" -eq 1 ]; then
            echo "  DRY: would remove native payload: $payload_dir"
          elif guarded rm -rf -- "$payload_dir"; then
            echo "  removed native payload: $payload_dir"
          else
            echo "  ERROR: could not remove native payload: $payload_dir" >&2
            rc=1
          fi
        fi
      fi
    fi
  fi
  if [ "$found" -eq 0 ] && [ "$rc" -eq 0 ]; then
    echo "  no native gates found"
  fi
  if [ "$DRY_RUN" -eq 0 ] && [ -d "$hooks_dir" ] && [ -r "$hooks_dir" ] && [ -x "$hooks_dir" ]; then
    for f in "$hooks_dir"/*; do
      case "$f" in *.sample|*.himmel-edited*) continue ;; esac
      [ -f "$f" ] || continue
      if [ ! -r "$f" ]; then
        echo "  ERROR: could not read hook file during verification: $f" >&2
        rc=1
        continue
      fi
      grep_rc=0
      has_native_gate_marker "$f" || grep_rc=$?
      case "$grep_rc" in
        0)
          echo "  ERROR: native gate hook still present after removal: $f" >&2
          rc=1
          ;;
        1) ;;
        *)
          echo "  ERROR: could not verify hook file is free of native gate marker: $f" >&2
          rc=1
          ;;
      esac
    done
  fi
  return "$rc"
}

GEXCL_REMOVED=""
warn_opened_by_git_exclude() {
  local p w pre open=""
  [ -n "$GEXCL_REMOVED" ] || return 0
  while IFS= read -r w; do
    pre="$w/"
    [ ! "$w" -ef "$HOOKS_REPO_ROOT" ] || pre=""
    while IFS= read -r p; do open="$open $pre$p"; done < <(git -C "$w" ls-files --others --exclude-standard -- ':(glob)**/.env' .claude/settings.local.json 2>/dev/null)
  done < <(git -C "$HOOKS_REPO_ROOT" worktree list --porcelain | sed -n 's/^worktree //p')
  [ -z "$open" ] || echo "  WARNING: git no longer ignores:$open -- do not commit these" >&2
}

remove_git_exclude() {
  local common f tmp grep_rc=0
  if ! command -v git >/dev/null 2>&1; then
    f="$HOOKS_REPO_ROOT/.git/info/exclude"
    grep -qxF '# BEGIN HIMMEL:exclude' "$f" 2>/dev/null || grep_rc=$?
    if [ ! -e "$HOOKS_REPO_ROOT/.git" ] || [ "$grep_rc" -eq 1 ]; then return 0; fi
    if [ "$grep_rc" -ne 0 ]; then
      echo "  WARNING: git not found and $f could not be read -- check it for himmel's lines" >&2
      return 0
    fi
    echo "  ERROR: git not found -- himmel's lines may still be in the repository's info/exclude" >&2
    return 1
  fi
  common="$(git -C "$HOOKS_REPO_ROOT" rev-parse --git-common-dir 2>/dev/null)" || return 0
  case "$common" in /*) ;; *) common="$HOOKS_REPO_ROOT/$common" ;; esac
  f="$common/info/exclude"
  [ -e "$f" ] || return 0
  grep -qxF -e '# BEGIN HIMMEL:exclude' -e '# END HIMMEL:exclude' "$f" || grep_rc=$?
  [ "$grep_rc" -ne 1 ] || return 0
  if [ "$grep_rc" -ne 0 ]; then
    echo "  ERROR: could not read $f -- himmel's lines may still be in it" >&2
    return 1
  fi
  if [ -L "$f" ] || ! awk '$0 == "# BEGIN HIMMEL:exclude" { if (open) bad = 1; open = 1 } $0 == "# END HIMMEL:exclude" { if (!open) bad = 1; open = 0 } END { exit (open || bad) }' "$f"; then
    echo "  ERROR: $f is a link or its HIMMEL:exclude lines do not pair up -- remove himmel's lines by hand" >&2
    return 1
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  DRY: would remove himmel's lines from $f"
    return 0
  fi
  rh_helper_ok "git exclude" "$f" || return 1
  tmp="$(mktemp "$f.himmel-uninstall.XXXXXX")" || return 1
  if cp -p -- "$f" "$tmp" \
    && awk '$0 == "# BEGIN HIMMEL:exclude" { skip = 1 } !skip { print } $0 == "# END HIMMEL:exclude" { skip = 0 }' "$f" > "$tmp" \
    && guarded mv -f -- "$tmp" "$f"; then
    echo "  removed himmel's lines from $f"
    GEXCL_REMOVED=1
    return 0
  fi
  guarded run rm -f -- "$tmp"
  echo "  ERROR: could not remove himmel's lines from $f" >&2
  return 1
}

remove_review_settings() {
  local key f rc
  command -v git >/dev/null 2>&1 || return 0
  [ -e "$HOOKS_REPO_ROOT/.git" ] || return 0
  f="$(git -C "$HOOKS_REPO_ROOT" rev-parse --git-path config)" || return 1
  case "$f" in /*) ;; *) f="$HOOKS_REPO_ROOT/$f" ;; esac
  for key in himmel.codeReview himmel.codeReviewJudge himmel.reviewerFile himmel.reviewerModel himmel.reviewerFor himmel.coderabbit himmel.coderabbitRequired; do
    rc=0
    git config --file "$f" --get-all "$key" >/dev/null || rc=$?
    [ "$rc" -ne 1 ] || continue
    if [ "$rc" -ne 0 ]; then
      echo "  ERROR: could not read $f -- himmel's code review settings may still be in it" >&2
      return 1
    elif [ "$DRY_RUN" -eq 1 ]; then
      echo "  DRY: would remove the setting $key from $f"
    elif rh_helper_ok "review settings" "$f" && git config --file "$f" --unset-all "$key"; then
      echo "  removed the setting $key from $f"
    else
      echo "  ERROR: could not remove the setting $key from $f" >&2
      return 1
    fi
  done
}

restore_hook_backups() {
  local hooks_dir hook backup target grep_rc rc=0
  hooks_dir="$(resolve_native_hooks_dir)"
  [ -d "$hooks_dir" ] || return 0
  for hook in commit-msg pre-commit pre-push; do
    backup="$hooks_dir/$hook.himmel-backup"
    target="$hooks_dir/$hook"
    { [ -e "$backup" ] || [ -L "$backup" ]; } || continue
    if [ -L "$target" ]; then
      echo "  kept (not restored): $target exists and is not a himmel gate — your hook stays at $backup"
      continue
    fi
    if [ -e "$target" ]; then
      grep_rc=0
      has_native_gate_marker "$target" 2>/dev/null || grep_rc=$?
      case "$grep_rc" in
        0) ;;
        1)
          echo "  kept (not restored): $target exists and is not a himmel gate — your hook stays at $backup"
          continue
          ;;
        *)
          echo "  ERROR: could not read $target to tell whether it is a himmel gate — leaving $backup in place" >&2
          rc=1
          continue
          ;;
      esac
    fi
    if keep_for_index "$backup" || keep_for_index "$target"; then
      continue
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "  DRY: would restore: $target (from $hook.himmel-backup)"
    elif guarded mv -f -- "$backup" "$target"; then
      echo "  restored: $target (from $hook.himmel-backup)"
    else
      echo "  ERROR: could not restore $backup to $target" >&2
      rc=1
    fi
  done
  return "$rc"
}

real_home_resolve() {
  local _u _uid _h=""
  _u=$(id -un 2>/dev/null) || _u=""
  case "$_u" in ''|-*|*[!A-Za-z0-9._-]*) _u="" ;; esac
  if [ -n "$_u" ]; then
    case "$_u" in *[!0-9]*) eval "_h=~$_u" ;; esac
    case "$_h" in /*) ;; *) _h="" ;; esac
  fi
  if [ -z "$_h" ] && command -v getent >/dev/null 2>&1; then
    _uid=$(id -u 2>/dev/null) || _uid=""
    case "$_uid" in ''|*[!0-9]*) ;; *) _h=$(getent passwd "$_uid" 2>/dev/null | cut -d: -f6) ;; esac
    case "$_h" in /*) ;; *) _h="" ;; esac
  fi
  if [ -z "$_h" ] && [ -n "$_u" ] && command -v dscl >/dev/null 2>&1; then
    _h=$(dscl . -read "/Users/$_u" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: *//p')
    case "$_h" in /*) ;; *) _h="" ;; esac
  fi
  [ -n "$_h" ] || return 1
  printf '%s\n' "$_h"
}

real_home_protected_homes() {
  local _h
  _h=$(real_home_resolve) || return 1
  strip_trailing_slash "$_h"
  if [ -n "${HIMMEL_UNINSTALL_TEST_REAL_HOME:-}" ]; then
    strip_trailing_slash "$HIMMEL_UNINSTALL_TEST_REAL_HOME"
  fi
  return 0
}

real_home_phys() {
  local _p="$1" _l _n=0 _cur _b _rc=0
  while [ -L "$_p" ] && [ "$_n" -lt 40 ]; do
    _l=$(readlink -- "$_p") || return 1
    case "$_l" in /*) _p="$_l" ;; *) _p="$(dirname -- "$_p")/$_l" ;; esac
    _n=$((_n + 1))
  done
  [ -L "$_p" ] && _rc=2
  _cur="$_p"
  while [ "$_cur" != "/" ] && [ "$_cur" != "." ] && [ ! -e "$_cur" ]; do
    [ -L "$_cur" ] && _rc=2
    _b=$(basename -- "$_cur")
    case "$_b" in .|..) _rc=2 ;; esac
    _cur=$(dirname -- "$_cur")
  done
  canonicalize_target "$_p" || return 1
  return "$_rc"
}

real_home_under() {
  local _p="$1" _q="$2"
  while [ "${_p#//}" != "$_p" ]; do _p="${_p#/}"; done
  while [ "${_p%$'\n'}" != "$_p" ]; do _p="${_p%$'\n'}"; done
  while [ "${_q#//}" != "$_q" ]; do _q="${_q#/}"; done
  while [ "${_q%$'\n'}" != "$_q" ]; do _q="${_q%$'\n'}"; done
  [ "$_q" = "/" ] && return 0
  case "$_p" in "$_q"|"$_q"/*) return 0 ;; esac
  return 1
}

real_home_target_ok() {
  local _tp _root _prc=0
  _tp=$(real_home_phys "$2") || _prc=$?
  if [ "$_prc" -eq 2 ] && [ "$1" = removal ] && [ -L "$2" ] && [ ! -e "$2" ]; then
    if _tp=$(real_home_phys "$(dirname -- "$2")"); then
      _tp="$(strip_trailing_slash "$_tp")/$(basename -- "$2")"
      _prc=0
    fi
  fi
  if [ "$_prc" -eq 2 ]; then
    echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 meets a dangling symlink or a . / .. segment in a missing tail, so where it lands cannot be known now" >&2
    return 1
  fi
  [ "$_prc" -eq 0 ] || _tp="$2"
  if [ "$(squash_leading_slashes "$_tp")" = "/" ]; then
    echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 resolves to /, which contains the real home" >&2
    return 1
  fi
  while IFS= read -r _root; do
    [ -n "$_root" ] || continue
    if real_home_under "$_root" "$_tp"; then
      echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 resolves to $_tp, which contains the real home's $_root" >&2
      return 1
    fi
    if real_home_under "$_tp" "$_root" && { ! real_home_under "$_tp" "$3" || real_home_under "$_root" "$3"; }; then
      echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 resolves to $_tp, inside the real home's $_root" >&2
      return 1
    fi
  done <<< "$4"
  return 0
}

real_home_spelling_ok() {
  case "$2" in
    /*) ;;
    *)
      echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 is not an absolute path" >&2
      return 1
      ;;
  esac
  case "/$2/" in
    */./*|*/../*)
      echo "ERROR: refusing a wet uninstall — real-home check (c): $1 target $2 is spelled with a . or .. segment" >&2
      return 1
      ;;
  esac
  return 0
}

RH_ARMED=0
RH_HP=""
RH_ROOTS=""
guarded() {
  local _a _seen=0
  if [ "$RH_ARMED" -eq 1 ]; then
    for _a in "$@"; do
      if [ "$_seen" -eq 1 ]; then
        real_home_target_ok "removal" "$_a" "$RH_HP" "$RH_ROOTS" || exit 3
      elif [ "$_a" = "--" ]; then
        _seen=1
      fi
    done
    if [ "$_seen" -eq 0 ]; then
      echo "ERROR: refusing a wet uninstall — guarded removal has no -- before its target: $*" >&2
      exit 3
    fi
  fi
  "$@"
}

rh_helper_ok() {
  local _l="$1" _a
  [ "$RH_ARMED" -eq 1 ] || return 0
  shift
  for _a in "$@"; do
    if ! real_home_target_ok "$_l" "$_a" "$RH_HP" "$RH_ROOTS"; then
      echo "  WARN: skipped $_l — $_a fails the real-home check at the point of use" >&2
      return 1
    fi
  done
  return 0
}

real_home_check() {
  local _homes _r _rp _rc _hp _cp _i _t _home _c _comps _roots _root _allroots
  if ! _homes=$(real_home_protected_homes); then
    echo "ERROR: refusing a wet uninstall — real-home check (unresolved): cannot resolve this user's passwd home independently of \$HOME ($HOME)" >&2
    return 1
  fi
  _home=$(strip_trailing_slash "$HOME")
  if _hp=$(real_home_phys "$HOME"); then :
  elif [ $? -eq 2 ]; then
    echo "ERROR: refusing a wet uninstall — real-home check (a): \$HOME $HOME meets a dangling symlink or a . / .. segment in a missing tail" >&2
    return 1
  else _hp=$(squash_leading_slashes "$HOME"); fi
  if _cp=$(real_home_phys "$HOME/.claude"); then :
  elif [ $? -eq 2 ]; then
    echo "ERROR: refusing a wet uninstall — real-home check (b): \$HOME/.claude meets a dangling symlink or a . / .. segment in a missing tail ($_cp)" >&2
    return 1
  else _cp=$(squash_leading_slashes "$HOME/.claude"); fi
  _comps=""
  for _i in "${!M_ID[@]}"; do
    case "${M_PATH[$_i]}" in '{HOME}/'*) ;; *) continue ;; esac
    _t="${M_PATH[$_i]#'{HOME}/'}"
    while [ -n "$_t" ]; do
      _c="$_t"
      case "
$_comps
" in *"
$_c
"*) ;; *) _comps="$_comps
$_c" ;; esac
      case "$_t" in */*) _t="${_t%/*}" ;; *) _t="" ;; esac
    done
  done
  _allroots=""
  while IFS= read -r _r; do
    [ -n "$_r" ] || continue
    [ "$_home" = "$_r" ] && continue
    _rp=$(real_home_phys "$_r") || _rp=$(squash_leading_slashes "$_r")
    if [ "$_rp" = "/" ]; then _rc="/.claude"; else _rc="$_rp/.claude"; fi
    _t=$(real_home_phys "$_rc") && _rc="$_t"
    _roots="$_rp"
    while IFS= read -r _c; do
      [ -n "$_c" ] || continue
      if [ "$_rp" = "/" ]; then _t="/$_c"; else _t="$_rp/$_c"; fi
      _t=$(real_home_phys "$_t") || [ $? -eq 2 ] || continue
      _roots="$_roots
$_t"
    done <<< "$_comps"
    if [ "$_hp" = "$_rp" ]; then
      echo "ERROR: refusing a wet uninstall — real-home check (a): \$HOME resolves to $_hp, the real home $_rp" >&2
      return 1
    fi
    if [ "$_hp" != "$_home" ]; then
      while IFS= read -r _root; do
        if real_home_under "$_hp" "$_root"; then
          echo "ERROR: refusing a wet uninstall — real-home check (a): \$HOME $_home resolves to $_hp, inside the real home's $_root" >&2
          return 1
        fi
      done <<< "$_roots"
    fi
    if real_home_under "$_cp" "$_rc"; then
      echo "ERROR: refusing a wet uninstall — real-home check (b): \$HOME/.claude resolves to $_cp, under the real $_rc" >&2
      return 1
    fi
    for _i in "${!M_ID[@]}"; do
      [ "${M_CLASS[$_i]}" = keep ] && continue
      _t=$(m_path "$_i")
      [ "$_t" = "-" ] && continue
      real_home_target_ok "${M_ID[$_i]}" "$_t" "$_hp" "$_roots" || return 1
    done
    real_home_target_ok "git hooks dir" "$(resolve_native_hooks_dir)" "$_hp" "$_roots" || return 1
    if [ -n "${HIMMELCTL_SYSTEMD_USER_UNIT_DIR:-}" ]; then
      real_home_target_ok HIMMELCTL_SYSTEMD_USER_UNIT_DIR "$HIMMELCTL_SYSTEMD_USER_UNIT_DIR" "$_hp" "$_roots" || return 1
    fi
    _allroots="$_allroots
$_roots"
  done <<< "$_homes"
  for _i in "${!M_ID[@]}"; do
    [ "${M_CLASS[$_i]}" = keep ] && continue
    _t=$(m_path "$_i")
    [ "$_t" = "-" ] && continue
    real_home_spelling_ok "${M_ID[$_i]}" "$_t" || return 1
  done
  if [ -n "${HIMMELCTL_SYSTEMD_USER_UNIT_DIR:-}" ]; then
    real_home_spelling_ok HIMMELCTL_SYSTEMD_USER_UNIT_DIR "$HIMMELCTL_SYSTEMD_USER_UNIT_DIR" || return 1
  fi
  RH_HP="$_hp"
  RH_ROOTS="$_allroots"
  RH_ARMED=1
  return 0
}

if [ "$SOURCE_ONLY" -eq 1 ]; then
  # shellcheck disable=SC2317  # the exit is reached only when --source-only is EXECUTED rather than sourced
  return 0 2>/dev/null || exit 0
fi

if [ "$DRY_RUN" -eq 0 ] && [ "${HIMMEL_UNINSTALL_REAL_HOME:-0}" != "1" ]; then
  _live_marker=""
  for _m in "$HOME/.claude/.credentials.json" "$HOME/.claude.json" "$HOME/.codex"; do
    [ -e "$_m" ] && { _live_marker="$_m"; break; }
  done
  if [ -z "$_live_marker" ]; then
    for _m in "$HOME"/.ssh/id_*; do
      [ -e "$_m" ] || continue
      _live_marker="$_m"
      break
    done
  fi
  if [ -z "$_live_marker" ] && [ -e "$HOME/.gitconfig" ]; then
    _live_marker="$HOME/.gitconfig"
  fi
  if [ -n "$_live_marker" ]; then
    echo "ERROR: refusing a wet uninstall — found $_live_marker" >&2
    echo "  This \$HOME ($HOME) looks like a live operator profile, not a test" >&2
    echo "  fixture. A wet uninstall here is refused by default" >&2
    echo "  (a test run once swept a real HOME)." >&2
    echo "" >&2
    echo "  If this really IS the machine to offboard, re-run from your OWN" >&2
    echo "  shell with: HIMMEL_UNINSTALL_REAL_HOME=1 bash scripts/uninstall.sh ..." >&2
    echo "  Otherwise, pass --dry-run to preview without touching anything." >&2
    exit 3
  fi
fi

if [ "$DRY_RUN" -eq 0 ] && ! real_home_check; then
  exit 3
fi

_INDEX_START=$(index_start_paths) || _INDEX_LOST=2

LEDGER_OK=0
_LEDGER_PROTECTED=""
if command -v jq >/dev/null 2>&1; then
  # shellcheck source=lib/provenance-read.sh
  . "$SCRIPT_DIR/lib/provenance-read.sh"
  if [ "$ONLY_PROJECT" -eq 1 ]; then prov_read_load "$(canon_path_native "$PWD")"; else prov_read_load; fi
  trap 'prov_read_cleanup; rm -f "${_ledger_owned:-}"' EXIT
  _prov_ledger_path="$(prov_ledger_path 2>/dev/null || true)"
  case "$PROV_READ_STATE" in
    ok)
      LEDGER_OK=1
      echo "provenance: ledger $_prov_ledger_path — $PROV_READ_ROWS rows ($PROV_READ_BAD_ROWS skipped)"
      if [ "$PROV_READ_PARTIAL" -eq 1 ]; then
        echo "provenance: the last install did not finish (no install-end); proceeding"
      fi
      ;;
    *)
      echo "provenance: no ledger at $_prov_ledger_path; pre-existing units cannot be told from himmel's — the six overwrite-prone rows are kept"
      case "$PROV_READ_STATE" in
        unparsable|foreign) echo "  ($PROV_READ_REASON)" ;;
      esac
      ;;
  esac
else
  _prov_ledger_path="${HIMMEL_PROVENANCE_DIR:-$HOME/.himmel}/provenance.jsonl"
  echo "provenance: no ledger at $_prov_ledger_path; pre-existing units cannot be told from himmel's — the six overwrite-prone rows are kept"
  echo "  (jq is not installed; the ledger cannot be read)"
fi

if command -v jq >/dev/null 2>&1 && [ -z "${HIMMEL_UNINSTALL_REPO_ROOT:-}" ] \
    && [ -f "$REPO_ROOT/bundle.json" ] \
    && jq -e --arg m "$BUNDLE_MARKER" '.marker == $m' "$REPO_ROOT/bundle.json" >/dev/null 2>&1; then
  IS_STANDALONE_BUNDLE=1
  _clone_root=""
  if [ "$LEDGER_OK" -eq 1 ]; then
    _clone_root="$(prov_last_himmel_root "$_prov_ledger_path" 2>/dev/null || true)"
  fi
  if [ -z "$_clone_root" ]; then
    _clone_root="$(jq -r '.himmel_root // empty' "$REPO_ROOT/bundle.json" 2>/dev/null)"
  fi
  [ -n "$_clone_root" ] && CLONE_ROOT="$_clone_root"
fi

_ledger_unknown_rows=0
if [ "$LEDGER_OK" -eq 1 ]; then
  _known_ids=$(printf '%s\n' "${M_ID[@]}" | jq -R -s 'split("\n") | map(select(length>0))')
  _ledger_unknown_rows=$(jq -R -s --argjson known "$_known_ids" '
      split("\n") | map(select(length>0)) | map(try fromjson catch null) | map(select(. != null))
      | map(.manifest_row // empty) | map(select(. != "")) | unique
      | (. - $known) | length
    ' "$_prov_ledger_path" 2>/dev/null)
  case "$_ledger_unknown_rows" in ''|*[!0-9]*) _ledger_unknown_rows=0 ;; esac
  if [ "$_ledger_unknown_rows" -gt 0 ]; then
    echo "provenance: $_ledger_unknown_rows ledger row(s) reference a manifest row no longer in $MANIFEST_FILE"
  fi
fi

echo "==> himmel uninstall (offboard)"
echo ""
print_plan() {
echo "This will:"
if class_removes "$_ix_bproc"; then
  echo "  1. stop the telegram bun bridge (if running)"
else
  echo "  1. keep the telegram bun bridge running (manifest class ${M_CLASS[$_ix_bproc]})"
fi
if [ "$LEDGER_OK" -eq 1 ] && class_removes "$_ix_bproc"; then
  echo "     and disable + remove the telegram-bridge systemd unit the ledger recorded (linger only if it was not already on)"
  if class_removes "$_ix_bagent"; then
    echo "     and unload the recorded Telegram LaunchAgent on macOS, restoring any previous file"
  fi
fi
if class_removes "$_ix_channel" && class_removes "$_ix_bridge"; then
  echo "  2. REMOVE telegram pairing + bridge state (--purge-state):"
  echo "       $CHANNEL_DIR   (bot-token .env + access.json)"
  echo "       $BRIDGE_ROOT   (sessions, inbox/outbox, supervisor state)"
elif class_removes "$_ix_channel" || class_removes "$_ix_bridge"; then
  echo "  2. telegram pairing + bridge state, per manifest class:"
  if class_removes "$_ix_channel"; then echo "       REMOVE $CHANNEL_DIR"
  else echo "       keep   $CHANNEL_DIR (manifest class ${M_CLASS[$_ix_channel]})"; fi
  if class_removes "$_ix_bridge"; then echo "       REMOVE $BRIDGE_ROOT"
  else echo "       keep   $BRIDGE_ROOT (manifest class ${M_CLASS[$_ix_bridge]})"; fi
elif [ "$KEEP_TELEGRAM_STATE" -eq 1 ]; then
  echo "  2. keep telegram state (--keep-telegram-state)"
elif state_removed; then
  echo "  2. keep telegram pairing + bridge state (manifest class keep):"
  echo "       $CHANNEL_DIR"
  echo "       $BRIDGE_ROOT"
elif [ "${M_CLASS[$_ix_channel]}" = state ] && [ "${M_CLASS[$_ix_bridge]}" = state ]; then
  echo "  2. KEEP telegram pairing + bridge state (pass --purge-state to remove it):"
  echo "       $CHANNEL_DIR"
  echo "       $BRIDGE_ROOT"
else
  echo "  2. keep telegram pairing + bridge state, per manifest class:"
  for _ix2 in "$_ix_channel:$CHANNEL_DIR" "$_ix_bridge:$BRIDGE_ROOT"; do
    if [ "${M_CLASS[${_ix2%%:*}]}" = state ]; then
      echo "       keep   ${_ix2#*:} (manifest class state; --purge-state removes it)"
    else
      echo "       keep   ${_ix2#*:} (manifest class ${M_CLASS[${_ix2%%:*}]})"
    fi
  done
fi
if [ "$SKIP_TASKS" -eq 1 ]; then
  echo "  3. keep scheduled jobs (--skip-tasks)"
elif ! class_removes "$_ix_jobs"; then
  echo "  3. keep scheduled jobs (manifest class ${M_CLASS[$_ix_jobs]})"
else
  echo "  3. remove HIMMEL-Resume-* scheduled jobs"
  if [ "$LEDGER_OK" -eq 1 ]; then
    echo "     and the cron/at jobs the ledger recorded a cadence arm adding (exact recorded names only)"
  fi
fi
if [ "$SKIP_PLUGINS" -eq 1 ]; then
  echo "  4. keep Claude plugins (--skip-plugins)"
elif ! class_removes "$_ix_plug"; then
  echo "  4. keep Claude plugins (manifest class ${M_CLASS[$_ix_plug]})"
else
  echo "  4. uninstall installed Claude plugins from himmel-owned marketplaces"
  echo "     (project/local: current project only; USER-SCOPE: affects every repo on this machine; fallback scope: $PLUGIN_SCOPE)"
fi
if [ "$SKIP_HOOKS" -eq 1 ]; then
  echo "  5. keep git hooks (--skip-hooks)"
elif ! class_removes "$_ix_ghooks"; then
  echo "  5. keep git hooks (manifest class ${M_CLASS[$_ix_ghooks]})"
else
  echo "  5. uninstall this repo's git hooks (pre-commit/pre-push/commit-msg)"
  if class_removes "$_ix_hbak"; then
    echo "     and restore any of your own hooks himmel displaced (<hook>.himmel-backup -> <hook>)"
  else
    echo "     keep displaced hook backups (manifest class ${M_CLASS[$_ix_hbak]})"
  fi
  if class_removes "$_ix_review"; then echo "     and remove this repo's code review settings from .git/config (himmel.codeReview, himmel.coderabbit)"; fi
fi
if [ "$SKIP_SETTINGS" -eq 1 ]; then
  echo "  6. keep user- and current-project settings.json wiring, the working-principles blocks and the hud config (--skip-settings)"
else
  if class_removes "$_ix_settings"; then
    echo "  6. unwire ~/.claude/settings.json (statusLine, HIMMEL_REPO,"
    echo "     LUNA_VAULT_PATH, HANDOVER_DIR, UNIVERSAL hooks — non-himmel keys untouched)"
  else
    echo "  6. keep ~/.claude/settings.json (manifest class ${M_CLASS[$_ix_settings]})"
  fi
  if class_removes "$_ix_pset"; then
    echo "     and current-project settings: $PWD/.claude/settings.json (himmel's own checkout excluded)"
    if [ "$LEDGER_OK" -eq 1 ]; then
      echo "     and every other project's settings the ledger recorded (himmel's own checkout excluded)"
    fi
  else
    echo "     keep current-project settings (manifest class ${M_CLASS[$_ix_pset]})"
  fi
  for _ix2 in "$_ix_ucm" "$_ix_uam" "$_ix_ugm"; do
    if class_removes "$_ix2"; then
      echo "     and strip himmel's working-principles block from $(m_path "$_ix2") (your own text untouched)"
    else
      echo "     keep $(m_path "$_ix2") (manifest class ${M_CLASS[$_ix2]})"
    fi
  done
  if class_removes "$_ix_hud"; then
    echo "     and remove himmel's claude-hud config: $(m_path "$_ix_hud")"
  else
    echo "     keep the claude-hud config (manifest class ${M_CLASS[$_ix_hud]})"
  fi
fi
if [ "$SKIP_PLUGINS" -eq 1 ]; then
  echo "  7. keep Claude marketplaces (--skip-plugins)"
elif ! class_removes "$_ix_mkt"; then
  echo "  7. keep Claude marketplaces (manifest class ${M_CLASS[$_ix_mkt]})"
else
  echo "  7. remove Claude marketplaces with no remaining installed plugins"
fi
if class_removes "$_ix_cache"; then
  echo "  8. REMOVE the himmelctl cache + state: $HIMMEL_CACHE_DIR"
  echo "     (install-profile.json, state.json — a re-install would otherwise"
  echo "     start from the previous install's profile)"
else
  echo "  8. keep the himmelctl cache + state (manifest class ${M_CLASS[$_ix_cache]}): $HIMMEL_CACHE_DIR"
fi
if [ "$LEDGER_OK" -eq 1 ] && [ "$PURGE_STATE" -eq 1 ]; then
  echo "  9. (--purge-state) also REMOVE the provenance ledger + its backups: $(prov_dir 2>/dev/null || true)"
fi
echo ""

echo "Footprint (scripts/install/uninstall-manifest.tsv):"
for _mi in "${!M_ID[@]}"; do
  m_applies "$_mi" || continue
  case "${M_CLASS[$_mi]}" in
    keep) _disp="NEVER " ;;
    *)
      if step_skipped "${M_STEP[$_mi]}"; then _disp="SKIP  "
      elif class_removes "$_mi"; then
        _disp="REMOVE"
        [ "${M_ID[$_mi]}" = "git-hook-backups" ] && _disp="RESTORE"
        if [ "${M_ID[$_mi]}" = "qmd-fork" ]; then
          _disp="MAY ASK"
          if [ "$DRY_RUN" -eq 1 ] || [ ! -t 0 ] || [ ! -t 1 ] \
              || { [ "$YES" -eq 1 ] && [ "$ASK_SEARCH_TOOL" -eq 0 ]; }; then _disp="KEEP  "; fi
        fi
        case "${M_ID[$_mi]}" in user-claude-md|user-agents-md|user-gemini-md) _disp="STRIP " ;; esac
      else _disp="KEEP  "; fi ;;
  esac
  _mp=$(m_path "$_mi")
  [ "$_mp" = "-" ] && _mp="(${M_ID[$_mi]})"
  [ "${M_ID[$_mi]}" = "himmel-clone" ] && [ ! -e "$_mp" ] && _mp="$_mp (not present)"
  echo "  $_disp  $_mp — $(m_what "$_mi")"
done
if ! state_removed; then
  echo "  (operator state is KEPT by default; --purge-state also removes the KEEP rows tagged state, and may ask about the qmd search tool)"
fi
echo ""
}
if [ "$ONLY_PROJECT" -eq 1 ]; then
  echo "This takes himmel out of one project: $PWD"
  echo "  its git hooks (your own are put back), its settings, its plugins at project scope and the scripts himmel copied in"
  echo "  Every other project and himmel on this computer stay as they are."
  echo ""
else
  print_plan
fi

_TTY_FD8=0
if [ -t 0 ] && [ -t 1 ]; then exec 8<&0; _TTY_FD8=1; fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "(dry-run — nothing will be executed)"
elif [ "$YES" -ne 1 ]; then
  if [ -t 0 ] && [ -t 1 ]; then
    printf "Proceed? [y/N] "
    read -r _ans
    case "$_ans" in
      [yY]|[yY][eE][sS]) : ;;
      *) echo "Aborted."; exit 2 ;;
    esac
  else
    echo "ERROR: non-interactive run without --yes — aborting (fail-closed)." >&2
    echo "  Re-run with --yes to confirm, or --dry-run to preview." >&2
    exit 2
  fi
fi
echo ""

# shellcheck disable=SC2034  # read by prov_read_session_begin in provenance-read.sh
PROV_READ_UNKNOWN_ROWS="$_ledger_unknown_rows"
if [ "$LEDGER_OK" -eq 1 ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    prov_read_session_begin dry ${_ORIG_ARGV[@]+"${_ORIG_ARGV[@]}"}
  else
    prov_read_session_begin wet ${_ORIG_ARGV[@]+"${_ORIG_ARGV[@]}"}
  fi
fi

ledger_report_kept_units() {
  local _kind="$1" _units _unit_json _unit _verdict _action _reason _label _unverified=0
  _units=$(prov_read_units --kind "$_kind")
  while IFS= read -r _unit_json; do
    [ -z "$_unit_json" ] && continue
    _verdict=$(prov_read_verdict "$_unit_json") || continue
    _action="${_verdict%% *}"; _reason="${_verdict#* }"
    if [ "$_action" = "remove" ]; then
      [ "$_reason" = "ours-unverified" ] && _unverified=$((_unverified + 1))
      continue
    fi
    _unit=$(printf '%s' "$_unit_json" | jq -r '.unit')
    case "$_reason" in
      preexisted)          _label="was already yours" ;;
      user-modified)       _label="changed since install" ;;
      already-absent)      _label="already removed" ;;
      identity-unreadable) _label="could not verify" ;;
      *)                   _label="$_reason" ;;
    esac
    echo "  kept ($_label): $_unit"
    prov_read_outcome kept "$_unit_json" "$_reason"
  done <<EOF
$_units
EOF
  [ "$_unverified" -gt 0 ] && echo "  ($_unverified removed without identity verification — legacy record)"
}

_SAVED_LIVE=$'\n'
save_live_next() {
  local n=2
  _side="$1.himmel-uninstall-backup"
  case "$_SAVED_LIVE" in *$'\n'"$1"$'\n'*)
    while [ -e "$_side" ] || [ -L "$_side" ]; do _side="$1.$n.himmel-uninstall-backup"; n=$((n + 1)); done ;;
  esac
  save_live_copy "$1" "$_side" || return 1
  _SAVED_LIVE="$_SAVED_LIVE$1"$'\n'
}

save_live_copy() {
  local live="$1" side="$2" half="$1.himmel-uninstall-backup.tmp" tmp
  [ -n "$live" ] && [ -f "$live" ] && [ ! -L "$side" ] || return 1
  for tmp in "$half".*; do
    case "${tmp##*.}" in *[!0-9]*) continue ;; esac
    kill -0 "${tmp##*.}" 2>/dev/null || guarded run rm -f -- "$tmp"
  done
  if [ -e "$side" ]; then
    [ ! -L "$live" ] && [ -f "$side" ] && [ ! "$side" -ef "$live" ] && cmp -s -- "$live" "$side"
    return
  fi
  tmp="$half.$$"
  guarded run rm -f -- "$tmp" || return 1
  cp -p -- "$live" "$tmp" 2>/dev/null && cmp -s -- "$live" "$tmp" && guarded run mv -n -- "$tmp" "$side"
  guarded run rm -f -- "$tmp"
  [ ! -L "$side" ] && [ -f "$side" ] && cmp -s -- "$live" "$side"
}

ledger_apply_unit() {
  local u="$1" _step="${2:-[6/8]}" verdict action reason unit backup _ans _apply_args _live _side
  if ! verdict=$(prov_read_verdict "$u"); then
    if prov_sha_text probe >/dev/null; then fail_step "$_step ledger verdict: could not read current state for a unit"
    else fail_step "$_step ledger verdict: the checksum program of this computer does not work (sha256sum, or shasum where that is missing), so your files cannot be compared with the install record"; fi
    return 0
  fi
  action="${verdict%% *}"; reason="${verdict#* }"
  unit=$(printf '%s' "$u" | jq -r 'if .kind == "block" then (.path // .unit // "?") else (.unit // .path // "?") end')
  _apply_args=()
  [ "$DRY_RUN" -eq 1 ] && _apply_args=(--dry-run)
  case "$action" in
    skip|heuristic)
      return 0 ;;
    remove)
      backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
      if prov_read_apply "$u" remove ${_apply_args[@]+"${_apply_args[@]}"}; then
        [ "$DRY_RUN" -eq 0 ] && echo "  removed $unit"
        prov_read_outcome removed "$u" "$reason" "$backup"
      else
        echo "  WARN: could not remove $unit" >&2
        fail_step "$_step ledger remove: $unit"
        prov_read_outcome failed "$u" "step-failed" "$backup"
      fi
      return 0 ;;
    restore)
      backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
      if prov_read_apply "$u" restore ${_apply_args[@]+"${_apply_args[@]}"}; then
        [ "$DRY_RUN" -eq 0 ] && echo "  restored $unit (from $backup)"
        prov_read_outcome restored "$u" "$reason" "$backup"
      else
        echo "  WARN: could not restore $unit" >&2
        fail_step "$_step ledger restore: $unit"
        prov_read_outcome failed "$u" "step-failed" "$backup"
      fi
      _LEDGER_PROTECTED="$_LEDGER_PROTECTED
$unit"
      return 1 ;;
    *)
      if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY: would keep $unit ($reason)"
      else
        echo "  kept $unit ($reason)"
        if [ "$(printf '%s' "$u" | jq -r '.kind')" = "block" ]; then
          case "$reason" in
            user-modified|block-malformed)
              echo "    remove himmel's block by hand: delete the lines from <!-- BEGIN HIMMEL:working-principles --> through <!-- END HIMMEL:working-principles --> in $unit" ;;
          esac
        fi
        if [ "$reason" = "user-modified" ] && [ "$YES" -ne 1 ] && [ "$_TTY_FD8" -eq 1 ] \
           && [ "$(printf '%s' "$u" | jq -r '.kind')" != "block" ]; then
          backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
          if [ -n "$backup" ] && [ -r "$backup" ]; then
            printf "  %s changed since install -- [k]eep / [r]estore what you had before himmel (your current file is saved first)? [k] " "$unit"
            read -r _ans <&8
            case "$_ans" in
              [rR]*)
                _live=$(printf '%s' "$u" | jq -r '.path // empty')
                if save_live_next "$_live"; then
                  echo "  saved your current $unit to $_side"
                  if prov_read_apply "$u" restore; then
                    echo "  restored $unit (from $backup)"
                    prov_read_outcome restored "$u" "user-modified" "$backup"
                  else
                    echo "  WARN: could not restore $unit" >&2
                    fail_step "$_step ledger restore: $unit"
                    prov_read_outcome failed "$u" "step-failed" "$backup"
                  fi
                else
                  echo "  WARN: could not save your current $unit to $_side -- not restoring" >&2
                  fail_step "$_step ledger restore: $unit (live-bytes save failed)"
                  prov_read_outcome failed "$u" "step-failed" "$backup"
                fi
                _LEDGER_PROTECTED="$_LEDGER_PROTECTED
$unit"
                return 1 ;;
            esac
          else
            printf "  %s changed since install -- [k]eep / [d]elete anyway (your current file is saved first)? [k] " "$unit"
            read -r _ans <&8
            case "$_ans" in
              [dD]*)
                _live=$(printf '%s' "$u" | jq -r '.path // empty')
                if save_live_next "$_live"; then
                  echo "  saved your current $unit to $_side"
                  if prov_read_apply "$u" remove --link; then
                    echo "  removed $unit"
                    prov_read_outcome removed "$u" "user-modified" "$backup"
                  else
                    echo "  WARN: could not remove $unit" >&2
                    fail_step "$_step ledger remove: $unit"
                    prov_read_outcome failed "$u" "step-failed" "$backup"
                  fi
                  return 0
                fi
                echo "  WARN: could not save your current $unit to $_side -- not deleting" >&2
                fail_step "$_step ledger remove: $unit (live-bytes save failed)"
                prov_read_outcome failed "$u" "step-failed" "$backup"
                _LEDGER_PROTECTED="$_LEDGER_PROTECTED
$unit"
                return 1 ;;
            esac
          fi
        fi
      fi
      prov_read_outcome kept "$u" "$reason"
      case "$reason" in
        user-modified|no-backup)
          if printf '%s' "$u" | jq -e '
            .row == "plugin-flags" or
            (.row == "adopter-scripts" and ((.path // "") | endswith("/.gitignore"))) or
            (.kind == "json-key" and ((.unit // "") | startswith("/enabledPlugins/") or startswith("/extraKnownMarketplaces/")))
          ' >/dev/null; then
            echo "  NOT touched: $(printf '%s' "$u" | jq -r '.path') $unit ($reason)"
            fail_step "$_step NOT touched: $unit ($reason)"
          fi ;;
      esac
      _LEDGER_PROTECTED="$_LEDGER_PROTECTED
$unit"
      return 1 ;;
  esac
}

ledger_job_markers() {
  [ "$LEDGER_OK" -eq 1 ] || return 0
  local _unit_json _verdict
  prov_read_units --kind job \
    | jq -c --arg s "$1" 'select(.ours == true and (.fields.scheduler // "") == $s)' \
    | while IFS= read -r _unit_json; do
        [ -z "$_unit_json" ] && continue
        _verdict=$(prov_read_verdict "$_unit_json") || continue
        [ "${_verdict%% *}" = "remove" ] || continue
        printf '%s' "$_unit_json" | jq -r '.unit // empty'
      done \
    | grep -E '^HIMMEL-[A-Za-z0-9._-]+$' || true
}

ledger_job_kept_markers() {
  if [ "$LEDGER_OK" -ne 1 ]; then
    [ ! -e "$_prov_ledger_path" ] && [ ! -L "$_prov_ledger_path" ]
    return
  fi
  local _uj _verdict _units
  _units=$(prov_read_units --kind job) || return 1
  _units=$(jq -c --arg s "$1" 'select((.fields.scheduler // "") == $s)' <<<"$_units") || return 1
  while IFS= read -r _uj; do
    [ -z "$_uj" ] && continue
    _verdict=$(prov_read_verdict "$_uj") || _verdict=""
    [ "${_verdict%% *}" = "remove" ] && continue
    printf '%s' "$_uj" | jq -r '.unit // empty' || return 1
  done <<<"$_units"
}

ledger_job_report_kept() {
  local _units _unit_json _marker _scheduler _noun _verdict _action _reason
  _units=$(prov_read_units --kind job)
  while IFS= read -r _unit_json; do
    [ -z "$_unit_json" ] && continue
    _verdict=$(prov_read_verdict "$_unit_json") || _verdict="keep identity-unreadable"
    _action="${_verdict%% *}"; _reason="${_verdict#* }"
    [ "$_action" = "remove" ] && continue
    _marker=$(printf '%s' "$_unit_json" | jq -r '.unit // empty')
    [ -n "$_marker" ] || continue
    _scheduler=$(printf '%s' "$_unit_json" | jq -r '.fields.scheduler // ""')
    case "$_scheduler" in cron) _noun="cron line" ;; at) _noun="at job" ;; *) _noun="job" ;; esac
    echo "  kept $_noun $_marker ($_reason)"
    ledger_job_outcome "$_marker" kept "$_reason"
  done <<EOF
$_units
EOF
}

job_line_marker() {
  local _l="$1" _m
  _l="${_l%"${_l##*[![:space:]]}"}"
  while IFS= read -r _m; do
    [ -n "$_m" ] || continue
    case "$_l" in
      *" # $_m"|"# $_m") printf '%s\n' "$_m"; return 0 ;;
    esac
  done <<EOF
$2
EOF
  return 1
}

cron_strip_recorded() {
  local _line
  while IFS= read -r _line || [ -n "$_line" ]; do
    if job_line_marker "$_line" HIMMEL-TmpReap >/dev/null; then
      [ "$2" -eq 1 ] || printf '%s\n' "$_line"
      continue
    fi
    case "$_line" in *HIMMEL-Resume-*) continue ;; esac
    job_line_marker "$_line" "$1" >/dev/null && continue
    printf '%s\n' "$_line"
  done
  return 0
}

ledger_job_outcome() {
  local _uj
  _uj=$(prov_read_units --kind job | jq -c --arg m "$1" 'select(.unit == $m)' | head -n 1)
  [ -n "$_uj" ] && prov_read_outcome "$2" "$_uj" "$3"
  return 0
}

crontab_rows() (
  export LC_ALL=C
  crontab -l
  _r=$?
  printf x
  exit "$_r"
)

ledger_teardown_bridge_agent() {
  local plist entry="" verdict target status=0 service_not_found=113
  plist=$(m_path "$_ix_bagent")
  target="gui/$UID/com.himmel.telegram-bridge"
  if [ "$LEDGER_OK" -eq 1 ]; then
    entry=$(prov_read_units --row bridge-launchagent --kind file --path "$plist")
  fi
  if [ ! -e "$plist" ] && [ ! -L "$plist" ]; then
    if [ -n "$entry" ] && launchctl print "$target" >/dev/null 2>&1 && ! run launchctl bootout "$target"; then
      fail_step "[1/8] could not unload $target"
    fi
    return 0
  fi
  if [ -z "$entry" ]; then
    echo "  kept $plist (no install record)"
    return 0
  fi
  verdict=$(prov_read_verdict "$entry") || { fail_step "[1/8] cannot check $plist"; return 0; }
  case "$verdict" in
    "remove ours"|"restore ours") ;;
    *)
      echo "  kept $plist (${verdict#* })"
      prov_read_outcome kept "$entry" "${verdict#* }"
      return 0 ;;
  esac
  if ! run launchctl bootout "$target"; then
    launchctl print "$target" >/dev/null 2>&1 || status=$?
    if [ "$status" -ne "$service_not_found" ]; then
      fail_step "[1/8] could not unload $target, kept $plist"
      prov_read_outcome failed "$entry" "step-failed"
      return 0
    fi
  fi
  YES=1 ledger_apply_unit "$entry" "[1/8]" || true
}

ledger_teardown_bridge_unit() {
  local _upath _uj _verdict _act _regj _linger _steps_before
  _upath="${HIMMELCTL_SYSTEMD_USER_UNIT_DIR:-$HOME/.config/systemd/user}/telegram-bridge.service"
  _uj=$(prov_read_units --path "$_upath" --kind file | head -n 1)
  [ -n "$_uj" ] || return 0
  _verdict=$(prov_read_verdict "$_uj") || { fail_step "[1/8] telegram bridge unit: could not read current state of $_upath"; return 0; }
  _act="${_verdict%% *}"
  case "$_act" in
    remove|restore) ;;
    skip|heuristic) return 0 ;;
    *)
      YES=1 ledger_apply_unit "$_uj" "[1/8]" || true
      if [ "${_verdict#* }" = "user-modified" ] && [ -e "$_upath" ] && [ "$DRY_RUN" -ne 1 ]; then
        echo "  hand step: systemctl --user disable --now telegram-bridge.service, then remove $_upath"
      fi
      return 0 ;;
  esac
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "  kept $_upath (systemctl not on PATH — cannot disable the unit; disable and remove it by hand)"
    prov_read_outcome kept "$_uj" "no-systemctl"
    return 0
  fi
  if [ "$_act" = "remove" ]; then
    if ! run systemctl --user disable --now telegram-bridge.service; then
      echo "  WARN: systemctl --user disable --now telegram-bridge.service failed — unit file kept." >&2
      fail_step "[1/8] telegram bridge unit: could not disable telegram-bridge.service"
      prov_read_outcome failed "$_uj" "step-failed"
      return 0
    fi
  fi
  _steps_before=${#STEPS_INCOMPLETE[@]}
  ledger_apply_unit "$_uj" "[1/8]" || true
  [ "${#STEPS_INCOMPLETE[@]}" -gt "$_steps_before" ] && return 0
  if ! run systemctl --user daemon-reload; then
    echo "  WARN: systemd user manager reload failed — run it by hand." >&2
    fail_step "[1/8] telegram bridge unit: could not do the systemd user manager reload after removing the unit file"
  fi
  _regj=$(prov_read_units --kind unit | jq -c 'select(.unit == "telegram-bridge.service")' | head -n 1)
  [ -n "$_regj" ] || return 0
  _linger=$(printf '%s' "$_regj" | jq -r '.fields.linger_preexisted | if . == null then "null" else tostring end')
  if [ "$_linger" = "false" ]; then
    if command -v loginctl >/dev/null 2>&1; then
      if run loginctl disable-linger "${USER:-$(id -un)}"; then
        prov_read_outcome removed "$_regj" "linger-not-preexisting"
      else
        echo "  WARN: loginctl disable-linger failed — run it by hand." >&2
        fail_step "[1/8] telegram bridge unit: could not disable linger"
        prov_read_outcome failed "$_regj" "step-failed"
      fi
    else
      echo "  kept linger (loginctl not on PATH)"
      prov_read_outcome kept "$_regj" "no-loginctl"
    fi
  else
    echo "  kept linger (linger_preexisted=$_linger)"
    prov_read_outcome kept "$_regj" "linger-preexisted"
  fi
}

stop_bridge_supervisor_directly() {
  local _pidfile="$BRIDGE_ROOT/supervisor.pid" _pid _cmdline _waited
  [ -f "$_pidfile" ] || return 1
  _pid="$(cat "$_pidfile" 2>/dev/null)"
  case "$_pid" in
    ''|*[!0-9]*|0)
      echo "  WARN: $_pidfile does not hold a positive pid ('$_pid') — leaving it alone." >&2
      return 2 ;;
  esac
  if ! kill -0 "$_pid" 2>/dev/null; then
    echo "  supervisor.pid names pid $_pid, which is not running — nothing to stop."
    return 0
  fi
  if [ -r "/proc/$_pid/cmdline" ]; then
    _cmdline="$(tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)"
  else
    _cmdline="$(ps -p "$_pid" -o args= 2>/dev/null)"
  fi
  case " $_cmdline " in
    *' supervisor.ts '*|*'/supervisor.ts '*) ;;
    *)
      echo "  WARN: pid $_pid (supervisor.pid) is not the telegram supervisor ('${_cmdline:-unreadable}') — refusing to signal a recycled pid." >&2
      return 2 ;;
  esac
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: kill -TERM $_pid (telegram supervisor, no bundled scripts/telegram)"
    return 0
  fi
  kill -TERM "$_pid" 2>/dev/null
  _waited=0
  while kill -0 "$_pid" 2>/dev/null; do
    if [ "$_waited" -ge 5 ]; then
      echo "  WARN: pid $_pid still running 5s after TERM — bridge may still be running; check manually." >&2
      return 2
    fi
    sleep 1
    _waited=$((_waited + 1))
  done
  echo "  stopped telegram supervisor (pid $_pid) directly (no bundled scripts/telegram)."
  return 0
}

say_machine "[1/8] Stopping telegram bridge..."
class_removes "$_ix_bproc" && class_removes "$_ix_bagent" && ledger_teardown_bridge_agent
if [ "$LEDGER_OK" -eq 1 ] && class_removes "$_ix_bproc"; then
  ledger_teardown_bridge_unit
fi
if ! class_removes "$_ix_bproc"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_bproc]}): bridge left running."
  if [ -f "$BRIDGE_ROOT/supervisor.pid" ] \
      && { class_removes "$_ix_channel" || class_removes "$_ix_bridge"; }; then
    echo "  ERROR: the bridge is kept running (manifest class ${M_CLASS[$_ix_bproc]}) but its state would be removed:" >&2
    echo "    supervisor.pid exists under $BRIDGE_ROOT; step 2 would delete the state it is using." >&2
    echo "    Drop --purge-state, or stop the bridge first." >&2
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "  (dry-run) a wet run would halt here."
    else
      fail_step "[1/8] telegram bridge: kept running but its state would be removed"
    fi
  fi
elif [ ! -f "$BRIDGE_ROOT/supervisor.pid" ]; then
  echo "  no supervisor.pid under $BRIDGE_ROOT — bridge not running, skipping."
elif [ -f "$REPO_ROOT/scripts/telegram/supervisor.ts" ]; then
  if ! command -v bun >/dev/null 2>&1; then
    echo "  WARN: supervisor.pid exists but bun is not on PATH — cannot stop the bridge." >&2
    echo "  Find the supervisor and poller PIDs in $BRIDGE_ROOT/supervisor.pid and kill both manually." >&2
    fail_step "[1/8] telegram bridge: could not stop the supervisor"
  else
    run env BRIDGE_ROOT="$BRIDGE_ROOT" bun --cwd "$REPO_ROOT/scripts/telegram" supervisor.ts --kill
    _rc=$?
    if [ "$DRY_RUN" -eq 0 ] && [ "$_rc" -ge 2 ]; then
      echo "  WARN: supervisor --kill rc=$_rc — bridge may still be running; check manually." >&2
      fail_step "[1/8] telegram bridge: could not stop the supervisor"
    fi
  fi
else
  stop_bridge_supervisor_directly
  _rc=$?
  if [ "$_rc" -ge 2 ]; then
    fail_step "[1/8] telegram bridge: could not stop the supervisor"
  fi
fi
echo ""

say_machine "[2/8] Removing telegram pairing + bridge state..."
if [ "$HALTED" -eq 1 ]; then
  echo "  SKIPPED: step 1 could not stop the bridge — halted after an earlier failure"
  STEPS_INCOMPLETE+=("[2/8] telegram pairing + bridge state: skipped — halted after an earlier failure")
elif ! class_removes "$_ix_channel" && ! class_removes "$_ix_bridge"; then
  if [ "$KEEP_TELEGRAM_STATE" -eq 1 ]; then
    echo "  kept (--keep-telegram-state)."
  elif state_removed; then
    say_machine "  kept (manifest class keep): $CHANNEL_DIR, $BRIDGE_ROOT"
  else
    say_machine "  kept (operator state; pass --purge-state to remove): $CHANNEL_DIR, $BRIDGE_ROOT"
  fi
else
  for _ix_dir in "$_ix_channel" "$_ix_bridge"; do
    if [ "$_ix_dir" = "$_ix_channel" ]; then _dir="$CHANNEL_DIR"; else _dir="$BRIDGE_ROOT"; fi
    if [ "$HALTED" -eq 1 ]; then
      echo "  skipped: $_dir (halted after an earlier failure)"
      STEPS_INCOMPLETE+=("[2/8] telegram pairing + bridge state: $_dir skipped — halted after an earlier failure")
      continue
    fi
    if ! class_removes "$_ix_dir"; then
      say_machine "  kept (manifest class ${M_CLASS[$_ix_dir]}): $_dir"
      continue
    fi
    if suspicious_rm_path "$_dir"; then
      echo "  WARN: refusing to remove suspicious path: '$_dir'" >&2
      fail_step "[2/8] telegram pairing + bridge state: refused a suspicious path ('$_dir')"
      continue
    fi
    if [ -L "$_dir" ] && keep_for_index "$_dir"; then
      :
    elif [ -L "$_dir" ]; then
      if guarded run rm -f -- "$_dir"; then
        if [ "$DRY_RUN" -eq 0 ]; then
          echo "  removed symlink (link only): $_dir"
        fi
      else
        echo "  WARN: failed to remove $_dir — residue remains; remove it manually." >&2
        fail_step "[2/8] telegram pairing + bridge state: $_dir could not be removed"
      fi
    elif [ -d "$_dir" ] && keep_for_index "$_dir"; then
      :
    elif [ -d "$_dir" ]; then
      if guarded run rm -rf -- "$_dir"; then
        if [ "$DRY_RUN" -eq 0 ]; then
          echo "  removed: $_dir"
        fi
      else
        echo "  WARN: failed to remove $_dir — residue remains; remove it manually." >&2
        fail_step "[2/8] telegram pairing + bridge state: $_dir could not be removed"
      fi
    else
      echo "  absent, skipping: $_dir"
    fi
  done
  echo "  NOTE: deleting the local token does NOT revoke it — if decommissioning"
  echo "  the bot, revoke the token via @BotFather too."
fi
echo ""

say_machine "[3/8] Removing scheduled jobs (HIMMEL-Resume-*)..."
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[3/8] scheduled jobs: skipped — halted after an earlier failure")
elif [ "$SKIP_TASKS" -eq 1 ]; then
  echo "  kept (--skip-tasks)."
elif ! class_removes "$_ix_jobs"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_jobs]})."
else
  _found=0
  _query_failed=0
  _rec_cron=$(ledger_job_markers cron)
  _rec_at=$(ledger_job_markers at)
  _strip_tmpreap=1
  if ! _kept_cron=$(ledger_job_kept_markers cron); then
    _strip_tmpreap=0
    echo "  kept cron line HIMMEL-TmpReap, if there is one (the install record could not be read)"
  fi
  case $'\n'"$_kept_cron"$'\n' in *$'\n'HIMMEL-TmpReap$'\n'*) _strip_tmpreap=0 ;; esac
  [ "$LEDGER_OK" -eq 1 ] && ledger_job_report_kept
  if command -v atq >/dev/null 2>&1; then
    _atq_out=$(atq 2>&1)
    _atq_rc=$?
    if [ "$_atq_rc" -ne 0 ]; then
      _query_failed=1
      echo "  WARN: atq failed (rc=$_atq_rc) — cannot enumerate at jobs; they may remain." >&2
      fail_step "[3/8] scheduled jobs: could not enumerate at jobs"
    else
      while IFS= read -r _line; do
        [ -z "$_line" ] && continue
        _job_id=$(printf '%s' "$_line" | awk '{print $1}')
        [ -z "$_job_id" ] && continue
        _at_body=$(at -c "$_job_id" 2>/dev/null)
        _at_marker=""
        case "$_at_body" in
          *HIMMEL-Resume-*) _at_marker="HIMMEL-Resume-" ;;
          *)
            if [ -n "$_rec_at" ]; then
              while IFS= read -r _l; do
                _at_marker=$(job_line_marker "$_l" "$_rec_at") && break
                _at_marker=""
              done <<EOF
$_at_body
EOF
            fi ;;
        esac
        if [ -n "$_at_marker" ]; then
          _found=1
          if [ "$DRY_RUN" -eq 1 ]; then
            echo "DRY: atrm $_job_id"
            ledger_job_outcome "$_at_marker" removed ours
          elif atrm "$_job_id" 2>/dev/null; then
            echo "  removed at job: $_job_id ($_at_marker)"
            ledger_job_outcome "$_at_marker" removed ours
          else
            echo "  WARN: failed to remove at job: $_job_id" >&2
            fail_step "[3/8] scheduled jobs: could not remove at job $_job_id"
            ledger_job_outcome "$_at_marker" failed step-failed
          fi
        fi
      done <<EOF
$_atq_out
EOF
    fi
  fi
  if command -v crontab >/dev/null 2>&1; then
    _cron_err=$(mktemp)
    _cron_snap=$(crontab_rows 2>"$_cron_err")
    _cron_rc=$?
    _cron_out=$(printf '%s' "${_cron_snap%x}")
    if [ "$_cron_rc" -eq 0 ]; then
      _cron_hit=""
      while IFS= read -r _m; do
        [ -n "$_m" ] || continue
        while IFS= read -r _l; do
          if job_line_marker "$_l" "$_m" >/dev/null; then _cron_hit="$_cron_hit$_m"$'\n'; break; fi
        done <<EOF
$_cron_out
EOF
      done <<EOF
$_rec_cron
EOF
      _cron_do=0
      _cron_tmpreap=0
      _cron_resume=0
      while IFS= read -r _l; do
        if job_line_marker "$_l" HIMMEL-TmpReap >/dev/null; then _cron_tmpreap=1; continue; fi
        case "$_l" in *HIMMEL-Resume-*) _cron_resume=1 ;; esac
      done <<EOF
$_cron_out
EOF
      [ "$_strip_tmpreap" -eq 1 ] || _cron_tmpreap=0
      [ "$_cron_tmpreap" -eq 1 ] && _cron_do=1
      [ "$_cron_resume" -eq 1 ] && _cron_do=1
      [ -n "$_cron_hit" ] && _cron_do=1
      if [ "$_cron_do" -eq 1 ]; then
        _found=1
        if [ "$DRY_RUN" -eq 1 ]; then
          echo "DRY: crontab — strip lines containing HIMMEL-Resume- and the recorded jobs below"
          [ "$_cron_tmpreap" -eq 1 ] && echo "DRY: crontab — remove the HIMMEL-TmpReap row"
          while IFS= read -r _m; do
            [ -n "$_m" ] || continue
            echo "DRY: crontab — remove recorded cron job: $_m"
            ledger_job_outcome "$_m" removed ours
          done <<EOF
$_cron_hit
EOF
        else
          _cron_changed=0
          _cron_now=$(crontab_rows 2>/dev/null) || _cron_changed=1
          [ "$_cron_now" = "$_cron_snap" ] || _cron_changed=1
          if [ "$_cron_changed" -eq 0 ] && printf '%s\n' "$_cron_out" | cron_strip_recorded "$_rec_cron" "$_strip_tmpreap" | crontab -; then
            [ "$_cron_resume" -eq 1 ] && echo "  stripped HIMMEL-Resume-* lines from crontab"
            [ "$_cron_tmpreap" -eq 1 ] && echo "  stripped the HIMMEL-TmpReap row from crontab"
            while IFS= read -r _m; do
              [ -n "$_m" ] || continue
              echo "  removed cron job: $_m"
              ledger_job_outcome "$_m" removed ours
            done <<EOF
$_cron_hit
EOF
          else
            if [ "$_cron_changed" -eq 1 ]; then
              echo "  WARN: your crontab changed (or could not be re-read) while uninstall ran — not rewritten, so the edit is kept." >&2
              echo "  HIMMEL-Resume-* and recorded lines were not stripped; re-run uninstall." >&2
              fail_step "[3/8] scheduled jobs: crontab changed during uninstall"
            else
              echo "  WARN: failed to rewrite crontab — HIMMEL-Resume-* and recorded lines may remain." >&2
              fail_step "[3/8] scheduled jobs: could not rewrite crontab"
            fi
            while IFS= read -r _m; do
              [ -n "$_m" ] || continue
              ledger_job_outcome "$_m" failed step-failed
            done <<EOF
$_cron_hit
EOF
          fi
        fi
      fi
    elif [ "$_cron_rc" -eq 1 ] && [ -z "$_cron_out" ] && [[ "$(cat "$_cron_err")" =~ ^([^[:space:]]*crontab:\ )?no\ crontab\ for\ [^[:space:]]+$ ]]; then
      :
    else
      _query_failed=1
      echo "  WARN: crontab -l failed (rc=$_cron_rc) — cannot enumerate cron jobs;" >&2
      echo "  HIMMEL-Resume-* lines may remain." >&2
      fail_step "[3/8] scheduled jobs: could not enumerate crontab"
    fi
    rm -f "$_cron_err"
  fi
  [ "$_found" -eq 0 ] && [ "$_query_failed" -eq 0 ] && echo "  no matching scheduled jobs found."
fi
for _ix_cad in "$_ix_cadence_pipeline" "$_ix_cadence_qmd" "$_ix_cadence_graphmap" "$_ix_cadence_graphchoices" "$_ix_graph_choices_graphs"; do
  case "$_ix_cad" in
    "$_ix_cadence_pipeline") _cad_dir="$CADENCE_PIPELINE_DIR" ;;
    "$_ix_cadence_qmd")      _cad_dir="$CADENCE_QMD_DIR" ;;
    "$_ix_cadence_graphchoices") _cad_dir="$CADENCE_GRAPH_CHOICES_DIR" ;;
    "$_ix_graph_choices_graphs") _cad_dir="$GRAPH_CHOICES_GRAPHS_DIR" ;;
    *)                       _cad_dir="$CADENCE_GRAPHMAP_DIR" ;;
  esac
  if [ "$HALTED" -eq 1 ]; then
    echo "  skipped: $_cad_dir (halted after an earlier failure)"
    STEPS_INCOMPLETE+=("[3/8] scheduled jobs: $_cad_dir skipped — halted after an earlier failure")
    continue
  fi
  if [ "$SKIP_TASKS" -eq 1 ]; then
    echo "  kept (--skip-tasks): $_cad_dir"
    continue
  fi
  if ! class_removes "$_ix_cad"; then
    say_machine "  kept (manifest class ${M_CLASS[$_ix_cad]}): $_cad_dir"
    continue
  fi
  if suspicious_rm_path "$_cad_dir"; then
    echo "  WARN: refusing to remove suspicious path: '$_cad_dir'" >&2
    fail_step "[3/8] scheduled jobs: refused a suspicious path ('$_cad_dir')"
    continue
  fi
  if [ -L "$_cad_dir" ] && keep_for_index "$_cad_dir"; then
    :
  elif [ -L "$_cad_dir" ]; then
    if guarded run rm -f -- "$_cad_dir"; then
      [ "$DRY_RUN" -eq 0 ] && echo "  removed symlink (link only): $_cad_dir"
    else
      echo "  WARN: failed to remove $_cad_dir — residue remains; remove it manually." >&2
      fail_step "[3/8] scheduled jobs: $_cad_dir could not be removed"
    fi
  elif [ -d "$_cad_dir" ] && keep_for_index "$_cad_dir"; then
    :
  elif [ -d "$_cad_dir" ]; then
    if guarded run rm -rf -- "$_cad_dir"; then
      [ "$DRY_RUN" -eq 0 ] && echo "  removed: $_cad_dir"
    else
      echo "  WARN: failed to remove $_cad_dir — residue remains; remove it manually." >&2
      fail_step "[3/8] scheduled jobs: $_cad_dir could not be removed"
    fi
  else
    echo "  absent, skipping: $_cad_dir"
  fi
done
echo ""

_scope_map=""
_ledger_owned=""
_kept_plugins=""
_kept_settings='[]'
if [ "$LEDGER_OK" -eq 1 ] && [ "$HALTED" -eq 0 ] && [ "$SKIP_PLUGINS" -eq 0 ] &&
   { class_removes "$_ix_plug" || class_removes "$_ix_mkt"; }; then
  if _ledger_owned=$(mktemp "${TMPDIR:-/tmp}/himmel-uninstall-ledger-owned.XXXXXX"); then
    trap 'prov_read_cleanup; rm -f "${_ledger_owned:-}"' EXIT
    prov_read_owned "$_ledger_owned"
    prov_read_units --kind marketplace | jq -r 'select(.unit == "himmel" and .ours == false) | "marketplace-before\t" + .unit' | sort -u >> "$_ledger_owned"
  else
    _ledger_owned=""
    fail_step "[4/8] Claude plugins: could not create the ledger-owned handoff file"
  fi
fi
if [ "$HALTED" -eq 0 ] && [ "$SKIP_PLUGINS" -eq 0 ] && { class_removes "$_ix_plug" || class_removes "$_ix_mkt"; }; then
  if [ "$DRY_RUN" -eq 1 ] || [ "$ONLY_PROJECT" -eq 1 ]; then
    if _scope_map=$(mktemp "${TMPDIR:-/tmp}/himmel-uninstall-scope-map.XXXXXX"); then
      trap 'prov_read_cleanup; rm -f "${_scope_map:-}" "${_ledger_owned:-}"' EXIT
      if [ -d "$HIMMEL_CACHE_DIR" ] && [ ! -L "$HIMMEL_CACHE_DIR" ] &&
         ! suspicious_rm_path "$HIMMEL_CACHE_DIR" &&
         [ -f "$HIMMEL_CACHE_DIR/uninstall-scope-map" ] &&
         [ ! -L "$HIMMEL_CACHE_DIR/uninstall-scope-map" ] &&
         [ -r "$HIMMEL_CACHE_DIR/uninstall-scope-map" ]; then
        cat "$HIMMEL_CACHE_DIR/uninstall-scope-map" > "$_scope_map" 2>/dev/null || {
          : > "$_scope_map"
          echo "WARN: could not read $HIMMEL_CACHE_DIR/uninstall-scope-map; preview will show marketplace removals at the fallback scope rather than the recorded scopes." >&2
        }
      fi
    else
      _scope_map=""
      fail_step "[4/8] Claude plugins: could not create the scope-map handoff file"
    fi
  else
    _scope_map="$HIMMEL_CACHE_DIR/uninstall-scope-map"
    if [ -L "$HIMMEL_CACHE_DIR" ] || suspicious_rm_path "$HIMMEL_CACHE_DIR" || [ -L "$_scope_map" ] ||
       { [ -e "$HIMMEL_CACHE_DIR" ] && [ ! -d "$HIMMEL_CACHE_DIR" ]; }; then
      echo "WARN: using ephemeral scope-map handoff; removal scopes will not survive a halt because the cache path is not a usable directory for the handoff." >&2
      if _scope_map=$(mktemp "${TMPDIR:-/tmp}/himmel-uninstall-scope-map.XXXXXX"); then
        trap 'prov_read_cleanup; rm -f "${_scope_map:-}" "${_ledger_owned:-}"' EXIT
      else
        _scope_map=""
        fail_step "[4/8] Claude plugins: could not create the scope-map handoff file"
      fi
    elif mkdir -p "$HIMMEL_CACHE_DIR" && : >> "$_scope_map"; then
      :
    else
      _scope_map=""
      fail_step "[4/8] Claude plugins: could not create the scope-map handoff file"
    fi
  fi
fi

ledger_owned_hand_command() {
  printf '    remove by hand: bash %q --scope %q\n' \
    "$REPO_ROOT/scripts/machine-setup/uninstall-plugins.sh" "$PLUGIN_SCOPE"
}

echo "[4/8] Uninstalling Claude plugins..."
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[4/8] Claude plugins: skipped — halted after an earlier failure")
elif [ "$SKIP_PLUGINS" -eq 1 ]; then
  echo "  kept (--skip-plugins)."
elif ! class_removes "$_ix_plug"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_plug]})."
elif ! _claude_bin=$(resolve_tool claude); then
  report_unresolved "[4/8] Claude plugins" claude --skip-plugins
elif [ "$LEDGER_OK" -ne 1 ] && [ "$ONLY_PROJECT" -eq 1 ]; then
  echo "  kept (no ledger): plugins of this project cannot be told from those of the whole computer"
elif [ "$LEDGER_OK" -ne 1 ]; then
  echo "  kept (no ledger): himmel's template plugins"
  ledger_owned_hand_command
  if [ "$DRY_RUN" -ne 1 ] && [ "$YES" -ne 1 ] && [ -t 0 ] && [ -t 1 ]; then
    printf "  remove himmel's template plugins anyway? [y/N] "
    read -r _ans
    case "$_ans" in
      [yY]|[yY][eE][sS])
        echo "  using: $_claude_bin (fallback scope: $PLUGIN_SCOPE)"
        _plug_args=(--plugins-only --scope "$PLUGIN_SCOPE" --scope-map "$_scope_map")
        if ! PATH="$(dirname "$_claude_bin"):$PATH" \
            bash "$REPO_ROOT/scripts/machine-setup/uninstall-plugins.sh" ${_plug_args[@]+"${_plug_args[@]}"}; then
          echo "  WARN: uninstall-plugins.sh reported failures — re-run it directly to inspect." >&2
          fail_step "[4/8] Claude plugins: uninstall-plugins.sh reported failures"
        fi
        ;;
      *) : ;;
    esac
  fi
else
  echo "  using: $_claude_bin (fallback scope: $PLUGIN_SCOPE)"
  ledger_report_kept_units plugin
  _plug_ours_units=$(prov_read_units --kind plugin | { while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _pv=$(prov_read_verdict "$_u") || continue
    [ "${_pv%% *}" = "remove" ] && printf '%s\n' "$_u"
  done; })
  _plug_args=(--plugins-only --scope "$PLUGIN_SCOPE" --scope-map "$_scope_map" --ledger-owned "$_ledger_owned")
  [ "$DRY_RUN" -eq 1 ] && _plug_args+=(--dry-run)
  [ "$ONLY_PROJECT" -eq 0 ] || _plug_args+=(--no-kept-notes)
  if { _kept_plugins=$(PATH="$(dirname "$_claude_bin"):$PATH" \
      bash "$REPO_ROOT/scripts/machine-setup/uninstall-plugins.sh" "${_plug_args[@]}" --report-kept 3>&1 >&4 4>&-); } 4>&1; then
    _plug_outcome="removed"; _plug_reason="ours"
    if [ "$ONLY_PROJECT" -eq 0 ] && [ -n "$_kept_plugins" ] && [ "$_kept_plugins" != '[]' ]; then
      _shared_enables=$(jq -Rnc '
        [inputs | fromjson? | objects
         | select(.writer == "install-plugins.sh" and .scope == "project" and .iid and (.path | type == "string"))
         | select((.op == "register" and .kind == "marketplace" and .cli_scope == "local") or
                  (.op == "create" and .kind == "json-key" and
                   (.unit | strings | test("^/enabledPlugins(/|$)"))))]
        | group_by(.iid) | [.[] as $run | $run[] | select(.kind == "marketplace")
          | select(.path | endswith("/.claude/settings.local.json"))
          | (.path | rtrimstr(".local.json") + ".json") as $shared
          | select(any($run[]; .kind == "json-key" and .path == $shared))
          | {path: $shared, marketplace: .unit}] | unique
      ' "$_prov_ledger_path")
      _kept_settings=$(prov_read_units --kind marketplace | jq -sc \
        --argjson plugins "$_kept_plugins" --argjson shared "$_shared_enables" --arg user "$USER_SETTINGS" '
        . as $registrations | [$plugins[] as $p |
          (if $p.scope == "user" then $user, ($shared[] | select(.marketplace == $p.marketplace) | .path)
           elif $p.projectPath then $p.projectPath +
             (if $p.scope == "local" then "/.claude/settings.local.json" else "/.claude/settings.json" end)
           else empty end | {path: ., group: "enabledPlugins", key: $p.id}),
          ($registrations[] | select(.unit == $p.marketplace)
           | {path: (if .fields.cli_scope == "user" then $user else .path end),
              group: "extraKnownMarketplaces", key: .unit})
        ] | group_by(.path)[]' |
        while IFS= read -r _group; do
          _path=$(jq -r '.[0].path' <<< "$_group")
          _path=$(_prov_abs_path "$_path") || continue
          jq -c --arg path "$_path" '.[] | .path = $path' <<< "$_group"
        done | jq -sc '.')
    fi
  else
    echo "  WARN: uninstall-plugins.sh reported failures — re-run it directly to inspect." >&2
    fail_step "[4/8] Claude plugins: uninstall-plugins.sh reported failures"
    _plug_outcome="failed"; _plug_reason="step-failed"
  fi
  if [ -n "$_plug_ours_units" ]; then
    while IFS= read -r _u; do
      [ -z "$_u" ] && continue
      prov_read_outcome "$_plug_outcome" "$_u" "$_plug_reason"
    done <<EOF
$_plug_ours_units
EOF
  fi
fi
echo ""

if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] && [ "$SKIP_PLUGINS" -eq 0 ] && class_removes "$_ix_plug"; then
  while IFS= read -r _u; do
    [ "$HALTED" -eq 0 ] || break
    [ -n "$_u" ] || continue
    ledger_apply_unit "$_u" "[4/8]"
  done <<EOF
$(prov_read_units --row plugin-flags --kind file)
EOF
fi

echo "[5/8] Uninstalling git hooks (this repo)..."
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[5/8] git hooks: skipped — halted after an earlier failure")
elif [ "$SKIP_HOOKS" -eq 1 ]; then
  echo "  kept (--skip-hooks)."
elif ! class_removes "$_ix_ghooks"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_ghooks]})."
elif command -v git >/dev/null 2>&1 && ! _hooks_git_probe=$(env LC_ALL=C git -C "$HOOKS_REPO_ROOT" rev-parse --is-inside-work-tree 2>&1); then
  if _hooks_probe_dir="$(CDPATH='' cd -- "$HOOKS_REPO_ROOT" 2>/dev/null && pwd -P)" && [ -n "$_hooks_probe_dir" ]; then
    _hooks_found_git=0
    _hooks_unresolved_reason=""
    while :; do
      if [ -e "$_hooks_probe_dir/.git" ]; then
        _hooks_found_git=1
        break
      elif [ -L "$_hooks_probe_dir/.git" ]; then
        _hooks_found_git=1
        _hooks_unresolved_reason=" (a dangling .git symlink at $_hooks_probe_dir/.git)"
        break
      elif ! [ -r "$_hooks_probe_dir" ] || ! [ -x "$_hooks_probe_dir" ]; then
        _hooks_found_git=1
        _hooks_unresolved_reason=" (an inaccessible ancestor directory: $_hooks_probe_dir)"
        break
      fi
      _hooks_probe_parent="$(dirname "$_hooks_probe_dir")"
      [ "$_hooks_probe_parent" != "$_hooks_probe_dir" ] || break
      _hooks_probe_dir="$_hooks_probe_parent"
    done
  else
    _hooks_found_git=1
    _hooks_unresolved_reason=" (HOOKS_REPO_ROOT could not be resolved to an absolute path: $HOOKS_REPO_ROOT)"
  fi
  if [ "$_hooks_found_git" -eq 0 ]; then
    echo "  skipped: $HOOKS_REPO_ROOT is not a git work tree — no repo-local hooks to remove (run from the adopted project to remove its hooks)"
  else
    echo "  ERROR: could not confirm whether $HOOKS_REPO_ROOT is a git work tree — installed hooks cannot be ruled out.$_hooks_unresolved_reason" >&2
    echo "  git said: $_hooks_git_probe" >&2
    fail_step "[5/8] git hooks: hooks-repo git status unresolved"
  fi
else
  if ! remove_native_gate_hooks; then
    fail_step "[5/8] git hooks: native gate hook(s) survived removal"
  fi
  if ! _precommit_bin=$(resolve_tool pre-commit); then
    repo_has_framework_hooks; _rc=$?
    if [ "$_rc" -eq 0 ]; then
      report_unresolved "[5/8] git hooks" pre-commit --skip-hooks
    elif [ "$_rc" -eq 2 ]; then
      echo "  ERROR: cannot determine whether this repo carries framework hooks — the hooks directory did not resolve." >&2
      echo "  Put git on PATH and re-run." >&2
      fail_step "[5/8] git hooks: hook location unresolved — installed framework hooks cannot be ruled out"
    else
      note_step "\`pre-commit\` not found and this repo carries no framework hooks — nothing to uninstall"
    fi
  elif ! rh_helper_ok "pre-commit uninstall" "$(resolve_native_hooks_dir)" \
      "${PRE_COMMIT_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/pre-commit}"; then
    fail_step "[5/8] git hooks: pre-commit uninstall skipped — a path it writes fails the real-home check"
  else
    echo "  using: $_precommit_bin"
    for _hook_type in "" "pre-push" "commit-msg"; do
      if [ -n "$_hook_type" ]; then
        _cmd_args=(--hook-type "$_hook_type")
        _label="--hook-type $_hook_type"
      else
        _cmd_args=()
        _label="pre-commit (default)"
      fi
      if ! (cd "$HOOKS_REPO_ROOT" && run "$_precommit_bin" uninstall ${_cmd_args[@]+"${_cmd_args[@]}"}); then
        echo "  WARN: pre-commit uninstall $_label failed." >&2
        fail_step "[5/8] git hooks: pre-commit uninstall $_label failed"
      fi
    done
  fi
  if [ "$HALTED" -eq 0 ]; then
    if ! class_removes "$_ix_hbak"; then
      echo "  kept displaced hook backups (manifest class ${M_CLASS[$_ix_hbak]})."
    elif ! restore_hook_backups; then
      fail_step "[5/8] git hooks: could not restore your displaced hook(s) (<hook>.himmel-backup left in place)"
    fi
  fi
  if [ "$HALTED" -eq 0 ] && class_removes "$_ix_gexcl" && ! remove_git_exclude; then
    fail_step "[5/8] git hooks: himmel's lines are still in .git/info/exclude"
  fi
  if [ "$HALTED" -eq 0 ] && class_removes "$_ix_review" && ! remove_review_settings; then
    fail_step "[5/8] git hooks: himmel's code review settings are still in .git/config"
  fi
fi
echo ""

say_machine "[6/8] Unwiring ~/.claude/settings.json (statusLine, HIMMEL_REPO, LUNA_VAULT_PATH, HANDOVER_DIR, hooks)..."
HIMMEL_HOOK_PAT="$( . "$SCRIPT_DIR/lib/unwire-pretooluse-hooks.sh" >/dev/null 2>&1; printf '%s|%s|%s' "${_UNWIRE_PRE_PAT:-}" "${_UNWIRE_SS_PAT:-}" "${_UNWIRE_SE_PAT:-}" )"
[ "$HIMMEL_HOOK_PAT" = "||" ] && HIMMEL_HOOK_PAT=""
HIMMEL_SL_PAT="$( . "$SCRIPT_DIR/lib/unwire-statusline.sh" >/dev/null 2>&1; printf '%s' "${_UNWIRE_SL_PAT:-}" )"

himmel_wiring_lines() {
  local settings="$1" mask_hooks="${2:-0}" mask_sl="${3:-0}" mask_repo="${4:-0}" mask_vault="${5:-0}" mask_hd="${6:-0}"
  jq -r --arg pat "$HIMMEL_HOOK_PAT" --arg sl "$HIMMEL_SL_PAT" \
      --argjson mhooks "$mask_hooks" --argjson msl "$mask_sl" \
      --argjson mrepo "$mask_repo" --argjson mvault "$mask_vault" --argjson mhd "$mask_hd" '
    ((.hooks // {}) | to_entries[] | .key as $ev | (.value // [])[]? | (.hooks // [])[]?
      | (.command // "") | select(($mhooks==0) and test($pat)) | "hook \($ev): \(.)"),
    ((.statusLine.command? // "") | select(($msl==0) and test($sl)) | "statusLine: \(.)"),
    ((.env // {}) | to_entries[]
      | select(.key | IN("HIMMEL_REPO","LUNA_VAULT_PATH","HANDOVER_DIR"))
      | select(
          (.key=="HIMMEL_REPO" and ($mrepo==0)) or
          (.key=="LUNA_VAULT_PATH" and ($mvault==0)) or
          (.key=="HANDOVER_DIR" and ($mhd==0)))
      | "env.\(.key)=\(.value)")
  ' "$settings"
}

unwire_settings() {
  local settings="$1" helper _line _left _units _u _matched _seen_sl=0 _seen_hd=0 _kept_as _prot _c _mkts _snap
  local _mask_hooks=0 _mask_sl=0 _mask_repo=0 _mask_vault=0 _mask_hd=0
  _LEDGER_PROTECTED=""
  if ! rh_helper_ok "settings unwire" "$settings"; then
    fail_step "[6/8] settings unwire: skipped $settings — it fails the real-home check"
    return 0
  fi
  if [ "$LEDGER_OK" -eq 1 ]; then
    _units="$(prov_read_units --path "$settings" --kind json-key)
$(prov_read_units --path "$settings" --kind json-elem)"
    if [ "$_kept_settings" != '[]' ]; then
      _mkts=$(jq -c 'select(.unit == "/extraKnownMarketplaces")' <<< "$_units")
      if [ -n "$_mkts" ] && _snap=$(jq -ce '.extraKnownMarketplaces | objects' "$settings" 2>/dev/null) &&
          [ "$(prov_sha_json "$_snap")" = "$(jq -r '.eff_post.sha // ""' <<< "$_mkts")" ]; then
        _kept_settings=$(jq -c --argjson c "$_mkts" --argjson snap "$_snap" '
          map(if .path == $c.path and .group == "extraKnownMarketplaces" and (.key as $k | $snap | has($k))
              then .value = $snap[.key] else . end)' <<< "$_kept_settings")
      fi
    fi
    while IFS= read -r _u; do
      [ "$HALTED" -eq 0 ] || break
      [ -n "$_u" ] || continue
      case "$(printf '%s' "$_u" | jq -r '.unit // ""')" in
        /env|/hooks|/enabledPlugins|/extraKnownMarketplaces) continue ;;
        /statusLine)          _seen_sl=1 ;;
        /env/HANDOVER_DIR)    _seen_hd=1 ;;
      esac
      if [ "$_kept_settings" != '[]' ] && _matched=$(jq -ce --argjson u "$_u" --slurpfile live "$settings" '
          def matches_unit: .path == $u.path and ("/" + .group + "/" + .key) == $u.unit;
          select(any(.[]; matches_unit)) | (.[] | select(matches_unit)) |= . + {value: $live[0][.group][.key]}
        ' <<< "$_kept_settings"); then
        case "$(prov_read_verdict "$_u")" in
          'remove ours'|'restore ours')
            _kept_settings=$_matched
            prov_read_outcome kept "$_u" unrecorded-plugin
            continue ;;
        esac
      fi
      ledger_apply_unit "$_u"
    done <<EOF
$_units
EOF
    _prot="$_LEDGER_PROTECTED"$'\n'
    case "$_prot" in *$'\n''/statusLine'$'\n'*)          _mask_sl=1 ;; esac
    case "$_prot" in *$'\n''/env/HIMMEL_REPO'$'\n'*)     _mask_repo=1 ;; esac
    case "$_prot" in *$'\n''/env/LUNA_VAULT_PATH'$'\n'*) _mask_vault=1 ;; esac
    case "$_prot" in *$'\n''/env/HANDOVER_DIR'$'\n'*)    _mask_hd=1 ;; esac
    case "$_prot" in *$'\n''/hooks/'*)                   _mask_hooks=1 ;; esac
  fi
  if [ "$LEDGER_OK" -ne 1 ] || [ "$_seen_sl" -eq 0 ]; then
    _kept_as="no ledger"; [ "$LEDGER_OK" -eq 1 ] && _kept_as="not in ledger"
    if [ -n "$HIMMEL_SL_PAT" ] && jq -e --arg sl "$HIMMEL_SL_PAT" \
        '((.statusLine.command? // "") | test($sl))' "$settings" >/dev/null 2>&1; then
      if [ "$DRY_RUN" -eq 1 ]; then echo "DRY: would keep ($_kept_as) statusLine  [$settings]"
      else echo "  kept ($_kept_as): statusLine  [$settings] — remove by hand: bash $REPO_ROOT/scripts/lib/unwire-statusline.sh $settings"
      fi
      _mask_sl=1
    fi
  fi
  _UNWIRE_SETTINGS_SL_MASKED="$_mask_sl"
  if [ "$LEDGER_OK" -ne 1 ] || [ "$_seen_hd" -eq 0 ]; then
    _kept_as="no ledger"; [ "$LEDGER_OK" -eq 1 ] && _kept_as="not in ledger"
    if jq -e '((.env.HANDOVER_DIR? // "") | length) > 0' "$settings" >/dev/null 2>&1; then
      if [ "$DRY_RUN" -eq 1 ]; then echo "DRY: would keep ($_kept_as) env.HANDOVER_DIR  [$settings]"
      else echo "  kept ($_kept_as): env.HANDOVER_DIR  [$settings] — remove by hand: bash $REPO_ROOT/scripts/lib/unwire-handover-dir.sh $settings"
      fi
      _mask_hd=1
    fi
  fi
  [ "$HALTED" -eq 0 ] || return 0
  if [ -n "$HIMMEL_HOOK_PAT" ] && [ -n "$HIMMEL_SL_PAT" ]; then
    { himmel_wiring_lines "$settings" "$_mask_hooks" "$_mask_sl" "$_mask_repo" "$_mask_vault" "$_mask_hd" 2>/dev/null || true; } | while IFS= read -r _line; do
      if [ "$DRY_RUN" -eq 1 ]; then echo "DRY: would remove $_line  [$settings]"
      else echo "  removing $_line  [$settings]"; fi
    done
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    [ "$_mask_sl" -eq 0 ]    && echo "DRY: unwire statusLine (himmel) from $settings"
    [ "$_mask_repo" -eq 0 ]  && echo "DRY: unwire env.HIMMEL_REPO from $settings"
    [ "$_mask_vault" -eq 0 ] && echo "DRY: unwire env.LUNA_VAULT_PATH from $settings"
    [ "$_mask_hd" -eq 0 ]    && echo "DRY: unwire env.HANDOVER_DIR from $settings"
    if [ "$_mask_hooks" -eq 0 ] && ! bash "$REPO_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" "$settings" 1; then
      fail_step "[6/8] settings unwire: unwire-pretooluse-hooks dry-run failed"
    fi
    if ! bash "$REPO_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --sessionend "$settings" 1; then
      fail_step "[6/8] settings unwire: unwire-pretooluse-hooks --sessionend dry-run failed"
    fi
    return
  fi
  for helper in unwire-statusline unwire-himmel-repo unwire-luna-vault unwire-handover-dir unwire-pretooluse-hooks; do
    case "$helper" in
      unwire-statusline)   [ "$_mask_sl" -eq 1 ]    && continue ;;
      unwire-himmel-repo)  [ "$_mask_repo" -eq 1 ]  && continue ;;
      unwire-luna-vault)   [ "$_mask_vault" -eq 1 ] && continue ;;
      unwire-handover-dir) [ "$_mask_hd" -eq 1 ]    && continue ;;
      unwire-pretooluse-hooks)
        [ "$_mask_hooks" -eq 1 ] && continue ;;
    esac
    if ! rh_helper_ok "$helper" "$settings"; then
      fail_step "[6/8] settings unwire: $helper skipped — $settings fails the real-home check"
      continue
    fi
    if ! bash "$REPO_ROOT/scripts/lib/$helper.sh" "$settings"; then
      echo "  WARN: $helper reported a problem; setup-state may remain." >&2
      fail_step "[6/8] settings unwire: $helper failed"
    fi
  done
  [ "$HALTED" -eq 0 ] || return 0
  if ! rh_helper_ok "unwire-pretooluse-hooks --sessionend" "$settings"; then
    fail_step "[6/8] settings unwire: unwire-pretooluse-hooks --sessionend skipped — $settings fails the real-home check"
  elif ! bash "$REPO_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --sessionend "$settings"; then
    echo "  WARN: unwire-pretooluse-hooks --sessionend reported a problem; setup-state may remain." >&2
    fail_step "[6/8] settings unwire: unwire-pretooluse-hooks --sessionend failed"
  fi
  [ "$HALTED" -eq 0 ] || return 0
  for _c in env hooks enabledPlugins extraKnownMarketplaces; do
    if [ "$LEDGER_OK" -eq 1 ] && rh_helper_ok "ledger /$_c drop" "$settings"; then
      drop_empty_block "[6/8]" "$settings" "$_c"
    fi
  done
  if [ -z "$HIMMEL_HOOK_PAT" ] || [ -z "$HIMMEL_SL_PAT" ]; then
    echo "  ERROR: cannot verify $settings — hook/statusLine patterns unavailable" >&2
    fail_step "[6/8] read-back: cannot verify $settings (hook/statusLine patterns unavailable)"
  elif ! _left="$(himmel_wiring_lines "$settings" 0 "$_mask_sl" "$_mask_repo" "$_mask_vault" "$_mask_hd")"; then
    echo "  ERROR: could not read $settings back" >&2
    fail_step "[6/8] read-back: could not read $settings back"
  elif [ -n "$_left" ]; then
    local unexpected=0 event
    while IFS= read -r _line; do
      event="${_line#hook }"
      if [[ "$_mask_hooks" = 1 && "$_line" = "hook "* && "$_prot" = *$'\n'"/hooks/${event%%:*}"$'\n'* ]]; then
        echo "  kept (changed since install or already present): $_line  [$settings]"
      else
        echo "  STILL WIRED: $_line  [$settings]" >&2
        unexpected=1
      fi
    done <<< "$_left"
    if [ "$unexpected" -eq 1 ]; then
      fail_step "[6/8] read-back: himmel hook/statusLine/env still wired in $settings"
    fi
  else
    echo "  verified: no himmel wiring left in $settings"
  fi
}

project_is_himmel_checkout() {
  local dir="${1:-$PWD}" source_root identity_root project_common identity_common
  source_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || return 2
  [ "$dir" -ef "$source_root" ] && return 0
  if [ -e "$source_root/.git" ]; then
    identity_root="$source_root"
  elif [ "${IS_STANDALONE_BUNDLE:-0}" -eq 1 ] && [ -n "${CLONE_ROOT:-}" ]; then
    identity_root="$CLONE_ROOT"
  elif [ -f "$source_root/VERSION" ] \
      && [ -L "$(dirname -- "$source_root")/current" ] \
      && [ "$(dirname -- "$source_root")/current" -ef "$source_root" ]; then
    identity_root="$source_root"
  elif [ -f "$source_root/VERSION" ] \
      && [ "$(cat -- "$source_root/.himmel-install-kind" 2>/dev/null)" = aur ]; then
    identity_root="$source_root"
  else
    return 2
  fi
  [ "$dir" -ef "$identity_root" ] && return 0
  [ -e "$dir/.git" ] || return 1
  [ -e "$identity_root/.git" ] || return 1
  project_common=$(git -C "$dir" rev-parse --git-common-dir 2>/dev/null) || return 2
  identity_common=$(git -C "$identity_root" rev-parse --git-common-dir 2>/dev/null) || return 2
  case "$project_common" in /*) ;; *) project_common="$dir/$project_common" ;; esac
  case "$identity_common" in /*) ;; *) identity_common="$identity_root/$identity_common" ;; esac
  [ "$project_common" -ef "$identity_common" ]
}

unwire_local_settings() {
  local local_f units id=0
  local_f="$(dirname -- "$1")/settings.local.json"
  [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] || return 0
  [ -e "$local_f" ] || [ -L "$local_f" ] || return 0
  units="$(prov_read_units --path "$local_f" --kind json-key)$(prov_read_units --path "$local_f" --kind json-elem)"
  [ -n "$units" ] || return 0
  project_is_himmel_checkout || id=$?
  [ "$id" -ne 0 ] || return 0
  if [ "$id" -ne 1 ]; then
    echo "  project settings: cannot resolve checkout identity — refusing to unwire $local_f" >&2
    fail_step "[6/8] project settings: checkout identity unresolved"
    return 0
  fi
  if [ -L "$(dirname -- "$local_f")" ] || [ -L "$local_f" ] || [ ! -f "$local_f" ]; then
    echo "  project settings: refusing non-regular or symlinked target $local_f" >&2
    fail_step "[6/8] project settings: unsafe target $local_f"
    return 0
  fi
  unwire_settings "$local_f"
}

# shellcheck disable=SC2016
_OWN_SOURCE_JQ='def value: (.source? // {}) | if type == "object" then (.repo // .url // .path // "") else "" end;
  def himmels($file; $n): ($file.extraKnownMarketplaces[$n] | value) as $now | ($template[0].extraKnownMarketplaces[$n] | value) as $given
    | if $n == "himmel" then ($now == $here + "/marketplace" or $now == $real + "/marketplace") else ($given == "" or $now == $given) end;'

only_own_entries_left() {
  local ours sources
  sources=$(prov_read_units --kind marketplace | jq -sc '[.[] | select(.ours == true) | .unit] | unique') || return 1
  ours=$(prov_read_units --path "$1" | jq -sc --arg group "$2" '
    [.[] | if .kind == "marketplace" and $group == "extraKnownMarketplaces" then .unit
           elif .kind == "json-key" and ((.unit // "") | startswith("/" + $group + "/"))
           then .unit[($group | length) + 2:] | gsub("~1"; "/") | gsub("~0"; "~")
           else empty end] | unique') || return 1
  jq -e --arg group "$2" --argjson one "$ONLY_PROJECT" --argjson ours "$ours" --argjson sources "$sources" --arg here "$REPO_ROOT" --arg real "$(canon_path_native "$REPO_ROOT")" --slurpfile template "$REPO_ROOT/docs/setup/settings-template.json" "$_OWN_SOURCE_JQ"'
    . as $file | .[$group] | type == "object"
    and all(keys[]; . as $k | ($ours | index($k)) == null or ($one == 1 and $group == "extraKnownMarketplaces" and (himmels($file; $k) | not)))
    and ($group != "enabledPlugins" or all(keys[]; (split("@") | last) as $s | any($sources[]; . == $s) | not))' "$1" >/dev/null 2>&1
}

drop_project_marketplaces() {
  local u name path
  while IFS= read -r u; do
    [ -n "$u" ] && [ "$HALTED" -eq 0 ] || continue
    name=$(jq -r '.unit' <<< "$u"); path=$(jq -r '.path' <<< "$u")
    jq -e --arg n "$name" '.extraKnownMarketplaces | objects | has($n)' "$path" >/dev/null 2>&1 || continue
    if ! jq -e --arg n "$name" --arg here "$REPO_ROOT" --arg real "$(canon_path_native "$REPO_ROOT")" --slurpfile template "$REPO_ROOT/docs/setup/settings-template.json" "$_OWN_SOURCE_JQ"' . as $file | himmels($file; $n)' "$path" >/dev/null 2>&1; then
      echo "  kept your own plugin source $name in $path"
      prov_read_outcome kept "$u" user-modified
    elif ! rh_helper_ok "project marketplace entry" "$path"; then
      fail_step "[7/8] Claude marketplaces: skipped $path, it fails the real-home check"
    elif [ "$DRY_RUN" -eq 1 ]; then
      echo "DRY: would remove the plugin source $name from $path"
    elif jq --arg n "$name" 'del(.extraKnownMarketplaces[$n])' "$path" | _provread_atomic_write "$path"; then
      echo "  removed the plugin source $name from $path"
      prov_read_outcome removed "$u" ours
    else
      fail_step "[7/8] Claude marketplaces: could not remove $name from $path"
    fi
  done <<EOF
$(prov_read_units --kind marketplace | jq -c 'select(.ours == true)')
EOF
}

drop_sources_of_removed_project() {
  local f="$1" ours out
  case "$f" in */.claude/settings.local.json) ;; *) return 0 ;; esac
  [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$(dirname -- "$f")" ] || return 0
  ours=$(prov_read_units --kind marketplace | jq -sc '[.[] | select(.ours == true and .scope == "project") | .unit] | unique') || return 1
  jq -e --argjson ours "$ours" '(.extraKnownMarketplaces | type == "object" and (has("himmel") | not)) and ($ours | index("himmel")) != null' "$f" >/dev/null 2>&1 || return 0
  out=$(jq --arg f "$f" --argjson ours "$ours" --argjson kept "$_kept_settings" --arg here "$REPO_ROOT" --arg real "$(canon_path_native "$REPO_ROOT")" --slurpfile template "$REPO_ROOT/docs/setup/settings-template.json" "$_OWN_SOURCE_JQ"'
    def unaddressed: del(.source.source, .source.repo, .source.url, .source.path);
    . as $file | reduce ($ours[] | select(. as $n | $file.extraKnownMarketplaces | has($n))) as $n (.;
      if himmels($file; $n) and ($file.extraKnownMarketplaces[$n] | unaddressed) == ($template[0].extraKnownMarketplaces[$n] | unaddressed) and (any($kept[]; .path == $f and .group == "extraKnownMarketplaces" and .key == $n) | not)
      then del(.extraKnownMarketplaces[$n]) else . end)
    | if . == $file then empty else . end' "$f") || return 1
  [ -n "$out" ] || return 0
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: would remove the plugin sources himmel added from $f"
  elif printf '%s\n' "$out" | _provread_atomic_write "$f"; then
    echo "  removed the plugin sources himmel added from $f"
  else
    return 1
  fi
}

drop_created_local_settings() {
  local u path
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    path=$(printf '%s' "$u" | jq -r '.path // empty')
    case "$path" in */.claude/settings.local.json|*/.codex/hooks.json|*/.agents/hooks.json) ;; *) continue ;; esac
    [ "$(printf '%s' "$u" | jq -r '.eff_pre.state? // empty')" = absent ] || continue
    [ -f "$path" ] && [ ! -L "$path" ] && [ ! -L "$(dirname -- "$path")" ] || continue
    jq -e '. == {}' "$path" >/dev/null 2>&1 || continue
    if ! rh_helper_ok "ledger local settings drop" "$path"; then
      fail_step "[7/8] ledger: skipped $path — it fails the real-home check"
    elif [ "$DRY_RUN" -eq 1 ]; then
      echo "DRY: would remove the now-empty $path"
    elif guarded run rm -f -- "$path"; then
      echo "  removed the now-empty $path"
      prov_read_outcome removed "$u" "ours"
    else
      fail_step "[7/8] ledger: could not remove the now-empty $path"
    fi
  done <<EOF
$(prov_read_units --row project-settings --kind file)
EOF
}

unwire_recorded_projects() {
  local _targets _t _dir _id _dir_real
  _targets=$(prov_read_units --row project-settings \
    | jq -r 'select(.scope == "project" and (.kind == "json-key" or .kind == "json-elem")) | .path // empty' \
    | grep -E '/\.claude/settings(\.local)?\.json$' | sort -u || true)
  while IFS= read -r _t; do
    [ "$HALTED" -eq 0 ] || return 0
    [ -n "$_t" ] || continue
    _dir="${_t%/.claude/*}"
    [ "$_dir" -ef "$PWD" ] && continue
    if [ ! -e "$_t" ] && [ ! -L "$_t" ]; then
      echo "  project settings: recorded target already gone: $_t"
      continue
    fi
    _dir_real=$(cd -P -- "$_dir" 2>/dev/null && pwd) || _dir_real=""
    _id=0
    project_is_himmel_checkout "$_dir" || _id=$?
    if [ "$_id" -eq 0 ]; then
      echo "  project settings: kept $_t (himmel's own checkout)"
    elif [ "$_id" -eq 2 ]; then
      echo "  project settings: cannot resolve checkout identity of $_dir — refusing to unwire" >&2
      fail_step "[6/8] project settings: checkout identity unresolved for $_dir"
    elif [ -L "$_dir/.claude" ] || [ -L "$_t" ] || [ ! -f "$_t" ] || [ "$_dir_real" != "$_dir" ]; then
      echo "  project settings: refusing non-regular or symlinked target $_t" >&2
      fail_step "[6/8] project settings: unsafe target $_t"
    else
      unwire_settings "$_t"
      if [ "$HALTED" -eq 1 ]; then
        echo "  project settings: unwire failed $_t" >&2
      elif [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY: project settings: would unwire $_t"
      else
        echo "  project settings: unwired $_t"
      fi
    fi
  done <<EOF
$_targets
EOF
}

unwire_codex_project() {
  local dir="$1" f="$1/.codex/hooks.json" id=0 u
  grep -q 'codex/run-hook[.]sh' "$f" 2>/dev/null || return 0
  project_is_himmel_checkout "$dir" || id=$?
  [ "$id" -ne 0 ] || return 0
  if [ "$id" -ne 1 ]; then
    echo "  Codex checks: cannot resolve checkout identity of $dir — refusing to change $f" >&2
    fail_step "[6/8] Codex checks: checkout identity unresolved for $dir"
    return 0
  fi
  if [ -L "$dir/.codex" ] || [ -L "$f" ] || [ ! -f "$f" ] || ! rh_helper_ok "Codex checks" "$f"; then
    echo "  Codex checks: refusing non-regular, symlinked or protected target $f" >&2
    fail_step "[6/8] Codex checks: unsafe target $f"
    return 0
  fi
  if ! bash "$REPO_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --codex "$f" "$DRY_RUN"; then
    fail_step "[6/8] Codex checks: himmel's entries are still in $f"
    return 0
  fi
  [ "$DRY_RUN" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] || return 0
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    prov_read_outcome removed "$u" ours "$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')"
  done <<EOF
$(prov_read_units --path "$f" --kind json-elem)
EOF
  drop_empty_block "[6/8]" "$f" hooks
}

unwire_codex_projects() {
  local dir
  unwire_codex_project "$PWD"
  [ "$SKIP_SETTINGS" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] || return 0
  while IFS= read -r dir; do
    [ "$HALTED" -eq 0 ] || return 0
    [ -n "$dir" ] && [ ! "$dir" -ef "$PWD" ] || continue
    unwire_codex_project "$dir"
  done <<EOF
$(prov_read_units --row project-settings --kind json-elem | jq -r '.path // empty' | sed -n 's#/[.]codex/hooks[.]json$##p' | sort -u)
EOF
}

unwire_antigravity_project() {
  local dir="$1" f="$1/.agents/hooks.json" id=0 u
  [ -f "$f" ] && grep -q '"himmel-project-checks"' "$f" 2>/dev/null || return 0
  project_is_himmel_checkout "$dir" || id=$?
  [ "$id" -ne 0 ] || return 0
  if [ "$id" -ne 1 ]; then
    echo "  Antigravity checks: cannot resolve checkout identity of $dir — refusing to change $f" >&2
    fail_step "[6/8] Antigravity checks: checkout identity unresolved for $dir"
    return 0
  fi
  if [ -L "$dir/.agents" ] || [ -L "$f" ] || [ ! -f "$f" ] || ! rh_helper_ok "Antigravity checks" "$f"; then
    echo "  Antigravity checks: refusing non-regular, symlinked or protected target $f" >&2
    fail_step "[6/8] Antigravity checks: unsafe target $f"
    return 0
  fi
  if ! bash "$REPO_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --antigravity "$f" "$DRY_RUN"; then
    fail_step "[6/8] Antigravity checks: himmel's entry is still in $f"
    return 0
  fi
  [ "$DRY_RUN" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] || return 0
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    prov_read_outcome removed "$u" ours "$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')"
  done <<EOF
$(prov_read_units --path "$f" --kind json-key)
EOF
}

unwire_antigravity_projects() {
  local dir
  unwire_antigravity_project "$PWD"
  [ "$SKIP_SETTINGS" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] || return 0
  while IFS= read -r dir; do
    [ "$HALTED" -eq 0 ] || return 0
    [ -n "$dir" ] && [ ! "$dir" -ef "$PWD" ] || continue
    unwire_antigravity_project "$dir"
  done <<EOF
$(prov_read_units --row project-settings --kind json-key | jq -r '.path // empty' | sed -n 's#/[.]agents/hooks[.]json$##p' | sort -u)
EOF
}

_kept_changed=""
name_kept() {
  echo "  kept: $1"
  _kept_changed="$_kept_changed  - $1"$'\n'
}

line_without() {
  UNIT="$1" awk '{ l = $0; sub(/\r$/, "", l) } !d && l == ENVIRON["UNIT"] { d = 1; next } { print } END { exit !d }' "$2"
}

strip_phi_roots() {
  local f units u unit last made=0 tmp mode
  f="$(m_path "$_ix_phi")"
  [ -z "${CLAUDE_GLM_CONFIG_DIR:-}" ] || f="$CLAUDE_GLM_CONFIG_DIR/phi-roots"
  [ "$ONLY_PROJECT" -eq 0 ] && [ -f "$f" ] || return 0
  if [ "$LEDGER_OK" -ne 1 ]; then
    name_kept "$f — no install record; delete the folders you no longer want protected by hand"
    return 0
  fi
  if ! units="$(prov_read_units --path "$f" --kind line)"; then
    fail_step "[6/8] protected folders: the install record could not be read"
    return 0
  fi
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    unit="$(jq -r '.unit' <<<"$u")"
    last="$(jq -R -r --argjson u "$u" '(try fromjson catch null) | select(type == "object" and .kind == "line" and .path == $u.path and .unit == $u.unit and (.op == "append" or .op == "removed")) | .op' "$_prov_ledger_path" | tail -n 1)"
    [ "$last" = append ] || continue
    if [ -L "$f" ]; then name_kept "$f — a link; delete this line in it by hand: $unit"; continue; fi
    if ! line_without "$unit" "$f" >/dev/null; then
      name_kept "$f — the line himmel added was changed or is gone: $unit"
      prov_read_outcome kept "$u" user-modified
      continue
    fi
    [ "$(jq -r '.fields.file_created' <<<"$u")" != true ] || made=1
    if [ "$DRY_RUN" -eq 1 ]; then echo "DRY: would take this line out of $f: $unit"; continue; fi
    tmp="$f.himmel.$$.tmp"
    mode="$(_prov_mode "$f")" || mode=0600
    if ( umask 077; line_without "$unit" "$f" > "$tmp" ) && chmod "$mode" "$tmp" && guarded mv -f -- "$tmp" "$f"; then
      echo "  removed from $f: $unit"
      prov_read_outcome removed "$u" ours
    else
      guarded rm -f -- "$tmp"
      fail_step "[6/8] protected folders: $f could not be changed"
      prov_read_outcome failed "$u" step-failed
    fi
  done <<<"$units"
  if [ "$made" -eq 1 ] && [ ! -s "$f" ]; then
    guarded rm -f -- "$f" || fail_step "[6/8] protected folders: $f could not be removed"
  fi
}

unwire_user_files() {
  local _ix _p _dry=0 _probe_rc _hud_units _hu _hud_legacy _hud_sl_still_wired _block_unit _trust_units _tu _ext_rc _ext_text _tpl_file _tpl_text
  local _hud_legacy_unit _hud_legacy_backup _hud_legacy_args
  [ "$DRY_RUN" -eq 1 ] && _dry=1
  for _ix in "$_ix_ucm" "$_ix_uam" "$_ix_ugm" "$_ix_hud" "$_ix_trust"; do
    [ "$HALTED" -eq 0 ] || return 0
    _p="$(m_path "$_ix")"
    case "$_ix" in
      "$_ix_ucm"|"$_ix_uam"|"$_ix_ugm")
        if [ -L "$_p" ] || [ -L "${_p%/*}" ]; then
          say_machine "  kept (symlink): $_p"
          continue
        fi ;;
    esac
    if ! class_removes "$_ix"; then
      say_machine "  kept (manifest class ${M_CLASS[$_ix]}): $_p"
      continue
    fi
    if [ "$_ix" = "$_ix_hud" ]; then
      _hud_sl_still_wired=0
      if [ -n "$_UNWIRE_SETTINGS_SL_MASKED" ]; then
        _hud_sl_still_wired="$_UNWIRE_SETTINGS_SL_MASKED"
      elif [ -n "$HIMMEL_SL_PAT" ] && [ -f "$USER_SETTINGS" ] && jq -e --arg sl "$HIMMEL_SL_PAT" \
          '((.statusLine.command? // "") | test($sl))' "$USER_SETTINGS" >/dev/null 2>&1; then
        _hud_sl_still_wired=1
      fi
      _hud_legacy="${_p%/*}/plugins/claude-hud/config.json"
      if [ "$_hud_sl_still_wired" -eq 1 ] && [ "$_hud_legacy" != "$_p" ] && [ -e "$_hud_legacy" ]; then
        echo "  kept (statusLine still wired): $_hud_legacy — remove by hand: bash $SCRIPT_DIR/lib/unwire-hud-config.sh $_hud_legacy"
      elif [ "$_hud_legacy" != "$_p" ] && [ -e "$_hud_legacy" ] && command -v jq >/dev/null 2>&1; then
        _hud_legacy_unit=""
        if [ "$LEDGER_OK" -eq 1 ]; then
          _hud_legacy_unit="$(prov_read_units --path "$_hud_legacy" --kind file | head -n1)"
        fi
        if [ -n "$_hud_legacy_unit" ]; then
          ledger_apply_unit "$_hud_legacy_unit"
        elif [ "$LEDGER_OK" -eq 1 ]; then
          echo "  kept (no ledger unit): $_hud_legacy — remove by hand: bash $SCRIPT_DIR/lib/unwire-hud-config.sh $_hud_legacy"
        else
          # shellcheck source=lib/unwire-hud-config.sh
          ( . "$SCRIPT_DIR/lib/unwire-hud-config.sh"; unwire_hud_config "$_hud_legacy" "$_dry" "$REPO_ROOT" ) || true
        fi
      elif [ "$_hud_legacy" != "$_p" ] && [ ! -e "$_hud_legacy" ] && [ "$LEDGER_OK" -eq 1 ] && command -v jq >/dev/null 2>&1; then
        _hud_legacy_unit="$(prov_read_units --path "$_hud_legacy" --kind file | head -n1)"
        _hud_legacy_backup=""
        [ -n "$_hud_legacy_unit" ] && _hud_legacy_backup="$(printf '%s' "$_hud_legacy_unit" | jq -r '.eff_pre.backup // empty')"
        if [ -n "$_hud_legacy_unit" ]; then
          if [ -n "$_hud_legacy_backup" ] && [ -r "$_hud_legacy_backup" ]; then
            _hud_legacy_args=()
            [ "$_dry" -eq 1 ] && _hud_legacy_args=(--dry-run)
            if prov_read_apply "$_hud_legacy_unit" restore ${_hud_legacy_args[@]+"${_hud_legacy_args[@]}"}; then
              [ "$_dry" -eq 0 ] && echo "  restored $_hud_legacy (from $_hud_legacy_backup)"
              prov_read_outcome restored "$_hud_legacy_unit" migrated-away "$_hud_legacy_backup"
            else
              echo "  WARN: could not restore $_hud_legacy" >&2
              fail_step "[6/8] hud-config legacy restore: $_hud_legacy"
              prov_read_outcome failed "$_hud_legacy_unit" step-failed "$_hud_legacy_backup"
            fi
          else
            if [ "$_dry" -eq 1 ]; then
              echo "DRY: would keep $_hud_legacy (no-backup)"
            else
              echo "  kept $_hud_legacy (no-backup)"
              prov_read_outcome kept "$_hud_legacy_unit" no-backup "$_hud_legacy_backup"
            fi
          fi
        fi
      fi
      if [ "$LEDGER_OK" -ne 1 ]; then
        echo "  kept (no ledger): $_p — remove by hand: bash $SCRIPT_DIR/lib/unwire-hud-config.sh $_p"
        continue
      fi
      _hud_units="$(prov_read_units --path "$_p" --kind file)"
      if [ -n "$_hud_units" ]; then
        while IFS= read -r _hu; do
          [ "$HALTED" -eq 0 ] || break
          [ -n "$_hu" ] || continue
          ledger_apply_unit "$_hu"
        done <<EOF
$_hud_units
EOF
      elif [ -e "$_p" ]; then
        echo "  kept (not in ledger): $_p — remove by hand: bash $SCRIPT_DIR/lib/unwire-hud-config.sh $_p"
      fi
    elif [ "$_ix" = "$_ix_trust" ]; then
      if [ "$LEDGER_OK" -ne 1 ]; then
        echo "  kept (no ledger): $_p — revoke it in Claude Code if you want it gone"
        continue
      fi
      _trust_units="$(prov_read_units --path "$_p" --row workspace-trust --kind json-key)"
      if [ -n "$_trust_units" ]; then
        while IFS= read -r _tu; do
          [ "$HALTED" -eq 0 ] || break
          [ -n "$_tu" ] || continue
          ledger_apply_unit "$_tu"
        done <<EOF
$_trust_units
EOF
      else
        echo "  kept (not in ledger): $_p — revoke it in Claude Code if you want it gone"
      fi
    else
      if [ -f "$_p" ] && grep -qF 'HIMMEL:station-facts' "$_p"; then
        if ! bash "$SCRIPT_DIR/lib/station-facts-block.sh" --uninstall "$_p" "$_dry"; then
          _kept_lbl="  kept"; [ "$_dry" -eq 1 ] && _kept_lbl="DRY: would keep"
          echo "$_kept_lbl station facts in $_p" >&2
          echo "    To remove the block, delete the lines by hand from <!-- BEGIN HIMMEL:station-facts ... --> through <!-- END HIMMEL:station-facts -->." >&2
        fi
      fi
      _block_unit=""
      if [ "$LEDGER_OK" -eq 1 ]; then
        _block_unit="$(prov_read_units --path "$_p" --kind block | head -n1)"
        [ -n "$_block_unit" ] && [ "$(printf '%s' "$_block_unit" | jq -r '.governed')" = "true" ] || _block_unit=""
      fi
      if [ -n "$_block_unit" ]; then
        if ledger_apply_unit "$_block_unit"; then
          if [ "$HALTED" -eq 0 ] && [ "$_dry" -eq 0 ] && [ -f "$_p" ]; then
            _probe_rc=0
            bash "$SCRIPT_DIR/lib/unwire-user-claude-md.sh" --probe "$_p" >/dev/null 2>&1 || _probe_rc=$?
            if [ "$_probe_rc" -eq 3 ]; then
              echo "  STILL WIRED: himmel working-principles block  [$_p]" >&2
              fail_step "[6/8] read-back: himmel working-principles block still in $_p"
            elif [ "$_probe_rc" -ne 0 ]; then
              echo "  UNVERIFIED: could not re-read $_p after the strip (probe rc $_probe_rc)" >&2
              fail_step "[6/8] read-back: could not verify $_p (probe rc $_probe_rc)"
            fi
          fi
        fi
        continue
      fi
      if [ "$_ix" = "$_ix_ugm" ]; then
        if [ -f "$_p" ]; then
          echo "  kept (no Gemini install record): $_p"
        fi
        continue
      fi
      _strip_block="no block was there when it was checked"
      if [ -f "$_p" ]; then
        _ext_rc=0
        _ext_text="$(bash "$SCRIPT_DIR/lib/unwire-user-claude-md.sh" --extract "$_p" 2>/dev/null)" || _ext_rc=$?
        if [ "$_ext_rc" -ne 0 ] && [ "$_ext_rc" -ne 3 ]; then
          _ext_why="$(bash "$SCRIPT_DIR/lib/unwire-user-claude-md.sh" "$_p" 1 2>&1 >/dev/null | sed 's/^unwire-user-claude-md: //')"
          _kept_lbl="  kept"; [ "$_dry" -eq 1 ] && _kept_lbl="DRY: would keep"
          echo "$_kept_lbl (block-malformed): $_p — no install record, and its himmel markers are torn, duplicated or unreadable; fix or remove the block by hand"
          [ -n "$_ext_why" ] && echo "    $_ext_why"
          prov_read_outcome kept "$(jq -nc --arg p "$_p" '{kind:"block",path:$p,unit:$p}')" block-malformed "" "$_ext_why"
          continue
        fi
        if [ "$_ext_rc" -eq 0 ]; then
          _tpl_file="$REPO_ROOT/docs/setup/user-scope-claude-md-template.md"
          _tpl_text=""
          [ -f "$_tpl_file" ] && _tpl_text="$(sed -n '/<!-- BEGIN HIMMEL:working-principles -->/,/<!-- END HIMMEL:working-principles -->/p' "$_tpl_file")"
          if [ -z "$_tpl_text" ] || [ "$_ext_text" != "$_tpl_text" ]; then
            _kept_lbl="  kept"; [ "$_dry" -eq 1 ] && _kept_lbl="DRY: would keep"
            echo "$_kept_lbl (block-unrecorded-modified): $_p — no install record, and the block is not himmel's template text, so it may hold your edits; remove it by hand between the BEGIN/END markers if you want it gone"
            prov_read_outcome kept "$(jq -nc --arg p "$_p" '{kind:"block",path:$p,unit:$p}')" block-unrecorded-modified
            continue
          fi
          _strip_block="$_ext_text"
        fi
      fi
      if ! bash "$SCRIPT_DIR/lib/unwire-user-claude-md.sh" --only-block "$_strip_block" "$_p" "$_dry"; then
        fail_step "[6/8] user rule file: could not strip himmel's block from $_p"
      elif [ "$_dry" -eq 0 ] && [ -f "$_p" ]; then
        _probe_rc=0
        bash "$SCRIPT_DIR/lib/unwire-user-claude-md.sh" --probe "$_p" >/dev/null 2>&1 || _probe_rc=$?
        if [ "$_probe_rc" -eq 3 ]; then
          echo "  STILL WIRED: himmel working-principles block  [$_p]" >&2
          fail_step "[6/8] read-back: himmel working-principles block still in $_p"
        elif [ "$_probe_rc" -ne 0 ]; then
          echo "  UNVERIFIED: could not re-read $_p after the strip (probe rc $_probe_rc)" >&2
          fail_step "[6/8] read-back: could not verify $_p (probe rc $_probe_rc)"
        fi
      fi
    fi
  done
}

unwire_hermes() {
  local _home _dry=0
  class_removes "$_ix_hermes" || return 0
  _home="$(m_path "$_ix_hermes")"
  _home="${_home%/agent-hooks/parity_guard.py}"
  [ -d "$_home" ] || return 0
  [ "$DRY_RUN" -eq 0 ] || _dry=1
  if ! rh_helper_ok unwire-hermes-guard "$_home"; then
    fail_step "[6/8] Hermes guard: skipped $_home — it fails the real-home check"
  elif ! bash "$REPO_ROOT/scripts/lib/unwire-hermes-guard.sh" "$_home/" "$_dry"; then
    fail_step "[6/8] Hermes guard: himmel's part in $_home could not be removed"
  fi
}

_user_settings="$USER_SETTINGS"
_project_settings="$(m_path "$_ix_pset")"
_UNWIRE_SETTINGS_SL_MASKED=""
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[6/8] settings unwire: skipped — halted after an earlier failure")
elif [ "$SKIP_SETTINGS" -eq 1 ]; then
  echo "  kept (--skip-settings)."
else
  if ! class_removes "$_ix_settings"; then
    say_machine "  kept (manifest class ${M_CLASS[$_ix_settings]}): $_user_settings"
  elif [ -f "$_user_settings" ]; then
    unwire_settings "$_user_settings"
  else
    echo "  no $_user_settings — nothing to unwire."
  fi
  _hist_moved=""
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$REPO_ROOT/scripts/lib/claude-config-dir.sh" ]; then
    . "$REPO_ROOT/scripts/lib/claude-config-dir.sh"
    _hist_moved="$(claude_config_dir)/settings.json"
  fi
  [ "$_hist_moved" != "$_user_settings" ] || _hist_moved=""
  for _hist_file in "$_user_settings" ${_hist_moved:+"$_hist_moved"}; do
    if jq -e 'has("cleanupPeriodDays")' "$_hist_file" >/dev/null 2>&1; then
      say_machine "  kept: cleanupPeriodDays in $_hist_file (without it Claude Code deletes sessions after 30 days)"
    fi
  done
  [ "$HALTED" -eq 1 ] || unwire_user_files
  [ "$HALTED" -eq 1 ] || strip_phi_roots
  [ "$HALTED" -eq 1 ] || unwire_hermes
  if [ "$HALTED" -eq 1 ]; then
    echo "  project settings: skipped (halted after an earlier failure)"
  elif ! class_removes "$_ix_pset"; then
    say_machine "  project settings: kept (manifest class ${M_CLASS[$_ix_pset]}): $_project_settings"
  elif [ ! -e "$_project_settings" ] && [ ! -L "$_project_settings" ]; then
    echo "  project settings: none found"
  else
    _project_identity=0
    project_is_himmel_checkout || _project_identity=$?
    if [ "$_project_identity" -eq 0 ]; then
      echo "  project settings: kept $_project_settings (himmel's own checkout)"
    elif [ "$_project_identity" -eq 2 ]; then
      echo "  project settings: cannot resolve checkout identity — refusing to unwire" >&2
      fail_step "[6/8] project settings: checkout identity unresolved"
    elif [ -L "$PWD/.claude" ] || [ -L "$_project_settings" ] || [ ! -f "$_project_settings" ]; then
      echo "  project settings: refusing non-regular or symlinked target $_project_settings" >&2
      fail_step "[6/8] project settings: unsafe target"
    else
      unwire_settings "$_project_settings"
      if [ "$HALTED" -eq 1 ]; then
        echo "  project settings: unwire failed $_project_settings" >&2
      elif [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY: project settings: would unwire $_project_settings"
      else
        echo "  project settings: unwired $_project_settings"
      fi
    fi
  fi
  if [ "$HALTED" -eq 0 ] && class_removes "$_ix_pset"; then
    unwire_local_settings "$_project_settings"
  fi
  if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] && class_removes "$_ix_pset"; then
    unwire_recorded_projects
  fi
fi
if [ "$HALTED" -eq 0 ] && class_removes "$_ix_pset" && { [ "$SKIP_SETTINGS" -eq 0 ] || [ "$LEDGER_OK" -eq 1 ]; }; then
  unwire_codex_projects
  [ "$HALTED" -eq 1 ] || unwire_antigravity_projects
fi
if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ]; then
  _adopter_units="$(prov_read_units --row adopter-scripts)"
  _adopter_proj_root="$(canon_path_native "$PWD" 2>/dev/null)" || _adopter_proj_root="$PWD"
  while IFS= read -r _au; do
    [ "$HALTED" -eq 0 ] || break
    [ -n "$_au" ] || continue
    _adopter_path="$(printf '%s' "$_au" | jq -r '.path // ""')"
    case "$_adopter_path" in
      "$_adopter_proj_root"/*) ;;
      *)
        _adopter_verdict="$(prov_read_verdict "$_au")" || _adopter_verdict=""
        case "$_adopter_verdict" in
          restore\ *)
            case "$_adopter_path" in
              */.claude/commands/*) _adopter_other="${_adopter_path%/.claude/commands/*}" ;;
              */.claude/skills/*) _adopter_other="${_adopter_path%/.claude/skills/*}" ;;
              */.agents/skills/*) _adopter_other="${_adopter_path%/.agents/skills/*}" ;;
              */.codex/*) _adopter_other="${_adopter_path%/.codex/*}" ;;
              */.gitignore|*/.worktreeinclude) _adopter_other="${_adopter_path%/*}" ;;
              */scripts/*) _adopter_other="${_adopter_path%/scripts/*}" ;;
              *) _adopter_other="${_adopter_path%/*}" ;;
            esac
            _adopter_cmd="cd $(printf '%q' "$_adopter_other") && $(rerun_command)"
            echo "  WARN: $_adopter_path belongs to another project and is still to restore — run: $_adopter_cmd" >&2
            STEPS_INCOMPLETE+=("[6/8] adopter-scripts: $_adopter_path not restored (another project's; run: $_adopter_cmd)")
            ;;
        esac
        continue ;;
    esac
    ledger_apply_unit "$_au"
  done <<EOF
$_adopter_units
EOF
fi
echo ""

echo "[7/8] Removing Claude marketplaces..."
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[7/8] Claude marketplaces: skipped — halted after an earlier failure")
elif [ "$SKIP_PLUGINS" -eq 1 ]; then
  echo "  kept (--skip-plugins)."
elif ! class_removes "$_ix_mkt"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_mkt]})."
elif [ "$ONLY_PROJECT" -eq 1 ]; then
  drop_project_marketplaces
elif ! _claude_bin=$(resolve_tool claude); then
  report_unresolved "[7/8] Claude marketplaces" claude --skip-plugins
elif [ "$LEDGER_OK" -ne 1 ]; then
  echo "  kept (no ledger): himmel's template marketplaces"
  echo "    (remove by hand: see step 4's command above — it removes marketplaces too)"
  if [ "$DRY_RUN" -ne 1 ] && [ "$YES" -ne 1 ] && [ -t 0 ] && [ -t 1 ]; then
    printf "  remove himmel's template marketplaces anyway? [y/N] "
    read -r _ans
    case "$_ans" in
      [yY]|[yY][eE][sS])
        echo "  using: $_claude_bin (fallback scope: $PLUGIN_SCOPE)"
        _plug_args=(--marketplaces-only --scope "$PLUGIN_SCOPE" --scope-map "$_scope_map")
        if ! PATH="$(dirname "$_claude_bin"):$PATH" \
            bash "$REPO_ROOT/scripts/machine-setup/uninstall-plugins.sh" ${_plug_args[@]+"${_plug_args[@]}"}; then
          echo "  WARN: uninstall-plugins.sh reported failures or blocked removals — re-run it directly to inspect." >&2
          fail_step "[7/8] Claude marketplaces: uninstall-plugins.sh reported failures or blocked removals"
        fi
        ;;
      *) : ;;
    esac
  fi
else
  echo "  using: $_claude_bin (fallback scope: $PLUGIN_SCOPE)"
  ledger_report_kept_units marketplace
  _mkt_ours_units=$(prov_read_units --kind marketplace | { while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _mv=$(prov_read_verdict "$_u") || continue
    [ "${_mv%% *}" = "remove" ] && printf '%s\n' "$_u"
  done; })
  _plug_args=(--marketplaces-only --scope "$PLUGIN_SCOPE" --scope-map "$_scope_map" --ledger-owned "$_ledger_owned")
  [ "$DRY_RUN" -eq 1 ] && _plug_args+=(--dry-run)
  if PATH="$(dirname "$_claude_bin"):$PATH" \
      bash "$REPO_ROOT/scripts/machine-setup/uninstall-plugins.sh" ${_plug_args[@]+"${_plug_args[@]}"}; then
    _mkt_outcome="removed"; _mkt_reason="ours"
  else
    echo "  WARN: uninstall-plugins.sh reported failures or blocked removals — re-run it directly to inspect." >&2
    fail_step "[7/8] Claude marketplaces: uninstall-plugins.sh reported failures or blocked removals"
    _mkt_outcome="failed"; _mkt_reason="step-failed"
  fi
  if [ -n "$_mkt_ours_units" ]; then
    while IFS= read -r _u; do
      [ -z "$_u" ] && continue
      if [ "$_mkt_outcome" = removed ] && [ -n "$_kept_plugins" ] &&
          jq -e --argjson plugins "$_kept_plugins" '.unit as $m | any($plugins[]; .marketplace == $m)' <<< "$_u" >/dev/null; then
        prov_read_outcome kept "$_u" unrecorded-plugin
      else
        prov_read_outcome "$_mkt_outcome" "$_u" "$_mkt_reason"
      fi
    done <<EOF
$_mkt_ours_units
EOF
  fi
fi
if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ]; then
  _drop_args=(); [ "$DRY_RUN" -eq 1 ] && _drop_args=(--dry-run)
  while IFS= read -r _mp; do
    [ -n "$_mp" ] || continue
    if rh_helper_ok "ledger /extraKnownMarketplaces drop" "$_mp"; then
      if [ "$SKIP_PLUGINS" -eq 0 ] && [ "$ONLY_PROJECT" -eq 0 ] && class_removes "$_ix_mkt"; then
        drop_sources_of_removed_project "$_mp" || { fail_step "[7/8] Claude marketplaces: could not remove himmel's plugin sources from $_mp"; break; }
      fi
      drop_empty_block "[7/8]" "$_mp" extraKnownMarketplaces ${_drop_args[@]+"${_drop_args[@]}"}
    fi
  done <<EOF
$(prov_read_units --kind json-key | jq -r 'select(.unit == "/extraKnownMarketplaces") | .path')
EOF
fi
if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] && [ "$SKIP_SETTINGS" -eq 0 ] && class_removes "$_ix_pset"; then
  drop_created_local_settings
fi
echo ""

if [ "$HALTED" -eq 0 ] && [ "$LEDGER_OK" -eq 1 ] && [ "$DRY_RUN" -eq 0 ] \
    && [ "$SKIP_PLUGINS" -eq 0 ] && class_removes "$_ix_plug"; then
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _verdict=$(prov_read_verdict "$_u") || { fail_step "[7/8] ledger container verdict failed"; continue; }
    case "$_verdict" in
      'keep user-modified'|'keep no-backup')
        _unit=$(printf '%s' "$_u" | jq -r '.unit')
        _path=$(printf '%s' "$_u" | jq -r '.path')
        if [ "$_verdict" = 'keep user-modified' ] && [ "$_kept_settings" != '[]' ] &&
            [ "$SKIP_SETTINGS" -eq 0 ] && jq -e --argjson kept "$_kept_settings" \
              --arg path "$_path" --arg group "${_unit#/}" '
            .[$group] | type == "object" and length > 0 and
              all(to_entries[]; .key as $k | .value as $v | ($group != "enabledPlugins" or ($v | type == "boolean")) and
                any($kept[]; .path == $path and .group == $group and .key == $k and
                  ($group == "enabledPlugins" or (has("value") and .value == $v))))
          ' "$_path" >/dev/null; then
          prov_read_outcome kept "$_u" unrecorded-plugin
          continue
        fi
        if [ "$_verdict" = 'keep user-modified' ] && only_own_entries_left "$_path" "${_unit#/}"; then
          echo "  kept your own entries: $_unit in $_path"
          prov_read_outcome kept "$_u" user-entries
          continue
        fi
        echo "  NOT touched: $_path $_unit (${_verdict#* })"
        fail_step "[7/8] NOT touched: $_path $_unit (${_verdict#* })"
        prov_read_outcome kept "$_u" "${_verdict#* }" ;;
    esac
  done <<EOF
$(prov_read_units --kind json-key | jq -c 'select(.unit == "/enabledPlugins" or .unit == "/extraKnownMarketplaces")')
EOF
fi

say_machine "[8/8] Removing himmelctl cache + state ($HIMMEL_CACHE_DIR)..."
if [ "$HALTED" -eq 1 ]; then
  echo "  skipped (halted after an earlier failure)"
  STEPS_INCOMPLETE+=("[8/8] himmelctl cache: skipped — halted after an earlier failure")
elif ! class_removes "$_ix_cache"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_cache]}): $HIMMEL_CACHE_DIR"
elif suspicious_rm_path "$HIMMEL_CACHE_DIR"; then
  echo "  ERROR: refusing to remove suspicious path: '$HIMMEL_CACHE_DIR'" >&2
  fail_step "[8/8] himmelctl cache: refused a suspicious HIMMELCTL_CACHE_DIR ('$HIMMEL_CACHE_DIR')"
elif [ ! -e "$HIMMEL_CACHE_DIR" ] && [ ! -L "$HIMMEL_CACHE_DIR" ]; then
  echo "  absent, skipping: $HIMMEL_CACHE_DIR"
elif keep_for_index "$HIMMEL_CACHE_DIR"; then
  :
elif [ -L "$HIMMEL_CACHE_DIR" ]; then
  if guarded run rm -f -- "$HIMMEL_CACHE_DIR"; then
    [ "$DRY_RUN" -eq 0 ] && echo "  removed symlink (link only): $HIMMEL_CACHE_DIR"
  else
    echo "  ERROR: failed to remove $HIMMEL_CACHE_DIR — residue remains; remove it manually." >&2
    fail_step "[8/8] himmelctl cache: $HIMMEL_CACHE_DIR could not be removed"
  fi
else
  for _cache_file in install-profile.json state.json \
    himmel-update-check-last himmel-update-check-first himmel-latest-release himmel-latest-release.fail; do
    [ -f "$HIMMEL_CACHE_DIR/$_cache_file" ] && echo "  contains: $HIMMEL_CACHE_DIR/$_cache_file"
  done
  if [ -d "$HIMMEL_CACHE_DIR/launch-logs" ]; then
    _launch_n=0
    for _launch_rec in "$HIMMEL_CACHE_DIR"/launch-logs/*.log; do
      [ -f "$_launch_rec" ] && _launch_n=$((_launch_n + 1))
    done
    echo "  contains: $HIMMEL_CACHE_DIR/launch-logs/ ($_launch_n launch record(s), *.log)"
  fi
  if guarded run rm -rf -- "$HIMMEL_CACHE_DIR"; then
    [ "$DRY_RUN" -eq 0 ] && echo "  removed: $HIMMEL_CACHE_DIR"
  else
    echo "  ERROR: failed to remove $HIMMEL_CACHE_DIR — residue remains; remove it manually." >&2
    fail_step "[8/8] himmelctl cache: $HIMMEL_CACHE_DIR could not be removed"
  fi
fi
if [ "$HALTED" -eq 1 ]; then
  STEPS_INCOMPLETE+=("[8/8] observability registry: skipped — halted after an earlier failure")
elif ! class_removes "$_ix_obs"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_obs]}): $OBSERVABILITY_REGISTRY"
elif suspicious_rm_path "$(dirname -- "$OBSERVABILITY_REGISTRY")"; then
  echo "  ERROR: refusing to remove suspicious path: '$OBSERVABILITY_REGISTRY'" >&2
  fail_step "[8/8] observability registry: refused a suspicious HIMMEL_OBSERVABILITY_CONFIG ('$OBSERVABILITY_REGISTRY')"
elif [ ! -e "$OBSERVABILITY_REGISTRY" ] && [ ! -L "$OBSERVABILITY_REGISTRY" ]; then
  echo "  absent, skipping: $OBSERVABILITY_REGISTRY"
elif keep_for_index "$OBSERVABILITY_REGISTRY"; then
  :
else
  if guarded run rm -f -- "$OBSERVABILITY_REGISTRY"; then
    [ "$DRY_RUN" -eq 0 ] && echo "  removed: $OBSERVABILITY_REGISTRY"
  else
    echo "  ERROR: failed to remove $OBSERVABILITY_REGISTRY — residue remains; remove it manually." >&2
    fail_step "[8/8] observability registry: $OBSERVABILITY_REGISTRY could not be removed"
  fi
fi
shim_is_ours() {
  local _f="$1" _kind="$2" _l2
  [ -f "$_f" ] && [ ! -L "$_f" ] || return 1
  case "$_kind" in
    qmd)
      _l2=$(sed -n '2p' "$_f" 2>/dev/null) || return 1
      case "$_l2" in '# himmel-qmd-wrapper: '*) return 0 ;; esac
      return 1 ;;
    *)
      _l2=$(sed -n '2p' "$_f" 2>/dev/null) || return 1
      local _marker_re='^(#|//) generated by himmelctl( \(HIMMEL-[0-9]+\))?$'
      [[ $_l2 =~ $_marker_re ]] && return 0
      return 1 ;;
  esac
}
qmd_wrapper_leads_to_checkout() {
  local bin
  bin="$(sed -n 's/^FORK_BIN=//p' "$1" 2>/dev/null | head -n 1)"
  bin="${bin//\\/}"
  case "$bin" in */bin/qmd) [ -d "${bin%/bin/qmd}" ] ;; *) return 1 ;; esac
}
remove_command_shim() {
  local _row="$1" _name="$2" _kind="$3" _f="$HOME/.local/bin/$2"
  if [ "$HALTED" -eq 1 ]; then
    STEPS_INCOMPLETE+=("[8/8] command shim $_name: skipped — halted after an earlier failure")
  elif ! class_removes "$_row"; then
    say_machine "  kept (manifest class ${M_CLASS[$_row]}): $_f"
  elif [ ! -e "$_f" ] && [ ! -L "$_f" ]; then
    echo "  absent, skipping: $_f"
  elif [ -L "$_f" ]; then
    echo "  kept: $_f — a symlink, not a launcher himmel wrote"
  elif target_has_symlinked_component_below_home "$_f"; then
    echo "  kept: $_f — a path component under HOME is a symlink; himmel will not remove through it"
  elif [ "$_kind" = himmelctl ] && shim_is_ours "$_f" "$_kind" && edited_since_install "$_f" shim; then
    keep_edited "$_f" "$_edited_unit" || fail_step "[8/8] command shim $_name: your edited $_f could not be moved aside"
  elif ! shim_is_ours "$_f" "$_kind"; then
    echo "  kept: $_f — not himmel's (no himmel marker line)"
  elif [ "$_kind" = qmd ] && qmd_wrapper_leads_to_checkout "$_f"; then
    echo "  kept: $_f — the command of the search tool, which is still there"
  elif guarded run rm -f -- "$_f"; then
    [ "$DRY_RUN" -eq 0 ] && echo "  removed: $_f"
  else
    echo "  ERROR: failed to remove $_f — residue remains; remove it manually." >&2
    fail_step "[8/8] command shim $_name: $_f could not be removed"
  fi
}
for _shim in himmelctl himmelctl.js himmel himmel-secrets; do
  remove_command_shim "$_ix_shims" "$_shim" himmelctl
done
qmd_boot_unit_is_ours() {
  local _line _form _var _env="" _one _re='^ExecStart=/usr/bin/env bash "/([^"\\%]|%%)+/ensure-qmd-daemon\.sh"$'  # t13b-ok: a match pattern only, starts nothing
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  { _line=$(env LC_ALL=C grep -m1 '^ExecStart=' "$1"); } 2>/dev/null || return 1
  [[ "$_line" =~ $_re ]] || return 1
  for _var in QMD_MCP_URL QMD_HTTP_TOKEN_FILE QMD_HTTP_AUTH_FILE QMD_WAIT_TRIES QMD_DAEMON_OFF_FLAG; do  # t13b-ok: names of settings only, starts nothing
    _one=$(LC_ALL=C grep -E "^Environment=\"$_var=([^\"\\]|\\\\.)*\"\$" "$1" 2>/dev/null | head -n 1)
    [ -z "$_one" ] || _env="$_env$_one"$'\n'
  done
  for _form in supervised oneshot; do
    {
      printf '%s\n' '[Unit]' 'Description=Himmel qmd search server (starts before the chief and workers)' 'Before=himmel-recover.service'
      if [ "$_form" = supervised ]; then
        printf '%s\n' 'ConditionEnvironment=!QMD_DAEMON_DISABLED=1' \
          'StartLimitIntervalSec=300' 'StartLimitBurst=5' '' '[Service]' 'Type=forking' 'PIDFile=%t/qmd-daemon.pid' \
          'Restart=on-failure' 'RestartSec=5' 'TimeoutStartSec=120' 'Environment=QMD_UNIT_PIDFILE=%t/qmd-daemon.pid'  # t13b-ok: text to compare a unit file with, starts nothing
      else
        printf '%s\n' '' '[Service]' 'Type=oneshot' 'RemainAfterExit=yes' 'TimeoutStartSec=120'
      fi
      printf '%s\n' 'Environment=PATH=%h/.bun/bin:/usr/local/bin:/usr/bin:/bin'
      printf '%s' "$_env"
      [ "$_form" = oneshot ] || printf '%s\n' "ExecCondition=/bin/sh -c 'test ! -e \"\$\${QMD_DAEMON_OFF_FLAG:-\$\$HOME/.himmel/state/qmd-daemon.off}\"'"  # t13b-ok: text to compare a unit file with, starts nothing
      printf '%s\n' "$_line" '' '[Install]' 'WantedBy=default.target'
    } | cmp -s - "$1" && return 0
  done
  return 1
}
qmd_boot_link_is_ours() {
  [ -L "$1" ] || return 1
  target_has_symlinked_component_below_home "${1%/*}" && return 1
  [ "$1" -ef "$2" ]
}
remove_qmd_boot_unit() {
  local _u _w _name _sc
  _u="$(m_path "$_ix_qmdunit")"; _name="${_u##*/}"
  _w="${_u%/*}/default.target.wants/$_name"; _sc="${QMD_SYSTEMCTL:-systemctl}"
  if [ "$HALTED" -eq 1 ]; then
    STEPS_INCOMPLETE+=("[8/8] qmd boot unit: skipped — halted after an earlier failure")
  elif ! class_removes "$_ix_qmdunit"; then
    say_machine "  kept (manifest class ${M_CLASS[$_ix_qmdunit]}): $_u"
  elif [ ! -e "$_u" ] && [ ! -L "$_u" ]; then
    echo "  absent, skipping: $_u"
  elif target_has_symlinked_component_below_home "$_u"; then
    echo "  kept: $_u — a path component under HOME is a symlink; himmel will not remove through it"
  elif ! qmd_boot_unit_is_ours "$_u"; then
    echo "  kept: $_u — not himmel's (no himmel qmd unit marker)"
  elif { ! qmd_boot_link_is_ours "$_w" "$_u" || guarded run rm -f -- "$_w"; } && guarded run rm -f -- "$_u"; then
    if [ "$DRY_RUN" -eq 0 ]; then
      { [ ! -L "$_w" ] || [ "$_w" -ef "$_u" ]; } || echo "  kept: $_w — not the enable link of $_u, or reached through a symlink"
      echo "  removed: $_u"
      if command -v "$_sc" >/dev/null 2>&1 && ! "$_sc" --user daemon-reload; then  # t13b-ok: reloads unit files only, starts nothing
        echo "  WARN: systemd user manager reload failed — run: systemctl --user daemon-reload" >&2  # t13b-ok: message text only, starts nothing
      fi
    fi
  else
    echo "  ERROR: failed to remove $_u — residue remains; remove it manually." >&2
    fail_step "[8/8] qmd boot unit: $_u could not be removed"
  fi
}
remove_qmd_boot_unit
_cab="$(strip_trailing_slash "$(m_path "$_ix_ca_backups")")"
for _ix in "$_ix_conf" "$_ix_conf_local" "$_ix_conf_json"; do
  _cf="$(m_path "$_ix")"
  if [ "$HALTED" -eq 1 ]; then
    STEPS_INCOMPLETE+=("[8/8] config file ${M_ID[$_ix]}: skipped — halted after an earlier failure")
  elif ! class_removes "$_ix"; then
    say_machine "  kept (manifest class ${M_CLASS[$_ix]}): $_cf"
  elif suspicious_rm_path "$(dirname -- "$_cf")"; then
    echo "  ERROR: refusing to remove suspicious path: '$_cf'" >&2
    fail_step "[8/8] config file ${M_ID[$_ix]}: refused a suspicious path ('$_cf')"
  elif [ ! -e "$_cf" ] && [ ! -L "$_cf" ]; then
    echo "  absent, skipping: $_cf"
  elif keep_for_index "$_cf"; then
    :
  else
    _ca_id=""
    _ca_rc=0
    _ca_live="$_cab"
    [ -z "${HIMMEL_CONFIG_AUDIT_DIR:-}" ] || _ca_live="$HIMMEL_CONFIG_AUDIT_DIR/backups"
    index_path_inside "$_ca_live" || _ca_rc=$?
    [ "$DRY_RUN" -eq 1 ] || [ "$_ca_rc" -ne 1 ] || _ca_id=$(bash "$SCRIPT_DIR/lib/config-audit.sh" pre "$_cf" --script uninstall.sh 2>/dev/null) || _ca_id=""
    if guarded run rm -f -- "$_cf"; then
      if [ "$DRY_RUN" -eq 0 ]; then
        echo "  removed: $_cf"
        if [ "$_ca_rc" -ne 1 ]; then
          echo "  no config audit row for $_cf: your search index is reached through the audit backups"
        else
          bash "$SCRIPT_DIR/lib/config-audit.sh" post "$_ca_id" "$_cf" remove --script uninstall.sh --pid "$$" 2>/dev/null \
            || echo "  WARN: no config audit row for $_cf" >&2
        fi
      fi
    else
      echo "  ERROR: failed to remove $_cf — residue remains; remove it manually." >&2
      fail_step "[8/8] config file ${M_ID[$_ix]}: $_cf could not be removed"
    fi
  fi
done
if [ "$HALTED" -eq 1 ]; then
  STEPS_INCOMPLETE+=("[8/8] config audit backups: skipped — halted after an earlier failure")
elif ! class_removes "$_ix_ca_backups"; then
  say_machine "  kept (manifest class ${M_CLASS[$_ix_ca_backups]}): $_cab"
elif suspicious_rm_path "$_cab"; then
  echo "  ERROR: refusing to remove suspicious path: '$_cab'" >&2
  fail_step "[8/8] config audit backups: refused a suspicious path ('$_cab')"
elif [ ! -e "$_cab" ] && [ ! -L "$_cab" ]; then
  echo "  absent, skipping: $_cab"
elif keep_for_index "$_cab"; then
  :
elif guarded run rm -rf -- "$_cab"; then
  [ "$DRY_RUN" -eq 0 ] && echo "  removed: $_cab"
else
  echo "  ERROR: failed to remove $_cab — residue remains; remove it manually." >&2
  fail_step "[8/8] config audit backups: $_cab could not be removed"
fi
echo ""

remove_if_empty() {
  [ -d "$1" ] && [ ! -L "$1" ] && [ "$1" != "$HOME" ] || return 0
  [ -z "$(ls -A -- "$1" 2>/dev/null)" ] || return 0
  ! keep_for_index "$1" || return 0
  if guarded run rmdir -- "$1"; then
    [ "$DRY_RUN" -eq 1 ] || echo "  removed (empty): $1"
  else
    fail_step "[8/8] leftovers: $1 could not be removed"
  fi
}

profile_refs() {
  local t3="${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json" id jobs
  [ ! -e "$t3" ] || cat -- "$t3" || return 1
  if command -v crontab >/dev/null 2>&1; then
    jobs="$(crontab -l 2>&1)" || [[ $jobs == *"no crontab for"* ]] || return 1
    printf '%s\n' "$jobs"
  fi
  if command -v atq >/dev/null 2>&1; then
    atq 2>/dev/null | while read -r id _; do at -c "$id" 2>/dev/null; done
  fi
  return 0
}

remove_profile_files() {
  local base="$1" refs dir name f sum
  [ -d "$base" ] && [ ! -L "$base" ] || return 0
  if ! refs="$(profile_refs)"; then
    name_kept "$base — T3 Code's settings or your planned jobs could not be read, so its files may still be in use"
    return 0
  fi
  remove_own_file "$base/.gc-stamp"
  for dir in "$base"/*; do
    name="${dir##*/}"
    [[ $name =~ ^(mcp-)?[0-9a-f]{12}$ ]] && [ -d "$dir" ] && [ ! -L "$dir" ] || continue
    if [[ $refs == *"/$name/"* ]]; then
      name_kept "$dir — T3 Code or a planned job still starts an agent with it; take it out there, then run uninstall again"
      continue
    fi
    for f in "$dir"/*.json "$dir"/*.json.*; do
      [ -f "$f" ] && [ ! -L "$f" ] || continue
      if [[ $f =~ \.json\.(tmp\.[0-9]+|[0-9]+\.new)$ ]]; then remove_own_file "$f"; continue; fi
      [ "${f%.json}" != "$f" ] || continue
      if ! sum="$(prov_sha_file "$f")"; then name_kept "$f — it could not be compared with what himmel wrote"
      elif [ "${sum:0:12}" = "${name#mcp-}" ]; then remove_own_file "$f"
      else name_kept "$f — it is not what himmel wrote there"; fi
    done
    remove_if_empty "$dir"
  done
  remove_if_empty "$base"
}

write_project_rest() { printf '%s\n' "$_project_rest" > "$2"; }

strip_project_tickets() {
  local f="$1"
  [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$(dirname -- "$f")" ] || return 0
  grep -Eq '^[[:space:]]*(TRACKER|TICKET_ID_REQUIRED|TICKET_ID_PATTERN|CONVENTIONAL_COMMITS)[[:space:]]*=' "$f" || return 0
  ! keep_for_index "$f" || return 0
  if ! _project_rest="$(sed -E '/^[[:space:]]*(TRACKER|TICKET_ID_REQUIRED|TICKET_ID_PATTERN|CONVENTIONAL_COMMITS)[[:space:]]*=/d' "$f")"; then
    fail_step "[8/8] project tickets: $f could not be read"
  elif [ -z "$_project_rest" ]; then
    remove_own_file "$f"
    remove_if_empty "$(dirname -- "$f")"
  elif [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: would take the ticket choice out of $f"
  elif guarded write_project_rest -- "$f"; then
    echo "  ticket choice removed: $f"
  else
    fail_step "[8/8] project tickets: $f could not be changed"
  fi
}

remove_own_file() {
  [ -f "$1" ] || [ -L "$1" ] || [ -p "$1" ] || return 0
  ! keep_for_index "$1" || return 0
  if guarded run rm -f -- "$1"; then
    [ "$DRY_RUN" -eq 1 ] || echo "  removed: $1"
  else
    fail_step "[8/8] leftovers: $1 could not be removed"
  fi
}

if [ "$HALTED" -eq 1 ]; then
  STEPS_INCOMPLETE+=("[8/8] leftovers: skipped — halted after an earlier failure")
else
  if class_removes "$_ix_pconf"; then
    strip_project_tickets "$(m_path "$_ix_pconf")"
    if git -C "$PWD" config --local --get himmel.trackerPrefix >/dev/null 2>&1; then
      run git -C "$PWD" config --local --unset-all himmel.trackerPrefix || fail_step "[8/8] project tickets: himmel.trackerPrefix could not be removed"
    fi
  fi
  if [ "$ONLY_PROJECT" -eq 0 ]; then
    _agy="$(strip_trailing_slash "$(m_path "$_ix_agy")")"
    if [ -d "$_agy" ] && [ ! -L "$_agy" ]; then
      if suspicious_rm_path "$_agy"; then
        fail_step "[8/8] leftovers: refused a suspicious path ('$_agy')"
      elif keep_for_index "$_agy"; then
        :
      elif guarded run rm -rf -- "$_agy"; then
        [ "$DRY_RUN" -eq 1 ] || echo "  removed: $_agy"
      else
        fail_step "[8/8] leftovers: $_agy could not be removed"
      fi
    fi
    _hcache="$(strip_trailing_slash "$(m_path "$_ix_hcache")")"
    remove_own_file "$_hcache/bank-monitor.state"
    remove_own_file "$_hcache/codex-bank.json"
    remove_if_empty "$_hcache"
    _tlog="$(m_path "$_ix_tlog")"
    [ -z "${XDG_STATE_HOME:-}" ] || _tlog="$XDG_STATE_HOME/himmel/bash-ast-timeouts.log"
    remove_own_file "$_tlog"
    remove_if_empty "${_tlog%/*}/bus"
    remove_if_empty "${_tlog%/*}"
    _stamps="$(m_path "$_ix_stamps")"
    for _stamp in marketplace jira_cli config-ui; do remove_own_file "${_stamps%/*}/$_stamp-built-tree"; done
    for _ext in "${_stamps%/*}"/external-refresh*; do [[ ${_ext##*/} =~ ^external-refresh(-[0-9]+)?\.tsv(\.[0-9]+)?$ ]] || continue; remove_own_file "$_ext"; done
    _history="$(m_path "$_ix_history")"
    if class_removes "$_ix_history"; then
      remove_own_file "$_history"
      remove_own_file "$_history.1"
    fi
    remove_if_empty "$(m_path "$_ix_calocks")"
    _reap="$(m_path "$_ix_reap")"
    _htmp="$(m_path "$_ix_htmp")"
    remove_own_file "$_reap"
    remove_own_file "${_reap%/*}/state/tmp-reap.go"
    remove_own_file "${_reap%/*}/state/tmp-reap.passes"
    if [ ! -L "${_reap%/*}" ] && [ ! -L "$_reap.d" ] && [ -d "$_reap.d" ]; then
      for _archive in "$_reap.d"/run.????????.gz; do
        [[ ${_archive##*/} =~ ^run\.[a-zA-Z0-9]{8}\.gz$ ]] || continue
        [ ! -L "$_archive" ] || continue
        remove_own_file "$_archive"
      done
      remove_if_empty "$_reap.d"
    fi
    remove_own_file "${_reap%/*}/state/tmp-reap-last.json"
    _cron_left=""
    if command -v crontab >/dev/null 2>&1; then _cron_left="$(crontab -l 2>&1)"; fi
    if grep -qE '# HIMMEL-TmpReap[[:space:]]*$' <<<"$_cron_left"; then
      echo "  kept: $_htmp/locks/tmp-reap-cadence.lock — the hourly cleaner is still in your crontab and uses it"
    else
      remove_own_file "$_htmp/locks/tmp-reap-cadence.lock"
    fi
    remove_if_empty "$_htmp/locks"
    remove_if_empty "$_htmp"
    _phase="$(m_path "$_ix_phase")"
    if [ ! -L "$_phase" ] && [ -d "$_phase" ]; then
      for _own in himmel placed live off .tick; do remove_own_file "$_phase/$_own"; done
      for _own in "$_phase"/.new.*; do
        [[ ${_own##*/} =~ ^\.new\.[a-zA-Z0-9]{6}(\.placed|\.live)?$ ]] || continue
        remove_own_file "$_own"
      done
      for _own in "$_phase"/.call.*; do
        [[ ${_own##*/} =~ ^\.call\.([0-9]+)\.[0-9]+(\.late)?$ ]] || continue
        ! kill -0 "${BASH_REMATCH[1]}" 2>/dev/null || continue
        if [ -L "$_own" ] || [ ! -d "$_own" ]; then remove_own_file "$_own"; continue; fi
        ! keep_for_index "$_own" || continue
        if guarded run rm -rf -- "$_own"; then
          [ "$DRY_RUN" -eq 1 ] || echo "  removed: $_own"
        else
          fail_step "[8/8] leftovers: $_own could not be removed"
        fi
      done
      remove_if_empty "$_phase/.lock"
      remove_if_empty "$_phase"
    fi
    for _own in "${_phase%/*}"/.program.??????; do
      [[ ${_own##*/} =~ ^\.program\.[a-zA-Z0-9]{6}$ ]] && [ ! -L "$_own" ] && [ -d "$_own" ] || continue
      remove_own_file "$_own/pin"
      remove_own_file "$_own/himmel"
      remove_if_empty "$_own"
    done
    _phase_log="$(m_path "$_ix_phase_log")"
    _phase_log="${_phase_log%/*}"
    if [ ! -L "$_phase_log" ] && [ -d "$_phase_log" ]; then
      for _own in answered.log fallback.log today.log composed-profiles.jsonl; do remove_own_file "$_phase_log/$_own"; done
      remove_if_empty "$_phase_log"
    fi
    _update_log="$(m_path "$_ix_update_log")"
    _update_log="${_update_log%/*}"
    if class_removes "$_ix_update_log" && [ ! -L "${_update_log%/*}" ] && [ ! -L "$_update_log" ] && [ -d "$_update_log" ]; then
      for _own in "$_update_log"/himmel-update-*.log; do
        [[ ${_own##*/} =~ ^himmel-update-(latest|[0-9]{8}-[0-9]{6}(-[0-9]+)?)\.log$ ]] && [ -f "$_own" ] && [ ! -L "$_own" ] || continue
        remove_own_file "$_own"
      done
      remove_if_empty "$_update_log"
    fi
    _profiles="$(strip_trailing_slash "$(m_path "$_ix_profiles")")"
    remove_profile_files "$_profiles"
    [ "$_profiles" = "$HOME/.himmel/launch-profiles" ] || remove_profile_files "$HOME/.himmel/launch-profiles"
  fi

  if [ "$SKIP_SETTINGS" -ne 1 ]; then
    if _gitdir="$(git -C "$PWD" rev-parse --absolute-git-dir 2>/dev/null)"; then
      remove_own_file "$_gitdir/himmel-install-pending"
    fi
    if [ "$LEDGER_OK" -eq 1 ]; then
      _proj="$(canon_path_native "$PWD" 2>/dev/null)" || _proj="$PWD"
      if [ ! -L "$_proj/.claude" ] && [ ! -L "$_proj/.claude/logs" ] && [ -n "$(prov_read_units --path "$_proj/.codex/codex-hook-adapter.sh" --row adopter-scripts)" ]; then
        remove_own_file "$_proj/.claude/logs/hook-runs.jsonl"
        remove_if_empty "$_proj/.claude/logs"
      fi
      if _made="$(jq -R -r --arg root "$_proj/" '(try fromjson catch null) | select(type == "object") | select(((.path // "") | startswith($root)) and (.manifest_row == "adopter-scripts" or .path == $root + ".agents/hooks.json")) | .made_dirs[]?' \
        "$(prov_ledger_path)" 2>/dev/null)"; then
        _real="$(cd "$_proj" && pwd -P)"
        while IFS= read -r _rel; do
          case "$_rel" in ''|/*|..|../*|*/..|*/../*) continue ;; esac
          if [ -d "$_proj/$_rel" ] && [ "$(cd "$_proj/$_rel" && pwd -P)" != "$_real/$_rel" ]; then
            echo "  kept: $_proj/$_rel — reached through a symlink"
            continue
          fi
          remove_if_empty "$_proj/$_rel"
        done < <(printf '%s\n' "$_made" | LC_ALL=C sort -ur)
      else
        fail_step "[8/8] leftovers: the install record could not be read — the folders install made were left"
      fi
    fi
  fi
fi
echo ""

_kept_tools=""
if [ "$LEDGER_OK" -eq 1 ]; then
  _tool_units=$(prov_read_units --kind tool)
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _kept_tools="$_kept_tools  - $(printf '%s' "$_u" | jq -r '.unit // .path // "?"') — tool himmel installed (documented; uninstall never removes a tool)"$'\n'
    prov_read_outcome kept "$_u" class-keep
  done <<EOF
$_tool_units
EOF
fi

_QMD_FORK_BUILD_ALLOWLIST="node_modules dist"

qmd_fork_removal_confirmed() {
  local _ans=""
  [ "$YES" -ne 1 ] || [ "$ASK_SEARCH_TOOL" -eq 1 ] || return 1
  [ "$_TTY_FD8" -eq 1 ] || return 1
  printf '  Remove the qmd search tool himmel installed at %s? Your search index stays. [y/N] ' "$1"
  read -r _ans <&8 || { _ans=""; echo ""; }
  case "$_ans" in [yY]|[yY][eE][sS]) return 0 ;; esac
  return 1
}

qmd_fork_holds_index() {
  local found rc=0
  found=$(find "$1" \( -name '*.sqlite' -o -name '*.sqlite3' -o -name '*.db' -o -name '*.db3' \) 2>/dev/null) || rc=2
  [ -z "$found" ] || return 0
  [ "$rc" -eq 0 ] || return "$rc"
  index_path_inside "$1"
}

qmd_fork_plain_checkout() {
  local d="$1" top
  [ -d "$d/.git" ] && [ ! -L "$d" ] && [ ! -L "$d/.git" ] && [ -f "$d/.git/config" ] && [ ! -L "$d/.git/config" ] || return 1
  case "$d" in
    "$HOME"/*) ! target_has_symlinked_component_below_home "$d" || return 1 ;;
    *) [ "$(_qmd_canonical_dir "$d" 2>/dev/null)" = "$d" ] || return 1 ;;
  esac
  top="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ] && [ "$top" -ef "$d" ]
}

qmd_fork_pin_moved() {
  local d="$1" stamp="$1/.himmel-build-ok" head
  [ -f "$stamp" ] && [ ! -L "$stamp" ] && qmd_fork_plain_checkout "$d" || return 1
  head=$(git -C "$d" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) || return 1
  printf '%s\n' "$head" | cmp -s - "$stamp" || return 1
  [ "$head" != "$(_qmd_fork_ref)" ] || return 0
  [ -n "$(git -C "$d" for-each-ref --count=1 --contains "$head" --format=x refs/remotes 2>/dev/null)" ]
}

qmd_fork_verdict() {
  local v
  v=$(prov_read_verdict "$1") || return 1
  if [ "$v" = "keep user-modified" ] \
      && qmd_fork_pin_moved "$(dirname -- "$(printf '%s' "$1" | jq -r '.path // empty')")"; then
    v="remove ours"
  fi
  printf '%s\n' "$v"
}

qmd_fork_mark_kept() {
  local fork recorded
  [ "$DRY_RUN" -eq 0 ] && [ "$HALTED" -eq 0 ] || return 0
  fork="$(_qmd_fork_dir)"
  recorded="$(dirname -- "$(printf '%s' "$1" | jq -r '.path // empty')")"
  [ "$recorded" -ef "$fork" ] && qmd_fork_plain_checkout "$fork" && ! suspicious_rm_path "$fork" || return 0
  [ -f "$fork/.himmel-build-ok" ] && [ ! -L "$fork/.himmel-build-ok" ] || return 0
  case "$(qmd_fork_verdict "$1")" in 'remove '*) ;; *) return 0 ;; esac
  git --git-dir="$fork/.git" config --local himmel.created true >/dev/null 2>&1 \
    || echo "  note: could not mark $fork as installed by himmel; once the install record is gone, uninstall will not ask about it"
}

qmd_fork_recorded() {
  local fork="$1" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    p="$(dirname -- "$p")"
    if [ "$p" = "$fork" ] || [ "$p" -ef "$fork" ]; then return 0; fi
  done <<EOF
$(prov_read_units --row qmd-fork --kind file | jq -r '.path // empty')
EOF
  return 1
}

_qmd_marked_into=0
qmd_marked_checkout() {
  local fork u link lu target cfork into=""
  case "${PROV_READ_STATE:-}" in ok|missing) ;; *) return 1 ;; esac
  fork="$(_qmd_fork_dir)"
  qmd_fork_plain_checkout "$fork" || return 1
  [ "$(git --git-dir="$fork/.git" config --local --get himmel.created 2>/dev/null)" = true ] || return 1
  ! qmd_fork_recorded "$fork" || return 1
  u=$(jq -nc --arg p "$fork/.himmel-build-ok" '{kind:"file",path:$p}')
  link="$(_qmd_global_dir)"
  if [ -L "$link" ] && into="$(readlink "$link")" && target="$(_qmd_canonical_dir "$link" 2>/dev/null)" && cfork="$(_qmd_canonical_dir "$fork")"; then
    case "$target/" in "$cfork"/*) _qmd_marked_into=1 ;; esac
  fi
  [ "$HALTED" -eq 0 ] && qmd_stop_server "$u"
  if [ "$HALTED" -eq 0 ] && class_removes "$_ix_qmd"; then
    qmd_unwire_fork_checkout "$u" marked
  else
    qmd_fork_kept_hint "$u"
    return 0
  fi
  [ "$_qmd_marked_into" -eq 1 ] || return 0
  [ -z "$(prov_read_units --row qmd-fork --kind symlink --path "$link")" ] || return 0
  lu=$(jq -nc --arg p "$link" '{kind:"symlink",path:$p}')
  if [ -e "$fork" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "DRY: would remove $link only if the qmd checkout is removed"
    else
      echo "  kept: $link (the qmd global symlink into the checkout, which was not removed)"
    fi
    prov_read_outcome kept "$lu" "checkout-kept"
  elif [ "$(readlink "$link" 2>/dev/null)" != "$into" ]; then
    echo "  kept: $link (it no longer points into the qmd checkout)"
    prov_read_outcome kept "$lu" "replaced"
  elif guarded run rm -f -- "$link"; then
    echo "  removed: $link (qmd global symlink)"
    prov_read_outcome removed "$lu" "ours"
    qmd_put_back_own "$link"
  else
    echo "  WARN: could not remove $link" >&2
    fail_step "qmd-fork ledger remove: $link"
    prov_read_outcome failed "$lu" "step-failed"
  fi
}

qmd_unwire_fork_checkout() {
  local u="$1" verdict action reason path fork_dir resolved expected _porcelain _unpushed _ignored _iline _itop _refs _ident _index_rc=0
  if [ "${2:-}" = marked ]; then
    verdict="remove ours"
    [ "${3:-}" != confirmed ] \
      || [ "$(git --git-dir="$(_qmd_fork_dir)/.git" config --local --get himmel.created 2>/dev/null)" = true ] \
      || verdict="keep replaced"
  else
    verdict=$(qmd_fork_verdict "$u") || { echo "  WARN: qmd fork checkout: could not read current state" >&2; return 0; }
  fi
  action="${verdict%% *}"; reason="${verdict#* }"
  path=$(printf '%s' "$u" | jq -r '.path // empty')
  if [ "$action" != "remove" ] || [ -z "$path" ]; then
    echo "  kept: ${path:-the qmd fork checkout} ($reason)"
    prov_read_outcome kept "$u" "$reason"
    return 0
  fi
  fork_dir="$(dirname -- "$path")"
  expected="$(_qmd_canonical_dir "$(_qmd_fork_dir)" 2>/dev/null)" || expected="$(_qmd_fork_dir)"
  resolved="$(_qmd_canonical_dir "$fork_dir" 2>/dev/null)" || resolved="$fork_dir"
  if [ -z "$resolved" ] || [ "$resolved" != "$expected" ] || [ "$resolved" = "$HOME" ] || [ "$resolved" = "/" ]; then
    echo "  WARN: qmd fork checkout: refusing to remove unexpected path '$fork_dir'" >&2
    fail_step "qmd-fork ledger remove: unexpected fork checkout path ($fork_dir)"
    prov_read_outcome failed "$u" "unexpected-path"
    return 0
  fi
  if suspicious_rm_path "$resolved"; then
    echo "  WARN: qmd fork checkout: refusing suspicious path '$resolved'" >&2
    fail_step "qmd-fork ledger remove: suspicious fork checkout path ($resolved)"
    prov_read_outcome failed "$u" "suspicious-path"
    return 0
  fi
  if ! _porcelain=$(git -C "$resolved" status --porcelain --untracked-files=normal 2>&1); then
    echo "  kept: $resolved (user-modified: could not read git status)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  _porcelain="$(printf '%s\n' "$_porcelain" | grep -v -x '?? \.himmel-build-ok')"
  if [ -n "$_porcelain" ]; then
    echo "  kept: $resolved (user-modified: uncommitted changes)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  if ! _ignored=$(git -C "$resolved" ls-files --others --ignored --exclude-standard --directory 2>&1); then
    echo "  kept: $resolved (user-modified: could not read git status)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  if [ -n "$_ignored" ]; then
    while IFS= read -r _iline; do
      [ -z "$_iline" ] && continue
      _itop="${_iline%%/*}"
      case " $_QMD_FORK_BUILD_ALLOWLIST " in
        *" $_itop "*) continue ;;
      esac
      echo "  kept: $resolved (user-modified: ignored files outside the build output)"
      prov_read_outcome kept "$u" "user-modified"
      return 0
    done <<EOF
$_ignored
EOF
  fi
  if ! _refs=$(git -C "$resolved" for-each-ref --format='%(refname)' refs/stash 2>&1) || [ -n "$_refs" ]; then
    echo "  kept: $resolved (user-modified: a git stash)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  if ! _unpushed=$(git -C "$resolved" log HEAD --branches --reflog --not --remotes -1 2>&1); then
    echo "  kept: $resolved (user-modified: could not read git log)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  if [ -n "$_unpushed" ]; then
    echo "  kept: $resolved (user-modified: unpushed local commits)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  if ! _refs=$(git -C "$resolved" log --tags --not --remotes -1 --format=%H 2>&1) || [ -n "$_refs" ]; then
    _refs=$(git -C "$resolved" for-each-ref --count=1 --contains "$_refs" --format='%(refname:short)' refs/tags 2>/dev/null)
    echo "  kept: $resolved (user-modified: tag ${_refs:-(unknown)} has a commit that is on no remote branch)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  qmd_fork_holds_index "$resolved" || _index_rc=$?
  if [ "$_index_rc" -eq 0 ]; then
    echo "  kept: $resolved (a search index lies inside it)"
    prov_read_outcome kept "$u" "index-inside"
    return 0
  elif [ "$_index_rc" -ne 1 ]; then
    echo "  kept: $resolved (could not be searched for an index)"
    prov_read_outcome kept "$u" "index-unknown"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: would ask before removing $resolved (kept with --yes or no terminal); your search index stays"
    prov_read_outcome kept "$u" "not-confirmed"
    return 0
  fi
  if [ "${3:-}" != confirmed ]; then
    _ident=$(ls -di -- "$resolved" 2>/dev/null)
    qmd_fork_removal_confirmed "$resolved" || {
      echo "  kept: $resolved (not confirmed). To remove the search tool yourself, delete this folder; your search index is not in it."
      prov_read_outcome kept "$u" "not-confirmed"
      return 0
    }
    if [ "$(ls -di -- "$resolved" 2>/dev/null)" != "$_ident" ]; then
      echo "  kept: $resolved (replaced)"
      prov_read_outcome kept "$u" "replaced"
      return 0
    fi
    qmd_unwire_fork_checkout "$u" "${2:-}" confirmed
    return 0
  fi
  if guarded run rm -rf -- "$resolved"; then
    echo "  removed: $resolved (qmd fork checkout)"
    prov_read_outcome removed "$u" "$reason"
  else
    echo "  WARN: could not remove $resolved" >&2
    fail_step "qmd-fork ledger remove: $resolved"
    prov_read_outcome failed "$u" "step-failed"
  fi
}

qmd_fork_kept_hint() {
  local fork_dir
  fork_dir="$(dirname -- "$(printf '%s' "$1" | jq -r '.path // empty')")"
  [ -d "$fork_dir" ] || return 0
  local keep=""
  [ "$KEEP_BACKUPS" -ne 1 ] || keep=" --keep-backups"
  echo "  kept: $fork_dir. A run with --purge-state may ask whether to remove the search tool (it also removes operator state): HIMMEL_UNINSTALL_REAL_HOME=1 bash $(printf '%q' "$SCRIPT_DIR/uninstall.sh") --purge-state$keep"
}

qmd_fork_server_pids() {
  local pid args exe rest ps_out dir js
  ps_out="$(ps axwwo pid=,args= 2>/dev/null)" || return 0
  while read -r pid args; do
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    [ "$pid" -ne "$$" ] && [ "$pid" -ne "$PPID" ] || continue
    exe="${args%% *}"
    case "${exe##*/}" in bun|node) ;; *) continue ;; esac
    for dir in "$@"; do
      js="$dir/dist/cli/qmd.js"
      case " $args " in *" $js "*) ;; *) continue ;; esac
      rest="${args#*"$js"} "
      case "$rest" in *" mcp --http "*) echo "$pid"; break ;; esac
    done
  done <<EOF
$ps_out
EOF
}

qmd_stop_server() {
  local u="$1" recorded fork pids pid waited spelled
  recorded="$(printf '%s' "$u" | jq -r '.path // empty')"
  [ -n "$recorded" ] || return 0
  recorded="$(dirname -- "$recorded")"
  fork="$(_qmd_canonical_dir "$recorded" 2>/dev/null)" || fork="$recorded"
  spelled="$(_qmd_fork_dir)"
  [ "$(_qmd_canonical_dir "$spelled" 2>/dev/null)" = "$fork" ] || spelled="$recorded"
  pids="$(qmd_fork_server_pids "$recorded" "$fork" "$spelled")"
  if [ -z "$pids" ]; then
    echo "  qmd server: none running from $fork"
    return 0
  fi
  for pid in $pids; do
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "DRY: stop qmd server pid $pid ($fork)"
      continue
    fi
    kill -TERM "$pid" 2>/dev/null || true
    waited=0
    while [ "$waited" -lt 10 ] && kill -0 "$pid" 2>/dev/null; do
      sleep 1
      waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null && grep -qx "$pid" <<<"$(qmd_fork_server_pids "$recorded" "$fork" "$spelled")"; then
      kill -KILL "$pid" 2>/dev/null || true
      sleep 1
    fi
    if kill -0 "$pid" 2>/dev/null; then
      echo "  WARN: qmd server pid $pid is still running" >&2
      fail_step "qmd server stop: pid $pid"
    else
      echo "  stopped: qmd server pid $pid ($fork)"
    fi
  done
}

qmd_put_back_own() {
  local path="$1" aside="" d n best=-1
  [ ! -e "$path" ] || [ "$DRY_RUN" -eq 1 ] || return 0
  for d in "$path".pre-fork-backup "$path".pre-fork-backup.[0-9]*; do
    [ -f "$d/.himmel-moved-aside" ] && [ ! -L "$d/.himmel-moved-aside" ] && [ ! -L "$d" ] || continue
    [ "$(cat -- "$d/.himmel-moved-aside" 2>/dev/null)" = 'moved aside by himmel install' ] || continue
    n="${d#"$path".pre-fork-backup}"
    n="${n#.}"
    case "$n" in *[!0-9]*) continue ;; esac
    [ "$((10#${n:-0}))" -gt "$best" ] || continue
    best=$((10#${n:-0}))
    aside="$d"
  done
  [ -n "$aside" ] || return 0
  ! keep_for_index "$aside" || return 0
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY: would restore: $path (from $aside)"
  elif guarded run mv -- "$aside" "$path" && guarded run rm -f -- "$path/.himmel-moved-aside"; then
    echo "  restored: $path (your own qmd, moved aside at install)"
  else
    echo "  WARN: could not put your own qmd back; look at $aside and $path" >&2
    fail_step "qmd-fork ledger restore: $path"
  fi
}

qmd_unwire_global_symlink() {
  local u="$1" path ours cur_target cur_sha post_sha
  path=$(printf '%s' "$u" | jq -r '.path // empty')
  if printf '%s' "$u" | jq -e '(.ops // []) | index("create")' >/dev/null 2>&1; then ours=1; else ours=0; fi
  if [ -z "$path" ]; then
    echo "  WARN: qmd global symlink: unit has no path" >&2
    prov_read_outcome kept "$u" "no-path"
    return 0
  fi
  if [ "$ours" -ne 1 ]; then
    echo "  kept: $path (preexisted)"
    prov_read_outcome kept "$u" "preexisted"
    return 0
  fi
  if [ ! -L "$path" ]; then
    echo "  kept: $path (already-absent)"
    prov_read_outcome kept "$u" "already-absent"
    qmd_put_back_own "$path"
    return 0
  fi
  cur_target="$(readlink -- "$path" 2>/dev/null || true)"
  cur_sha="$(prov_sha_text "$cur_target")"
  post_sha=$(printf '%s' "$u" | jq -r '.eff_post.sha // empty')
  if [ -z "$post_sha" ] || [ "$cur_sha" != "$post_sha" ]; then
    echo "  kept: $path (user-modified)"
    prov_read_outcome kept "$u" "user-modified"
    return 0
  fi
  local fork target
  fork="$(_qmd_fork_dir)"
  if [ -d "$fork" ]; then
    target="$(_qmd_canonical_dir "$cur_target" 2>/dev/null)" || target="$cur_target"
    case "$target/" in
      "$fork"/*|"$(_qmd_canonical_dir "$fork" 2>/dev/null || printf '%s' "$fork")"/*)
        if [ "$DRY_RUN" -eq 1 ]; then
          echo "DRY: would remove $path only if the qmd checkout is removed"
        else
          echo "  kept: $path (the qmd global symlink into the checkout, which was not removed)"
        fi
        prov_read_outcome kept "$u" "checkout-kept"
        return 0 ;;
    esac
  fi
  if keep_for_index "$path"; then
    prov_read_outcome kept "$u" "index-path"
    return 0
  fi
  if guarded run rm -f -- "$path"; then
    [ "$DRY_RUN" -eq 0 ] && echo "  removed: $path (qmd global symlink)"
    prov_read_outcome removed "$u" "ours"
    qmd_put_back_own "$path"
  else
    echo "  WARN: could not remove $path" >&2
    fail_step "qmd-fork ledger remove: $path"
    prov_read_outcome failed "$u" "step-failed"
  fi
}

qmd_print_stub_kept_line() {
  local u="$1" path=""
  [ -n "$u" ] && path=$(printf '%s' "$u" | jq -r '.path // empty')
  [ -n "$path" ] || return 0
  [ "$LEDGER_OK" -eq 1 ] && prov_read_outcome kept "$u" class-keep
  if [ -f "$path" ]; then
    echo "  kept: $path — the qmd plugin stub himmel patched, left in place (reverting it restores a broken vendor stub); it is in ~/.claude/plugins/cache, which himmel does not remove"
  fi
}

say_machine "[qmd] provenance-recorded qmd install:"
# shellcheck source=lib/qmd-bin.sh
. "$SCRIPT_DIR/lib/qmd-bin.sh"
_qmd_stub_unit=""
if [ "$LEDGER_OK" -eq 1 ]; then
  _qmd_units=$(prov_read_units --row qmd-fork)
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    [ "$(printf '%s' "$_u" | jq -r '.kind // ""')" = "collection" ] || continue
    echo "  kept: $(printf '%s' "$_u" | jq -r '.unit // "a qmd collection"') (your search index is never changed)"
    prov_read_outcome kept "$_u" "index-never-changed"
  done <<EOF
$_qmd_units
EOF
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _qkind=$(printf '%s' "$_u" | jq -r '.kind // ""')
    case "$_qkind" in
      file)
        if printf '%s' "$_u" | jq -e '(.ops // []) | index("create")' >/dev/null 2>&1; then
          [ "$HALTED" -eq 0 ] && qmd_stop_server "$_u"
          if [ "$HALTED" -eq 0 ] && class_removes "$_ix_qmd"; then
            qmd_unwire_fork_checkout "$_u"
          else
            qmd_fork_kept_hint "$_u"
          fi
          qmd_fork_mark_kept "$_u"
        else
          _qmd_stub_unit="$_u"
        fi ;;
    esac
  done <<EOF
$_qmd_units
EOF
  qmd_marked_checkout || true
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    [ "$(printf '%s' "$_u" | jq -r '.kind // ""')" = "symlink" ] || continue
    [ "$HALTED" -eq 0 ] && class_removes "$_ix_qmd" && qmd_unwire_global_symlink "$_u"
  done <<EOF
$_qmd_units
EOF
elif qmd_marked_checkout; then
  if [ "$PURGE_STATE" -eq 1 ]; then
    if [ "$_qmd_marked_into" -eq 1 ]; then
      echo "  kept: a qmd collection (your search index is never changed)"
    else
      echo "  kept (no ledger): $(_qmd_global_dir) and its index collection — provenance cannot tell a himmel-created qmd from a pre-existing one without a ledger"
    fi
  fi
elif [ "$PURGE_STATE" -eq 1 ]; then
  echo "  kept (no ledger): $(_qmd_fork_dir), $(_qmd_global_dir) and its index collection — provenance cannot tell a himmel-created qmd from a pre-existing one without a ledger"
fi
remove_command_shim "$_ix_qmdw" qmd qmd
qmd_print_stub_kept_line "$_qmd_stub_unit"
echo ""

if [ "$LEDGER_OK" -eq 1 ]; then
  prov_read_reconcile_report
else
  _dry_lbl=""; [ "$DRY_RUN" -eq 1 ] && _dry_lbl="DRY: "
  echo "${_dry_lbl}Reconcile report - no install record; the 'kept' lines above name what stays"
fi
echo ""

if [ "$LEDGER_OK" -eq 1 ]; then
  if [ "$HALTED" -eq 1 ]; then
    prov_read_session_end halted
  else
    _prov_session_iid="$_PROV_READ_IID"
    prov_read_session_end ok
    if [ "$PURGE_STATE" -eq 1 ]; then
      _prov_scan_dir="$(prov_dir 2>/dev/null || true)"
      _prov_scan_ledger="${_prov_scan_dir:+$_prov_scan_dir/provenance.jsonl}"
      _prov_handled_keys=""
      if [ -n "$_prov_session_iid" ] && [ -n "$_prov_scan_ledger" ] && [ -f "$_prov_scan_ledger" ]; then
        _prov_handled_keys="$(jq -c --arg iid "$_prov_session_iid" \
          "$PROV_READ_HANDLED_JQ"'select(.iid==$iid and handled(.op; .reason)) | [(.path // ""), (.unit // "")]' \
          "$_prov_scan_ledger")"
      fi
      _prov_handled_keys="
$_prov_handled_keys
"
      _prov_unrestored=""
      _prov_held_backups=""
      if ! _prov_units_raw="$(prov_read_units)"; then
        echo "WARN: refusing --purge-state — could not read the provenance ledger units (prov_read_units failed)" >&2
        fail_step "[8/8] provenance ledger: refused to purge — provenance ledger unreadable"
      else
        while IFS= read -r _pu; do
          [ -n "$_pu" ] || continue
          if ! printf '%s' "$_pu" | jq -e '.
# pu-json' >/dev/null 2>&1; then
            _prov_unrestored="${_prov_unrestored}(unparsable provenance row)"$'\n'
            continue
          fi
          _pu_path="$(printf '%s' "$_pu" | jq -r '.path // empty')"
          [ -n "$_pu_path" ] || continue
          printf '%s' "$_pu" | jq -e '.eff_pre.backup? // empty' >/dev/null 2>&1 || continue
          _pu_unit="$(printf '%s' "$_pu" | jq -r '.unit // ""')"
          _pu_key="$(jq -cn --arg p "$_pu_path" --arg u "$_pu_unit" '[$p,$u]')"
          case "$_prov_handled_keys" in *"
$_pu_key
"*) continue ;; esac
          if ! _pu_verdict="$(prov_read_verdict "$_pu")"; then
            _prov_unrestored="${_prov_unrestored}${_pu_path}"$'\n'
            continue
          fi
          if prov_read_unit_resolved "$_pu" ""; then
            continue
          fi
          _prov_held_backups="${_prov_held_backups}${_pu_path}"$'\n'
        done <<EOF
$_prov_units_raw
EOF
      fi
      if [ "${PROV_READ_BAD_ROWS:-0}" -gt 0 ] 2>/dev/null; then
        _prov_unrestored="${_prov_unrestored}(unparsable provenance ledger row(s): $PROV_READ_BAD_ROWS)"$'\n'
      fi
      if [ -n "$_prov_scan_dir" ] && [ -n "$_prov_scan_ledger" ] && [ -f "$_prov_scan_ledger" ]; then
        _prov_scan_backups_dir="$_prov_scan_dir/provenance-backups"
        if [ -d "$_prov_scan_backups_dir" ]; then
          _prov_known_backups="$(jq -R -r -s '
            split("\n") as $lines
            | (if ($lines|length) > 0 and $lines[-1] == "" then $lines[0:-1] else $lines end)[]
            | (try fromjson catch null)
            | select(. != null)
            | ((.pre.backup? // empty), (.snap? // empty))
          ' "$_prov_scan_ledger" 2>/dev/null)"
          _prov_known_backups="
$_prov_known_backups
"
          while IFS= read -r _pb_file; do
            [ -n "$_pb_file" ] || continue
            case "$_prov_known_backups" in
              *"
$_pb_file
"*) continue ;;
            esac
            _prov_unrestored="${_prov_unrestored}${_pb_file} (orphan backup: no ledger row accounts for it)"$'\n'
          done <<EOF
$(find "$_prov_scan_backups_dir" -type f 2>/dev/null)
EOF
        fi
      fi
      if [ -n "$_prov_unrestored" ]; then
        echo "WARN: refusing --purge-state — these backups have not been restored:" >&2
        printf '%s' "$_prov_unrestored" | while IFS= read -r _pu_path; do
          [ -n "$_pu_path" ] || continue
          echo "  $_pu_path (re-run uninstall.sh from its project directory to restore, then --purge-state)" >&2
        done
        fail_step "[8/8] provenance ledger: refused to purge — unrestored backup(s) would be lost"
      fi
      if [ -n "$_prov_held_backups" ] && [ "$KEEP_BACKUPS" -ne 1 ]; then
        echo "WARN: refusing --purge-state — these backups are still held:" >&2
        printf '%s' "$_prov_held_backups" | while IFS= read -r _pu_path; do
          [ -n "$_pu_path" ] || continue
          echo "  $_pu_path (resolve it -- edit or delete the file, then re-run uninstall.sh from its project directory -- or re-run with --keep-backups to retain it)" >&2
        done
        fail_step "[8/8] provenance ledger: refused to purge — held backup(s) would be lost (see --keep-backups)"
      fi
      if [ "$HALTED" -eq 0 ]; then
        _prov_base_dir="$(prov_dir 2>/dev/null || true)"
        if [ -z "$_prov_base_dir" ] || suspicious_rm_path "$_prov_base_dir"; then
          echo "WARN: refusing to purge the provenance ledger — suspicious path: '$_prov_base_dir'" >&2
          fail_step "[8/8] provenance ledger: refused a suspicious ledger directory ('$_prov_base_dir')"
        else
          _prov_backups_dir="$_prov_base_dir/provenance-backups"
          _prov_ledger_file="$_prov_base_dir/provenance.jsonl"
          if [ "$KEEP_BACKUPS" -eq 1 ]; then
            _prov_retained_dir="$_prov_base_dir/retained-$(date -u +%Y%m%dT%H%M%SZ)"
            if [ "$DRY_RUN" -eq 1 ]; then
              echo "DRY: would retain provenance ledger + backups into $_prov_retained_dir"
            else
              _prov_retained_suffix=0
              _prov_retain_ok=1
              while ! _prov_mkdir_err=$(guarded run mkdir -- "$_prov_retained_dir" 2>&1); do
                if [ ! -e "$_prov_retained_dir" ] && [ ! -L "$_prov_retained_dir" ]; then
                  echo "WARN: $_prov_mkdir_err" >&2
                  fail_step "[8/8] provenance ledger: could not create a retained-* directory under $_prov_base_dir"
                  _prov_retain_ok=0
                  break
                fi
                _prov_retained_suffix=$((_prov_retained_suffix + 1))
                if [ "$_prov_retained_suffix" -gt 1000 ]; then
                  fail_step "[8/8] provenance ledger: could not create a fresh retained-* directory under $_prov_base_dir"
                  _prov_retain_ok=0
                  break
                fi
                _prov_retained_dir="$_prov_base_dir/retained-$(date -u +%Y%m%dT%H%M%SZ)-$_prov_retained_suffix"
              done
              if [ "$_prov_retain_ok" -eq 1 ]; then
                if { [ -d "$_prov_backups_dir" ] || [ -L "$_prov_backups_dir" ]; } && ! keep_for_index "$_prov_backups_dir"; then
                  guarded run mv -- "$_prov_backups_dir" "$_prov_retained_dir/provenance-backups" || _prov_retain_ok=0
                fi
                if [ "$_prov_retain_ok" -eq 1 ] && [ -f "$_prov_ledger_file" ] && ! keep_for_index "$_prov_ledger_file"; then
                  guarded run mv -- "$_prov_ledger_file" "$_prov_retained_dir/provenance.jsonl" || _prov_retain_ok=0
                fi
                if [ "$_prov_retain_ok" -eq 1 ]; then
                  echo "Retained provenance ledger + backups: $_prov_retained_dir"
                  echo "  (never deleted automatically -- delete that directory yourself once you no longer need it)"
                else
                  fail_step "[8/8] provenance ledger: retaining into $_prov_retained_dir failed"
                fi
              fi
            fi
          else
            if keep_for_index "$_prov_backups_dir"; then
              :
            elif [ -L "$_prov_backups_dir" ]; then
              guarded run rm -f -- "$_prov_backups_dir"
            else
              guarded run rm -rf -- "$_prov_backups_dir"
            fi
            keep_for_index "$_prov_ledger_file" || guarded run rm -f -- "$_prov_ledger_file"
          fi
        fi
      fi
    elif [ "$KEEP_BACKUPS" -ne 1 ]; then
      if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY: would prune provenance-backups/"
      elif ! keep_for_index "$(prov_dir)/provenance-backups"; then
        prov_read_prune_backups
      fi
    fi
  fi
fi

warn_opened_by_git_exclude

if [ "${#STEPS_INCOMPLETE[@]}" -gt 0 ]; then
  {
    echo "Uninstall INCOMPLETE — ${#STEPS_INCOMPLETE[@]} step(s) did not run:"
    for _step in "${STEPS_INCOMPLETE[@]}"; do
      echo "  - $_step"
    done
    echo ""
    if [ -n "$HALTED_AT" ]; then
      echo "Halted at: $HALTED_AT"
      echo "No later step ran — the machine is unchanged past that point."
      echo ""
    fi
    echo "Nothing was removed by those steps."
    if [ -n "$HALT_SKIP_FLAG" ]; then
      echo "To accept that gap deliberately and finish the rest, run (from the"
      echo "adopted project directory; \`himmelctl uninstall\` does not forward --skip-* flags):"
      echo "    $(rerun_command "$HALT_SKIP_FLAG")"
      echo "Or fix the cause first and re-run:"
    else
      echo "Fix the cause and re-run:"
    fi
    echo "    $(rerun_command)"
    [ -z "$HALTED_AT" ] || echo "ANY failed step halts every later one."
    echo "Re-running is safe and repairs a half-torn-down machine:"
    echo "it re-adds any marketplace its still-installed plugins need."
  } >&2
  exit 2
fi

if [ "$DRY_RUN" -eq 0 ]; then
  for _mi in "${!M_ID[@]}"; do
    case "${M_KIND[$_mi]}:${M_ID[$_mi]}" in
      dir:*|file:himmel-conf|file:himmel-conf-local|file:himmel-config-json|file:settings-history) ;;
      *) continue ;;
    esac
    class_removes "$_mi" || continue
    step_skipped "${M_STEP[$_mi]}" && continue
    _mp="$(strip_trailing_slash "$(m_path "$_mi")")"
    case $'\n'"$_INDEX_KEPT" in *$'\n'"$_mp"$'\n'*) continue ;; esac
    _older=""
    [ "${M_ID[$_mi]}" != settings-history ] || _older="$_mp.1"
    for _rb in "$_mp" ${_older:+"$_older"}; do
      if [ -e "$_rb" ] || [ -L "$_rb" ]; then
        echo "  ERROR: $_rb is still present after uninstall" >&2
        STEPS_INCOMPLETE+=("read-back: ${M_ID[$_mi]} $_rb still present")
      else
        echo "  verified: absent $_rb"
      fi
    done
  done
  if [ "${#STEPS_INCOMPLETE[@]}" -gt 0 ]; then
    echo "Uninstall INCOMPLETE — read-back found residue:" >&2
    for _step in "${STEPS_INCOMPLETE[@]}"; do echo "  - $_step" >&2; done
    exit 2
  fi
fi

if [ "$ONLY_PROJECT" -eq 1 ]; then
  if [ "$DRY_RUN" -eq 1 ]; then echo "This was the preview: nothing has changed."
  else echo "Done: himmel is out of this project."; fi
  exit 0
fi

echo "Uninstall complete."
echo ""
echo "NOT touched (by design):"
for _mi in "${!M_ID[@]}"; do
  m_applies "$_mi" || continue
  case "${M_CLASS[$_mi]}" in
    keep)
      _mp=$(m_path "$_mi")
      [ "$_mp" = "-" ] && _mp="(${M_ID[$_mi]})"
      [ "${M_ID[$_mi]}" = "himmel-clone" ] && [ ! -e "$_mp" ] && _mp="$_mp (not present)"
      echo "  - $_mp — $(m_what "$_mi")" ;;
    state)
      _purge_does="removes it"; [ "${M_ID[$_mi]}" != "qmd-fork" ] || _purge_does="may ask about it"
      state_removed || echo "  - $(m_path "$_mi") — $(m_what "$_mi") (operator state; --purge-state $_purge_does)" ;;
  esac
done
if [ -n "$_kept_tools" ]; then printf '%s' "$_kept_tools"; fi
if [ -n "$_kept_changed" ]; then printf '%s' "$_kept_changed"; fi

if [ "$PURGE_STATE" -eq 1 ] && [ "$HALTED" -eq 0 ] && command -v jq >/dev/null 2>&1; then
  _bundle_dir="${HIMMEL_PROVENANCE_DIR:-$HOME/.himmel}/uninstall"
  if [ -d "$_bundle_dir" ] && [ ! -L "$_bundle_dir" ] && [ -f "$_bundle_dir/bundle.json" ] \
      && jq -e --arg m "$BUNDLE_MARKER" '.marker == $m' "$_bundle_dir/bundle.json" >/dev/null 2>&1; then
    if keep_for_index "$_bundle_dir"; then exit 0; fi
    echo "  removing the standalone uninstaller bundle: $_bundle_dir"
    { guarded run rm -rf -- "$_bundle_dir"; exit $?; }
  elif [ -e "$_bundle_dir" ]; then
    echo "  kept: not himmel's ($_bundle_dir)"
  fi
fi

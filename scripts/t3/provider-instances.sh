#!/usr/bin/env bash
# scripts/t3/provider-instances.sh - make every himmel launch profile a T3 Code
# provider instance (claudeAgent_<profile>) in a T3 settings file.
# Platform: POSIX bash 3.2+, jq, node (default resolver).
set -u
unset CDPATH
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "provider-instances.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/t3/provider-instances.sh || exit 96
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MODE=dry-run
FILE=""
ONLY=""
MAINT=0
CLOSE=0
COMPOSE=""
REASON=""
REMOVE=""
UNOWNED=0
die() { echo "provider-instances: $2" >&2; exit "$1"; }

usage() {
    cat <<'EOF'
provider-instances.sh — manage T3 Code providerInstances entries in a T3 settings file.

Usage:
  provider-instances.sh [--dry-run | --apply [--close-working-sessions]]
                        [--maintainer-hooks] [--only <id>]...
                        --settings-file <path>
  provider-instances.sh [--dry-run | --apply [--close-working-sessions]]
                        --compose <a,b> --reason <why>
                        --settings-file <path>
  provider-instances.sh [--dry-run | --apply] --remove <id>
                        --settings-file <path>
  provider-instances.sh --unowned --settings-file <path>
  provider-instances.sh -h | --help

Options:
  --settings-file <path>     Target T3 settings JSON file (required; symlinks
                             are refused).
  --dry-run                  Default mode: print the proposed providerInstances
                             diff, any working-session holds, session temp dirs
                             that would be created, and recommended IDs for
                             .t3.instance_narrow in ~/.himmel/config.json.
                             Leaves <path> untouched.
  --apply                    Refresh stale shared Codex role skills when no
                             Codex session blocks it, create mode-700 session
                             TMPDIR directories (when a disk temp root is
                             available), back up <path> to
                             <path>.bak.<UTC stamp> (keeping the newest
                             T3_PI_MAX_BACKUPS, default 5), and atomically
                             replace <path>. Changed profiles with working T3
                             sessions keep their old entries and wait (exit 5);
                             without --close-working-sessions, if working-
                             session state cannot be read, all changes wait
                             and <path> is not updated.
  --close-working-sessions   With --apply: write all changed profiles without
                             holding back profiles that have working sessions.
  --maintainer-hooks         Include claudeAgent_maintainer-hooks (refused
                             inside a Claude session where CLAUDECODE is set;
                             cannot combine with --compose; ignored if --only
                             does not include claudeAgent_maintainer-hooks).
  --only <id>                Limit updates/removals to the named instance ID
                             (repeatable; [A-Za-z0-9._-]+; cannot combine with
                             --compose).
  --compose <a,b>            Compose a profile from comma-separated parts
                             (requires --reason; cannot combine with --only or
                             --maintainer-hooks).
  --reason <why>             Reason text for --compose.
  --remove <id>              Take out this one entry, which no himmel profile
                             owns. A built-in id is refused, and so is an entry
                             with a profile's name or settings file. An entry
                             with open threads is kept as it is. Cannot combine
                             with --only, --compose or --maintainer-hooks.
  --unowned                  Print the ids of the Claude, Antigravity and Codex
                             entries no himmel profile owns, one per line, and
                             exit. Writes nothing.
  -h, --help                 Print this help and exit 0 (runs after the
                             chokepoint seam guard).

Behavior:
  - Scripts, registries, and profile settings are read from the primary
    checkout only; conflicting override env vars or an existing ~/.jq file
    are refused (exit 2).
  - Non-built-in claudeAgent entries covering a resolved profile get
    config.usageLimits=false when unset or null (explicit values are kept).
  - Every claudeAgent instance with a list/absent environment gets the
    CLAUDE_CODE_SUBAGENT_MODEL and CLAUDE_CODE_SUBAGENT_EFFORT defaults from
    subagent-caps.sh if not already set.
  - When a disk temp root is available, every instance with a list/absent
    environment (except ids outside [A-Za-z0-9._-], and maintainer entries without
    --maintainer-hooks, which keep their original form) gets
    TMPDIR=<root>/session.t3-<id> (tracked in <path>.tmproot; a custom
    TMPDIR is kept) and Claude instances also get
    CLAUDE_CODE_TMPDIR set to the system temp directory if not already set.
  - Maintainer-grant profiles refused by the resolver with rc 4 are skipped.
    Built-in "claudeAgent" receives the default Artifact deny when it has no
    custom launchArgs; profiles marked null or t3Entry=false in their registry
    (including "operator") are skipped and get no new entry.
  - Relay copies listed in .t3.relay_instances (~/.himmel/config.json) add
    <id>_relay entries (skipped for denied roles, Antigravity profile
    instances, and registered Codex roles; built-in "codex" with no settings
    entry requires T3_PI_BUILTIN_RELAY=1).
  - Antigravity profile instances (antigravity_<p>) are checked and added only
    when <path> is <T3 home>/userdata/<file>, and when
    antigravity-profiles.sh --check exits 0 with "OK antigravity_<p>" (rc 1
    "NOT OK" skips; other failures exit 2); existing Antigravity entries are
    not replaced wholesale, though generated displayName labels, missing
    worker HIMMEL_CONSOLE_LEG=1 or TMPDIR env entries, and retirement cleanup
    still apply.
  - Codex profile instances (codex_<p>) are added—or have their launchArgs
    updated while preserving operator launch policy—when codex-profiles.sh
    --check --profile <p> exits 0 with "OK codex_<p>". An entry with a custom
    homePath or shadowHomePath keeps its config, but its generated
    displayName label, worker HIMMEL_CONSOLE_LEG and TMPDIR env entries
    still apply. With --apply, stale shared Codex role skills are refreshed
    once first (not when run from a Codex thread's own home; it waits while
    a working session uses the shared Codex home or has no instance ID, or
    working-session state cannot be read, unless --close-working-sessions),
    and a profile that then checks OK is added or updated. rc 1 "NOT OK" skips the entry; other failures exit 2.
  - Retired profile entries written by this tool are dropped unless open
    threads still reference them (or open thread state is unreadable).

Environment:
  T3_PI_PROFILES             Comma-separated Claude profile list (default:
                             plugin-profiles.mjs --list).
  T3_PI_MAX_BACKUPS          Max <path>.bak.* backups to keep (1-9999;
                             default: 5).
  T3_PI_BUILTIN_RELAY=1      Allow a relay copy for built-in "codex" with no settings entry.
  HIMMEL_TMP_ROOT            Disk temp root for per-instance TMPDIR dirs.

Exit codes:
  0   Succeeded, or --help.
  2   Usage error, missing/symlinked/malformed <path>, ~/.jq present, pinned
      env var conflict, resolver/helper/jq failure, or <path> changed mid-run.
  3   Malformed launchArgs, or an instance environment/launchArgs carries a
      guard-bypass or permission-bypass flag (<path> left untouched).
  5   --apply: a changed profile waits on a working T3 session, a retired
      entry is kept because open threads use it, or working/open thread state
      could not be read (changes wait, retired entries are kept).
  96  Chokepoint seam guard refusal (seam mismatch or unreadable guard lib).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) MODE=dry-run; shift ;;
        --apply) MODE=apply; shift ;;
        --maintainer-hooks) MAINT=1; shift ;;
        --close-working-sessions) CLOSE=1; shift ;;
        --compose) { [ $# -ge 2 ] && [ -n "$2" ]; } || die 2 "--compose needs a comma list of profiles"; COMPOSE="$2"; shift 2 ;;
        --reason) { [ $# -ge 2 ] && [ -n "$2" ]; } || die 2 "--reason needs a text"; REASON="$2"; shift 2 ;;
        --settings-file) [ $# -ge 2 ] || die 2 "--settings-file needs a path"; FILE="$2"; shift 2 ;;
        --only)
            [ $# -ge 2 ] || die 2 "--only needs an instance id"
            case "$2" in ''|*[!A-Za-z0-9._-]*) die 2 "bad --only instance id '$2'" ;; esac
            ONLY="$ONLY $2"; shift 2 ;;
        --remove)
            [ $# -ge 2 ] || die 2 "--remove needs an instance id"
            case "$2" in ''|*[!A-Za-z0-9._-]*) die 2 "bad --remove instance id '$2'" ;; esac
            [ -z "$REMOVE" ] || die 2 "--remove takes one instance id"
            REMOVE="$2"; shift 2 ;;
        --unowned) UNOWNED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die 2 "usage: provider-instances.sh [--dry-run | --apply [--close-working-sessions]] [--maintainer-hooks] [--only <id>]... [--compose <a,b> --reason <why>] [--remove <id> | --unowned] --settings-file <path> (got '$1')" ;;
    esac
done
[ "$MAINT" = 0 ] || [ -z "${CLAUDECODE:-}" ] || die 2 "--maintainer-hooks refused inside a Claude session (operator only; nothing written)"
[ -n "$FILE" ] || die 2 "--settings-file <path> is required"
[ -z "$COMPOSE$REASON" ] || { [ -n "$COMPOSE" ] && [ -n "$REASON" ] && [ -z "$ONLY" ] && [ "$MAINT" = 0 ]; } \
    || die 2 "--compose goes with --reason, and without --only and --maintainer-hooks"
if [ -n "$REMOVE" ]; then
    [ -z "$COMPOSE$ONLY" ] && [ "$MAINT$UNOWNED" = 00 ] || die 2 "--remove goes without --only, --compose, --unowned and --maintainer-hooks"
    ONLY=" $REMOVE"
fi
[ ! -L "$FILE" ] || die 2 "settings file is a symlink, refusing to read or replace it (nothing written): $FILE"
[ -f "$FILE" ] || die 2 "settings file not found: $FILE"
MAX_BAK="${T3_PI_MAX_BACKUPS:-5}"
case "$MAX_BAK" in ''|*[!0-9]*|0|0[0-9]*|[0-9][0-9][0-9][0-9][0-9]*) die 2 "T3_PI_MAX_BACKUPS must be a positive integer (got '$MAX_BAK')" ;; esac

listed_worktree() {
    local ptr admin line n=0
    [ -f "$1/.git" ] && [ ! -L "$1/.git" ] || return 1
    IFS= read -r ptr < "$1/.git" || [ -n "$ptr" ] || return 1
    case "$ptr" in "gitdir: "*) ptr="${ptr#gitdir: }" ;; *) return 1 ;; esac
    ptr="$(cd "$1" && cd -P "$ptr" 2>/dev/null && pwd -P)" || return 1
    admin="$(cd -P "$2/.git/worktrees" 2>/dev/null && pwd -P)" || return 1
    case "$ptr" in "$admin"/*) ;; *) return 1 ;; esac
    while IFS= read -r line; do
        case "$line" in
            "worktree "*) n=$((n + 1)); [ "$n" -gt 1 ] && [ "${line#worktree }" -ef "$1" ] && return 0 ;;
        esac
    done <<EOF
$("$(_csg_bin env)" -i "$(_csg_bin git)" -C "$2" worktree list --porcelain 2>/dev/null)
EOF
    return 1
}
TREE="$(cd -P "$HERE/../.." && pwd -P)" || die 2 "cannot resolve this copy's tree"
if [ ! -e "$TREE/.git" ] && [ ! -L "$TREE/.git" ]; then
    P="$TREE"
else
    P="$(_csg_primary_of "$HERE")"
    { [ -n "$P" ] && P="$(cd -P "$P" 2>/dev/null && pwd -P)"; } || die 2 "cannot find the primary checkout; nothing written"
    [ "$TREE" -ef "$P" ] || listed_worktree "$TREE" "$P" || die 2 "this checkout is not a worktree of the primary checkout; nothing written"
fi

[ -n "${HOME:-}" ] || die 2 "HOME is not set; nothing written"
[ ! -e "$HOME/.jq" ] && [ ! -L "$HOME/.jq" ] || die 2 "\$HOME/.jq exists; jq loads it as program code into every filter, so this writer does not run beside it: $HOME/.jq"

CODEX_PROFILE_ROOT="$HOME/.himmel/codex-profiles"
CALLER_CODEX_HOME="${CODEX_HOME:-}"
only_missing_skills() {
    grep -q '; installed; missing expected skills: ' "$1" &&
        ! grep -qvE '^(OK codex_[^ ]+|NOT OK codex_[^;]+; installed; missing expected skills: .*)$' "$1"
}

codex_thread_home() {
    local h r
    r="$(cd "$1" 2>/dev/null && pwd -P)"
    for h in "$CALLER_CODEX_HOME" "$(cd "${CALLER_CODEX_HOME:-/nonexistent}" 2>/dev/null && pwd -P)"; do
        case "$h/" in "$1"/*|"${r:-$1}"/*|*/userdata/providers/codex/codex_*) return 0 ;; esac
    done
    return 1
}

REFUSED=0
refuse() {
    echo "provider-instances: REFUSED - $1 is set, but this writer takes it only from the primary checkout ($2); unset it and re-run. Nothing written." >&2
    REFUSED=1
}
pin() {
    local v="${!1:-}"
    [ -z "$v" ] || [ "$v" = "$2" ] || refuse "$1" "$3"
}
[ -z "${HIMMEL_REPO:-}" ] || [ "$HIMMEL_REPO" -ef "$P" ] || refuse HIMMEL_REPO "the primary checkout itself"
pin T3_PI_RESOLVER "$P/scripts/lanes/profile-settings.sh" "its scripts/lanes/profile-settings.sh"
pin T3_PI_AGY_PROFILES "$P/scripts/t3/antigravity-profiles.sh" "its scripts/t3/antigravity-profiles.sh"
pin T3_PI_CODEX_PROFILES "$P/scripts/codex/codex-profiles.sh" "its scripts/codex/codex-profiles.sh"
pin T3_PI_EMPTY_OK operator "only operator may resolve to no settings"
pin PLUGIN_PROFILES_REGISTRY "$P/scripts/lanes/plugin-profiles.json" "its scripts/lanes/plugin-profiles.json"
pin PLUGIN_PROFILES_ADAPTERS "$P/scripts/guardrails/himmel-adapters.json" "its scripts/guardrails/himmel-adapters.json"
pin HIMMEL_PROFILE_REPO "$P" "the primary checkout itself"
pin HIMMEL_PROFILE_SETTINGS_DIR "$HOME/.himmel/launch-profiles" "its default, .himmel/launch-profiles under HOME"
pin T3_AP_REGISTRY "$P/scripts/t3/antigravity-profiles.json" "its scripts/t3/antigravity-profiles.json"
pin T3_AP_PLUGIN_PROFILES "$P/scripts/lanes/plugin-profiles.json" "its scripts/lanes/plugin-profiles.json"
pin T3_AP_ADAPTER "$P/scripts/hooks/antigravity-hook-adapter.sh" "its scripts/hooks/antigravity-hook-adapter.sh"
pin T3_AP_BACKSTOP "$P/scripts/antigravity/install-antigravity-backstop.sh" "its scripts/antigravity/install-antigravity-backstop.sh"
pin HIMMEL_AGY_SKILL_CACHE "$HOME/.himmel/cache/agy-skills" "its default, .himmel/cache/agy-skills under HOME"
pin T3_CP_REGISTRY "$P/scripts/codex/codex-profiles.json" "its scripts/codex/codex-profiles.json"
pin T3_CP_AGY_PROFILES "$P/scripts/t3/antigravity-profiles.sh" "its scripts/t3/antigravity-profiles.sh"
pin HIMMEL_CODEX_PROFILE_ROOT "$CODEX_PROFILE_ROOT" "its default, .himmel/codex-profiles under HOME"
pin HIMMEL_CONFIG_DIR "$HOME/.himmel" "its default, .himmel under HOME"
pin HIMMEL_FLAGS_TSV "$P/scripts/lib/flags.tsv" "its scripts/lib/flags.tsv"
pin HIMMELCTL_CACHE_DIR "$HOME/.claude/himmel" "its default, .claude/himmel under HOME"
pin HIMMEL_PROFILE "" "the profile that himmel.conf.local names"
pin HIMMEL_PROFILE_GC_DAYS "" "the collector's own default"
pin HIMMEL_PROFILE_GC_REF_FILES "" "the collector's own default"
[ -z "$CALLER_CODEX_HOME" ] || [ "$CALLER_CODEX_HOME" = "$HOME/.codex" ] || codex_thread_home "$CODEX_PROFILE_ROOT" \
    || refuse CODEX_HOME "its default, .codex under HOME, or a Codex thread's own home, which it never hands on"
[ "$REFUSED" = 0 ] || exit 2

unset CODEX_HOME HIMMEL_PROFILE_GC_REF_FILES
for v in $(compgen -e); do case "$v" in GIT_*) unset "$v" ;; esac; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HIMMEL_REPO="$P"
HERE="$P/scripts/t3"
RESOLVER="$P/scripts/lanes/profile-settings.sh"
EMPTY_OK=",operator,"

command -v jq >/dev/null 2>&1 || die 2 "jq is required"
jq() { HOME=/nonexistent command jq "$@"; }
jq -e 'type == "object" and ((.providerInstances // {}) | type == "object")' "$FILE" >/dev/null 2>&1 \
    || die 2 "settings file is not a JSON object with an object providerInstances (left untouched): $FILE"
DENIED="$(jq -er '.deniedRoles | select(type == "array" and length > 0 and all(.[]; type == "string" and test("^[a-z0-9-]+$"))) | join("|")' "$HERE/antigravity-profiles.json")" || die 2 "cannot load denied roles"
DENIED_ROLE="^($DENIED|chief_relay|maintainer-[a-z0-9.-]+)(_relay)?$"
DENIED_ID="^(codex|antigravity|agy|claudeAgent)_($DENIED|chief_relay|maintainer-[a-z0-9.-]+)(_relay)?$"
COMPOSED=""
if [ -n "$COMPOSE" ]; then
    COMPOSED="$(cd "$P" && node scripts/lanes/compose-profile.mjs --parts "$COMPOSE" --reason "$REASON")" || die 2 "the profile was not made; nothing written"
    ONLY=" claudeAgent_$(sed -n 's/^name //p' <<<"$COMPOSED")"
fi
WANT=" $ONLY "
for oid in $ONLY; do
    case "$oid" in *_relay) WANT="$WANT${oid%_relay} " ;; esac
done
ONLY_FILES="$(jq -r --arg w "$WANT" '($w | split(" ")) as $ids | (.providerInstances // {}) | to_entries[]
  | select(.key != "claudeAgent" and (.key as $k | $ids | index($k))) | .value | objects | .config | objects
  | .launchArgs | strings | scan("--settings ([^ ]+)")[0] | split("/")[-1]' "$FILE")" || die 2 "jq failed"
named() { case "$WANT" in *" $1 "*) return 0 ;; esac; return 1; }
wanted() { [ -z "$ONLY" ] || named "$1"; }
wanted claudeAgent_maintainer-hooks || MAINT=0

if [ -n "${T3_PI_PROFILES:-}" ]; then
    PROFILES="$(printf '%s' "$T3_PI_PROFILES" | tr ',' '\n')"
else
    PROFILES="$(cd "$HERE/../.." && node scripts/lanes/plugin-profiles.mjs --list)" || die 2 "cannot list profiles"
fi

NOENTRY='{}'
RETIRED='{}'
OWNED='[]'
for pair in "claudeAgent:${PLUGIN_PROFILES_REGISTRY:-$P/scripts/lanes/plugin-profiles.json}" \
    "antigravity:$P/scripts/t3/antigravity-profiles.json" \
    "codex:$P/scripts/codex/codex-profiles.json"; do
    [ -f "${pair#*:}" ] || continue
    NOENTRY="$(jq -c --arg d "${pair%%:*}" --argjson had "$NOENTRY" '$had + ([(.profiles // {}) | to_entries[] | select(.value == null or ((.value | type) == "object" and .value.t3Entry == false)) | {key: ($d + "_" + .key), value: true}] | from_entries)' "${pair#*:}")" \
        || die 2 "cannot read ${pair#*:}"
    OWNED="$(jq -c --arg d "${pair%%:*}" --argjson had "$OWNED" '$had + [(.profiles // {}) | keys[] | $d + "_" + .]' "${pair#*:}")" \
        || die 2 "cannot read ${pair#*:}"
    [ "${pair%%:*}" != codex ] || continue
    RETIRED="$(jq -c --arg d "${pair%%:*}" --argjson had "$RETIRED" '$had + ([(.profiles // {}) | to_entries[] | select((.value | type) == "object" and .value.t3Entry == false) | {key: ($d + "_" + .key), value: true}] | from_entries)' "${pair#*:}")" \
        || die 2 "cannot read ${pair#*:}"
done
# shellcheck disable=SC2016
ARGS_JQ='def arg_step($c):
    if .quote != "" then (if $c == .quote then .quote = "" elif $c == "\\" and .quote == "\"" then .escape = true else .word += $c end)
    elif $c == "\u0027" or $c == "\"" then .quote = $c | .open = true
    elif ($c | test("[ \t\n\r\f\u000b]")) then (if .open then .words += [.word] | .word = "" | .open = false else . end)
    elif $c == "\\" then .escape = true | .open = true
    else .word += $c | .open = true end;
  def arg_words: reduce split("")[] as $c ({words: [], word: "", quote: "", open: false, escape: false};
      if .escape then .escape = false
        | if (.quote as $q | $c | test(if $q == "" then "[\\s\u0027\"]" else "[\"\\\\$`]" end)) then .word += $c else .word += "\\" | arg_step($c) end
      else arg_step($c) end)
    | if .escape then .word += "\\" else . end
    | if .open then .words + [.word] else .words end;
  def settings_arg: reduce arg_words[] as $w ({};
      if .done then .
      elif .flag and (($w | startswith("--") | not) or .flag == "--append-system-prompt") then (if .flag == "--settings" then .value = $w else . end) | .flag = null
      elif $w == "--" then .done = true
      elif ($w | startswith("--settings=")) then .value = ($w | ltrimstr("--settings=")) | .flag = null
      elif ($w | startswith("--")) and ($w | contains("=") | not) then .flag = $w | (if $w == "--settings" then .value = null else . end)
      else .flag = null end)
    | .value // empty;'
SUM_READ="$(cksum < "$FILE")"
if [ "$UNOWNED" = 1 ] || [ -n "$REMOVE" ]; then
    NOT_OURS="$(jq -c --argjson owned "$OWNED" "$ARGS_JQ"'
      [(.providerInstances // {}) | to_entries[]
        | (.value | objects | .driver) as $d | select(["claudeAgent", "antigravity", "codex"] | index($d))
        | ((.value.config | objects | .launchArgs | strings
            | settings_arg | split("/")[-1] | $d + "_" + rtrimstr(".json")) // null) as $made
        | (.key | rtrimstr("_relay")) as $name
        | select($name != $d and ($owned | index($name) or index($made) | not) and ($made // "" | startswith("claudeAgent_x-") | not)) | .key]' "$FILE")" || die 2 "jq failed"
    if [ "$UNOWNED" = 1 ]; then
        printf '%s' "$NOT_OURS" | jq -r '.[]'
        exit 0
    fi
    jq -e --arg i "$REMOVE" '(.providerInstances // {}) | has($i)' "$FILE" >/dev/null || die 2 "--remove $REMOVE: no such entry; nothing written"
    printf '%s' "$NOT_OURS" | jq -e --arg i "$REMOVE" 'index($i) != null' >/dev/null \
        || die 2 "--remove $REMOVE: a himmel profile or T3 Code itself owns this entry; nothing written"
fi
no_entry() { printf '%s' "$NOENTRY" | jq -e --arg i "$1" 'has($i)' >/dev/null 2>&1; }

TMP_BASE=""
# shellcheck source=scripts/lib/himmel-tmp.sh
if . "$HERE/../lib/himmel-tmp.sh" && TMP_BASE="$(himmel_tmp_root)"; then :
else
    TMP_BASE=""
    echo "provider-instances: warning: no usable disk temp root (HIMMEL_TMP_ROOT); no instance gets a TMPDIR" >&2
fi

if [ -n "$TMP_BASE" ] && WORK="$(himmel_tmp_mkdir t3pi)"; then :
else
    # prim-ok: no usable disk temp root, so the scratch dir falls back to the system default
    WORK="$(mktemp -d -t t3pi.XXXXXX)" || die 2 "mktemp failed"
fi
trap 'rm -rf "$WORK"' EXIT

purposes() {
    local label="$1" out; shift
    if ! out="$("$@" 2>"$WORK/purposes.err")" || ! printf '%s' "$out" | jq -e 'type == "object" and all(.[]; type == "string")' >/dev/null 2>&1; then
        cat "$WORK/purposes.err" >&2
        die 2 "$label --purposes failed; nothing written"
    fi
    printf '%s' "$out"
}
CLAUDE_PURPOSES="$(purposes plugin-profiles.mjs node "$HERE/../lanes/plugin-profiles.mjs" --purposes)" || exit 2

AGY_SCRIPT="$P/scripts/t3/antigravity-profiles.sh"
AGY_ADD='{}'
if ! AGY_LIST="$(bash "$AGY_SCRIPT" --list 2>"$WORK/agy.err")"; then
    cat "$WORK/agy.err" >&2
    die 2 "$AGY_SCRIPT --list failed; nothing written"
fi
AGY_X=""
if [ -n "$AGY_LIST" ]; then
    agy_dir="$(cd "$(dirname "$FILE")" && pwd)" || die 2 "cannot resolve the directory of $FILE"
    case "$agy_dir" in */userdata) AGY_X="${agy_dir%/userdata}" ;; esac
    [ -n "$AGY_X" ] || echo "provider-instances: warning: $FILE is not <T3 home>/userdata/<file>; no Antigravity instance is added or checked" >&2
fi
for p in $AGY_LIST; do
    case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad Antigravity profile name '$p'" ;; esac
    if grep -Eqi "$DENIED_ROLE" <<<"$p"; then
        echo "provider-instances: skip denied Antigravity role '$p'" >&2
        continue
    fi
    [ -n "$AGY_X" ] || continue
    wanted "antigravity_$p" || continue
    ! no_entry "antigravity_$p" || continue
    agy_have="$(jq -r --arg i "antigravity_$p" '(.providerInstances // {}) | has($i)' "$FILE")" || die 2 "jq failed"
    agy_out="$(T3CODE_HOME="$AGY_X" bash "$AGY_SCRIPT" --check --profile "$p" 2>"$WORK/agy.err")"; agy_rc=$?
    agy_first="${agy_out%%$'\n'*}"
    if [ "$agy_rc" = 0 ] && [ "$agy_out" = "OK antigravity_$p" ]; then
        agy_env='[{"name":"HIMMEL_CONSOLE_LEG","value":"1"}]'
        [ "$p" != chief ] || agy_env='[{"name":"HIMMEL_CONSOLE","value":"1"},{"name":"ARMAUTOMERGE","value":"1"}]'
        AGY_ADD="$(printf '%s' "$AGY_ADD" | jq --arg i "antigravity_$p" --arg n "Antigravity ($p)" --argjson env "$agy_env" \
            '.[$i] = {"driver":"antigravity","displayName":$n,"enabled":true,"environment":$env}')" || die 2 "jq failed"
    elif [ "$agy_rc" = 1 ] && case "$agy_first" in "NOT OK antigravity_$p"|"NOT OK antigravity_$p;"*) true ;; *) false ;; esac; then
        ! named "antigravity_$p" || cat "$WORK/agy.err" >&2
        if [ "$agy_have" = true ]; then
            echo "provider-instances: antigravity_$p: home is stale, run --apply" >&2
        elif command -v agy >/dev/null 2>&1 || [ -d "$AGY_X/userdata/providers/antigravity" ]; then
            echo "provider-instances: antigravity_$p skipped, home not ready (run: bash scripts/t3/antigravity-profiles.sh --apply --profile $p)" >&2
        else
            echo "provider-instances: antigravity_$p: not provisioned" >&2
        fi
    else
        cat "$WORK/agy.err" >&2
        [ -z "$agy_out" ] || printf '%s\n' "$agy_out" >&2
        die 2 "antigravity_$p: the check ended rc=$agy_rc with neither OK nor NOT OK; nothing written"
    fi
done
AGY_PURPOSES='{}'
[ -z "$AGY_LIST" ] || AGY_PURPOSES="$(purposes "$AGY_SCRIPT" bash "$AGY_SCRIPT" --purposes)" || exit 2
read_working() {
    local dir answer
    dir="$(cd "$(dirname "$FILE")" && pwd)" || die 2 "cannot resolve the directory of $FILE"
    UNREAD=""
    BUSY='{}'
    if answer="$(bash "$HERE/thread-list.sh" --guard "$dir" 2>&1)" \
        && printf '%s' "$answer" | jq -e '(.working | type == "number") and (.unnamed | type == "number") and (.instances | type == "object")
            and (.working == 0 or .unnamed > 0 or ([.instances[] | select(. > 0)] | length) > 0)' >/dev/null 2>&1; then
        BUSY="$answer"
        return 0
    fi
    UNREAD="$(printf '%s' "${answer:-no answer}" | tr '\n' ' ')"
}
codex_home_busy() {
    local homes h
    read_working
    [ -z "$UNREAD" ] || return 0
    homes="$(printf '%s' "$BUSY" | jq -r --slurpfile f "$FILE" '
        if .unnamed > 0 then error("busy") else . end
        | .instances | to_entries[] | select(.value > 0)
        | .key as $id | $f[0].providerInstances[$id] as $entry
        | select(if ($entry.driver | type == "string" and length > 0) then $entry.driver == "codex"
                 else ($id | test("^(claudeAgent|antigravity)(_|$)") | not) end)
        | $entry.config.homePath
        | if type == "string" and length > 0 then . else error("shared home") end' 2>/dev/null)" || return 0
    while IFS= read -r h; do
        [ -n "$h" ] && [ "$h" -ef "$1" ] && return 0
    done <<<"$homes"
    return 1
}
CODEX_SCRIPT="$P/scripts/codex/codex-profiles.sh"
CODEX_ADD='{}'
CODEX_IDS='[]'
codex_refreshed=0
codex_checked_all=0
if ! CODEX_LIST="$(bash "$CODEX_SCRIPT" --list 2>"$WORK/codex.err")"; then
    cat "$WORK/codex.err" >&2
    die 2 "$CODEX_SCRIPT --list failed; nothing written"
fi
CODEX_PURPOSES='{}'
[ -z "$CODEX_LIST" ] || CODEX_PURPOSES="$(purposes "$CODEX_SCRIPT" bash "$CODEX_SCRIPT" --purposes)" || exit 2
for p in $CODEX_LIST; do
    case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad Codex profile name '$p'" ;; esac
    if grep -Eqi "$DENIED_ROLE" <<<"$p"; then
        echo "provider-instances: skip denied Codex role '$p'" >&2
        continue
    fi
    ! no_entry "codex_$p" || continue
    CODEX_IDS="$(printf '%s' "$CODEX_IDS" | jq -c --arg i "codex_$p" '. + [$i]')" || die 2 "jq failed"
    wanted "codex_$p" || continue
    if jq -e --arg i "codex_$p" '.providerInstances[$i].config | objects |
        [.homePath, .shadowHomePath] | any(type == "string" and length > 0)' "$FILE" >/dev/null; then
        echo "provider-instances: codex_$p uses the old form with its own Codex home" >&2
        continue
    fi
    codex_out="$(bash "$CODEX_SCRIPT" --check --profile "$p" 2>"$WORK/codex.err")"; codex_rc=$?
    codex_first="${codex_out%%$'\n'*}"
    codex_stale=0
    if [ "$codex_rc" = 1 ] && [[ "$codex_first" == "NOT OK codex_$p; installed;"* ]]; then
        codex_stale=1
    elif [ "$MODE" = apply ] && [ "$codex_checked_all" = 0 ] && [ "$codex_refreshed" = 0 ] \
        && [ "$codex_rc" = 0 ] && [ "$codex_out" = "OK codex_$p" ]; then
        codex_checked_all=1
        all_roles="$(bash "$CODEX_SCRIPT" --check 2>"$WORK/all-codex.err")"; all_rc=$?
        if [ "$all_rc" = 1 ] && [[ "$all_roles" == *"; installed; shared skill folder or config block differs"* ]]; then
            codex_stale=1
        fi
    fi
    if [ "$MODE" = apply ] && [ "$codex_refreshed" = 0 ] && [ "$codex_stale" = 1 ] \
        && ! codex_thread_home "$CODEX_PROFILE_ROOT"; then
        if [ "$CLOSE" = 0 ] && codex_home_busy "$HOME/.codex"; then
            why="a session uses the shared Codex home"
            [ -z "$UNREAD" ] || why="it cannot be told whether a session works ($UNREAD)"
            echo "provider-instances: codex_$p: the role skills refresh waits, because $why. The next full update tries again" >&2
            codex_refreshed=waiting
            continue
        fi
        codex_refreshed=1
        if bash "$CODEX_SCRIPT" --apply >&2 && { bash "$CODEX_SCRIPT" --check >"$WORK/refreshed" 2>"$WORK/refreshed.err" || only_missing_skills "$WORK/refreshed"; }; then
            echo "provider-instances: refreshed shared Codex role skills" >&2
        else
            echo "provider-instances: codex_$p: role skills are still stale after refresh (shared installation)" >&2
        fi
        codex_out="$(bash "$CODEX_SCRIPT" --check --profile "$p" 2>"$WORK/codex.err")"; codex_rc=$?
        codex_first="${codex_out%%$'\n'*}"
    fi
    if [ "$codex_rc" = 0 ] && [ "$codex_out" = "OK codex_$p" ]; then
        codex_inst="$(bash "$CODEX_SCRIPT" --instance "$p" 2>"$WORK/codex.err")" || { cat "$WORK/codex.err" >&2; die 2 "codex_$p: --instance failed; nothing written"; }
        jq -e 'keys == ["launchArgs"] and (.launchArgs | type == "string")' <<<"$codex_inst" >/dev/null \
            || die 2 "codex_$p: invalid --instance entry; nothing written"
        previous="$(jq -r --arg i "codex_$p" '.providerInstances[$i].config.launchArgs // ""' "$FILE")" || die 2 "jq failed"
        if [ -n "$previous" ]; then
            generated="$(jq -r '.launchArgs' <<<"$codex_inst")" || die 2 "jq failed"
            merged="$(python3 -I "$P/scripts/codex/profile-config.py" with-policy "$generated" "$previous")" \
                || die 2 "codex_$p: cannot preserve launch policy; nothing written"
            codex_inst="$(jq -nc --arg a "$merged" '{launchArgs:$a}')" || die 2 "jq failed"
        fi
        CODEX_ADD="$(printf '%s' "$CODEX_ADD" | jq --arg i "codex_$p" --arg n "Codex ($p)" --argjson inst "$codex_inst" \
            '.[$i] = {"driver":"codex","displayName":$n,"enabled":true,"config":$inst}')" || die 2 "jq failed"
    elif [ "$codex_rc" = 1 ] && case "$codex_first" in "NOT OK codex_$p"|"NOT OK codex_$p;"*) true ;; *) false ;; esac; then
        ! named "codex_$p" || cat "$WORK/codex.err" >&2
        if [ "$codex_refreshed" = 1 ]; then
            echo "provider-instances: codex_$p: role skills are still stale after refresh ($codex_first)" >&2
        elif [ "$codex_refreshed" != waiting ]; then
            echo "provider-instances: codex_$p skipped ($codex_first); run: bash scripts/codex/codex-profiles.sh --apply" >&2
        fi
    else
        cat "$WORK/codex.err" >&2
        [ -z "$codex_out" ] || printf '%s\n' "$codex_out" >&2
        die 2 "codex_$p: the check ended rc=$codex_rc with neither OK nor NOT OK; nothing written"
    fi
done
if printf '%s' "$AGY_ADD" | jq -e 'has("antigravity_chief")' >/dev/null 2>&1 \
    && jq -e '.providerInstances.antigravity_chief as $e | $e != null and ((($e.environment // []) | map(select(.name != "TMPDIR") | {name, value}) | sort_by(.name)) != [{"name":"ARMAUTOMERGE","value":"1"},{"name":"HIMMEL_CONSOLE","value":"1"}])' "$FILE" >/dev/null 2>&1; then
    echo "provider-instances: antigravity_chief exists and gets no chief pair (its environment is not that pair)" >&2
fi

TMP_PAST='[]'
if [ -f "$FILE.tmproot" ] && [ ! -L "$FILE.tmproot" ]; then
    TMP_PAST="$(jq -R -s -c 'split("\n") | map(select(startswith("/")))' "$FILE.tmproot")" || die 2 "cannot read $FILE.tmproot"
fi

MARK_EXEMPT='["auditor","chief","chief-relay","console-judge","operator","readiness","release-manager","signer","t3-relay","telegram","user","maintainer-hooks","maintainer-billed"]'
# shellcheck disable=SC2016
MARK_JQ="$ARGS_JQ"'  def is_worker($id): ($id | ascii_downcase | rtrimstr("_relay")) as $b
    | (.driver // ($id | capture("^(?<d>claudeAgent|codex|antigravity)(_|$)").d) // "") as $d
    | if $d == "antigravity" then $b != "antigravity_chief"
      elif $d == "claudeAgent" or $d == "codex" then
        ([(.launchArgs, (.config | objects | .launchArgs)) | strings | settings_arg | split("/")[-1]]
          + [.config | objects | .homePath | strings | scan("/codex-profiles/([^/]+)")[0]]
          + ($d | ascii_downcase + "_" | . as $pre | if ($b | startswith($pre)) then [$b | ltrimstr($pre)] else [] end)
        | map(ascii_downcase | rtrimstr(".json") | select(. != "" and . != "artifact-deny")))
        | length > 0 and all(.[]; . as $p | ($exempt | index($p)) == null)
      else false end;
  def env_name: if type == "object" then (.name // .key // "") elif type == "string" then split("=")[0] else "" end;
  def marked_ok($id): is_worker($id) and ([.env, (.config | objects | .env, .environment)] | map(select(. != null) | tostring | contains("HIMMEL_CONSOLE_LEG")) | any | not)
    and (.environment | type == "array" and (map(select(env_name == "HIMMEL_CONSOLE_LEG")) | length == 1
      and (.[0] | type == "object" and .name == "HIMMEL_CONSOLE_LEG" and .value == "t3" and (keys - ["name", "sensitive", "value"]) == []
        and ((has("sensitive") | not) or (.sensitive | type == "boolean")))));
  '
# shellcheck disable=SC2016
BYPASS_JQ="$MARK_JQ"'def agy_env_bad($id):
    if . == null then empty
    elif type != "array" then "environment"
    elif (all(.[]; type == "object" and ((keys - ["name", "sensitive", "value"]) | length == 0)
          and (.name | type == "string") and (.value | type == "string")
          and ((has("sensitive") | not) or (.sensitive | type == "boolean"))) | not) then "environment"
    elif ([.[].name] | length) != ([.[].name] | unique | length) then "environment"
    elif (all(.[]; .name != "TMPDIR" or (.value as $v | any(($root, $past[]); . as $r | $r != "" and any(($id, ($id | rtrimstr("_relay"))); $v == ($r + "/session.t3-" + .))))) | not) then "environment"
    elif $id == "antigravity_chief" and length == 1 and .[0].name == "TMPDIR" then empty
    elif (map(select(.name != "TMPDIR") | {name, value}) | sort_by(.name)) == (if $id == "antigravity_chief" then [{"name": "ARMAUTOMERGE", "value": "1"}, {"name": "HIMMEL_CONSOLE", "value": "1"}] else [{"name": "HIMMEL_CONSOLE_LEG", "value": "1"}] end) then empty
    else "environment" end;
  [ .providerInstances // {} | to_entries[] | .key as $id | .value as $v | ($v.config // {}) as $c
  | ( ( ($v.env, $v.environment, $c.env, $c.environment) | select(. != null)
        | (if type == "object" then keys[] elif type == "array" then .[] | (if type == "object" then (.name // .key // "") else (split("=")[0]) end) else empty end)
        | select(test("_OK$|BYPASS"; "i") or (. as $n | any($flags[0].flags[]; .name == $n))
            or (. == "ARMAUTOMERGE" and (($id != "claudeAgent_chief" or $v.driver != "claudeAgent") and ($id != "antigravity_chief" or $v.driver != "antigravity")))
            or (. == "HIMMEL_CONSOLE_LEG" and $v.driver != "antigravity" and ($v | marked_ok($id) | not))) )
      , ( ($v.launchArgs, $c.launchArgs) | select(. != null) | if type != "string" then "malformed launchArgs"
          else select(test("dangerously-skip-permissions|bypassPermissions|dangerously-bypass-approvals-and-sandbox|dangerously-bypass-hook-trust|--yolo|sandbox_mode[^a-z]*danger-full-access|approval_policy[^a-z]*never"; "i")) | "launchArgs" end )
      , ( select($v.driver == "antigravity" or ($id | test("^(antigravity|agy)_"; "i")))
          | ( ($c | keys[] | select(. == "launchArgs" or . == "env" or . == "environment"))
            , ($v | keys[] | select(. == "launchArgs" or . == "env"))
            , ($v | select(has("environment")) | if $v.driver == "antigravity" then ($v.environment | agy_env_bad($id)) else "environment" end) ) ) )
  | "\($id): \(.)" ] | .[]'
BAD_INPUT="$(jq -r --arg root "" --argjson past '[]' --argjson exempt "$MARK_EXEMPT" --slurpfile flags "$HERE/../himmelctl/lib/bypass-flags.json" "$BYPASS_JQ" "$FILE")" || die 2 "bypass-flag check could not run (left untouched)"
case "$BAD_INPUT" in *": malformed launchArgs"*) die 3 "malformed launchArgs (left untouched)" ;; esac

DENY_JSON="$(cd "$HERE/../.." && node --input-type=module -e "
import { resolveProfile } from './scripts/lanes/plugin-profiles.mjs';
console.log(JSON.stringify({ permissions: resolveProfile({ profiles: { x: {} } }, 'x').permissions }));
" 2>/dev/null)" || die 2 "cannot resolve the default Artifact deny"
case "$DENY_JSON" in '{"permissions":{"deny":['*) ;; *) die 2 "the resolver default carries no deny list: $DENY_JSON" ;; esac
if command -v sha256sum >/dev/null 2>&1; then DENY_HASH="$(printf '%s\n' "$DENY_JSON" | sha256sum | cut -c1-12)"
else DENY_HASH="$(printf '%s\n' "$DENY_JSON" | shasum -a 256 | cut -c1-12)"; fi
DENY_DIR="$HOME/.himmel/launch-profiles/$DENY_HASH"
DENY_FILE="$DENY_DIR/artifact-deny.json"
case "$DENY_FILE" in *[[:space:]]*) die 2 "default deny settings path has whitespace; launchArgs would split it: $DENY_FILE" ;; esac
if [ -z "$REMOVE" ]; then
    mkdir -p "$DENY_DIR" 2>/dev/null || die 2 "cannot create $DENY_DIR"
    if ! printf '%s\n' "$DENY_JSON" > "$DENY_FILE.tmp.$$" || ! mv -f "$DENY_FILE.tmp.$$" "$DENY_FILE"; then
        rm -f "$DENY_FILE.tmp.$$"
        die 2 "cannot write $DENY_FILE"
    fi
fi
DENY_ARGS="--settings $DENY_FILE"

sum12() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-12; }

put_list() {
    local p="$1" src="$2" body="$3" hash dir out
    hash="$(printf '%s\n' "$body" | sum12)"
    [ "${#hash}" = 12 ] || return 1
    dir="${src%/*/*}/mcp-$hash"
    out="$dir/$p.mcp.json"
    mkdir -p "$dir" && chmod 700 "$dir" || return 1
    if ! { printf '%s\n' "$body" > "$out.tmp.$$" && chmod 600 "$out.tmp.$$" && mv -f "$out.tmp.$$" "$out"; }; then
        rm -f "$out.tmp.$$"
        return 1
    fi
    printf '%s' "$out"
}

bus_free() {
    local p="$1" src="$2" has=false body
    if [ "$p" != t3-relay ] && [ -f "$src" ]; then
        has="$(jq -e '(.mcpServers // {}) | has("himmel-bus") | tostring' "$src" 2>/dev/null)" || return 1
    fi
    if [ "$has" != '"true"' ]; then
        printf '%s' "$src"
        return 0
    fi
    body="$(jq -c 'del(.mcpServers["himmel-bus"])' "$src")" || return 1
    put_list "$p" "$src" "$body"
}

FULL='{}'
GEN='{}'
add_made() {
    local name csp full mp args
    csp="$(sed -n 's/^settings //p' <<<"$1")"
    full="$(sed -n 's/^mcp //p' <<<"$1")"
    name="$(sed -n 's/^name //p' <<<"$1")"
    { [ -n "$csp" ] && [ -n "$name" ]; } || die 2 "the profile maker named no file; nothing written"
    [ "$full" != - ] || full=""
    case "$csp$full" in *[[:space:]]*) die 2 "the made profile has whitespace in its path; launchArgs would split it" ;; esac
    mp="$(bus_free "$name" "$full")" || die 2 "profile '$name': cannot write its T3 server list (nothing written)"
    args="--settings $csp"
    [ -z "$mp" ] || args="$args --mcp-config $mp --strict-mcp-config"
    GEN="$(printf '%s' "$GEN" | jq --arg p "$name" --arg a "$args" '.[$p] = $a')" || die 2 "jq failed"
    [ "$mp" = "$full" ] || FULL="$(printf '%s' "$FULL" | jq --arg i "claudeAgent_$name" --arg lean "$args" \
        --arg full "--settings $csp --mcp-config $full --strict-mcp-config" '.[$i] = {lean: $lean, full: $full}')" || die 2 "jq failed"
}
if [ -n "$COMPOSE" ]; then
    add_made "$COMPOSED"
else
    MADE_ENTRIES="$(jq -r '(.providerInstances // {}) | to_entries[]
      | select((.key | startswith("claudeAgent_x-")) and (.key | endswith("_relay") | not))
      | .key as $k | .value | objects | .config | objects | .launchArgs | strings
      | [scan("--settings ([^ ]+)")[0]] | select(length > 0) | "\($k) \(.[0])"' "$FILE")" || die 2 "jq failed"
    while read -r mid msp; do
        { [ -n "$mid" ] && wanted "$mid"; } || continue
        if again="$(cd "$P" && node scripts/lanes/compose-profile.mjs --again "$msp")"; then
            add_made "$again"
        else
            echo "provider-instances: '$mid' is kept as it is, because its profile cannot be made again from its parts" >&2
        fi
    done <<<"$MADE_ENTRIES"
fi
for p in $PROFILES; do
    case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad profile name '$p'" ;; esac
    ! no_entry "claudeAgent_$p" || continue
    if ! wanted "claudeAgent_$p" && ! grep -qxF -- "$p.json" <<<"$ONLY_FILES"; then
        continue
    fi
    sp="$("$RESOLVER" "$p" 2>/dev/null)"; sp_rc=$?
    if [ "$sp_rc" = 4 ]; then
        echo "provider-instances: skip '$p': it carries a maintainer grant, so it gets no T3 instance" >&2
        continue
    fi
    if [ "$sp_rc" != 0 ] || [ -z "$sp" ]; then
        case "$EMPTY_OK" in
            *",$p,"*)
                echo "provider-instances: '$p' resolves to no settings file; its instance carries the default Artifact deny only" >&2
                GEN="$(printf '%s' "$GEN" | jq --arg p "$p" --arg a "$DENY_ARGS" '.[$p] = $a')" || die 2 "jq failed"
                continue ;;
        esac
        die 2 "profile '$p' did not resolve to a settings file"
    fi
    mp="$("$RESOLVER" "$p" --mcp-config 2>/dev/null)" || die 2 "profile '$p' mcp-config did not resolve"
    case "$sp$mp" in *[[:space:]]*) die 2 "profile '$p' resolved to a path with whitespace; launchArgs would split it" ;; esac
    full="$mp"
    mp="$(bus_free "$p" "$mp")" || die 2 "profile '$p': cannot write its T3 server list (nothing written)"
    args="--settings $sp"
    [ -n "$mp" ] && args="$args --mcp-config $mp --strict-mcp-config"
    GEN="$(printf '%s' "$GEN" | jq --arg p "$p" --arg a "$args" '.[$p] = $a')" || die 2 "jq failed"
    if [ "$mp" != "$full" ]; then
        FULL="$(printf '%s' "$FULL" | jq --arg i "claudeAgent_$p" --arg lean "$args" --arg full "--settings $sp --mcp-config $full --strict-mcp-config" \
            '.[$i] = {lean: $lean, full: $full}')" || die 2 "jq failed"
    fi
done
MAINT_ARGS=""
if [ "$MAINT" = 1 ]; then
    msp="$("$RESOLVER" maintainer-hooks --allow-maintainer 2>/dev/null)"; msp_rc=$?
    { [ "$msp_rc" = 0 ] && [ -n "$msp" ]; } || die 2 "maintainer-hooks did not resolve to a settings file (nothing written)"
    mmp="$("$RESOLVER" maintainer-hooks --mcp-config --allow-maintainer 2>/dev/null)" || die 2 "maintainer-hooks mcp-config did not resolve (nothing written)"
    case "$msp$mmp" in *[[:space:]]*) die 2 "maintainer-hooks resolved to a path with whitespace; launchArgs would split it" ;; esac
    mmp="$(bus_free maintainer-hooks "$mmp")" || die 2 "maintainer-hooks: cannot write its T3 server list (nothing written)"
    MAINT_ARGS="--settings $msp"
    [ -z "$mmp" ] || MAINT_ARGS="$MAINT_ARGS --mcp-config $mmp --strict-mcp-config"
fi

OWNED_RE='^--settings [^ ]*/[0-9a-f]{12}/artifact-deny\.json$'
USER_ARGS="$(jq -r --arg re "$OWNED_RE" '(.providerInstances.claudeAgent.config.launchArgs // "") | if . == "" or test($re) then "" else . end' "$FILE")" || die 2 "jq failed"
[ -z "$USER_ARGS" ] || echo "provider-instances: claudeAgent carries its own launchArgs; left alone, so the default Artifact deny is not added to it" >&2

NEW="$(jq --argjson gen "$GEN" --arg deny "$DENY_ARGS" --arg re "$OWNED_RE" '
  def basenames: (.config.launchArgs // "") | [scan("--settings ([^ ]+)")[0] | split("/")[-1]];
  . as $doc
  | (.providerInstances // {}) as $pi
  | reduce ($gen | keys_unsorted[]) as $p (.;
      ("claudeAgent_" + $p) as $id
      | (($pi | to_entries | map(select(.key != $id and .key != "claudeAgent" and (.key | endswith("_relay") | not)) | .value | basenames | index($p + ".json")) | any)) as $covered
      | if $covered and ($p | startswith("x-") | not) then .
        else .providerInstances[$id] = (($pi[$id] // {"driver":"claudeAgent","displayName":("Claude (" + $p + ")"),"enabled":true})
              | .config = ((.config // {}) + {launchArgs: $gen[$p]}))
        end)
  | .providerInstances.claudeAgent = ((.providerInstances.claudeAgent // {"driver":"claudeAgent","displayName":"Claude","enabled":true})
        | if ((.config.launchArgs // "") == "" or ((.config.launchArgs // "") | test($re)))
          then .config = ((.config // {}) + {launchArgs: $deny}) else . end)' "$FILE")" || die 2 "merge failed"
NEW="$(printf '%s' "$NEW" | jq --argjson gen "$GEN" --arg dir "$HOME/.himmel/launch-profiles" '
  def profile: .config.launchArgs? | strings
    | capture("^--settings (?<d>[^ ]*)/[0-9a-f]{12}/(?<p>[^ /]+)[.]json( --mcp-config (?<n>[^ ]*)/mcp-[0-9a-f]{12}/(?<m>[^ /]+)[.]mcp[.]json --strict-mcp-config)?$")
    | select(.d == $dir and (.m == null or (.m == .p and .n == $dir))) | .p;
  reduce ((.providerInstances // {}) | to_entries[]
      | select(.key != "claudeAgent" and (.key | endswith("_relay") | not) and (.value | type) == "object" and .value.driver == "claudeAgent")
      | .key as $id | (.value | profile) as $p | select($gen | has($p)) | {$id, $p}) as $e (.;
    .providerInstances[$e.id].config.launchArgs = $gen[$e.p])')" || die 2 "stale profile merge failed"
NEW="$(printf '%s' "$NEW" | jq --argjson gen "$GEN" '
  def basenames: (.config.launchArgs // "") | [scan("--settings ([^ ]+)")[0] | split("/")[-1]];
  ([$gen | keys_unsorted[] | . + ".json"]) as $files
  | reduce ((.providerInstances // {}) | to_entries[] | select(.key != "claudeAgent" and .value.driver == "claudeAgent"
        and ((.key | startswith("claudeAgent_") and (ltrimstr("claudeAgent_") | in($gen))) or (.value | basenames | any(. as $b | $files | index($b)))))) as $e (.;
      .providerInstances[$e.key].config.usageLimits //= false)')" || die 2 "limits switch merge failed"
NEW="$(printf '%s' "$NEW" | jq --argjson add "$AGY_ADD" '
  reduce ($add | keys_unsorted[]) as $id (.; if ((.providerInstances // {}) | has($id)) then . else .providerInstances[$id] = $add[$id] end)')" \
    || die 2 "antigravity merge failed"
NEW="$(printf '%s' "$NEW" | jq --argjson add "$CODEX_ADD" '
  reduce ($add | keys_unsorted[]) as $id (.;
    if ((.providerInstances // {}) | has($id) | not) then .providerInstances[$id] = $add[$id]
    elif .providerInstances[$id].driver == "codex" then .providerInstances[$id].config.launchArgs = $add[$id].config.launchArgs
    else . end)')" \
    || die 2 "codex merge failed"
NEW="$(printf '%s' "$NEW" | jq --argjson gen "$GEN" --argjson cl_purp "$CLAUDE_PURPOSES" --argjson agy "$AGY_PURPOSES" \
    --argjson codex "$CODEX_PURPOSES" --arg denied "$DENIED_ID" '
  def relabel($h; $p; $prefix; $purpose; $unnamed):
    ($prefix + $p) as $id
    | (.providerInstances[$id] | if type == "object" then .displayName else false end) as $name
    | if $purpose != "" and (($name == null and $unnamed)
          or (($name | type) == "string" and ($name == "\($h) (\($p))" or (($name | startswith("\($h) (\($p) — ")) and ($name | endswith(")"))))))
      then .providerInstances[$id].displayName = "\($h) (\($p) — \($purpose))" else . end;
  reduce ($gen | keys_unsorted[]) as $p (.; relabel("Claude"; $p; "claudeAgent_"; $cl_purp[$p] // ""; true))
  | reduce ($agy | keys_unsorted[] | select("antigravity_\(.)" | test($denied; "i") | not)) as $p (.; relabel("Antigravity"; $p; "antigravity_"; $agy[$p]; false))
  | reduce ($codex | keys_unsorted[] | select("codex_\(.)" | test($denied; "i") | not)) as $p (.; relabel("Codex"; $p; "codex_"; $codex[$p]; false))')" \
    || die 2 "display name merge failed"
RELAY='[]'
CFG="$HOME/.himmel/config.json"
if [ -f "$CFG" ]; then
    RELAY="$(jq -c '(.t3.relay_instances // []) | if type == "array" then map(select(type == "string")) else [] end' "$CFG" 2>/dev/null)" \
        || { echo "provider-instances: warning: $CFG is not readable; no relay copies" >&2; RELAY='[]'; }
fi
RELAY_PLAN="$(printf '%s' "$NEW" | jq -r --argjson ids "$RELAY" --argjson cx "$CODEX_IDS" --arg bi "${T3_PI_BUILTIN_RELAY:-0}" --arg denied "$DENIED_ID" '
  (.providerInstances // {}) as $pi
  | $ids[] | if (test("^[A-Za-z0-9._-]+$") | not) or endswith("_relay") then "unknown\t" + (gsub("[^A-Za-z0-9._-]"; "?"))
             elif test($denied; "i") or test("^claudeAgent_maintainer-"; "i")
                  or ((($pi[.] | objects | .config | objects | .launchArgs | strings | [scan("--settings ([^ ]+)")[0] | split("/")[-1] | select(test("^maintainer-.*\\.json$"; "i"))] | length) // 0) > 0) then "skip-denied\t" + .
             elif test("^(antigravity|agy)_"; "i") or (. != "antigravity" and (($pi[.] | if type == "object" then .driver else null end) == "antigravity")) then "skip-agy\t" + .
             elif test("^codex_"; "i") and (($pi[.] | type) == "object") and ($pi[.].driver == "codex") and (. as $rid | ($cx | index($rid)) != null) then "skip-codex\t" + .
             elif ($pi[.] | type) == "object" then "copy\t" + .
             elif . == "codex" then (if $bi == "1" then "copy\t" + . else "skip-builtin\t" + . end)
             else "unknown\t" + . end')" || die 2 "relay plan failed"
COPIES='[]'
while IFS=$'\t' read -r kind rid; do
    case "$kind" in
        copy) COPIES="$(printf '%s' "$COPIES" | jq -c --arg i "$rid" '. + [$i]')" || die 2 "jq failed" ;;
        skip-builtin) echo "provider-instances: skip relay copy of built-in '$rid': T3 is not shown to accept a driver-only entry (T3_PI_BUILTIN_RELAY=1 forces it)" >&2 ;;
        skip-agy) echo "provider-instances: skip relay copy of '$rid': an Antigravity profile instance gets no relay copy (its '${rid}_relay' home would be one no check passed)" >&2 ;;
        skip-codex) echo "provider-instances: skip relay copy of '$rid': a registered Codex role gets no relay copy" >&2 ;;
        skip-denied) echo "provider-instances: skip relay copy of denied role '$rid'" >&2 ;;
        unknown) echo "provider-instances: skip relay id '$rid': no such provider instance" >&2 ;;
    esac
done <<EOF
$RELAY_PLAN
EOF
for rid in $(printf '%s' "$COPIES" | jq -r --argjson full "$FULL" '.[] | select($full[.] == null)'); do
    lean="$(printf '%s' "$NEW" | jq -r --arg i "$rid" '.providerInstances[$i] | objects | .config.launchArgs // ""')" || die 2 "jq failed"
    slim="$(sed -n 's/.*--mcp-config \([^ ]*\/mcp-[0-9a-f]\{12\}\/[^ /]*\.mcp\.json\) --strict-mcp-config.*/\1/p' <<<"$lean")"
    [ -n "$slim" ] || continue
    p="${slim##*/}"; p="${p%.mcp.json}"
    sum="${slim%/*}"; sum="${sum##*/mcp-}"
    if ! mp="$("$RESOLVER" "$p" --mcp-config 2>/dev/null)" || [ -z "$mp" ] \
        || [ ! -f "$slim" ] || [ "$(sum12 < "$slim")" != "$sum" ] \
        || ! body="$(jq -c --slurpfile cur "$mp" '($cur[0].mcpServers // error("no list")) as $c
            | if $c["himmel-bus"] then .mcpServers["himmel-bus"] = $c["himmel-bus"] else . end' "$slim" 2>/dev/null)" \
        || ! mp="$(put_list "$p" "$slim" "$body")"; then
        echo "provider-instances: warning: ${rid}_relay is left as it is, not made or changed: no usable list for profile '$p', or its stored list does not match its sum" >&2
        COPIES="$(printf '%s' "$COPIES" | jq -c --arg i "$rid" '. - [$i]')" || die 2 "jq failed"
        continue
    fi
    FULL="$(printf '%s' "$FULL" | jq --arg i "$rid" --arg lean "$lean" --arg full "${lean%%"$slim"*}$mp${lean#*"$slim"}" '.[$i] = {lean: $lean, full: $full}')" || die 2 "jq failed"
done
NEW="$(printf '%s' "$NEW" | jq --argjson ids "$COPIES" --argjson full "$FULL" '
  reduce $ids[] as $id (.;
    .providerInstances[$id + "_relay"] =
      ((.providerInstances[$id] // {"driver": $id}) | .enabled = true | .displayName = ((.displayName // $id) + " + chief relay")
       | if $full[$id] != null and .config.launchArgs == $full[$id].lean then .config.launchArgs = $full[$id].full else . end))')" \
    || die 2 "relay merge failed"

NEW="$(printf '%s' "$NEW" | jq --argjson exempt "$MARK_EXEMPT" "$MARK_JQ"'
  reduce ((.providerInstances // {}) | to_entries[] | select((.value | type) == "object" and (.key as $id | .value | is_worker($id)))) as $e (.;
    .providerInstances[$e.key].environment |= ((if . == null then [] else . end)
      | if type != "array" then . else .
          | if any(.[]; type == "object" and .name == "HIMMEL_CONSOLE_LEG") then . else . + [{name: "HIMMEL_CONSOLE_LEG", value: (if $e.value.driver == "antigravity" then "1" else "t3" end)}] end
        end))')" \
    || die 2 "worker mark merge failed"
printf '%s' "$NEW" | jq -r --argjson exempt "$MARK_EXEMPT" "$MARK_JQ"'
  (.providerInstances // {}) | to_entries[] | select((.value | type) == "object" and (.value.environment | type) != "array" and (.key as $id | .value | is_worker($id))) | .key' \
    | while IFS= read -r id; do echo "provider-instances: warning: $id carries no worker mark: its environment is not a list" >&2; done

CAPS="$HERE/../lib/subagent-caps.sh"
BACKSTOPS="$(sed -En 's/^ *"(CLAUDE_CODE_SUBAGENT_(MODEL|EFFORT)=[^"]*)"$/\1/p' "$CAPS" 2>/dev/null \
    | jq -Rsc 'split("\n") | map(select(. != "") | split("=") | {name: .[0], value: (.[1:] | join("="))})')" \
    || die 2 "cannot read the helper backstops from $CAPS"
[ "$(printf '%s' "$BACKSTOPS" | jq 'length')" = 2 ] || die 2 "$CAPS does not carry CLAUDE_CODE_SUBAGENT_MODEL and CLAUDE_CODE_SUBAGENT_EFFORT"
# shellcheck disable=SC2016
BACKSTOP_JQ='
  reduce ((.providerInstances // {}) | to_entries[] | select((.value | type) == "object" and .value.driver == "claudeAgent") | .key) as $id (.;
    .providerInstances[$id].environment = (
      (.providerInstances[$id] | if has("environment") and .environment != null then .environment else [] end) as $env
      | ($env | if type == "array" then [.[] | objects | .name] else [] end) as $have
      | if ($env | type) != "array" then $env
        else $env + [$caps[] | select(.name as $n | $have | index($n) | not)] end))'
NEW="$(printf '%s' "$NEW" | jq --argjson caps "$BACKSTOPS" "$BACKSTOP_JQ")" \
    || die 2 "backstop merge failed"
# shellcheck disable=SC2016
TMPDIR_JQ='
  def made($r): $r != "" and startswith($r + "/session.t3-") and (ltrimstr($r + "/session.t3-") | test("^[A-Za-z0-9._-]+$") and (contains("\n") | not));
  if $root == "" then . else
  reduce ((.providerInstances // {}) | to_entries[]
      | select((.value | type) == "object" and (.key | test("^[A-Za-z0-9._-]+$") and (contains("\n") | not))) | .key) as $id (.;
    ($root + "/session.t3-" + $id) as $dir
    | .providerInstances[$id] |= (
        (if has("environment") and .environment != null then .environment else [] end) as $env
        | if ($env | type) != "array" then .
          else ([$env[] | objects | .name]) as $have
          | (.driver == "claudeAgent") as $claude
          | .environment = (
              ($env | map(if type == "object" and .name == "TMPDIR" and ((.value | type) == "string")
                             and (.value as $in | any(($root, $past[]); . as $r | $in | made($r))) then .value = $dir else . end))
              + (if ($have | index("TMPDIR")) then [] else [{name: "TMPDIR", value: $dir}] end)
              + (if $claude and (($have | index("CLAUDE_CODE_TMPDIR")) | not) then [{name: "CLAUDE_CODE_TMPDIR", value: "/tmp"}] else [] end))
          end))
  end'
NEW="$(printf '%s' "$NEW" | jq --arg root "$TMP_BASE" --argjson past "$TMP_PAST" "$TMPDIR_JQ")" || die 2 "temp dir merge failed"
# shellcheck disable=SC2016
MAINT_JQ='def ismaint: (.key | test("^claudeAgent_maintainer-"; "i"))
    or (((.value | objects | .config | objects | .launchArgs | strings | [scan("--settings ([^ ]+)")[0] | split("/")[-1] | select(test("^maintainer-.*\\.json$"; "i"))] | length) // 0) > 0);'
if [ "$MAINT" = 1 ]; then
    NEW="$(printf '%s' "$NEW" | jq --arg id claudeAgent_maintainer-hooks --arg a "$MAINT_ARGS" '
      ((.providerInstances // {})[$id] | if type == "object" then . else {} end) as $old
      | .providerInstances |= (del(.[$id]) + {($id): ($old
            | .driver = "claudeAgent"
            | .displayName //= "Claude (maintainer-hooks, operator only)"
            | .enabled = (if .enabled == false then false else true end)
            | .config = (((.config // {}) + {launchArgs: $a}) | .usageLimits //= false))})')" || die 2 "maintainer entry merge failed"
    NEW="$(printf '%s' "$NEW" | jq --argjson caps "$BACKSTOPS" "$BACKSTOP_JQ")" || die 2 "maintainer backstop merge failed"
    NEW="$(printf '%s' "$NEW" | jq --arg root "$TMP_BASE" --argjson past "$TMP_PAST" "$TMPDIR_JQ")" || die 2 "maintainer temp dir merge failed"
else
    NEW="$(printf '%s' "$NEW" | jq --slurpfile orig "$FILE" "$MAINT_JQ"'
      reduce (($orig[0].providerInstances // {}) | to_entries[] | select(ismaint)) as $e (.; .providerInstances[$e.key] = $e.value)')" \
        || die 2 "maintainer entry restore failed"
fi

# shellcheck disable=SC2016
RETIRED_JQ='
  ["chief","worker-impl","worker-eval","worker-docs","worker-bus","worker-vm","worker-e2e","worker-gcp","console-judge","lane-impl","lane-review","maintainer-hooks"] as $ran
  | reduce ((.providerInstances // {}) | to_entries[]
      | select((.value | type) == "object" and .value.driver == "claudeAgent" and (.value.environment | type) == "array")) as $e (.;
    if [($e.key | select(startswith("claudeAgent_")) | ltrimstr("claudeAgent_") | ., rtrimstr("_relay")),
        (($e.value.config.launchArgs? | strings) | scan("--settings ([^ ]+)")[0] | split("/")[-1] | rtrimstr(".json"))]
       | any(. as $n | $ran | index($n) != null)
    then .providerInstances[$e.key].environment |= map(select((type == "object" and .name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW"
        and .value == "400000") | not))
    else . end)'
NEW="$(printf '%s' "$NEW" | jq "$RETIRED_JQ")" || die 2 "removing the old compaction sizes failed"

# shellcheck disable=SC2016
DROP_JQ='def config_written($h; $p):
    if $h == "antigravity" then (.config // {}) == {}
    elif $h == "claudeAgent" then (.config // {}) | ((keys - ["launchArgs", "usageLimits"]) == []) and (.usageLimits != true) and ((.launchArgs // "") as $a
        | (if $p == "operator" then "artifact-deny" else ($p | gsub("[.]"; "[.]")) end) as $f
        | $a | test("^--settings [^ ]*/[0-9a-f]{12}/" + $f + "[.]json( --mcp-config [^ ]*/mcp-[0-9a-f]{12}/" + $f + "[.]mcp[.]json --strict-mcp-config)?$"))
    else (.config | type == "object" and keys == ["launchArgs"] and (.launchArgs | type == "string"
        and test("^-c \u0027(skills[.]config=|mcp_servers[.][A-Za-z0-9_-]+[.](url|command|args)=|sandbox_mode=\"read-only\")[^\u0027]*\u0027( -c \u0027(skills[.]config=|mcp_servers[.][A-Za-z0-9_-]+[.](url|command|args)=|sandbox_mode=\"read-only\")[^\u0027]*\u0027)*$"))) end;
  def env_written($h; $id; $base):
    . == null or (type == "array" and all(.[]; . as $e | type == "object" and ((keys - ["name", "sensitive", "value"]) == []) and .sensitive != true
      and (if .name == "HIMMEL_CONSOLE_LEG" then .value == (if $h == "antigravity" then "1" else "t3" end)
        elif .name == "TMPDIR" then any(($root, $past[]); . as $r | $r != "" and any(($id, $base); $e.value == ($r + "/session.t3-" + .)))
        elif $h != "claudeAgent" then false
        else any($caps[]; .name == $e.name and .value == $e.value) end)));
  def name_written($h; $p; $id; $base):
    (if $h == "claudeAgent" then "Claude" elif $h == "codex" then "Codex" else "Antigravity" end) as $H
    | .displayName as $n
    | $n == null or (($n | type) == "string"
      and ((if $id == $base then $n elif ($n | endswith(" + chief relay")) then ($n | rtrimstr(" + chief relay")) else "" end) as $m
        | $m == $base or $m == "\($H) (\($p))" or (($m | startswith("\($H) (\($p) — ")) and ($m | endswith(")")))));
  ($only | split(" ") | map(select(. != ""))) as $asked
  | [(.providerInstances // {}) | to_entries[] | .key as $id | ($id | rtrimstr("_relay")) as $base
    | select($no | has($base)) | select(($asked | length) == 0 or ($asked | index($id)) != null)
    | ($base | capture("^(?<h>claudeAgent|antigravity|codex)_(?<p>.+)$")) as $k
    | {id: $id, own: (.value | type == "object" and .driver == $k.h
        and ((keys - ["config", "displayName", "driver", "enabled", "environment", "usageAccess"]) == []) and .enabled != false and (.usageAccess == null or .usageAccess == "allowed")
        and name_written($k.h; $k.p; $id; $base) and config_written($k.h; $k.p) and (.environment | env_written($k.h; $id; $base)))}]'
CLAUDE_ENV="$(jq -nc --arg root probe --argjson past '[]' --argjson caps "$BACKSTOPS" \
    '{providerInstances:{probe:{driver:"claudeAgent"}}} | '"$TMPDIR_JQ"' | $caps + [.providerInstances.probe.environment[] | select(.name != "TMPDIR")]')" \
    || die 2 "cannot list the environment a Claude entry gets"
FOUND="$(printf '%s' "$NEW" | jq -c --argjson no "$RETIRED" --arg only "$ONLY" --arg root "$TMP_BASE" --argjson past "$TMP_PAST" --argjson caps "$CLAUDE_ENV" "$DROP_JQ")" || die 2 "cannot tell which entries are retired"
printf '%s' "$FOUND" | jq -r '.[] | select(.own | not) | "provider-instances: \(.id) is not an entry this program wrote; left alone"' >&2
DROP="$(printf '%s' "$FOUND" | jq -c 'map(select(.own) | .id)')" || die 2 "jq failed"
[ -z "$REMOVE" ] || DROP="$(jq -nc --arg i "$REMOVE" '[$i]')" || die 2 "jq failed"
KEPT=0
if [ "$DROP" != '[]' ]; then
    drop_dir="$(cd "$(dirname "$FILE")" && pwd)" || die 2 "cannot resolve the directory of $FILE"
    if OPENED="$(bash "$HERE/thread-list.sh" --open "$drop_dir" 2>"$WORK/open.err")" \
        && printf '%s' "$OPENED" | jq -e '.instances | type == "object"' >/dev/null 2>&1; then
        printf '%s' "$OPENED" | jq -r --argjson drop "$DROP" '.instances as $o | $drop[] | select($o[.] != null)
            | "provider-instances: \(.) is kept, because these threads on it are not settled: \($o[.] | join("; "))"' >&2
        KEPT="$(printf '%s' "$OPENED" | jq -r --argjson drop "$DROP" '.instances as $o | [$drop[] | select($o[.] != null)] | length')" || die 2 "jq failed"
        DROP="$(printf '%s' "$OPENED" | jq -c --argjson drop "$DROP" '.instances as $o | [$drop[] | select($o[.] == null)]')" || die 2 "jq failed"
    else
        cat "$WORK/open.err" >&2
        echo "provider-instances: it cannot be told which threads are open, so no entry is removed" >&2
        KEPT=1
        DROP='[]'
    fi
    NEW="$(printf '%s' "$NEW" | jq --argjson drop "$DROP" 'reduce $drop[] as $id (.; del(.providerInstances[$id]))')" || die 2 "jq failed"
fi

if [ -n "$ONLY" ]; then
    ONLY_JSON="$(printf '%s' "$ONLY" | jq -R -c 'split(" ") | map(select(. != ""))')" || die 2 "jq failed"
    for oid in $ONLY; do
        [ "$oid" != "$REMOVE" ] || continue
        printf '%s' "$NEW" | jq -e --arg id "$oid" '(.providerInstances // {}) | has($id)' >/dev/null 2>&1 \
            || echo "provider-instances: --only $oid: no such instance to add or edit" >&2
    done
    NEW="$(jq -c --argjson new "$NEW" --argjson only "$ONLY_JSON" --argjson drop "$DROP" --arg remove "$REMOVE" '
      reduce $only[] as $id (.; if $id != $remove and (($new.providerInstances // {}) | has($id)) then .providerInstances[$id] = $new.providerInstances[$id]
        elif ($drop | index($id)) then del(.providerInstances[$id]) else . end)' "$FILE")" \
        || die 2 "--only merge failed"
    case " $ONLY " in
        *" claudeAgent_maintainer-hooks "*)
            if [ "$MAINT" = 1 ]; then
                NEW="$(printf '%s' "$NEW" | jq -c --arg id claudeAgent_maintainer-hooks '
                  if (.providerInstances // {}) | has($id) then .providerInstances |= (.[$id] as $v | del(.[$id]) + {($id): $v}) else . end')" \
                    || die 2 "maintainer reorder failed"
            fi ;;
    esac
fi

BAD="$(printf '%s' "$NEW" | jq -r --arg root "$TMP_BASE" --argjson past "$TMP_PAST" --argjson exempt "$MARK_EXEMPT" --slurpfile flags "$HERE/../himmelctl/lib/bypass-flags.json" "$BYPASS_JQ" "$FILE" -)" || die 2 "bypass-flag check could not run (left untouched)"
if [ -n "$BAD" ]; then
    echo "provider-instances: REFUSED - an instance environment names a himmel guard bypass flag:" >&2
    printf '%s\n' "$BAD" >&2
    exit 3
fi

jq -S '.' "$FILE" > "$WORK/before.json"
printf '%s' "$NEW" | jq -S '.' > "$WORK/after.json"
REORDER=0
if [ "$MAINT" = 1 ] && [ "$(jq -c '(.providerInstances // {}) | keys_unsorted' "$FILE")" != "$(printf '%s' "$NEW" | jq -c '(.providerInstances // {}) | keys_unsorted')" ]; then
    REORDER=1
fi
if cmp -s "$WORK/before.json" "$WORK/after.json" && [ "$REORDER" = 0 ]; then
    echo "provider-instances: $FILE already carries every profile instance (no change)"
else
    diff -u --label "$FILE (current)" --label "$FILE (proposed)" "$WORK/before.json" "$WORK/after.json"
    [ "$REORDER" = 0 ] || echo "provider-instances: moves claudeAgent_maintainer-hooks to the last key of providerInstances"
fi

CHANGED=0
if ! cmp -s "$WORK/before.json" "$WORK/after.json" || [ "$REORDER" = 1 ]; then CHANGED=1; fi
WRITE="$CHANGED"
HELD=""
UNREAD=""
BUSY='{}'
hold_back() {
    local dir
    dir="$(cd "$(dirname "$FILE")" && pwd)" || die 2 "cannot resolve the directory of $FILE"
    read_working
    HELD="$(jq -cn --arg unread "$UNREAD" --argjson busy "$BUSY" --slurpfile a "$WORK/before.json" --slurpfile b "$WORK/after.json" '
      ($a[0].providerInstances // {}) as $x | ($b[0].providerInstances // {}) as $y
      | [($x + $y) | keys[] | select($x[.] != $y[.])]
      | if $unread != "" then (if length == 0 then ["claudeAgent_maintainer-hooks"] else . end)
        else map(select((. as $id | ($x | has($id)) or $y[$id].driver? == $id) and ($busy.unnamed > 0 or ($busy.instances[.] // 0) > 0))) end
      | if length == 0 then empty else . end')" || die 2 "jq failed"
    [ -n "$HELD" ] || return 0
    if [ -n "$UNREAD" ]; then WRITE=0; return 0; fi
    NEW="$(printf '%s' "$NEW" | jq --argjson held "$HELD" --slurpfile a "$FILE" '($a[0].providerInstances // {}) as $x
      | reduce $held[] as $id (.; if ($x | has($id)) then .providerInstances[$id] = $x[$id] else del(.providerInstances[$id]) end)')" || die 2 "jq failed"
    printf '%s' "$NEW" | jq -S '.' > "$WORK/written.json" || die 2 "jq failed"
    if cmp -s "$WORK/before.json" "$WORK/written.json" && [ "$REORDER" = 0 ]; then WRITE=0; fi
}
say_waiting() {
    local cmd dir
    dir="$(cd "$(dirname "$FILE")" && pwd)" || die 2 "cannot resolve the directory of $FILE"
    cmd="bash $(printf '%q' "$HERE/provider-instances.sh") --apply --close-working-sessions"
    [ -z "$COMPOSE" ] || cmd="$cmd --compose $(printf '%q' "$COMPOSE") --reason $(printf '%q' "$REASON")"
    jq -rn --arg made "$COMPOSE" --arg mode "$MODE" --arg unread "$UNREAD" --argjson busy "$BUSY" --argjson held "$HELD" --arg cmd "$cmd" \
        --arg file "$(printf '%q' "$dir/$(basename "$FILE")")" --slurpfile a "$WORK/before.json" --slurpfile b "$WORK/after.json" '
      ($a[0].providerInstances // {}) as $x | ($b[0].providerInstances // {}) as $y
      | ([($x + $y) | keys[] | select($x[.] != $y[.])] - $held) as $written
      | ($mode == "apply") as $now | ($held | length) as $n | ($busy.unnamed // 0) as $u
      | "provider-instances: "
        + (if $unread != "" then (if $now then "Nothing is written. " else "Nothing would be written. " end)
           elif ($written | length) == 0 then (if $now then "No profile is written. " else "No profile would be written. " end)
           else "\($written | length) \(if ($written | length) == 1 then "profile" else "profiles" end) \(if $now then (if ($written | length) == 1 then "is" else "are" end) else "would be" end) written: \($written | join(", ")). " end)
        + "\($n) \(if $unread == "" then "" elif $n == 1 then "profile " else "profiles " end)\(if $now then (if $n == 1 then "waits" else "wait" end) else "would wait" end), because "
        + (if $unread != "" then "it cannot be told whether a T3 session is working (\($unread))"
           elif $u == 1 then "1 working session does not say which profile it uses"
           elif $u > 1 then "\($u) working sessions do not say which profile they use"
           elif $n == 1 then "its sessions work" else "their sessions work" end)
        + ": " + ([$held[] | . + (if ($busy.instances[.] // 0) > 0 then " (\($busy.instances[.]))" else "" end)] | join(", "))
        + ". The next update tries again. To apply \(if $n == 1 then "it" else "them" end) now and close those sessions: \($cmd)"
        + (if ($held | index("claudeAgent_maintainer-hooks")) then " --maintainer-hooks" else "" end)
        + (if $made != "" then "" else [$held[] | " --only " + (if test("^[A-Za-z0-9._-]+$") then . else @sh end)] | join("") end) + " --settings-file " + $file' >&2 || die 2 "jq failed"
}
if [ "$MODE" != apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then hold_back; fi

TDIRS=""
session_dirs() {
    [ -n "$TMP_BASE" ] || return 0
    TDIRS=""
    [ -z "$REMOVE" ] || return 0
    TDIRS="$(printf '%s' "$NEW" | jq -r --arg p "$TMP_BASE/session.t3-" --argjson held "${HELD:-[]}" '(.providerInstances // {}) | to_entries[]
        | select(.key | test("^[A-Za-z0-9._-]+$") and (contains("\n") | not)) | .key as $id | .value | objects | .environment | arrays | .[] | objects
        | select(.name == "TMPDIR" and .value == ($p + $id) and ($held | index($id) | not)) | .value')" || die 2 "jq failed"
}
if [ "$MODE" != apply ]; then
    session_dirs
    echo "provider-instances: dry run scratch folder $WORK (removed on exit)" >&2
    while IFS= read -r tdir; do
        [ -z "$tdir" ] || echo "provider-instances: dry run would make $tdir" >&2
    done <<EOF
$TDIRS
EOF
    [ -z "$HELD" ] || say_waiting
fi
if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ] && [ "$CLOSE" = 0 ]; then hold_back; fi
if [ "$MODE" = apply ] && [ -n "$HELD" ] && [ "$WRITE" = 0 ]; then say_waiting; exit 5; fi

echo ""
echo "# add to .t3.instance_narrow in ~/.himmel/config.json (operator-only):"
printf '%s' "$NEW" | jq -r '
  (.providerInstances // {}) as $pi
  | "codex", "claudeAgent"
  | select(($pi[.] // {}) | .enabled != false and (.config | if type == "object" then .enabled else null end) != false)'
for p in $(printf '%s' "$GEN" | jq -r 'keys_unsorted[]'); do
    id="claudeAgent_$p"
    case "$id" in *_chief*) continue ;; esac
    printf '%s' "$NEW" | jq -e --arg id "$id" '.providerInstances | has($id)' >/dev/null 2>&1 && echo "$id"
done
for rid in $(printf '%s' "$COPIES" | jq -r '.[]'); do
    case "$rid" in *_chief*) continue ;; esac
    echo "${rid}_relay"
done
printf '%s' "$NEW" | jq -r --argjson copies "$COPIES" --arg denied "$DENIED_ID" --argjson agy "$AGY_ADD" '
  (.providerInstances // {}) | to_entries[]
  | select(.value | type == "object" and .driver != "claudeAgent" and .enabled != false)
  | .key | select(. != "codex" and . != "claudeAgent")
  | select(test($denied; "i") | not)
  | select(test("_chief"; "i") | not)
  | select(. != "antigravity_worker" or ($agy | has("antigravity_worker")))
  | select(. as $k | $copies | map(. + "_relay") | index($k) | not)'

[ "$MODE" != apply ] || session_dirs

if [ "$MODE" = apply ] && [ -n "$TMP_BASE" ]; then
    while IFS= read -r tdir; do
        [ -n "$tdir" ] || continue
        [ ! -L "$tdir" ] || die 2 "temp dir is a symlink, refusing (settings not written): $tdir"
        if command -v own_tree_create >/dev/null 2>&1; then
            (umask 077 && mkdir -p "${tdir%/*}" && own_tree_create "$tdir") || :
        fi
        { (umask 077 && mkdir -p "$tdir") && chmod 700 "$tdir"; } || die 2 "cannot create $tdir (settings not written)"
    done <<EOF
$TDIRS
EOF
fi

if [ "$MODE" = apply ] && [ "$WRITE" = 1 ]; then
    if [ "$DROP" != '[]' ]; then
        { OPENED="$(bash "$HERE/thread-list.sh" --open "$drop_dir" 2>"$WORK/open.err")" \
            && printf '%s' "$OPENED" | jq -e --argjson drop "$DROP" '.instances as $o | ($o | type == "object") and ([$drop[] | select($o[.] != null)] == [])' >/dev/null 2>&1; } \
            || die 2 "a thread was opened on a retired entry, or the threads cannot be read again; nothing written, re-run"
    fi
    [ "$(cksum < "$FILE")" = "$SUM_READ" ] || die 2 "$FILE changed while the profiles were resolved; nothing written, re-run"
    STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
    BAK="$FILE.bak.$STAMP"
    cp -p "$FILE" "$BAK" || die 2 "cannot write backup $BAK"
    TMP="$FILE.tmp.$$"
    # prim-ok: temp lives beside the target and is renamed over it (same-filesystem atomic replace)
    if ! printf '%s' "$NEW" | jq '.' > "$TMP" || ! mv -f "$TMP" "$FILE"; then
        rm -f "$TMP"
        die 2 "cannot replace $FILE (backup kept at $BAK)"
    fi
    OLD=()
    for old in "$FILE".bak.*; do
        case "${old#"$FILE".bak.}" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z) ;; *) continue ;; esac
        [ -f "$old" ] && [ ! -L "$old" ] && OLD+=("$old")
    done
    i=0
    while [ $((${#OLD[@]} - i)) -gt "$MAX_BAK" ]; do
        rm -f "${OLD[$i]}"
        i=$((i + 1))
    done
    echo "provider-instances: applied; backup at $BAK" >&2
fi
if [ "$MODE" = apply ] && [ -z "$REMOVE" ] && [ -n "$TMP_BASE" ] && ! printf '%s' "$TMP_PAST" | jq -e --arg r "$TMP_BASE" 'index($r) != null' >/dev/null; then
    { [ ! -L "$FILE.tmproot" ] && printf '%s\n' "$TMP_BASE" >> "$FILE.tmproot"; } \
        || echo "provider-instances: warning: cannot write $FILE.tmproot; a moved temp root will not carry the TMPDIR entries" >&2
fi
if [ "$MODE" = apply ] && [ -n "$HELD" ]; then say_waiting; exit 5; fi
if [ "$MODE" = apply ] && [ "$KEPT" != 0 ]; then exit 5; fi
exit 0

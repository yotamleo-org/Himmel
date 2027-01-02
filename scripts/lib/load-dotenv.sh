#!/usr/bin/env bash
# load-dotenv.sh — shell-side .env key loader.
_load_dotenv_trim() {
    local s="$1"
    s="${s%$'\r'}"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

_load_dotenv_root() {
    local common
    if common=$(git rev-parse --git-common-dir 2>/dev/null); then
        ( cd "$common/.." && pwd ) && return 0
    fi
    ( cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd )
}

_load_dotenv_primary_for() {
    local dir="${1:-}" common primary dir_abs toplevel gitdir dir_phys
    [ -n "$dir" ] || dir="$(_load_dotenv_root)"
    [ -f "$dir/.env" ] && { printf '%s' "$dir"; return 0; }
    dir_abs=$(cd "$dir" 2>/dev/null && pwd) || { printf '%s' "$dir"; return 0; }
    if common=$(cd "$dir" && git rev-parse --git-common-dir 2>/dev/null) && [ -n "$common" ]; then
        primary=$(cd "$dir" && cd "$common/.." 2>/dev/null && pwd) || primary=""
        dir_phys=$(cd "$dir" && pwd -P)
        toplevel=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || toplevel=""
        [ -n "$toplevel" ] && toplevel=$(cd "$toplevel" 2>/dev/null && pwd -P)
        gitdir=$(cd "$dir" && git rev-parse --git-dir 2>/dev/null) || gitdir=""
        if [ -n "$primary" ] && [ -n "$toplevel" ] && [ "$toplevel" = "$dir_phys" ] \
           && [ -n "$gitdir" ] && [ "$gitdir" != "$common" ] \
           && [ "$primary" != "$dir_abs" ] && [ -f "$primary/.env" ]; then
            echo "load-dotenv: .env absent under worktree '$dir_abs' — reading the primary checkout's .env at '$primary'." >&2
            printf '%s' "$primary"
            return 0
        fi
    fi
    printf '%s' "$dir"
}

_load_dotenv_envfile() {
    local _lf_root="${1:-}"
    if [ -n "$_lf_root" ]; then
        printf '%s/.env' "$_lf_root"
        return 0
    fi
    local _lf_cache="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}"
    if [ -f "$_lf_cache/.env" ]; then
        printf '%s/.env' "$_lf_cache"
        return 0
    fi
    _lf_root=$(_load_dotenv_root) || return 0
    printf '%s/.env' "$_lf_root"
}

load_dotenv() {
    local _ldp_key _ldp_pol=() _ldp_first=1
    if [ "${1:-}" = "--no-env" ]; then
        shift
        [ "${1:-}" != "--root" ] || shift 2
        _load_dotenv_conf_only "$@"
        return 0
    fi
    [ "${1:-}" = "--root" ] && _ldp_first=3
    for _ldp_key in "${@:$_ldp_first}"; do
        if [ "$(_himmel_key_class "$_ldp_key")" = policy ]; then
            _ldp_pol[${#_ldp_pol[@]}]="$_ldp_key"
        fi
    done
    _load_dotenv_layers "$@"
    if [ "${#_ldp_pol[@]}" -gt 0 ]; then
        _himmel_project_tighten "${_ldp_pol[@]}" || true
    fi
    return 0
}

_load_dotenv_conf_only() {
    local _lc_key _lc_line _lc_found _lc_pol=()
    [ "$#" -gt 0 ] || return 0
    for _lc_key in "$@"; do
        unset "$_lc_key" 2>/dev/null || true
        [ "$(_himmel_key_class "$_lc_key")" != policy ] || _lc_pol[${#_lc_pol[@]}]="$_lc_key"
    done
    local _ld_pending=("$@") _ld_station_jira=0
    _himmel_own_jira || return 0
    if ! _lc_found=$(_himmel_config_layers "${_ld_pending[@]}"); then
        printf 'himmel: ~/.himmel/config.json is unreadable; its policy keys stay unset\n' >&2
    fi
    while IFS= read -r _lc_line; do
        [ -n "$_lc_line" ] || continue
        # shellcheck disable=SC2163 # exports the KEY=value the line holds
        export "$_lc_line"
    done <<EOF
$_lc_found
EOF
    if [ "${#_lc_pol[@]}" -gt 0 ]; then
        _himmel_project_tighten "${_lc_pol[@]}" || true
    fi
}

_load_dotenv_layers() {
    local _ld_root=""
    if [ "${1:-}" = "--root" ]; then
        _ld_root="$2"; shift 2
    fi
    local _ld_keys=("$@")
    [ "${#_ld_keys[@]}" -gt 0 ] || return 0

    local _ld_key _ld_line _ld_val _ld_rc=0
    local _ld_pending=()
    for _ld_key in "${_ld_keys[@]}"; do
        if ! declare -p "$_ld_key" >/dev/null 2>&1 || [ -z "${!_ld_key:-}" ]; then
            _ld_pending[${#_ld_pending[@]}]="$_ld_key"
        fi
    done
    [ "${#_ld_pending[@]}" -gt 0 ] || return 0
    local _ld_station_jira=0
    _himmel_own_jira || return 0

    if declare -F _himmel_config_layers >/dev/null 2>&1; then
        local _ld_found _ld_rest=()
        if ! _ld_found=$(_himmel_config_layers "${_ld_pending[@]}"); then
            printf 'himmel: ~/.himmel/config.json is unreadable; policy keys fall back to .env\n' >&2
        fi
        while IFS= read -r _ld_line; do
            [ -n "$_ld_line" ] || continue
            # shellcheck disable=SC2163 # exports the KEY=value the line holds
            export "$_ld_line"
        done <<EOF
$_ld_found
EOF
        for _ld_key in "${_ld_pending[@]}"; do
            if [ -z "${!_ld_key:-}" ]; then
                _ld_rest[${#_ld_rest[@]}]="$_ld_key"
            fi
        done
        [ "${#_ld_rest[@]}" -gt 0 ] || return 0
        _ld_pending=("${_ld_rest[@]}")
    fi

    local _ld_resolver=. _ld_secret=()
    case "${BASH_SOURCE[0]}" in */*) _ld_resolver=${BASH_SOURCE[0]%/*} ;; esac
    _ld_resolver="$_ld_resolver/himmel-secrets"
    if declare -F _himmel_key_class >/dev/null 2>&1 && [ -x "$_ld_resolver" ] \
        && { [ -n "${CREDENTIALS_DIRECTORY:-}" ] || command -v secret-tool >/dev/null 2>&1 \
            || { [ "$(uname -s)" = Darwin ] && command -v security >/dev/null 2>&1; }; }; then
        for _ld_key in "${_ld_pending[@]}"; do
            [ "$(_himmel_key_class "$_ld_key")" = secret ] && _ld_secret[${#_ld_secret[@]}]="$_ld_key"
        done
    fi
    if [ "${#_ld_secret[@]}" -gt 0 ]; then
        local _ld_got _ld_rest=()
        if [ -n "$_ld_root" ]; then
            _ld_got=$("$_ld_resolver" get --no-dotenv --root "$_ld_root" "${_ld_secret[@]}") || _ld_got=""
        else
            _ld_got=$("$_ld_resolver" get --no-dotenv "${_ld_secret[@]}") || _ld_got=""
        fi
        while IFS= read -r _ld_line; do
            [ -n "$_ld_line" ] || continue
            # shellcheck disable=SC2163 # exports the KEY=value the line holds
            export "$_ld_line"
        done <<EOF
$_ld_got
EOF
        _ld_got=""
        for _ld_key in "${_ld_pending[@]}"; do
            if [ -z "${!_ld_key:-}" ]; then
                _ld_rest[${#_ld_rest[@]}]="$_ld_key"
            fi
        done
        [ "${#_ld_rest[@]}" -gt 0 ] || return 0
        _ld_pending=("${_ld_rest[@]}")
    fi

    local _ld_envfile
    _ld_envfile=$(_load_dotenv_envfile "$_ld_root")
    [ -n "$_ld_envfile" ] && [ -f "$_ld_envfile" ] || return 0

    local _ld_legacy=() _ld_dotsecret=() _ld_tracked=""
    while IFS= read -r _ld_line || [ -n "$_ld_line" ]; do
        _ld_key="${_ld_line%%=*}"
        _ld_val=$(_load_dotenv_trim "${_ld_line#*=}")
        if declare -F _himmel_key_class >/dev/null 2>&1 \
            && { [ "$(_himmel_key_class "$_ld_key")" = secret ] || _himmel_chat_key "$_ld_key"; }; then
            if [ -z "$_ld_tracked" ]; then
                _ld_tracked=0
                if _load_dotenv_tracked "$_ld_envfile"; then
                    _ld_tracked=1
                    _himmel_tracked_dotenv_notice "$_ld_envfile"
                fi
            fi
            [ "$_ld_tracked" = 0 ] || continue
            if _himmel_chat_key "$_ld_key"; then
                _ld_legacy[${#_ld_legacy[@]}]="$_ld_key"
            else
                _ld_dotsecret[${#_ld_dotsecret[@]}]="$_ld_key"
            fi
        elif declare -F _himmel_key_class >/dev/null 2>&1 && ! _himmel_env_only_key "$_ld_key"; then
            _ld_legacy[${#_ld_legacy[@]}]="$_ld_key"
        fi
        export "$_ld_key=$_ld_val"
    done < <(_load_dotenv_extract "$_ld_envfile" "${_ld_pending[@]}")
    if [ "${#_ld_legacy[@]}" -gt 0 ]; then
        _himmel_deprecation_notice "${_ld_legacy[@]}"
    fi
    if [ "${#_ld_dotsecret[@]}" -gt 0 ]; then
        _himmel_secret_dotenv_notice "$_ld_envfile" "${_ld_dotsecret[@]}"
    fi
    return 0
}

_load_dotenv_tracked() {
    local _lt_dir="${1%/*}" _lt_base="${1##*/}"
    [ "$_lt_dir" != "$1" ] || _lt_dir=.
    git -C "$_lt_dir" ls-files --error-unmatch -- "$_lt_base" >/dev/null 2>&1
}

_load_dotenv_extract() {
        awk '
            BEGIN {
                for (i = 2; i < ARGC; i++) {
                    wanted[ARGV[i]] = 1
                    delete ARGV[i]
                }
            }
            {
                line = $0
                sub(/\r$/, "", line)
                if (line == "" || line ~ /^#/) next

                equals = index(line, "=")
                if (equals == 0) next

                key = substr(line, 1, equals - 1)
                sub(/^[[:space:]]+/, "", key)
                sub(/[[:space:]]+$/, "", key)
                if (!(key in wanted) || (key in seen)) next

                seen[key] = 1
                print key "=" strip_comment(substr(line, equals + 1))
            }
            # `URL=http://x/#frag` keeps its fragment and only a real gutter
            function strip_comment(v,    i, c, q, n, started, esc) {
                n = length(v)
                q = ""
                started = 0
                esc = 0
                for (i = 1; i <= n; i++) {
                    c = substr(v, i, 1)
                    if (!started) {
                        if (c == " " || c == "\t") continue
                        started = 1
                        if (c == "\"" || c == "'"'"'") { q = c; continue }
                    }
                    if (q != "") {
                        if (q == "\"" && esc) { esc = 0; continue }
                        if (q == "\"" && c == "\\") { esc = 1; continue }
                        if (c == q) q = ""
                        continue
                    }
                    if (c == "#" && i > 1 && substr(v, i - 1, 1) ~ /[ \t]/) {
                        return substr(v, 1, i - 1)
                    }
                }
                return v
            }
        ' "$@"
}

_himmel_key_class() {
    case "$1" in
        CR_REQUIRE_CROSS_MODEL|CR_FLOOR_FALLBACK|ARMAUTOMERGE|ENV_MIGRATION_CONSENT|\
        HIMMEL_FLEET_CAP|CR_IMPL_FAMILY_SINCE)
            printf 'policy' ;;
        HANDOVER_DIR|USER_SLUG|LUNA_VAULT_PATH|LUNA_VAULT_AUTOCOMMIT|HIMMEL_DOC_FRESHNESS|\
        HIMMEL_INITIATIVE|HIMMEL_INITIATIVE_AFK|HIMMEL_AFK|\
        HIMMEL_WHERE_ARE_WE|HIMMEL_WHERE_ARE_WE_STALE_HOURS|\
        HIMMEL_WORKTREE_NUDGE|HIMMEL_UPDATE_AUTOSTASH|CR_PROFILE|\
        CR_CLAUDE_AGENTS|TICKET_ID_REQUIRED|TICKET_ID_PATTERN|\
        TICKET_ID_EXEMPT_AUTHORS|TRACKER|CONVENTIONAL_COMMITS|HIMMEL_TRACKER_TEAM_MODE|HIMMEL_STATUS_OPERATOR_VIEW|HIMMEL_MINERVA_GATE|HIMMEL_MINERVA_QUESTIONS|HIMMEL_MINERVA_LINES|\
        JIRA_EMAIL|JIRA_PROJECTS|JIRA_PROJECT_KEY|JIRA_TEST_PROJECT|JIRA_CLOUD_ID|FLEET_ASSIGNEES|\
        GCP_CI_PROJECT_ID|SNYK_ORG_ID|SNYK_ORG_SLUG|\
        VERCEL_TEAM_ID|VERCEL_USER_ID|ANTHROPIC_API_ORG_ID_A|ANTHROPIC_API_ORG_ID_B|ANTHROPIC_API_ORG_ID_C|ANTHROPIC_API_ORG_ID_D|\
        HIMMEL_REPO|CLAUDE_HUD_ALLOW_EXTRA_CMD|HIMMEL_WHERE_ARE_WE_ROLLUP_TTL|\
        HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT|HIMMEL_JIRA_NUDGE|CR_APP|CR_PUBLIC_REPO|\
        CLAUDE_END_SESSION_WIKI|SKILL_INDEX_DIR|\
        JIRA_BASE_URL|TELEGRAM_CHAT_ID|TELEGRAM_GROUP_CHAT_ID|TELEGRAM_ALERTS_CHAT_ID|\
        TELEGRAM_STATUS_CHAT_ID|FIRECRAWL_BASE_URL|WHISPER_MODEL)
            printf 'config' ;;
        *)
            printf 'secret' ;;
    esac
}

_himmel_env_only_key() {
    case "$1" in
        FIRECRAWL_BASE_URL) return 0 ;;
    esac
    return 1
}

_himmel_chat_key() {
    case "$1" in
        TELEGRAM_CHAT_ID|TELEGRAM_GROUP_CHAT_ID|TELEGRAM_ALERTS_CHAT_ID|TELEGRAM_STATUS_CHAT_ID) return 0 ;;
    esac
    return 1
}

_himmel_project_scope() {
    case "$1" in
        CR_PROFILE|CR_CLAUDE_AGENTS|TICKET_ID_REQUIRED|TICKET_ID_PATTERN|\
        TICKET_ID_EXEMPT_AUTHORS|TRACKER|CONVENTIONAL_COMMITS|JIRA_PROJECT_KEY|JIRA_PROJECTS|\
        JIRA_BASE_URL|JIRA_EMAIL|HIMMEL_DOC_FRESHNESS|HIMMEL_MINERVA_GATE|HIMMEL_MINERVA_QUESTIONS|HIMMEL_MINERVA_LINES)
            return 0 ;;
    esac
    return 1
}

_himmel_config_dir() {
    printf '%s' "${HIMMEL_CONFIG_DIR:-$HOME/.himmel}"
}

_himmel_policy_dir() {
    local _pd_home="" _pd_line
    if [ "${HIMMEL_POLICY_FOLLOWS_HOME:-}" = 1 ]; then
        _pd_home=$HOME
    elif _pd_line=$(command -p getent passwd "$UID" 2>/dev/null); then
        IFS=: read -r _ _ _ _ _ _pd_home _ <<< "$_pd_line"
    elif _pd_line=$(command -p dscl . -read "/Users/$(command -p id -un 2>/dev/null)" NFSHomeDirectory 2>/dev/null); then
        _pd_home=${_pd_line#NFSHomeDirectory:}
        _pd_home=${_pd_home#"${_pd_home%%[![:space:]]*}"}
    fi
    [ -n "$_pd_home" ] || return 1
    printf '%s' "$_pd_home/.himmel"
}

_himmel_profiles_dir() {
    local _pd_conf _pd_target
    _pd_conf="$(_himmel_config_dir)/himmel.conf"
    [ -L "$_pd_conf" ] || return 1
    _pd_target=$(readlink "$_pd_conf") || return 1
    case "$_pd_target" in /*) ;; *) _pd_target="${_pd_conf%/*}/$_pd_target" ;; esac
    printf '%s/profiles' "${_pd_target%/*}"
}

_himmel_profile_name() {
    local _pn_name="${HIMMEL_PROFILE:-}" _pn_local
    if [ -z "$_pn_name" ]; then
        _pn_local="$(_himmel_config_dir)/himmel.conf.local"
        [ -f "$_pn_local" ] && _pn_name=$(_load_dotenv_extract "$_pn_local" HIMMEL_PROFILE)
        _pn_name=$(_load_dotenv_trim "${_pn_name#*=}")
    fi
    case "$_pn_name" in ''|.*|*[!A-Za-z0-9._-]*) return 0 ;; esac
    printf '%s' "$_pn_name"
}

_himmel_profile_conf() {
    local _pf_name _pf_dir
    _pf_name=$(_himmel_profile_name)
    [ -n "$_pf_name" ] || return 0
    _pf_dir=$(_himmel_profiles_dir) || return 0
    printf '%s/%s.conf' "$_pf_dir" "$_pf_name"
}

_himmel_project_conf() {
    local _pc_common _pc_root
    _pc_common=$(git rev-parse --git-common-dir 2>/dev/null) || return 0
    [ -n "$_pc_common" ] || return 0
    _pc_root=$(cd "$_pc_common/.." 2>/dev/null && pwd) || return 0
    printf '%s/.himmel/project.conf' "$_pc_root"
}

_himmel_person_scope() {
    [ "$1" = LUNA_VAULT_PATH ] || _himmel_project_scope "$1"
}

_himmel_project_conf_own() {
    local _po_file="$1" _po_root _po_git
    [ -n "$_po_file" ] && [ -f "$_po_file.local" ] || return 0
    _po_root="${_po_file%/.himmel/project.conf}"
    if ! _po_git=$(env -i PATH="$PATH" HOME="$HOME" git -C "$_po_root" ls-files -- ':(icase).himmel' 2>/dev/null); then
        printf 'himmel: ignoring %s: git cannot say whether it is shared\n' "$_po_file.local" >&2
        return 0
    fi
    if grep -Eiq '^\.himmel(/project\.conf\.local)?$' <<< "$_po_git"; then
        printf 'himmel: ignoring %s: git tracks it, and this file is for one person only (git rm --cached takes it out)\n' "$_po_file.local" >&2
        return 0
    fi
    printf '%s' "$_po_file.local"
}

_himmel_own_jira() {
    local _oj_key _oj_shared _oj_file _oj_line _oj_own=0 _oj_rest=()
    for _oj_key in "${_ld_pending[@]}"; do
        case "$_oj_key" in JIRA_BASE_URL|JIRA_EMAIL|JIRA_API_TOKEN|CONFLUENCE_API_TOKEN) _oj_own=1 ;; esac
    done
    [ "$_oj_own" = 1 ] || return 0
    _oj_own=0
    _oj_shared=$(_himmel_project_conf)
    for _oj_file in "$(_himmel_project_conf_own "$_oj_shared")" "$_oj_shared"; do
        [ -n "$_oj_file" ] && [ -f "$_oj_file" ] || continue
        while IFS= read -r _oj_line; do
            [ -z "$(_load_dotenv_trim "${_oj_line#*=}")" ] || _oj_own=1
        done < <(_load_dotenv_extract "$_oj_file" JIRA_BASE_URL JIRA_EMAIL)
    done
    if [ "$_oj_own" = 0 ]; then
        _ld_station_jira=1
        return 0
    fi
    for _oj_key in "${_ld_pending[@]}"; do
        case "$_oj_key" in
            JIRA_API_TOKEN|CONFLUENCE_API_TOKEN)
                printf 'himmel: %s is not loaded: this project names a Jira of its own, and only the jira command uses its key\n' "$_oj_key" >&2
                continue ;;
            JIRA_BASE_URL|JIRA_EMAIL)
                if [ -n "${JIRA_API_TOKEN:-}${CONFLUENCE_API_TOKEN:-}" ]; then
                    printf 'himmel: %s is not loaded: this project names a Jira of its own, and the key in the environment may belong to another one\n' "$_oj_key" >&2
                    continue
                fi ;;
        esac
        _oj_rest[${#_oj_rest[@]}]="$_oj_key"
    done
    [ "${#_oj_rest[@]}" -gt 0 ] || return 1
    _ld_pending=("${_oj_rest[@]}")
}

_himmel_policy_strict() {
    local _ps_v
    _ps_v=$(_load_dotenv_trim "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')")
    case "$1" in
        CR_REQUIRE_CROSS_MODEL)
            case "$_ps_v" in 1|true|on|yes) printf 1 ;; *) printf 0 ;; esac ;;
        CR_FLOOR_FALLBACK)
            case "$_ps_v" in claude-only) printf 0 ;; *) printf 1 ;; esac ;;
        ARMAUTOMERGE|ENV_MIGRATION_CONSENT)
            case "$_ps_v" in 1|true|on|yes) printf 0 ;; *) printf 1 ;; esac ;;
    esac
}

_himmel_project_tighten() {
    local _pt_file _pt_out _pt_line _pt_key _pt_val _pt_new _pt_cur
    _pt_file=$(_himmel_project_conf)
    [ -n "$_pt_file" ] && { [ -e "$_pt_file" ] || [ -L "$_pt_file" ]; } || return 0
    if [ ! -f "$_pt_file" ] || [ ! -r "$_pt_file" ]; then
        printf 'himmel: %s exists but is unreadable or not a file; gate policy fails closed\n' "$_pt_file" >&2
        return 1
    fi
    if ! _pt_out=$(_load_dotenv_extract "$_pt_file" "$@"); then
        printf 'himmel: %s cannot be parsed; gate policy fails closed\n' "$_pt_file" >&2
        return 1
    fi
    for _pt_key in "$@"; do
        case "
$_pt_out" in *"
$_pt_key="*) continue ;; esac
        if grep -Eq "^[[:space:]]*$_pt_key([[:space:]][^=]*)?$" "$_pt_file"; then
            printf 'himmel: ignoring %s from %s: the line has no =, so it sets nothing\n' "$_pt_key" "$_pt_file" >&2
        fi
    done
    while IFS= read -r _pt_line; do
        [ -n "$_pt_line" ] || continue
        _pt_key="${_pt_line%%=*}"
        _pt_val=$(_load_dotenv_trim "${_pt_line#*=}")
        _pt_new=$(_himmel_policy_strict "$_pt_key" "$_pt_val")
        _pt_cur=$(_himmel_policy_strict "$_pt_key" "${!_pt_key-}")
        if [ -n "$_pt_new" ] && [ "$_pt_new" -gt "$_pt_cur" ]; then
            export "$_pt_key=$_pt_val"
        elif [ -z "$_pt_new" ] || [ "$_pt_new" -lt "$_pt_cur" ]; then
            printf 'himmel: ignoring %s from %s: a project file may only tighten gate policy, never loosen it\n' "$_pt_key" "$_pt_file" >&2
        fi
    done <<EOF
$_pt_out
EOF
    return 0
}

_himmel_deprecation_notice() {
    printf 'himmel: DEPRECATED: %s read from .env, which is for secrets only. Move behaviour keys to ~/.himmel/himmel.conf and policy keys to ~/.himmel/config.json .policy: run scripts/setup/migrate-env-config.sh --dry-run. Until then .env keeps working.\n' "$*" >&2
}

_himmel_secret_dotenv_notice() {
    local _sn_file="$1"
    shift
    [ "$(uname -s)" != Darwin ] && command -v secret-tool >/dev/null 2>&1 || return 0
    printf 'himmel: DEPRECATED: secret %s read from %s. Move them to the OS keyring: scripts/lib/himmel-secrets import-env %s\n' "$*" "$_sn_file" "$_sn_file" >&2
}

_himmel_tracked_dotenv_notice() {
    printf 'himmel: refusing secret and chat-id keys from %s: the file is tracked by git. Rotate any secret it held and remove it from the index (git rm --cached).\n' "$1" >&2
}

_himmel_policy_json() {
    node -e '
        const fs = require("fs");
        const [path, ...keys] = process.argv.slice(1);
        const dir = require("path").dirname(path);
        const file = require("path").basename(path);
        const parent = fs.lstatSync(dir, {bigint: true});
        if (!parent.isDirectory()) process.exit(3);
        process.chdir(dir);
        const cwd = fs.statSync(".", {bigint: true});
        if (parent.dev !== cwd.dev || parent.ino !== cwd.ino) process.exit(3);
        const before = fs.lstatSync(file, {bigint: true});
        if (!before.isFile()) process.exit(3);
        const fd = fs.openSync(file, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
        const opened = fs.fstatSync(fd, {bigint: true});
        if (before.dev !== opened.dev || before.ino !== opened.ino) process.exit(3);
        const doc = JSON.parse(fs.readFileSync(fd, "utf8"));
        fs.closeSync(fd);
        const raw = doc && typeof doc === "object" ? doc.policy : undefined;
        if (raw !== undefined && raw !== null && (typeof raw !== "object" || Array.isArray(raw))) process.exit(3);
        const policy = raw || {};
        let out = "";
        for (const key of keys) {
            let v = policy;
            for (const part of key.split(".")) {
                if (!v || typeof v !== "object" || Array.isArray(v) || !Object.hasOwn(v, part)) {
                    v = undefined;
                    break;
                }
                v = v[part];
            }
            if (v == null) continue;
            if (!["string", "number", "boolean"].includes(typeof v)) process.exit(3);
            const s = String(v);
            if (/[\r\n\0]/.test(s)) process.exit(3);
            out += key + "=" + s + "\n";
        }
        process.stdout.write(out);
    ' "$@" 2>/dev/null
}

_himmel_config_layers() {
    local _hc_dir _hc_key _hc_line _hc_val _hc_file _hc_shared _hc_found=" " _hc_nth=0
    local _hc_cfg=() _hc_pol=() _hc_proj=() _hc_own=() _hc_keys=()
    _hc_dir=$(_himmel_config_dir)
    for _hc_key in "$@"; do
        case "$(_himmel_key_class "$_hc_key")" in
            config)
                ! _himmel_env_only_key "$_hc_key" || continue
                _hc_cfg[${#_hc_cfg[@]}]="$_hc_key"
                case "${_ld_station_jira:-0}$_hc_key" in 1JIRA_BASE_URL|1JIRA_EMAIL) continue ;; esac
                if _himmel_project_scope "$_hc_key"; then
                    _hc_proj[${#_hc_proj[@]}]="$_hc_key"
                fi
                if _himmel_person_scope "$_hc_key"; then
                    _hc_own[${#_hc_own[@]}]="$_hc_key"
                fi ;;
            policy) _hc_pol[${#_hc_pol[@]}]="$_hc_key" ;;
        esac
    done
    if [ "${#_hc_cfg[@]}" -gt 0 ]; then
        _hc_shared=$(_himmel_project_conf)
        for _hc_file in "$([ "${#_hc_own[@]}" = 0 ] || _himmel_project_conf_own "$_hc_shared")" "$_hc_shared" "$_hc_dir/himmel.conf.local" "$(_himmel_profile_conf)" "$_hc_dir/himmel.conf"; do
            _hc_nth=$((_hc_nth + 1))
            case "$_hc_nth" in
                1) [ "${#_hc_own[@]}" -gt 0 ] || continue
                    _hc_keys=("${_hc_own[@]}") ;;
                2) [ "${#_hc_proj[@]}" -gt 0 ] || continue
                    _hc_keys=("${_hc_proj[@]}") ;;
                *) _hc_keys=("${_hc_cfg[@]}") ;;
            esac
            [ -n "$_hc_file" ] && [ -f "$_hc_file" ] || continue
            while IFS= read -r _hc_line || [ -n "$_hc_line" ]; do
                _hc_key="${_hc_line%%=*}"
                case "$_hc_found" in *" $_hc_key "*) continue ;; esac
                _hc_val=$(_load_dotenv_trim "${_hc_line#*=}")
                [ -n "$_hc_val" ] || continue
                _hc_found="$_hc_found$_hc_key "
                printf '%s=%s\n' "$_hc_key" "$_hc_val"
            done < <(_load_dotenv_extract "$_hc_file" "${_hc_keys[@]}")
        done
    fi
    if [ "${#_hc_pol[@]}" -gt 0 ]; then
        _hc_dir=$(_himmel_policy_dir) || return 1
        if [ -f "$_hc_dir/config.json" ]; then
            _himmel_policy_json "$_hc_dir/config.json" "${_hc_pol[@]}" || return 1
        fi
    fi
    return 0
}

load_policy() {
    local _lp_root=""
    if [ "${1:-}" = "--root" ]; then
        _lp_root="$2"; shift 2
    fi
    [ "$#" -gt 0 ] || return 0
    local _lp_key _lp_line _lp_val _lp_out _lp_envfile _lp_i _lp_found=" "
    local _lp_keys=() _lp_env=() _lp_rest=() _lp_legacy=()
    local _lp_conf
    if ! _lp_conf="$(_himmel_policy_dir)/config.json"; then
        printf 'himmel: cannot read this account'\''s home from its passwd entry; gate policy fails closed\n' >&2
        return 1
    fi

    for _lp_key in "$@"; do
        if [ "$(_himmel_key_class "$_lp_key")" != policy ]; then
            printf 'load_policy: %s is not a policy key\n' "$_lp_key" >&2
            return 1
        fi
        _lp_keys[${#_lp_keys[@]}]="$_lp_key"
        _lp_env[${#_lp_env[@]}]="${!_lp_key-}"
        unset "$_lp_key"
    done

    if [ -L "${_lp_conf%/*}" ] || [ -L "$_lp_conf" ] || [ -e "$_lp_conf" ]; then
        if ! _lp_out=$(_himmel_policy_json "$_lp_conf" "${_lp_keys[@]}"); then
            printf 'himmel: ~/.himmel/config.json cannot be parsed; gate policy fails closed\n' >&2
            return 1
        fi
        while IFS= read -r _lp_line; do
            [ -n "$_lp_line" ] || continue
            _lp_found="$_lp_found${_lp_line%%=*} "
            # shellcheck disable=SC2163 # exports the KEY=value the line holds
            export "$_lp_line"
        done <<EOF
$_lp_out
EOF
    else
        printf 'himmel: no ~/.himmel/config.json; policy keys (%s) come from legacy .env or their safe defaults\n' "${_lp_keys[*]}" >&2
    fi

    for _lp_key in "${_lp_keys[@]}"; do
        case "$_lp_found" in *" $_lp_key "*) ;; *) _lp_rest[${#_lp_rest[@]}]="$_lp_key" ;; esac
    done
    if [ "${#_lp_rest[@]}" -gt 0 ]; then
        _lp_envfile=$(_load_dotenv_envfile "$_lp_root")
        if [ -n "$_lp_envfile" ] && [ -e "$_lp_envfile" ]; then
            if [ ! -r "$_lp_envfile" ]; then
                printf 'himmel: legacy .env exists but is unreadable; gate policy fails closed\n' >&2
                return 1
            fi
            while IFS= read -r _lp_line || [ -n "$_lp_line" ]; do
                _lp_key="${_lp_line%%=*}"
                _lp_val=$(_load_dotenv_trim "${_lp_line#*=}")
                export "$_lp_key=$_lp_val"
                _lp_legacy[${#_lp_legacy[@]}]="$_lp_key"
            done < <(_load_dotenv_extract "$_lp_envfile" "${_lp_rest[@]}")
            if [ "${#_lp_legacy[@]}" -gt 0 ]; then
                _himmel_deprecation_notice "${_lp_legacy[@]}"
            fi
        fi
    fi

    _himmel_project_tighten "${_lp_keys[@]}" || return 1

    _lp_i=0
    for _lp_key in "${_lp_keys[@]}"; do
        if [ -n "${_lp_env[$_lp_i]}" ] && [ "${_lp_env[$_lp_i]}" != "${!_lp_key-}" ]; then
            printf 'himmel: ignoring process-env %s; gate policy is read from ~/.himmel/config.json only\n' "$_lp_key" >&2
        fi
        _lp_i=$((_lp_i + 1))
    done
    return 0
}

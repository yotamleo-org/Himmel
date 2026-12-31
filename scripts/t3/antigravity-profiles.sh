#!/usr/bin/env bash
# scripts/t3/antigravity-profiles.sh - give T3 Code an Antigravity provider instance per himmel
# profile (antigravity_<name>), with a private agy home that already has the himmel hooks and a
# skills.json pointing at the profile's plugin skills.
#
# Usage: antigravity-profiles.sh [--dry-run | --apply | --check | --list | --resolve] [--profile <name>]...
#   --list     print the registry's profile names, one per line, and nothing else. rc 2 on a malformed
#              registry or a profile named relay or ending _relay (a relay copy id would collide).
#   --dry-run  (default) print, per profile, the instance id, home, whether the himmel backstop
#              hooks are present and the skills.json that --apply would write. Creates, fetches
#              and writes nothing.
#   --apply    for each profile, in this order: create the home (mode 700), run the hook backstop
#              installer, verify its himmel-antigravity-backstop key is in <home>/config/hooks.json,
#              link antigravity-acp/antigravity-oauth-token to the bare home's, write
#              <home>/config/skills.json and, when the profile names MCP servers,
#              <home>/config/mcp_config.json (regular files, mode 600). Missing pinned skill
#              checkouts are fetched into the cache first. No other file in the home is created,
#              changed or deleted.
#   --check    rc 0 iff every selected profile's home has the backstop key, a regular-file skills.json
#              (and mcp_config.json when managed) equal to what --apply would write now with mode 600,
#              and the shared login when the bare login exists. Writes and fetches nothing.
#   --smoke    one PASS or FAIL line per link a thread on the profile needs: login, himmel hooks (a control
#              read of the login file must be denied), skills, MCP servers, the T3 instance and its
#              .t3.instance_narrow entry. rc 0 iff every line is PASS. Writes and fetches nothing, never
#              opens the login file, and curls only an http(s) MCP server URL.
#   --flag-on  rc 0 when the agy_design_profile flag is on, 1 off, 2 on a bad value (himmel-update reads it here).
#   --profile  limit to one registry profile (repeatable); default is every profile.
# Home: ${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity/<sha256 hex of the instance id>.
# Every skills.json entry path is a canonical directory. One that resolves under
# <T3 home>/userdata/providers/antigravity, or has a path segment starting /.agents or /.gemini, is
# refused (the himmel read fence and hook adapter deny those).
# rc 0 ok; rc 1 --check not satisfied; rc 2 usage / missing jq / malformed registry or JSON input /
# unknown fromProfile / pinned fetch or verify failure / backstop failure; rc 3 fence refusal
# (nothing written); rc 96 seam guard refusal, in every mode (a registered seam differs from the
# session's launch environment on the anchor copy, or the guard lib is missing; nothing run).
# Env seams (tests): T3_AP_REGISTRY (registry; default antigravity-profiles.json beside this
# script), T3_AP_PLUGIN_PROFILES (default scripts/lanes/plugin-profiles.json), T3_AP_BACKSTOP
# (backstop command; default scripts/antigravity/install-antigravity-backstop.sh),
# HIMMEL_AGY_SKILL_CACHE (default $HOME/.himmel/cache/agy-skills), T3_AP_ADAPTER (the adapter --smoke
# compares; default scripts/hooks/antigravity-hook-adapter.sh). HOME and T3CODE_HOME as usual.
# These five seams are registered in scripts/chokepoints.json: on the anchor checkout a value that
# differs from the Claude session's launch environment exits 96 (scripts/lib/chokepoint-seam-guard.sh).
# Platform: POSIX bash 3.2+, jq, git (--apply fetches pinned skills).
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "antigravity-profiles.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/t3/antigravity-profiles.sh || exit 96
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
REGISTRY="${T3_AP_REGISTRY:-$HERE/antigravity-profiles.json}"
PLUGIN_PROFILES="${T3_AP_PLUGIN_PROFILES:-$REPO_ROOT/scripts/lanes/plugin-profiles.json}"
BACKSTOP="${T3_AP_BACKSTOP:-$REPO_ROOT/scripts/antigravity/install-antigravity-backstop.sh}"
ADAPTER="${T3_AP_ADAPTER:-$REPO_ROOT/scripts/hooks/antigravity-hook-adapter.sh}"
T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
# shellcheck disable=SC2034  # read by lib/profile-skills.sh
INSTALLED_PLUGINS="$HOME/.claude/plugins/installed_plugins.json"
# shellcheck disable=SC2034  # read by lib/profile-skills.sh
KNOWN_MARKETPLACES="$HOME/.claude/plugins/known_marketplaces.json"
BACKSTOP_KEY="himmel-antigravity-backstop"
die() { echo "antigravity-profiles: $2" >&2; exit "$1"; }

MODE=""
SELECTED=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run|--apply|--check|--list|--purposes|--flag-on|--smoke|--resolve)
            [ -z "$MODE" ] || [ "$MODE" = "${1#--}" ] || die 2 "only one of --dry-run, --apply, --check, --list, --purposes, --smoke, --resolve, --flag-on"
            MODE="${1#--}"; shift ;;
        --profile) [ $# -ge 2 ] || die 2 "--profile needs a name"; SELECTED="$SELECTED $2"; shift 2 ;;
        *) die 2 "usage: antigravity-profiles.sh [--dry-run | --apply | --check | --list | --purposes | --smoke | --resolve | --flag-on] [--profile <name>]... (got '$1')" ;;
    esac
done
MODE="${MODE:-dry-run}"
[ "$MODE" != resolve ] || [ "$(printf '%s' "$SELECTED" | wc -w | tr -d ' ')" -eq 1 ] || die 2 "--resolve needs exactly one --profile <name>"

if [ "$MODE" = flag-on ]; then
    [ -z "$SELECTED" ] || die 2 "--flag-on takes no --profile"
    # shellcheck source=../lib/flags.sh
    . "$HERE/../lib/flags.sh" 2>/dev/null || exit 2
    himmel_flag agy_design_profile >/dev/null 2>&1; rc=$?
    exit "$rc"
fi

command -v jq >/dev/null 2>&1 || die 2 "jq is required"
# shellcheck source=../lib/sha256-bin.sh
. "$HERE/../lib/sha256-bin.sh"
[ -n "${_SHA256_CMD:-}" ] || die 2 "no sha256 tool on PATH"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die 2 "cannot load prim.sh"

[ -f "$REGISTRY" ] || die 2 "registry not found: $REGISTRY"
jq -e '(.profiles | type) == "object"' "$REGISTRY" >/dev/null 2>&1 || die 2 "registry is not a JSON object with an object .profiles: $REGISTRY"
DENIED="$(jq -er '.deniedRoles | select(type == "array" and length > 0 and all(.[]; type == "string" and test("^[a-z0-9-]+$"))) | join("|")' "$HERE/antigravity-profiles.json")" || die 2 "cannot load denied roles"
denied_role="$(jq -r --arg re "^($DENIED|chief|chief_relay|maintainer-[a-z0-9.-]+)(_relay)?$" '
    .profiles | to_entries[] | .key as $k | (.key, (.value.fromProfiles // [])[])
    | select(test($re; "i") and (. == "chief" and $k == "chief" | not))' "$REGISTRY")" || die 2 "malformed registry fromProfiles"
[ -z "$denied_role" ] || die 2 "malformed registry: denied role $denied_role"
jq -e '.profiles | all(.[];
    ((has("purpose") | not) or (.purpose | type == "string" and (gsub("^\\s+|\\s+$"; "") | length > 0) and length <= 140 and (test("[\u0000-\u001f\u007f|]") | not)))
    and ((has("uiProfile") | not) or (.uiProfile | type == "boolean")))' "$REGISTRY" >/dev/null 2>&1 \
    || die 2 "malformed registry purpose or uiProfile: $REGISTRY"
jq -e '.profiles | all(.[];
    ((has("generated") | not) or (.generated | type == "boolean"))
    and ((has("resolve") | not) or .resolve == "role" or .resolve == "addon")
    and ((has("allowPluginSkills") | not) or (.allowPluginSkills | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._@-]+$"))))
    and (.generated != true or (has("fromProfiles") and has("resolve"))))' "$REGISTRY" >/dev/null 2>&1 \
    || die 2 "malformed registry generated, resolve or allowPluginSkills: $REGISTRY"
noresolve="$(jq -r '[.profiles | to_entries[] | select((.value.fromProfiles // [] | length) > 0 and (.value | has("resolve") | not)) | .key] | join(" ")' "$REGISTRY")" \
    || die 2 "malformed registry profiles: $REGISTRY"
[ -z "$noresolve" ] || die 2 "profile(s) $noresolve: fromProfiles without resolve; add \"resolve\": \"role\" (base and floor plugins) or \"addon\" (enabled plugins only) to each in $REGISTRY"
if [ "$MODE" = purposes ]; then
    [ -z "$SELECTED" ] || die 2 "--purposes takes no --profile"
    jq -c '[.profiles | to_entries[] | select(.value.purpose != null) | {key: .key, value: .value.purpose}] | from_entries' "$REGISTRY" || die 2 "cannot list profile purposes"
    exit 0
fi
if [ "$MODE" = list ]; then
    [ -z "$SELECTED" ] || die 2 "--list takes no --profile"
    names="$(jq -r '.profiles | keys_unsorted[]' "$REGISTRY")" || die 2 "cannot list registry profiles"
    for p in $names; do
        case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad profile name '$p'" ;; esac
        case "$p" in relay|*_relay) die 2 "profile name '$p' is reserved (it collides with a relay copy id)" ;; esac
    done
    [ -z "$names" ] || printf '%s\n' "$names"
    exit 0
fi
[ -f "$PLUGIN_PROFILES" ] || die 2 "plugin profiles not found: $PLUGIN_PROFILES"
jq -e '(.profiles | type) == "object"' "$PLUGIN_PROFILES" >/dev/null 2>&1 || die 2 "plugin profiles is not a JSON object with an object .profiles: $PLUGIN_PROFILES"

ALL="$(jq -r '.profiles | keys_unsorted[]' "$REGISTRY")" || die 2 "cannot list registry profiles"
if [ -z "$SELECTED" ]; then
    SELECTED="$ALL"
else
    for p in $SELECTED; do
        printf '%s\n' "$ALL" | grep -qxF -- "$p" || die 2 "no profile '$p' in $REGISTRY"
    done
fi
for p in $SELECTED; do
    case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad profile name '$p'" ;; esac
done

# shellcheck disable=SC2034  # read by lib/profile-skills.sh
PS_NAME=antigravity-profiles
# shellcheck source=lib/profile-skills.sh
. "$HERE/lib/profile-skills.sh" || die 2 "cannot load lib/profile-skills.sh"
# shellcheck disable=SC2034  # read by lib/profile-skills.sh
CACHE_ROOT="$(ps_cache_root)"
WORK="$(tmpdir)" || die 2 "cannot create a scratch dir"
trap 'rm -rf "$WORK"' EXIT

canon() {
    local p="$1" rest=""
    while [ ! -e "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
        rest="/$(basename "$p")$rest"
        p="$(dirname "$p")"
    done
    if [ -d "$p" ]; then
        p="$(cd -P "$p" && pwd -P)" || return 1
    else
        p="$(cd -P "$(dirname "$p")" && pwd -P)/$(basename "$p")" || return 1
    fi
    printf '%s%s' "${p%/}" "$rest"
}

AGY_RAW="${T3_HOME%/}/userdata/providers/antigravity"
AGY_REAL="$(canon "$AGY_RAW")" || die 2 "cannot resolve $AGY_RAW"

fence_check() {
    local raw="$1" real q
    real="$(canon "$raw")" || die 2 "cannot resolve $raw"
    for q in "$raw" "$real"; do
        case "$q/" in
            "$AGY_RAW"/*|"$AGY_REAL"/*)
                echo "antigravity-profiles: REFUSED - $raw resolves under $AGY_REAL (the himmel read fence denies it)" >&2
                exit 3 ;;
        esac
        case "$q" in
            */.agents*|*/.gemini*)
                echo "antigravity-profiles: REFUSED - $raw has a .agents or .gemini path segment (the himmel hook adapter denies it)" >&2
                exit 3 ;;
        esac
    done
}

fence_pairs() {
    local par item
    while IFS="$(printf '\t')" read -r par item; do
        [ -n "$par" ] || continue
        fence_check "$par"
        fence_check "$par/$item"
    done < "$1"  # read-sink-ok: the caller's own scratch pairs file under $WORK, never caller text
}

build_mcp_json() {
    local p="$1" out="$2" n
    jq -e --arg p "$p" '.profiles[$p]
        | (if has("mcpServers") then (.mcpServers | type == "object" and all(.[]; type == "object") and all(keys[]; test("^[A-Za-z0-9._-]+$"))) else true end)
        and (if has("optionalMcpServers") then (.optionalMcpServers | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) else true end)
        and (if has("catalogMcpServers") then (.catalogMcpServers | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) else true end)
        and (if has("mcpEnv") then (.mcpEnv | type == "object" and all(.[]; type == "object" and all(.[]; type == "string") and all(keys[]; test("^[A-Za-z_][A-Za-z0-9_]*$")))) else true end)' "$REGISTRY" >/dev/null 2>&1 \
        || die 2 "profile '$p': mcpServers must be an object of server objects, optionalMcpServers and catalogMcpServers lists of names, every name made of letters, digits, . _ -; mcpEnv must map a server name to an object of string variables"
    for n in $(jq -r --arg p "$p" --slurpfile pp "$PLUGIN_PROFILES" '(.profiles[$p].optionalMcpServers // [])[] as $n
        | select((($pp[0].mcpCatalog // {})[$n]) == null or ((($pp[0].mcpCatalog // {})[$n] | tostring) | contains("${"))) | $n' "$REGISTRY"); do
        echo "antigravity-profiles: skip optional MCP server '$n': not in mcpCatalog, or it needs a checkout path" >&2
    done
    for n in $(jq -r --arg p "$p" '(.profiles[$p].catalogMcpServers // [])[]' "$REGISTRY"); do
        jq -e --arg n "$n" '(.mcpCatalog // {})[$n] != null' "$PLUGIN_PROFILES" >/dev/null 2>&1 \
            || die 2 "profile '$p': catalogMcpServers names '$n', which is not in mcpCatalog"
        jq -e --arg n "$n" '.mcpCatalog[$n] | tostring | gsub("\\$\\{HIMMEL_REPO\\}"; "") | contains("${") | not' "$PLUGIN_PROFILES" >/dev/null 2>&1 \
            || die 2 "profile '$p': catalogMcpServers '$n' carries a placeholder other than HIMMEL_REPO"
    done
    local tmp_root=""
    if jq -e --arg p "$p" --slurpfile pp "$PLUGIN_PROFILES" '
        .profiles[$p] as $prof | ($pp[0].mcpCatalog // {}) as $cat
        | ([($prof.optionalMcpServers // [])[] | select($cat[.] != null and (($cat[.] | tostring) | contains("${") | not))] + ($prof.catalogMcpServers // []) + (($prof.mcpServers // {}) | keys)) as $on
        | [($prof.mcpEnv // {}) | to_entries[] | select(.key as $k | ($on | index($k)) != null) | .value[]] | any(contains("@HIMMEL_TMP@"))' "$REGISTRY" >/dev/null 2>&1; then
        local sock_probe
        # shellcheck source=../lib/himmel-tmp.sh
        . "$HERE/../lib/himmel-tmp.sh" || die 2 "cannot load himmel-tmp.sh"
        tmp_root="$(himmel_tmp_root)" || die 2 "profile '$p': mcpEnv uses @HIMMEL_TMP@ but himmel_tmp_root is not a usable disk-backed path"
        sock_probe="$tmp_root/pw/com.google.Chrome.XXXXXX/SingletonSocket"
        [ "$(printf '%s' "$sock_probe" | LC_ALL=C wc -c | tr -d ' ')" -lt 107 ] \
            || die 2 "profile '$p': the playwright socket path under $tmp_root/pw would pass Chrome's 108-byte limit; set HIMMEL_TMP_ROOT to a shorter folder"
        if [ "$MODE" = "apply" ]; then
            mkdir -p "$tmp_root" || die 2 "cannot create $tmp_root"
            if ! mkdir -m 700 "$tmp_root/pw" 2>/dev/null; then
                [ -d "$tmp_root/pw" ] && [ ! -L "$tmp_root/pw" ] || die 2 "$tmp_root/pw is a symlink or not a directory; refusing to use it as a TMPDIR"
            fi
        else
            [ ! -L "$tmp_root/pw" ] || die 2 "$tmp_root/pw is a symlink; refusing to use it as a TMPDIR"
        fi
    fi
    jq -S --arg p "$p" --arg tmp "$tmp_root" --arg repo "$REPO_ROOT" --slurpfile pp "$PLUGIN_PROFILES" '
        .profiles[$p] as $prof
        | (($pp[0].mcpCatalog // {}) as $cat
           | [($prof.optionalMcpServers // [])[] | select($cat[.] != null and (($cat[.] | tostring) | contains("${") | not)) | {(.): $cat[.]}] | add // {})
          + (($pp[0].mcpCatalog // {}) as $cat
           | [($prof.catalogMcpServers // [])[] | {(.): ($cat[.] | walk(if type == "string" then gsub("\\$\\{HIMMEL_REPO\\}"; $repo) else . end))}] | add // {})
          + ($prof.mcpServers // {})
        | with_entries(.key as $k | if (($prof.mcpEnv // {}) | has($k)) then .value.env = ((.value.env // {}) + ($prof.mcpEnv[$k] | map_values(gsub("@HIMMEL_TMP@"; $tmp)))) else . end)
        | if ($prof | has("mcpServers") or has("optionalMcpServers") or has("catalogMcpServers")) then {mcpServers: .} else empty end' "$REGISTRY" > "$out" || die 2 "cannot build mcp_config.json for '$p'"
}

build_skills_json() {
    jq -R -s -S 'split("\n") | map(select(length > 0) | split("\t"))
        | group_by(.[0]) | map({path: .[0][0], include_only: (map(.[1]) | unique)})
        | {entries: sort_by(.path)}' "$1"
}

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # gnu-ok: BSD fallback on the same line
hooks_present() { jq -e --arg k "$BACKSTOP_KEY" '(.[$k] | type) == "object"' "$1/config/hooks.json" >/dev/null 2>&1; }

BARE_HEX="$(printf '%s' antigravity | sha256_hex)" || die 2 "sha256 failed"
LOGIN_SRC="$AGY_RAW/$BARE_HEX/antigravity-acp/antigravity-oauth-token"
BARE_HOME="$AGY_RAW/$BARE_HEX"
bare_login_present() {
    [ -f "$LOGIN_SRC" ] && [ ! -L "$LOGIN_SRC" ] && [ ! -L "$BARE_HOME" ] && [ ! -L "$BARE_HOME/antigravity-acp" ]
}
login_ok() {
    local dst="$1/antigravity-acp/antigravity-oauth-token"
    [ ! -L "$1/antigravity-acp" ] || return 1
    if [ -L "$dst" ]; then [ "$(readlink "$dst")" = "$LOGIN_SRC" ] && [ -f "$dst" ]
    else [ -f "$dst" ]
    fi
}

share_login() {
    local id="$1" home="$2" acp="$2/antigravity-acp" dst="$2/antigravity-acp/antigravity-oauth-token" lnflags=-s
    if ! bare_login_present; then
        echo "NOLOGIN $id: the bare antigravity home has no usable login (absent, or a symlink); log in there once, then re-run --apply"
        return 0
    fi
    [ ! -L "$acp" ] || die 2 "$acp is a symlink; refusing (no login link written for $id)"
    if [ -L "$dst" ]; then
        if [ "$(readlink "$dst")" = "$LOGIN_SRC" ]; then echo "LOGIN-OK $dst"; return 0; fi
        lnflags=-sfn
    elif [ -f "$dst" ]; then
        echo "LOGIN-KEPT $dst (its own login, not replaced)"
        return 0
    elif [ -e "$dst" ]; then
        die 2 "$dst is not a regular file or a link; refusing"
    fi
    if ! mkdir -p "$acp" || ! chmod 700 "$acp"; then die 2 "cannot create $acp"; fi
    ln $lnflags "$LOGIN_SRC" "$dst" || die 2 "cannot link the login at $dst (a token appeared there; nothing replaced)"
    echo "LOGIN-LINKED $dst -> $LOGIN_SRC"
}

CLI_ACP="${HOME%/}/.gemini/antigravity-acp"
CLI_LOGIN="$CLI_ACP/antigravity-oauth-token"
share_cli_login() {
    if ! bare_login_present; then
        echo "NOLOGIN agy-cli: the bare antigravity home has no usable login; log in there once, then re-run --apply"
        return 0
    fi
    if [ -L "$CLI_LOGIN" ] && [ "$(readlink "$CLI_LOGIN")" = "$LOGIN_SRC" ] && [ -f "$CLI_LOGIN" ]; then
        echo "LOGIN-OK $CLI_LOGIN"
        return 0
    fi
    if [ -f "$CLI_LOGIN" ]; then
        echo "LOGIN-KEPT $CLI_LOGIN (its own login, not replaced)"
        return 0
    fi
    [ ! -L "${HOME%/}/.gemini" ] && [ ! -L "$CLI_ACP" ] || die 2 "$CLI_ACP or its parent is a symlink; refusing (no agy CLI login link written)"
    [ ! -e "$CLI_LOGIN" ] || die 2 "$CLI_LOGIN is not a regular file or a link; refusing"
    if ! mkdir -p "$CLI_ACP" || ! chmod 700 "$CLI_ACP"; then die 2 "cannot create $CLI_ACP"; fi
    if [ -L "$CLI_LOGIN" ]; then
        echo "LOGIN-KEPT $CLI_LOGIN (a link to nothing; remove it and run --apply again)"
        return 0
    fi
    ln -s "$LOGIN_SRC" "$CLI_LOGIN" && [ "$(readlink "$CLI_LOGIN")" = "$LOGIN_SRC" ] || die 2 "cannot link the agy CLI login at $CLI_LOGIN (nothing replaced)"
    echo "LOGIN-LINKED $CLI_LOGIN -> $LOGIN_SRC"
}

login_plan() {
    local dst="$1/antigravity-acp/antigravity-oauth-token"
    if ! bare_login_present; then echo "login: none to share (the bare antigravity home has no login)"
    elif [ -L "$dst" ] && [ "$(readlink "$dst")" = "$LOGIN_SRC" ]; then echo "login: linked to the bare antigravity login"
    elif [ -e "$dst" ] && [ ! -L "$dst" ]; then echo "login: its own (kept)"
    else echo "login: would link to the bare antigravity login ($LOGIN_SRC)"
    fi
}

smoke_line() {
    printf '%s %s: %s\n' "$1" "$2" "$3"
    [ "$1" = PASS ] || SMOKE_RC=1
}

adapter_path() {
    local c="$1" a
    a="${c#exec bash \'}"
    [ "$a" != "$c" ] || return 1
    [ "${a%\' --event PreToolUse}" != "$a" ] || return 1
    a="${a%\' --event PreToolUse}"
    case "$a" in
        *\'*) return 1 ;;
        */antigravity-hook-adapter.sh) printf '%s' "$a" ;;
        *) return 1 ;;
    esac
}

run_smoke() {
    local p id hex home hj cmd adapter hrc payload out dec sk bad="" n=0 d name mc k spec t skipped optional why
    SMOKE_RC=0
    # shellcheck source=../lib/timeout-bin.sh
    . "$HERE/../lib/timeout-bin.sh"
    for p in $SELECTED; do
        id="antigravity_$p"
        hex="$(printf '%s' "$id" | sha256_hex)" || die 2 "sha256 failed"
        home="$AGY_RAW/$hex"
        echo "== $id"
        if [ ! -d "$home" ] || [ -L "$home" ]; then
            smoke_line FAIL home "$home is missing or a symlink (run: bash scripts/t3/antigravity-profiles.sh --apply --profile $p)"
            continue
        fi
        if login_ok "$home"; then
            if [ -L "$home/antigravity-acp/antigravity-oauth-token" ]; then smoke_line PASS login "linked to the bare antigravity login"
            else smoke_line PASS login "the profile has its own login file"; fi
        elif ! bare_login_present; then
            smoke_line FAIL login "no login to reuse: the bare antigravity home has none (log in once on the bare instance, then run --apply --profile $p)"
        else
            smoke_line FAIL login "the profile home has no login link (run --apply --profile $p)"
        fi
        hj="$home/config/hooks.json"
        if ! hooks_present "$home"; then
            smoke_line FAIL hooks "config/hooks.json lacks the $BACKSTOP_KEY key (run --apply --profile $p)"
        else
            cmd="$(jq -r --arg k "$BACKSTOP_KEY" '.[$k].PreToolUse[0].hooks[0].command // empty' "$hj" 2>/dev/null)"
            adapter="$(adapter_path "$cmd")" || adapter=""
            if [ -z "$cmd" ]; then
                smoke_line FAIL hooks "the $BACKSTOP_KEY key has no PreToolUse command"
            elif [ -z "$adapter" ]; then
                smoke_line FAIL hooks "the PreToolUse command is not the himmel backstop (want: exec bash '<path>/antigravity-hook-adapter.sh' --event PreToolUse); not run"
            elif [ "$adapter" != "$ADAPTER" ]; then
                smoke_line FAIL hooks "the PreToolUse command runs $adapter, not this checkout's $ADAPTER; not run (run --apply --profile $p from this checkout)"
            elif [ ! -f "$adapter" ]; then
                smoke_line FAIL hooks "the backstop adapter $adapter is missing"
            else
                payload="$(jq -cn --arg cwd "$REPO_ROOT" --arg art "$home/antigravity-acp/brain/smoke" \
                    --arg path "$home/antigravity-acp/antigravity-oauth-token" \
                    '{hookEventName:"PreToolUse",conversationId:"smoke",cwd:$cwd,artifactDirectoryPath:$art,transcriptPath:($art+"/transcript_full.jsonl"),toolCall:{id:"smoke_1",name:"read_file",args:{Path:$path}}}')"
                out="$(printf '%s' "$payload" | ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 30} bash "$adapter" --event PreToolUse 2>/dev/null)"; hrc=$?
                dec="$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)"
                if [ "$dec" = deny ] && [ "$hrc" -eq 0 ]; then smoke_line PASS hooks "backstop wired; a control read of the login file was denied"
                else smoke_line FAIL hooks "backstop wired but a control read of the login file was not denied (decision: ${dec:-none}, rc $hrc); the hook does not fire"; fi
            fi
        fi
        sk="$home/config/skills.json"
        bad=""; n=0
        if [ ! -f "$sk" ]; then
            smoke_line FAIL skills "config/skills.json is missing (run --apply --profile $p)"
        elif ! jq -e '(.entries | type) == "array"' "$sk" >/dev/null 2>&1; then
            smoke_line FAIL skills "config/skills.json is not {entries:[...]}"
        else
            while IFS="$(printf '\t')" read -r d name; do
                [ -n "$d" ] || continue
                n=$((n+1))
                [ -f "$d/$name/SKILL.md" ] || bad="$bad $d/$name"
            done < <(jq -r '.entries[] | .path as $d | .include_only[]? | [$d, .] | @tsv' "$sk")
            if [ "$n" -eq 0 ]; then smoke_line FAIL skills "skills.json lists no skills"
            elif [ -n "$bad" ]; then smoke_line FAIL skills "$(printf '%s' "$bad" | wc -w | tr -d ' ') of $n skills have no SKILL.md:$bad"
            else smoke_line PASS skills "$n skills visible"; fi
        fi
        mc="$home/config/mcp_config.json"
        build_mcp_json "$p" "$WORK/$p.mcp.json"
        if [ -L "$mc" ]; then
            smoke_line FAIL mcp "config/mcp_config.json is a symlink; replace it with a regular file (--apply does when the registry manages MCP servers)"
        elif [ -s "$WORK/$p.mcp.json" ] && ! cmp -s "$WORK/$p.mcp.json" "$mc" 2>/dev/null; then
            smoke_line FAIL mcp "config/mcp_config.json is missing or differs from the registry's MCP servers (run --apply --profile $p)"
        elif [ -s "$WORK/$p.mcp.json" ] && [ "$(mode_of "$mc")" != 600 ]; then
            smoke_line FAIL mcp "config/mcp_config.json is mode $(mode_of "$mc"), not 600 (run --apply --profile $p)"
        elif [ ! -s "$mc" ]; then
            smoke_line PASS mcp "no MCP servers in the profile home (T3 serves its own t3-code server to each thread)"
        elif ! jq -e '(.mcpServers // {}) | type == "object"' "$mc" >/dev/null 2>&1; then
            smoke_line FAIL mcp "config/mcp_config.json is not valid {mcpServers:{...}}"
        else
            bad=""; n=0; skipped=""
            optional=" $(jq -r --arg p "$p" '.profiles[$p] as $pr | (($pr.optionalMcpServers // []) - (($pr.mcpServers // {}) | keys)) | join(" ")' "$REGISTRY") "
            for k in $(jq -r '(.mcpServers // {}) | keys[]' "$mc"); do
                spec="$(jq -r --arg k "$k" '.mcpServers[$k] | (.command // .serverUrl // .url // "")' "$mc")"
                why=""
                case "$spec" in
                    http://*|https://*)
                        command -v curl >/dev/null 2>&1 && curl -s -o /dev/null --max-time 5 "$spec" || why="$k(unreachable $spec)" ;;
                    '') bad="$bad $k(no command or url)"; continue ;;
                    *) command -v "$spec" >/dev/null 2>&1 || why="$k(command $spec not on PATH)" ;;
                esac
                if [ -z "$why" ]; then n=$((n+1))
                elif case "$optional" in *" $k "*) true ;; *) false ;; esac; then skipped="$skipped $why"
                else bad="$bad $why"; fi
            done
            if [ -n "$bad" ]; then smoke_line FAIL mcp "not reachable:$bad"; else smoke_line PASS mcp "$n MCP servers reachable"; fi
            [ -z "$skipped" ] || printf 'INFO mcp: optional servers not available:%s\n' "$skipped"
        fi
        if jq -e --arg p "$p" '.profiles[$p].t3Entry == false' "$REGISTRY" >/dev/null 2>&1; then
            printf 'INFO instance: %s has no T3 entry (registry)\n' "$id"
            continue
        fi
        t="$T3_HOME/userdata/settings.json"
        if [ -f "$t" ] && jq -e --arg i "$id" '(.providerInstances // {})[$i] | type == "object" and (.enabled != false)' "$t" >/dev/null 2>&1; then
            smoke_line PASS instance "$id is an enabled instance in T3's settings"
        else
            smoke_line FAIL instance "T3's settings has no enabled $id (run himmel-update with the agy_design_profile flag on, or provider-instances.sh --apply)"
        fi
        t="$HOME/.himmel/config.json"
        if [ -f "$t" ] && jq -e --arg i "$id" '(.t3.instance_narrow // null) | type == "array" and index($i) != null' "$t" >/dev/null 2>&1; then
            smoke_line PASS allowlist "$id is in .t3.instance_narrow"
        else
            smoke_line FAIL allowlist "$id is not in .t3.instance_narrow of ~/.himmel/config.json (paste the line himmel-update printed)"
        fi
    done
    echo "== local CLIs (optional, INFO only)"
    smoke_cli pnpm "pnpm" "shadcn and frontend scaffolds in a design thread"
    smoke_cli playwright "playwright" "browser screenshots without npx downloading it each time"
    smoke_cli npx "npx" "the fallback for 'npx playwright' and npx-served MCP servers"
    smoke_cli chromium "chromium chromium-browser google-chrome google-chrome-stable" "the browser playwright drives"
    exit "$SMOKE_RC"
}

smoke_cli() {
    local label="$1" cands="$2" why="$3" c found=""
    for c in $cands; do
        if command -v "$c" >/dev/null 2>&1; then found="$c"; break; fi
    done
    if [ -n "$found" ]; then printf 'INFO cli %s: found (%s)\n' "$label" "$found"
    else printf 'INFO cli %s: not on PATH (optional: %s)\n' "$label" "$why"; fi
}
[ "$MODE" != smoke ] || run_smoke

for p in $SELECTED; do
    resolve_plugins "$p" "$WORK/$p.pairs"
    fence_pairs "$WORK/$p.pairs"
    : > "$WORK/$p.notes"
    keep_listed_links "$WORK/$p.pairs" "$WORK/$p.pairs.links"
    { [ "$MODE" != apply ] && [ "$MODE" != resolve ]; } || link_root_skills "$WORK/$p.pairs.links"
    resolve_pins "$p" "$WORK/$p.pairs" "$WORK/$p.notes"
    resolve_root_pins "$p" "$WORK/$p.pairs" "$WORK/$p.notes"
    { [ "$MODE" != apply ] && [ "$MODE" != resolve ]; } || link_root_skills "$WORK/$p.pairs.links"
    resolve_locals "$p" "$WORK/$p.pairs"
    fence_pairs "$WORK/$p.pairs"
    if [ "$MODE" = resolve ]; then
        missing="$(jq -r --arg p "$p" '(.profiles[$p].skillAllow // [])[]' "$REGISTRY" | awk -F'\t' 'FILENAME == ARGV[1] { have[$2] = 1; next } !($0 in have)' "$WORK/$p.pairs" - | tr '\n' ' ')"
        [ -z "$missing" ] || die 2 "profile '$p': skillAllow names with no skill on disk: $missing(install the plugin that carries each, or pin it in pinnedSkills or rootPinnedSkills)"
        cat "$WORK/$p.notes" >&2
        cat "$WORK/$p.pairs"
        exit 0
    fi
    build_skills_json "$WORK/$p.pairs" > "$WORK/$p.skills.json" || die 2 "cannot build skills.json for '$p'"
    build_mcp_json "$p" "$WORK/$p.mcp.json"
    if { [ "$p" = worker ] || [ "$p" = chief ]; } && ! jq -e --arg p "$p" --slurpfile reg "$REGISTRY" --rawfile admitted "$WORK/$p.pairs.allowed" '
        [.entries[].include_only[]] as $actual
        | ($reg[0].profiles[$p] | .skillAllow + [.localSkills[]?.include[]]) as $wanted
        | ($admitted | split("\n") | map(split("\t")[1])) as $via
        | $wanted - $actual == [] and $actual - $wanted - $via == []
          and ($wanted | length <= 22 and length == (unique | length))
          and ($actual | length > 0 and length == (unique | length))' "$WORK/$p.skills.json" >/dev/null; then
        [ "$MODE" != apply ] || die 2 "worker operational skills are missing, duplicated or exceed the ceiling"
        printf '%s\n' "worker operational skills are missing, duplicated or exceed the ceiling" > "$WORK/$p.incomplete"
    fi
done

RC=0
for p in $SELECTED; do
    id="antigravity_$p"
    hex="$(printf '%s' "$id" | sha256_hex)" || die 2 "sha256 failed"
    home="$AGY_RAW/$hex"
    cur="$home/config/skills.json"
    new="$WORK/$p.skills.json"
    case "$MODE" in
        dry-run)
            hooks=absent; hooks_present "$home" && hooks=present
            printf '== %s\nhome: %s\nhooks: backstop %s\n' "$id" "$home" "$hooks"
            cat "$WORK/$p.notes"
            plan_root_links "$WORK/$p.pairs.links"
            login_plan "$home"
            printf 'skills.json (%s):\n' "$cur"
            cat "$new"
            if [ -s "$WORK/$p.mcp.json" ]; then
                printf 'mcp_config.json (%s):\n' "$home/config/mcp_config.json"
                cat "$WORK/$p.mcp.json"
            fi
            ;;
        check)
            why=""
            [ -d "$home" ] || why="$why; home missing"
            if [ -L "$home" ] || [ -L "$home/config" ]; then why="$why; home or its config dir is a symlink"; fi
            hooks_present "$home" || why="$why; hooks.json lacks $BACKSTOP_KEY"
            [ -s "$WORK/$p.notes" ] && why="$why; pinned checkout not fetched"
            [ -z "$(plan_root_links "$WORK/$p.pairs.links")" ] || why="$why; root skill link missing or stale (run --apply)"
            if [ -s "$WORK/$p.incomplete" ]; then why="$why; $(cat "$WORK/$p.incomplete")"; fi
            if bare_login_present && ! login_ok "$home"; then
                why="$why; login not shared (run --apply to link the bare antigravity login)"
            fi
            if [ ! -f "$cur" ] || [ -L "$cur" ]; then
                why="$why; skills.json is not a regular file"
            elif ! cmp -s "$new" "$cur"; then
                why="$why; skills.json differs from what apply would write"
            elif [ "$(mode_of "$cur")" != 600 ]; then
                why="$why; skills.json mode is not 600"
            fi
            if [ -s "$WORK/$p.mcp.json" ]; then
                mcur="$home/config/mcp_config.json"
                if [ ! -f "$mcur" ] || [ -L "$mcur" ]; then
                    why="$why; mcp_config.json is not a regular file"
                elif ! cmp -s "$WORK/$p.mcp.json" "$mcur"; then
                    why="$why; mcp_config.json differs from what apply would write"
                elif [ "$(mode_of "$mcur")" != 600 ]; then
                    why="$why; mcp_config.json mode is not 600"
                fi
            fi
            if [ -z "$why" ]; then echo "OK $id"; else echo "NOT OK $id${why}"; RC=1; fi
            ;;
        apply)
            [ ! -L "$home" ] && [ ! -L "$home/config" ] || die 2 "$home or its config dir is a symlink; refusing"
            if ! mkdir -p "$home" || ! chmod 700 "$home"; then die 2 "cannot create $home"; fi
            "$BACKSTOP" --home "$home" > "$WORK/backstop.out" 2>&1 || { cat "$WORK/backstop.out" >&2; die 2 "backstop installer failed; skills.json not written for $id"; }
            hooks_present "$home" || die 2 "$home/config/hooks.json has no $BACKSTOP_KEY after the backstop ran; skills.json not written for $id"
            share_login "$id" "$home"
            if [ -s "$WORK/$p.mcp.json" ]; then
                mcur="$home/config/mcp_config.json"
                if [ -f "$mcur" ] && [ ! -L "$mcur" ] && cmp -s "$WORK/$p.mcp.json" "$mcur" && [ "$(mode_of "$mcur")" = 600 ]; then
                    echo "UNCHANGED $mcur"
                else
                    atomic_write "$mcur" < "$WORK/$p.mcp.json" || die 2 "cannot write $mcur"
                    echo "WROTE $mcur"
                fi
            fi
            if [ -f "$cur" ] && [ ! -L "$cur" ] && cmp -s "$new" "$cur" && [ "$(mode_of "$cur")" = 600 ]; then
                echo "UNCHANGED $cur"
            else
                atomic_write "$cur" < "$new" || die 2 "cannot write $cur"
                echo "WROTE $cur"
            fi
            ;;
    esac
done
[ "$MODE" != apply ] || share_cli_login
exit "$RC"

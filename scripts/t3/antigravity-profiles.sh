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
CACHE_ROOT="${HIMMEL_AGY_SKILL_CACHE:-$HOME/.himmel/cache/agy-skills}"
T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
INSTALLED_PLUGINS="$HOME/.claude/plugins/installed_plugins.json"
KNOWN_MARKETPLACES="$HOME/.claude/plugins/known_marketplaces.json"
BACKSTOP_KEY="himmel-antigravity-backstop"
SPEC_NORM='if type == "string" then [.] elif type == "array" then map(select(type == "string")) else empty end'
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

install_path() {
    jq -r --arg id "$1" '(.plugins[$id] // []) as $e
        | (($e | map(select(.scope == "user")) | first) // ($e | first) // {}) | .installPath // empty' "$INSTALLED_PLUGINS"
}

skill_specs() {
    local id="$1" ip="$2" name mkt spec="" mloc mf
    name="${id%%@*}"; mkt="${id#*@}"
    if [ -f "$ip/.claude-plugin/plugin.json" ]; then
        spec="$(jq -c "(.skills // empty) | $SPEC_NORM" "$ip/.claude-plugin/plugin.json")" || die 2 "malformed JSON: $ip/.claude-plugin/plugin.json"
    fi
    if [ -z "$spec" ] && [ -f "$KNOWN_MARKETPLACES" ]; then
        mloc="$(jq -r --arg m "$mkt" '.[$m].installLocation // empty' "$KNOWN_MARKETPLACES")" || die 2 "malformed JSON: $KNOWN_MARKETPLACES"
        mf="$mloc/.claude-plugin/marketplace.json"
        if [ -n "$mloc" ] && [ -f "$mf" ]; then
            spec="$(jq -c --arg n "$name" "[.plugins[]? | select(.name == \$n)] | first | (.skills // empty) | $SPEC_NORM" "$mf")" || die 2 "malformed JSON: $mf"
        fi
    fi
    [ -n "$spec" ] || spec='["./skills"]'
    printf '%s' "$spec" | jq -r '.[]'
}

skill_md_name() {
    awk '
        { sub(/\r$/, "") }
        NR == 1 { if ($0 != "---") exit; next }
        $0 == "---" { exit }
        /^name:/ { v = substr($0, 6); sub(/[ \t]+#.*$/, "", v); gsub(/^[ \t]+|[ \t]+$/, "", v); gsub(/^["\047]|["\047]$/, "", v); print v; exit }' "$1"
}

valid_skill_name() {
    case "$1" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

stage_root_skill() {
    local out="$1" id="$2" dc="$3" sname
    sname="$(skill_md_name "$dc/SKILL.md")"
    valid_skill_name "$sname" || sname="${id%%@*}"
    case "$id" in *[!A-Za-z0-9._@-]*) sname="" ;; esac
    if ! valid_skill_name "$sname"; then
        echo "antigravity-profiles: skip root skill of '$id': no usable skill name" >&2
        return 0
    fi
    if [ "$sname" = "$(basename "$dc")" ]; then
        printf '%s\t%s\n' "$(dirname "$dc")" "$sname" >> "$out"
        return 0
    fi
    fence_check "$dc"
    printf '%s\t%s\n' "$CACHE_ROOT/plugin-roots/$id" "$sname" >> "$out"
    printf '%s\t%s\n' "$dc" "$CACHE_ROOT/plugin-roots/$id/$sname" >> "$out.links"
}

add_skill_dirs() {
    local out="$1" spec="$2" ip="$3" id="$4" rel d dc ipc c
    case "$spec" in /*) return 0 ;; esac
    rel="${spec#./}"; [ "$rel" = "." ] && rel=""; rel="${rel%/}"
    case "/$rel/" in */../*) echo "antigravity-profiles: skip skill path '$spec': outside the plugin" >&2; return 0 ;; esac
    d="$ip"; [ -z "$rel" ] || d="$ip/$rel"
    [ -d "$d" ] || return 0
    dc="$(cd -P "$d" && pwd -P)" || return 0
    if [ -f "$dc/SKILL.md" ]; then
        ipc="$(cd -P "$ip" && pwd -P)" || return 0
        if [ "$dc" = "$ipc" ]; then
            stage_root_skill "$out" "$id" "$dc"
        else
            printf '%s\t%s\n' "$(dirname "$dc")" "$(basename "$dc")" >> "$out"
        fi
        return 0
    fi
    for c in "$dc"/*; do
        [ -d "$c" ] && [ -f "$c/SKILL.md" ] || continue
        printf '%s\t%s\n' "$dc" "$(basename "$c")" >> "$out"
    done
}

link_state() {
    [ -L "$2" ] && [ "$(readlink "$2")" = "$1" ] && [ -f "$2/SKILL.md" ]
}

plan_root_links() {
    local links="$1" target link
    [ -s "$links" ] || return 0
    while IFS="$(printf '\t')" read -r target link; do
        [ -n "$link" ] || continue
        link_state "$target" "$link" || printf 'would link %s -> %s\n' "$link" "$target"
    done < "$links"  # read-sink-ok: the caller's own scratch links file under $WORK
}

keep_listed_links() {
    local pairs="$1" links="$2" target link
    : > "$links.kept"
    [ -s "$links" ] || { mv "$links.kept" "$links"; return 0; }
    while IFS="$(printf '\t')" read -r target link; do
        [ -n "$link" ] || continue
        if grep -qxF -- "$(dirname "$link")$(printf '\t')$(basename "$link")" "$pairs"; then
            printf '%s\t%s\n' "$target" "$link" >> "$links.kept"
        fi
    done < "$links"  # read-sink-ok: the caller's own scratch links file under $WORK
    mv "$links.kept" "$links"
}

link_root_skills() {
    local links="$1" target link dir root="$CACHE_ROOT/plugin-roots"
    [ -s "$links" ] || return 0
    while IFS="$(printf '\t')" read -r target link; do
        [ -n "$link" ] || continue
        link_state "$target" "$link" && continue
        dir="$(dirname "$link")"
        [ ! -L "$root" ] && [ ! -L "$dir" ] || die 2 "$dir is a symlink; refusing"
        mkdir -p "$dir" || die 2 "cannot create $dir"
        if [ -e "$link" ] && [ ! -L "$link" ]; then die 2 "$link is not a symlink; refusing to replace it"; fi
        ln -sfn "$target" "$link" || die 2 "cannot link $link"
    done < "$links"  # read-sink-ok: the caller's own scratch links file under $WORK
}

resolve_plugins() {
    local p="$1" out="$2" froms f ids id ip spec ex
    froms="$(jq -c --arg p "$p" '.profiles[$p].fromProfiles // []' "$REGISTRY")" || die 2 "malformed fromProfiles for '$p'"
    for f in $(printf '%s' "$froms" | jq -r '.[]'); do
        jq -e --arg f "$f" '.profiles | has($f)' "$PLUGIN_PROFILES" >/dev/null 2>&1 || die 2 "profile '$p': unknown fromProfile '$f' (not in $PLUGIN_PROFILES)"
    done
    ex="$(jq -c --arg p "$p" '.profiles[$p] | if has("excludePlugins") then .excludePlugins else [] end' "$REGISTRY")" || die 2 "malformed excludePlugins for '$p'"
    printf '%s' "$ex" | jq -e 'type == "array" and all(.[]; type == "string")' >/dev/null 2>&1 || die 2 "profile '$p': excludePlugins must be a list of plugin ids"
    ids="$(jq -r --arg p "$p" --argjson froms "$froms" --argjson ex "$ex" '. as $d | [$froms[] as $f |
        if $p == "worker" or $p == "chief" then (($d.base // []) - ($d.profiles[$f].drop // [])) + ($d.profiles[$f].enable // []) + ($d.floor // [])
        else $d.profiles[$f].enable // [] end] | add // []
        | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)
        | map(select(. as $i | $ex | index($i) | not)) | .[]' "$PLUGIN_PROFILES")" || die 2 "malformed plugin profiles: $PLUGIN_PROFILES"
    : > "$out"; : > "$out.links"
    for id in $ids; do
        ip=""
        if [ -f "$INSTALLED_PLUGINS" ]; then
            ip="$(install_path "$id")" || die 2 "malformed JSON: $INSTALLED_PLUGINS"
        fi
        case "$ip" in /*) ;; *) ip="" ;; esac
        if [ -z "$ip" ]; then echo "antigravity-profiles: skip plugin '$id': not installed" >&2; continue; fi
        if [ ! -d "$ip" ]; then echo "antigravity-profiles: skip plugin '$id': install path missing: $ip" >&2; continue; fi
        skill_specs "$id" "$ip" > "$WORK/specs"
        while IFS= read -r spec; do
            add_skill_dirs "$out" "$spec" "$ip" "$id"
        done < "$WORK/specs"
    done
    filter_skills "$p" "$out"
}

name_list() {
    local p="$1" key="$2"
    jq -e --arg p "$p" --arg k "$key" '.profiles[$p] | if has($k) then (.[$k] | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))) else true end' "$REGISTRY" >/dev/null 2>&1 \
        || die 2 "profile '$p': $key must be a list of skill names made of letters, digits, . _ -"
    jq -r --arg p "$p" --arg k "$key" '.profiles[$p][$k] // [] | .[]' "$REGISTRY"
}

warn_unmatched() {
    awk -F'\t' -v p="$1" -v k="$2" 'FILENAME == ARGV[1] { want[++c] = $0; next } { have[$2] = 1 } END { for (i = 1; i <= c; i++) if (!(want[i] in have)) printf "antigravity-profiles: profile %c%s%c: %s name %c%s%c matched no skill\n", 39, p, 39, k, 39, want[i], 39 > "/dev/stderr" }' "${4:-$WORK/skill-names}" "$3"
}

filter_skills() {
    local p="$1" out="$2"
    : > "$WORK/skill-names"
    if jq -e --arg p "$p" '.profiles[$p] | has("skillAllow")' "$REGISTRY" >/dev/null 2>&1; then
        name_list "$p" skillAllow > "$WORK/skill-names"
        jq -r --arg p "$p" '[(.profiles[$p].rootPinnedSkills // [])[].name, ((.profiles[$p].pinnedSkills // [])[] | (.include // [])[])] | .[]' "$REGISTRY" > "$WORK/pin-names" || die 2 "profile '$p': malformed pinned skills"
        grep -vxFf "$WORK/pin-names" "$WORK/skill-names" > "$WORK/skill-names.warn" || true
        warn_unmatched "$p" skillAllow "$out" "$WORK/skill-names.warn"
        awk -F'\t' 'FILENAME == ARGV[1] { keep[$0] = 1; next } ($2 in keep)' "$WORK/skill-names" "$out" > "$WORK/skill-filtered" || die 2 "profile '$p': skillAllow filter failed"
        cat "$WORK/skill-filtered" > "$out"
    fi
    name_list "$p" excludeSkills > "$WORK/skill-names"
    warn_unmatched "$p" excludeSkills "$out"
    awk -F'\t' 'FILENAME == ARGV[1] { drop[$0] = 1; next } !($2 in drop)' "$WORK/skill-names" "$out" > "$WORK/skill-filtered" || die 2 "profile '$p': excludeSkills filter failed"
    cat "$WORK/skill-filtered" > "$out"
}

resolve_locals() {
    local p="$1" out="$2" US row rpath names dir name n i=0
    US="$(printf '\037')"
    jq -e --arg p "$p" '.profiles[$p] | if has("localSkills") then (.localSkills | type == "array" and all(.[]; type == "object" and (.path | type == "string") and (.include | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))))) else true end' "$REGISTRY" >/dev/null 2>&1 \
        || die 2 "profile '$p': localSkills must be a list of {path, include:[names]}"
    n="$(jq -r --arg p "$p" '(.profiles[$p].localSkills // []) | length' "$REGISTRY")" || die 2 "malformed localSkills for '$p'"
    while [ "$i" -lt "$n" ]; do
        row="$(jq -r --arg p "$p" --argjson i "$i" '.profiles[$p].localSkills[$i] | [.path, (.include | join(","))] | join("\u001f")' "$REGISTRY")" || die 2 "malformed localSkills[$i] for '$p'"
        i=$((i+1))
        IFS="$US" read -r rpath names <<EOF
$row
EOF
        case "$rpath" in ''|/*|.|..|*/../*|../*|*/..) die 2 "profile '$p': localSkills path must be a relative path inside the repo without '..': $rpath" ;; esac
        dir="$REPO_ROOT/$rpath"
        [ -d "$dir" ] || die 2 "profile '$p': localSkills path is not a directory: $dir"
        dir="$(cd -P "$dir" && pwd -P)" || die 2 "cannot resolve $dir"
        case "$dir" in "$REPO_ROOT"/*) ;; *) die 2 "profile '$p': localSkills path resolves outside the repo: $dir" ;; esac
        for name in $(printf '%s' "$names" | tr ',' ' '); do
            case "$name" in ''|.|..|*[!A-Za-z0-9._-]*) die 2 "profile '$p': bad local skill name '$name'" ;; esac
            [ -f "$dir/$name/SKILL.md" ] || die 2 "profile '$p': local skill '$name' has no SKILL.md under $dir"
            [ ! -L "$dir/$name" ] && [ ! -L "$dir/$name/SKILL.md" ] || die 2 "profile '$p': local skill '$name' must not be a symlink"
            printf '%s\t%s\n' "$dir" "$name" >> "$out"
        done
    done
}

pin_git() {
    local dir="$1"; shift
    env -u GIT_COMMON_DIR -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS \
        GIT_CEILING_DIRECTORIES="$dir" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
        git --git-dir="$dir/.git" --work-tree="$dir" -c core.fsmonitor=false -c core.hooksPath=/dev/null -c diff.ignoreSubmodules=all "$@"
}

pin_config_check() {
    local dir="$1" keys key attrs p staged
    [ -d "$dir/.git" ] && [ ! -L "$dir/.git" ] || die 2 "pinned checkout $dir has no plain .git directory"
    for p in commondir config.worktree; do
        if [ -e "$dir/.git/$p" ] || [ -L "$dir/.git/$p" ]; then die 2 "pinned checkout $dir carries .git/$p; refusing to run git there"; fi
    done
    [ -f "$dir/.git/HEAD" ] && [ ! -L "$dir/.git/HEAD" ] || die 2 "pinned checkout $dir has no plain .git/HEAD"
    [ -f "$dir/.git/config" ] && [ ! -L "$dir/.git/config" ] || die 2 "pinned checkout $dir has no plain .git/config"
    for p in objects refs; do
        [ -d "$dir/.git/$p" ] && [ ! -L "$dir/.git/$p" ] || die 2 "pinned checkout $dir has no plain .git/$p directory"
    done
    if [ -L "$dir/.git/info" ]; then die 2 "pinned checkout $dir has a symlinked .git/info"; fi
    keys="$(GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git config --file "$dir/.git/config" --list --name-only 2>/dev/null)" || die 2 "cannot read the config of pinned checkout $dir"
    while IFS= read -r key; do
        case "$key" in
            ''|core.repositoryformatversion|core.filemode|core.bare|core.logallrefupdates|core.ignorecase|core.precomposeunicode|core.symlinks) ;;
            remote.*.url|remote.*.fetch|branch.*) ;;
            *) die 2 "pinned checkout $dir carries local git config $key; refusing to run git there" ;;
        esac
    done <<EOF
$keys
EOF
    attrs="$dir/.git/info/attributes"
    if [ -e "$attrs" ] || [ -L "$attrs" ]; then
        [ -f "$attrs" ] && [ ! -L "$attrs" ] && [ ! -s "$attrs" ] || die 2 "pinned checkout $dir carries .git/info/attributes; refusing to run git there"
    fi
    if [ -e "$dir/.gitmodules" ] || [ -L "$dir/.gitmodules" ]; then die 2 "pinned checkout $dir carries .gitmodules; refusing to run git there"; fi
    staged="$(pin_git "$dir" ls-files --stage 2>/dev/null)" || die 2 "cannot read the state of pinned checkout $dir"
    case "$staged" in
        "160000 "*|*"
160000 "*) die 2 "pinned checkout $dir carries a submodule entry; refusing to run git there" ;;
    esac
}

fetch_pin() {
    local repo="$1" commit="$2" dir="$3" tmp
    mkdir -p "$CACHE_ROOT" || die 2 "cannot create $CACHE_ROOT"
    # prim-ok: sibling of the cache dir so the rename into place stays on one filesystem
    tmp="$(mktemp -d "$CACHE_ROOT/.fetch.XXXXXX")" || die 2 "cannot create a temp dir in $CACHE_ROOT"
    if ! { git -C "$tmp" init -q && GIT_TERMINAL_PROMPT=0 git -C "$tmp" fetch -q --depth 1 "$repo" "$commit" && git -C "$tmp" checkout -q FETCH_HEAD; } >"$WORK/git.out" 2>&1; then
        cat "$WORK/git.out" >&2
        rm -rf "$tmp"
        die 2 "cannot fetch $repo@$commit"
    fi
    if [ -e "$dir" ]; then
        rm -rf "$tmp"
    else
        # prim-ok: rename of a private temp checkout into a path that does not exist yet
        mv "$tmp" "$dir" || { rm -rf "$tmp"; die 2 "cannot move the fetched checkout into $dir"; }
    fi
}

resolve_pins() {
    local p="$1" out="$2" notes="$3" US row repo commit rpath names dir name n
    US="$(printf '\037')"
    n="$(jq -r --arg p "$p" '(.profiles[$p].pinnedSkills // []) | length' "$REGISTRY")" || die 2 "malformed pinnedSkills for '$p'"
    local i=0
    while [ "$i" -lt "$n" ]; do
        row="$(jq -r --arg p "$p" --argjson i "$i" '.profiles[$p].pinnedSkills[$i]
            | [.repo, .commit, .path, (.include | join(","))] | join("\u001f")' "$REGISTRY")" || die 2 "malformed pinnedSkills[$i] for '$p'"
        IFS="$US" read -r repo commit rpath names <<EOF
$row
EOF
        i=$((i+1))
        [ -n "$repo" ] && [ -n "$rpath" ] && [ -n "$names" ] || die 2 "profile '$p': pinnedSkills[$((i-1))] needs repo, commit, path and include"
        printf '%s' "$commit" | grep -Eq '^[0-9a-f]{40}$' || die 2 "profile '$p': pin commit must be a full 40-hex sha: $commit"
        case "/$rpath/" in */../*|//*) die 2 "profile '$p': pin path must be relative without '..': $rpath" ;; esac
        dir="$CACHE_ROOT/$(basename "$repo" .git)@$commit"
        fence_check "$dir"
        if [ ! -d "$dir" ]; then
            if [ "$MODE" = apply ]; then
                fetch_pin "$repo" "$commit" "$dir"
            else
                printf 'would fetch %s@%s -> %s\n' "$repo" "$commit" "$dir" >> "$notes"
                for name in $(printf '%s' "$names" | tr ',' ' '); do
                    printf '%s\t%s\n' "$dir/$rpath" "$name" >> "$out"
                done
                continue
            fi
        fi
        pin_config_check "$dir"
        [ "$(pin_git "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] || die 2 "pinned checkout $dir is not at $commit"
        pin_state="$(pin_git "$dir" --no-optional-locks status --ignore-submodules=all --porcelain 2>/dev/null)" || die 2 "cannot read the state of pinned checkout $dir"
        [ -z "$pin_state" ] || die 2 "pinned checkout $dir has local changes"
        for name in $(printf '%s' "$names" | tr ',' ' '); do
            case "$name" in ''|*[!A-Za-z0-9._-]*) die 2 "profile '$p': bad pinned skill name '$name'" ;; esac
            [ -f "$dir/$rpath/$name/SKILL.md" ] || die 2 "pinned skill '$name' has no SKILL.md under $dir/$rpath"
            printf '%s\t%s\n' "$(cd -P "$dir/$rpath" && pwd -P)" "$name" >> "$out"
        done
    done
}

resolve_root_pins() {
    local p="$1" out="$2" notes="$3" US row repo commit name dir n pin_state i=0
    US="$(printf '\037')"
    jq -e --arg p "$p" '.profiles[$p] | if has("rootPinnedSkills") then (.rootPinnedSkills | type == "array" and all(.[]; type == "object" and (.repo | type == "string" and length > 0) and (.commit | type == "string") and (.name | type == "string" and test("^[A-Za-z0-9._-]+$")))) else true end' "$REGISTRY" >/dev/null 2>&1 \
        || die 2 "profile '$p': rootPinnedSkills must be a list of {repo, commit, name}"
    n="$(jq -r --arg p "$p" '(.profiles[$p].rootPinnedSkills // []) | length' "$REGISTRY")" || die 2 "malformed rootPinnedSkills for '$p'"
    while [ "$i" -lt "$n" ]; do
        row="$(jq -r --arg p "$p" --argjson i "$i" '.profiles[$p].rootPinnedSkills[$i] | [.repo, .commit, .name] | join("\u001f")' "$REGISTRY")" || die 2 "malformed rootPinnedSkills[$i] for '$p'"
        i=$((i+1))
        IFS="$US" read -r repo commit name <<EOF
$row
EOF
        printf '%s' "$commit" | grep -Eq '^[0-9a-f]{40}$' || die 2 "profile '$p': pin commit must be a full 40-hex sha: $commit"
        dir="$CACHE_ROOT/$(basename "$repo" .git)@$commit"
        fence_check "$dir"
        if [ ! -d "$dir" ]; then
            if [ "$MODE" = apply ]; then
                fetch_pin "$repo" "$commit" "$dir"
            else
                printf 'would fetch %s@%s -> %s\n' "$repo" "$commit" "$dir" >> "$notes"
                pin_root_pair "$out" "$dir" "$name"
                continue
            fi
        fi
        pin_config_check "$dir"
        [ "$(pin_git "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] || die 2 "pinned checkout $dir is not at $commit"
        pin_state="$(pin_git "$dir" --no-optional-locks status --ignore-submodules=all --porcelain 2>/dev/null)" || die 2 "cannot read the state of pinned checkout $dir"
        [ -z "$pin_state" ] || die 2 "pinned checkout $dir has local changes"
        [ -f "$dir/SKILL.md" ] && [ ! -L "$dir/SKILL.md" ] || die 2 "root-skill pin '$name' has no SKILL.md at the top of $dir"
        [ "$(skill_md_name "$dir/SKILL.md")" = "$name" ] || die 2 "root-skill pin '$name': the name in $dir/SKILL.md is not '$name'"
        pin_root_pair "$out" "$dir" "$name"
    done
}

pin_root_pair() {
    local out="$1" dir="$2" name="$3" id
    id="$(basename "$dir")"
    printf '%s\t%s\n' "$CACHE_ROOT/plugin-roots/$id" "$name" >> "$out"
    printf '%s\t%s\n' "$dir" "$CACHE_ROOT/plugin-roots/$id/$name" >> "$out.links"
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
    ln -sfn "$LOGIN_SRC" "$CLI_LOGIN" || die 2 "cannot link the agy CLI login at $CLI_LOGIN"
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
    if { [ "$p" = worker ] || [ "$p" = chief ]; } && ! jq -e --arg p "$p" --slurpfile reg "$REGISTRY" '
        [.entries[].include_only[]] | sort as $actual
        | ($reg[0].profiles[$p] | (.skillAllow + [.localSkills[]?.include[]]) | sort) as $wanted
        | $actual == $wanted and ($actual | length > 0 and length <= 22 and length == (unique | length))' "$WORK/$p.skills.json" >/dev/null; then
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
            "$BACKSTOP" > "$WORK/backstop.out" 2>&1 || { cat "$WORK/backstop.out" >&2; die 2 "backstop installer failed; skills.json not written for $id"; }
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

#!/usr/bin/env bash
# Usage: codex-profiles.sh [--dry-run | --apply | --remove | --check | --smoke | --list | --purposes | --instance <p>] [--profile <p>]...
#        codex-profiles.sh --check --each <folder> [--profile <p>]...   every profile for itself, in one run; writes <p>.rc, .out and .err there
# Platform: POSIX bash 3.2+, jq, git, Python 3 with tomllib or tomli.
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "codex-profiles.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/codex/codex-profiles.sh || exit 96
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
REGISTRY="${T3_CP_REGISTRY:-$HERE/codex-profiles.json}"
AGY="${T3_CP_AGY_PROFILES:-$REPO_ROOT/scripts/t3/antigravity-profiles.sh}"
PROFILE_ROOT="${HIMMEL_CODEX_PROFILE_ROOT:-$HOME/.himmel/codex-profiles}"
BASE_HOME="${CODEX_HOME:-$HOME/.codex}"
T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
CONFIG="$HERE/profile-config.py"
SKILL_DIFF_SKIP=(-x .in_use)
die() { echo "codex-profiles: $2" >&2; exit "$1"; }

MODE=""
SELECTED=""
PROFILE_OPTION=no
EACH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run|--apply|--remove|--check|--smoke|--list|--purposes)
            [ -z "$MODE" ] || [ "$MODE" = "${1#--}" ] || die 2 "only one of --dry-run, --apply, --remove, --check, --smoke, --list, --purposes, --instance"
            MODE="${1#--}"; shift ;;
        --instance)
            [ -z "$MODE" ] || [ "$MODE" = instance ] || die 2 "only one of --dry-run, --apply, --remove, --check, --smoke, --list, --instance"
            [ $# -ge 2 ] || die 2 "--instance needs a profile name"
            MODE=instance; SELECTED="$SELECTED $2"; shift 2 ;;
        --each) [ $# -ge 2 ] && [ -n "$2" ] || die 2 "--each needs a folder"; EACH="$2"; shift 2 ;;
        --profile) PROFILE_OPTION=yes; [ $# -ge 2 ] || die 2 "--profile needs a name"; SELECTED="$SELECTED $2"; shift 2 ;;
        *) die 2 "usage: codex-profiles.sh [--dry-run | --apply | --remove | --check | --smoke | --list | --purposes | --instance <p>] [--profile <name>]... (got '$1')" ;;
    esac
done
MODE="${MODE:-dry-run}"
[ -z "$EACH" ] || [ "$MODE" = check ] || die 2 "--each goes with --check"
[ -z "$EACH" ] || [ -d "$EACH" ] || die 2 "--each needs a folder that exists: $EACH"

command -v jq >/dev/null 2>&1 || die 2 "jq is required"
[ -f "$REGISTRY" ] || die 2 "registry not found: $REGISTRY"
DENIED="$(jq -er '.deniedRoles | select(type == "array" and length > 0 and all(.[]; type == "string" and test("^[a-z0-9-]+$"))) | join("|")' "$REPO_ROOT/scripts/t3/antigravity-profiles.json")" || die 2 "cannot load denied roles"
jq -e --arg q "'" --arg re "^($DENIED|chief|chief_relay|maintainer-[a-z0-9.-]+)(_relay)?\$" '
    (.profiles | type) == "object"
    and (.profiles | to_entries | all(.[];
        (.key | test("^[A-Za-z0-9_-][A-Za-z0-9._-]*$")) and (.key | test("^(relay|.*_relay)$") | not) and (.key | test($re; "i") | not)
        and (.value | type == "object")
        and (if (.value | has("fromAgy")) then (.value | (has("fromProfiles") | not))
             and (.value.fromAgy | type == "string" and test("^[A-Za-z0-9._-]+$"))
             else (.value.fromProfiles | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))
             and (.value.resolve == "role" or .value.resolve == "addon") end)
        and ((.value | has("generated") | not) or (.value.generated | type == "boolean"))
        and ((.value.skillAllow // []) | type == "array" and all(.[]; type == "string"))
        and ((.value.allowPluginSkills // []) | type == "array" and all(.[]; type == "string"))
        and ((.value | has("sandbox") | not) or .value.sandbox == "read-only")
        and ((.value | has("purpose") | not) or (.value.purpose | type == "string" and (gsub("^\\s+|\\s+$"; "") | length > 0) and length <= 140 and (test("[\u0000-\u001f\u007f|]") | not)))
        and ((.value | has("uiProfile") | not) or (.value.uiProfile | type == "boolean"))
        and ((.value.dropSkills // []) | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))
        and ((.value.requireSkills // []) | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))
        and ((.value | has("expectedSkills") | not) or (.value.expectedSkills | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"))))
        and ((.value.localSkills // []) | type == "array" and all(.[]; type == "object" and (.path | type == "string")
            and (.include | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))))
        and ((.value.mcpServers // {}) | type == "object" and all(to_entries[];
            (.key | test("^[A-Za-z_][A-Za-z0-9_-]*$")) and (.value | type == "object")
            and ((.value | has("url")) != (.value | has("command")))
            and ([(.value | to_entries[] | select(.key == "url" or .key == "command") | .value), (.value.args // [])[]] | all(.[];type == "string" and (test("[\\n\\\\]") | not) and (contains($q) | not)))
            and ((.value.args // []) | type == "array"))))) ' "$REGISTRY" >/dev/null 2>&1 \
    || die 2 "malformed registry (profiles need fromAgy, or fromProfiles with resolve role or addon; sandbox is read-only only; names are letters, digits, . _ -, never relay or a denied role; MCP servers carry url or command): $REGISTRY"
ALL="$(jq -r '.profiles | keys_unsorted[]' "$REGISTRY")" || die 2 "cannot list registry profiles"

if [ "$MODE" = list ]; then
    [ -z "$SELECTED" ] || die 2 "--list takes no --profile"
    printf '%s\n' "$ALL"
    exit 0
fi

if [ "$MODE" = purposes ]; then
    [ -z "$SELECTED" ] || die 2 "--purposes takes no --profile"
    jq -c '[.profiles | to_entries[] | select(.value.purpose != null) | {key: .key, value: .value.purpose}] | from_entries' "$REGISTRY" || die 2 "cannot list profile purposes"
    exit 0
fi

if [ "$MODE" = instance ]; then
    [ "$(printf '%s' "$SELECTED" | wc -w | tr -d ' ')" -eq 1 ] || die 2 "--instance needs exactly one profile"
elif [ -z "$SELECTED" ]; then
    SELECTED="$ALL"
fi
SELECTED="$(printf '%s\n' "$SELECTED" | tr ' ' '\n' | awk 'NF && !seen[$0]++')"
for p in $SELECTED; do
    printf '%s\n' "$ALL" | grep -qxF -- "$p" || die 2 "no profile '$p' in $REGISTRY"
done
BASE_HOME="$(python3 -I -c '
import os, sys
path = os.path.join(*sys.argv[1:])
while path != "/" and path.endswith(("/", "/.")):
    path = path[:-1]
parent, name = os.path.split(path)
if name == "..":
    parent, name = path, ""
known = parent
while not os.path.lexists(known):
    known = os.path.dirname(known)
if not os.path.exists(known) or ".." in parent[len(known):].split("/"):
    sys.exit(f"codex-profiles: {path} leads through a folder that does not exist")
print("/" + os.path.join(os.path.realpath(parent), name).strip("/"))
' "$PWD" "$BASE_HOME")" || die 2 "cannot resolve CODEX_HOME"
SHARED="${BASE_HOME%/}/skills/himmel-roles"
export CODEX_HOME="$BASE_HOME"
launch_args() {
    local role="$1" ro='[]'
    jq -e --arg p "$1" '.profiles[$p].sandbox == "read-only"' "$REGISTRY" >/dev/null 2>&1 && ro='[["-c", "sandbox_mode=\"read-only\""]]'
    jq -r --slurpfile folders "$WORK/role-$role/folders.json" --arg root "$SHARED" --argjson ro "$ro" --arg p "$1" --arg q "'" --arg repo "$REPO_ROOT" '.profiles[$p] |= walk(if type == "string" then gsub("\\$\\{HIMMEL_REPO\\}"; $repo) else . end) | (if ($folders[0] | length) == 0 then [] else
          [["-c", ("skills.config=[" + ($folders[0] | map(
             "{path=" + (($root + "/" + . + "/SKILL.md") | tojson | gsub($q; "\\u0027")) + ",enabled=true}") | join(",")) + "]")]] end)
        + ((.profiles[$p].mcpServers // {}) | to_entries | map(
        if .value | has("url") then ["-c", ("mcp_servers." + .key + ".url=" + (.value.url | tojson))]
        else ["-c", ("mcp_servers." + .key + ".command=" + (.value.command | tojson))]
            + (if ((.value.args // []) | length) > 0 then ["-c", ("mcp_servers." + .key + ".args=" + (.value.args | tojson))] else [] end) end))
        | . + $ro | flatten | map(if . == "-c" then . else $q + . + $q end) | join(" ")' "$REGISTRY"
}

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die 2 "cannot load prim.sh"
WORK="$(tmpdir)" || die 2 "cannot create a scratch dir"
WORK="$(cd "$WORK" && pwd -P)" || die 2 "cannot resolve the scratch dir"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/stage"

config() { python3 -I "$CONFIG" "$@"; }
if [ "$MODE" = apply ] || [ "$MODE" = remove ]; then
    config check-home "$BASE_HOME" "$PROFILE_ROOT" "$T3_HOME" || exit 2
fi

if [ "$MODE" = remove ]; then
    [ "$SELECTED" = "$ALL" ] && [ "$PROFILE_OPTION" = no ] || die 2 "--remove takes no --profile"
    snapshot="$(config snapshot "$BASE_HOME")" || exit 2
    printf '[]\n' > "$WORK/paths.json"
    config remove "$BASE_HOME" "${snapshot#*:}" "$WORK/shared" "$WORK/paths.json" yes
    exit "$?"
fi

stamp="" installed=""
if [ "$MODE" != instance ]; then
    if [ -e "$SHARED" ] || [ -L "$SHARED" ]; then installed=yes; fi
    snapshot="$(config snapshot "$BASE_HOME" 2>"$WORK/config.err")" || {
        if [ -n "$EACH" ]; then
            for p in $SELECTED; do
                echo "NOT OK codex_$p${installed:+; installed}; config.toml cannot be read" > "$EACH/$p.out"
                cp "$WORK/config.err" "$EACH/$p.err"
                echo 1 > "$EACH/$p.rc" || die 2 "cannot write $EACH/$p.rc"
            done
            exit 0
        fi
        cat "$WORK/config.err" >&2
        if [ "$MODE" = check ] || [ "$MODE" = smoke ]; then
            for p in $SELECTED; do echo "NOT OK codex_$p${installed:+; installed}; config.toml cannot be read"; done
            exit 1
        fi
        exit 2
    }
    stamp="${snapshot#*:}"
    if [ "${snapshot%%:*}" = 1 ]; then installed=yes; fi
fi

fence_check() {
    local raw="$1" real q f
    real="$(canon "$raw")" || die 2 "cannot resolve $raw"
    for q in "$raw" "$real"; do
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            case "$q/" in
                "$f"/*)
                    echo "codex-profiles: REFUSED - $raw resolves under $f (a Codex home or its state; the himmel read fence denies it)" >&2
                    exit 3 ;;
            esac
        done <<EOF
$FENCED
EOF
    done
}

valid_name() { case "$1" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac; }

# shellcheck disable=SC2034
PS_NAME=codex-profiles
# shellcheck disable=SC2034
PLUGIN_PROFILES="$REPO_ROOT/scripts/lanes/plugin-profiles.json"
# shellcheck disable=SC2034
INSTALLED_PLUGINS="$HOME/.claude/plugins/installed_plugins.json"
# shellcheck disable=SC2034
KNOWN_MARKETPLACES="$HOME/.claude/plugins/known_marketplaces.json"
# shellcheck source=../t3/lib/profile-skills.sh
. "$HERE/../t3/lib/profile-skills.sh" || die 2 "cannot load the profile skill resolver"
# shellcheck disable=SC2034
CACHE_ROOT="$(ps_cache_root)"

canon() {
    local p="$1" rest=""
    while [ "${p%/}" != "$p" ] && [ "$p" != / ]; do p="${p%/}"; done
    while [ ! -e "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
        rest="/${p##*/}$rest"
        parent_of "$p"; p="$PARENT"
    done
    if [ -d "$p" ]; then
        p="$(cd -P "$p" && pwd -P)" || return 1
    else
        parent_of "$p"
        p="$(cd -P "$PARENT" && pwd -P)/${p##*/}" || return 1
    fi
    printf '%s%s' "${p%/}" "$rest"
}

FENCED=""
for f in "$T3_HOME/userdata/providers/codex" "$BASE_HOME" "$PROFILE_ROOT"; do
    FENCED="$FENCED
$f
$(canon "$f")"
done

resolve_profiles() {
    local p="$1" out="$2"
    resolve_plugins "$p" "$out/agy.pairs"
    keep_listed_links "$out/agy.pairs" "$out/agy.pairs.links"
    [ "$MODE" != apply ] || link_root_skills "$out/agy.pairs.links"
    : > "$out/notes"
    resolve_pins "$p" "$out/agy.pairs" "$out/notes"
    resolve_root_pins "$p" "$out/agy.pairs" "$out/notes"
    [ "$MODE" != apply ] || link_root_skills "$out/agy.pairs.links"
    resolve_locals "$p" "$out/agy.pairs"
    grep -E '^would fetch ' "$out/notes" > "$out/nofetch"
    [ "$MODE" = apply ] || plan_root_links "$out/agy.pairs.links" > "$out/nolink"
}

fetch_command() {
    local from
    from="$(jq -r --arg p "$1" '.profiles[$p].fromAgy // empty' "$REGISTRY")"
    if [ -n "$from" ]; then printf 'bash scripts/t3/antigravity-profiles.sh --apply --profile %s' "$from"
    else printf 'bash scripts/codex/codex-profiles.sh --apply --profile %s' "$1"; fi
}

prepare() {
    local p="$1" from d n rpath name dir out missing
    out="$WORK/role-$p"
    mkdir -p "$out" || die 2 "cannot create $out"
    : > "$out/nolink"
    from="$(jq -r --arg p "$p" '.profiles[$p].fromAgy // empty' "$REGISTRY")"
    if [ -n "$from" ]; then
        bash "$AGY" --resolve --profile "$from" > "$out/agy.pairs" 2> "$out/agy.err" || { cat "$out/agy.err" >&2; die 2 "profile '$p': antigravity-profiles.sh --resolve --profile $from failed"; }
        grep -E '^would fetch ' "$out/agy.err" > "$out/nofetch" 2>/dev/null
        grep -vE '^would fetch ' "$out/agy.err" >&2
    else
        resolve_profiles "$p" "$out"
    fi
    jq -r --arg p "$p" '(.profiles[$p].dropSkills // [])[]' "$REGISTRY" > "$out/drop"
    awk -F'\t' 'FILENAME == ARGV[1] { drop[$0] = 1; next } !($2 in drop)' "$out/drop" "$out/agy.pairs" > "$out/pairs" || die 2 "profile '$p': dropSkills filter failed"
    jq -r --arg p "$p" '(.profiles[$p].localSkills // [])[] | .path as $d | .include[] | [$d, .] | join("\u001f")' "$REGISTRY" > "$out/locals"
    while IFS="$(printf '\037')" read -r rpath name; do
        [ -n "$rpath" ] || continue
        case "$rpath" in ''|/*|.|..|*/../*|../*|*/..) die 2 "profile '$p': localSkills path must be a relative path inside the repo without '..': $rpath" ;; esac
        dir="$REPO_ROOT/$rpath"
        [ -d "$dir" ] || die 2 "profile '$p': localSkills path is not a directory: $dir"
        dir="$(cd -P "$dir" && pwd -P)" || die 2 "cannot resolve $dir"
        case "$dir" in "$REPO_ROOT"/*) ;; *) die 2 "profile '$p': localSkills path resolves outside the repo: $dir" ;; esac
        valid_name "$name" || die 2 "profile '$p': bad local skill name '$name'"
        [ -f "$dir/$name/SKILL.md" ] && [ ! -L "$dir/$name" ] && [ ! -L "$dir/$name/SKILL.md" ] || die 2 "profile '$p': local skill '$name' has no regular SKILL.md under $dir"
        printf '%s\t%s\n' "$dir" "$name" >> "$out/pairs"
    done < "$out/locals"  # read-sink-ok: scratch file built from the operator-owned registry
    awk -F'\t' '!seen[$2]++' "$out/pairs" > "$out/pairs.u" && mv "$out/pairs.u" "$out/pairs"
    jq -r --arg p "$p" '(.profiles[$p].requireSkills // [])[]' "$REGISTRY" > "$out/require"
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        awk -F'\t' -v n="$n" '$2 == n { f = 1 } END { exit !f }' "$out/pairs" || die 2 "profile '$p': required skill '$n' is not among the skills the profile resolves"
    done < "$out/require"  # read-sink-ok: scratch file built from the operator-owned registry
    while IFS="$(printf '\t')" read -r d n; do
        [ -n "$d" ] || continue
        fence_check "$d"
    done < "$out/pairs"  # read-sink-ok: scratch pairs file under $WORK
    [ ! -s "$out/nofetch" ] || return 0
    stage_skills "$p" "$out"
    [ ! -s "$out/nolink" ] || return 0
    missing="$(jq -r --arg p "$p" --slurpfile have "$out/folders.json" '
        ((.profiles[$p].expectedSkills // []) - $have[0]) | join(", ")' "$REGISTRY")" || die 2 "cannot check expected skills for '$p'"
    if [ -n "$missing" ]; then
        case "$MODE" in
            apply) echo "codex-profiles: profile '$p': missing expected skills: $missing" >&2 ;;
            instance) die 2 "profile '$p': missing expected skills: $missing" ;;
            *) printf 'missing expected skills: %s (install the plugin that supplies them)\n' "$missing" > "$out/unready" || exit 2 ;;
        esac
    fi
}

sed_text() { printf '%s' "$1" | sed 's/[\&|]/\\&/g'; }
rewrite_roots() {
    local f name base="" target shared="" quote_roots=""
    case "$BASE_HOME" in
        *[!a-zA-Z0-9_./-]*) quote_roots='s@(^|[=[:space:]])(\$\{?CLAUDE_(PLUGIN_ROOT|SKILL_DIR)\}?)(/|[[:space:]]|$)@\1"\2"\4@g' ;;
    esac
    grep -rIl -e CLAUDE_PLUGIN_ROOT -e CLAUDE_SKILL_DIR "$@" 2>/dev/null | while IFS= read -r f; do
        [ -n "$base" ] || { base="$(sed_text "$BASE_HOME")"; shared="$(sed_text "$SHARED")"; }
        name="${f#*/=}"; name="${name%%=/*}"
        target="$shared/$name"
        sed -E -e "$quote_roots" "$f" > "$WORK/quoted" || exit 2
        sed -e "s|\${CLAUDE_PLUGIN_ROOT}/skills/|$shared/|g" -e "s|\$CLAUDE_PLUGIN_ROOT/skills/|$shared/|g" \
            -e "s|\"\${CLAUDE_PLUGIN_ROOT}\"/skills/|\"$shared\"/|g" -e "s|\"\$CLAUDE_PLUGIN_ROOT\"/skills/|\"$shared\"/|g" \
            -e "s|\${CLAUDE_PLUGIN_ROOT}|$base|g" -e "s|\$CLAUDE_PLUGIN_ROOT|$base|g" \
            -e "s|\${CLAUDE_SKILL_DIR}|$target|g" -e "s|\$CLAUDE_SKILL_DIR|$target|g" "$WORK/quoted" > "$WORK/rewritten" \
            && cat "$WORK/rewritten" > "$f" || exit 2
    done
}

stage_skills() {
    local p="$1" out="$2" d n s link
    local -a new=()
    : > "$out/staged"
    while IFS="$PS_TAB" read -r d n; do
        [ -n "$d" ] || continue
        valid_name "$n" || die 2 "profile '$p': bad skill name '$n'"
        [ -f "$d/$n/SKILL.md" ] || { grep -qF "$d" "$out/nofetch" && continue; grep -qF "would link $d/$n " "$out/nolink" && continue; die 2 "profile '$p': $d/$n has no SKILL.md"; }
        fence_check "$d/$n"
        s="$STAGE$d/=$n="
        printf '%s\t%s\n' "$n" "$s/$n" >> "$out/staged"
        [ ! -f "$s/ok" ] || continue
        [ ! -e "$s" ] || rm -rf "${s:?}" || die 2 "cannot clear $s"
        new+=("$s/$n")
    done < "$out/pairs"  # read-sink-ok: scratch pairs file under $WORK
    if [ "${#new[@]}" -gt 0 ]; then
        mkdir -p "${new[@]}" || die 2 "cannot stage the skills of profile '$p'"
        for s in "${new[@]}"; do
            d="${s#"$STAGE"}"; n="${s##*/}"; d="${d%"/=$n=/$n"}"
            cp -RP "$d/$n/." "$s/" || die 2 "cannot copy $d/$n"
            { [ ! -e "$s/.git" ] && [ ! -L "$s/.git" ]; } || rm -rf "${s:?}/.git" || die 2 "cannot drop the git metadata of the staged skill $n"
        done
        find "${new[@]}" -type l > "$out/links" 2>"$out/links.err" || die 2 "cannot scan the staged skills of '$p' for symlinks: $(head -n 1 "$out/links.err")"
        if [ -s "$out/links" ]; then
            IFS= read -r link < "$out/links"
            for s in "${new[@]}"; do
                case "$link" in "$s"/*) ;; *) continue ;; esac
                d="${s#"$STAGE"}"; n="${s##*/}"; d="${d%"/=$n=/$n"}"
                echo "codex-profiles: REFUSED - the skill $d/$n holds a symlink; a copy would follow it out of the skill" >&2
                exit 3
            done
            die 2 "a staged skill holds a symlink: $link"
        fi
        rewrite_roots "${new[@]}" || die 2 "cannot rewrite the roots of the skills of '$p'"
        for s in "${new[@]}"; do : > "${s%/*}/ok" || die 2 "cannot mark $s"; done
    fi
    jq -Rs 'split("\n") | map(select(length > 0) | split("\t")[0]) | sort' "$out/staged" > "$out/folders.json" || die 2 "profile '$p': cannot list staged skill folders"
}

merge_skills() {
    local p="$1" out="$WORK/role-$1" n s prior from
    LC_ALL=C sort "$out/staged" > "$out/staged.sorted" || return 2
    while IFS="$PS_TAB" read -r n s; do
        if [ -f "$WORK/owner/$n" ]; then
            IFS="$PS_TAB" read -r prior from < "$WORK/owner/$n" || return 2
            if [ "$from" != "$s" ] && ! diff -rq "${SKILL_DIFF_SKIP[@]}" "$from" "$s" >/dev/null; then
                die 2 "skill '$n' conflicts between profiles '$prior' and '$p'"
            fi
            continue
        fi
        printf '%s\t%s\n' "$p" "$s" > "$WORK/owner/$n" && printf '%s\t%s\n' "$n" "$s" >> "$WORK/owners" || return 2
    done < "$out/staged.sorted"  # read-sink-ok: scratch names resolved for this role
}

same_as_live() {
    local n="$1" s="$2" seen="${2%/*}/live"
    if [ ! -f "$seen" ]; then
        if [ -d "$SHARED/$n" ] && [ ! -L "$SHARED/$n" ] &&
            find "$SHARED/$n" -type l -print -quit > "$WORK/live-links" &&
            [ ! -s "$WORK/live-links" ] &&
            diff -rq "${SKILL_DIFF_SKIP[@]}" "$s" "$SHARED/$n" >/dev/null 2>&1; then
            echo same > "$seen"
        else
            echo other > "$seen"
        fi
    fi
    [ "$(<"$seen")" = same ]
}

show_status() {
    local p="$1" old="$PROFILE_ROOT/$1" reason="${2-$why}"
    if [ "$MODE" = check ] && { [ -d "$old" ] || [ -L "$old" ]; }; then
        echo "codex-profiles: codex_$p has an old profile home at $old" >&2
    fi
    if [ -z "$reason" ]; then
        echo "OK codex_$p"
    else
        echo "NOT OK codex_$p${installed:+; installed}; $reason"
    fi
}

instance_matches() {
    local p="$1" args
    args="$(launch_args "$p")" || return 2
    jq -er --arg i "codex_$p" '
        .providerInstances[$i] | select(.driver == "codex" and .enabled != false) |
        .config | objects | select(.enabled != false and
        ([.homePath, .shadowHomePath] | any(type == "string" and length > 0) | not)) | .launchArgs | strings
    ' "$T3_HOME/userdata/settings.json" > "$WORK/role-$p/launchArgs" 2>/dev/null || return 1
    local actual expected
    actual="$(cat "$WORK/role-$p/launchArgs")" || return 2
    expected="$(config with-policy "$args" "$actual")" || return 2
    [ "$actual" = "$expected" ]
}

run_smoke() {
    local p arg out folders e missing leaked state skill rc=0 home="$WORK/smoke" name real_shared plugin plugin_cache bin
    local args
    if ! command -v codex >/dev/null 2>&1; then
        echo "FAIL skills: no codex binary on PATH"
        return 1
    fi
    # shellcheck source=../lib/timeout-bin.sh
    . "$HERE/../lib/timeout-bin.sh"
    plugin="$(config plugin-enabled "$BASE_HOME" "$stamp")" || return 2
    mkdir "$home" || return 2
    local decision
    decision="$(jq -cn --arg path "$home/.codex/auth.json" '{hook_event_name:"PreToolUse", tool_name:"Read", tool_input:{file_path:$path}}' |
        CLAUDE_PROJECT_DIR="$REPO_ROOT" bash "$REPO_ROOT/.codex/codex-hook-adapter.sh" block-read-secrets.sh 2>/dev/null |
        jq -r '.hookSpecificOutput.permissionDecision // empty')"
    if [ -f "$REPO_ROOT/scripts/hooks/block-read-secrets.sh" ] && [ "$decision" = deny ]; then
        echo "PASS auth: the hook adapter denied the synthetic read"
    else
        echo "FAIL auth: the hook adapter did not deny the synthetic read"
        return 1
    fi
    for name in config.toml hooks.json plugins rules skills AGENTS.md AGENTS.override.md; do
        [ -e "$BASE_HOME/$name" ] || continue
        ln -s "$BASE_HOME/$name" "$home/$name" || return 2
    done
    real_shared="$(canon "$SHARED")" || return 2
    for skill in "$SHARED"/*; do
        [ ! -d "$skill" ] || printf '%s\n' "${skill##*/}"
    done > "$WORK/owners" || return 2
    plugin_cache="$(canon "$BASE_HOME/plugins/cache/himmel/himmel-ops")" || return 2
    for p in "" $SELECTED; do
        args=()
        if [ -n "$p" ]; then
            config split-args "$(cat "$WORK/role-$p/launchArgs")" > "$WORK/args" || return 2
            while IFS= read -r -d '' arg; do
                args+=("$arg")
            done < "$WORK/args"
        fi
        out="$WORK/prompt-$p"
        if ! (cd "$REPO_ROOT" && CODEX_HOME="$home" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 90} \
            codex debug prompt-input "${args[@]+"${args[@]}"}" hello > "$out.json" 2> "$out.err") \
            || ! jq -er '.. | strings' "$out.json" > "$out"; then
            echo "FAIL skills: codex debug prompt-input failed for ${p:-plain}"
            return 1
        fi
        if grep -qiE 'skills context budget|host skills.*omitted' "$out" "$out.err"; then
            echo "FAIL skills: Codex reported a skill budget omission for ${p:-plain}"
            rc=1
        fi
        config prompt-paths resolve < "$out" > "$out.paths" || return 2
        folders='[]'
        [ -z "$p" ] || folders="$(cat "$WORK/role-$p/folders.json")"
        missing="" leaked=""
        while IFS= read -r e; do
            state="$(jq -r --arg n "$e" 'index($n) != null' <<<"$folders")" || return 2
            skill="$real_shared/$e/SKILL.md"
            if [ "$state" = true ]; then
                grep -qxF -- "$skill" "$out.paths" || missing="$missing $e"
            elif grep -qxF -- "$skill" "$out.paths"; then
                leaked="$leaked $e"
            fi
        done < "$WORK/owners"
        if [ -n "$missing$leaked" ]; then
            echo "FAIL skills: ${p:-plain}; missing [$missing]; unexpectedly visible [$leaked]"
            rc=1
        elif [ "$plugin" = yes ]; then
            for e in "$REPO_ROOT"/marketplace/plugins/himmel-ops/skills/*/SKILL.md; do
                [ -f "$e" ] || continue
                name="${e%/SKILL.md}"; name="${name##*/}"
                while IFS= read -r skill; do
                    case "$skill" in "$plugin_cache"/*/skills/"$name"/SKILL.md|"$e") break ;; esac
                done < "$out.paths"
                [ -n "$skill" ] || missing="$missing $name"
            done
            if [ -n "$missing" ]; then
                echo "FAIL skills: ${p:-plain}; himmel-ops skills are not listed: $missing"
                rc=1
            else
                echo "PASS skills: ${p:-plain} shows the expected role and himmel-ops skills"
            fi
        else
            echo "PASS skills: ${p:-plain} shows the expected role skills"
        fi
        [ -z "$p" ] && continue
        jq -r --arg p "$p" '.profiles[$p].mcpServers // {} | .[].command // empty' "$REGISTRY" > "$WORK/mcp-commands" || return 2
        while IFS= read -r bin; do
            command -v "$bin" >/dev/null 2>&1 || { echo "FAIL mcp: $p needs '$bin' on PATH"; rc=1; }
        done < "$WORK/mcp-commands"
    done
    return "$rc"
}

run_profiles() {
    why=""
    if [ "$MODE" = instance ]; then
        p="$SELECTED"
        prepare "$p"
        if [ -s "$WORK/role-$p/nofetch" ]; then
            die 2 "profile '$p': pinned skill checkout not fetched (run: $(fetch_command "$p"))"
        fi
        if [ -s "$WORK/role-$p/nolink" ]; then
            die 2 "profile '$p': root skill link missing or stale (run: bash scripts/codex/codex-profiles.sh --apply)"
        fi
        instance_args="$(launch_args "$p")" || die 2 "cannot prepare launchArgs for '$p'"
        jq -nc --arg a "$instance_args" '{launchArgs:$a}'
        exit "$?"
    fi

    if [ "$MODE" = check ] && [ -z "$installed" ]; then
        for p in $SELECTED; do
            why="shared skill folder missing"
            ( prepare "$p" ); prepare_rc=$?
            case "$prepare_rc" in 0|2|3) ;; *) exit "$prepare_rc" ;; esac
            if [ -s "$WORK/role-$p/nofetch" ]; then
                why="pinned skill checkout not fetched (run: $(fetch_command "$p"))"
            elif [ -s "$WORK/role-$p/unready" ]; then
                why="$(cat "$WORK/role-$p/unready")"
            fi
            show_status "$p"
        done
        exit 1
    fi

    mkdir "$WORK/shared" "$WORK/owner" && : > "$WORK/owners" || exit 2
    roles="$ALL"
    config_mode="$MODE"
    if { [ "$MODE" = check ] || [ "$MODE" = smoke ]; } && [ "$PROFILE_OPTION" = yes ]; then
        roles="$SELECTED"
        config_mode=check-selected
    fi
    for p in $roles; do
        prepare "$p"
        if [ -s "$WORK/role-$p/nofetch" ]; then
            why="profile '$p': pinned skill checkout not fetched (run: $(fetch_command "$p"))"
        elif [ -s "$WORK/role-$p/nolink" ]; then
            why="profile '$p': root skill link missing or stale (run: bash scripts/codex/codex-profiles.sh --apply)"
        elif { [ "$MODE" = check ] || [ "$MODE" = smoke ]; } && [ -s "$WORK/role-$p/unready" ]; then
            config_mode=check-selected
        else
            merge_skills "$p" || exit 2
        fi
    done
    if [ -n "$why" ] && [ "$MODE" = apply ]; then die 2 "$why"; fi
    jq -Rs --arg root "$SHARED" 'split("\n") | map(select(length > 0) | split("\t")[0]) | sort | map($root + "/" + . + "/SKILL.md")' "$WORK/owners" > "$WORK/paths.json" || exit 2
    if [ "$config_mode" != check-selected ] && [ -s "$WORK/owners" ]; then
        owned=()
        while IFS="$PS_TAB" read -r n s; do owned+=("$s"); done < "$WORK/owners"
        mv "${owned[@]}" "$WORK/shared/" || die 2 "cannot gather the staged skills"
    fi

    changed=yes
    if [ -d "$SHARED" ] && [ ! -L "$SHARED" ]; then
        if [ "$config_mode" = check-selected ]; then
            changed=no
            while IFS="$PS_TAB" read -r n s; do
                same_as_live "$n" "$s" || { changed=yes; break; }
            done < "$WORK/owners"
        elif find "$SHARED" -type l -print -quit > "$WORK/live-links" &&
            [ ! -s "$WORK/live-links" ] &&
            diff -rq "${SKILL_DIFF_SKIP[@]}" "$WORK/shared" "$SHARED" >/dev/null 2>&1; then
            changed=no
        fi
    fi
    if [ "$MODE" = apply ]; then
        config apply "$BASE_HOME" "$stamp" "$WORK/shared" "$WORK/paths.json" "$changed" || exit "$?"
        if [ "$changed" = yes ]; then echo "WROTE $SHARED"; else echo "UNCHANGED $SHARED"; fi
        exit 0
    fi

    config_status="$(config "$config_mode" "$BASE_HOME" "$stamp" "$WORK/shared" "$WORK/paths.json" "$changed")"
    config_rc=$?
    case "$config_rc" in 0|1) ;; *) exit "$config_rc" ;; esac
    [ "$config_rc" = 0 ] || [ -n "$config_status" ] || die 2 "the config check failed without a reason"
    why="${why:-$config_status}"
    check_failed=no
    for p in $SELECTED; do
        if [ -s "$WORK/role-$p/unready" ]; then
            show_status "$p" "$(cat "$WORK/role-$p/unready")"
            check_failed=yes
        elif [ "$MODE" = smoke ] && [ -z "$why" ] && ! instance_matches "$p"; then
            show_status "$p" "no enabled T3 entry with the expected launchArgs"
            check_failed=yes
        else
            show_status "$p"
        fi
        if [ "$MODE" = dry-run ]; then
            echo "skills: $SHARED"
            jq -r '.[] | "  " + .' "$WORK/role-$p/folders.json" 2>/dev/null
            [ -f "$WORK/role-$p/folders.json" ] && printf 'launchArgs: %s\n' "$(launch_args "$p")"
        fi
    done
    [ "$MODE" = dry-run ] && exit 0
    [ -z "$why" ] || exit 1
    [ "$check_failed" = no ] || exit 1
    [ "$MODE" != smoke ] || run_smoke
}

if [ -n "$EACH" ]; then
    ps_load
    for p in $SELECTED; do
        ( SELECTED="$p" PROFILE_OPTION=yes WORK="$WORK/each-$p"; mkdir "$WORK" || exit 2; run_profiles ) > "$EACH/$p.out" 2> "$EACH/$p.err"
        printf '%s\n' "$?" > "$EACH/$p.rc" || die 2 "cannot write $EACH/$p.rc"
    done
    exit 0
fi
run_profiles

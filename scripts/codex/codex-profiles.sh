#!/usr/bin/env bash
# Usage: codex-profiles.sh [--dry-run | --apply | --check | --smoke | --list | --instance <p>] [--profile <p>]...
# Platform: POSIX bash 3.2+, jq, git.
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
BASE_LINKS="config.toml hooks.json plugins rules AGENTS.md"
SKILL_DIFF_SKIP=(-x .in_use)
die() { echo "codex-profiles: $2" >&2; exit "$1"; }

MODE=""
SELECTED=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run|--apply|--check|--smoke|--list|--purposes)
            [ -z "$MODE" ] || [ "$MODE" = "${1#--}" ] || die 2 "only one of --dry-run, --apply, --check, --smoke, --list, --purposes, --instance"
            MODE="${1#--}"; shift ;;
        --instance)
            [ -z "$MODE" ] || [ "$MODE" = instance ] || die 2 "only one of --dry-run, --apply, --check, --smoke, --list, --instance"
            [ $# -ge 2 ] || die 2 "--instance needs a profile name"
            MODE=instance; SELECTED="$SELECTED $2"; shift 2 ;;
        --profile) [ $# -ge 2 ] || die 2 "--profile needs a name"; SELECTED="$SELECTED $2"; shift 2 ;;
        *) die 2 "usage: codex-profiles.sh [--dry-run | --apply | --check | --smoke | --list | --purposes | --instance <p>] [--profile <name>]... (got '$1')" ;;
    esac
done
MODE="${MODE:-dry-run}"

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
case "$PROFILE_ROOT" in
    /*) ;;
    *) die 2 "HIMMEL_CODEX_PROFILE_ROOT must be an absolute path: $PROFILE_ROOT" ;;
esac
SQ="'"; BS="$(printf '\134')"
case "$PROFILE_ROOT" in
    *[[:space:]]*|*'|'*|*'&'*|*"$BS"*|*"$SQ"*|*'"'*) die 2 "the profile root may not hold a space or any of | & \\ ' \": $PROFILE_ROOT" ;;
esac
PROFILE_ROOT="${PROFILE_ROOT%/}"

launch_args() {
    local ro='[]'
    if jq -e --arg p "$1" '.profiles[$p].sandbox == "read-only"' "$REGISTRY" >/dev/null 2>&1; then
        ro='[["-c", "sandbox_mode=\"read-only\""]]'
    fi
    jq -r --argjson ro "$ro" --arg p "$1" --arg q "'" --arg repo "$REPO_ROOT" '.profiles[$p] |= walk(if type == "string" then gsub("\\$\\{HIMMEL_REPO\\}"; $repo) else . end) | $ro + ((.profiles[$p].mcpServers // {}) | to_entries | map(
        if .value | has("url") then ["-c", ("mcp_servers." + .key + ".url=" + (.value.url | tojson))]
        else ["-c", ("mcp_servers." + .key + ".command=" + (.value.command | tojson))]
            + (if ((.value.args // []) | length) > 0 then ["-c", ("mcp_servers." + .key + ".args=" + (.value.args | tojson))] else [] end) end))
        | flatten | map(if . == "-c" then . else $q + . + $q end) | join(" ")' "$REGISTRY"
}

shadow_home() { printf '%s/userdata/providers/codex/codex_%s/shadow' "$T3_HOME" "$1"; }

if [ "$MODE" = instance ]; then
    p="${SELECTED# }"
    jq -nc --arg h "$PROFILE_ROOT/$p" --arg s "$(shadow_home "$p")" --arg a "$(launch_args "$p")" '{homePath: $h, shadowHomePath: $s, launchArgs: $a}'
    exit 0
fi

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die 2 "cannot load prim.sh"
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

FENCED=""
for f in "$T3_HOME/userdata/providers/codex" "$BASE_HOME" "$PROFILE_ROOT"; do
    FENCED="$FENCED
$f
$(canon "$f")"
done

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
    local p="$1" from d n rpath name dir home out
    out="$WORK/$p"
    home="$PROFILE_ROOT/$p"
    mkdir -p "$out/skills"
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
    : > "$out/names"
    [ ! -s "$out/nofetch" ] || return 0
    while IFS="$(printf '\t')" read -r d n; do
        [ -n "$d" ] || continue
        valid_name "$n" || die 2 "profile '$p': bad skill name '$n'"
        [ -f "$d/$n/SKILL.md" ] || { grep -qF "$d" "$out/nofetch" && continue; grep -qF "would link $d/$n " "$out/nolink" && continue; die 2 "profile '$p': $d/$n has no SKILL.md"; }
        fence_check "$d/$n"
        mkdir -p "$out/skills/$n" || die 2 "cannot stage $out/skills/$n"
        cp -RP "$d/$n/." "$out/skills/$n/" || die 2 "cannot copy $d/$n"
        rm -rf "${out:?}/skills/$n/.git" || die 2 "cannot drop the git metadata of the staged skill $n"
        find "$out/skills/$n/" -type l > "$out/links" 2>"$out/links.err" || die 2 "cannot scan the staged skill $n for symlinks: $(head -n 1 "$out/links.err")"
        if [ -s "$out/links" ]; then
            echo "codex-profiles: REFUSED - the skill $d/$n holds a symlink; a copy would follow it out of the skill" >&2
            exit 3
        fi
        rewrite_roots "$out/skills/$n" "$n" "$home"
        printf '%s\n' "$n" >> "$out/names"
    done < "$out/pairs"  # read-sink-ok: scratch pairs file under $WORK
}

rewrite_roots() {
    local dir="$1" name="$2" home="$3" f
    grep -rIl -e CLAUDE_PLUGIN_ROOT -e CLAUDE_SKILL_DIR "$dir" 2>/dev/null | while IFS= read -r f; do
        sed -e "s|\${CLAUDE_PLUGIN_ROOT}|$home|g" -e "s|\$CLAUDE_PLUGIN_ROOT|$home|g" \
            -e "s|\${CLAUDE_SKILL_DIR}|$home/skills/$name|g" -e "s|\$CLAUDE_SKILL_DIR|$home/skills/$name|g" "$f" > "$f.cp-new" \
            && cat "$f.cp-new" > "$f"
        rm -f "$f.cp-new"
    done
}

base_skill_entries() {
    local e
    for e in "$BASE_HOME"/skills/*; do
        [ -e "$e" ] || continue
        e="$(basename "$e")"
        grep -qxF -- "$e" "$WORK/$1/names" && continue
        printf '%s\n' "$e"
    done
}

why_not() {
    local p="$1" home out why="" n e t l
    home="$PROFILE_ROOT/$p"; out="$WORK/$p"
    if [ -s "$out/nofetch" ]; then
        printf '; pinned skill checkout not fetched (run: %s)' "$(fetch_command "$p")"
        return 0
    fi
    if [ ! -d "$home" ] || [ -L "$home" ]; then printf '; home missing'; return 0; fi
    if [ -s "$out/nolink" ]; then printf '; root skill link missing or stale (run: bash scripts/codex/codex-profiles.sh --apply --profile %s)' "$p"; return 0; fi
    if [ ! -d "$home/skills" ] || [ -L "$home/skills" ]; then printf '; skills is not a real directory'; return 0; fi
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        if [ ! -d "$home/skills/$n" ] || [ -L "$home/skills/$n" ]; then why="$why; skill $n missing"
        elif ! diff -rq "${SKILL_DIFF_SKIP[@]}" "$out/skills/$n" "$home/skills/$n" >/dev/null 2>&1; then why="$why; skill $n differs from what apply would write"; fi
    done < "$out/names"  # read-sink-ok: scratch names file under $WORK
    for e in "$home"/skills/*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        n="$(basename "$e")"
        if [ -L "$e" ]; then
            t="$BASE_HOME/skills/$n"
            if [ "$(readlink "$e")" != "$t" ] || [ ! -e "$e" ] || grep -qxF -- "$n" "$out/names"; then why="$why; stale link skills/$n"; fi
        elif ! grep -qxF -- "$n" "$out/names"; then why="$why; stale generated skill $n"; fi
    done
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        case "$n" in .*) continue ;; esac
        [ -L "$home/skills/$n" ] || why="$why; no link for the base skill $n"
    done <<EOF
$(base_skill_entries "$p")
EOF
    for l in $BASE_LINKS; do
        if [ ! -e "$BASE_HOME/$l" ] && [ ! -L "$BASE_HOME/$l" ]; then
            if [ -e "$home/$l" ] || [ -L "$home/$l" ]; then why="$why; $l is in the profile home but not in the base home"; fi
            continue
        fi
        [ -L "$home/$l" ] && [ "$(readlink "$home/$l")" = "$BASE_HOME/$l" ] || why="$why; $l is not linked to the base home"
    done
    if [ -e "$home/auth.json" ] || [ -L "$home/auth.json" ]; then why="$why; auth.json in the profile home (delete it by hand; the T3 shadow home keeps the login)"; fi
    printf '%s' "$why"
}

apply_profile() {
    local p="$1" home out n e l t
    home="$PROFILE_ROOT/$p"; out="$WORK/$p"
    [ ! -s "$out/nofetch" ] || die 2 "profile '$p': a pinned skill checkout is not fetched; run: $(fetch_command "$p")"
    [ ! -L "$PROFILE_ROOT" ] && [ ! -L "$home" ] && [ ! -L "$home/skills" ] || die 2 "$home or its skills dir is a symlink; refusing"
    mkdir -p "$home/skills" || die 2 "cannot create $home"
    chmod 700 "$home" || die 2 "cannot chmod $home"
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        if [ -d "$home/skills/$n" ] && [ ! -L "$home/skills/$n" ] && diff -rq "${SKILL_DIFF_SKIP[@]}" "$out/skills/$n" "$home/skills/$n" >/dev/null 2>&1; then
            echo "UNCHANGED $home/skills/$n"
            continue
        fi
        if [ -L "$home/skills/$n" ]; then rm -f "$home/skills/$n" || die 2 "cannot replace $home/skills/$n"
        else rm -rf "${home:?}/skills/$n" || die 2 "cannot replace $home/skills/$n"; fi
        cp -R "$out/skills/$n" "$home/skills/$n" || die 2 "cannot write $home/skills/$n"
        echo "WROTE $home/skills/$n"
    done < "$out/names"  # read-sink-ok: scratch names file under $WORK
    for e in "$home"/skills/*; do
        [ -e "$e" ] || [ -L "$e" ] || continue
        n="$(basename "$e")"
        if [ -L "$e" ]; then
            t="$BASE_HOME/skills/$n"
            if [ "$(readlink "$e")" != "$t" ] || [ ! -e "$e" ] || grep -qxF -- "$n" "$out/names"; then rm -f "$e" || die 2 "cannot remove $e"; echo "REMOVED link $e"; fi
        elif ! grep -qxF -- "$n" "$out/names"; then
            rm -rf "${e:?}" || die 2 "cannot remove $e"
            echo "REMOVED $e"
        fi
    done
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        case "$n" in .*) continue ;; esac
        [ -L "$home/skills/$n" ] && [ "$(readlink "$home/skills/$n")" = "$BASE_HOME/skills/$n" ] && continue
        ln -s "$BASE_HOME/skills/$n" "$home/skills/$n" || die 2 "cannot link $home/skills/$n"
        echo "LINKED $home/skills/$n"
    done <<EOF
$(base_skill_entries "$p")
EOF
    for l in $BASE_LINKS; do
        if [ ! -e "$BASE_HOME/$l" ] && [ ! -L "$BASE_HOME/$l" ]; then
            if [ -L "$home/$l" ]; then rm -f "$home/$l" || die 2 "cannot remove $home/$l"; echo "REMOVED link $home/$l"
            elif [ -e "$home/$l" ]; then die 2 "$home/$l is in the profile home but not in the base home; remove it by hand"; fi
            continue
        fi
        if [ -L "$home/$l" ] && [ "$(readlink "$home/$l")" = "$BASE_HOME/$l" ]; then continue; fi
        if [ -e "$home/$l" ] || [ -L "$home/$l" ]; then
            [ -L "$home/$l" ] || die 2 "$home/$l is a real file or directory; refusing to replace it with a link"
            rm -f "$home/$l"
        fi
        ln -s "$BASE_HOME/$l" "$home/$l" || die 2 "cannot link $home/$l"
        echo "LINKED $home/$l"
    done
}

smoke_line() {
    printf '%s %s: %s\n' "$1" "$2" "$3"
    [ "$1" = PASS ] || SMOKE_RC=1
}

listed_name() {
    local v
    v="$(awk 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } /^name:/ { v = substr($0, 6); gsub(/^[ \t"\047]+|[ \t"\047\r]+$/, "", v); print v; exit }' "$1/SKILL.md" 2>/dev/null)"
    printf '%s' "${v:-$(basename "$1")}"
}

skill_list_text() {
    jq -r '.. | strings' "$1" 2>/dev/null
}

run_codex_list() {
    local chome="$1" cwd="$2" out="$3"
    ( cd "$cwd" && CODEX_HOME="$chome" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 90} codex debug prompt-input > "$out.json" 2> "$out.err" )
}

run_smoke() {
    local lrc brc p id home out why shadow e hid text n miss only leaked t settings adapter payload dec nsrv nbin k c hook_extra
    SMOKE_RC=0
    # shellcheck source=../lib/timeout-bin.sh
    . "$HERE/../lib/timeout-bin.sh"
    for p in $SELECTED; do
        id="codex_$p"; home="$PROFILE_ROOT/$p"; out="$WORK/$p"
        echo "== $id"
        why="$(why_not "$p")"
        if [ -n "$why" ]; then
            smoke_line FAIL home "NOT OK $id$why (run: bash scripts/codex/codex-profiles.sh --apply --profile $p)"
            continue
        fi
        smoke_line PASS home "OK $id: $home"
        if ! command -v codex >/dev/null 2>&1; then
            smoke_line FAIL skills "no codex binary on PATH; the skill list was not rendered"
        else
            shadow="$WORK/shadow-$p"; mkdir -p "$shadow"
            for e in "$home"/* "$home"/.[!.]*; do
                [ -e "$e" ] || [ -L "$e" ] || continue
                n="$(basename "$e")"
                case "$n" in auth.json|auth.lock|models_cache*.json|log|memories|tmp) continue ;; esac
                ln -s "$home/$n" "$shadow/$n"
            done
            run_codex_list "$shadow" "$REPO_ROOT" "$WORK/$p.list"; lrc=$?
            text="$(skill_list_text "$WORK/$p.list.json")"
            miss=""; n=0
            while IFS= read -r e; do
                [ -n "$e" ] || continue
                n=$((n+1))
                printf '%s\n' "$text" | grep -qF -- "- $(listed_name "$home/skills/$e"):" || miss="$miss $e"
            done < "$out/names"  # read-sink-ok: scratch names file under $WORK
            hid=""
            if grep -qE '^\[plugins\."himmel-ops@himmel"\]' "$BASE_HOME/config.toml" 2>/dev/null \
                && awk '/^\[plugins\."himmel-ops@himmel"\]/{f=1;next} /^\[/{f=0} f&&/^enabled *= *true/{r=1} END{exit !r}' "$BASE_HOME/config.toml"; then
                for e in "$REPO_ROOT"/marketplace/plugins/himmel-ops/skills/*/; do
                    [ -f "${e}SKILL.md" ] || continue
                    e="$(basename "$e")"
                    printf '%s\n' "$text" | grep -qF -- "$e:" || hid="$hid $e"
                done
            fi
            if [ "$lrc" != 0 ] || ! jq -e . "$WORK/$p.list.json" >/dev/null 2>&1; then
                smoke_line FAIL skills "codex debug prompt-input failed (rc $lrc) or printed nothing: $(head -c 300 "$WORK/$p.list.err")"
            elif cat "$WORK/$p.list.json" "$WORK/$p.list.err" | grep -qiE 'skills context budget|host skills.*omitted'; then
                smoke_line FAIL skills "the skill list carries a budget-omission warning (skills context budget was exceeded); fewer skills must fit"
            elif [ -n "$miss" ]; then
                smoke_line FAIL skills "$(printf '%s' "$miss" | wc -w | tr -d ' ') of $n profile skills are not listed:$miss"
            elif [ -n "$hid" ]; then
                smoke_line FAIL skills "himmel-ops skills are not listed:$hid"
            else
                smoke_line PASS skills "all $n profile skills are listed, with no budget-omission warning"
            fi
            only=""
            while IFS= read -r e; do
                [ -n "$e" ] || continue
                [ -e "$BASE_HOME/skills/$e" ] || [ -e "$HOME/.agents/skills/$e" ] || only="$only $(listed_name "$home/skills/$e")"
            done < "$out/names"  # read-sink-ok: scratch names file under $WORK
            mkdir -p "$WORK/empty"
            run_codex_list "$BASE_HOME" "$WORK/empty" "$WORK/$p.base"; brc=$?
            text="$(skill_list_text "$WORK/$p.base.json")"
            leaked=""
            for e in $only; do
                printf '%s\n' "$text" | grep -qF -- "- $e:" && leaked="$leaked $e"
            done
            if [ "$brc" != 0 ] || ! jq -e . "$WORK/$p.base.json" >/dev/null 2>&1; then smoke_line FAIL isolation "the default codex home rendered no skill list (rc $brc)"
            elif [ -n "$leaked" ]; then smoke_line FAIL isolation "the default codex home lists profile-only skills:$leaked"
            else smoke_line PASS isolation "the default codex home lists none of the $(printf '%s' "$only" | wc -w | tr -d ' ') profile-only skills"; fi
        fi
        hook_extra="$(find "$home" -maxdepth 3 -iname '*hook*' ! -type l 2>/dev/null | head -n 1)"
        if [ -n "$hook_extra" ]; then smoke_line FAIL hooks "the profile home carries a hooks file or directory of its own: $hook_extra"
        else smoke_line PASS hooks "no hooks of its own; hooks.json and config.toml are the base home's links"; fi
        adapter="$REPO_ROOT/.codex/codex-hook-adapter.sh"
        t="$(shadow_home "$p")/auth.json"
        if [ ! -f "$adapter" ]; then smoke_line FAIL auth "the Codex hook adapter $adapter is missing"
        else
            payload="$(jq -cn --arg p "$t" '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:$p}}')"
            dec="$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REPO_ROOT" bash "$adapter" block-read-secrets.sh 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
            if [ "$dec" = deny ]; then smoke_line PASS auth "a control read of the shadow auth.json was denied through the Codex adapter"
            else smoke_line FAIL auth "a control read of the shadow auth.json was not denied (decision: ${dec:-none})"; fi
        fi
        if [ -e "$(shadow_home "$p")/auth.json" ]; then echo "NOTE login: $id has a sign-in in its shadow home"
        else echo "NOTE login: $id is not signed in; sign in once from T3 (Settings, Providers, Codex ($p)) or run: CODEX_HOME=$(shadow_home "$p") codex login"; fi
        settings="$T3_HOME/userdata/settings.json"
        if [ -f "$settings" ] && jq -e --arg i "$id" --arg h "$home" --arg s "$(shadow_home "$p")" --arg a "$(launch_args "$p")" '(.providerInstances // {})[$i] | type == "object" and (.enabled != false) and (.config.homePath == $h) and (.config.shadowHomePath == $s) and ((.config | if has("launchArgs") then .launchArgs else "" end) == $a)' "$settings" >/dev/null 2>&1; then
            smoke_line PASS instance "$id is an enabled T3 instance with homePath $home, shadowHomePath $(shadow_home "$p") and the profile's launchArgs"
        else
            smoke_line FAIL instance "T3's settings has no enabled $id with homePath $home, shadowHomePath $(shadow_home "$p") and the profile's launchArgs (run: bash scripts/t3/provider-instances.sh --apply --settings-file <settings.json>; an existing entry is never edited, so remove a stale one first)"
        fi
        nsrv=0; nbin=0; miss=""
        for k in $(jq -r --arg p "$p" '(.profiles[$p].mcpServers // {}) | keys[]' "$REGISTRY"); do
            nsrv=$((nsrv+1))
            c="$(jq -r --arg p "$p" --arg k "$k" '.profiles[$p].mcpServers[$k].command // empty' "$REGISTRY")"
            if [ -z "$c" ]; then nbin=$((nbin+1))
            elif command -v "$c" >/dev/null 2>&1; then nbin=$((nbin+1))
            else miss="$miss $k(command $c not on PATH)"; fi
        done
        if [ -n "$miss" ]; then smoke_line FAIL mcp "not runnable:$miss"
        else smoke_line PASS mcp "$nsrv MCP servers in launchArgs, $nbin runnable (url servers are not probed)"; fi
    done
    exit "$SMOKE_RC"
}

for p in $SELECTED; do
    if [ "$MODE" = check ] && [ ! -e "$PROFILE_ROOT/$p" ] && [ ! -L "$PROFILE_ROOT/$p" ]; then
        ( prepare "$p" ); prc=$?
        [ "$prc" = 0 ] || [ "$prc" = 2 ] || exit "$prc"
    else
        prepare "$p"
    fi
done
[ "$MODE" != smoke ] || run_smoke

RC=0
for p in $SELECTED; do
    home="$PROFILE_ROOT/$p"
    case "$MODE" in
        dry-run)
            printf '== codex_%s\nhome: %s\n' "$p" "$home"
            if [ -s "$WORK/$p/nofetch" ]; then cat "$WORK/$p/nofetch"; fi
            if [ -s "$WORK/$p/nolink" ]; then cat "$WORK/$p/nolink"; fi
            printf 'skills (copied, paths rewritten):\n'
            sed 's/^/  /' "$WORK/$p/names"
            printf 'linked from %s: skills the base home has, and %s\n' "$BASE_HOME" "$BASE_LINKS"
            printf 'shadowHomePath: %s\n' "$(shadow_home "$p")"
            printf 'launchArgs: %s\n' "$(launch_args "$p")"
            ;;
        check)
            why="$(why_not "$p")"
            if [ -z "$why" ]; then echo "OK codex_$p"; else echo "NOT OK codex_$p$why"; RC=1; fi
            ;;
        apply)
            printf '== codex_%s\n' "$p"
            apply_profile "$p"
            ;;
    esac
done
exit "$RC"

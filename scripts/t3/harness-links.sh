#!/usr/bin/env bash
# scripts/t3/harness-links.sh - link shared user skills (~/.agents/skills) into set-up T3 harness homes.
#
# Usage: harness-links.sh [--dry-run | --apply | --check]
#   --dry-run  (default) print planned link actions; create and remove nothing.
#   --apply    link shared skills into set-up harness homes, keeping foreign files/links (KEPT),
#              removing own Antigravity link when skill count exceeds SPARE, and skipping unapproved
#              Claude user skills with NEEDS-APPROVAL. Prints "(no change)" when nothing changed.
#   --check    print OK, INFO (not set up) or WARN lines per harness; exit 0 when every set-up
#              harness is linked or KEPT, 1 when a link is missing, NEEDS-APPROVAL or blocked by SPARE.
# Exit codes:
#   0  ok (all linked or KEPT; --apply and --dry-run also exit 0 on WARN / NEEDS-APPROVAL)
#   1  --check found a missing link, NEEDS-APPROVAL skill or SPARE count block
#   2  usage, missing jq, malformed registry/manifest/scope list, symlinked or unreadable home,
#      rules file link, or link target in a worktree or outside primary checkout / ~/.agents/skills
#   96 chokepoint seam guard refusal
# Seams (registered in scripts/chokepoints.json):
#   T3_HL_REGISTRY, T3_HL_MANIFEST, T3_HL_APPROVED_SCOPE, HIMMEL_PRIMARY_ROOT.
# Platform: POSIX bash 3.2+, jq.
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "harness-links.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/t3/harness-links.sh || exit 96

die() {
    echo "harness-links: $2" >&2
    exit "$1"
}

MODE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run|--apply|--check)
            [ -z "$MODE" ] || [ "$MODE" = "${1#--}" ] || die 2 "only one of --dry-run, --apply, --check"
            MODE="${1#--}"
            shift
            ;;
        *)
            die 2 "usage: harness-links.sh [--dry-run | --apply | --check] (got '$1')"
            ;;
    esac
done
MODE="${MODE:-dry-run}"

command -v jq >/dev/null 2>&1 || die 2 "jq is required"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || die 2 "cannot resolve script directory"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)" || die 2 "cannot resolve repo root"
SETUP_LIB="$HERE/harness-setup.sh"
[ -r "$SETUP_LIB" ] || die 2 "missing harness-setup.sh: $SETUP_LIB"
# shellcheck source=scripts/t3/harness-setup.sh
. "$SETUP_LIB" || die 2 "cannot load harness-setup.sh"

REGISTRY="${T3_HL_REGISTRY:-$HERE/harness-homes.json}"
MANIFEST_FILE="${T3_HL_MANIFEST:-$HERE/test-antigravity-design-manifest.sh}"
APPROVED_SCOPE="${T3_HL_APPROVED_SCOPE:-$REPO_ROOT/scripts/lib/approved-user-scope.json}"

[ -n "${HOME:-}" ] || die 2 "HOME is not set"
[ ! -L "$HOME" ] || die 2 "refusing symlinked HOME: $HOME"
[ -d "$HOME" ] && [ -r "$HOME" ] && [ -x "$HOME" ] || die 2 "unreadable HOME: $HOME"
HOME="$(cd -P "$HOME" && pwd -P)" || die 2 "cannot canonicalize HOME"

T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
AGENTS_SKILLS="$HOME/.agents/skills"

ensure_real_dir_or_absent() {
    local p="$1"
    if [ -L "$p" ]; then
        die 2 "refusing symlinked home or directory: $p"
    fi
    if [ -e "$p" ]; then
        if [ ! -d "$p" ] || [ ! -r "$p" ] || [ ! -x "$p" ]; then
            die 2 "unreadable or non-directory home: $p"
        fi
    fi
}

ensure_ancestors_under_home() {
    local cur="$1"
    case "$cur/" in
        "$HOME/"*) ;;
        *) die 2 "link parent lies outside HOME: $cur" ;;
    esac
    while [ "$cur" != "$HOME" ] && [ "$cur" != "/" ] && [ "$cur" != "." ]; do
        ensure_real_dir_or_absent "$cur"
        cur="$(dirname "$cur")"
    done
}

resolve_primary_root() {
    local common="" root=""
    if [ -n "${HIMMEL_PRIMARY_ROOT:-}" ]; then
        [ -d "${HIMMEL_PRIMARY_ROOT}" ] && [ ! -L "${HIMMEL_PRIMARY_ROOT}" ] || die 2 "invalid HIMMEL_PRIMARY_ROOT: ${HIMMEL_PRIMARY_ROOT}"
        root="$(cd -P "${HIMMEL_PRIMARY_ROOT}" && pwd -P)" || die 2 "cannot resolve HIMMEL_PRIMARY_ROOT"
        if [ -f "$root/.git" ] || [ -L "$root/.git" ]; then
            die 2 "HIMMEL_PRIMARY_ROOT is a worktree, not a primary checkout: $root"
        fi
        printf '%s' "$root"
        return 0
    fi
    if command -v git >/dev/null 2>&1; then
        if common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && [ -n "$common" ] && [ -d "$common" ]; then
            root="$(cd -P "$(dirname "$common")" && pwd -P)" || die 2 "cannot resolve primary checkout"
            printf '%s' "$root"
            return 0
        fi
    fi
    if [ -f "$REPO_ROOT/.git" ] || [ -L "$REPO_ROOT/.git" ]; then
        die 2 "cannot resolve primary checkout from worktree: $REPO_ROOT"
    fi
    printf '%s' "$REPO_ROOT"
}

PRIMARY_ROOT="$(resolve_primary_root)"

resolve_follow() {
    local p="$1" dir link hops=0 rest=""
    while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
        rest="/$(basename "$p")$rest"
        p="$(dirname "$p")"
    done
    while [ -L "$p" ]; do
        [ "$hops" -lt 40 ] || return 1
        hops=$((hops + 1))
        dir="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
        link="$(readlink "$p")" || return 1
        case "$link" in /*) p="$link" ;; *) p="$dir/$link" ;; esac
        while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
            rest="/$(basename "$p")$rest"
            p="$(dirname "$p")"
        done
    done
    if [ -d "$p" ]; then
        p="$(cd -P "$p" 2>/dev/null && pwd -P)" || return 1
    else
        p="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)/$(basename "$p")" || return 1
    fi
    printf '%s%s' "${p%/}" "$rest"
}

is_worktree_path() {
    local q="$1" cur="$1"
    case "$q/" in
        */.claude/worktrees/*|*/.t3/worktrees/*|*/.git/worktrees/*) return 0 ;;
    esac
    while [ -n "$cur" ] && [ "$cur" != "/" ] && [ "$cur" != "." ]; do
        if [ -f "$cur/.git" ] || [ -L "$cur/.git" ]; then
            return 0
        fi
        cur="$(dirname "$cur")"
    done
    return 1
}

validate_target() {
    local raw="$1" real=""
    case "$raw" in /*) ;; *) die 2 "target must expand to an absolute path: $raw" ;; esac
    real="$(resolve_follow "$raw")" || die 2 "cannot resolve target path: $raw"
    if is_worktree_path "$raw" || is_worktree_path "$real"; then
        die 2 "refusing link target inside a worktree: $raw"
    fi
    case "$raw/" in
        "$AGENTS_SKILLS/"*) return 0 ;;
        "$PRIMARY_ROOT/"*)
            case "$real/" in
                "$PRIMARY_ROOT/"*) return 0 ;;
            esac
            ;;
    esac
    die 2 "refusing link target outside primary checkout and ~/.agents/skills: $raw"
}

expand_reg_path() {
    local p="$1"
    # shellcheck disable=SC2016
    case "$p" in
        \~) printf '%s' "$HOME" ;;
        \~/*) printf '%s/%s' "$HOME" "${p#\~/}" ;;
        '${T3CODE_HOME:-$HOME/.t3}') printf '%s' "${T3_HOME%/}" ;;
        '${T3CODE_HOME:-$HOME/.t3}/'*) printf '%s/%s' "${T3_HOME%/}" "${p#\$\{T3CODE_HOME:-\$HOME/.t3\}/}" ;;
        /*) printf '%s' "$p" ;;
        ./*) printf '%s/%s' "$PRIMARY_ROOT" "${p#./}" ;;
        *) printf '%s/%s' "$PRIMARY_ROOT" "$p" ;;
    esac
}

pretty_path() {
    local p="$1"
    case "$p" in
        "$HOME") printf '%s' '~' ;;
        "$HOME/"*) printf '%s/%s' '~' "${p#"$HOME"/}" ;;
        *) printf '%s' "$p" ;;
    esac
}

is_rules_basename() {
    case "$(basename "$1")" in
        AGENTS.md|GEMINI.md|CLAUDE.md) return 0 ;;
    esac
    return 1
}

[ -f "$REGISTRY" ] && [ -r "$REGISTRY" ] || die 2 "registry not readable: $REGISTRY"
jq -es '
    def path: type == "string" and length > 0;
    length == 1 and (.[0] |
        type == "object"
        and keys == ["harnesses", "version"]
        and .version == 1
        and (.harnesses | type == "array" and length > 0 and all(.[];
            type == "object"
            and keys == ["home", "id", "mcp", "rulesHome", "skills"]
            and (.id | type == "string" and test("^[a-z0-9][a-z0-9_-]*$"))
            and (.home | path)
            and (.rulesHome == null or (.rulesHome | path))
            and (.skills | type == "array" and all(.[];
                type == "object" and keys == ["link", "target"] and (.link | path) and (.target | path)))
            and (.mcp | type == "array" and all(.[];
                type == "object" and keys == ["path"] and (.path | path))))))
' "$REGISTRY" >/dev/null 2>&1 || die 2 "malformed harness registry: $REGISTRY"

[ -f "$MANIFEST_FILE" ] && [ -r "$MANIFEST_FILE" ] || die 2 "manifest file not readable: $MANIFEST_FILE"
spare_all="$(grep -c '^SPARE=' "$MANIFEST_FILE" || true)"
spare_line="$(grep -E '^SPARE=[0-9]+$' "$MANIFEST_FILE" || true)"
spare_ok="$(printf '%s\n' "$spare_line" | grep -c '^SPARE=[0-9][0-9]*$' || true)"
if [ "$spare_all" -ne 1 ] || [ "$spare_ok" -ne 1 ]; then
    die 2 "expected one ^SPARE=[0-9]+$ line in $MANIFEST_FILE"
fi
SPARE="${spare_line#SPARE=}"
SPARE=$((10#$SPARE))

[ -f "$APPROVED_SCOPE" ] && [ -r "$APPROVED_SCOPE" ] || die 2 "approved user scope not readable: $APPROVED_SCOPE"
APPROVED_SKILLS="$(jq -er '
    if type == "object" and (.skills | type == "array") and all(.skills[]; type == "string" and test("^[A-Za-z0-9._-]+$"))
    then .skills[]
    else error("bad skills")
    end
' "$APPROVED_SCOPE" 2>/dev/null)" || {
    jq -e 'type == "object" and (.skills | type == "array") and (.skills | length == 0)' "$APPROVED_SCOPE" >/dev/null 2>&1 \
        || die 2 "malformed approved user scope file: $APPROVED_SCOPE"
    APPROVED_SKILLS=""
}

is_approved_skill() {
    case $'\n'"$APPROVED_SKILLS"$'\n' in
        *$'\n'"$1"$'\n'*) return 0 ;;
    esac
    return 1
}

ensure_real_dir_or_absent "$HOME/.agents"
ensure_real_dir_or_absent "$AGENTS_SKILLS"

SHARED_SKILL_NAMES=""
SKILL_COUNT=0
if [ -d "$AGENTS_SKILLS" ]; then
    raw_names=""
    for entry in "$AGENTS_SKILLS"/*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        ename="$(basename "$entry")"
        case "$ename" in .*|*'/'*) continue ;; esac
        validate_target "$entry"
        raw_names="${raw_names:+$raw_names
}$ename"
    done
    if [ -n "$raw_names" ]; then
        SHARED_SKILL_NAMES="$(printf '%s\n' "$raw_names" | LC_ALL=C sort)"
        SKILL_COUNT="$(printf '%s\n' "$SHARED_SKILL_NAMES" | grep -c . || true)"
    fi
fi

HARNESS_ROWS="$(jq -r '.harnesses[] | [.id, .home, (.rulesHome // "")] | @tsv' "$REGISTRY")" || die 2 "cannot read harnesses"

while IFS=$'\t' read -r hid hhome hrules; do
    [ -n "$hid" ] || continue
    case "$hhome" in
        *'<'*|*'>'*)
            if [ "$hid" = "antigravity" ]; then
                ensure_real_dir_or_absent "${T3_HOME%/}/userdata/providers/antigravity"
            else
                die 2 "unresolved home placeholder for $hid: $hhome"
            fi
            ;;
        *)
            exp_home="$(expand_reg_path "$hhome")"
            ensure_real_dir_or_absent "$exp_home"
            ;;
    esac
    if [ -n "$hrules" ]; then
        exp_rules="$(expand_reg_path "$hrules")"
        ensure_real_dir_or_absent "$exp_rules"
    fi
    if [ "$hid" = "antigravity" ]; then
        ensure_real_dir_or_absent "$HOME/.gemini"
        ensure_real_dir_or_absent "$HOME/.gemini/config"
    elif [ "$hid" = "claude" ]; then
        ensure_real_dir_or_absent "$HOME/.claude/skills"
    fi
    skill_pairs="$(jq -r --arg id "$hid" '.harnesses[] | select(.id == $id) | .skills[] | [.link, .target] | @tsv' "$REGISTRY")" || die 2 "cannot read skills for $hid"
    while IFS=$'\t' read -r slink starget; do
        [ -n "$slink" ] || continue
        if is_rules_basename "$slink" || is_rules_basename "$starget"; then
            die 2 "refusing rules file link in $hid: $slink -> $starget"
        fi
        [ "$slink" != "$starget" ] || continue
        if [ "$hid" = "antigravity" ]; then
            # shellcheck disable=SC2016
            case "$slink" in
                '${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity/<sha256(instance-id)>/'*)
                    case "$starget" in \~/*) continue ;; esac
                    ;;
            esac
        fi
        case "$slink$starget" in *'<'*|*'>'*) die 2 "unresolved placeholder in skill link for $hid: $slink -> $starget" ;; esac
        exp_link="$(expand_reg_path "$slink")"
        exp_target="$(expand_reg_path "$starget")"
        ensure_ancestors_under_home "$(dirname "$exp_link")"
        validate_target "$exp_target"
    done <<EOF_PAIRS
$skill_pairs
EOF_PAIRS
done <<EOF_HARNESSES
$HARNESS_ROWS
EOF_HARNESSES

CHANGED=0
CHECK_RC=0
LINK_STATE=""

handle_one_link() {
    local hid="$1" lpath="$2" tpath="$3" dlink dtarget
    dlink="$(pretty_path "$lpath")"
    dtarget="$(pretty_path "$tpath")"
    LINK_STATE=""
    if [ -L "$lpath" ] && [ "$(readlink "$lpath")" = "$tpath" ]; then
        LINK_STATE="linked"
        [ "$MODE" = "check" ] || printf 'UNCHANGED %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
        return 0
    fi
    if [ -e "$lpath" ] || [ -L "$lpath" ]; then
        LINK_STATE="kept"
        [ "$MODE" = "check" ] || printf 'KEPT %s: %s\n' "$hid" "$dlink"
        return 0
    fi
    LINK_STATE="missing"
    case "$MODE" in
        dry-run)
            printf 'WOULD-LINK %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
            ;;
        apply)
            mkdir -p "$(dirname "$lpath")" || die 2 "cannot create directory for $lpath"
            ln -s "$tpath" "$lpath" || die 2 "cannot create symlink $lpath -> $tpath"
            CHANGED=$((10#$CHANGED + 1))
            LINK_STATE="linked"
            printf 'LINKED %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
            ;;
        check)
            ;;
    esac
}

while IFS=$'\t' read -r hid hhome hrules; do
    [ -n "$hid" ] || continue
    exp_home=""
    case "$hhome" in
        *'<'*|*'>'*) ;;
        *) exp_home="$(expand_reg_path "$hhome")" ;;
    esac

    if ! harness_setup "$hid" "$exp_home"; then
        if [ "$MODE" = "check" ]; then
            printf 'INFO %s: not set up\n' "$hid"
        else
            printf 'SKIP %s: not set up\n' "$hid"
        fi
        continue
    fi

    if [ "$hid" = "antigravity" ]; then
        agy_link="$HOME/.gemini/config/skills"
        agy_target="$AGENTS_SKILLS"
        if [ "$SKILL_COUNT" -gt "$SPARE" ]; then
            if [ -L "$agy_link" ] && [ "$(readlink "$agy_link")" = "$agy_target" ]; then
                case "$MODE" in
                    apply)
                        rm -f "$agy_link" || die 2 "cannot remove own link $agy_link"
                        CHANGED=$((10#$CHANGED + 1))
                        printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); REMOVED own link ~/.gemini/config/skills\n' "$SKILL_COUNT" "$SPARE"
                        ;;
                    dry-run)
                        printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); WOULD-REMOVE own link ~/.gemini/config/skills\n' "$SKILL_COUNT" "$SPARE"
                        ;;
                    check)
                        printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); own link ~/.gemini/config/skills should be removed\n' "$SKILL_COUNT" "$SPARE"
                        CHECK_RC=1
                        ;;
                esac
            elif [ -e "$agy_link" ] || [ -L "$agy_link" ]; then
                printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); KEPT ~/.gemini/config/skills\n' "$SKILL_COUNT" "$SPARE"
                [ "$MODE" != "check" ] || CHECK_RC=1
            else
                printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); no link created\n' "$SKILL_COUNT" "$SPARE"
                [ "$MODE" != "check" ] || CHECK_RC=1
            fi
        else
            handle_one_link "antigravity" "$agy_link" "$agy_target"
            if [ "$MODE" = "check" ]; then
                case "$LINK_STATE" in
                    linked) printf 'OK antigravity: ~/.gemini/config/skills -> ~/.agents/skills (%s/%s skills)\n' "$SKILL_COUNT" "$SPARE" ;;
                    kept) printf 'OK antigravity: KEPT ~/.gemini/config/skills\n' ;;
                    missing)
                        printf 'WARN antigravity: missing skills link ~/.gemini/config/skills -> ~/.agents/skills\n'
                        CHECK_RC=1
                        ;;
                esac
            fi
        fi
    elif [ "$hid" = "claude" ]; then
        cl_missing=""
        cl_unapproved=""
        cl_linked=0
        cl_kept=0
        if [ -n "$SHARED_SKILL_NAMES" ]; then
            while IFS= read -r sname; do
                [ -n "$sname" ] || continue
                cl_link="$HOME/.claude/skills/$sname"
                cl_target="$AGENTS_SKILLS/$sname"
                if is_approved_skill "$sname"; then
                    handle_one_link "claude" "$cl_link" "$cl_target"
                    case "$LINK_STATE" in
                        linked) cl_linked=$((cl_linked + 1)) ;;
                        kept) cl_kept=$((cl_kept + 1)) ;;
                        missing) cl_missing="${cl_missing:+$cl_missing, }$sname" ;;
                    esac
                else
                    if [ -L "$cl_link" ] && [ "$(readlink "$cl_link")" = "$cl_target" ]; then
                        if [ "$MODE" = "apply" ]; then
                            rm -f "$cl_link" || die 2 "cannot remove unapproved own link $cl_link"
                            CHANGED=$((10#$CHANGED + 1))
                        fi
                    fi
                    if [ "$MODE" = "check" ]; then
                        cl_unapproved="${cl_unapproved:+$cl_unapproved, }$sname"
                    else
                        printf 'NEEDS-APPROVAL claude: %s (not in scripts/lib/approved-user-scope.json)\n' "$sname"
                    fi
                fi
            done <<EOF_SKILLS
$SHARED_SKILL_NAMES
EOF_SKILLS
        fi
        if [ "$MODE" = "check" ]; then
            if [ -n "$cl_missing" ]; then
                printf 'WARN claude: missing skills link in ~/.claude/skills for: %s\n' "$cl_missing"
                CHECK_RC=1
            fi
            if [ -n "$cl_unapproved" ]; then
                printf 'WARN claude: NEEDS-APPROVAL in ~/.agents/skills (not on scripts/lib/approved-user-scope.json): %s\n' "$cl_unapproved"
                CHECK_RC=1
            fi
            if [ -z "$cl_missing" ] && [ -z "$cl_unapproved" ]; then
                printf 'OK claude: skills links current (%s linked, %s KEPT)\n' "$cl_linked" "$cl_kept"
            fi
        fi
    else
        skill_pairs="$(jq -r --arg id "$hid" '.harnesses[] | select(.id == $id) | .skills[] | select(.link != .target) | [.link, .target] | @tsv' "$REGISTRY")"
        if [ -z "$skill_pairs" ]; then
            if [ "$MODE" = "check" ]; then
                printf 'OK %s: native skills paths current\n' "$hid"
            else
                printf 'UNCHANGED %s: native skills paths\n' "$hid"
            fi
        else
            other_missing=0
            while IFS=$'\t' read -r slink starget; do
                [ -n "$slink" ] || continue
                exp_link="$(expand_reg_path "$slink")"
                exp_target="$(expand_reg_path "$starget")"
                handle_one_link "$hid" "$exp_link" "$exp_target"
                if [ "$MODE" = "check" ] && [ "$LINK_STATE" = "missing" ]; then
                    printf 'WARN %s: missing skills link %s -> %s\n' "$hid" "$(pretty_path "$exp_link")" "$(pretty_path "$exp_target")"
                    other_missing=1
                    CHECK_RC=1
                fi
            done <<EOF_OTHER
$skill_pairs
EOF_OTHER
            if [ "$MODE" = "check" ] && [ "$other_missing" -eq 0 ]; then
                printf 'OK %s: skills links current\n' "$hid"
            fi
        fi
    fi
done <<EOF_RUN
$HARNESS_ROWS
EOF_RUN

if [ "$MODE" = "check" ]; then
    exit "$CHECK_RC"
fi
if [ "$MODE" = "apply" ] && [ "$CHANGED" -eq 0 ]; then
    echo "harness-links: (no change)"
fi
exit 0

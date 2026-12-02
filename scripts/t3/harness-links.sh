#!/usr/bin/env bash
# scripts/t3/harness-links.sh - link shared user skills (~/.agents/skills) into set-up T3 harness homes.
#
# Usage: harness-links.sh [--dry-run | --apply | --check]
#   --dry-run  (default) print planned link actions; create and remove nothing.
#   --apply    link shared skills into set-up harness homes when the target exists, keeping
#              foreign files/links (KEPT), removing own Antigravity link when skill count exceeds
#              SPARE or own registry-target Claude link when dangling, and leaving unapproved
#              Claude user skills untouched with NEEDS-APPROVAL (C122-user-scope warns if linked).
#              A name on the list's agentsOnlySkills reaches only the harnesses that link the whole
#              ~/.agents/skills dir; Claude neither links it nor reports it.
#              Prints "(no change)" when nothing changed.
#   --check    print OK, INFO (not set up) or WARN lines per harness; exit 0 when every set-up
#              harness is linked, KEPT (non-dangling) or has no ~/.agents/skills source, 1 when a
#              link is missing or dangling, a registry target is missing, NEEDS-APPROVAL or > SPARE.
# Exit codes:
#   0  ok (all linked or KEPT; --apply and --dry-run also exit 0 on WARN / NEEDS-APPROVAL)
#   1  --check found a missing or dangling link, missing registry target, NEEDS-APPROVAL or SPARE block
#   2  usage, missing jq/node/python3, malformed registry/manifest/scope list, symlinked or unreadable home,
#      rules file link, whole-directory or cross-harness Claude skills link, or link target in a worktree or outside primary checkout / ~/.agents/skills
#   96 chokepoint seam guard refusal
# Seams (registered in scripts/chokepoints.json):
#   T3_HL_REGISTRY, T3_HL_MANIFEST, T3_HL_APPROVED_SCOPE, HIMMEL_PRIMARY_ROOT.
# Platform: POSIX bash 3.2+, jq (and node on --apply; python3 when /proc/self/fd is absent).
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
if [ "$MODE" = "apply" ]; then
    command -v node >/dev/null 2>&1 || die 2 "node is required for --apply"
    [ -d /proc/self/fd ] || command -v python3 >/dev/null 2>&1 || die 2 "python3 is required for --apply without /proc/self/fd"
fi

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
case "${HOME}${T3CODE_HOME:-}${HIMMEL_PRIMARY_ROOT:-}" in
    *[$'\001'-$'\010'$'\012'-$'\037'$'\177']*) die 2 "refusing control character in environment path" ;;
esac
HOME_TRIM="$HOME"
while [ "$HOME_TRIM" != "/" ] && [ "${HOME_TRIM%/}" != "$HOME_TRIM" ]; do
    HOME_TRIM="${HOME_TRIM%/}"
done
[ ! -L "$HOME_TRIM" ] || die 2 "refusing symlinked HOME: $HOME"
[ -d "$HOME_TRIM" ] && [ -r "$HOME_TRIM" ] && [ -x "$HOME_TRIM" ] || die 2 "unreadable HOME: $HOME"
HOME="$(cd -P "$HOME_TRIM" && pwd -P)" || die 2 "cannot canonicalize HOME"
[ "$HOME" != "/" ] || die 2 "refusing / as HOME"

T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
AGENTS_SKILLS="$HOME/.agents/skills"

ensure_real_dir_or_absent() {
    local p="$1" ptrim="$1"
    while [ "$ptrim" != "/" ] && [ "${ptrim%/}" != "$ptrim" ]; do
        ptrim="${ptrim%/}"
    done
    if [ -L "$ptrim" ]; then
        die 2 "refusing symlinked home or directory: $p"
    fi
    if [ -e "$ptrim" ]; then
        if [ ! -d "$ptrim" ] || [ ! -r "$ptrim" ] || [ ! -x "$ptrim" ]; then
            die 2 "unreadable or non-directory home: $p"
        fi
    fi
}

is_rules_basename() {
    local p="$1"
    while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do
        p="${p%/}"
    done
    case "${p##*/}" in
        AGENTS.md|GEMINI.md|CLAUDE.md) return 0 ;;
    esac
    return 1
}

symlink_points_to() {
    local raw=""
    [ -L "$1" ] || return 1
    raw="$(readlink "$1" && printf x)" || return 1
    raw="${raw%$'\n'x}"
    [ "$raw" = "$2" ]
}

resolve_follow() {
    local p="$1" dir link hops=0 rest=""
    while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
        rest="/${p##*/}$rest"
        p="$(dirname "$p")"
    done
    while [ -L "$p" ]; do
        [ "$hops" -lt 40 ] || return 1
        hops=$((hops + 1))
        dir="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
        link="$(readlink "$p" && printf x)" || return 1
        link="${link%$'\n'x}"
        case "$link" in /*) p="$link" ;; *) p="$dir/$link" ;; esac
        while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != "/" ] && [ "$p" != "." ]; do
            rest="/${p##*/}$rest"
            p="$(dirname "$p")"
        done
    done
    if [ -d "$p" ]; then
        p="$(cd -P "$p" 2>/dev/null && pwd -P)" || return 1
    else
        p="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)/${p##*/}" || return 1
    fi
    printf '%s%s' "${p%/}" "$rest"
}

validate_link_dest() {
    local dst="$1" parent real_parent cur
    case "$dst" in
        /*) ;;
        *) die 2 "link path must expand to an absolute path: $dst" ;;
    esac
    case "$dst" in
        *[$'\n\r']*) die 2 "refusing newline in link path" ;;
    esac
    case "$dst/" in
        *//*|*/./*|*/../*) die 2 "refusing dot or empty segment in link path: $dst" ;;
    esac
    case "$dst" in
        "$HOME/"?*) ;;
        *) die 2 "link parent lies outside HOME: $dst" ;;
    esac
    if is_rules_basename "$dst"; then
        die 2 "refusing rules file link destination: $dst"
    fi
    parent="$(dirname "$dst")"
    cur="$parent"
    while [ "$cur" != "$HOME" ] && [ "$cur" != "/" ] && [ "$cur" != "." ]; do
        ensure_real_dir_or_absent "$cur"
        cur="$(dirname "$cur")"
    done
    real_parent="$(resolve_follow "$parent")" || die 2 "cannot resolve link parent: $parent"
    case "$real_parent/" in
        "$HOME/"*) ;;
        *) die 2 "link parent lies outside HOME: $dst" ;;
    esac
}

PRIMARY_ROOT=""
resolve_primary_root() {
    local common="" ptrim=""
    if [ -n "${HIMMEL_PRIMARY_ROOT:-}" ]; then
        ptrim="${HIMMEL_PRIMARY_ROOT}"
        while [ "$ptrim" != "/" ] && [ "${ptrim%/}" != "$ptrim" ]; do
            ptrim="${ptrim%/}"
        done
        [ -d "$ptrim" ] && [ ! -L "$ptrim" ] || die 2 "invalid HIMMEL_PRIMARY_ROOT: ${HIMMEL_PRIMARY_ROOT}"
        PRIMARY_ROOT="$(cd -P "$ptrim" && pwd -P)" || die 2 "cannot resolve HIMMEL_PRIMARY_ROOT"
        if [ -f "$PRIMARY_ROOT/.git" ] || [ -L "$PRIMARY_ROOT/.git" ]; then
            die 2 "HIMMEL_PRIMARY_ROOT is a worktree, not a primary checkout: $PRIMARY_ROOT"
        fi
        return 0
    fi
    if command -v git >/dev/null 2>&1; then
        if common="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && [ -n "$common" ] && [ -d "$common" ]; then
            PRIMARY_ROOT="$(cd -P "$(dirname "$common")" && pwd -P)" || die 2 "cannot resolve primary checkout"
            return 0
        fi
    fi
    if [ -f "$REPO_ROOT/.git" ] || [ -L "$REPO_ROOT/.git" ]; then
        die 2 "cannot resolve primary checkout from worktree: $REPO_ROOT"
    fi
    PRIMARY_ROOT="$REPO_ROOT"
}

resolve_primary_root
case "$PRIMARY_ROOT" in
    /*) [ "$PRIMARY_ROOT" != "/" ] || die 2 "refusing / as primary root" ;;
    *) die 2 "failed to resolve primary root" ;;
esac
case "$HOME$T3_HOME$PRIMARY_ROOT" in
    *[$'\n\r']*) die 2 "refusing newline in environment path" ;;
esac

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
    case "$raw" in *[$'\n\r']*) die 2 "refusing newline in target path" ;; esac
    real="$(resolve_follow "$raw")" || die 2 "cannot resolve target path: $raw"
    if is_rules_basename "$raw" || is_rules_basename "$real"; then
        die 2 "refusing rules file link target: $raw"
    fi
    if is_worktree_path "$raw" || is_worktree_path "$real"; then
        die 2 "refusing link target inside a worktree: $raw"
    fi
    case "$raw/" in
        "$AGENTS_SKILLS/"*|"$PRIMARY_ROOT/"*) ;;
        *) die 2 "refusing link target outside primary checkout and ~/.agents/skills: $raw" ;;
    esac
    case "$real/" in
        "$AGENTS_SKILLS/"*|"$PRIMARY_ROOT/"*) return 0 ;;
    esac
    die 2 "refusing link target outside primary checkout and ~/.agents/skills: $raw"
}

EXP_PATH=""
expand_reg_path() {
    local p="$1"
    # shellcheck disable=SC2016
    case "$p" in
        \~) EXP_PATH="$HOME" ;;
        \~/*) EXP_PATH="$HOME/${p#\~/}" ;;
        '${T3CODE_HOME:-$HOME/.t3}') EXP_PATH="${T3_HOME%/}" ;;
        '${T3CODE_HOME:-$HOME/.t3}/'*) EXP_PATH="${T3_HOME%/}/${p#\$\{T3CODE_HOME:-\$HOME/.t3\}/}" ;;
        /*) EXP_PATH="$p" ;;
        ./*) EXP_PATH="$PRIMARY_ROOT/${p#./}" ;;
        *) EXP_PATH="$PRIMARY_ROOT/$p" ;;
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

[ -f "$REGISTRY" ] && [ -r "$REGISTRY" ] || die 2 "registry not readable: $REGISTRY"
REGISTRY_JSON="$(cat "$REGISTRY")" || die 2 "cannot read registry: $REGISTRY"
jq -es '
    def path: type == "string" and length > 0 and ((explode | any((. < 32 and . != 9) or . == 127)) | not);
    length == 1 and (.[0] |
        type == "object"
        and keys == ["harnesses", "version"]
        and .version == 1
        and (.harnesses | type == "array" and length > 0 and all(.[];
            type == "object"
            and keys == ["home", "id", "mcp", "rulesHome", "skills"]
            and (.id | path and test("\\A[a-z0-9][a-z0-9_-]*\\z"))
            and (.home | path)
            and (.rulesHome == null or (.rulesHome | path))
            and (.skills | type == "array" and all(.[];
                type == "object" and keys == ["link", "target"] and (.link | path) and (.target | path)))
            and (.mcp | type == "array" and all(.[];
                type == "object" and keys == ["path"] and (.path | path))))))
' <<< "$REGISTRY_JSON" >/dev/null 2>&1 || die 2 "malformed harness registry: $REGISTRY"

[ -f "$MANIFEST_FILE" ] && [ -r "$MANIFEST_FILE" ] || die 2 "manifest file not readable: $MANIFEST_FILE"
MANIFEST_TEXT="$(cat "$MANIFEST_FILE")" || die 2 "cannot read manifest file: $MANIFEST_FILE"
spare_all="$(grep -c '^SPARE=' <<< "$MANIFEST_TEXT" || true)"
spare_line="$(grep -E '^SPARE=[0-9]{1,6}$' <<< "$MANIFEST_TEXT" || true)"
spare_ok="$(printf '%s\n' "$spare_line" | grep -c '^SPARE=[0-9][0-9]*$' || true)"
if [ "$spare_all" -ne 1 ] || [ "$spare_ok" -ne 1 ]; then
    die 2 "expected one ^SPARE=[0-9]{1,6}$ line in $MANIFEST_FILE"
fi
SPARE="${spare_line#SPARE=}"
SPARE=$((10#$SPARE))

[ -f "$APPROVED_SCOPE" ] && [ -r "$APPROVED_SCOPE" ] || die 2 "approved user scope not readable: $APPROVED_SCOPE"
APPROVED_JSON="$(cat "$APPROVED_SCOPE")" || die 2 "cannot read approved user scope: $APPROVED_SCOPE"
jq -es '
    length == 1 and (.[0] |
        type == "object"
        and (.skills | type == "array")
        and all(.skills[]; type == "string" and ((explode | any(. < 32 or . == 127)) | not) and test("\\A[A-Za-z0-9._-]+\\z"))
        and ((has("agentsOnlySkills") | not) or (.agentsOnlySkills | type == "array"))
        and all((.agentsOnlySkills // [])[]; type == "string" and ((explode | any(. < 32 or . == 127)) | not) and test("\\A[A-Za-z0-9._-]+\\z")))
' <<< "$APPROVED_JSON" >/dev/null 2>&1 || die 2 "malformed approved user scope file: $APPROVED_SCOPE"
APPROVED_SKILLS="$(jq -r '.skills[]' <<< "$APPROVED_JSON")" || die 2 "cannot parse approved skills: $APPROVED_SCOPE"
AGENTS_ONLY_SKILLS="$(jq -r '(.agentsOnlySkills // [])[]' <<< "$APPROVED_JSON")" || die 2 "cannot parse agents-only skills: $APPROVED_SCOPE"

is_agents_only_skill() {
    case $'\n'"$AGENTS_ONLY_SKILLS"$'\n' in
        *$'\n'"$1"$'\n'*) return 0 ;;
    esac
    return 1
}

is_approved_skill() {
    case $'\n'"$APPROVED_SKILLS"$'\n' in
        *$'\n'"$1"$'\n'*) return 0 ;;
    esac
    return 1
}

ensure_real_dir_or_absent "$HOME/.agents"
ensure_real_dir_or_absent "$AGENTS_SKILLS"

SHARED_SKILL_ARR=()
SKILL_COUNT=0
if [ -d "$AGENTS_SKILLS" ]; then
    LC_COLLATE=C
    for entry in "$AGENTS_SKILLS"/*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        ename="${entry##*/}"
        case "$ename" in .*|*'/'*) continue ;; esac
        case "$ename" in *[$'\001'-$'\037'$'\177']*) die 2 "refusing control character in skill name" ;; esac
        validate_target "$entry"
        [ -e "$entry" ] || continue
        SHARED_SKILL_ARR+=("$ename")
    done
    SKILL_COUNT="${#SHARED_SKILL_ARR[@]}"
fi

RAW_HR="$(jq -r '.harnesses[] | .id, .home, (.rulesHome // "")' <<< "$REGISTRY_JSON" && printf x)" || die 2 "cannot read harnesses"
RAW_HR="${RAW_HR%x}"
HR_ID=()
HR_HOME=()
HR_RULES=()
while IFS= read -r hid && IFS= read -r hhome && IFS= read -r hrules; do
    [ -n "$hid" ] || continue
    HR_ID+=("$hid")
    HR_HOME+=("$hhome")
    HR_RULES+=("$hrules")
done <<< "${RAW_HR%$'\n'}"

[ "${#HR_ID[@]}" -gt 0 ] || die 2 "cannot read harnesses"

for idx in "${!HR_ID[@]}"; do
    hid="${HR_ID[$idx]}"
    hhome="${HR_HOME[$idx]}"
    hrules="${HR_RULES[$idx]}"
    case "$hhome" in
        *'<'*|*'>'*)
            if [ "$hid" = "antigravity" ]; then
                ensure_real_dir_or_absent "${T3_HOME%/}/userdata/providers/antigravity"
            else
                die 2 "unresolved home placeholder for $hid: $hhome"
            fi
            ;;
        *)
            expand_reg_path "$hhome"
            exp_home="$EXP_PATH"
            ensure_real_dir_or_absent "$exp_home"
            ;;
    esac
    if [ -n "$hrules" ]; then
        expand_reg_path "$hrules"
        exp_rules="$EXP_PATH"
        ensure_real_dir_or_absent "$exp_rules"
    fi
    if [ "$hid" = "antigravity" ]; then
        ensure_real_dir_or_absent "$HOME/.gemini"
        ensure_real_dir_or_absent "$HOME/.gemini/config"
    elif [ "$hid" = "claude" ]; then
        ensure_real_dir_or_absent "$HOME/.claude/skills"
    fi
done

RAW_VP="$(jq -r '.harnesses[] | .id as $id | .skills[] | $id, .link, .target' <<< "$REGISTRY_JSON" && printf x)" || die 2 "cannot read skill pairs"
RAW_VP="${RAW_VP%x}"
VP_HID=()
VP_LINK=()
VP_TARGET=()
while [ -n "$RAW_VP" ] && IFS= read -r phid && IFS= read -r slink && IFS= read -r starget; do
    [ -n "$phid" ] || continue
    if is_rules_basename "$slink" || is_rules_basename "$starget"; then
        die 2 "refusing rules file link in $phid: $slink -> $starget"
    fi
    [ "$slink" != "$starget" ] || continue
    if [ "$phid" = "antigravity" ]; then
        # shellcheck disable=SC2016
        case "$slink" in
            '${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity/<sha256(instance-id)>/'*)
                case "$starget" in \~/*) continue ;; esac
                ;;
        esac
    fi
    case "$slink$starget" in *'<'*|*'>'*) die 2 "unresolved placeholder in skill link for $phid: $slink -> $starget" ;; esac
    expand_reg_path "$slink"
    exp_link="$EXP_PATH"
    expand_reg_path "$starget"
    exp_target="$EXP_PATH"
    validate_link_dest "$exp_link"
    validate_target "$exp_target"
    case "$exp_link" in
        "$HOME/.claude"|"$HOME/.claude/skills")
            die 2 "refusing whole-directory claude skills link: $exp_link"
            ;;
        "$HOME/.claude/skills/"*)
            [ "$phid" = "claude" ] || die 2 "refusing cross-harness link into ~/.claude/skills from $phid: $exp_link"
            ;;
    esac
    VP_HID+=("$phid")
    VP_LINK+=("$exp_link")
    VP_TARGET+=("$exp_target")
done <<< "${RAW_VP%$'\n'}"

CHANGED=0
CHECK_RC=0
LINK_STATE=""

atomic_symlink() {
    node -e '
        const fs = require("fs");
        const cp = require("child_process");
        const home = process.argv[1], target = process.argv[2], linkPath = process.argv[3];
        if (!home.startsWith("/") || home === "/" || !linkPath.startsWith(home + "/")) process.exit(2);
        const homeParts = home.slice(1).split("/");
        const allParts = linkPath.slice(1).split("/");
        const leaf = allParts.pop();
        if (!leaf || homeParts.some((p) => !p || p === "." || p === "..") || allParts.some((p) => !p || p === "." || p === "..")) process.exit(2);
        if (allParts.length < homeParts.length || homeParts.some((hp, i) => allParts[i] !== hp)) process.exit(2);
        const flags = fs.constants.O_RDONLY | fs.constants.O_DIRECTORY | fs.constants.O_NOFOLLOW;
        if (fs.existsSync("/proc/self/fd")) {
            let dfd = -1;
            try {
                dfd = fs.openSync("/", flags);
                for (let i = 0; i < allParts.length; i++) {
                    const seg = allParts[i];
                    const segPath = "/proc/self/fd/" + dfd + "/" + seg;
                    let nextFd = -1;
                    try {
                        nextFd = fs.openSync(segPath, flags);
                    } catch (e) {
                        if (i >= homeParts.length && e && e.code === "ENOENT") {
                            try {
                                fs.mkdirSync(segPath, 0o755);
                            } catch (me) {
                                if (!me || me.code !== "EEXIST") process.exit(2);
                            }
                            nextFd = fs.openSync(segPath, flags);
                        } else {
                            process.exit(2);
                        }
                    }
                    fs.closeSync(dfd);
                    dfd = nextFd;
                }
                const dstPath = "/proc/self/fd/" + dfd + "/" + leaf;
                try {
                    fs.symlinkSync(target, dstPath);
                    process.stdout.write("linked");
                } catch (e) {
                    if (e && e.code === "EEXIST") {
                        const st = fs.lstatSync(dstPath);
                        if (st.isSymbolicLink() && fs.readlinkSync(dstPath) === target) {
                            process.stdout.write("unchanged");
                        } else {
                            process.stdout.write("kept");
                        }
                    } else {
                        process.exit(2);
                    }
                }
            } catch {
                process.exit(2);
            } finally {
                if (dfd >= 0) {
                    try { fs.closeSync(dfd); } catch {}
                }
            }
        } else {
            const py = [
                "import errno, os, stat, sys",
                "home, target, link_path = sys.argv[1], sys.argv[2], sys.argv[3]",
                "hp = home[1:].split(\"/\")",
                "ap = link_path[1:].split(\"/\")",
                "leaf = ap.pop()",
                "flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW",
                "dfd = os.open(\"/\", flags)",
                "try:",
                "    for i, seg in enumerate(ap):",
                "        try:",
                "            nfd = os.open(seg, flags, dir_fd=dfd)",
                "        except FileNotFoundError:",
                "            if i < len(hp): sys.exit(2)",
                "            try: os.mkdir(seg, 0o755, dir_fd=dfd)",
                "            except FileExistsError: pass",
                "            nfd = os.open(seg, flags, dir_fd=dfd)",
                "        os.close(dfd); dfd = nfd",
                "    try:",
                "        os.symlink(target, leaf, dir_fd=dfd)",
                "        sys.stdout.write(\"linked\")",
                "    except FileExistsError:",
                "        st = os.lstat(leaf, dir_fd=dfd)",
                "        if stat.S_ISLNK(st.st_mode) and os.readlink(leaf, dir_fd=dfd) == target:",
                "            sys.stdout.write(\"unchanged\")",
                "        else:",
                "            sys.stdout.write(\"kept\")",
                "except Exception:",
                "    sys.exit(2)",
                "finally:",
                "    os.close(dfd)"
            ].join("\n");
            const r = cp.spawnSync("python3", ["-c", py, home, target, linkPath], { encoding: "utf8" });
            if (r.error || r.status !== 0) process.exit(2);
            process.stdout.write(r.stdout);
        }
    ' "$HOME" "$1" "$2"
}

atomic_unlink_own() {
    node -e '
        const fs = require("fs");
        const cp = require("child_process");
        const home = process.argv[1], expected = process.argv[2], linkPath = process.argv[3], danglingOnly = process.argv[4] === "1";
        if (!home.startsWith("/") || home === "/" || !linkPath.startsWith(home + "/")) process.exit(2);
        const homeParts = home.slice(1).split("/");
        const allParts = linkPath.slice(1).split("/");
        const leaf = allParts.pop();
        if (!leaf || homeParts.some((p) => !p || p === "." || p === "..") || allParts.some((p) => !p || p === "." || p === "..")) process.exit(2);
        if (allParts.length < homeParts.length || homeParts.some((hp, i) => allParts[i] !== hp)) process.exit(2);
        const flags = fs.constants.O_RDONLY | fs.constants.O_DIRECTORY | fs.constants.O_NOFOLLOW;
        if (fs.existsSync("/proc/self/fd")) {
            let dfd = -1;
            try {
                dfd = fs.openSync("/", flags);
                for (let i = 0; i < allParts.length; i++) {
                    let nextFd = -1;
                    try {
                        nextFd = fs.openSync("/proc/self/fd/" + dfd + "/" + allParts[i], flags);
                    } catch (e) {
                        if (i >= homeParts.length && e && e.code === "ENOENT") {
                            process.stdout.write("absent");
                            process.exit(0);
                        }
                        process.exit(2);
                    }
                    fs.closeSync(dfd);
                    dfd = nextFd;
                }
                const dstPath = "/proc/self/fd/" + dfd + "/" + leaf;
                let st;
                try {
                    st = fs.lstatSync(dstPath);
                } catch (e) {
                    if (e && e.code === "ENOENT") { process.stdout.write("absent"); process.exit(0); }
                    process.exit(2);
                }
                if (!st.isSymbolicLink() || fs.readlinkSync(dstPath) !== expected) {
                    process.stdout.write("kept");
                    process.exit(0);
                }
                if (danglingOnly) {
                    let live = false;
                    try {
                        fs.statSync(dstPath);
                        live = true;
                    } catch (se) {
                        if (!se || (se.code !== "ENOENT" && se.code !== "ELOOP" && se.code !== "ENOTDIR")) process.exit(2);
                    }
                    if (live) {
                        process.stdout.write("live");
                        process.exit(0);
                    }
                }
                const qName = ".himmel-unlink-" + process.pid + "-" + require("crypto").randomBytes(6).toString("hex");
                const qPath = "/proc/self/fd/" + dfd + "/" + qName;
                try {
                    fs.renameSync(dstPath, qPath);
                } catch (e) {
                    if (e && e.code === "ENOENT") { process.stdout.write("absent"); process.exit(0); }
                    process.exit(2);
                }
                let verdict = "removed";
                try {
                    if (!fs.lstatSync(qPath).isSymbolicLink() || fs.readlinkSync(qPath) !== expected) {
                        verdict = "kept";
                    } else if (danglingOnly) {
                        try {
                            fs.statSync(qPath);
                            verdict = "live";
                        } catch (se) {
                            if (!se || (se.code !== "ENOENT" && se.code !== "ELOOP" && se.code !== "ENOTDIR")) verdict = "error";
                        }
                    }
                } catch {
                    verdict = "error";
                }
                if (verdict === "removed") {
                    fs.unlinkSync(qPath);
                } else {
                    try {
                        if (fs.lstatSync(qPath).isDirectory()) {
                            fs.mkdirSync(dstPath);
                            fs.renameSync(qPath, dstPath);
                        } else {
                            fs.linkSync(qPath, dstPath);
                            fs.unlinkSync(qPath);
                        }
                    } catch {
                        process.stderr.write("harness-links: " + linkPath + " changed during removal; it is kept as " + qName + " beside it\n");
                    }
                    if (verdict === "error") process.exit(2);
                }
                process.stdout.write(verdict);
            } catch {
                process.exit(2);
            } finally {
                if (dfd >= 0) {
                    try { fs.closeSync(dfd); } catch {}
                }
            }
        } else {
            const py = [
                "import errno, os, stat, sys",
                "home, expected, link_path, dangling_only = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == \"1\"",
                "hp = home[1:].split(\"/\")",
                "ap = link_path[1:].split(\"/\")",
                "leaf = ap.pop()",
                "flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW",
                "dfd = os.open(\"/\", flags)",
                "try:",
                "    for i, seg in enumerate(ap):",
                "        try:",
                "            nfd = os.open(seg, flags, dir_fd=dfd)",
                "        except FileNotFoundError:",
                "            if i < len(hp): sys.exit(2)",
                "            sys.stdout.write(\"absent\"); sys.exit(0)",
                "        os.close(dfd); dfd = nfd",
                "    try:",
                "        st = os.lstat(leaf, dir_fd=dfd)",
                "    except FileNotFoundError:",
                "        sys.stdout.write(\"absent\"); sys.exit(0)",
                "    if not stat.S_ISLNK(st.st_mode) or os.readlink(leaf, dir_fd=dfd) != expected:",
                "        sys.stdout.write(\"kept\"); sys.exit(0)",
                "    if dangling_only:",
                "        live = False",
                "        try:",
                "            os.stat(leaf, dir_fd=dfd); live = True",
                "        except OSError as oe:",
                "            if oe.errno not in (errno.ENOENT, errno.ELOOP, errno.ENOTDIR): sys.exit(2)",
                "        if live:",
                "            sys.stdout.write(\"live\"); sys.exit(0)",
                "    q = \".himmel-unlink-%d-%s\" % (os.getpid(), os.urandom(6).hex())",
                "    try:",
                "        os.rename(leaf, q, src_dir_fd=dfd, dst_dir_fd=dfd)",
                "    except FileNotFoundError:",
                "        sys.stdout.write(\"absent\"); sys.exit(0)",
                "    verdict = \"removed\"",
                "    try:",
                "        if not stat.S_ISLNK(os.lstat(q, dir_fd=dfd).st_mode) or os.readlink(q, dir_fd=dfd) != expected:",
                "            verdict = \"kept\"",
                "        elif dangling_only:",
                "            try:",
                "                os.stat(q, dir_fd=dfd); verdict = \"live\"",
                "            except OSError as oe:",
                "                if oe.errno not in (errno.ENOENT, errno.ELOOP, errno.ENOTDIR): verdict = \"error\"",
                "    except OSError:",
                "        verdict = \"error\"",
                "    if verdict == \"removed\":",
                "        os.unlink(q, dir_fd=dfd)",
                "    else:",
                "        try:",
                "            if stat.S_ISDIR(os.lstat(q, dir_fd=dfd).st_mode):",
                "                os.mkdir(leaf, dir_fd=dfd)",
                "                os.rename(q, leaf, src_dir_fd=dfd, dst_dir_fd=dfd)",
                "            else:",
                "                os.link(q, leaf, src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)",
                "                os.unlink(q, dir_fd=dfd)",
                "        except OSError:",
                "            sys.stderr.write(\"harness-links: %s changed during removal; it is kept as %s beside it\\n\" % (link_path, q))",
                "        if verdict == \"error\": sys.exit(2)",
                "    sys.stdout.write(verdict)",
                "except SystemExit:",
                "    raise",
                "except Exception:",
                "    sys.exit(2)",
                "finally:",
                "    os.close(dfd)"
            ].join("\n");
            const r = cp.spawnSync("python3", ["-c", py, home, expected, linkPath, danglingOnly ? "1" : "0"], { encoding: "utf8" });
            if (r.stderr) process.stderr.write(r.stderr);
            if (r.error || r.status !== 0) process.exit(2);
            process.stdout.write(r.stdout);
        }
    ' "$HOME" "$1" "$2" "$3"
}

REG_TARGET=""
is_registry_own_link() {
    local hid="$1" lpath="$2" pidx
    REG_TARGET=""
    for pidx in "${!VP_HID[@]}"; do
        if [ "${VP_HID[$pidx]}" = "$hid" ] && [ "${VP_LINK[$pidx]}" = "$lpath" ] && symlink_points_to "$lpath" "${VP_TARGET[$pidx]}"; then
            REG_TARGET="${VP_TARGET[$pidx]}"
            return 0
        fi
    done
    return 1
}

handle_one_link() {
    local hid="$1" lpath="$2" tpath="$3" dlink dtarget res
    dlink="$(pretty_path "$lpath")"
    dtarget="$(pretty_path "$tpath")"
    LINK_STATE=""
    if symlink_points_to "$lpath" "$tpath"; then
        if [ -e "$lpath" ]; then
            LINK_STATE="linked"
            [ "$MODE" = "check" ] || printf 'UNCHANGED %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
        else
            LINK_STATE="dangling_own"
            [ "$MODE" = "check" ] || printf 'WARN %s: dangling skills link %s -> %s (target missing)\n' "$hid" "$dlink" "$dtarget"
        fi
        return 0
    fi
    if [ -L "$lpath" ] || [ -e "$lpath" ]; then
        if [ -e "$lpath" ]; then
            LINK_STATE="kept"
            [ "$MODE" = "check" ] || printf 'KEPT %s: %s\n' "$hid" "$dlink"
        else
            LINK_STATE="dangling_kept"
            [ "$MODE" = "check" ] || printf 'WARN %s: KEPT dangling skills link %s (target missing)\n' "$hid" "$dlink"
        fi
        return 0
    fi
    if [ ! -e "$tpath" ]; then
        LINK_STATE="target_missing"
        if [ "$MODE" != "check" ]; then
            if [ "$tpath" = "$AGENTS_SKILLS" ]; then
                printf 'SKIP %s: target %s missing; no link created\n' "$hid" "$dtarget"
            else
                printf 'WARN %s: target %s missing; no link created for %s\n' "$hid" "$dtarget" "$dlink"
            fi
        fi
        return 0
    fi
    LINK_STATE="missing"
    case "$MODE" in
        dry-run)
            printf 'WOULD-LINK %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
            ;;
        apply)
            res="$(atomic_symlink "$tpath" "$lpath")" || die 2 "cannot create symlink $lpath -> $tpath"
            case "$res" in
                linked)
                    CHANGED=$((10#$CHANGED + 1))
                    LINK_STATE="linked"
                    printf 'LINKED %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
                    ;;
                unchanged)
                    if [ -e "$lpath" ]; then
                        LINK_STATE="linked"
                        printf 'UNCHANGED %s: %s -> %s\n' "$hid" "$dlink" "$dtarget"
                    else
                        LINK_STATE="dangling_own"
                        printf 'WARN %s: dangling skills link %s -> %s (target missing)\n' "$hid" "$dlink" "$dtarget"
                    fi
                    ;;
                kept)
                    if [ -e "$lpath" ]; then
                        LINK_STATE="kept"
                        printf 'KEPT %s: %s\n' "$hid" "$dlink"
                    else
                        LINK_STATE="dangling_kept"
                        printf 'WARN %s: KEPT dangling skills link %s (target missing)\n' "$hid" "$dlink"
                    fi
                    ;;
                *)
                    die 2 "unexpected symlink state for $lpath"
                    ;;
            esac
            ;;
        check)
            ;;
    esac
}

for idx in "${!HR_ID[@]}"; do
    hid="${HR_ID[$idx]}"
    hhome="${HR_HOME[$idx]}"
    exp_home=""
    case "$hhome" in
        *'<'*|*'>'*) ;;
        *)
            expand_reg_path "$hhome"
            exp_home="$EXP_PATH"
            ;;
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
            if symlink_points_to "$agy_link" "$agy_target"; then
                case "$MODE" in
                    apply)
                        ures="$(atomic_unlink_own "$agy_target" "$agy_link" 0)" || die 2 "cannot remove own link $agy_link"
                        if [ "$ures" = "removed" ]; then
                            CHANGED=$((10#$CHANGED + 1))
                            printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); REMOVED own link ~/.gemini/config/skills\n' "$SKILL_COUNT" "$SPARE"
                        elif [ "$ures" = "kept" ]; then
                            printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); KEPT ~/.gemini/config/skills\n' "$SKILL_COUNT" "$SPARE"
                        else
                            printf 'WARN antigravity: ~/.agents/skills has %s skills (> SPARE=%s); no link created\n' "$SKILL_COUNT" "$SPARE"
                        fi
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
                    target_missing) printf 'OK antigravity: ~/.agents/skills absent; no link needed\n' ;;
                    dangling_own)
                        printf 'WARN antigravity: dangling skills link ~/.gemini/config/skills -> ~/.agents/skills (target missing)\n'
                        CHECK_RC=1
                        ;;
                    dangling_kept)
                        printf 'WARN antigravity: KEPT dangling skills link ~/.gemini/config/skills (target missing)\n'
                        CHECK_RC=1
                        ;;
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
        cl_dangling=""
        cl_seen_dangling=$'\n'
        cl_removed_own=$'\n'
        cl_linked=0
        cl_kept=0
        if [ -d "$HOME/.claude/skills" ]; then
            LC_COLLATE=C
            for cl_entry in "$HOME/.claude/skills"/* "$HOME/.claude/skills"/.[!.]* "$HOME/.claude/skills"/..?*; do
                [ -L "$cl_entry" ] || continue
                [ ! -e "$cl_entry" ] || continue
                cname="${cl_entry##*/}"
                case "$cname" in
                    *[$'\001'-$'\037'$'\177']*) die 2 "refusing control character in claude skill entry" ;;
                esac
                if is_registry_own_link "claude" "$cl_entry"; then
                    case "$MODE" in
                        apply)
                            ures="$(atomic_unlink_own "$REG_TARGET" "$cl_entry" 1)" || die 2 "cannot remove dangling own link $cl_entry"
                            if [ "$ures" = "removed" ]; then
                                CHANGED=$((10#$CHANGED + 1))
                                cl_removed_own="${cl_removed_own}${cl_entry}"$'\n'
                                printf 'REMOVED claude: %s (dangling)\n' "$(pretty_path "$cl_entry")"
                            elif [ "$ures" = "kept" ]; then
                                cl_seen_dangling="${cl_seen_dangling}${cl_entry}"$'\n'
                                printf 'WARN claude: KEPT dangling skills link %s\n' "$(pretty_path "$cl_entry")"
                            fi
                            ;;
                        dry-run)
                            cl_seen_dangling="${cl_seen_dangling}${cl_entry}"$'\n'
                            printf 'WOULD-REMOVE claude: %s (dangling)\n' "$(pretty_path "$cl_entry")"
                            ;;
                        check)
                            cl_seen_dangling="${cl_seen_dangling}${cl_entry}"$'\n'
                            cl_dangling="${cl_dangling:+$cl_dangling, }$cname"
                            ;;
                    esac
                else
                    cl_seen_dangling="${cl_seen_dangling}${cl_entry}"$'\n'
                    case "$MODE" in
                        apply|dry-run)
                            printf 'WARN claude: KEPT dangling skills link %s\n' "$(pretty_path "$cl_entry")"
                            ;;
                        check)
                            cl_dangling="${cl_dangling:+$cl_dangling, }$cname"
                            ;;
                    esac
                fi
            done
        fi
        cl_seen_unapproved=$'\n'
        for pidx in "${!VP_HID[@]}"; do
            [ "${VP_HID[$pidx]}" = "claude" ] || continue
            exp_link="${VP_LINK[$pidx]}"
            exp_target="${VP_TARGET[$pidx]}"
            case "$exp_link" in
                "$HOME/.claude/skills/"*)
                    cl_rel="${exp_link#"$HOME/.claude/skills/"}"
                    cl_top="${cl_rel%%/*}"
                    is_agents_only_skill "$cl_top" && continue
                    if ! is_approved_skill "$cl_top"; then
                        case "$cl_seen_unapproved" in
                            *$'\n'"$cl_top"$'\n'*) ;;
                            *)
                                cl_seen_unapproved="${cl_seen_unapproved}${cl_top}"$'\n'
                                if [ "$MODE" = "check" ]; then
                                    cl_unapproved="${cl_unapproved:+$cl_unapproved, }$cl_top"
                                else
                                    printf 'NEEDS-APPROVAL claude: %s (not in scripts/lib/approved-user-scope.json; C122-user-scope warns if linked)\n' "$cl_top"
                                fi
                                ;;
                        esac
                        continue
                    fi
                    ;;
            esac
            case "$cl_seen_dangling$cl_removed_own" in
                *$'\n'"$exp_link"$'\n'*) continue ;;
            esac
            handle_one_link "claude" "$exp_link" "$exp_target"
            case "$LINK_STATE" in
                linked) cl_linked=$((10#$cl_linked + 1)) ;;
                kept) cl_kept=$((10#$cl_kept + 1)) ;;
                missing) cl_missing="${cl_missing:+$cl_missing, }$(pretty_path "$exp_link")" ;;
                target_missing)
                    if [ "$exp_target" != "$AGENTS_SKILLS" ]; then
                        cl_missing="${cl_missing:+$cl_missing, }$(pretty_path "$exp_link") (target missing)"
                    fi
                    ;;
                dangling_own|dangling_kept)
                    cl_dangling="${cl_dangling:+$cl_dangling, }$(pretty_path "$exp_link")"
                    cl_seen_dangling="${cl_seen_dangling}${exp_link}"$'\n'
                    ;;
            esac
        done
        if [ "${#SHARED_SKILL_ARR[@]}" -gt 0 ]; then
            for sname in "${SHARED_SKILL_ARR[@]}"; do
                is_agents_only_skill "$sname" && continue
                cl_link="$HOME/.claude/skills/$sname"
                cl_target="$AGENTS_SKILLS/$sname"
                if is_approved_skill "$sname"; then
                    case "$cl_seen_dangling" in
                        *$'\n'"$cl_link"$'\n'*) continue ;;
                    esac
                    handle_one_link "claude" "$cl_link" "$cl_target"
                    case "$LINK_STATE" in
                        linked) cl_linked=$((10#$cl_linked + 1)) ;;
                        kept) cl_kept=$((10#$cl_kept + 1)) ;;
                        missing) cl_missing="${cl_missing:+$cl_missing, }$sname" ;;
                        dangling_own|dangling_kept)
                            cl_dangling="${cl_dangling:+$cl_dangling, }$sname"
                            cl_seen_dangling="${cl_seen_dangling}${cl_link}"$'\n'
                            ;;
                    esac
                else
                    case "$cl_seen_unapproved" in
                        *$'\n'"$sname"$'\n'*) continue ;;
                    esac
                    cl_seen_unapproved="${cl_seen_unapproved}${sname}"$'\n'
                    if [ "$MODE" = "check" ]; then
                        cl_unapproved="${cl_unapproved:+$cl_unapproved, }$sname"
                    else
                        printf 'NEEDS-APPROVAL claude: %s (not in scripts/lib/approved-user-scope.json; C122-user-scope warns if linked)\n' "$sname"
                    fi
                fi
            done
        fi
        if [ "$MODE" = "check" ]; then
            if [ -n "$cl_missing" ]; then
                printf 'WARN claude: missing skills link in ~/.claude/skills for: %s\n' "$cl_missing"
                CHECK_RC=1
            fi
            if [ -n "$cl_unapproved" ]; then
                printf 'WARN claude: NEEDS-APPROVAL (not on scripts/lib/approved-user-scope.json): %s\n' "$cl_unapproved"
                CHECK_RC=1
            fi
            if [ -n "$cl_dangling" ]; then
                printf 'WARN claude: dangling skills link in ~/.claude/skills for: %s\n' "$cl_dangling"
                CHECK_RC=1
            fi
            if [ -z "$cl_missing" ] && [ -z "$cl_unapproved" ] && [ -z "$cl_dangling" ]; then
                printf 'OK claude: skills links current (%s linked, %s KEPT)\n' "$cl_linked" "$cl_kept"
            fi
        fi
    else
        other_found=0
        other_bad=0
        for pidx in "${!VP_HID[@]}"; do
            [ "${VP_HID[$pidx]}" = "$hid" ] || continue
            other_found=1
            exp_link="${VP_LINK[$pidx]}"
            exp_target="${VP_TARGET[$pidx]}"
            handle_one_link "$hid" "$exp_link" "$exp_target"
            if [ "$MODE" = "check" ]; then
                case "$LINK_STATE" in
                    missing)
                        printf 'WARN %s: missing skills link %s -> %s\n' "$hid" "$(pretty_path "$exp_link")" "$(pretty_path "$exp_target")"
                        other_bad=1
                        CHECK_RC=1
                        ;;
                    dangling_own)
                        printf 'WARN %s: dangling skills link %s -> %s (target missing)\n' "$hid" "$(pretty_path "$exp_link")" "$(pretty_path "$exp_target")"
                        other_bad=1
                        CHECK_RC=1
                        ;;
                    dangling_kept)
                        printf 'WARN %s: KEPT dangling skills link %s (target missing)\n' "$hid" "$(pretty_path "$exp_link")"
                        other_bad=1
                        CHECK_RC=1
                        ;;
                    target_missing)
                        if [ "$exp_target" != "$AGENTS_SKILLS" ]; then
                            printf 'WARN %s: missing skills target %s for %s\n' "$hid" "$(pretty_path "$exp_target")" "$(pretty_path "$exp_link")"
                            other_bad=1
                            CHECK_RC=1
                        fi
                        ;;
                esac
            fi
        done
        if [ "$other_found" -eq 0 ]; then
            if [ "$MODE" = "check" ]; then
                printf 'OK %s: native skills paths current\n' "$hid"
            else
                printf 'UNCHANGED %s: native skills paths\n' "$hid"
            fi
        elif [ "$MODE" = "check" ] && [ "$other_bad" -eq 0 ]; then
            printf 'OK %s: skills links current\n' "$hid"
        fi
    fi
done

if [ "$MODE" = "check" ]; then
    exit "$CHECK_RC"
fi
if [ "$MODE" = "apply" ] && [ "$CHANGED" -eq 0 ]; then
    echo "harness-links: (no change)"
fi
exit 0

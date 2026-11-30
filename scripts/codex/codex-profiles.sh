#!/usr/bin/env bash
# scripts/codex/codex-profiles.sh - give T3 Code a Codex provider instance per himmel profile
# (codex_<name>) that starts on the same skills as the Antigravity profile of that name.
#
# T3 gives every non-default Codex instance its own sign-in file and shares everything else with
# the Codex home, so skills cannot differ per home. A profile's skills therefore ship as one
# generated plugin, himmel-<name>@himmel-codex-profiles, that stays disabled in config.toml; the
# instance's launch arguments enable it for that instance's threads only.
#
# Usage: codex-profiles.sh [--dry-run | --apply | --check | --smoke | --list] [--profile <name>]...
#        codex-profiles.sh --launch-args <name>
#        codex-profiles.sh --exec <name> [-- <codex arguments>...]
#   --list         print the registry's profile names, one per line, and nothing else.
#   --dry-run      (default) print, per profile, the plugin, its launch arguments and skills, and whether
#                  the plugin folder is current. Writes nothing and runs no codex command.
#   --apply        for each profile: copy the profile's skills into <root>/plugins/himmel-<name> (hooks
#                  removed, paths rewritten for the skills named in rewriteSkills), write its .mcp.json
#                  and plugin.json, refresh <root>/.claude-plugin/marketplace.json, register the
#                  marketplace with `codex plugin marketplace add` when absent, install the plugin with
#                  `codex plugin add` (after `codex plugin remove` when an older build is installed)
#                  and write it disabled in config.toml. Every profile is built before any is written.
#   --check        one line per profile: "OK codex_<name>", or "NOT OK codex_<name>; <reason>..." with rc 1.
#                  OK means the plugin folder equals what --apply would generate now, the marketplace and
#                  plugin are installed at that build, and config.toml has the plugin disabled. Writes
#                  nothing. A skill that cannot be built is a reason, not an abort.
#   --smoke        one PASS, FAIL or INFO line per link a thread on the profile needs: the plugin, the skills
#                  (`codex debug prompt-input` with the launch arguments must list every profile skill and
#                  every himmel-ops skill and no skills-budget warning), the read fence (a control read of the
#                  shadow auth.json through the Codex hook adapter must be denied), the T3 instance, its
#                  .t3.instance_allowlist entry and the sign-in (INFO only, never opened). rc 0 iff no FAIL.
#   --launch-args  print the launchArgs value of the codex_<name> instance, and nothing else.
#   --exec         run the codex CLI on the profile: codex <launch arguments> <arguments after -->. Refuses
#                  (rc 1) unless --check would print OK. Example: --exec creative -- exec "<prompt>".
#   --profile      limit to one registry profile (repeatable); default is every profile.
# Registry: scripts/codex/codex-profiles.json. A profile names the Antigravity profile to start from
# (fromAgy), skills to drop by name (dropSkills), local skills to add ({path, include}, path inside this
# repo), MCP servers for the plugin (mcpServers, and optionalMcpServers that are skipped when their
# command is not on PATH) and plugins to enable beside it (enablePlugins, name@marketplace). The skills
# come from `antigravity-profiles.sh --resolve --profile <fromAgy>`. Every skill is copied, never linked,
# because plugin install is not shown to follow symlinks; a skill holding a symlink is refused.
# Fence: a skill, or the root, that resolves under <T3 home>/userdata/providers/codex or under the Codex
# home is refused with rc 3 and nothing is written (the himmel read fence guards those paths).
# Codex home: ${CODEX_HOME:-$HOME/.codex}. T3 home: ${T3CODE_HOME:-$HOME/.t3}. Root: ~/.himmel/codex-profiles.
# rc 0 ok; rc 1 --check or --smoke not satisfied, --exec refused (a ready --exec replaces this process, so
# its rc is codex's own); rc 2 usage / missing jq or codex / malformed registry or skill / resolver or
# codex command failure; rc 3 fence refusal, including one the Antigravity resolver reports (nothing written);
# rc 96 seam guard refusal, in every mode (a registered seam differs from the session's launch
# environment on the anchor copy, or the guard lib is missing; nothing run).
# Env seams (tests): T3_CP_REGISTRY (registry; default codex-profiles.json beside this script),
# T3_CP_AGY_PROFILES (the Antigravity resolver; default scripts/t3/antigravity-profiles.sh),
# HIMMEL_CODEX_PROFILE_ROOT (the generated marketplace). Registered in scripts/chokepoints.json: on the
# anchor checkout a value that differs from the Claude session's launch environment exits 96.
# Platform: POSIX bash 3.2+, jq, the codex CLI (every mode but --list, --dry-run and --launch-args) and, to read
# and edit config.toml (--check, --smoke, --apply), python3 3.11+ with tomllib: an edit is kept only when the
# parsed result equals the old settings plus enabled = false for the one plugin.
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
ROOT="${HIMMEL_CODEX_PROFILE_ROOT:-$HOME/.himmel/codex-profiles}"
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"
CFG="$CODEX_HOME_DIR/config.toml"
T3_HOME="${T3CODE_HOME:-$HOME/.t3}"
ADAPTER="$REPO_ROOT/.codex/codex-hook-adapter.sh"
MARKET="himmel-codex-profiles"
die() { echo "codex-profiles: $2" >&2; exit "$1"; }

MODE=""
SELECTED=""
EXEC_ARGS=()
ONE=""
set_mode() { [ -z "$MODE" ] || [ "$MODE" = "$1" ] || die 2 "only one of --dry-run, --apply, --check, --smoke, --list, --launch-args, --exec"; MODE="$1"; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run|--apply|--check|--smoke|--list) set_mode "${1#--}"; shift ;;
        --launch-args|--exec)
            set_mode "${1#--}"
            [ $# -ge 2 ] || die 2 "$1 needs a profile name"
            ONE="$2"; shift 2
            if [ "$MODE" = exec ]; then
                [ "${1:-}" != -- ] || shift
                EXEC_ARGS=("$@")
                break
            fi ;;
        --profile) [ $# -ge 2 ] || die 2 "--profile needs a name"; SELECTED="$SELECTED $2"; shift 2 ;;
        *) die 2 "usage: codex-profiles.sh [--dry-run | --apply | --check | --smoke | --list] [--profile <name>]... | --launch-args <name> | --exec <name> [-- <codex arguments>...] (got '$1')" ;;
    esac
done
MODE="${MODE:-dry-run}"
[ -z "$ONE" ] || [ -z "$SELECTED" ] || die 2 "--$MODE takes no --profile"

command -v jq >/dev/null 2>&1 || die 2 "jq is required"
[ -f "$REGISTRY" ] || die 2 "registry not found: $REGISTRY"
# shellcheck disable=SC2016
REGISTRY_OK='
  def names: type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$"));
  def servers: type == "object" and all(keys[]; test("^[A-Za-z0-9._-]+$")) and all(.[]; type == "object");
  (.profiles | type == "object" and length > 0)
  and ((.rewriteSkills // []) | names)
  and all(.profiles | to_entries[];
        (.key | test("^[A-Za-z0-9._-]+$"))
        and (.value | type == "object"
          and (.fromAgy | type == "string" and test("^[A-Za-z0-9._-]+$"))
          and ((.dropSkills // []) | names)
          and ((.localSkills // []) | type == "array" and all(.[]; type == "object" and (.path | type == "string")
                and (.include | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+$")))))
          and ((.mcpServers // {}) | servers)
          and ((.optionalMcpServers // {}) | servers)
          and ((.enablePlugins // []) | type == "array" and all(.[]; type == "string" and test("^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+$")))))'
jq -e "$REGISTRY_OK" "$REGISTRY" >/dev/null 2>&1 \
    || die 2 "registry is malformed (see the header of codex-profiles.sh): $REGISTRY"
ALL="$(jq -r '.profiles | keys_unsorted[]' "$REGISTRY")" || die 2 "cannot list registry profiles"
for p in $ALL; do
    case "$p" in relay|*_relay) die 2 "profile name '$p' is reserved (it collides with a relay copy id)" ;; esac
done

if [ "$MODE" = list ]; then
    [ -z "$SELECTED" ] || die 2 "--list takes no --profile"
    printf '%s\n' "$ALL"
    exit 0
fi

sel_of() { printf 'himmel-%s@%s' "$1" "$MARKET"; }
launch_ids() { sel_of "$1"; printf '\n'; jq -r --arg p "$1" '.profiles[$p].enablePlugins // [] | .[]' "$REGISTRY"; }
launch_args_str() {
    local id out=""
    for id in $(launch_ids "$1"); do out="$out${out:+ }-c plugins.\"$id\".enabled=true"; done
    printf '%s' "$out"
}
set_launch_argv() {
    local id
    LA=()
    for id in $(launch_ids "$1"); do LA+=(-c "plugins.$id.enabled=true"); done
}
one_profile() { printf '%s\n' "$ALL" | grep -qxF -- "$1" || die 2 "no profile '$1' in $REGISTRY"; }

if [ "$MODE" = launch-args ]; then
    one_profile "$ONE"
    launch_args_str "$ONE"; printf '\n'
    exit 0
fi

if [ "$MODE" = exec ]; then
    one_profile "$ONE"
    SELECTED="$ONE"
elif [ -z "$SELECTED" ]; then
    SELECTED="$ALL"
else
    for p in $SELECTED; do one_profile "$p"; done
fi
for p in $SELECTED; do
    case "$p" in ''|*[!A-Za-z0-9._-]*) die 2 "bad profile name '$p'" ;; esac
done

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die 2 "cannot load prim.sh"
WORK="$(tmpdir)" || die 2 "cannot create a scratch dir"
trap 'rm -rf "$WORK"' EXIT
CODEX="$(command -v codex 2>/dev/null)" || CODEX=""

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
PROV_RAW="${T3_HOME%/}/userdata/providers/codex"
PROV_REAL="$(canon "$PROV_RAW")" || die 2 "cannot resolve $PROV_RAW"
HOME_RAW="${CODEX_HOME_DIR%/}"
HOME_REAL="$(canon "$HOME_RAW")" || die 2 "cannot resolve $HOME_RAW"
fence_check() {
    local raw="$1" real q
    real="$(canon "$raw")" || die 2 "cannot resolve $raw"
    for q in "$raw" "$real"; do
        case "$q/" in
            "$PROV_RAW"/*|"$PROV_REAL"/*|"$HOME_RAW"/*|"$HOME_REAL"/*)
                echo "codex-profiles: REFUSED - $raw resolves under $PROV_REAL or $HOME_REAL (the himmel read fence guards them)" >&2
                exit 3 ;;
        esac
    done
}

resolve_locals() {
    local p="$1" out="$2" US row rpath names dir name n i=0
    US="$(printf '\037')"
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
            printf '%s\t%s\n' "$dir" "$name" >> "$out"
        done
    done
}

resolve_pairs() {
    local p="$1" out="$2" from rc bad dup dir name
    from="$(jq -r --arg p "$p" '.profiles[$p].fromAgy' "$REGISTRY")"
    bash "$AGY" --resolve --profile "$from" > "$WORK/$p.agy" 2> "$WORK/$p.agy.err"; rc=$?
    cat "$WORK/$p.agy.err" >&2
    [ "$rc" != 3 ] || exit 3
    [ "$rc" = 0 ] || die 2 "profile '$p': cannot resolve the skills of Antigravity profile '$from' (rc $rc)"
    bad="$(awk -F'\t' 'NF != 2 || $1 !~ /^\// || $2 !~ /^[A-Za-z0-9._-]+$/ || $2 == "." || $2 == ".."' "$WORK/$p.agy")"
    [ -z "$bad" ] || die 2 "profile '$p': the resolver printed a line that is not <directory><TAB><name>: $bad"
    jq -r --arg p "$p" '.profiles[$p].dropSkills // [] | .[]' "$REGISTRY" > "$WORK/$p.drop"
    awk -F'\t' -v prof="$p" 'FILENAME == ARGV[1] { want[++c] = $0; next } { have[$2] = 1 } END { for (i = 1; i <= c; i++) if (!(want[i] in have)) printf "codex-profiles: profile %c%s%c: dropSkills name %c%s%c matched no skill\n", 39, prof, 39, 39, want[i], 39 > "/dev/stderr" }' "$WORK/$p.drop" "$WORK/$p.agy"
    awk -F'\t' 'FILENAME == ARGV[1] { drop[$0] = 1; next } !($2 in drop)' "$WORK/$p.drop" "$WORK/$p.agy" > "$out" || die 2 "profile '$p': dropSkills filter failed"
    resolve_locals "$p" "$out"
    while IFS="$(printf '\t')" read -r dir name; do
        [ -n "$dir" ] || continue
        fence_check "$dir"
        fence_check "$dir/$name"
        [ -d "$dir/$name" ] && [ -f "$dir/$name/SKILL.md" ] && [ ! -L "$dir/$name" ] || die 2 "profile '$p': skill '$name' under $dir is not a directory with a SKILL.md"
        [ -z "$(find "$dir/$name" -type l | head -n 1)" ] || die 2 "profile '$p': skill '$name' holds a symlink; it is copied, never linked"
    done < "$out"  # read-sink-ok: the caller's own scratch pairs file under $WORK, never caller text
    dup="$(awk -F'\t' 'seen[$2]++ { print $2 }' "$out" | head -n 1)"
    [ -z "$dup" ] || die 2 "profile '$p': two skills are named '$dup'"
}

strip_hooks() {
    awk '{ line = $0; sub(/\r$/, "", line) }
         NR == 1 && line == "---" { fm = 1; print; next }
         fm && line == "---" { fm = 0; skip = 0; print; next }
         fm && line ~ /^["\047]?hooks["\047]?[ \t]*:/ { skip = 1; next }
         fm && skip && (line ~ /^[ \t]/ || line ~ /^$/ || line ~ /^#/) { next }
         { skip = 0; print }' "$1" > "$1.new" && cat "$1.new" > "$1" && rm -f "$1.new"
}

rewrite_markdown() {
    local f
    # shellcheck disable=SC2016 # the $ in these sed patterns is a literal dollar sign
    while IFS= read -r f; do
        sed -E -e 's#\$\{?CLAUDE_PLUGIN_ROOT\}?/skills/[A-Za-z0-9._-]+#<skill folder>#g' \
               -e 's#\$\{?CLAUDE_(PLUGIN_ROOT|SKILL_DIR)\}?#<skill folder>#g' \
               -e 's#\$\{?CLAUDE_PROJECT_DIR\}?#<project folder>#g' \
               -e 's#CLAUDE_(PLUGIN_ROOT|SKILL_DIR|PROJECT_DIR)#<skill folder>#g' \
               -e 's#(~|\$HOME|\$\{HOME\})/\.claude/#\1/.codex/#g' \
               -e 's#\.claude/#.agents/#g' "$f" > "$f.new" && cat "$f.new" > "$f" && rm -f "$f.new"
    done < <(find "$1" -type f -name '*.md')
}

build_mcp() {
    local p="$1" n cmd avail=""
    for n in $(jq -r --arg p "$p" '(.profiles[$p].optionalMcpServers // {}) | keys[]' "$REGISTRY"); do
        cmd="$(jq -r --arg p "$p" --arg n "$n" '.profiles[$p].optionalMcpServers[$n].command // ""' "$REGISTRY")"
        if [ -n "$cmd" ] && ! command -v "$cmd" >/dev/null 2>&1; then
            echo "codex-profiles: skip optional MCP server '$n': $cmd is not on PATH" >&2
            continue
        fi
        avail="$avail $n"
    done
    jq -S -n --arg p "$p" --arg avail "$avail" --slurpfile r "$REGISTRY" '
        $r[0].profiles[$p] as $pr
        | (($pr.optionalMcpServers // {}) | with_entries(select(.key as $k | ($avail | split(" ") | index($k)) != null)))
          + ($pr.mcpServers // {})
        | if length == 0 then empty else {mcpServers: .} end'
}

tree_digest() {
    (cd "$1" && {
        find . -type f ! -path ./.claude-plugin/plugin.json | LC_ALL=C sort | tr '\n' '\0' | xargs -0 cksum
        find . -type f -perm -u+x ! -path ./.claude-plugin/plugin.json | LC_ALL=C sort
    } | cksum | cut -d' ' -f1)
}

build_profile() {
    local p="$1" dir name from rw ver pd pairs
    pd="$WORK/gen/plugins/himmel-$p"; pairs="$WORK/$p.pairs"
    : > "$pairs"
    resolve_pairs "$p" "$pairs"
    from="$(jq -r --arg p "$p" '.profiles[$p].fromAgy' "$REGISTRY")"
    rm -rf "$pd"
    mkdir -p "$pd/.claude-plugin" "$pd/skills" || die 2 "cannot create $pd"
    while IFS="$(printf '\t')" read -r dir name; do
        [ -n "$dir" ] || continue
        cp -RP "$dir/$name" "$pd/skills/$name" || die 2 "cannot copy skill '$name' from $dir"
        strip_hooks "$pd/skills/$name/SKILL.md" || die 2 "cannot strip hooks from skill '$name'"
        rw="$(jq -r --arg n "$name" '(.rewriteSkills // []) | index($n) != null' "$REGISTRY")"
        [ "$rw" != true ] || rewrite_markdown "$pd/skills/$name"
    done < "$pairs"  # read-sink-ok: the caller's own scratch pairs file under $WORK, never caller text
    build_mcp "$p" > "$pd/.mcp.json" || die 2 "cannot build .mcp.json for '$p'"
    [ -s "$pd/.mcp.json" ] || rm -f "$pd/.mcp.json"
    ver="0.1.$(tree_digest "$pd")"
    jq -n -S --arg n "himmel-$p" --arg v "$ver" --arg d "himmel $p profile for Codex: the skills of the Antigravity '$from' profile and a GPT prompting guide. Generated by scripts/codex/codex-profiles.sh; do not edit. No hooks." \
        '{name: $n, version: $v, description: $d}' > "$pd/.claude-plugin/plugin.json" || die 2 "cannot write plugin.json for '$p'"
}

build_all() {
    local p rc
    for p in $SELECTED; do
        ( build_profile "$p" ) 2> "$WORK/$p.build.err"; rc=$?
        if [ "$rc" = 3 ]; then cat "$WORK/$p.build.err" >&2; exit 3; fi
        if [ "$STRICT_BUILD" = 1 ]; then cat "$WORK/$p.build.err" >&2; fi
        if [ "$rc" != 0 ] && [ "$STRICT_BUILD" = 1 ]; then exit "$rc"; fi
        [ "$rc" = 0 ] || : > "$WORK/$p.failed" || die 2 "cannot record the failed build of '$p' in $WORK"
    done
}

marketplace_json() {
    local d
    for d in "$1"/plugins/*/; do
        [ -f "${d}.claude-plugin/plugin.json" ] || continue
        jq -c '{name: .name, source: ("./plugins/" + .name), description: .description}' "${d}.claude-plugin/plugin.json"
    done | jq -s -S --arg m "$MARKET" '{name: $m, owner: {name: "himmel"}, plugins: (sort_by(.name))}'
}

skill_names() {
    local d
    for d in "$1"/*/; do [ -d "$d" ] && basename "$d"; done | LC_ALL=C sort
}

gen_version() { jq -r .version "$WORK/gen/plugins/himmel-$1/.claude-plugin/plugin.json"; }

load_codex_state() {
    CODEX_ERR=""
    "$CODEX" plugin marketplace list > "$WORK/mkt.list" 2> "$WORK/mkt.err" || CODEX_ERR="codex plugin marketplace list failed: $(head -n 1 "$WORK/mkt.err")"
    "$CODEX" plugin list > "$WORK/plug.list" 2> "$WORK/plug.err" || CODEX_ERR="${CODEX_ERR:-codex plugin list failed: $(head -n 1 "$WORK/plug.err")}"
}
market_registered() { awk -v n="$MARKET" '$1 == n { f = 1 } END { exit f ? 0 : 1 }' "$WORK/mkt.list"; }
codex_list_row() { awk -v s="$1" '$1 == s && !f { print; f = 1 }' "$WORK/plug.list"; }
row_installed() { printf '%s\n' "$1" | grep -Eq '(^|[[:space:]])installed([[:space:],]|$)'; }
row_at() {
    local re
    re="$(printf '%s' "$2" | sed 's/\./\\./g')"
    printf '%s\n' "$1" | grep -Eq "(^|[^0-9.])${re}([^0-9.]|\$)"
}
exec_files() { (cd "$1" && find . -type f -perm -u+x | LC_ALL=C sort); }
plugin_current() {
    [ -d "$1" ] && [ -z "$(find "$1" -type l | head -n 1)" ] && diff -r "$2" "$1" >/dev/null 2>&1 \
        && [ "$(exec_files "$1")" = "$(exec_files "$2")" ]
}

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # gnu-ok: BSD fallback on the same line

have_tomllib() { command -v python3 >/dev/null 2>&1 && python3 -I -c 'import tomllib' >/dev/null 2>&1; }

plugin_state() {
    [ -f "$CFG" ] || return 1
    have_tomllib || return 2
    python3 -I -c 'import sys, tomllib; d = tomllib.load(open(sys.argv[1], "rb")); sys.exit(0 if d.get("plugins", {}).get(sys.argv[2], {}).get("enabled") is False else 1)' "$CFG" "$1" >/dev/null 2>&1
}

disabled_candidate() {
    local sel="$1" src="$CFG"
    have_tomllib || die 2 "python3 with tomllib (Python 3.11 or newer) is needed to edit $CFG safely; $CFG is as it was, so set enabled = false in [plugins.\"$sel\"] by hand"
    [ -f "$CFG" ] || src=/dev/null
    awk -v hdr="[plugins.\"$sel\"]" '
        function ishdr(l,   n) { n = l; sub(/#.*$/, "", n); sub(/[ \t\r]+$/, "", n); return n == hdr }
        ishdr($0) { insec = 1; seen = 1; print; next }
        /^[ \t]*\[/ { if (insec && !done) { print "enabled = false"; done = 1 } insec = 0 }
        insec && /^[ \t]*enabled[ \t]*=/ { if (!done) { print "enabled = false"; done = 1 } next }
        { print }
        END { if (insec && !done) print "enabled = false"; if (!seen) { if (NR > 0) print ""; print hdr; print "enabled = false" } }' "$src" > "$WORK/config.new" || die 2 "cannot edit $CFG"
    python3 -I -c 'import sys, tomllib
old = tomllib.load(open(sys.argv[1], "rb"))
new = tomllib.load(open(sys.argv[2], "rb"))
old.setdefault("plugins", {}).setdefault(sys.argv[3], {})["enabled"] = False
sys.exit(0 if old == new else 1)' "$src" "$WORK/config.new" "$sel" >/dev/null 2>&1 \
        || die 2 "the edit that sets enabled = false in $CFG did not parse to the same settings plus that one change (the file may use a header form or string this script cannot edit); $CFG is as it was, so set enabled = false in [plugins.\"$sel\"] by hand"
}

write_disabled() {
    local sel="$1" mode
    mkdir -p "$(dirname "$CFG")" || die 2 "cannot create $(dirname "$CFG")"
    [ -f "$CFG" ] || : > "$CFG" || die 2 "cannot create $CFG"
    disabled_candidate "$sel"
    if [ -L "$CFG" ]; then
        cat "$WORK/config.new" > "$CFG" || die 2 "cannot write $CFG"
    else
        mode="$(mode_of "$CFG")" || die 2 "cannot read the mode of $CFG; nothing written"
        atomic_write "$CFG" < "$WORK/config.new" || die 2 "cannot write $CFG"
        chmod "$mode" "$CFG" || die 2 "cannot restore the mode of $CFG"
    fi
}

check_profile() {
    local p="$1" sel pd gd row
    WHY=""
    sel="$(sel_of "$p")"; pd="$ROOT/plugins/himmel-$p"; gd="$WORK/gen/plugins/himmel-$p"
    if [ -L "$ROOT" ] || [ -L "$ROOT/plugins" ] || [ -L "$pd" ]; then WHY="$WHY; the profile root or plugin folder is a symlink"
    elif [ ! -d "$pd" ]; then WHY="$WHY; plugin missing"
    elif ! plugin_current "$pd" "$gd"; then WHY="$WHY; plugin folder differs from what apply would generate, or holds a symlink"
    fi
    if ! jq -e --arg n "himmel-$p" '(.plugins // []) | map(.name) | index($n) != null' "$ROOT/.claude-plugin/marketplace.json" >/dev/null 2>&1; then
        WHY="$WHY; marketplace.json does not list himmel-$p"
    fi
    if [ -z "$CODEX" ]; then
        WHY="$WHY; the codex CLI is not on PATH"
    else
        load_codex_state
        if [ -n "$CODEX_ERR" ]; then
            WHY="$WHY; $CODEX_ERR"
        elif ! market_registered; then
            WHY="$WHY; marketplace $MARKET is not registered"
        else
            row="$(codex_list_row "$sel")"
            if [ -z "$row" ] || ! row_installed "$row"; then WHY="$WHY; plugin $sel is not installed"
            elif ! row_at "$row" "$(gen_version "$p")"; then WHY="$WHY; plugin $sel is installed at another build"; fi
        fi
    fi
    if have_tomllib; then
        plugin_state "$sel" || WHY="$WHY; plugin $sel is not written disabled in $CFG"
    else
        WHY="$WHY; cannot read $CFG: python3 with tomllib (Python 3.11 or newer) is not on PATH"
    fi
}

built() { [ -d "$WORK/gen/plugins/himmel-$1" ] && [ ! -e "$WORK/$1.failed" ]; }

check_built() {
    if built "$1"; then check_profile "$1"; return; fi
    WHY="; cannot build the plugin: $(head -n 1 "$WORK/$1.build.err")"
    [ -d "$ROOT/plugins/himmel-$1" ] || WHY="; plugin missing$WHY"
}

smoke_line() {
    printf '%s %s: %s\n' "$1" "$2" "$3"
    [ "$1" = FAIL ] && SMOKE_RC=1
    return 0
}

run_smoke() {
    local p id sel gd names n omitted missing base text flat prc auth payload out hrc dec t shadow row
    SMOKE_RC=0
    # shellcheck source=../lib/timeout-bin.sh
    . "$HERE/../lib/timeout-bin.sh"
    for p in $SELECTED; do
        id="codex_$p"; sel="$(sel_of "$p")"; gd="$WORK/gen/plugins/himmel-$p"
        echo "== $id"
        if ! built "$p"; then
            smoke_line FAIL plugin "cannot build the plugin: $(head -n 1 "$WORK/$p.build.err")"
            continue
        fi
        check_profile "$p"
        if [ -z "$WHY" ]; then smoke_line PASS plugin "$sel is generated, registered, installed and disabled"
        else smoke_line FAIL plugin "${WHY#; } (run --apply --profile $p)"; fi
        if [ -z "$CODEX" ]; then
            smoke_line FAIL skills "the codex CLI is not on PATH"
        else
            set_launch_argv "$p"
            text="$("$CODEX" debug prompt-input "${LA[@]}" smoke 2>"$WORK/pi.err")"; prc=$?
            flat="$(printf '%s' "$text" | jq -r '.. | strings' 2>/dev/null)" || flat="$text"
            [ -n "$flat" ] || flat="$text"
            names="$(skill_names "$gd/skills")"
            base="$(for n in "$REPO_ROOT"/marketplace/plugins/himmel-ops/skills/*/; do [ -f "${n}SKILL.md" ] && basename "$n"; done)"
            omitted=0
            printf '%s\n' "$flat" | grep -qi 'budget was exceeded' && omitted=1
            grep -qi 'budget was exceeded' "$WORK/pi.err" && omitted=1
            missing=""
            for n in $names $base; do
                printf '%s\n' "$flat" | grep -qF -- "/skills/$n/SKILL.md" || missing="$missing $n"
            done
            if [ "$prc" != 0 ]; then smoke_line FAIL skills "codex debug prompt-input exited rc=$prc: $(head -n 1 "$WORK/pi.err")"
            elif [ "$omitted" = 1 ]; then smoke_line FAIL skills "the skills context budget was exceeded, so skills were omitted from the prompt (raise max_context_tokens or drop skills in the registry)"
            elif [ -n "$missing" ]; then smoke_line FAIL skills "not listed in the prompt:$missing"
            else smoke_line PASS skills "$(printf '%s\n' "$names" | grep -c .) profile skills and $(printf '%s\n' "$base" | grep -c .) himmel-ops skills listed, none omitted"; fi
        fi
        shadow="$T3_HOME/userdata/providers/codex/$id/shadow"
        auth="$shadow/auth.json"
        if [ ! -f "$ADAPTER" ]; then
            smoke_line FAIL hooks "the Codex hook adapter $ADAPTER is missing"
        elif ! jq -e '[.hooks.PreToolUse[]? | select(if has("matcher") then (.matcher | type == "string" and (. as $m | "Read" | test($m))) else true end) | .hooks[]?.command] | any(contains("block-read-secrets.sh"))' "$REPO_ROOT/.codex/hooks.json" >/dev/null 2>&1; then
            smoke_line FAIL hooks ".codex/hooks.json has no PreToolUse Read entry that runs block-read-secrets.sh, so the read fence does not fire in a Codex thread"
        else
            payload="$(jq -cn --arg p "$auth" '{hook_event_name: "PreToolUse", tool_name: "Read", tool_input: {file_path: $p}}')"
            out="$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REPO_ROOT" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 30} bash "$ADAPTER" block-read-secrets.sh 2>/dev/null)"; hrc=$?
            dec="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // .permissionDecision // empty' 2>/dev/null)"
            if [ "$dec" = deny ] && [ "$hrc" -eq 0 ]; then smoke_line PASS hooks "the Codex hook adapter is wired; a control read of the shadow auth.json was denied"
            else smoke_line FAIL hooks "a control read of the shadow auth.json was not denied (decision: ${dec:-none}, rc $hrc)"; fi
        fi
        t="$T3_HOME/userdata/settings.json"
        if [ -f "$t" ] && jq -e --arg i "$id" --arg a "$(launch_args_str "$p")" '(.providerInstances // {})[$i] | type == "object" and .driver == "codex" and (.enabled != false) and ((.config.launchArgs // "") == $a)' "$t" >/dev/null 2>&1; then
            smoke_line PASS instance "$id is an enabled instance in T3's settings with this profile's launch arguments"
        else
            smoke_line FAIL instance "T3's settings has no enabled $id with this profile's launch arguments (run: bash scripts/t3/provider-instances.sh --apply --settings-file $t)"
        fi
        t="$HOME/.himmel/config.json"
        if [ -f "$t" ] && jq -e --arg i "$id" '(.t3.instance_allowlist // null) | type == "array" and index($i) != null' "$t" >/dev/null 2>&1; then
            smoke_line PASS allowlist "$id is in .t3.instance_allowlist"
        else
            smoke_line FAIL allowlist "$id is not in .t3.instance_allowlist of ~/.himmel/config.json (paste the line provider-instances.sh printed)"
        fi
        if [ -n "$CODEX" ] && [ -z "${CODEX_ERR:-}" ]; then
            for n in $(jq -r --arg p "$p" '.profiles[$p].enablePlugins // [] | .[]' "$REGISTRY"); do
                row="$(codex_list_row "$n")"
                if [ -n "$row" ] && row_installed "$row"; then smoke_line INFO plugin "$n is installed"
                else smoke_line INFO plugin "$n is not an installed plugin in codex plugin list; its tools are missing until it is (it needs the ChatGPT sign-in)"; fi
            done
        fi
        if [ -f "$auth" ] && [ ! -L "$auth" ]; then smoke_line INFO login "$id has its own sign-in (the file is not opened)"
        else smoke_line INFO login "$id has no sign-in yet: start a thread on it in T3 and sign in with ChatGPT; free Higgsfield generations need that sign-in"; fi
    done
    exit "$SMOKE_RC"
}

STRICT_BUILD=1
case "$MODE" in check|smoke|exec) STRICT_BUILD=0 ;; esac
fence_check "$ROOT"
if [ "$MODE" = apply ] || [ "$MODE" = dry-run ] || [ "$MODE" = check ] || [ "$MODE" = smoke ] || [ "$MODE" = exec ]; then
    mkdir -p "$WORK/gen/plugins" || die 2 "cannot create a scratch dir"
    build_all
fi
[ "$MODE" != smoke ] || run_smoke

RC=0
case "$MODE" in
    dry-run)
        for p in $SELECTED; do
            pd="$ROOT/plugins/himmel-$p"
            printf '== codex_%s\nplugin: %s\nfolder: %s (' "$p" "$(sel_of "$p")" "$pd"
            if [ ! -d "$pd" ]; then printf 'absent'
            elif plugin_current "$pd" "$WORK/gen/plugins/himmel-$p"; then printf 'current'
            else printf 'differs from what apply would generate'; fi
            names="$(skill_names "$WORK/gen/plugins/himmel-$p/skills")"
            printf ')\nlaunchArgs: %s\nskills (%s): %s\n' "$(launch_args_str "$p")" "$(printf '%s\n' "$names" | grep -c .)" "$(printf '%s' "$names" | tr '\n' ' ')"
            if [ -f "$WORK/gen/plugins/himmel-$p/.mcp.json" ]; then printf 'mcp servers: %s\n' "$(jq -r '.mcpServers | keys | join(" ")' "$WORK/gen/plugins/himmel-$p/.mcp.json")"; fi
            printf 'apply would: write the plugin folder, register marketplace %s if absent, install %s, and write it disabled in %s\n' "$MARKET" "$(sel_of "$p")" "$CFG"
        done
        ;;
    check)
        for p in $SELECTED; do
            check_built "$p"
            if [ -z "$WHY" ]; then echo "OK codex_$p"; else echo "NOT OK codex_$p$WHY"; RC=1; fi
        done
        ;;
    exec)
        p="$ONE"
        check_built "$p"
        if [ -n "$WHY" ]; then echo "codex-profiles: codex_$p is not ready$WHY" >&2; exit 1; fi
        set_launch_argv "$p"
        rm -rf "$WORK"
        exec "$CODEX" ${LA[@]+"${LA[@]}"} ${EXEC_ARGS[@]+"${EXEC_ARGS[@]}"}
        ;;
    apply)
        [ -n "$CODEX" ] || die 2 "the codex CLI is not on PATH"
        [ ! -L "$ROOT" ] && [ ! -L "$ROOT/plugins" ] && [ ! -L "$ROOT/.claude-plugin" ] || die 2 "$ROOT or a folder in it is a symlink; refusing"
        load_codex_state
        [ -z "$CODEX_ERR" ] || die 2 "$CODEX_ERR; nothing written"
        for p in $SELECTED; do disabled_candidate "$(sel_of "$p")"; done
        mkdir -p "$ROOT/plugins" "$ROOT/.claude-plugin" || die 2 "cannot create $ROOT"
        for p in $SELECTED; do
            pd="$ROOT/plugins/himmel-$p"
            [ ! -L "$pd" ] || die 2 "$pd is a symlink; refusing"
            if plugin_current "$pd" "$WORK/gen/plugins/himmel-$p"; then
                echo "UNCHANGED $pd"
            else
                rm -rf "$pd"
                cp -RP "$WORK/gen/plugins/himmel-$p" "$pd" || die 2 "cannot write $pd"
                echo "WROTE $pd"
            fi
        done
        marketplace_json "$ROOT" > "$WORK/marketplace.json" || die 2 "cannot build marketplace.json"
        if [ -f "$ROOT/.claude-plugin/marketplace.json" ] && [ ! -L "$ROOT/.claude-plugin/marketplace.json" ] && cmp -s "$WORK/marketplace.json" "$ROOT/.claude-plugin/marketplace.json"; then
            echo "UNCHANGED $ROOT/.claude-plugin/marketplace.json"
        else
            atomic_write "$ROOT/.claude-plugin/marketplace.json" < "$WORK/marketplace.json" || die 2 "cannot write marketplace.json"
            echo "WROTE $ROOT/.claude-plugin/marketplace.json"
        fi
        if market_registered; then
            echo "UNCHANGED marketplace $MARKET is registered"
        else
            "$CODEX" plugin marketplace add "$ROOT" > "$WORK/codex.out" 2>&1 || { cat "$WORK/codex.out" >&2; die 2 "codex plugin marketplace add failed"; }
            echo "REGISTERED marketplace $MARKET -> $ROOT"
            load_codex_state
            [ -z "$CODEX_ERR" ] || die 2 "$CODEX_ERR"
        fi
        for p in $SELECTED; do
            sel="$(sel_of "$p")"; ver="$(gen_version "$p")"
            row="$(codex_list_row "$sel")"
            if [ -n "$row" ] && row_installed "$row" && row_at "$row" "$ver"; then
                echo "UNCHANGED $sel is installed at $ver"
            else
                if [ -n "$row" ] && row_installed "$row"; then
                    "$CODEX" plugin remove "$sel" > "$WORK/codex.out" 2>&1 || { cat "$WORK/codex.out" >&2; die 2 "codex plugin remove $sel failed"; }
                fi
                "$CODEX" plugin add "$sel" > "$WORK/codex.out" 2>&1 || { cat "$WORK/codex.out" >&2; die 2 "codex plugin add $sel failed"; }
                echo "INSTALLED $sel at $ver"
            fi
            if plugin_state "$sel"; then
                echo "UNCHANGED $sel is disabled in $CFG"
            else
                write_disabled "$sel"
                plugin_state "$sel" || die 2 "$sel is still not disabled in $CFG after writing it"
                echo "DISABLED $sel in $CFG"
            fi
        done
        ;;
esac
exit "$RC"

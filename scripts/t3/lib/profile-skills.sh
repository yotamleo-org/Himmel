# shellcheck shell=bash disable=SC2153
# profile-skills.sh - plugin, skill, pinned-checkout and root-skill link resolution for T3 harness profiles. Sourced, bash 3.2, safe under set -u.
# Caller defines die and fence_check; sets REPO_ROOT REGISTRY PLUGIN_PROFILES INSTALLED_PLUGINS KNOWN_MARKETPLACES CACHE_ROOT WORK MODE PS_NAME.
# Order per profile: resolve_plugins keep_listed_links link_root_skills(apply) resolve_pins resolve_root_pins link_root_skills(apply) resolve_locals.

SPEC_NORM='if type == "string" then [.] elif type == "array" then map(select(type == "string")) else empty end'
PS_US="$(printf '\037')"
PS_TAB="$(printf '\t')"
PS_MEMO=""

# shellcheck disable=SC2016
PS_LISTS_JQ='
  def strings($re): type == "array" and all(.[]; type == "string" and test($re));
  def names($k): if has($k) and (.[$k] | strings("^[A-Za-z0-9._-]+$") | not) then error("!\($k) must be a list of skill names made of letters, digits, . _ -") else (.[$k] // [])[] end;
  def rows($p; $kind; $msg; f):
    (try [f | ["ok"] + .] catch [["bad", "profile \u0027\($p)\u0027: " + (if type == "string" and startswith("!") then .[1:] else $msg end)]])
    | .[] | [$p, $kind] + map(tostring) | join("\u001f");
  $plugins[0] as $d | .profiles | to_entries[] | .key as $p | .value
  | rows($p; "plugins"; "malformed fromProfiles, excludePlugins, resolve or allowPluginSkills, or malformed plugin profiles: \($file)";
      . as $r | (.fromProfiles // []) as $froms | (if has("excludePlugins") then .excludePlugins else [] end) as $ex | (.allowPluginSkills // []) as $via
      | ([$froms[] | select(. as $f | $d.profiles | has($f) | not)] | first) as $gone
      | if $gone != null then error("!unknown fromProfile \u0027\($gone)\u0027 (not in \($file))") else . end
      | if $ex | strings("") then . else error("!excludePlugins must be a list of plugin ids") end
      | [$froms[] as $f
          | if ($r.resolve // "addon") == "role" then (($d.base // []) - ($d.profiles[$f].drop // [])) + ($d.profiles[$f].enable // []) + ($d.floor // [])
            else $d.profiles[$f].enable // [] end] | add // []
      | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)
      | .[] | . as $i | select($ex | index($i) | not) | [$i, ($via | index($i) != null)]),
    (select(has("skillAllow")) | rows($p; "allow"; "malformed pinned skills";
      [(.rootPinnedSkills // [])[].name, ((.pinnedSkills // [])[] | (.include // [])[])] as $pins
      | ["", ""], (names("skillAllow") | [., (. as $n | $pins | index($n) != null)]))),
    rows($p; "drop"; "malformed excludeSkills"; names("excludeSkills") | [.]),
    rows($p; "pins"; "malformed pinnedSkills"; (.pinnedSkills // [])[] | [.repo // "", .commit // "", .path // "", (.include | join(","))]),
    rows($p; "rootpins"; "rootPinnedSkills must be a list of {repo, commit, name}";
      if has("rootPinnedSkills") and (.rootPinnedSkills | (type == "array" and all(.[]; type == "object" and (.repo | type == "string" and length > 0) and (.commit | type == "string") and (.name | type == "string" and test("^[A-Za-z0-9._-]+$")))) | not)
      then error("shape") else (.rootPinnedSkills // [])[] | [.repo, .commit, .name] end),
    rows($p; "locals"; "localSkills must be a list of {path, include:[names]}";
      if has("localSkills") and (.localSkills | (type == "array" and all(.[]; type == "object" and (.path | type == "string") and (.include | strings("^[A-Za-z0-9._-]+$") and length > 0))) | not)
      then error("shape") else (.localSkills // [])[] | [.path, (.include | join(","))] end)'

ps_load() {
    local p kind rest
    [ -z "$PS_MEMO" ] || return 0
    PS_MEMO="$WORK/memo"
    rm -rf "$PS_MEMO"
    mkdir -p "$PS_MEMO/reg" "$PS_MEMO/plugin" "$PS_MEMO/pin" || die 2 "cannot create $PS_MEMO"
    jq -r --slurpfile plugins "$PLUGIN_PROFILES" --arg file "$PLUGIN_PROFILES" "$PS_LISTS_JQ" "$REGISTRY" > "$PS_MEMO/lists" || die 2 "malformed registry or plugin profiles: $REGISTRY, $PLUGIN_PROFILES"
    while IFS="$PS_US" read -r p kind rest; do
        printf '%s\n' "$rest" >> "$PS_MEMO/reg/$p.$kind"
    done < "$PS_MEMO/lists"  # read-sink-ok: the lists the registry gave, under $WORK
    : > "$PS_MEMO/installed"
    [ -f "$INSTALLED_PLUGINS" ] || return 0
    jq -r '(.plugins // {}) | to_entries[] | (.value // []) as $e | [.key, ((($e | map(select(.scope == "user")) | first) // ($e | first) // {}) | .installPath // "")] | join("\u001f")' \
        "$INSTALLED_PLUGINS" > "$PS_MEMO/installed" || rm -f "$PS_MEMO/installed"
}

ps_list() {
    PS_LIST="$PS_MEMO/reg/$1.$2"
    [ -f "$PS_LIST" ] || PS_LIST=/dev/null
}

parent_of() {
    case "$1" in
        */*) PARENT="${1%/*}"; PARENT="${PARENT:-/}" ;;
        *) PARENT=. ;;
    esac
}

ps_cache_root() {
    printf '%s' "${HIMMEL_AGY_SKILL_CACHE:-$HOME/.himmel/cache/agy-skills}"
}

install_path() {
    local key path
    [ -f "$PS_MEMO/installed" ] || die 2 "malformed JSON: $INSTALLED_PLUGINS"
    INSTALL_PATH=""
    while IFS="$PS_US" read -r key path; do
        [ "$key" != "$1" ] || { INSTALL_PATH="$path"; return 0; }
    done < "$PS_MEMO/installed"  # read-sink-ok: the plugin paths of this run, under $WORK
}

skill_specs() {
    local id="$1" ip="$2" out="$3" name mkt mloc mf
    name="${id%%@*}"; mkt="${id#*@}"
    : > "$out"
    if [ -f "$ip/.claude-plugin/plugin.json" ]; then
        jq -r "(.skills // empty) | $SPEC_NORM | \"set\", .[]" "$ip/.claude-plugin/plugin.json" > "$out" || die 2 "malformed JSON: $ip/.claude-plugin/plugin.json"
    fi
    if [ ! -s "$out" ] && [ -f "$KNOWN_MARKETPLACES" ]; then
        mloc="$(jq -r --arg m "$mkt" '.[$m].installLocation // empty' "$KNOWN_MARKETPLACES")" || die 2 "malformed JSON: $KNOWN_MARKETPLACES"
        mf="$mloc/.claude-plugin/marketplace.json"
        if [ -n "$mloc" ] && [ -f "$mf" ]; then
            jq -r --arg n "$name" "[.plugins[]? | select(.name == \$n)] | first | (.skills // empty) | $SPEC_NORM | \"set\", .[]" "$mf" > "$out" || die 2 "malformed JSON: $mf"
        fi
    fi
    [ -s "$out" ] || printf 'set\n./skills\n' > "$out"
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
        echo "$PS_NAME: skip root skill of '$id': no usable skill name" >> "$out.notes"
        return 0
    fi
    if [ "$sname" = "${dc##*/}" ]; then
        parent_of "$dc"
        printf '%s\t%s\n' "$PARENT" "$sname" >> "$out"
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
    case "/$rel/" in */../*) echo "$PS_NAME: skip skill path '$spec': outside the plugin" >> "$out.notes"; return 0 ;; esac
    d="$ip"; [ -z "$rel" ] || d="$ip/$rel"
    [ -d "$d" ] || return 0
    dc="$(cd -P "$d" && pwd -P)" || return 0
    if [ -f "$dc/SKILL.md" ]; then
        ipc="$(cd -P "$ip" && pwd -P)" || return 0
        if [ "$dc" = "$ipc" ]; then
            stage_root_skill "$out" "$id" "$dc"
        else
            parent_of "$dc"
            printf '%s\t%s\n' "$PARENT" "${dc##*/}" >> "$out"
        fi
        return 0
    fi
    for c in "$dc"/*; do
        [ -d "$c" ] && [ -f "$c/SKILL.md" ] || continue
        printf '%s\t%s\n' "$dc" "${c##*/}" >> "$out"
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
    while IFS="$PS_TAB" read -r target link; do
        [ -n "$link" ] || continue
        parent_of "$link"
        if grep -qxF -- "$PARENT$PS_TAB${link##*/}" "$pairs"; then
            printf '%s\t%s\n' "$target" "$link" >> "$links.kept"
        fi
    done < "$links"  # read-sink-ok: the caller's own scratch links file under $WORK
    mv "$links.kept" "$links"
}

ps_each() {
    local dir="$1" run="$2" all="$3" p
    [ -d "$dir" ] || die 2 "--each needs a folder that exists: $dir"
    ps_load
    for p in $all; do
        ( "$run" "$p" ) > "$dir/$p.out" 2> "$dir/$p.err"
        printf '%s\n' "$?" > "$dir/$p.rc" || die 2 "cannot write $dir/$p.rc"
    done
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

scan_plugin() {
    local id="$1" out="$2" ip spec
    : > "$out"; : > "$out.links"; : > "$out.notes"
    install_path "$id"; ip="$INSTALL_PATH"
    case "$ip" in /*) ;; *) ip="" ;; esac
    if [ -z "$ip" ]; then echo "$PS_NAME: skip plugin '$id': not installed" >> "$out.notes"
    elif [ ! -d "$ip" ]; then echo "$PS_NAME: skip plugin '$id': install path missing: $ip" >> "$out.notes"
    else
        skill_specs "$id" "$ip" "$out.specs"
        {
            read -r spec
            while IFS= read -r spec; do add_skill_dirs "$out" "$spec" "$ip" "$id"; done
        } < "$out.specs"  # read-sink-ok: the skill folders of one plugin, under $WORK
    fi
    : > "$out.done"
}

replay() {
    local line
    while IFS= read -r line; do printf '%s\n' "$line"; done < "$1"  # read-sink-ok: what this run found for one plugin, under $WORK
}

resolve_plugins() {
    local p="$1" out="$2" state id listed memo
    ps_load
    : > "$out"; : > "$out.links"; : > "$out.allowed"
    ps_list "$p" plugins
    while IFS="$PS_US" read -r state id listed; do
        [ "$state" = ok ] || die 2 "$id"
        memo="$PS_MEMO/plugin/${id//[!A-Za-z0-9._@-]/%}"
        case "$id" in *[!A-Za-z0-9._@-]*) rm -f "$memo.done" ;; esac
        [ -f "$memo.done" ] || scan_plugin "$id" "$memo"
        replay "$memo.notes" >&2
        replay "$memo.links" >> "$out.links"
        replay "$memo" >> "$out"
        [ "$listed" != true ] || replay "$memo" >> "$out.allowed"
    done < "$PS_LIST"  # read-sink-ok: the plugin list of this profile, under $WORK
    filter_skills "$p" "$out"
}

warn_unmatched() {
    awk -F'\t' -v p="$1" -v k="$2" -v ps="$PS_NAME" 'FILENAME == ARGV[1] { want[++c] = $0; next } { have[$2] = 1 } END { for (i = 1; i <= c; i++) if (!(want[i] in have)) printf "%s: profile %c%s%c: %s name %c%s%c matched no skill\n", ps, 39, p, 39, k, 39, want[i], 39 > "/dev/stderr" }' "${4:-$WORK/skill-names}" "$3"
}

filter_skills() {
    local p="$1" out="$2" state name pinned
    ps_list "$p" allow
    if [ "$PS_LIST" != /dev/null ]; then
        : > "$WORK/skill-names"; : > "$WORK/skill-names.warn"
        while IFS="$PS_US" read -r state name pinned; do
            [ "$state" = ok ] || die 2 "$name"
            [ -n "$name" ] || continue
            printf '%s\n' "$name" >> "$WORK/skill-names"
            [ "$pinned" = true ] || printf '%s\n' "$name" >> "$WORK/skill-names.warn"
        done < "$PS_LIST"  # read-sink-ok: the skill names of this profile, under $WORK
        warn_unmatched "$p" skillAllow "$out" "$WORK/skill-names.warn"
        awk -F'\t' 'FILENAME == ARGV[1] { own[$0] = 1; next } FILENAME == ARGV[2] { keep[$0] = 1; next } ($0 in own) || ($2 in keep)' "$out.allowed" "$WORK/skill-names" "$out" > "$WORK/skill-filtered" || die 2 "profile '$p': skillAllow filter failed"
        cat "$WORK/skill-filtered" > "$out"
    fi
    ps_list "$p" drop
    [ "$PS_LIST" != /dev/null ] || return 0
    : > "$WORK/skill-names"
    while IFS="$PS_US" read -r state name; do
        [ "$state" = ok ] || die 2 "$name"
        printf '%s\n' "$name" >> "$WORK/skill-names"
    done < "$PS_LIST"  # read-sink-ok: the skill names of this profile, under $WORK
    warn_unmatched "$p" excludeSkills "$out"
    awk -F'\t' 'FILENAME == ARGV[1] { drop[$0] = 1; next } !($2 in drop)' "$WORK/skill-names" "$out" > "$WORK/skill-filtered" || die 2 "profile '$p': excludeSkills filter failed"
    cat "$WORK/skill-filtered" > "$out"
}

resolve_locals() {
    local p="$1" out="$2" state rpath names dir name
    ps_load
    ps_list "$p" locals
    while IFS="$PS_US" read -r state rpath names; do
        [ "$state" = ok ] || die 2 "$rpath"
        case "$rpath" in ''|/*|.|..|*/../*|../*|*/..) die 2 "profile '$p': localSkills path must be a relative path inside the repo without '..': $rpath" ;; esac
        dir="$REPO_ROOT/$rpath"
        [ -d "$dir" ] || die 2 "profile '$p': localSkills path is not a directory: $dir"
        dir="$(cd -P "$dir" && pwd -P)" || die 2 "cannot resolve $dir"
        case "$dir" in "$REPO_ROOT"/*) ;; *) die 2 "profile '$p': localSkills path resolves outside the repo: $dir" ;; esac
        for name in ${names//,/ }; do
            case "$name" in ''|.|..|*[!A-Za-z0-9._-]*) die 2 "profile '$p': bad local skill name '$name'" ;; esac
            [ -f "$dir/$name/SKILL.md" ] || die 2 "profile '$p': local skill '$name' has no SKILL.md under $dir"
            [ ! -L "$dir/$name" ] && [ ! -L "$dir/$name/SKILL.md" ] || die 2 "profile '$p': local skill '$name' must not be a symlink"
            printf '%s\t%s\n' "$dir" "$name" >> "$out"
        done
    done < "$PS_LIST"  # read-sink-ok: the local skills of this profile, under $WORK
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
    local repo="$1" commit="$2" dir="$3" tmp new
    mkdir -p "$CACHE_ROOT" || die 2 "cannot create $CACHE_ROOT"
    # prim-ok: sibling of the cache dir so the rename into place stays on one filesystem
    tmp="$(mktemp -d "$CACHE_ROOT/.fetch.XXXXXX")" || die 2 "cannot create a temp dir in $CACHE_ROOT"
    new="$tmp/.git"
    if ! { mkdir -m 700 "$new" && git -C "$new" init -q && GIT_TERMINAL_PROMPT=0 git -C "$new" fetch -q --depth 1 "$repo" "$commit" && git -C "$new" checkout -q FETCH_HEAD; } >"$WORK/git.out" 2>&1; then
        cat "$WORK/git.out" >&2
        rm -rf "$tmp"
        die 2 "cannot fetch $repo@$commit"
    fi
    if [ ! -e "$dir" ]; then
        # prim-ok: the checkout folder is itself named .git, so where another run was first its own .git makes this rename fail
        mv "$new" "$dir" 2>"$WORK/mv.err"
    fi
    rm -rf "$tmp"
    [ -d "$dir" ] || { cat "$WORK/mv.err" >&2; die 2 "cannot move the fetched checkout into $dir"; }
}

check_pin() {
    local dir="$1" commit="$2" seen pin_state
    seen="$PS_MEMO/pin/${dir##*/}"
    [ ! -f "$seen" ] || return 0
    pin_config_check "$dir"
    [ "$(pin_git "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] || die 2 "pinned checkout $dir is not at $commit"
    pin_state="$(pin_git "$dir" --no-optional-locks status --ignore-submodules=all --porcelain 2>/dev/null)" || die 2 "cannot read the state of pinned checkout $dir"
    [ -z "$pin_state" ] || die 2 "pinned checkout $dir has local changes"
    : > "$seen"
}

pin_dir() {
    local p="$1" repo="$2" commit="$3"
    case "$commit" in *[!0-9a-f]*) commit="" ;; esac
    [ "${#commit}" -eq 40 ] || die 2 "profile '$p': pin commit must be a full 40-hex sha: $3"
    repo="${repo%/}"; repo="${repo##*/}"
    PIN_DIR="$CACHE_ROOT/${repo%.git}@$commit"
}

resolve_pins() {
    local p="$1" out="$2" notes="$3" state repo commit rpath names dir name real i=0
    ps_load
    ps_list "$p" pins
    while IFS="$PS_US" read -r state repo commit rpath names; do
        [ "$state" = ok ] || die 2 "$repo"
        [ -n "$repo" ] && [ -n "$rpath" ] && [ -n "$names" ] || die 2 "profile '$p': pinnedSkills[$i] needs repo, commit, path and include"
        i=$((i+1))
        pin_dir "$p" "$repo" "$commit"; dir="$PIN_DIR"
        case "/$rpath/" in */../*|//*) die 2 "profile '$p': pin path must be relative without '..': $rpath" ;; esac
        fence_check "$dir"
        if [ ! -d "$dir" ]; then
            if [ "$MODE" = apply ]; then
                fetch_pin "$repo" "$commit" "$dir"
            else
                printf 'would fetch %s@%s -> %s\n' "$repo" "$commit" "$dir" >> "$notes"
                for name in ${names//,/ }; do
                    printf '%s\t%s\n' "$dir/$rpath" "$name" >> "$out"
                done
                continue
            fi
        fi
        check_pin "$dir" "$commit"
        for name in ${names//,/ }; do
            case "$name" in ''|*[!A-Za-z0-9._-]*) die 2 "profile '$p': bad pinned skill name '$name'" ;; esac
            [ -f "$dir/$rpath/$name/SKILL.md" ] || die 2 "pinned skill '$name' has no SKILL.md under $dir/$rpath"
            real="$(cd -P "$dir/$rpath" && pwd -P)" || die 2 "cannot resolve $dir/$rpath"
            printf '%s\t%s\n' "$real" "$name" >> "$out"
        done
    done < "$PS_LIST"  # read-sink-ok: the pinned skills of this profile, under $WORK
}

resolve_root_pins() {
    local p="$1" out="$2" notes="$3" state repo commit name dir
    ps_load
    ps_list "$p" rootpins
    while IFS="$PS_US" read -r state repo commit name; do
        [ "$state" = ok ] || die 2 "$repo"
        pin_dir "$p" "$repo" "$commit"; dir="$PIN_DIR"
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
        check_pin "$dir" "$commit"
        [ -f "$dir/SKILL.md" ] && [ ! -L "$dir/SKILL.md" ] || die 2 "root-skill pin '$name' has no SKILL.md at the top of $dir"
        [ "$(skill_md_name "$dir/SKILL.md")" = "$name" ] || die 2 "root-skill pin '$name': the name in $dir/SKILL.md is not '$name'"
        pin_root_pair "$out" "$dir" "$name"
    done < "$PS_LIST"  # read-sink-ok: the root pins of this profile, under $WORK
}

pin_root_pair() {
    local out="$1" dir="$2" name="$3" id
    id="${dir##*/}"
    printf '%s\t%s\n' "$CACHE_ROOT/plugin-roots/$id" "$name" >> "$out"
    printf '%s\t%s\n' "$dir" "$CACHE_ROOT/plugin-roots/$id/$name" >> "$out.links"
}

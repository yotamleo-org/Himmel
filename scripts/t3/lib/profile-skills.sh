# shellcheck shell=bash disable=SC2153
# profile-skills.sh - plugin, skill, pinned-checkout and root-skill link resolution for T3 harness profiles. Sourced, bash 3.2, safe under set -u.
# Caller defines die and fence_check; sets REPO_ROOT REGISTRY PLUGIN_PROFILES INSTALLED_PLUGINS KNOWN_MARKETPLACES CACHE_ROOT WORK MODE PS_NAME.
# Order per profile: resolve_plugins keep_listed_links link_root_skills(apply) resolve_pins resolve_root_pins link_root_skills(apply) resolve_locals.

SPEC_NORM='if type == "string" then [.] elif type == "array" then map(select(type == "string")) else empty end'

ps_cache_root() {
    printf '%s' "${HIMMEL_AGY_SKILL_CACHE:-$HOME/.himmel/cache/agy-skills}"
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
        echo "$PS_NAME: skip root skill of '$id': no usable skill name" >&2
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
    case "/$rel/" in */../*) echo "$PS_NAME: skip skill path '$spec': outside the plugin" >&2; return 0 ;; esac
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
    local p="$1" out="$2" froms f ids id ip spec ex mode via before
    froms="$(jq -c --arg p "$p" '.profiles[$p].fromProfiles // []' "$REGISTRY")" || die 2 "malformed fromProfiles for '$p'"
    for f in $(printf '%s' "$froms" | jq -r '.[]'); do
        jq -e --arg f "$f" '.profiles | has($f)' "$PLUGIN_PROFILES" >/dev/null 2>&1 || die 2 "profile '$p': unknown fromProfile '$f' (not in $PLUGIN_PROFILES)"
    done
    ex="$(jq -c --arg p "$p" '.profiles[$p] | if has("excludePlugins") then .excludePlugins else [] end' "$REGISTRY")" || die 2 "malformed excludePlugins for '$p'"
    printf '%s' "$ex" | jq -e 'type == "array" and all(.[]; type == "string")' >/dev/null 2>&1 || die 2 "profile '$p': excludePlugins must be a list of plugin ids"
    mode="$(jq -r --arg p "$p" '.profiles[$p].resolve // "addon"' "$REGISTRY")" || die 2 "malformed resolve for '$p'"
    via="$(jq -r --arg p "$p" '.profiles[$p].allowPluginSkills // [] | .[]' "$REGISTRY")" || die 2 "malformed allowPluginSkills for '$p'"
    ids="$(jq -r --arg mode "$mode" --argjson froms "$froms" --argjson ex "$ex" '. as $d | [$froms[] as $f |
        if $mode == "role" then (($d.base // []) - ($d.profiles[$f].drop // [])) + ($d.profiles[$f].enable // []) + ($d.floor // [])
        else $d.profiles[$f].enable // [] end] | add // []
        | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)
        | map(select(. as $i | $ex | index($i) | not)) | .[]' "$PLUGIN_PROFILES")" || die 2 "malformed plugin profiles: $PLUGIN_PROFILES"
    : > "$out"; : > "$out.links"; : > "$out.allowed"
    for id in $ids; do
        ip=""
        if [ -f "$INSTALLED_PLUGINS" ]; then
            ip="$(install_path "$id")" || die 2 "malformed JSON: $INSTALLED_PLUGINS"
        fi
        case "$ip" in /*) ;; *) ip="" ;; esac
        if [ -z "$ip" ]; then echo "$PS_NAME: skip plugin '$id': not installed" >&2; continue; fi
        if [ ! -d "$ip" ]; then echo "$PS_NAME: skip plugin '$id': install path missing: $ip" >&2; continue; fi
        before="$(wc -l < "$out")"
        skill_specs "$id" "$ip" > "$WORK/specs"
        while IFS= read -r spec; do
            add_skill_dirs "$out" "$spec" "$ip" "$id"
        done < "$WORK/specs"
        if printf '%s\n' "$via" | grep -qxF -- "$id"; then
            tail -n +"$((before + 1))" "$out" >> "$out.allowed"
        fi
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
    awk -F'\t' -v p="$1" -v k="$2" -v ps="$PS_NAME" 'FILENAME == ARGV[1] { want[++c] = $0; next } { have[$2] = 1 } END { for (i = 1; i <= c; i++) if (!(want[i] in have)) printf "%s: profile %c%s%c: %s name %c%s%c matched no skill\n", ps, 39, p, 39, k, 39, want[i], 39 > "/dev/stderr" }' "${4:-$WORK/skill-names}" "$3"
}

filter_skills() {
    local p="$1" out="$2"
    : > "$WORK/skill-names"
    if jq -e --arg p "$p" '.profiles[$p] | has("skillAllow")' "$REGISTRY" >/dev/null 2>&1; then
        name_list "$p" skillAllow > "$WORK/skill-names"
        jq -r --arg p "$p" '[(.profiles[$p].rootPinnedSkills // [])[].name, ((.profiles[$p].pinnedSkills // [])[] | (.include // [])[])] | .[]' "$REGISTRY" > "$WORK/pin-names" || die 2 "profile '$p': malformed pinned skills"
        grep -vxFf "$WORK/pin-names" "$WORK/skill-names" > "$WORK/skill-names.warn" || true
        warn_unmatched "$p" skillAllow "$out" "$WORK/skill-names.warn"
        awk -F'\t' 'FILENAME == ARGV[1] { own[$0] = 1; next } FILENAME == ARGV[2] { keep[$0] = 1; next } ($0 in own) || ($2 in keep)' "$out.allowed" "$WORK/skill-names" "$out" > "$WORK/skill-filtered" || die 2 "profile '$p': skillAllow filter failed"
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

resolve_pins() {
    local p="$1" out="$2" notes="$3" US row repo commit rpath names dir name n pin_state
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

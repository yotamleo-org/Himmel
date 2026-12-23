#!/usr/bin/env bash
# scripts/lib/version-bump-only.sh - the one test for a plugin manifest change that touches only its version line, shared by the review round and the delta classifier.
# Sourced at the point of use by a caller that finds it from its own directory; reads no flag. Needs git and node.
# Platform guard: POSIX bash 3.2+.

version_manifest_path() {
    case "$1" in
        marketplace/plugins/*/.claude-plugin/plugin.json) ;;
        *) return 1 ;;
    esac
    _vm_name="${1#marketplace/plugins/}"
    _vm_name="${_vm_name%/.claude-plugin/plugin.json}"
    case "$_vm_name" in ''|*/*) return 1 ;; esac
    return 0
}

# shellcheck disable=SC2016  # JavaScript source is literal here
plugin_version() {
    [ "$(awk '/"version"[[:space:]]*:/ { n++ } END { print n + 0 }' "$1")" = "1" ] || return 1
    _pv_v="$(sed -n -E 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})"[[:space:]]*,?[[:space:]]*$/\1/p' "$1")"
    [ -n "$_pv_v" ] || return 1
    PV_FILE="$1" PV_WANT="$_pv_v" node -e '
const fs = require("fs"), e = process.env;
const o = JSON.parse(fs.readFileSync(e.PV_FILE, "utf8"));
process.exit(o && typeof o === "object" && !Array.isArray(o) && o.version === e.PV_WANT ? 0 : 1);
' 2>/dev/null || return 1
    printf '%s\n' "$_pv_v"
}

semver_gt() {
    _sg_a="$1"; _sg_b="$2"
    for _sg_i in 1 2 3; do
        _sg_x="${_sg_a%%.*}"; _sg_y="${_sg_b%%.*}"
        _sg_a="${_sg_a#*.}"; _sg_b="${_sg_b#*.}"
        [ "$((10#$_sg_x))" -gt "$((10#$_sg_y))" ] && return 0
        [ "$((10#$_sg_x))" -lt "$((10#$_sg_y))" ] && return 1
    done
    return 1
}

version_bump_only() {
    _vb_tmp="$(mktemp -d -t version-bump-only.XXXXXX)" || return 1  # prim-ok: callers may be fixture copies with no scripts/lib/prim.sh
    _vb_ok=1
    for _vb_side in "$1:old" "$2:new"; do
        _vb_c="${_vb_side%:*}"; _vb_n="${_vb_side##*:}"
        if [ "$(git ls-tree "$_vb_c" -- "$3" 2>/dev/null | cut -c1-6)" != "100644" ] \
            || ! git cat-file blob "$_vb_c:$3" > "$_vb_tmp/$_vb_n" 2>/dev/null \
            || ! plugin_version "$_vb_tmp/$_vb_n" > "$_vb_tmp/$_vb_n.v" \
            || ! sed -E 's/^([[:space:]]*"version"[[:space:]]*:[[:space:]]*")[0-9.]*"/\1"/' \
                "$_vb_tmp/$_vb_n" > "$_vb_tmp/$_vb_n.n"; then
            _vb_ok=0; break
        fi
    done
    if [ "$_vb_ok" -eq 1 ]; then
        semver_gt "$(cat "$_vb_tmp/new.v")" "$(cat "$_vb_tmp/old.v")" \
            && cmp -s "$_vb_tmp/old.n" "$_vb_tmp/new.n" || _vb_ok=0
    fi
    rm -rf "$_vb_tmp"
    [ "$_vb_ok" -eq 1 ]
}

version_only_resolution() {
    _vr_c="$1" _vr_main="$2" _vr_br="$3" _vr_p="$4"
    version_manifest_path "$_vr_p" || return 1
    _vr_mb="$(git merge-base --all "$_vr_main" "$_vr_br" 2>/dev/null)" || return 1
    case "$_vr_mb" in ''|*"
"*) return 1 ;; esac
    _vr_tmp="$(mktemp -d -t version-bump-only.XXXXXX)" || return 1  # prim-ok: callers may be fixture copies with no scripts/lib/prim.sh
    _vr_ok=1
    for _vr_side in "$_vr_mb:base" "$_vr_main:main" "$_vr_br:branch" "$_vr_c:new"; do
        _vr_s="${_vr_side%:*}" _vr_n="${_vr_side##*:}"
        if [ "$_vr_n" != base ] \
            && [ "$(git ls-tree "$_vr_s" -- "$_vr_p" 2>/dev/null | cut -c1-6)" != "100644" ]; then
            _vr_ok=0; break
        fi
        if ! git cat-file blob "$_vr_s:$_vr_p" > "$_vr_tmp/$_vr_n" 2>/dev/null \
            || ! plugin_version "$_vr_tmp/$_vr_n" > "$_vr_tmp/$_vr_n.v" \
            || ! sed -E 's/^([[:space:]]*"version"[[:space:]]*:[[:space:]]*")[0-9.]*"/\1"/' \
                "$_vr_tmp/$_vr_n" > "$_vr_tmp/$_vr_n.n"; then
            _vr_ok=0; break
        fi
    done
    if [ "$_vr_ok" -eq 1 ]; then
        _vr_vn="$(cat "$_vr_tmp/new.v")"
        if ! semver_gt "$_vr_vn" "$(cat "$_vr_tmp/main.v")" \
            || semver_gt "$(cat "$_vr_tmp/branch.v")" "$_vr_vn" \
            || ! git merge-file -p "$_vr_tmp/branch.n" "$_vr_tmp/base.n" "$_vr_tmp/main.n" > "$_vr_tmp/merged.n" 2>/dev/null \
            || ! cmp -s "$_vr_tmp/merged.n" "$_vr_tmp/new.n"; then
            _vr_ok=0
        fi
    fi
    rm -rf "$_vr_tmp"
    [ "$_vr_ok" -eq 1 ]
}

version_only_merge() {
    _vo_out="$4" _vo_rc="$5"
    [ "$_vo_rc" -eq 0 ] || [ "$_vo_rc" -eq 1 ] || return 1
    _vo_tree="$(printf '%s\n' "$_vo_out" | sed -n '1p')"
    _vo_new_tree="$(git rev-parse --verify --quiet "$3^{tree}" 2>/dev/null)" || return 1
    _vo_changed="$(git diff-tree -r --name-only --no-renames "$_vo_tree" "$_vo_new_tree" 2>/dev/null)" || return 1
    _vo_paths="$( { printf '%s\n' "$_vo_out" | sed '1d'; printf '%s\n' "$_vo_changed"; } | sed '/^$/d' | sort -u)"
    [ -n "$_vo_paths" ] || return 1
    _vo_ok=0
    while IFS= read -r _vo_p; do
        version_only_resolution "$3" "$2" "$1" "$_vo_p" || { _vo_ok=0; break; }
        _vo_ok=1
    done <<EOF
$_vo_paths
EOF
    [ "$_vo_ok" -eq 1 ]
}

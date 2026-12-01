#!/usr/bin/env bash
set -uo pipefail

case "${BASH_SOURCE[0]}" in */*) _pt_dir="${BASH_SOURCE[0]%/*}" ;; *) _pt_dir=. ;; esac
HERE="$(CDPATH='' cd -P -- "$_pt_dir" && pwd -P)" || exit 2
ROOT="$(CDPATH='' cd -P -- "$HERE/../.." && pwd -P)" || exit 2
RECORD="${PROMPT_TARGETS_FILE:-$ROOT/scripts/models/prompt-targets.json}"
ALIASES="${PROMPT_TARGETS_ALIASES:-$ROOT/scripts/lanes/routing-table.json}"

usage() {
    echo "usage: prompt-target.sh check --model <model> <file>... | prompt-target.sh read <file>" >&2
    exit 2
}

stop() {
    if [ "${PROMPT_TARGET_OK:-}" = 1 ] && [ "$CMD" = check ]; then
        printf 'prompt-target: off (PROMPT_TARGET_OK=1): %s\n' "$1"
        exit 0
    fi
    printf 'prompt-target: %s\n' "$1"
    exit 2
}

need_record() {
    command -v jq > /dev/null 2>&1 || stop "cannot compare: jq is required"
    [ -r "$RECORD" ] || stop "cannot compare: $RECORD cannot be read"
    SNAPSHOT="$(jq -c -e -s '
        def version: type == "string" and test("^[0-9]{1,5}([.][0-9]{1,5})?$");
        .[0] as $record | length == 1 and (.[0].surfaces | type == "array" and length > 0) and all(.[0].surfaces[];
            (.file | type == "string" and . != "")
            and ((.copies // []) | type == "array" and all(.[]; type == "string"))
            and (.targets | type == "object" and length > 0 and all(keys[]; IN("haiku", "sonnet", "opus", "fable", "gpt", "gemini")))
            and all(.targets[]; type == "object" and (.tuned_for | version) and (.checked | version)))
        | if . then $record else empty end
    ' "$RECORD" 2>/dev/null)" || stop "cannot compare: $RECORD is malformed"
}

rel_path() {
    local dir base abs
    case "$1" in */*) dir="${1%/*}"; base="${1##*/}" ;; *) dir=.; base="$1" ;; esac
    abs="$(CDPATH='' cd -P -- "${dir:-/}" 2>/dev/null && pwd -P)" || return 0
    case "$abs/" in
        "$ROOT/") printf '%s' "$base" ;;
        "$ROOT"/*) printf '%s/%s' "${abs#"$ROOT"/}" "$base" ;;
    esac
}

rows() {
    jq -r --arg f "$1" '.surfaces[] | select(.file == $f or ((.copies // []) | index([$f]) != null))
        | .targets | to_entries[] | [.key, .value.tuned_for, .value.checked] | @tsv' <<< "$SNAPSHOT"
}

num() {
    local minor=0
    case "$1" in *.*) minor="${1#*.}" ;; esac
    printf '%s' "$((10#${1%%.*} * 1000000 + 10#$minor))"
}

name() {
    local label="$1" minor=0
    case "$1" in
        opus) label=Opus ;; sonnet) label=Sonnet ;; haiku) label=Haiku ;; fable) label=Fable ;; gpt) label=GPT ;;
    esac
    case "$2" in *.*) minor="${2#*.}" ;; esac
    if [ "$((10#$minor))" = 0 ]; then printf '%s %s' "$label" "${2%%.*}"; else printf '%s %s' "$label" "$2"; fi
}

alias_id() {
    jq -r --arg a "$1" '.alias[$a] | strings' "$ALIASES" 2>/dev/null
}

id_family_version() {
    printf '%s\n' "$1" | current_models_versions | awk -F '\t' 'NR == 1 { print $1, $2, $3 "." $4 }'
}

cmd_read() {
    local rel
    need_record
    rel="$(rel_path "$1")"
    [ -n "$rel" ] || return 0
    rows "$rel" | tr '\t' ' '
}

cmd_check() {
    local model="$1" value="" parsed id="" family="" version="" rc=0 f rel found fam tuned checked suggest sid sid_version text
    shift
    need_record
    # shellcheck source=scripts/lib/current-models.sh
    . "$HERE/current-models.sh" || stop "cannot compare: current-models.sh cannot be loaded"
    for f in "$@"; do
        rel="$(rel_path "$f")"
        [ -n "$rel" ] || continue
        found="$(rows "$rel")" || stop "cannot compare: $RECORD cannot be read"
        [ -n "$found" ] || continue
        if [ -z "$value" ]; then
            value="$(printf '%s' "${model:-none}" | tr '[:upper:]' '[:lower:]')"
            value="${value%\[1m\]}"
            value="${value##*/}"
            case "$value" in
                opus|sonnet|haiku|fable)
                    value="$(alias_id "$value")"
                    [ -n "$value" ] || stop "cannot compare: $ALIASES gives no id for $model" ;;
            esac
            parsed="$(id_family_version "$value")" || stop "cannot compare: the version of $model cannot be read"
            read -r id family version <<< "$parsed"
        fi
        if [ -z "$version" ]; then
            if [ -z "$model" ]; then text="no model was named"; else text="$model names no model version"; fi
            printf 'prompt-target: note: %s has a target version and nothing was compared: %s.\n' "$rel" "$text"
            continue
        fi
        while IFS=$'\t' read -r fam tuned checked; do
            [ "$fam" = "$family" ] || continue
            if [ "$(num "$version")" -lt "$(num "$tuned")" ]; then
                suggest="$(name "$fam" "$tuned") or newer"
                sid="$(alias_id "$fam")"
                read -r _ _ sid_version <<< "$(id_family_version "$sid")"
                if [ -n "$sid_version" ] && [ "$(num "$sid_version")" -ge "$(num "$tuned")" ]; then suggest="$sid"; fi
                text="$rel is written for $(name "$fam" "$tuned") and this launch runs $id ($(name "$family" "$version"))."
                if [ "${PROMPT_TARGET_OK:-}" = 1 ]; then
                    printf 'prompt-target: off (PROMPT_TARGET_OK=1): %s\n' "$text"
                else
                    printf 'prompt-target: refused: %s Launch %s, or start the launching shell with PROMPT_TARGET_OK=1 to run it anyway.\n' "$text" "$suggest"
                    rc=3
                fi
            elif [ "$(num "$version")" -gt "$(num "$checked")" ]; then
                printf 'prompt-target: note: %s was checked up to %s and this launch runs %s (%s).\n' \
                    "$rel" "$(name "$fam" "$checked")" "$id" "$(name "$family" "$version")"
            fi
        done <<< "$found"
    done
    return "$rc"
}

CMD="${1:-}"
case "$CMD" in
    check)
        [ "${2:-}" = --model ] && [ "$#" -ge 4 ] || usage
        shift 2
        cmd_check "$@" ;;
    read)
        [ "$#" = 2 ] || usage
        cmd_read "$2" ;;
    *) usage ;;
esac

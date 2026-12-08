#!/usr/bin/env bash

_bg_uid() { id -u; }

_bg_owner() {
    local o
    o="$(stat -c %u -- "$1" 2>/dev/null)" || o="$(stat -f %u -- "$1" 2>/dev/null)" || return 1
    printf '%s' "$o"
}

_bg_present() { [ -e "$1" ] || [ -L "$1" ]; }

_bg_regular_owned() {
    [ ! -L "$1" ] && [ -f "$1" ] || return 1
    [ "$(_bg_owner "$1")" = "$(_bg_uid)" ]
}

# shellcheck disable=SC2016
_BG_JQ_PROGRAM='
def idre: test("^brk-[0-9]+-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}\\z");
def idgen: capture("^brk-(?<g>[0-9]+)-") | .g | tonumber;
length == 1 and (.[0] |
  type == "object"
  and ((keys | sort) == ["actor","escalated_from","gen","hold_merges","id","message","pause_launches","receipt","source","state","tier","ts","v"])
  and (.v | type == "number" and . == 1)
  and (.gen | type == "number" and . == floor and . >= 1)
  and (.id | type == "string" and idre)
  and ((.id | idgen) == .gen)
  and (.tier == "soft" or .tier == "hard_kill")
  and ((.tier == "soft" and .state == "active") or (.tier == "hard_kill" and (.state == "freezing" or .state == "frozen" or .state == "releasing")))
  and (.ts | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z"))
  and (.actor | type == "string" and test("^(cli:[a-z0-9_.-]{1,64}|telegram:[0-9]{1,20})\\z"))
  and (.source == "cli" or .source == "telegram")
  and ((.source == "cli" and (.actor | startswith("cli:"))) or (.source == "telegram" and (.actor | startswith("telegram:"))))
  and (.message | type == "string" and utf8bytelength <= 1000)
  and (.pause_launches | type == "boolean")
  and (.hold_merges | type == "boolean")
  and ((.tier == "soft" and .receipt == null and .escalated_from == null) or (.tier == "hard_kill" and .receipt == .id))
  and (.escalated_from == null or (.escalated_from | type == "string" and idre and ((idgen) < $gen)))
)'

_bg_valid_halt() {
    local gen
    gen="$(printf '%s' "$1" | jq -s '.[0].gen // 0' 2>/dev/null)" || return 1
    case "$gen" in ''|*[!0-9]*) gen=0 ;; esac
    printf '%s' "$1" | jq -e -s --argjson gen "$gen" "$_BG_JQ_PROGRAM" >/dev/null 2>&1 || return 1
    printf '%s' "$1" | jq -e -n --stream '[inputs] | all(.[]; (.[0] | length) == 1 and (length == 1 or (.[1] | type | IN("object", "array") | not))) and ([.[] | select(length == 2) | .[0][0]] | length == (unique | length))' >/dev/null 2>&1
}

_bg_utf8_ok() {
    local LC_ALL=C t="$1"
    if [ -n "${t//[[:print:][:space:]]/}" ]; then
        command -v iconv >/dev/null 2>&1 || return 1
        printf '%s' "$t" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || return 1
        [[ "$t" == *[$'\xc0'$'\xc1'$'\xf5'-$'\xff']* ]] && return 1
        [[ "$t" == *$'\xed'[$'\xa0'-$'\xbf']* ]] && return 1
        [[ "$t" == *$'\xf4'[$'\x90'-$'\xbf']* ]] && return 1
        [[ "$t" == *$'\xe0'[$'\x80'-$'\x9f']* ]] && return 1
        [[ "$t" == *$'\xf0'[$'\x80'-$'\x8f']* ]] && return 1
    fi
    t="${t//\\\\/.}"
    t="${t//\\u[dD][89abAB][[:xdigit:]][[:xdigit:]]\\u[dD][cdefCDEF][[:xdigit:]][[:xdigit:]]/.}"
    [[ "$t" == *\\u[dD][89abcdefABCDEF][[:xdigit:]][[:xdigit:]]* ]] && return 1
    return 0
}

_bg_observe() {
    local cp="$1" halt c1 c2 sz id pause_c pause_present=0 mf=0 pa=0 re_v re_g
    halt="$cp/HALT.json"
    _bg_present "$cp/MERGE_FREEZE" && mf=1
    _bg_present "$cp/PAUSE" && pa=1
    if ! _bg_present "$halt"; then
        if [ "$mf" = 1 ] || [ "$pa" = 1 ]; then echo broken; else echo none; fi
        return 0
    fi
    command -v jq >/dev/null 2>&1 || { echo broken; return 0; }
    _bg_regular_owned "$halt" || { echo broken; return 0; }
    sz="$(wc -c < "$halt" 2>/dev/null)" || { echo broken; return 0; }
    sz="${sz//[[:space:]]/}"
    case "$sz" in ''|*[!0-9]*) echo broken; return 0 ;; esac
    [ "$sz" -le 8192 ] || { echo broken; return 0; }
    c1="$(cat -- "$halt" 2>/dev/null && printf x)" || { echo broken; return 0; }
    c1="${c1%x}"
    [ "$(LC_ALL=C; printf '%s' "${#c1}")" = "$sz" ] || { echo broken; return 0; }
    [[ "$c1" == $'\xef\xbb\xbf'* ]] && { echo broken; return 0; }
    _bg_utf8_ok "$c1" || { echo broken; return 0; }
    re_v='"v"[[:space:]]*:[[:space:]]*1[[:space:]]*[,}]'
    re_g='"gen"[[:space:]]*:[[:space:]]*[1-9][0-9]*[[:space:]]*[,}]'
    [[ "$c1" =~ $re_v ]] && [[ "$c1" =~ $re_g ]] || { echo broken; return 0; }
    _bg_valid_halt "$c1" || { echo broken; return 0; }
    if [ "$(printf '%s' "$c1" | jq -r 'if .tier == "hard_kill" then "hard" else "soft" end' 2>/dev/null)" = hard ]; then
        c2="$(cat -- "$halt" 2>/dev/null && printf x)" || { echo retry; return 0; }
        c2="${c2%x}"
        [ "$(LC_ALL=C; printf '%s' "${#c2}")" = "$(wc -c < "$halt" 2>/dev/null | tr -d '[:space:]')" ] || { echo retry; return 0; }
        [ "$c1" = "$c2" ] && echo hard || echo retry
        return 0
    fi
    [ "$mf" = 0 ] || { echo broken; return 0; }
    id="$(printf '%s' "$c1" | jq -r '.id' 2>/dev/null)"
    if [ "$pa" = 1 ]; then
        _bg_regular_owned "$cp/PAUSE" || { echo broken; return 0; }
        pause_c="$(cat -- "$cp/PAUSE" 2>/dev/null && printf x)" || { echo broken; return 0; }
        [ "$pause_c" = "$id"$'\n'x ] || { echo broken; return 0; }
        [ "$(wc -c < "$cp/PAUSE" 2>/dev/null | tr -d '[:space:]')" = "$((${#id} + 1))" ] || { echo broken; return 0; }
        pause_present=1
    fi
    c2="$(cat -- "$halt" 2>/dev/null && printf x)" || { echo retry; return 0; }
    c2="${c2%x}"
    [ "$(LC_ALL=C; printf '%s' "${#c2}")" = "$(wc -c < "$halt" 2>/dev/null | tr -d '[:space:]')" ] || { echo retry; return 0; }
    [ "$c1" = "$c2" ] || { echo retry; return 0; }
    local hf pf
    hf="$(printf '%s' "$c1" | jq -r 'if .hold_merges then 1 else 0 end' 2>/dev/null)" || { echo broken; return 0; }
    pf="$(printf '%s' "$c1" | jq -r 'if .pause_launches then 1 else 0 end' 2>/dev/null)" || { echo broken; return 0; }
    case "$hf$pf" in [01][01]) ;; *) echo broken; return 0 ;; esac
    printf 'soft:%s:%s:%s\n' "$hf" "$pf" "$pause_present"
}

_bg_cp_kind() {
    local p="$HOME" comp next
    [ -n "$HOME" ] && [ -d "$p" ] && [ -x "$p" ] || { echo broken; return 0; }
    for comp in .himmel state cp; do
        next="$p/$comp"
        if _bg_present "$next"; then p="$next"; continue; fi
        if [ -d "$p" ] && [ -x "$p" ]; then echo absent; else echo broken; fi
        return 0
    done
    if [ -d "$p" ] && [ -x "$p" ]; then echo present; else echo broken; fi
}

brake_gate_state() {
    local kind cp="$HOME/.himmel/state/cp" attempt out
    kind="$(_bg_cp_kind)"
    case "$kind" in
        absent) echo none; return 0 ;;
        present) ;;
        *) echo broken; return 0 ;;
    esac
    attempt=0
    while [ "$attempt" -lt 3 ]; do
        out="$(_bg_observe "$cp")"
        if [ "$out" != retry ]; then echo "$out"; return 0; fi
        attempt=$((attempt + 1))
    done
    echo broken
    return 0
}

brake_gate_check() {
    local class="${1:-}" state hold pause present
    case "$class" in merge|launch) ;; *) echo "BRAKE: unknown class '$class'" >&2; return 2 ;; esac
    state="$(brake_gate_state)"
    case "$state" in
        none) return 0 ;;
        soft:*)
            hold="${state#soft:}"; pause="${hold#*:}"; hold="${hold%%:*}"
            present="${pause#*:}"; pause="${pause%%:*}"
            if [ "$class" = merge ]; then
                [ "$hold" = 1 ] || return 0
            else
                [ "$pause" = 1 ] || [ "$present" = 1 ] || return 0
            fi
            ;;
    esac
    echo "BRAKE: $class refused: $state" >&2
    return 97
}

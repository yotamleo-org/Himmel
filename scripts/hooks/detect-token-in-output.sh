#!/usr/bin/env bash
# PostToolUse hook: page the operator the moment a GitHub or Google token
# shows up in a tool call or its result.

IFS= read -r -d '' input 2>/dev/null || :

tok_re='(ghs_[0-9A-Za-z_.-]{99,}[0-9A-Za-z_-]|gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}|AIzaSy[A-Za-z0-9_-]{33}|ya29\.[A-Za-z0-9._-]+)'
[[ $input =~ $tok_re ]] || exit 0

b62="0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
is_live_token() {
    local t="$1" body left lead dash="" seen="" ch c i j b n sum="" k prev=-1 run=0 same=0 last="" filler=0 four=0
    case "$t" in
        github_pat_*) body="${t#github_pat_}" ;;
        AIzaSy*) body="${t#AIzaSy}" ;;
        ya29.*) body="${t#ya29.}" ;;
        *) body="${t:4}" ;;
    esac
    n=${#body}
    case "$t" in github_pat_*|AIzaSy*|ya29.*) ;; *)
        if [ "$n" -ne 36 ]; then
            left=$body
            for ((i = 0; i < 8; i++)); do
                [ -n "$left" ] || return 1
                case "$left" in -*) dash=- ;; *) seen="$seen${left:0:1}" ;; esac
                lead="${left%%[!"$seen$dash"]*}"
                left="${left:${#lead}}"
            done
            return 0
        fi ;;
    esac
    for ((i = 0; i < n; i++)); do
        ch="${body:i:1}"
        case "$seen" in *"$ch"*) ;; *) seen="$seen$ch" ;; esac
        k="${b62%%"$ch"*}"
        k=${#k}
        if [ "$k" -lt 62 ] && [ "$prev" -ge 0 ] && [ "$k" = $(((prev + 1) % 62)) ]; then run=$((run + 1)); else run=1; fi
        if [ "$run" -ge 8 ]; then [ "${t:0:2}" = gh ] || return 1; filler=1; fi
        if [ "$ch" = "$last" ]; then same=$((same + 1)); else same=1; fi
        if [ "$same" -ge 4 ]; then four=1; fi
        last=$ch
        prev=$k
        [ "$k" -lt 62 ] || prev=-1
    done
    case "$t" in github_pat_*|AIzaSy*|ya29.*) [ "$n" -ge 20 ] && [ "${#seen}" -ge 8 ]; return ;; esac
    c=4294967295
    for ((i = 0; i < 30; i++)); do
        printf -v b '%d' "'${body:i:1}"
        c=$((c ^ b))
        for ((j = 0; j < 8; j++)); do
            if ((c & 1)); then c=$(((c >> 1) ^ 3988292384)); else c=$((c >> 1)); fi
        done
    done
    c=$((c ^ 4294967295))
    for ((i = 0; i < 6; i++)); do
        sum="${b62:c%62:1}$sum"
        c=$((c / 62))
    done
    [ "$sum" != "${body:30:6}" ] || return 0
    [ "${2:-0}" = 1 ] && [ "$filler$four" = 00 ] && [ "${#seen}" -ge 8 ]
}

tokens=()
fakes=()
for scan_re in 'ghs_[0-9A-Za-z_.-]{99,}[0-9A-Za-z_-]|gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}' 'AIzaSy[A-Za-z0-9_-]{33}' 'ya29\.[A-Za-z0-9._-]+'; do
rest=$input
while [[ $rest =~ $scan_re ]]; do
    m="${BASH_REMATCH[0]}"
    t=$m
    head="${rest%%"$m"*}"
    rest="${rest:${#head}+${#m}}"
    if [[ $m == ya29.* ]]; then
        seg="${m:5}"; cut=$seg
        if [[ $seg =~ (ya29\.([A-Za-z0-9_-]\.)?[A-Za-z0-9_-]{20}|AIzaSy[A-Za-z0-9_-]{33}) ]]; then cut="${seg%%"${BASH_REMATCH[1]}"*}"; fi
        if [[ ${seg:20} =~ (ghs_[0-9A-Za-z_.-]{99,}[0-9A-Za-z_-]|gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}) ]]; then
            g="${seg:20}"; g="${seg:0:20}${g%%"${BASH_REMATCH[1]}"*}"
            if [ "${#g}" -lt "${#cut}" ]; then cut=$g; fi
        fi
        if [ "$cut" != "$seg" ]; then t="ya29.$cut"; rest="${m#"$t"}$rest"; fi
        more=${t:6}; split=${more//ya29./ ya29.}
        if [ "$split" != "$more" ] && ! is_live_token "$t"; then
            rest="${t:0:6}$split $rest"; continue
        fi
    fi
    long=0
    case "$rest" in [0-9A-Za-z]*) long=1 ;; esac
    if [[ $rest =~ ^(gh[opusr]_|github_pat_) ]]; then long=0; fi
    case "$m" in ghr_*) if [ "$long" = 1 ] && [[ $rest =~ ^[0-9A-Za-z]{1,40} ]]; then t="$t${BASH_REMATCH[0]}"; fi ;; esac
    case " ${tokens[*]-} " in
        *" $t "*) ;;
        *) if is_live_token "$t" "$long"; then
               tokens+=("$t")
           else
               case " ${fakes[*]-} " in *" $t "*) ;; *) fakes+=("$t") ;; esac
           fi ;;
    esac
    case "$m" in
        AIzaSy*) rest="${m#AIzaSy}$rest" ;;
        github_pat_*) rest="${m#github_pat_}$rest" ;;
        gh[opusr]_*)
            if [ "${#m}" -eq 40 ]; then rest="${m:4}$rest"
            else
                inner=${m:4}; found=""
                while [[ $inner =~ gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82} ]]; do
                    found="$found${BASH_REMATCH[0]} "
                    head="${inner%%"${BASH_REMATCH[0]}"*}"
                    inner="${inner:${#head}+4}"
                done
                rest="$found$rest"
            fi ;;
    esac
done
done

scan=""
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "detect-token-in-output.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if command -v jq >/dev/null 2>&1; then
    scan=$(jq -r '[.. | strings] | join("\n")' <<<"$input" 2>/dev/null) || scan=""
fi
[ -n "$scan" ] || scan=$input
describe() {
    local token kind var name_re out=""
    for token in "$@"; do
        kind="${token%%_*}_"
        case "$token" in
            github_pat_*) kind="github_pat_" ;;
            AIzaSy*) kind="AIzaSy" ;;
            ya29.*) kind="ya29." ;;
        esac
        var="unknown"
        name_re="([A-Za-z_][A-Za-z0-9_]*)[\"'\\\\]*[=:][[:space:]]*[\"'\\\\]*${token}"
        if [[ $scan =~ $name_re ]]; then var="${BASH_REMATCH[1]}"; fi
        if [[ $var =~ $tok_re ]]; then var="unknown"; fi
        out="${out:+$out; }${kind}…${token:${#token}-4}, variable ${var}"
    done
    printf '%s' "$out"
}

tool="unknown"; session=""
if command -v jq >/dev/null 2>&1; then
    tool=$(jq -r '.tool_name // "unknown"' <<<"$input" 2>/dev/null) || tool="unknown"
    session=$(jq -r '.session_id // ""' <<<"$input" 2>/dev/null) || session=""
fi
case "$tool" in *[!A-Za-z0-9_.:-]*|'') tool="unknown" ;; esac
case "$session" in *[!A-Za-z0-9_.-]*) session="" ;; esac
if [[ $tool =~ $tok_re ]]; then tool="unknown"; fi
if [[ $session =~ $tok_re ]]; then session=""; fi

if [ "${#tokens[@]}" -eq 0 ]; then
    what="a token-shaped value"
    if [ "${#fakes[@]}" -gt 1 ]; then what="${#fakes[@]} token-shaped values"; fi
    pmsg="TOKEN-IN-OUTPUT PLACEHOLDER: ${what} ($(describe "${fakes[@]}")) in a ${tool} tool call or result${session:+ in session ${session}} is a test fixture (no GitHub checksum, or a short, repeated or sequential body), not a credential. Nothing to rotate; the operator was not paged."
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg m "$pmsg" '{systemMessage: $m}'
    else
        echo "$pmsg" >&2
    fi
    exit 0
fi

desc=$(describe "${tokens[@]}")
issuer=""
for token in "${tokens[@]}"; do
    case "$token" in AIzaSy*|ya29.*) i=Google ;; *) i=GitHub ;; esac
    case "$issuer" in ''|"$i") issuer=$i ;; *) issuer=mixed ;; esac
done
what="a ${issuer} token"
if [ "${#tokens[@]}" -gt 1 ]; then what="${#tokens[@]} ${issuer} tokens"; fi
if [ "$issuer" = mixed ]; then what="${#tokens[@]} tokens"; fi
msg="TOKEN-IN-OUTPUT LIVE: ${what} (${desc}) appeared in a ${tool} tool call or result${session:+ in session ${session}}. It is now in the transcript: rotate it."
ctx="SECURITY: ${msg} Do not repeat, quote or re-read that output. Report it to your chief or the operator now (tool ${tool}; ${desc}; never the value)."

if command -v jq >/dev/null 2>&1; then
    event=$(jq -r '.hook_event_name // "PostToolUse"' <<<"$input" 2>/dev/null) || event="PostToolUse"
    case "$event" in PostToolUse|PostToolUseFailure) ;; *) event="PostToolUse" ;; esac
    jq -cn --arg m "$msg" --arg c "$ctx" --arg e "$event" \
        '{systemMessage: $m, hookSpecificOutput: {hookEventName: $e, additionalContext: $c}}'
else
    echo "$msg" >&2
fi

dir="${TOKEN_ALERT_DIR:-$HOME/.himmel/state/token-in-output}"
mkdir -p "$dir" 2>/dev/null || exit 0
claimed=()
for token in "${tokens[@]}"; do
    hash=""
    if command -v sha256sum >/dev/null 2>&1; then
        hash=$(printf '%s' "$token" | sha256sum 2>/dev/null) || hash=""
    elif command -v shasum >/dev/null 2>&1; then
        hash=$(printf '%s' "$token" | shasum -a 256 2>/dev/null) || hash=""
    fi
    hash="${hash%% *}"
    [ -n "$hash" ] || continue
    key="${session:-nosession}__${hash:0:32}"
    mark="$dir/$key"
    if ! ( set -o noclobber; printf '%s\n' "$$" > "$mark" ) 2>/dev/null; then
        holder=""
        { IFS= read -r holder < "$mark"; } 2>/dev/null
        [ "$holder" != sent ] || continue
        if ! { [[ $holder =~ ^[0-9]+$ ]] && ! kill -0 "$holder" 2>/dev/null; }; then
            old=$(find "$mark" -mmin +2) || continue
            [ -n "$old" ] || continue
        fi
        guard="$dir/.after-${holder:-none}-$key"
        if [ -e "$guard" ]; then
            old=$(find "$guard" -mmin +2) || continue
            [ -z "$old" ] || rm -f "$guard" 2>/dev/null
        fi
        ( set -o noclobber; : > "$guard" ) 2>/dev/null || continue
        now=""
        { IFS= read -r now < "$mark"; } 2>/dev/null
        [ "$now" = "$holder" ] || continue
        printf '%s\n' "$$" > "$mark" 2>/dev/null || continue
    fi
    claimed+=("$mark")
done
[ "${#claimed[@]}" -gt 0 ] || exit 0

lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/../lib/merge-block-alert.sh"
sent=0
# shellcheck source=../lib/merge-block-alert.sh
# shellcheck disable=SC1091
if { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
    ! command -v timeout >/dev/null 2>&1 || trap '' HUP INT TERM
    chat=$(_mba_operator_chat) || chat=""
    if [ -n "$chat" ] && _mba_send "$chat" "$msg" token-in-output >/dev/null 2>&1 && [ "${_MBA_REFUSED:-0}" != 1 ]; then sent=1; fi
fi
if [ "$sent" = 0 ]; then
    rm -f "${claimed[@]}" 2>/dev/null
else
    for f in "${claimed[@]}"; do printf 'sent\n' > "$f" 2>/dev/null; done
fi
exit 0

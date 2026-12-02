#!/usr/bin/env bash
# PostToolUse hook: page the operator the moment a GitHub or Google token
# shows up in a tool call or its result.
#
# WHY: block-read-secrets.sh denies the shapes we know print a credential, but
# the gh login token and the Codex fine-grained PAT still reached 33 and 29
# transcripts through shapes it did not know, and the leak was found days late,
# by accident. A transcript holds every tool result verbatim, so a token in one
# is one Read away from any later session. This is the DETECTION half: it
# cannot un-print anything, it makes the next leak an immediate rotation.
#
# What it matches (the gitleaks GitHub rules): ghp_ / gho_ / ghu_ / ghs_ / ghr_
# followed by 36 alphanumerics, and github_pat_ followed by 82 word chars; plus
# Google API keys (AIzaSy and 33 more chars) and OAuth access tokens (the ya29
# dot prefix). A Google body carries no checksum we can test, so it pages only
# with 20 or more chars, 8 or more distinct, and no 8-long alphabet run;
# anything else is a PLACEHOLDER. The
# whole hook input is scanned as text, so the tool_response shape (string,
# array, Codex or Claude) does not matter, and a token in tool_input (a Write
# body) counts too: it lands in the transcript all the same.
#
# FIXTURE PREFIX: a made-up test token starts `ghp_HIMMELFIXTURE`. A match that
# starts with it is a PLACEHOLDER whatever its checksum or length, so it never
# pages. Only at the start of a ghp_ body; all text after the prefix is scanned.
#
# On a LIVE hit it emits ONE JSON object on stdout: `systemMessage` for the
# operator's screen and `additionalContext` telling the agent to report it, and
# sends one Telegram DM to the operator through merge-block-alert.sh's bridge
# sender (the same path vault-stall-alert.sh uses). A PLACEHOLDER hit (a test
# fixture, see is_live_token) gets the `systemMessage` line only: no report, no
# DM. Either names the tool, the token kind, its last four characters and the
# variable it was assigned to when the text shows one (`NAME=token`,
# `'NAME': 'token'`), NEVER more of the value. One DM per (session, token): the
# sentinel is a sha256 of the token, never the token.
#
# Fail-OPEN: a detector must never break a tool call on its own bug, and a
# PostToolUse hook cannot stop a call that already ran. Always exits 0.
# The clean path forks nothing: the scan is a bash regex on stdin.
#
# Seams (hermetic suites):
#   TOKEN_ALERT_DIR       sentinel directory (default ~/.himmel/state/token-in-output)
#   MERGE_BLOCK_ALERT_CMD replaces the DM sender, `$CMD <chat_id> <text>` (merge-block-alert.sh)
#   TELEGRAM_ACCESS_PATH  access.json with the operator chat id (merge-block-alert.sh)
#

# `read`, a builtin, so the clean path forks nothing (rc 1 at EOF is expected).
IFS= read -r -d '' input 2>/dev/null || :

tok_re='(gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}|AIzaSy[A-Za-z0-9_-]{33}|ya29\.[A-Za-z0-9._-]+)'
[[ $input =~ $tok_re ]] || exit 0

# A real 40-char ghp_/gho_/ghu_/ghs_/ghr_ token ends in a 6-char base62 CRC32 of
# the 30 chars before it (a longer ghr_ does not). A fine-grained PAT carries none.
b62="0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
is_live_token() {
    local t="$1" body seen="" ch c i j b n sum="" k prev=-1 run=0
    [ "${t#ghp_HIMMELFIXTURE}" = "$t" ] || return 1
    case "$t" in
        github_pat_*) body="${t#github_pat_}" ;;
        AIzaSy*) body="${t#AIzaSy}" ;;
        ya29.*) body="${t#ya29.}" ;;
        *) body="${t:4}" ;;
    esac
    n=${#body}
    for ((i = 0; i < n; i++)); do
        ch="${body:i:1}"
        case "$seen" in *"$ch"*) ;; *) seen="$seen$ch" ;; esac
        case "$t" in github_pat_*|AIzaSy*|ya29.*) ;; *) continue ;; esac
        k="${b62%%"$ch"*}"
        k=${#k}
        if [ "$k" -lt 62 ] && [ "$prev" -ge 0 ] && [ "$k" = $(((prev + 1) % 62)) ]; then run=$((run + 1)); else run=1; fi
        [ "$run" -ge 8 ] && return 1
        prev=$k
        [ "$k" -lt 62 ] || prev=-1
    done
    case "$t" in github_pat_*|AIzaSy*|ya29.*) [ "$n" -ge 20 ] && [ "${#seen}" -ge 8 ]; return ;; esac
    if [ "$n" -ne 36 ] || [ "${2:-0}" = 1 ]; then [ "${#seen}" -ge 8 ]; return; fi
    body="${t:4:30}"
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
    [ "$sum" = "${t:34}" ]
}

# Every distinct token in the text, not just the first: a token already alerted
# on must not hide a new one printed after it.
tokens=()
fakes=()
for scan_re in 'gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}' 'AIzaSy[A-Za-z0-9_-]{33}' 'ya29\.[A-Za-z0-9._-]+'; do
rest=$input
while [[ $rest =~ $scan_re ]]; do
    m="${BASH_REMATCH[0]}"
    t=$m
    rest="${rest#*"$m"}"
    if [[ $m == ya29.* ]]; then
        seg="${m:5}"; cut=$seg
        if [[ $seg =~ (ya29\.([A-Za-z0-9_-]\.)?[A-Za-z0-9_-]{20}|AIzaSy[A-Za-z0-9_-]{33}) ]]; then cut="${seg%%"${BASH_REMATCH[1]}"*}"; fi
        if [[ ${seg:20} =~ (gh[opusr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{82}) ]]; then
            g="${seg:20}"; g="${seg:0:20}${g%%"${BASH_REMATCH[1]}"*}"
            if [ "${#g}" -lt "${#cut}" ]; then cut=$g; fi
        fi
        if [ "$cut" != "$seg" ]; then t="ya29.$cut"; rest="${m#"$t"}$rest"; fi
    fi
    tail="${m#ghp_HIMMELFIXTURE}"
    [ "$tail" = "$m" ] || rest="$tail$rest"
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
    case "$m" in AIzaSy*) rest="${m#AIzaSy}$rest" ;; esac
done
done

# Names are read from the DECODED string values (jq), so an escaped `\n` before
# `NAME=` does not become part of the name; without jq, the raw text. Quotes may
# still be JSON-escaped there (`\"`), hence the backslash in the bracket.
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
    pmsg="TOKEN-IN-OUTPUT PLACEHOLDER: ${what} ($(describe "${fakes[@]}")) in a ${tool} tool call or result${session:+ in session ${session}} is a test fixture (the fixture prefix, no GitHub checksum, or a short, repeated or sequential body), not a credential. Nothing to rotate; the operator was not paged."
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
    # Wired for PostToolUse and PostToolUseFailure: answer with the event it fired on.
    event=$(jq -r '.hook_event_name // "PostToolUse"' <<<"$input" 2>/dev/null) || event="PostToolUse"
    case "$event" in PostToolUse|PostToolUseFailure) ;; *) event="PostToolUse" ;; esac
    jq -cn --arg m "$msg" --arg c "$ctx" --arg e "$event" \
        '{systemMessage: $m, hookSpecificOutput: {hookEventName: $e, additionalContext: $c}}'
else
    echo "$msg" >&2
fi

# One DM per (session, token): page when any token is new in this session. A
# sentinel claimed here is released again if the DM cannot be sent (no alert
# library, no chat id, a failed send), so a later call retries it. A sent DM
# writes "sent" into its sentinel; an empty one older than 2 minutes is a claim
# whose hook was killed mid-send (the 60s hook timeout), so it is reclaimed.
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
    if [ -f "$dir/$key" ] && [ ! -s "$dir/$key" ] && [ -n "$(find "$dir/$key" -mmin +2 2>/dev/null)" ]; then
        rm -f "$dir/$key" 2>/dev/null
    fi
    if ( set -o noclobber; : > "$dir/$key" ) 2>/dev/null; then claimed+=("$dir/$key"); fi
done
[ "${#claimed[@]}" -gt 0 ] || exit 0

lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/../lib/merge-block-alert.sh"
sent=0
# shellcheck source=../lib/merge-block-alert.sh
# shellcheck disable=SC1091
if { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
    chat=$(_mba_operator_chat) || chat=""
    if [ -n "$chat" ] && _mba_send "$chat" "$msg" token-in-output >/dev/null 2>&1 && [ "${_MBA_REFUSED:-0}" != 1 ]; then sent=1; fi
fi
if [ "$sent" = 0 ]; then
    rm -f "${claimed[@]}" 2>/dev/null
else
    for f in "${claimed[@]}"; do printf 'sent\n' > "$f" 2>/dev/null; done
fi
exit 0

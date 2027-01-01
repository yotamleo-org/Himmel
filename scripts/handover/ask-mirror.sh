#!/usr/bin/env bash
# Usage: ask-mirror.sh < <Stop hook payload JSON>
# Test seams: ASK_MIRROR_ROUTE replaces `bun <repo>/scripts/telegram/chief-route.ts`;
# ASK_MIRROR_OWE replaces owe.sh; ASK_MIRROR_ADD replaces `bun <repo>/scripts/telegram/needs-you.ts add`; ASK_MIRROR_TELL replaces chief_alert_t3. ASK_MIRROR_BUDGET_SEC (default 80) bounds the whole run.
set -u
SECONDS=0

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$KIT/../.." && pwd)"
OWE_SH="${ASK_MIRROR_OWE:-$KIT/chief-kit/owe.sh}"
command -v jq >/dev/null 2>&1 || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

payload=""
IFS= read -r -t 5 -d '' payload
[ -n "$payload" ] || exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "ask-mirror.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
fields="$(printf '%s' "$payload" | jq -r '[(.session_id // ""), (.transcript_path // "")] | @tsv' 2>/dev/null)" || exit 0  # swallow-ok: junk payload posts nothing
IFS='	' read -r session_id transcript <<EOF
$fields
EOF
[ -n "$session_id" ] || exit 0

# shellcheck disable=SC1091
if . "$REPO/scripts/lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh" 2>/dev/null || exit 0
# shellcheck source=../lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh"
root="$(handover_root 2>/dev/null)" || exit 0  # swallow-ok: no handover root, no chief to mirror for
[ -n "$root" ] || exit 0
own="${T3CODE_THREAD_ID:-}"
[ -n "$own" ] || [ -d "$root/.locks/queue" ] || exit 0

digest_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; fi
}

token_dir="${XDG_RUNTIME_DIR:-/tmp}/himmel-queue-lock"
chief_doc=""
[ -n "$own" ] || for lockdir in "$root"/.locks/queue/*-console.lock "$root"/.locks/queue/*-chief.lock; do
    [ -f "$lockdir/owner.json" ] || continue
    doc="$(jq -r '.handover // empty' "$lockdir/owner.json" 2>/dev/null)" || continue  # swallow-ok: an unreadable lock is not ours
    [ -n "$doc" ] || continue
    doc="${doc//\\//}"
    digest="$(digest_of "$session_id|$doc")"
    [ -n "$digest" ] || exit 0
    for tokfile in "$token_dir/$digest".*; do
        [ -f "$tokfile" ] && chief_doc="$doc"
    done
    [ -z "$chief_doc" ] || break
done
if [ -n "$own" ]; then
    thread_digest="$(digest_of "$own" | cut -c1-16)"
    [ -n "$thread_digest" ] || { echo "ask-mirror: no sha256 tool, nothing posted" >&2; exit 0; }
    chief="t3-$thread_digest"
else
    [ -n "$chief_doc" ] || exit 0
    chief="${chief_doc##*/}"; chief="${chief%.md}"
fi

reply="$(printf '%s' "$payload" | jq -r '.last_assistant_message // empty' 2>/dev/null)"  # swallow-ok: no reply field falls back to the transcript
if [ -z "$reply" ] && [ -n "$transcript" ] && [ -r "$transcript" ]; then
    reply="$(jq -R -s -r '
        [split("\n")[] | fromjson? // empty | select(.type == "user" or .type == "assistant")] as $e
        | ([range(0; $e | length) | select($e[.].type == "user")] | last // -1) as $u
        | [$e[($u + 1):][] | .message.content | arrays | .[] | select(.type == "text") | .text] | join("\n\n")
    ' "$transcript" 2>/dev/null)"
fi
[ -n "$reply" ] || exit 0
grep -Eq '^[[:blank:]]*((([0-9]+[.)])|-|\*|•)[[:blank:]]*)?Needs you:' <<<"$reply" || exit 0

budget="${ASK_MIRROR_BUDGET_SEC:-80}"
case "$budget" in ''|*[!0-9]*) budget=80 ;; esac
budget=$((10#$budget))

if [ -n "$own" ]; then
    # shellcheck source=../lib/git-clean.sh
    . "$REPO/scripts/lib/git-clean.sh" && git_env_scrub
    common="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="$REPO/.git"  # swallow-ok: no git, this checkout is the primary
    primary="${common%/*}"
    project="$(printf '%s' "${primary##*/}" | tr '[:upper:]' '[:lower:]')"
    pointer="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}/consoles/live-chief.json"
    jq -e --arg t "$own" 'index($t) != null' "${pointer%/*}/retired-chiefs.json" >/dev/null 2>&1 && exit 0  # swallow-ok: no list, or one that cannot be read, retires nobody
    live_thread() { jq -r --arg p "$project" 'select(.project == $p) | .thread | strings' "$pointer" 2>/dev/null; }
    current() { [ -f "$pointer" ] && [ -n "$(find "$pointer" -mmin -30)" ] && [ -n "$(live_thread)" ]; }
    if ! { current && [ "$(live_thread)" = "$own" ]; }; then
        refreshed=127
        t=$((budget / 2)); [ "$t" -lt 1 ] && t=1
        if [ -n "${ASK_MIRROR_REFRESH:-}" ]; then
            ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} "$ASK_MIRROR_REFRESH" >/dev/null </dev/null
            refreshed=$?
        elif [ -f "$primary/scripts/telegram/live-chief.ts" ]; then
            ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} bun "$primary/scripts/telegram/live-chief.ts" refresh >/dev/null </dev/null
            refreshed=$?
        fi
        nobody="ask-mirror: no current live-chief pointer at $pointer, nothing posted"
        if [ "$refreshed" -eq 0 ]; then
            current || { echo "$nobody" >&2; exit 0; }
            [ "$(live_thread)" = "$own" ] || exit 0
        else
            [ "$(live_thread)" = "$own" ] || { echo "$nobody" >&2; exit 0; }
        fi
    fi
fi

# shellcheck disable=SC2016
blocks="$(printf '%s' "$reply" | python3 -I -c '
import hashlib, json, re, sys
chief = sys.argv[1]
lines = sys.stdin.read().split("\n")
blocks, i, n = [], 0, len(lines)
def fence(i):
    code = []
    ticks = len(lines[i].strip()) - len(lines[i].strip().lstrip("`"))
    i += 1
    while i < n and not (set(lines[i].strip()) == {"`"} and len(lines[i].strip()) >= ticks):
        code.append(lines[i]); i += 1
    return "\n".join(code), i + 1
def squeeze(t):
    return re.sub(r"[ \t]+", " ", t).rstrip()
def digest(*parts):
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()
mark = re.compile(r"^[ \t]*(?:(?:\d+[.)]|[-*•])[ \t]*)?Needs you:")
nothing = re.compile(r"Needs you:\s*(?:nothing|none)(?: (?:new|else|more|further|now|right now|for now|today|from you|from me))*\s*(?:[.!,;:]|$)", re.I)
wants = re.compile(r"\?|\b(?:you|your|please|but|except|until|unless|approve|sign|reply|run|decide|confirm|allow)\b", re.I)
bang = re.compile(r"^[ \t]*!\s+\S")
item = re.compile(r"^[ \t]*(?:[-*•]|\d+[.)])\s")
span = re.compile(r"^\s*`([^`]+)`\s*$")
def cmd(l, cont, blank):
    if mark.match(l):
        return None
    ind = re.match(r"^(?: {4}|\t)[ \t]*\S", l)
    if cont and ind:
        return re.sub(r"^(?: {4}|\t)", "", l).rstrip()
    if bang.match(l):
        return l.strip()
    sp = span.match(l)
    if sp:
        return sp.group(1).strip()
    if ind and not item.match(l):
        return re.sub(r"^(?: {4}|\t)", "", l).rstrip()
    t = l.strip()
    if blank and re.match(r"^https?://\S+$", t):
        return t
    if blank and re.match(r"^[A-Za-z0-9._-]{4,64}$", t) and not re.match(r"^HIMMEL-\d+$", t) and (re.search(r"\d", t) or re.match(r"^[A-Z]+(-[A-Z]+)+$", t)):
        return t
    return None
def wrap(c):
    if not c:
        return ""
    if re.match(r"^https?://\S+$", c):
        return c
    f = "`" * max(3, max([len(m) for m in re.findall(r"`+", c)] or [0]) + 1)
    return f + "\n" + c + "\n" + f
while i < n:
    m = mark.match(lines[i])
    if not m:
        i += 1; continue
    first = lines[i]
    cut = m.end() - len("Needs you:")
    num = re.search(r"(?:^|\s)(\d+[.)])\s*$", first[:cut])
    first_n = squeeze(first[cut:])
    first_p = num.group(1) + " " + first_n if num else first_n
    more, groups, cur = [], [], []
    incont = fenced = False
    i += 1
    while i < n and lines[i].strip() and not mark.match(lines[i]):
        if incont and re.match(r"^(?: {4}|\t)[ \t]*\S", lines[i]):
            cur.append(cmd(lines[i], True, False)); i += 1
        elif lines[i].lstrip().startswith("```"):
            if cur:
                groups.append("\n".join(cur)); cur = []
            c, i = fence(i); groups.append(c); incont = False; fenced = True
        elif bang.match(lines[i]) or span.match(lines[i]):
            cur.append(cmd(lines[i], False, False)); i += 1; incont = True
        else:
            more.append(squeeze(lines[i])); i += 1; incont = False
    j = i
    last_bare = False
    for _ in range(n + 1):
        k = j
        while k < n and not lines[k].strip():
            k += 1
        if k >= n or mark.match(lines[k]):
            break
        gap = k > j
        l = lines[k]
        if l.lstrip().startswith("```") and not (cur and not last_bare and re.match(r"^(?: {4}|\t)[ \t]*\S", l)):
            if cur:
                groups.append("\n".join(cur)); cur = []
            c, j = fence(k); groups.append(c); last_bare = False; fenced = True
            continue
        c = cmd(l, bool(cur) and not last_bare, gap)
        if c is None:
            if not cur and not fenced:
                skipped, k2 = 0, k
                while k2 < n and not mark.match(lines[k2]) and not lines[k2].lstrip().startswith("```") and not (skipped == 1 and (bang.match(lines[k2]) or span.match(lines[k2]))):
                    skipped += bool(lines[k2].strip()); k2 += 1
                if k2 < n and not mark.match(lines[k2]):
                    more += [squeeze(x) for x in lines[k:k2] if x.strip()]; j = k2
                    continue
            break
        if not (bang.match(l) or span.match(l) or re.match(r"^(?: {4}|\t)[ \t]*\S", l)):
            if cur:
                groups.append("\n".join(cur)); cur = []
            groups.append(c); last_bare = True
        else:
            if gap and cur:
                cur.extend([""] * (k - j))
            cur.append(c); last_bare = False
        j = k + 1
    if cur:
        groups.append("\n".join(cur))
    i = j
    p = "\n".join([first_p] + more).strip()
    nf = "\n".join([first_n] + more).strip()
    nc = " ".join(nf.split())
    groups = [re.sub(r"\A(?:[ \t]*\n)+", "", g).rstrip() for g in groups]
    groups = [g for g in groups if g]
    c = "\n".join(groups)
    idle = nothing.match(nf)
    if idle and not wants.search(nf[idle.end():]):
        continue
    blocks.append({"key": digest(chief, nc, c), "askkey": digest(chief, nc),
                   "okey": "ask-" + digest(chief, nf, c)[:16], "ask": p, "code": c, "msgs": [wrap(g) for g in groups]})
for b in blocks:
    print(json.dumps(b))
' "$chief" 2>/dev/null)" || exit 0
[ -n "$blocks" ] || exit 0

state_dir="$root/.ask-mirror"
sent="$state_dir/$chief.sent"
posted_dir="$state_dir/$chief.posted"
mkdir -p "$state_dir" 2>/dev/null || exit 0

post() {
    local t=$((budget - SECONDS))
    [ "$t" -gt 90 ] && t=90
    [ "$t" -lt 1 ] && t=1
    if [ -n "$own" ]; then
        set -- reply --chief "$own" --kind chief-ask operator "$2"
    else
        set -- reply --chief "$chief" --owed "$1" --doc "$chief_doc" --kind chief-ask operator "$2"
    fi
    if [ -n "${ASK_MIRROR_ROUTE:-}" ]; then
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} "$ASK_MIRROR_ROUTE" "$@" >/dev/null </dev/null
    else
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} bun "$REPO/scripts/telegram/chief-route.ts" "$@" >/dev/null </dev/null
    fi
}

tell_chief() {
    if [ -n "${ASK_MIRROR_TELL:-}" ]; then "$ASK_MIRROR_TELL" "$1" >/dev/null </dev/null; return; fi
    local t=$((budget - SECONDS))
    [ "$t" -lt 1 ] && t=1
    # shellcheck source=../lib/merge-block-alert.sh
    ( . "$REPO/scripts/lib/merge-block-alert.sh" && MERGE_BLOCK_ALERT_TIMEOUT_SECS="$t" chief_alert_t3 "$1" )
}

put_on_list() {
    [ -n "$own" ] || return 1
    grep -qxF "list-$okey" "$sent" 2>/dev/null && return 0
    local text why rc t=$((budget - SECONDS))
    [ "$t" -lt 1 ] && t=1
    text="$(printf '%s' "${ask#*Needs you:}" | tr '\n\t' '  ')"
    if [ -n "${ASK_MIRROR_ADD:-}" ]; then
        why="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} "$ASK_MIRROR_ADD" "$text" 2>&1 >/dev/null </dev/null)"
    else
        why="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$t"} bun "$REPO/scripts/telegram/needs-you.ts" add "$text" 2>&1 >/dev/null </dev/null)"
    fi
    rc=$?
    [ -z "$why" ] || printf '%s\n' "$why" >&2
    if [ "$rc" = 3 ]; then
        answered=1
        tell_chief "Your question was not sent to the operator: Needs you:$text
$why" || echo "ask-mirror: the chief was not told that key $key was answered before" >&2
    fi
    [ "$rc" = 0 ] || return 1
    printf 'list-%s\n' "$okey" >> "$sent"
}

post_ask() {
    post "$okey" "$ask" || return 1
    [ -z "$own" ] || printf 'list-%s\n' "$okey" >> "$sent"
}

post_codes() {
    local m=0 id
    while [ "$m" -lt "$nmsg" ]; do
        id="$okey-code"
        [ "$m" -gt 0 ] && id="$okey-code$((m + 1))"
        post "$id" "$(printf '%s' "$row" | jq -r ".msgs[$m]")" || return 1
        m=$((m + 1))
    done
}

owed_bucket() {
    [ -n "$own" ] || { printf '%s' "${chief_doc%/*}"; return; }
    local slug
    # shellcheck source=../lib/user-slug.sh
    . "$REPO/scripts/lib/user-slug.sh" && slug="$(cd "$primary" && user_slug)" || return 1
    printf '%s/%s/%s' "$root" "$slug" "${primary##*/}"
}

owe() {
    local bucket about
    about="$(jq -cn --arg a "$line" --arg d "$(date +%F)" --arg s "ask-mirror:$chief" \
        '{actor:"operator",action:"next-step",next_action:$a,capability:"your-decision",due:$d,source_id:$s}')"
    bucket="$(owed_bucket)" && [ -d "$bucket" ] || { echo "ask-mirror: no owed bucket, owed row not written for key $key" >&2; return; }
    bash "$OWE_SH" add --bucket "$bucket" --chief "$chief" --kind step \
        --text "$1: $line" --identity "$key" --metadata "$about" >/dev/null 2>&1 </dev/null \
        || echo "ask-mirror: owed row not written for key $key" >&2
}

while IFS= read -r row; do
    [ -n "$row" ] || continue
    key="$(printf '%s' "$row" | jq -r '.key')"
    askkey="$(printf '%s' "$row" | jq -r '.askkey')"
    okey="$(printf '%s' "$row" | jq -r '.okey')"
    ask="$(printf '%s' "$row" | jq -r '.ask')"
    code="$(printf '%s' "$row" | jq -r '.code')"
    nmsg="$(printf '%s' "$row" | jq -r '.msgs | length')"
    [ -n "$key" ] && [ -n "$ask" ] && [ -n "$okey" ] || continue
    grep -qxF "$key" "$sent" 2>/dev/null && continue
    [ -z "$code" ] && grep -qxF "$askkey" "$sent" 2>/dev/null && continue
    line="$(printf '%s' "$ask" | tr '\n\t' '  ')"
    if [ "$SECONDS" -ge "$budget" ]; then
        owe "Telegram ask not posted, check the bridge"
        continue
    fi
    stored="$posted_dir/$okey"
    if [ -s "$stored" ]; then
        ask="$(cat "$stored")"
    elif mkdir -p "$posted_dir" 2>/dev/null; then
        printf '%s' "$ask" > "$stored.$$" 2>/dev/null && mv -f "$stored.$$" "$stored" 2>/dev/null
    fi
    answered=0
    if { put_on_list || [ "$answered" = 1 ] || post_ask; } && { [ "$answered" = 1 ] || post_codes; }; then
        printf '%s\n%s\n' "$key" "$askkey" >> "$sent"
    else
        export CHIEF_ROUTE_RECEIPT_WAIT_SEC=0
        owe "Telegram ask not delivered, check the bridge"
    fi
done <<EOF
$blocks
EOF
exit 0

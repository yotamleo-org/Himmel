#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell/mcp__* — the dispatched-worker write fence.
#
# Two command-text fences for EVERY dispatched worker, whatever its lane:
#   - the pin-dir class: a Bash/PowerShell command whose text names the
#     hook-integrity pin directory is denied, so a worker cannot forge a pin to
#     match a tampered guard;
#   - the anchor-tamper class: a command that repoints origin/<default branch>
#     (the ref the hook-integrity re-pin trusts) is denied.
# Both are described at their class headers below.
#
# Worker detection: HIMMEL_WORKER=1, the lane-agnostic marker a dispatched
# worker's child env carries (claudexChildEnv in scripts/telegram/spawn-claudex.ts
# sets it; a future lane inherits this fence by setting the same var, not by
# editing this file). A headed operator session sets no marker and exits on the
# first check below — near-zero overhead, before the jq availability check.
#
# Exit codes: 0 allow; 2 block (stderr shown to the worker).
#
# WHAT THIS HOOK IS AND IS NOT A TRUST ROOT FOR (scoped narrowly):
#   - This hook's ABSENCE fails closed IN A DISPATCHED WORKER: it is registered
#     --fail-closed-when HIMMEL_WORKER=1, so DELETING it there no longer
#     silently exits 0. The marker is WORKER-NESS: a session without it has
#     ordinary optional semantics, because a missing hook is normal outside a
#     himmel worktree.
#   - It is NOT proof against a worker REWRITING project-owned hook code. The
#     plugin registers the hook at $CLAUDE_PROJECT_DIR/scripts/hooks/, which in a
#     worker is the worker's worktree, and the worker's envelope grants
#     Edit(<worktree>/**) plus Bash(node *)/Bash(bash *). A worker that replaces
#     this file with `exit 0` neuters the guard for every later tool call.
# Closing THAT is an architecture change, not a hook edit — run the guard from
# a dispatcher-owned path outside worker Edit roots, or hash-verify it at
# invocation against a dispatcher-recorded digest.
# Do not restate the broad "nothing worker-reachable can affect this guard"
# claim anywhere; it was never true of the hook file itself.
#
# HONEST RESIDUAL (kept from record-hook-integrity.sh's own note):
# record-hook-integrity.sh's pin file lives in an ordinary user-writable
# directory ($HIMMEL_HOOK_INTEGRITY_DIR, default ~/.claude/himmel/hook-integrity)
# — outside every worker's Edit(<worktree>) grant, but NOT outside its
# Bash(node *)/Bash(bash *) reach. `bash -c 'echo ... > .../hook-
# integrity/$SESSION_ID.json'` forges a pin to match a tampered guard. The
# fences are command-TEXT fences: they deny a Bash/PowerShell command whose text
# contains the pin directory as a (slash/case-normalized) literal substring. They
# are NOT a filesystem permission boundary: an OS-user-level attacker (chmod the
# pin file writable first, a second process, a language runtime that builds the
# path from characters/bytes never spelled out as that substring) is OUT OF
# SCOPE — the same residual as every other command-text hook here. Bypass:
# HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1, shared with run-hook-with-bash.js's own
# mid-session-hook-edit escape hatch (the same legitimate operator situation) and
# scoped exactly as the launcher scopes it there: honoured, and audited, only
# inside a linked worktree of the session's recorded repo (see
# bypass_honoured below); the spawners also strip it from every worker child env.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

[ "${HIMMEL_WORKER:-0}" = "1" ] || [ "${HIMMEL_CONSOLE_LEG:-0}" = "t3" ] || exit 0

# shellcheck disable=SC2154  # rc is assigned by rc=$? inside the same trap string
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-worker-write-fence.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-worker-write-fence: jq not on PATH — refusing to evaluate on a dispatched worker; install jq" >&2
    exit 2
fi

input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)

tool_is_shell=0
case "$tool" in Bash|PowerShell) tool_is_shell=1 ;; esac

bypass_memo=""
bypass_canon() { (cd -P "$1" 2>/dev/null && pwd -P); }
bypass_abs() {
    case "$1" in
        /*) return 0 ;;
    esac
    return 1
}
bypass_secs=""
bypass_tmpd=""
bypass_common=""
bypass_git() {
    GIT_NO_REPLACE_OBJECTS=1 timeout "$bypass_secs" git -C "$bypass_tmpd" --git-dir="$bypass_common" "$@"
}
bypass_honoured() {
    [ "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-0}" = "1" ] || return 1
    if [ -n "$bypass_memo" ]; then return "$bypass_memo"; fi
    bypass_memo=1
    local top cwd hook_dir hook_file sid rec gd common own ms first found complete f p pc
    local dot_git line ptr pd sink pid sess audit_line via
    [ -n "${CLAUDE_PROJECT_DIR:-}" ] || return 1
    top=$(bypass_canon "$CLAUDE_PROJECT_DIR") || return 1
    cwd=$(pwd -P) || return 1
    case "$cwd/" in "$top"/*) ;; *) return 1 ;; esac
    hook_file="${BASH_SOURCE[0]}"
    [ -f "$hook_file" ] && [ ! -L "$hook_file" ] || return 1
    hook_dir=$(bypass_canon "$(dirname "$hook_file")") || return 1
    case "$hook_dir/" in "$top"/*) ;; *) return 1 ;; esac

    sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null) || return 1
    case "$sid" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    rec="${HIMMEL_HOOK_INTEGRITY_DIR:-$HOME/.claude/himmel/hook-integrity}/$sid.json"
    [ -f "$rec" ] || return 1
    gd=$(jq -r '.git_dir // empty' "$rec" 2>/dev/null) || return 1
    bypass_abs "$gd" || return 1
    common=$(bypass_canon "$gd") || return 1

    command -v timeout >/dev/null 2>&1 || return 1
    ms="${HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS:-}"
    case "$ms" in ''|*[!0-9]*) ms=5000 ;; esac
    if [ "${#ms}" -gt 9 ] || [ "$((10#$ms))" -le 0 ]; then ms=5000; fi
    bypass_secs=$(( (10#$ms + 999) / 1000 ))
    bypass_tmpd="${TMPDIR:-/tmp}"
    bypass_common="$common"
    own=$(bypass_git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    [ "$(bypass_canon "$own")" = "$common" ] || return 1
    first=1
    found=0
    complete=0
    while IFS= read -r -d '' f; do
        case "$f" in
            'bypass-list-complete') complete=1 ;;
            'worktree '*)
                p=${f#worktree }
                if [ "$first" = 1 ]; then
                    first=0
                else
                    pc=$(bypass_canon "$p") || continue
                    if [ "$pc" = "$top" ]; then found=1; fi
                fi
                ;;
        esac
    done < <(bypass_git worktree list --porcelain -z 2>/dev/null && printf 'bypass-list-complete\0')
    [ "$complete" = 1 ] && [ "$found" = 1 ] || return 1

    dot_git="$top/.git"
    [ -f "$dot_git" ] && [ ! -L "$dot_git" ] || return 1
    line=""
    IFS= read -r line < "$dot_git" || [ -n "$line" ] || return 1
    line=${line%$'\r'}
    case "$line" in 'gitdir: '?*) ptr=${line#gitdir: } ;; *) return 1 ;; esac
    bypass_abs "$ptr" || ptr="$top/$ptr"
    pd=$(bypass_canon "$ptr") || return 1
    [ "$(dirname "$pd")" = "$common/worktrees" ] || return 1

    sink="$common/hook-integrity-bypass.jsonl"
    [ ! -L "$sink" ] || return 1
    if [ -e "$sink" ]; then [ -f "$sink" ] || return 1; fi
    sess=""
    pid="${CLAUDE_PID:-}"
    case "$pid" in
        ''|*[!0-9]*) ;;
        *) [ ! -r "/proc/$pid/cmdline" ] || sess=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | awk 'prev == "-n" { print; exit } { prev = $0 }') || sess="" ;;
    esac
    case "${HIMMEL_MAINTAINER_ACTION:-}" in ''|[!a-z]*|*[!a-z0-9-]*) via=launching-shell ;; *) via="$HIMMEL_MAINTAINER_ACTION" ;; esac
    audit_line=$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" --arg session "$sess" --arg sid "$sid" \
        --arg cwd "$cwd" --arg wt "$top" --arg hook "$hook_dir/$(basename "$hook_file")" --arg via "$via" \
        '{ts: $ts, session: (if $session == "" then null else $session end), session_id: $sid, cwd: $cwd, worktree: $wt, hook_paths: [$hook], via: $via}' 2>/dev/null) || return 1
    [ -n "$audit_line" ] || return 1
    ( umask 077; printf '%s\n' "$audit_line" >> "$sink" ) 2>/dev/null || return 1
    bypass_memo=0
    bypass_upkeep "$via" "$hook_file"
    return 0
}
bypass_upkeep() {
    local via="$1" hook_file="$2" err="" rc=0 reason f row host
    [ -n "${HOME:-}" ] || return 0
    err=$(printf '%s' "$input" | env -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK timeout "$bypass_secs" bash "$hook_file" 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 2 ] || return 0
    case "$err" in *"repoint origin"*) reason=anchor ;; *) reason=pin-dir ;; esac
    f="$HOME/.himmel/state/upkeep-requests.jsonl"
    host=$(uname -n) || host=unknown
    row=$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" --arg host "$host" --arg reason "$reason" --arg via "$via" \
        '{v: 1, ts: $ts, host: $host, source: "maintainer-use", kind: "hook-bypass", class: "hook-edit", reason: $reason, outcome: "honoured", via: $via}' 2>/dev/null) || return 0
    # shellcheck disable=SC2016  # $1 and $2 are the child shell's own arguments
    ( umask 077; mkdir -p "${f%/*}" && [ ! -L "$f" ] && { [ ! -e "$f" ] || [ -f "$f" ]; } && timeout "$bypass_secs" bash -c 'printf "%s\n" "$1" >> "$2"' _ "$row" "$f" ) 2>/dev/null || true
    return 0
}

if [ "$tool_is_shell" = 1 ] && ! bypass_honoured; then
    pin_cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    if [ -n "$pin_cmd" ]; then
        pin_dir_raw="${HIMMEL_HOOK_INTEGRITY_DIR:-$HOME/.claude/himmel/hook-integrity}"
        drive_to_posix() {
            printf '%s' "$1" | sed -E 's#([^a-z0-9]|^)([a-z]):/#\1/\2/#g'
        }
        pin_dir_norm=$(printf '%s' "$pin_dir_raw" | tr '\134' '/' | tr '[:upper:]' '[:lower:]')
        pin_dir_norm=${pin_dir_norm%/}
        pin_dir_norm=$(drive_to_posix "$pin_dir_norm")
        cmd_norm=$(printf '%s' "$pin_cmd" | tr '\134' '/' | tr '[:upper:]' '[:lower:]')
        cmd_norm=$(drive_to_posix "$cmd_norm")
        pin_text_hit() {
            grep -qF "$pin_dir_norm" <<< "$1" ||
            grep -qE '\$\{?(env:)?himmel_hook_integrity_dir\}?' <<< "$1" ||
            grep -qF 'himmel/hook-integrity' <<< "$1"
        }
        pin_hit=0
        [ -n "$pin_dir_norm" ] && pin_text_hit "$cmd_norm" && pin_hit=1
        if [ "$pin_hit" = 0 ] && [ -n "$pin_dir_norm" ]; then
            tool_cwd=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
            [ -z "$tool_cwd" ] && tool_cwd="$PWD"
            nul_marker_hit=0
            pin_soh_re='`u\{0*1\}'
            case "$pin_cmd$tool_cwd" in
                *$'\001NUL\001'*) nul_marker_hit=1 ;;
            esac
            if [ "$nul_marker_hit" = 0 ] && [[ "$pin_cmd" =~ $pin_soh_re ]]; then
                nul_marker_hit=1
            fi
            if [ "$nul_marker_hit" = 1 ]; then
                echo "⛔ block-worker-write-fence: refusing a command or cwd that carries or builds the reserved SOH-NUL-SOH byte sequence; no legitimate path holds it." >&2
                exit 2
            fi
            while IFS= read -r script_path; do
                [ -z "$script_path" ] && continue
                case "$script_path" in
                    /*|[A-Za-z]:*) resolved="$script_path" ;;
                    *) resolved="$tool_cwd/$script_path" ;;
                esac
                if [ ! -f "$resolved" ] || [ ! -r "$resolved" ]; then continue; fi
                script_norm=$(tr '\134' '/' < "$resolved" 2>/dev/null | tr '[:upper:]' '[:lower:]') || continue
                script_norm=$(drive_to_posix "$script_norm")
                if pin_text_hit "$script_norm"; then
                    pin_hit=1
                    break
                fi
            done <<PINSCRIPTS
$(pwsh_flag=0; [ "$tool" = "PowerShell" ] && pwsh_flag=1
printf '%s' "$pin_cmd" | awk -v initcwd="$tool_cwd" -v pwsh="$pwsh_flag" '
# NOTE for future editors: everything from here to the closing quote is ONE
# single-quoted shell string, so an apostrophe anywhere inside it -- in a
# comment included -- ends that string early and the hook then fails at
# RUNTIME. bash -n does not catch it. Keep this program apostrophe-free.
#
# ESC is the DIALECT escape character: backslash for bash, backtick for
# PowerShell. One variable drives both the
# in-token escape handling in scan_line() and the line-continuation join in
# the main block, so the two dialects share one mechanism instead of two
# parallel patches.
BEGIN { SQ = sprintf("%c", 39); NUL = sprintf("%c", 0); if (NUL == "") NUL = "\001NUL\001"; ESC = pwsh ? "`" : "\\"; cwd_cand[1] = initcwd; ncand = 1; MAXCAND = 32 }
function is_abs(p) {
    if (p ~ /^\//) return 1
    if (p ~ /^[A-Za-z]:[\/\\]/) return 1
    return 0
}
function join(base, rel) {
    if (is_abs(rel)) return rel
    if (base == "") return rel
    return base "/" rel
}
function is_interpreter(tok,    base, n, parts) {
    if (tok == "." || tok == "source") return 1
    n = split(tok, parts, /[\/\\]/)
    base = parts[n]
    if (base == "bash" || base == "sh" || base == "node") return 1
    return 0
}
function is_direct_exec_prefix(tok) {
    if (tok ~ /^\.\.?\//) return 1
    if (tok ~ /^\//) return 1
    if (tok ~ /^[A-Za-z]:[\/\\]/) return 1
    return 0
}
# A resolved path holding a NUL cannot name a file on ANY platform, so there
# is nothing on disk for the pin scan to read and the real command reaches no
# file either -- skip emitting it rather than emitting a lookalike. This is not
# a bypass: a worker who puts `0 in a path has written a command that executes
# nothing. It has to be filtered before PRINTING, because the bash reader below
# cannot carry a NUL in a shell variable -- `read` silently DROPS it, which
# would splice for<NUL>ge.sh back into the genuinely existing forge.sh and deny
# a command PowerShell never pointed there. Caught by the escape-grammar
# enumeration in the scoped suite.
#
# Round-4 [codex-2]: the check must sit on the EMITTED path, not on tok[]. A
# NUL can also arrive through the modeled cwd -- `cd path`0suffix` puts one in
# a candidate directory -- and a token-only test let that through to the same
# silent repair. Filtering where the value is finally produced covers both
# inputs at once, which is why the two per-input tests were replaced rather
# than added to.
function has_nul(str) { return index(str, NUL) > 0 }
function run_segment(   j, i, target, seen, n2, cand) {
    if (ntok == 0) return
    if (tok[1] == "cd" && ntok >= 2 && substr(tok[2], 1, 1) != "-") {
        # A real cd success depends on filesystem state neither this hook
        # nor the eventual real shell has resolved yet at scan time, and an
        # earlier segment in the SAME command may create or remove the target
        # before the real cd runs.
        # Rather
        # than guess, FORK: every candidate cwd survives unchanged (the cd
        # fails, the shell stays put) AND gains a second candidate advanced
        # to the joined target (the cd succeeds) -- so whichever branch the
        # real shell actually takes, one of our tracked candidates matches
        # it. De-duped via `seen` so a repeated/no-op cd does not grow the set.
        #
        # cwd_cand[1] is a PROTECTED invariant: it is always built by
        # advancing cwd_cand[1] from the PRIOR round, so it recursively
        # tracks "every cd so far succeeded" -- the single most realistic
        # real-shell outcome. Placing it first and truncating only from the
        # tail (below) guarantees this chain can never be evicted by the cap,
        # however many distinct cd targets a command chains.
        n2 = 0
        delete seen
        target = join(cwd_cand[1], tok[2])
        seen[target] = 1
        new_cand[++n2] = target
        # The two branches per candidate are emitted INTERLEAVED
        # (unchanged, then advanced, per candidate) rather than as an
        # unchanged block followed by an advanced block, so the cap
        # below degrades both branches evenly.
        for (i = 1; i <= ncand; i++) {
            if (!(cwd_cand[i] in seen)) { seen[cwd_cand[i]] = 1; new_cand[++n2] = cwd_cand[i] }
            if (i == 1) continue
            target = join(cwd_cand[i], tok[2])
            if (!(target in seen)) { seen[target] = 1; new_cand[++n2] = target }
        }
        if (n2 > MAXCAND) n2 = MAXCAND
        delete cwd_cand
        for (i = 1; i <= n2; i++) cwd_cand[i] = new_cand[i]
        ncand = n2
        delete new_cand
        return
    }
    # Fail-closed by construction: every candidate cwd is resolved and
    # printed as its OWN line, and the bash caller (see the while-read loop
    # below this awk block) sets pin_hit=1 the moment ANY printed line has file
    # content matches -- i.e. the candidates combine with OR, not AND/majority.
    # One matching candidate is enough to deny; this must never change to
    # requiring agreement across candidates, which would silently reopen
    # every cd-uncertainty bypass this fork model exists to close.
    if (is_interpreter(tok[1])) {
        j = 2
        while (j <= ntok && substr(tok[j], 1, 1) == "-") j++
        if (j <= ntok) for (i = 1; i <= ncand; i++) {
            cand = join(cwd_cand[i], tok[j])
            if (!has_nul(cand)) print cand
        }
    } else if (is_direct_exec_prefix(tok[1])) {
        for (i = 1; i <= ncand; i++) {
            cand = join(cwd_cand[i], tok[1])
            if (!has_nul(cand)) print cand
        }
    }
}
# PowerShell backtick escapes are not
# just "the next character, literally" -- the backtick introduces a small set of
# SEQUENCES that stand for control characters, and for anything else the
# backtick is dropped and the character stands for itself. Modelling only the
# self-escaping trio (backtick, dollar, double-quote) left `q resolving to a
# literal backtick plus q instead of plain q, so a perfectly ordinary
# PowerShell command like  bash "C:/dir/`forge.sh"  -- which really does run
# forge.sh -- produced a path matching no file and the script went unscanned.
# That is a fail-OPEN, and unlike the control-character sequences it needs no
# exotic filename at all.
function pwsh_unescape(c) {
    if (c == "n") return "\n"
    if (c == "t") return "\t"
    if (c == "r") return "\r"
    if (c == "a") return "\007"
    if (c == "b") return "\b"
    if (c == "f") return "\f"
    if (c == "v") return "\013"
    # `0 is NUL. Returning the EMPTY string here looked harmless and was not:
    # it DELETES the sequence, so for`0ge.sh collapsed onto the genuinely
    # existing forge.sh and the fence denied a command PowerShell would never
    # have pointed there -- a false positive, caught by the grammar
    # enumeration below in the test suite. Emit a real NUL instead: no filename
    # on any platform can contain one, so the modeled path correctly matches
    # nothing, which is exactly what the real command does.
    if (c == "0") return NUL
    return c
}
# PowerShell also has a
# VARIABLE-LENGTH escape, `u{...}, which pwsh_unescape() above cannot express
# because it resolves exactly one character. Checked against a real PowerShell
# 7.6.5 rather than inferred, in BOTH contexts:
#     "`u{66}orge"  -> forge          (double-quoted)
#      `u{66}orge   -> forge          (bare argument)
# so `u{66}orge.sh really does execute forge.sh, while a model that stops at
# one-character escapes looks for a literal u{66}orge.sh, finds nothing, and
# scans nothing. A fail-OPEN, and an encoding a worker can apply to ANY path.
#
# Returns how many input characters the whole sequence occupies, counted from
# the escape character itself, or 0 when this is not one; the resolved
# character is left in PWSH_U. The hex is converted by hand because gawk
# strtonum() does not exist in mawk, and this hook must not care which awk it
# gets. Codepoints above 255 depend on the awk sprintf: gawk emits the wide
# character, mawk truncates -- the evasion class this closes is ASCII paths,
# where both are exact.
function pwsh_unicode(line, p,   rest, hex, i, c, n, d) {
    rest = substr(line, p + 1)
    if (rest !~ /^u\{[0-9A-Fa-f]+\}/) return 0
    hex = rest
    sub(/^u\{/, "", hex)
    sub(/\}.*/, "", hex)
    if (length(hex) > 6) return 0
    n = 0
    for (i = 1; i <= length(hex); i++) {
        c = tolower(substr(hex, i, 1))
        d = index("0123456789abcdef", c) - 1
        n = n * 16 + d
    }
    if (n <= 0) return 0
    PWSH_U = sprintf("%c", n)
    return length(hex) + 4
}
# Count the escape characters a line ENDS with. An
# ODD count means the last one escapes the newline (a real line continuation);
# an even count is escaped literal escape characters and the line really ends.
function trailing_escapes(s,   n, L) {
    L = length(s)
    n = 0
    while (n < L && substr(s, L - n, 1) == ESC) n++
    return n
}
function scan_line(line,   p, ch, nextch, uadv) {
    ntok = 0
    cur = ""
    inq = ""
    esc = 0
    for (p = 1; p <= length(line); p++) {
        ch = substr(line, p, 1)
        if (esc) { cur = cur (pwsh ? pwsh_unescape(ch) : ch); esc = 0; continue }
        if (inq == SQ) {
            # PowerShell embeds a literal quote by
            # DOUBLING it -- two quote characters in a row INSIDE a
            # single-quoted string are one literal quote character in the
            # token, not a close followed by a reopen. Reading them as
            # close-then-reopen dropped that character, producing a path that
            # matches no file on disk, so the real script was never
            # content-scanned: a fail-OPEN. pwsh-gated because bash has no
            # doubling rule -- there two adjacent single-quoted strings really
            # do concatenate, which close-then-reopen already models
            # correctly.
            if (ch == SQ) {
                if (pwsh && substr(line, p + 1, 1) == SQ) { cur = cur SQ; p++; continue }
                inq = ""
            } else { cur = cur ch }
            continue
        }
        if (inq == "\"") {
            if (ch == "\"") { inq = ""; continue }
            # Inside a double-quoted PowerShell string
            # the backtick ALWAYS escapes -- there is no "unrecognized escape
            # keeps the backtick" rule the way bash keeps a backslash before an
            # ordinary character (the bash lookahead just below is deliberately
            # narrow because real bash IS narrow there). pwsh_unescape() above
            # decides what the escaped character resolves TO.
            if (pwsh && ch == ESC) {
                uadv = pwsh_unicode(line, p)
                if (uadv > 0) { cur = cur PWSH_U; p += uadv - 1; continue }
                esc = 1
                continue
            }
            if (!pwsh && ch == ESC) {
                nextch = (p < length(line)) ? substr(line, p + 1, 1) : ""
                if (nextch == "$" || nextch == "`" || nextch == "\"" || nextch == "\\") esc = 1
                else cur = cur ch
                continue
            }
            cur = cur ch
            continue
        }
        # Unquoted: the dialect escape character consumes the next character
        # literally, so an escaped `;`/`&`/`|`/space belongs to the TOKEN and
        # is not a segment or token boundary. Before
        # this, the PowerShell arm had no escape handling of any kind, so a
        # backtick-escaped separator inside an unquoted PowerShell path split
        # the command mid-token and the real script file went unscanned.
        if (ch == ESC) {
            if (pwsh) {
                uadv = pwsh_unicode(line, p)
                if (uadv > 0) { cur = cur PWSH_U; p += uadv - 1; continue }
            }
            esc = 1
            continue
        }
        if (ch == "\"" || ch == SQ) { inq = ch; continue }
        if (ch == " " || ch == "\t") {
            if (cur != "") { ntok++; tok[ntok] = cur; cur = "" }
            continue
        }
        if (ch == ";" || ch == "&" || ch == "|") {
            if (cur != "") { ntok++; tok[ntok] = cur; cur = "" }
            run_segment()
            ntok = 0
            delete tok
            continue
        }
        cur = cur ch
    }
    if (cur != "") { ntok++; tok[ntok] = cur }
    run_segment()
    delete tok
}
{
    # A bash backslash-newline (or PowerShell
    # backtick-newline) continuation joins two PHYSICAL lines into ONE logical
    # command before the real shell parses it. Each awk input record is one
    # physical line, so without this pre-pass a script path split across a
    # continuation extracted as two unrelated fragments and the real file was
    # never scanned -- a fail-OPEN. Join first, scan the logical line.
    #
    # Residual: a trailing escape character inside a SINGLE-quoted string is
    # literal in both dialects, not a continuation, and this pre-pass runs
    # ahead of quote tracking so it joins there too. That is not a
    # regression -- the unjoined fragments missed the path just the same --
    # and the join direction adds candidates rather than removing them.
    #
    # Strip ONE terminal carriage
    # return first. A command submitted with CRLF line endings keeps the \r in
    # each awk record (RS is \n), so the escape character that continues the
    # line is no longer the LAST character and the join below never fires --
    # the continued path splits back into two fragments and the real script
    # goes unscanned. Verified as a live fail-OPEN on both dialects before this
    # line existed. Stripping here, at the single entry point, also keeps a
    # stray \r out of every token scan_line() builds, rather than fixing it per
    # branch further down.
    line = $0
    sub(/\r$/, "", line)
    if (trailing_escapes(line) % 2 == 1) {
        pending = pending substr(line, 1, length(line) - 1)
        next
    }
    scan_line(pending line)
    pending = ""
}
END { if (pending != "") scan_line(pending) }
')
PINSCRIPTS
        fi
        if [ "$pin_hit" = 1 ]; then
            {
                echo "⛔ block-worker-write-fence: refusing a Bash/PowerShell command that"
                echo "    references the hook-integrity pin directory ($pin_dir_raw)."
                echo "    A dispatched worker's shell must never touch a pin file there — doing"
                echo "    so could forge the hook-integrity check."
                echo "    Legitimate mid-session hook-integrity work: set"
                echo "    HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 in the LAUNCHING shell — honoured only"
                echo "    inside a linked worktree of the session's recorded repo, and audited"
                echo "    — in the primary checkout this fence stays on."
            } >&2
            exit 2
        fi
    fi
fi

join_line_continuations() {
    awk '
        {
            line = $0
            cr = ""
            if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
            n = 0
            L = length(line)
            while (n < L && substr(line, L - n, 1) == "\\") n++
            if (n % 2 == 1) {
                pend = pend substr(line, 1, L - 1)
                next
            }
            printf "%s%s%s\n", pend, line, cr
            pend = ""
        }
        END { if (pend != "") printf "%s\n", pend }
    '
}

if [ "$tool_is_shell" = 1 ] && ! bypass_honoured; then
    anchor_cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    if [ -n "$anchor_cmd" ]; then
        anchor_cmd_joined=$(printf '%s' "$anchor_cmd" | join_line_continuations)
        anchor_cmd_lc=$(printf '%s' "$anchor_cmd_joined" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')

        anchor_unquote() {
            sed -E 's/\\(.)/\1/g' <<< "$1" | tr -d "\"'"
        }
        anchor_cmd_norm=$(anchor_unquote "$anchor_cmd_lc")

        anchor_dollar_quote='$'"'"''
        anchor_ansi_c_hit=0
        case $anchor_cmd_lc in
            *"$anchor_dollar_quote"*)
                while IFS= read -r anchor_ansi_seg; do
                    case $anchor_ansi_seg in
                        *"$anchor_dollar_quote"*) ;;
                        *) continue ;;
                    esac
                    anchor_ansi_tok=""
                    anchor_ansi_rest=""
                    read -r anchor_ansi_tok anchor_ansi_rest <<< "$anchor_ansi_seg" || true
                    [ "$(anchor_unquote "$anchor_ansi_tok")" = "git" ] || continue
                    case $anchor_ansi_rest in
                        *"$anchor_dollar_quote"*) anchor_ansi_c_hit=1; break ;;
                    esac
                done <<< "$(printf '%s' "$anchor_cmd_lc" | tr ';&|()' '\n')"
                ;;
        esac

        anchor_remote_verb_hit=0
        anchor_expect_verb=0
        while IFS= read -r anchor_word; do
            [ -n "$anchor_word" ] || continue
            if [ "$anchor_expect_verb" = 1 ]; then
                case $anchor_word in
                    -*) continue ;;
                esac
                anchor_expect_verb=0
                case $anchor_word in
                    add|remove|rm|rename|set-url|set-head)
                        anchor_remote_verb_hit=1
                        break
                        ;;
                esac
            fi
            if [ "$anchor_word" = remote ]; then anchor_expect_verb=1; fi
        done <<< "$(printf '%s' "$anchor_cmd_norm" | tr ' \t' '\n')"

        anchor_kw_hit=0
        if [ "$anchor_remote_verb_hit" = 1 ] ||
           grep -qF 'refs/remotes/' <<< "$anchor_cmd_norm" ||
           grep -qF 'remotes/origin/' <<< "$anchor_cmd_norm" ||
           grep -qF 'symbolic-ref' <<< "$anchor_cmd_norm" ||
           grep -qF 'update-ref' <<< "$anchor_cmd_norm" ||
           grep -qF 'insteadof' <<< "$anchor_cmd_norm" ||
           grep -qF 'remote.origin.url' <<< "$anchor_cmd_norm"; then
            anchor_kw_hit=1
        fi

        anchor_remote_set=""
        anchor_remote_set_ready=0
        anchor_remote_set_failed=0
        anchor_load_remote_set() {
            if [ "$anchor_remote_set_ready" = 1 ]; then return 0; fi
            anchor_remote_set_ready=1
            local dir names refs
            dir="${CLAUDE_PROJECT_DIR:-}"
            if [ -z "$dir" ]; then
                dir=$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd -P) || dir=""
            fi
            names=$(git -C "$dir" remote 2>/dev/null) || {
                anchor_remote_set_failed=1; return 0; }
            refs=$(git -C "$dir" for-each-ref --format='%(refname:lstrip=2)' refs/remotes/ 2>/dev/null | sed 's|/.*||') || {
                anchor_remote_set_failed=1; return 0; }
            anchor_remote_set=$(printf '%s\n%s\n' "$names" "$refs" \
                | LC_ALL=C tr '[:upper:]' '[:lower:]' | grep -v '^$' || true)
        }

        anchor_seg_rw='^[[:space:]]*git([[:space:]]+-[a-z-]+([[:space:]]+[^[:space:]]+)?)*[[:space:]]+(fetch|push|pull)([[:space:]]|$)'
        anchor_refspec_hit=0
        anchor_segs=$(printf '%s' "$anchor_cmd_norm" | tr ';&|()' '\n')
        while IFS= read -r anchor_seg; do
            grep -qE "$anchor_seg_rw" <<< "$anchor_seg" || continue
            anchor_words=$(printf '%s' "$anchor_seg" | tr ' \t' '\n')
            while IFS= read -r anchor_word; do
                case $anchor_word in *:*) ;; *) continue ;; esac
                # remote (`https://host/repo`) leaves `//host/repo`, which
                anchor_dst=${anchor_word#*:}
                case $anchor_dst in
                    refs/remotes/*) anchor_refspec_hit=1 ;;
                    refs/*) ;;
                    */*)
                        anchor_load_remote_set
                        if [ "$anchor_remote_set_failed" = 1 ]; then
                            anchor_refspec_hit=1
                        elif grep -qxF "${anchor_dst%%/*}" <<< "$anchor_remote_set"; then
                            anchor_refspec_hit=1
                        fi
                        ;;
                esac
                if [ "$anchor_refspec_hit" = 1 ]; then break; fi
            done <<< "$anchor_words"
            if [ "$anchor_refspec_hit" = 1 ]; then break; fi
        done <<< "$anchor_segs"

        if [ "$anchor_kw_hit" = 1 ] || [ "$anchor_refspec_hit" = 1 ] ||
           [ "$anchor_ansi_c_hit" = 1 ]; then
            {
                echo "⛔ block-worker-write-fence: refusing a Bash/PowerShell command that could"
                echo "    repoint origin/<default branch> — a fetch/push/pull carrying an explicit"
                echo "    refspec that WRITES a remote-tracking ref (refs/remotes/… or the"
                echo "    <name>/<branch> shorthand), or a ref/remote-metadata rewrite (symbolic-ref,"
                echo "    update-ref, remote set-url/set-head/add, insteadOf, remote.origin.url)."
                echo "    the hook-integrity re-pin trusts whatever"
                echo "    refs/remotes/origin/<default> currently resolves to as legitimately-"
                echo "    committed hook content — this command shape could redefine that."
                echo "    This is a command-TEXT fence, not closure: a .git/config edit followed"
                echo "    by a plain 'git fetch origin', or packed-refs/.git/refs/remotes/ written"
                echo "    through a path this fence never sees spelled out, are NOT caught."
                echo "    Legitimate mid-session work: set HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 in the"
                echo "    LAUNCHING shell — honoured only inside a linked worktree of the session's"
                echo "    recorded repo, and audited; in the primary checkout this"
                echo "    fence stays on."
            } >&2
            exit 2
        fi
    fi
fi

exit 0

#!/usr/bin/env bash
# PreToolUse hook for Bash/PowerShell — codex-lane terminal write-fence.
#
# WHY: the codex-direct lane runs himmel's deny-guards through the
# .codex/hooks.json adapter, but block-edit-on-main.sh is wired ONLY on the
# Edit|Write|MultiEdit matcher — so the PATCH path (Edit/Write tools) is fenced
# while the TERMINAL path (a shell command that writes a file, pushes, or hits
# the network) is not. On the Claude lane the auto-mode classifier covers that
# terminal surface (block-worker-write-fence.sh fences only the pin dir and the
# origin/<default> anchor); codex has
# NO classifier layer (ratified deterministic-guards-only for codex),
# so this hook is the codex-lane classifier SUBSTITUTE for the terminal write
# surface. It is the behavioural port of hermes's parity_guard.py
# (terminal_external_write_reason + the terminal branch of _edit_on_main_reason)
# into the Claude hook convention, wired ONLY in .codex/hooks.json.
#
# Two classes, both scoped to a tool_input.command (Bash/PowerShell payloads):
#
#   (a) EXTERNAL-WRITE — plain/force git push; git remote-URL rewrite
#       (remote set-url / config ...url); gh PR-mutations (create/merge/close/
#       edit/review/comment/api/…) with a read carve-out (gh issue *, gh pr
#       view/diff/checks/status/list, gh run view/list/watch); and network CLIs
#       (curl/wget/iwr/irm/Invoke-WebRequest/Invoke-RestMethod). FAIL-CLOSED:
#       denied UNLESS the named opt-in CODEX_EXTERNAL_WRITES_OK=1 is set (mirrors
#       HERMES_EXTERNAL_WRITES_OK semantics), or the operator's config.json
#       grants the payload's lane that one exact command shape
#       (scripts/lib/lane-grants.sh; the rewrite arm takes no grant).
#
#   (b) WRITE-ON-MAIN — DESTINATION-based rather than
#       cwd-only: a write-shaped terminal command (redirect > / >>, tee,
#       sed -i, cp/mv/rm/touch) has its actual TARGET PATH(s) resolved and
#       refused when a target lands inside a protected checkout (on
#       main/master, or the PRIMARY checkout on a feature branch), regardless
#       of the cwd's own branch — closing the gap where a subagent wrote into
#       the primary checkout from an unrelated cwd and this class never saw
#       it. The git-commit and PowerShell-writer (Set-Content/Out-File/
#       Add-Content) arms have no extractable target, so they keep this
#       lane's ORIGINAL cwd predicate (is_on_main on
#       tool_input.cwd, fail-open on a feature branch or an unreadable
#       branch, honouring a repo-root .single-writer marker) — a deliberate,
#       documented carve-out (codex-lane parity), not an oversight; see
#       block-write-into-main-checkout.sh's header for the split. This class
#       now lives in that shared script (sourced below), so it can be reused
#       byte-identically by the Claude Bash PreToolUse chain instead of a
#       second copy drifting.
#
# Known limitations (accidental-shape guard, like block-worker-write-fence /
# block-read-secrets): a write verb displaced from command position (env-prefix
# `FOO=1 git push`, sudo/xargs/timeout wrappers, hyphenated aliases) is missed
# (under-block); command-text scanning shares those wrapper/quoting gaps. A
# `.exe` suffix on the Windows lane (`git.exe push`, `curl.exe`) IS handled.
#
# Exit codes: 0 allow; 2 block (stderr shown to the model). Bash 3.2-safe.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -euo pipefail

# shellcheck disable=SC2154  # rc is assigned by rc=$? inside the same trap string
trap 'rc=$?; if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then exit 2; fi' EXIT

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "block-terminal-write-fence.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if ! command -v jq >/dev/null 2>&1; then
    echo "block-terminal-write-fence: jq not on PATH — refusing to evaluate; install jq" >&2
    exit 2
fi

LIB_OK=1
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
{ [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null || LIB_OK=0

input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)
case "$tool" in
    Bash|PowerShell|"") ;;
    *) exit 0 ;;
esac

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -z "$cmd" ] && exit 0

cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')

count_cmd() {
    local n
    n=$(printf '%s' "$cmd_lc" | grep -oE "(^|[;&|(])[[:space:]]*($1)" | wc -l) || true
    printf '%s' "$((n))"
}

if [ "${CODEX_EXTERNAL_WRITES_OK:-0}" != "1" ]; then
    grant_libs=0
    deny_ext() {
        {
            echo "⛔ block-terminal-write-fence: $2"
            if [ "$grant_libs" != 1 ] || ! lane_deny_guidance "$1" "$input" "$cmd_lc"; then
                echo "    This lane has no auto-mode classifier, so external-write"
                echo "    shapes are hard-blocked. Commit locally and report to your"
                echo "    chief or the operator."
                echo "    Opt-in: set CODEX_EXTERNAL_WRITES_OK=1 in the launching shell."
            fi
        } >&2
        exit 2
    }

    gp_shape='git(\.exe)?([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^[:space:];&|]+)?)*[[:space:]]+push([[:space:]]|$)'
    gu_shape='(git(\.exe)?([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^[:space:];&|]+)?)*[[:space:]]+remote[[:space:]]+set-url|git(\.exe)?([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^[:space:];&|]+)?)*[[:space:]]+config([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^[:space:];&|]+)?)*([[:space:]]+(set|add|replace-all))?([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^[:space:];&|]+)?)*[[:space:]]+[^[:space:];&|]*(url|insteadof)[[:space:]]+[^[:space:];&|]|git(\.exe)?[[:space:]]+([^;&|]*[[:space:]])?(-c|--config-env)[=[:space:]]*[^[:space:];&|]*insteadof=)'
    gh_shape='gh(\.exe)?([[:space:]]|$)'
    gh_allow='gh(\.exe)?[[:space:]]+(issue([[:space:]]|$)|pr[[:space:]]+(view|diff|checks|status|list)([[:space:]]|$)|run[[:space:]]+(view|list|watch)([[:space:]]|$))'
    net_shape='(curl|wget|invoke-webrequest|invoke-restmethod|iwr|irm)(\.exe)?([[:space:]]|$)'

    grant=''
    if [ "$LIB_OK" = 1 ]; then
        grant_libs=1
        # shellcheck disable=SC1091
        { [ -r "$SCRIPT_DIR/../lib/load-dotenv.sh" ] && . "$SCRIPT_DIR/../lib/load-dotenv.sh"; } 2>/dev/null || grant_libs=0
        # shellcheck disable=SC1091
        { [ -r "$SCRIPT_DIR/../lib/nwo.sh" ] && . "$SCRIPT_DIR/../lib/nwo.sh"; } 2>/dev/null || grant_libs=0
        # shellcheck disable=SC1091
        { [ -r "$SCRIPT_DIR/../lib/lane-grants.sh" ] && . "$SCRIPT_DIR/../lib/lane-grants.sh"; } 2>/dev/null || grant_libs=0
        if [ "$grant_libs" = 1 ]; then
            grant=$(lane_grant_shape "$input") || grant=''
        fi
    fi
    if [ "$grant" = gh-pr-create ]; then
        # shellcheck disable=SC1091
        . "$SCRIPT_DIR/../lib/pr-head-reviewed.sh" || exit 2
        if ! (
            # shellcheck disable=SC1091
            . "$SCRIPT_DIR/../lib/git-clean.sh" && git_env_scrub || exit 1
            _lane_unset_git
            cwd=$(jq -er '.tool_input.cwd // .cwd' <<< "$input") || exit 1
            branch=$(git -C "$cwd" symbolic-ref --quiet --short HEAD) || exit 1
            common=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir) || exit 1
            head=$(git -C "$cwd" rev-parse --verify HEAD) || exit 1
            [ ! -e "$common/cr-pending/$branch" ] && pr_head_reviewed "$cwd" "$common" "$head" \
                && pr_origin_at_reviewed_head "$cwd" "$branch" "$head"
        ); then
            echo "PR creation requires completed /pr-check for the current branch head; finish the review first." >&2
            exit 2
        fi
        cmd=$(lane_pr_scan_text "$cmd") || exit 2
        cmd_lc=$(printf '%s' "$cmd" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')
    fi

    # bash deletes a backslash-newline before parsing, so `git \<newline>push`
    # runs `git push` while cmd_lc reads a segment break. Every arm also counts on a joined
    # copy and denies if EITHER text does: deny-only, so `foo \<newline>gh pr merge` (base
    # DENY) stays denied. Odd trailing run only (an even run is a literal backslash and a real
    # boundary); a CR after the backslash is a CRLF checkout. Mirrors the GLM lane's
    # join_line_continuations.
    cmd_jl=$(printf '%s' "$cmd" | awk '
        { line = $0; cr = ""
          if (line ~ /\r$/) { cr = "\r"; sub(/\r$/, "", line) }
          n = 0; L = length(line)
          while (n < L && substr(line, L - n, 1) == "\\") n++
          if (n % 2 == 1) { pend = pend substr(line, 1, L - 1); next }
          printf "%s%s%s\n", pend, line, cr; pend = "" }
        END { if (pend != "") printf "%s\n", pend }' |
        LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;')
    count_either() {
        local a b _s
        a=$(count_cmd "$1"); _s=$cmd_lc; cmd_lc=$cmd_jl; b=$(count_cmd "$1"); cmd_lc=$_s
        [ "$b" -gt "$a" ] && a=$b
        printf '%s' "$a"
    }
    gh_over() {
        local _s r=1
        [ "$(count_cmd "$gh_shape")" -gt "$(count_cmd "$gh_allow")" ] && r=0
        _s=$cmd_lc; cmd_lc=$cmd_jl
        [ "$(count_cmd "$gh_shape")" -gt "$(count_cmd "$gh_allow")" ] && r=0
        cmd_lc=$_s
        return $r
    }

    if [ "$grant" != git-push-branch ] && [ "$(count_either "$gp_shape")" -gt 0 ]; then
        deny_ext push "git push is refused (external-write class)."
    fi
    ansic_decode() {
        LC_ALL=C awk '
        function hv(c) { return index("0123456789abcdef", tolower(c)) - 1 }
        function dec(   e, k, v, d, mx) {
            e = substr(s, I + 1, 1); I += 2; NUL = 0
            if ((k = index("abeEfnrtv\\\047\"?", e)) > 0)
                return substr("\007\010\033\033\014\012\015\011\013\\\047\"?", k, 1)
            if (e ~ /[0-7]/) {
                v = e + 0; d = 1
                while (d < 3 && substr(s, I, 1) ~ /[0-7]/) { v = v * 8 + substr(s, I, 1); I++; d++ }
                v = v % 256
            } else if (e == "x" || e == "u" || e == "U") {
                mx = (e == "x") ? 2 : (e == "u") ? 4 : 8; v = 0; d = 0
                while (d < mx && hv(substr(s, I, 1)) >= 0) { v = v * 16 + hv(substr(s, I, 1)); I++; d++ }
                if (d == 0) return "\\" e
            } else if (e == "c") {
                v = (substr(s, I, 1) ~ /[@`]/) ? 0 : 35; I++
            } else return "\\" e
            if (v == 0) NUL = 1
            return (v > 0 && v < 128) ? sprintf("%c", v) : "#"
        }
        function skipq(i,   c) {
            while (i <= n) { c = substr(s, i, 1); if (c == "\\") { i += 2; continue } i++; if (c == q) break }
            return i
        }
        function flat(drop,   i, out, c, r) {
            i = 1; out = ""
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "$" && substr(s, i + 1, 1) == q) { i += 2; continue }
                if (c != "\\") { out = out c; i++; continue }
                I = i; r = dec(); i = I
                if (NUL && drop) { i = skipq(i); continue }
                out = out r
            }
            return out
        }
        function words(rg,   i, out, c, e, r, st, j, d, dq, hs, nh, k, ln, w, uc, ar, hb) {
            i = 1; out = ""; st = 0; nh = 0; ar = 0; hb = 0
            while (i <= n) {
                c = substr(s, i, 1)
                if (rg == 2 && c == "\n") st = 0
                if (st == 1) { if (c == q) st = 0; else out = out c; i++; continue }
                if (st == 3) {
                    if (c == q) { st = 0; i++; continue }
                    if (c != "\\") { out = out c; i++; continue }
                    I = i; r = dec(); i = I
                    if (NUL) { i = skipq(i); st = 0; continue }
                    out = out r; continue
                }
                if (c == "\\") {
                    e = substr(s, i + 1, 1)
                    if (e == "\n") { i += 2; continue }
                    if (e == "\r" && substr(s, i + 2, 1) == "\n") { i += 3; continue }
                    out = out e; i += 2; continue
                }
                if (st == 2) { if (c == "\"") st = 0; else out = out c; i++; continue }
                if (rg == 1 && c == "#" && (i == 1 || index(" \t\n;&|()<>", substr(s, i - 1, 1)))) {
                    while (i <= n && substr(s, i, 1) != "\n") { out = out substr(s, i, 1); i++ }
                    continue
                }
                if (rg == 1 && c == "(" && substr(s, i + 1, 1) == "(") { ar++; out = out "(("; i += 2; continue }
                if (rg == 1 && c == ")" && substr(s, i + 1, 1) == ")" && ar) { ar--; out = out "))"; i += 2; continue }
                if (rg == 1 && !ar && c == "<" && substr(s, i + 1, 1) == "<" && substr(s, i + 2, 1) != "<" &&
                    (i == 1 || substr(s, i - 1, 1) != "<")) {
                    j = i + 2; hs = 0; d = ""; uc = 0
                    if (substr(s, j, 1) == "-") { hs = 1; j++ }
                    while (substr(s, j, 1) ~ /[ \t]/) j++
                    w = j
                    while (j <= n) {
                        c = substr(s, j, 1)
                        if (c ~ /[ \t\n;&|()<>]/) break
                        e = 0
                        if (c == "$") { c = substr(s, j + 1, 1); if (c == q || c == "\"") { e = 1; j++ } else { uc = 1; c = "$" } }
                        if (c == "`") uc = 1
                        if (c == q || c == "\"") {
                            dq = c; j++
                            while (j <= n && substr(s, j, 1) != dq) {
                                if (substr(s, j, 1) == "\\" && (dq != q || e)) uc = 1
                                d = d substr(s, j, 1); j++
                            }
                            if (j > n) uc = 1
                            j++; continue
                        }
                        if (c == "\\") { if (substr(s, j + 1, 1) != "\n") d = d substr(s, j + 1, 1); j += 2; continue }
                        d = d c; j++
                    }
                    out = out substr(s, i, j - i); i = j
                    if (uc) hb = 1; else if (j > w) { hd[++nh] = d; hx[nh] = hs }
                    continue
                }
                if (rg == 1 && c == "\n" && hb) { nh = 0; hb = 0 }
                if (rg == 1 && c == "\n" && nh) {
                    out = out c; i++
                    for (k = 1; k <= nh; k++)
                        while (i <= n) {
                            ln = ""
                            while (i <= n && substr(s, i, 1) != "\n") { ln = ln substr(s, i, 1); i++ }
                            i++
                            out = out ln "\n"
                            if (hx[k]) sub(/^\t+/, "", ln)
                            if (ln == hd[k]) break
                        }
                    nh = 0; continue
                }
                if (c == q) { st = 1; i++; continue }
                if (c == "\"") { st = 2; i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == q) { st = 3; i += 2; continue }
                if (c == "$" && substr(s, i + 1, 1) == "\"") { i++; continue }
                out = out c; i++
            }
            return out
        }
        { s = (NR > 1 ? s "\n" : "") $0 }
        END { q = "\047"; n = length(s); printf "%s\n%s\n%s\n%s\n%s\n%s", s, flat(0), flat(1), words(0), words(1), words(2) }'
    }
    cmd_dq=$(printf '%s' "$cmd" | ansic_decode | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '\n\r' ';;' | LC_ALL=C tr -d "'\"\\\\")
    gu_blunt=0
    case $cmd_dq in
        *git*) case $cmd_dq in *insteadof*) gu_blunt=1 ;; esac ;;
    esac
    gu_dq=0; _s=$cmd_lc; cmd_lc=$cmd_dq; gu_dq=$(count_cmd "$gu_shape"); cmd_lc=$_s
    if [ "$gu_blunt" -gt 0 ] || [ "$gu_dq" -gt 0 ] ||
       [ "$(count_either "$gu_shape")" -gt 0 ]; then
        deny_ext rewrite "rewriting a git remote / push URL is refused (external-write class)."
    fi
    if [ "$grant" != gh-pr-create ] && gh_over; then
        deny_ext gh "gh is limited (external-write class): issue ops + pr/run reads only; PR mutations belong to the operator / trusted lane."
    fi
    if [ "$grant" != net-read ] && [ "$(count_either "$net_shape")" -gt 0 ]; then
        deny_ext net "network CLIs are refused (external-write class); chores are repo-local."
    fi
fi

# shellcheck disable=SC2329,SC2317
is_temp_or_devnull() {
    # shellcheck disable=SC2016
    case "$1" in
        /dev/null|/dev/null/*) return 0 ;;
        /tmp|/tmp/*|/var/tmp|/var/tmp/*) return 0 ;;
        /private/tmp|/private/tmp/*|/private/var/tmp|/private/var/tmp/*) return 0 ;;
        /var/folders|/var/folders/*|/private/var/folders|/private/var/folders/*) return 0 ;;
        *appdata/local/temp*) return 0 ;;
        '$tmp'*|'$temp'*|'%temp%'*|'%tmp%'*) return 0 ;;
        *) return 1 ;;
    esac
}

if [ "$LIB_OK" = 1 ]; then
    # shellcheck source=./block-write-into-main-checkout.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/block-write-into-main-checkout.sh"
fi

exit 0

#!/usr/bin/env bash
# chief-compact-reinject.sh — SessionStart:compact hook: give CHIEF
# sessions the same post-compaction restore that workers already have
#
# THE PROBLEM: a chief's `## Live state` (per-worker RETASK nonces, lock
# release tokens, the held queue, the last GO) lives in its context window
# and nowhere else once compaction runs — the chief can no longer
# authentically re-task its own children or resume a held queue. Every WORKER
# already survives this (`headed-arm-worker.sh --profile` wires a
# `SessionStart`/`"matcher": "compact"` hook that `cat`s its contract back);
# Chiefs had no equivalent. This is that equivalent.
#
# PLATFORM GUARD: session
# resolution here is via scripts/lib/session-name.sh, which itself reads
# /proc/<pid>/cmdline (Linux-only). On macOS/Windows session-name.sh
# resolves to empty, this hook then finds no chief doc, and — same as the
# "not a chief session" case below — prints nothing. Safe no-op, never a
# wrong re-injection. This now also means a genuine macOS/Windows chief
# gets no reinject either: its own identity cannot be proven
# without /proc, so it fails closed like everything else unresolvable —
# a missed convenience, never a leak.
#
# TRUST CLASS (docs/internals/retask-channel.md §3): SessionStart hook
# stdout is harness-injected context — the harness writes it as a real turn,
# the same trusted-origin class as a genuine RETASK dispatch or the claudex
# inbox delivery, NOT a tool-result block. Vector 1 in that threat model
# (attacker text disguised as a coordinator message) lives inside tool
# results; this hook never reads one. Re-emitting a chief doc's own nonces
# back to the SAME session that already held them opens no new vector: it is
# the session re-reading its own prior state, not receiving a new claim of
# identity from an untrusted source.
#
# SILENT NO-OP for every non-chief session (exit 0, no output) — this
# fires on every compaction fleet-wide, and a worker or ad-hoc session dumping
# a chief's authority state would be the exact failure this hook exists to
# prevent, not a feature. Detection: THE SESSION'S OWN `-n` NAME must be a
# `*-chief` or `*-console` name first — never a parent process, never inherited env — and
# only then is `HIMMEL_CONSOLE_DOC` trusted, and only when it names exactly
# `<own name>.md` (`HIMMEL_CONSOLE_DOC`/`HIMMEL_CONSOLE_WORKDIR`
# are ambient env — a chief's own launch sets them on ITS process, but a
# worker or judge headed-arm-worker.sh then launches from a Bash subprocess of that
# same chief process inherits them same as any other env var unless a
# launcher explicitly strips them, and not every launcher does. A worker/judge
# whose own name confirms it is NOT a chief must never honor a borrowed
# `HIMMEL_CONSOLE_DOC`, no matter how it got there). A `HIMMEL_CONSOLE_DOC`
# that fails the match falls through to the name-based search below, because
# most chiefs are launched by a pasted line carrying no exported env at all.
#
# FAIL-OPEN (workflow nudge, not a security fence, scripts/hooks/CLAUDE.md):
# an unresolvable session, a missing/unreadable doc, or a doc with no
# `## Live state` section all degrade to silence or a one-line warning, never
# to a block — there is no tool call here to deny. No bypass env var: nothing
# is ever refused, so there is nothing to bypass.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

_RESOLVED_DOC=""
_REINJECT_WARN=""

_find_doc_under_root() {
    local root="$1" name="$2" hit=""
    [ -n "$root" ] && [ -d "$root" ] || return 1
    while IFS= read -r -d '' hit; do
        printf '%s\n' "$hit"
        return 0
    done < <(find "$root" -type f -name "${name}.md" -print0 2>/dev/null)
    return 1
}

resolve_chief_doc() {
    _RESOLVED_DOC=""

    # shellcheck source=scripts/lib/session-name.sh
    . "$REPO/scripts/lib/session-name.sh" || return 1
    local name
    name="$(current_session_name)" || return 1
    case "$name" in
        *-console|*-chief) ;;
        *) return 1 ;;
    esac

    if [ -n "${HIMMEL_CONSOLE_DOC:-}" ]; then
        if [ -f "$HIMMEL_CONSOLE_DOC" ] && [ "$(basename -- "$HIMMEL_CONSOLE_DOC")" = "${name}.md" ]; then
            _RESOLVED_DOC="$HIMMEL_CONSOLE_DOC"
            return 0
        fi
    fi

    # shellcheck disable=SC1091
    if . "$REPO/scripts/lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
    # shellcheck source=scripts/lib/handover-path.sh
    . "$REPO/scripts/lib/handover-path.sh" || return 1
    local primary hit
    primary="$(handover_root 2>/dev/null)" || primary=""
    if hit="$(_find_doc_under_root "$primary" "$name")"; then
        _RESOLVED_DOC="$hit"
        return 0
    fi

    # shellcheck source=scripts/handover/queue-lock.sh
    . "$REPO/scripts/handover/queue-lock.sh" || return 1

    local root searched="" tried=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        [ "$root" = "$primary" ] && continue
        case "$searched" in *"|$root|"*) continue ;; esac
        searched="$searched|$root|"
        tried="$tried$root, "
        if hit="$(_find_doc_under_root "$root" "$name")"; then
            _RESOLVED_DOC="$hit"
            return 0
        fi
    done <<EOF
$(_ql_candidate_roots)
EOF

    [ -n "$primary" ] && tried="$primary, $tried"
    _REINJECT_WARN="chief-compact-reinject: no doc named '${name}.md' found under any handover root (searched: ${tried%, }) -- Live state was NOT re-injected."
    return 1
}

# shellcheck disable=SC2016  # literal awk source, no shell expansion wanted
FENCE_FUNCS='
    function fence_open(line,    rest, c, n) {
        match(line, /^[[:space:]]*/)
        rest = substr(line, RLENGTH + 1)
        c = substr(rest, 1, 1)
        if (c != "`" && c != "~") return 0
        n = 0
        while (substr(rest, n + 1, 1) == c) n++
        if (n < 3) return 0
        if (c == "`" && index(substr(rest, n + 1), "`") > 0) return 0
        fencechar = c
        fencelen = n
        return 1
    }
    function fence_close(line,    rest, n) {
        match(line, /^[[:space:]]*/)
        rest = substr(line, RLENGTH + 1)
        n = 0
        while (substr(rest, n + 1, 1) == fencechar) n++
        if (n < fencelen) return 0
        return substr(rest, n + 1) ~ /^[[:space:]]*$/
    }
'

section_start() {
    local heading="$1"
    printf '%s\n' "$DOC_TEXT" | awk -v want="$heading" "$FENCE_FUNCS"'
        $0 == want && !fenced_or_not { fenced_or_not = NR }
        infence { if (fence_close($0)) infence = 0; next }
        fence_open($0) { infence = 1; next }
        $0 == want { start = NR; exit }
        END { if (fenced_or_not) print (start ? start : fenced_or_not) }
    '
}

extract_section() {
    local heading="$1" first stuck
    first="$(section_start "$heading")"
    [ -n "$first" ] || return 0
    stuck="$(printf '%s\n' "$DOC_TEXT" | awk -v first="$first" "$FENCE_FUNCS"'
        NR == first { f = 1; next }
        f && infence { if (fence_close($0)) infence = 0; next }
        f && !infence && fence_open($0) { infence = 1; next }
        f && /^##+ / { exit }
        f { next }
        END { if (f) print infence + 0 }
    ')"

    if [ "$stuck" = "1" ]; then
        printf 'chief-compact-reinject: %s — unterminated fence in "%s", falling back to the plain heading boundary.\n' "$DOC" "$heading" >&2
        printf '%s\n' "$DOC_TEXT" | awk -v first="$first" '
            NR == first { f = 1; print; next }
            f && /^##+ / { exit }
            f { print }
        '
    else
        printf '%s\n' "$DOC_TEXT" | awk -v first="$first" "$FENCE_FUNCS"'
            NR == first { f = 1; print; next }
            f && infence { if (fence_close($0)) infence = 0; print; next }
            f && !infence && fence_open($0) { infence = 1; print; next }
            f && /^##+ / { exit }
            f { print }
        '
    fi
}

resolve_chief_doc
_rc=$?
if [ "$_rc" -ne 0 ]; then
    [ -n "$_REINJECT_WARN" ] && printf '%s\n' "$_REINJECT_WARN"
    exit 0
fi
DOC="$_RESOLVED_DOC"
[ -n "$DOC" ] || exit 0
DOC_TEXT="$(cat "$DOC")"

LIVE_STATE="$(extract_section "## Live state")"
COMPACT_INSTR="$(extract_section "## Compact instructions")"

if [ -z "$LIVE_STATE" ]; then
    printf 'chief-compact-reinject: %s has no "## Live state" section — nothing to re-inject.\n' "$DOC"
    exit 0
fi

SAFE_HOOK_OUTPUT_BYTES=9000
OUT="$LIVE_STATE"$'\n\n'
[ -z "$COMPACT_INSTR" ] || OUT="$OUT$COMPACT_INSTR"$'\n\n'
if [ "$(printf '%s' "$OUT" | wc -c)" -le "$SAFE_HOOK_OUTPUT_BYTES" ]; then
    printf '%s' "$OUT"
    # shellcheck disable=SC2016  # literal backtick-quoted token name, not an expansion
    printf 'You have just compacted. Your first action is the `COMPACTED` bullet, copied from the Live state above.\n'
    exit 0
fi

read_line() {
    local heading="$1" text="$2" first count
    [ -n "$text" ] || return 0
    first="$(section_start "$heading")"
    count="$(printf '%s\n' "$text" | wc -l)"
    printf -- '- %s: offset %d, limit %d (%s, lines %d to %d)\n' "$DOC" "$first" "$count" "$heading" "$first" "$((first + count - 1))"
}
printf 'You have just compacted. Your Live state is too long for this message, so you do NOT have it yet: worker tokens, lock tokens, the held queue and the last GO are missing.\n'
printf 'Before any other action, read these lines whole with the Read tool:\n'
read_line "## Live state" "$LIVE_STATE"
read_line "## Compact instructions" "$COMPACT_INSTR"
printf 'If a read stops early, read on from the next line until you have the last one. If it does not start with the heading, the doc has changed: find the heading and read its section.\n'
# shellcheck disable=SC2016  # literal backtick-quoted token name, not an expansion
printf 'Then your first action is the `COMPACTED` bullet, copied from the Live state.\n'

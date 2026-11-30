#!/usr/bin/env bash
# guard-rm-writes.sh — PreToolUse hook (matcher
# "Bash|Edit|Write|MultiEdit|NotebookEdit|mcp__.*").
#
# Three fences around the release engine's authority files (design §5.1/§11.3).
#
# Mode 1, EVERY session: the authority files of a release state directory
# <any>/release/<R>/ — release.json, lease.json, rulings.jsonl, operator.jsonl,
# requests.jsonl, events.jsonl, baseline-*.json — and everything under
# ~/.config/himmel/release/ (the signing keys) are written only by the Jira
# CLI's `release` op, never by a raw tool write.
#
# Mode 2, the release-manager session: headed-arm-worker.sh --profile
# release-manager exports HIMMEL_RELEASE_MANAGER=1, HIMMEL_RM_DOC and
# HIMMEL_RM_RELEASE; this guard then holds the session to its Jira, file and
# MCP allowlists.
#
# Mode 3, the signer session (the chief-split signing addendum): headed-arm.sh
# --role signer exports HIMMEL_SIGNER=1 and the HIMMEL_SIGN_KEY, _RELEASE, _SPEC,
# _PLAN, _SPEC_RETURN and _PLAN_RETURN values, plus HIMMEL_SIGNER_DOC; this guard
# then holds the session to the one sign command, its own doc, one new decision
# file and its own scratchpad. It runs ahead of the mode 1 "release" prefilter.
#
# Delivered by the himmel-ops PLUGIN lane so mode 1 fires in every session,
# inside a checkout or not. The plugin copy is byte-identical to this file and
# sources nothing, for the same reason.
#
# Platform guard: any POSIX bash 3.2+. The release-manager lane
# (headed-arm-worker.sh) is Linux-only.
#
# TRIP CONDITION, mode 1 (any session; a payload not containing "release" is
# skipped before parsing):
#   Write|Edit|MultiEdit|NotebookEdit — the path, lexically normalised or
#     resolved, is an authority file.
#   Bash — a redirect (>, >>, >|, &>, N>) targets an authority file; or a
#     command segment (split on ; | & ( ) ` and newlines) runs tee, or sed
#     with -i/--in-place, and names an authority file; or runs cp or mv whose
#     destination (the last operand or -t DIR, or that directory joined with
#     a source's name) is one, or mv with an authority file as a source.
#     Exempt: a segment whose command (after VAR=value prefixes and an
#     optional node) is the Jira CLI with `release` as its op. ~/, $HOME/ and
#     ${HOME}/ expand to $HOME.
# TRIP CONDITION, mode 2 (HIMMEL_RELEASE_MANAGER=1, on top of mode 1):
#   Bash — the text names HIMMEL_RELEASE_MANAGER, worker-pr-open, merge-on-green,
#     chief-kit/go.sh, inbox-send or worker-jira-status; a mutating git verb; a
#     gh write verb or a gh api method/body flag (the judge guard's set); or a
#     Jira CLI invocation (a word that is `jira`, ends in /jira, or names
#     scripts/jira/) outside the allowlist:
#       get, list, comments, links, mirror, versions, transitions;
#       release state|claim|rule|apply|lease acquire|lease release, each
#         naming $HIMMEL_RM_RELEASE as its release;
#       comment <KEY> --comment-file <path> (nothing else);
#       edit <KEY> with only --add-labels/--remove-labels whose every label is
#         backlog, deferred, needs-placement or scope-*;
#       version-edit <name> --description <text>.
#   mcp__* — a non-qmd tool whose lowercased name contains create, edit,
#     update, transition, delete, add, remove or set.
#   Write|Edit|MultiEdit|NotebookEdit — the path is relative, has a ".."
#     segment, does not resolve, or resolves outside: $HIMMEL_RM_DOC; its
#     sibling <stem>-RM-HANDOFF.md; status-*.md, burndown.md, ready-*.md and
#     proposals/** of release/$HIMMEL_RM_RELEASE beside the doc or at
#     $HANDOVER_DIR/<user>/<repo>/; /tmp/claude-<uid>/ (the session scratchpad).
#
# TRIP CONDITION, mode 3 (HIMMEL_SIGNER truthy, i.e. not empty, 0, false, off or
#   no, case-insensitive: the same rule as chief_worker() in go-gate.sh; mode 3
#   replaces mode 2 when both markers are set; every deny reason starts
#   "signer write-deny: "):
#   any tool — HIMMEL_SIGN_KEY, _RELEASE, _SPEC, _PLAN, _SPEC_RETURN, _PLAN_RETURN
#     or HIMMEL_SIGNER_DOC is unset or empty.
#   Bash — mode 2's text, git and gh lists (the same list data), plus headed-arm,
#     chief.sh, owe.sh, fleet-manifest.sh, merge-fork-pr, holds.py,
#     stop-worker-processes, chief-route.ts, go-batch, auto-go, write-verdict, and any
#     text naming HIMMEL_SIGNER; or a Jira CLI invocation outside:
#       get; release sign-check; release spec-check;
#       release signer-check <HIMMEL_SIGN_KEY> --spec <HIMMEL_SIGN_SPEC>;
#       release operator spec <HIMMEL_SIGN_RELEASE> --keys <KEY> --spec <S> --plan <P>
#         --verdict <SR> --verdict <PR> --decision <digits> --verbatim-file
#         <doc dir>/specs/decisions/verbatim-decision-<digits>-<name>.txt, in that
#         order and with no other flag (key and paths equal their HIMMEL_SIGN_* values).
#   mcp__* — any tool but qmd.
#   Write|Edit|MultiEdit|NotebookEdit — the path is relative, has a ".." segment,
#     does not resolve, or resolves outside: $HIMMEL_SIGNER_DOC; one decision
#     file <doc dir>/specs/decisions/verbatim-decision-<digits>-<name>.txt that does
#     not exist yet; /tmp/claude-<uid>/<project dir>/<session_id>/scratchpad/**,
#     with session_id read from the payload.
#
# DEFAULT ACTION: mode 1 fails OPEN on its own infrastructure (no jq, an
# unparseable payload) so it can never brick an ordinary session. Modes 2 and 3
# are SECURITY FENCES and fail CLOSED: missing jq, an unparseable payload or a
# field of the wrong type all DENY.
#
# RESIDUAL (deliberate): the Bash checks are textual, not a shell parser —
# eval, variables, `cd` then a relative name, a quoted path with spaces, a
# wrapper script, an interpreter -c, or a writer verb outside this list (rm,
# dd, install, truncate) still pass; JSON unicode escapes in a path, or a
# symlink alias whose name lacks "release", skip the mode-1 prefilter. Mode 2
# applies its file allowlist to the file tools only: a Bash write to a path
# that is not an authority file is not screened. The authority files carry
# signed, chained rows (design §5.2), so a raw write is detected by every
# reader even when it passes here. Mode 3 keeps all of that and adds its own:
# it reads text, so a per-call clear of HIMMEL_SIGNER built under eval, a Bash
# write to a file the signer must not touch, a chief-only command run through a
# wrapper, and this lone hook failing open on a crash or timeout are recorded in
# one ceilings-ledger row (the signer's authority is capped at ruling 1486).
#
# BYPASS: mode 1 has no in-session bypass — the release CLI is the writer, and
# an operator's own terminal is not hooked. Mode 2: launch the session without
# --profile release-manager (the marker is then unset). Mode 3: launch the
# session without --role signer (HIMMEL_SIGNER is then unset).
#
# Bash 3.2-compatible. Exit codes: 0 allow (no output); 2 deny (JSON
# hookSpecificOutput with permissionDecision "deny" on stdout,
# permissionDecisionReason starting "release write-deny: ").
# git-env-ok: no git invocation; "git" is only a word matched in the screened command text
set -uo pipefail

RM=0
[ "${HIMMEL_RELEASE_MANAGER:-}" = "1" ] && RM=1

SG=0
case "${HIMMEL_SIGNER:-}" in
    "") ;;
    *)
        sg_val="${HIMMEL_SIGNER//[[:space:]]/}"
        shopt -s nocasematch
        case "$sg_val" in
            "" | 0 | false | off | no) ;;
            *) SG=1; RM=0 ;;
        esac
        shopt -u nocasematch
        ;;
esac
PFX="release write-deny: "
[ "$SG" -eq 1 ] && PFX="signer write-deny: "

deny() {
    # deny <rule> <fragment>
    local reason hint
    hint="authority files are written only by node <repo>/scripts/jira/dist/index.js release <sub>"
    [ "$RM" -eq 1 ] && hint="a release manager rules through the release CLI and writes only its doc, reports and scratch"
    [ "$SG" -eq 1 ] && hint="a signer reads, runs its one sign command and writes only its doc, one new decision file and its scratchpad"
    # swallow-ok: a jq failure falls back to a fixed deny reason; the call is still denied.
    reason=$(printf '%s' "$PFX$1 ($2) — $hint" | jq -Rs . 2>/dev/null) \
        || reason="\"${PFX}denied\""
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason"
    exit 2
}

fail() {
    { [ "$RM" -eq 1 ] || [ "$SG" -eq 1 ]; } && deny "$1" "$2"
    exit 0
}

# swallow-ok: an unreadable stdin reads as empty, and an empty payload fails closed in modes 2 and 3 below.
input=$(cat 2>/dev/null || true)
if [ "$RM" -eq 0 ] && [ "$SG" -eq 0 ]; then
    case "$input" in
        *release*) ;;
        *) exit 0 ;;
    esac
fi

if [ "$SG" -eq 1 ]; then
    for sg_name in HIMMEL_SIGN_KEY HIMMEL_SIGN_RELEASE HIMMEL_SIGN_SPEC HIMMEL_SIGN_PLAN \
        HIMMEL_SIGN_SPEC_RETURN HIMMEL_SIGN_PLAN_RETURN HIMMEL_SIGNER_DOC; do
        [ -n "${!sg_name:-}" ] || deny "signer-env" "$sg_name unset or empty"
    done
fi

command -v jq >/dev/null 2>&1 || fail "unparseable-payload" "jq not on PATH"
[ -n "$input" ] || fail "unparseable-payload" "empty stdin"
# swallow-ok: a jq failure takes the fail branch.
if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    fail "unparseable-payload" "cannot parse JSON stdin"
fi
[ -n "$tool" ] || fail "unparseable-payload" "no tool_name"

# normalise <path> — lexical: ~/ and $HOME/ expanded, empty and "." segments
# dropped, ".." pops. Relative stays relative.
normalise() {
    local p="$1" out="" seg lead="" IFS=/
    # The literal text $HOME / ${HOME} is matched here, not expanded.
    # shellcheck disable=SC2016
    case "$p" in
        "~"/*) p="$HOME/${p#\~/}" ;;
        '$HOME'/*) p="$HOME/${p#\$HOME/}" ;;
        '${HOME}'/*) p="$HOME/${p#\$\{HOME\}/}" ;;
    esac
    case "$p" in /*) lead=/ ;; esac
    set -f
    for seg in $p; do
        case "$seg" in
            "" | .) ;;
            ..) case "$out" in */*) out="${out%/*}" ;; *) out="" ;; esac ;;
            *) if [ -n "$out" ]; then out="$out/$seg"; else out="$seg"; fi ;;
        esac
    done
    set +f
    printf '%s\n' "$lead$out"
}

# is_authority <path> — true for an authority file or the key directory.
is_authority() {
    local p parent
    p=$(normalise "$1")
    case "$p" in
        "$HOME"/.config/himmel/release/* | */.config/himmel/release/* | .config/himmel/release/*) return 0 ;;
    esac
    case "$p" in */*) ;; *) return 1 ;; esac
    parent="${p%/*}"
    case "${p##*/}" in
        release.json | lease.json | rulings.jsonl | operator.jsonl | requests.jsonl | events.jsonl | baseline-*.json) ;;
        *) return 1 ;;
    esac
    case "$parent" in */*) ;; *) return 1 ;; esac
    [ "${parent%/*}" = "release" ] && return 0
    case "${parent%/*}" in */release) return 0 ;; esac
    return 1
}

# resolve <abs-path> — physical path; a missing final component resolves
# through its existing parent. Returns 1 when neither resolves.
resolve() {
    local p="$1" parent leaf r
    # prim-ok: gnu-ok: swallow-ok: the same resolver as guard-judge-writes.sh; a failure falls through to the parent.
    r=$(readlink -f -- "$p" 2>/dev/null) && [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }
    case "$p" in */) return 1 ;; esac
    [ -L "$p" ] && return 1
    leaf="${p##*/}"
    parent="${p%/*}"
    [ -n "$parent" ] || parent="/"
    [ -d "$parent" ] || return 1
    # prim-ok: gnu-ok: swallow-ok: an unresolvable parent returns 1, which the callers deny.
    r=$(readlink -f -- "$parent" 2>/dev/null) && [ -n "$r" ] || return 1
    [ "$r" = "/" ] && r=""
    printf '%s\n' "$r/$leaf"
}

# has_word <word>... — true if any listed word is a whole word of $words,
# bare or as the last component of a path (/usr/bin/git counts as git).
has_word() {
    local w t
    for w in "$@"; do
        for t in $words; do
            [ "$t" = "$w" ] && return 0
            [ "${t##*/}" = "$w" ] && return 0
        done
    done
    return 1
}

is_jira_word() {
    case "$1" in
        jira | */jira | *jira/dist/* | *jira/src/* | */scripts/jira/* | scripts/jira/*) return 0 ;;
    esac
    return 1
}

# label_ok <comma-list> — every label is one the release manager may set.
label_ok() {
    local l IFS=,
    [ -n "$1" ] || return 1
    for l in $1; do
        case "$l" in
            backlog | deferred | needs-placement) ;;
            scope-*) case "${l#scope-}" in "" | *[!A-Za-z0-9._-]*) return 1 ;; esac ;;
            *) return 1 ;;
        esac
    done
    return 0
}

# jira_ok <op> <args...> — the release manager's Jira allowlist.
jira_ok() {
    local op="${1:-}" a key="" file=0 labels=0 desc=0
    shift || true
    case "$op" in
        get | list | comments | links | mirror | versions | transitions) return 0 ;;
        release)
            case "${1:-}" in
                state | claim | rule | apply) shift ;;
                lease)
                    shift
                    case "${1:-}" in acquire | release) shift ;; *) return 1 ;; esac ;;
                *) return 1 ;;
            esac
            [ -n "${HIMMEL_RM_RELEASE:-}" ] && [ "${1:-}" = "$HIMMEL_RM_RELEASE" ] ;;
        comment)
            while [ "$#" -gt 0 ]; do
                a="$1"; shift
                case "$a" in
                    --comment-file) [ "$#" -gt 0 ] || return 1; shift; file=1 ;;
                    --comment-file=?*) file=1 ;;
                    -*) return 1 ;;
                    *) [ -z "$key" ] || return 1; key="$a" ;;
                esac
            done
            [ -n "$key" ] && [ "$file" -eq 1 ] ;;
        edit)
            while [ "$#" -gt 0 ]; do
                a="$1"; shift
                case "$a" in
                    --add-labels | --remove-labels)
                        [ "$#" -gt 0 ] || return 1
                        label_ok "$1" || return 1; shift; labels=1 ;;
                    --add-labels=* | --remove-labels=*)
                        label_ok "${a#*=}" || return 1; labels=1 ;;
                    -*) return 1 ;;
                    *) [ -z "$key" ] || return 1; key="$a" ;;
                esac
            done
            [ -n "$key" ] && [ "$labels" -eq 1 ] ;;
        version-edit)
            while [ "$#" -gt 0 ]; do
                a="$1"; shift
                case "$a" in
                    --description | --description=*) desc=1 ;;
                    -*) return 1 ;;
                    *) if [ "$desc" -eq 0 ]; then [ -z "$key" ] || return 1; key="$a"; fi ;;
                esac
            done
            [ -n "$key" ] && [ "$desc" -eq 1 ] ;;
        *) return 1 ;;
    esac
}

sg_sign_ok() {
    local dec file prefix name doc_dir
    doc_dir=$(resolve "$HIMMEL_SIGNER_DOC") || return 1
    doc_dir="${doc_dir%/*}"
    [ "$#" -eq 17 ] || return 1
    [ "$1" = operator ] && [ "$2" = spec ] && [ "$3" = "$HIMMEL_SIGN_RELEASE" ] || return 1
    [ "$4" = --keys ] && [ "$5" = "$HIMMEL_SIGN_KEY" ] || return 1
    [ "$6" = --spec ] && [ "$7" = "$HIMMEL_SIGN_SPEC" ] || return 1
    [ "$8" = --plan ] && [ "$9" = "$HIMMEL_SIGN_PLAN" ] || return 1
    [ "${10}" = --verdict ] && [ "${11}" = "$HIMMEL_SIGN_SPEC_RETURN" ] || return 1
    [ "${12}" = --verdict ] && [ "${13}" = "$HIMMEL_SIGN_PLAN_RETURN" ] || return 1
    [ "${14}" = --decision ] && [ "${16}" = --verbatim-file ] || return 1
    dec="${15}"; file="${17}"
    case "$dec" in "" | *[!0-9]*) return 1 ;; esac
    case "$file" in /*) ;; *) return 1 ;; esac
    prefix="verbatim-decision-$dec-"
    case "${file##*/}" in "$prefix"?*.txt) ;; *) return 1 ;; esac
    name="${file##*/}"; name="${name#"$prefix"}"; name="${name%.txt}"
    case "$name" in "" | *[!A-Za-z0-9-]*) return 1 ;; esac
    [ ! -L "$file" ] || return 1
    [ "$(resolve "${file%/*}")" = "$doc_dir/specs/decisions" ] || return 1
    return 0
}

sg_jira_ok() {
    local op="${1:-}"
    shift || true
    case "$op" in
        get) return 0 ;;
        release)
            case "${1:-}" in
                sign-check | spec-check) return 0 ;;
                signer-check)
                    [ "$#" -eq 4 ] && [ "$2" = "$HIMMEL_SIGN_KEY" ] && [ "$3" = "--spec" ] && [ "$4" = "$HIMMEL_SIGN_SPEC" ] ;;
                operator) sg_sign_ok "$@" ;;
                *) return 1 ;;
            esac ;;
        *) return 1 ;;
    esac
}

MODE2_TEXT_DENY="worker-pr-open:pr-open merge-on-green:merge chief-kit/go.sh:go inbox-send:inbox-send worker-jira-status:jira-write"
MODE3_TEXT_DENY="HIMMEL_SIGNER:marker-override headed-arm:headed-arm chief.sh:chief-only owe.sh:chief-only fleet-manifest.sh:chief-only merge-fork-pr:merge holds.py:chief-only stop-worker-processes:chief-only chief-route.ts:chief-only go-batch:go auto-go:go write-verdict:chief-only"

case "$tool" in
    Bash)
        # swallow-ok: a jq failure takes the fail branch.
        cmd_type=$(printf '%s' "$input" | jq -r '.tool_input.command | type' 2>/dev/null) \
            || fail "unparseable-payload" "cannot read command"
        [ "$cmd_type" = "string" ] || fail "unparseable-payload" "command not a string"
        # swallow-ok: a jq failure takes the fail branch.
        cmd=$(printf '%s' "$input" | jq -r '.tool_input.command' 2>/dev/null) \
            || fail "unparseable-payload" "cannot read command"
        command -v awk >/dev/null 2>&1 || fail "unparseable-payload" "awk not on PATH"
        # Line continuations joined (an odd run of trailing backslashes), then
        # quotes and backslashes dropped once; every check below reads the
        # unquoted text, so gh uplo\ad and gh up\<newline>load read as gh upload.
        bare=$(printf '%s' "$cmd" \
            | awk '{ if (match($0, /\\+$/) && RLENGTH % 2 == 1) { sub(/\\$/, ""); printf "%s", $0 } else print }' \
            | tr -d "\"'\\\\")

        # Mode 1: redirect targets.
        # swallow-ok: no match means no redirect targets.
        targets=$(printf '%s\n' "$bare" | grep -oE '>[>|]?[[:space:]]*[^[:space:];|&<>()`]+' || true)
        while IFS= read -r t; do
            t="${t#>}"; t="${t#[>|]}"
            t="${t#"${t%%[![:space:]]*}"}"
            [ -n "$t" ] || continue
            is_authority "$t" && deny "authority-write" "redirect to $t"
        done <<EOF
$targets
EOF

        # Mode 1: writer verbs, per command segment; a segment running the
        # Jira CLI's release op is the sanctioned writer.
        # Each separator character becomes a newline.
        # shellcheck disable=SC2020
        segments=$(printf '%s\n' "$bare" | tr ';|&()`' '\n\n\n\n\n\n')
        while IFS= read -r seg; do
            # The segment's command, after VAR=value prefixes and an optional
            # node, must be the Jira CLI with `release` as its op.
            set -f
            # shellcheck disable=SC2046
            set -- $(printf '%s' "$seg" | tr '\t\r' '  ')
            set +f
            while [ "$#" -gt 0 ]; do
                case "$1" in [A-Za-z_]*=*) shift ;; *) break ;; esac
            done
            case "${1:-}" in node | */node) shift ;; esac
            is_jira_word "${1:-}" && [ "${2:-}" = "release" ] && continue
            words=$(printf '%s' "$seg" | tr '<>=\t\r' '     ')
            # cp and mv write their destination: the last operand, or -t DIR.
            # A directory destination writes <dir>/<source name>; mv also
            # removes its sources, cp only reads them.
            # Redirections and their targets are not operands, nor are option
            # arguments: -S/--suffix takes one, -t/--target-directory names
            # the destination, and a short-option cluster ends at either.
            opwords=$(printf '%s' "$seg" \
                | sed -E 's/[0-9]*[<>]+&?[[:space:]]*[^[:space:]]*//g' \
                | tr '\t\r' '  ')
            wverb=""; ops=""; dest=""; next=""; endopts=0
            for t in $opwords; do
                if [ -z "$wverb" ]; then
                    case "${t##*/}" in cp | mv) wverb="${t##*/}" ;; esac
                    continue
                fi
                case "$next" in
                    dest) dest="$t"; next=""; continue ;;
                    skip) next=""; continue ;;
                esac
                [ "$endopts" -eq 1 ] && { ops="$ops $t"; continue; }
                case "$t" in
                    --) endopts=1 ;;
                    --t*=*) dest="${t#*=}" ;;
                    --t*) next=dest ;;
                    --su*=*) ;;
                    --su*) next=skip ;;
                    --*) ;;
                    -?*)
                        body="${t#-}"; pre="${body%%[St]*}"
                        [ "$pre" = "$body" ] && continue
                        rest="${body#"$pre"}"; arg="${rest#?}"
                        case "$rest" in
                            t*) if [ -n "$arg" ]; then dest="$arg"; else next=dest; fi ;;
                            *) [ -n "$arg" ] || next=skip ;;
                        esac
                        ;;
                    *) ops="$ops $t" ;;
                esac
            done
            if [ -n "$wverb" ]; then
                if [ -z "$dest" ]; then
                    dest="${ops##* }"; ops="${ops% *}"
                fi
                is_authority "$dest" && deny "authority-write" "$dest"
                for t in $ops; do
                    [ "$wverb" = "mv" ] && is_authority "$t" && deny "authority-write" "$t"
                    is_authority "${dest%/}/${t##*/}" && deny "authority-write" "${dest%/}/${t##*/}"
                done
            fi
            writer=0
            has_word tee && writer=1
            if [ "$writer" -eq 0 ] && has_word sed; then
                for t in $words; do
                    case "$t" in --in-place* | -i* | -[!-]*i*) writer=1 ;; esac
                done
            fi
            [ "$writer" -eq 1 ] || continue
            for t in $words; do
                is_authority "$t" && deny "authority-write" "$t"
            done
        done <<EOF
$segments
EOF

        [ "$RM" -eq 1 ] || [ "$SG" -eq 1 ] || exit 0

        case "$bare" in
            *HIMMEL_RELEASE_MANAGER*) [ "$RM" -eq 1 ] && deny "marker-override" "command names HIMMEL_RELEASE_MANAGER" ;;
        esac
        lists="$MODE2_TEXT_DENY"
        [ "$SG" -eq 1 ] && lists="$MODE3_TEXT_DENY $MODE2_TEXT_DENY"
        for entry in $lists; do
            case "$bare" in
                *"${entry%%:*}"*) deny "${entry#*:}" "${entry%%:*}" ;;
            esac
        done

        words=$(printf '%s' "$bare" | tr ';|&()<>`\n\t\r' '          ')
        if has_word git && has_word push commit merge rebase reset cherry-pick revert; then
            deny "git-write" "mutating git verb"
        fi
        if has_word gh; then
            has_word create comment review merge edit close reopen ready delete lock unlock transfer upload \
                && deny "gh-write" "gh write verb"
            if has_word api; then
                for t in $words; do
                    case "$t" in
                        -X* | --method* | -f* | -F* | --field* | --raw-field* | --input*)
                            deny "gh-write" "gh api $t" ;;
                    esac
                done
            fi
        fi

        # Jira: every invocation in every segment is checked against the
        # allowlist, with redirections (2>&1, > out) taken out of the arguments.
        # shellcheck disable=SC2020
        jsegs=$(printf '%s\n' "$bare" | sed -E -e 's/[0-9]*[<>]&[0-9-]+//g' \
            -e 's/[0-9]*&?[<>]+[[:space:]]*[^[:space:];|&<>()`]*//g' | tr ';|&()`' '\n\n\n\n\n\n')
        while IFS= read -r seg; do
            # Word splitting is the point.
            set -f
            # shellcheck disable=SC2086
            set -- $seg
            set +f
            while [ "$#" -gt 0 ]; do
                t="$1"; shift
                is_jira_word "$t" || continue
                if [ "$SG" -eq 1 ]; then
                    sg_jira_ok "$@" || deny "jira-write" "jira ${1:-<no op>} is outside the signer allowlist"
                else
                    jira_ok "$@" || deny "jira-write" "jira ${1:-<no op>} is outside the release-manager allowlist"
                fi
            done
        done <<EOF
$jsegs
EOF
        exit 0
        ;;
    mcp__*)
        [ "$RM" -eq 1 ] || [ "$SG" -eq 1 ] || exit 0
        case "$tool" in
            mcp__qmd__* | mcp__plugin_qmd_qmd__*) exit 0 ;;
        esac
        [ "$SG" -eq 1 ] && deny "mcp" "$tool"
        lower=$(printf '%s' "$tool" | tr '[:upper:]' '[:lower:]')
        case "$lower" in
            *create* | *edit* | *update* | *transition* | *delete* | *add* | *remove* | *set*)
                deny "mcp" "$tool" ;;
        esac
        exit 0
        ;;
    Write | Edit | MultiEdit | NotebookEdit)
        field=file_path
        [ "$tool" = "NotebookEdit" ] && field=notebook_path
        # swallow-ok: a jq failure takes the fail branch.
        path_type=$(printf '%s' "$input" | jq -r --arg f "$field" '(.tool_input[$f] // .tool_input.file_path) | type' 2>/dev/null) \
            || fail "unparseable-payload" "cannot read path"
        [ "$path_type" = "string" ] || fail "unparseable-payload" "path not a string"
        # swallow-ok: a jq failure takes the fail branch.
        path=$(printf '%s' "$input" | jq -r --arg f "$field" '.tool_input[$f] // .tool_input.file_path' 2>/dev/null) \
            || fail "unparseable-payload" "cannot read path"

        is_authority "$path" && deny "authority-write" "$path"
        resolved=""
        case "$path" in
            /*) resolved=$(resolve "$path") || resolved="" ;;
        esac
        [ -n "$resolved" ] && is_authority "$resolved" && deny "authority-write" "$resolved"

        [ "$RM" -eq 1 ] || [ "$SG" -eq 1 ] || exit 0

        case "$path" in
            /*) ;;
            *) deny "write-outside" "relative path" ;;
        esac
        case "/$path/" in
            */../*) deny "write-outside" "'..' segment" ;;
        esac
        [ -n "$resolved" ] || deny "write-outside" "path does not resolve"

        if [ "$SG" -eq 1 ]; then
            sg_doc=""
            case "$HIMMEL_SIGNER_DOC" in
                /*.md) sg_doc=$(resolve "$HIMMEL_SIGNER_DOC") || sg_doc="" ;;
            esac
            [ -n "$sg_doc" ] || deny "write-outside" "HIMMEL_SIGNER_DOC is not an absolute .md path"
            [ "$resolved" = "$sg_doc" ] && exit 0
            sg_dir="${sg_doc%/*}/specs/decisions"
            if [ "${resolved%/*}" = "$sg_dir" ]; then
                sg_leaf="${resolved##*/}"
                case "$sg_leaf" in
                    verbatim-decision-*-?*.txt)
                        sg_core="${sg_leaf#verbatim-decision-}"; sg_core="${sg_core%.txt}"
                        sg_dig="${sg_core%%-*}"; sg_nm="${sg_core#*-}"
                        case "$sg_dig" in "" | *[!0-9]*) deny "write-outside" "$resolved" ;; esac
                        case "$sg_nm" in "" | *[!A-Za-z0-9-]*) deny "write-outside" "$resolved" ;; esac
                        { [ -e "$resolved" ] || [ -L "$path" ]; } && deny "decision-exists" "$resolved"
                        exit 0
                        ;;
                esac
            fi
            # swallow-ok: a payload without a string session_id gets no scratchpad allowance.
            sg_sid=$(printf '%s' "$input" | jq -r '.session_id | select(type == "string") // empty' 2>/dev/null) || sg_sid=""
            case "$sg_sid" in "" | . | .. | *[!A-Za-z0-9._-]*) sg_sid="" ;; esac
            # swallow-ok: no scratch dir means no scratch allowance.
            sg_uid=$(id -u 2>/dev/null) || sg_uid=""
            tmpscratch=""
            [ -z "$sg_uid" ] || tmpscratch=$(resolve "/tmp/claude-$sg_uid") || tmpscratch=""
            if [ -n "$sg_sid" ] && [ -n "$tmpscratch" ]; then
                case "$resolved" in
                    "$tmpscratch"/*)
                        sg_rest="${resolved#"$tmpscratch"/}"
                        sg_rest="${sg_rest#*/}"
                        case "$sg_rest" in
                            "$sg_sid"/scratchpad/?*) exit 0 ;;
                        esac
                        ;;
                esac
            fi
            deny "write-outside" "$resolved"
        fi

        # swallow-ok: no scratch dir means no scratch allowance.
        tmpscratch=$(resolve "/tmp/claude-$(id -u 2>/dev/null)") || tmpscratch=""
        if [ -n "$tmpscratch" ]; then
            case "$resolved" in
                "$tmpscratch"/*) exit 0 ;;
            esac
        fi

        own_doc=""
        case "${HIMMEL_RM_DOC:-}" in
            /*.md) own_doc=$(resolve "$HIMMEL_RM_DOC") || own_doc="" ;;
        esac
        [ -n "$own_doc" ] || deny "write-outside" "HIMMEL_RM_DOC unset or not an absolute .md path"
        [ "$resolved" = "$own_doc" ] && exit 0
        [ "$resolved" = "${own_doc%.md}-RM-HANDOFF.md" ] && exit 0

        rel="${HIMMEL_RM_RELEASE:-}"
        case "$rel" in
            "" | *[!A-Za-z0-9._-]* | . | ..) deny "write-outside" "$resolved" ;;
        esac
        # The state directory: release/<R>/ beside the doc, or
        # $HANDOVER_DIR/<user>/<repo>/release/<R>/ (design §5).
        sub=""
        case "$resolved" in
            "${own_doc%/*}/release/$rel"/*) sub="${resolved#"${own_doc%/*}/release/$rel"/}" ;;
        esac
        if [ -z "$sub" ] && [ -n "${HANDOVER_DIR:-}" ]; then
            root=$(resolve "$HANDOVER_DIR") || root=""
            if [ -n "$root" ]; then
                case "$resolved" in
                    "$root"/*/*/release/"$rel"/*)
                        rest="${resolved#"$root"/}"
                        rest="${rest#*/}"; rest="${rest#*/}"
                        case "$rest" in
                            release/"$rel"/*) sub="${rest#release/"$rel"/}" ;;
                        esac
                        ;;
                esac
            fi
        fi
        case "$sub" in
            */*) case "$sub" in proposals/?*) exit 0 ;; esac ;;
            status-*.md | burndown.md | ready-*.md) exit 0 ;;
        esac
        deny "write-outside" "$resolved"
        ;;
esac
exit 0

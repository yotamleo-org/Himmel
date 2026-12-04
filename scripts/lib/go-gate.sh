#!/usr/bin/env bash
# go-gate.sh — shared predicates for the chief-GO merge gate.
#
# Extracted so merge-on-green.sh and block-unresolved-cr-merge.sh
# enforce the exact same rule instead of drifting. Before this, only
# merge-on-green.sh consulted `.locks/go/` — a chief-spawned worker that ran
# `gh pr merge` directly never consulted it at all, so the chief's GO was
# advisory on that path (PR #798 merged with no GO file anywhere).
#
# chief_worker() closes the outer half: the test for whether the
# caller's session IS a chief-spawned worker (HIMMEL_CONSOLE_LEG truthy) was
# hand-copied at merge-on-green.sh's _truthy(), block-unresolved-cr-merge.sh's
# gate 3, and go.sh's own inline check — byte-identical today, but nothing
# kept them that way. go_gate() below is reached only once chief_worker() has
# already said yes; call chief_worker() first — go_gate() does not re-check it.
#
# Both functions: sourceable from hooks and scripts, `return`-only (never
# `exit`), no `set -e` toggling. bash 3.2-safe.

# chief_worker — rc 0 for a chief worker (HIMMEL_CONSOLE_LEG), a judge (HIMMEL_CONSOLE_JUDGE), a signer session (HIMMEL_SIGNER) or a judge desk (HIMMEL_CONSOLE_JUDGE_NOVERDICT set, not 0); LEG, JUDGE and SIGNER are falsy only as empty, 0, false, off or no, case-insensitive, whitespace-stripped.
chief_worker() {
    { [ -n "${HIMMEL_CONSOLE_JUDGE_NOVERDICT+x}" ] && [ "$HIMMEL_CONSOLE_JUDGE_NOVERDICT" != 0 ]; } && return 0
    case "$(printf '%s' "${HIMMEL_CONSOLE_JUDGE:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in ''|0|false|off|no) ;; *) return 0 ;; esac
    case "$(printf '%s' "${HIMMEL_SIGNER:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in ''|0|false|off|no) ;; *) return 0 ;; esac
    case "$(printf '%s' "${HIMMEL_CONSOLE_LEG:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

# go_gate <pr-num> <head-sha> <go-root> <nwo>
#   Pure: no gh call, no fs write — only a read under <go-root>/.locks/go/.
#   Callers resolve <pr-num>/<head-sha>, <go-root> (go_resolve_root()) and
#   <nwo> (owner/repo, so a GO minted for one repo's PR #N at a
#   given sha never validates for another repo's PR #N at the same sha)
#   themselves. A fresh gh query INSIDE this function would let the GO check
#   drift from the exact head the caller already certified — for
#   merge-on-green.sh that is the sha check-ci just certified and
#   --match-head-commit pins on the merge below — which is the TOCTOU this
#   gate exists to prevent, not a convenience worth adding.
#
#   rc 0 = the GO file <go-root>/.locks/go/<pr-num>.<head-sha> exists,
#          carries the line `head=<head-sha>` exactly, AND carries a
#          `mac=` line equal to go_mac <pr-num> <head-sha> <nwo> — the merge is bound, and bound by the chief that
#          holds the GO key, to this exact repo.
#   rc 2 = refused; one-line reason on stdout naming the exact GO path, so the
#          worker (or the operator reading its output) can tell which condition
#          failed — no go-root, no file, a file for a different (stale) head,
#          no key to verify with, or a missing/invalid mac — never a generic
#          "not allowed".
go_gate() {
    local reason="" rc=0
    reason=$(_go_gate_verify "$@") || rc=$?
    # A refusal passes its reason and exit code through unchanged.
    [ "$rc" -eq 0 ] || [ -z "$reason" ] || printf '%s\n' "$reason"
    return "$rc"
}

# _go_gate_verify <pr-num> <head-sha> <go-root> <nwo> — go_gate's body. rc 0
# prints the verified trust id (empty for an ordinary GO); rc 2 prints the
# refusal. The GO file is read ONCE and head=, trust-reviewed= and mac= are all
# parsed from that one copy: a verifier that re-read it could check the mac on
# one file and take the trust id from another swapped in between (judge NO-GO
# on PR 1479). go_trust_gate takes the id from here, never from the file.
_go_gate_verify() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4"
    local go_file="${go_root:-<unresolved handover root>}/.locks/go/$pr_num.$head_sha"
    local body="" want="" got="" trust="" what="PR #$1"
    # The first arg is a change id, ^([0-9]+|br-[a-z0-9._-]+)$ — a
    # PR number, or a local-git change (br-<branch>, forge_change_id). Anything
    # else (a path, a glob, an empty id) is refused before the GO file is read.
    case "$pr_num" in
        br-?*)
            what="change $pr_num"
            case "${pr_num#br-}" in *[!a-z0-9._-]*) pr_num="" ;; esac ;;
        ''|*[!0-9]*) pr_num="" ;;
    esac
    if [ -z "$pr_num" ]; then
        printf 'change id '"'"'%s'"'"' is neither a PR number nor a br-<branch> id (^([0-9]+|br-[a-z0-9._-]+)$) — refusing; no GO can be matched to it.\n' "$1"
        return 2
    fi
    if [ -n "$go_root" ]; then body=$(cat "$go_file" 2>/dev/null) || body=""; fi
    if [ -z "$go_root" ] || ! grep -qxF "head=$head_sha" <<< "$body"; then
        printf '%s at %s has no chief GO (%s) — this is a chief-spawned worker; send READY to your chief and wait for GO; a GO for an older head is stale, never reuse it.\n' "$what" "$head_sha" "$go_file"
        return 2
    fi
    # A trust-reviewed GO signs its reviewer id too (go_mac's 4th
    # arg), so verify whichever form the file carries — a trust line added to an
    # ordinary GO, or edited in a trust GO, verifies as neither.
    trust=$(printf '%s\n' "$body" | sed -n 's/^trust-reviewed=//p' | head -n 1)
    if ! want=$(go_mac "$pr_num" "$head_sha" "$nwo" "$trust"); then
        printf '%s at %s: cannot verify the chief GO (%s) — no readable GO key at %s, or openssl is missing; send BLOCKED to your chief (the chief re-runs go.sh, which mints the key).\n' "$what" "$head_sha" "$go_file" "$(go_key_file)"
        return 2
    fi
    got=$(printf '%s\n' "$body" | sed -n 's/^mac=//p' | head -n 1)
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
        printf '%s at %s: the GO file (%s) has no/invalid mac — not written by the chief'"'"'s go.sh (or written before GO files carried a mac); send BLOCKED to your console: the chief re-runs go.sh %s %s.\n' "$what" "$head_sha" "$go_file" "$pr_num" "$head_sha"
        return 2
    fi
    printf '%s\n' "$trust"
}

# go_trust_id_ok <id> — rc 0 iff <id> is a well-formed trust-reviewer id:
# 1-128 of [A-Za-z0-9._:-]. Shared by go.sh (what it will sign) and
# go_trust_gate (what it will accept), so the two cannot drift.
go_trust_id_ok() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C
    case "$1" in ''|*[!A-Za-z0-9._:-]*) return 1 ;; esac
    [ "${#1}" -le 128 ]
}

# go_trust_gate <pr-num> <head-sha> <go-root> <nwo>. rc 0 iff
# go_gate passes AND the GO is trust-reviewed (a well-formed trust-reviewed=
# id, covered by the verified mac); the id on stdout. rc 2 = refused, the
# reason on stdout. A merge touching a trust path (scripts/ci/ci-trust-paths.txt)
# needs this, for a chief worker and the operator path alike.
go_trust_gate() {
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4" reason="" trust="" what="PR #$1"
    local go_file="${go_root:-<unresolved handover root>}/.locks/go/$pr_num.$head_sha"
    case "$pr_num" in br-*) what="change $pr_num" ;; esac
    if ! trust=$(_go_gate_verify "$pr_num" "$head_sha" "$go_root" "$nwo"); then
        reason=$trust
        printf '%s\n' "${reason:-$what at $head_sha: no valid chief GO ($go_file)}"
        return 2
    fi
    if ! go_trust_id_ok "$trust"; then
        printf '%s at %s touches a CI trust path, and its GO (%s) is not trust-reviewed — an independent judge must review the trust-path change; send READY to your chief, which grants it with go.sh --trust-reviewed <reviewer-id> %s %s.\n' "$what" "$head_sha" "$go_file" "$pr_num" "$head_sha"
        return 2
    fi
    printf '%s\n' "$trust"
}

# go_fixred_file <go-root> <pr-num> <head-sha> <run-id>. Path of
# the chief-written fix-GO: the second way through merge-on-green.sh's
# main-red gate (the first is a `Fixes-main-red:` commit line). One file per
# (PR, head, red run), so a GO for an old run is a different file and a newer
# red run finds none.
go_fixred_file() {
    printf '%s/.locks/go/fix-main-red.%s.%s.%s\n' "$1" "$2" "$3" "$4"
}

# go_fixred_gate <pr-num> <head-sha> <go-root> <nwo> <run-id>. rc 0
# iff <go-root>/.locks/go/fix-main-red.<pr>.<sha>.<run> exists, carries
# `head=<sha>` and `fix-main-red-run=<run-id>` exactly, and a `mac=` line equal
# to HMAC under the GO key of "himmel-go-fixred-v1|<nwo>|<pr>|<sha>|<run>" — its
# own domain tag, so no ordinary GO, trust GO or verdict mac verifies as one,
# and the repo, PR, head and run id cannot be edited after signing. The caller
# passes the CURRENT red run id: a fix-GO for a superseded run refuses. rc 2 =
# refused, one-line reason on stdout. Pure read, one read of the file. It is NOT
# a merge GO: the ordinary chief-GO gate still applies.
go_fixred_gate() {
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4" run_id="$5"
    local go_file body="" want="" got=""
    go_file=$(go_fixred_file "${go_root:-<unresolved handover root>}" "$pr_num" "$head_sha" "$run_id")
    case "$run_id" in
        ''|*[!0-9]*)
            printf 'no valid red run id (got %s), so no fix-GO can be matched.\n' "'$run_id'"
            return 2 ;;
    esac
    if [ -n "$go_root" ]; then body=$(cat "$go_file" 2>/dev/null) || body=""; fi
    if [ -z "$go_root" ] || [ -z "$nwo" ] \
            || ! grep -qxF "head=$head_sha" <<< "$body" \
            || ! grep -qxF "fix-main-red-run=$run_id" <<< "$body"; then
        printf 'PR #%s at %s has no fix-GO for red run %s (%s).\n' "$pr_num" "$head_sha" "$run_id" "$go_file"
        return 2
    fi
    want=$(go_msg_mac himmel-go-fixred-v1 "$nwo|$pr_num|$head_sha|$run_id") || {
        printf 'PR #%s at %s: cannot verify the fix-GO (%s) — no readable GO key, or openssl is missing.\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    }
    got=$(printf '%s\n' "$body" | sed -n 's/^mac=//p' | head -n 1)
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
        printf 'PR #%s at %s: the fix-GO (%s) has no/invalid mac — not written by the chief'"'"'s go.sh --fix-main-red.\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    fi
}

go_repo_bucket() (
    LC_ALL=C
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
    local common reponame bucket
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 1
    reponame=$(basename "$(dirname "$common")")
    bucket=$(printf '%s' "$reponame" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    [ -n "$bucket" ] || exit 1
    printf '%s' "$bucket"
)

# go_verdict_scope <anchor> [<owner/name>]. The `<user>/<bucket>` a trust verdict
# for the repo at <anchor> may live under: <user> = user_slug (USER_SLUG from the
# env, else the anchor's .env, else the forge login), <bucket> = the slugified
# basename of the anchor's PRIMARY checkout (the parent of its git-common-dir, so
# a linked worktree names its repo, not its own directory) — the same bucket
# convention chief.sh derives. Given <owner/name> (an adopted repo, which has
# no checkout under the anchor), <bucket> is `<owner>--<name>` lowercased, not
# slugified: a GitHub owner never contains `--`, so no two repos share a bucket,
# and no harness bucket (a slug, never `--`) equals one. Both must be a plain path segment
# ([A-Za-z0-9][A-Za-z0-9._-]*, no `..`); anything unresolved prints nothing and
# returns 1 (fail closed — never a glob over every bucket). Read-only.
go_verdict_scope() (
    # bracket ranges and case mapping must not follow the caller's locale
    LC_ALL=C
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
    local here slug bucket seg
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
    # shellcheck source=scripts/lib/load-dotenv.sh
    # shellcheck disable=SC1091
    . "$here/load-dotenv.sh" 2>/dev/null || exit 1
    # shellcheck source=scripts/lib/user-slug.sh
    # shellcheck disable=SC1091
    . "$here/user-slug.sh" 2>/dev/null || exit 1
    # The .env lives only in the primary checkout, so resolve it the
    # way chief.sh does; the forge/git fallback runs with the anchor as cwd.
    load_dotenv --root "$(_load_dotenv_primary_for "$1" 2>/dev/null)" USER_SLUG >/dev/null 2>&1 || true
    slug=$(cd "$1" 2>/dev/null && user_slug 2>/dev/null) || exit 1
    if [ -n "${2:-}" ]; then
        case "$2" in */*/*|*/) exit 1 ;; ?*/?*) ;; *) exit 1 ;; esac
        case "${2%%/*}" in *[!A-Za-z0-9-]*|-*|*-|*--*) exit 1 ;; esac
        bucket=$(printf '%s--%s' "${2%%/*}" "${2#*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    else
        bucket=$(go_repo_bucket "$1") || exit 1
    fi
    for seg in "$slug" "$bucket"; do
        case "$seg" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*|*..*) exit 1 ;; esac
    done
    printf '%s/%s' "$slug" "$bucket"
)

# go_trust_verdict <go-root> <qid> <head-sha> <anchor> <pr> [<owner/name> [<checkout>]]. Before
# go.sh signs a trust-reviewed GO, the judge it names must have ruled GO on that
# exact head. The verdict line is the first non-blank line under the `## Verdict`
# heading (docs/handover/verdict-template.md), and it parses only as exactly
#     **GO** for head `<40-hex sha>`   or   **NO-GO** for head `<40-hex sha>`
# (one trailing full stop allowed). rc 0 iff <qid> is a path segment
# ([A-Za-z0-9][A-Za-z0-9._-]*, so never `..` or a `/`), and across every *.md
# in <go-root>/<user>/<bucket>/verdicts/<qid>/ — ONLY the scope go_verdict_scope
# resolves for <anchor> (another user's or repo's verdict dir, which
# a judge there can write for any qid, never counts; an unresolved scope refuses)
# — no file is unparsed or unreadable whole (an unreadable, empty or
# NUL-bearing record refuses, never skips), none is NO-GO for <head-sha>, and at least one is GO for
# <head-sha>. A verdict for another head is ignored (an earlier round). Fail
# closed: a GO naming no head, trailing text, or no verdict line refuses. rc 2 =
# refused; rc 3 = a scoped carry refused with an explicit checkout. Reason on stdout. Read-only.
# A GO for <head-sha> also names its PR. write-verdict.sh writes
# `pr: <n>` as the second line after the verdict line (the line review-round.sh
# does not read), and the GO counts only when <n> equals <pr>: two PRs on one
# head are told apart, and a verdict file with no pr: line (written before this
# field existed) refuses, to be rewritten with write-verdict.sh --pr. A NO-GO
# vetoes whatever PR it names (it only narrows). An empty <pr> refuses.
# <owner/name> names an adopted repo: the scope is go_verdict_scope's for that
# repo, and a GO counts only when its header (the lines from pr: to the next
# blank line) carries `repo: <owner/name>`, which write-verdict.sh --repo writes.
# Without it a GO naming any repo refuses, so a record written for an adopted
# repo whose bucket matches the harness's never counts as the harness's.
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_trust_verdict() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C allow_audit=0
    if [ "${1:-}" = "--allow-audit" ]; then
        allow_audit=1
        shift
    fi
    local root="$1" qid="$2" sha="$3" anchor="${4:-}" pr="${5:-}" nwo="${6:-}" checkout="${7:-}" f line word head go=0 carry=0 scope vpr vrepo name snap header
    local route_result
    case "$qid" in
        [A-Za-z0-9]*) ;;
        *) qid="" ;;
    esac
    case "$qid" in *[!A-Za-z0-9._-]*) qid="" ;; esac
    if [ -z "$qid" ]; then
        printf 'the trust id '"'"'%s'"'"' is not a judge qid ([A-Za-z0-9][A-Za-z0-9._-]*), so it names no verdicts/<qid>/ directory — pass the qid of the judge that ruled GO on this head.\n' "$2"
        return 2
    fi
    case "$qid" in
        dsk[0-9]*)
            printf 'the trust id '"'"'%s'"'"' is refused: a dsk qid is the judge desk'"'"'s and never merge trust.\n' "$qid"
            return 2 ;;
        go-pr-*)
            if [ "$allow_audit" -ne 1 ]; then
                printf 'the trust id '"'"'%s'"'"' is refused: a go-pr- qid is a chief persistence audit record and never merge trust.\n' "$qid"
                return 2
            fi ;;
    esac
    if [ -z "$anchor" ] || ! scope=$(go_verdict_scope "$anchor" "$nwo"); then
        printf 'cannot resolve this repo'"'"'s <user>/<bucket> verdict scope (USER_SLUG, or the primary checkout of '"'"'%s'"'"') — refusing rather than read every bucket'"'"'s verdicts/%s/.\n' "$anchor" "$qid"
        return 2
    fi
    case "$pr" in
        ''|0*|*[!0-9]*)
            printf 'no PR number was given (got '"'"'%s'"'"'), so no verdict can be matched to a PR.\n' "$pr"
            return 2 ;;
    esac
    for f in "$root/$scope/verdicts/$qid"/*.md; do
        [ -f "$f" ] || continue
        # One read; the mac, the scope check and every field come from it.
        # A record that cannot be read whole (unreadable, empty, NUL byte) vetoes:
        # it may be a NO-GO main would honour, so it is never skipped.
        if ! go_verdict_snapshot "$f"; then
            printf 'the verdict in %s cannot be read whole (unreadable, empty or holds a NUL byte) — refusing rather than skip a record that may be a NO-GO.\n' "$f"
            return 2
        fi
        snap=$GO_VERDICT_SNAP
        line=$(printf '%s' "$snap" | go_verdict_line /dev/stdin)
        word=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `[0-9a-f]{40}`\.?$/\1/p')
        head=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\2/p')
        if [ -z "$word" ] || [ -z "$head" ]; then
            printf 'the verdict in %s does not parse (first line under ## Verdict: '"'"'%s'"'"'; expected **GO** for head `<sha>`) — refusing rather than guess.\n' "$f" "$line"
            return 2
        fi
        [ "$head" = "$sha" ] || continue
        if [ "$word" != "GO" ]; then
            printf 'the verdict in %s is NO-GO for head %s.\n' "$f" "$sha"
            return 2
        fi
        # A GO counts only when write-verdict.sh signed it, and a
        # post-cap scope record (delta-scope:) is round-admission evidence,
        # never merge trust.
        name=${f##*/}; name=${name%.md}
        if ! go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name"; then
            printf 'the verdict in %s carries no valid mac — only a record written by write-verdict.sh counts; the judge rewrites it.\n' "$f"
            return 2
        fi
        if printf '%s' "$snap" | grep -qE '^delta-(scope|from): '; then
            printf 'the verdict in %s is a post-cap scope record (delta-scope:/delta-from:), not merge trust — pass the qid of a judge that ruled GO on the PR itself.\n' "$f"
            return 2
        fi
        vpr=$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR == n { print; exit }' \
            | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p')
        if [ -z "$vpr" ]; then
            if [ -n "$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; if (index($0, "branch: ") == 1) { print; exit } }')" ]; then
                continue
            fi
            printf 'the verdict in %s names no PR (no pr: line after the verdict line) — the judge rewrites it with write-verdict.sh --pr %s.\n' "$f" "$pr"
            return 2
        fi
        if [ "$vpr" != "$pr" ]; then
            printf 'the verdict in %s names PR #%s, not PR #%s.\n' "$f" "$vpr" "$pr"
            return 2
        fi
        vrepo=$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; if (sub(/^repo: /, "")) { print; exit } }')
        if [ "$vrepo" != "$nwo" ]; then
            printf 'the verdict in %s is for repo '"'"'%s'"'"', not '"'"'%s'"'"' (empty: the harness repo itself) - the judge writes it with write-verdict.sh --repo <owner/name> for an adopted repo, without it otherwise.\n' "$f" "$vrepo" "$nwo"
            return 2
        fi
        header=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || return 2
        if grep -qx 'delta: no-op' <<< "$header"; then
            case "$qid" in
                lane-pr*) printf 'the record is a no-op carry\n'; return 2 ;;
                go-pr-*) printf 'a derivative verdict is not an audit ruling.\n'; return 2 ;;
            esac
            carry=1
            continue
        fi
        if ! route_result=$(go_check_verdict_route "$snap" "$anchor" "$sha" "$qid"); then
            printf '%s\n' "$route_result"
            return 2
        fi
        go=1
    done
    [ "$go" -ne 1 ] || return 0
    if [ "$carry" -eq 1 ]; then
        if [ -z "$checkout" ]; then
            printf 'a derivative carry requires an authoritative checkout.\n'
            return 2
        fi
        go_noop_carry "$root/$scope/verdicts" "$qid" "$pr" "$checkout" "$sha" "$root" "$anchor" "$nwo" || return 3
        return 0
    fi
    printf 'no verdict under %s/%s/verdicts/%s/ rules **GO** for head `%s` — the judge writes that verdict before a trust-reviewed GO.\n' "$root" "$scope" "$qid" "$sha"
    return 2
}

# --- the no-op GO carry rule --------------------------------------------------
# One rule for go.sh and auto-go.sh: a GO at a head that only a `delta: no-op`
# record (write-verdict.sh --delta-noop, named delta-noop-<head>.md) rules on
# carries only when its chain of no-op records ends at a real, signed GO and no
# judge holds a NO-GO for the PR at or after any head of the chain. <verdicts-dir>
# is <go-root>/<user>/<bucket>/verdicts. No caller global is read. Read-only.

# go_verdict_line <file> — the first non-blank line under `## Verdict` (CRs
# dropped): what a verdict record rules. rc 2 on an unreadable file.
go_verdict_line() {
    local l
    l=$(awk '{ gsub(/\r/, "") } /^## Verdict[[:space:]]*$/ { p = 1; next } p && NF { print; exit }' "$1" 2>/dev/null) || return 2
    printf '%s\n' "$l"
}

# go_pr_qids <verdicts-dir> <pr> <head> — each qid (a directory name; no go-pr-* chief GO
# and no dsk[0-9]* judge desk qid, neither a ruling) holding a .md with the exact
# line `pr: <pr>` or naming `for head `<head>``, sorted, one per line. A missing
# directory prints nothing; rc 2 when it cannot be read.
go_pr_qids() {
    local cand crc=0 vpath rel q out="" cr=$'\r'
    [ -d "$1" ] || return 0
    cand=$(grep -rlE --include='*.md' -e "^pr: ${2}${cr}?\$|for head \`${3}\`" "$1" 2>/dev/null) || crc=$?
    if [ "$crc" -gt 1 ]; then
        printf 'cannot read the verdict directory %s (grep exit %s)\n' "$1" "$crc"
        return 2
    fi
    while IFS= read -r vpath; do
        [ -n "$vpath" ] || continue
        rel=${vpath#"$1"/}
        case "$rel" in */*/*) continue ;; esac
        q=${rel%%/*}
        case "$q" in go-pr-*|dsk[0-9]*) continue ;; esac
        out="$out$q"$'\n'
    done <<< "$cand"
    [ -z "$out" ] || printf '%s' "$out" | LC_ALL=C sort -u
}

# go_noop_chain <verdicts-dir> <qid> <head> — the chain of <qid>'s no-op records
# from <head>: one `<head> <judged>` line per hop (delta-noop-<head>.md's
# `delta-judged:` line), then `<root> -` for the first head with no such record
# (or none naming a 40-hex judged head). rc 2, the reason on stdout and no pairs,
# on more than 8 hops, a cycle, or a record that cannot be read.
go_noop_chain() {
    local h="$3" n f hops=0 seen=" $3 " out="" cr=$'\r'
    while :; do
        f="$1/$2/delta-noop-$h.md"
        [ -e "$f" ] || break
        if [ ! -f "$f" ] || [ ! -r "$f" ] || ! n=$(sed -nE "s/^delta-judged: ([0-9a-f]{40})${cr}?\$/\\1/p" "$f" 2>/dev/null); then
            printf 'cannot read the delta no-op record %s, so the judged head it rests on is unknown\n' "$f"
            return 2
        fi
        n=${n%%$'\n'*}
        [ -n "$n" ] || break
        hops=$((hops + 1))
        if [ "$hops" -gt 8 ]; then
            printf 'the delta no-op records of %s under %s chain past 8 hops: a chain that long needs a judge\n' "$2" "${3:0:8}"
            return 2
        fi
        case "$seen" in
            *" $n "*)
                printf 'the delta no-op records of %s under %s form a cycle at %s\n' "$2" "${3:0:8}" "${n:0:8}"
                return 2 ;;
        esac
        out="$out$h $n"$'\n'
        seen="$seen$n "; h=$n
    done
    printf '%s%s -\n' "$out" "$h"
}

go_written_at() {
    local t
    t=$(awk '{ sub(/\r$/, "") } /^## Verdict[[:space:]]*$/ { exit } /^written-at: / { print substr($0, 13); exit }' "$1" 2>/dev/null) || return 2
    [[ $t =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && printf '%s\n' "$t"
    return 0
}

go_header_lines() {
    local h
    h=$(awk '{ gsub(/\r/, "") } /^## Verdict[[:space:]]*$/ && !p { p = 1; next } p == 1 && NF { p = 2; next } p == 2 { if (NF) exit; p = 3; next } p == 3 { if (!NF) exit; print }' "$1" 2>/dev/null) || return 2
    [ -z "$h" ] || printf '%s\n' "$h"
}

# shellcheck disable=SC2034  # read by auto-go.sh and chief-duty-sweep.sh, which source this file
GO_JUDGE_PENDING_STALE_SECS=3600

go_judge_pending_file() {
    printf '%s/judge-pending/%s.%s.%s\n' "$1" "$2" "$3" "$4"
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_judge_pending() {
    local LC_ALL=C
    local dir="$1/judge-pending" pr="$2" head="$3" now="$4"
    local m body mq mp mh mat mep mspec f hl vl wa answered re
    case "$pr" in ''|0*|*[!0-9]*) printf 'go_judge_pending: no PR number (got %s)\n' "'$pr'"; return 2 ;; esac
    [[ $head =~ ^[0-9a-f]{40}$ ]] || { printf 'go_judge_pending: no 40-hex head (got %s)\n' "'$head'"; return 2; }
    case "$now" in ''|*[!0-9]*) printf 'go_judge_pending: no epoch now (got %s)\n' "'$now'"; return 2 ;; esac
    re='^\*\*(GO|NO-GO)\*\* for head `'"$head"'`\.?$'
    if [ -L "$dir" ]; then
        printf 'the judge-pending directory %s is a symlink\n' "$dir"
        return 2
    fi
    if [ ! -e "$dir" ]; then
        m=$dir
        while [ ! -e "$m" ] && [ "$m" != "${m%/*}" ] && [ -n "${m%/*}" ]; do m=${m%/*}; done
        [ -x "$m" ] && return 0
        printf 'cannot search %s, so whether %s holds a judge-pending marker is unknown\n' "$m" "$dir"
        return 2
    fi
    if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
        printf 'cannot read the judge-pending directory %s\n' "$dir"
        return 2
    fi
    for m in "$dir/$pr.$head".*; do
        [ -e "$m" ] || [ -L "$m" ] || continue
        if [ -L "$m" ] || [ ! -f "$m" ]; then
            printf 'the judge-pending marker %s is a symlink or not a file\n' "$m"
            return 2
        fi
        if ! body=$(cat "$m" 2>/dev/null); then
            printf 'cannot read the judge-pending marker %s\n' "$m"
            return 2
        fi
        mq=$(printf '%s\n' "$body" | sed -n 's/^qid: //p')
        mp=$(printf '%s\n' "$body" | sed -n 's/^pr: //p')
        mh=$(printf '%s\n' "$body" | sed -n 's/^head: //p')
        mat=$(printf '%s\n' "$body" | sed -n 's/^dispatched-at: //p')
        mep=$(printf '%s\n' "$body" | sed -n 's/^dispatched-epoch: //p')
        mspec=$(printf '%s\n' "$body" | sed -n 's/^spec: //p')
        if ! [[ $mq =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "$mp" != "$pr" ] || [ "$mh" != "$head" ] \
                || [ "${m##*/}" != "$pr.$head.$mq" ] \
                || ! [[ $mat =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
                || ! [[ $mep =~ ^[0-9]{1,12}$ ]] || [ -z "$mspec" ]; then
            printf 'the judge-pending marker %s does not parse or disagrees with its name\n' "$m"
            return 2
        fi
        answered=0
        for f in "$1/verdicts/$mq"/*.md; do
            [ -f "$f" ] || continue
            go_verdict_snapshot "$f" || continue
            hl=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || continue
            ! grep -qx 'delta: no-op' <<< "$hl" || continue
            grep -qxF "pr: $pr" <<< "$hl" || continue
            vl=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) || continue
            [[ $vl =~ $re ]] || continue
            wa=$(printf '%s' "$GO_VERDICT_SNAP" | go_written_at /dev/stdin) || continue
            [ -n "$wa" ] || continue
            [[ $wa < $mat ]] && continue
            answered=1
            break
        done
        [ "$answered" -eq 1 ] || printf '%s %s %s %s\n' "$mq" "$mat" "$((now - 10#$mep))" "$mspec"
    done
    return 0
}

go_verdict_route_id() {
    local header ids
    header=$(printf '%s' "$1" | go_header_lines /dev/stdin) || return 1
    ids=$(printf '%s\n' "$header" | sed -n '/^route_id:/p') || return 1
    case "$ids" in
        ''|'route_id: none') printf 'none\n' ;;
        *) [[ $ids =~ ^route_id:\ [0-9a-f]{12}$ ]] || return 1
           printf '%s\n' "${ids#route_id: }" ;;
    esac
}

go_legacy_native_claude_declared() {
    case "$1" in t3:*) return 1 ;; esac
    case "$(printf '%s' "$2" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in claude-?*) ;; *) return 1 ;; esac
    ! grep -q '^provider:' <<< "$3"
}

go_check_verdict_route() {
    local route header session vmodel vprovider veffort vbranch vpr
    local -a vargs
    header=$(printf '%s' "$1" | go_header_lines /dev/stdin) || return 2
    if grep -qE '^delta: no-op[[:space:]]*$' <<< "$1"; then
        printf 'a derivative verdict is not independent judge-route evidence.\n'
        return 2
    fi
    if [ "${5:-}" != cross-family ] && [[ $4 =~ ^lane-pr[1-9][0-9]*$ ]] && grep -qx 'lane-rubric: R1-R4' <<< "$header"; then
        return 0
    fi
    if ! route=$(go_verdict_route_id "$1"); then
        printf 'the signed verdict route id is malformed or ambiguous.\n'
        return 2
    fi
    session=$(printf '%s' "$1" | awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: / { print substr($0, 17) }')
    if grep -q '^bound-from: ' <<< "$header"; then
        session=$(printf '%s\n' "$header" | sed -n 's/^route-session: //p')
    fi
    vmodel=$(printf '%s\n' "$header" | sed -n 's/^model: //p' | head -n 1)
    vprovider=$(printf '%s\n' "$header" | sed -n 's/^provider: //p' | head -n 1)
    veffort=$(printf '%s\n' "$header" | sed -n 's/^effort: //p' | head -n 1)
    vbranch=$(printf '%s\n' "$header" | sed -n 's/^branch: //p' | head -n 1)
    vpr=$(printf '%s\n' "$header" | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)
    case "$session" in
        t3:*)
            if [ -z "$vmodel" ] || [ -z "$vprovider" ] || [ -z "$veffort" ]; then
                printf 'judge route refused: a T3 verdict requires signed model, provider and effort fields.\n'
                return 2
            fi ;;
    esac
    if [ "$route" = none ]; then
        if [ "${5:-}" = cross-family ] || ! go_legacy_native_claude_declared "$session" "$vmodel" "$header"; then
            printf 'judge route refused: a T3 or non-Claude merge-trust verdict requires a valid route_id (got none).\n'
            return 2
        fi
        return 0
    fi
    vargs=("$route" "$3" "$session")
    [ -z "$vbranch" ] || vargs+=(--branch "$vbranch")
    [ -z "$vmodel" ] || vargs+=(--model "$vmodel")
    [ -z "$vprovider" ] || vargs+=(--provider "$vprovider")
    [ -z "$veffort" ] || vargs+=(--effort "$veffort")
    [ -z "$vpr" ] || vargs+=(--pr "$vpr")
    [ "${5:-}" != cross-family ] || vargs+=(--require-cross-family true)
    node "$2/scripts/lib/verify-judge-route.mjs" "${vargs[@]}" 2>&1 || return 2
}

go_record_sha256() {
    _go_sha256
}

go_supersede_entry_ok() {
    local LC_ALL=C p
    [ "$#" -eq 3 ] || return 1
    for p in "$1" "$2"; do
        case "$p" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac
    done
    case "$3" in *[!0123456789abcdef]*) return 1 ;; esac
    [ "${#3}" -eq 64 ]
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_nogo_records() {
    local LC_ALL=C files frc nf l nh out="" cr=$'\r' gore='^\*\*GO\*\* for head `[0-9a-f]{40}`\.?$'
    [ -e "$1" ] || return 0
    if [ ! -d "$1" ] || [ ! -r "$1" ] || [ ! -x "$1" ]; then
        printf 'cannot read the verdict directory %s, so a NO-GO there cannot be ruled out\n' "$1"
        return 2
    fi
    for nf in "$1"/*.md; do [ -e "$nf" ] && break; done
    [ -e "$nf" ] || return 0
    frc=0; files=$(grep -lxE -e "pr: ${2}${cr}?" "$1"/*.md 2>/dev/null) || frc=$?
    if [ "$frc" -gt 1 ]; then
        printf 'cannot read the verdicts of %s (grep exit %s), so a NO-GO there cannot be ruled out\n' "${1##*/}" "$frc"
        return 2
    fi
    while IFS= read -r nf; do
        [ -n "$nf" ] || continue
        if ! l=$(go_verdict_line "$nf"); then
            printf 'cannot read the verdict %s, so a NO-GO in it cannot be ruled out\n' "$nf"
            return 2
        fi
        nh=$(printf '%s\n' "$l" | sed -nE 's/^\*\*NO-GO\*\* for head `([0-9a-f]{40})`\.?$/\1/p')
        if [ -z "$nh" ]; then
            [[ $l =~ $gore ]] && continue
            printf 'the verdict %s names PR %s but its verdict line is neither a GO nor a NO-GO for a full head, so a NO-GO in it cannot be ruled out\n' "$nf" "$2"
            return 2
        fi
        out="$out$nf $nh"$'\n'
    done <<< "$files"
    [ -z "$out" ] || printf '%s' "$out"
}

go_nogo_cause() {
    local snap c=""
    if go_verdict_snapshot /dev/stdin; then
        snap=$GO_VERDICT_SNAP
        if go_verdict_mac_ok_text "$snap" "$1" "$2" "$3"; then
            c=$(printf '%s' "$snap" | go_header_lines /dev/stdin | sed -n 's/^nogo-cause: //p')
        fi
    fi
    case "$c" in
        ci|outside-code|authority) printf '%s\n' "$c" ;;
        *) printf 'defect\n' ;;
    esac
}

go_ruling_held() {
    local LC_ALL=C row
    case "$2" in ''|0*|*[!0-9]*) return 1 ;; esac
    [ -f "$1" ] && [ -r "$1" ] || return 1
    row=$(grep -F -e "{\"id\": $2," "$1" 2>/dev/null | grep -E -e "^\{\"id\": $2," | tail -n 1) || return 1
    [ -n "$row" ] || return 1
    case "$row" in *'"reserved": true'*) return 1 ;; esac
    return 0
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
_go_newest_real_go() {
    local LC_ALL=C rf rl snap name t hl newest="" nfile="" nsnap="" tie=single qid=${1##*/}
    GO_NRG_OUT="" GO_NRG_SNAP=""
    for rf in "$1"/*.md; do
        [ -f "$rf" ] || continue
        if ! go_verdict_snapshot "$rf"; then
            GO_NRG_OUT="cannot read the verdict $rf"
            return 2
        fi
        snap=$GO_VERDICT_SNAP
        rl=$(printf '%s' "$snap" | go_verdict_line /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
        case "$rl" in '**GO** for head `'"$2"'`'|'**GO** for head `'"$2"'`.') ;; *) continue ;; esac
        if grep -qE '^(delta: no-op|bound-from: )' <<< "${snap//$'\r'/}"; then continue; fi
        if [ -n "${4:-}" ]; then
            hl=$(printf '%s' "${snap//$'\r'/}" | go_header_lines /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
            grep -qxF -e "pr: $4" <<< "$hl" || continue
        fi
        name=${rf##*/}; name=${name%.md}
        go_verdict_mac_ok_text "$snap" "$3" "$qid" "$name" || continue
        t=$(printf '%s' "$snap" | go_written_at /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
        [ -n "$t" ] || continue
        if [ -z "$newest" ] || [[ $t > $newest ]]; then
            newest=$t nfile=$rf nsnap=$snap tie=single
        elif [ "$t" = "$newest" ]; then
            tie=tie
        fi
    done
    if [ -n "$newest" ]; then
        GO_NRG_OUT="$newest $nfile $tie" GO_NRG_SNAP=$nsnap
    fi
    return 0
}

go_newest_real_go() {
    local rc=0
    _go_newest_real_go "$1" "$2" "$3" || rc=$?
    [ -z "$GO_NRG_OUT" ] || printf '%s\n' "$GO_NRG_OUT"
    return "$rc"
}

go_supersede_from_snap() {
    local LC_ALL=C snap="$1" f="${2:-<verdict>}" t hl l e q rest n s out=""
    if grep -qE '^(delta: no-op|bound-from: )' <<< "${snap//$'\r'/}"; then
        return 0
    fi
    t=$(printf '%s' "$snap" | go_written_at /dev/stdin) || { printf 'cannot read the stamp of the verdict %s\n' "$f"; return 2; }
    [ -n "$t" ] || return 0
    hl=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || { printf 'cannot read the header of the verdict %s\n' "$f"; return 2; }
    while IFS= read -r l; do
        case "$l" in supersedes:*) ;; *) continue ;; esac
        e=${l#supersedes: }
        q=${e%%/*}; rest=${e#*/}; n=${rest%%:*}; s=${rest#*:}
        if [ "$l" != "supersedes: $q/$n:$s" ] || ! go_supersede_entry_ok "$q" "$n" "$s"; then
            printf 'the GO %s carries a malformed supersedes: line (%s); it must be exactly supersedes: <qid>/<name>:<sha256>\n' "$f" "$l"
            return 2
        fi
        out="$out$q $n $s"$'\n'
    done <<< "$hl"
    [ -z "$out" ] || while IFS= read -r l; do
        case "$l" in ruling:*) ;; *) continue ;; esac
        if [[ ! $l =~ ^ruling:\ [1-9][0-9]*$ ]]; then
            printf 'the GO %s carries a malformed ruling: line (%s); it must be exactly ruling: <decision id>\n' "$f" "$l"
            return 2
        fi
        out="${out}ruling ${l#ruling: }"$'\n'
    done <<< "$hl"
    [ -z "$out" ] || printf '%s\n%s' "$t" "$out"
}

go_supersede_of() {
    local LC_ALL=C rc=0 f
    _go_newest_real_go "$1" "$2" "$3" "${4:-}" || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$GO_NRG_OUT"
        return 2
    fi
    [ -n "$GO_NRG_OUT" ] || return 0
    [ "${GO_NRG_OUT##* }" = single ] || return 0
    f=${GO_NRG_OUT#* }; f=${f% *}
    go_supersede_from_snap "$GO_NRG_SNAP" "$f"
}

# go_nogo_after <verdicts-dir> <pr> <anchor> <head> [<supersede-set> <scope>] — rc 1 on a
# NO-GO for <pr> at <head> or a descendant (go_nogo_records), rc 2 on a read failure. A NO-GO at
# <head> is skipped only when go_supersede_of's <supersede-set> names it, one snapshot of it
# hashes to that sha, its cause is ci, outside-code or authority and its stamp is strictly older than the
# set's line 1; each skip prints `superseded <qid> <name> <head> <go-written-at>`.
go_nogo_after() {
    local LC_ALL=C qids q recs rl nf nh name want ksnap ksha kc kt kr st="" sup="" grc
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    if [ -n "${5:-}" ] && [ -n "${6:-}" ]; then
        st=${5%%$'\n'*}
        [[ $st =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || st=""
    fi
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        recs=$(go_nogo_records "$1/$q" "$2") || { printf '%s\n' "$recs"; return 2; }
        while IFS= read -r rl; do
            [ -n "$rl" ] || continue
            nf=${rl% *}; nh=${rl##* }
            if [ "$nh" = "$4" ] && [ -n "$st" ]; then
                name=${nf##*/}; name=${name%.md}
                want=$(printf '%s\n' "$5" | awk -v q="$q" -v n="$name" 'NR > 1 && NF == 3 && $1 == q && $2 == n { print $3; exit }')
                if [ -n "$want" ]; then
                    if ! go_verdict_snapshot "$nf"; then
                        printf 'cannot read the verdict %s whole, so whether the GO supersedes it cannot be told\n' "$nf"
                        return 2
                    fi
                    ksnap=$GO_VERDICT_SNAP
                    ksha=$(printf '%s' "$ksnap" | go_record_sha256) || { printf 'cannot hash the verdict %s, so whether the GO supersedes it cannot be told\n' "$nf"; return 2; }
                    if [ "$ksha" = "$want" ]; then
                        kc=$(printf '%s' "$ksnap" | go_nogo_cause "$6" "$q" "$name")
                        kt=$(printf '%s' "$ksnap" | go_written_at /dev/stdin) || { printf 'cannot read the stamp of the verdict %s\n' "$nf"; return 2; }
                        if [ "$kc" = authority ]; then
                            kc=defect
                            while IFS= read -r kr; do
                                [ -n "$kr" ] || continue
                                if go_ruling_held "${1%/*}/specs/decisions/rulings-in-force.jsonl" "$kr"; then kc=authority; break; fi
                            done <<< "$(printf '%s\n' "$5" | awk 'NR > 1 && NF == 2 && $1 == "ruling" { print $2 }')"
                        fi
                        case "$kc" in
                            ci|outside-code|authority)
                                if [ -n "$kt" ] && [[ $st > $kt ]]; then
                                    sup="${sup}superseded $q $name $nh $st"$'\n'
                                    continue
                                fi ;;
                        esac
                    fi
                fi
            fi
            grc=0
            if [ "$nh" != "$4" ]; then
                (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
                 git -C "$3" merge-base --is-ancestor "$4" "$nh" 2>/dev/null) || grc=$?
            fi
            case "$grc" in
                0) printf 'verdict %s holds a NO-GO for head %s of PR %s, at or after the judged head %s: a GO does not carry past it\n' "$q" "${nh:0:8}" "$2" "${4:0:8}"
                   return 1 ;;
                1) ;;
                *) printf 'cannot tell whether the NO-GO of %s for head %s comes after %s (git exit %s in %s)\n' "$q" "${nh:0:8}" "${4:0:8}" "$grc" "$3"
                   return 2 ;;
            esac
        done <<< "$recs"
    done <<< "$qids"
    [ -z "$sup" ] || printf '%s' "$sup"
}

# go_noop_carry <verdicts-dir> <qid> <pr> <anchor> <head> <go-root> <scope-anchor> [<owner/name>]
#   rc 0 when <qid>'s GO at <head> may carry: go_noop_chain walks cleanly,
#   go_nogo_after (git asked in <anchor>, with go_supersede_of's set) is clear at
#   every head of the chain, and the root holds a real GO — a record of <qid> whose
#   verdict line is `**GO** for head `<root>`` with no `delta: no-op` line — that
#   go_trust_verdict <go-root> <qid> <root> <scope-anchor> <pr> [<owner/name>]
#   accepts; it then prints go_nogo_after's `superseded` lines. rc 1 with the
#   reason on stdout; rc 2 on a read failure.
#   <scope-anchor> names the repo whose verdict bucket go_trust_verdict reads;
#   <anchor> is the checkout holding the PR's commits (they differ for go.sh
#   run from an adopted repo's checkout).
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_noop_carry() (
    local chain line why rc root="" rf rl drc real=0 cr=$'\r' cscope sset sup="" judged name hdr carry_repo expected lib origin dc
    local -a root_files=()
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 2
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || return 2
    if [ -z "$4" ] || ! git_clean -C "$4" rev-parse --show-toplevel >/dev/null 2>&1 || ! git_clean -C "$4" cat-file -e "$5^{commit}" 2>/dev/null; then
        printf 'the derivative carry has no authoritative checkout for this head\n'
        return 2
    fi
    if [ -n "${8:-}" ]; then
        origin=$(git_clean -C "$4" remote get-url origin 2>/dev/null) || return 2
        carry_repo=$(printf '%s' "$origin" | sed -E 's#^(https?://[^/]+/|git@[^:]+:)##; s#\.git/?$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')
        expected=$(printf '%s' "$8" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        if [ "$carry_repo" != "$expected" ]; then
            printf 'the derivative carry checkout does not match the repo scope\n'
            return 2
        fi
    fi
    chain=$(go_noop_chain "$1" "$2" "$5") || { printf '%s\n' "$chain"; return 2; }
    cscope=$(go_verdict_scope "$7" "${8:-}") || return 2
    [ "$1" = "$6/$cscope/verdicts" ] || { printf 'the derivative carry verdict scope does not match\n'; return 2; }
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        root=${line%% *}
        judged=${line#* }
        if [ "$judged" != - ]; then
            name="delta-noop-$root"
            if ! go_verdict_snapshot "$1/$2/$name.md" || ! go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$cscope" "$2" "$name"; then
                printf 'the derivative hop %s has no valid mac\n' "$root"
                return 2
            fi
            hdr=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || return 2
            rl=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) || return 2
            case "$rl" in '**GO** for head `'"$root"'`'|'**GO** for head `'"$root"'`.') ;; *) printf 'the derivative hop has a mismatched head\n'; return 2 ;; esac
            if [ "$(sed -n '/^pr:/p' <<< "$hdr")" != "pr: $3" ] || [ "$(sed -n '/^repo:/p' <<< "$hdr")" != "${8:+repo: $8}" ] \
                || [ "$(sed -n '/^delta:/p' <<< "$hdr")" != 'delta: no-op' ] || [ "$(sed -n '/^delta-judged:/p' <<< "$hdr")" != "delta-judged: $judged" ] \
                || [ "$(sed -n '/^delta-class:/p' <<< "$hdr")" != 'delta-class: none' ]; then
                printf 'the derivative hop %s has mismatched scope or delta evidence\n' "$root"
                return 2
            fi
        fi
        sset=""
        if [ -n "$cscope" ]; then
            sset=$(go_supersede_of "$1/$2" "$root" "$cscope" "$3") || { printf '%s\n' "$sset"; return 2; }
        fi
        rc=0; why=$(go_nogo_after "$1" "$3" "$4" "$root" "$sset" "$cscope") || rc=$?
        [ "$rc" -eq 0 ] || { printf '%s\n' "$why"; return "$rc"; }
        [ -z "$why" ] || sup="$sup$why"$'\n'
    done <<< "$chain"
    for rf in "$1/$2"/*.md; do
        [ -e "$rf" ] || continue
        if ! rl=$(go_verdict_line "$rf"); then
            printf 'cannot read the verdict %s\n' "$rf"
            return 2
        fi
        case "$rl" in '**GO** for head `'"$root"'`'|'**GO** for head `'"$root"'`.') ;; *) continue ;; esac
        drc=0; grep -qxE "delta: no-op${cr}?" "$rf" 2>/dev/null || drc=$?
        case "$drc" in
            0) ;;
            1) real=1; root_files+=(--verdict-file "$rf") ;;
            *) printf 'cannot read the verdict %s\n' "$rf"; return 2 ;;
        esac
    done
    if [ "$real" -ne 1 ]; then
        printf 'the GO of %s at %s rests on %s, where %s holds no real (judged, not no-op) GO\n' "$2" "${5:0:8}" "${root:0:8}" "$2"
        return 1
    fi
    if ! go_trust_verdict "$6" "$2" "$root" "$7" "$3" "${8:-}" >/dev/null; then
        printf 'the GO of %s at %s rests on %s, where the verdicts of %s do not hold a valid GO\n' "$2" "${5:0:8}" "${root:0:8}" "$2"
        return 1
    fi
    while IFS=' ' read -r rf judged; do
        [ -n "$rf" ] && [ "$judged" != - ] || continue
        if ! git_clean -C "$4" merge-base --is-ancestor "$judged" "$rf" 2>/dev/null; then
            printf 'the derivative hop %s is not descended from its judged head\n' "$rf"
            return 1
        fi
        dc=$(cd "$4" && bash "$lib/../handover/chief-kit/delta-class.sh" "${root_files[@]}" "$root" "$rf" 2>/dev/null) || dc=trust
        if [ "$dc" != none ]; then
            printf 'the derivative delta from %s to %s classifies %s, not none\n' "$root" "$rf" "$dc"
            return 1
        fi
    done <<< "$chain"
    [ -z "$sup" ] || printf '%s' "$sup"
)

# trust_path_check <nwo> <pr-num> <head-sha> <default-branch> <anchor> —
# Does PR <pr-num> touch a CI trust path? Moved out of
# merge-on-green.sh so block-unresolved-cr-merge.sh asks the
# exact same question: a direct `gh pr merge` used to pass a trust-path PR on
# an ordinary GO. Every fail-closed case below is merge-on-green's, unchanged.
#   - The list comes from the DEFAULT branch through the API, never the PR head,
#     a worktree or a local ref (all branch-controlled), so a PR editing it is
#     judged by the list it would replace. Unreadable, empty or invalid →
#     refuse. A 404 refuses unless the anchor's origin URL positively names a
#     different github.com repo, where it means the gate is not adopted there;
#     an unresolvable identity refuses.
#   - The file list is the REST listing, paginated (renames' old names
#     included), and must account for every one of the PR's changed_files (the
#     endpoint stops at 3000), with the PR head re-read on both sides of it
#     equal to <head-sha>.
#   - On a match, <anchor> must contain origin's HEAD: a stale anchor runs a
#     stale gate.
# local-git: when <pr-num> is a br-<branch> change id, <nwo> is
#     the repo id local:<git-common-dir> (forge_repo_id) and no API is asked. The
#     list is `git show <default-branch>:scripts/ci/ci-trust-paths.txt` and the
#     files are `git diff --no-renames --name-only <default-branch>...<head-sha>`
#     (a rename lists both names), both read from that repo's refs. A missing
#     list is `not-adopted` only in a repo other than the anchor's own; in the
#     anchor's repo it refuses. On a match the anchor must contain the default
#     branch's tip (its own repo) or origin's HEAD (another repo). The github
#     body below is untouched.
# Core list: <anchor>/scripts/ci/ci-trust-paths-core.txt, read from the anchor,
#     never the PR's repo. In an adopted repo (see adopted() below) the list may add to the core
#     but never shrink it: a changed file matching a core line the list lacks
#     refuses `list core-missing <pattern>`, and a missing list refuses instead
#     of `not-adopted`. A list holding every core line is already the union.
trust_path_check() (
    tp_nwo=$1 tp_pr=$2 tp_sha=$3 tp_branch=$4 anchor=$5 gh_bin=${GH:-gh}
    # Scrub: `git -C "$anchor"` below must read the anchor, not an
    # inherited GIT_DIR. Subshell body, so the caller's env is untouched.
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    refuse() { printf '%s %s\n' "$1" "$2"; exit 2; }
    # other_repo — rc 0 only when the anchor's origin POSITIVELY names a
    # github.com repo other than $tp_nwo. An unreadable origin, an SSH host alias
    # or any non-github.com URL cannot prove the PR is on another repo, so it
    # is not "other" and a 404 refuses (fail closed). So can a non-canonical
    # $tp_nwo (a `github.com/o/r` spelling that itself 404s): only a bare
    # owner/name is ever compared.
    other_repo() {
        local url
        case "$tp_nwo" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
        url=$(git -C "$anchor" config --get remote.origin.url 2>/dev/null) || return 1
        url=${url%/}; url=${url%.git}
        case "$url" in
            https://github.com/*) url=${url#https://github.com/} ;;
            ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
            git@github.com:*) url=${url#git@github.com:} ;;
            *) return 1 ;;
        esac
        case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
        [ "$(printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$tp_nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
    }
    core="$anchor/scripts/ci/ci-trust-paths-core.txt"
    settings_adopted() {
        local v names pat='scripts/hooks/[A-Za-z0-9._-]+[.]sh'
        names=$(bash "$anchor/scripts/lib/wire-pretooluse-hooks.sh" --print-hook-set 2>/dev/null \
            | jq -r '[.[] | .name, .aliases[]] | join("|")' 2>/dev/null) || names=
        [ -n "$names" ] && pat="scripts/hooks/($names)[.]sh"
        v=$(printf '%s' "$1" | jq -r --arg pat "$pat" '
            if (.env.HIMMEL_REPO // "") != "" then "yes"
            elif [(.hooks.PreToolUse? // empty) | .. | .command? | strings] | any(test($pat)) then "yes"
            else "no" end' 2>/dev/null) || v=
        case "$v" in
            yes) return 0 ;;
            no) return 1 ;;
            *) refuse list "cannot parse .claude/settings.json on $tp_branch" ;;
        esac
    }
    adopted() {
        local s r=0 allow="$anchor/scripts/guardrails/himmel-adopted.json"
        if [ -e "$allow" ]; then
            jq -e 'type == "array"' "$allow" >/dev/null 2>&1 || refuse list "cannot parse scripts/guardrails/himmel-adopted.json in $anchor"
            jq -e --arg n "$tp_nwo" \
                'any(.[]; ((.nwo? // "") | ascii_downcase) == ($n | ascii_downcase))' "$allow" >/dev/null 2>&1 && return 0
        fi
        case "$tp_pr" in
            br-*)
                lg_git cat-file -e "$lg_base:.claude/settings.json" 2>/dev/null || return 1
                s=$(lg_git show "$lg_base:.claude/settings.json" 2>/dev/null) \
                    || refuse list "cannot read .claude/settings.json from $tp_branch in $lg_dir" ;;
            *)
                s=$("$gh_bin" api "repos/$tp_nwo/contents/.claude/settings.json?ref=$tp_branch" \
                    -H 'Accept: application/vnd.github.raw' 2>&1) || r=$?
                if [ "$r" -ne 0 ]; then
                    case "$s" in *"HTTP 404"*) return 1 ;; esac
                    refuse list "cannot read .claude/settings.json from $tp_nwo@$tp_branch (gh exit $r)"
                fi ;;
        esac
        settings_adopted "$s"
    }
    # core_check <changed files, one per line> — with no list hit, a file
    # matching a core line the list lacks refuses in an adopted repo.
    core_check() {
        local pats p
        [ -e "$core" ] || return 0
        pats=$(tr -d '\r' < "$core" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -Ev '^(#|$)') \
            || refuse list "cannot read the core list $core"
        while IFS= read -r p; do
            grep -qxF -e "$p" "$tmp" && continue
            grep -qE -e "$p" <<< "$1"
            case $? in
                0) adopted && refuse list "core-missing $p"; return 0 ;;
                1) ;;
                *) refuse list "the core list $core has an invalid pattern" ;;
            esac
        done <<EOF
$pats
EOF
    }
    tmp=$(mktemp "${TMPDIR:-/tmp}/mog-trust.XXXXXX") || refuse tmp "cannot create a temp file"
    trap 'rm -f "$tmp"' EXIT
    case "$tp_pr" in
        br-*)
            unset GIT_CEILING_DIRECTORIES
            case "$tp_nwo" in
                local:/*) lg_dir=$(cd "${tp_nwo#local:}" 2>/dev/null && pwd -P) || lg_dir="" ;;
                *) lg_dir="" ;;
            esac
            [ -n "$lg_dir" ] || refuse list "change $tp_pr needs the repo id local:<git-common-dir>, got '$tp_nwo'"
            lg_git() { git --git-dir="$lg_dir" "$@"; }
            lg_anchor=$(git -C "$anchor" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || lg_anchor=""
            [ -n "$lg_anchor" ] && lg_anchor=$(cd "$lg_anchor" 2>/dev/null && pwd -P) || lg_anchor=""
            lg_base=$(lg_git rev-parse --verify --quiet "refs/heads/$tp_branch^{commit}" 2>/dev/null) \
                || refuse list "cannot read branch $tp_branch in $lg_dir"
            if ! lg_git cat-file -e "$lg_base:scripts/ci/ci-trust-paths.txt" 2>/dev/null; then
                # Only a repo positively other than the anchor's is "not adopted";
                # an unresolvable anchor is not proof, so it refuses (fail closed).
                if [ -n "$lg_anchor" ] && [ "$lg_anchor" != "$lg_dir" ]; then
                    adopted \
                        && refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_branch in $lg_dir, an adopted repo (listed in himmel-adopted.json, or its .claude/settings.json wires the himmel chain or sets env.HIMMEL_REPO)"
                    printf 'not-adopted\n'
                    exit 0
                fi
                refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_branch in $lg_dir, the anchor's own repo"
            fi
            raw=$(lg_git show "$lg_base:scripts/ci/ci-trust-paths.txt" 2>/dev/null) \
                || refuse list "cannot read scripts/ci/ci-trust-paths.txt from $tp_branch in $lg_dir"
            printf '%s\n' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
                | grep -Ev '^(#|$)' > "$tmp"
            [ -s "$tmp" ] || refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has no patterns"
            grep -E -f "$tmp" </dev/null >/dev/null 2>&1
            [ "$?" -eq 2 ] && refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has an invalid pattern"
            [ "$(lg_git rev-parse --verify --quiet "$tp_sha^{commit}" 2>/dev/null)" = "$tp_sha" ] \
                || refuse files "change $tp_pr's head $tp_sha is not a commit in $lg_dir"
            # -z and core.quotePath=false: git's default output quotes and
            # escapes a non-ASCII or control-character path, which an anchored
            # pattern would then miss. A newline inside a path is mapped to
            # \001 before the NULs become line ends, and such a path refuses:
            # split at the newline, each half could miss an anchored pattern.
            files=$(lg_git -c core.quotePath=false diff --no-renames --name-only -z "$lg_base...$tp_sha" 2>/dev/null \
                | tr '\n\000' '\001\n'; exit "${PIPESTATUS[0]}") \
                || refuse files "cannot list change $tp_pr's changed files"
            case "$files" in
                *$'\001'*) refuse files "change $tp_pr has a changed path holding a newline or \\001" ;;
            esac
            hit=$(printf '%s\n' "$files" | grep -v '^$' | grep -E -f "$tmp" | head -n 1)
            if [ -z "$hit" ]; then
                core_check "$files"
                printf 'none\n'
                exit 0
            fi
            if [ "$lg_anchor" = "$lg_dir" ]; then
                tip=$lg_base
            else
                tip=$(GIT_TERMINAL_PROMPT=0 git -C "$anchor" ls-remote origin HEAD 2>/dev/null | awk 'NR==1{print $1}')
            fi
            if [ -z "$tip" ] || ! git -C "$anchor" merge-base --is-ancestor "$tip" HEAD 2>/dev/null; then
                refuse anchor "change $tp_pr touches trust path $hit and the anchor $anchor is behind $tp_branch (or origin is unreadable) — update the primary checkout, then re-run"
            fi
            printf 'hit %s\n' "$hit"
            exit 0 ;;
    esac
    rc=0
    raw=$("$gh_bin" api "repos/$tp_nwo/contents/scripts/ci/ci-trust-paths.txt?ref=$tp_branch" \
        -H 'Accept: application/vnd.github.raw' 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        case "$raw" in
            *"HTTP 404"*)
                other_repo || refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_nwo@$tp_branch, and the harness anchor's origin does not prove it is another repo"
                adopted \
                    && refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_nwo@$tp_branch, an adopted repo (listed in himmel-adopted.json, or its .claude/settings.json wires the himmel chain or sets env.HIMMEL_REPO)"
                printf 'not-adopted\n'
                exit 0 ;;
            *) refuse list "cannot read scripts/ci/ci-trust-paths.txt from $tp_nwo@$tp_branch (gh exit $rc)" ;;
        esac
    fi
    # Strip \r and surrounding blanks first: a pattern carrying either matches
    # no path, and an unmatched pattern fails open.
    printf '%s\n' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
        | grep -Ev '^(#|$)' > "$tmp"
    [ -s "$tmp" ] || refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has no patterns"
    grep -E -f "$tmp" </dev/null >/dev/null 2>&1
    [ "$?" -eq 2 ] && refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has an invalid pattern"
    pr_jq='"\(.head.sha)|\(.changed_files)"'
    meta=$("$gh_bin" api "repos/$tp_nwo/pulls/$tp_pr" --jq "$pr_jq" 2>/dev/null) \
        || refuse files "cannot read PR #$tp_pr's head and changed-file count"
    [ "${meta%%|*}" = "$tp_sha" ] || refuse files "PR #$tp_pr's head is ${meta%%|*}, not the certified $tp_sha"
    count=${meta#*|}
    case "$count" in ''|*[!0-9]*) refuse files "PR #$tp_pr's changed-file count is unreadable" ;; esac
    files=$("$gh_bin" api "repos/$tp_nwo/pulls/$tp_pr/files" --paginate \
        --jq '.[] | [.filename, (.previous_filename // "")] | @tsv' 2>/dev/null) \
        || refuse files "cannot list PR #$tp_pr's changed files"
    listed=0; rows=0
    # A type change (a file turned into a symlink) is two rows with one filename.
    if [ -n "$files" ]; then
        rows=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
        listed=$(printf '%s\n' "$files" | cut -f1 | LC_ALL=C sort -u | wc -l | tr -d ' ')
    fi
    # At the cap the dropped tail rows may repeat kept names, so the unique count proves nothing.
    [ "$rows" -lt 3000 ] \
        || refuse files "PR #$tp_pr's files listing reached its 3000-row cap, so it may be truncated"
    [ "$listed" -eq "$count" ] \
        || refuse files "listed $listed of PR #$tp_pr's $count changed files (the listing stops at 3000)"
    meta=$("$gh_bin" api "repos/$tp_nwo/pulls/$tp_pr" --jq "$pr_jq" 2>/dev/null) || meta=""
    [ "${meta%%|*}" = "$tp_sha" ] || refuse files "PR #$tp_pr's head moved while its files were listed"
    hit=$(printf '%s\n' "$files" | tr '\t' '\n' | grep -v '^$' | grep -E -f "$tmp" | head -n 1)
    if [ -z "$hit" ]; then
        core_check "$(printf '%s\n' "$files" | tr '\t' '\n')"
        printf 'none\n'
        exit 0
    fi
    tip=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        GIT_TERMINAL_PROMPT=0 git -C "$anchor" ls-remote origin HEAD 2>/dev/null | awk 'NR==1{print $1}')
    if [ -z "$tip" ] || ! (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
            git -C "$anchor" merge-base --is-ancestor "$tip" HEAD 2>/dev/null); then
        refuse anchor "PR #$tp_pr touches trust path $hit and the anchor $anchor is behind origin (or origin is unreadable) — pull the primary checkout, then re-run"
    fi
    printf 'hit %s\n' "$hit"
)

# --- GO authentication ------------------------------

# go_key_file — path of the chief's GO signing key.
go_key_file() {
    printf '%s/.config/himmel/go-hmac.key\n' "${HOME:-}"
}

go_key_ensure() {
    local key kdir tmp
    [ -n "${HOME:-}" ] || { echo "go_key_ensure: HOME is unset - cannot locate the GO key" >&2; return 1; }
    key=$(go_key_file)
    if [ ! -e "$key" ]; then
        command -v openssl >/dev/null 2>&1 || { echo "go_key_ensure: openssl is required to mint the GO key" >&2; return 1; }
        kdir=$(dirname "$key")
        ( umask 077 && mkdir -p "$kdir" ) 2>/dev/null || true
        tmp=$(umask 077 && mktemp "$kdir/.go-hmac.XXXXXX" 2>/dev/null) || tmp=""
        if [ -n "$tmp" ]; then
            ( umask 077; openssl rand -hex 32 > "$tmp" ) 2>/dev/null || true
            if grep -qxE '[0-9a-f]{64}' "$tmp" 2>/dev/null; then
                # prim-ok: mv -n never clobbers a key another process minted first; atomic_write would replace it
                mv -n "$tmp" "$key" 2>/dev/null || true
            fi
            rm -f "$tmp" 2>/dev/null || true
        fi
    fi
    grep -qxE '[0-9a-f]{64}' "$key" 2>/dev/null \
        || { echo "go_key_ensure: no valid GO key at $key (absent, or not 64 lowercase hex chars)" >&2; return 1; }
}

# go_mac <pr-num> <head-sha> <nwo> — HMAC-SHA256(key,
# "himmel-go-v2|<nwo>|<pr>|<sha>") as 64 lowercase hex on stdout. rc 1 (nothing
# printed) when HOME is unset, <nwo> is empty (a mac with no repo
# bound would validate against any repo — fail closed instead), the key is
# missing/unreadable/not 64 hex, or openssl is absent. The key is read with the
# `read` builtin and reaches openssl on stdin only — never argv, where any
# user's `ps` could see it. HMAC is built by hand (RFC 2104) because openssl's
# own HMAC takes its key on argv. The v1→v2 domain-tag bump means a GO minted
# before the repo-bound tag fails this verification by construction — it must be
# re-minted once. an optional 4th arg <trust-id> switches to the
# separate domain tag "himmel-go-trust-v1|<nwo>|<pr>|<sha>|<trust-id>", so a
# trust-reviewed mac never verifies as an ordinary one, nor the reverse.
go_mac() {
    local nwo="$3"
    [ -n "$nwo" ] || return 1
    # A local-git change id (br-<branch>) signs under its own domain
    # tags, so no br-* GO verifies as a numeric PR's, nor the reverse; <nwo> is
    # then the repo id forge_repo_id prints (local:<git-common-dir>).
    case "$1" in
        br-*)
            if [ -n "${4:-}" ]; then
                go_msg_mac himmel-go-br-trust-v1 "$nwo|$1|$2|$4"
            else
                go_msg_mac himmel-go-br-v1 "$nwo|$1|$2"
            fi
            return ;;
    esac
    if [ -n "${4:-}" ]; then
        go_msg_mac himmel-go-trust-v1 "$nwo|$1|$2|$4"
    else
        go_msg_mac himmel-go-v2 "$nwo|$1|$2"
    fi
}

# go_msg_mac <domain> <msg>: HMAC-SHA256(key, "<domain>|<msg>") as
# 64 lowercase hex on stdout, the body go_mac signs with. The domain tag keeps
# every use apart: himmel-go-v2 / himmel-go-trust-v1 are go_mac's, and
# himmel-verdict-v1 signs a write-verdict.sh record, so a verdict mac is never
# valid as a GO mac or the reverse. rc 1 (nothing printed) on an empty domain or
# message, no HOME, or the key missing/unreadable/not 64 hex, or no openssl.
go_msg_mac() {
    local key="" kfile i b hx ipad="" opad="" inner="" msg
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    msg="$1|$2"
    [ -n "${HOME:-}" ] || return 1
    kfile=$(go_key_file)
    [ -f "$kfile" ] && [ -r "$kfile" ] || return 1
    IFS= read -r key < "$kfile" || [ -n "$key" ] || return 1
    case "$key" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#key}" -eq 64 ] || return 1
    command -v openssl >/dev/null 2>&1 || return 1
    # Zero-pad the 32-byte key to SHA-256's 64-byte block, then XOR each byte
    # with the inner (0x36) and outer (0x5c) pads, as printf \x escapes.
    key="${key}$(printf '%064d' 0)"
    i=0
    while [ "$i" -lt 128 ]; do
        b=$((16#${key:$i:2}))
        printf -v hx '\\x%02x' $((b ^ 0x36)); ipad="$ipad$hx"
        printf -v hx '\\x%02x' $((b ^ 0x5c)); opad="$opad$hx"
        i=$((i + 2))
    done
    # shellcheck disable=SC2059  # the format IS the \x-escaped pad bytes
    inner=$({ printf "$ipad"; printf '%s' "$msg"; } \
        | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n')
    [ "${#inner}" -eq 64 ] || return 1
    inner=$(printf '%s' "$inner" | sed 's/../\\x&/g')
    # shellcheck disable=SC2059  # as above: \x-escaped digest bytes
    inner=$({ printf "$opad"; printf "$inner"; } \
        | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n')
    [ "${#inner}" -eq 64 ] || return 1
    printf '%s\n' "$inner"
}

# --- verdict records are signed with the GO key ------------------
# write-verdict.sh ends every record with `mac: <64 hex>`: go_msg_mac under the
# himmel-verdict-v1 domain over "<user>/<bucket>|<qid>|<name>|<sha256 of every
# byte above the mac line>". The record's own path (scope, qid, name) is in the
# message, so a record copied to another qid, name or repo bucket fails, and the
# body hash covers the verdict, head, pr, branch, class, layer-decision and every
# evidence byte. Consumers (review-round.sh's scope and NO-GO paths,
# go_trust_verdict) verify with go_verdict_mac_ok; a record without a valid mac
# buys nothing.

# _go_sha256 — sha256 of stdin as 64 lowercase hex.
_go_sha256() {
    local h
    h=$({ sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || openssl dgst -sha256 -r 2>/dev/null; } | awk '{print $1}') || return 1
    case "$h" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#h}" -eq 64 ] || return 1
    printf '%s\n' "$h"
}

# go_verdict_mac <scope> <qid> <name> — the mac for the record body on stdin.
go_verdict_mac() {
    local hash
    hash=$(_go_sha256) || return 1
    go_msg_mac himmel-verdict-v1 "$1|$2|$3|$hash"
}

# go_verdict_mac_ok <file> <scope> <qid> <name> — rc 0 iff the file's last line is
# `mac: <64 hex>` and equals the mac of every line above it.
go_verdict_mac_ok() {
    go_verdict_snapshot "$1" || return 1
    go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$2" "$3" "$4"
}

# go_verdict_snapshot <file>: read the record's bytes ONCE into
# GO_VERDICT_SNAP (a trailing sentinel keeps the final newline). A caller
# verifies the mac and parses its fields from this one copy, so a rewrite
# between the two reads cannot make a verified mac vouch for different bytes.
# Returns non-zero when the file is unreadable, empty or holds a NUL byte. That
# is a failure, not "no record": a trust consumer treats it as a veto (a record
# it cannot read whole may be a NO-GO), and only a caller that is itself
# building a refusal may treat it as a bad record.
go_verdict_snapshot() {
    local tmp size kept
    GO_VERDICT_SNAP=""
    tmp=$(mktemp "${TMPDIR:-/tmp}/go-verdict-snap.XXXXXX") || return 1
    # One read of the shared file into a private copy. A NUL byte would vanish
    # in the shell variable and leave a mac valid over different bytes, so a
    # record holding one is refused.
    if cat "$1" > "$tmp" 2>/dev/null; then
        size=$(wc -c < "$tmp" | tr -d ' ')
        kept=$(tr -d '\000' < "$tmp" | wc -c | tr -d ' ')
        if [ "$size" = "$kept" ]; then
            GO_VERDICT_SNAP=$(cat "$tmp"; printf x)
            GO_VERDICT_SNAP=${GO_VERDICT_SNAP%x}
        fi
    fi
    rm -f "$tmp"
    [ -n "$GO_VERDICT_SNAP" ]
}

# go_verdict_mac_ok_text <snapshot> <scope> <qid> <name> — go_verdict_mac_ok over
# bytes already read.
go_verdict_mac_ok_text() {
    local got want
    got=$(printf '%s' "$1" | tail -n 1 | tr -d '\r')
    case "$got" in 'mac: '*) got=${got#mac: } ;; *) return 1 ;; esac
    case "$got" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#got}" -eq 64 ] || return 1
    want=$(printf '%s' "$1" | sed '$d' | go_verdict_mac "$2" "$3" "$4") || return 1
    [ -n "$want" ] && [ "$got" = "$want" ]
}

# row 1: one root for the GO writer and the gate --------------
# go.sh and merge-on-green.sh run in different processes (the chief, the
# worker) whose HANDOVER_DIR can disagree: a chief armed with a clean env had
# none, fell back to the harness repo's inline handovers/ stub, and wrote an
# rc=0 GO the worker's gate (reading the .env-configured root) never saw. Both
# sides resolve through go_resolve_root so an env that is empty OR names the
# harness repo's own stub yields the root the anchor's .env configures.

# _go_in_harness <path> <anchor> — rc 0 iff <path> lies inside the anchor's
# own git repository (any worktree of it): the harness's inline stub.
# An inherited GIT_DIR/GIT_WORK_TREE/GIT_COMMON_DIR/GIT_INDEX_FILE
# overrides `-C`, so a caller's env — not the path we were given — would pick
# the repo rev-parse answers about, which is exactly the GO root this
# function decides. GIT_CEILING_DIRECTORIES joins the
# scrub too — exporting it at the repo's top directory stops `-C` from
# discovering ANY repo above it, flipping this rc 0 -> 1 (reproduced: the
# split-root shape). unset scrubs each call's own subshell only,
# so a sourcing caller's env is never mutated.
_go_in_harness() {
    local a b
    a=$(
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
    ) || return 1
    b=$(
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
    ) || return 1
    [ -n "$a" ] && [ "$a" = "$b" ]
}

# go_resolve_root <anchor> — print the GO root, rc 0; rc 2 when unresolvable.
# Requires handover_root (scripts/lib/handover-path.sh) already in scope.
#   1. a live HANDOVER_DIR outside the harness repo  → it (explicit, unchanged)
#   2. else the anchor's .env HANDOVER_DIR           → it (must be a directory;
#      a configured root that is gone fails rc 2 — never a stub fallback)
#   3. else handover_root as before (Mode A: the inline default is the root)
go_resolve_root() {
    local anchor="$1" live="${HANDOVER_DIR:-}" cfg=""
    if [ -n "$live" ] && ! _go_in_harness "$live" "$anchor"; then
        handover_root
        return
    fi
    cfg=$(
        unset HANDOVER_DIR
        # shellcheck source=scripts/lib/load-dotenv.sh
        # shellcheck disable=SC1091
        . "$anchor/scripts/lib/load-dotenv.sh" >/dev/null 2>&1 || exit 0
        load_dotenv --root "$(_load_dotenv_primary_for "$anchor" 2>/dev/null)" HANDOVER_DIR >/dev/null 2>&1
        printf '%s' "${HANDOVER_DIR:-}"
    )
    if [ -n "$cfg" ]; then
        ( HANDOVER_DIR="$cfg"; handover_root )
        return
    fi
    handover_root
}

# --- the READY / MERGED line grammar, one owner -----------------
# parse_ready_line <line> — the one parser of a worker's READY and MERGED lines;
# fleet.mjs's parseReadyLine mirrors it, and scripts/lib/fixtures/ready-lines.tsv
# pins the two to the same answers. Accepted, with an optional `- ` bullet and
# `HH:MM ` stamp in front:
#     READY  #?<change-id> <sha 7-40 hex> ...
#     MERGED #?<change-id> ...
# <change-id> is a PR number of 2+ digits or br-[a-z0-9._-]+. In READY the id
# ends at a blank and the sha at a character outside [A-Za-z0-9_-] (or the
# line's end); in MERGED the id may be followed by full stops, then such a
# character. Trailing dots are dropped from the id (`MERGED br-feat-x.` is
# br-feat-x): a git branch never ends in a dot, and regex engines split a run
# of dots between the id and what follows differently. Every other part of a
# match is unique, so the shell and node answers agree.
# rc 0 prints `<READY|MERGED><TAB><id without #><TAB><sha, empty for MERGED>`;
# rc 1 (nothing printed) when the line is neither. Pure, bash 3.2-safe.
parse_ready_line() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C
    local line="${1%$'\r'}" pre id end kind="" cid="" sha=""
    pre='^(- )?([0-9]{1,2}:[0-9]{2}[[:blank:]]+)?'
    id='#?([0-9]{2,}|br-[a-z0-9._-]+)'
    end='([^A-Za-z0-9_-]|$)'
    if [[ $line =~ ${pre}READY[[:blank:]]+${id}[[:blank:]]+([0-9a-f]{7,40})${end} ]]; then
        kind=READY; cid=${BASH_REMATCH[3]}; sha=${BASH_REMATCH[4]}
    elif [[ $line =~ ${pre}MERGED[[:blank:]]+${id}\.*([^A-Za-z0-9._-]|$) ]]; then
        kind=MERGED; cid=${BASH_REMATCH[3]}
    else
        return 1
    fi
    while [ "${cid%.}" != "$cid" ]; do cid=${cid%.}; done
    [ "$cid" != br- ] || return 1
    printf '%s\t%s\t%s\n' "$kind" "$cid" "$sha"
}

# --- himmel adapters: the forks the chief may merge ----------------------
# _go_harness_ref <anchor>. rc 0 prints `<nwo> <default branch>` of the harness
# repo the anchor's origin remote names (never gh's default-repo setting); rc 1
# when either cannot be read. gh is ${GH:-gh}. Read-only.
_go_harness_ref() {
    local LC_ALL=C
    local url nwo dbranch=""
    url=$(git -C "$1" remote get-url origin 2>/dev/null) || url=""
    nwo=$(printf '%s' "$url" | sed -nE 's#^(https?://([^/@]+@)?[^/]+/|ssh://([^/@]+@)?[^/]+/|[^/@:]+@[^/:]+:)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$#\4#p')
    nwo=${nwo%.git}
    case "$nwo" in
        ''|*[!A-Za-z0-9._/-]*|*/*/*) return 1 ;;
    esac
    dbranch=$("${GH:-gh}" repo view "$nwo" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null) || dbranch=""
    case "$dbranch" in ''|*[[:space:]]*) return 1 ;; esac
    printf '%s %s\n' "$nwo" "$dbranch"
}

# go_adapter_entry <anchor> <target-nwo>. rc 0 prints the one branch a chief
# merge into <target-nwo> may land on (pin_branch when set, else himmel_branch);
# rc 2 prints the reason. The allowlist scripts/guardrails/himmel-adapters.json is read from the
# DEFAULT branch of the harness repo the anchor's origin remote names (never gh's
# default-repo setting), through the
# API - never a worktree, a PR head or a local ref - so a worker cannot widen it by
# editing its own copy. An entry counts only with merge_allowed true; a repo
# listed twice, an unreadable file or an unreadable branch name refuses. gh is
# ${GH:-gh}. Read-only.
go_adapter_entry() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C
    local anchor="$1" target="$2" gh_bin=${GH:-gh} ref nwo dbranch raw br key
    case "$target" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') target="" ;;
        */*) ;;
        *) target="" ;;
    esac
    if [ -z "$target" ]; then
        printf 'the repo '"'"'%s'"'"' is not an owner/name.\n' "$2"
        return 2
    fi
    if ! ref=$(_go_harness_ref "$anchor"); then
        printf 'cannot resolve the harness repo from the origin remote of %s and its default branch, so the himmel-adapters allowlist cannot be read.\n' "$anchor"
        return 2
    fi
    nwo=${ref%% *} dbranch=${ref#* }
    if [ "$(printf '%s' "$target" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; then
        printf '%s is the harness repo itself, not a fork - its PRs go through go.sh and merge-on-green.sh.\n' "$target"
        return 2
    fi
    raw=$("$gh_bin" api "repos/$nwo/contents/scripts/guardrails/himmel-adapters.json?ref=$dbranch" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null) || raw=""
    br=$(printf '%s' "$raw" | jq -r --arg n "$target" \
        'def ok: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._/-]*\\z");[.[]? | select(.nwo == $n)] | if length == 1 and .[0].merge_allowed == true then (.[0] | if has("pin_branch") then (if (.pin_branch | ok) then "p:" + .pin_branch else "p:" end) else "h:" + ((.himmel_branch // "") | if ok then . else "" end) end) else "" end' 2>/dev/null) || br=""
    key=himmel_branch
    case "$br" in p:*) key=pin_branch ;; esac
    br=${br#[ph]:}
    case "$br" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._/-]*|*..*)
            printf '%s is not a himmel adapter with merge_allowed true (or its %s is unreadable) in scripts/guardrails/himmel-adapters.json on %s@%s - the chief merges only allowlisted forks.\n' "$target" "$key" "$nwo" "$dbranch"
            return 2 ;;
    esac
    printf '%s\n' "$br"
}

# go_adopted_entry <anchor> <target-nwo>. rc 0 prints <target-nwo>'s default
# branch, the only base an adopted repo's chief GO may land on; rc 2 prints
# the reason. The allowlist scripts/guardrails/himmel-adopted.json, an array of
# {"nwo": "<owner/name>", "merge_allowed": true}, is read as go_adapter_entry
# reads himmel-adapters.json: from the harness repo's default branch through the
# API, never a worktree, a PR head or a local ref. A missing, unreadable or
# non-array file, a repo listed twice, merge_allowed other than true, the harness
# repo itself or an unreadable default branch refuses. gh is ${GH:-gh}. Read-only.
go_adopted_entry() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C
    local anchor="$1" target="$2" gh_bin=${GH:-gh} ref nwo dbranch raw ok tbranch
    case "$target" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') target="" ;;
        */*) ;;
        *) target="" ;;
    esac
    if [ -z "$target" ]; then
        printf 'the repo '"'"'%s'"'"' is not an owner/name.\n' "$2"
        return 2
    fi
    if ! ref=$(_go_harness_ref "$anchor"); then
        printf 'cannot resolve the harness repo from the origin remote of %s and its default branch, so the himmel-adopted allowlist cannot be read.\n' "$anchor"
        return 2
    fi
    nwo=${ref%% *} dbranch=${ref#* }
    if [ "$(printf '%s' "$target" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; then
        printf '%s is the harness repo itself, not an adopted repo - its PRs go through go.sh and merge-on-green.sh.\n' "$target"
        return 2
    fi
    raw=$("$gh_bin" api "repos/$nwo/contents/scripts/guardrails/himmel-adopted.json?ref=$dbranch" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null) || raw=""
    ok=$(printf '%s' "$raw" | jq -r --arg n "$target" \
        'if type == "array" then ([.[] | select(type == "object" and .nwo == $n)] | if length == 1 and .[0].merge_allowed == true then "yes" else "" end) else "" end' 2>/dev/null) || ok=""
    if [ "$ok" != yes ]; then
        printf '%s is not an adopted repo with merge_allowed true in scripts/guardrails/himmel-adopted.json on %s@%s (missing, unreadable, not an array, or the repo is listed twice) - the chief signs only allowlisted repos.\n' "$target" "$nwo" "$dbranch"
        return 2
    fi
    tbranch=$("$gh_bin" repo view "$target" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null) || tbranch=""
    case "$tbranch" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._/-]*|*..*)
            printf 'cannot read the default branch of %s, the only base its GO may land on.\n' "$target"
            return 2 ;;
    esac
    printf '%s\n' "$tbranch"
}

# go_fork_ready <target-nwo> <pr-number>. rc 0 iff the fork PR is ready to
# merge: GitHub reports mergeStateStatus CLEAN (no conflicts, up to date, every
# check at the head passed - UNSTABLE, BLOCKED, BEHIND and the rest refuse), it
# has at least one registered check and none pending, AND it has no unresolved review thread (more than one page of threads refuses).
# rc 2 prints the reason. Fail closed on any unreadable answer. Read-only.
go_fork_ready() {
    local target="$1" pr="$2" gh_bin=${GH:-gh} view mss chk th
    view=$("$gh_bin" pr view "$pr" --repo "$target" --json mergeStateStatus,statusCheckRollup 2>/dev/null) || view=""
    mss=$(printf '%s' "$view" | jq -r '.mergeStateStatus // ""' 2>/dev/null) || mss=""
    if [ "$mss" != "CLEAN" ]; then
        printf 'it is not ready to merge: mergeStateStatus is '"'"'%s'"'"', not CLEAN (checks pending or red, conflicts, behind base or blocked).\n' "$mss"
        return 2
    fi
    # GitHub can report CLEAN on a fresh push before any workflow registered:
    # no check yet is not green. A fork with no CI at all is refused too.
    # an entry settles only as a CheckRun (status COMPLETED) or a StatusContext (state not PENDING/EXPECTED);
    # a record carrying neither field, or a non-array rollup, counts as unsettled
    chk=$(printf '%s' "$view" | jq -r '(.statusCheckRollup // []) as $r | if ($r | type) != "array" then "x x" else "\($r | length) \([$r[] | select((type == "object" and (((.status | type) == "string" and .status == "COMPLETED") or ((.state | type) == "string" and .state != "PENDING" and .state != "EXPECTED"))) | not)] | length)" end' 2>/dev/null) || chk=""
    case "$chk" in
        "0 0") printf 'it is not ready to merge: the PR has no registered check yet, so CLEAN does not prove a green build (a fork with no CI is refused).\n'; return 2 ;;
        *" 0") ;;
        *) printf 'it is not ready to merge: its checks are pending or unreadable (check count and pending count read: '"'"'%s'"'"').\n' "$chk"; return 2 ;;
    esac
    # shellcheck disable=SC2016  # a GraphQL query, not a shell expansion
    th=$("$gh_bin" api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved}}}}}' \
        -f o="${target%%/*}" -f r="${target#*/}" -F n="$pr" 2>/dev/null \
        | jq -r '.data.repository.pullRequest.reviewThreads | "\([.nodes[] | select(.isResolved | not)] | length) \(.pageInfo.hasNextPage)"' 2>/dev/null) || th=""
    if [ "$th" != "0 false" ]; then
        printf 'it is not ready to merge: unresolved review threads or an unreadable thread count (unresolved count and has-next-page read: '"'"'%s'"'"', need '"'"'0 false'"'"').\n' "$th"
        return 2
    fi
}

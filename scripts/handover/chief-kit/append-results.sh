#!/usr/bin/env bash
# scripts/handover/chief-kit/append-results.sh - put a worker's marker bullet
# at the end of a handover doc's `## Results` section, so it can never land
# mid-section. A bullet written with the Edit tool anchored on an earlier bullet
# lands ABOVE later bullets, and close-wrapped-worker.sh and tick.sh both read the
# newest `- ` line (scripts/lib/worker-tail-status.sh) as the worker's current
# status, so a misordered WRAPPED bullet is invisible to them and the wrap is
# refused. A RESUME doc has more sections after Results, so the end of the file
# is the wrong place for it too: the closer reads Results. This script always
# writes at the end of the Results section, so a worker calling it cannot repeat
# either mistake.
#
# Usage: append-results.sh <doc> <text>
#
# Writes `- HH:MM <text>` as the last line of the doc's `## Results` section (the timestamp is
# always the current wall-clock HH:MM, never taken from <text>). A RESUME doc has more sections
# after Results; the bullet goes before the next `## ` heading so close-wrapped-worker.sh, which
# reads Results, sees it. When the section runs to the end of the file (a `## Chief
# Rulings` / `## Console Rulings` section that follows Results counts as the same run: the last of
# them is the target) the bullet is a new final line. If the file
# does not already end in a newline, one is added first, so the new bullet
# is never glued onto a prior line. Refuses - doc left byte-for-byte
# unchanged - unless the file exists, is readable and writable, and
# contains a literal `## Results` heading line, matched at a word boundary
# (`## Results` followed by whitespace or end-of-line, so the real
# `## Results (newest at the bottom)` heading still matches but a lookalike
# like `## Results-old` does not), somewhere in it (a doc with no Results
# section has nowhere defined to append a Results bullet).
#
# <text> is read only from argv ($2), never stdin/a file/a
# heredoc, so it can never carry an embedded NUL byte - execve() argv
# strings are NUL-terminated C strings at the kernel level, so no NUL can
# ever cross into $2 in the first place. A NUL-refusal check here would be
# unreachable dead code; if this script ever grows a non-argv text source,
# that path needs its own NUL-refusal with a real test, this guarantee does
# not extend to it.
#
# Exit codes:
#   0  appended
#   2  usage (wrong arg count)
#   3  doc missing / unreadable / unwritable
#   4  doc has no `## Results` heading - nothing written
#   6  <text> leads with an all-caps word that is neither a status
#      marker nor a documented non-status bullet - nothing written
#   5  write failed (e.g. disk full) after the heading/newline checks passed
#   7  bucket-gitleaks.sh finds a secret in the bullet - nothing written
#   8  a PROOF / LIVE-PROOF bullet is not `<KEY> <row-id> PASS|FAIL <date> <artifact>` - nothing written
#   9  its PROOF line could not be put on the ticket - nothing written
#  10  a worker bullet holding READY-TO-SIGN lacks a field or names one twice, has a
#      relative path or a non-empty route= that is not spec or spec-review, sign-check refuses its
#      files, or its two shas are not the ones sign-check printed - nothing written.
#      The bullet carries spec= plan= spec-return= plan-return= (absolute paths with
#      no spaces) keys=<K[,K]> spec-sha= plan-sha=, and route=spec-review when that
#      signs it
#  11  sign-check gave neither answer (no Jira CLI, or a build without the verb) -
#      nothing written
#  12  a WRAPPED bullet into a worker doc whose merged PR still owes a proof: a proof row it owns that has
#      not run, holds no live wake of a kind in WAKE_KINDS and needs no outside actor, a proof owed line of its
#      body with no row, or an `owed →` phrase that names no owned row id - the BLOCKING lines and the ways
#      forward are on stderr, nothing written (proof_wake.py check)
#  13  the same gate could not read the merge state (gh, the repo, the ledger or the spool): send BLOCKED to
#      your chief - nothing written
#
# Platform guard: POSIX bash 3.2+, no GNU-only flags.
set -u

if [ "$#" -ne 2 ]; then
    echo "usage: append-results.sh <doc> <text>" >&2
    exit 2
fi
DOC="$1"
TEXT="$2"


if [ ! -f "$DOC" ] || [ ! -r "$DOC" ] || [ ! -w "$DOC" ]; then
    echo "append-results: cannot read/write doc '$DOC'" >&2
    exit 3
fi

if ! grep -Eq '^## Results([[:space:]]|$)' "$DOC"; then
    echo "append-results: '$DOC' has no '## Results' heading - refusing" >&2
    exit 4
fi

# a leading all-caps word that is not in the vocabulary is a coined
# marker (SHIPPED, MERGED): the tick would never read it, so refuse it instead of
# letting it sit invisible. CONSULT / SUCCESSION / MAIN-RED are the preface's
# documented non-status bullets and still append. the floor is 2
# chars (WIP, OK, PR are refused); every real marker is 4+ chars, and a 1-char
# lead is prose.
#
# Worker docs only: a worker doc carries its brief's "RETASK token" line. A chief doc
# (name ends -chief.md or -console.md) or a doc with no worker brief takes any bullet, since
# chief-template.md has the chief log MERGED / VERDICT / OPERATOR / free text
# through this script.
lead="${TEXT%%[!ABCDEFGHIJKLMNOPQRSTUVWXYZ-]*}"  # a bash 3.2 range follows the locale collation and takes lowercase
is_worker=0
case "${DOC##*/}" in
    *-console.md|*-chief.md) ;;
    *) grep -q 'RETASK token' "$DOC" && is_worker=1 ;;
esac
case "$is_worker:$lead" in
    1:??*)
        case "$lead" in
            LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-BANK|PARKED-USAGE|RESUMED|CONSULT|CONSULT-ANSWER|ANSWER|SUCCESSION|MAIN-RED|PARK-BANK) ;;
            *)
                echo "append-results: '$lead' is not in the marker vocabulary (LIVE FINDING RESOLVED READY BLOCKED HALTED WRAPPED PARKED-USAGE PARKED-BANK RESUMED) - refusing" >&2
                exit 6 ;;
        esac ;;
esac

sign_field() {
    local re="(^|[[:space:]])$1=([^[:space:]]+)"
    if [[ $TEXT =~ $re ]]; then printf '%s' "${BASH_REMATCH[2]}"; fi
}
sign_gate() {
    local name value spec="" plan="" r1="" r2="" keys="" spec_sha="" plan_sha="" route out rc
    local ok_re='^SIGN-CHECK OK spec-sha=([0-9a-f]{64}) plan-sha=([0-9a-f]{64}|none)$'
    for name in spec plan spec-return plan-return keys spec-sha plan-sha route; do
        if [[ " $TEXT" =~ [[:space:]]$name=.*[[:space:]]$name= ]]; then
            echo "append-results: READY-TO-SIGN names '$name=' twice, and only one can be checked - nothing written" >&2
            exit 10
        fi
    done
    for name in spec plan spec-return plan-return keys spec-sha plan-sha; do
        value="$(sign_field "$name")"
        if [ -z "$value" ]; then
            echo "append-results: a READY-TO-SIGN bullet carries spec= plan= spec-return= plan-return= (absolute paths) keys= spec-sha= plan-sha=; '$name=' is missing - nothing written (to only mention it, write 'ready to sign')" >&2
            exit 10
        fi
        case "$name" in
            spec) spec="$value" ;;
            plan) plan="$value" ;;
            spec-return) r1="$value" ;;
            plan-return) r2="$value" ;;
            keys) keys="$value" ;;
            spec-sha) spec_sha="$value" ;;
            plan-sha) plan_sha="$value" ;;
        esac
    done
    for value in "$spec" "$plan" "$r1" "$r2"; do
        case "$value" in
            /*) ;;
            *) echo "append-results: READY-TO-SIGN takes absolute paths, not '$value' - nothing written" >&2; exit 10 ;;
        esac
    done
    route="$(sign_field route)"
    case "$route" in
        ''|spec|spec-review) ;;
        *) echo "append-results: READY-TO-SIGN route= is spec or spec-review, not '$route' - nothing written" >&2; exit 10 ;;
    esac
    set -- release sign-check --keys "$keys" --spec "$spec" --plan "$plan" --verdict "$r1" --verdict "$r2"
    [ -z "$route" ] || set -- "$@" --route "$route"
    out=""; rc=127
    # shellcheck source=scripts/lib/jira-cli-path.sh
    if . "$(dirname "${BASH_SOURCE[0]}")/../../lib/jira-cli-path.sh"; then
        out="$(jira_cli_run "${keys%%,*}" "$@")"; rc=$?
    fi
    if [ "$rc" -eq 0 ] && [[ $out =~ $ok_re ]]; then
        if [ "${BASH_REMATCH[1]}" != "$spec_sha" ] || [ "${BASH_REMATCH[2]}" != "$plan_sha" ]; then
            echo "$out" >&2
            echo "append-results: the bullet's spec-sha/plan-sha are not the ones sign-check printed - nothing written" >&2
            exit 10
        fi
        return 0
    fi
    if [ "$rc" -eq 1 ]; then
        case $'\n'"$out" in
            *$'\n'"SIGN-CHECK REFUSED: "*)
                echo "$out" >&2
                echo "append-results: sign-check refuses these files - nothing written; fix them, or write BLOCKED with the refusal (without the READY-TO-SIGN word)" >&2
                exit 10 ;;
        esac
    fi
    [ -z "$out" ] || echo "$out" >&2
    echo "append-results: sign-check unavailable: rebuild the primary checkout's scripts/jira (npm run build) - nothing written" >&2
    exit 11
}
if [ "$is_worker" -eq 1 ]; then
    case "$TEXT" in
        *READY-TO-SIGN*) sign_gate ;;
    esac
fi

wrap_gate() {
    local kit label repo merged nwo bullet_file bullet_dir spool pr sha ts rc
    local -a pr_args
    kit="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=scripts/handover/chief-kit/close-facts.sh
    . "$kit/close-facts.sh" || { echo "append-results: cannot load close-facts.sh; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    label="$(worker_label "$DOC")"
    [[ $label =~ ^N[0-9]+[a-z]*$ ]] || return 0
    [ -n "$(doc_ready_prs "$DOC")" ] || return 0
    repo="$(doc_repo "$DOC")"
    if [ -z "$repo" ]; then
        echo "append-results: cannot resolve the repo of '$DOC': no named worktree resolves and its bucket has no registry repo; add the bucket to the handover registry or name the worktree in the doc, and send BLOCKED to your chief - nothing written" >&2
        exit 13
    fi
    if ! merged="$(doc_merged_prs "$repo" "$DOC")"; then
        echo "append-results: cannot read the merge state of the PRs in '$DOC'; send BLOCKED to your chief - nothing written" >&2
        exit 13
    fi
    [ -n "$merged" ] || return 0
    nwo="$(origin_nwo "$repo")" || { echo "append-results: '$repo' has no GitHub origin; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    spool="$(. "$kit/../../lib/ticket-status.sh" && ts_state_dir)/owe-spool.jsonl" || { echo "append-results: cannot resolve the spool path; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    # shellcheck source=scripts/lib/himmel-tmp.sh
    . "$kit/../../lib/himmel-tmp.sh" || { echo "append-results: cannot load himmel-tmp.sh; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    bullet_dir="$(himmel_tmp_mkdir append-results-wrap)" || { echo "append-results: cannot make a temp dir; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    bullet_file="$bullet_dir/bullet"
    printf '%s\n' "$TEXT" > "$bullet_file" || { rm -f "$bullet_file"; rmdir "$bullet_dir"; echo "append-results: cannot write a temp file; send BLOCKED to your chief - nothing written" >&2; exit 13; }
    pr_args=()
    while read -r pr sha ts; do
        [ -n "$pr" ] || continue
        pr_args+=(--pr "$pr" --merge-sha "$sha" --merge-ts "$ts")
    done <<EOF
$merged
EOF
    "${PROOF_WAKE_PYTHON:-python3}" "$kit/proof_wake.py" check --pull --bucket "$(cd "$(dirname "$DOC")" && pwd)" --doc "$DOC" --repo "$nwo" \
        --label "$label" --spool "$spool" --bullet-text "$bullet_file" "${pr_args[@]}"
    rc=$?
    rm -f "$bullet_file"
    rmdir "$bullet_dir"
    case "$rc" in
        0) return 0 ;;
        12) echo "append-results: a proof this merge owes is not settled - nothing written; run it, or name what it waits on (owe.sh rewake), then write WRAPPED again" >&2; exit 12 ;;
        *) echo "append-results: the owed-proof check could not read the state of this wrap (rc $rc); send BLOCKED to your chief - nothing written" >&2; exit 13 ;;
    esac
}
if [ "$is_worker" -eq 1 ] && [ "$lead" = WRAPPED ]; then
    wrap_gate
fi

stamp="$(date +%H:%M)"
bullet="- ${stamp} ${TEXT}"

# A worker's exact SUCCESSION acknowledgement also moves its himmel-bus chief edge
# (`bus adopt`, which checks the succession itself). The result lands as a
# non-status bullet above it, so the acknowledgement stays the newest line; a
# refusal never blocks the acknowledgement. Only a worker with a bus identity
# (HIMMEL_BUS_NAME) adopts. APPEND_RESULTS_BUS replaces the CLI;
# APPEND_RESULTS_BUS_TIMEOUT bounds the adopt (seconds, default 15). Without an
# override the adopt runs the anchor checkout's bus, falling back to this
# worktree's own copy: a worker cut before a bus fix would otherwise run the stale
# adopt. The bullet ends `[via anchor]` or `[via worktree]` to say which ran.
# Every later marker bullet re-runs the adopt for the doc's newest accepted
# successor, so a worker whose adopt was refused while its old chief was still
# live heals once that chief is gone. adopt is idempotent: an unchanged
# chief never earns a bullet, and a refused re-adopt stays silent.
succ_re='^SUCCESSION accepted: ([A-Za-z0-9][A-Za-z0-9._-]*) replaces [A-Za-z0-9][A-Za-z0-9._-]*$'
adopt_to=""; readopt=0
if [ "$is_worker" -eq 1 ] && [ -n "${HIMMEL_BUS_NAME:-}" ]; then
    if [[ $TEXT =~ $succ_re ]]; then
        adopt_to="${BASH_REMATCH[1]}"
    else
        case "$lead" in
            LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-BANK|PARKED-USAGE|RESUMED)
                accepted="$(sed -n 's/^- [0-9][0-9]:[0-9][0-9] //p' "$DOC" | grep -E "$succ_re" | tail -n 1)"
                [[ $accepted =~ $succ_re ]] && { adopt_to="${BASH_REMATCH[1]}"; readopt=1; } ;;
        esac
    fi
fi
if [ -n "$adopt_to" ]; then
    via=""
    if [ -n "${APPEND_RESULTS_BUS:-}" ]; then
        bus="$APPEND_RESULTS_BUS"
    else
        kit="$(dirname "${BASH_SOURCE[0]}")"
        bus="$kit/../../../marketplace/plugins/himmel-bus/bin/bus"; via="worktree"
        primary=""
        # shellcheck source=scripts/lib/jira-cli-path.sh
        if . "$kit/../../lib/jira-cli-path.sh" 2>/dev/null; then
            primary="$(himmel_primary_root)" || primary=""
        fi
        if [ -n "$primary" ] && [ -x "$primary/marketplace/plugins/himmel-bus/bin/bus" ]; then
            bus="$primary/marketplace/plugins/himmel-bus/bin/bus"; via="anchor"
        fi
    fi
    limit="${APPEND_RESULTS_BUS_TIMEOUT:-15}"
    wait_for=""; command -v timeout >/dev/null 2>&1 && wait_for="timeout $limit"
    if adopted="$($wait_for "$bus" adopt "$adopt_to" 2>&1)"; then
        adopted="${adopted%%$'\n'*}"
        [[ $adopted =~ ^adopted:\ [^\ ]+\ chief\ ([^\ ]+)\ -\>\ ([^\ ]+)$ ]] \
            && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] && adopted=""
    else
        [ "$?" -eq 124 ] && [ -n "$wait_for" ] && adopted="timed out after ${limit}s"
        adopted="refused (${adopted%%$'\n'*})"
        [ "$readopt" -eq 1 ] && adopted=""
    fi
    [ -z "$adopted" ] || bullet="- ${stamp} bus-adopt: ${adopted//->/→}${via:+ [via $via]}"$'\n'"$bullet"
fi

# the vault's pre-commit gitleaks would refuse the doc and stall the autosync
# commit, so scan the bullet first (bucket-gitleaks.sh, the vault's config) and
# refuse a FINDING. No gitleaks or an unusable scan (rc 2) appends unscanned.
scan="$(mktemp "${TMPDIR:-/tmp}/append-results.XXXXXX")" || scan=""
if [ -n "$scan" ]; then
    printf '%s\n' "$bullet" > "$scan"
    verdict="$(bash "$(dirname "${BASH_SOURCE[0]}")/bucket-gitleaks.sh" "$scan")"
    vrc=$?
    rm -f "$scan"
    if [ "$vrc" -eq 1 ]; then
        echo "append-results: $verdict - refusing; reword the bullet (break the key=value shape, drop the secret-like value) and re-run" >&2
        exit 7
    fi
fi

proof_re='^(LIVE-)?PROOF ([A-Za-z][A-Za-z0-9]*-[0-9]+) (o[1-9][0-9]*) (PASS|FAIL) ([0-9]{4}-[0-9]{2}-[0-9]{2}) ([A-Za-z0-9._/:#@=+,%~-]+)( .*)?$'
case "$lead" in
    PROOF|LIVE-PROOF)
        case "$TEXT" in
            "PROOF VERDICT"*|"LIVE-PROOF VERDICT"*) ;;
            *)
                if ! [[ $TEXT =~ $proof_re ]]; then
                    echo "append-results: a $lead bullet reads '$lead <KEY> <row-id> PASS|FAIL <YYYY-MM-DD> <artifact>' (row id o<n>, artifact one word: a path or doc:line) - refusing, nothing written" >&2
                    exit 8
                fi
                if ! bash "$(dirname "${BASH_SOURCE[0]}")/../../lib/proof-comment.sh" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}" "${BASH_REMATCH[6]}" >&2; then
                    echo "append-results: the PROOF line did not reach ${BASH_REMATCH[2]} - nothing written; fix the ticket write and re-run" >&2
                    exit 9
                fi ;;
        esac ;;
esac

# append under the lock every doc writer shares (worker-doc-lock.sh),
# so a rewrite in flight (the launcher's session_ids:, inbox-send.sh,
# live-state.sh) finishes its mv first and this bullet lands on the new doc,
# never on the replaced one. A lock that cannot be taken (rc 1) or no flock
# (rc 3) appends unlocked, as before: the bullet matters more than the race.
# shellcheck source=scripts/handover/chief-kit/worker-doc-lock.sh
. "$(dirname "${BASH_SOURCE[0]}")/worker-doc-lock.sh"
locked=0
doc_lock "$DOC" append-results && locked=1

# insert_after: the last non-blank line of the LAST `## Results` / `## Chief Rulings` /
# `## Console Rulings` section (the sections close-wrapped-worker.sh reads), when a `## ` heading
# follows it; 0 when that section runs to EOF, where the bullet is appended.
scanned_sum="$(cksum < "$DOC")"
insert_after="$(awk '
    /^## (Results|Chief Rulings|Console Rulings)([ \t]|$)/ { tgt = 1; last = NR; closed = 0; next }
    tgt && !closed { if (/^## /) closed = 1; else if ($0 !~ /^[ \t]*$/) last = NR }
    END { print (tgt && closed) ? last : 0 }' "$DOC")" || insert_after=0  # swallow-ok: an unreadable scan appends at EOF, as before
case "$insert_after" in ''|*[!0-9]*) insert_after=0 ;; esac
inserted=0
if [ "$insert_after" -gt 0 ]; then
    # a temp beside the doc, cp -p'd so it keeps the doc's mode (mktemp makes it 0600); the bullet
    # goes through ENVIRON because awk -v would process its backslashes
    tmp=""
    if tmp="$(mktemp "$DOC.tmp.XXXXXX")" && cp -p "$DOC" "$tmp" \
        && bullet="$bullet" awk -v after="$insert_after" '{ print } NR == after { print ENVIRON["bullet"] }' "$DOC" > "$tmp" \
        && [ "$(cksum < "$DOC")" = "$scanned_sum" ] \
        && mv -f "$tmp" "$DOC"; then  # prim-ok: the temp is cp -p'd from the doc to keep its mode; atomic_write would publish it 0600
        inserted=1
    else
        [ -z "$tmp" ] || rm -f "$tmp"
        echo "append-results: write failed for $DOC (or the doc changed while the bullet was placed; re-run)" >&2
        exit 5
    fi
fi

if [ "$inserted" -eq 0 ]; then
    # Command substitution strips trailing newlines, so a non-empty result here
    # means the file's last byte is NOT a newline.
    if [ -s "$DOC" ] && [ -n "$(tail -c 1 "$DOC")" ]; then
        printf '\n' >> "$DOC"
    fi

    if ! printf '%s\n' "$bullet" >> "$DOC"; then
        echo "append-results: write failed for $DOC" >&2
        exit 5
    fi
fi
[ "$locked" -eq 1 ] && doc_unlock
echo "append-results: appended to $DOC"

# a LIVE or WRAPPED bullet records the doc as the ticket's owner (the key in
# the doc name) and re-derives its Jira status. Best-effort - worker-jira-status.sh
# warns and exits 0 on any Jira failure, and WORKER_SESSION_JIRA_STATUS=0 opts out.
event=""
case "$TEXT" in
    LIVE|LIVE[!A-Za-z0-9]*) event=live ;;
    WRAPPED|WRAPPED[!A-Za-z0-9]*) event=wrapped ;;
esac
if [ -n "$event" ] && [ "${WORKER_SESSION_JIRA_STATUS:-1}" != "0" ]; then
    base="${DOC##*/}"
    if [[ $base =~ ^([A-Za-z][A-Za-z0-9]*-[0-9]+)- ]]; then
        bash "$(dirname "${BASH_SOURCE[0]}")/worker-jira-status.sh" "${BASH_REMATCH[1]}" --event "$event" --doc "$DOC" || true
    fi
fi
exit 0

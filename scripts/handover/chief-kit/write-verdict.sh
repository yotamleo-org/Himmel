#!/usr/bin/env bash
# scripts/handover/chief-kit/write-verdict.sh - the sanctioned
# writer for a judge's verdict file. A console-judge CALL has no Write tool,
# and the Bash text guards refuse the exact line go.sh --trust-reviewed needs
# (`**GO** for head <sha>`), so before this a judge call could not record its
# own ruling and the chief wrote the judge's file for it. This script
# generates that line itself; the judge's prose comes from a file it wrote to
# its scratch, so the command a judge types names nothing the guards key on.
#
# Usage: write-verdict.sh <qid> <GO|NO-GO> <head> --pr <n> --evidence-file <path> [--judge <name>] [--branch <name>] [--prior <GO|NO-GO>] [--repo <owner/name>] [--model <id>] [--effort <level>] [--route-id <id>] [--thread-id <id> --provider <id> [--verify-route]] [--delta-noop <judged-head>] [--lane] [--cause <ci|outside-code|authority|thin-question|defect>] [--supersedes <qid>/<name>:<sha256> ...] [--ruling <decision id>] [--tests-by-github [--suite-skip <test> ...]]
#
# `write-verdict.sh <qid> GO <head> --bind --pr <n>` attaches this qid's newest
# signed branch GO (written with --branch and no --pr) for <head> to PR <n>, with no new
# judgement: it refuses unless `gh pr view <n>` reports <head> as the PR's head
# (exit 6; a read that fails, exit 7). It takes no --evidence-file, --judge,
# --branch, --model or --effort: the record copies the source's model, effort,
# branch and body, names the source in `bound-from:` and its bytes in
# `bound-source-sha256:`, and is written as bind-pr<n>-<head>.md beside it.
#
# `write-verdict.sh lane-pr<n> GO|NO-GO <head> --lane --pr <n> --evidence-file <f>
# --model <m> --effort <e>` records the lane verdict of a Codex-built PR (the
# lane rubric R1-R4, docs/internals/validation-gates.md §1): the record is
# <root>/lane/<user>/<bucket>/verdicts/lane-pr<n>/lane.md (lane-<head>.md beside a
# NO-GO for another head) and its signed header carries `lane-rubric: R1-R4`.
#
# --repo <owner/name> rules on a PR of that adopted repo instead of this
# checkout's: the record goes under <user>/<owner>--<name> and carries a
# `repo: <owner/name>` header line, the line go.sh --repo checks. Run with no
# --repo from a checkout whose origin is another repo, it refuses (exit 2) and
# names that repo, so a verdict never lands silently in this harness's bucket.
#
# --model / --effort name the judge that ruled and are recorded as `model:` and
# `effort:` header lines (inside the signed body); a verdict without both is
# refused (exit 2). A flag wins, else HIMMEL_VERDICT_MODEL / HIMMEL_VERDICT_EFFORT
# (effort also CLAUDE_CODE_EFFORT_LEVEL). An in-process judge call sees no model
# env, so it passes the flags.
# --route-id or HIMMEL_ROUTE_ID supplies the signed route_id header.
#
# Writes <root>/<user>/<bucket>/verdicts/<qid>/<name>.md (name defaults to
# `judge`; <name>-<head>.md beside a NO-GO for another head), where <root>
# and <user>/<bucket> are what go.sh resolves for this checkout (go-gate.sh's
# go_resolve_root and go_verdict_scope, so the writer and the reader can never
# disagree on the directory):
#
#     # VERDICT <qid> - <name>
#
#     writer-session: <CLAUDE_CODE_SESSION_ID>
#     written-at: <UTC time>
#
#     ## Verdict
#
#     **GO** for head `<head>`.
#
#     pr: <n>                   (absent for a GO written with --branch and no --pr)
#     repo: <owner/name>        (only when --repo is given)
#     branch: <name>            (only when --branch is given)
#     prior: <GO|NO-GO>         (only when --prior is given)
#     flipped: <y|n>            (with prior: y when it differs from the answer)
#     nogo-cause: <cause>       (a NO-GO written with --cause)
#     supersedes: <qid>/<name>:<sha256>   (one per --supersedes entry of a GO)
#     ruling: <decision id>     (a GO naming an authority NO-GO, from --ruling)
#
#     CEILINGS: <header>        (a --pr verdict without --delta-noop: the
#     <id>\t<file>\t<anchor>\t<ticket> ...   ceilings ledger rows open for the
#                               PR's touched files, ceiling-lookup.sh --ids;
#                               `CEILINGS: not read (<reason>)` when it cannot run)
#
#     <the evidence file, verbatim>
#     mac: <64 hex>
#
# the last line signs everything above it with the GO key
# (go-gate.sh's go_verdict_mac, the himmel-verdict-v1 domain), bound to the
# record's <user>/<bucket>, qid and name. review-round.sh's scope and NO-GO paths
# and go.sh --trust-reviewed accept a record only when that mac verifies, so a
# hand-written exact-format file buys nothing. A GO needs a readable GO key
# (exit 3 without one); a NO-GO without one is written unsigned: it still vetoes,
# it buys no delta round.
#
# It never touches judge-pending/: a judge's pending marker (go-gate.sh's
# go_judge_pending_file) stops holding the automatic GO once a record of its qid
# at its head is written in a later second than the marker's dispatched-at.
#
# the `pr:` line sits at a fixed place, two lines after the verdict
# line, where go.sh --trust-reviewed reads it and refuses a verdict naming
# another PR. review-round.sh reads only the first eight lines, so it is
# unaffected. A verdict file with no `pr:` line (written before this field
# existed) is refused by go.sh; the judge rewrites it with --pr.
#
# A GO for a branch that has no PR yet is written with --branch and no --pr: it
# has no `pr:` line, so go.sh refuses it as merge trust, and review-round.sh
# judge-go honours it only for that branch while no open PR exists.
#
# The writer-session stamp is a breadcrumb, not authentication: an in-process
# judge call shares the chief's environment, so it names the session the
# writer ran in, nothing more. Anything outside [A-Za-z0-9-] is stamped
# `invalid` (a newline must not inject a line above the real verdict).
#
# Refuses, writing nothing:
#   - <qid> or <name> not a path segment ([A-Za-z0-9][A-Za-z0-9._-]*, the
#     go_trust_verdict rule), <head> not 40 lowercase hex, an answer other
#     than GO / NO-GO, an evidence file that is missing, not a regular file
#     or empty, not an absolute path under the judge scratch root claude-<uid>/, carrying a
#     `.` or `..` segment, or reached through a symlink (so a secret is never
#     copied into the handover state repo);
#   - a chief worker (HIMMEL_CONSOLE_LEG) that is not a judge session
#     (HIMMEL_CONSOLE_JUDGE=1): a worker must not certify its own trust-path PR;
#     and a chief relay (HIMMEL_CONSOLE_RELAY), as go.sh refuses one;
#   - a judge desk (exit 3): HIMMEL_CONSOLE_JUDGE_NOVERDICT set and not 0, or
#     HIMMEL_CONSOLE_JUDGE=1 with no HIMMEL_CONSOLE_JUDGE_QID, checked before anything
#     else; a CLAUDE_CODE_SESSION_ID listed in the harness bucket's judge-desk/sessions,
#     whatever --repo names; and any dsk[0-9]* qid, whatever the environment;
#   - any directory from <root>/<user> down to the target file that is a
#     symlink, so the write cannot leave verdicts/<qid>/;
#   - a GO when verdicts/<qid>/ already holds a NO-GO for the same head, or a
#     verdict that does not parse (go.sh refuses on either anyway).
# a new NO-GO evidence file must carry exactly one class: field,
# one value or a comma set from option-parsing, cwd-indirection, shell-parsing,
# tool-defaults, reader-allowlist, other; missing or invalid classes exit 2.
# A class set naming `other` (NO-GO or GO) also needs exactly one non-empty
# `class-reason:` line, so a free class is never recorded without its why.
# The record keeps one canonical header: evidence carrying a `## Verdict`
# heading, a bold **GO** / **NO-GO** verdict line, or a typed `prior:` /
# `flipped:` line exits 2. `flipped` is never typed: --prior <GO|NO-GO> makes
# the writer compute it (y when the prior differs from the answer).
# A valid NO-GO is always written past those last two: go.sh treats
# any NO-GO as a veto, so it only narrows, and refusing it would leave a
# forged or mistaken GO alone on disk. The same answer again, or a verdict
# for another head, is written. When <name>.md holds a NO-GO for another
# head, the new ruling is written to <name>-<head>.md instead, so that veto
# survives the PR returning to its head. A name over 150 bytes is
# shortened with a hash suffix so no redirect target can exceed 255.
#
# a judge often rules on a head that follows the last reviewed one
# by a test-only or comment-only commit. `--bind-reviewed <sha>` (NO-GO only)
# checks, with review-round.sh's own `trivial-descendant` verb run in the repo
# under review (the gated checkout; with --repo, the caller's cwd), that <head>
# is a strict descendant of <sha> and the delta changes only
# test paths or comment lines, then writes the NO-GO for <head> as usual and
# records <sha> in a signed `reviewed-head:` annotation; any other delta exits 2,
# nothing written. The verdict line keeps naming the judged head, so every veto
# reader (go_trust_verdict, the GO-over-NO-GO scan, the scope round) still keys
# on it; the round gate binds such a NO-GO to the reviewed head at read time.
# `--delta-noop <judged-head>` (GO only) records that <head> needs no judge of its
# own: this judge's real GO under <qid> rules on <judged-head>, and
# `delta-class.sh --qid <qid> <judged-head> <head>`, run in the repo under review,
# prints `none` (no trust-path file, no judged finding's lines touched). The record
# is written as <name> = delta-noop-<head> (so the judged head's own record is
# never replaced) and its signed header carries `delta: no-op`,
# `delta-judged: <judged-head>` and `delta-class: none`; evidence that types any of
# those lines is refused. A no-op is never itself a judged head: the next push is
# classified against the real one, so the delta stays cumulative. go.sh
# --trust-reviewed re-runs the classifier on such a record and refuses it unless
# it still prints `none`. Any other class, an unjudged head, a NO-GO or a
# no-op judged head exits 2, nothing written.
# A no-op GO is also refused (exit 2, nothing written) while the PR has an
# unresolved review thread, each one named. `--open-threads-ok <reason>` (--delta-noop only, one line) is the
# chief's override: it warns, names the threads and signs
# `open-threads-ok: <n> open, <reason>` into the header. An unreadable thread
# read warns and writes; check-ci still refuses the merge over an open thread.
# A `layer-decision:` evidence line without its text|os|classifier|accept
# keyword draws a stderr warning (review-round.sh would silently ignore it).
#
# `--cause <ci|outside-code|authority|thin-question|defect>` records why a NO-GO stands, as the signed header
# line `nogo-cause:`: ci when the only blocker is CI not finished or not green at that
# head, outside-code when it lies outside the diff, authority when the only blocker is a
# ruling only the operator can give (any class), thin-question when the judge lacked
# material to rule, defect for anything in the diff. A defect cannot be superseded.
# An unknown cause, a class set other than exactly `other` (authority is exempt), or a
# `finding:` line lowers the cause to defect with a stderr note. Refusing would drop a veto.
# A replacement in the same file at the same head also records defect if the old cause
# reads as defect or if a non-authority cause would bypass an authority ruling.
# On a GO the option is ignored with a note.
# `--ruling <decision id>` (a GO with --supersedes only) is required when a named NO-GO has
# cause authority, and is refused when none does: the id must be a recorded (not reserved)
# row of the bucket's rulings ledger (go_ruling_held), and is signed in as `ruling: <id>`.
# The merge gate (go_nogo_after) lifts an authority NO-GO only on that line and the ledger.
# `--supersedes <qid>/<name>:<sha256>` (repeatable; a GO with --pr only, never with
# --delta-noop or --bind) names a same-head NO-GO of another qid that this GO
# replaces, as gen-judge-brief.py's `supersedes` key rendered it. Each entry must pass
# go_supersede_entry_ok, name no go-pr- qid and not this qid, name a record that
# go_nogo_records lists as a NO-GO for <head> on this PR, hash (go_record_sha256) to the
# named sha and carry a ci, outside-code, authority or thin-question cause; every NO-GO of a named qid
# at <head> must be named, and the evidence must name each qid as a whole word. Any failure exits
# 2 and writes nothing. Each entry is signed into the header as `supersedes:`. On a
# NO-GO the option is ignored with a note and checks nothing. Evidence carrying a
# `nogo-cause:`, `supersedes:` or `ruling:` line exits 2.
#
# Exit codes:
#   0  written (the path on stdout)
#   2  usage / validation
#   3  refused: a chief worker or relay; a judge desk (the marker, a judge session with no
#      qid binding, a session listed in judge-desk/sessions, or that registry unreadable);
#      a dsk qid; a GO with no readable GO key; a helper library that cannot load; or the
#      root / <user>/<bucket> scope is unresolved
#   4  refused: symlink, conflicting or unparsed verdict, or changing the route of an existing routed GO at the same head
#   5  write failed
#   6  refused (--bind only): the PR's head is not the verdict's head
#   7  refused (--bind only): the PR's head could not be read from gh
#
# Platform guard: POSIX bash 3.2+.
set -u
if [ -n "${HIMMEL_CONSOLE_JUDGE_NOVERDICT+x}" ] && [ "$HIMMEL_CONSOLE_JUDGE_NOVERDICT" != 0 ]; then
    echo "write-verdict: refusing - HIMMEL_CONSOLE_JUDGE_NOVERDICT is set (a judge desk writes no verdict); nothing written" >&2
    exit 3
fi
if [ "${HIMMEL_CONSOLE_JUDGE:-}" = 1 ] && [ -z "${HIMMEL_CONSOLE_JUDGE_QID:-}" ]; then
    echo "write-verdict: refusing - a judge session with no qid binding writes no verdict; nothing written" >&2
    exit 3
fi
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "write-verdict: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/write-verdict.sh || exit 96
case "${BASH_SOURCE[0]}" in */*) _wv_t3dir="${BASH_SOURCE[0]%/*}" ;; *) _wv_t3dir=. ;; esac
# shellcheck source=scripts/lib/t3-thread-id.sh
# shellcheck disable=SC1091
. "$_wv_t3dir/../../lib/t3-thread-id.sh" 2>/dev/null || t3_thread_id_ok() { return 1; }

usage() {
    echo "usage: write-verdict.sh <qid> <GO|NO-GO> <head> --pr <n> --evidence-file <path> [--judge <name>] [--branch <name>] [--bind-reviewed <sha>] [--delta-noop <judged-head> [--open-threads-ok <reason>]] [--prior <GO|NO-GO>] [--residual-of <KEY>] [--repo <owner/name>] [--model <id>] [--effort <level>] [--provider <id>] [--thread-id <id>] [--route-id <id>] [--verify-route (a T3 GO: needs --thread-id, --provider, --route-id; never with --lane, --delta-noop or --bind; ignored on a NO-GO)] [--lane] [--cause <ci|outside-code|authority|thin-question|defect>] [--supersedes <qid>/<name>:<sha256> ...] [--ruling <decision id>] [--tests-by-github [--suite-skip <test> ...]] [--question-file <path>]
       write-verdict.sh <qid> GO|NO-GO <head> --branch <name> --base <name> [--lane] --evidence-file <path>
       write-verdict.sh lane-pr<n> GO <head> --lane --bind --pr <n> --source-qid <qid>
       write-verdict.sh <qid> GO <head> --bind --pr <n> [--repo <owner/name>]" >&2
    exit 2
}
seg_ok() {
    case "$1" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac
}

[ "$#" -ge 3 ] || usage
QID=$1 ANSWER=$2 HEAD=$3
case "$QID" in
    dsk[0-9]*) echo "write-verdict: refusing - dsk qids are the judge desk's and are never written" >&2; exit 3 ;;
esac
shift 3
BASE="" SOURCE_QID="" LANE=0 EVIDENCE="" EVIDENCE_ORIG="" EV_SNAP="" NAME=judge NAME_SET=0 PR="" BRANCH="" BIND="" DNOOP="" PRIOR="" RESIDUAL_OF="" MODEL="" EFFORT="" PROVIDER="" PROVIDER_SET=0 THREAD_ID="" THREAD_ID_SET=0 VREPO="" VREPO_SET=0 THREADS_OK="" THREADS_OK_SET=0 THREADS_NOTE="" PRBIND=0 BIND_FROM="" BIND_SHA="" BIND_PRHEAD="" bindbody="" CAUSE="" CAUSE_SET=0 SUPERSEDES="" SUP_LINES="" SUP_EMPTY=0 RULING="" RULING_SET=0 BY_GITHUB=0 SKIPS=""
ROUTE_ID=none ROUTE_SET=0 ROUTE_SESSION="" VERIFY_ROUTE=0 QUESTION=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bind) PRBIND=1; shift ;;
        --question-file) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; QUESTION=$2; shift 2 ;;
        --verify-route) VERIFY_ROUTE=1; shift ;;
        --lane) LANE=1; shift ;;
        --tests-by-github) BY_GITHUB=1; shift ;;
        --suite-skip) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; SKIPS="$SKIPS$2"$'\n'; shift 2 ;;
        --open-threads-ok) [ "$#" -ge 2 ] || usage; THREADS_OK=$2; THREADS_OK_SET=1; shift 2 ;;
        --model) [ "$#" -ge 2 ] || usage; MODEL=$2; shift 2 ;;
        --effort) [ "$#" -ge 2 ] || usage; EFFORT=$2; shift 2 ;;
        --provider) [ "$#" -ge 2 ] || usage; PROVIDER=$2; PROVIDER_SET=1; shift 2 ;;
        --thread-id) [ "$#" -ge 2 ] || usage; THREAD_ID=$2; THREAD_ID_SET=1; shift 2 ;;
        --route-id) [ "$#" -ge 2 ] || usage; ROUTE_ID=$2; ROUTE_SET=1; shift 2 ;;
        --bind-reviewed)
            [ "$#" -ge 2 ] || usage
            [ -n "$2" ] || { echo "write-verdict: --bind-reviewed needs the full 40-char lowercase hex sha (got an empty value)" >&2; exit 2; }
            BIND=$2; shift 2 ;;
        --delta-noop)
            [ "$#" -ge 2 ] || usage
            [ -n "$2" ] || { echo "write-verdict: --delta-noop needs the full 40-char lowercase hex sha of the judged head (got an empty value)" >&2; exit 2; }
            DNOOP=$2; shift 2 ;;
        --residual-of) [ "$#" -ge 2 ] || usage; RESIDUAL_OF=$2; shift 2 ;;
        --pr) [ "$#" -ge 2 ] || usage; PR=$2; shift 2 ;;
        --repo) [ "$#" -ge 2 ] || usage; VREPO=$2; VREPO_SET=1; shift 2 ;;
        --source-qid) [ "$#" -ge 2 ] || usage; seg_ok "$2" || usage; SOURCE_QID=$2; shift 2 ;;
        --base) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; BASE=$2; shift 2 ;;
        --branch) [ "$#" -ge 2 ] || usage; BRANCH=$2; shift 2 ;;
        --prior) [ "$#" -ge 2 ] || usage; PRIOR=$2; shift 2 ;;
        --evidence-file) [ "$#" -ge 2 ] || usage; EVIDENCE=$2; shift 2 ;;
        --judge) [ "$#" -ge 2 ] || usage; NAME=$2; NAME_SET=1; shift 2 ;;
        --cause) [ "$#" -ge 2 ] || usage; CAUSE=$2; CAUSE_SET=1; shift 2 ;;
        --ruling) [ "$#" -ge 2 ] || usage; RULING=$2; RULING_SET=1; shift 2 ;;
        --supersedes) [ "$#" -ge 2 ] || usage; [ -n "$2" ] || SUP_EMPTY=1; SUPERSEDES="$SUPERSEDES$2"$'\n'; shift 2 ;;
        *) usage ;;
    esac
done
seg_ok "$QID" || { echo "write-verdict: qid '$QID' is not a path segment ([A-Za-z0-9][A-Za-z0-9._-]*)" >&2; exit 2; }
seg_ok "$NAME" || { echo "write-verdict: judge name '$NAME' is not a path segment ([A-Za-z0-9][A-Za-z0-9._-]*)" >&2; exit 2; }
if [ "$VREPO_SET" -eq 1 ]; then
    case "$VREPO" in */*/*) VREPO_OK=0 ;; */*) VREPO_OK=1 ;; *) VREPO_OK=0 ;; esac
    if [ "$VREPO_OK" -ne 1 ] || ! seg_ok "${VREPO%%/*}" || ! seg_ok "${VREPO#*/}"; then
        echo "write-verdict: --repo '$VREPO' is not an owner/name of two path segments ([A-Za-z0-9][A-Za-z0-9._-]* each)" >&2
        exit 2
    fi
fi
case "$ANSWER" in GO|NO-GO) ;; *) echo "write-verdict: the answer must be GO or NO-GO (got '$ANSWER')" >&2; exit 2 ;; esac
if [ "$BY_GITHUB" -eq 1 ] && { [ "$ANSWER" != GO ] || [ "$PRBIND" -eq 1 ] || [ -n "$DNOOP" ] || [ "$LANE" -eq 1 ]; }; then
    echo "write-verdict: --tests-by-github goes with a judge's own GO only, not with a NO-GO, --bind, --delta-noop or --lane" >&2
    exit 2
fi
if [ -n "$SKIPS" ] && [ "$BY_GITHUB" -eq 0 ]; then
    echo "write-verdict: --suite-skip goes with --tests-by-github only" >&2
    exit 2
fi
if [ "$ANSWER" = GO ] && [ "$CAUSE_SET" -eq 1 ]; then
    echo "write-verdict: --cause ignored on a GO" >&2
    CAUSE_SET=0
fi
if [ "$ANSWER" = NO-GO ] && [ -n "$SUPERSEDES" ]; then
    echo "write-verdict: --supersedes ignored on a NO-GO" >&2
    SUPERSEDES="" SUP_EMPTY=0
fi
if [ "$ANSWER" = NO-GO ] && [ "$RULING_SET" -eq 1 ]; then
    echo "write-verdict: --ruling ignored on a NO-GO" >&2
    RULING="" RULING_SET=0
fi
if [ "$RULING_SET" -eq 1 ]; then
    case "$RULING" in ''|0*|*[!0-9]*) echo "write-verdict: --ruling needs a decision id (a decimal number, no leading zero; got '$RULING')" >&2; exit 2 ;; esac
    if [ -z "$SUPERSEDES" ]; then
        echo "write-verdict: --ruling needs --supersedes: it backs the NO-GO the GO replaces" >&2
        exit 2
    fi
fi
if [ -n "$SUPERSEDES" ]; then
    if [ "$SUP_EMPTY" -eq 1 ]; then
        echo "write-verdict: --supersedes needs <qid>/<name>:<sha256> (got an empty value)" >&2
        exit 2
    fi
    if [ "$PRBIND" -eq 1 ] || [ -n "$DNOOP" ]; then
        echo "write-verdict: --supersedes is refused with --bind or --delta-noop: only a judged GO names the NO-GO it replaces" >&2
        exit 2
    fi
    if [ -z "$PR" ]; then
        echo "write-verdict: --supersedes needs --pr <n>: it names NO-GOs for that PR" >&2
        exit 2
    fi
fi
case "$HEAD" in *[!0123456789abcdef]*) HEAD_OK=0 ;; *) HEAD_OK=1 ;; esac
if [ "$HEAD_OK" -ne 1 ] || [ "${#HEAD}" -ne 40 ]; then
    echo "write-verdict: head must be the full 40-char lowercase hex sha (got '$HEAD')" >&2
    exit 2
fi
if [ -n "$BIND" ]; then
    case "$BIND" in *[!0123456789abcdef]*) BIND_OK=0 ;; *) BIND_OK=1 ;; esac
    if [ "$BIND_OK" -ne 1 ] || [ "${#BIND}" -ne 40 ]; then
        echo "write-verdict: --bind-reviewed must be the full 40-char lowercase hex sha (got '$BIND')" >&2
        exit 2
    fi
    if [ "$ANSWER" != NO-GO ]; then
        echo "write-verdict: --bind-reviewed binds a NO-GO only (a GO is never moved to another head)" >&2
        exit 2
    fi
    if [ "$BIND" = "$HEAD" ]; then
        echo "write-verdict: --bind-reviewed names the judged head itself; give the earlier reviewed head" >&2
        exit 2
    fi
fi
if [ -n "$DNOOP" ]; then
    case "$DNOOP" in *[!0123456789abcdef]*) DNOOP_OK=0 ;; *) DNOOP_OK=1 ;; esac
    if [ "$DNOOP_OK" -ne 1 ] || [ "${#DNOOP}" -ne 40 ]; then
        echo "write-verdict: --delta-noop must be the full 40-char lowercase hex sha of the judged head (got '$DNOOP')" >&2
        exit 2
    fi
    if [ "$DNOOP" = "$HEAD" ]; then
        echo "write-verdict: --delta-noop names the head itself; give the earlier judged head" >&2
        exit 2
    fi
    if [ "$ANSWER" != GO ] || [ -n "$BIND" ] || [ -n "$BRANCH" ] || [ "$VREPO_SET" -eq 1 ]; then
        echo "write-verdict: --delta-noop records a GO for a PR head only (not a NO-GO, --bind-reviewed, --branch or --repo)" >&2
        exit 2
    fi
    if [ "$NAME_SET" -eq 1 ]; then
        echo "write-verdict: --delta-noop writes its own record name (delta-noop-<head>); --judge would let it overwrite a judged head's record" >&2
        exit 2
    fi
    NAME="delta-noop-$HEAD"
fi
if [ "$THREADS_OK_SET" -eq 1 ]; then
    if [ -z "$DNOOP" ]; then
        echo "write-verdict: --open-threads-ok overrides the open-thread refusal of --delta-noop only" >&2
        exit 2
    fi
    case "$THREADS_OK" in
        '' | *[[:cntrl:]]*) echo "write-verdict: --open-threads-ok needs a one-line reason (no control character)" >&2; exit 2 ;;
    esac
fi
if [ "$PRBIND" -eq 1 ]; then
    [ "$ROUTE_SET" -eq 0 ] || { echo "write-verdict: --bind inherits the source verdict's route id" >&2; exit 2; }
    if [ "$ANSWER" != GO ] || [ -n "$EVIDENCE" ] || [ -n "$BRANCH" ] || [ -n "$BIND" ] || [ -n "$DNOOP" ] || [ -n "$PRIOR" ] \
            || [ -n "$RESIDUAL_OF" ] || [ -n "$MODEL" ] || [ -n "$EFFORT" ] || [ "$PROVIDER_SET" -eq 1 ] || [ "$THREAD_ID_SET" -eq 1 ] || [ "$NAME_SET" -eq 1 ] || [ "$THREADS_OK_SET" -eq 1 ]; then
        echo "write-verdict: --bind records a GO from an existing branch GO only: pass <qid> GO <head> --bind --pr <n> [--repo <owner/name>], with no --evidence-file, --judge, --branch, --model, --effort, --provider, --thread-id, --prior, --residual-of, --bind-reviewed, --delta-noop or --open-threads-ok" >&2
        exit 2
    fi
    NAME="bind-pr$PR-$HEAD"
    [ -n "$PR" ] || { echo "write-verdict: --bind needs --pr <n>" >&2; exit 2; }
fi
if [ -n "$DNOOP" ]; then
    [ "$ROUTE_ID" = none ] || { echo "write-verdict: --delta-noop has no judge run of its own" >&2; exit 2; }
elif [ "$PRBIND" -eq 0 ] && [ "$ROUTE_SET" -eq 0 ]; then
    ROUTE_ID=${HIMMEL_ROUTE_ID:-none}
fi
if [ "$ROUTE_ID" != none ] && ! [[ $ROUTE_ID =~ ^[0-9a-f]{12}$ ]]; then
    echo "write-verdict: --route-id must be 12 lowercase hexadecimal characters or none" >&2
    exit 2
fi
if [ "$BY_GITHUB" -eq 1 ] && [ "$ROUTE_ID" = none ]; then
    echo "write-verdict: --tests-by-github needs --route-id: a GO without a route number never lets GitHub test a protected change" >&2
    exit 2
fi
if [ "$PRBIND" -eq 0 ]; then
[ -n "$EVIDENCE" ] || { echo "write-verdict: --evidence-file <path> is required" >&2; exit 2; }
[ -n "$MODEL" ] || MODEL=${HIMMEL_VERDICT_MODEL:-}
[ -n "$EFFORT" ] || EFFORT=${HIMMEL_VERDICT_EFFORT:-${CLAUDE_CODE_EFFORT_LEVEL:-}}
[ "$PROVIDER_SET" -eq 1 ] || PROVIDER=${HIMMEL_VERDICT_PROVIDER:-}
[ "$THREAD_ID_SET" -eq 1 ] || THREAD_ID=${T3_THREAD_ID:-}
if [ -n "$PROVIDER" ] || [ "$PROVIDER_SET" -eq 1 ]; then
    case "$PROVIDER" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*)
            echo "write-verdict: --provider must be 1-64 chars of [A-Za-z0-9._-] (got '$PROVIDER')" >&2; exit 2 ;;
    esac
    [ "${#PROVIDER}" -le 64 ] || { echo "write-verdict: --provider exceeds 64 chars" >&2; exit 2; }
fi
if [ -n "$THREAD_ID" ] || [ "$THREAD_ID_SET" -eq 1 ]; then
    t3_thread_id_ok "$THREAD_ID" || {
        echo "write-verdict: --thread-id must be 1-256 chars of [A-Za-z0-9._:-] or %XX, start alphanumeric, with no '..' and no encoded . / \\ NUL (got '$THREAD_ID')" >&2; exit 2; }
fi
for wv_f in model:"$MODEL" effort:"$EFFORT"; do
    case "${wv_f#*:}" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:/\[\]-]*)
            echo "write-verdict: a verdict records the judge's ${wv_f%%:*}: pass --${wv_f%%:*} <value> (or set HIMMEL_VERDICT_$(printf '%s' "${wv_f%%:*}" | tr '[:lower:]' '[:upper:]')), one token of [A-Za-z0-9._:/[]-], got '${wv_f#*:}'" >&2
            exit 2 ;;
    esac
done
fi
if [ -n "$RESIDUAL_OF" ] && ! [[ $RESIDUAL_OF =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; then
    echo "write-verdict: --residual-of must be a ticket key like PROJ-123 (got '$RESIDUAL_OF')" >&2
    exit 2
fi
case "$PRIOR" in
    ''|GO|NO-GO) ;;
    *) echo "write-verdict: --prior must be GO or NO-GO (got '$PRIOR')" >&2; exit 2 ;;
esac
case "$PR" in
    '') if [ -z "$BRANCH" ]; then
            echo "write-verdict: --pr <n> is required (or give --branch for a branch with no PR yet)" >&2; exit 2
        fi ;;
    0*|*[!0-9]*) echo "write-verdict: --pr <n> is required and must be a PR number without a leading zero (got '$PR')" >&2; exit 2 ;;
esac
if [ -n "$BASE" ]; then
    [ -n "$BRANCH" ] && [ -z "$PR" ] || usage
    case "$BASE" in *[!A-Za-z0-9._/-]*|*..*|/*|*/|-*) usage ;; esac
fi
if [ -n "$SOURCE_QID" ]; then
    [ "$LANE:$PRBIND" = 1:1 ] || usage
    case "$SOURCE_QID" in lane-pr*) usage ;; esac
fi
if [ "$LANE" -eq 1 ]; then
    if [ "$NAME_SET" -eq 1 ] || [ -n "$DNOOP" ] || [ "$VREPO_SET" -eq 1 ] || { [ "$PRBIND" -eq 1 ] && [ -z "$SOURCE_QID" ]; }; then
        echo "write-verdict: --lane records the lane verdict of a himmel PR under its own name: no --judge, --delta-noop or --repo, and --bind requires --source-qid" >&2
        exit 2
    fi
    if [ -z "$PR" ]; then
        [ -n "$BASE" ] || usage
        case "$QID" in lane-pr*) usage ;; esac
    elif [ "$QID" != "lane-pr$PR" ]; then
        echo "write-verdict: --lane needs the qid lane-pr<n> with <n> the --pr number (got qid '$QID', --pr '$PR')" >&2
        exit 2
    fi
    [ "$PRBIND" -eq 1 ] || NAME=lane
else
    case "$QID" in
        lane-pr*) echo "write-verdict: the qid '$QID' names a lane verdict, written only with --lane (a lane verdict is never merge trust)" >&2; exit 2 ;;
    esac
fi
case "$BRANCH" in
    *[!A-Za-z0-9._/-]*|*..*|/*|*/) echo "write-verdict: --branch '$BRANCH' is not a plain branch name ([A-Za-z0-9._/-], no '..')" >&2; exit 2 ;;
esac
SCRATCH="/tmp/claude-$(id -u)"
_wv_lib="${BASH_SOURCE[0]%/*}/../../lib/himmel-tmp.sh"
if [ -r "$_wv_lib" ]; then
    # shellcheck source=../../lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    . "$_wv_lib"
    _wv_disk=$(himmel_judge_scratch_root) || _wv_disk=""
    case "$EVIDENCE" in "$_wv_disk"/*) [ -z "$_wv_disk" ] || SCRATCH=$_wv_disk ;; esac
fi
if [ "$PRBIND" -eq 0 ]; then
case "$EVIDENCE" in
    "$SCRATCH"/*) ;;
    *) echo "write-verdict: evidence file '$EVIDENCE' must be an absolute path under $SCRATCH/" >&2; exit 2 ;;
esac
case "/$EVIDENCE/" in
    */./*|*/../*) echo "write-verdict: evidence file '$EVIDENCE' carries a . or .. segment" >&2; exit 2 ;;
esac
if [ -L "$SCRATCH" ] || [ ! -d "$SCRATCH" ] || [ ! -O "$SCRATCH" ]; then
    echo "write-verdict: '$SCRATCH' is not a directory this uid owns (or is a symlink)" >&2
    exit 2
fi
ev_mode=$(stat -c %a "$SCRATCH" 2>/dev/null) || ev_mode=$(stat -f %Lp "$SCRATCH" 2>/dev/null) || ev_mode=""
ev_ls=$(ls -ld "$SCRATCH" 2>/dev/null) || ev_ls=""
ev_modestr=${ev_ls%%[[:space:]]*}
[[ $ev_modestr =~ ^d[-rwxsStT]{9}[+.@]?$ ]] || ev_mode=unreadable
case "$ev_mode:$ev_modestr" in
    700:*+) ev_mode=acl ;;
esac
if [ "$ev_mode" != 700 ]; then
    echo "write-verdict: '$SCRATCH' is accessible to group or other users (want 0700) - refusing" >&2
    exit 2
fi
ev_dir=$SCRATCH
ev_rest=${EVIDENCE#"$SCRATCH"/}
while :; do
    case "$ev_rest" in */*) ev_seg=${ev_rest%%/*}; ev_rest=${ev_rest#*/} ;; *) ev_seg=$ev_rest; ev_rest="" ;; esac
    [ -n "$ev_seg" ] && ev_dir="$ev_dir/$ev_seg"
    if [ -L "$ev_dir" ]; then
        echo "write-verdict: evidence path '$ev_dir' is a symlink - refusing" >&2
        exit 2
    fi
    [ -n "$ev_rest" ] || break
done
if [ ! -f "$EVIDENCE" ] || [ ! -r "$EVIDENCE" ] || [ ! -s "$EVIDENCE" ]; then
    echo "write-verdict: evidence file '$EVIDENCE' is missing, unreadable, not a regular file or empty" >&2
    exit 2
fi
EVIDENCE_ORIG=$EVIDENCE
EV_SNAP=$(mktemp "${TMPDIR:-$SCRATCH}/write-verdict-ev.XXXXXX") || { echo "write-verdict: cannot create a temp evidence snapshot" >&2; exit 5; }
trap 'rm -f "$EV_SNAP"' EXIT
cat "$EVIDENCE_ORIG" > "$EV_SNAP" || { echo "write-verdict: cannot snapshot evidence file '$EVIDENCE_ORIG'" >&2; exit 5; }
if [ ! -s "$EV_SNAP" ]; then
    echo "write-verdict: evidence file '$EVIDENCE_ORIG' is empty" >&2
    exit 2
fi
EVIDENCE=$EV_SNAP
# a record is text. A NUL or other control byte (tab, LF and CR
# stay) would make every consumer's whole-file read refuse the record.
if [ "$(wc -c < "$EVIDENCE")" != "$(LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' < "$EVIDENCE" | wc -c)" ]; then
    echo "write-verdict: evidence file '$EVIDENCE' holds a NUL or non-text control byte - refusing" >&2
    exit 2
fi
classes=$(awk '/^class:/ { sub(/^class:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); print }' "$EVIDENCE")
if [ "$ANSWER" = NO-GO ]; then
    classes=$(awk '/^class:/ { sub(/^class:[ \t]*/, ""); sub(/[ \t\r]+$/, ""); print }' "$EVIDENCE")
    class_word='(option-parsing|cwd-indirection|shell-parsing|tool-defaults|reader-allowlist|other)'
    class_re="^$class_word([[:blank:]]*,[[:blank:]]*$class_word)*$"
    if [ "$(grep -c '^class:' "$EVIDENCE")" != 1 ] || ! [[ $classes =~ $class_re ]]; then
        echo "write-verdict: NO-GO requires one class: field, a comma set from option-parsing, cwd-indirection, shell-parsing, tool-defaults, reader-allowlist, other" >&2
        exit 2
    fi
fi
classes=${classes//$'\n'/,}
if [[ ,$classes, =~ [,[:blank:]]other[,[:blank:]] ]]; then
    cr_byte=$(printf '\r')
    if [ "$(grep -c '^class-reason:' "$EVIDENCE")" != 1 ] || ! grep -q "^class-reason:[[:blank:]]*[^[:blank:]$cr_byte]" "$EVIDENCE"; then
        echo "write-verdict: class other needs exactly one non-empty class-reason: line in the evidence" >&2
        exit 2
    fi
fi
if grep -Eq '^## Verdict[[:space:]]*$' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a '## Verdict' heading; the writer emits the one canonical header" >&2
    exit 2
fi
if grep -Eq '^\*\*(GO|NO-GO)\*\*' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a bold **GO** / **NO-GO** verdict line; the writer emits the one verdict line" >&2
    exit 2
fi
if grep -Eq '^(model|effort|provider):' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a model:, effort: or provider: line; pass --model / --effort / --provider and the writer records them" >&2
    exit 2
fi
if grep -Eq '^(route_id|route-session):' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a route field; pass --route-id and the writer records it" >&2
    exit 2
fi
if grep -Eq '^delta(-judged|-class|-main)?:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a delta:, delta-judged:, delta-class: or delta-main: line; --delta-noop <judged-head> makes the writer record them" >&2
    exit 2
fi
if grep -Eq '^open-threads-ok:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries an open-threads-ok: line; --open-threads-ok <reason> makes the writer record it" >&2
    exit 2
fi
if grep -Eq '^(flipped|prior):' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a prior: or flipped: line; pass --prior <GO|NO-GO> and the writer computes both" >&2
    exit 2
fi
if grep -Eq '^nogo-cause:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a nogo-cause: line; pass --cause <ci|outside-code|authority|thin-question|defect> and the writer records it" >&2
    exit 2
fi
if grep -Eq '^ruling:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a ruling: line; pass --ruling <decision id> and the writer checks and records it" >&2
    exit 2
fi
if grep -Eq '^supersedes:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a supersedes: line; pass --supersedes <qid>/<name>:<sha256> and the writer checks and records it" >&2
    exit 2
fi
if grep -Eq '^tests-by-github:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a tests-by-github: line; pass --tests-by-github and the writer records it" >&2
    exit 2
fi
if grep -Eq '^suite-skip:' "$EVIDENCE"; then
    echo "write-verdict: the evidence carries a suite-skip: line; pass --suite-skip <test> and the writer records it" >&2
    exit 2
fi
if [ "$ANSWER" = GO ]; then
    if [ -n "$QUESTION" ]; then
        { [ -f "$QUESTION" ] && [ -r "$QUESTION" ]; } || { echo "write-verdict: --question-file '$QUESTION' is not a readable file" >&2; exit 2; }
        asked=$(tr -d '\r' < "$QUESTION" | tr '\n\t*`' '    ' | tr -s ' ')
        while IFS= read -r ruled; do
            ruled=$(printf '%s' "$ruled" | tr '\r\t*`' '    ' | tr -s ' ' | sed 's/^repeat-ruling: *//; s/[ .]*$//')
            case "$asked" in
                *"${ruled:-repeat-ruling:}"*)
                    echo "write-verdict: the repeat-ruling: '$ruled' is copied from the question file; choose simplify, cut or defer and say why in your own words - nothing was written" >&2
                    exit 2 ;;
            esac
        done < <(tr -d '\r' < "$EVIDENCE" | grep '^repeat-ruling:')
    fi
    misplaced=$(tr -d '\r' < "$EVIDENCE" | awk '/^## / { past = 1; next } past && /^(- )?[^[:space:]]+@[^[:space:]]+ follow-up:[^[:space:]]+ attest:/ { print; exit }')
    if [ -n "$misplaced" ]; then
        echo "write-verdict: the carry line '$misplaced' sits after the ## Verdict block ends; put it among the first lines of the evidence, above any line that starts with '## '" >&2
        exit 2
    fi
fi
# shellcheck source=scripts/handover/chief-kit/residual-lines.sh
. "$(dirname "$0")/residual-lines.sh"
unfiled=$(unfiled_residual_section_lines "$EVIDENCE")
if [ -n "$unfiled" ]; then
    while IFS= read -r unfiled_line; do
        echo "write-verdict: unfiled residual: $unfiled_line" >&2
    done <<< "$unfiled"
    echo "write-verdict: file each residual (HIMMEL-<n> on the line) or mark it 'no-ticket: <reason>' - nothing was written" >&2
    exit 2
fi
if awk '/^layer-decision:/ && (!/^layer-decision: (text|os|classifier|accept)[ \t]+[^ \t]/ || /\r$/) { bad = 1 } END { exit !bad }' "$EVIDENCE"; then
    echo "write-verdict: warning - a layer-decision line lacks a layer keyword; review-round.sh will not honour it. Write: layer-decision: text|os|classifier|accept <reason>" >&2
fi
fi
case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) ;;
    *)
        echo "write-verdict: refusing - this is a chief relay (HIMMEL_CONSOLE_RELAY is set); a relay never writes a verdict." >&2
        exit 3 ;;
esac
if [ "$THREAD_ID_SET" -eq 1 ] && [ -n "$THREAD_ID" ]; then
    SESSION="t3:$THREAD_ID"
elif [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    SESSION=$CLAUDE_CODE_SESSION_ID
    case "$SESSION" in *[!A-Za-z0-9-]*) SESSION=invalid ;; esac
elif [ -n "$THREAD_ID" ]; then
    SESSION="t3:$THREAD_ID"
else
    SESSION=unknown
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$HERE/../../lib/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1 \
        || ! declare -F go_resolve_root >/dev/null 2>&1 || ! declare -F go_verdict_scope >/dev/null 2>&1 \
        || ! declare -F go_verdict_mac >/dev/null 2>&1 || ! declare -F go_key_file >/dev/null 2>&1 \
        || ! declare -F go_nogo_records >/dev/null 2>&1 || ! declare -F go_nogo_cause >/dev/null 2>&1 \
        || ! declare -F go_record_sha256 >/dev/null 2>&1 || ! declare -F go_supersede_entry_ok >/dev/null 2>&1 \
        || ! declare -F go_verdict_snapshot >/dev/null 2>&1 || ! declare -F go_ruling_held >/dev/null 2>&1; then
    echo "write-verdict: cannot load scripts/lib/go-gate.sh - refusing" >&2
    exit 3
fi
if chief_worker && [ "${HIMMEL_CONSOLE_JUDGE:-}" != "1" ]; then
    echo "write-verdict: refusing - this is a chief-spawned worker (HIMMEL_CONSOLE_LEG is set) and not a judge session; a worker never writes the verdict for its own PR." >&2
    exit 3
fi
# shellcheck source=scripts/lib/handover-path.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/handover-path.sh" || { echo "write-verdict: cannot load scripts/lib/handover-path.sh" >&2; exit 3; }
if [ -n "$SKIPS" ]; then
    # shellcheck source=scripts/lib/tests-github.sh
    # shellcheck disable=SC1091
    if ! . "$HERE/../../lib/tests-github.sh" || ! ruled=$(tests_github_rulings) || ! ruled=$(cut -f 1 <<< "$ruled") || ! twice=$(printf '%s' "$SKIPS" | sort | uniq -d); then
        echo "write-verdict: cannot read the ruled skips of scripts/lib/tests-github.sh - refusing" >&2
        exit 3
    fi
    [ -z "$twice" ] || { echo "write-verdict: --suite-skip names a suite twice: $twice" >&2; exit 2; }
    while IFS= read -r suite; do
        [ -n "$suite" ] || continue
        if ! grep -Fxq -- "$suite" <<< "$ruled"; then
            echo "write-verdict: no decision rules a skip of $suite; the table stands in scripts/lib/tests-github.sh" >&2
            exit 2
        fi
        if ! awk -v note="note: suite-skip $suite: " 'index($0, note)==1 {
                said = substr($0, length(note) + 1)
                if (said ~ /^ran at [^ ]+ on [^,]+, green, log [^ ]/ || said ~ /^not run at this version, owed before the merge: *[^ ]/) hit = 1
            } END {exit !hit}' "$EVIDENCE"; then
            echo "write-verdict: --suite-skip $suite needs a line in the evidence: 'note: suite-skip $suite: ran at <version> on <machine>, green, log <sum>' or 'note: suite-skip $suite: not run at this version, owed before the merge: <what>'" >&2
            exit 2
        fi
    done <<< "$SKIPS"
fi
ANCHOR="$(cd "$HERE/../../.." && pwd)"
ROOT=$(go_resolve_root "$ANCHOR") || { echo "write-verdict: cannot resolve the handover root go.sh reads" >&2; exit 3; }
DESK_SCOPE=$(go_verdict_scope "$ANCHOR" "") || { echo "write-verdict: cannot resolve the harness bucket to read judge-desk/sessions; nothing written" >&2; exit 3; }
DESK_REG="$ROOT/$DESK_SCOPE/judge-desk/sessions"
if [ -e "$DESK_REG" ] || [ -L "$DESK_REG" ]; then
    if [ ! -f "$DESK_REG" ] || [ ! -r "$DESK_REG" ]; then
        echo "write-verdict: refusing - $DESK_REG cannot be read, so this session may be a judge desk's; nothing written" >&2
        exit 3
    fi
    desk_rc=1
    [ -z "${CLAUDE_CODE_SESSION_ID:-}" ] || { grep -qxF -- "$CLAUDE_CODE_SESSION_ID" "$DESK_REG"; desk_rc=$?; }
    case "$desk_rc" in
        0) echo "write-verdict: refusing - this is a judge desk session; nothing written" >&2; exit 3 ;;
        1) ;;
        *) echo "write-verdict: refusing - $DESK_REG cannot be read, so this session may be a judge desk's; nothing written" >&2; exit 3 ;;
    esac
fi
# shellcheck source=scripts/lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh" 2>/dev/null && git_env_scrub
# shellcheck source=scripts/lib/gate-repo-resolver.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/gate-repo-resolver.sh" || { echo "write-verdict: cannot load scripts/lib/gate-repo-resolver.sh; nothing written" >&2; exit 2; }
GATE_DIR=$(gate_repo_dir write-verdict "; nothing written" "; nothing written") || exit 2
GATE_NWO=$(go_origin_slug "$GATE_DIR") || GATE_NWO=""
if [ "$VREPO_SET" -eq 0 ]; then
    HARNESS_NWO=$(go_origin_slug "$ANCHOR") || HARNESS_NWO=""
    if [ -n "$GATE_NWO" ] && [ -n "$HARNESS_NWO" ] && [ "$GATE_NWO" != "$HARNESS_NWO" ]; then
        echo "write-verdict: refusing - HIMMEL_REPO ($GATE_DIR) has origin $GATE_NWO, not this harness's $HARNESS_NWO; point HIMMEL_REPO at the harness checkout (an adopted repo's verdict is written with --repo <owner/name>)" >&2
        exit 2
    fi
fi
WV_REPO=${VREPO:-$GATE_NWO}
WV_OWNER='{owner}' WV_NAME='{repo}'
[ -z "$WV_REPO" ] || { WV_OWNER=${WV_REPO%%/*}; WV_NAME=${WV_REPO#*/}; }
in_reviewed() { if [ -n "$VREPO" ]; then "$@"; else (cd "$GATE_DIR" && "$@"); fi; }
SCOPE=$(go_verdict_scope "$ANCHOR" "$VREPO") || { echo "write-verdict: cannot resolve this repo's <user>/<bucket> verdict scope" >&2; exit 3; }
[ -d "$ROOT" ] || { echo "write-verdict: handover root '$ROOT' is not a directory" >&2; exit 3; }

TRUST_DIR="$ROOT/$SCOPE/verdicts"
LANE_DIR="$ROOT/lane/$SCOPE/verdicts"
VERDICTS=$TRUST_DIR
LANE_FLAG=""
if [ "$LANE" -eq 1 ]; then
    VERDICTS=$LANE_DIR
    LANE_FLAG=--lane
fi
bind_field() {
    printf '%s' "$1" | tr -d '\r' | awk -v f="$2: " '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; if (index($0, f) == 1) { print substr($0, length(f) + 1); exit } }'
}
bound_body_after_header() {
    printf '%s' "$1" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n && !d { if (!NF) d = 1; next } d { buf[++k] = $0 } END { for (i = 1; i <= k; i++) if (!(i == k && buf[i] ~ /^mac: /)) print buf[i] }'
}
if [ "$PRBIND" -eq 1 ]; then
    if ! declare -F go_verdict_snapshot >/dev/null 2>&1 || ! declare -F go_verdict_mac_ok_text >/dev/null 2>&1; then
        echo "write-verdict: cannot load go_verdict_snapshot from scripts/lib/go-gate.sh - refusing" >&2; exit 3
    fi
    bsrc="" bn=0 bsnap="" bskip="" btime="" btie=0 buntimed=0 bno=""
    BIND_MARK=$'^[ \t]*(delta-scope|delta-from|delta-judged|bound-from|reviewed-head)[ \t]*:'
    SOURCE_QID=${SOURCE_QID:-$QID}
    for bf in "$VERDICTS/$SOURCE_QID"/*.md; do
        [ "$LANE" -eq 0 ] || [ "${bf##*/}" = lane.md ] || continue
        if [ -L "$VERDICTS/$SOURCE_QID" ] || [ -L "$bf" ] || { [ -e "$bf" ] && [ ! -f "$bf" ]; }; then
            echo "write-verdict: --bind refused - '$bf' is a link or no regular file; nothing written" >&2; exit 6
        fi
        [ -f "$bf" ] || continue
        go_verdict_snapshot "$bf" || { echo "write-verdict: --bind refused - cannot read '$bf' whole; nothing written" >&2; exit 2; }
        bl=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin)
        case "$bl" in
            '**GO** for head `'"$HEAD"'`'|'**GO** for head `'"$HEAD"'`.') ;;
            '**NO-GO** for head `'"$HEAD"'`'|'**NO-GO** for head `'"$HEAD"'`.') bno=${bf##*/}; continue ;;
            *) continue ;;
        esac
        [ -n "$(bind_field "$GO_VERDICT_SNAP" branch)" ] && [ -z "$(bind_field "$GO_VERDICT_SNAP" pr)" ] || continue
        bname=${bf##*/}; bname=${bname%.md}
        brepo=$(bind_field "$GO_VERDICT_SNAP" repo)
        [ "$brepo" = "$VREPO" ] || { bskip="$bskip; $SOURCE_QID/$bname names the repo '$brepo', not '$VREPO'"; continue; }
        go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$SCOPE" "$SOURCE_QID" "$bname" || {
            echo "write-verdict: --bind refused - invalid source mac" >&2; exit 6
        }
        [ "$LANE" -eq 0 ] || [ "$(bind_field "$GO_VERDICT_SNAP" lane-rubric)" = R1-R4 ] || exit 6
        [ "$LANE" -eq 1 ] || [ -z "$(bind_field "$GO_VERDICT_SNAP" lane-rubric)" ] || {
            echo "write-verdict: --bind refused - $SOURCE_QID/$bname is a lane GO, which is no merge trust; nothing written" >&2; exit 6
        }
        bmark=$(printf '%s' "$GO_VERDICT_SNAP" | tr -d '\r' | grep -iE "$BIND_MARK")
        [ -n "$bmark" ] || bmark=$(printf '%s' "$GO_VERDICT_SNAP" | tr -d '\r' | grep '^delta:')
        if [ -n "$bmark" ]; then
            bskip="$bskip; $SOURCE_QID/$bname carries $(printf '%s' "${bmark%%:*}" | tr -d ' \t'):, so it is no GO of the whole branch"; continue
        fi
        bn=$((bn + 1))
        bat=$(printf '%s' "$GO_VERDICT_SNAP" | go_written_at /dev/stdin) || bat=""
        [ -n "$bat" ] || buntimed=1
        if [ -z "$bsrc" ] || [[ $bat > $btime ]]; then
            bsrc=$bf; bsnap=$GO_VERDICT_SNAP; btime=$bat; btie=0
        elif [ "$bat" = "$btime" ]; then
            btie=1
        fi
    done
    bwhy=""
    if [ "$bn" -eq 0 ]; then
        bwhy="want at least one"
    elif [ "$bn" -gt 1 ] && [ -n "$bno" ]; then
        bwhy="${bno%.md} there is a NO-GO for that head"
    elif [ "$bn" -gt 1 ] && { [ "$buntimed" -eq 1 ] || [ "$btie" -eq 1 ]; }; then
        bwhy="their written-at: lines do not name one newest"
    fi
    if [ -n "$bwhy" ]; then
        echo "write-verdict: --bind refused - $QID holds $bn signed branch GO(s) for head $HEAD (a branch GO is a record with branch: and no pr:, written with --branch and no --pr); $bwhy$bskip; nothing written" >&2
        exit 2
    fi
    BIND_FROM="$SOURCE_QID/${bsrc##*/}"
    BIND_SHA=$(printf '%s' "$bsnap" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -d' ' -f1) # swallow-ok: an empty digest is refused just below
    BRANCH=$(bind_field "$bsnap" branch) MODEL=$(bind_field "$bsnap" model) EFFORT=$(bind_field "$bsnap" effort) PROVIDER=$(bind_field "$bsnap" provider)
    if [ -z "$BIND_SHA" ] || [ -z "$MODEL" ] || [ -z "$EFFORT" ]; then
        echo "write-verdict: --bind refused - the source $BIND_FROM carries no model, effort or readable bytes; nothing written" >&2
        exit 2
    fi
    ROUTE_ID=$(go_verdict_route_id "$bsnap") || { echo "write-verdict: --bind refused - the source route id is unreadable" >&2; exit 2; }
    bwriter=$(printf '%s' "$bsnap" | awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: / { print substr($0, 17) }')
    if [[ $bwriter == t3:* ]] && { [ "$ROUTE_ID" = none ] || [ -z "$PROVIDER" ]; }; then
        echo "write-verdict: --bind refused - the T3 judge's GO $BIND_FROM names no route_id or no provider; the same judge signs it again with --route-id and --provider; nothing written" >&2; exit 6
    fi
    if [ "$ROUTE_ID" != none ]; then
        ROUTE_SESSION=$bwriter
        if [[ $ROUTE_SESSION =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]; then
            :
        elif [[ $ROUTE_SESSION == t3:* ]] && t3_thread_id_ok "${ROUTE_SESSION#t3:}"; then
            :
        else
            echo "write-verdict: --bind refused - the source judge session is unreadable" >&2; exit 2
        fi
    fi
    [ "$(bind_field "$bsnap" tests-by-github)" != yes ] || BY_GITHUB=1
    SKIPS=$(printf '%s' "$bsnap" | go_header_lines /dev/stdin | awk '/^suite-skip: / {print substr($0, 13)}') || { echo "write-verdict: --bind refused - the source header is unreadable" >&2; exit 2; }
    BASE=$(bind_field "$bsnap" base)
    BASE=${BASE:-main}
fi

if [ "$ANSWER" = GO ] && [ -n "$PR" ]; then
    if ! trust_records=$(go_branch_records "$TRUST_DIR") || ! lane_records=$(go_branch_records "$LANE_DIR"); then
        echo "write-verdict: unreadable branch verdicts" >&2; exit 7
    fi
    if [ "$PRBIND" -eq 1 ] || [ -n "$trust_records$lane_records" ]; then
        # shellcheck source=scripts/lib/timeout-bin.sh
        # shellcheck disable=SC1091
        bb_tb=""; . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null && bb_tb=${_TIMEOUT_BIN:-}
        live_repo=$WV_REPO
        if [ -n "$GATE_NWO" ] && [ "$WV_REPO" = "$GATE_NWO" ]; then
            live_repo=$(go_origin_slug "$GATE_DIR" --qualified) || exit 7
        fi
        fields=headRefName
        [ "$PRBIND" -eq 0 ] || fields=state,headRefOid,headRefName,baseRefName,isCrossRepository
        if ! live=$(in_reviewed ${bb_tb:+"$bb_tb" -k 5 30} gh pr view "$PR" ${live_repo:+--repo "$live_repo"} --json "$fields" </dev/null) || # PR snapshot; gh-main-ok: verdict writes use the main token
            ! live_branch=$(jq -ser 'select(length == 1) | .[0].headRefName | strings | select(length > 0)' <<< "$live"); then
            echo "write-verdict: could not read PR #$PR from gh" >&2; exit 7
        fi
        if [ "$PRBIND" -eq 1 ]; then
            if ! jq -e '((.isCrossRepository | type) == "boolean") and
                ([.state, .headRefOid, .baseRefName] | all(type == "string" and length > 0))' <<< "$live" >/dev/null; then
                echo "write-verdict: incomplete PR snapshot" >&2; exit 7
            fi
            BIND_PRHEAD=$(jq -r .headRefOid <<< "$live")
            if ! jq -e --arg h "$HEAD" --arg b "$BRANCH" --arg m "$BASE" '
                .state == "OPEN" and .isCrossRepository == false and .headRefOid == $h and .headRefName == $b and .baseRefName == $m
            ' <<< "$live" >/dev/null; then
                echo "write-verdict: --bind refused - PR #$PR must be open in this repo at $BRANCH -> $BASE, head $HEAD" >&2; exit 6
            fi
            if [ "$ROUTE_ID" != none ]; then
                [ -n "$GATE_NWO" ] && [ "$GATE_NWO" = "$WV_REPO" ] || { echo "write-verdict: --bind refused - wrong origin" >&2; exit 6; }
                in_reviewed node "$ANCHOR/scripts/lib/verify-judge-route.mjs" --bind-check "$ROUTE_ID" "$HEAD" "$PR" \
                    "$live_repo" "$BRANCH" "$BASE" "$bsrc" ${LANE_FLAG:+"$LANE_FLAG"} >&2 || exit 6
                [ "$(_go_sha256 < "$bsrc")" = "$BIND_SHA" ] || { echo "write-verdict: source changed during bind" >&2; exit 6; }
            fi
        fi
        if ! go_import_branch_nogos "$TRUST_DIR" "$PR" "$live_branch" "$SCOPE" "" "$trust_records" ||
            ! go_import_branch_nogos "$LANE_DIR" "$PR" "$live_branch" "$SCOPE" --lane "$lane_records"; then
            echo "write-verdict: cannot import branch NO-GOs" >&2; exit 7
        fi
    fi
fi
if [ "$PRBIND" -eq 1 ]; then
    go_nogo_after "$VERDICTS" "$PR" "$GATE_DIR" "$HEAD" >&2 || exit 6
    bindbody=$(mktemp "${TMPDIR:-/tmp}/write-verdict-bind.XXXXXX") || { echo "write-verdict: cannot create a temp file" >&2; exit 5; }
    trap 'rm -f "$bindbody" "$EV_SNAP"' EXIT
    bound_body_after_header "$bsnap" > "$bindbody"
    EVIDENCE=$bindbody
fi

REVIEWED=""
if [ -n "$BIND" ]; then
    if ! in_reviewed bash "$ANCHOR/scripts/cr/review-round.sh" trivial-descendant "$BIND" "$HEAD" >/dev/null 2>&1; then
        echo "write-verdict: --bind-reviewed refused - $HEAD is not a strict descendant of $BIND whose delta changes only test paths or comment lines (run from the repo under review); nothing written" >&2
        exit 2
    fi
    REVIEWED=$BIND
fi

if [ -n "$DNOOP" ]; then
    dn_noop=0 dn_real=0
    for dn_f in "$ROOT/$SCOPE/verdicts/$QID"/*.md; do
        [ -f "$dn_f" ] || continue
        # shellcheck disable=SC2016  # the backticks are literal verdict-line text
        grep -qxF -- '**GO** for head `'"$DNOOP"'`.' "$dn_f" 2>/dev/null || continue
        if grep -qx 'delta: no-op' "$dn_f" 2>/dev/null; then dn_noop=1; else dn_real=1; fi
    done
    if [ "$dn_noop" -eq 1 ] && [ "$dn_real" -eq 0 ]; then
        echo "write-verdict: --delta-noop refused - $DNOOP is itself a no-op record under $QID; a no-op is never a judged head, give the real judged head it rests on; nothing written" >&2
        exit 2
    fi
    declare -F go_trust_verdict >/dev/null 2>&1 || { echo "write-verdict: cannot load go_trust_verdict from scripts/lib/go-gate.sh - refusing" >&2; exit 3; }
    if ! dn_why=$(go_trust_verdict "$ROOT" "$QID" "$DNOOP" "$ANCHOR" "$PR" "$VREPO"); then
        echo "write-verdict: --delta-noop refused - the judged head has no GO from $QID: $dn_why" >&2
        exit 2
    fi
    dn_class=$(in_reviewed bash "$ANCHOR/scripts/handover/chief-kit/delta-class.sh" --qid "$QID" "$DNOOP" "$HEAD" 2>/dev/null) || dn_class=trust # swallow-ok: a failed classifier reads trust, which refuses, on this line
    if [ "$dn_class" != none ]; then
        echo "write-verdict: --delta-noop refused - delta-class.sh classifies $DNOOP..$HEAD as '$dn_class', not none; a judge must rule on it (run from the repo under review); nothing written" >&2
        exit 2
    fi
    if ! dn_main=$(in_reviewed go_clean_main_merge . "$DNOOP" "$HEAD"); then
        echo "write-verdict: --delta-noop refused - $dn_main; nothing written" >&2
        exit 2
    fi
    dn_th="" dn_tb=""
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HERE/../../lib/timeout-bin.sh" 2>/dev/null && dn_tb=${_TIMEOUT_BIN:-}
    # shellcheck source=scripts/lib/open-review-threads.sh
    # shellcheck disable=SC1091
    if ! . "$HERE/../../lib/open-review-threads.sh" 2>/dev/null \
        || ! dn_th=$(in_reviewed open_review_threads "$WV_OWNER" "$WV_NAME" "$PR" ${dn_tb:+"$dn_tb" -k 5 30} gh); then
        echo "write-verdict: WARNING - could not read the review threads of PR #$PR; this no-op GO is not checked against open threads (check-ci still refuses the merge over one)" >&2
    elif [ "${dn_th%%$'\n'*}" != 0 ]; then
        if [ "$THREADS_OK_SET" -ne 1 ]; then
            printf 'write-verdict: --delta-noop refused - PR #%s has %s unresolved review thread(s); a no-op GO is never signed over an open thread: read, answer and resolve each, or the chief names the override with --open-threads-ok "<reason>"; nothing written:\n%s' \
                "$PR" "${dn_th%%$'\n'*}" "${dn_th#*$'\n'}" >&2
            exit 2
        fi
        printf 'write-verdict: WARNING - no-op GO signed over %s unresolved review thread(s) on PR #%s, by the override (%s):\n%s' \
            "${dn_th%%$'\n'*}" "$PR" "$THREADS_OK" "${dn_th#*$'\n'}" >&2
        THREADS_NOTE="${dn_th%%$'\n'*} open, $THREADS_OK"
    fi
fi

if [ "$VERIFY_ROUTE" -eq 1 ]; then
    if [ "$ANSWER" = NO-GO ]; then
        echo "write-verdict: --verify-route ignored on a NO-GO (a veto is written whatever its provenance)" >&2
    else
        case "$SESSION" in
            t3:*) ;;
            *) echo "write-verdict: --verify-route checks a T3 judge's verdict: pass --thread-id <the judge's T3 thread>; nothing written" >&2; exit 2 ;;
        esac
        if [ "$PRBIND" -eq 1 ] || [ -n "$DNOOP" ] || [ "$LANE" -eq 1 ]; then
            echo "write-verdict: --verify-route checks a judged verdict, not --bind, --delta-noop or --lane; nothing written" >&2
            exit 2
        fi
        if [ "$ROUTE_ID" = none ]; then
            echo "write-verdict: a T3 judge GO needs --route-id <the route the judge was launched under>; nothing written" >&2
            exit 2
        fi
        if [ -z "$PROVIDER" ]; then
            echo "write-verdict: a T3 judge GO needs --provider <the judge thread's provider>; nothing written" >&2
            exit 2
        fi
        vr_args=("$ROUTE_ID" "$HEAD" "$SESSION" --model "$MODEL" --provider "$PROVIDER" --effort "$EFFORT")
        [ -z "$BRANCH" ] || vr_args+=(--branch "$BRANCH")
        [ -z "$PR" ] || vr_args+=(--pr "$PR")
        if ! vr_out=$(in_reviewed node "$ANCHOR/scripts/lib/verify-judge-route.mjs" "${vr_args[@]}" 2>&1); then
            printf '%s\n' "$vr_out" >&2
            echo "write-verdict: --verify-route refused - go.sh --trust-reviewed would refuse this T3 verdict; nothing written" >&2
            exit 2
        fi
    fi
fi

CEILINGS_BLOCK=""
if [ -n "$PR" ] && [ -z "$DNOOP" ]; then
    if [ ! -f "$ANCHOR/scripts/ledger/ceiling-lookup.sh" ]; then
        CEILINGS_BLOCK="CEILINGS: not read (no scripts/ledger/ceiling-lookup.sh at $ANCHOR)"
    else
        lk_rc=0
        CEILINGS_BLOCK=$(in_reviewed bash "$ANCHOR/scripts/ledger/ceiling-lookup.sh" --ids ${VREPO:+--repo "$VREPO"} --range "origin/main...$HEAD" </dev/null 2>/dev/null) || lk_rc=$?  # swallow-ok: a failed lookup is recorded as not read with its rc below
        case "$CEILINGS_BLOCK" in
            CEILINGS:*) ;;
            *) CEILINGS_BLOCK="CEILINGS: not read (ceiling-lookup.sh failed, rc=$lk_rc)" ;;
        esac
    fi
fi

dir=$ROOT
set -- "${SCOPE%%/*}" "${SCOPE#*/}" verdicts "$QID"
[ "$LANE" -eq 0 ] || set -- lane "$@"
for seg in "$@"; do
    dir="$dir/$seg"
    if [ -L "$dir" ]; then
        echo "write-verdict: refusing - '$dir' is a symlink" >&2
        exit 4
    fi
    if [ ! -d "$dir" ]; then
        mkdir "$dir" 2>/dev/null || { echo "write-verdict: cannot create '$dir'" >&2; exit 5; }
    fi
done
bound_name() {
    [ "${#NAME}" -gt 150 ] || return 0
    nb_h=$(printf '%s' "$NAME" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cksum; } | tr -d ' ' | cut -c1-16)
    NAME="$(printf '%s' "$NAME" | cut -c1-100)-$nb_h"
}
bound_name
TARGET="$dir/$NAME.md"

lockd="$dir/.write-verdict.lock"
tmpf=""
tries=0
# prim-ok: a bounded ~5 s try with an owner record and a recovery line at exit 5; with_lock waits without a deadline
until mkdir "$lockd" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -ge 50 ]; then
        owner=$(head -n 1 "$lockd/owner" 2>/dev/null)
        opid=$(printf '%s\n' "$owner" | sed -nE 's/^pid=([0-9]+) .*/\1/p')
        if [ -z "$owner" ]; then
            state="its owner is unrecorded (a writer killed before it recorded one)"
        elif [ -n "$opid" ] && ! kill -0 "$opid" 2>/dev/null; then
            state="held by $owner; pid $opid is not running, so the lock is stale"
        else
            state="held by $owner; that writer may still be running - wait for it"
        fi
        echo "write-verdict: '$lockd' is held: $state" >&2
        echo "write-verdict: once no writer is running, recover with: rm -r '$lockd'" >&2
        exit 5
    fi
    sleep 0.1
done
trap 'rm -f "$tmpf" "$bindbody" "$EV_SNAP" "$lockd/owner"; rmdir "$lockd" 2>/dev/null' EXIT
printf 'pid=%s at=%s\n' "$$" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$lockd/owner" 2>/dev/null || true
if [ "$PRBIND" -eq 0 ] && [ -n "${EVIDENCE_ORIG:-}" ]; then
    if [ -L "$EVIDENCE_ORIG" ] || [ ! -f "$EVIDENCE_ORIG" ] || ! cmp -s "$EVIDENCE_ORIG" "$EV_SNAP"; then
        echo "write-verdict: evidence file '$EVIDENCE_ORIG' changed while acquiring the verdict lock - refusing" >&2
        exit 2
    fi
fi

while [ -f "$TARGET" ] && [ ! -L "$TARGET" ]; do
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    old=$(tr -d '\r' < "$TARGET" 2>/dev/null | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF { print; exit }' \
        | sed -nE 's/^\*\*NO-GO\*\* for head `([0-9a-f]{40})`\.?$/\1/p')
    if [ -z "$old" ] || [ "$old" = "$HEAD" ]; then
        break
    fi
    if [ "$LANE" = 1 ] && [ -z "$PR" ] && [ "$ANSWER" = GO ]; then
        go_verdict_mac_ok "$TARGET" "$SCOPE" "$QID" lane || exit 4
        archive="$dir/lane-$old.md"
        [ ! -L "$archive" ] || exit 4
        tmpf=$(mktemp "$dir/.lane.XXXXXX") || exit 5
        printf '%s' "$GO_VERDICT_SNAP" | sed '$d' > "$tmpf" || exit 5
        old_mac=$(go_verdict_mac "$SCOPE" "$QID" "lane-$old" < "$tmpf") || exit 5
        printf 'mac: %s\n' "$old_mac" >> "$tmpf" || exit 5
        if [ -e "$archive" ]; then
            cmp -s "$tmpf" "$archive" && rm -f "$tmpf" || exit 4
        else
            # prim-ok: publish the signed veto before lane.md can be replaced
            mv "$tmpf" "$archive" || exit 5
        fi
        break
    fi
    NAME="$NAME-$HEAD"
    bound_name
    TARGET="$dir/$NAME.md"
done
if [ -L "$TARGET" ] || { [ -e "$TARGET" ] && [ ! -f "$TARGET" ]; }; then
    echo "write-verdict: refusing - '$TARGET' is a symlink or not a regular file" >&2
    exit 4
fi

if [ "$CAUSE_SET" -eq 1 ]; then
    cause_why=""
    case "$CAUSE" in
        ci|outside-code|authority|thin-question)
            # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
            if [ "$CAUSE" != authority ] && [ "$(printf '%s' "$classes" | tr -d '[:blank:]')" != other ]; then
                cause_why="the class set is not exactly other"
            elif tr -d '\r' < "$EVIDENCE" | grep -q '^finding:'; then
                cause_why="the evidence carries a finding: line"
            elif [ -f "$TARGET" ] && tr -d '\r' < "$TARGET" | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF { print; exit }' \
                    | grep -qE '^\*\*NO-GO\*\* for head `'"$HEAD"'`\.?$'; then
                old_cause=$(go_nogo_cause "$SCOPE" "$QID" "$NAME" < "$TARGET")
                case "$old_cause" in
                    ci|outside-code|thin-question) ;;
                    authority) [ "$CAUSE" = authority ] || cause_why="it replaces a same-head authority NO-GO in $TARGET, which needs an operator ruling to lift" ;;
                    *) cause_why="it replaces a same-head NO-GO in $TARGET whose cause is not ci, outside-code, authority or thin-question" ;;
                esac
            fi ;;
        defect) ;;
        *) cause_why="not one of ci, outside-code, authority, thin-question, defect" ;;
    esac
    if [ -n "$cause_why" ]; then
        echo "write-verdict: --cause $CAUSE recorded as defect ($cause_why)" >&2
        CAUSE=defect
    fi
fi

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
for f in "$dir"/*.md; do
    [ "$ANSWER" = GO ] || break
    [ -f "$f" ] || continue
    line=$(tr -d '\r' < "$f" 2>/dev/null | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF { print; exit }')
    word=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `[0-9a-f]{40}`\.?$/\1/p')
    head=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\2/p')
    if [ -z "$word" ] || [ -z "$head" ]; then
        echo "write-verdict: refusing - '$f' does not parse as a verdict (go.sh would refuse the qid); fix or remove it first" >&2
        exit 4
    fi
    if [ "$head" = "$HEAD" ] && [ "$word" = NO-GO ]; then
        echo "write-verdict: refusing - '$f' already rules NO-GO for head $HEAD; a GO never overrides a veto" >&2
        exit 4
    fi
    if [ "$head" = "$HEAD" ] && [ "$f" = "$TARGET" ]; then
        if ! go_verdict_snapshot "$f" || ! old_route=$(go_verdict_route_id "$GO_VERDICT_SNAP"); then
            echo "write-verdict: cannot read the existing route evidence for head $HEAD" >&2
            exit 4
        fi
        if [ "$old_route" != none ] && [ "$old_route" != "$ROUTE_ID" ]; then
            echo "write-verdict: refusing to change the existing route id for head $HEAD; have an independent judge record a fresh verdict under a new qid, then pass that qid to go.sh --trust-reviewed" >&2
            exit 4
        fi
    fi
done

sup_refuse() {
    echo "write-verdict: --supersedes refused - $1; nothing written" >&2
    exit 2
}
if [ -n "$SUPERSEDES" ]; then
    sup_vd="$ROOT/$SCOPE/verdicts" sup_named="" sup_qids="" sup_auth=0
    while IFS= read -r sup_e; do
        [ -n "$sup_e" ] || continue
        sup_q=${sup_e%%/*}; sup_rest=${sup_e#*/}; sup_n=${sup_rest%%:*}; sup_s=${sup_rest#*:}
        if [ "$sup_e" != "$sup_q/$sup_n:$sup_s" ] || ! go_supersede_entry_ok "$sup_q" "$sup_n" "$sup_s"; then
            sup_refuse "'$sup_e' is not <qid>/<name>:<sha256>"
        fi
        case "$sup_q" in go-pr-*) sup_refuse "'$sup_e' names a chief GO qid (go-pr-*), never a judge's NO-GO" ;; esac
        [ "$sup_q" != "$QID" ] || sup_refuse "'$sup_e' names this record's own qid $QID: a qid never flips its own NO-GO"
        sup_f="$sup_vd/$sup_q/$sup_n.md"
        sup_recs=$(go_nogo_records "$sup_vd/$sup_q" "$PR") || sup_refuse "cannot read the NO-GOs of $sup_q: $sup_recs"
        printf '%s\n' "$sup_recs" | grep -qxF -- "$sup_f $HEAD" || sup_refuse "$sup_f is not a NO-GO of $sup_q for head $HEAD on PR $PR"
        go_verdict_snapshot "$sup_f" || sup_refuse "$sup_f cannot be read whole"
        sup_snap=$GO_VERDICT_SNAP
        [ "$(printf '%s' "$sup_snap" | go_record_sha256)" = "$sup_s" ] \
            || sup_refuse "$sup_f no longer hashes to $sup_s: it changed after the brief pinned it, so the chief re-briefs"
        sup_c=$(printf '%s' "$sup_snap" | go_nogo_cause "$SCOPE" "$sup_q" "$sup_n")
        case "$sup_c" in
            ci|outside-code|thin-question) ;;
            authority) sup_auth=1 ;;
            *) sup_refuse "$sup_f has cause $sup_c: only a ci, outside-code, authority or thin-question NO-GO can be superseded" ;;
        esac
        sup_named="$sup_named$sup_q $sup_n"$'\n'
        sup_qids="$sup_qids$sup_q"$'\n'
        SUP_LINES="${SUP_LINES}supersedes: $sup_e"$'\n'
    done <<< "$SUPERSEDES"
    if [ "$sup_auth" -eq 1 ]; then
        [ "$RULING_SET" -eq 1 ] || sup_refuse "a named NO-GO has cause authority: pass --ruling <decision id> of the operator ruling that settles it"
        go_ruling_held "$ROOT/$SCOPE/specs/decisions/rulings-in-force.jsonl" "$RULING" "$PR" "$GATE_DIR" "${VREPO:-}" \
            || sup_refuse "decision $RULING must be an in-force ruling in the rulings ledger of $ROOT/$SCOPE that names the ticket of PR $PR; it is absent, not in force, names another ticket, or names no ticket"
        SUP_LINES="${SUP_LINES}ruling: $RULING"$'\n'
    elif [ "$RULING_SET" -eq 1 ]; then
        sup_refuse "--ruling backs an authority NO-GO and none of the named NO-GOs has that cause"
    fi
    sup_uq=$(printf '%s' "$sup_qids" | LC_ALL=C sort -u) || sup_refuse "cannot list the named qids"
    [ -n "$sup_uq" ] || sup_refuse "no entry names a qid"
    while IFS= read -r sup_q; do
        [ -n "$sup_q" ] || continue
        sup_recs=$(go_nogo_records "$sup_vd/$sup_q" "$PR") || sup_refuse "cannot read the NO-GOs of $sup_q: $sup_recs"
        while IFS= read -r sup_l; do
            [ -n "$sup_l" ] || continue
            [ "${sup_l##* }" = "$HEAD" ] || continue
            sup_n=${sup_l% *}; sup_n=${sup_n##*/}; sup_n=${sup_n%.md}
            printf '%s' "$sup_named" | grep -qxF -- "$sup_q $sup_n" || sup_refuse "${sup_l% *} is another NO-GO of $sup_q for head $HEAD that the GO does not name"
        done <<< "$sup_recs"
        tr -c 'A-Za-z0-9._-' '\n' < "$EVIDENCE" | grep -qxF -- "$sup_q" || sup_refuse "the evidence does not name $sup_q; say why its NO-GO no longer holds at this head"
    done <<< "$sup_uq"
fi

WV_ORIGIN=""
if [ -n "$BRANCH" ] && [ -z "$PR$VREPO" ] && [[ $SESSION == t3:* ]]; then
    WV_ORIGIN=$(go_origin_slug "$GATE_DIR" --qualified) || WV_ORIGIN=""
    if [ "$ANSWER" = GO ] && { [ -z "$WV_ORIGIN" ] || [ "$(git_clean -C "$GATE_DIR" remote get-url --all origin | grep -c .)" != 1 ]; }; then
        echo "write-verdict: a T3 judge's branch GO signs the repository it is for, and the remote 'origin' of $GATE_DIR does not name exactly one <host>/<owner>/<name>; look with: git -C $GATE_DIR remote get-url --all origin, correct it and sign again; nothing written" >&2
        exit 2
    fi
fi
tmpf=$(mktemp "$dir/.write-verdict.XXXXXX") || { echo "write-verdict: cannot create a temp file in '$dir'" >&2; exit 5; }
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
if ! {
    printf '# VERDICT %s - %s\n\n' "$QID" "$NAME" &&
    printf 'writer-session: %s\n' "$SESSION" &&
    printf 'written-at: %s\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" &&
    printf '## Verdict\n\n**%s** for head `%s`.\n\n' "$ANSWER" "$HEAD" &&
    { [ -z "$PR" ] || printf 'pr: %s\n' "$PR"; } &&
    { [ -z "$VREPO" ] || printf 'repo: %s\n' "$VREPO"; } &&
    { [ -z "$BRANCH" ] || printf 'branch: %s\n' "$BRANCH"; } &&
    { [ -z "$WV_ORIGIN" ] || printf 'origin: %s\n' "$WV_ORIGIN"; } &&
    { [ -z "$BASE" ] || printf 'base: %s\n' "$BASE"; } &&
    { [ -z "$PRIOR" ] || printf 'prior: %s\nflipped: %s\n' "$PRIOR" "$([ "$PRIOR" = "$ANSWER" ] && echo n || echo y)"; } &&
    { [ "$CAUSE_SET" -eq 0 ] || printf 'nogo-cause: %s\n' "$CAUSE"; } &&
    { [ -z "$SUP_LINES" ] || printf '%s' "$SUP_LINES"; } &&
    printf 'model: %s\neffort: %s\n' "$MODEL" "$EFFORT" &&
    { [ -z "$PROVIDER" ] || printf 'provider: %s\n' "$PROVIDER"; } &&
    printf 'route_id: %s\n' "$ROUTE_ID" &&
    { [ "$BY_GITHUB" -eq 0 ] || printf 'tests-by-github: yes\n'; } &&
    { [ -z "$SKIPS" ] || awk 'NF {print "suite-skip: " $0}' <<< "$SKIPS"; } &&
    { [ -z "$ROUTE_SESSION" ] || printf 'route-session: %s\n' "$ROUTE_SESSION"; } &&
    { [ "$LANE" -eq 0 ] || printf 'lane-rubric: R1-R4\n'; } &&
    { [ -z "$BIND_FROM" ] || printf 'bound-from: %s\nbound-source-sha256: %s\nbound-pr-head: %s\nbound-by: write-verdict --bind; no new judgement\n' "$BIND_FROM" "$BIND_SHA" "$BIND_PRHEAD"; } &&
    { [ -z "$DNOOP" ] || printf 'delta: no-op\ndelta-judged: %s\ndelta-class: none\ndelta-main: %s\n' "$DNOOP" "$dn_main"; } &&
    { [ -z "$THREADS_NOTE" ] || printf 'open-threads-ok: %s\n' "$THREADS_NOTE"; } &&
    printf '\n' &&
    { [ -z "$REVIEWED" ] || printf 'reviewed-head: %s\nbound-by: write-verdict --bind-reviewed; the delta from the reviewed head is test-path-only or comment-only\n\n' "$REVIEWED"; } &&
    { [ -z "$CEILINGS_BLOCK" ] || printf '%s\n\n' "$CEILINGS_BLOCK"; } &&
    cat "$EVIDENCE" &&
    { [ -z "$(tail -c 1 "$EVIDENCE")" ] || printf '\n'; }
} > "$tmpf"; then
    echo "write-verdict: writing '$TARGET' failed" >&2
    exit 5
fi
if MAC=$(go_verdict_mac "$SCOPE" "$QID" "$NAME" < "$tmpf"); then
    SIGNED=1
elif [ "$ANSWER" = NO-GO ]; then
    echo "write-verdict: warning - NO-GO written without a mac (no readable GO key); it vetoes but buys no delta round" >&2
    SIGNED=0
else
    echo "write-verdict: cannot sign the verdict - no readable GO key at $(go_key_file) (go.sh mints it on the chief's first GO), or openssl is missing; nothing written" >&2
    exit 3
fi
# prim-ok: the verdict is staged in a file because the mac signs its bytes, then the mac line is appended before the rename
if { [ "$SIGNED" -ne 1 ] || printf 'mac: %s\n' "$MAC" >> "$tmpf"; } && mv -f "$tmpf" "$TARGET"; then
    :
else
    echo "write-verdict: writing '$TARGET' failed" >&2
    exit 5
fi
# the evidence sat in a judge dir (<judge scratch root>/j<PR>[a-z]/...): the verdict is
# written, so release that dir to tmp-reap.sh even while its holder (an in-process judge shares
# the chief's pid) lives. only the PR's own dir (j<PR> or j<PR><a-z>, the --pr value)
# is released; another PR's judge dir that held the evidence is left to its own verdict.
# Best effort: the verdict is already on disk.
jd_seg=${EVIDENCE_ORIG#"$SCRATCH"/}; jd_seg=${jd_seg%%/*}
case "${PR:+$jd_seg}" in
    "j$PR"|"j$PR"[a-z])
        { [ -L "$SCRATCH/$jd_seg/.verdict-written" ] || : > "$SCRATCH/$jd_seg/.verdict-written"; } 2>/dev/null || true ;;
esac
if [ -n "$THREAD_ID" ] && [ -n "$EVIDENCE_ORIG" ]; then
    t3_rhash=$(printf '%s' "$THREAD_ID" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -d' ' -f1 | cut -c1-16) # swallow-ok: an empty hash skips best-effort .verdict-written release; the verdict is already on disk
    t3_rpre=$(printf '%s' "$THREAD_ID" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' | sed -E 's/^-+//; s/-+$//; s/-+/-/g' | cut -c1-16)
    t3_rpre=${t3_rpre%-}
    [ -n "$t3_rpre" ] || t3_rpre=thread
    if [ "${#t3_rhash}" -eq 16 ] && [ "$jd_seg" = "t3-${t3_rpre}-${t3_rhash}" ]; then
        { [ -L "$SCRATCH/$jd_seg/.verdict-written" ] || : > "$SCRATCH/$jd_seg/.verdict-written"; } 2>/dev/null || true
    fi
fi
if [ -n "$RESIDUAL_OF" ]; then
    if [ -n "${WV_JIRA_CMD:-}" ]; then
        wv_jira=$WV_JIRA_CMD
    else
        wv_jira="node ${HIMMEL_REPO:-$_ah_d/../../..}/scripts/jira/dist/index.js"
    fi
    for wv_key in $(filed_residual_keys "$EVIDENCE"); do
        [ "$wv_key" = "$RESIDUAL_OF" ] && continue
        # shellcheck disable=SC2086  # wv_jira is a command plus its script path
        JIRA_PROJECT_KEY=${wv_key%%-*} $wv_jira edit "$wv_key" --residual-of "$RESIDUAL_OF" >/dev/null 2>&1 ||
            echo "write-verdict: warning - could not stamp $wv_key as a residual of $RESIDUAL_OF; run 'jira edit $wv_key --residual-of $RESIDUAL_OF' by hand" >&2
    done
fi
case "$ANSWER" in GO) gs_step=judge-yes ;; NO-GO) gs_step=judge-no ;; *) gs_step="" ;; esac
if [ -n "$gs_step" ] && [[ "$BRANCH" =~ [Hh][Ii][Mm][Mm][Ee][Ll]-([0-9]+) ]]; then
    gs_ticket="HIMMEL-${BASH_REMATCH[1]}"
    # shellcheck source=scripts/lib/go-step-record.sh
    if . "$_ah_d/../../lib/go-step-record.sh" 2>/dev/null; then  # swallow-ok: recording a step is advisory and never blocks a verdict
        go_step_record "$gs_ticket" "${PR:-0}" "$HEAD" "$gs_step" "$TARGET"
    fi
fi
printf '%s\n' "$TARGET"

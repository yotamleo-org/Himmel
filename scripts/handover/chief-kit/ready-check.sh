#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/handover/chief-kit/ready-check.sh — mechanize the chief's READY
# verification. Chief A ran this same
# checklist by hand ~12 times on 2026-09-18 with zero variance; the fleet cap
# doubling (4 -> 8) doubles the READYs per hour, so it is worth a script.
#
# Read-only except the shared PR snapshot cache, which it refreshes (TTL 0:
# every run reads the PR live, never a same-head cached snapshot). Prints one
# line per check, then READY-CHECK PASS|FAIL. It does
# NOT read the three-dot diff — that judgement call stays the chief's own,
# and the script says so on its last line.
#
# Usage: ready-check.sh [--contract yes|no] [--observe] [--require-contract] <pr-number> <full-40-hex-head-sha>
#        ready-check.sh --only 7 <pr-number>
#   --only 7 is a worker's own look at its PR body before READY, the same code the
#   chief runs: the user-summary check 24 and the conflicts check 20 on the PR's head.
#   Prints COVERAGE-LINT PASS|FAIL.
#        ready-check.sh --owner-review [--deadline <s>] <pr-number>...
#   --owner-review prints, per PR, owner-review: required (owed|satisfied|changes-requested|blocked: why),
#   not-required (rule-a|no-rule: why) or unknown (snapshot|required-set|gate|gate-mismatch: why): whether a
#   GitHub code-owner approval is owed. Exit 2 when any line is unknown (--deadline <s>, default 120, bounds the run).
#   The full run prints the same line (bounded at 20 s) after the three-dot-diff line; it never moves the verdict.
#   --contract yes|no names the merge contract for check 17: yes when the merge
#   completes the ticket (merge-on-green.sh --jira-transition), no for a partial
#   merge. A keyed title with no --contract FAILs by default. --observe opts
#   into a warn-only read for callers that write no GO. --require-contract
#   stays accepted for compatibility (go.sh, ready-go.sh, auto-go.sh pass it).
#
# Checks:
#   1. Shared snapshot: headRefOid == <head-sha> (full 40 chars); mergeStateStatus
#      == CLEAN (retries briefly on UNKNOWN — a transient GitHub computation
#      state, not a verdict; a re-read waits 5 s for a peer's snapshot lock and
#      a failed one keeps the last good read). A failed snapshot read prints the
#      lib's reason under item 1.
#   2. statusCheckRollup: every check IDENTITY's LATEST run is COMPLETED with
#      conclusion SUCCESS/SKIPPED/NEUTRAL (CheckRun), or state SUCCESS
#      (StatusContext) — a superseded run (e.g. an earlier CANCELLED run
#      before a later SUCCESS) is not judged. A CANCELLED row of an older
#      run is also dropped when a newer run of the same workflow is wholly
#      green (read from the run id in detailsUrl); no other state is dropped
#      that way. Identity =
#      CheckRun name + workflowName when present, else StatusContext
#      context. Read via --json, never `gh pr checks` text (a green check
#      whose name contains a space mislabels under naive text parsing).
#      The check run named exactly `knockout` only reports: its state never counts (non-gating-contexts.txt).
#      Every heavy job starts with the push (keep CI_GO_GATE off). With the
#      CI_GO_GATE repository variable on, a FAIL here also prints the
#      `CR-FIRST HOLD <reason> <age>` lines of scripts/lib/cr-first-release.sh
#      while no heavy job runs at the head
#      (read-only: no label written); variable off or unset: nothing is added.
#   3. GraphQL unresolved review threads == 0. The snapshot follows every
#      page with cursor/hasNextPage guards and the same 50-page ceiling as
#      check-ci.sh; a >100-thread PR cannot silently short-circuit to PASS. 3b: a resolved CodeRabbit thread with no non-bot reply in its last five comments FAILs (path:line, thread id).
#   4. NOTE only: the readings (critic or judge) the review log holds for <head-sha>, or
#      "no reading recorded for this head". It refuses nothing; the chief weighs it.
#   (5 and 6, the trailers and the ticket ids, are checked by the CI jobs that item 2 reads.)
#   9. A PR that changes a plugin bumps that plugin's version (same
#      rule as check-plugin-drift.sh --bump-required): the manifest version must
#      be strictly above CURRENT origin/main's, or equal to it when the plugin
#      is at the merge-base, the PR raised it from there, main moved it only
#      from that same old to that same new version, and no first-parent commit
#      since the merge-base touched VERSION. A bump with no other file change in
#      that plugin is refused. A release cut (a PR that changes the root VERSION
#      file) must version every plugin it touches strictly above main, bump-only
#      included. Fetches origin/main and the PR
#      head (refs/pull/<n>/head) into the caller's repo; a PR touching no
#      plugin never reaches git. Any fetch/read failure FAILs.
#  10. Workflow dispatch: every .github/workflows/*.yml the PR
#      changes needs a completed, successful workflow_dispatch run at the PR
#      head sha (`gh run list --workflow <wf> --event workflow_dispatch
#      --commit <head>`), since ci.yml has no push trigger and the mode main
#      runs is otherwise never tested pre-merge. The FAIL line prints the exact
#      `gh workflow run` command. A dispatch run that FAILED at the head still
#      passes, as a PRE-EXISTING line, when the default branch's latest
#      completed scheduled/push run of the same workflow is red and every failed
#      job of the PR's run is explained: it ended `failure`, the run log names a
#      failed suite for it (the runner's own `[FAIL] <suite> (` / `[CAP
#      EXCEEDED] <suite> (` line), and each of its failed steps in the jobs JSON
#      is on WF_SUITE_STEPS; and every such suite also failed in some job of
#      main's run (a re-shard moves suites), compared as a whole string. A job on
#      WF_DERIVED_JOBS whose only failed step is its listed step passes beside
#      explained jobs when main failed it too. A suite red only on the PR FAILs
#      and is named with its job. Any other failed job (an unreadable log, a
#      cancelled or timed-out job, no failed suite, no or an unlisted failed
#      step, steps missing) FAILs with `UNRESOLVED:` naming the job and why;
#      ci.yml has no rows on those lists, so its red runs never pass. A head
#      with no dispatch run of its own passes the same way on a failed dispatch
#      run of the PR branch at an ANCESTOR of the head, when the PR's own change
#      to every file it touches is the same at that ancestor and at the head
#      (the head only merges main forward): the file is the same blob, or its
#      patch from the merge-base with origin/main has the same `git patch-id
#      --verbatim` (whitespace counts) at both (main edited another hunk). The old path of every rename
#      is held to the same test; an unreadable merge-base, diff or patch id
#      counts as changed. The PASS line names the ancestor sha and run id.
#      The PASS line carries the dispatch run ids. macos-cadence.yml also passes on a
#      dispatch run at the head that names its suites (run-name `macos-cadence
#      suites: <paths>`, the workflow's `suites` input) when the run's log shows
#      `[PASS] <suite>` for EVERY named suite, however red the rest of the run is;
#      the PASS line prints each suite. A named suite that failed or never ran
#      FAILs and is named. A changed workflow with no workflow_dispatch
#      trigger FAILs unless listed in WF_DISPATCH_EXEMPT below. Non-workflow
#      PRs are unaffected.
#  11. Added-but-unwired: every file the PR ADDS (status A only, so existing debt
#      never fails) that is a hook (scripts/hooks/*), a script (scripts/** with
#      an exec bit or a .sh/.mjs/.js/.ts/.py name), a skill (SKILL.md) or a suite
#      (test-*.sh, *.test.*) must be reached by some wiring at the PR head. What
#      counts as wired per kind is documented in
#      scripts/testing/check-added-unwired.sh, which this item calls. Fixture
#      paths are standalone by design.
#
# 12. Trust path: trust_path_check (scripts/lib/go-gate.sh, shared with
#      merge-on-green and ready-go) against the PR's files and the default
#      branch's scripts/ci/ci-trust-paths.txt. Prints `TRUST-PATH: yes|no` just
#      before the READY-CHECK line; go.sh refuses a plain GO on `yes`. A refusal
#      (unreadable list, unresolvable default branch, moved head) FAILs and prints
#      no TRUST-PATH line. The anchor is the primary checkout of the script's own
#      tree (git rev-parse --git-common-dir), so a run from a linked worktree
#      judges as a run from the primary does; READY_CHECK_ANCHOR (tests) replaces it.
#
# 13. RED then GREEN: a PR that changes code carries one body line naming RED, then
#      GREEN (case-sensitive, whole words). Exempt: a doc-only PR (the filter of
#      scripts/lib/attest-trailers.sh: *.md/*.txt, docs/**, handovers/**) and a Dependabot
#      dependency-only PR. An unreadable file list FAILs. Not part of `--only 7`.
#
# 15. CodeRabbit rate-limited, WARN only: a head whose CodeRabbit status
#      is success + "Review rate limited" prints one [WARN] line saying no review was
#      posted. Never a FAIL, never the marker or the exit code; nothing prints for any
#      other state or an unreadable status. Not part of `--only 7`.
# 16. outside-PR full review: for an outside PR (a fork, a deleted author, or a
#      non-Bot author not in scripts/ci/ticket-id-internal-authors.txt; the same
#      predicate `--outside <pr>` prints as `outside-pr: yes|no`, exit 2 when the
#      snapshot is unreadable), every record must sit at the head itself, keyed to
#      headRefName: 16b a full round-scope row, 16c the latest `lint` CheckRun of
#      workflow CI SUCCESS, 16d no path under scripts/ci/outside-lint-surface.txt,
#      16e no open or non-maintainer-resolved thread and check-ci.sh --threads-only
#      green, 16f an impacted row with rc 0 and skip_n 0, 16g a ran blast row when
#      scripts/cr/blast-scope.cjs says the diff touches the scope; for an author not
#      in ~/.himmel/outside-contributors.json, 16h no CodeRabbit failure or error status (a running,
#      missing, skipped or rate-limited one is a note) and 16i a passed security audit (scripts/lib/outside-contributors.sh). CR_* overrides
#      are unset for 16e and 16h. Prints nothing for any other PR. Not part of `--only 7`.
#
# 17. Merge contract: a PR title with a [KEY] (ticket_key_from_title, the merge's reader) needs `--contract`;
#      without it this FAILs by default and warns with --observe. With `--contract no` the PR body is read
#      through the anchor's scripts/lib/pr_remainder.py: nothing left, or everything on other tickets, is a
#      NOTE; an `owed` line the merge cannot store, a missing reader or no answer FAILs. Not part of `--only 7`.
#
# 18. Open findings, the merge's gates 4 and 4b read at GO time: the head the
#      merge gates on can be an earlier round head (a judge GO moves it), where an Important
#      nobody ruled blocks a PR whose tip has green rows. This runs scripts/cr/
#      clear-review-marker.sh --check-findings (the merge's own ledger verdict, nothing
#      written) at the PR head as the merge reads it now and as it reads it once the GO
#      exists (--assume-go); a blocking finding, an undecided one, a malformed ledger, a
#      review log that is missing or that an import has not finished, an
#      unreadable branch or any other exit FAILs. Not part of `--only 7`.
#
# 19. Current base: interaction_call (scripts/lib/interaction-call.sh, the merge's own gate) says whether
#      main moved in a way that needs a joint test run. In shadow or observe a refusal is a WARN with
#      the next command; else it FAILs. An unreadable gate or base counts as a refusal. Not part of `--only 7`.
#
# 20. Conflicts resolved: the anchor's scripts/eval/conflicts/conflicts.py detect lists each
#      file a merge commit in origin/main..head resolved by hand. A file with no
#      `- <path> vs #<n>: <note>` line under the body's `## Conflicts resolved` is a NOTE;
#      an `ours` resolution WARNs and names the other PR. A detection that cannot run WARNs. Part of
#      `--only 7`, on the PR's head.
#
# 22. Lane gate: a Codex-built PR is ready only with a judge's GO or a signed lane verdict for its exact
#      head. The PR is Codex-built when its head branch is `codex/*`, or when a line of
#      <cache>/launch-logs/*.log that starts `headed-arm-worker: ` carries the tokens
#      `role=worker`, `branch=<head branch>` and `repo=<the anchor's bucket>` (exact tokens,
#      found with one `grep -rlF`) with `lane=claudex` or `lane=codex`
#      (scripts/cr/lane-classify.sh lane_classify_record). Such a PR passes when a judge that is no author ruled GO at exactly <head>, or when
#      go_trust_verdict accepts `<go root>/lane` for qid `lane-pr<PR>` at <paper head> (see 25) and every
#      GO record for <paper head> there carries the signed header lines `lane-rubric: R1-R4` and
#      `model: claude-…` and no `delta:` line (write-verdict.sh --lane writes it; no
#      merge-trust reader reads under `<go root>/lane/`). No matching line PASSes as
#      Claude-built, saying so; an unreadable launch-logs dir, an unloadable classifier,
#      or a go root or scope that cannot be resolved FAILs. With nothing to classify no
#      library is loaded. Not part of `--only 7`.
#
# 23. Core on the real PR: every path the PR touches, the new names from
#      the files list check 9 reads plus the old names of renamed files from the same
#      reading, goes to the jira CLI's `release core-check --paths --key --core-paths --mirror` for
#      every [KEY] of the title (ticket_keys_from_title), with scripts/ci/core-paths.txt of this
#      script's tree and the project's mirror (jira_mirror_dir), through scripts/lib/core-spec-lines.sh; a CORE answer then needs
#      `release spec-check` to say `SPEC ok`. NOT-CORE, a signed spec and BYPASS pass; CORE with
#      NO-SPEC or SPEC-STALE and BYPASS-NEEDS-SPEC FAIL naming the key and the first core path or
#      `label core`; UNKNOWN FAILs as unread, naming `jira mirror`; an error, no output or any other
#      word (or a path holding a comma) FAILs as unread, naming why. The worst key decides. A title with no
#      key passes only for a Dependabot dependency-only PR (dep_pr_generated) and FAILs
#      otherwise. No --change-class, no mirror sync, nothing written. Not part of `--only 7`;
#      `--observe` does not demote it.
#
# 24. User summary: the PR body (cov_body) must open with a `## User summary` of at least 5
#      plain words (scripts/lib/pr_user_summary.py); a rejection or a missing helper FAILs, a Dependabot
#      dependency-only PR (dep_pr_generated) passes without one. Part of `--only 7`.
#
# 25. Evidence: when scripts/evidence/required.sh decide asks for it (Proof of a title key, changed paths), a trusted before-and-after comment for the paper head must exist. Not part of `--only 7`. The paper head of 22 and 25 is <head>, or an earlier head on its first-parent line when only clean merges of main lie between (go_clean_main_merge) and the merged main commit is in the base GitHub names.
# 25e. Journeys: when the jira mirror Proof of a title key or a changed path asks for a browser or machine journey (scripts/evidence/required.sh e2e), it must have passed at <head>. Not part of `--only 7`.
#
# Owner/repo are derived from `gh repo view --json owner,name`, never hard-
# coded (so this runs the same in any clone/fork). It writes no CR ledger rows,
# no GO files and no PR comments. Its writes are: `git fetch` into the repo it runs in
# (pr_fetch updates refs/remotes/origin/main and, when the head is not there, fetches
# refs/pull/<pr>/head, so it runs in a checkout where that is fine) and temp dirs
# (removed on exit).
#
# Exit codes:
#   0 — READY-CHECK PASS
#   1 — READY-CHECK FAIL (one or more checks failed)
#   2 — usage, or cannot evaluate: gh/jq missing, repo/PR unreadable, a read GitHub refused or
#       stalled (the one QUOTA-PAUSE / GH-STALL line, no rows, a marker for the waiter), or the
#       READY_CHECK_DEADLINE cut (nothing was judged). A FAIL row from a refused read is never exit 1.
#
# Platform guard: POSIX bash 3.2+, same as go.sh. No mapfile.
set -u

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC_START=$(date +%s)

ledger_grep() {
    local f="$1" p q; local -a pargs=()
    shift
    for p in "$@"; do
        if [ "${READY_CHECK_LEDGER_PREFILTER:-1}" = 0 ] || ! [[ $p =~ ^([A-Za-z0-9._/@+=-]+|pr:[0-9]+)$ ]]; then
            cat -- "$f" # read-sink-ok: the CR ledger path the caller resolved
            return 0
        fi
        if [[ $p == pr:* ]]; then
            pargs+=(-e "\"pr\"[[:space:]]*:[[:space:]]*${p#pr:}([^0-9.]|\$)")
            continue
        fi
        q=${p//./\\.}
        q=${q//+/\\+}
        pargs+=(-e "$q" -e "${q//\//\\\\/}")
    done
    [ "${#pargs[@]}" -gt 0 ] || { cat -- "$f"; return 0; } # read-sink-ok: the CR ledger path the caller resolved
    LC_ALL=C grep -aiE "${pargs[@]}" -- "$f" || [ "$?" -eq 1 ]
}

anchor_primary() {
    local a="${READY_CHECK_ANCHOR:-}"
    if [ -z "$a" ]; then
        a=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
            git -C "$SELF_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || a=""  # swallow-ok: fallback uses SELF_DIR relative root
        case "$a" in
            */.git) a="${a%/.git}" ;;
            *) a=$(cd "$SELF_DIR/../../.." && pwd) ;;
        esac
    fi
    printf '%s' "$a"
}

print_header() {
    awk '
        !/^#/ { past = 1 }
        match($0, /^# (verify|mutate|tools|capture):/) {
            key = substr($0, 3, RLENGTH - 3)
            if (past || (key in seen && key != "mutate")) { bad = key; exit }
            if (key in seen) again = 1
            seen[key] = 1
            val = substr($0, RLENGTH + 1)
            gsub(/^[ \t]+|[ \t\r]+$/, "", val)
            if (key == "verify" && val ~ /^refactor\t/) { bad = key; exit }
            if (key == "verify") cls = val
            if (key == "mutate" && val == "") { bad = key; exit }
            out = out key "\t" val "\n"
        }
        END {
            if (bad == "" && again && cls != "refactor") bad = "mutate"
            if (bad != "") { print "EVIDENCE-REFUSED header-invalid " bad > "/dev/stderr"; exit 2 }
            printf "%s", out
        }' "$1"
}

_rcd_report() {
    local tok="" bucket="" why="" first=1 lib
    [ -s "${1:-}" ] || return 1
    lib="$(cd "$SELF_DIR/../../lib" && pwd)"
    while read -r tok bucket why; do
        [ -n "$why" ] || continue
        (
            # shellcheck source=../../lib/gh-quota.sh
            . "$lib/gh-quota.sh" 2>/dev/null || exit 0
            [ "$first" -eq 0 ] || ghq_line "$tok" "$bucket" ready-check.sh "$why"
            [ -z "$2" ] || [ -z "$3" ] || ghq_mark_blocked "$2" "$3" ready-check.sh "$bucket" "$why"
        ) || true
        first=0
    done < "$1"  # read-sink-ok: our own mktemp refused file, never caller text
    [ "$first" -eq 0 ]
}

_rcd_stalled() { [ -s "$rcd_ref" ] && grep -q ' stall$' "$rcd_ref"; }
_rcd_late() { [ "$rcd_end" -gt 0 ] && [ "$SECONDS" -ge "$rcd_end" ]; }
_rcd_end_tree() {
    local p n=0 all
    all="$1 $(_rcd_descendants "$1" | tr '\n' ' ')"
    for p in $all; do kill -TERM "$p"; done
    while [ "$n" -lt 50 ]; do
        for p in $all; do
            if kill -0 "$p"; then sleep 0.1; n=$((n + 1)); continue 2; fi
        done
        return 0
    done
    for p in $all; do kill -KILL "$p"; done
}
_rcd_child() {
    local rc=0
    rcd_end=0
    [ -z "$_TIMEOUT_BIN" ] || [ "$rcd_s" -lt 3 ] || rcd_end=$((SECONDS + 10#$rcd_s - 1))
    "$@" <&0 &
    rcd_pid=$!
    (
        while kill -0 "$rcd_pid"; do
            if _rcd_stalled || _rcd_late; then _rcd_end_tree "$rcd_pid"; exit 0; fi
            sleep 1
        done
    ) </dev/null >/dev/null 2>&1 &
    rcd_watch=$!
    wait "$rcd_pid" || rc=$?
    if _rcd_stalled; then
        wait "$rcd_watch"
        [ "$rc" -ne 0 ] || rc=143
    elif [ "$rc" -eq 143 ] && _rcd_late; then
        wait "$rcd_watch"
        rc=124
    else
        { kill "$rcd_watch"; wait "$rcd_watch"; } 2>/dev/null
    fi
    rcd_watch=""
    return "$rc"
}
_rcd_cut_line() {
    echo "ready-check: no verdict within the ${rcd_s} s ${rcd_lim}; no GitHub read had timed out; the local work was slow or hung, or a GitHub read was still waiting. Nothing was judged; run it again when the station is quieter" >&2
}
# shellcheck disable=SC2329  # reached only through _rcd_term, which the TERM trap invokes
_rcd_descendants() {
    local c
    for c in $(pgrep -P "$1" 2>/dev/null); do printf '%s\n' "$c"; _rcd_descendants "$c"; done  # swallow-ok: no pgrep or no children lists nothing, and only the child itself is signalled
}
# shellcheck disable=SC2329  # invoked by the TERM trap below, which shellcheck does not follow
_rcd_term() {
    local p kids
    [ -z "${rcd_watch:-}" ] || kill "$rcd_watch" 2>/dev/null
    if [ -n "${rcd_pid:-}" ]; then
        kids=$(_rcd_descendants "$rcd_pid")
        kill -TERM "$rcd_pid" 2>/dev/null
        wait "$rcd_pid" 2>/dev/null
        for p in $kids; do kill -TERM "$p" 2>/dev/null; done
    fi
    exit 143
}

if [ -z "${_READY_CHECK_ARMED:-}" ]; then
    rcd_s="${READY_CHECK_DEADLINE:-450}"
    case "$rcd_s" in ''|*[!0-9]*) rcd_s=450 ;; esac
    rcd_lim="deadline (READY_CHECK_DEADLINE)"
    case "${_CHIEF_RELAY_UNTIL:-}" in
        ''|*[!0-9]*) ;;
        *)
            rcd_left=$((10#$_CHIEF_RELAY_UNTIL - $(date +%s)))
            if [ "$rcd_left" -gt -10 ]; then
                rcd_left=$((rcd_left - 40))
                if [ "$rcd_left" -le 0 ]; then
                    echo "ready-check: no verdict within the chief waiter's relay, it has no time left for this check. Nothing was judged; run it again" >&2
                    exit 2
                fi
                if [ "$rcd_s" -eq 0 ] || [ "$rcd_left" -lt "$rcd_s" ]; then rcd_s="$rcd_left"; rcd_lim="left in the chief waiter's relay"; fi
            fi ;;
    esac
    _TIMEOUT_BIN=""
    if [ "$rcd_s" -gt 0 ]; then
        # shellcheck source=../../lib/timeout-bin.sh
        . "$(cd "$SELF_DIR/../../lib" && pwd)/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: an empty _TIMEOUT_BIN runs without the deadline, as the per-read bounds below do
    fi
    rcd_ref=$(mktemp "${TMPDIR:-/tmp}/ready-check-refused.XXXXXX" 2>/dev/null) || rcd_ref=""  # swallow-ok: no scratch file runs this process unwrapped, as before
    if [ -n "$rcd_ref" ]; then
        rcd_buf=""; rcd_err=""; rcd_pid=""; rcd_watch=""; rcd_end=0
        rcd_tmp=$(mktemp -d "${TMPDIR:-/tmp}/ready-check-run.XXXXXX" 2>/dev/null) || rcd_tmp=""  # swallow-ok: no run dir leaves the child on the caller's TMPDIR, as before  # prim-ok: ready-check sources no prim.sh
        rcd_tmpdir="${rcd_tmp:-${TMPDIR:-/tmp}}"
        trap 'rm -f "$rcd_ref" "$rcd_buf" "$rcd_err"; [ -z "$rcd_tmp" ] || rm -rf "$rcd_tmp"' EXIT
        trap '_rcd_term' TERM INT HUP
        rcd_pr=""; rcd_sha=""
        if [ "$#" -ge 2 ]; then
            rcd_sha="${*: -1}"; rcd_pr="${*: -2:1}"
            case "$rcd_pr" in ''|*[!0-9]*) rcd_pr="" ;; esac
            case "$rcd_sha" in *[!0-9a-f]*) rcd_sha="" ;; esac
            [ "${#rcd_sha}" -eq 40 ] || rcd_sha=""
            [ -n "$rcd_pr" ] && [ -n "$rcd_sha" ] || { rcd_pr=""; rcd_sha=""; }
        fi
        rcd_rc=0; rcd_at=""
        [ -z "$_TIMEOUT_BIN" ] || rcd_at=$(( $(date +%s) + rcd_s ))
        rcd_buf=""; rcd_err=""
        if [ -n "$_TIMEOUT_BIN" ]; then
            rcd_buf=$(mktemp "${TMPDIR:-/tmp}/ready-check-out.XXXXXX" 2>/dev/null) || rcd_buf=""  # swallow-ok: no buffer runs the child unbuffered below
            rcd_err=$(mktemp "${TMPDIR:-/tmp}/ready-check-err.XXXXXX" 2>/dev/null) || rcd_err=""  # swallow-ok: no buffer runs the child unbuffered below
        fi
        if [ -n "$_TIMEOUT_BIN" ] && [ -n "$rcd_buf" ] && [ -n "$rcd_err" ]; then
            _READY_CHECK_ARMED=1 _RCD_DEADLINE_AT="$rcd_at" TMPDIR="$rcd_tmpdir" _RCD_REFUSED="$rcd_ref" GH_READ_REFUSED_FILE="$rcd_ref" \
                _rcd_child "$_TIMEOUT_BIN" -k 5 "$rcd_s" bash "$SELF_DIR/${0##*/}" "$@" >"$rcd_buf" 2>"$rcd_err" || rcd_rc=$?
            if [ "$rcd_rc" -ne 0 ] && _rcd_report "$rcd_ref" "$rcd_pr" "$rcd_sha"; then
                rm -f "$rcd_ref" "$rcd_buf" "$rcd_err"
                exit 2
            fi
            if [ "$rcd_rc" -eq 124 ] || [ "$rcd_rc" -eq 137 ]; then
                rm -f "$rcd_ref" "$rcd_buf" "$rcd_err"
                _rcd_cut_line
                exit 2
            fi
            cat "$rcd_buf"; cat "$rcd_err" >&2  # read-sink-ok: our own mktemp buffers
            rm -f "$rcd_ref" "$rcd_buf" "$rcd_err"
            exit "$rcd_rc"
        fi
        rm -f "$rcd_buf" "$rcd_err"
        if [ -n "$_TIMEOUT_BIN" ]; then
            _READY_CHECK_ARMED=1 _RCD_DEADLINE_AT="$rcd_at" TMPDIR="$rcd_tmpdir" _RCD_REFUSED="$rcd_ref" GH_READ_REFUSED_FILE="$rcd_ref" \
                _rcd_child "$_TIMEOUT_BIN" -k 5 "$rcd_s" bash "$SELF_DIR/${0##*/}" "$@" || rcd_rc=$?
        else
            _READY_CHECK_ARMED=1 TMPDIR="$rcd_tmpdir" _RCD_REFUSED="$rcd_ref" GH_READ_REFUSED_FILE="$rcd_ref" _rcd_child bash "$SELF_DIR/${0##*/}" "$@" || rcd_rc=$?
        fi
        if [ "$rcd_rc" -ne 0 ] && _rcd_report "$rcd_ref" "$rcd_pr" "$rcd_sha"; then
            rm -f "$rcd_ref"
            exit 2
        fi
        rm -f "$rcd_ref"
        if [ "$rcd_rc" -eq 124 ] || [ "$rcd_rc" -eq 137 ]; then
            _rcd_cut_line
            exit 2
        fi
        exit "$rcd_rc"
    fi
fi

usage() {
    local rc_primary
    rc_primary=$(git -C "$SELF_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || rc_primary=""
    case "$rc_primary" in */.git) rc_primary="${rc_primary%/.git}" ;; *) rc_primary="<primary-checkout>" ;; esac
    echo "usage: ready-check.sh [--target <dir>] [--contract yes|no] [--observe] [--require-contract] <pr-number> <full-40-hex-head-sha>" >&2
    echo "       ready-check.sh --only 7 <pr-number>   (checks 20 and 24, for a worker before READY)" >&2
    echo "       ready-check.sh [--target <dir>] --outside <pr-number>  (prints outside-pr: yes|no, the item 16 predicate)" >&2
    echo "       ready-check.sh --owner-review [--deadline <s>] <pr-number>...  (prints owner-review: required|not-required|unknown (...), one line per PR; exit 2 when any is unknown)" >&2
    echo "--target <dir> gates the top level of the repository <dir> sits in (its gh repo and its CR ledger) in place of HIMMEL_REPO" >&2
    echo "it gates HIMMEL_REPO, else the primary checkout of this script's own tree (check 12 reads the primary checkout as its anchor, pulled to origin's tip), from any directory: bash '$rc_primary/scripts/handover/chief-kit/ready-check.sh' <pr-number> <full-40-hex-head-sha>" >&2
}

CONTRACT=""
REQUIRE_CONTRACT=1
OBSERVE=0
TARGET=""
while :; do
    case "${1:-}" in
        --target)
            [ -n "${2:-}" ] || { usage; echo "ready-check: --target takes a directory" >&2; exit 2; }
            [ -z "$TARGET" ] || { usage; echo "ready-check: --target is given once" >&2; exit 2; }
            TARGET="$2"; shift 2 ;;
        --contract)
            case "${2:-}" in
                yes|no) ;;
                *) usage; echo "ready-check: --contract takes yes or no (got '${2:-}')" >&2; exit 2 ;;
            esac
            [ -z "$CONTRACT" ] || { usage; echo "ready-check: --contract is given once" >&2; exit 2; }
            CONTRACT="$2"; shift 2 ;;
        --require-contract) REQUIRE_CONTRACT=1; shift ;;
        --observe) REQUIRE_CONTRACT=0; OBSERVE=1; shift ;;
        *) break ;;
    esac
done

if [ -n "$TARGET" ] && { [ "${1:-}" = --only ] || [ "${1:-}" = --owner-review ]; }; then
    usage
    echo "ready-check: --target cannot be combined with $1" >&2
    exit 2
fi

ONLY7=0
OUTSIDE_MODE=0
OWNER_MODE=0
OR_PRS=""
OR_DEADLINE=120
if [ "${1:-}" = "--only" ]; then
    if [ "$#" -ne 3 ] || [ "$2" != "7" ]; then
        usage
        echo "ready-check: --only takes exactly '7 <pr-number>' (the one lint a worker can run alone)" >&2
        exit 2
    fi
    ONLY7=1
    PR="$3"; SHA=""
elif [ "${1:-}" = "--outside" ]; then
    if [ "$#" -ne 2 ]; then
        usage
        echo "ready-check: --outside takes exactly one <pr-number>" >&2
        exit 2
    fi
    OUTSIDE_MODE=1
    PR="$2"; SHA=""
elif [ "${1:-}" = "--owner-review" ]; then
    shift
    if [ "${1:-}" = "--deadline" ]; then
        case "${2:-}" in
            ''|0*|*[!0123456789]*) usage; echo "ready-check: --deadline takes whole seconds, at least 1 (got '${2:-}')" >&2; exit 2 ;;
        esac
        OR_DEADLINE="$2"; shift 2
    fi
    [ "$#" -ge 1 ] || { usage; echo "ready-check: --owner-review takes at least one <pr-number>" >&2; exit 2; }
    for a in "$@"; do
        case "$a" in
            ''|0*|*[!0123456789]*) usage; echo "ready-check: pr-number must be digits without a leading zero (got '$a')" >&2; exit 2 ;;
        esac
        OR_PRS="$OR_PRS $a"
    done
    OWNER_MODE=1
    PR="$1"; SHA=""
elif [ "$#" -ne 2 ]; then
    usage
    exit 2
else
    PR="$1"; SHA="$2"
fi

case "$PR" in
    ''|0*|*[!0123456789]*)
        usage
        echo "ready-check: pr-number must be digits without a leading zero (got '$PR')" >&2
        exit 2 ;;
esac
case "$SHA" in
    *[!0123456789abcdef]*) SHA_OK=0 ;;
    *) SHA_OK=1 ;;
esac
if [ "$ONLY7" -eq 0 ] && [ "$OUTSIDE_MODE" -eq 0 ] && [ "$OWNER_MODE" -eq 0 ] && { [ "$SHA_OK" -ne 1 ] || [ "${#SHA}" -ne 40 ]; }; then
    usage
    echo "ready-check: head sha must be the full 40-char lowercase hex sha (got '$SHA')" >&2
    exit 2
fi

GH="${GH_CMD:-gh}"
GH_READ_LIB="$(cd "$SELF_DIR/../../lib" && pwd)/gh-read.sh"
if [ -z "${GH_CMD:-}" ] && [ -f "$GH_READ_LIB" ]; then
    # shellcheck source=scripts/lib/gh-read.sh
    . "$GH_READ_LIB"
    gh_read_init
    GH="$GH_READ_LIB"
fi
if ! command -v "$GH" >/dev/null 2>&1; then
    echo "ready-check: gh not found on PATH" >&2
    exit 2
fi
if ! command -v jq >/dev/null 2>&1; then
    echo "ready-check: jq not found on PATH" >&2
    exit 2
fi

# shellcheck source=scripts/lib/git-clean.sh
. "$SELF_DIR/../../lib/git-clean.sh" || { echo "ready-check: cannot load git-clean.sh; nothing was judged" >&2; exit 2; }
# shellcheck source=scripts/lib/gate-repo-resolver.sh
. "$SELF_DIR/../../lib/gate-repo-resolver.sh" || { echo "ready-check: cannot load gate-repo-resolver.sh; nothing was judged" >&2; exit 2; }
enter_gated_checkout() {
    local gate_dir
    git_env_scrub
    unset GH_REPO
    if [ -n "$TARGET" ]; then
        # swallow-ok: a target outside a work tree is refused on the same line (exit 2)
        if ! gate_dir=$(cd -- "$TARGET" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || [ -z "$gate_dir" ]; then
            echo "ready-check: the target ($TARGET) is not inside a git work tree; nothing was judged" >&2
            exit 2
        fi
    else
        gate_dir=$(gate_repo_dir ready-check "; nothing was judged" "; nothing was judged") || exit 2
    fi
    if ! cd "$gate_dir"; then
        echo "ready-check: the gated checkout HIMMEL_REPO ($gate_dir) is not a directory; nothing was judged" >&2
        exit 2
    fi
}
enter_gated_checkout

nwo=$("$GH" repo view --json owner,name,defaultBranchRef --jq '"\(.owner.login)/\(.name) \(.defaultBranchRef.name // "")"' 2>/dev/null)
tp_branch=""
case "$nwo" in *" "*) tp_branch="${nwo#* }" ;; esac
nwo="${nwo%% *}"
if [ -z "$nwo" ]; then
    echo "ready-check: cannot resolve owner/repo (gh repo view --json owner,name failed)" >&2
    exit 2
fi
owner="${nwo%%/*}"
repo="${nwo#*/}"
export GH_REPO="$nwo"
# shellcheck source=../../lib/outside-contributors.sh
. "$SELF_DIR/../../lib/outside-contributors.sh" 2>/dev/null || true  # swallow-ok: a missing lib leaves outside_pr_of undefined, which --outside reports as unreadable (exit 2) and item 16 as unknown
if [ -n "$TARGET" ]; then
    outside_origin_matches "$GH_REPO" || exit 2
fi

RESULT=0
mark_fail() { RESULT=1; }
PRF_DIR=$(mktemp -d "${TMPDIR:?}/ready-check-files.XXXXXX" 2>/dev/null) || PRF_DIR=""  # swallow-ok: no scratch fails every kept_files call below  # prim-ok: ready-check sources no prim.sh
kept_files() {
    [ -n "$PRF_DIR" ] || return 1
    if [ ! -e "$PRF_DIR/rc" ]; then
        local head="$SHA"
        [ -n "$head" ] || head=$("$GH" pr view "$PR" --repo "$nwo" --json headRefOid --jq '.headRefOid') || head=""
        if [ -n "$head" ] && GH_CMD="$GH" bash "$SELF_DIR/../../lib/gh-pr-snapshot.sh" --files "$nwo" "$PR" "$head" > "$PRF_DIR/files"; then echo 0 > "$PRF_DIR/rc"; else echo 1 > "$PRF_DIR/rc"; fi
    fi
    [ "$(cat "$PRF_DIR/rc" 2>/dev/null)" = 0 ] || return 1  # swallow-ok: an unreadable marker reads as failed
    jq -r "$1" "$PRF_DIR/files"
}
rc_opt_reads=""
opt_reads_start() {
    [ -n "$rc_opt_reads" ] || rc_opt_reads=$(mktemp -t ready-check-opt.XXXXXX 2>/dev/null) || rc_opt_reads=""  # swallow-ok: no scratch file only loses the refused rows of optional reads  # prim-ok: ready-check sources no prim.sh
    [ -z "$rc_opt_reads" ] || : > "$rc_opt_reads"
}
opt_reads_count() {
    [ ! -s "$rc_opt_reads" ] || [ -z "${_RCD_REFUSED:-}" ] || cat "$rc_opt_reads" >> "$_RCD_REFUSED"  # read-sink-ok: our own mktemp buffer
}
crf_hold_note() {
    local lib; lib="$(cd "$SELF_DIR/../../lib" && pwd)/cr-first-release.sh"
    [ -r "$lib" ] || return 0
    (
        unset GH_READ_REFUSED_FILE
        # shellcheck source=../../lib/cr-first-release.sh
        . "$lib" 2>/dev/null || exit 0
        cr_first_switch_on "$nwo" || exit 0
        CR_FIRST_READONLY=1
        export CR_FIRST_READONLY
        cr_first_release "$PR" "$SHA" "$nwo" 2>/dev/null </dev/null | sed 's/^/       /'
    ) || true
}
SNAPSHOT_SCRIPT="$(cd "$SELF_DIR/../../lib" && pwd)/gh-pr-snapshot.sh"
SNAPSHOT_REREAD_LOCK_WAIT=5
snapshot=""
snapshot_fail_reason=""
refresh_snapshot_or_keep_last() {
    local lock_wait="${1:-${GH_PR_SNAPSHOT_LOCK_WAIT:-}}" err_file out ref="${GH_READ_REFUSED_FILE:-}"
    [ -z "$snapshot" ] || { [ -n "$rc_opt_reads" ] || opt_reads_start; ref="$rc_opt_reads"; }
    err_file=$(mktemp "${TMPDIR:-/tmp}/ready-check-snap.XXXXXX" 2>/dev/null) || err_file=""  # prim-ok: ready-check sources no prim.sh; no file only loses the reason line
    snapshot_fail_reason=""
    if out=$(env GH_READ_REFUSED_FILE="$ref" GH_CMD="$GH" GH_PR_SNAPSHOT_LOCK_WAIT="$lock_wait" bash "$SNAPSHOT_SCRIPT" "$nwo" 0 "$PR" 2>"${err_file:-/dev/null}"); then
        snapshot=$out
    elif [ -n "$err_file" ]; then
        snapshot_fail_reason=$(tail -n 1 "$err_file" | tr -cd '[:print:]')
    fi
    [ -z "$err_file" ] || rm -f "$err_file"
}
if [ "$ONLY7" -eq 0 ] && [ "$OWNER_MODE" -eq 0 ]; then
    refresh_snapshot_or_keep_last
fi

if [ "$OUTSIDE_MODE" -eq 1 ]; then
    if ! op=$(outside_pr_of "$snapshot"); then
        echo "ready-check: cannot read PR #$PR's author or fork flag (PR snapshot unreadable)" >&2
        exit 2
    fi
    echo "outside-pr: $op"
    exit 0
fi

# shellcheck disable=SC2016  # jq program text, expanded by jq
ROLLUP_LATEST_DEFS='
    def key_of(e):
        if e.name == null then "unk:\(e.idx)"
        elif e.is_checkrun then "cr:\(e.name)\u0001\(e.workflow)"
        else "sc:\(e.name)" end;
    def rollup_rows:
        [ to_entries[] |
            .value as $row | .key as $idx |
            ($row | has("conclusion")) as $is_checkrun |
            {
                idx: $idx,
                is_checkrun: $is_checkrun,
                name: (if $is_checkrun then ($row.name // $row.context) else ($row.context // $row.name) end),
                workflow: ($row.workflowName // ""),
                ts: (if $is_checkrun then ($row.startedAt // $row.completedAt // null)
                     else ($row.createdAt // $row.startedAt // null) end),
                ok: (if $is_checkrun then
                        ($row.status == "COMPLETED" and ($row.conclusion == "SUCCESS" or $row.conclusion == "SKIPPED" or $row.conclusion == "NEUTRAL"))
                     else
                        ($row.state == "SUCCESS")
                     end),
                detail: (if $is_checkrun then (($row.status // "?") + "/" + ($row.conclusion // "null"))
                         else ($row.state // "?") end),
                success: ($is_checkrun and $row.conclusion == "SUCCESS"),
                cancelled: ($is_checkrun and $row.status == "COMPLETED" and $row.conclusion == "CANCELLED"),
                status: ($row.status // ""),
                conclusion: ($row.conclusion // ""),
                job: (if $is_checkrun and (($row.detailsUrl | type) == "string") then
                          ([$row.detailsUrl | scan("^https://[^/]+/[^/]+/[^/]+/actions/runs/[0-9]+/job/([0-9]+)$")[0] | tonumber] | first // null)
                      else null end),
                run: (if $is_checkrun and (($row.detailsUrl | type) == "string") then
                          ([$row.detailsUrl | scan("^https://[^/]+/[^/]+/[^/]+/actions/runs/([0-9]+)/job/[0-9]+$")[0] | tonumber] | first // null)
                      else null end)
            }
        ];
    def latest_per_check:
        map(.key = key_of(.))
        | map(.sort_key = [(.ts == null), (.ts // .idx)])
        | group_by(.key)
        | map(max_by(.sort_key));
'

OR_GATE_CHECK=codeowner-review-gate
or_hex40() { [ "${#1}" -eq 40 ] && case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
or_core() {
    local pr="$1" snap="$2" rb="$3" row rd base_ref base_sha head_sha snap_head rset rs_err rs_why d script out first reason author_part conc to node_bin gate_in
    row=$(printf '%s' "$snap" | jq -c --argjson n "$pr" 'if type == "array" then (map(select(.number == $n)) | first // empty) else empty end' 2>/dev/null) || row=""  # swallow-ok: a failed read becomes unknown below, never not-required
    [ -n "$row" ] || { echo "unknown (snapshot: unreadable)"; return 0; }
    IFS=$'\t' read -r base_ref base_sha head_sha <<EOF
$rb
EOF
    if [ -z "$base_ref" ] || ! or_hex40 "${base_sha:-}" || ! or_hex40 "${head_sha:-}"; then
        echo "unknown (snapshot: unreadable)"; return 0
    fi
    snap_head=$(printf '%s' "$row" | jq -r '.headRefOid // ""' 2>/dev/null) || snap_head=""  # swallow-ok: a failed read becomes unknown below, never not-required
    if [ "$snap_head" != "$head_sha" ]; then
        echo "unknown (snapshot: head or base moved during the read)"; return 0
    fi
    rd=$(printf '%s' "$row" | jq -r '.reviewDecision // ""' 2>/dev/null) || rd=""  # swallow-ok: a failed read becomes unknown below, never not-required
    case "$rd" in
        REVIEW_REQUIRED) echo "required (owed: GitHub reviewDecision REVIEW_REQUIRED)"; return 0 ;;
        CHANGES_REQUESTED) echo "required (changes-requested: GitHub reviewDecision CHANGES_REQUESTED)"; return 0 ;;
    esac
    conc=$(printf '%s' "$row" | jq -r "$ROLLUP_LATEST_DEFS"'
        (.statusCheckRollup // []) | rollup_rows | latest_per_check
        | map(select(.name == "'"$OR_GATE_CHECK"'")) | first | if . == null then "none" else (.detail | sub("^[^/]*/"; "")) end' 2>/dev/null) || conc="none"
    rs_err=$(mktemp "${TMPDIR:-/tmp}/ready-check-owner-rs.XXXXXX" 2>/dev/null) || { echo "unknown (required-set: no scratch file)"; return 0; }  # swallow-ok: a failed read becomes unknown below, never not-required
    if ! rset=$( ( . "$SELF_DIR/../../lib/ticket-status.sh" >/dev/null 2>&1 || exit 3; ts_required_set "$base_ref" ) 2>"$rs_err" ); then
        rs_why=$(head -n 1 "$rs_err" | tr -cd '[:print:]' | cut -c1-120)
        rm -f "$rs_err"
        echo "unknown (required-set: ${rs_why:-the required checks of $base_ref are unreadable})"; return 0
    fi
    rm -f "$rs_err"
    if ! printf '%s\n' "$rset" | awk -F'\t' -v g="$OR_GATE_CHECK" '$1 == g { f = 1 } END { exit !f }'; then
        echo "not-required (no-rule: $base_ref does not require $OR_GATE_CHECK)"; return 0
    fi
    if [ -n "$TARGET" ]; then
        echo "unknown (gate: not run for a --target repository)"
        return 0
    fi
    _TIMEOUT_BIN=""
    # shellcheck source=../../lib/timeout-bin.sh
    . "$SELF_DIR/../../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: no timeout binary is reported as unknown below
    to="$_TIMEOUT_BIN"
    node_bin=$(command -v node 2>/dev/null) || node_bin=""  # swallow-ok: a failed read becomes unknown below, never not-required
    [ -n "$to" ] && [ -n "$node_bin" ] || { echo "unknown (gate: no timeout or node binary to run the gate script)"; return 0; }
    d=$(mktemp -d "${TMPDIR:-/tmp}/ready-check-owner.XXXXXX" 2>/dev/null) || { echo "unknown (gate: no scratch dir)"; return 0; }  # swallow-ok: a failed read becomes unknown below, never not-required  # prim-ok: ready-check sources no prim.sh
    script="$d/codeowner-review-gate.mjs"
    if [ -n "${READY_CHECK_GATE_SCRIPT:-}" ]; then
        cp "$READY_CHECK_GATE_SCRIPT" "$script" 2>/dev/null || : > "$script"
    else
        "$GH" api -H "Accept: application/vnd.github.raw" "repos/$nwo/contents/scripts/ci/codeowner-review-gate.mjs?ref=$base_sha" > "$script" 2>/dev/null || : > "$script"
    fi
    if [ ! -s "$script" ]; then
        rm -rf "$d"; echo "unknown (gate: script unreadable at ${base_sha:0:7})"; return 0
    fi
    mkdir "$d/bin"
    printf '#!/usr/bin/env bash\nPATH=%q exec bash %q "$@"\n' "$PATH" "$GH_READ_LIB" > "$d/bin/gh"
    chmod +x "$d/bin/gh"
    out=$(cd "$d" && PATH="$d/bin:$PATH" GH_REPO="$nwo" "$to" -k 5 30 "$node_bin" "$script" --repo "$nwo" --pr-number "$pr" --base-sha "$base_sha" 2>/dev/null)  # swallow-ok: a failed read becomes unknown below, never not-required
    gate_in=$?
    rm -rf "$d"
    if [ "$gate_in" -eq 124 ] || [ "$gate_in" -eq 137 ]; then
        echo "unknown (gate: timeout after 30 s)"; return 0
    fi
    first=$(printf '%s\n' "$out" | head -n 1 | tr -cd '[:print:]—' | cut -c1-200)
    case "$first" in
        "codeowner-review-gate: PASS — "*" — not an outside PR")
            reason="${first#codeowner-review-gate: PASS — }"; reason="${reason% — not an outside PR}"
            case "$conc" in
                FAILURE|ERROR|TIMED_OUT) echo "unknown (gate-mismatch: the gate script passes $pr as not an outside PR but its check at the head is $conc)"; return 0 ;;
            esac
            author_part="$reason"
            if [ "$rd" = APPROVED ]; then echo "required (satisfied: GitHub reviewDecision APPROVED)"; return 0; fi
            echo "not-required (rule-a: $author_part; check at head: $conc)" ;;
        "codeowner-review-gate: PASS — every required code owner"*)
            echo "required (satisfied: ${first#codeowner-review-gate: PASS — })" ;;
        "codeowner-review-gate: FAIL — "*)
            case "$conc" in
                SUCCESS|SKIPPED) echo "unknown (gate-mismatch: the gate script fails $pr but its check at the head is $conc)"; return 0 ;;
            esac
            reason="${first#codeowner-review-gate: FAIL — }"
            case "$reason" in
                *"code-owner approval at the current head is required from:"*) echo "required (owed: $reason)" ;;
                *) echo "required (blocked: $reason)" ;;
            esac ;;
        *) echo "unknown (gate: ${first:-no output from the gate script})" ;;
    esac
}
owner_review_of() {
    local res rb rb2
    unset GH_READ_REFUSED_FILE
    rb=$("$GH" api "repos/$nwo/pulls/$1" --jq '[.base.ref,.base.sha,.head.sha]|@tsv' 2>/dev/null) || rb=""  # swallow-ok: a failed read becomes unknown below, never not-required
    res=$(or_core "$1" "$2" "$rb") || res="unknown (gate: derivation failed)"
    case "$res" in
        unknown\ \(snapshot*) ;;
        *)
            rb2=$("$GH" api "repos/$nwo/pulls/$1" --jq '[.base.ref,.base.sha,.head.sha]|@tsv' 2>/dev/null) || rb2=""  # swallow-ok: a failed read becomes unknown below, never not-required
            [ "$rb" = "$rb2" ] || res="unknown (snapshot: head or base moved during the read)" ;;
    esac
    printf '%s\n' "$res"
}

or_bounded() {
    local secs="$1" pr="$2" snap="$3" f pid end kids p res
    f=$(mktemp "${TMPDIR:-/tmp}/ready-check-owner-out.XXXXXX" 2>/dev/null) || { echo "unknown (gate: no scratch file)"; return 0; }  # swallow-ok: a failed read becomes unknown below, never not-required
    ( owner_review_of "$pr" "$snap" > "$f" 2>/dev/null ) &
    pid=$!
    end=$(( $(date +%s) + secs ))
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$(date +%s)" -ge "$end" ]; then
            kids=$(_rcd_descendants "$pid")
            kill -TERM "$pid" 2>/dev/null
            for p in $kids; do kill -TERM "$p" 2>/dev/null; done
            { wait "$pid"; } 2>/dev/null
            rm -f "$f"
            echo "unknown (gate: deadline)"; return 0
        fi
        sleep 0.2
    done
    { wait "$pid"; } 2>/dev/null
    res=$(head -n 1 "$f")
    rm -f "$f"
    printf '%s\n' "${res:-unknown (gate: no result)}"
}

or_snapshots() {
    local dir="$1" chunk n p out
    shift
    while [ "$#" -gt 0 ]; do
        chunk=""; n=0
        while [ "$#" -gt 0 ] && [ "$n" -lt 10 ]; do chunk="$chunk $1"; shift; n=$((n + 1)); done
        # shellcheck disable=SC2086  # chunk is a list of validated PR numbers
        if out=$(env -u GH_READ_REFUSED_FILE GH_CMD="$GH" GH_PR_SNAPSHOT_LOCK_WAIT=5 bash "$SNAPSHOT_SCRIPT" "$nwo" 0 $chunk 2>/dev/null); then  # swallow-ok: a failed read becomes unknown below, never not-required
            for p in $chunk; do printf '%s' "$out" > "$dir/$p.json"; done
        else
            for p in $chunk; do
                if out=$(env -u GH_READ_REFUSED_FILE GH_CMD="$GH" GH_PR_SNAPSHOT_LOCK_WAIT=5 bash "$SNAPSHOT_SCRIPT" "$nwo" 0 "$p" 2>/dev/null); then  # swallow-ok: a failed read becomes unknown below, never not-required
                    printf '%s' "$out" > "$dir/$p.json"
                fi
            done
        fi
    done
}

owner_review_mode() {
    local dir p line any=0 multi=0 end left
    # shellcheck disable=SC2086  # OR_PRS is a list of validated PR numbers
    set -- $OR_PRS
    [ "$#" -le 1 ] || multi=1
    dir=$(mktemp -d "${TMPDIR:-/tmp}/ready-check-owner-snap.XXXXXX" 2>/dev/null) || { echo "ready-check: no scratch dir; nothing was judged" >&2; exit 2; }  # swallow-ok: a failed read becomes unknown below, never not-required  # prim-ok: ready-check sources no prim.sh
    end=$(( $(date +%s) + OR_DEADLINE ))
    or_snapshots "$dir" "$@"
    for p in "$@"; do
        left=$(( end - $(date +%s) ))
        if [ "$left" -le 0 ]; then line="unknown (gate: deadline)"
        else line=$(or_bounded "$left" "$p" "$(cat "$dir/$p.json" 2>/dev/null)"); fi  # swallow-ok: a failed read becomes unknown below, never not-required
        case "$line" in unknown*) any=1 ;; esac
        if [ "$multi" -eq 1 ]; then printf '#%s owner-review: %s\n' "$p" "$line"; else printf 'owner-review: %s\n' "$line"; fi
    done
    rm -rf "$dir"
    [ "$any" -eq 0 ] || exit 2
    exit 0
}
if [ "$OWNER_MODE" -eq 1 ]; then owner_review_mode; fi

blocked_by() {
    local tb="" rb base rset="" rs_err why rules req rd n_open lines=""
    # shellcheck source=../../lib/timeout-bin.sh
    _TIMEOUT_BIN=""; . "$SELF_DIR/../../lib/timeout-bin.sh" 2>/dev/null || true  # swallow-ok: no timeout binary makes every read below report unknown
    tb="$_TIMEOUT_BIN"
    [ -n "$tb" ] || { echo "       blocked by: unknown (no timeout binary to bound the protection reads)"; return 0; }
    rb=$("$tb" -k 5 20 "$GH" api "repos/$nwo/pulls/$PR" --jq '[.base.ref,.base.sha,.head.sha]|@tsv' 2>/dev/null) || rb=""  # swallow-ok: an unreadable base prints the unknown line below
    base=${rb%%$'\t'*}
    [ -n "$base" ] || { echo "       blocked by: unknown (the PR's base branch is unreadable)"; return 0; }
    case "${rb##*$'\t'}" in
        "$SHA") ;;
        ''|"$rb") echo "       blocked by: unknown (the PR head is unreadable)"; return 0 ;;
        *) echo "       blocked by: unknown (the PR head moved during the read)"; return 0 ;;
    esac
    rs_err=$(mktemp "${TMPDIR:-/tmp}/ready-check-blocked.XXXXXX" 2>/dev/null) || { echo "       blocked by: unknown (no scratch file)"; return 0; }  # prim-ok: removed on every path below
    # shellcheck disable=SC2016  # the body expands in the child shell
    if ! rset=$(env -u GH_READ_REFUSED_FILE "$tb" -k 5 30 bash -c '. "$1" >/dev/null 2>&1 || exit 3; ts_required_set "$2"' _ "$SELF_DIR/../../lib/ticket-status.sh" "$base" 2>"$rs_err"); then  # read-sink-ok: $1 is the own lib path built from this script dir
        why=$(head -n 1 "$rs_err" | tr -cd '[:print:]' | cut -c1-120)
        lines="       blocked by: unknown (the required checks of $base are unreadable${why:+: $why})"
    fi
    rm -f "$rs_err"
    [ -n "$lines" ] || lines=$(printf '%s' "$rollup" | jq -r --argjson ng "$ng_json" --arg req "$(printf '%s\n' "$rset" | cut -f1)" --arg base "$base" "$ROLLUP_LATEST_DEFS"'
        (if type == "array" then . else [] end) | rollup_rows | latest_per_check as $rows
        | ($req | split("\n") | map(select(length > 0)) | unique)[] as $n
        | ($rows | map(select(.name == $n))) as $r
        | if ($r | length) == 0 then "       blocked by: required check \($n) never reported at the head"
          elif all($r[]; .ok) then empty
          else "       blocked by: required check \($n)=\([$r[] | select(.ok | not) | .detail] | join(","))"
               + (if ($ng | index($n)) != null then " — listed non-gating, but \($base) requires it" else "" end) end' 2>/dev/null) \
        || lines="       blocked by: unknown (the check rollup is unreadable)"
    rd=$(printf '%s' "$snapshot" | jq -r '.[0].reviewDecision // ""' 2>/dev/null) || rd=""  # swallow-ok: an unreadable decision names no review
    case "$rd" in
        REVIEW_REQUIRED|CHANGES_REQUESTED)
            rules=$("$tb" -k 5 20 "$GH" api "repos/{owner}/{repo}/rules/branches/$base" 2>/dev/null) || rules=""  # swallow-ok: unreadable rules leave the rule text generic
            req=$(printf '%s' "$rules" | jq -r '[(if type == "array" then . else [] end)[] | select(.type == "pull_request") | .parameters] as $p
                | if ($p | length) == 0 then "" else
                  ([$p[] | .required_approving_review_count // 0] | max) as $n
                  | [ (if $n > 0 then "\($n) approving review\(if $n > 1 then "s" else "" end)" else empty end),
                      (if any($p[]; .require_code_owner_review == true) then "a code-owner review" else empty end),
                      (if any($p[]; .require_last_push_approval == true) then "approval of the last push" else empty end) ] | join(", ") end' 2>/dev/null) || req=""  # swallow-ok: unreadable rules leave the rule text generic
            if [ -n "$req" ]; then req="$base requires $req"; else req="required by classic protection or CODEOWNERS"; fi
            lines="${lines:+$lines
}       blocked by: review owed (reviewDecision=$rd; $req)" ;;
    esac
    n_open=$(printf '%s' "$snapshot" | jq -r '[.[0].reviewThreads.nodes[]? | select(.isResolved == false)] | length' 2>/dev/null) || n_open=0  # swallow-ok: item 3 judges the threads
    case "$n_open" in ''|*[!0-9]*) n_open=0 ;; esac
    [ "$n_open" -eq 0 ] || lines="${lines:+$lines
}       may block: $n_open unresolved review thread(s) (item 3; GitHub blocks on them only when $base requires conversation resolution)"
    case "$lines" in *"blocked by:"*) ;; *) lines="${lines:+$lines
}       blocked by: no unmet required check or review found — GitHub reports BLOCKED for a rule ready-check does not read, or a producer-pinned check came from another app (checks match by name; see the PR page)" ;; esac
    printf '%s\n' "$lines"
}

if [ "$ONLY7" -eq 0 ]; then

attempt=0
head_now=""
mss=""
while [ "$attempt" -lt 5 ]; do
    pv=$(printf '%s' "$snapshot" | jq -r '.[0] | "\(.headRefOid) \(.mergeStateStatus)"' 2>/dev/null)
    head_now="${pv%% *}"
    mss="${pv#* }"
    [ "$mss" = "UNKNOWN" ] || break
    attempt=$((attempt + 1))
    sleep 1
    if [ "$attempt" -lt 5 ]; then
        refresh_snapshot_or_keep_last "$SNAPSHOT_REREAD_LOCK_WAIT"
    fi
done
[ "$mss" != "UNKNOWN" ] || opt_reads_count
# shellcheck source=../../lib/non-gating-contexts.sh
ng_json='[]'
if . "$(cd "$SELF_DIR/../../lib" && pwd)/non-gating-contexts.sh" 2>/dev/null; then
    ng_json=$(ngc_json)
fi
rollup=$(printf '%s' "$snapshot" | jq -c '.[0].statusCheckRollup' 2>/dev/null)
total=0
gated=0
bad=""
skipped=""
cr_warn=""
if [ -n "$rollup" ] && [ "$rollup" != "null" ]; then
    grouped=$(printf '%s' "$rollup" | jq -c --argjson ng "$ng_json" --arg crctx "CodeRabbit" "$ROLLUP_LATEST_DEFS"'
        rollup_rows
        | . as $all
        | ($all | map(select(.run != null and .workflow != "")) | group_by([.workflow, .run])
           | map(select(all(.[]; .ok) and any(.[]; .success)) | {workflow: .[0].workflow, run: .[0].run})) as $green
        | map(select(. as $e | ($e.cancelled and $e.run != null and $e.workflow != "" and
              ($green | any(.workflow == $e.workflow and .run > $e.run))) | not))
        | latest_per_check
        | map(.listed = (((.is_checkrun | not) or .name == "knockout") and .name != null and (.name as $n | $ng | index($n)) != null))
        | map(.crpend = ((.is_checkrun | not) and (.ok | not) and .name == $crctx and (.detail == "PENDING" or .detail == "IN_PROGRESS")))
        | {total: length,
           gated: (map(select(.listed | not)) | length),
           bad: (map(select((.ok | not) and (.listed | not) and (.crpend | not))) | map("\(.name // "?")=\(.detail)") | join(", ")),
           skipped: (map(select((.ok | not) and .listed)) | map("\(.name)=\(.detail)") | join(", ")),
           crpend: (map(select(.crpend)) | map("\(.name)=\(.detail)") | join(", "))}
    ' 2>/dev/null)
    total=$(printf '%s' "$grouped" | jq -r '.total // 0' 2>/dev/null)
    gated=$(printf '%s' "$grouped" | jq -r '.gated // 0' 2>/dev/null) # swallow-ok: an unreadable count reads 0, which fails row 2 as no gating checks
    bad=$(printf '%s' "$grouped" | jq -r '.bad // empty' 2>/dev/null)
    skipped=$(printf '%s' "$grouped" | jq -r '.skipped // empty' 2>/dev/null) # swallow-ok: an unreadable list is empty, so nothing is reported as skipped
    case "$total" in ''|*[!0-9]*) total=0 ;; esac
    case "$gated" in ''|*[!0-9]*) gated=0 ;; esac
    crpend=$(printf '%s' "$grouped" | jq -r '.crpend // empty' 2>/dev/null) # swallow-ok: an unreadable value is empty, so no exemption
    if [ -n "$crpend" ]; then
        cr_confirmed=""
        cr_lib_dir="$(cd "$SELF_DIR/../../lib" 2>/dev/null && pwd)" # swallow-ok: no lib dir leaves cr_confirmed empty, so no exemption
        _TIMEOUT_BIN=""
        # shellcheck source=/dev/null
        [ ! -f "$cr_lib_dir/timeout-bin.sh" ] || . "$cr_lib_dir/timeout-bin.sh" 2>/dev/null # swallow-ok: an empty _TIMEOUT_BIN leaves cr_confirmed empty
        if [ -f "$cr_lib_dir/coderabbit-signal.sh" ] && [ -n "$_TIMEOUT_BIN" ]; then
            # shellcheck disable=SC2016  # the body expands in the child shell
            cr_confirmed=$(GH_CMD="$GH" "$_TIMEOUT_BIN" -k 5 20 bash -c '
                . "$1" 2>/dev/null || exit 0  # read-sink-ok: $1 is the own lib path built from this script dir, never user input
                [ "$(cr_signal_state "$2" "$3" "$4" 2>/dev/null)" = pending ] && echo pending' _ "$cr_lib_dir/coderabbit-signal.sh" "$owner" "$repo" "$SHA") || cr_confirmed="" # swallow-ok: a timeout or an unreadable status means no exemption
        fi
        if [ "$cr_confirmed" = pending ]; then
            gated=$((gated - 1))
            total=$((total - 1))
            cr_warn="[WARN] 2. CodeRabbit status is still pending (${crpend}) — best effort, not gating (decision 1066); an unresolved CodeRabbit thread or a failure still blocks"
        else
            bad="${bad:+$bad, }$crpend"
        fi
    fi
fi

if [ -z "$pv" ]; then
    echo "[FAIL] 1. gh pr view #$PR --repo $nwo failed — cannot read headRefOid/mergeStateStatus"
    mark_fail
elif [ "$head_now" = "$SHA" ] && [ "$mss" = "CLEAN" ]; then
    echo "[PASS] 1. head=$head_now matches, mergeStateStatus=CLEAN"
elif [ "$head_now" = "$SHA" ] && [ "$mss" = "UNSTABLE" ] && [ "$gated" -gt 0 ] && [ -z "$bad" ] && { [ -n "$skipped" ] || [ -n "$cr_warn" ]; }; then
    echo "[PASS] 1. head=$head_now matches, mergeStateStatus=UNSTABLE with only non-gating checks not green (${skipped:+$skipped${cr_warn:+, }}${cr_warn:+${crpend:-CodeRabbit pending}})"
else
    if [ "$mss" = "BEHIND" ]; then
        echo "[FAIL] 1. head=$head_now (want $SHA), mergeStateStatus=$mss (want CLEAN) — behind main: git fetch origin && git merge origin/main into the branch, push, then re-run with the new head sha (nothing to do when mergeStateStatus is CLEAN and the head matches)"
    else
        echo "[FAIL] 1. head=$head_now (want $SHA), mergeStateStatus=$mss (want CLEAN)"
    fi
    mark_fail
    if [ "$head_now" = "$SHA" ] && [ "$mss" = "BLOCKED" ]; then ( unset GH_READ_REFUSED_FILE; blocked_by ); fi
fi
[ -z "$snapshot_fail_reason" ] || echo "       PR snapshot read failed: $snapshot_fail_reason"

if [ -z "$rollup" ] || [ "$rollup" = "null" ]; then
    echo "[FAIL] 2. statusCheckRollup unreadable (gh pr view --json statusCheckRollup failed)"
    mark_fail
else
    if [ "$gated" -eq 0 ]; then
        echo "[FAIL] 2. statusCheckRollup: no checks reported yet (0 entries — CI may not have registered)"
        crf_hold_note
        mark_fail
    elif [ -z "$bad" ] && [ -n "$skipped" ]; then
        echo "[PASS] 2. statusCheckRollup: $gated/$gated gating checks completed SUCCESS/SKIPPED/NEUTRAL; non-gating skipped: $skipped"
    elif [ -z "$bad" ]; then
        echo "[PASS] 2. statusCheckRollup: $total/$total checks completed SUCCESS/SKIPPED/NEUTRAL"
    else
        echo "[FAIL] 2. statusCheckRollup: not-green — $bad"
        crf_hold_note
        mark_fail
    fi
fi
[ -z "$cr_warn" ] || echo "$cr_warn"

threads_ok=1
unresolved=$(printf '%s' "$snapshot" | jq -er '.[0].reviewThreads.nodes | select(type == "array") | [.[] | select(.isResolved | not)] | length' 2>/dev/null) || {
    echo "[FAIL] 3. review-thread GraphQL query failed"
    threads_ok=0
}
if [ "$threads_ok" -eq 1 ]; then
    if [ "$unresolved" -eq 0 ]; then
        echo "[PASS] 3. unresolved review threads = 0"
    else
        echo "[FAIL] 3. unresolved review threads = $unresolved"
        mark_fail
    fi
else
    mark_fail
fi

. "$SELF_DIR/../../lib/open-review-threads.sh" || { echo "ready-check: cannot load open-review-threads.sh" >&2; exit 2; }
if [ "$threads_ok" -eq 1 ]; then
    if ! silent_rows=$(printf '%s' "$snapshot" | jq -r ".[0].reviewThreads.nodes[] | select($RT_SILENT_JQ) | \"       \(.path // \"?\"):\(.line // .originalLine // \"?\") thread \(.id)\(${RT_WINDOW_NOTE_JQ})\""); then
        silent_rows=""
        echo "[FAIL] 3b. cannot read the resolved CodeRabbit threads"
        mark_fail
    elif [ -z "$silent_rows" ]; then
        echo "[PASS] 3b. every resolved CodeRabbit thread carries a reply"
    else
        echo "[FAIL] 3b. $(printf '%s\n' "$silent_rows" | wc -l | tr -d ' ') resolved CodeRabbit thread(s) with no reply (answer each with thread-resolve-action-cli.mjs --reason fixed|followup|rejected):"
        printf '%s\n' "$silent_rows"
        mark_fail
    fi
fi

common_dir=$(git rev-parse --git-common-dir 2>/dev/null) || common_dir=""  # swallow-ok: check 18 refuses without the review log
readings=$(ledger_grep "$common_dir/cr-critic-scores.jsonl" "$SHA" 2>/dev/null | jq -R -r --arg h "$SHA" '
    fromjson? | select(type == "object" and .head == $h and .status == "ok")
    | if .kind == "avail" then .model elif .kind == "judge-go" or .kind == "dependabot-go" then "judge" else empty end
    | strings | select(IN("", "claude", "claude-floor", "gemini-floor", "codex-floor", "codex-adv") | not)' 2>/dev/null | sort -u | paste -sd ' ' -) || readings=""  # swallow-ok: a note for the chief, check 18 refuses on an unreadable log
if [ -n "$readings" ]; then
    echo "NOTE 4. recorded for this head: $readings"
else
    echo "NOTE 4. no reading recorded for this head"
fi

files_json=$(kept_files '.filename') || files_json=""  # swallow-ok: a failed or partial read is an empty list, which checks 9, 10, 11 and 13 fail closed on
ATTEST_HELPER="$(cd "$SELF_DIR/../../lib" && pwd)/attest-trailers.sh"
fi

if [ "$ONLY7" -eq 1 ]; then
    cov_body=$("$GH" pr view "$PR" --repo "$nwo" --json body --jq '.body' 2>/dev/null | tr -d '\r')
else
    cov_body=$(printf '%s' "$snapshot" | jq -r '.[0].body' 2>/dev/null | tr -d '\r')
fi
cov_head="$SHA"
if [ "$ONLY7" -eq 1 ]; then
    cov_head=$("$GH" pr view "$PR" --repo "$nwo" --json headRefOid --jq '.headRefOid' 2>/dev/null | tr -d '\r') || cov_head=""  # swallow-ok: check 20 names an unreadable head
fi
# shellcheck disable=SC2329  # core-spec-lines.sh, sourced for check 23, calls it
jira_run() {
    if [ -n "${JIRA_CMD:-}" ]; then
        "$JIRA_CMD" "$@" 2>&1
    else
        cov_primary=$(cd "$SELF_DIR" && cd "$(git rev-parse --git-common-dir 2>/dev/null)/.." 2>/dev/null && pwd)
        node "$cov_primary/scripts/jira/dist/index.js" "$@" 2>&1
    fi
}
dep_pr_generated() {
    local author files prev bad
    if [ "$ONLY7" -eq 0 ]; then
        author=$(printf '%s' "$snapshot" | jq -r '.[0].author // empty' 2>/dev/null) || return 1  # swallow-ok: an unreadable author is not a Dependabot PR
    else
        author=$("$GH" pr view "$PR" --repo "$nwo" --json author --jq '.author.login' 2>/dev/null) || return 1  # swallow-ok: an unreadable author is not a Dependabot PR
    fi
    [ "$author" = "app/dependabot" ] || return 1
    files="${files_json:-}"
    [ -n "$files" ] || files=$(kept_files '.filename') || return 1  # swallow-ok: an unreadable list is not a dependency-only PR
    [ -n "$files" ] || return 1
    prev=$(kept_files '.previous_filename // empty' 2>/dev/null) || return 1  # swallow-ok: an unreadable rename list is not a dependency-only PR
    [ -z "$prev" ] || files="$files
$prev"
    bad=$(printf '%s\n' "$files" | grep -Ev '(^|/)(package\.json|package-lock\.json|bun\.lock|requirements[A-Za-z0-9._-]*\.txt)$' || true)  # swallow-ok: every name a manifest is grep rc 1, and an empty set is the answer
    [ -z "$bad" ]
}
us_helper="$(cd "$SELF_DIR/../../lib" && pwd)/pr_user_summary.py"
us_rc=0
us_out=$(printf '%s\n' "$cov_body" | python3 -I "$us_helper" -) || us_rc=$?
case "$us_rc" in
    0) echo "[PASS] 24. user summary: the body opens with a user summary" ;;
    1)
        if dep_pr_generated; then
            echo "[PASS] 24. user summary: not needed (a Dependabot dependency-only PR)"
        else
            us_first=$(printf '%s\n' "$us_out" | sed -n 1p)
            echo "[FAIL] 24. user summary: ${us_first#user-summary: }"
            printf '%s\n' "$us_out" | sed '1d; s/^/     /'
            mark_fail
        fi ;;
    *)
        echo "[FAIL] 24. user summary: cannot run the check ($us_helper exit $us_rc)"
        mark_fail ;;
esac

if [ "$ONLY7" -eq 0 ]; then
    core_lib="$(cd "$SELF_DIR/../../lib" && pwd)"
    core_list="$(cd "$SELF_DIR/../.." && pwd)/ci/core-paths.txt"
    core_title=$(printf '%s' "$snapshot" | jq -r '.[0].title // empty') || core_title=""
    core_out=""; core_rc=0; core_keys=""
    if [ -z "$core_title" ]; then
        core_out="FAIL unread (cannot read the PR title)"
    elif [ ! -f "$core_lib/ticket-status.sh" ]; then
        core_out="FAIL unread (no ticket-status.sh at $core_lib)"
    else
        core_keys=$(
            # shellcheck source=/dev/null
            . "$core_lib/ticket-status.sh" || exit 70
            declare -F ticket_keys_from_title >/dev/null || exit 70
            ticket_keys_from_title "$core_title"
        ) || core_rc=$?
        if [ "$core_rc" -eq 1 ] && dep_pr_generated; then
            core_out="PASS skipped (dependency-only PR, no key)"
        elif [ "$core_rc" -eq 1 ]; then
            core_out="FAIL no ticket key in the title (put the ticket key in the PR title as [KEY])"
        elif [ "$core_rc" -ne 0 ] || [ -z "$core_keys" ]; then
            core_out="FAIL unread (cannot read the title's keys with $core_lib/ticket-status.sh)"
        elif [ -z "${files_json:-}" ]; then
            core_out="FAIL unread (cannot read the PR's files)"
        elif ! core_prev=$(kept_files '.previous_filename // empty'); then
            core_out="FAIL unread (cannot read the PR's renamed files)"
        elif [ ! -f "$SELF_DIR/../../lib/core-spec-lines.sh" ]; then
            core_out="FAIL unread (no core-spec-lines.sh at $core_lib)"
        else
            core_rc=0
            core_out=$(
                # shellcheck source=/dev/null
                . "$SELF_DIR/../../lib/core-spec-lines.sh" || exit 70
                declare -F core_spec_lines >/dev/null || exit 70
                core_spec_lines "$core_keys" "$files_json
$core_prev" "$core_list" "$core_lib"
            ) || core_rc=$?
            [ "$core_rc" -eq 0 ] || core_out="FAIL unread (cannot run the core gate with $core_lib/core-spec-lines.sh)"
        fi
    fi
    if grep -q '^FAIL' <<< "$core_out"; then
        printf '%s\n' "$core_out" | sed -n 's/^FAIL /[FAIL] 23. core: /p'
        mark_fail
    elif ! grep -q '^PASS ' <<< "$core_out"; then
        echo "[FAIL] 23. core: unread (the core gate gave no result)"
        mark_fail
    else
        printf '%s\n' "$core_out" | awk '!seen[$0]++' | sed -n 's/^PASS /[PASS] 23. core: /p'
    fi
fi

ev_proof_of() {
    local ev_json
    ev_json=$(node "$ev_cli" --draft "$1" --sections Proof) && printf '%s' "$ev_json" | jq -er '.Proof'
}
ev_decide() {
    local key="$1" md="$2" ev_proof="" got=0 out rc=0 last
    if [ -z "$c25e_dir" ]; then
        ev_proof=$(ev_proof_of "$md") && got=1
    elif [ -f "$c25e_dir/$key.proof" ]; then
        ev_proof=$(cat "$c25e_dir/$key.proof") && got=1 # read-sink-ok: our own mktemp snapshot
    fi
    if [ "$got" -ne 1 ]; then
        echo "FAIL unread ($key: cannot read the Proof section of its jira mirror)"
        return 0
    fi
    out=$(bash "$ev_req" decide --proof <(printf '%s\n' "$ev_proof") --changed <(printf '%s\n' "$ev_changed") 2>&1) || rc=$?
    last=$(printf '%s\n' "$out" | awk 'NF { l = $0 } END { print l }')
    if [ "$rc" -ne 0 ]; then
        echo "FAIL unreadable input ($key: ${last#required.sh: })"
        return 0
    fi
    case "$last" in
        "evidence: required")
            last=$(printf '%s\n' "$out" | sed -n 's/^required\.sh: opt-out refused: //p' | awk '{ printf "%s%s", s, $0; s = "; " }')
            echo "REQ${last:+ $key: $last}" ;;
        "evidence: not required ("*")") last="${last#evidence: not required (}"; echo "OK ${last%)}" ;;
        *) echo "FAIL unreadable input ($key: required.sh answered: ${last:-no output})" ;;
    esac
}
pr_mb=""
pr_mb_err=""
pr_fetch_done=0
pr_mb_done=0
_TIMEOUT_BIN=""
# shellcheck source=../../lib/timeout-bin.sh
. "$(cd "$SELF_DIR/../../lib" && pwd)/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: an empty _TIMEOUT_BIN leaves the fetches unbounded
pr_mb_git() { ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 "${pr_t:-15}"} git "$@"; }
pr_fetch_why=""
pr_fetch_spent=0
pr_t=""
pr_fetch_git() {
    local limit="${READY_CHECK_FETCH_LIMIT:-25}" try=1 rc words first="" log start=$SECONDS at pr_t
    case "$limit" in ''|0*|*[!0-9]*|???*) limit=25 ;; esac
    [ "$limit" -le 25 ] || limit=25
    pr_fetch_why="timed out, the run's ${limit} s for fetches are used up"
    log=$(mktemp -t ready-check-fetch.XXXXXX 2>/dev/null) || log=/dev/null  # swallow-ok: no file loses git's words only, the exit code still decides
    while :; do
        pr_t=$((limit - pr_fetch_spent - (SECONDS - start)))
        [ "$pr_t" -gt 0 ] || break
        at=$SECONDS; rc=0; pr_mb_git fetch "$@" >"$log" 2>&1 || rc=$?
        [ "$rc" -ne 0 ] || { pr_fetch_why=""; break; }
        words=$(tr -s '[:space:]' ' ' < "$log" | sed 's#://[^[:space:]]*@#://#g')
        case "$rc" in 124|137) [ $((SECONDS - at)) -lt $((pr_t - 1)) ] || words="timed out, limit ${limit} s${words:+: $words}" ;; esac
        pr_fetch_why="${words:-git exit $rc}"
        first="${first:-$pr_fetch_why}"
        [ "$try" -lt 3 ] && [ $((limit - pr_fetch_spent - (SECONDS - start))) -gt "$try" ] || break
        sleep "$try"; try=$((try + 1))
    done
    pr_fetch_spent=$((pr_fetch_spent + SECONDS - start))
    [ "$log" = /dev/null ] || rm -f "$log"
    [ -n "$pr_fetch_why" ] || return 0
    [ -z "$first" ] || [ "$first" = "$pr_fetch_why" ] || pr_fetch_why="first try: $first; last try: $pr_fetch_why"
    return 1
}
pr_fetch_absent() { printf '%s' "${pr_fetch_why:-fetched, but the pull request head does not hold it: it moved, or the sha is wrong}"; }
pr_fetch() {
    if [ "$pr_fetch_done" -eq 0 ]; then
        pr_fetch_done=1
        if ! pr_fetch_git -q origin '+refs/heads/main:refs/remotes/origin/main'; then
            pr_mb_err="cannot fetch origin/main: $pr_fetch_why"
        elif ! git cat-file -e "$SHA^{commit}" 2>/dev/null \
            && { ! pr_fetch_git -q origin "refs/pull/$PR/head" || ! git cat-file -e "$SHA^{commit}" 2>/dev/null; }; then
            pr_mb_err="cannot fetch PR head $SHA: $(pr_fetch_absent)"
        fi
    fi
    [ -z "$pr_mb_err" ]
}
pr_merge_base() {
    pr_fetch || return 1
    if [ "$pr_mb_done" -eq 0 ]; then
        pr_mb_done=1
        if ! pr_mb=$(git merge-base refs/remotes/origin/main "$SHA" 2>/dev/null) || [ -z "$pr_mb" ]; then  # swallow-ok: rc checked, a failure FAILs its caller
            pr_mb=""
            pr_mb_err="cannot read the merge-base with origin/main"
        fi
    fi
    [ -z "$pr_mb_err" ]
}
paper_walk() {
    local c=$1 line p
    printf '%s\n' "$c"
    while line=$(git rev-list --parents -n 1 "$c" 2>/dev/null); do  # swallow-ok: an unreadable commit ends the walk, so no older paper is found
        read -r -a p <<<"$line"
        [ "${#p[@]}" -eq 3 ] || break
        c=${p[1]}
        printf '%s\n' "$c"
    done
}
paper_carries() {
    local m base
    m=$(
        # shellcheck source=/dev/null
        . "$SELF_DIR/../../lib/go-gate.sh" 2>/dev/null || exit 1  # swallow-ok: rc 1 carries no paper
        go_clean_main_merge "$PWD" "$1" "$SHA"
    ) || return 1
    base=$("$GH" api "repos/$nwo/pulls/$PR" --jq '[.base.ref,.base.sha,.head.sha]|@tsv' 2>/dev/null | cut -f2)  # swallow-ok: an unread base carries no paper below
    [[ "$base" =~ ^[0-9a-f]{40}$ ]] && git merge-base --is-ancestor "$m" "$base" 2>/dev/null
}
ev_read_comments() {
    local p page n
    ev_pages=""
    for p in 1 2 3 4 5 6 7 8 9 10; do
        if ! page=$("$GH" api "repos/$owner/$repo/issues/$PR/comments?per_page=100&page=$p"); then
            [ -s "${_RCD_REFUSED:-/dev/null}" ] && exit 2
            return 1
        fi
        n=$(printf '%s' "$page" | jq 'length') || return 1
        ev_pages="$ev_pages$page
"
        [ "$n" -ge 100 ] || break
    done
    return 0
}
if [ "$ONLY7" -eq 0 ]; then
    ev_lib="$(cd "$SELF_DIR/../../lib" && pwd)"
    ev_req="$SELF_DIR/../../evidence/required.sh"
    ev_cli="$SELF_DIR/../../../marketplace/plugins/himmel-ops/scripts/ticket-policy-cli.mjs"
    ev_title=$(printf '%s' "$snapshot" | jq -r '.[0].title // empty') || ev_title=""
    ev_out=""; ev_krc=0; ev_keys=""; ev_changed=""; ev_dir=""; ev_pages=""
    ev_keys_read=0; ev_keyless_dep=0; ev_unread_proof=""
    c25e_dir=$(mktemp -d "${TMPDIR:?}/ready-check-25e.XXXXXX" 2>/dev/null) || c25e_dir=""  # prim-ok: ready-check sources no prim.sh  # swallow-ok: 25e FAILs scratch-unavailable below
    if [ -z "$ev_title" ]; then
        ev_out="FAIL unread (cannot read the PR title)"
    elif [ ! -f "$ev_lib/ticket-status.sh" ] || [ ! -f "$ev_lib/jira-project.sh" ]; then
        ev_out="FAIL unread (no ticket-status.sh or jira-project.sh at $ev_lib)"
    else
        ev_keys=$(
            # shellcheck source=/dev/null
            . "$ev_lib/ticket-status.sh" || exit 70
            declare -F ticket_keys_from_title >/dev/null || exit 70
            ticket_keys_from_title "$ev_title" | tr '[:lower:]' '[:upper:]' | awk '!seen[$0]++'
        ) || ev_krc=$?
        [ "$ev_krc" -ne 0 ] || [ -n "$ev_keys" ] || ev_krc=1
        case "$ev_krc" in 0|1) ev_keys_read=1 ;; esac
        if [ "$ev_krc" -eq 1 ] && dep_pr_generated; then
            ev_keyless_dep=1
            ev_out="PASS not required (exempt: dependency-only PR)"
        elif [ "$ev_krc" -eq 1 ]; then
            ev_out="FAIL no ticket key in the title (put the ticket key in the PR title as [KEY])"
        elif [ "$ev_krc" -ne 0 ]; then
            ev_out="FAIL unread (cannot read the title's keys with $ev_lib/ticket-status.sh)"
        elif [ -z "${files_json:-}" ]; then
            ev_out="FAIL unread (cannot read the PR's files)"
        elif ! ev_prev=$(kept_files '.previous_filename // empty'); then
            ev_out="FAIL unread (cannot read the PR's renamed files)"
        elif [ ! -f "$ev_req" ] || [ ! -f "$ev_cli" ]; then
            ev_out="FAIL unread (no required.sh at $ev_req or ticket-policy-cli.mjs at $ev_cli)"
        elif ! ev_dir=$(
            # shellcheck source=/dev/null
            . "$ev_lib/jira-project.sh" && jira_mirror_dir) || [ -z "$ev_dir" ]; then
            ev_out="FAIL unread (cannot resolve the Jira mirror with $ev_lib/jira-project.sh)"
        else
            ev_changed=$(printf '%s\n%s\n' "$files_json" "$ev_prev" | awk 'NF')
            ev_req_any=0; ev_why=""; ev_refused=""
            for ev_k in $ev_keys; do
                [ -n "$c25e_dir" ] || break
                if [ ! -f "$ev_dir/$ev_k.md" ] || ! ev_proof_of "$ev_dir/$ev_k.md" > "$c25e_dir/$ev_k.proof"; then
                    rm -f "$c25e_dir/$ev_k.proof"
                    ev_unread_proof="${ev_unread_proof:-$ev_k}"
                fi
            done
            for ev_k in $ev_keys; do
                if [ ! -f "$ev_dir/$ev_k.md" ]; then
                    ev_res="FAIL unread ($ev_k jira mirror)"
                else
                    ev_res=$(ev_decide "$ev_k" "$ev_dir/$ev_k.md")
                fi
                case "$ev_res" in
                    FAIL*) ev_out="$ev_out
$ev_res" ;;
                    REQ) ev_req_any=1 ;;
                    "REQ "*) ev_req_any=1; ev_refused="${ev_refused:+$ev_refused; }${ev_res#REQ }" ;;
                    "OK "*) [ -n "$ev_why" ] || ev_why="${ev_res#OK }" ;;
                esac
            done
            if ! grep -q '^FAIL' <<< "$ev_out"; then
                if [ "$ev_req_any" -eq 0 ]; then
                    ev_out="PASS not required ($ev_why)"
                elif ! ev_read_comments; then
                    ev_out="FAIL unread (cannot read the PR comments)"
                elif ! ev_json=$(printf '%s' "$ev_pages" | jq -cs '.'); then
                    ev_out="FAIL unread (the PR comments are not JSON)"
                else
                    ev_m_rc=0
                    ev_m=$(bash "$ev_req" match --comments <(printf '%s\n' "$ev_json") --head "$SHA" 2>&1) || ev_m_rc=$?
                    ev_at=""
                    if [ "$ev_m_rc" -eq 1 ] && pr_fetch; then
                        for ev_h in $(paper_walk "$SHA" | sed 1d); do
                            ev_hm=$(bash "$ev_req" match --comments <(printf '%s\n' "$ev_json") --head "$ev_h" 2>&1) || continue
                            ! paper_carries "$ev_h" || { ev_m=$ev_hm; ev_m_rc=0; ev_at=" (recorded at $ev_h, only clean merges of main since)"; }
                            break
                        done
                    fi
                    ev_m=$(printf '%s\n' "$ev_m" | awk 'NF { l = $0 } END { print l }')
                    case "$ev_m_rc" in
                        0) ev_out="PASS ${ev_m#evidence: }$ev_at" ;;
                        1) ev_out="FAIL ${ev_m#evidence: }${ev_refused:+ (opt-out refused, $ev_refused)}" ;;
                        *) ev_out="FAIL unreadable input (${ev_m#required.sh: })" ;;
                    esac
                fi
            fi
        fi
    fi
    if grep -q '^FAIL' <<< "$ev_out"; then
        printf '%s\n' "$ev_out" | sed -n 's/^FAIL /[FAIL] 25. evidence: /p'
        mark_fail
    else
        printf '%s\n' "$ev_out" | sed -n 's/^PASS /[PASS] 25. evidence: /p'
    fi
fi

pr_ns_rows=""
pr_ns_done=0
pr_name_status() {
    pr_merge_base || return 1
    if [ "$pr_ns_done" -eq 0 ]; then
        pr_ns_done=1
        pr_ns_rows=$(git -c core.quotepath=off diff --name-status -M "$pr_mb"..."$SHA" 2>/dev/null) || pr_ns_done=2  # swallow-ok: rc recorded, callers FAIL on it
    fi
    [ "$pr_ns_done" -eq 1 ]
}

c25e_why=""
c25e_fail() { c25e_why="$1"; return 1; }
c25e_gh() {
    local out
    if ! out=$("$GH" "$@"); then
        [ -s "${_RCD_REFUSED:-/dev/null}" ] && exit 2
        return 1
    fi
    printf '%s' "$out"
}
c25e_policy() {
    local entry oid
    entry=$(git ls-tree "$1" -- "$2" 2>/dev/null) || return 1  # swallow-ok: rc 1 FAILs its caller as unread
    : > "$3" || return 1
    [ -n "$entry" ] || return 0
    oid=$(printf '%s\n' "$entry" | awk '{ print $3 }')
    git cat-file blob "$oid" > "$3" 2>/dev/null
}
c25e_browser() {
    local d="$c25e_dir" rows run runs rj best="" best_no=-1 tie=0 attempt jobs job state att newest="" f want
    local kind id target spec title entry node_rc
    rows=$(printf '%s' "${rollup:-}" | jq -c "$ROLLUP_LATEST_DEFS"'
        rollup_rows | map(select(.is_checkrun and .name == "e2e" and .workflow == "config-ui e2e"))' 2>/dev/null) \
        || { c25e_fail "unread statusCheckRollup"; return 1; }
    [ "$(printf '%s' "$rows" | jq 'length')" != 0 ] || { c25e_fail "no config-ui e2e run at the head"; return 1; }
    printf '%s' "$rows" | jq -e 'all(.[]; .run != null and .job != null)' >/dev/null || { c25e_fail "a config-ui e2e check has no run or job id"; return 1; }
    runs=$(printf '%s' "$rows" | jq -r '[.[].run] | unique | .[]')
    for run in $runs; do
        rj=$(c25e_gh api "repos/$owner/$repo/actions/runs/$run") || { c25e_fail "unread run $run"; return 1; }
        printf '%s' "$rj" | jq -e '(.run_number | type) == "number" and (.run_attempt | type) == "number"' >/dev/null 2>&1 \
            || { c25e_fail "unread run $run"; return 1; }
        state=$(printf '%s' "$rj" | jq -r '.run_number')
        if [ "$state" -gt "$best_no" ]; then
            best="$run"; best_no="$state"; tie=0
            printf '%s' "$rj" > "$d/run.json" || { c25e_fail "scratch unavailable"; return 1; }
        elif [ "$state" -eq "$best_no" ]; then
            tie=1
        fi
    done
    [ "$tie" -eq 0 ] || { c25e_fail "two config-ui e2e runs share run_number $best_no"; return 1; }
    [ "$(jq -r '.head_sha' "$d/run.json")" = "$SHA" ] || { c25e_fail "run $best is not at the head (head_sha)"; return 1; }
    attempt=$(jq -r '.run_attempt' "$d/run.json")
    jobs=$(c25e_gh api "repos/$owner/$repo/actions/runs/$best/attempts/$attempt/jobs?per_page=100") \
        || { c25e_fail "unread jobs of run $best attempt $attempt"; return 1; }
    job=$(printf '%s' "$jobs" | jq -r '[.jobs[] | select(.name == "e2e")] | if length == 1 then "\(.[0].id) \(.[0].status)/\(.[0].conclusion)" else empty end' 2>/dev/null) || job=""  # swallow-ok: no job row FAILs below
    [ -n "$job" ] || { c25e_fail "run $best attempt $attempt has no single e2e job"; return 1; }
    [ "${job#* }" = "completed/success" ] || { c25e_fail "the e2e job of run $best attempt $attempt is ${job#* }"; return 1; }
    state=$(printf '%s' "$rows" | jq -r --argjson run "$best" --argjson job "${job%% *}" '
        map(select(.run == $run and .job == $job))
        | if length == 0 then "none"
          else (map(select((.status == "COMPLETED" and .conclusion == "SUCCESS") | not) | "\(.status)/\(.conclusion)") | first // "ok") end')
    case "$state" in
        ok) ;;
        none) c25e_fail "no check for the current attempt of run $best"; return 1 ;;
        *) c25e_fail "the e2e check of run $best is $state"; return 1 ;;
    esac
    att=$(c25e_gh api "repos/$owner/$repo/actions/runs/$best/artifacts?per_page=100") || { c25e_fail "unread artifacts of run $best"; return 1; }
    state=$(printf '%s' "$att" | jq '[.artifacts[] | select(.name == "config-ui-e2e-attest")] | length' 2>/dev/null) || { c25e_fail "unread artifacts of run $best"; return 1; }  # swallow-ok: rc checked, FAILs as unread
    case "$state" in
        1) ;;
        0) c25e_fail "attestation missing on run $best"; return 1 ;;
        *) newest=$(printf '%s' "$att" | jq -er '[.artifacts[] | select(.name == "config-ui-e2e-attest") | .id | numbers] | max') || { c25e_fail "attestation ambiguous on run $best"; return 1; } ;;
    esac
    if [ -z "$newest" ]; then
        c25e_gh run download "$best" -R "$owner/$repo" -n config-ui-e2e-attest -D "$d/att" >/dev/null
    else # one per attempt of the run; run_attempt is compared below
        mkdir -p "$d/att" && "$GH" api "repos/$owner/$repo/actions/artifacts/$newest/zip" > "$d/att.zip" \
            && python3 -I -c 'import sys, zipfile; sys.stdout.buffer.write(zipfile.ZipFile(sys.argv[1]).read("e2e-attest.json"))' "$d/att.zip" > "$d/att/e2e-attest.json" 2>/dev/null
    fi || {
        [ -s "${_RCD_REFUSED:-/dev/null}" ] && exit 2
        c25e_fail "attestation unread (download of run $best failed)"; return 1
    }
    att="$d/att/e2e-attest.json"
    jq -e '.schema == 3 and (.tests | type) == "array"' "$att" >/dev/null 2>&1 || { c25e_fail "attestation unread (run $best)"; return 1; }
    for f in head_sha run_id run_attempt; do
        case "$f" in head_sha) want="\"$SHA\"" ;; run_id) want="$best" ;; *) want="$attempt" ;; esac
        jq -e --argjson want "$want" ".$f == \$want" "$att" >/dev/null 2>&1 || { c25e_fail "attestation $f does not match run $best"; return 1; }
    done
    for f in .github/workflows/config-ui-e2e.yml scripts/evidence/e2e-attest.mjs; do
        entry=$(git ls-tree refs/remotes/origin/main -- "$f" 2>/dev/null) || entry=""  # swallow-ok: an empty entry FAILs toolchain-not-main
        state=$(git ls-tree "$SHA" -- "$f" 2>/dev/null) || state=""  # swallow-ok: an empty entry FAILs toolchain-not-main
        [ -n "$entry" ] && [ "$entry" = "$state" ] || { c25e_fail "toolchain-not-main ($f)"; return 1; }
    done
    while read -r _ kind id target; do
        [ "$kind" = browser ] || continue
        spec="${target%%::*}"; title="${target#*::}"
        entry=$(git ls-tree "$SHA" -- "$spec" 2>/dev/null) || entry=""  # swallow-ok: an empty entry FAILs as not a regular file
        case "$entry" in "100644 blob "*) ;; *) c25e_fail "journey $id: $spec is not a regular file at the head"; return 1 ;; esac
        node_rc=0
        C25E_MJS="$SELF_DIR/../../evidence/e2e-attest.mjs" node -e '
            const { pathToFileURL } = require("url"), [att, spec, title] = process.argv.slice(1);
            import(pathToFileURL(process.env.C25E_MJS).href).then((m) => {
                process.exit(m.passes(JSON.parse(require("fs").readFileSync(att, "utf8")), spec, title) ? 0 : 1);
            }).catch(() => process.exit(2));' "$att" "$spec" "$title" </dev/null || node_rc=$?
        [ "$node_rc" -eq 0 ] || { c25e_fail "journey $id did not pass once on run $best ($spec :: $title)"; return 1; }
    done < "$d/required"
}
c25e_vm() {
    local kind id key rc out why file top
    while read -r _ kind id _; do
        [ "$kind" = vm ] || continue
        top=$(git rev-parse --show-toplevel 2>/dev/null) || { c25e_fail "unread repository"; return 1; }  # swallow-ok: rc checked, FAILs as unread
        why="no key declares it"
        for key in $ev_keys; do
            grep -qx -- "$id" <<< "$(bash "$ev_req" e2e --declared "$c25e_dir/$key.proof" </dev/null 2>/dev/null)" || continue  # swallow-ok: no declaring key leaves the row unproven, which FAILs
            file="${HIMMEL_VERIFY_HOME:-$HOME/.himmel/verify}/$SHA/t2/$key/$id.json"
            rc=0
            out=$(bash "$SELF_DIR/../../verify/t2.sh" --verify-receipt "$file" --head "$SHA" --key "$key" --id "$id" --repo "$top" </dev/null 2>&1) || rc=$?
            [ "$rc" -ne 0 ] || { why=""; break; }
            why="$key: $(printf '%s\n' "$out" | tail -n 1)"
        done
        [ -z "$why" ] || { c25e_fail "vm journey $id has no passing receipt ($why)"; return 1; }
    done < "$c25e_dir/required"
}
c25e_run() {
    local d="$c25e_dir" rc=0 last="" key extra=""
    [ "$ev_keys_read" -eq 1 ] || { c25e_fail "unread keys"; return 1; }
    [ -n "$ev_keys" ] || [ "$ev_keyless_dep" -eq 1 ] || { c25e_fail "no ticket key"; return 1; }
    [ -n "$d" ] || { c25e_fail "scratch unavailable"; return 1; }
    : > "$d/proof" || { c25e_fail "scratch unavailable"; return 1; }
    for key in $ev_keys; do
        [ "$ev_unread_proof" != "$key" ] && [ -f "$d/$key.proof" ] || { c25e_fail "unread proof $key"; return 1; }
        { cat "$d/$key.proof" && printf '\n'; } >> "$d/proof" || { c25e_fail "unread proof $key"; return 1; } # read-sink-ok: our own mktemp snapshot
    done
    pr_fetch || { c25e_fail "unread head ($pr_mb_err)"; return 1; }
    pr_name_status || { c25e_fail "unread changes"; return 1; }
    printf '%s\n' "$pr_ns_rows" | awk -F'\t' '
        NF < 2 { next }
        { for (i = 2; i <= NF; i++) if ($i ~ /^"/) exit 3 }
        $1 ~ /^R/ { print $2; print $3; next }
        $1 ~ /^C/ { print $3; next }
        { print $2 }' > "$d/changed" || { c25e_fail "unread changes (a quoted path)"; return 1; }
    c25e_policy refs/remotes/origin/main scripts/verify/e2e-proofs.tsv "$d/main-registry" || { c25e_fail "unread main-registry"; return 1; }
    c25e_policy "$SHA" scripts/verify/e2e-proofs.tsv "$d/head-registry" || { c25e_fail "unread head-registry"; return 1; }
    c25e_policy refs/remotes/origin/main scripts/verify/e2e-active "$d/active" || { c25e_fail "unread active"; return 1; }
    [ "$ev_keyless_dep" -eq 0 ] || extra=--keyless
    bash "$ev_req" e2e --proof "$d/proof" --changed "$d/changed" --title "$ev_title" --main-registry "$d/main-registry" \
        --head-registry "$d/head-registry" --active "$d/active" ${extra:+"$extra"} </dev/null > "$d/out" 2> "$d/err" || rc=$?
    if [ -s "$d/out" ] && [ "$(tail -c 1 "$d/out" | wc -l | tr -d ' ')" = 1 ]; then last=$(tail -n 1 "$d/out"); fi
    case "$rc $last" in
        "0 e2e: required"|"0 e2e: not required ("*")") ;;
        "1 e2e: FAIL "*) c25e_fail "${last#e2e: FAIL }"; return 1 ;;
        "2 "*)
            last=$(sed -n 's/^required\.sh: \(unread [^:]*\).*/\1/p' "$d/err" | head -n 1)
            c25e_fail "${last:-e2e output unrecognised}"; return 1 ;;
        *) c25e_fail "e2e output unrecognised"; return 1 ;;
    esac
    awk '$1 == "require"' "$d/out" > "$d/required" || { c25e_fail "scratch unavailable"; return 1; }
    if grep -q '^require browser ' "$d/required"; then c25e_browser || return 1; fi
    c25e_vm
}
c25e_verified() {
    local d="$c25e_dir" p
    local -a paths=()
    while IFS= read -r p; do paths+=("$p"); done < <(awk '
        FILENAME == ARGV[1] { active[$1] = 1; next }
        $1 == "path" && ($2 in active) { sub(/^path [^ ]+ /, ""); print }' "$d/active" "$d/out")
    : > "$d/verified.tmp" || return 1
    [ "${#paths[@]}" -eq 0 ] || bash "$ev_req" runtime "${paths[@]}" > "$d/verified.tmp" || return 1
    mv "$d/verified.tmp" "$d/25e-verified"
}
if [ "$ONLY7" -eq 0 ]; then
    if c25e_run && { c25e_verified || c25e_fail "cannot write the verified paths"; }; then
        if [ -s "$c25e_dir/required" ]; then
            echo "[PASS] 25e. required journeys passed at the head: $(awk '{ printf "%s%s", s, $3; s = ", " }' "$c25e_dir/required")"
        else
            echo "[PASS] 25e. not required (no active-kind path)"
        fi
    else
        echo "[FAIL] 25e. $c25e_why"
        mark_fail
    fi
fi

if [ "$ONLY7" -eq 0 ]; then
    if [ "${READY_CHECK_LIVE_VERIFY:-0}" != 1 ]; then
        echo "NOTE 26. not re-run (status read)"
    else
        c26_helper="$(anchor_primary)/scripts/verify/check26.sh"
        c26_lib="$(cd "$SELF_DIR/../../lib" && pwd)"
        c26_title=$(printf '%s' "$snapshot" | jq -r '.[0].title // empty' 2>/dev/null) || c26_title=""  # swallow-ok: an unread title leaves no keys, so check 26 reports no driver
        c26_cross=$(printf '%s' "$snapshot" | jq -r 'if .[0].isCrossRepository == true then 1 else 0 end' 2>/dev/null) || c26_cross=0  # swallow-ok: an unread flag is not a fork, and the fork rule only narrows
        c26_keys=$(
            # shellcheck source=/dev/null
            . "$c26_lib/ticket-status.sh" 2>/dev/null || exit 0
            ticket_keys_from_title "$c26_title" | tr '[:lower:]' '[:upper:]' | awk '!seen[$0]++' | paste -sd' ' -
        ) || c26_keys=""
        c26_dep=0
        opt_reads_start
        ! ( export GH_READ_REFUSED_FILE="$rc_opt_reads" GH_READ_TIMEOUT=15; dep_pr_generated ) || c26_dep=1
        c26_at="${_RCD_DEADLINE_AT:-}"
        case "$c26_at" in ''|*[!0-9]*) c26_at="" ;; esac
        if [ -z "$c26_at" ] && [ -z "${_RCD_DEADLINE_AT:-}" ]; then
            case "${READY_CHECK_DEADLINE:-450}" in ''|0|*[!0-9]*) ;; *) c26_at=$(( RC_START + 10#${READY_CHECK_DEADLINE:-450} )) ;; esac
        fi
        c26_dir=$(mktemp -d "${TMPDIR:?}/ready-check-c26.XXXXXX" 2>/dev/null) || c26_dir=""  # prim-ok: ready-check sources no prim.sh  # swallow-ok: no scratch reads as unread scratch-unavailable
        c26_names="" c26_na=""
        if [ -n "$c26_dir" ]; then c26_names="$c26_dir/names"; else c26_na=1; fi
        c26_base=""
        if [ -n "$c26_names" ] && pr_merge_base && git diff --name-status -M -z "$pr_mb"..."$SHA" > "$c26_names" 2>/dev/null; then  # swallow-ok: a failed write leaves no names file, which the helper reports as unread
            c26_base="$pr_mb"
        else
            c26_names=""
        fi
        if [ ! -f "$c26_helper" ]; then
            echo "NOTE 26. check26.sh is not on the anchor yet; nothing was re-run"
        else
            c26_gm=$(bash "$c26_helper" --print-mode --anchor "$(anchor_primary)" 2>/dev/null) || c26_gm=enforce  # swallow-ok: a failed mode read counts as enforce
            c26_rc=0
            c26_out=$(bash "$c26_helper" --pr "$PR" --head "$SHA" --base "$c26_base" --title "$c26_title" --keys "$c26_keys" \
                --names "$c26_names" ${c26_na:+--scratch-unavailable} --anchor "$(anchor_primary)" ${c26_at:+--deadline-at "$c26_at"} --cross-repo "$c26_cross" --dep-pr "$c26_dep" 2>&1 </dev/null) || c26_rc=$?
            printf '%s\n' "$c26_out"
            if [ "$c26_rc" -ne 0 ]; then
                [ "$c26_gm" = observe ] || opt_reads_count
                if [ "$c26_gm" = observe ]; then
                    echo "NOTE 26. helper exited $c26_rc (observe: not blocking)"
                elif [ "$c26_rc" -eq 1 ]; then
                    mark_fail
                else
                    echo "[FAIL] 26. unread helper-exit-$c26_rc"
                    mark_fail
                fi
            fi
        fi
        [ -z "$c26_dir" ] || rm -rf "$c26_dir"
    fi
    [ -z "$c25e_dir" ] || rm -rf "$c25e_dir"
fi

if [ "$ONLY7" -eq 0 ]; then
plug_prev=""
plug_prev_ok=1
if [ -n "$files_json" ]; then
    plug_prev=$(kept_files '.previous_filename // empty' 2>/dev/null) || plug_prev_ok=0  # swallow-ok: rc checked, an unreadable rename list FAILs check 9
fi
plug_files=$(printf '%s\n%s\n' "$files_json" "$plug_prev" | grep -E '^marketplace/plugins/[^/]+/' || true)
if [ -z "$files_json" ]; then
    echo "[FAIL] 9. cannot read PR files — plugin version bump not checked"
    mark_fail
elif [ "$plug_prev_ok" -eq 0 ]; then
    echo "[FAIL] 9. cannot read the paths the PR renames from — plugin version bump not checked"
    mark_fail
elif [ -z "$plug_files" ]; then
    echo "[PASS] 9. no plugin files touched — version bump not applicable"
else
    bump_err=""
    plug_equal=""
    plug_manifest_ver() {
        git show "$1:marketplace/plugins/$2/.claude-plugin/plugin.json" 2>/dev/null | jq -r '.version // empty' 2>/dev/null
    }
    plug_removed() {
        local left listed
        left=$(git ls-tree -r --name-only "$1" -- "marketplace/plugins/$2" 2>/dev/null) || return 1  # swallow-ok: a failed read counts as not removed
        [ -z "$left" ] || return 1
        listed=$(git show "$1:marketplace/.claude-plugin/marketplace.json" 2>/dev/null | jq -r --arg n "$2" '[.plugins[] | select(.name == $n or ((.source // "") | tostring | rtrimstr("/") | endswith("/" + $n)))] | length' 2>/dev/null)  # swallow-ok: unreadable counts as listed
        [ "$listed" = "0" ]
    }
    plug_manifest_rest() {
        local r
        r=$(git show "$1:marketplace/plugins/$2/.claude-plugin/plugin.json" 2>/dev/null | jq -S -c 'del(.version)' 2>/dev/null) || r="!"  # swallow-ok: an unreadable manifest compares as "!"
        printf '%s' "$r"
    }
    plug_equal_raised() {
        local mb="$1" p="$2" mpath="marketplace/plugins/$2/.claude-plugin/plugin.json" mb_v shas sha v cuts
        [ "$3" = "$4" ] || return 1
        mb_v=$(plug_manifest_ver "$mb" "$p") || return 1
        grep -qxE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$mb_v" || return 1
        jq -n -e --arg a "$mb_v" --arg b "$4" 'def k: split(".") | map(tonumber); ($b | k) > ($a | k)' >/dev/null 2>&1 || return 1
        shas=$(git rev-list --first-parent "$mb..refs/remotes/origin/main" -- "$mpath" 2>/dev/null) || return 1  # swallow-ok: rc checked, a failure refuses equality
        for sha in $shas; do
            v=$(plug_manifest_ver "$sha" "$p") || return 1
            [ "$v" = "$mb_v" ] || [ "$v" = "$4" ] || return 1
        done
        cuts=$(git rev-list --first-parent "$mb..refs/remotes/origin/main" -- VERSION 2>/dev/null) || return 1  # swallow-ok: rc checked, a failure refuses equality
        [ -z "$cuts" ]
    }
    plug_above_main() {
        local p="$1" mpath="marketplace/plugins/$1/.claude-plugin/plugin.json" m_ls p_ls m_ver p_ver
        if ! m_ls=$(git ls-tree --name-only refs/remotes/origin/main -- "$mpath" 2>/dev/null); then
            bump_err="$bump_err; $p cannot read origin/main's tree"
            return 0
        fi
        [ -n "$m_ls" ] || return 0
        if ! p_ls=$(git ls-tree --name-only "$SHA" -- "$mpath" 2>/dev/null); then
            bump_err="$bump_err; $p cannot read the PR tree"
            return 0
        fi
        if [ -z "$p_ls" ] && plug_removed "$SHA" "$p"; then return 0; fi
        m_ver=$(plug_manifest_ver refs/remotes/origin/main "$p")
        p_ver=$(plug_manifest_ver "$SHA" "$p")
        if ! grep -qxE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$m_ver" \
            || ! grep -qxE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$p_ver"; then
            bump_err="$bump_err; $p version not plain x.y.z (main '${m_ver:-none}', PR '${p_ver:-none}')"
            return 0
        fi
        if ! jq -n -e --arg a "$m_ver" --arg b "$p_ver" '
            def k: split(".") | map(tonumber);
            ($b | k) > ($a | k)' >/dev/null 2>&1; then
            if [ -n "${2:-}" ] && plug_equal_raised "$2" "$p" "$m_ver" "$p_ver"; then
                plug_equal="$plug_equal${plug_equal:+, }$p $p_ver"
                return 0
            fi
            bump_err="$bump_err; $p is $p_ver in the PR but origin/main is already $m_ver — bump above main"
        fi
        return 0
    }
    if ! pr_merge_base; then
        bump_err="$pr_mb_err"
    elif plug_mb="$pr_mb"; ! plug_rel=$(git diff --name-only "$plug_mb" "$SHA" -- VERSION 2>/dev/null); then  # swallow-ok: rc checked, a failure FAILs check 9
        bump_err="cannot read the VERSION diff against the merge-base"
    elif [ -z "$plug_rel" ]; then
        for plug in $(printf '%s\n' "$plug_files" | sed -n 's#^marketplace/plugins/\([^/]*\)/.*#\1#p' | sort -u); do
            main_path="marketplace/plugins/$plug/.claude-plugin/plugin.json"
            if ! mb_ls=$(git ls-tree --name-only "$plug_mb" -- "$main_path" 2>/dev/null); then  # swallow-ok: rc checked, a failure FAILs check 9
                bump_err="$bump_err; $plug cannot read the merge-base tree"
                continue
            fi
            if ! pr_ls=$(git ls-tree --name-only "$SHA" -- "$main_path" 2>/dev/null); then  # swallow-ok: rc checked, a failure FAILs check 9
                bump_err="$bump_err; $plug cannot read the PR tree"
                continue
            fi
            if [ -z "$mb_ls" ]; then plug_above_main "$plug"; continue; fi
            if [ -z "$pr_ls" ] && plug_removed "$SHA" "$plug"; then continue; fi
            plug_other=$(printf '%s\n' "$plug_files" | grep -F "marketplace/plugins/$plug/" | grep -vxF "$main_path" || true)  # swallow-ok: grep exits 1 when the plugin has no file but its manifest
            plug_changed=0
            [ -z "$plug_other" ] || plug_changed=1
            if [ "$plug_changed" -eq 0 ] && [ "$(plug_manifest_rest "$plug_mb" "$plug")" != "$(plug_manifest_rest "$SHA" "$plug")" ]; then
                plug_changed=1
            fi
            if [ "$plug_changed" -eq 0 ]; then
                mb_ver=$(plug_manifest_ver "$plug_mb" "$plug")
                pr_ver=$(plug_manifest_ver "$SHA" "$plug")
                if [ "$mb_ver" != "$pr_ver" ]; then
                    bump_err="$bump_err; $plug went ${mb_ver:-none} to ${pr_ver:-none} but no other file of $plug changed — a bump needs a change to the plugin; leave it as it is"
                fi
                continue
            fi
            plug_above_main "$plug" "$plug_mb"
        done
    else
        for plug in $(printf '%s\n' "$plug_files" | sed -n 's#^marketplace/plugins/\([^/]*\)/.*#\1#p' | sort -u); do
            plug_above_main "$plug"
        done
    fi
    if [ -z "$bump_err" ]; then
        if [ -z "$plug_rel" ]; then
            echo "[PASS] 9. every plugin the PR changes is bumped above current origin/main${plug_equal:+; equal to current origin/main, raised from an older merge-base: $plug_equal}"
        else
            echo "[PASS] 9. release cut: every plugin the PR touches is versioned above current origin/main"
        fi
    else
        echo "[FAIL] 9. plugin version:${bump_err#;}"
        mark_fail
    fi
fi
fi

if [ "$ONLY7" -eq 0 ]; then
WF_DISPATCH_EXEMPT="
.github/workflows/ci-image.yml
.github/workflows/codeowner-review-gate.yml
.github/workflows/main-sweep-red.yml
.github/workflows/pr-policy.yml
.github/workflows/pr-title-lint.yml
.github/workflows/release.yml
"
# shellcheck disable=SC2016  # the step name is the workflow's literal script line, $SUITES unexpanded
WF_SUITE_STEPS=$(printf '%s\t%s' macos-cadence.yml 'Run if [ -n "$SUITES" ]; then')
WF_DERIVED_JOBS=$(printf '%s\t%s\t%s' 'macos-cadence / summary' 'macos-cadence / summary' 'macOS jobs must have passed')
wf_files=$(printf '%s\n' "$files_json" | grep -E '^\.github/workflows/[^/]+\.ya?ml$' || true)
if [ -z "$files_json" ]; then
    echo "[FAIL] 10. cannot read PR files — workflow_dispatch run not checked"
    mark_fail
elif [ -z "$wf_files" ]; then
    echo "[PASS] 10. no workflow files touched — workflow_dispatch run not applicable"
else
    wf_err=""; wf_ids=""; wf_notes=""; wf_note=""; wf_why=""
    wf_failed_jobs() {
        local body fmt sel='.conclusion != null and (.conclusion | IN("success", "skipped", "neutral") | not)'
        fmt="\"\\(.name)\\t\\(.conclusion)\\t\" + (if (.steps | type) == \"array\" then [.steps[] | select($sel) | .name] | join(\"\\u001f\") else \"\\u001e\" end)"
        [ "${2:-}" != main ] || { sel='.conclusion | IN("failure", "timed_out")'; fmt=.name; }
        body=$("$GH" run view "$1" --repo "$nwo" --json jobs 2>/dev/null) || return 1  # swallow-ok: a failed read returns 1, the caller reads it as not pre-existing
        printf '%s' "$body" | jq -r ".jobs[]? | select($sel) | $fmt" 2>/dev/null | sort -u  # swallow-ok: unparsable jobs read as an empty set, which the caller rejects
    }
    wf_failed_suites() {
        local log
        log=$("$GH" run view "$1" --repo "$nwo" --log 2>/dev/null) || return 1  # swallow-ok: a failed read returns 1, the caller reads it as UNRESOLVED
        printf '%s\n' "$log" | awk -F'\t' 'NF >= 3 && $3 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z / {
            t = substr($3, index($3, " ") + 1)
            if (index(t, "[FAIL] ") == 1) t = substr(t, 8)
            else if (index(t, "[CAP EXCEEDED] ") == 1) t = substr(t, 16)
            else next
            split(t, a, " ")
            if (a[1] != "") print $1 "\t" a[1]
        }' | sort -u
    }
    wf_join() { awk 'length($0) { printf "%s%s", (n++ ? ", " : ""), $0 }'; }
    wf_off_list() {
        local off
        off=$(printf '%s' "$1" | tr '\037' '\n' | grep -vxF -f <(printf '%s\n' "$2"))
        [ "$?" -le 1 ] || return 1
        printf '%s\n' "$off" | sed -n 1p
    }
    wf_preexisting() {
        local main_runs main_row main_id main_event pr_jobs main_jobs pr_s main_s name concl steps suites row why
        local expl="" derived="" unres="" pairs="" bad="" suite_steps rc
        wf_why=""
        main_runs=$("$GH" run list --repo "$nwo" --workflow "$1" --branch "${tp_branch:-main}" --json databaseId,status,conclusion,event --limit 20 2>/dev/null) || { wf_why="cannot read main's runs"; return 1; }  # swallow-ok: a failed read sets wf_why and returns 1
        main_row=$(printf '%s' "$main_runs" | jq -r '[.[] | select(.status == "completed" and (.event == "schedule" or .event == "push"))][0] | select(.conclusion == "failure" or .conclusion == "timed_out") | "\(.databaseId) \(.event)"' 2>/dev/null)  # swallow-ok: unparsable runs read as empty, which returns 1 on the next line
        [ -n "$main_row" ] || return 1
        main_id="${main_row%% *}"; main_event="${main_row#* }"
        pr_jobs=$(wf_failed_jobs "$2") && [ -n "$pr_jobs" ] || { wf_why="cannot read the failed jobs of run $2"; return 1; }
        main_jobs=$(wf_failed_jobs "$main_id" main) && [ -n "$main_jobs" ] || { wf_why="cannot read the failed jobs of main run $main_id"; return 1; }
        pr_s=$(wf_failed_suites "$2") || { wf_why="UNRESOLVED: the log of run $2 cannot be read, so its failed suites cannot be compared"; return 1; }
        main_s=$(wf_failed_suites "$main_id") || { wf_why="UNRESOLVED: the log of run $main_id cannot be read, so its failed suites cannot be compared"; return 1; }
        suite_steps=$(printf '%s\n' "$WF_SUITE_STEPS" | WF_W="$1" awk -F'\t' '$1 == ENVIRON["WF_W"] { print substr($0, length($1) + 2) }')
        while IFS="$(printf '\t')" read -r name concl steps; do
            [ -n "$name" ] || continue
            suites=$(printf '%s\n' "$pr_s" | WF_J="$name" awk -F'\t' '$1 == ENVIRON["WF_J"]')
            row=$(printf '%s\n' "$WF_DERIVED_JOBS" | WF_J="$name" awk -F'\t' '$1 == ENVIRON["WF_J"] { print; exit }')
            why=""
            if [ "$concl" != failure ]; then why="$concl"
            elif [ "$steps" = "$(printf '\036')" ]; then why="steps unreadable"
            elif [ -z "$steps" ]; then why="no failed step"
            elif [ -n "$row" ]; then
                if ! why=$(wf_off_list "$steps" "$(printf '%s' "$row" | cut -f3)"); then why="derived: steps cannot be compared"
                elif [ -n "$why" ]; then why="derived: failed step $why"
                elif ! printf '%s\n' "$main_jobs" | grep -qxF -- "$(printf '%s' "$row" | cut -f2)"; then why="derived: main's $(printf '%s' "$row" | cut -f2) not red"
                elif [ -z "$suites" ]; then derived="$derived
$name"; continue
                fi
            fi
            if [ -z "$why" ] && [ -z "$suites" ]; then why="no failed suite"
            elif [ -z "$why" ]; then
                if ! why=$(wf_off_list "$steps" "$suite_steps"); then why="steps cannot be compared"
                elif [ -n "$why" ]; then why="failed step $why"; fi
            fi
            if [ -n "$why" ]; then unres="$unres
$name ($why)"; continue; fi
            expl="$expl
$name"; pairs="$pairs
$suites"
        done <<EOF
$pr_jobs
EOF
        bad=$(printf '%s\n' "$pairs" | cut -f2 | sed '/^$/d' | sort -u | grep -vxFf <(printf '%s\n' "$main_s" | cut -f2 | sed '/^$/d')) && rc=0 || rc=$?
        [ "$rc" -le 1 ] || { wf_why="cannot compare the failed suites of run $2 with main run $main_id"; return 1; }
        [ -z "$bad" ] || wf_why="run $2 failed on suites not red on main run $main_id: $(awk -F'\t' 'NR == FNR { b[$0]; next } $2 in b { print $2 " (" $1 ")" }' <(printf '%s\n' "$bad") <(printf '%s\n' "$pairs") | wf_join)"
        [ -z "$unres" ] || wf_why="${wf_why:+$wf_why; }UNRESOLVED: run $2 job(s) the logs do not explain: $(printf '%s\n' "$unres" | wf_join)"
        [ -n "$expl" ] || [ -z "$derived" ] || wf_why="${wf_why:+$wf_why; }UNRESOLVED: run $2 failed only derived job(s) ($(printf '%s\n' "$derived" | wf_join)), which name no suite"
        [ -z "$wf_why" ] && [ -n "$expl" ] || return 1
        wf_note="PRE-EXISTING: $1 dispatch run $2 failed only on suites already red on main ($main_event run $main_id): $(printf '%s\n' "$pairs" | cut -f2 | sed '/^$/d' | sort -u | wf_join); failed job(s): $(printf '%s\n' "$expl" | wf_join)${derived:+; derived job(s) red with them: $(printf '%s\n' "$derived" | wf_join)}"
    }
    wf_wiring_only() {
        local patch bad wiring_lines
        wiring_lines=$(cat <<'LINES'
run-name: "${{ inputs.suites != '' && format('macos-cadence suites: {0}', inputs.suites) || 'CI (os:macos cadence)' }}"
inputs:
suites:
description: 'Space-separated repo-relative suite paths; set = run only these on one runner'
required: false
default: ''
type: string
shard: ${{ fromJSON(inputs.suites == '' && '[1, 2, 3, 4, 5, 6, 7, 8]' || '[1]') }}
run: |
if [ -n "$SUITES" ]; then
set -f
printf '%s\n' $SUITES > macos-suites.txt
if grep -qvE '^[A-Za-z0-9_./-]+$' macos-suites.txt || grep -q '\.\.' macos-suites.txt; then
echo "::error::suites must be plain repo-relative paths"
exit 2
fi
bash scripts/ci/run-shell-tests.sh --only-list macos-suites.txt .
else
bash scripts/ci/run-shell-tests.sh --shard ${{ matrix.shard }}/8 .
SUITES: ${{ inputs.suites }}
LINES
)
        patch=$(kept_files "select(.filename == \"$1\") | .patch // empty") || { wf_why="cannot read the diff of $1"; return 1; }  # swallow-ok: a failed read sets wf_why and returns 1
        [ -n "$patch" ] || { wf_why="the diff of $1 is not available"; return 1; }
        bad=$(printf '%s\n' "$patch" | WF_WIRING_LINES="$wiring_lines" awk -v frag=" && inputs.suites == ''" '
            function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
            function gained(s) { return length(s) > length(frag) && substr(s, length(s) - length(frag) + 1) == frag }
            function inert(l) { return l == "" || l ~ /^#/ }
            BEGIN {
                n = split(ENVIRON["WF_WIRING_LINES"], w, "\n")
                for (i = 1; i <= n; i++) ok[w[i]] = 1
                old["shard: [1, 2, 3, 4, 5, 6, 7, 8]"] = 1
                old["run: bash scripts/ci/run-shell-tests.sh --shard ${{ matrix.shard }}/8 ."] = 1
            }
            /^@@/ { next }
            /^\+/ { added[++na] = trim(substr($0, 2)); next }
            /^-/ { removed[++nr] = trim(substr($0, 2)); next }
            END {
                for (i = 1; i <= nr; i++) gone[removed[i]] = 1
                for (i = 1; i <= na; i++) {
                    l = added[i]
                    if (gained(l) && substr(l, 1, length(l) - length(frag)) in gone) { twin[substr(l, 1, length(l) - length(frag))] = 1; continue }
                    if (!inert(l) && !(l in ok)) { print "+" l; exit }
                }
                for (i = 1; i <= nr; i++)
                    if (!inert(removed[i]) && !(removed[i] in old) && !(removed[i] in twin)) { print "-" removed[i]; exit }
            }') || { wf_why="cannot judge the diff of $1"; return 1; }  # swallow-ok: a failed awk sets wf_why and returns 1
        if [ -n "$bad" ]; then
            wf_why="$1 changes more than the suites wiring (${bad}), so an unfiltered dispatch at the head is required"
            return 1
        fi
    }
    wf_suites_proof() {
        local wf_name="$1" row id title names s f log changed_suites pass="" bad="" uncovered=""
        wf_why=""
        wf_sp_id=""
        [ "$1" = macos-cadence.yml ] || return 1
        row=$(printf '%s' "$2" | jq -r --arg h "$SHA" '[.[] | select(.headSha == $h and .status == "completed" and (.displayTitle // "" | startswith("macos-cadence suites:")))][0] | select(. != null) | "\(.databaseId) \(.displayTitle)"' 2>/dev/null)  # swallow-ok: unparsable runs read as no suites run, the caller fails closed
        [ -n "$row" ] || return 1
        id="${row%% *}"; title="${row#* }"; names="${title#macos-cadence suites:}"
        # shellcheck disable=SC2086  # word-splitting the named paths IS the point (repo paths carry no whitespace)
        set -- $names
        if [ "$#" -eq 0 ]; then wf_why="run $id names no suites"; return 2; fi
        wf_wiring_only ".github/workflows/$wf_name" || return 2
        changed_suites=$(printf '%s\n' "$files_json" | grep -E '(^|/)test-[^/]*\.sh$' || true)  # swallow-ok: no changed suite is grep rc 1, and an empty set is the answer
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            case " $* " in *" $f "*) ;; *) uncovered="$uncovered, $f" ;; esac
        done <<EOF
$changed_suites
EOF
        if [ -n "$uncovered" ]; then
            wf_why="suites run $id does not name the suite(s) the PR changes: ${uncovered#, }"
            return 2
        fi
        log=$("$GH" run view "$id" --repo "$nwo" --log 2>/dev/null) || { wf_why="cannot read the log of run $id"; return 2; }  # swallow-ok: a failed read sets wf_why and returns 2, which the caller reports as a failure
        for s in "$@"; do
            if printf '%s\n' "$log" | awk -F'\t' -v want="[PASS] $s (" 'NF >= 3 && $3 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z / { if (index(substr($3, index($3, " ") + 1), want) == 1) f = 1 } END { exit !f }'; then pass="$pass, PASS $s"; else bad="$bad, $s"; fi
        done
        if [ -n "$bad" ]; then
            wf_why="suites run $id: named suite(s) with no [PASS] line (failed or never ran): ${bad#, }"
            return 2
        fi
        wf_sp_id="$id"
        wf_note="PER-SUITE: $wf_name dispatch run $id, red or green overall, named $# suite(s) and every one passed: ${pass#, }"
    }
    wf_branch=$(printf '%s' "$snapshot" | jq -r '.[0].headRefName // empty' 2>/dev/null)
    wf_own_patch_id() {
        local d p
        d=$(git --literal-pathspecs diff --no-color --no-ext-diff --no-textconv --no-renames --binary "$1" "$2" -- "$3" 2>/dev/null) || return 1  # swallow-ok: rc checked, an unreadable diff fails the comparison closed
        [ -n "$d" ] || return 0
        p=$(printf '%s\n' "$d" | git patch-id --verbatim 2>/dev/null) || return 1  # swallow-ok: rc checked, an unreadable id fails the comparison closed
        p=${p%% *}
        [ -n "$p" ] || return 1
        printf '%s' "$p"
    }
    wf_own_patch_same() {
        local a_mb a_id h_id
        if [ -z "$wf_main_ref" ]; then
            git fetch -q origin '+refs/heads/main:refs/remotes/origin/main' 2>/dev/null || return 1  # swallow-ok: an unfetchable main fails the comparison closed
            wf_main_ref=refs/remotes/origin/main
            wf_head_mb=$(git merge-base "$wf_main_ref" "$SHA" 2>/dev/null) || wf_head_mb=""  # swallow-ok: an empty merge-base fails the comparison closed below
        fi
        [ -n "$wf_head_mb" ] || return 1
        a_mb=$(git merge-base "$wf_main_ref" "$1" 2>/dev/null) || return 1  # swallow-ok: rc checked, no merge-base fails the comparison closed
        a_id=$(wf_own_patch_id "$a_mb" "$1" "$2") || return 1
        h_id=$(wf_own_patch_id "$wf_head_mb" "$SHA" "$2") || return 1
        [ "$a_id" = "$h_id" ]
    }
    wf_main_ref=""; wf_head_mb=""
    wf_ancestor_preexisting() {
        local rows id anc f a_ent h_ent changed prev_files
        wf_why=""
        [ -n "$wf_branch" ] || return 1
        rows=$("$GH" run list --repo "$nwo" --workflow "$1" --event workflow_dispatch --branch "$wf_branch" --json databaseId,event,status,conclusion,headSha,headBranch,displayTitle --limit 20 2>/dev/null) || { wf_why="cannot list the branch's dispatch runs"; return 1; }  # swallow-ok: a failed read sets wf_why and returns 1
        rows=$(printf '%s' "$rows" | jq -r --arg h "$SHA" --arg b "$wf_branch" '.[] | select(.event == "workflow_dispatch" and .status == "completed" and .conclusion == "failure" and .headBranch == $b and .headSha != $h and ((.displayTitle // "") | startswith("macos-cadence suites:") | not)) | "\(.databaseId) \(.headSha)"' 2>/dev/null)  # swallow-ok: unparsable runs read as none, which returns 1 on the next line
        [ -n "$rows" ] || return 1
        prev_files=$(kept_files '.previous_filename // empty' 2>/dev/null) || { wf_why="cannot read the paths the PR renames from"; return 1; }  # swallow-ok: a failed read sets wf_why and returns 1
        if ! git cat-file -e "$SHA^{commit}" 2>/dev/null \
            && { ! git fetch -q origin "refs/pull/$PR/head" 2>/dev/null || ! git cat-file -e "$SHA^{commit}" 2>/dev/null; }; then  # swallow-ok: a failed fetch is reported through wf_why on the next line
            wf_why="cannot fetch PR head $SHA to compare it with an earlier dispatch"
            return 1
        fi
        while IFS=' ' read -r id anc; do
            [ -n "$id" ] || continue
            if ! git cat-file -e "$anc^{commit}" 2>/dev/null || ! git merge-base --is-ancestor "$anc" "$SHA" 2>/dev/null; then  # swallow-ok: rc is the answer, not an ancestor skips the run
                wf_why="dispatch run $id is at $anc, not an ancestor of the head"
                continue
            fi
            changed=""
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                if ! a_ent=$(git --literal-pathspecs ls-tree "$anc" -- "$f" 2>/dev/null) || ! h_ent=$(git --literal-pathspecs ls-tree "$SHA" -- "$f" 2>/dev/null); then  # swallow-ok: rc checked, an unreadable tree skips the run
                    changed="$f (unreadable)"
                    break
                fi
                if [ "$a_ent" != "$h_ent" ] && ! wf_own_patch_same "$anc" "$f"; then
                    changed="$f"
                    break
                fi
            done <<EOF
$files_json
$prev_files
EOF
            if [ -n "$changed" ]; then
                wf_why="dispatch run $id at $anc is stale: $changed differs between it and the head"
                continue
            fi
            if wf_preexisting "$1" "$id"; then
                wf_anc_id="$id"; wf_anc_sha="$anc"
                wf_note="$wf_note — run is at ancestor $anc, and the PR's own change to every file it touches is identical there and at the head"
                return 0
            fi
            wf_why="${wf_why:-dispatch run $id at $anc is not pre-existing}"
        done <<EOF
$rows
EOF
        return 1
    }
    wf_undispatchable_ok=1
    wf_undispatchable=$(kept_files 'select(.status == "removed" or .status == "added" or .status == "renamed") | .filename') || wf_undispatchable_ok=0
    if [ "$wf_undispatchable_ok" -eq 0 ]; then
        wf_err="cannot read which workflow files the PR removes"
    else
        while IFS= read -r wf; do
            [ -n "$wf" ] || continue
            printf '%s\n' "$wf_undispatchable" | grep -qxF "$wf" && continue
            printf '%s' "$WF_DISPATCH_EXEMPT" | grep -qxF "$wf" && continue
            wf_base="${wf##*/}"
            if ! wf_body=$("$GH" api -H "Accept: application/vnd.github.raw" "repos/$owner/$repo/contents/$wf?ref=$SHA" 2>/dev/null); then
                wf_err="$wf_err; $wf cannot be read at $SHA"
                continue
            fi
            if ! printf '%s\n' "$wf_body" | grep -qE '^[[:space:]]*workflow_dispatch[[:space:]]*:|^[[:space:]]*-[[:space:]]*workflow_dispatch[[:space:]]*(#.*)?$|^"?on"?[[:space:]]*:.*workflow_dispatch'; then
                wf_err="$wf_err; $wf has no workflow_dispatch trigger — add one, or list it in WF_DISPATCH_EXEMPT in ready-check.sh"
                continue
            fi
            if ! wf_runs=$("$GH" run list --repo "$nwo" --workflow "$wf_base" --event workflow_dispatch --commit "$SHA" --json databaseId,status,conclusion,headSha,displayTitle --limit 20 2>/dev/null); then
                wf_err="$wf_err; $wf run list failed"
                continue
            fi
            wf_ok_id=$(printf '%s' "$wf_runs" | jq -r --arg h "$SHA" '[.[] | select(.headSha == $h and .status == "completed" and .conclusion == "success" and ((.displayTitle // "") | startswith("macos-cadence suites:") | not))][0].databaseId // empty' 2>/dev/null)  # swallow-ok: unparsable runs read as no green run, the failure path then judges it
            if [ -n "$wf_ok_id" ]; then
                wf_ids="$wf_ids ${wf_base}=$wf_ok_id"
                continue
            fi
            wf_fail_id=$(printf '%s' "$wf_runs" | jq -r --arg h "$SHA" '[.[] | select(.headSha == $h and .status == "completed" and .conclusion == "failure" and ((.displayTitle // "") | startswith("macos-cadence suites:") | not))][0].databaseId // empty' 2>/dev/null)  # swallow-ok: unparsable runs read as no failed run, so the check fails closed
            wf_head_runs=$(printf '%s' "$wf_runs" | jq -r --arg h "$SHA" '[.[] | select(.headSha == $h)] | length' 2>/dev/null) || wf_head_runs=1  # swallow-ok: an unreadable list counts the head as having a run, so the ancestor fallback is refused
            wf_why=""; wf_sp_rc=0
            wf_suites_proof "$wf_base" "$wf_runs" || wf_sp_rc=$?
            wf_sp_why="$wf_why"
            if [ "$wf_sp_rc" -eq 0 ]; then
                wf_ids="$wf_ids ${wf_base}=$wf_sp_id"
                wf_notes="$wf_notes
       $wf_note"
            elif [ -n "$wf_fail_id" ] && wf_preexisting "$wf_base" "$wf_fail_id"; then
                wf_ids="$wf_ids ${wf_base}=$wf_fail_id"
                wf_notes="$wf_notes
       $wf_note"
            elif [ -z "$wf_fail_id" ] && [ "$wf_head_runs" = 0 ] && wf_ancestor_preexisting "$wf_base"; then
                wf_ids="$wf_ids ${wf_base}=$wf_anc_id@$wf_anc_sha"
                wf_notes="$wf_notes
       $wf_note"
            else
                wf_why="${wf_why:-$wf_sp_why}"
                wf_err="$wf_err; $wf has no completed successful workflow_dispatch run at $SHA${wf_why:+ ($wf_why)} — run: gh workflow run $wf_base --ref ${wf_branch:-<branch>} --repo $nwo"
            fi
        done <<EOF
$wf_files
EOF
    fi
    if [ -z "$wf_err" ]; then
        if [ -n "$wf_notes" ]; then
            echo "[PASS] 10. every changed workflow has a workflow_dispatch run at head that is green or red only where main already is (or is exempt/removed)${wf_ids:+ — runs:$wf_ids}${wf_notes}"
        else
            echo "[PASS] 10. every changed workflow has a successful workflow_dispatch run at head (or is exempt/removed)${wf_ids:+ — runs:$wf_ids}"
        fi
    else
        echo "[FAIL] 10. workflow dispatch:${wf_err#;}"
        mark_fail
    fi
fi
fi

if [ "$ONLY7" -eq 0 ]; then
if [ -z "$files_json" ]; then
    echo "[FAIL] 11. cannot read PR files — added-but-unwired files not checked"
    mark_fail
elif ! unw_added=$(kept_files 'select(.status == "added") | .filename'); then
    echo "[FAIL] 11. cannot read which files the PR adds — added-but-unwired files not checked"
    mark_fail
elif [ -z "$unw_added" ]; then
    echo "[PASS] 11. the PR adds no files — added-but-unwired not applicable"
else
    unw_out=""; unw_rc=0
    if ! git cat-file -e "$SHA^{commit}" 2>/dev/null; then
        git fetch -q origin "refs/pull/$PR/head" 2>/dev/null || true
    fi
    # shellcheck disable=SC2086  # word-splitting the added paths IS the point (repo paths carry no whitespace)
    unw_out=$(bash "$(cd "$SELF_DIR/../../testing" && pwd)/check-added-unwired.sh" "$SHA" $unw_added 2>&1) || unw_rc=$?
    if [ "$unw_rc" -eq 0 ]; then
        echo "[PASS] 11. every added hook, script, skill or suite is reached by some wiring"
    else
        echo "[FAIL] 11. added but unwired (wire it, or allowlist it in the diff):"
        printf '%s\n' "$unw_out" | sed 's/^/       /'
        mark_fail
    fi
fi
fi

TRUST_PATH=""
if [ "$ONLY7" -eq 0 ]; then
tp_anchor=$(anchor_primary)
tp_rc=0; tp_out=""
if [ -z "$tp_branch" ]; then
    tp_rc=2; tp_out="cannot resolve the default branch (gh repo view --json defaultBranchRef gave none)"
else
    unset -f trust_path_check 2>/dev/null || true
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if . "$tp_anchor/scripts/lib/go-gate.sh" 2>/dev/null && declare -F trust_path_check >/dev/null 2>&1; then
        # shellcheck disable=SC2031  # tp_branch is set in the main shell, not a subshell
        tp_out=$(GH="$GH" trust_path_check "$nwo" "$PR" "$SHA" "$tp_branch" "$tp_anchor") || tp_rc=$?
    else
        tp_rc=2; tp_out="cannot load trust_path_check from $tp_anchor/scripts/lib/go-gate.sh"
    fi
fi
if [ "$tp_rc" -ne 0 ]; then
    echo "[FAIL] 12. trust path: refused ${tp_out:-trust_path_check exited $tp_rc with no reason}"
    case "$tp_out" in
        *anchor*) echo "       hint: pull the primary checkout $tp_anchor to origin's tip (git -C '$tp_anchor' pull --ff-only), then re-run from any directory" ;;
    esac
    mark_fail
else
    echo "[PASS] 12. trust path: $tp_out"
    case "$tp_out" in
        hit\ *) TRUST_PATH=yes ;;
        *) TRUST_PATH=no ;;
    esac
fi
fi

REFACTOR_PROOF=""
rp_yes() { echo "NOTE refactor proof: $1"; REFACTOR_PROOF=yes; }
if [ "$ONLY7" -eq 0 ]; then
REFACTOR_PROOF=no
rp_paths=""
rp_title=$(printf '%s' "$snapshot" | jq -r '.[0].title // empty') || rp_title=""
if [ -z "$rp_title" ]; then
    rp_yes "cannot read the PR title"
else
    rp_rc=0
    rp_keys=$(
        # shellcheck source=/dev/null
        . "$SELF_DIR/../../lib/ticket-status.sh" || exit 70
        declare -F ticket_keys_from_title >/dev/null || exit 70
        ticket_keys_from_title "$rp_title"
    ) || rp_rc=$?
    case "$rp_rc" in 0|1) ;; *) rp_yes "cannot read the title's tickets (ticket-status.sh exit $rp_rc)" ;; esac
    for rp_k in $(printf '%s\n' "$rp_keys" | tr '[:lower:]' '[:upper:]' | awk 'NF && !seen[$0]++'); do
        rp_p=$(printf '%s' "${rp_k%%-*}" | tr '[:upper:]' '[:lower:]')
        rp_paths="$rp_paths scripts/evidence/drivers/$rp_p/${rp_k#*-}.sh"
    done
fi
if pr_name_status; then
    while IFS=$'\t' read -r rp_st rp_f rp_new; do
        case "$rp_st" in D*) continue ;; R*|C*) rp_f=$rp_new ;; esac
        case "$rp_f" in
            scripts/evidence/drivers/*.sh)
                if [[ $rp_f =~ ^[A-Za-z0-9._/-]+$ ]]; then rp_paths="$rp_paths $rp_f"
                else rp_yes "a changed proof script has an unusual name"; fi ;;
            '"scripts/evidence/drivers/'*) rp_yes "a changed proof script has an unusual name" ;;
        esac
    done <<< "$pr_ns_rows"
else
    rp_yes "cannot list the PR's changed files${pr_mb_err:+ ($pr_mb_err)}"
fi
rp_tmp=""
for rp_f in $rp_paths; do
    if ! rp_ls=$(git ls-tree --full-tree --name-only "$SHA" -- "$rp_f"); then
        rp_yes "cannot read head $SHA for $rp_f"
        continue
    fi
    [ -n "$rp_ls" ] || continue
    [ -n "$rp_tmp" ] || rp_tmp=$(mktemp "${TMPDIR:?}/ready-check-rp.XXXXXX") || rp_tmp=""  # prim-ok: ready-check sources no prim.sh
    if [ -z "$rp_tmp" ] || ! git cat-file blob "$SHA:$rp_f" > "$rp_tmp"; then
        rp_yes "cannot read $rp_f at $SHA"
    elif ! rp_hdr=$(print_header "$rp_tmp"); then
        rp_yes "cannot parse the header of $rp_f"
    else
        rp_found=0
        grep -qx $'verify\trefactor' <<< "$rp_hdr" || rp_found=$?
        case "$rp_found" in
            0) rp_yes "$rp_f says # verify: refactor" ;;
            1) ;;
            *) rp_yes "cannot search the header of $rp_f" ;;
        esac
    fi
done
[ -z "$rp_tmp" ] || rm -f "$rp_tmp"
fi

if [ "$ONLY7" -eq 0 ]; then
att13_rc=0
[ -z "$files_json" ] || att13=$(printf '%s\n' "$files_json" | bash "$ATTEST_HELPER" needs 2>/dev/null) || att13_rc=$?  # swallow-ok: a non-zero exit is the cannot-classify FAIL just below
if [ -z "$files_json" ]; then
    echo "[FAIL] 13. cannot read PR files — RED-then-GREEN line not checked"
    mark_fail
elif [ "$att13_rc" -ne 0 ]; then
    echo "[FAIL] 13. cannot classify the PR files (the trailer helper exited $att13_rc)"
    mark_fail
elif case "
$att13
" in *"
security
"*) false ;; *) true ;; esac; then
    echo "[PASS] 13. RED-then-GREEN line: not needed (a doc-only PR)"
elif [ -n "$(printf '%s\n' "$cov_body" | grep -E '(^|[^A-Za-z0-9])RED([^A-Za-z0-9].*[^A-Za-z0-9]|[^A-Za-z0-9])GREEN([^A-Za-z0-9]|$)' || true)" ]; then  # swallow-ok: no matching line is grep rc 1, which is the no-RED-line answer
    echo "[PASS] 13. the PR body names a RED-then-GREEN line"
elif dep_pr_generated; then
    echo "[PASS] 13. RED-then-GREEN line: not needed (a Dependabot dependency-only PR)"
else
    echo "[FAIL] 13. the PR body names no RED-then-GREEN line — add one line with RED then GREEN, e.g. 'RED → GREEN: test-x.sh row 4 failed before the change, passes after it'"
    mark_fail
fi
fi

check_cr_rate_limited() {
    local cr_dir cr_lib cr_out
    [ "$ONLY7" -eq 0 ] || return 0
    cr_dir="$(cd "$SELF_DIR/../../lib" 2>/dev/null && pwd)"  # swallow-ok: no lib dir fails the -f tests below, which print nothing
    cr_lib="$cr_dir/coderabbit-signal.sh"
    [ -f "$cr_lib" ] || return 0
    _TIMEOUT_BIN=""
    # shellcheck source=/dev/null
    [ ! -f "$cr_dir/timeout-bin.sh" ] || . "$cr_dir/timeout-bin.sh" 2>/dev/null  # swallow-ok: an empty _TIMEOUT_BIN skips this advisory row just below
    [ -n "$_TIMEOUT_BIN" ] || return 0
    # shellcheck disable=SC2016  # the body expands in the child shell
    cr_out=$(env -u GH_READ_REFUSED_FILE GH_CMD="$GH" "$_TIMEOUT_BIN" -k 5 20 bash -c '
        . "$1" 2>/dev/null || exit 0  # read-sink-ok: $1 is the own lib path built from dirname of this script, never user input
        [ "$(cr_signal_state "$2" "$3" "$4" 2>/dev/null)" = skipped ] || exit 0  # swallow-ok: advisory, an unreadable status prints nothing
        d=$(cr_signal_description "$2" "$3" "$4" 2>/dev/null) || exit 0  # swallow-ok: advisory, an unreadable status prints nothing
        ! grep -qiE "rate.?limit" <<< "$d" || echo rl' _ "$cr_lib" "$owner" "$repo" "$SHA") || cr_out=""  # swallow-ok: advisory, a timeout or an unreadable status prints nothing
    if [ "$cr_out" = rl ]; then
        echo "[WARN] 15. CodeRabbit rate-limited at head ${SHA:0:8}: NO CodeRabbit review here (the green status is not a review); not gating, a posted finding still blocks. Re-request once when capacity returns: \`@coderabbitai review\`"
    fi
}
check_cr_rate_limited

o16_fail() { echo "[FAIL] 16$1. $2"; o16_missing=$((o16_missing + 1)); }
o16_ledger() (
    set -o pipefail
    ledger_grep "$o16_ledger" "$SHA" 2>/dev/null | jq -R -r --arg k "$1" --arg h "$SHA" --arg b "$o16_branch" --argjson p "$PR" '
        fromjson? | select(type == "object" and .kind == $k and .head == $h and .branch == $b and (.pr == null or .pr == $p))
        | '"$2" 2>/dev/null
)
check_outside_pr() {
    local op o_anchor o_lib o_h7 o_rows o_last o_round o_from o_lint o_files o_frc=0 o_surf o_hits f p
    local o_thr o_unres o_res o_bad o_why o_crc o_scope o_cr o_login o_id o_rep
    o16_missing=0
    [ "$ONLY7" -eq 0 ] || return 0
    op=$(outside_pr_of "$snapshot") || op=unknown
    [ "$op" != no ] || return 0
    o_h7="${SHA:0:7}"
    if [ "$op" != yes ]; then
        echo "[FAIL] 16. outside-PR full review: cannot tell whether #$PR is an outside PR (PR snapshot unreadable)"
        mark_fail
        return 0
    fi
    o_anchor="$(cd "$SELF_DIR/../../.." && pwd)"
    o_lib="$o_anchor/scripts/lib"
    _TIMEOUT_BIN=""
    # shellcheck source=/dev/null
    [ ! -f "$o_lib/timeout-bin.sh" ] || . "$o_lib/timeout-bin.sh" 2>/dev/null  # swallow-ok: an empty _TIMEOUT_BIN fails item 16 just below
    if [ -z "$_TIMEOUT_BIN" ]; then
        echo "[FAIL] 16. outside-PR full review: no timeout binary, so no read here can be bounded"
        mark_fail
        return 0
    fi
    if ! command -v node >/dev/null 2>&1; then
        echo "[FAIL] 16. outside-PR full review: node not found (16g reads the blast scope with it)"
        mark_fail
        return 0
    fi
    # shellcheck source=../../lib/outside-contributors.sh
    if ! . "$o_lib/outside-contributors.sh" 2>/dev/null; then
        echo "[FAIL] 16. outside-PR full review: cannot load scripts/lib/outside-contributors.sh"
        mark_fail
        return 0
    fi
    o16_branch=$(printf '%s' "$snapshot" | jq -r '.[0].headRefName // empty' 2>/dev/null) || o16_branch=""  # swallow-ok: an empty branch fails every ledger sub-check below
    o16_ledger=""
    if [ -n "$common_dir" ] && [ -f "$common_dir/cr-critic-scores.jsonl" ] && [ -r "$common_dir/cr-critic-scores.jsonl" ] && [ -n "$o16_branch" ]; then
        o16_ledger="$common_dir/cr-critic-scores.jsonl"
    fi

    if [ -z "$o16_ledger" ] || ! o_rows=$(o16_ledger round-scope 'select(.status == "ok") | "\(.scope) \(.round) \(.from // "-")"'); then
        o16_fail b "cannot read the CR ledger or the PR branch: run /pr-check at $o_h7 (step 3 runs panel-first-pass.sh --full)"
    elif grep -q '^full ' <<< "$o_rows"; then
        echo "[PASS] 16b. a full review round is recorded at $o_h7 on $o16_branch"
    else
        o_last=$(grep '^delta ' <<< "$o_rows" | tail -n 1)
        read -r _ o_round o_from <<< "$o_last"
        case "$o_round" in ''|*[!0-9]*) o_round=0 ;; esac
        if [ -z "$o_last" ]; then
            o16_fail b "no full review round at $o_h7 on $o16_branch: run /pr-check at $o_h7 (step 3 runs panel-first-pass.sh --full)"
        elif [ "$o_round" -gt 3 ]; then
            o16_fail b "only a post-cap delta round at $o_h7: past its three full rounds, hand it to a maintainer takeover"
        else
            o16_fail b "only a delta round (from ${o_from:0:7}) at $o_h7: run /pr-check at $o_h7 (step 3 runs panel-first-pass.sh --full)"
        fi
    fi

    if [ -z "$rollup" ] || [ "$rollup" = "null" ]; then
        o16_fail c "statusCheckRollup unreadable: the CI run, or a maintainer's approve-and-run for a fork"
    elif ! o_lint=$(printf '%s' "$rollup" | jq -er "$ROLLUP_LATEST_DEFS"'
            rollup_rows | latest_per_check
            | map(select(.is_checkrun and .name == "lint" and .workflow == "CI")) | first
            | if . == null then "none" elif .success then "ok" else .detail end' 2>/dev/null); then
        o16_fail c "statusCheckRollup unreadable: the CI run, or a maintainer's approve-and-run for a fork"
    elif [ "$o_lint" = ok ]; then
        echo "[PASS] 16c. the latest lint run of workflow CI at $o_h7 is SUCCESS"
    elif [ "$o_lint" = none ]; then
        o16_fail c "no lint run of workflow CI at $o_h7: the CI run, or a maintainer's approve-and-run for a fork"
    else
        o16_fail c "the latest lint run of workflow CI at $o_h7 is $o_lint, want SUCCESS: the CI run, or a maintainer's approve-and-run for a fork"
    fi

    o_files=$(kept_files '.filename, (.previous_filename // empty)') || o_frc=1  # swallow-ok: a failed read fails 16d and 16g just below
    [ -n "$o_files" ] || o_frc=1
    o_surf=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$o_anchor/scripts/ci/outside-lint-surface.txt" 2>/dev/null) || o_surf=""  # swallow-ok: an unreadable or empty list fails 16d just below
    if [ "$o_frc" -ne 0 ]; then
        o16_fail d "cannot read the PR's files (or the list is empty): re-run ready-check"
    elif [ -z "$o_surf" ]; then
        o16_fail d "cannot read scripts/ci/outside-lint-surface.txt (missing or empty)"
    else
        o_hits=""
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            while IFS= read -r p; do
                case "$f" in "$p"*) o_hits="$o_hits $f"; break ;; esac
            done <<< "$o_surf"
        done <<< "$o_files"
        if [ -z "$o_hits" ]; then
            echo "[PASS] 16d. the PR touches no lint surface"
        else
            o16_fail d "the PR touches the lint surface, so CI's lint verdict is not trusted:$o_hits: the maintainer takeover"
        fi
    fi

    o_why=""
    if ! o_thr=$(printf '%s' "$snapshot" | jq -er '.[0].reviewThreads.nodes | select(type == "array")
            | "\([.[] | select(.isResolved | not)] | length) \([.[] | select(.isResolved) | (.resolvedBy.login // "(unknown)")] | unique | join(","))"' 2>/dev/null); then
        o_why="review threads unreadable"
    else
        read -r o_unres o_res <<< "$o_thr"
        [ "$o_unres" = 0 ] || o_why="$o_unres unresolved thread(s)"
        o_bad=""
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            if [ "$f" = "(unknown)" ] || [ "$(author_class "$f")" != 1 ]; then o_bad="$o_bad $f"; fi
        done <<< "${o_res//,/$'\n'}"
        [ -z "$o_bad" ] || o_why="${o_why:+$o_why; }thread(s) resolved by a non-maintainer:$o_bad (unresolve, then resolve as a maintainer)"
    fi
    if [ ! -f "$o_anchor/scripts/check-ci.sh" ]; then
        o_why="${o_why:+$o_why; }scripts/check-ci.sh not found"
    else
        o_crc=0
        env -u CR_APP -u CR_PROFILE -u CR_BOT_USER_ID "$_TIMEOUT_BIN" -k 5 20 bash "$o_anchor/scripts/check-ci.sh" "$PR" --threads-only </dev/null >/dev/null 2>&1 || o_crc=$?
        [ "$o_crc" -eq 0 ] || o_why="${o_why:+$o_why; }check-ci.sh $PR --threads-only exited $o_crc (124 or 137: past its 20s bound)"
    fi
    if [ -z "$o_why" ]; then
        echo "[PASS] 16e. no open or outsider-resolved thread, check-ci.sh --threads-only green"
    else
        o16_fail e "$o_why: resolve or re-raise each thread, then re-run check-ci.sh $PR --threads-only"
    fi

    if [ -z "$o16_ledger" ] || ! o_rows=$(o16_ledger impacted 'select(.status == "ok") | "\(.rc) \(.skip_n)"'); then
        o_last="unreadable"
    else
        o_last=$(tail -n 1 <<< "$o_rows")
    fi
    if [ "$o_last" = "0 0" ]; then
        echo "[PASS] 16f. impacted suites recorded green at $o_h7, none skipped"
    else
        o16_fail f "no impacted row at $o_h7 on ${o16_branch:-?} with rc 0 and skip_n 0 (newest: ${o_last:-none}): impacted-suites.sh --check <base>..$SHA --from-file <f> --record --branch ${o16_branch:-<branch>} --head $SHA; when an impacted suite has no CI job and no VM run can host it, the maintainer takeover"
    fi

    o_scope=""
    [ "$o_frc" -ne 0 ] || o_scope=$(printf '%s\n' "$o_files" | tr '\n' '\0' | node "$o_anchor/scripts/cr/blast-scope.cjs" 2>/dev/null) || o_scope=""  # swallow-ok: an unreadable scope fails 16g just below
    if [ "$o_scope" = untouched ]; then
        echo "[PASS] 16g. the diff does not touch the blast scope"
    elif [ "$o_scope" != touched ]; then
        o16_fail g "cannot tell whether the diff touches the blast scope (files list or scripts/cr/blast-scope.cjs unreadable)"
    elif [ -n "$o16_ledger" ] && o_rows=$(o16_ledger blast '.status') && [ "$(tail -n 1 <<< "$o_rows")" = ran ]; then
        echo "[PASS] 16g. a blast run is recorded at $o_h7"
    else
        o16_fail g "the diff touches the blast scope and no ran blast row is at $o_h7: ledger-append.sh blast --branch ${o16_branch:-<headRefName>} --head $SHA --duration-secs <s>"
    fi

    o_login=$(printf '%s' "$snapshot" | jq -r '.[0].author // empty' 2>/dev/null) || o_login=""  # swallow-ok: an empty login is unlisted
    o_id=$(printf '%s' "$snapshot" | jq -r '.[0].authorId // empty' 2>/dev/null) || o_id=""  # swallow-ok: an empty id is unlisted
    if outside_contributor_allowed "$o_login" "$o_id"; then
        echo "[SKIP] 16h/16i listed author $o_login"
    else
        # shellcheck disable=SC2016  # the body expands in the child shell
        o_cr=$(env -u GH_READ_REFUSED_FILE -u CR_OK_DESC_RE -u CR_SKIP_DESC_RE -u CR_BOT_USER_ID -u CR_STATUS_CONTEXT GH_CMD="$GH" \
            "$_TIMEOUT_BIN" -k 5 20 bash -c '. "$1" 2>/dev/null || exit 3; cr_signal_state "$2" "$3" "$4"' \
            _ "$o_lib/coderabbit-signal.sh" "$owner" "$repo" "$SHA" 2>/dev/null </dev/null) || o_cr="unreadable"  # read-sink-ok: $1 is this checkout's own lib path
        case "$o_cr" in
            success) echo "[PASS] 16h. CodeRabbit reviewed $o_h7 (success)" ;;
            failure|error) o16_fail h "CodeRabbit at $o_h7 is $o_cr, want success: fix the finding it posted, or comment \`@coderabbitai review\` on the PR and wait for the status at $o_h7" ;;
            *) echo "[PASS] 16h. CodeRabbit at $o_h7 is ${o_cr:-unreadable} (best effort, not gating)" ;;
        esac
        if outside_audit_passed "$PR" "$SHA" "$o16_branch"; then
            echo "[PASS] 16i. the outside security audit passed at $o_h7"
        else
            o_rep=""
            [ -z "$o16_ledger" ] || o_rep=$(ledger_grep "$o16_ledger" "$SHA" 2>/dev/null | jq -R -r --arg h "$SHA" --argjson p "$PR" 'fromjson? | select(type == "object" and .kind == "security-audit" and .pr == $p and .head == $h and .verdict == "fail") | .report // "?"' 2>/dev/null | tail -n 1)  # swallow-ok: no readable fail row names the audit run instead
            if [ -n "$o_rep" ]; then
                o16_fail i "the outside security audit FAILED at $o_h7 (report $o_rep): the only way out is a new head"
            elif [ -f "$o_anchor/scripts/cr/outside-security-audit.sh" ]; then
                o16_fail i "no passed outside security audit at $o_h7: stage 2, outside-security-audit.sh --pr $PR --head $SHA"
            else
                o16_fail i "no passed outside security audit at $o_h7: stage 2, outside-security-audit.sh --pr $PR --head $SHA, which this checkout does not carry yet, so the PR waits for it"
            fi
        fi
    fi

    if [ "$o16_missing" -eq 0 ]; then
        echo "[PASS] 16. outside-PR full review: every record present at $o_h7"
    else
        echo "[FAIL] 16. outside-PR full review: $o16_missing record(s) missing at $o_h7"
        mark_fail
    fi
}
check_outside_pr

check_partial_remainder() {
    local pr_title lib key rc anchor reader ans op
    [ "$ONLY7" -eq 0 ] || return 0
    lib="$(cd "$SELF_DIR/../../lib" 2>/dev/null && pwd)"  # swallow-ok: no lib dir leaves the key unread, reported just below
    pr_title=$(printf '%s' "$snapshot" | jq -r '.[0].title // empty' 2>/dev/null) || pr_title=""  # swallow-ok: an unreadable title is reported just below
    key=""; rc=0
    if [ -n "$pr_title" ] && ! printf '%s' "$pr_title" | grep -Eq '[A-Za-z][A-Za-z0-9]*-[0-9]+'; then
        rc=1
    elif [ -n "$pr_title" ] && [ -f "$lib/ticket-status.sh" ]; then
        key=$(
            # shellcheck source=/dev/null
            . "$lib/ticket-status.sh" 2>/dev/null  # swallow-ok: declare -F on the next line decides, rc 70 is unreadable
            declare -F ticket_key_from_title >/dev/null || exit 70
            ticket_key_from_title "$pr_title"
        ) || rc=$?
    else
        rc=70
    fi
    if [ "$rc" -eq 1 ]; then
        echo "[PASS] 17. partial-merge remainder: not applicable (the PR title carries no [KEY], as at the merge)"
        return 0
    fi
    if [ "$rc" -ne 0 ] || [ -z "$key" ]; then
        if [ "$REQUIRE_CONTRACT" -eq 1 ]; then
            echo "[FAIL] 17. partial-merge remainder: cannot read the PR title or its ticket key, so the merge contract cannot be checked"
            mark_fail
        else
            echo "[WARN] 17. partial-merge remainder not checked: the PR title or the key reader is unreadable"
        fi
        return 0
    fi
    case "$CONTRACT" in
        '')
            if [ "$REQUIRE_CONTRACT" -eq 1 ]; then
                echo "[FAIL] 17. the PR title names $key and no merge contract was given — re-run with --contract yes|no (yes: this merge completes $key; no: a partial merge, and the body must say what remains)"
                mark_fail
            else
                echo "[WARN] 17. partial-merge remainder not checked: no --contract given for $key (a GO writer names it)"
            fi
            return 0 ;;
        yes)
            echo "[PASS] 17. contract yes: this merge completes $key, so no remainder is read"
            return 0 ;;
    esac
    anchor="${READY_CHECK_ANCHOR:-$(cd "$SELF_DIR/../../.." && pwd)}"
    reader="$anchor/scripts/lib/pr_remainder.py"
    ans=""; rc=0
    if [ -f "$reader" ]; then
        ans=$(printf '%s' "${cov_body:-}" | python3 -I "$reader" "$key" 2>/dev/null) || rc=$?  # swallow-ok: a non-zero rc or empty answer FAILs item 17 below
    else
        rc=3
    fi
    if [ "$rc" -ne 0 ] || [ -z "$ans" ]; then
        echo "[FAIL] 17. cannot read the remainder of partial merge $key: the anchor's scripts/lib/pr_remainder.py is missing or gave no answer ($reader)"
        mark_fail
    elif [ "${ans%%$'\t'*}" = none ]; then
        echo "NOTE 17. $key stays open, and the PR body does not say what is left of it (a \`Remaining:\` line would)"
    elif [ "${ans%%$'\t'*}" = handed-off ]; then
        echo "NOTE 17. $key stays open (--contract no), but every remaining ask is on $(printf '%s' "$ans" | cut -f2): --contract yes would complete it"
    else
        rc=0
        op=$(
            # shellcheck source=/dev/null
            . "$anchor/scripts/lib/ticket-status.sh" 2>/dev/null  # swallow-ok: declare -F on the next line decides, rc 70 is unreadable
            declare -F ts_owed_chief_steps >/dev/null || exit 70
            sub_rc=0
            printf '%s' "${cov_body:-}" | ts_owed_chief_steps "$reader" "$key" || sub_rc=$?
            [ "$sub_rc" -eq 1 ] || exit "$sub_rc"
            if declare -F ts_owed_lines >/dev/null; then
                owed_lines=$(printf '%s' "${cov_body//$'\r'/}" | ts_owed_lines) || owed_lines=""
                if [ -n "$owed_lines" ]; then
                    declare -F ts_owed_refused >/dev/null || exit 70
                    printf '%s\n' "$owed_lines" | ts_owed_refused && exit 71
                fi
            fi
            exit 1
        ) || rc=$?
        if [ "$rc" -eq 3 ]; then
            echo "[FAIL] 17. cannot read the owed lines of partial merge $key: the anchor's scripts/lib/pr_remainder.py --units gave no chief-owed answer ($reader), so the merge refuses it (exit 26)"
            mark_fail
        elif [ "$rc" -eq 0 ]; then
            echo "[FAIL] 17. $key has an invalid \`owed → chief\` step ($(printf '%s\n' "$op" | paste -sd ';' -)): only a signature, release operator step or explicitly refused station step may owe chief. Use owed → proof for executable proof, or \`Remaining: <ask> (<paths>)\` for code (gh pr edit $PR --body-file <file>)"
            mark_fail
        elif [ "$rc" -eq 71 ]; then
            echo "[FAIL] 17. $key has an owed line the owed ledger cannot record (a unit separator in the line, or a due date that is not YYYY-MM-DD): $(printf '%s\n' "$op" | paste -sd ';' -) — the merge refuses it (exit 26). Fix the line (gh pr edit $PR --body-file <file>)"
            mark_fail
        elif [ "$rc" -eq 70 ]; then
            echo "[FAIL] 17. cannot classify the owed lines of partial merge $key: the anchor's scripts/lib/ticket-status.sh has no ts_owed_chief_steps or ts_owed_refused, so the merge refuses it (exit 26)"
            mark_fail
        else
            echo "[PASS] 17. partial merge $key records what remains (${ans%%$'\t'*})"
        fi
    fi
}
check_partial_remainder

check_open_findings() {
    local of_branch of_marker of_lib of_assume of_rc of_out
    of_reader=""
    [ "$ONLY7" -eq 0 ] || return 0
    of_branch=$(printf '%s' "$snapshot" | jq -r '.[0].headRefName // empty' 2>/dev/null) || of_branch=""  # swallow-ok: an unreadable branch fails just below
    if [ -z "$of_branch" ]; then
        echo "[FAIL] 18. open findings: cannot read the PR's head branch, so the head the merge gates on cannot be chosen"
        mark_fail
        return 0
    fi
    of_marker="$(cd "$SELF_DIR/../../cr" 2>/dev/null && pwd)/clear-review-marker.sh"  # swallow-ok: no cr dir fails the -f test below
    if [ ! -f "$of_marker" ]; then
        echo "[FAIL] 18. open findings: scripts/cr/clear-review-marker.sh is missing ($of_marker)"
        mark_fail
        return 0
    fi
    if [ -z "$common_dir" ] || [ ! -r "$common_dir/cr-critic-scores.jsonl" ]; then
        echo "[FAIL] 18. open findings: the review log cannot be read (${common_dir:-no git directory}/cr-critic-scores.jsonl)"
        mark_fail
        return 0
    fi
    of_reader="$common_dir/cr-station.readers/$$"
    if ! { mkdir -p "${of_reader%/*}" && : > "$of_reader"; } 2>/dev/null; then
        echo "[FAIL] 18. open findings: cannot hold off an import of review rows: cannot create $of_reader"
        mark_fail
        return 0
    fi
    if [ -d "$common_dir/cr-station.import.lock" ] || [ -e "$common_dir/cr-station/.pending.json" ]; then
        echo "[FAIL] 18. open findings: an import of another station's review rows is not finished ($common_dir): run bundle-import again; if none runs and only cr-station.import.lock is left, rmdir it"
        mark_fail
        return 0
    fi
    of_rc=0
    of_out=$(node "$SELF_DIR/../../cr/claude-floor.mjs" bundle-rows-check "$common_dir/cr-critic-scores.jsonl" "$common_dir" "$SHA" "$of_branch" 2>&1) || of_rc=$?
    if [ "$of_rc" -ne 0 ]; then
        echo "[FAIL] 18. open findings: review rows of another station lack a verified bundle, or cannot be read: $(printf '%s' "$of_out" | tr '\n' ' ' | cut -c1-400)"
        mark_fail
        return 0
    fi
    _TIMEOUT_BIN=""
    of_lib="$(cd "$SELF_DIR/../../lib" 2>/dev/null && pwd)"  # swallow-ok: no lib dir leaves the read unbounded, never unread
    # shellcheck source=/dev/null
    [ ! -f "$of_lib/timeout-bin.sh" ] || . "$of_lib/timeout-bin.sh" 2>/dev/null  # swallow-ok: an empty _TIMEOUT_BIN runs the read unbounded
    for of_assume in "" "--assume-go"; do
        of_rc=0
        # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
        of_out=$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 90} bash "$of_marker" --check-findings --tip "$SHA" $of_assume "$of_branch" 2>&1 </dev/null) || of_rc=$?
        if [ "$of_rc" -ne 0 ]; then
            echo "[FAIL] 18. open findings: the merge refuses this head (clear-review-marker.sh --check-findings${of_assume:+ $of_assume} exit $of_rc): $(printf '%s' "$of_out" | tr '\n' ' ' | cut -c1-400)"
            mark_fail
            return 0
        fi
    done
    echo "[PASS] 18. no blocking or undecided finding at the head the merge gates on (read as the merge reads it, with and without the GO)"
}
check_open_findings
[ -z "${of_reader:-}" ] || rm -f "$of_reader"

s17_bound() {
    local b="${READY_CHECK_ITEM19_BOUND:-}"
    case "$b" in ''|*[!0-9]*) printf '%s' "$1" ;; *) if [ "$b" -ge 1 ] && [ "$b" -lt "$1" ]; then printf '%s' "$b"; else printf '%s' "$1"; fi ;; esac
}

ic_other_repo() {
    local url
    url=$(git -C "$1" config --local --get remote.origin.url 2>/dev/null) || return 1  # swallow-ok: an unreadable origin is not a positive other repo
    url=${url%/}; url=${url%.git}
    case "$url" in
        https://github.com/*) url=${url#https://github.com/} ;;
        ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
        git@github.com:*) url=${url#git@github.com:} ;;
        *) return 1 ;;
    esac
    case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
    [ "$(printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
}
check_interaction() {
    local anchor lib base bound root ic_result ic_reason ic_next ic_audit
    [ "$ONLY7" -eq 0 ] || return 0
    anchor="${READY_CHECK_ANCHOR:-$(cd "$SELF_DIR/../../.." && pwd)}"
    lib="$anchor/scripts/lib/interaction-call.sh"
    # shellcheck disable=SC1090
    if [ -r "$lib" ] && . "$lib" 2>/dev/null && declare -F interaction_call >/dev/null 2>&1; then
        _TIMEOUT_BIN=""
        # shellcheck source=../../lib/timeout-bin.sh
        . "$(cd "$SELF_DIR/../../lib" && pwd)/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: no timeout binary skips the base read; the call library judges its own tool
        base=""
        opt_reads_start
        [ -z "$_TIMEOUT_BIN" ] || base=$(env GH_READ_REFUSED_FILE="$rc_opt_reads" GH_READ_TIMEOUT=12 "$_TIMEOUT_BIN" -k 5 15 "$GH" pr view "$PR" --repo "$nwo" --json baseRefName --jq '.baseRefName' 2>/dev/null) || base=""  # swallow-ok: an unreadable base is passed empty and the call library answers target-unknown
        bound=$(s17_bound 15)
        root=$( { . "$SELF_DIR/../../lib/handover-path.sh" && . "$SELF_DIR/../../lib/go-gate.sh" && go_resolve_root "$anchor"; } 2>/dev/null ) || root="$anchor/.no-handover-root"  # swallow-ok: an unresolved root is a path no directory sits at, so the call library writes no gate log and still answers or skips as it would
        HANDOVER_DIR="$root" HIMMEL_INTERACTION_ANCHOR="$anchor" interaction_call ready-check "$(date +%s).$$" call "$nwo" "$PR" "$SHA" "$base" "$bound" || true  # swallow-ok: the verdict is IC_RESULT, read below
        # shellcheck disable=SC2153  # the IC_ outputs are set by the sourced call library
        ic_result="$IC_RESULT" ic_reason="$IC_REASON" ic_next="$IC_NEXT" ic_audit="$IC_AUDIT"
        case "$ic_result" in
            skip) return 0 ;;
            pass) echo "[PASS] 19. interaction: ${ic_audit#INTERACTION }"; return 0 ;;
            refuse|would-refuse) ;;
            *) ic_result=refuse; ic_reason="${ic_reason:-blocked-retry:gate-abnormal:result}" ;;
        esac
    else
        ic_other_repo "$anchor" && return 0
        [ -e "$anchor/scripts/handover/chief-kit/go.sh" ] || return 0
        ic_result=refuse ic_reason=gate-unavailable ic_next=""
    fi
    if [ "$ic_result" = would-refuse ]; then
        echo "[WARN] 19. interaction (shadow): $ic_reason"
    elif [ "$OBSERVE" -eq 0 ]; then
        echo "[FAIL] 19. interaction: $ic_reason"
        opt_reads_count
        mark_fail
    else
        echo "[WARN] 19. interaction (observe): $ic_reason"
    fi
    [ -z "$ic_next" ] || echo "       INTERACTION-NEXT: $ic_next"
}
check_interaction

# shellcheck disable=SC2016  # python program text
C20_READER='import os, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
import conflicts
for path, _prs, _note in conflicts.parse_body(sys.stdin.read()):
    print(path)'
check_conflicts_resolved() {
    local head det out listed rc h7 f prs res mc nums n_conf=0 n_miss=0 adds="" warns=""
    head="$SHA"
    [ "$ONLY7" -eq 0 ] || head="${cov_head:-}"
    if [ -z "$head" ]; then
        echo "[WARN] 20. conflicts unknown (no head)"
        return 0
    fi
    h7="${head:0:7}"
    det="${READY_CHECK_ANCHOR:-$(cd "$SELF_DIR/../../.." && pwd)}/scripts/eval/conflicts/conflicts.py"
    _TIMEOUT_BIN=""
    # shellcheck source=../../lib/timeout-bin.sh
    . "$(cd "$SELF_DIR/../../lib" && pwd)/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""  # swallow-ok: an empty _TIMEOUT_BIN WARNs just below
    if [ ! -f "$det" ] || [ -z "$_TIMEOUT_BIN" ] || ! command -v python3 >/dev/null 2>&1; then
        echo "[WARN] 20. conflicts unknown (no detector, python3 or timeout binary: $det)"
        return 0
    fi
    if [ "$ONLY7" -eq 0 ] && ! pr_fetch; then
        echo "[WARN] 20. conflicts unknown ($pr_mb_err)"
        return 0
    fi
    rc=0
    out=$("$_TIMEOUT_BIN" -k 5 20 python3 -I "$det" detect --repo-dir "$PWD" --head "$head" --base-ref refs/remotes/origin/main --pr "$PR" 2>/dev/null </dev/null) || rc=$?  # swallow-ok: a non-zero rc WARNs just below
    if [ "$rc" -ne 0 ]; then
        echo "[WARN] 20. conflicts unknown (detector exit $rc)"
        return 0
    fi
    case "$out" in
        unknown*) echo "[WARN] 20. conflicts ${out%%$'\n'*}"; return 0 ;;
        '') echo "[PASS] 20. conflicts resolved: no hand-resolved merge conflict in origin/main..$h7"; return 0 ;;
    esac
    rc=0
    listed=$(printf '%s' "${cov_body:-}" | "$_TIMEOUT_BIN" -k 5 10 python3 -I -c "$C20_READER" "$det" 2>/dev/null) || rc=$?  # swallow-ok: a non-zero rc WARNs just below
    if [ "$rc" -ne 0 ]; then
        echo "[WARN] 20. conflicts unknown (body reader exit $rc)"
        return 0
    fi
    while IFS=$'\t' read -r f prs res mc; do
        [ -n "$f" ] || continue
        n_conf=$((n_conf + 1))
        nums=$(printf '%s\n' "$prs" | grep -oE '[0-9]+' | sed 's/^/#/' | paste -sd, - | sed 's/,/, /g')
        if ! grep -Fxq -- "$f" <<<"$listed"; then
            n_miss=$((n_miss + 1))
            adds="$adds, $f"
        fi
        [ "$res" != ours ] || warns="$warns
[WARN] 20. $f was resolved as ours in merge ${mc:0:7}: the change from ${nums:-main} was dropped; check it does not undo ${nums:-that change}"
    done <<EOF
$out
EOF
    if [ "$n_miss" -gt 0 ]; then
        echo "NOTE 20. conflicts resolved: $n_miss of $n_conf conflicted file(s) in origin/main..$h7 have no line under ## Conflicts resolved: ${adds#, }"
    else
        echo "[PASS] 20. conflicts resolved: each of $n_conf conflicted file(s) in origin/main..$h7 has its line"
    fi
    [ -z "$warns" ] || printf '%s\n' "${warns#?}"
}
check_conflicts_resolved

if [ "$ONLY7" -eq 1 ]; then
    if [ "$RESULT" -eq 0 ]; then echo "COVERAGE-LINT PASS"; exit 0; fi
    echo "COVERAGE-LINT FAIL"
    exit 1
fi

# shellcheck disable=SC2016  # awk program text
C22_LINES='{
    f = $0; nm = f; sub(/.*\//, "", nm)
    while ((st = (getline ln < f)) > 0) {
        if (index(ln, "headed-arm-worker: ") != 1) continue
        n = split(ln, t, /[ \t]+/); w = 0; br = 0; rp = (repo == ""); lane = ""
        for (i = 1; i <= n; i++) {
            if (t[i] == "role=worker") w = 1
            else if (t[i] == "branch=" b) br = 1
            else if (repo != "" && t[i] == "repo=" repo) rp = 1
            else if (index(t[i], "lane=") == 1) lane = substr(t[i], 6)
        }
        if (w && br && rp && lane != "") print lane "\t" nm
    }
    if (st < 0) { print "unreadable\t" f; exit 2 }
    close(f)
}'
c22_verdict() (
    # shellcheck source=/dev/null
    . "$1/handover-path.sh" 2>/dev/null || exit 3  # swallow-ok: rc 3 is the caller's cannot-load FAIL
    # shellcheck source=/dev/null
    . "$1/go-gate.sh" 2>/dev/null || exit 3  # swallow-ok: rc 3 is the caller's cannot-load FAIL
    { declare -F go_resolve_root && declare -F go_trust_verdict && declare -F go_verdict_scope && declare -F go_verdict_snapshot && declare -F go_verdict_mac_ok_text && declare -F go_legacy_native_claude_declared; } >/dev/null || exit 3
    local root why scope f name hdr m first="" fm=""
    if ! root=$(go_resolve_root "$2" 2>/dev/null); then  # swallow-ok: a failure FAILs item 22, its reason read on the next line
        why=$(go_resolve_root "$2" 2>&1 >/dev/null | tr '\n' ' ')  # swallow-ok: the reason is only quoted in the FAIL line
        printf 'FAIL\tthe go root cannot be resolved (%s)\n' "${why% }"
        exit 0
    fi
    if ! why=$(go_trust_verdict "$root/lane" "lane-pr$3" "$4" "$2" "$3"); then
        printf 'FAIL\t%s\n' "$(printf '%s' "$why" | tr '\n' ' ' | sed 's/ *$//; s/\.$//')"
        exit 0
    fi
    scope=$(go_verdict_scope "$2") || { printf 'FAIL\tcannot resolve this repo'"'"'s <user>/<bucket> verdict scope\n'; exit 0; }
    for f in "$root/lane/$scope/verdicts/lane-pr$3"/*.md; do
        [ -f "$f" ] || continue
        go_verdict_snapshot "$f" || { printf 'FAIL\tthe verdict in %s cannot be read whole\n' "$f"; exit 0; }
        hdr=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin)
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        case "$hdr" in
            '**NO-GO** for head `'"$4"'`'|'**NO-GO** for head `'"$4"'`.') printf 'FAIL\tthe verdict in %s is NO-GO for head %s\n' "$f" "$4"; exit 0 ;;
            '**GO** for head `'"$4"'`'|'**GO** for head `'"$4"'`.') ;;
            *) continue ;;
        esac
        name=${f##*/}; name=${name%.md}
        go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$scope" "lane-pr$3" "$name" || { printf 'FAIL\tthe verdict in %s carries no valid mac\n' "$f"; exit 0; }
        hdr=$(printf '%s' "$GO_VERDICT_SNAP" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; print }')
        if grep -q '^delta:' <<< "$hdr"; then printf 'FAIL\tthe record is a no-op carry\n'; exit 0; fi
        if ! grep -qx 'lane-rubric: R1-R4' <<< "$hdr"; then printf 'FAIL\tthe record has no lane-rubric line\n'; exit 0; fi
        m=$(printf '%s\n' "$hdr" | sed -n 's/^model: //p' | head -n 1)
        c22_sess=$(printf '%s' "$GO_VERDICT_SNAP" | awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: / { print substr($0, 17) }')
        if grep -q '^bound-from: ' <<< "$hdr"; then
            c22_sess=$(printf '%s\n' "$hdr" | sed -n 's/^route-session: //p' | head -n 1)
        fi
        c22_prov=$(printf '%s\n' "$hdr" | sed -n 's/^provider: //p' | head -n 1)
        c22_needs_route=1
        case "$m" in
            claude-?*)
                if go_legacy_native_claude_declared "$c22_sess" "$m" "$hdr"; then
                    c22_needs_route=0
                    if ! go_effort_counts "$(sed -n 's/^effort: //p' <<< "$hdr" | head -n 1)" "$2" "$2" "$4"; then
                        printf 'FAIL\tthe lane verdict for %s needs effort high or xhigh, or medium when the change is not protected\n' "$4"
                        exit 0
                    fi
                fi ;;
            *)
                printf 'FAIL\tthe lane verdict for %s declares model %s, not a Claude model; no verified bank closure is available\n' "$4" "${m:-<none>}"
                exit 0 ;;
        esac
        if [ "$c22_needs_route" -eq 1 ]; then
            c22_route=$(go_verdict_route_id "$GO_VERDICT_SNAP" 2>/dev/null) || c22_route="none"  # swallow-ok: malformed route reads as none and fails below
            if [ "$c22_route" = "none" ] || [ -z "$c22_route" ]; then
                printf 'FAIL\trouted lane verdict for %s requires a valid route_id\n' "$4"
                exit 0
            fi
            case "$c22_prov:$c22_sess" in
                anthropic:*|*:t3:*) ;;
                *)
                    printf 'FAIL\trouted lane verdict for %s requires a T3 cross-family session (got %s)\n' "$4" "${c22_sess:-<none>}"
                    exit 0 ;;
            esac
            c22_eff=$(printf '%s\n' "$hdr" | sed -n 's/^effort: //p' | head -n 1)
            if [ -z "$m" ] || [ -z "$c22_prov" ] || [ -z "$c22_eff" ]; then
                printf 'FAIL\trouted lane verdict requires signed model, provider and effort fields\n'
                exit 0
            fi
            c22_vargs=("$c22_route" "$4" "$c22_sess" --pr "$3" --require-cross-family true --trust-change true --model "$m" --provider "$c22_prov" --effort "$c22_eff")
            [ -z "${5:-}" ] || c22_vargs+=(--branch "$5")
            if [ "$c22_prov" = anthropic ]; then
                c22_repo=$(go_origin_slug "$2" --qualified) || { printf 'FAIL\tcannot resolve lane origin\n'; exit 0; }
                c22_bound=$(sed -n 's/^bound-from: //p' <<< "$hdr")
                c22_source=$f
                if [ -n "$c22_bound" ]; then
                    [[ $c22_bound =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/lane\.md$ ]] || { printf 'FAIL\tinvalid bound lane source\n'; exit 0; }
                    c22_source="$root/lane/$scope/verdicts/$c22_bound"
                    c22_vargs+=(--bound-from "$c22_bound")
                fi
                c22_vargs+=(--repo "$c22_repo" --lane true --lane-source "$c22_source")
            fi
            if ! c22_rerr=$(node "$1/verify-judge-route.mjs" "${c22_vargs[@]}" 2>&1); then
                printf 'FAIL\trouted lane verdict route check failed: %s\n' "$(printf '%s' "$c22_rerr" | tr '\n' ' ' | sed 's/ *$//; s/\.$//')"
                exit 0
            fi
        fi
        [ -n "$first" ] || { first=$f; fm=$m; }
    done
    [ -n "$first" ] || { printf 'FAIL\tno signed lane GO for %s remains under %s\n' "$4" "$root/lane/$scope/verdicts/lane-pr$3"; exit 0; }
    printf 'PASS\t%s\t%s\n' "$fm" "$first"
)
c22_thread_go() {
    local hdr
    ! grep -q '^delta: no-op' "$1" && hdr=$(go_header_lines "$1") && grep -qx "pr: $2" <<< "$hdr" || return 1
    if grep -q '^bound-from: ' <<< "$hdr"; then grep -q '^route-session: t3:' <<< "$hdr"; return; fi
    awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: t3:/ { found = 1 } END { exit !found }' "$1"
}
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
c22_judge() (
    # shellcheck source=/dev/null
    . "$1/handover-path.sh" 2>/dev/null || exit 1  # swallow-ok: no judge is named, so the refusal stands
    # shellcheck source=/dev/null
    . "$1/go-gate.sh" 2>/dev/null || exit 1  # swallow-ok: as above
    root=$(go_resolve_root "$2" 2>/dev/null) && scope=$(go_verdict_scope "$2" 2>/dev/null) || exit 1  # swallow-ok: as above
    lane="$root/lane/$scope/verdicts/lane-pr$3"
    if [ -e "$lane" ]; then
        rc=0; grep -rqF '**NO-GO** for head `'"$4"'`' "$lane" 2>/dev/null || rc=$?  # swallow-ok: any answer but "none found" keeps the refusal
        [ "$rc" -eq 1 ] || exit 1
    fi
    go_nogo_pair "$root" "$scope" "$3" "$PWD" "$4" "$2" "" >/dev/null || exit 1
    for q in $(go_pr_qids "$root/$scope/verdicts" "$3" "$4"); do
        own=$(grep -lF '**GO** for head `'"$4"'`' "$root/$scope/verdicts/$q"/*.md 2>/dev/null | while IFS= read -r f; do ! c22_thread_go "$f" "$3" || echo "$f"; done)  # swallow-ok: no record means no judge
        if [ -n "$own" ] && go_trust_verdict "$root" "$q" "$4" "$2" "$3" "" "$2" >/dev/null; then
            printf '%s\n' "$q"
            exit 0
        fi
    done
    exit 1
)
c22_paper_head() (
    # shellcheck source=/dev/null
    . "$1/handover-path.sh" 2>/dev/null || exit 1  # swallow-ok: no paper head leaves the head itself to c22_verdict
    # shellcheck source=/dev/null
    . "$1/go-gate.sh" 2>/dev/null || exit 1  # swallow-ok: as above
    root=$(go_resolve_root "$2" 2>/dev/null) || exit 1  # swallow-ok: c22_verdict names the failure
    scope=$(go_verdict_scope "$2" 2>/dev/null) || exit 1  # swallow-ok: c22_verdict names the failure
    for h in $(paper_walk "$4"); do
        for f in "$root/lane/$scope/verdicts/lane-pr$3"/*.md; do
            [ -f "$f" ] || continue
            go_verdict_snapshot "$f" || { echo "$h"; exit 0; }
            line=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin)
            case "$line" in
                '**GO** for head `'"$h"'`'*|'**NO-GO** for head `'"$h"'`'*) echo "$h"; exit 0 ;;
            esac
        done
    done
    exit 1
)
check_lane_gate() {
    local b dir up files rc=0 lines="" r="" rnote="" lib cr anchor l lanes_txt codex marker="" cls out judge lanes=()
    b=$(printf '%s' "$snapshot" | jq -r '.[0].headRefName // empty' 2>/dev/null) || b=""  # swallow-ok: an unreadable branch FAILs just below
    if [ -z "$b" ]; then
        echo "[FAIL] 22. lane gate: cannot read the PR's head branch"
        mark_fail
        return 0
    fi
    lib="$SELF_DIR/../../lib"
    cr="$SELF_DIR/../../cr"
    anchor=$(anchor_primary)
    dir="${HIMMELCTL_CACHE_DIR:-${HOME:-}/.claude/himmel}/launch-logs"
    up=$dir
    while [ -n "$up" ] && [ ! -e "$up" ] && [ ! -L "$up" ]; do
        case "$up" in */*) up=${up%/*} ;; *) up="" ;; esac
    done
    if [ -n "$up" ] && [ "$up" != "$dir" ] && { [ ! -d "$up" ] || [ ! -x "$up" ]; }; then
        echo "[FAIL] 22. lane gate: cannot read the launch records under $dir ($up cannot be searched)"
        mark_fail
        return 0
    fi
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        files=$(grep -rlF --include='*.log' -e "branch=$b" -- "$dir" 2>/dev/null) || rc=$?  # swallow-ok: a grep error FAILs just below
        if [ "$rc" -gt 1 ]; then
            echo "[FAIL] 22. lane gate: cannot read the launch records under $dir"
            mark_fail
            return 0
        fi
        if [ -n "$files" ]; then
            r=$( . "$lib/go-gate.sh" 2>/dev/null && go_repo_bucket "$anchor" ) || r=""  # swallow-ok: no bucket skips the repo= match, named in the line
            [ -n "$r" ] || rnote=" (repo not checked: the anchor $anchor is not a git checkout)"
            rc=0
            lines=$(printf '%s\n' "$files" | awk -v b="$b" -v repo="$r" "$C22_LINES") || rc=$?
            if [ "$rc" -ne 0 ]; then
                echo "[FAIL] 22. lane gate: cannot read the launch records under $dir"
                mark_fail
                return 0
            fi
        fi
    fi
    local c22_lin_status="" c22_lin_fams="" c22_common_dir="" c22_ledger=""
    c22_common_dir=$(git rev-parse --git-common-dir 2>/dev/null) || c22_common_dir=""  # swallow-ok: missing git-common-dir skips lineage lookup
    c22_ledger="${CR_LEDGER:-${c22_common_dir:+$c22_common_dir/cr-critic-scores.jsonl}}"
    if [ -n "${CR_LEDGER:-}" ] || [ -e "$c22_ledger" ] || [ -L "$c22_ledger" ]; then
        c22_lin_status=$(node -e '
            const fs = require("fs");
            const readline = require("readline");
            const mf = require(process.argv[1]);
            const rows = [];
            const rl = readline.createInterface({ input: fs.createReadStream(process.argv[2]), crlfDelay: Infinity });
            rl.on("line", ln => {
                if (!ln.trim()) return;
                const row = JSON.parse(ln);
                if (process.env.READY_CHECK_LEDGER_PREFILTER === "0" || row?.kind === "lineage") rows.push(row);
            });
            const fail = () => process.exit(1);
            rl.on("error", fail);
            rl.input.on("error", fail);
            rl.on("close", () => {
                const info = mf.authors(rows, process.argv[3]);
                if (info.unverified) { console.log("UNVERIFIED"); return; }
                if (info.unknown.length > 0) { console.log("UNKNOWN\t" + info.unknown.join(",")); return; }
                if (rows.some(row => row?.kind === "lineage" && row.branch === process.argv[3]) && (!info.ready || !info.families.length)) {
                    console.log("INCOMPLETE"); return;
                }
                if (info.families.length > 0) { console.log("FAMILIES\t" + info.families.join(",")); return; }
                console.log("NONE");
            });
            process.on("uncaughtException", fail);
        ' "$lib/model-family.cjs" "$c22_ledger" "$b" 2>/dev/null) || {
            echo "[FAIL] 22. lane gate: cannot read signed author lineage for branch $b"
            mark_fail
            return 0
        }
    fi
    case "$c22_lin_status" in
        UNVERIFIED)
            echo "[FAIL] 22. lane gate: signed author lineage for branch $b holds an unverified row"
            mark_fail
            return 0 ;;
        UNKNOWN*)
            echo "[FAIL] 22. lane gate: signed author lineage for branch $b names unmapped model(s) ${c22_lin_status#UNKNOWN	}"
            mark_fail
            return 0 ;;
        INCOMPLETE)
            echo "[FAIL] 22. lane gate: signed author lineage for branch $b is incomplete"
            mark_fail
            return 0 ;;
        FAMILIES*)
            c22_lin_fams="${c22_lin_status#FAMILIES	}" ;;
    esac
    if [ -z "$lines" ]; then
        case ",$c22_lin_fams," in
            *,openai,*) ;;
            *)
                case "$b" in
                    codex/*) ;;
                    *)
                        if [ -n "$c22_lin_fams" ]; then
                            echo "[PASS] 22. lane gate: not owed — signed lineage for branch $b names family $c22_lin_fams$rnote"
                        else
                            echo "[PASS] 22. lane gate: not owed — no worker launch record names branch $b, so it reads as Claude-built$rnote"
                        fi
                        return 0 ;;
                esac ;;
        esac
    fi
    while IFS= read -r l; do
        [ -z "$l" ] || lanes+=("$l")
    done <<EOF
$(printf '%s\n' "$lines" | cut -f1 | sort -u)
EOF
    case ",$c22_lin_fams," in
        *,openai,*) lanes+=("codex") ;;
    esac
    lanes_txt=$(printf '%s, ' ${lanes[@]+"${lanes[@]}"})
    cls=$( . "$cr/lane-classify.sh" 2>/dev/null && declare -F lane_classify_record >/dev/null && lane_classify_record "$b" ${lanes[@]+"${lanes[@]}"} ) || cls=""  # swallow-ok: an empty class FAILs just below
    case "$cls" in
        claude)
            echo "[PASS] 22. lane gate: not owed — worker launch record(s) for branch $b name lane(s) ${lanes_txt%, }$rnote"
            return 0 ;;
        cheap-codex) ;;
        *)
            echo "[FAIL] 22. lane gate: cannot load the lane classifier ($cr/lane-classify.sh)"
            mark_fail
            return 0 ;;
    esac
    case "$b" in codex/*) marker="branch codex/*" ;; esac
    codex=$(printf '%s\n' "$lines" | awk -F '\t' '$1 == "claudex" || $1 == "codex" || $1 == "codex-t3" { printf "%slane=%s in %s", s, $1, $2; s = ", " }')
    [ -z "$codex" ] || marker="${marker:+$marker, }$codex"
    case ",$c22_lin_fams," in *,openai,*) [ -n "$marker" ] || marker="lineage=openai" ;; esac
    rc=0
    c22_head=$SHA c22_note=""
    if [ "$(c22_paper_head "$lib" "$anchor" "$PR" "$SHA")" != "$SHA" ] && pr_fetch \
        && c22_old=$(c22_paper_head "$lib" "$anchor" "$PR" "$SHA") && [ "$c22_old" != "$SHA" ] && paper_carries "$c22_old"; then
        c22_head=$c22_old
        c22_note=" (only clean merges of main since)"
    fi
    out=$(c22_verdict "$lib" "$anchor" "$PR" "$c22_head" "$b") || rc=$?
    case "$rc:$out" in
        0:PASS*)
            out=${out#PASS	}
            echo "[PASS] 22. lane gate: Codex-built ($marker); lane verdict GO for $c22_head$c22_note, model ${out%%	*} as declared by its writer (${out#*	})$rnote" ;;
        0:FAIL*)
            if judge=$(c22_judge "$lib" "$anchor" "$PR" "$SHA"); then
                echo "[PASS] 22. lane gate: Codex-built ($marker); judge $judge ruled GO for $SHA$rnote"
                return 0
            fi
            echo "[FAIL] 22. lane gate: Codex-built ($marker) and ${out#FAIL	}$c22_note$rnote"
            echo "       it needs a judge's GO for $SHA from a T3 thread that wrote none of it, and no judge's NO-GO"
            mark_fail ;;
        *)
            echo "[FAIL] 22. lane gate: Codex-built ($marker) and the go root cannot be resolved (handover-path.sh or go-gate.sh does not load from $lib)"
            mark_fail ;;
    esac
}
check_lane_gate

echo "---"
echo "The three-dot diff read (git diff origin/main...HEAD) stays the chief's own judgement — this script does not read it."
printf 'owner-review: %s\n' "$(or_bounded 20 "$PR" "$snapshot")"
[ -z "$TRUST_PATH" ] || echo "TRUST-PATH: $TRUST_PATH"
[ -z "$REFACTOR_PROOF" ] || echo "REFACTOR-PROOF: $REFACTOR_PROOF"
if [ "$RESULT" -eq 0 ]; then
    echo "READY-CHECK PASS"
    exit 0
else
    echo "READY-CHECK FAIL"
    exit 1
fi

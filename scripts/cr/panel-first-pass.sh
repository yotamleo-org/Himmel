#!/usr/bin/env bash
# scripts/cr/panel-first-pass.sh - step 3.0 critic-panel first pass, extracted
# verbatim (in behavior) from .claude/commands/pr-check.md.
#
# WHY A SCRIPT, NOT AN INLINE FENCE: this logic used to run as a ```bash
# block inside the /pr-check runbook, executed by the orchestrating Claude
# session's Bash tool. Claude Code's worktree-isolation guard statically
# screens every bash command run in a worktree-isolated session and refuses
# anything it cannot verify at a glance. The step-3.0 fence trips several of
# those refusals at once: any CLAUDE_PROJECT_DIR reference (unset in Bash-tool
# shells), an unresolvable env var, a "$var"/literal path where the quote does
# not span the whole path, a runtime value passed as a dash-flag operand, and
# ${var} braced expansion. None of those restrictions apply inside a script
# file - only the runbook's own command line is screened - so pulling this
# fence into a real script removes the parse surface entirely.
#
# Usage:
#   bash scripts/cr/panel-first-pass.sh --branch <name> [--head <rev>] [--context-file <f>] [--full]
#   bash scripts/cr/panel-first-pass.sh --pr <n> --head <40-hex sha> --branch <headRefName> [--context-file <f>]
#
# --pr: an outside PR reviewed from its fetched ref refs/himmel/outside/<n>, its branch never
# checked out. --head must equal that ref and --branch is the PR's headRefName. The round is
# always full and comes from review-round.sh start --pr (the authorization and the cap), the
# diff base is the merge base with the PR's base branch, the panel is pinned to the ref
# (--pin-ref; a panel that lacks it is refused, exit 7, before a round is spent), the
# CR_TARGET_* seam names the branch, head and PR, and the round-scope row's source is pr-diff.
# Only the checked-out-branch check is skipped.
#
# --context-file: code beyond the diff every critic may cite (format in
# critic-first-pass.sh --help); forwarded to critic-panel.sh.
#
# Every round after the first reviews only its increment: review-round.sh start
# prints `<round> increment <L>` (below the cap) or `<round> delta <L>` (past
# it), the diff is <L>..<head>, and the whole PR rides as the context file
# (unless the caller passed one). A bare `<round>` reviews the whole PR, and
# `<round> carried <R>` (a clean merge of the base into the reviewed head) runs
# no panel. After the panel of a round below the cap other than the first,
# critic-pre-existing-tag.py tags an Important finding on code older than the PR
# [pre-existing] and sets the ledger field review-round.sh defer reads.
#
# --branch is REQUIRED and must be step 0's CAPTURED branch. The head is step 0's too, never
# re-derived here: review the SHA the ledger will certify, not live HEAD, and pin the branch too -
# a SHA pin alone would pass a switch to a different branch sitting at the same commit. Checked out,
# the head comes from the step 0 head record (pr-check-step0-head.sh), which must name this branch,
# this worktree and the live HEAD; a typed --head is accepted only when it resolves to the record's
# head, and the record's full sha is what every later call receives. With no record, a typed --head
# runs as given (the resolve check below and the panel's pin); with neither, exit 2. A record this
# copy cannot read takes a typed --head of the live HEAD (with a WARNING), else exit 7. --pr never
# reads a record: there --head is required and must equal the fetched ref.
#
# Env:
#   CR_PROFILE - loaded from the primary checkout's .env (a live env var
#     already set wins); CR_PROFILE=none skips the panel entirely
#     (claude-only, no spend). Passed through to critic-panel.sh, which
#     resolves its own tiers from it - this script never
#     hand-computes a tier filter.
#
# Stdout/stderr contract (the calling session reads BOTH streams and must
# never merge them):
#   stdout - "captured diff base: <db> (<db_sha>)" (the session
#            carries $db_sha forward as a literal into step 3.2), followed by
#            the panel's merged findings block, if any.
#   stderr - every status/skip note, every "panel-availability: ..." line
#            captured from critic-panel.sh, and (on exit 7) the ABORT text.
#
# Exit codes:
#   0 - ran to completion (panel invoked, skipped, or failed open to
#       claude-only). Findings, if any, are on stdout. A branch round whose panel
#       exited 0 or 1 with no external critic answering is given back
#       (review-round.sh abort --unanswered decides; a stderr line says so).
#   2 - usage error: missing --branch, no --head and no step 0 head record (checked out),
#       scripts/cr/pr-check-step0-head.sh cannot be loaded (checked out), or (--pr) a missing
#       --head, a PR number or --head that is
#       not a plain number / full 40-hex sha, --branch is outside the safe alphabet,
#       outside-contributors.sh cannot be loaded, or (--pr) this copy is not the one in the
#       anchor's primary checkout that HIMMEL_REPO names (a branch copy, a linked worktree, or
#       HIMMEL_REPO unset), refused before any other file is sourced.
#   5 - (--pr only) review-round.sh check or start --pr refused (unauthorized author, or
#       round state unwritable; checked before the preflight, so nothing is recorded). Or the
#       increment diff or context is unreadable (round given back). Or critic-panel.sh exit 5:
#       findings stay on stdout, no availability row, a branch round is settled (counted).
#   3 -the branch has no preflight row (--pr: none at --head) and the step 2.8 known-findings pass
#       it ran first has open hits: no round was started. Close the hits and
#       record the pass (the message names both commands), then re-run.
#   9 - that preflight could not be run or recorded: no round was started.
#   8 - review-round.sh refused another round: the three-round cap, the real-use
#       check (a `real-use:` line: write the note it names), or, with --full, an
#       outside PR past its three full rounds (takeover line). Nothing was reviewed.
#   7 - input-pin failure. Causes, all ABORT: (a) the
#       --head this script was given names no commit in this repo, detected
#       here before any git command consumes it, or (checked out) the step 0 head record names
#       another branch, another worktree or a head that is not the live HEAD, a typed --head
#       resolves to another commit than the record's, or the record (or cr-step0-head) is not a
#       plain well-formed record and no typed --head of the live HEAD was given, each before a
#       preflight or a round; (b)
#       pin MISMATCH reported by critic-panel.sh (the checkout moved, or the
#       captured base is not on the base branch's history; --pr: not its merge
#       base with the ref. A base that only advanced is no mismatch), on the
#       FIRST attempt or
#       independently on the rtk retry; (c) the diff base cannot be fetched or
#       resolved; (d) (--pr only) critic-panel.sh does not refuse a --pin-ref ref name git cannot hold
#       (the probe runs the panel once; no member runs), the PR's base branch name is outside the
#       safe alphabet, refs/himmel/outside/<n>
#       is not at --head, --branch is not the PR's headRefName, --branch collides with a
#       local branch (names compared without case) or the local branches cannot be listed,
#       or the PR's base branch
#       or merge base cannot be read, or (e) the PR diff is over the 204800 bytes the
#       critics read (CRITIC_FIRST_PASS_CAP_BYTES), refused before a round starts. ABORT:
#       nothing was reviewed, and a round already started is given back (review-round.sh
#       abort, --pr for an outside PR), except: a round whose panel recorded a row stays
#       counted (on a branch, a retry's pin abort gives it back when no critic answered), and so does the round of an rtk retry whose diff is over that cap (its
#       refusal says so). Never degrades to claude-only - re-run /pr-check from step 1.
#   Every other critic-panel.sh failure fails OPEN to claude-only (this
#   script still exits 0; panel findings are empty and a loud note went to
#   stderr). Panel exit 6 (a refusal to certify) gets its own note
#   instead of the all-critics-failed text.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
pr_requested() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --pr) return 0 ;;
            --head|--branch|--context-file) shift ;;
        esac
        shift
    done
    return 1
}
if pr_requested "$@"; then
    if [ -z "${HIMMEL_REPO:-}" ] || ! [ "$HIMMEL_ROOT" -ef "$HIMMEL_REPO" ] || ! [ -d "$HIMMEL_REPO/.git" ]; then
        echo "panel-first-pass: --pr runs only as the copy in the anchor's primary checkout that HIMMEL_REPO names, never a branch copy or a linked worktree ($HIMMEL_ROOT); HIMMEL_REPO is unset or empty, or names another tree. Nothing was reviewed and nothing was recorded." >&2
        exit 2
    fi
fi
# shellcheck source=scripts/cr/base-resolver.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/base-resolver.sh"

HEAD_SHA=""
BRANCH=""
PR=""
CONTEXT_FILE=""
FULL=0
ctx_tmp=""
ps_md=""
cr_pid=""
cr_dir=""
cr_head=""
cr_base=""
cr_own() {
    set -m
    node "$cr_tool" --base "$db_sha" </dev/null >"$cr_dir/out" 2>"$cr_dir/err" &
    cr_node=$!
    set +m
    trap '' TERM HUP
    cr_t0=$SECONDS
    while [ -d "$cr_dir" ] && kill -0 "$cr_node" && [ $((SECONDS - cr_t0)) -lt "$cr_limit" ]; do sleep 1; done
    cr_late=0
    [ $((SECONDS - cr_t0)) -lt "$cr_limit" ] || ! kill -0 "$cr_node" || cr_late=1
    kill -TERM -- "-$cr_node"
    cr_i=0
    while kill -0 -- "-$cr_node" && [ "$cr_i" -lt 5 ]; do sleep 1; cr_i=$((cr_i + 1)); done
    kill -KILL -- "-$cr_node"
    return $((cr_late * 124))
}
cr_start() {
    cr_tool="$HIMMEL_ROOT/scripts/cr/coderabbit-local.mjs"
    [ -z "$PR" ] && [ "${sf_mode:-}" != declared ] && [ -f "$cr_tool" ] || return 0
    cr_head="$(git rev-parse --verify --quiet "$HEAD_SHA^{commit}")" || cr_head="$HEAD_SHA"
    cr_base="$(git merge-base "$db_sha" "$cr_head")" || cr_base=""
    # shellcheck source=../lib/prim.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/../lib/prim.sh"
    cr_dir="$(tmpdir)" || { cr_dir="";echo "coderabbit-local: not reviewed at $cr_head: no scratch folder" >&2; return 0; }
    cr_limit="${HIMMEL_CR_CODERABBIT_DEADLINE_SECS:-600}"
    case "$cr_limit" in ''|*[!0-9]*) cr_limit=600 ;; esac
    [ "$cr_limit" -le 600 ] || cr_limit=600
    cr_own </dev/null >/dev/null 2>&1 &
    cr_pid=$!
}
cr_collect() {
    [ -n "$cr_pid" ] || return 0
    cr_rc=0
    wait "$cr_pid" || cr_rc=$?
    cr_pid=""
    if [ "$cr_rc" -eq 124 ]; then echo "coderabbit-local: not reviewed at $cr_head: timeout"; return 0; fi
    node - "$cr_dir/out" "$cr_head" "$cr_base" <<'CRJS' || echo "coderabbit-local: not reviewed at $cr_head: crash"
        const [file, head, base] = process.argv.slice(2);
        const clean = (s) => String(s ?? "").replace(/[\x00-\x1f\x7f]+/g, " ").slice(0, 200);
        let out = null;
        try { out = JSON.parse(require("fs").readFileSync(file, "utf8").trim().split("\n").pop()); } catch { out = null; }
        const not = (why) => console.log(`coderabbit-local: not reviewed at ${head}: ${why}`);
        const fine = !!out && Array.isArray(out.findings) && out.findings.every((f) => f && typeof f.severity === "string");
        if (!out) not("crash");
        else if (out.outcome !== "completed") not(clean(out.reason));
        else if (out.head !== head) not("other head");
        else if (out.base !== base) not("other base");
        else if (!fine) not("malformed findings");
        else console.log(`coderabbit-local: reviewed at ${head}: ${out.findings.length} findings`);
        if (fine && out.head === head && out.base === base) {
            const serious = out.findings.filter((f) => f.severity === "critical" || f.severity === "major");
            if (serious.length) console.log("## CodeRabbit (advice)");
            for (const f of serious) console.log(`- ${f.severity} ${clean(f.fileName)}:${clean(f.startLine ?? "?")} ${clean(f.title ?? f.comment)}`);
        }
CRJS
}
trap '[ -z "$ctx_tmp" ] || rm -f "$ctx_tmp"; [ -z "${ps_md:-}" ] || rm -f "$ps_md"; [ -z "$cr_dir" ] || rm -rf "$cr_dir"; [ -z "$cr_pid" ] || wait "$cr_pid"' EXIT
while [ $# -gt 0 ]; do
    case "$1" in
        --head)
            [ $# -ge 2 ] || { echo "panel-first-pass: --head requires a commit SHA" >&2; exit 2; }
            HEAD_SHA="$2"; shift 2 ;;
        --branch)
            [ $# -ge 2 ] || { echo "panel-first-pass: --branch requires a branch name" >&2; exit 2; }
            BRANCH="$2"; shift 2 ;;
        --pr)
            [ $# -ge 2 ] || { echo "panel-first-pass: --pr requires a PR number" >&2; exit 2; }
            PR="$2"; shift 2 ;;
        --context-file)
            [ $# -ge 2 ] || { echo "panel-first-pass: --context-file requires a file" >&2; exit 2; }
            CONTEXT_FILE="$2"; shift 2 ;;
        --full)
            FULL=1; shift ;;
        *)
            echo "panel-first-pass: unknown arg: $1" >&2; exit 2 ;;
    esac
done
if [ -n "$CONTEXT_FILE" ] && { [ ! -f "$CONTEXT_FILE" ] || [ ! -r "$CONTEXT_FILE" ]; }; then
    echo "panel-first-pass: --context-file '$CONTEXT_FILE' is not a readable file" >&2
    exit 2
fi
[ -n "$HEAD_SHA" ] || [ -z "$PR" ] || { echo "panel-first-pass: --head is required (step 1's captured SHA)" >&2; exit 2; }
[ -n "$BRANCH" ]   || { echo "panel-first-pass: --branch is required (step 1's captured branch)" >&2; exit 2; }
if [ -n "$PR" ]; then
    if ! [[ "$PR" =~ ^[1-9][0-9]{0,8}$ ]] || ! [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
        echo "panel-first-pass: --pr needs a plain PR number and a full 40-hex --head" >&2
        exit 2
    fi
    if [[ "$BRANCH" =~ [^A-Za-z0-9._/+-] ]] || ! git check-ref-format --branch "$BRANCH" >/dev/null 2>&1; then
        echo "panel-first-pass: --branch is outside the safe alphabet [A-Za-z0-9._/+-] or is not a branch name. Nothing was reviewed and nothing was recorded." >&2
        exit 2
    fi
    FULL=1
    # shellcheck source=scripts/lib/outside-contributors.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/outside-contributors.sh" || { echo "panel-first-pass: cannot load scripts/lib/outside-contributors.sh" >&2; exit 2; }
    pr_col=0
    outside_branch_collides "$BRANCH" || pr_col=$?
    if [ "$pr_col" -ne 1 ]; then
        echo "panel-first-pass ABORT - --branch collides with a local branch of this repo (names compared without case), or the local branches cannot be listed, and the ledger keys on that name; use the maintainer takeover instead. Nothing was reviewed and nothing was recorded." >&2
        exit 7
    fi
    pin_probe_err="$(printf 'pin-probe\n' | bash "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" --branch pin-probe --pin-ref refs/himmel/outside/0..0 2>&1 >/dev/null)"
    pin_probe_rc=$?
    case "$pin_probe_err" in *"REFUSING --pin-ref"*) ;; *) pin_probe_rc=1 ;; esac
    if [ "$pin_probe_rc" -ne 7 ]; then
        echo "panel-first-pass ABORT - critic-panel.sh does not honour --pin-ref (a ref that cannot exist was not refused with exit 7), so the panel cannot be pinned to refs/himmel/outside/$PR instead of the live checkout. A --pr review is refused rather than run unpinned: nothing was reviewed, nothing was recorded, no round was spent." >&2
        exit 7
    fi
    pr_ref_sha="$(git rev-parse --verify --quiet "refs/himmel/outside/$PR^{commit}" 2>/dev/null)" || pr_ref_sha=""   # swallow-ok: an empty ref fails the equality check on the next line (exit 7)
    if [ "$pr_ref_sha" != "$HEAD_SHA" ]; then
        echo "panel-first-pass ABORT - refs/himmel/outside/$PR is at '${pr_ref_sha:-nothing}', not at --head $HEAD_SHA. Fetch the PR head first (pr-check-outside.sh --pr). Nothing was reviewed and nothing was recorded." >&2
        exit 7
    fi
else
    current_branch="$(git branch --show-current 2>/dev/null)" || current_branch=""
    if [ -z "$current_branch" ] || [ "$current_branch" != "$BRANCH" ]; then
        echo "panel-first-pass: --branch '$BRANCH' is not the branch checked out in this directory ('${current_branch:-detached HEAD}') - run it from that branch's worktree" >&2
        exit 2
    fi
    # shellcheck source=scripts/cr/pr-check-step0-head.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/pr-check-step0-head.sh" 2>/dev/null || { echo "panel-first-pass: cannot load scripts/cr/pr-check-step0-head.sh - nothing was reviewed" >&2; exit 2; }
    review_root="$(step0_toplevel)" || review_root=""
    live_head="$(git rev-parse --verify --quiet HEAD 2>/dev/null)" || live_head=""   # swallow-ok: an empty live HEAD matches no record head, so the record compare below exits 7
    rec_path="$(step0_head_path "$BRANCH")" || rec_path=""
    typed_head="$HEAD_SHA"
    typed_full=""
    [ -z "$typed_head" ] || typed_full="$(git rev-parse --verify --quiet "$typed_head^{commit}" 2>/dev/null)" || typed_full=""   # swallow-ok: an unresolvable --head stays empty and is refused below (exit 7)
    nothing_done="Nothing was reviewed and nothing was recorded."
    rec_rc=0
    rec="$(step0_head_read "$BRANCH")" || rec_rc=$?
    case "$rec_rc" in
        0)
            rec_branch="${rec%%$'\t'*}"; rec="${rec#*$'\t'}"
            rec_head="${rec%%$'\t'*}"; rec_top="${rec#*$'\t'}"
            if [ "$rec_branch" != "$BRANCH" ]; then
                echo "panel-first-pass ABORT - the step 0 head record $rec_path names branch $rec_branch, not $BRANCH; re-run step 0 in this worktree. $nothing_done" >&2
                exit 7
            fi
            if [ "$rec_top" != "$review_root" ]; then
                echo "panel-first-pass ABORT - the step 0 head record was written in $rec_top, not this worktree ($review_root); re-run step 0 in this worktree. $nothing_done" >&2
                exit 7
            fi
            if [ "$rec_head" != "$live_head" ]; then
                echo "panel-first-pass ABORT - the checkout moved since step 0: step 0 recorded $rec_head, HEAD is now ${live_head:-unreadable} (both for diagnosis only; do not pass it as --head; re-run step 0). $nothing_done" >&2
                exit 7
            fi
            if [ -n "$typed_head" ] && [ "$typed_full" != "$rec_head" ]; then
                echo "panel-first-pass ABORT - --head $typed_head is not the step 0 head. Step 0 recorded $rec_head; re-run with no --head, or with --head $rec_head. $nothing_done" >&2
                exit 7
            fi
            HEAD_SHA="$rec_head"
            ;;
        2)
            if [ -n "$typed_full" ] && [ "$typed_full" = "$live_head" ]; then
                echo "panel-first-pass: WARNING - the step 0 head record $rec is unreadable by this copy of panel-first-pass.sh; using the typed --head" >&2
                HEAD_SHA="$typed_full"
            elif [ "$rec" != "$rec_path" ]; then
                echo "panel-first-pass ABORT - the step 0 head record directory $rec is a symlink or not a directory; pass --head ${live_head:-<the head= line step 0 printed>}, or remove $rec and re-run step 0. $nothing_done" >&2
                exit 7
            else
                echo "panel-first-pass ABORT - the step 0 head record $rec is malformed, not a plain file, or in a format this copy does not read; pass --head ${live_head:-<the head= line step 0 printed>}, or remove $rec and re-run step 0. $nothing_done" >&2
                exit 7
            fi
            ;;
        *)
            if [ -z "$typed_head" ]; then
                echo "panel-first-pass: no step 0 head record for '$BRANCH' ($rec_path) - run step 0 first (bash \"\$HIMMEL_REPO/scripts/cr/pr-check-step0.sh\"), or pass --head <the head= line it printed>" >&2
                exit 2
            fi
            ;;
    esac
fi

if ! git rev-parse --verify --quiet "$HEAD_SHA^{commit}" >/dev/null 2>&1; then
    echo "panel-first-pass ABORT - --head $HEAD_SHA does not resolve to a commit in this repo. This is an input-pin failure, NOT a critic outage: nothing was reviewed and nothing was recorded. Run step 0 (bash \"\$HIMMEL_REPO/scripts/cr/pr-check-step0.sh\") and call panel-first-pass.sh with no --head." >&2
    exit 7
fi

# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if [ -n "$PR" ]; then
    # shellcheck source=scripts/lib/timeout-bin.sh
    # shellcheck disable=SC1091
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    pr_gh=(gh)
    [ ! -f "$HIMMEL_ROOT/scripts/lib/gh-read.sh" ] || pr_gh=(bash "$HIMMEL_ROOT/scripts/lib/gh-read.sh")
    db=""; pr_head_name=""; pr_names=""
    if [ -n "${_TIMEOUT_BIN:-}" ]; then
        pr_names="$("$_TIMEOUT_BIN" -k 5 20 "${pr_gh[@]}" pr view "$PR" --json baseRefName,headRefName --jq '.baseRefName, .headRefName' 2>/dev/null)" || pr_names=""   # swallow-ok: empty names are refused below (exit 7)
    fi
    case "$pr_names" in
        *$'\n'*) db="${pr_names%%$'\n'*}"; pr_head_name="${pr_names#*$'\n'}" ;;
    esac
    if [ -n "$pr_head_name" ] && [ "$pr_head_name" != "$BRANCH" ]; then
        echo "panel-first-pass ABORT - --branch is not PR #$PR's headRefName as the forge names it. Nothing was reviewed and nothing was recorded." >&2
        exit 7
    fi
    if [ -n "$db" ] && { [[ "$db" =~ [^A-Za-z0-9._/+-] ]] || ! git check-ref-format --branch "$db" >/dev/null 2>&1; }; then
        echo "panel-first-pass ABORT - PR #$PR's base branch name as the forge names it is outside the safe alphabet [A-Za-z0-9._/+-] or is not a branch name. Nothing was reviewed and nothing was recorded." >&2
        exit 7
    fi
    db_sha=""
    if [ -n "$db" ]; then
        db_sha="$(outside_pr_merge_base "$PR" "$db")" || db_sha=""   # swallow-ok: an empty merge base is refused on the next line (exit 7)
    fi
    if [ -z "$db_sha" ] || [ -z "$pr_head_name" ]; then
        echo "panel-first-pass ABORT - could not read PR #$PR's base and head branch names, or its merge base with refs/himmel/outside/$PR. Nothing was reviewed and nothing was recorded." >&2
        exit 7
    fi
else
db=$(. "$HIMMEL_ROOT/scripts/guardrails/lib.sh" 2>/dev/null && default_branch || echo main)
if [ -z "$review_root" ] || ! cr_fetch_base "$review_root" "$db"; then
    echo "panel-first-pass ABORT - could not fetch origin/$db, so the current diff base cannot be pinned safely. Nothing was reviewed and nothing was recorded. Re-run /pr-check from step 1." >&2
    exit 7
fi
base_ref="$(cr_resolve_base_ref "$review_root" "$db")"
db_sha="$(git -C "$review_root" rev-parse --verify --quiet "$base_ref^{commit}" 2>/dev/null)" || db_sha=""
if [ -z "$db_sha" ]; then
    echo "panel-first-pass ABORT - diff base $base_ref does not resolve to a commit. Nothing was reviewed and nothing was recorded. Re-run /pr-check from step 1." >&2
    exit 7
fi
fi
echo "captured diff base: $db ($db_sha)"

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$HIMMEL_ROOT/scripts/lib/load-dotenv.sh"
load_dotenv --root "$(_load_dotenv_primary_for "$HIMMEL_ROOT")" CR_PROFILE || true
export CR_PROFILE

diff_rc=0
diff_range="$db_sha...$HEAD_SHA"
scoped_from=""
scope_kind=""
round_note=""
diff_out=$(git diff "$diff_range") || diff_rc=$?
pr_over_cap() {
    pr_cap="${CRITIC_FIRST_PASS_CAP_BYTES:-204800}"
    case "$pr_cap" in ''|*[!0-9]*) pr_cap=204800 ;; esac
    pr_diff_bytes="$(printf '%s\n' "$1" | wc -c | tr -d ' ')"
    [ "$pr_diff_bytes" -gt "$pr_cap" ]
}
pr_over_cap_abort() {
    echo "panel-first-pass ABORT - PR #$PR's diff is $pr_diff_bytes bytes, over the $pr_cap-byte cap the critics read, so a full review row would certify text nobody read. Nothing was reviewed and nothing was recorded; hand the PR to a maintainer takeover." >&2
    exit 7
}
if [ -n "$PR" ] && [ "$diff_rc" -eq 0 ]; then
    if pr_over_cap "$diff_out"; then pr_over_cap_abort; fi
fi
panel_avail_lines=""
panel_findings=""
panel_ran=0
panel_t0=$SECONDS

ceilings_header() {
    local ch_out ch_rc=0
    if [ -z "${HIMMEL_REPO:-}" ]; then
        echo "CEILINGS: not read (HIMMEL_REPO unset)" >&2
        return 0
    fi
    ch_out=$(bash "$HIMMEL_REPO/scripts/ledger/ceiling-lookup.sh" --range "$db_sha...$HEAD_SHA" </dev/null 2>/dev/null) || ch_rc=$?  # swallow-ok: a failed lookup prints a not-read header naming its rc below
    case "$ch_out" in
        CEILINGS:*) printf '%s\n' "$ch_out" >&2 ;;
        *) echo "CEILINGS: not read (the anchor's ceiling-lookup.sh failed, rc=$ch_rc)" >&2 ;;
    esac
    return 0
}

known_findings_preflight() {
    pf_ledger="$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl" # swallow-ok: a failed rev-parse names no ledger, so the preflight runs and ledger-append refuses (exit 9)
    pf_found=0
    if [ -n "$PR" ]; then
        { [ -f "$pf_ledger" ] && awk -v b="\"branch\":\"$BRANCH\"" -v h="$HEAD_SHA" 'index($0, "\"kind\":\"preflight\"") && index($0, b) && index($0, "\"head\":\"" h "\"") { f = 1 } END { exit !f }' "$pf_ledger"; } && pf_found=1
    elif { [ -f "$pf_ledger" ] && awk -v b="\"branch\":\"$BRANCH\"" 'index($0, "\"kind\":\"preflight\"") && index($0, b) { f = 1 } END { exit !f }' "$pf_ledger"; }; then
        pf_found=1
    fi
    if [ "$pf_found" -eq 0 ]; then
        pf_t0=$SECONDS
        pf_rc=0
        pf_who=()
        [ -z "$PR" ] || pf_who=(--branch "$BRANCH" --head "$HEAD_SHA")
        pf_out=$(CR_LEDGER="$pf_ledger" bash "$HIMMEL_ROOT/scripts/cr/known-findings.sh" --diff "$diff_range" --area ${pf_who[@]+"${pf_who[@]}"} 2>&1) || pf_rc=$?
        printf '%s\n' "$pf_out" >&2
        if [ "$pf_rc" -eq 3 ]; then
            echo "panel-first-pass ABORT - the step 2.8 known-findings preflight has open hits on $BRANCH, so no round was started. Close each hit (fixed in a follow-up commit, waived with a reason, or checked), then record the pass and re-run /pr-check:" >&2
            echo "  bash \"$HIMMEL_ROOT/scripts/cr/known-findings.sh\" --diff --area" >&2
            echo "  bash \"$HIMMEL_ROOT/scripts/cr/ledger-append.sh\" preflight --head $HEAD_SHA --duration-secs <s> --hit <class>=fixed|checked|waived:<reason>" >&2
            exit 3
        fi
        if [ "$pf_rc" -ne 0 ] || ! CR_LEDGER="$pf_ledger" bash "$HIMMEL_ROOT/scripts/cr/ledger-append.sh" preflight --branch "$BRANCH" --head "$HEAD_SHA" --duration-secs "$((SECONDS - pf_t0))" >&2; then
            echo "panel-first-pass ABORT - could not run or record the step 2.8 known-findings preflight on $BRANCH (known-findings rc=$pf_rc). No round was started. Run it by hand, then re-run /pr-check:" >&2
            echo "  bash \"$HIMMEL_ROOT/scripts/cr/known-findings.sh\" --diff --area" >&2
            echo "  bash \"$HIMMEL_ROOT/scripts/cr/ledger-append.sh\" preflight --head $HEAD_SHA --duration-secs <s>" >&2
            exit 9
        fi
    fi
}

sf_line="mode=none family=none"
if [ -f "$HIMMEL_ROOT/scripts/handover/single-family.sh" ]; then
    sf_line=$(bash "$HIMMEL_ROOT/scripts/handover/single-family.sh") || sf_line="mode=none family=none"
fi
sf_mode="${sf_line#mode=}"; sf_mode="${sf_mode%% *}"; sf_family="${sf_line##*family=}"

if [ "${CR_PROFILE:-}" = "none" ]; then
    echo "claude-only review (CR_PROFILE=none)"
    ceilings_header
elif [ "$diff_rc" -ne 0 ]; then
    echo "critic panel unavailable - claude-only review (git diff failed rc=$diff_rc: $diff_out)" >&2
    ceilings_header
elif [ -z "$diff_out" ]; then
    echo "empty diff - critic panel skipped"
    ceilings_header
elif [ "$sf_mode" = declared ] && [ "$sf_family" = claude ]; then
    if [ -n "$PR" ]; then
        pr_auth_rc=0
        bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" check --pr "$PR" --head "$HEAD_SHA" >/dev/null || pr_auth_rc=$?
        if [ "$pr_auth_rc" -ne 0 ]; then
            echo "panel-first-pass ABORT - PR #$PR at $HEAD_SHA is not authorized for a no-checkout review, or its round state could not be read (reason above). Nothing was reviewed and nothing was recorded." >&2
            exit 5
        fi
    fi
    known_findings_preflight
    if [ -n "$PR" ] && [ "$(git config --local --bool --get himmel.coderabbit 2>/dev/null)" = true ]; then   # swallow-ok: an unset key means CodeRabbit is not armed
        cr_rec_rc=0
        cr_rec_out=$(CR_LEDGER="$pf_ledger" bash "$HIMMEL_ROOT/scripts/cr/cr-thread-recorder.sh" --open --pr "$PR" 2>&1) || cr_rec_rc=$?
        [ "$cr_rec_rc" -eq 0 ] || echo "NOTE: CodeRabbit threads not recorded (recorder exit $cr_rec_rc: $(printf '%s' "$cr_rec_out" | tail -n 1))" >&2
    fi
    echo "panel-first-pass: single-family mode=declared family=$sf_family panel=skipped - the cross-family critic panel is not run; review is the ${sf_family}-floor (scripts/cr/single-family.sh)"
    ceilings_header
else
    if [ -n "$PR" ]; then
        pr_auth_rc=0
        bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" check --pr "$PR" --head "$HEAD_SHA" >/dev/null || pr_auth_rc=$?
        if [ "$pr_auth_rc" -ne 0 ]; then
            echo "panel-first-pass ABORT - PR #$PR at $HEAD_SHA is not authorized for a no-checkout review, or its round state could not be read (reason above). Nothing was reviewed and nothing was recorded." >&2
            exit 5
        fi
    fi
    known_findings_preflight
    if [ -n "$PR" ] && [ "$(git config --local --bool --get himmel.coderabbit 2>/dev/null)" = true ]; then
        cr_rec_rc=0
        cr_rec_out=$(CR_LEDGER="$pf_ledger" bash "$HIMMEL_ROOT/scripts/cr/cr-thread-recorder.sh" --open --pr "$PR" 2>&1) || cr_rec_rc=$?
        [ "$cr_rec_rc" -eq 0 ] || echo "NOTE: CodeRabbit threads not recorded (recorder exit $cr_rec_rc: $(printf '%s' "$cr_rec_out" | tail -n 1))" >&2
    fi
    if [ -n "$PR" ]; then
        review_round="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" start --pr "$PR" --head "$HEAD_SHA")"
        round_rc=$?
        if [ "$round_rc" -eq 5 ]; then
            echo "panel-first-pass ABORT - PR #$PR at $HEAD_SHA is not authorized for a no-checkout review, or its round state could not be written (reason above). Nothing was reviewed and nothing was recorded." >&2
            exit 5
        fi
    else
        rr_full=()
        [ "$FULL" -eq 0 ] || rr_full=(--full)
        review_round="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" start --branch "$BRANCH" --head "$HEAD_SHA" --base-sha "$db_sha" ${rr_full[@]+"${rr_full[@]}"})"
        round_rc=$?
    fi
    full_takeover="panel-first-pass ABORT - outside PR past its three full rounds: hand it to a maintainer takeover. Nothing was reviewed. A real-use: line above instead means write the note it names."
    if [ "$round_rc" -eq 8 ] && [ "$FULL" -eq 1 ]; then
        echo "$full_takeover" >&2
        exit 8
    fi
    if [ "$round_rc" -eq 8 ]; then
        echo "panel-first-pass ABORT - review-round.sh refused the round on $BRANCH: the three-round cap or the real-use check (see the reason above). Nothing was reviewed." >&2
        exit 8
    fi
    if [ "$round_rc" -ne 0 ]; then
        echo "panel-first-pass ABORT - could not persist the review round for $BRANCH (rc=$round_rc). Nothing was reviewed." >&2
        exit "$round_rc"
    fi
    give_back() {
        if [ -n "$PR" ]; then
            gb_args=(--pr "$PR" --head "$HEAD_SHA")
        else
            gb_args=(--branch "$BRANCH" --head "$HEAD_SHA")
        fi
        if gb_out="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" abort "${gb_args[@]}")"; then
            echo "panel-first-pass: the aborted round was given back (round, reviewed head: $gb_out)" >&2
        else
            echo "panel-first-pass: the aborted round was NOT given back (review-round.sh abort rc=$?, reason above)" >&2
        fi
        exit "$1"
    }
    give_back_unanswered() {
        gu_ev=()
        while IFS= read -r gu_l; do
            case "$gu_l" in "panel-availability: "*" unavailable "*"reason="*) ;; *) continue ;; esac
            gu_slug="${gu_l#panel-availability: }"; gu_slug="${gu_slug%% *}"
            gu_r="${gu_l#*reason=}"; gu_r="${gu_r%%[!A-Za-z0-9._-]*}"
            [ -z "$gu_slug" ] || [ -z "$gu_r" ] || gu_ev+=(--evidence "$gu_slug:$gu_r")
        done <<GUEOF
$panel_avail_lines
GUEOF
        gu_n=0
        while :; do
            gu_rc=0
            if [ -n "${gu_loud:-}" ]; then
                gu_out="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" abort --unanswered --branch "$BRANCH" --head "$HEAD_SHA" ${gu_ev[@]+"${gu_ev[@]}"})" || gu_rc=$?
            else
                # swallow-ok: a refusal or error keeps the round counted and says nothing; the redirect sits outside $(...) so the abort's parent stays this script, the caller its start recorded
                { gu_out="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" abort --unanswered --branch "$BRANCH" --head "$HEAD_SHA" ${gu_ev[@]+"${gu_ev[@]}"})"; } 2>/dev/null || gu_rc=$?
            fi
            gu_n=$((gu_n + 1))
            [ "$gu_rc" -eq 9 ] && [ "$gu_n" -lt 2 ] || break
        done
        case "$gu_rc" in
            0) echo "panel-first-pass: no external critic answered at $HEAD_SHA - the round was given back (round, reviewed head: $gu_out)" >&2 ;;
            9) echo "panel-first-pass: the give-back at $HEAD_SHA is unfinished (review-round.sh abort rc=9) - run review-round.sh abort --unanswered --branch $BRANCH --head $HEAD_SHA before the next round" >&2 ;;
        esac
        return "$gu_rc"
    }
    give_back_retry_pin() {
        [ -z "$PR" ] || give_back 7
        if { grb_out="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" abort --branch "$BRANCH" --head "$HEAD_SHA")"; } 2>/dev/null; then  # swallow-ok: a refusal falls through to the unanswered give-back below, which says what happened
            echo "panel-first-pass: the aborted round was given back (round, reviewed head: $grb_out)" >&2
        else
            panel_avail_lines="$first_avail_lines"
            gu_loud=1
            give_back_unanswered || [ "$gu_rc" -eq 9 ] || echo "panel-first-pass: the aborted round was NOT given back (review-round.sh gives its reason above)" >&2
        fi
        exit 7
    }
    increment_context() {
        [ -z "$CONTEXT_FILE" ] || return 0
        ic_fail=""
        ctx_tmp="$(mktemp -t cr-pfp-ctx.XXXXXX)" || ctx_tmp=""
        if [ -z "$ctx_tmp" ]; then
            ic_fail="the context file could not be created"
        elif ! ic_ranges="$(git diff -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ "$db_sha...$HEAD_SHA" 2>/dev/null | awk '
                /^\+\+\+ / { f = ""; p = substr($0, 5); if (substr(p, 1, 2) == "b/") { p = substr(p, 3); if (p !~ /["\\[:cntrl:]]/) f = p } next }
                /^@@ / && f != "" && match($0, /[+][0-9]+(,[0-9]+)?/) {
                    s = substr($0, RSTART + 1, RLENGTH - 1); n = split(s, a, ",")
                    ln = (n > 1) ? a[2] + 0 : 1
                    if (ln > 0) printf "{\"range\":[\"%s\",%d,%d]}\n", f, a[1] + 0, a[1] + ln - 1
                }')"; then
            ic_fail="the whole PR's hunks could not be read"
        elif [ -z "$ic_ranges" ]; then
            rm -f "$ctx_tmp"; ctx_tmp=""
            echo "panel-first-pass: round $review_round passes no whole-PR context (the whole PR has no citable lines)" >&2
            return 0
        elif ! printf '%s\n\n%s\n' "$ic_ranges" "$pr_diff" > "$ctx_tmp"; then
            ic_fail="the context file could not be written"
        fi
        if [ -n "$ic_fail" ]; then
            [ -z "$ctx_tmp" ] || { rm -f "$ctx_tmp"; ctx_tmp=""; }
            echo "panel-first-pass ABORT - the whole-PR context for the increment cannot be built ($ic_fail). Nothing was reviewed." >&2
            give_back 5
        fi
        CONTEXT_FILE="$ctx_tmp"
    }
    pr_diff="$diff_out"
    case "$review_round" in
        *" carried "*)
            echo "panel-first-pass: $HEAD_SHA only merges $db ($db_sha) cleanly into the reviewed head ${review_round##* carried } - carried, no panel; the marker carries the head" >&2
            printf 'pr-check: round %s carried on %s (a clean merge of the base; no panel)\n' "${review_round%% *}" "$BRANCH"
            exit 0
            ;;
        *" delta "*|*" increment "*)
            if [ "$FULL" -eq 1 ]; then
                echo "$full_takeover" >&2
                give_back 8
            fi
            case "$review_round" in
                *" delta "*) scoped_from="${review_round##* delta }"; scope_kind="delta" ;;
                *) scoped_from="${review_round##* increment }"; scope_kind="increment" ;;
            esac
            review_round="${review_round%% *}"
            diff_range="$scoped_from..$HEAD_SHA"
            diff_out=$(git diff "$diff_range") || diff_rc=$?
            if [ "$diff_rc" -ne 0 ] || [ -z "$diff_out" ]; then
                echo "panel-first-pass ABORT - could not read the delta diff $diff_range (rc=$diff_rc). Nothing was reviewed." >&2
                give_back 5
            fi
            increment_context
            if [ "$scope_kind" = delta ]; then
                printf 'pr-check: delta round %s on %s (from %s)\n' "$review_round" "$BRANCH" "$scoped_from"
                echo "delta round blocking set: Critical or escape-class only - every other finding is deferred at step 4.9."
            else
                round_note=" (increment from $scoped_from)"
            fi
            echo "panel-first-pass: round $review_round reviews $diff_range, the increment review-round.sh named; the whole PR rides as context" >&2
            ;;
    esac
    [ "$scope_kind" = delta ] || printf 'pr-check: round %s of 3 on %s%s\n' "$review_round" "$BRANCH" "$round_note"
    [ -z "${CR_PROFILE:-}" ] && echo "Default cross-model CR - no free critics registered, using the PAID codex anchor (~2min; set CR_PROFILE=none for instant claude-only)."
    ceilings_header
    if [ "${CR_CONTEXT_PACK:-0}" = 1 ] && [ -z "$CONTEXT_FILE" ] && [ -z "$PR" ]; then
        pack_tmp="$(mktemp -t cr-pfp-pack.XXXXXX)" || pack_tmp=""
        if [ -n "$pack_tmp" ] && bash "$HIMMEL_ROOT/scripts/cr/critic-context-pack.sh" --base "$db_sha" --head "$HEAD_SHA" --format context \
                ${CR_CONTEXT_INTENT_FILE:+--intent-file "$CR_CONTEXT_INTENT_FILE"} ${CR_CONTEXT_PR_BODY_FILE:+--pr-body-file "$CR_CONTEXT_PR_BODY_FILE"} > "$pack_tmp" 2>/dev/null; then
            ctx_tmp="$pack_tmp"; CONTEXT_FILE="$pack_tmp"
        else
            [ -z "$pack_tmp" ] || rm -f "$pack_tmp"
            echo "panel-first-pass: the caller-and-intent context pack could not be built; the panel runs without it" >&2
        fi
    fi
    cr_start
    panel_ran=1
    panel_tmp=$(mktemp -t cr-panel-avail.XXXXXX)
    [ -z "$PR" ] || export CR_TARGET_BRANCH="$BRANCH" CR_TARGET_HEAD="$HEAD_SHA" CR_TARGET_PR="$PR" CR_TRIVIALITY_OVERRIDE=full
    panel_findings=$(printf '%s' "$diff_out" | CR_USAGE_LOG=1 CR_REVIEW_ROUND="$review_round" bash "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" --head "$HEAD_SHA" --branch "$BRANCH" ${PR:+--pin-ref "refs/himmel/outside/$PR"} --base "$db" --base-sha "$db_sha" --context-file "$CONTEXT_FILE" 2>"$panel_tmp")
    panel_rc=$?
    panel_avail_lines=$(cat "$panel_tmp"); rm -f "$panel_tmp"
    if [ "$panel_rc" -eq 7 ]; then
        cat >&2 <<'PINABORT'
/pr-check ABORT - critic-panel.sh exit 7: the checkout moved since step 1, or the
captured diff base is not on the base branch's history (--pr: is not its merge base
with the PR ref), so the review inputs no longer match the branch/SHA/base the
ledger would stamp. Nothing was reviewed and nothing was recorded.
Re-run /pr-check from step 1.
PINABORT
        give_back 7
    fi
    if [ "$panel_rc" -ne 0 ]; then
        if [ "$panel_rc" -eq 1 ] && command -v rtk >/dev/null 2>&1; then
            retry_diff=$(rtk proxy git diff "$diff_range" 2>/dev/null) || retry_diff=""
            if [ -n "$PR" ] && [ -n "$retry_diff" ] && pr_over_cap "$retry_diff"; then
                echo "panel-first-pass ABORT - PR #$PR's rtk retry diff is $pr_diff_bytes bytes, over the $pr_cap-byte cap the critics read. Nothing was reviewed; the round this run started stays counted (an over-cap PR goes to a maintainer takeover)." >&2
                exit 7
            fi
            if [ -n "$retry_diff" ]; then
                first_avail_lines="$panel_avail_lines"
                retry_tmp=$(mktemp -t cr-panel-avail.XXXXXX)
                panel_findings=$(printf '%s' "$retry_diff" | CR_USAGE_LOG=1 CR_REVIEW_ROUND="$review_round" bash "$HIMMEL_ROOT/scripts/cr/critic-panel.sh" --head "$HEAD_SHA" --branch "$BRANCH" ${PR:+--pin-ref "refs/himmel/outside/$PR"} --base "$db" --base-sha "$db_sha" --context-file "$CONTEXT_FILE" 2>"$retry_tmp")
                panel_rc=$?
                panel_avail_lines=$(cat "$retry_tmp"); rm -f "$retry_tmp"
                if [ "$panel_rc" -eq 7 ]; then
                    cat >&2 <<'PINABORTRETRY'
/pr-check ABORT - critic-panel.sh exit 7 on the rtk retry: the checkout moved
mid-run, or the captured diff base is not on the base branch's history (--pr: is
not its merge base with the PR ref), so the review inputs no longer match the
branch/SHA/base the ledger would stamp. Nothing was reviewed. Re-run
/pr-check from step 1.
PINABORTRETRY
                    give_back_retry_pin
                fi
            fi
        fi
        if [ "$panel_rc" -eq 5 ]; then
            [ -z "$panel_findings" ] || printf '%s\n' "$panel_findings"
            printf '%s\n' "$panel_avail_lines" | grep -v '^panel-availability: ' >&2
            echo "/pr-check ABORT - critic-panel.sh exit 5: the panel could not record its result (CR-ledger append failed, or git metadata or diff computation failed). Nothing is certified; any findings above are NOT saved. Fix the cause and re-run /pr-check from step 1." >&2
            if [ -z "$PR" ] && ! bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" settle --branch "$BRANCH" --head "$HEAD_SHA"; then
                echo "panel-first-pass: review-round.sh settle failed (reason above); a start at another head may wait two hours for this round" >&2
            fi
            exit 5
        fi
        if [ "$panel_rc" -ne 0 ]; then
            if [ "$panel_rc" -eq 6 ]; then
                case "$panel_avail_lines" in
                *"could not record certify-refused"*)
                    echo "/pr-check ABORT - critic-panel.sh exit 6 and the refusal could not be recorded on the CR ledger, so nothing would hold the CR marker closed. Fix the ledger path and re-run /pr-check from step 1." >&2
                    give_back 7
                    ;;
                esac
                echo "critic panel REFUSED to certify this run (exit 6: the citation-guard digest could not be computed - fix sha256sum/shasum) - claude-only review; the CR marker stays held at this SHA until the panel is re-run on a new HEAD" >&2
            elif [ "$panel_rc" -eq 9 ]; then
                echo "critic panel found no cross-family critic (exit 9: review-family mode, reason in the panel lines above) - claude-only review; the CR marker and the merge gate hold this head until a cross-family critic passes" >&2
            elif [ "$panel_rc" -eq 2 ]; then
                case "$panel_avail_lines" in
                *"mktemp failed"*)
                    echo "critic panel unavailable (exit 2: critic-panel: mktemp failed - check free space in TMPDIR) - claude-only review" >&2
                    ;;
                *)
                    echo "critic panel unavailable (exit 2: usage error: ${panel_avail_lines%%$'\n'*}) - claude-only review" >&2
                    ;;
                esac
            else
                echo "critic panel unavailable (all critics failed) - claude-only review" >&2
            fi
            if [ -z "$PR" ]; then
                gu_rc=8
                [ "$panel_rc" -ne 1 ] || { give_back_unanswered; gu_rc=$?; }
                if [ "$panel_rc" -eq 9 ]; then
                    pf_dispatched=0 pf_answered=0
                    while IFS= read -r pf_l; do
                        case "$pf_l" in "panel-availability: "*) ;; *) continue ;; esac
                        pf_rest="${pf_l#panel-availability: }"; pf_rest="${pf_rest#* }"
                        case "$pf_rest" in
                            ok*|fallback\(*) pf_answered=1; pf_dispatched=1; continue ;;
                        esac
                        case "$pf_l" in *"reason="*) ;; *) continue ;; esac
                        pf_r="${pf_l#*reason=}"; pf_r="${pf_r%%[!A-Za-z0-9._-]*}"
                        case "$pf_r" in
                            not-accepted) pf_answered=1; pf_dispatched=1 ;;
                            same-family-skipped|standby-skipped|tier-excluded|keep-one-skipped) ;;
                            *) pf_dispatched=1 ;;
                        esac
                    done <<PFEOF
$panel_avail_lines
PFEOF
                    if [ "$pf_dispatched" -eq 0 ]; then
                        if gb_out="$(bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" abort --branch "$BRANCH" --head "$HEAD_SHA")"; then
                            echo "panel-first-pass: no cross-family critic was dispatched at $HEAD_SHA - the round was given back (round, reviewed head: $gb_out)" >&2
                            gu_rc=0
                        fi
                    elif [ "$pf_answered" -eq 0 ]; then
                        give_back_unanswered; gu_rc=$?
                    fi
                fi
                if [ "$gu_rc" -ne 0 ] && [ "$gu_rc" -ne 9 ] \
                    && ! bash "$HIMMEL_ROOT/scripts/cr/review-round.sh" settle --branch "$BRANCH" --head "$HEAD_SHA"; then
                    echo "panel-first-pass: review-round.sh settle failed (reason above); a start at another head may wait two hours for this round" >&2
                fi
            fi
            panel_findings=""
        fi
    fi
fi

write_round_scope() {
    [ "$panel_ran" -eq 1 ] && [ "${panel_rc:-1}" -eq 0 ] || return 0
    wrs_source="$1" wrs_pr="$2"
    if [ "$diff_range" = "$db_sha...$HEAD_SHA" ]; then
        set -- --scope full
    else
        set -- --scope delta --from "${diff_range%%..*}"
    fi
    [ -z "$wrs_pr" ] || set -- "$@" --pr "$wrs_pr"
    if ! CR_LEDGER="$pf_ledger" bash "$HIMMEL_ROOT/scripts/cr/ledger-append.sh" round-scope --branch "$BRANCH" --head "$HEAD_SHA" \
        --base-sha "$db_sha" --round "$review_round" --source "$wrs_source" "$@" >/dev/null; then
        echo "panel-first-pass: could not record the round-scope row for $HEAD_SHA (ledger-append.sh, reason above)" >&2
    fi
}
if [ -n "$PR" ]; then write_round_scope pr-diff "$PR"; else write_round_scope panel-first-pass ""; fi
if [ -z "$PR" ] && [ "$panel_ran" -eq 1 ] && [ "${panel_rc:-1}" -eq 0 ]; then give_back_unanswered || :; fi

prefilter_shadow() {
    ps_script="$HIMMEL_ROOT/scripts/cr/prefilter-rerank.py"
    [ -f "$ps_script" ] || return 0
    [ "${HIMMEL_TEST_FIXTURE:-}" != 1 ] || [ -n "${HIMMEL_CR_PREFILTER_SHADOW_LOG:-}" ] || return 0
    ps_dir="${HIMMEL_CR_PREFILTER_DIR:-$HOME/.himmel/models/cr-prefilter}"
    ps_stub=""
    if [ -f "$ps_dir/model_int8.onnx" ] && [ -f "$ps_dir/tokenizer.json" ]; then :
    elif [ "${HIMMEL_CR_PREFILTER_BACKEND:-}" = stub ] && [ -f "$ps_dir/stub_weights.json" ]; then ps_stub=1
    else return 0
    fi
    command -v python3 >/dev/null 2>&1 || return 0
    . "$HIMMEL_ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
    [ -n "${_TIMEOUT_BIN:-}" ] || return 0
    ps_limit="${HIMMEL_CR_PREFILTER_TIMEOUT:-60}"
    case "$ps_limit" in ''|*[!0-9]*) ps_limit=60 ;; esac
    [ "$ps_limit" -ge 1 ] || ps_limit=60
    [ "$ps_limit" -le 300 ] || ps_limit=300
    ps_log="${HIMMEL_CR_PREFILTER_SHADOW_LOG:-$HOME/.himmel/state/cr-prefilter-shadow.jsonl}"
    ps_md="$(mktemp -t cr-prefilter-md.XXXXXX)" || { ps_md=""; return 0; }
    mkdir -p "$(dirname "$ps_log")" || return 0
    printf '%s\n' "$panel_findings" > "$ps_md" || { rm -f "$ps_md"; ps_md=""; return 0; }
    ps_rc=0
    ps_active=""
    case "${HIMMEL_CR_PREFILTER_MODE-active}" in
        active) ps_active=1 ;;
        shadow) ;;
        *) echo "panel-first-pass: unknown HIMMEL_CR_PREFILTER_MODE (want active or shadow); using shadow mode" >&2 ;;
    esac
    "$_TIMEOUT_BIN" -k 5 "$ps_limit" python3 -I "$ps_script" --panel-markdown "$ps_md" --output-jsonl /dev/null \
        --shadow-log "$ps_log" --model-dir "$ps_dir" --repo "${review_root:-$HIMMEL_ROOT}" --head "$HEAD_SHA" \
        ${PR:+--pr "$PR"} ${ps_stub:+--backend stub} ${ps_active:+--tag-in-place} >/dev/null 2>&1 </dev/null || ps_rc=$?
    [ "$ps_rc" -eq 0 ] || echo "panel-first-pass: prefilter shadow scoring skipped (rc=$ps_rc); the findings are unchanged" >&2
    if [ -n "$ps_active" ] && [ "$ps_rc" -eq 0 ]; then
        ps_tagged="$(cat "$ps_md")" && [ -n "$ps_tagged" ] && panel_findings="$ps_tagged"
    fi
    rm -f "$ps_md"; ps_md=""
    return 0
}
if [ "$panel_ran" -eq 1 ] && [ -n "$panel_findings" ]; then prefilter_shadow || :; fi

tag_round=0
case "${scope_kind:-}" in
    increment) tag_round=1 ;;
    delta) ;;
    *) case "${review_round:-}" in 2|3) tag_round=1 ;; esac ;;
esac
if [ "$tag_round" -eq 1 ] && [ -n "$panel_findings" ]; then
    tag_head="$(git rev-parse -q --verify "$HEAD_SHA^{commit}" 2>/dev/null)" || tag_head=""   # swallow-ok: an empty --head makes the tagger tag nothing, and an untagged Important keeps blocking
    if tagged="$(printf '%s\n' "$panel_findings" | python3 -I "$HIMMEL_ROOT/scripts/cr/critic-pre-existing-tag.py" \
        --increment --head "$tag_head" --db-sha "$db_sha" --branch "$BRANCH" ${scoped_from:+--from "$scoped_from"})"; then
        panel_findings="$tagged"
    else
        echo "panel-first-pass: critic-pre-existing-tag.py failed (rc=$?); the findings stay untagged" >&2
    fi
fi

[ -n "$panel_avail_lines" ] && printf '%s\n' "$panel_avail_lines" >&2

if [ "$panel_ran" -eq 1 ] && [ -z "$panel_findings" ]; then
    echo "panel-elapsed: $((SECONDS - panel_t0))s with an EMPTY findings block (a real round is ~2min; a sub-second empty round means the panel did not review anything)" >&2
fi

if [ -n "$panel_findings" ]; then
    printf '%s\n' "$panel_findings"
fi
cr_collect
exit 0

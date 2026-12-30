#!/usr/bin/env bash
# Without ref input, run this hook locally before /pr-check to mint the initial marker.
#
# REDESIGN: this hook used to spawn a print-mode
# claude subprocess to run the multi-agent review inline. That was architecturally
# wrong — nested Claude sessions are unreliable, contend for MCP / rate limits,
# and can hang the outer session that triggered the push.
#
# New design: this hook is a STATUS-CHECK TRIGGER, not an orchestrator.
# - It writes an untracked marker file under .git/cr-pending/<branch>
# - The actual review is run later, from inside the outer Claude session,
#   via the /pr-check slash command (which invokes /pr-review-toolkit:review-pr
#   directly — no nested CLI process).
# - The gate fires at `gh pr create` time via a Claude Code PreToolUse hook
#   (scripts/hooks/check-cr-marker-on-pr-create.sh), which blocks PR creation
#   while a marker exists for the current branch + HEAD.
# - Before a first push, clear-review-marker.sh --pre-push certifies the reviewed local tip.
#
# Bypass:
#   - SKIP_CR=1 git push ...    (env-var skip; logs WARNING)
#   - git push --no-verify ...  (skip all pre-push hooks)
#   - PUSH_FOREIGN_REF_OK=1     (the foreign-ref refusal ONLY —
#                                see refuse_foreign_ref_push; not a CR bypass)
#
# ── CR MARKER IDENTITY CONTRACT (the one model, defined once) ──
# The marker is a pending-review OBLIGATION for a proposed publication:
#   "local commit SHA S was proposed as destination ref R at push endpoint E
#    (known locally by alias N); a review of diff(B...S) in lane L is owed,
#    where B is the immutable SHA of the PUSHED remote's default-branch base
#    at write time."
# File:    $(git rev-parse --git-common-dir)/cr-pending/<destination-branch>
# Payload: "<iso-ts> | <S> | <lane> | <N> | <R> | <E> | <B>"
#   E = the credential-scrubbed URL git actually pushes to (pushurl-resolved,
#       so immune to later alias mutation — remote.<name>.url/pushurl can be
#       repointed after the push). N is kept for display only.
#   B = rev-parse of the diff base ref the lane classification used. The base
#       is the PUSHED remote's default-branch tracking ref — origin's history
#       is the wrong yardstick for any other remote (divergent origin/<remote>
#       histories: content already merged to origin/main diffs empty and would
#       skip the marker for that remote's push).
#
# PRODUCERS resolve (N, R, S, E) ONLY from git's per-push data — never from
# repo config (branch.<name>.remote / upstream: a spawn-* worktree has neither,
# and an explicitly-named `git push origin br` needs no upstream). The same
# datum arrives on a different carrier per invocation shape:
#   raw git hook / pre-push.legacy : N = argv[1]; E = scrub(argv[2]);
#                                    (S, R) = stdin ref lines
#                                    (the COMPLETE multi-ref stream)
#   pre-commit configured hook     : N = $PRE_COMMIT_REMOTE_NAME,
#                                    E = scrub($PRE_COMMIT_REMOTE_URL),
#                                    R = $PRE_COMMIT_REMOTE_BRANCH,
#                                    S = $PRE_COMMIT_TO_REF — FIRST ref only,
#                                    so this shape is a sentinel, not the gate;
#                                    the gate is the pre-push.legacy install
#   manual / legacy fallback       : worktree HEAD; no (N, R, E) binding —
#                                    such a marker cannot be cleared remotely,
#                                    only reminted by a real push
# CONSUMERS resolve identity ONLY from the marker payload:
#   scripts/cr/clear-review-marker.sh  : deletes only when ls-remote(E, R) equals
#                                    the ledger-certified local branch tip —
#                                    the ENDPOINT, never the mutable alias N
#   check-cr-marker-on-pr-create.sh: keyed lookup by destination branch name
#                                    (--head or current branch); presence blocks
# Fail CLOSED whenever any of (N, R, E, B) is unavailable or unrelated.
# Rule: never add another resolution source — extend the marker
# payload and this contract instead.
# MUTUAL EXCLUSION: the marker file has exactly two writers —
# this hook and clear-review-marker.sh — and both hold the branch-scoped lock at
# <git-common-dir>/himmel-cr-marker/<slug>.lock while they touch it. A third
# writer must take it too, or it reopens the race the lock closes.
#
# Note: the prior TTY-check landmine (silent no-op under pre-commit framework)
# is no longer relevant — there's no subprocess to gate on TTY. The whole
# subprocess block is gone.
set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "check-cr-before-push.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

export GIT_NO_REPLACE_OBJECTS=1
export GIT_GRAFT_FILE=/dev/null

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ code-review: cannot source guardrails/lib.sh — refusing the push (fix the guardrail lib or bypass with SKIP_CR=1)" >&2
    exit 2
fi
# shellcheck source=../lib/timeout-bin.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/timeout-bin.sh" ] && . "$SCRIPT_DIR/../lib/timeout-bin.sh"; } 2>/dev/null; then
    _TIMEOUT_BIN=""
fi

db=$(default_branch)
diff_base=""
push_remote_name="${1:-}"
push_remote_url="${2:-}"

refuse_foreign_ref_push() {
    local ref_lines="$1"
    local current head_sha local_ref local_sha remote_ref remote_sha branch

    if [ "${PUSH_FOREIGN_REF_OK:-0}" = "1" ]; then
        return 0
    fi

    current=$(git symbolic-ref --short HEAD 2>/dev/null || true)
    head_sha=$(git rev-parse --verify HEAD 2>/dev/null || true)

    while IFS=' ' read -r local_ref local_sha remote_ref remote_sha; do
        case "$remote_ref" in
            refs/heads/*) branch=${remote_ref#refs/heads/} ;;
            *) continue ;;
        esac
        if [ -n "$local_sha" ] && [ -z "${local_sha//0/}" ]; then
            continue
        fi
        if [ -n "$current" ] && [ -n "$head_sha" ] && [ "$local_sha" = "$head_sha" ]; then
            continue
        fi
        echo "check-cr-before-push: refusing — pre-push gates lint the working tree of '${current:-detached HEAD}' but you are pushing '${branch}' (${local_ref}). Push from the branch's own worktree (git -C <wt> push …) or prefix the push with PUSH_FOREIGN_REF_OK=1 (PUSH_FOREIGN_REF_OK=1 git push …; the pre-push hook inherits it from your shell)." >&2
        return 2
    done <<REF_LINES
$ref_lines
REF_LINES
    return 0
}

# password (`https://ghp_TOKEN@host/repo.git`) — that username IS the
scrub_endpoint() {
    case "$1" in
        ssh://*:*@*|git+ssh://*:*@*)
            printf '%s\n' "$1" | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/?#@]*@#\1#' ;;
        ssh://*@*|git+ssh://*@*)
            printf '%s\n' "$1" ;;
        *://*@*)
            printf '%s\n' "$1" | sed -E 's#^([a-zA-Z][a-zA-Z0-9+.-]*://)[^/?#@]*@#\1#' ;;
        *)
            printf '%s\n' "$1" ;;
    esac
}

canonicalize_endpoint() {
    local ep="$1" before_colon
    case "$ep" in
        *://*|/*) printf '%s\n' "$ep"; return 0 ;;
    esac
    case "$ep" in
        *:*)
            before_colon="${ep%%:*}"
            case "$before_colon" in
                */*) ;;
                *) printf '%s\n' "$ep"; return 0 ;;
            esac
            ;;
    esac
    follow_gitpath "$ep" && return 0
    follow_gitpath "$ep.git" && return 0
    return 1
}

follow_gitpath() {
    local p="$1" abs line gdir
    if abs=$(cd -P "$p" 2>/dev/null && pwd -P) && [ -n "$abs" ]; then # swallow-ok: a failed cd falls through to the gitfile rule, then the next candidate, then fails closed
        printf '%s\n' "$abs"; return 0
    fi
    if [ -f "$p" ]; then
        IFS= read -r line < "$p" || true # swallow-ok: an unreadable file leaves line empty, which matches no gitdir: case and fails closed
        line="${line%$'\r'}"
        case "$line" in
            "gitdir: "?*)
                gdir="${line#gitdir: }"
                case "$gdir" in
                    /*) ;;
                    *) gdir="$(dirname "$p")/$gdir" ;;
                esac
                if abs=$(cd -P "$gdir" 2>/dev/null && pwd -P) && [ -n "$abs" ]; then # swallow-ok: a gitdir that does not resolve falls to the next candidate, then fails closed
                    printf '%s\n' "$abs"; return 0
                fi
                ;;
        esac
    fi
    return 1
}

resolve_diff_base() {
    if [ -n "$diff_base" ]; then
        return 0
    fi

    if [ -n "$push_remote_name" ] && [ "$push_remote_name" != "origin" ]; then
        if [ "$push_remote_name" = "$push_remote_url" ]; then
            local url_hash scratch_ref scrubbed_url
            scrubbed_url=$(scrub_endpoint "$push_remote_url")
            if ! url_hash=$(printf '%s' "$push_remote_url" | git hash-object --stdin 2>/dev/null) || [ -z "$url_hash" ]; then
                echo "→ code-review: cannot hash the push URL '$scrubbed_url' — refusing the push (cannot compute diff for review; bypass with SKIP_CR=1 or git push --no-verify)" >&2
                return 2
            fi
            scratch_ref="refs/cr/${url_hash}/fork-head"
            # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
            if ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} git fetch --no-tags --quiet --no-write-fetch-head "$push_remote_url" "+HEAD:${scratch_ref}" 2>/dev/null; then
                diff_base="$scratch_ref"
                return 0
            fi
            echo "→ code-review: could not fetch the default branch from '$scrubbed_url' — refusing the push (the review diff must use the TARGET's own base, not origin's; the fork may be unreachable — retry, or bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
        if git rev-parse --verify --quiet "refs/remotes/$push_remote_name/$db" >/dev/null; then
            diff_base="refs/remotes/$push_remote_name/$db"
            return 0
        fi
        echo "→ code-review: no tracking ref refs/remotes/$push_remote_name/$db for pushed remote '$push_remote_name' — refusing the push (the review diff must use the TARGET's base, not origin's; run: git fetch $push_remote_name, then retry; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi

    if git rev-parse --verify --quiet "$db" >/dev/null && \
       git rev-parse --verify --quiet "origin/$db" >/dev/null; then
        if git merge-base --is-ancestor "$db" "origin/$db" 2>/dev/null; then
            diff_base="origin/$db"
        else
            diff_base="$db"
        fi
    elif git rev-parse --verify --quiet "$db" >/dev/null; then
        diff_base="$db"
    elif git rev-parse --verify --quiet "origin/$db" >/dev/null; then
        diff_base="origin/$db"
    else
        echo "→ code-review: no '$db' or 'origin/$db' ref — refusing the push (cannot compute diff for review; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
}

classify_lane() {
    local files="$1" non_docs reviewable_docs
    non_docs=$(echo "$files" | grep -Ev '\.(md|txt)$|^docs/|^handovers/' || true)
    if [ -n "$non_docs" ]; then
        echo full
        return
    fi
    reviewable_docs=$(echo "$files" | grep -Ev '^handovers/' | grep -E '\.(md|txt)$|^docs/' || true)
    if [ -z "$reviewable_docs" ]; then
        echo skip
    else
        echo docs-audit
    fi
}

lane_strength() {
    case "$1" in
        full) echo 2 ;;
        docs-audit) echo 1 ;;
        *) echo 0 ;;
    esac
}

verify_sha_is_reviewed() {
    local local_sha="$1"
    local empty_diff="${2:-0}"
    local local_lane="${3:-skip}"
    local push_tip="${4:-$local_sha}"
    local fetch_rc=0
    local scratch_ref="refs/cr/verify-base/${db}"
    local fetch_source="origin"
    local authority_desc="origin, independent of the push destination"
    local dual_scratch_ref="" dual_source="" dual_desc=""
    local diff_desc
    if [ "$empty_diff" = "1" ]; then
        diff_desc="diff vs ${diff_base} was empty"
    else
        diff_desc="diff vs ${diff_base} (${local_sha:0:8}) classified as a weak lane"
    fi
    if [ -z "$push_remote_name" ] || [ "$push_remote_name" = "origin" ]; then
        fetch_source="${push_remote_url:-origin}"
        authority_desc="the actual push destination"
        if [ "$fetch_source" != "origin" ]; then
            dual_scratch_ref="refs/cr/verify-base-origin/${db}"
            dual_source="origin"
            dual_desc="origin's own fetch URL"
        fi
    fi
    local scrubbed_source
    scrubbed_source=$(scrub_endpoint "$fetch_source")

    # shellcheck disable=SC2086  # intentional word-split: absent -> no extra token
    ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} git fetch --quiet --no-tags --no-write-fetch-head "$fetch_source" "+refs/heads/${db}:${scratch_ref}" 2>/dev/null || fetch_rc=$?
    if [ "$fetch_rc" -ne 0 ]; then
        echo "→ code-review: ${diff_desc}, but re-verifying against a FRESH fetch of ${scrubbed_source}'s ${db} failed (unreachable?) — refusing the push rather than trusting an unverifiable result (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    if ! git merge-base --is-ancestor "$local_sha" "$scratch_ref" 2>/dev/null; then
        echo "→ code-review: ${diff_desc}, but ${local_sha:0:8} is NOT reachable from ${scrubbed_source}'s ${db} (freshly fetched from ${authority_desc}) — refusing the push (the chosen base can be pusher-controlled — a fork's own default branch, a local tracking ref never re-fetched, or the diff base itself — so only an independent, unrewritable history proves this content was already reviewed; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    local range_changed range_lane
    if ! range_changed=$(git diff --name-only "${scratch_ref}...${push_tip}" 2>/dev/null); then
        echo "→ code-review: ${diff_desc}, but cannot compute the range from ${scrubbed_source}'s ${db} (freshly fetched from ${authority_desc}) to ${push_tip:0:8} (no merge base / git error) — refusing the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    range_lane=$(classify_lane "$range_changed")
    if [ "$(lane_strength "$range_lane")" -gt "$(lane_strength "$local_lane")" ]; then
        echo "→ code-review: ${diff_desc} as '${local_lane}', but the range from ${scrubbed_source}'s ${db} (freshly fetched from ${authority_desc}) to ${push_tip:0:8} classifies as '${range_lane}' — your base is stale — fetch origin and retry (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    if [ -n "$dual_scratch_ref" ]; then
        fetch_rc=0
        ${_TIMEOUT_BIN:+$_TIMEOUT_BIN 20} git fetch --quiet --no-tags --no-write-fetch-head "$dual_source" "+refs/heads/${db}:${dual_scratch_ref}" 2>/dev/null || fetch_rc=$?
        if [ "$fetch_rc" -ne 0 ]; then
            echo "→ code-review: ${diff_desc} and ${scrubbed_source} confirmed it, but a FRESH fetch of ${dual_desc}'s ${db} failed (unreachable?) — refusing the push rather than trusting a single, possibly-repointed authority (bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
        if ! git merge-base --is-ancestor "$local_sha" "$dual_scratch_ref" 2>/dev/null; then
            echo "→ code-review: ${diff_desc} and ${scrubbed_source} confirmed it, but ${local_sha:0:8} is NOT reachable from ${dual_desc}'s ${db} — refusing the push (this push's argv destination and its remote.origin.url disagree about whether the content is already reviewed; a pushurl/pushInsteadOf rewrite to a fork is exactly this shape, so neither authority alone is trusted; bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
        if ! range_changed=$(git diff --name-only "${dual_scratch_ref}...${push_tip}" 2>/dev/null); then
            echo "→ code-review: ${diff_desc} and ${scrubbed_source} confirmed it, but cannot compute the range from ${dual_desc}'s ${db} to ${push_tip:0:8} (no merge base / git error) — refusing the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
        range_lane=$(classify_lane "$range_changed")
        if [ "$(lane_strength "$range_lane")" -gt "$(lane_strength "$local_lane")" ]; then
            echo "→ code-review: ${diff_desc} as '${local_lane}', but the range from ${dual_desc}'s ${db} to ${push_tip:0:8} classifies as '${range_lane}' — your base is stale — fetch origin and retry (bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
    fi
    return 0
}

fast_local_gate_unknown() {
    local reason="$1" source="$2" head="$3" path="${HIMMEL_FAST_LOCAL_TELEMETRY:-}" host
    if [ "$reason" = phase-unknown ]; then
        printf '→ code-review: FAST-LOCAL WARN %s\n' "$reason" >&2
    else
        printf '→ code-review: FAST-LOCAL WARN phase-unknown (%s)\n' "$reason" >&2
    fi
    if [ -z "$path" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-0}" != 1 ] || return 0
        path="$HOME/.himmel/state/fast-local-gate.jsonl"
    fi
    [ ! -L "$path" ] && mkdir -p "$(dirname "$path")" || return 0
    host=$(hostname) || host=unknown
    jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "${host:-unknown}" --arg gate_source "$source" --arg head "$head" --arg invalid_reason "$reason" \
      '{v:1,ts:$ts,host:$host,source:"check-cr-before-push",kind:"fast-local-gate",caller:"prepush",phase:"unknown",gate_source:$gate_source,lister_mismatch:0,head:$head,verdict:"error",fails:0,base_differs:0,deferred:0,invalid_reason:$invalid_reason}' >> "$path" || return 0
}

fast_local_prepush_gate() {
    local default_branch="$1" db_sha="$2" local_sha="$3" output="" rc=0 source phase verdict
    [ -n "$db_sha" ] || { fast_local_gate_unknown phase-unknown none "$local_sha"; return 0; }
    git cat-file -e "$db_sha:scripts/ci/suite-durations.tsv" 2>/dev/null || return 0
    if ! git rev-parse --verify -q "refs/remotes/origin/$default_branch^{commit}" >/dev/null ||
       ! git merge-base --is-ancestor "$db_sha" "refs/remotes/origin/$default_branch"; then
        fast_local_gate_unknown untrusted-base-ref none "$local_sha"; return 0
    fi
    case "${HIMMEL_REPO:-}" in
        /*|[A-Za-z]:[\\/]*)
            source=anchor
            output=$(bash "$HIMMEL_REPO/scripts/cr/impacted-suites.sh" --fast-local-gate "$db_sha..$local_sha" --gate-source "$source" 2>/dev/null) || rc=$? ;;
        *)
            source=archive-fallback
            output=$(
                umask 077
                mkdir -p "$HOME/himmel_tmp" || exit 2
                [ -r "$SCRIPT_DIR/../lib/prim.sh" ] && . "$SCRIPT_DIR/../lib/prim.sh" || exit 2
                scratch=$(TMPDIR="$HOME/himmel_tmp" tmpdir) || exit 2
                trap 'rm -rf -- "$scratch"' EXIT
                git archive "$db_sha" -- scripts/cr/impacted-suites.sh scripts/cr/anchor-handoff.sh scripts/lib/review-default-base.sh scripts/ci/tree-invariant-suites.txt | tar -x -C "$scratch" || exit 2
                bash "$scratch/scripts/cr/impacted-suites.sh" --fast-local-gate "$db_sha..$local_sha" --gate-source "$source" 2>/dev/null
            ) || rc=$? ;;
    esac
    phase=$(printf '%s\n' "$output" | sed -n '1p')
    verdict=$(printf '%s\n' "$output" | sed -n '2p')
    case "$phase" in 'phase shadow'|'phase enforce') ;; *) fast_local_gate_unknown phase-unknown "$source" "$local_sha"; return 0 ;; esac
    if [ "$verdict" = 'verdict error lister-copy-skew' ] || { [ "$verdict" = 'verdict ok' ] && [ "$rc" -eq 0 ]; }; then
        printf '%s\n' "$output" | sed -n '3,$p' >&2
        return 0
    fi
    printf '%s\n' "$output" | sed -n '3,$p' >&2
    if [ "$phase" = 'phase shadow' ]; then
        printf '→ code-review: FAST-LOCAL WARN (%s)\n' "${verdict:-error}" >&2
        return 0
    fi
    printf '→ code-review: FAST-LOCAL REFUSED (%s)\n' "${verdict:-error}" >&2
    return 2
}

write_marker_for_branch() {
    local branch="$1"
    local local_sha="$2"
    local remote_ref="${3:-}"
    local prior_sha="${4:-}"
    local changed audit_kind
    local git_dir marker_path short_sha now_ts
    local endpoint="" base_sha=""
    local lock_lib lock_wait lock_rc=0 write_rc=0 lock_owner release_rc=0
    local prev_marker marker_line rollback_claim marker_remote

    if [ -z "$branch" ] || [ "$branch" = "$db" ]; then
        return 0
    fi

    if [ "${SKIP_CR:-0}" = "1" ]; then
        echo "→ code-review: SKIP_CR=1 set — skipping marker write (WARNING: review locally with /pr-check before opening PR)" >&2
        exit 0
    fi

    if [ -z "$remote_ref" ]; then
        local mint_remote="" mint_url="" mint_sha
        if [ -n "$push_remote_name" ] && [ -n "$push_remote_url" ]; then
            mint_remote="$push_remote_name"
            mint_url="$push_remote_url"
        else
            mint_remote=$(git config --get "branch.${branch}.remote" 2>/dev/null || true)
            if [ -n "$mint_remote" ]; then
                mint_url=$(git remote get-url --push "$mint_remote" 2>/dev/null || git config --get "remote.${mint_remote}.url" 2>/dev/null || true)
            fi
        fi
        if [ -n "$mint_remote" ] && [ -n "$mint_url" ] && \
           [ -z "$(git config --get "remote.${mint_remote}.push" 2>/dev/null || true)" ]; then
            mint_sha=$(git rev-parse --verify --quiet "refs/remotes/${mint_remote}/${branch}" 2>/dev/null || true)
            if [ -n "$mint_sha" ] && [ "$mint_sha" = "$local_sha" ]; then
                remote_ref="refs/heads/$branch"
                push_remote_name="$mint_remote"
                push_remote_url="$mint_url"
                echo "→ code-review: up-to-date push detected for '${branch}' (no ref-update data on stdin) — reminted the marker binding from the ${mint_remote} tracking ref instead of leaving it unbound." >&2
            fi
        fi
        if [ -z "$remote_ref" ]; then
            git_dir=$(git rev-parse --git-common-dir)
            marker_path="${git_dir}/cr-pending/${branch}"
            if [ -f "$marker_path" ]; then
                local existing_remote existing_ref existing_endpoint
                existing_remote=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$4); print $4; exit}' "$marker_path" 2>/dev/null || true)
                existing_ref=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$5); print $5; exit}' "$marker_path" 2>/dev/null || true)
                existing_endpoint=$(awk -F' [|] ' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6; exit}' "$marker_path" 2>/dev/null || true)
                if [ -n "$existing_remote" ] && [ "$existing_ref" = "refs/heads/$branch" ] && [ -n "$existing_endpoint" ]; then
                    echo "→ code-review: keeping the existing BOUND review-owed marker for '${branch}' — this invocation carried no ref-update data and could not re-derive the remote binding, so it will NOT downgrade the marker to unbound. If HEAD has genuinely moved unreviewed, push it for real (even an empty commit) to remint the marker." >&2
                    return 0
                fi
            fi
        fi
    fi

    if [ -n "$remote_ref" ]; then
        if [ -z "$push_remote_name" ]; then
            echo "→ code-review: pushed ref '$remote_ref' has no remote identity — refusing the push (cannot bind the review-owed marker to the future PR head)" >&2
            return 2
        fi
        if [ -z "$push_remote_url" ]; then
            echo "→ code-review: pushed ref '$remote_ref' has no push endpoint URL — refusing the push (the marker must pin the exact endpoint so clearance cannot be satisfied through a mutated remote alias)" >&2
            return 2
        fi
        endpoint=$(scrub_endpoint "$push_remote_url")
        pre_canon_endpoint="$endpoint"
        if ! endpoint=$(canonicalize_endpoint "$endpoint"); then
            echo "→ code-review: cannot canonicalize push endpoint '$pre_canon_endpoint' to an absolute path/URL — refusing the push (a relative endpoint stored in the marker would resolve against an unrelated cwd when later read back; bypass with SKIP_CR=1 or git push --no-verify)" >&2
            return 2
        fi
        case "${push_remote_name}${remote_ref}${endpoint}" in
            *'|'*|*$'\n'*)
                echo "→ code-review: remote identity/ref/endpoint contains an unsupported marker delimiter — refusing the push" >&2
                return 2
                ;;
        esac
    fi

    resolve_diff_base || return 2

    if ! base_sha=$(git rev-parse --verify "${diff_base}^{commit}" 2>/dev/null); then
        echo "→ code-review: cannot resolve diff base '${diff_base}' to a commit SHA — refusing the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi

    local skew_behind skew_ahead
    if skew_behind=$(git rev-list --count "${local_sha}..${base_sha}" 2>/dev/null) && [ "$skew_behind" -gt 0 ]; then
        echo "→ code-review: WARNING ${branch} is ${skew_behind} commits behind ${diff_base} — to catch up: git merge ${diff_base}" >&2
    fi
    if git rev-parse --verify --quiet "$db" >/dev/null && git rev-parse --verify --quiet "origin/$db" >/dev/null && \
       skew_ahead=$(git rev-list --count "origin/${db}..${db}" 2>/dev/null) && [ "$skew_ahead" -gt 0 ]; then
        echo "→ code-review: WARNING local ${db} is ${skew_ahead} commits ahead of origin/${db} — review diffs may carry landed work as noise (git fetch origin, or push ${db})" >&2
    fi

    if ! changed=$(git diff --name-only "${base_sha}...${local_sha}" 2>/dev/null); then
        echo "→ code-review: cannot compute diff vs ${diff_base} (${base_sha:0:8}) for ${branch} (no merge base / git error) — refusing the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    if [ -z "$changed" ]; then
        verify_sha_is_reviewed "$local_sha" 1 || return $?
        echo "→ code-review: no diff vs ${diff_base} for ${branch} — skipping" >&2
        return 0
    fi
    audit_kind=$(classify_lane "$changed")

    if [ "$audit_kind" != "full" ]; then
        verify_sha_is_reviewed "$base_sha" 0 "$audit_kind" "$local_sha" || return $?
    fi
    if [ "$audit_kind" = "skip" ]; then
        echo "→ code-review: handover-state-only change — skipping marker write" >&2
        return 0
    fi

    if [ "$audit_kind" = full ]; then
        local active_rc=0 lib="$SCRIPT_DIR/../lib/pr-head-reviewed.sh"
        # shellcheck disable=SC1090,SC1091
        if ! { [ -r "$lib" ] && . "$lib"; }; then echo "Missing review gate $lib" >&2; return 2; fi
        pr_prepublish_active "$PWD" >/dev/null || active_rc=$?
        if [ "$active_rc" != 3 ]; then
            if [ "$active_rc" = 0 ] && pr_head_certified "$PWD" "$branch" "$local_sha"; then
                echo "certified $branch at $local_sha" >&2
                return 0
            fi
            # shellcheck disable=SC2016
            echo 'run: bash "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" check --title-file <title> --body-file <body> (emergency: SKIP_CR=1 git push)' >&2
            return 2
        fi
    fi
    fast_local_prepush_gate "$db" "$base_sha" "$local_sha" || return $?
    git_dir=$(git rev-parse --git-common-dir)
    marker_path="${git_dir}/cr-pending/${branch}"
    if [ "$push_remote_name" = origin ] && [ -n "$prior_sha" ] && [ -z "${prior_sha//0/}" ] &&
       [ "${#prior_sha}" -eq "${#local_sha}" ] && [ ! -e "$marker_path" ] &&
       [ "$push_remote_url" = "$(git remote get-url origin)" ] &&
       [ -f "$git_dir/cr-critic-scores.jsonl" ] &&
       grep -Fiq "${local_sha:0:7}" "$git_dir/cr-critic-scores.jsonl" &&
       bash "$SCRIPT_DIR/../cr/clear-review-marker.sh" --pre-push --tip "$local_sha" "$branch"; then
        echo "→ code-review: first push of ledger-certified $branch at ${local_sha:0:8}." >&2
        return 0
    fi
    mkdir -p "$(dirname "${marker_path}")"
    short_sha=$(git rev-parse --short "$local_sha")
    now_ts=$(date -Iseconds)

    lock_lib="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
    if [ ! -f "$lock_lib" ]; then
        echo "→ code-review: branch-lock library missing at ${lock_lib} — refusing the push (the review-owed marker cannot be written without mutual exclusion against a concurrent clear; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    _lock_wait_env="${REVIEW_MARKER_LOCK_WAIT_SECONDS:-}"
    case "$_lock_wait_env" in
        ''|*[!0-9]*) lock_wait=30 ;;
        *) lock_wait="$_lock_wait_env" ;;
    esac
    SHARED_BRANCH_LOCK_NS=himmel-cr-marker SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
        bash "$lock_lib" acquire-wait "." "$branch" "check-cr-before-push" "$lock_wait" 300 || lock_rc=$?
    if [ "$lock_rc" -ne 0 ]; then
        echo "→ code-review: another writer holds the review-owed marker lock for '${branch}' (waited ${lock_wait}s, lock rc=${lock_rc}) — refusing the push. /pr-check is clearing this branch's marker right now; let it finish, then push again (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    lock_owner=$(SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$lock_lib" status "." "$branch" 2>/dev/null || true)
    if [ -z "$lock_owner" ]; then
        echo "→ code-review: the review-owed marker lock for '${branch}' was acquired but its holder record is EMPTY (zero-byte or unreadable owner.json) — refusing the push, because this write cannot be proven mutually excluded against /pr-check's marker clear. Nothing was written. The lock is left in place; if nothing else is running, clear it with: SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash scripts/lib/shared-branch-lock.sh release . '${branch}' (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    prev_marker=$(cat "${marker_path}" 2>/dev/null || true)
    marker_remote="$push_remote_name"
    if [ "$push_remote_name" = "$push_remote_url" ]; then
        marker_remote=$(scrub_endpoint "$push_remote_name")
    fi
    marker_line=$(printf '%s | %s | %s | %s | %s | %s | %s\n' "${now_ts}" "${local_sha}" "${audit_kind}" "${marker_remote}" "${remote_ref}" "${endpoint}" "${base_sha}")
    printf '%s\n' "${marker_line}" > "${marker_path}" || write_rc=$?
    release_rc=0
    SHARED_BRANCH_LOCK_NS=himmel-cr-marker bash "$lock_lib" \
        release-if-owner "." "$branch" "${lock_owner:-?}" >&2 || release_rc=$?
    if [ "$release_rc" -eq 3 ]; then
        if [ -n "${prev_marker}" ]; then
            rollback_claim="${marker_path}.rollback.$$"
            rm -f "${rollback_claim}"
            if mv "${marker_path}" "${rollback_claim}" 2>/dev/null; then
                if [ "$(cat "${rollback_claim}" 2>/dev/null || true)" = "${marker_line}" ]; then
                    printf '%s\n' "${prev_marker}" > "${rollback_claim}" || true
                fi
                if ! ln "${rollback_claim}" "${marker_path}" 2>/dev/null; then
                    ( set -C; cat "${rollback_claim}" > "${marker_path}" ) 2>/dev/null || true
                fi
                if [ -e "${marker_path}" ]; then
                    rm -f "${rollback_claim}"
                elif ! mv "${rollback_claim}" "${marker_path}" 2>/dev/null; then
                    echo "→ code-review: WARNING: could not restore the previous review-owed marker for '${branch}' — it is still on disk at ${rollback_claim}, but ${marker_path} is EMPTY, so \`gh pr create\` is UNGATED for this branch until you move it back" >&2
                fi
            fi
        fi
        echo "→ code-review: the review-owed marker lock for '${branch}' changed hands (or its holder record became unreadable) while this push was writing the marker — refusing the push, because the write was not mutually excluded against /pr-check's marker clear. Re-run the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    if [ "$release_rc" -ne 0 ]; then
        echo "→ code-review: WARNING: could not release the review-owed marker lock for '${branch}' — the next writer reclaims it after the TTL" >&2
    fi
    if [ "$write_rc" -ne 0 ]; then
        echo "→ code-review: failed to write the review-owed marker at ${marker_path} (rc=${write_rc}) — refusing the push" >&2
        return 2
    fi

    if [ "$audit_kind" = "docs-audit" ]; then
        echo "→ code-review: docs-audit marker written for ${branch} (HEAD=${short_sha}). Run /pr-check (docs-audit lane: one code-reviewer with the docs charter) before opening the PR — docs are never zero-CR." >&2
    else
        echo "→ code-review: marker written for ${branch} (HEAD=${short_sha}). Run /pr-review-toolkit:review-pr (or /pr-check) in your Claude session before opening the PR." >&2
    fi
}

is_backup_branch() {
    [[ "$1" =~ ^claude/backup-[0-9]+-[A-Za-z0-9._+-]+$ ]]
}

certify_pushed_ref() {
    local remote_ref="$1"
    local local_sha="$2"
    local branch destination_sha

    case "$remote_ref" in
        refs/heads/*) branch=${remote_ref#refs/heads/} ;;
        *) return 0 ;;
    esac

    if [ -n "$local_sha" ] && [ -z "${local_sha//0/}" ]; then
        return 0
    fi

    if [ "$branch" = "$db" ]; then
        return 0
    fi

    if is_backup_branch "$branch"; then
        echo "→ code-review: ${branch} is a worktree backup ref (never a PR) — no review-owed marker" >&2
        return 0
    fi

    if [ "${SKIP_CR:-0}" = "1" ]; then
        echo "→ code-review: SKIP_CR=1 set — skipping marker write (WARNING: review locally with /pr-check before opening PR)" >&2
        exit 0
    fi

    destination_sha=$(git rev-parse --verify "refs/heads/$branch" 2>/dev/null || true)
    if [ -z "$destination_sha" ]; then
        echo "→ code-review: pushed destination '$branch' has no matching local branch — refusing the push (push the same-named local branch so CR evidence can bind to it; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi
    if [ "$destination_sha" != "$local_sha" ]; then
        echo "→ code-review: pushed destination '$branch' resolves locally to ${destination_sha:0:8}, not pushed SHA ${local_sha:0:8} — refusing the push (review-owed markers cannot safely certify a divergent renamed refspec; bypass with SKIP_CR=1 or git push --no-verify)" >&2
        return 2
    fi

    write_marker_for_branch "$branch" "$local_sha" "$remote_ref" "${3:-}" || return $?
    return 0
}

saw_pushed_ref=0
push_ref_lines=""
if [ ! -t 0 ]; then
    push_ref_lines=$(cat)
fi

refuse_foreign_ref_push "$push_ref_lines" || exit $?

if [ -n "$push_ref_lines" ]; then
    while IFS=' ' read -r local_ref local_sha remote_ref remote_sha; do
        if [ -z "${local_ref}${local_sha}${remote_ref}${remote_sha}" ]; then
            continue
        fi
        saw_pushed_ref=1
        certify_pushed_ref "$remote_ref" "$local_sha" "$remote_sha" || exit $?
    done <<REF_LINES
$push_ref_lines
REF_LINES
fi

if [ "$saw_pushed_ref" -eq 1 ]; then
    exit 0
fi

if [ -n "${PRE_COMMIT_REMOTE_BRANCH:-}" ]; then
    pc_remote_ref="$PRE_COMMIT_REMOTE_BRANCH"
    if [ -z "$push_remote_name" ]; then
        push_remote_name="${PRE_COMMIT_REMOTE_NAME:-}"
    fi
    if [ -z "$push_remote_url" ]; then
        push_remote_url="${PRE_COMMIT_REMOTE_URL:-}"
    fi
    pc_local_sha="${PRE_COMMIT_TO_REF:-}"
    if [ -z "$pc_local_sha" ] && [ -n "${PRE_COMMIT_LOCAL_BRANCH:-}" ]; then
        pc_local_sha=$(git rev-parse --verify "$PRE_COMMIT_LOCAL_BRANCH" 2>/dev/null || true)
    fi
    if [ -z "$pc_local_sha" ]; then
        echo "→ code-review: pre-commit reported a push to ${pc_remote_ref} but no pushed SHA is available (PRE_COMMIT_TO_REF unset and PRE_COMMIT_LOCAL_BRANCH unresolvable) — refusing the push (bypass with SKIP_CR=1 or git push --no-verify)" >&2
        exit 2
    fi

    legacy_git_dir=$(git rev-parse --git-common-dir 2>/dev/null || true)
    legacy_hook="${legacy_git_dir:+$legacy_git_dir/hooks/pre-push.legacy}"
    if [ -n "$legacy_hook" ] && [ -x "$legacy_hook" ] && grep -Fq '# himmel-cr-ref-stream-v1' "$legacy_hook"; then
        echo "→ code-review: complete pushed-ref stream certified by the Himmel pre-push.legacy hook (pre-commit first ref: ${pc_remote_ref})." >&2
        exit 0
    fi

    retry_hint="the Himmel pre-push.legacy ref-stream hook was just installed — retry the push and it will pass this gate"
    if ! bash "$SCRIPT_DIR/install-cr-pre-push-legacy.sh" >&2; then
        retry_hint="automatic install failed (see above) — run scripts/hooks/install-cr-pre-push-legacy.sh (or scripts/setup.sh), then retry"
    fi
    certify_pushed_ref "$pc_remote_ref" "$pc_local_sha" || exit $?
    echo "→ code-review: pre-commit exposes only the first pushed ref (${pc_remote_ref}), so this push's complete ref stream cannot be certified — refusing after certifying that first ref. ${retry_hint}; bypass with SKIP_CR=1 or git push --no-verify." >&2
    exit 2
fi

rc=0
branch=$(_branch) || rc=$?
if [ "$rc" -eq 2 ]; then
    echo "→ code-review: cannot resolve current branch (lib.sh::_branch rc=2) — refusing the push (fix the repo state or bypass with SKIP_CR=1)" >&2
    exit 2
fi
if [ -z "$branch" ] || is_on_main; then
    exit 0
fi
if is_backup_branch "$branch"; then
    exit 0
fi
head_sha=$(git rev-parse HEAD)
write_marker_for_branch "$branch" "$head_sha" || exit $?
exit 0

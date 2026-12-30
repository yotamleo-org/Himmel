#!/usr/bin/env bash
# himmel-doctor.sh — diagnose common himmel-harness health problems, print a
# severity-grouped report with remediation, and (on request) file ONE
# consolidated GitHub issue. Read-only except `--fix` (heals C1-guardrail wiring).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
common="$(git -C "$SELF_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
STATION_ROOT=""
[ -n "$common" ] && STATION_ROOT="$(cd "$(dirname "$common")" 2>/dev/null && pwd)"
[ -n "$STATION_ROOT" ] && [ -f "$STATION_ROOT/scripts/himmel-doctor.sh" ] || STATION_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$STATION_ROOT" ] && [ -f "$STATION_ROOT/scripts/himmel-doctor.sh" ] || STATION_ROOT="${HIMMEL_REPO:-$(cd "$SELF_DIR/.." && pwd)}"
ROOT_OVERRIDE="${HIMMEL_DOCTOR_ROOT:-}"
prev_arg=""
for arg in "$@"; do [ "$prev_arg" = --root ] && ROOT_OVERRIDE="$arg"; prev_arg="$arg"; done
REPO_ROOT="$STATION_ROOT"
[ -n "$ROOT_OVERRIDE" ] && REPO_ROOT="$(cd "$ROOT_OVERRIDE" 2>/dev/null && pwd || printf '%s' "$ROOT_OVERRIDE")"
TELEGRAM_OLD_KEYS="TELEGRAM_GROUP_CHAT_ID TELEGRAM_ALERTS_CHAT_ID TELEGRAM_STATUS_CHAT_ID"
# shellcheck source=/dev/null
. "$REPO_ROOT/scripts/lib/resolve-node.sh"
# shellcheck source=lib/cadence-format.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/cadence-format.sh"
# shellcheck source=lib/state-health.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/state-health.sh"
# shellcheck source=lib/runtime-preflight.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/runtime-preflight.sh"
# shellcheck source=lib/observability-registry.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/observability-registry.sh"
# shellcheck source=lib/doctor-luna-checks.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/doctor-luna-checks.sh"
check_c134_luna_heartbeats() { luna_check_heartbeats; }
check_c135_luna_clip_relevance() { luna_check_clip_relevance; }
check_c136_luna_enrichment_sla() { luna_check_enrichment_sla; }
check_c137_luna_qmd_freshness() { luna_check_qmd_freshness; }
check_c138_himmel_index_freshness() { luna_check_index_freshness; }
# shellcheck source=lib/doctor-cgroup-checks.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/doctor-cgroup-checks.sh"
check_c144_cgroup_thrash_and_semaphore() { cgroup_check_thrash_and_semaphore; }
# shellcheck source=lib/doctor-history-checks.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/doctor-history-checks.sh"
check_c149_history_copy_schedule() { history_check_copy_schedule; }
# shellcheck source=lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/load-dotenv.sh"
# shellcheck source=lib/handover-path.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/handover-path.sh"
# shellcheck source=lib/claude-version.sh
# shellcheck disable=SC1091
if [ -f "$REPO_ROOT/scripts/lib/claude-version.sh" ]; then
    . "$REPO_ROOT/scripts/lib/claude-version.sh"
else
    . "$SELF_DIR/lib/claude-version.sh"
fi

CLAUDE_DIR_R="${CLAUDE_DIR:-${HOME:-}/.claude}"
SETTINGS="$CLAUDE_DIR_R/settings.json"
REGISTRY="$CLAUDE_DIR_R/handover/registry.json"

for _tool in claude codex; do
    command -v "$_tool" >/dev/null 2>&1 && continue
    for _dir in "${HOME:-}/.local/bin" "${HOME:-}/.npm-global/bin" /opt/homebrew/bin; do
        if [ -x "$_dir/$_tool" ]; then PATH="$PATH:$_dir"; break; fi
    done
done

usage() {
    cat <<'USAGE'
himmel-doctor.sh — diagnose common himmel-harness health problems, print a
severity-grouped report with remediation, and (on request) file ONE
consolidated GitHub issue. Read-only except `--fix` (heals C1-guardrail wiring).

  bash himmel-doctor.sh [--fix] [--file-issue] [--repo owner/name] [--no-color] [--json] [--root <path>]
                        [--only C<n>[,C<n>...]]

Exit 0 unless a FAIL finding is present (then 1) — so `--fix` re-checks are
scriptable. WARN/INFO never fail the exit. See the /himmel-doctor command md.
--json: stdout carries ONLY one {sev,id,msg,remedy} object per
finding (one per emit() call, OK rows included); every other line goes to
stderr. Same checks, same exit code. Needs jq.
--only: run just the named checks (C29, or c29,C40), in-process
and serially. A subset run never publishes the statusline counts. A full run
runs the slow delegating checks (HEAVY_IDS below) in parallel, each bounded by
HIMMEL_DOCTOR_HEAVY_TIMEOUT seconds (default 35) and reporting its own TIMEOUT
row; HIMMEL_DOCTOR_PARALLEL=0 runs them in-process, unbounded, as before.
USAGE
}

DO_FIX=0; DO_FILE=0; DO_JSON=0; REPO_FLAG=""; USE_COLOR=1; ONLY=""
[ -t 1 ] || USE_COLOR=0
while [ $# -gt 0 ]; do
    case "$1" in
        --fix) DO_FIX=1 ;;
        --json) DO_JSON=1 ;;
        --file-issue) DO_FILE=1 ;;
        --repo) shift; REPO_FLAG="${1:-}" ;;
        --only) [ -n "${2:-}" ] || { echo "himmel-doctor: --only needs a check id (C29 or C29,C40)" >&2; exit 2; }
                ONLY=",$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]' | tr -d ' '),"; shift
                case "$ONLY" in *[!C0-9,]*|*,,*) echo "himmel-doctor: --only takes check ids like C29 or C29,C40, got '$ONLY'" >&2; exit 2 ;; esac
                for _id in $(printf '%s' "$ONLY" | tr ',' ' '); do
                    grep -qE "(run_check|run_heavy|doctor_wants) $_id( |;)" "${BASH_SOURCE[0]}" \
                        || { echo "himmel-doctor: --only takes known check ids like C29 or C29,C40, got '$_id'" >&2; exit 2; }
                done
                [ "$ONLY" != ",," ] || { echo "himmel-doctor: --only needs a check id" >&2; exit 2; } ;;
        --root) [ -n "${2:-}" ] || { echo "himmel-doctor: --root needs a path" >&2; exit 2; }
                shift ;;
        --no-color) USE_COLOR=0 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "himmel-doctor: unknown arg '$1'" >&2; exit 2 ;;
    esac
    shift
done

if [ "$DO_JSON" = 1 ]; then
    command -v jq >/dev/null 2>&1 || { echo "himmel-doctor: --json needs jq on PATH" >&2; exit 2; }
    USE_COLOR=0
    exec 3>&1 1>&2
fi

if [ "$USE_COLOR" = 1 ]; then C_RED=$'\033[31m'; C_YEL=$'\033[33m'; C_GRN=$'\033[32m'; C_DIM=$'\033[2m'; C_0=$'\033[0m'
else C_RED=""; C_YEL=""; C_GRN=""; C_DIM=""; C_0=""; fi

n_fail=0; n_warn=0; n_info=0
BODY="$(mktemp)"
KEYS="$(mktemp "${TMPDIR:-/tmp}/himmel-doctor-keys.XXXXXX")" || { echo "himmel-doctor: mktemp failed" >&2; exit 2; }
trap 'rm -f "$BODY" "$KEYS"' EXIT
printf '## himmel-doctor findings (%s)\n\n' "$(uname -s 2>/dev/null || echo ?)" >> "$BODY"

ledger_registry_path() {
    local reg="${HIMMEL_LEDGERS_JSON:-$SELF_DIR/observability/ledgers.json}" p
    command -v jq >/dev/null 2>&1 && [ -f "$reg" ] || return 1
    p="$(jq -r --arg id "$1" '.ledgers[] | select(.id == $id) | .default_path' "$reg" 2>/dev/null)" && [ -n "$p" ] || return 1
    case "$p" in
        \~/*) p="$HOME/${p#\~/}" ;;
        "<repo>/"*) p="$REPO_ROOT/${p#\<repo\>/}" ;;
    esac
    printf '%s\n' "$p"
}

DOCTOR_SHARED_CHECKS=" C12 C19 C20 C38 C40 C44 C45 C49 C50 C52 C56 C69 C80 C83 C86 C89 C91 C92 C93 C94 C96 C97 C100 C101 C102 C103 C129 C132 C133 C143 C144 C146 C151 C152 "
DOCTOR_REPO_CHECKS=" C33 C70 "
DOCTOR_REPO_NAME="himmel"

emit() {
    local sev="$1" id="$2" msg="$3" remedy="${4:-}" col="" cn="${2%%-*}" scope="project" repo=""
    case "$DOCTOR_SHARED_CHECKS" in *" $cn "*) scope="shared" ;; esac
    case "$DOCTOR_REPO_CHECKS" in *" $cn "*) repo="$DOCTOR_REPO_NAME" ;; esac
    case "$sev" in
        FAIL) col="$C_RED"; n_fail=$((n_fail+1)) ;;
        WARN) col="$C_YEL"; n_warn=$((n_warn+1)) ;;
        INFO) col="$C_DIM"; n_info=$((n_info+1)) ;;
        OK)   col="$C_GRN" ;;
    esac
    if [ "$DO_JSON" = 1 ]; then
        jq -cn --arg sev "$sev" --arg id "$id" --arg msg "$msg" --arg remedy "$remedy" --arg scope "$scope" --arg repo "$repo" \
            '{sev: $sev, id: $id, msg: $msg, remedy: $remedy, scope: $scope} + (if $repo == "" then {} else {repo: $repo} end)' >&3
    else
        printf '%s%-4s%s %s: %s\n' "$col" "$sev" "$C_0" "$id" "$msg"
        [ -n "$remedy" ] && printf '       %s→ %s%s\n' "$C_DIM" "$remedy" "$C_0"
    fi
    case "$sev" in FAIL|WARN) printf '%s %s\n' "$sev" "$id" >> "$KEYS" ;; esac
    if [ "$sev" != OK ]; then printf -- '- **%s** %s: %s\n  - → %s\n' "$sev" "$id" "$msg" "$remedy" >> "$BODY"; fi
}

check_c1_guardrail() {
    [ -f "$SETTINGS" ] || return 0
    local gb="$REPO_ROOT/scripts/hooks/guardrail-block.mjs"
    [ -f "$gb" ] || return 0
    local node_bin
    node_bin="$(resolve_node 2>/dev/null)" || return 0
    local js
    js="$(CLAUDE_USER_SETTINGS="$SETTINGS" "$node_bin" "$gb" status --json 2>/dev/null)" || {
        emit WARN C1-guardrail "guardrail-block status --json failed" "run: node scripts/hooks/guardrail-block.mjs status --json"
        return 0
    }
    local mode
    mode="$(printf '%s' "$js" | jq -r '.mode')"
    if [ "$mode" != global ]; then
        emit OK C1-guardrail "no user-level guardrail block (mode=$mode)"
        return 0
    fi
    local stale
    stale="$(printf '%s' "$js" | jq -r '[.hooks[] | select(.present and (.nodeResolves|not)) | .basename] | join(", ")')"
    if [ -n "$stale" ]; then
        local stale_node
        stale_node="$(printf '%s' "$js" | jq -r '[.hooks[] | select(.present and (.nodeResolves|not)) | .nodePath] | .[0] // empty')"
        emit FAIL C1-guardrail "user-level guardrail hooks point at a missing node ($stale; nodePath=$stale_node) — every tool call errors and the guardrails fail OPEN" "himmel-doctor --fix (re-bakes via setup-hooks --guardrail-mode global)"
        return 1
    fi
    emit OK C1-guardrail "user-level guardrail block node path resolves"
    return 0
}

fix_c1_guardrail() {
    if check_c1_guardrail; then return 0; fi
    CLAUDE_USER_SETTINGS="$SETTINGS" bash "$REPO_ROOT/scripts/setup-hooks.sh" --guardrail-mode global --yes
    echo "  re-checking C1-guardrail after --fix:"
    check_c1_guardrail
}

check_c3() {
    local v=""
    for c in "${LUNA_VAULT_PATH:-}" "${HOME:-}/Documents/luna" "${HOME:-}/luna"; do
        [ -n "$c" ] && [ -d "$c/.git" ] && { v="$c"; break; }
    done
    [ -n "$v" ] || { emit OK C3-luna "no local luna vault found (skipped)"; return; }
    if [ ! -f "$v/.single-writer" ]; then emit OK C3-luna "luna vault present, not single-writer (skipped)"; return; fi
    local dirty_min="${HIMMEL_DOCTOR_C3_DIRTY_MIN:-30}" rec p age last stale="" fresh=0 skip_orig=0 commit_old=""
    case "$dirty_min" in ''|*[!0-9]*) dirty_min=30 ;; esac
    local now stat_fmt_m stat_fmt_c ts
    now="${HIMMEL_DOCTOR_C3_NOW:-$(date +%s)}"
    case "$now" in ''|*[!0-9]*) now="$(date +%s)" ;; esac
    now=$(( 10#$now ))
    if stat -c %Y / >/dev/null 2>&1; then stat_fmt_m="-c %Y"; stat_fmt_c="-c %Z"; else stat_fmt_m="-f %m"; stat_fmt_c="-f %c"; fi
    while IFS= read -r -d '' rec; do
        if [ "$skip_orig" = 1 ]; then skip_orig=0; continue; fi
        age="$stat_fmt_m"
        case "$rec" in
            '1 '*) p="${rec#* * * * * * * * }" ;;
            '2 '*) p="${rec#* * * * * * * * * }"; skip_orig=1; age="$stat_fmt_c" ;;
            'u '*) p="${rec#* * * * * * * * * * }" ;;
            '? '*) p="${rec#? }"; age="$stat_fmt_c" ;;
            *) continue ;;
        esac
        [ -n "$p" ] || continue
        case "$p" in handovers/*) continue ;; esac
        if [ ! -e "$v/$p" ]; then
            if [ -z "$commit_old" ]; then
                commit_old=0
                last="$(git -C "$v" log -1 --format=%ct 2>/dev/null)"
                case "$last" in ''|*[!0-9]*) ;; *) [ $(( now - last )) -gt $(( 10#$dirty_min * 60 )) ] && commit_old=1 ;; esac
            fi
            if [ "$commit_old" = 1 ]; then stale="${stale:+$stale, }$p"; else fresh=1; fi
        else
            # shellcheck disable=SC2086  # $age is a two-word stat format, split on purpose
            ts="$(stat $age "$v/$p" 2>/dev/null)"
            case "$ts" in ''|*[!0-9]*) ts="$now" ;; esac
            if [ $(( now - ts )) -gt $(( 10#$dirty_min * 60 )) ]; then stale="${stale:+$stale, }$p"; else fresh=1; fi
        fi
    done < <(git -C "$v" status --porcelain=v2 -z -uall 2>/dev/null)
    if [ -n "$stale" ]; then
        # shellcheck source=scripts/lib/vault-sync.sh
        . "$SELF_DIR/lib/vault-sync.sh"
        if vault_has_sync "$v"; then
            emit WARN C3-luna "luna vault ($v) has non-handover change(s) dirty over ${dirty_min} min: $stale — the vault sweeper (scripts/luna/vault-sweep-cadence.sh) owns its commits, so a stall here means the sweep is stuck" "check bash $(printf %q "$REPO_ROOT/scripts/luna/vault-sweep-cadence.sh") status and scripts/luna/vault-stall-cadence.sh status (a vault still on the github-sync plugin: check the plugin); do not hand-commit (except a PR-lane path such as docs/ or _CLAUDE.md, which is never auto-committed on main: that one goes on a branch)"
        else
            emit WARN C3-luna "luna vault ($v) has non-handover change(s) dirty over ${dirty_min} min: $stale — the vault has no git remote and no sync plugin, so nothing commits it" "commit it in the vault (a note on main: git add <path> && git commit; a PR-lane path — CLAUDE.md, _CLAUDE.md, docs/, _Templates/, .gitignore, .obsidian/ — on a branch: git switch -c chore/<slug> first), or let the stall cadence commit the notes: set LUNA_VAULT_AUTOCOMMIT=1 in ~/.himmel/himmel.conf, then arm it with bash $(printf %q "$REPO_ROOT/scripts/luna/vault-stall-cadence.sh") arm --vault $(printf %q "$v") (or add a remote / sync plugin)"
        fi
    elif [ "$fresh" = 1 ]; then
        emit OK C3-luna "luna vault has only fresh (under ${dirty_min} min) non-handover changes — sync tick pending"
    else
        emit OK C3-luna "luna vault clean (handovers/ churn ignored)"
    fi
}

check_c4() {
    # shellcheck source=scripts/lib/forge.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/forge.sh"
    local forge; forge="$(unset FORGE; forge_detect 2>/dev/null)" || forge=""
    if [ "$forge" = bitbucket ]; then
        emit INFO C4-forge "this repo's origin is Bitbucket — /commit-push-pr hardcodes 'gh pr create' and will not open a PR here" "use the handover forge seam (scripts/handover/pr-open.sh → scripts/bitbucket/ CLI)"
    fi
}

check_c5() {
    local top="$REPO_ROOT"
    [ -n "$top" ] || return
    [ -f "$REGISTRY" ] || { emit INFO C5-handover "no handover registry yet" "/handover-setup to enable handover-resume"; return; }
    local match; match="$(jq -r --arg p "$top" '
        ($p | ascii_downcase) as $pl
        | [.. | .path? // empty] | map(ascii_downcase)
        | map(. as $rp | select($rp == $pl or ($pl | startswith($rp + "/")))) | length' "$REGISTRY" 2>/dev/null || echo 0)"
    if [ "${match:-0}" = 0 ]; then
        emit INFO C5-handover "this repo is not in the handover registry — /handover handover-resume won't find handovers written here" "/handover register"
    fi
}

check_c6() {
    local fragile="" name c
    _scan_mcp() {
        [ -f "$1" ] || return
        while IFS="$(printf '\t')" read -r name c; do
            [ -n "$c" ] || continue
            case "$c" in */*) continue ;; esac
            case "$c" in uvx|uv|bun|node|deno|python|python3) fragile="$fragile ${name}(${c})" ;; esac
        done <<EOF
$(jq -r '(.mcpServers // {}) | to_entries[] | "\(.key)\t\(.value.command)"' "$1" 2>/dev/null)
EOF
    }
    _scan_mcp "$SETTINGS"
    local glob="${DOCTOR_MCP_PLUGINS_GLOB:-$REPO_ROOT/marketplace/plugins/*/.mcp.json}"
    local mcp
    while IFS= read -r mcp; do _scan_mcp "$mcp"; done <<EOF
$(IFS=; for m in $glob; do printf '%s\n' "$m"; done)
EOF
    if [ -n "$fragile" ]; then
        emit WARN C6-mcp "MCP server(s) wired as a bare interpreter a PATH-less GUI launch often lacks:$fragile — the server + its tools silently fail to start on macOS app launch" "expose the interpreter's bin dir on the launch PATH, or wire an absolute command"
    else
        emit OK C6-mcp "no PATH-fragile bare-interpreter MCP servers"
    fi

    local hook_bad="" cmd lead
    if [ -f "$SETTINGS" ]; then
        while IFS= read -r cmd; do
            [ -n "$cmd" ] || continue
            lead="${cmd%% *}"
            case "$lead" in */*) continue ;; esac
            case "$lead" in
                uvx|uv|bun|node|deno|python|python3)
                    command -v "$lead" >/dev/null 2>&1 || hook_bad="$hook_bad ${lead}"
                    ;;
            esac
        done <<EOF
$(jq -r '(.hooks // {}) | to_entries[] | .value[]? | .hooks[]? | .command // empty' "$SETTINGS" 2>/dev/null)
EOF
    fi
    if [ -n "$hook_bad" ]; then
        emit WARN C6-hooks "hook(s) wired to a bare interpreter not installed on this host:$hook_bad — every session prints '<interp>: command not found'" "install the interpreter, or route the hook through a guarded wrapper / re-run himmel setup"
    else
        emit OK C6-hooks "no hooks wired to a missing bare interpreter"
    fi
}

_c7_batch_lookup() {
    # shellcheck disable=SC2016
    local root="$1" q='query($owner:String!,$name:String!' body="" i=0 b tcmd out
    local -a args=()
    shift
    for b in "$@"; do
        q="$q,\$b$i:String!"
        body="$body b$i:pullRequests(headRefName:\$b$i,states:MERGED,first:1){totalCount}"
        args+=(-f "b$i=$b")
        i=$((i + 1))
    done
    q="$q){repository(owner:\$owner,name:\$name){$body}}"
    tcmd="$(_bs_timeout_cmd)"
    out="$(cd "$root" 2>/dev/null && ${tcmd:+"$tcmd" "${BRANCH_SHIPPED_TIMEOUT:-10}"} "${GH_CMD:-gh}" api graphql \
        -f "query=$q" -F 'owner={owner}' -F 'name={repo}' "${args[@]}" 2>/dev/null)"
    printf '%s' "$out" | jq -rRs --argjson n "$i" '(try fromjson catch {}) as $r | range($n)
        | . as $i | (($r | .data?.repository?["b\($i)"]?.totalCount?) // null) as $c
        | if ($c | type) != "number" then "unknown" elif $c > 0 then "merged" else "none" end' 2>/dev/null
}

check_c7() {
    local wt_root="${DOCTOR_WORKTREE_ROOT:-$REPO_ROOT}"
    # shellcheck source=scripts/lib/branch-shipped.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/branch-shipped.sh"

    local warned=0 info_emitted=0
    local wt_path="" wt_branch="" is_locked=0 is_detached=0
    local n=0 probe_until="" probe_secs="${DOCTOR_C7_PROBE_SECS:-15}"
    local -a paths=() branches=()
    case "$probe_secs" in ''|*[!0-9]*) probe_secs=15 ;; *) probe_secs=$((10#$probe_secs)) ;; esac

    _c7_eval_record() {
        [ -n "$wt_path" ] || return 0
        local canonical_root canonical_path
        canonical_root="$(cd "$wt_root" 2>/dev/null && pwd)" || canonical_root="$wt_root"
        canonical_path="$(cd "$wt_path" 2>/dev/null && pwd)" || canonical_path="$wt_path"
        if [ "$canonical_path" = "$canonical_root" ]; then
            return 0
        fi
        if [ "$is_locked" = 1 ]; then
            return 0
        fi
        if [ "$is_detached" = 1 ] || [ -z "$wt_branch" ]; then
            return 0
        fi
        paths[n]="$wt_path"; branches[n]="$wt_branch"; n=$((n + 1))
    }

    _c7_git() {
        local left=$((probe_until - SECONDS)) tcmd
        [ "$left" -gt 0 ] || return 1
        tcmd="$(_bs_timeout_cmd)"
        ${tcmd:+"$tcmd" "$left"} git -C "$@" 2>/dev/null
    }

    _c7_warn_shipped() {
        local path="$1" branch="$2" dirty untracked
        local c7_remedy="verify, then prune with /clean (dry-runs first); do NOT reuse this branch name"
        [ -n "$probe_until" ] || probe_until=$((SECONDS + probe_secs))
        if ! dirty="$(_c7_git "$path" status --porcelain --untracked-files=no)"; then
            c7_remedy="state not read: check git status there, then prune with /clean (dry-runs first); do NOT reuse this branch name"
        elif [ -n "$dirty" ]; then
            c7_remedy="worktree has uncommitted changes — /clean refuses to prune it; move them OFF this merged branch (git switch -c <new-branch>, or stash) then re-run /clean — do NOT just commit in place, a non-github prune ignores the moved tip and would delete the commit with the branch"
        elif ! untracked="$(_c7_git "$path" ls-files --others --exclude-standard)"; then
            c7_remedy="state not read: check git status there, then prune with /clean (dry-runs first); do NOT reuse this branch name"
        elif [ -n "$untracked" ]; then
            c7_remedy="worktree has UNTRACKED files — /clean prunes it only if they are known-disposable tool strays, and refuses them as forgotten work otherwise; dry-run /clean first, and move anything worth keeping OFF this merged branch before pruning"
        fi
        emit WARN C7-shipped \
            "worktree $path (branch $branch) maps to a MERGED PR — shipped work lingering" \
            "$c7_remedy"
        warned=$((warned+1))
    }

    _c7_skipped() {
        [ "$info_emitted" -eq 0 ] || return 0
        emit INFO C7-shipped \
            "merged-PR worktree scan skipped (forge unreachable)" \
            "ensure gh is authenticated and retry; or manually prune stale worktrees"
        info_emitted=1
    }

    while IFS= read -r line; do
        case "$line" in
            worktree\ *)
                _c7_eval_record
                wt_path="${line#worktree }"
                wt_branch=""; is_locked=0; is_detached=0
                ;;
            branch\ refs/heads/*)
                wt_branch="${line#branch refs/heads/}"
                ;;
            locked*)
                is_locked=1
                ;;
            detached)
                is_detached=1
                ;;
        esac
    done <<EOF
$(git -C "$wt_root" worktree list --porcelain 2>/dev/null)
EOF
    _c7_eval_record

    local i=0 j forge asked=0 looked=0 silent=0 answered verdict
    forge="$(cd "$wt_root" 2>/dev/null && forge_detect 2>/dev/null)" || forge=""
    if [ "$forge" = github ] && command -v jq >/dev/null 2>&1; then
        local -a ask=() ask_at=()
        for ((j = 0; j < n; j++)); do
            case "${branches[j]}" in main|master|HEAD) continue ;; esac
            ask[asked]="${branches[j]}"; ask_at[asked]=$j; asked=$((asked + 1))
        done
        while [ "$i" -lt "$asked" ]; do
            answered=0; j=$i
            while IFS= read -r verdict; do
                case "$verdict" in
                    merged) _c7_warn_shipped "${paths[ask_at[j]]}" "${ask[j]}"; answered=$((answered + 1)) ;;
                    none) answered=$((answered + 1)) ;;
                esac
                j=$((j + 1))
            done <<< "$(_c7_batch_lookup "$wt_root" "${ask[@]:i:100}")"
            looked=$((looked + answered))
            [ "$answered" -gt 0 ] || silent=$((silent + 1))
            [ "$silent" -lt 2 ] || break
            i=$((i + 100))
        done
        if [ "$looked" -lt "$asked" ]; then
            if [ "$looked" -eq 0 ]; then
                _c7_skipped
            else
                HEAVY_INCOMPLETE=1
                emit WARN C7-shipped "merged-PR worktree scan is not judged healthy: looked at $looked of $asked branches" \
                    "retry: bash scripts/himmel-doctor.sh --only C7"
                warned=$((warned + 1))
            fi
        fi
    else
        for ((j = 0; j < n; j++)); do
            branch_has_merged_pr "${branches[j]}" "$wt_root"
            case $? in
                0) _c7_warn_shipped "${paths[j]}" "${branches[j]}" ;;
                2) _c7_skipped ;;
            esac
        done
    fi

    if [ "$warned" -eq 0 ] && [ "$info_emitted" -eq 0 ]; then
        emit OK C7-shipped "no lingering merged-PR worktrees"
    fi
}

check_c8() {
    local label bat_dir rearm ver saw_any=0 uh
    uh="$(cadence_user_home)"
    while IFS='|' read -r label bat_dir rearm; do
        [ -n "$label" ] || continue
        if ! ver="$(CADENCE_RUNNER_BASENAMES="$CADENCE_RUNNER_BASENAMES graph-choices" cadence_runner_stamp "$bat_dir")"; then
            continue
        fi
        saw_any=1
        if [ "$ver" -lt "$CADENCE_RUNNER_FORMAT_VERSION" ]; then
            emit WARN C8-cadence \
                "$label runners are stale (format v$ver < v$CADENCE_RUNNER_FORMAT_VERSION) — armed before a runner-format change, still firing the old format" \
                "re-arm: $rearm"
        else
            emit OK C8-cadence "$label runners current (format v$ver)"
        fi
    done <<EOF
pipeline-cadence|${PIPELINE_BAT_DIR:-$uh/.claude/pipeline-cadence}|bash scripts/luna/pipeline-cadence.sh arm --force
graphmap-cadence|${GRAPHMAP_BAT_DIR:-$uh/.claude/graphmap-cadence}|bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed
qmd-cadence|${QMD_CADENCE_BAT_DIR:-$uh/.claude/qmd-cadence}|bash scripts/luna/qmd-cadence.sh arm --force
upstream-watch-cadence|${UPSTREAMWATCH_BAT_DIR:-$uh/.claude/upstream-watch-cadence}|bash scripts/upstreams/upstream-watch-cadence.sh arm --force
graph-choices-cadence|${GRAPH_CHOICES_BAT_DIR:-$uh/.claude/graph-choices-cadence}|bash scripts/graphify/graph-choices-cadence.sh arm --force
steering-cull-cadence|${STEERING_CULL_RUNNER_DIR:-$uh/.claude/steering-cull-cadence}|bash scripts/cleanup/steering-cull-cadence.sh arm --force --proposal-dir <dir>
drift-fix-cadence|${DRIFTFIX_BAT_DIR:-$uh/.claude/drift-fix-cadence}|bash scripts/upstreams/drift-fix-cadence.sh arm --force [--time <HH:MM>] [--resync-time <HH:MM>] [--model <name>]
EOF
    if [ "$saw_any" -eq 0 ]; then
        emit OK C8-cadence "no armed cadence runners (skipped)"
    fi
    cadence_model_names "$uh"
}

cadence_model_names() {
    local uh="$1" node_bin out
    if ! node_bin="$(resolve_node 2>/dev/null)"; then
        emit INFO C8-cadence "model names not checked: node not found"
        return 0
    fi
    out="$("$node_bin" "$REPO_ROOT/scripts/models/named-models.cjs" \
        "$uh/.himmel/state/lane-policy.json" "$uh/.claude" 2>/dev/null)" || out=""
    case "$out" in
        WARN$'\t'*) emit WARN C8-cadence "${out#*$'\t'}" \
            "re-arm the timed job, or change the first judge at your own prompt; list the supported models: node scripts/lib/supported-models.cjs list" ;;
        INFO$'\t'*) emit INFO C8-cadence "${out#*$'\t'}" ;;
        OK$'\t'*) emit OK C8-cadence "${out#*$'\t'}" ;;
        *) emit INFO C8-cadence "model names not checked: scripts/models/named-models.cjs failed" ;;
    esac
}

install_answer() {
    local f="${HIMMELCTL_CACHE_DIR:-${HOME:-}/.claude/himmel}/install-profile.json"
    [ -f "$f" ] && command -v jq >/dev/null 2>&1 || return 1
    jq -er "$1" "$f" 2>/dev/null
}

forge_keychain_locked() {
    local os="${DOCTOR_UNAME:-}" to="" st
    [ -n "$os" ] || os="$(uname -s 2>/dev/null)"
    [ "$os" = Darwin ] || return 1
    [ "${DOCTOR_KEYCHAIN_STATE:-}" = unlocked ] && return 1
    if [ "${DOCTOR_KEYCHAIN_STATE:-}" != locked ]; then
        [ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] || return 1
        command -v security >/dev/null 2>&1 || return 1
        security show-keychain-info "${HOME:-}/Library/Keychains/login.keychain-db" >/dev/null 2>&1 && return 1
    fi
    command -v timeout >/dev/null 2>&1 && to="timeout 20"
    st="$($to "${HIMMEL_DOCTOR_GH:-gh}" auth status 2>&1)"
    case "$st" in *"not logged into any"*) return 1 ;; esac
    return 0
}

check_c9() {
    if [ "$(install_answer 'has("alwaysOn") and .alwaysOn == false and ((.luna.cadenceEnabled // false) == false) and ((.cadences // {}) | [.[] | select(. == "armed")] | length) == 0')" = true ]; then
        emit INFO C9-scheduler "scheduler not needed: the install profile chose no always-on machine and no armed jobs"
        return
    fi
    # shellcheck source=scripts/lib/scheduler-backend.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/scheduler-backend.sh"
    local os status remedy; os="$(scheduler_backend_os)"; status="$(scheduler_backend_status)"
    remedy="$(scheduler_backend_remediation)"
    case "$status" in
        ok)       emit OK   C9-scheduler "scheduler backend present ($os)" ;;
        ok-cron)  emit WARN C9-scheduler "scheduler: only crontab available ($os) — weaker one-shot (fires at next HH:MM, misses if asleep)" "$remedy" ;;
        disabled) emit WARN C9-scheduler "scheduler: 'at' present but atd not running — jobs scheduled with at silently won't fire" "$remedy" ;;
        *)        emit WARN C9-scheduler "scheduler: no backend — scheduled jobs can't run" "$remedy" ;;
    esac
}

check_c12() {
    local detector="$REPO_ROOT/scripts/codex/startup-health.sh"
    if [ ! -f "$detector" ]; then
        emit OK C12-codex "codex startup-health detector not present (skipped)"
        return
    fi
    local out rc
    out="$(bash "$detector" 2>/dev/null)"; rc=$?
    case "$rc" in
        0) emit OK C12-codex "codex startup healthy (himmel plugins registered; no skill-truncation / hook-failure / oversized where-are-we in the last session)" ;;
        2) emit OK C12-codex "no codex logs under CODEX_HOME (codex lane not in use here — skipped)" ;;
        1)
            local n; n="$(printf '%s\n' "$out" | grep -c '^WARN ')"
            emit WARN C12-codex \
                "codex started DEGRADED -- $n startup finding(s) in the most recent session (a routed codex lane looks healthy but is not)" \
                "restart codex after fixing (skills: scripts/codex/sanitize-plugin-hooks.sh; hooks: check .codex/hooks.json shape; plugin-unregistered: scripts/codex/install-himmel-codex.sh). Detail: scripts/codex/startup-health.sh"
            printf '%s\n' "$out" | sed 's/^WARN /       · /'
            ;;
        *) emit WARN C12-codex "codex startup-health detector exited rc=$rc (unexpected)" "inspect scripts/codex/startup-health.sh" ;;
    esac
}

check_c13() {
    local hooks_files=() hooks_json f unverified="" stale="" stale_fix="" served="" served_ver=""
    if [ -n "${DOCTOR_HIMMEL_OPS_HOOKS_JSON:-}" ]; then
        hooks_files=("$DOCTOR_HIMMEL_OPS_HOOKS_JSON")
    else
        local installed="$CLAUDE_DIR_R/plugins/installed_plugins.json" pins="" cache_hooks=()
        local known="$CLAUDE_DIR_R/plugins/known_marketplaces.json" pin_ver pin_scope pin_proj pin_fix
        if [ -r "$known" ]; then
            served="$(jq -r '.himmel.source | select(.source == "directory") | .path // empty' "$known" 2>/dev/null)"
            [ -n "$served" ] && served="$served/plugins/himmel-ops"
        fi
        [ -n "$served" ] && [ -f "$served/hooks/hooks.json" ] && served_ver="$(jq -r '.version // empty' "$served/.claude-plugin/plugin.json" 2>/dev/null)"
        [ -r "$installed" ] && { pins="$(jq -r '.plugins["himmel-ops@himmel"][]? | [.installPath // empty, .version // "", .scope // "", .projectPath // ""] | join("|")' "$installed" 2>/dev/null)" || pins=""; }
        if [ -n "$pins" ]; then
            while IFS='|' read -r f pin_ver pin_scope pin_proj; do
                [ -n "$f" ] || continue
                [ -n "$pin_ver" ] || pin_ver="${f##*/}"
                if [ -n "$served_ver" ] && [ "$pin_ver" != "$served_ver" ] \
                   && [ "$(printf '%s\n%s\n' "$pin_ver" "$served_ver" | sort -V | head -n1)" = "$pin_ver" ]; then
                    stale="$stale $pin_ver${pin_proj:+@$pin_proj}"
                    pin_fix="claude plugin uninstall himmel-ops@himmel --scope ${pin_scope:-user}"
                    stale_fix="$stale_fix${stale_fix:+; }${pin_proj:+cd $(printf '%q' "$pin_proj") && }$pin_fix"
                    continue
                fi
                if [ -f "$f/hooks/hooks.json" ]; then cache_hooks+=("$f/hooks/hooks.json"); else unverified="$unverified $f"; fi
            done <<EOF_PINS
$pins
EOF_PINS
        else
            cache_hooks=("$CLAUDE_DIR_R"/plugins/cache/himmel/himmel-ops/*/hooks/hooks.json)
        fi
        for f in "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json" \
                 "${served:+$served/hooks/hooks.json}" \
                 ${cache_hooks[@]+"${cache_hooks[@]}"} \
                 "$CLAUDE_DIR_R"/plugins/repos/*/himmel-ops/hooks/hooks.json; do
            [ -f "$f" ] && hooks_files+=("$f")
        done
    fi
    if [ "${#hooks_files[@]}" -eq 0 ]; then
        emit INFO C13-plugin-hooks "himmel-ops hooks.json not found (skipped)" "run bash \"$REPO_ROOT/scripts/himmel-update.sh\" or verify the himmel-ops plugin install"
        return
    fi
    local missing="" rel target
    for hooks_json in "${hooks_files[@]}"; do
        while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            target="$REPO_ROOT/$rel"
            [ -f "$target" ] || missing="$missing $rel"
        done <<EOF_CMDS
$(jq -r '[(.hooks // {})[][]? | .hooks[]? | .command // empty | scan("CLAUDE_PROJECT_DIR/([^\"]*)\"")[0]] | unique[]' "$hooks_json" 2>/dev/null)
EOF_CMDS
    done
    if [ -n "$missing" ]; then
        emit WARN C13-plugin-hooks "himmel-ops hooks.json references missing checkout hook(s):$missing - guarded [ -f ] wrappers will silently no-op" "run /himmel-ops:himmel-update or restore the missing script(s), then re-run"
    elif [ -n "$unverified" ]; then
        emit WARN C13-plugin-hooks "pinned himmel-ops install(s) have no hooks/hooks.json, cannot verify:$unverified" "run /himmel-ops:himmel-update to reinstall the plugin"
    elif [ -n "$stale" ]; then
        emit WARN C13-plugin-hooks "served himmel-ops $served_ver hooks resolve; skipped stale registry pin(s) older than the served plugin:$stale" "remove each stale pin: $stale_fix"
    else
        emit OK C13-plugin-hooks "himmel-ops plugin hooks resolve in this checkout"
    fi
}

check_c14() {
    if ! command -v ollama >/dev/null 2>&1; then
        emit OK C14-ollama-no-cloud "ollama CLI not on PATH (local Ollama is unused here — skipped)"
        return
    fi
    if [ -n "${OLLAMA_NO_CLOUD:-}" ]; then
        emit OK C14-ollama-no-cloud "OLLAMA_NO_CLOUD=$OLLAMA_NO_CLOUD (local Ollama is unused here; the zero-egress defense-in-depth pin is set)"
    else
        emit WARN C14-ollama-no-cloud \
            "zero-egress defense-in-depth pin unset -- the primary guarantee (bare model names, cloud opt-in only via -cloud suffix) still holds, but the belt-and-suspenders OLLAMA_NO_CLOUD pin is off" \
            "set per docs/setup/new-machine.md #1 Required environment (launchctl/shell-profile on macOS, systemd drop-in/shell-profile on Linux)"
    fi
}

check_c16() {
    c16_lost() { emit WARN C16-status "install/wiring findings are NOT being checked at all -- $1" "$2"; }
    local profile="${HIMMELCTL_CACHE_DIR:-${HOME:-}/.claude/himmel}/install-profile.json"
    local node_bin
    if ! node_bin="$(resolve_node 2>/dev/null)"; then
        if [ -f "$profile" ]; then
            c16_lost "no node found, but a himmelctl install profile exists (himmelctl install ran here, so node was present)" "install Node.js (or fix PATH) so himmel-doctor can run 'himmelctl status'"
        else
            emit INFO C16-status "no node found and no himmelctl install profile -- nothing to validate" "install Node.js and run 'node scripts/himmelctl/bin.js install' to enable install/wiring-truth findings via himmel-doctor"
        fi
        return
    fi
    local bin="$REPO_ROOT/scripts/himmelctl/bin.js"
    if [ ! -f "$bin" ]; then
        c16_lost "scripts/himmelctl/bin.js not found in this checkout" "restore scripts/himmelctl (re-pull or re-clone himmel)"
        return
    fi

    local out rc
    out="$("$node_bin" "$bin" status --json 2>/dev/null)"; rc=$?
    case "$rc" in
        0) : ;;
        2) emit INFO C16-status "no himmelctl install profile found -- run 'node scripts/himmelctl/bin.js install' to enable install/wiring-truth findings here"; return ;;
        *) c16_lost "'himmelctl status --json' exited rc=$rc" "node scripts/himmelctl/bin.js status   # run it directly to see the error"; return ;;
    esac

    if ! command -v jq >/dev/null 2>&1; then
        c16_lost "jq is not on PATH, so 'himmelctl status --json' cannot be read" "install jq"
        return
    fi
    if ! printf '%s' "$out" | jq -e 'type == "object" and (.items | type == "array")' >/dev/null 2>&1; then
        c16_lost "'himmelctl status --json' output is unparsable or not the expected {items:[...]} shape" "node scripts/himmelctl/bin.js status --json   # inspect the output"
        return
    fi

    local bad count
    bad="$(printf '%s' "$out" | jq -r '.items[]? | select(.desired == true and (.severity == "red" or .severity == "degraded")) | "\(.severity)/\(.id): \(.detail)"' 2>/dev/null || true)"
    count="$(printf '%s\n' "$bad" | grep -c . || true)"
    if [ "${count:-0}" -eq 0 ]; then
        emit OK C16-status "himmelctl status: no red/degraded install/wiring findings"
        return
    fi
    emit WARN C16-status "$count himmelctl install/wiring finding(s) (delegated from 'himmelctl status --json')" "node scripts/himmelctl/bin.js status   # or: ... ensure"
    printf '%s\n' "$bad" | sed 's/^/       · /'
    printf '%s\n' "$bad" | sed 's/^/  - /' >> "$BODY"
}

resolve_issue_repo() {
    [ -n "$REPO_FLAG" ] && { printf '%s\n' "$REPO_FLAG"; return 0; }
    [ -n "${HIMMEL_DOCTOR_ISSUE_REPO:-}" ] && { printf '%s\n' "$HIMMEL_DOCTOR_ISSUE_REPO"; return 0; }
    # shellcheck source=scripts/lib/forge.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/forge.sh"
    local forge; forge="$(unset FORGE; forge_detect 2>/dev/null)" || forge=""
    [ "$forge" = github ] || return 1
    local url path owner name
    url="$(git remote get-url origin 2>/dev/null || true)"
    case "${url%%://*}" in
        ''|*[!A-Za-z0-9+.-]*) path="${url#*:}" ;;
        *) path="${url#*://}"; path="${path#*/}" ;;
    esac
    path="${path#/}"
    owner="${path%%/*}"
    name="${path#*/}"; name="${name%%/*}"; name="${name%.git}"
    [ "$owner" != "$path" ] && [ -n "$owner" ] && [ -n "$name" ] || return 1
    case "$owner$name" in *[!A-Za-z0-9._-]*) return 1 ;; esac
    printf '%s/%s\n' "$owner" "$name"
}

file_issue() {
    local title repo existing
    title="[himmel-doctor] $((n_fail+n_warn+n_info)) finding(s) on $(uname -s 2>/dev/null || echo ?)"
    if ! command -v gh >/dev/null 2>&1; then
        echo "  gh not found — report saved at: $BODY"
        echo "  manual: gh issue create --repo <owner/name> --title '$title' --body-file '$BODY'"
        cp "$BODY" "$CLAUDE_DIR_R/himmel-doctor-report.md" 2>/dev/null && echo "  (also copied to $CLAUDE_DIR_R/himmel-doctor-report.md)"
        return 0
    fi
    if ! repo="$(resolve_issue_repo)"; then
        echo "  cannot resolve a public repo — pass --repo owner/name or set HIMMEL_DOCTOR_ISSUE_REPO"
        return 0
    fi
    existing="$(gh issue list --repo "$repo" --state open --search 'in:title himmel-doctor' --json title,url 2>/dev/null | jq -r '.[] | select(.title|startswith("[himmel-doctor]")) | .url' | head -1 || true)"
    if [ -n "$existing" ]; then
        echo "  an open himmel-doctor issue already exists: $existing (skipping create — comment there instead)"
        return 0
    fi
    if ! gh issue create --repo "$repo" --title "$title" --body-file "$BODY"; then
        cp "$BODY" "$CLAUDE_DIR_R/himmel-doctor-report.md" 2>/dev/null \
            && echo "  issue filing failed — report saved at $CLAUDE_DIR_R/himmel-doctor-report.md" >&2
        return 0
    fi
}

check_c15() {
    local tmpl="$REPO_ROOT/docs/setup/settings-template.json"
    if [ ! -f "$SETTINGS" ]; then
        emit INFO C15-plugins "no ~/.claude/settings.json — plugin-set drift not checked"
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        emit INFO C15-plugins "jq not on PATH — plugin-set drift not checked"
        return
    fi
    if [ ! -f "$tmpl" ] || ! jq -e . "$tmpl" >/dev/null 2>&1; then
        emit INFO C15-plugins "lean template not found/parseable ($tmpl) — drift not checked"
        return
    fi
    if ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
        emit INFO C15-plugins "settings.json ($SETTINGS) not valid JSON, drift not checked"
        return
    fi
    local tmpl_ep live_ep local_ep local_file drift count
    case "$(jq -r '.enabledPlugins | type' "$tmpl" 2>/dev/null)" in
        object|null) ;;
        *) emit INFO C15-plugins "lean template has a non-object enabledPlugins — drift not checked"; return ;;
    esac
    case "$(jq -r '.enabledPlugins | type' "$SETTINGS" 2>/dev/null)" in
        object|null) ;;
        *) emit INFO C15-plugins "settings.json has a non-object enabledPlugins — drift not checked"; return ;;
    esac
    case "$(jq -r '.onDemandPlugins | type' "$tmpl" 2>/dev/null)" in
        object|null) ;;
        *) emit INFO C15-plugins "lean template has a non-object onDemandPlugins — drift not checked"; return ;;
    esac
    tmpl_ep="$(jq -c '.enabledPlugins // {}' "$tmpl")"
    live_ep="$(jq -c '.enabledPlugins // {}' "$SETTINGS")"
    local tmpl_od; tmpl_od="$(jq -c '.onDemandPlugins // {}' "$tmpl")"
    local_file="$CLAUDE_DIR_R/settings.local.json"
    local_ep='{}'
    if [ -f "$local_file" ]; then
        if ! jq -e . "$local_file" >/dev/null 2>&1; then
            emit INFO C15-plugins "settings.local.json ($local_file) not valid JSON — drift not checked (its overrides can't be read)"
            return
        fi
        case "$(jq -r '.enabledPlugins | type' "$local_file" 2>/dev/null)" in
            object|null) local_ep="$(jq -c '.enabledPlugins // {}' "$local_file")" ;;
            *) emit INFO C15-plugins "settings.local.json ($local_file) has a non-object enabledPlugins — drift not checked"; return ;;
        esac
    fi
    drift="$(jq -rn --argjson t "$tmpl_ep" --argjson l "$live_ep" --argjson lo "$local_ep" --argjson od "$tmpl_od" '
        [ $l | to_entries[] | select(.value != false)
          | .key as $k | select( (($t[$k]) != true) and (($lo | has($k)) | not) and (($od | has($k)) | not) ) | $k ] | .[]' 2>/dev/null || true)"
    count="$(printf '%s\n' "$drift" | grep -c . || true)"
    local on_demand_enabled on_demand_count
    on_demand_enabled="$(jq -rn --argjson l "$live_ep" --argjson od "$tmpl_od" '
        [ $l | to_entries[] | select(.value != false) | .key as $k | select($od | has($k)) | $k ] | .[]' 2>/dev/null || true)"
    on_demand_count="$(printf '%s\n' "$on_demand_enabled" | grep -c . || true)"
    if [ "${on_demand_count:-0}" -gt 0 ]; then
        local od_list; od_list="$(printf '%s' "$on_demand_enabled" | paste -sd, - 2>/dev/null | sed 's/,/, /g')"
        [ -n "$od_list" ] || od_list="$(printf '%s' "$on_demand_enabled" | tr '\n' ' ')"
        emit INFO C15-plugins-ondemand "$on_demand_count on-demand plugin(s) intentionally enabled (informational, not drift): $od_list"
    fi
    if [ "${count:-0}" -eq 0 ]; then
        emit OK C15-plugins "enabled plugins are at the lean floor — no drift"
        return
    fi
    local list; list="$(printf '%s' "$drift" | paste -sd, - 2>/dev/null | sed 's/,/, /g')"
    [ -n "$list" ] || list="$(printf '%s' "$drift" | tr '\n' ' ')"
    emit WARN C15-plugins "$count plugin(s) enabled beyond the lean floor (context cost at session start): $list" \
        "reclaim: bash \"$REPO_ROOT/scripts/machine-setup/reconcile-enabled-plugins.sh\" (or set HIMMEL_RECONCILE_PLUGINS=1 so /himmel-ops:himmel-update enforces it; once the plugin set is no longer recorded at user scope both only report). Keep any you want by adding \"<plugin>\": true to ~/.claude/settings.local.json first."
}

check_c17() {
    local lib="$REPO_ROOT/scripts/lib/dependency-readiness.sh"
    if [ ! -f "$lib" ]; then
        emit INFO C17-dep-readiness "scripts/lib/dependency-readiness.sh not found -- skipped"
        return
    fi
    # shellcheck source=scripts/lib/dependency-readiness.sh
    # shellcheck disable=SC1091
    . "$lib"
    local out; out="$(dependency_readiness_scan 2>/dev/null)"
    local total; total="$(printf '%s\n' "$out" | grep -c '^READY-DRIFT ' || true)"
    if [ "${total:-0}" -eq 0 ]; then
        emit OK C17-dep-readiness "no enabled skill is missing its declared API key, and no ready toolkit is mis-marked disabled"
        return
    fi
    emit WARN C17-dep-readiness \
        "$total dependency-readiness finding(s) -- presence-only check, key values never read" \
        "key-missing: confirm the key in its .env, or disable the skill if there's no active subscription. doc-disabled: correct the doc."
    printf '%s\n' "$out" | grep '^READY-DRIFT key-missing ' | awk '{print "       · "$3" is enabled but "$4" is absent/blank"}'
    printf '%s\n' "$out" | grep '^READY-DRIFT doc-disabled ' | awk '{print "       · "$3" is enabled+keyed but a doc still marks its toolkit disabled"}'
}

check_c19() {
    if [ "${DOCTOR_OBSERVABILITY_SKIP:-0}" = 1 ]; then
        emit OK C19-observability "observability drift checks skipped by test seam"
        return
    fi

    local want="${DOCTOR_OBSERVABILITY_DESIRED:-}" gmode="${DOCTOR_OBSERVABILITY_GRAFANA:-0}"
    if [ -z "$want" ]; then
        local sj="" node_bin=""
        if [ -n "${DOCTOR_STATUS_JSON:-}" ]; then
            sj="$(cat "$DOCTOR_STATUS_JSON" 2>/dev/null)"
        elif node_bin="$(resolve_node 2>/dev/null)" && [ -f "$REPO_ROOT/scripts/himmelctl/bin.js" ]; then
            sj="$("$node_bin" "$REPO_ROOT/scripts/himmelctl/bin.js" status --json 2>/dev/null)"
        fi
        if ! command -v jq >/dev/null 2>&1 || [ -z "$sj" ]; then
            emit INFO C19-observability "could not read himmelctl status -- observability not checked (cannot tell whether it is desired here)"
            return
        fi
        want="$(printf '%s' "$sj" | jq -er '.items | arrays | [.[] | select((.id == "observability-stack" or .id == "observability-grafana") and .desired == true and .severity != "n/a")] | if length > 0 then "1" else "0" end' 2>/dev/null)" || want=""
        gmode="$(printf '%s' "$sj" | jq -er '.items | arrays | [.[] | select(.id == "observability-grafana" and .desired == true and .severity != "n/a")] | if length > 0 then "1" else "0" end' 2>/dev/null)" || gmode=0
        if [ -z "$want" ]; then
            emit INFO C19-observability "himmelctl status output unreadable -- observability not checked (cannot tell whether it is desired here)"
            return
        fi
    fi
    if [ "$want" != 1 ]; then
        emit INFO C19-observability "observability stack not desired on this host (himmelctl status: n/a or not wanted) -- not checked"
        return
    fi

    local install_dir source_dir="$REPO_ROOT/scripts/observability"
    local fix_hint="bash scripts/observability/install-grafana.sh install"
    local drift=""
    local compared=0
    if [ "$gmode" = 1 ]; then
        install_dir="${DOCTOR_OBSERVABILITY_INSTALL_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/himmel/observability}"
        if [ ! -d "$install_dir" ]; then
            drift=" stack-not-installed"
        elif ! command -v cmp >/dev/null 2>&1 || ! command -v diff >/dev/null 2>&1; then
            emit INFO C19-observability "cmp/diff unavailable — installed observability assets not compared" "install cmp + diff, then re-run"
        else
            compared=1
            cmp -s "$source_dir/prometheus.yml" "$install_dir/prometheus.yml" 2>/dev/null || drift="$drift prometheus.yml"
            cmp -s "$source_dir/alerts.rules.yml" "$install_dir/alerts.rules.yml" 2>/dev/null || drift="$drift alerts.rules.yml"
            diff -qr "$source_dir/dashboards" "$install_dir/dashboards" >/dev/null 2>&1 || drift="$drift dashboards/"
        fi
    fi
    if [ -n "$drift" ]; then
        emit WARN C19-observability "observability stack stale — re-run install-grafana.sh (drift:$drift)" "$fix_hint"
    elif [ "$compared" -eq 1 ]; then
        emit OK C19-observability "installed observability assets match the repo copies"
    fi

    local curl_bin="${DOCTOR_CURL_BIN:-curl}"
    if [ ! -x "$curl_bin" ] && ! command -v "$curl_bin" >/dev/null 2>&1; then
        emit INFO C19-observability "curl unavailable — Prometheus rules and flow exporter not probed" "install curl, then re-run"
        return
    fi

    local rules_url="${DOCTOR_PROMETHEUS_RULES_URL:-http://127.0.0.1:9090/api/v1/rules}"
    local exporter_url="${DOCTOR_FLOW_EXPORTER_URL:-http://127.0.0.1:9877/metrics}"
    local rules_json rules_rc groups
    rules_json="$("$curl_bin" -fsS --max-time 2 "$rules_url" 2>/dev/null)"; rules_rc=$?
    if [ "$rules_rc" -ne 0 ]; then
        emit INFO C19-observability "Prometheus rules endpoint unavailable — rule groups not checked" "start Prometheus, then re-run"
    elif ! command -v jq >/dev/null 2>&1; then
        emit INFO C19-observability "jq unavailable — Prometheus rule-group response not parsed" "install jq, then re-run"
    elif ! groups="$(printf '%s' "$rules_json" | jq -er 'select(.status == "success") | .data.groups | length' 2>/dev/null)"; then
        emit INFO C19-observability "Prometheus rules endpoint returned an unexpected response — rule groups not checked" "inspect $rules_url"
    elif [ "$groups" -eq 0 ]; then
        emit WARN C19-observability "Prometheus has zero rule groups — no alert rule has evaluated" "re-run install-grafana.sh, restart Prometheus, then inspect $rules_url"
    else
        emit OK C19-observability "Prometheus reports $groups rule group(s)"
    fi

    if "$curl_bin" -fsS --max-time 2 "$exporter_url" >/dev/null 2>&1; then
        emit OK C19-observability "flow exporter answers on $exporter_url"
    else
        emit WARN C19-observability "flow exporter on $exporter_url is not answering" "start himmel-observability-flow-exporter, then re-run"
    fi

    local grafana_url="${DOCTOR_GRAFANA_HEALTH_URL:-http://127.0.0.1:3000/api/health}"
    if "$curl_bin" -fsS --max-time 2 "$grafana_url" >/dev/null 2>&1; then
        emit OK C19-observability "Grafana answers on $grafana_url (the actual alert evaluator/delivery path)"
    else
        emit WARN C19-observability "Grafana on $grafana_url is not answering — no alert can evaluate or deliver even if Prometheus/exporter are healthy" "start the Grafana service, then re-run"
    fi
}

check_c20() {
    local nvmrc pin node_bin cur cur_major sev=FAIL why=""
    nvmrc="${DOCTOR_NVMRC:-$REPO_ROOT/.nvmrc}"
    if [ ! -f "$nvmrc" ]; then emit OK C20-node "no .nvmrc in this checkout (skipped)"; return; fi
    pin="$(RUNTIME_PREFLIGHT_NVMRC="$nvmrc" runtime_preflight_pin)"
    if [ -z "$pin" ]; then
        emit INFO C20-node "$nvmrc does not pin a numeric major — nothing to compare" "pin a major (e.g. 24) if this checkout should hold one"
        return
    fi
    node_bin="$(command -v node 2>/dev/null || true)"
    if [ -z "$node_bin" ]; then
        emit INFO C20-node "no node on PATH — cannot compare against the .nvmrc pin ($pin)"
        return
    fi
    cur="$("$node_bin" --version 2>/dev/null | tr -d '\r')"
    cur_major="$(_runtime_preflight_major "$cur")"
    if [ -z "$cur_major" ]; then
        emit INFO C20-node "node --version returned '$cur' — cannot read a major to compare against the pin ($pin)"
        return
    fi
    if [ "$cur_major" = "$pin" ]; then
        emit OK C20-node "node $cur matches the .nvmrc pin ($pin)"
        return
    fi
    if [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]; then sev=WARN; why=" [CI — advisory here]"; fi
    if [ "${NODE_MAJOR_DRIFT_OK:-0}" = 1 ]; then sev=WARN; why=" [NODE_MAJOR_DRIFT_OK=1]"; fi
    emit "$sev" C20-node "node major drift: running $cur, .nvmrc pins $pin — hooks, the Jira CLI, run-hook-with-bash.js and the lanes suites all run on the UNPINNED major here, while CI and adopters run $pin$why" \
        "align this box (nvm/volta: install + use $pin), or bump .nvmrc to $cur_major once run-shell-tests.sh and the lanes suite are green on it — the pin bump is the operator's call, the doctor never makes it; NODE_MAJOR_DRIFT_OK=1 downgrades this to a warning"
}

check_c23() {
    local script="$REPO_ROOT/scripts/unlanded-work.sh"
    [ -f "$script" ] || { emit OK C23-unlanded "scripts/unlanded-work.sh not found (skipped)"; return; }
    local scan_dir="${DOCTOR_UNLANDED_DIR:-$REPO_ROOT}"
    local stderr_tmp; stderr_tmp="$(mktemp)"
    local tsv sub_rc
    tsv="$(cd "$scan_dir" 2>/dev/null && bash "$script" --tsv 2>"$stderr_tmp")"; sub_rc=$?
    local scan_stderr; scan_stderr="$(cat "$stderr_tmp" 2>/dev/null)"; rm -f "$stderr_tmp"
    if [ -z "$tsv" ] && { [ -n "$scan_stderr" ] || [ "$sub_rc" -ne 0 ]; }; then
        emit INFO C23-unlanded "unlanded-work scan produced no data: $(printf '%s' "${scan_stderr:-cd into $scan_dir failed (rc=$sub_rc)}" | head -1)" "bash scripts/unlanded-work.sh   # investigate directly"
        return
    fi
    local n_unlanded n_aged n_landed n_stale
    n_unlanded="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="UNLANDED-LIVE"' | grep -c . || true)"
    n_aged="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="UNLANDED-LIVE" && $5=="1"' | grep -c . || true)"
    n_landed="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="LANDED-ELSEWHERE"' | grep -c . || true)"
    n_stale="$(printf '%s\n' "$tsv" | awk -F'\t' '$1=="STALE"' | grep -c . || true)"
    local partial
    partial="$(printf '%s\n' "$tsv" | sed -n 's/^PARTIAL \([0-9]*\) \([0-9]*\)$/\1 of \2/p')"
    if [ -n "$partial" ]; then
        HEAVY_INCOMPLETE=1
        emit WARN C23-unlanded \
            "unlanded-work scan ran out of time, not judged healthy: looked at $partial unmerged branches, at least ${n_aged:-0} aged unlanded among them" \
            "bash scripts/himmel-doctor.sh --only C23   # alone it has no time budget"
        return
    fi
    if [ "${n_aged:-0}" -gt 0 ]; then
        emit WARN C23-unlanded \
            "$n_aged aged unlanded local branch(es) (of $n_unlanded unlanded, ${n_landed:-0} landed-elsewhere, ${n_stale:-0} stale) — work committed but never opened as a PR, sitting past the age threshold" \
            "bash scripts/unlanded-work.sh   # review, then open PRs or drop"
        return
    fi
    if [ "${n_unlanded:-0}" -gt 0 ] || [ "${n_landed:-0}" -gt 0 ] || [ "${n_stale:-0}" -gt 0 ]; then
        emit INFO C23-unlanded \
            "$n_unlanded unlanded (none aged), ${n_landed:-0} landed-elsewhere, ${n_stale:-0} stale local branch(es) — nothing urgent" \
            "bash scripts/unlanded-work.sh   # full report"
        return
    fi
    emit OK C23-unlanded "no unlanded work"
}

_systemd_user_unit_state() {
    local bin="$1" unit="$2" out
    out="$(LC_ALL=C "$bin" --user is-enabled "$unit" 2>&1)"
    case "$out" in
        *"Failed to connect to"*"bus"*)
            printf 'unknown'
            if [ "${3:-}" = "--reason" ]; then
                printf ': systemd user bus unreachable'
            fi
            ;;
        enabled|enabled-runtime)
            printf 'enabled' ;;
        not-found)
            printf 'notfound' ;;
        disabled|static|indirect|generated|transient|alias|linked|linked-runtime|masked|masked-runtime|bad)
            printf 'disabled' ;;
        *)
            printf 'unknown'
            if [ "${3:-}" = "--reason" ]; then
                printf ': probe output unrecognised (%s)' "${out%%$'\n'*}"
            fi
            ;;
    esac
}

_c24_cron_has_task() {
    local task="$1" cron
    cron="$(crontab -l 2>/dev/null)"
    grep -qE "# ${task}\$" <<< "$cron"
}

_c24_word_path() {
    local w="$1" dq sq
    _c24_p=""
    case "$w" in *\\) return 1 ;; esac
    dq="${w//[^\"]/}"; sq="${w//[^\']/}"
    [ $((${#dq} % 2)) -eq 0 ] && [ $((${#sq} % 2)) -eq 0 ] || return 1
    w="${w//\\/}"; w="${w//\"/}"; w="${w//\'/}"
    _c24_p="$w"
}
_c24_line_paths() {
    local w prev="" before
    for w in "$@"; do
        before="$prev"; prev="$w"
        _c24_word_path "$w" || continue
        while :; do
            case "$_c24_p" in '$'*|'('*|'{'*|'<'*|'>'*|'&'*|'|'*|'!'*|'`'*) _c24_p="${_c24_p:1}" ;; *) break ;; esac
        done
        while :; do
            case "$_c24_p" in *')'|*'}'|*';'|*'|'|*'&'|*'`') _c24_p="${_c24_p%?}" ;; *) break ;; esac
        done
        case "$before" in --*) continue ;; esac
        case "$_c24_p" in /*.sh|/*.py|/*.mjs|/*.cjs|/*.js|/*.ts) printf '%s\n' "$_c24_p" ;; esac
    done
}
_c24_dead_cron_paths() {
    local cron line task cmd words w p runner rline rwords
    cron="$(crontab -l 2>/dev/null)" || return 0
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in '#'*) continue ;; *'# HIMMEL-'*) ;; *) continue ;; esac
        task="${line##*# }"
        read -r _ _ _ _ _ cmd <<< "$line"
        cmd="${cmd%% # HIMMEL-*}"
        read -r -a words <<< "$cmd"
        runner=""
        for w in ${words[@]+"${words[@]}"}; do
            _c24_word_path "$w" || break
            case "$_c24_p" in *=*) continue ;; esac
            case "$_c24_p" in /*) runner="$_c24_p"; [ -e "$runner" ] || printf '%s: %s\n' "$task" "$runner" ;; esac
            break
        done
        while IFS= read -r p; do
            [ -e "$p" ] || printf '%s: %s\n' "$task" "$p"
        done < <(_c24_line_paths ${words[@]+"${words[@]}"})
        if [ -n "$runner" ] && [ -f "$runner" ] && [ -r "$runner" ]; then
            IFS= read -r -n 2 rline < "$runner" || true
            [ "$rline" = '#!' ] || continue
            while IFS= read -r rline; do
                rline="${rline#"${rline%%[![:space:]]*}"}"
                case "$rline" in '#'*) continue ;; esac
                read -r -a rwords <<< "$rline"
                while IFS= read -r p; do
                    [ -e "$p" ] || printf '%s: %s\n' "$task" "$p"
                done < <(_c24_line_paths ${rwords[@]+"${rwords[@]}"})
            done < "$runner"
        fi
    done <<< "$cron"
}

check_c24() {
    local dead; dead="$(_c24_dead_cron_paths | sort -u)"
    if [ -n "$dead" ]; then
        emit FAIL C24-cadence-registry "an installed cron runner calls a path that does not exist: $(printf '%s' "$dead" | tr '\n' ';' | sed 's/;$//; s/;/; /g')" \
            "re-arm that cadence with its script's 'arm --force' (failure review: bash scripts/eval/worker-digest/failure-review-cadence.sh arm --force --time <HH:MM> --vault <vault> [--live]); himmel-update re-arms a failure-review runner whose script moved in the rename"
    fi
    local registry; registry="$(observability_registry_path)"
    if [ ! -f "$registry" ]; then
        emit OK C24-cadence-registry "no cadence observability registry yet (nothing expected)"
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        emit INFO C24-cadence-registry "jq not on PATH — expected-cadence check skipped"
        return
    fi
    local expected
    if ! expected="$(jq -r '.expected_tasks[]? // empty' "$registry" 2>/dev/null)"; then
        emit INFO C24-cadence-registry "registry ($registry) could not be parsed — expected-cadence check skipped" "inspect/repair $registry (invalid JSON?)"
        return
    fi
    if [ -z "$expected" ]; then
        emit OK C24-cadence-registry "registry present but no cadence tasks expected"
        return
    fi
    local crontab_unavailable=0 crontab_err=""
    local systemctl_bin="${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}"
    if ! command -v crontab >/dev/null 2>&1; then
        crontab_unavailable=1
    else
        crontab_err="$(crontab -l 2>&1 >/dev/null)"
        if ! crontab -l >/dev/null 2>/dev/null && ! printf '%s' "$crontab_err" | grep -qi 'no crontab'; then
            crontab_unavailable=1
        fi
    fi
    if [ "$crontab_unavailable" -eq 1 ] && { ! grep -qx 'HimmelTelegramBridge' <<< "$expected" || ! command -v "$systemctl_bin" >/dev/null 2>&1; }; then
        emit INFO C24-cadence-registry "the live scheduler (crontab) is unreachable -- expected-cadence check skipped (not a false-clean OK)" "verify manually: crontab -l"
        return
    fi


    local missing="" indeterminate="" indeterminate_crontab_only="" task
    while IFS= read -r task; do
        [ -n "$task" ] || continue
        if [ "$task" = "HimmelTelegramBridge" ] && command -v "$systemctl_bin" >/dev/null 2>&1; then
            case "$(_systemd_user_unit_state "$systemctl_bin" telegram-bridge.service)" in
                enabled) : ;;
                unknown)
                    if [ "$crontab_unavailable" -eq 1 ] || ! _c24_cron_has_task "$task"; then
                        indeterminate="$indeterminate $task"
                    fi
                    ;;
                *) missing="$missing $task" ;;
            esac
        elif [ "$crontab_unavailable" -eq 1 ]; then
            indeterminate="$indeterminate $task"
            indeterminate_crontab_only="$indeterminate_crontab_only $task"
        else
            _c24_cron_has_task "$task" || missing="$missing $task"
        fi
    done <<EOF
$expected
EOF
    if [ -n "$missing" ]; then
        emit WARN C24-cadence-registry "expected-but-absent cadence task(s):$missing — registered as owned but not found on the live scheduler" \
            "re-arm the missing cadence (its script's 'arm' subcommand), or if intentionally retired, run its 'disarm' to unregister"
    elif [ -n "$indeterminate" ]; then
        emit OK C24-cadence-registry "no expected-but-absent cadence task(s) — every task whose enablement could be determined is present on the live scheduler"
    else
        emit OK C24-cadence-registry "all $(printf '%s\n' "$expected" | grep -c .) expected cadence task(s) present on the live scheduler"
    fi
    case " $indeterminate " in
        *' HimmelTelegramBridge '*)
            if [ "$crontab_unavailable" -eq 1 ]; then
                emit INFO C24-cadence-registry "HimmelTelegramBridge has UNDETERMINED enablement — neither backend could answer (systemd bus unreachable/unrecognized, and crontab itself is unreachable) — not scored as expected-but-absent (neither probe established absence), but not confirmed present either" \
                    "verify manually: systemctl --user is-enabled telegram-bridge.service, and crontab -l"
            else
                emit INFO C24-cadence-registry "HimmelTelegramBridge has UNDETERMINED enablement (systemd bus unreachable/unrecognized, and no crontab row either) — not scored as expected-but-absent (neither probe established absence), but not confirmed present either" \
                    "verify manually: systemctl --user is-enabled telegram-bridge.service"
            fi
            ;;
    esac
    if [ -n "$indeterminate_crontab_only" ]; then
        emit INFO C24-cadence-registry "cadence task(s) with UNDETERMINED enablement (crontab itself is unreachable, and these tasks have no other backend):$indeterminate_crontab_only — not scored as expected-but-absent (neither probe established absence), but not confirmed present either" \
            "verify manually: crontab -l"
    fi
}

check_c25() {
    if [ "${DOCTOR_ORPHAN_SCAN_SKIP:-0}" = 1 ]; then
        emit OK C25-orphans "orphaned scratchpad watcher scan skipped by test seam"
        return
    fi
    local c25_pattern='\.claude([A-Za-z0-9_-]*)[/\\](projects[/\\]|handover[/\\]bridge[/\\])'
    local scan="" rc=0
    if [ -n "${DOCTOR_ORPHAN_SCAN_SHIM:-}" ]; then
        scan="$("$DOCTOR_ORPHAN_SCAN_SHIM" 2>/dev/null)" || rc=$?
    else
        scan="$({ ps -ww -e -o pid=,ppid=,command= || ps -e -o pid=,ppid=,command=; } 2>/dev/null | sed -E 's/^ *([0-9]+) +([0-9]+) /\1|\2|/')" || rc=$?
    fi
    if [ "$rc" -ne 0 ] || [ -z "$scan" ]; then
        emit WARN C25-orphans "cannot evaluate orphaned scratchpad watchers (process scan unavailable, rc=$rc) -- this is NOT a clean bill of health" "inspect the platform scan command, then re-run"
        return
    fi
    local c25_proc="${HIMMEL_DOCTOR_PROC:-/proc}"
    if { [ -z "${DOCTOR_ORPHAN_SCAN_SHIM:-}" ] || [ -n "${HIMMEL_DOCTOR_PROC:-}" ]; } && [ -r "$c25_proc/self/cwd" ]; then
        local c25_hits c25_ent c25_p c25_link c25_pp
        c25_hits="$({ find "$c25_proc" -mindepth 2 -maxdepth 2 -type l -name cwd -printf '%P|%l\n' 2>/dev/null | LC_ALL=C sort | grep -Ei "$c25_pattern"; } || true)"  # gnu-ok: this add-on is gated on a readable procfs, which is Linux
        while IFS= read -r c25_ent; do
            case "$c25_ent" in [0-9]*/cwd\|*) ;; *) continue ;; esac
            c25_p="${c25_ent%%/cwd|*}"
            c25_link="${c25_ent#*/cwd|}"
            c25_pp="$(printf '%s\n' "$scan" | awk -F'|' -v p="$c25_p" '$1==p {print $2; exit}')"
            case "$c25_pp" in ''|*[!0-9]*) continue ;; esac
            scan="$c25_p|$c25_pp|(cwd) $c25_link
$scan"
        done <<< "$c25_hits"
    fi
    local live_pids="" cands=""
    live_pids="$(printf '%s\n' "$scan" | awk -F'|' '{print $1}')"
    cands="$(printf '%s\n' "$scan" | grep -Ei "$c25_pattern" || true)"
    local c25_tmp="" line pid pppid cmd parent_note rows="" n=0 seen=""
    c25_tmp="$(mktemp)"
    printf '%s\n' "$cands" > "$c25_tmp"
    while IFS='|' read -r pid pppid cmd; do
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        case "$pppid" in ''|*[!0-9]*) continue ;; esac
        printf '%s\n' "$seen" | grep -qx "$pid" && continue
        seen="$pid
$seen"
        parent_note=""
        if printf '%s\n' "$live_pids" | grep -qx "$pppid"; then
            if [ "$pppid" = 1 ]; then
                parent_note="reparented to init (pid 1) -- original parent exited"
            else
                continue
            fi
        else
            parent_note="parent pid $pppid is dead"
        fi
        n=$((n+1))
        if [ "$n" -le 8 ]; then
            rows="$rows$(printf '       · pid %s (%s): %.120s\n' "$pid" "$parent_note" "$cmd")"
        fi
    done < "$c25_tmp"
    rm -f "$c25_tmp"
    if [ "$n" -eq 0 ]; then
        emit OK C25-orphans "no orphaned Claude-scratchpad watcher processes"
        return
    fi
    emit WARN C25-orphans \
        "$n orphaned Claude-scratchpad watcher process(es) -- parent dead, still running" \
        "inspect each line, then terminate the ones that are not yours: kill <pid> -- this check never terminates anything itself"
    printf '%s' "$rows"
    if [ "$n" -gt 8 ]; then
        printf '       · ...and %d more\n' "$((n-8))"
    fi
}

check_c26() {
    local v=""
    for c in "${SALUS_VAULT_PATH:-}" "${HOME:-}/Documents/salus"; do
        [ -n "$c" ] && [ -d "$c" ] && { v="$c"; break; }
    done
    [ -n "$v" ] || { emit OK C26-salus-marker "no salus vault found (skipped)"; return; }
    if [ ! -f "$v/.salus-profile" ]; then
        emit OK C26-salus-marker "salus vault ($v) has no .salus-profile (not a salus-profile deployment — skipped)"
        return
    fi
    if [ -f "$v/.salus" ]; then
        emit OK C26-salus-marker "salus vault ($v) carries both .salus-profile and .salus — PHI guards are armed"
        return
    fi
    emit WARN C26-salus-marker \
        "salus vault ($v) carries .salus-profile but NOT .salus — armed-but-inert against any guard that still tests only .salus" \
        "touch '$v/.salus' (or re-run the salus profile installer or upgrade, which writes it)"
}

check_c27() {
    local cfgdir="${CLAUDE_GLM_CONFIG_DIR:-${HOME:-}/.config/claude-glm}"
    local sched_cfgdir="${HOME:-}/.config/claude-glm"
    local neutral="${HOME:-}/.config/himmel/phi"
    local lib="$REPO_ROOT/scripts/guardrails/phi-egress-lib.sh"
    local -a dirs=("$cfgdir")
    [ "$sched_cfgdir" != "$cfgdir" ] && dirs+=("$sched_cfgdir")
    local d any_dir=0
    for d in "${dirs[@]}" "$neutral"; do
        [ -d "$d" ] && any_dir=1
    done
    local prc=0
    if [ -f "$lib" ]; then
        # shellcheck source=guardrails/phi-egress-lib.sh
        # shellcheck disable=SC1091
        . "$lib"
        _guard_phi_dir_provable "$neutral" 2>/dev/null || prc=$?
    fi
    if [ "$any_dir" -eq 0 ] && [ ! -e "$neutral" ] && [ ! -L "$neutral" ] && [ "$prc" -ne 1 ]; then
        emit OK C27-guard-signals "no ${dirs[*]} (no phi-roots/egress-denylist declared here — skipped)"
        return
    fi
    if [ ! -f "$lib" ]; then
        emit WARN C27-guard-signals "$lib not found — cannot verify phi-roots/egress-denylist readability" "restore scripts/guardrails/phi-egress-lib.sh"
        return
    fi
    local name path bad="" unenforced urc=0
    unenforced="$(_guard_phi_unenforced_roots 2>/dev/null)" || urc=$?
    if [ "$urc" -eq 2 ]; then
        emit FAIL C27-guard-signals \
            "$neutral, a parent of it or a PHI list in it cannot be read, so it may name a root no guard enforces (no guard reads that dir yet)" \
            "make it a readable regular file, and keep every root in the old list under ${cfgdir}, the only list the guards read"
        return
    fi
    if [ -n "$unenforced" ]; then
        emit FAIL C27-guard-signals \
            "$(printf '%s\n' "$unenforced" | grep -c .) PHI root(s) under $neutral are NOT enforced, because no guard reads that dir yet and the old list does not cover them" \
            "add each root to the old list under ${cfgdir} as well, and keep it there: the guards read only that list"
        return
    fi
    for d in "${dirs[@]}"; do
        [ -d "$d" ] || continue
        for name in phi-roots egress-denylist; do
            path="$d/$name"
            [ -e "$path" ] || continue
            _guard_file_readable "$path" || bad="$bad $path"
        done
    done
    if [ -n "$bad" ]; then
        emit WARN C27-guard-signals \
            "PHI guard signal exists but is not a readable regular file:$bad — the guard fails closed on this (denies every corpus), but is inert as a SALUS-classification signal until fixed" \
            "make the listed path(s) a readable regular file (e.g. chmod +r, or replace a directory/special file with a plain text file)"
        return
    fi
    local old_only=""
    for name in phi-roots egress-denylist; do
        [ -e "$neutral/$name" ] && continue
        for d in "${dirs[@]}"; do
            [ -n "$(_guard_phi_list_entries "$d/$name" 2>/dev/null)" ] && old_only="$old_only $d/$name"
        done
    done
    if [ -n "$old_only" ]; then
        emit WARN C27-guard-signals \
            "PHI list(s) exist only under the old path:$old_only — the old path stays authoritative: every guard reads it and no guard reads $neutral yet. Do NOT move or remove it" \
            "no action is needed: the old path stays in use until a himmel update moves the guards to $neutral (docs/internals/egress-matrix.md)"
        return
    fi
    emit OK C27-guard-signals "phi-roots/egress-denylist under ${dirs[*]} (where present) are readable regular files"
}

_c29_argv_n_value() {
    local f="$1" prev="" cur
    [ -r "$f" ] || return 0
    while IFS= read -r -d '' cur; do
        if [ "$prev" = "-n" ]; then
            printf '%s' "$cur"
            return 0
        fi
        prev="$cur"
    done < "$f"
}

_c29_table() {
    local d pid ppid comm stat
    if [ "$1" = ps ]; then
        "$c29_ps" -ww -axo pid=,ppid=,comm= 2>/dev/null
        return 0
    fi
    for d in "$c29_proc"/[0-9]*; do
        [ -r "$d/comm" ] || continue
        pid="${d##*/}"
        comm=""
        IFS= read -r comm < "$d/comm" 2>/dev/null || [ -n "$comm" ] || continue
        ppid=0
        if [ -r "$d/stat" ]; then
            stat=""
            IFS= read -r -d '' stat < "$d/stat" 2>/dev/null
            read -r _ ppid _ <<< "${stat##*) }"
        fi
        printf '%s %s %s\n' "$pid" "${ppid:-0}" "$comm"
    done
}

_c29_roots() {
    awk '{ c = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", c); sub(/.*\//, "", c)
           par[$1] = $2; if (c == "claude") cl[$1] = 1 }
         END { for (p in cl) { a = par[p]; anc = 0
                 for (d = 0; d < 64 && (a in par) && a + 0 > 1; d++) {
                     if (a in cl) { anc = 1; break }
                     a = par[a] }
                 if (!anc) print p } }' | sort -n
}

_c29_environ() {
    if [ "$1" = proc ]; then
        [ -r "$c29_proc/$2/environ" ] || return 1
        tr '\0' '\n' < "$c29_proc/$2/environ" 2>/dev/null
        return
    fi
    local args full
    args="$("$c29_ps" -ww -o command= -p "$2" 2>/dev/null)" || return 1
    full="$("$c29_ps" -E -ww -o command= -p "$2" 2>/dev/null)" || return 1
    case "$full" in "$args"*) ;; *) return 1 ;; esac
    printf '%s\n' "${full#"$args"}" | tr ' ' '\n'
}

_c29_flags() {
    _c29_environ "$1" "$2" | grep -E '^(CLAUDE_CODE_CHILD_SESSION|CLAUDE_CODE_FORCE_SESSION_PERSISTENCE|CLAUDE_PID)='
}

_c29_headless() {
    local w a1="" a2="" a3="" n=0
    if [ "$1" = proc ]; then
        [ -r "$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh" ] && {
            # shellcheck source=lib/chokepoint-seam-guard.sh
            . "$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh"
            _csg_is_bg_service "$c29_proc" "$2" && return 0
        }
        [ -r "$c29_proc/$2/cmdline" ] || return 1
        while IFS= read -r -d '' w; do
            case "$w" in -p | --print) return 0 ;; esac
        done < "$c29_proc/$2/cmdline"
        return 1
    fi
    for w in $("$c29_ps" -ww -o command= -p "$2" 2>/dev/null); do
        n=$((n+1))
        case $n in 2) a1="$w" ;; 3) a2="$w" ;; 4) a3="$w" ;; esac
        case "$w" in -p | --print) return 0 ;; esac
    done
    [ "$a1" = daemon ] && [ "$a2" = run ] && return 0 # t13b-ok: matches an argv word to skip an existing claude daemon, starts none
    [ "$a2" = daemon ] && [ "$a3" = run ] && return 0 # t13b-ok: matches an argv word to skip an existing claude daemon, starts none
    return 1
}

check_c29() {
    local c29_proc="${HIMMEL_DOCTOR_PROC:-/proc}" c29_ps="${HIMMEL_DOCTOR_PS:-ps}"
    local src c29_pid c29_environ c29_name rows="" n=0
    if [ -d "$c29_proc" ]; then
        src="proc"
    elif "$c29_ps" -E -ww -o command= -p "$$" >/dev/null 2>&1; then
        src="ps"
    else
        emit OK C29-child-session "no procfs and no ps -E on this platform — child-session launcher scan skipped"
        return
    fi
    for c29_pid in $(_c29_table "$src" | _c29_roots); do
        _c29_headless "$src" "$c29_pid" && continue
        c29_environ="$(_c29_flags "$src" "$c29_pid")" || continue
        grep -q '^CLAUDE_CODE_CHILD_SESSION=1$' <<< "$c29_environ" || continue
        grep -q '^CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=.' <<< "$c29_environ" && continue
        if [ "$src" = proc ]; then
            c29_name="$(_c29_argv_n_value "$c29_proc/$c29_pid/cmdline")"
            c29_name="${c29_name:-unnamed}"
        else
            c29_name="tty $("$c29_ps" -o tty= -p "$c29_pid" 2>/dev/null | tr -d ' ')"
        fi
        n=$((n+1))
        rows="$rows$(printf '       · pid %s (%s)' "$c29_pid" "$c29_name")
"
    done
    local app_n=0 app_rows="" app_pids="" app_seen="" app_names="" app_pid app_bundle app_env app_cpid
    if [ "$src" = ps ]; then
        app_pids=" $(_c29_table ps | awk '{ print $1 }' | tr '\n' ' ')"
        while IFS=$'\t' read -r app_pid app_bundle; do
            [ -n "$app_pid" ] || continue
            case "$app_seen" in *"|$app_bundle|"*) continue ;; esac
            app_env="$(_c29_flags ps "$app_pid")" || continue
            grep -q '^CLAUDE_CODE_CHILD_SESSION=1$' <<< "$app_env" || continue
            grep -q '^CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=.' <<< "$app_env" && continue
            app_cpid="$(grep -m1 '^CLAUDE_PID=' <<< "$app_env")"
            app_cpid="${app_cpid#CLAUDE_PID=}"
            case "$app_pids" in *" $app_cpid "*) [ -n "$app_cpid" ] && continue ;; esac
            app_seen="$app_seen|$app_bundle|"
            app_n=$((app_n+1))
            app_names="${app_names:+$app_names, }$app_bundle"
            app_rows="$app_rows$(printf '       · pid %s (%s)' "$app_pid" "$app_bundle")
"
        done < <(_c29_table ps | awk '{ c = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", c)
                 i = index(c, ".app/"); if (!i) next
                 b = substr(c, 1, i - 1); sub(/.*\//, "", b)
                 printf "%s\t%s\n", $1, b }' | sort -n)
    fi
    if [ "$n" -eq 0 ] && [ "$app_n" -eq 0 ]; then
        emit OK C29-child-session "no claude child-session launchers missing persistence"
        return
    fi
    if [ "$n" -gt 0 ]; then
        emit WARN C29-child-session \
            "$n running claude session(s) launched as a child session; transcript not saved" \
            "relaunch through: env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 claude ... (macOS: a GUI app can carry the marker too — quit the terminal AND the launcher that opened it, e.g. Raycast, and reopen both from the Dock)"
        printf '%s' "$rows"
    fi
    if [ "$app_n" -gt 0 ]; then
        emit WARN C29-child-session \
            "$app_n Mac app(s) still carry a closed claude's session marker; every claude started from them saves no transcript: $app_names (SCRUM-2)" \
            "quit the app and reopen it from the Dock"
        printf '%s' "$app_rows"
    fi
}

check_c30() {
    local systemctl_bin="${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}" unit="telegram-bridge.service"
    if ! command -v "$systemctl_bin" >/dev/null 2>&1; then
        emit OK C30-bridge-liveness "no systemctl on this host — no systemd-unit bridge persistence to check here (a scheduled-task equivalent, if any, is C24's concern, not this check's)"
        return
    fi
    local unit_state
    unit_state="$(_systemd_user_unit_state "$systemctl_bin" "$unit" --reason)"
    case "$unit_state" in
        enabled) : ;;
        unknown:*)
            emit INFO C30-bridge-liveness "${unit_state#unknown: } — bridge-liveness check skipped (not evidence the unit is absent)" "verify manually: $systemctl_bin --user is-enabled $unit"
            return
            ;;
        notfound)
            emit OK C30-bridge-liveness "no $unit installed on this host — no bridge persistence to check"
            return
            ;;
        *)
            emit OK C30-bridge-liveness "$unit is installed but not enabled — no bridge persistence armed, nothing to check" \
                "systemctl --user enable $unit   # if this was meant to run — an OPERATOR decision, this check never enables it"
            return
            ;;
    esac
    local mainpid mainpid_rc nrestarts nrestarts_rc
    mainpid="$("$systemctl_bin" --user show "$unit" -p MainPID --value 2>/dev/null)"
    mainpid_rc=$?
    if [ "$mainpid_rc" -ne 0 ]; then
        emit INFO C30-bridge-liveness "$unit is enabled but its MainPID query failed (systemctl exit $mainpid_rc) — bridge-liveness undetermined, not evidence it is down" \
            "verify manually: $systemctl_bin --user show $unit -p MainPID --value"
        return
    fi
    case "$mainpid" in
        ''|*[!0-9]*)
            emit INFO C30-bridge-liveness "$unit is enabled but its MainPID query returned an unreadable value ('$mainpid') — bridge-liveness undetermined, not evidence it is down" \
                "verify manually: $systemctl_bin --user show $unit -p MainPID --value"
            return
            ;;
    esac
    if [ "$mainpid" -eq 0 ] || ! kill -0 "$mainpid" 2>/dev/null; then
        emit WARN C30-bridge-liveness "$unit MainPID=$mainpid — armed but not running" \
            "systemctl --user status $unit   # inspect; to restart: bash scripts/handover/chief-kit/restart-telegram-bridge.sh (this check never restarts it)"
        return
    fi
    nrestarts="$("$systemctl_bin" --user show "$unit" -p NRestarts --value 2>/dev/null)"
    nrestarts_rc=$?
    local nrestarts_unreadable=0
    if [ "$nrestarts_rc" -ne 0 ]; then
        nrestarts=""
    else
        case "$nrestarts" in ''|*[!0-9]*) nrestarts=""; nrestarts_unreadable=1 ;; esac
    fi
    if [ -n "$nrestarts" ]; then
        emit OK C30-bridge-liveness "$unit is running (pid $mainpid, $nrestarts restart(s) so far)"
    elif [ "$nrestarts_unreadable" -eq 1 ]; then
        emit OK C30-bridge-liveness "$unit is running (pid $mainpid, no usable restart count — NRestarts query returned a non-numeric value)"
    else
        emit OK C30-bridge-liveness "$unit is running (pid $mainpid, restart count unknown — NRestarts query failed)"
    fi
}

check_c97_codex_mcp_literal_key() {
    local codex_home="${CODEX_HOME:-${HOME:-}/.codex}"
    local cfg="$codex_home/config.toml"

    if [ ! -f "$cfg" ]; then
        emit OK C97-codex-mcp-literal-key "no codex config at $cfg — nothing to check"
        return
    fi
    if [ ! -r "$cfg" ]; then
        local cfg_unread_q; cfg_unread_q=$(printf '%q' "$cfg")
        emit INFO C97-codex-mcp-literal-key "$cfg exists but is not readable — literal MCP keys undetermined" \
            "chmod +r $cfg_unread_q   # or re-run this check as the file's owner"
        return
    fi
    local pairs
    pairs=$(awk '
        function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
        function unq(s,   c) {
            s = trim(s); c = substr(s, 1, 1)
            if ((c == "\"" || c == "\047") && substr(s, length(s), 1) == c && length(s) >= 2) s = substr(s, 2, length(s) - 2)
            return s
        }
        function split_header_segments(h,   i, c, q, cur) {
            nseg = 0; cur = ""; q = ""
            for (i = 1; i <= length(h); i++) {
                c = substr(h, i, 1)
                if (q == "") {
                    if (c == "\"" || c == "\047") { q = c; cur = cur c }
                    else if (c == ".") { seg[++nseg] = unq(cur); cur = "" }
                    else cur = cur c
                } else { if (c == q) q = ""; cur = cur c }
            }
            seg[++nseg] = unq(cur)
        }
        function secret_name(n) { n = toupper(n); return (n ~ /_(KEY|TOKEN|SECRET)$/) }
        function hit(srv, var) { if (secret_name(var) && !(srv SUBSEP var in seen)) { seen[srv SUBSEP var] = 1; print srv "\t" var } }
        function is_plain_text_value(v,   c, rest) {
            v = trim(v); c = substr(v, 1, 1)
            if (c == "\"" || c == "\047") {
                if (substr(v, 2, 1) != c) return 1
                if (substr(v, 3, 1) == c) rest = (substr(v, 4, 3) == c c c) ? trim(substr(v, 7)) : "x"
                else rest = trim(substr(v, 3))
                return !(rest == "" || substr(rest, 1, 1) == "#")
            }
            sub(/[ \t]*#.*$/, "", v)
            return v != ""
        }
        function read_key_value(line,   i, c, q, eq) {
            q = ""; eq = 0
            for (i = 1; i <= length(line); i++) {
                c = substr(line, i, 1)
                if (q == "") { if (c == "\"" || c == "\047") q = c; else if (c == "=") { eq = i; break } }
                else if (c == q) q = ""
            }
            if (!eq) return 0
            k = unq(substr(line, 1, eq - 1)); v = substr(line, eq + 1)
            return 1
        }
        function scan_inline_env(srv, s,   i, c, q, st, key, val, n) {
            s = trim(s)
            if (substr(s, 1, 1) != "{") return
            s = substr(s, 2); st = "key"; key = ""; val = ""; q = ""
            n = length(s)
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (q != "") {
                    if (q == "\"" && c == "\\") { c = c substr(s, i + 1, 1); i++ }
                    else if (c == q) q = ""
                    if (st == "key") key = key c; else val = val c
                    continue
                }
                if (c == "\"" || c == "\047") { q = c; if (st == "key") key = key c; else val = val c; continue }
                if (st == "key") {
                    if (c == "=") { st = "val"; val = "" }
                    else if (c == "," || c == "}") { key = "" }
                    else key = key c
                } else if (c == "," || c == "}") {
                    if (is_plain_text_value(val)) hit(srv, unq(key))
                    st = "key"; key = ""; val = ""
                    if (c == "}") return
                } else val = val c
            }
        }
        { sub(/\r$/, "") }
        /^[ \t]*\[\[/ { mode = ""; next }
        /^[ \t]*\[/ {
            h = $0; sub(/^[ \t]*\[/, "", h); sub(/\][ \t]*(#.*)?$/, "", h)
            split_header_segments(h); mode = ""
            if (seg[1] == "mcp_servers" && nseg == 2) { mode = "srv"; srvname = seg[2] }
            else if (seg[1] == "mcp_servers" && nseg == 3 && seg[3] == "env") { mode = "env"; srvname = seg[2] }
            next
        }
        mode == "env" && /^[ \t]*[^# \t]/ { if (read_key_value($0) && is_plain_text_value(v)) hit(srvname, k); next }
        mode == "srv" && /^[ \t]*[^# \t]/ { if (read_key_value($0) && k == "env") scan_inline_env(srvname, v) }
    ' "$cfg")
    local scan_rc=$?
    if [ "$scan_rc" -ne 0 ]; then
        emit INFO C97-codex-mcp-literal-key "scan failed (awk exit $scan_rc) on $cfg — literal MCP keys undetermined"
        return
    fi
    if [ -z "$pairs" ]; then
        emit OK C97-codex-mcp-literal-key "codex config at $cfg holds no literal key, token or secret value in an MCP env table"
        return
    fi
    local cfg_q list="" srv var first_srv="" first_var=""
    cfg_q=$(printf '%q' "$cfg")
    while IFS=$'\t' read -r srv var; do
        [ -n "$srv" ] || continue
        [ -n "$first_srv" ] || { first_srv="$srv"; first_var="$var"; }
        list="${list:+$list, }[mcp_servers.$srv] $var"
    done <<< "$pairs"
    emit WARN C97-codex-mcp-literal-key "codex config at $cfg keeps a plain-text secret in an MCP env table: $list — anything that reads the home directory reads it, and a config backup carries it" \
        "write each value to a 0600 file ~/.config/himmel/mcp-secrets/<server>/<VAR> (e.g. .../$first_srv/$first_var), set the server's command to node with args [$REPO_ROOT/scripts/mcp/secret-launch.mjs, <server>, <the real command>, <its args>], keep only non-secret variables in the env table of $cfg_q, restart Codex, then rotate the key — the doctor does not edit codex config"
}

check_c99_gemini_local() {
    local rule="$REPO_ROOT/.agents/rules/graphify.md" cfg="$REPO_ROOT/.gemini/settings.json" stale=0 node_bin rc
    if [ -f "$rule" ] && grep -Eq "(^|[[:space:]\`])graphify[[:space:]]+(query|explain|path|build|update|scan)([[:space:]\`]|$)" "$rule"; then
        emit WARN C99-gemini-local "stale .agents/rules/graphify.md recommends bare graphify" \
            "use bash scripts/graphify/worker-graph.sh for repository structure; review the local rule manually"
        stale=1
    fi
    if [ -f "$cfg" ] && ! git -C "$REPO_ROOT" ls-files --error-unmatch -- .gemini/settings.json >/dev/null 2>&1; then
        if ! node_bin="$(resolve_node 2>/dev/null)"; then
            emit INFO C99-gemini-local "node unavailable -- untracked .gemini/settings.json paths not checked"
            return 0
        fi
        "$node_bin" - "$cfg" <<'JS'
const { readFileSync, existsSync } = require('node:fs');
let config;
try { config = JSON.parse(readFileSync(process.argv[2], 'utf8')); }
catch { process.exit(2); }
let broken = false;
function inspect(value) {
    if (!value || typeof value !== 'object') return;
    for (const [key, item] of Object.entries(value)) {
        if (key === 'command' && typeof item === 'string') {
            const match = item.trim().match(/^(?:"([^"]+)"|'([^']+)'|(\S+))/);
            const executable = match?.slice(1).find(Boolean) || '';
            if (/(^|[/\\])graphify\.exe$/i.test(executable) ||
                (/^(\/|[A-Za-z]:[/\\])/.test(executable) && !existsSync(executable))) broken = true;
        }
        inspect(item);
    }
}
inspect(config);
process.exit(broken ? 1 : 0);
JS
        rc=$?
        if [ "$rc" = 1 ]; then
            emit WARN C99-gemini-local "untracked .gemini/settings.json has obsolete graphify.EXE or missing executable paths" \
                "review the local hook paths manually; use the guarded Antigravity T3 lane"
            stale=1
        elif [ "$rc" != 0 ]; then
            emit INFO C99-gemini-local "cannot parse untracked .gemini/settings.json -- paths not checked"
            return 0
        fi
    fi
    [ "$stale" = 1 ] || emit OK C99-gemini-local "no stale local Gemini rules or hook paths"
}

check_c98_wrapped_window() {
    local min bucket root slug common repo rows rc pid name doc docs=() dated=() aged=() g now mt kind lingering="" unread=""
    min="${HIMMEL_DOCTOR_WRAPPED_MIN:-15}"
    case "$min" in ''|*[!0-9]*) min=15 ;; esac
    min=$((10#$min))
    bucket="${HIMMEL_BUCKET_DIR:-}"
    if [ -z "$bucket" ]; then
        load_dotenv --root "$REPO_ROOT" HANDOVER_DIR USER_SLUG >/dev/null 2>&1 || true
        root="$(doctor_handover_root 2>/dev/null)" || root=""
        # shellcheck source=lib/user-slug.sh
        # shellcheck disable=SC1091
        slug="$(cd "$REPO_ROOT" 2>/dev/null && . "$SELF_DIR/lib/user-slug.sh" && user_slug 2>/dev/null)" || slug=""
        common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
        if [ -n "$common" ]; then repo="$(basename "$(dirname "$common")")"; else repo="$(basename "$REPO_ROOT")"; fi
        [ -z "$root" ] || [ -z "$slug" ] || bucket="$root/$slug/$repo"
    fi
    if [ -z "$bucket" ] || [ ! -d "$bucket" ]; then
        emit INFO C98-wrapped-window "no handover bucket resolved${bucket:+ ($bucket is not a directory)} -- wrapped windows not checked"
        return 0
    fi
    # shellcheck source=lanes/lib/claude-sessions.sh
    # shellcheck disable=SC1091
    . "$SELF_DIR/lanes/lib/claude-sessions.sh" || { emit INFO C98-wrapped-window "cannot load claude-sessions.sh -- wrapped windows not checked"; return 0; }
    rows="$(claude_sessions 2>/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ] && { [ "$rc" -ne 3 ] || [ -z "$rows" ]; }; then
        emit INFO C98-wrapped-window "the live session census failed (rc $rc) -- wrapped windows not checked"
        return 0
    fi
    [ "$rc" -eq 0 ] || unread="the census could not read every live session"
    while IFS=$'\t' read -r pid name _; do
        case "$pid" in ''|'#'*) continue ;; esac
        [[ $name =~ ^(.+)-r[0-9]+$ ]] && name="${BASH_REMATCH[1]}"
        case "$name" in ''|.*|*[!A-Za-z0-9._#+-]*) continue ;; esac
        doc="$bucket/$name.md"
        if [ ! -f "$doc" ]; then
            dated=()
            for g in "$bucket/$name"-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].md; do [ ! -f "$g" ] || dated+=("$g"); done
            [ "${#dated[@]}" -ne 1 ] || doc="${dated[0]}"
        fi
        [ -f "$doc" ] && [ ! -L "$doc" ] || continue
        case " ${docs[*]-} " in *" $doc "*) continue ;; esac
        docs+=("$doc")
    done <<< "$rows"
    now="$(date +%s)"
    aged=()
    for doc in ${docs[@]+"${docs[@]}"}; do
        [ -r "$doc" ] || { unread="${unread:+$unread; }cannot read $doc"; continue; }
        mt="$(stat -c %Y "$doc" 2>/dev/null || stat -f %m "$doc" 2>/dev/null)" || mt=""
        case "$mt" in
            ''|*[!0-9]*) unread="${unread:+$unread; }cannot read the age of $doc" ;;
            *) [ $(( now - mt )) -lt $(( min * 60 )) ] || aged+=("$doc") ;;
        esac
    done
    docs=(${aged[@]+"${aged[@]}"})
    if [ "${#docs[@]}" -gt 0 ]; then
        while IFS=$'\t' read -r kind doc; do
            [ -n "$doc" ] || continue
            bash "$SELF_DIR/handover/queue-lock.sh" status "$doc" </dev/null >/dev/null 2>&1 || continue
            lingering="${lingering:+$lingering, }$(basename "$doc" .md) ($kind)"
        done <<< "$(awk '
            function emit() { if (l ~ /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?WRAPPED([^A-Za-z0-9_]|$)/) print kind "\t" f }
            FNR == 1 { if (f != "") emit(); f = FILENAME; kind = ($0 ~ / — CHIEF — /) ? "chief" : "worker"; r = 0; seen = 0; fence = ""; l = "" }
            /^ {0,3}(```|~~~)/ { d = $0; sub(/^ */, "", d); d = substr(d, 1, 3); if (fence == "") fence = d; else if (d == fence) fence = ""; next }
            fence != "" { next }
            /^## Results([ \t]|$)/ { r = 1; seen = 1; next }
            /^## / { r = seen && ($0 ~ /^## (Chief|Console) Rulings([ \t]|$)/); next }
            r && /^- ([0-9]?[0-9]:[0-9][0-9][ \t]+)?(\*\*)?(WRAPPED|READY|RESOLVED|BLOCKED|HALTED|FINDING|LIVE|PARKED-BANK|PARKED-USAGE|RESUMED)([^A-Za-z0-9_]|$)/ { l = $0 }
            END { if (f != "") emit() }' "${docs[@]}" 2>/dev/null)"
    fi
    if [ -z "$lingering" ] && [ -n "$unread" ]; then
        emit INFO C98-wrapped-window "no wrapped, lock-free window found past $min min, but not every session was read ($unread) -- not judged clean"
        return 0
    fi
    if [ -z "$lingering" ]; then
        emit OK C98-wrapped-window "no wrapped, lock-free chief or worker window in $bucket has stayed open past $min min"
        return 0
    fi
    emit WARN C98-wrapped-window "wrapped, lock-free window(s) still open past $min min: $lingering -- each idle window still draws the subscription budget" \
        "for each: bash $REPO_ROOT/scripts/handover/chief-kit/close-wrapped-worker.sh --check [--chief for a chief] $bucket/<name>.md, then the same without --check; a chief's waiter closes these on its own each sample, so check that one is armed"
}

check_c124_vm_orphan() {
    local lease="${HIMMEL_DOCTOR_VMLEASE:-$REPO_ROOT/scripts/vm/vm-lease.sh}" bound="${HIMMEL_DOCTOR_VMLEASE_TIMEOUT:-75}"
    local out rc=0 vm state a b c owned="" bad="" line
    if [ -z "$_TIMEOUT_BIN" ]; then
        emit INFO C124-vm-orphan "VM orphans not checked: no timeout or gtimeout on PATH"
        return 0
    fi
    out="$("$_TIMEOUT_BIN" -k 5 "$bound" bash "$lease" status 2>/dev/null </dev/null)" || rc=$?
    if [ "$rc" -eq 5 ]; then
        line="$(sed -n 's/^# skipped //p' <<<"$out" | head -n 1)"
        emit INFO C124-vm-orphan "VM orphans not checked: ${line:-skipped}"
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        case "$rc" in 124 | 137) line="the ${bound} s bound was hit" ;; *) line="vm-lease.sh status exited $rc" ;; esac
        emit WARN C124-vm-orphan "test VMs could not be read ($line) -- VBoxManage is there, so running VMs are not being monitored" \
            "bash $REPO_ROOT/scripts/vm/vm-lease.sh status   # run it alone and read its error"
        return 0
    fi
    while read -r vm state a b c; do
        [ -n "$vm" ] || continue
        case "$vm" in \#*) continue ;; esac
        case "$state" in
            owned) owned="$owned${owned:+, }$vm ($b, $c)" ;;
            orphan) bad="$bad${bad:+, }$vm ($a, $b)" ;;
            *) bad="$bad${bad:+, }$vm (unknown $a)" ;;
        esac
    done <<<"$out"
    if [ -n "$bad" ]; then
        emit WARN C124-vm-orphan "test VM(s) running with no confirmed owner (an orphan, or an owner that could not be read): $bad" \
            "read an unknown one with \`bash $REPO_ROOT/scripts/vm/vm-lease.sh status\`; hold an orphan with \`bash $REPO_ROOT/scripts/vm/vm-lease.sh take <vm> --operator --ttl <min>\`, or stop it"
    elif [ -n "$owned" ]; then
        emit OK C124-vm-orphan "every running test VM has an owner: $owned"
    else
        emit OK C124-vm-orphan "no test VM running"
    fi
}

check_c126_worktree_ceiling() {
    local lib="$REPO_ROOT/scripts/lib/worktree-ceiling.sh" ceiling alarm live
    [ -f "$lib" ] || return 0
    ceiling="$(bash "$lib" ceiling 2>/dev/null)" || ceiling=""
    alarm="$(bash "$lib" alarm 2>/dev/null)" || alarm=""
    live="$(bash "$lib" count --primary "$REPO_ROOT" 2>/dev/null)" || live=""
    case "$ceiling" in ''|*[!0-9]*) ceiling="" ;; esac
    case "$alarm" in ''|*[!0-9]*) alarm="" ;; esac
    case "$live" in ''|*[!0-9]*) live="" ;; esac
    if [ "$(bash "$lib" enabled 2>/dev/null)" = disabled ]; then
        emit OK C126-worktree-ceiling "ceiling enforcement is off (.policy.workflowGuards.worktree_ceiling in ~/.himmel/config.json); ${live:-an unread number of} live worktrees"
    elif [ -z "$ceiling" ] || [ -z "$live" ]; then
        emit INFO C126-worktree-ceiling "the live worktree count or the ceiling could not be read" "bash scripts/lib/worktree-ceiling.sh count --primary $REPO_ROOT"
    elif [ "$live" -ge "$ceiling" ]; then
        emit WARN C126-worktree-ceiling "$live live worktrees, ceiling $ceiling (alarm ${alarm:-unreadable}): every worktree launch (Claude, T3, lane) is refused" "/clean, or raise .policy.HIMMEL_WORKTREE_CEILING in ~/.himmel/config.json (takes effect on the next launch)"
    elif [ -n "$alarm" ] && [ "$live" -ge "$alarm" ]; then
        emit WARN C126-worktree-ceiling "$live live worktrees, past the alarm $alarm (ceiling $ceiling)" "/clean, or raise .policy.HIMMEL_WORKTREE_ALARM in ~/.himmel/config.json"
    else
        emit OK C126-worktree-ceiling "$live live worktrees (alarm ${alarm:-unreadable}, ceiling $ceiling)"
    fi
}

check_c131_state_ledger() {
    local cli="$REPO_ROOT/scripts/state/himmel-state.mjs" dir="${HIMMEL_STATE_LEDGER_DIR:-}" bucket root slug common repo h out
    local present chain bad kind eid ahead lag oldest bage bname diverged sev why fix
    [ -f "$cli" ] || return 0
    if ! command -v node >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
        emit INFO C131-state-ledger "the state ledger was not checked: node and jq are both needed"
        return 0
    fi
    if [ -z "$dir" ]; then
        bucket="${HIMMEL_BUCKET_DIR:-}"
        if [ -z "$bucket" ]; then
            load_dotenv --root "$REPO_ROOT" HANDOVER_DIR USER_SLUG >/dev/null 2>&1 || true
            root="$(doctor_handover_root 2>/dev/null)" || root=""
            # shellcheck source=lib/user-slug.sh
            # shellcheck disable=SC1091
            slug="$(cd "$REPO_ROOT" 2>/dev/null && . "$SELF_DIR/lib/user-slug.sh" && user_slug 2>/dev/null)" || slug=""
            common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
            if [ -n "$common" ]; then repo="$(basename "$(dirname "$common")")"; else repo="$(basename "$REPO_ROOT")"; fi
            [ -z "$root" ] || [ -z "$slug" ] || bucket="$root/$slug/$repo"
        fi
        [ -z "$bucket" ] || dir="$bucket/state-ledger"
    fi
    if [ -z "$dir" ]; then
        emit INFO C131-state-ledger "no handover bucket resolved -- the state ledger was not checked"
        return 0
    fi
    if [ -f "${HOME:-}/.himmel/state/state-ledger.log" ] || "${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}" --user is-enabled --quiet himmel-state-ledger.timer >/dev/null 2>&1 </dev/null; then
        sev=FAIL why="" fix="bash scripts/state/state-ledger.sh run, and check the hourly state-ledger timer"
    else
        sev=WARN why="the hourly state-ledger cadence is not armed: " fix="arm the cadence: render scripts/station-ops/units/himmel-state-ledger.service and .timer into ~/.config/systemd/user and enable the timer"  # t13b-ok: doctor remediation hint string only, doctor starts nothing
    fi
    if ! h="$(node "$cli" health "$dir" 2>/dev/null)"; then
        if [ -f "${HIMMEL_STATE_DB_DIR:-${HOME:-}/.himmel/state/db}/himmel-state.db" ]; then
            emit "$sev" C131-state-ledger "${why}the state database or its export cannot be read" "node $cli health $dir"
        elif for out in "$dir"/events-*.jsonl; do [ -e "$out" ] || [ -L "$out" ]; done; then
            emit FAIL C131-state-db "the state database is missing and its export cannot be read: possibly a lost database" "restore the newest file in ~/.himmel/backups/state/, then see: node $cli health $dir"
        else
            emit INFO C131-state-ledger "the state ledger was not checked: himmel-state health failed" "node $cli health $dir"
        fi
        return 0
    fi
    out="$(printf '%s' "$h" | jq -r '[.db_present, .chain_ok, .first_bad, .exported_kind, .exported_id, .export_ahead, .lag_seconds, .oldest_unexported_ts, .backup_age_seconds, .newest_backup, .export_diverged] | map(if . == null then "-" else tostring end) | @tsv' 2>/dev/null)" || out=""
    if [ -z "$out" ]; then
        emit INFO C131-state-ledger "the state ledger was not checked: the health report could not be read"
        return 0
    fi
    IFS=$'\t' read -r present chain bad kind eid ahead lag oldest bage bname diverged <<< "$out"
    if [ "$present" != true ]; then
        if [ "$eid" = - ]; then
            emit INFO C131-state-db "no state database and no export: the state database is not set up"
        elif [ "$kind" = "state.disable" ]; then
            emit OK C131-state-db "the state database is absent and its last exported event is state.disable: a rollback, not a loss"
        else
            emit FAIL C131-state-db "the state database is missing and its export ends at event $eid ($kind), not a disable: a lost database, never a rollback" "restore the newest file in ~/.himmel/backups/state/ (himmel-state rebuild $dir only checks the export, it writes no database)"
        fi
        return 0
    fi
    emit OK C131-state-db "the state database is present"
    if [ "$chain" = true ]; then emit OK C131-state-chain "the event chain verifies"
    else emit FAIL C131-state-chain "the event chain is broken at event $bad" "restore the newest backup in ~/.himmel/backups/state/, then run himmel-state verify"; fi
    if [ "$ahead" = true ]; then
        emit FAIL C131-state-export "the export ends at event $eid, past the end of the database: this database is older than its export" "run himmel-state rebuild $dir to compare, then restore the right copy"
    elif [ "$diverged" = true ]; then
        emit FAIL C131-state-export "the export ends at event $eid but the database holds a different event there: this is another database or an older copy than the one exported" "run himmel-state rebuild $dir to compare, then restore the right copy"
    elif [ "${lag:-0}" -gt 3600 ]; then
        emit "$sev" C131-state-export "${why}the export lags the database by $((lag / 60)) minutes (oldest unexported event at $oldest, limit 60)" "$fix"
    else
        emit OK C131-state-export "the export is $((${lag:-0} / 60)) minutes behind the database (limit 60)"
    fi
    if [ "$bname" = - ]; then
        emit "$sev" C131-state-backup "${why}no state database backup exists" "$fix"
    elif [ "$bage" -gt 7200 ]; then
        emit "$sev" C131-state-backup "${why}the newest state database backup is $((bage / 60)) minutes old (limit 120): $bname" "$fix"
    else
        emit OK C131-state-backup "the newest state database backup is $((bage / 60)) minutes old (limit 120)"
    fi
}

c100_python_error() {
    local text="${1:-}" last
    last="$(printf '%s\n' "$text" | awk 'NF { l = $0 } END { print l }' | tr '\t\r' '  ' | cut -c1-300)"
    printf 'BAD\tpython3 failed: %s\n' "${last:-no error text}"
}

check_c100_fleet() {
    local root anchor anchors=() n=0 cap=50 tb="" t secs picked kind manifest out rc a b c d h found=0 read_all=1 ackcmd=() legacy_n legacy_docs answer_reader held
    load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
    root="$(doctor_handover_root 2>/dev/null)" || root=""
    if [ -z "$root" ] || [ ! -d "$root" ]; then
        emit INFO C100-fleet "no handover root resolved -- fleet attempts not checked"
        return 0
    fi
    for anchor in "$root"/*/*/fleet-control.json; do
        [ -f "$anchor" ] || continue
        anchors+=("$anchor")
    done
    if [ "${#anchors[@]}" -eq 0 ]; then
        emit INFO C100-fleet "no fleet-control.json under $root -- no fleet to check"
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        emit WARN C100-fleet "python3 not on PATH -- fleet attempts not read" "install python3; the fleet runtime is a python script"
        return 0
    fi
    for t in ${HIMMEL_DOCTOR_TIMEOUT_BINS:-timeout gtimeout}; do
        tb="$(command -v "$t" 2>/dev/null)" && break
        tb=""
    done
    if [ -z "$tb" ]; then
        emit WARN C100-fleet "no timeout or gtimeout binary -- fleet attempts not read, since an unbounded read could hang the doctor" "on macOS: brew install coreutils"
        return 0
    fi
    secs="${HIMMEL_DOCTOR_FLEET_TIMEOUT:-20}"
    case "$secs" in ''|*[!0-9]*) secs=20 ;; esac
    secs=$((10#$secs)); [ "$secs" -gt 0 ] || secs=20
    if [ -n "${HIMMEL_DOCTOR_FLEET_ACK:-}" ]; then ackcmd=("$HIMMEL_DOCTOR_FLEET_ACK"); else ackcmd=(python3 -I "$SELF_DIR/lib/fleet_runtime.py"); fi
    for anchor in "${anchors[@]}"; do
        n=$((n + 1))
        if [ "$n" -gt "$cap" ]; then
            emit WARN C100-fleet "${#anchors[@]} fleets under $root; only the first $cap were read" "move wrapped fleets out of $root"
            read_all=0
            break
        fi
        picked="$(python3 -I - "$anchor" 2>&1 <<'PY'
import glob, json, os, sys
anchor = sys.argv[1]
try:
    with open(anchor) as stream:
        control = json.load(stream)
    attempts = control.get('attempts') or {}
    manifest = ''
    records = list(attempts.values()) if isinstance(attempts, dict) else []
    records.reverse()
    for record in records:
        path = record.get('manifest') if isinstance(record, dict) else None
        if isinstance(path, str) and os.path.isfile(path):
            manifest = path
            break
    if not manifest:
        listed = sorted(glob.glob(os.path.join(os.path.dirname(anchor), '*.fleet.json')))
        manifest = listed[0] if len(listed) == 1 else ''
    print('MANIFEST\t' + manifest if manifest else ('NOMANIFEST' if attempts else 'SKIP'))
except (OSError, ValueError, AttributeError) as error:
    print('BAD\t' + str(error).replace('\n', ' '))
PY
)" || picked="$(c100_python_error "$picked")"
        picked="${picked##*$'\n'}"
        kind="${picked%%$'\t'*}"; manifest="${picked#*$'\t'}"
        case "$kind" in
            SKIP) continue ;;
            NOMANIFEST)
                emit WARN C100-fleet "cannot read fleet attempts for $anchor: its attempts name no manifest that exists and the bucket does not hold exactly one *.fleet.json" \
                    "the attempts there cannot be listed; read $anchor by eye, and settle none by hand-editing it"
                found=1; continue ;;
            BAD)
                emit WARN C100-fleet "cannot read fleet attempts for $anchor: $manifest"
                found=1; continue ;;
        esac
        out="$("$tb" -k 2 "$secs" "${ackcmd[@]}" ack --read-only --manifest "$manifest" 2>/dev/null </dev/null)"; rc=$?
        if [ "$rc" -ne 0 ]; then
            emit WARN C100-fleet "cannot read fleet attempts for $anchor: the read-only ack exited $rc$([ "$rc" -ne 124 ] || printf ' (no answer within %ss)' "$secs")"
            found=1; continue
        fi
        answer_reader="$(cat <<'PY'
import glob, os, re, sys, json

def readable(path):
    return os.path.isfile(path) and os.access(path, os.R_OK)

def archived_copy(doc):
    if not isinstance(doc, str) or not doc or '\x00' in doc or os.path.lexists(doc):
        return None
    parent, name = os.path.split(doc)
    archive = os.path.join(parent, 'archive')
    for month in sorted(glob.glob(os.path.join(glob.escape(archive), '*'))):
        path = os.path.join(month, name)
        if re.fullmatch(r'[0-9]{4}-(0[1-9]|1[0-2])', os.path.basename(month)) and readable(path):
            return path
    return None

def clean(value):
    text = str(value).replace('\x00', '\\0').replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
    return text or '-'

try:
    data = json.loads(sys.stdin.read())
except ValueError as error:
    print('BAD\t' + clean('the answer is not JSON (%s)' % error))
    sys.exit(0)
if not isinstance(data, dict) or data.get('managed') is not True:
    print('BAD\t' + clean('the answer says the fleet is not managed or is not an object'))
    sys.exit(0)
for key in ('unknown', 'legacy_unknown', 'launched'):
    if not isinstance(data.get(key), list) or not all(isinstance(item, dict) for item in data[key]):
        print('BAD\t' + clean('%s is not a list of records' % key))
        sys.exit(0)
for item in data['unknown']:
    hint = item.get('settle_hint')
    print('\t'.join(['UNKNOWN', clean(item.get('attempt_id')), clean(item.get('name')), clean(item.get('doc')),
                     clean(hint.get('text') if isinstance(hint, dict) else 'no settle hint')]))
for item in data['legacy_unknown']:
    print('\t'.join(['LEGACY', clean(item.get('doc')), clean(item.get('label')), clean(item.get('attempt_id'))]))
for item in data['launched']:
    doc = item.get('doc')
    moved = archived_copy(doc)
    if moved:
        print('\t'.join(['MOVED', clean(item.get('attempt_id')), clean(item.get('name')), clean(moved)]))
    elif not isinstance(doc, str) or '\x00' in doc or not readable(doc):
        print('\t'.join(['UNREAD', clean(item.get('attempt_id')), clean(item.get('name')), clean(doc)]))
PY
)"
        picked="$(python3 -I -c "$answer_reader" <<< "$out" 2>&1)" || picked="$(c100_python_error "$picked")"
        legacy_n=0; legacy_docs=""
        held="the attempt still holds a family slot; the end refuses while the worker lives (owner, session or a process carrying the attempt id); release it by its id with: bash $(printf '%q' "$SELF_DIR/handover/chief-kit/fleet-manifest.sh") attempt end $(printf '%q' "$manifest") --attempt-id"
        while IFS=$'\t' read -r a b c d h; do
            case "$a" in
                '') ;;
                BAD) emit WARN C100-fleet "cannot read fleet attempts for $anchor: $b"; found=1 ;;
                UNKNOWN) emit WARN C100-fleet "fleet attempt $b ($c, $d) is unknown: $h" \
                             "read the hint; a settle is typed by the chief, never by hand-editing $anchor"; found=1 ;;
                LEGACY) legacy_n=$((legacy_n + 1)); [ "$legacy_n" -gt 3 ] || legacy_docs="$legacy_docs${legacy_docs:+, }$b ($c)"; found=1 ;;
                UNREAD) emit WARN C100-fleet "launched fleet attempt $b ($c) names a doc that cannot be read: $d" \
                            "$held $(printf '%q' "$b") --reason <word>"; found=1 ;;
                MOVED) emit WARN C100-fleet "launched fleet attempt $b ($c) never ended, and its document was already moved to $d" \
                           "$held $(printf '%q' "$b") --reason <word>"; found=1 ;;
            esac
        done <<< "$picked"
        if [ "$legacy_n" -gt 0 ]; then
            emit WARN C100-fleet "$legacy_n fleet $([ "$legacy_n" -eq 1 ] && echo row || echo rows) in $anchor held by a legacy registration that is not proven wrapped; first: $legacy_docs" \
                "check each worker, then retire its row with fleet-manifest.sh remove"
        fi
    done
    if [ "$found" -eq 0 ] && [ "$read_all" -eq 1 ]; then
        emit OK C100-fleet "no fleet attempt is unknown across ${#anchors[@]} fleet(s) under $root"
    fi
}

check_c35() {
    local vbm="${VBOXMANAGE_PATH:-/usr/bin/VBoxManage}"
    if ! command -v "$vbm" >/dev/null 2>&1 && [ ! -x "$vbm" ]; then
        emit INFO C35-vm-ar "VBoxManage not found at '$vbm' — scripts/vm/after-report.sh will refuse and name the host after-report invocation instead" \
            "install VirtualBox, or set VBOXMANAGE_PATH to its VBoxManage binary"
        return
    fi
    local venv_py="${HIMMEL_VM_PYTHON:-$HOME/.himmel/vm-venv/bin/python}"
    if [ ! -x "$venv_py" ]; then
        emit WARN C35-vm-ar "VBoxManage is present but the VM venv python ($venv_py) is missing — scripts/vm/after-report.sh needs it to drive scripts/lib/vbox.py's clone/restore/boot lifecycle" \
            "python3 -m venv ~/.himmel/vm-venv   # or set HIMMEL_VM_PYTHON at an existing python3"
        return
    fi
    local timeout_bin
    timeout_bin="$(command -v timeout 2>/dev/null)" || timeout_bin=""
    local list_vms_rc=0
    if [ -n "$timeout_bin" ]; then
        "$timeout_bin" 10 "$vbm" list vms >/dev/null 2>&1 || list_vms_rc=$?
    else
        "$vbm" list vms >/dev/null 2>&1 || list_vms_rc=$?
    fi
    if [ "$list_vms_rc" -ne 0 ]; then
        if [ -n "$timeout_bin" ] && [ "$list_vms_rc" -eq 124 ]; then
            emit WARN C35-vm-ar "VBoxManage ($vbm) 'list vms' timed out after 10s — VBoxSVC is likely wedged; after-report runs will fail over to the host lock" \
                "restart the VirtualBox service (VBoxSVC) or reboot, then check the VirtualBox install / vboxdrv kernel module"
        elif [ -z "$timeout_bin" ]; then
            emit WARN C35-vm-ar "VBoxManage ($vbm) did not answer 'list vms' (no 'timeout' binary present to cap this call, so a wedged VBoxSVC could have hung here indefinitely instead) — after-report runs will fail over to the host lock" \
                "check the VirtualBox install / vboxdrv kernel module; install coreutils' timeout for hang protection on this check"
        else
            emit WARN C35-vm-ar "VBoxManage ($vbm) did not answer 'list vms' — after-report runs will fail over to the host lock" \
                "check the VirtualBox install / vboxdrv kernel module"
        fi
        return
    fi
    if [ -z "${VBOXMANAGE_PATH:-}" ] && [ "${HIMMEL_VM_AR_LIVE:-0}" != "1" ]; then
        emit INFO C35-vm-ar "VBoxManage + venv python present, but scripts/vm/after-report.sh will still refuse an unset VBOXMANAGE_PATH without HIMMEL_VM_AR_LIVE=1 set for that invocation (by design: a real VM run is opt-in) — set it for a real run"
        return
    fi
    emit OK C35-vm-ar "VM after-report runner reachable (VBoxManage + venv python present, opt-in guard satisfied for this environment)"
}

check_c32() {
    local marker="# himmel-main-ref-transaction-v1"

    local hooks_dir="${HIMMEL_DOCTOR_MAIN_REF_HOOKS_DIR:-}"
    if [ -z "$hooks_dir" ]; then
        local hooks_dir_raw
        hooks_dir_raw=$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-path hooks 2>/dev/null) || hooks_dir_raw=""
        case "$hooks_dir_raw" in
            /*|[A-Za-z]:[/\\]*) hooks_dir="$hooks_dir_raw" ;;
            *) hooks_dir="" ;;
        esac
    fi

    if [ -z "$hooks_dir" ]; then
        if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
            emit WARN C32-main-ref-guard "inside a git repo, but could not resolve an absolute hooks directory (git rev-parse --path-format=absolute --git-path hooks did not return a usable absolute path -- this needs git >= 2.31; this station's git may be older) -- treating as UNVERIFIED, not protecting" \
                "upgrade git to >= 2.31 and re-run himmel-doctor; if the git version is already >= 2.31, run: git -C $REPO_ROOT rev-parse --path-format=absolute --git-path hooks   # and report what it prints"
        else
            emit OK C32-main-ref-guard "not inside a git repo — nothing to check"
        fi
        return
    fi
    local hook_path="$hooks_dir/reference-transaction"
    if [ -f "$hook_path" ] && grep -Fq "$marker" "$hook_path"; then
        if [ ! -x "$hook_path" ]; then
            emit WARN C32-main-ref-guard "reference-transaction guard installed at $hook_path but is NOT EXECUTABLE — git silently ignores a non-executable hook on Unix, so this is currently NOT protecting main" \
                "chmod +x $hook_path   # or re-run: bash $REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh"
            return
        fi
        local target_path
        if [ "${HIMMEL_DOCTOR_MAIN_REF_TARGET+set}" = "set" ]; then
            target_path="$HIMMEL_DOCTOR_MAIN_REF_TARGET"
        else
            target_path=$(git -C "$REPO_ROOT" config --local --get himmel-main-ref.target 2>/dev/null) || target_path=""
        fi
        if [ -z "$target_path" ]; then
            emit WARN C32-main-ref-guard "reference-transaction guard installed at $hook_path but no target is configured (git config himmel-main-ref.target is unset) — treating as UNVERIFIED, not protecting" \
                "bash $REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh   # re-run to configure the target"
            return
        fi
        if [ ! -f "$target_path" ] || [ ! -r "$target_path" ]; then
            emit WARN C32-main-ref-guard "reference-transaction guard installed at $hook_path but its configured target check script is missing/unreadable/not-a-regular-file ($target_path) — the shim fails OPEN (silently NOT protecting main) rather than bricking every ref update" \
                "bash $REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh   # re-run from a checkout that still has scripts/hooks/check-main-ref-transaction.sh"
            return
        fi
        emit OK C32-main-ref-guard "main-branch reference-transaction guard installed ($hook_path)"
        return
    fi
    if [ -f "$hook_path" ]; then
        emit WARN C32-main-ref-guard "a reference-transaction hook exists at $hook_path but is NOT Himmel's main-branch reference-transaction guard — a --no-verify commit/push to main would not be refused, and the installer will not overwrite it" \
            "merge scripts/hooks/check-main-ref-transaction.sh into $hook_path manually, or remove the foreign hook and re-run: bash $REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh"
        return
    fi
    emit WARN C32-main-ref-guard "main-branch reference-transaction guard NOT installed at $hook_path — a --no-verify commit/push directly to main would not be refused" \
        "bash $REPO_ROOT/scripts/hooks/install-main-ref-transaction.sh"
}

DOCTOR_C33_CADENCE_INTERVAL_S=$((6 * 3600))

_c33_epoch() {
    date -d "$1" +%s 2>/dev/null || date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null  # gnu-ok: GNU date -d is paired with the BSD date -j fallback on this same line
}

_c33_age_human() {
    local s="$1"
    if [ "$s" -ge 86400 ]; then printf '%dd' $((s / 86400));
    elif [ "$s" -ge 3600 ]; then printf '%dh' $((s / 3600));
    else printf '%dm' $((s / 60)); fi
}

_c33_alert_delivery() {
    local mark="${HOME:-}/.himmel/state/cadence-alert-send-failed" what
    [ -s "$mark" ] || return 0
    what="$(tail -n 1 "$mark" 2>/dev/null | tr -d '\r')"
    emit WARN C33-alert-delivery "a cadence failure alert could not be delivered to Telegram (last: $what) -- a failed worker may have gone unannounced" "check the Telegram sender (scripts/luna/vault-stall-alert.sh), then rm $mark"
}

doctor_handover_root() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        handover_root 2>/dev/null
    else
        (cd "$REPO_ROOT" 2>/dev/null && handover_root 2>/dev/null)
    fi
}

_c33_ledger_lock() {
    local cfg="${HIMMEL_API_CREDIT_CONFIG:-${HOME:-}/.himmel/state/api-credit/config.json}" ledger lock mtime age
    ledger="$(jq -r '.ledger_path // empty' "$cfg" 2>/dev/null | tr -d '\r')"
    lock="$ledger.lock"
    [ -n "$ledger" ] && [ -d "$lock" ] || return 1
    mtime="$(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null)" || return 1
    age=$(($(date -u +%s) - mtime))
    [ "$age" -gt 60 ] || return 1
    printf '%s, age %s' "$lock" "$(_c33_age_human "$age")"
}

_c33_graph_size() {
    local out="${HIMMEL_DOCTOR_GRAPH_OUT:-$REPO_ROOT/graphify-out}" line
    line="$(python3 "$SELF_DIR/graphify/graph-size.py" check "$out" 2>/dev/null)" || { emit WARN C33-graph-size "graph size not compared: graph-size.py failed" "bash scripts/himmel-update.sh"; return 0; }
    [ -n "$line" ] || return 0
    local what="graph shrunk" when="if the shrink was wanted"
    case "$line" in "the size record"*) what="graph size unknown" when="to replace the record" ;; esac
    emit WARN C33-graph-size "$what: $line" "$when: bash $(printf '%q' "$SELF_DIR")/graphify/check-graph-freshness.sh --out $(printf '%q' "$out") --accept-size   # if not, rebuild the graph; bash scripts/graphify/check-graph-freshness.sh --out <same dir> names how"
}

_c33_station_delivery() {
    local mark="${STATION_CHECK_STATE_DIR:-${HOME:-}/.himmel/state/station-checks}/undelivered" why
    [ -s "$mark" ] || [ -d "$mark" ] || return 0
    if ! why="$(head -n 1 "$mark" 2>/dev/null)"; then
        [ -e "$mark" ] || return 0
        why="the undelivered station finding mark cannot be read ($mark)"
    fi
    why="$(printf '%s' "$why" | tr -d '\r')"
    [ -n "$why" ] || return 0
    emit WARN C33-alert-delivery "$why" "register the running chief (chief-target.sh) or read ${HOME:-}/.claude/state-feed-cadence/state-feed-cadence.log"
}

check_c33_graph_stale() {
    local root ledger
    _c33_alert_delivery
    _c33_station_delivery
    _c33_graph_size
    load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
    if ! root="$(doctor_handover_root)" || [ -z "$root" ]; then
        if [ -z "${HANDOVER_DIR:-}" ] && [ ! -e "$REPO_ROOT/handovers" ] && [ ! -L "$REPO_ROOT/handovers" ] && [ "$(install_answer '.handover.mode')" = inline ]; then
            emit OK C33-graph-stale "graph-cadence: inline handover configured (the repo-local handovers/ dir is created on the first handover write) — no ledger yet"
            return
        fi
        emit WARN C33-graph-stale "graph-cadence: handover root is broken (HANDOVER_DIR unresolvable) — graph-cadence.sh refuses to run against it, so no ledger can be written and staleness cannot be determined (this is NOT the same as healthy, nor the same as not yet armed)" "fix HANDOVER_DIR (see /handover-setup); the armed cadence's next fire then writes the ledger (bash scripts/luna/graphmap-cadence.sh status shows the armed task)"
        return
    fi
    ledger="$root/.graph-cadence/ledger.jsonl"
    if [ ! -f "$ledger" ]; then
        emit OK C33-graph-stale "graph-cadence: ledger absent ($ledger) — cadence not yet armed or has not fired"
        return
    fi
    local last_line tail_rc=0
    last_line="$(tail -n 1 "$ledger" 2>/dev/null)" || tail_rc=$?
    if [ "$tail_rc" -ne 0 ]; then
        emit WARN C33-graph-stale "graph-cadence: ledger exists at $ledger but could not be READ (tail exited $tail_rc -- permissions or I/O), so staleness cannot be determined (this is NOT the same as healthy)" "check the ledger's permissions and ownership: ls -l $ledger"
        return
    fi
    if [ -z "$last_line" ]; then
        emit OK C33-graph-stale "graph-cadence: ledger present but empty — cadence has not completed a run yet"
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        emit WARN C33-graph-stale "graph-cadence: jq not on PATH -- cannot read the ledger's last row, so staleness cannot be determined (this is NOT the same as healthy)" "install jq"
        return
    fi
    local behind action ts age_s age_human
    behind="$(printf '%s' "$last_line" | jq -r '.merges_behind // "?"' 2>/dev/null)"
    action="$(printf '%s' "$last_line" | jq -r '.action // "?"' 2>/dev/null)"
    ts="$(printf '%s' "$last_line" | jq -r '.ts // empty' 2>/dev/null)"
    age_human="unknown"
    local now_epoch ts_epoch stale_on_age=0 age_undetermined=1
    now_epoch="$(date -u +%s)"
    if [ -n "$ts" ] && ts_epoch="$(_c33_epoch "$ts")" && [ -n "$ts_epoch" ]; then
        age_undetermined=0
        age_s=$((now_epoch - ts_epoch))
        [ "$age_s" -ge 0 ] || age_s=0
        age_human="$(_c33_age_human "$age_s")"
        [ "$age_s" -gt $((3 * DOCTOR_C33_CADENCE_INTERVAL_S)) ] && stale_on_age=1
    fi
    if [ "$action" = "failed" ]; then
        local err why head_txt fail_remedy lock_now lock_age
        err="$(printf '%s' "$last_line" | jq -r '.error // empty' 2>/dev/null)"
        why="$(printf '%s' "$err" | sed -n 's/.*(refused: \([^)]*\)).*/\1/p' | head -n 1)"
        fail_remedy="read the failing fire in the publish task's run log (bash scripts/luna/graphmap-cadence.sh status names it); once its cause is fixed, the armed cadence's next --semantic fire retries"
        if [ -n "$why" ]; then
            why=" (refused: $why)"
        elif [ -n "$err" ]; then
            case "$err" in
                *"no account has room"*) why=" (no API account has credit room)" ;;
                *"credit exhausted"*) why=" (API credit exhausted)" ;;
                *) why=" (${err:0:160})" ;;
            esac
            case "$err" in
                *"no account has room"*|*"credit exhausted"*)
                    fail_remedy="no single command fixes a credit refusal: an API account needs credit room again (top it up or wait for its grant to reset, see docs/internals/api-lane.md); the armed cadence's next --semantic fire then submits the batch -- a run without --semantic only records a skipped row and hides this failure" ;;
            esac
        fi
        case "$err" in
            *"no account has room"*|*"ledger-locked-or-unwritable"*)
                if lock_now="$(_c33_ledger_lock)"; then
                    why=" (credit ledger locked: $lock_now)"
                    fail_remedy="clear the lock before topping up any account; it is on disk now and may not be what failed that fire, so if the next fire still reports no room, check credit. The next ledger call reclaims an empty lock with no running holder once it is older than the call timeout (HIMMEL_API_CALL_TIMEOUT_S, default 3600s); for any other lock, with no other API-lane job running, confirm the process in the lock's .pid file is not running, then remove the lock folder (docs/internals/api-lane.md)"
                else
                    case "$err" in
                        *"ledger-locked-or-unwritable"*)
                            lock_age="$(printf '%s' "$err" | sed -n 's/.*\.lock age \([0-9][0-9]*s\),.*/\1/p' | head -n 1)"
                            if [ -n "$lock_age" ]; then
                                why=" (credit ledger locked at that fire: lock age $lock_age; no lock older than 60s found now)"
                            else
                                why=" (credit ledger locked or unwritable at that fire: lock age not recorded; no lock older than 60s found now)"
                            fi
                            fail_remedy="that fire could not use the ledger, which says nothing about credit: the armed cadence's next --semantic fire retries; if it fails the same way, check that the ledger folder is writable (docs/internals/api-lane.md)" ;;
                    esac
                fi ;;
        esac
        head_txt="graph stale: $behind commits behind main"
        [ "$behind" = "?" ] && head_txt="graph publish failed (commits behind main not recorded)"
        emit WARN C33-graph-stale "$head_txt / last cadence run $age_human ago FAILED$why" "$fail_remedy"
        return
    fi
    if [ "$stale_on_age" -eq 1 ]; then
        emit WARN C33-graph-stale "graph stale: $behind commits behind main / last cadence run $age_human ago (no run in over 3x the armed interval)" "check that the publish task is still armed and firing (bash scripts/luna/graphmap-cadence.sh status shows its next run and run log); a run without --semantic only records a skipped row and hides this"
        return
    fi
    case "$action" in
        skipped|refreshed|published|published-channel|merged)
            if [ "$age_undetermined" -eq 1 ]; then
                emit WARN C33-graph-stale "graph-cadence: last ledger row (action=$action) has a missing or unparseable timestamp -- its age cannot be established, so staleness cannot be ruled out (this is NOT the same as healthy)" "inspect $ledger directly"
            else
                emit OK C33-graph-stale "graph stale: $behind commits behind main / last cadence run $age_human ago (action=$action)"
            fi
            ;;
        *)
            emit WARN C33-graph-stale "graph-cadence: last ledger row's action is unrecognized or undetermined ('$action') -- the row may be malformed/unparseable; staleness cannot be established from it (this is NOT the same as healthy)" "inspect $ledger directly"
            ;;
    esac
}

_c34_subagent_guard_registered() {
    command -v jq >/dev/null 2>&1 || return 1
    jq -e --arg pat 'guard-subagent-model\.sh' '
        (.hooks.PreToolUse // [])
        | any(
            (.matcher // "") as $m
            | ($m | split("|") | any(. == "Agent"))
            and ((.hooks // []) | any(.command // "" | test($pat)))
          )
    ' "$1" >/dev/null 2>&1
}

check_c34() {
    local hooks_json="$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json"
    local subagent_guard="$REPO_ROOT/scripts/hooks/guard-subagent-model.sh"
    local impl_guard="$REPO_ROOT/scripts/hooks/guard-implementor-dispatch.sh"
    local ctx_fill="$REPO_ROOT/scripts/context-fill.sh"
    local lift_lib="$REPO_ROOT/scripts/lib/usage-lift.sh"
    # shellcheck disable=SC1090
    if [ -r "$lift_lib" ] && . "$lift_lib"; then
        if usage_lift_valid; then
            local followed=""
            [ "${USAGE_LIFT_FOLLOWED:-false}" = true ] && followed=", followed"
            emit OK C34-cost-guards "lift set and VALID (standing=${USAGE_LIFT_STANDING:-false}${followed})"
        elif [ "${USAGE_LIFT_REASON:-unknown}" != missing ]; then
            local remedy="operator: inspect usage-lift.sh show; clear or re-set"
            case "${USAGE_LIFT_REASON:-unknown}" in
                cache-account) remedy="the usage cache is still the old login's: force a refresh (running-a-chief.md, account switch step 3)" ;;
                account) remedy="a one-window lift does not follow an account switch (or the login cannot be read): the operator re-sets it, or clear it" ;;
                set_by) remedy="the standing lift was not set by this user (or was set with USER unset): the operator re-runs set --standing once" ;;
            esac
            emit WARN C34-cost-guards "lift set but INVALID: ${USAGE_LIFT_REASON:-unknown}" "$remedy"
        fi
    fi

    if [ -r "$subagent_guard" ] && [ -f "$hooks_json" ] && _c34_subagent_guard_registered "$hooks_json"; then
        emit OK C34-cost-guards "guard-subagent-model.sh exists and is registered under PreToolUse/Agent in hooks.json"
    else
        local missing=""
        [ -r "$subagent_guard" ] || missing="${missing}scripts/hooks/guard-subagent-model.sh missing or unreadable; "
        if [ ! -f "$hooks_json" ]; then
            missing="${missing}hooks.json not found at $hooks_json; "
        elif ! command -v jq >/dev/null 2>&1; then
            missing="${missing}jq not on PATH — cannot verify its PreToolUse/Agent registration in hooks.json; "
        elif ! jq -e . "$hooks_json" >/dev/null 2>&1; then
            missing="${missing}hooks.json does not parse as JSON; "
        elif ! _c34_subagent_guard_registered "$hooks_json"; then
            missing="${missing}not registered under a PreToolUse entry whose matcher includes Agent in marketplace/plugins/himmel-ops/hooks/hooks.json; "
        fi
        emit WARN C34-cost-guards "guard-subagent-model.sh is not fully wired (${missing%; })" \
            "see scripts/hooks/guard-subagent-model.sh and its Agent-matcher entry in marketplace/plugins/himmel-ops/hooks/hooks.json"
    fi

    if [ -r "$impl_guard" ] && grep -q 'seven_day' "$impl_guard" 2>/dev/null; then
        emit OK C34-cost-guards "guard-implementor-dispatch.sh is weekly (seven_day)-bank-aware"
    else
        emit WARN C34-cost-guards "guard-implementor-dispatch.sh does not mention seven_day — the dispatch gate is five-hour-blind" \
            "update himmel so the guard reads both the five_hour and seven_day bank windows (scripts/hooks/guard-implementor-dispatch.sh)"
    fi

    if [ -r "$ctx_fill" ] && grep -q -- '--warn-at' "$ctx_fill" 2>/dev/null; then
        emit OK C34-cost-guards "context-fill.sh supports --warn-at (handover-fill nudge)"
    else
        emit INFO C34-cost-guards "context-fill.sh does not support --warn-at yet — workers get no handover-fill nudge" \
            "update himmel to get context-fill.sh --warn-at N (default 50)"
    fi
}

check_c36_stray_tmp_git() {
    local tmp_git="" tmp_git_q=""
    tmp_git="${TMPDIR:-/tmp}/.git"
    tmp_git_q="$(printf '%q' "$tmp_git")"

    if [ ! -e "$tmp_git" ]; then
        emit OK C36-stray-tmp-git "no stray .git at the system temp dir root ($tmp_git)"
        return
    fi
    if [ ! -d "$tmp_git" ]; then
        emit WARN C36-stray-tmp-git "$tmp_git exists but is not a directory — investigate by hand before removing anything" \
            "ls -la $tmp_git_q"
        return
    fi
    if [ -z "$(ls -A "$tmp_git" 2>/dev/null)" ]; then
        emit WARN C36-stray-tmp-git "stray EMPTY .git directory at $tmp_git — block-edit-on-main walks up from every edited path under the system temp dir, finds it, and fails closed station-wide with \"cannot determine branch for '$(dirname "$tmp_git")' - refusing to evaluate\"" \
            "rmdir $tmp_git_q"
    else
        emit WARN C36-stray-tmp-git "stray NON-EMPTY .git directory at $tmp_git — same station-wide block-edit-on-main failure as an empty one, but its contents were left in place, NOT deleted" \
            "inspect $tmp_git_q by hand before removing anything"
    fi
}

check_c37_vendored_skill_dupes() {
    local node_bin
    if ! node_bin="$(resolve_node 2>/dev/null)"; then
        emit INFO C37-vendored-skill-dupes "no node found -- vendored-skill overlap check skipped"
        return
    fi
    local detector="$REPO_ROOT/scripts/lanes/vendored-skill-dupes.mjs"
    if [ ! -f "$detector" ]; then
        emit INFO C37-vendored-skill-dupes "scripts/lanes/vendored-skill-dupes.mjs not found -- check skipped"
        return
    fi

    local out rc
    out="$("$node_bin" "$detector" --json 2>/dev/null)"; rc=$?
    case "$rc" in
        0) emit OK C37-vendored-skill-dupes "no lean-skills@himmel / upstream-plugin overlap"; return ;;
        10) : ;;
        2) emit INFO C37-vendored-skill-dupes "a settings layer is unreadable/unparseable -- vendored-skill overlap check skipped"; return ;;
        *) emit INFO C37-vendored-skill-dupes "vendored-skill-dupes.mjs unavailable (rc=$rc) -- check skipped"; return ;;
    esac

    if ! command -v jq >/dev/null 2>&1 \
       || ! printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1; then
        emit INFO C37-vendored-skill-dupes "vendored-skill-dupes.mjs --json output unparsable -- check skipped"
        return
    fi
    local summary
    summary="$(printf '%s' "$out" | jq -r '[.[] | "\(.plugin) (\(.skills | length) skills)"] | join(", ")' 2>/dev/null)"
    emit WARN C37-vendored-skill-dupes "lean-skills@himmel overlaps with an enabled upstream plugin: $summary -- both copies are listed; prefer the upstream plugin (drop the local vendor) or disable it" \
        "node $detector"
}

check_c38_uv() {
    local uv_bin="${HIMMEL_DOCTOR_UV:-uv}"
    if command -v "$uv_bin" >/dev/null 2>&1; then
        emit OK C38-uv-graphify "uv on PATH (graphify can install/update via himmel-update)"
        return
    fi
    local hint
    case "$(uname -s 2>/dev/null || echo x)" in
        Darwin) hint="brew install uv" ;;
        *) hint="curl -LsSf https://astral.sh/uv/install.sh | sh" ;;
    esac
    emit WARN C38-uv-graphify "uv not on PATH — graphify is uv-managed and will never install/update (himmel-update reports 'graphify skipped uv missing')" \
        "$hint (see docs/setup/new-machine.md)"
}

check_c39_gtimeout_darwin() {
    if [ "$(uname -s 2>/dev/null || echo x)" != Darwin ]; then
        emit OK C39-gtimeout-darwin "not macOS — GNU timeout probe skipped"
        return
    fi
    local t
    for t in ${HIMMEL_DOCTOR_TIMEOUT_BINS:-timeout gtimeout}; do
        if command -v "$t" >/dev/null 2>&1 && "$t" -k 1 1 true >/dev/null 2>&1; then
            emit OK C39-gtimeout-darwin "functional GNU timeout found ($t)"
            return
        fi
    done
    emit WARN C39-gtimeout-darwin "no functional 'timeout' or 'gtimeout' on macOS — graph refresh (refresh-graph-map.sh) runs unbounded and skips its bounded pre-pull auto-commit/fetch" \
        "brew install coreutils (installs gtimeout; no PATH change needed — see docs/setup/new-machine.md)"
}

# Test seams: HIMMEL_DOCTOR_QMD_URL (default http://localhost:8181/mcp --
_c40_outage_alert() {
    bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" fail qmd-outage "the qmd server is not answering" "$HOME/.cache/qmd/mcp.log" \
        "connection refused on $1 although qmd is set up on this station; every qmd content search fails" \
        "check the log, then start it: bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" </dev/null >/dev/null 2>&1 || true  # t13b-ok: alert text naming the existing start script, starts nothing
}
_c40_outage_clear() {
    bash "$REPO_ROOT/scripts/luna/cadence-alert.sh" clear qmd-outage </dev/null >/dev/null 2>&1 || true
}
_c40_server_answered() {
    [ -n "$1" ] || { [ -n "$2" ] && [ "$2" != 000 ]; }
}
_c40_qmd_set_up() {
    if [ -n "${HIMMEL_DOCTOR_QMD_BIN:-}" ]; then
        command -v "$HIMMEL_DOCTOR_QMD_BIN" >/dev/null 2>&1
    elif [ -f "$REPO_ROOT/scripts/lib/qmd-bin.sh" ]; then
        # shellcheck disable=SC1090,SC1091
        ( . "$REPO_ROOT/scripts/lib/qmd-bin.sh" >/dev/null 2>&1; has_qmd )
    else
        command -v qmd >/dev/null 2>&1
    fi
}

check_c40_qmd_vec() {
    local url="${HIMMEL_DOCTOR_QMD_URL:-http://localhost:8181/mcp}"
    local curl_bin="${HIMMEL_DOCTOR_QMD_CURL:-curl}"
    local vec_timeout=30 init_timeout=10
    if [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}" ]; then
        emit INFO C40-qmd-vec "qmd off by operator (qmd-daemon-off flag) -- vector-health check skipped; turn on: bash marketplace/plugins/qmd/scripts/qmd-daemon-switch.sh on"
        return
    fi
    if [ -n "${HIMMEL_DOCTOR_QMD_INIT_TIMEOUT+x}" ] && [[ "$HIMMEL_DOCTOR_QMD_INIT_TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
        init_timeout="$HIMMEL_DOCTOR_QMD_INIT_TIMEOUT"
    fi
    if ! command -v "$curl_bin" >/dev/null 2>&1; then
        emit INFO C40-qmd-vec "curl not found -- qmd vector-health check skipped"
        return
    fi
    if ! command -v jq >/dev/null 2>&1; then
        emit INFO C40-qmd-vec "jq not found -- qmd vector-health check skipped (replies are classified from parsed JSON)"
        return
    fi

    local remedy="see the server log ~/.cache/qmd/mcp.log; restart the qmd server (stop the 'qmd mcp' process, then start a session; start command: see marketplace/plugins/qmd/README.md)"
    local sj="" node_bin="" qd_row="" qd_desired qd_actual qd_detail
    if [ -n "${DOCTOR_STATUS_JSON:-}" ]; then
        sj="$(cat "$DOCTOR_STATUS_JSON" 2>/dev/null)"
    elif node_bin="$(resolve_node 2>/dev/null)" && [ -f "$REPO_ROOT/scripts/himmelctl/bin.js" ]; then
        sj="$("$node_bin" "$REPO_ROOT/scripts/himmelctl/bin.js" status --json 2>/dev/null)"
    fi
    if [ -n "$sj" ]; then
        qd_row="$(printf '%s' "$sj" | jq -r '.items | arrays | [.[] | select(.id == "qmd-daemon")] | first // empty | "\(.desired)\t\(.actual)\t\(.detail // "")"' 2>/dev/null)" || qd_row=""
    fi
    if [ -n "$qd_row" ]; then
        IFS=$'\t' read -r qd_desired qd_actual qd_detail <<< "$qd_row"
        if [ "$qd_desired" = false ]; then
            emit INFO C40-qmd-vec "qmd daemon not wanted on this install (himmelctl status) -- vector-health check skipped"
            return
        fi
        case "$qd_actual" in
        absent)
            emit INFO C40-qmd-vec "no qmd server answering (himmelctl status qmd-daemon: ${qd_detail:-absent}) -- vector-health check skipped (qmd is optional)"
            return
            ;;
        degraded)
            case "$qd_detail" in
            *"bearer token"*) remedy="set QMD_HTTP_AUTH_FILE to the qmd server's token file (default ~/.config/qmd/http-token, mode 600); see marketplace/plugins/qmd/README.md" ;;
            esac
            emit WARN C40-qmd-vec "qmd daemon degraded (himmelctl status qmd-daemon): ${qd_detail:-no detail} -- vec search is not being served" "$remedy"
            case "$qd_detail" in
            *"is not answering on"*) _c40_outage_alert "$url" ;;
            *"HTTP "[1-9][0-9][0-9]* | *"NOT qmd"*) _c40_outage_clear ;;
            esac
            return
            ;;
        esac
    fi

    local init_payload='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"himmel-doctor","version":"1"}}}'
    local vec_payload='{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"query","arguments":{"searches":[{"type":"vec","query":"qmd semantic search health check"}],"limit":1,"rerank":false}}}'
    local init init_rc init_code=""
    local qd_tok qd_auth=()
    qd_tok="$(bash "$REPO_ROOT/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh" --token-for "$url" 2>/dev/null)" || qd_tok=""
    [ -n "$qd_tok" ] && qd_auth=(-q --noproxy '*' -g -K -)
    init="$("$curl_bin" ${qd_auth[@]+"${qd_auth[@]}"} -s -m "$init_timeout" -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$init_payload" "$url" 2>/dev/null < <(printf 'header = "Authorization: Bearer %s"\n' "$qd_tok" 2>/dev/null))"; init_rc=$?
    case "${init: -3}" in [0-9][0-9][0-9]) init_code="${init: -3}"; init="${init%???}" ;; esac
    if _c40_server_answered "$init" "$init_code"; then _c40_outage_clear; fi
    if [ -z "$init" ] && [ "$init_rc" -eq 28 ]; then
        emit WARN C40-qmd-vec "a process on $url accepted the connection but did not answer initialize within ${init_timeout}s -- the qmd server is wedged, vec search is not being served" "$remedy"
        return
    fi
    if [ -z "$init" ] && [ "$init_rc" -eq 7 ]; then
        if [ "${qd_actual:-}" = starting ]; then
            emit INFO C40-qmd-vec "the qmd server is starting on $url (himmelctl status: ${qd_detail:-starting}) -- vector-health check skipped, not a fault yet"
        elif _c40_qmd_set_up; then
            emit WARN C40-qmd-vec "the qmd server is not answering on $url (connection refused) although qmd is set up on this station -- every qmd content search fails until it is back" \
                "check ~/.cache/qmd/mcp.log, then start it: bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh"  # t13b-ok: doctor remedy text naming the existing script, starts nothing
            _c40_outage_alert "$url"
        else
            emit INFO C40-qmd-vec "no qmd server answering on $url -- vector-health check skipped (qmd is optional)"
        fi
        return
    fi
    case "$init_code" in
    401|403)
        local tok_state="none is readable"
        if [ -n "$qd_tok" ]; then
            tok_state="rejected the one read from the token file"
        elif [ -n "$(bash "$REPO_ROOT/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh" --token 2>/dev/null)" ]; then
            tok_state="the readable one was not sent (the URL is not a loopback address, or the token holds a character a curl config cannot carry)"
        fi
        emit WARN C40-qmd-vec "the qmd server on $url answered HTTP $init_code: it requires a bearer token and $tok_state -- vec search is not being served" \
            "set QMD_HTTP_AUTH_FILE to the qmd server's token file (default ~/.config/qmd/http-token, mode 600); see marketplace/plugins/qmd/README.md"
        return
        ;;
    esac
    if [ -z "$init" ]; then
        emit WARN C40-qmd-vec "a process on $url returned no usable initialize reply (curl rc=$init_rc, HTTP ${init_code:-unknown}) -- vec search is not being served" "$remedy"
        return
    fi
    local init_json server_name instr
    init_json="$(printf '%s\n' "$init" | sed -n 's/^data:[[:space:]]*//p')"
    [ -n "$init_json" ] || init_json="$init"
    server_name="$(printf '%s' "$init_json" | jq -r '.result.serverInfo.name // empty' 2>/dev/null)"
    if [ "$server_name" != "qmd" ]; then
        emit WARN C40-qmd-vec "a process on $url answers but it is NOT qmd (initialize reply has no qmd serverInfo) -- qmd vector search cannot work" \
            "free port 8181 (see marketplace/plugins/qmd/scripts/), then start a fresh session"
        return
    fi
    local qd_pidfile qd_stamp qd_pid
    qd_pidfile="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/mcp.pid"
    # shellcheck disable=SC1090
    qd_stamp="$( . "$REPO_ROOT/scripts/lib/qmd-bin.sh" >/dev/null 2>&1; _qmd_fork_dir )/.himmel-build-ok"
    qd_pid="$(head -n1 "$qd_pidfile" 2>/dev/null)"
    if [ -f "$qd_pidfile" ] && [ -f "$qd_stamp" ] && [ "$qd_pidfile" -ot "$qd_stamp" ] \
        && [ -n "$qd_pid" ] && kill -0 "$qd_pid" 2>/dev/null; then
        emit WARN C40-qmd-vec "the qmd daemon on $url is older than the installed qmd build (it started before $qd_stamp was written) -- it serves the old code from memory, so its vector-index status cannot be trusted" \
            "restart it onto the new build: bash marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh --recycle-if-stale $qd_stamp (stops only the process the pid file names, and only if that process is the HTTP server that wrote it; /himmel-ops:himmel-update runs the same command)"  # t13b-ok: doctor remedy text naming the existing script, starts nothing
        return
    fi
    instr="$(printf '%s' "$init_json" | jq -r '.result.instructions // ""' 2>/dev/null)"
    case "$instr" in
    *'No vector embeddings yet'*)
        emit WARN C40-qmd-vec "qmd has no vector index (no embeddings) -- every vec query returns nothing, only lex works" \
            "qmd embed"
        return
        ;;
    esac

    if [ -n "${HIMMEL_DOCTOR_QMD_VEC_TIMEOUT+x}" ]; then
        if [[ "$HIMMEL_DOCTOR_QMD_VEC_TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
            vec_timeout="$HIMMEL_DOCTOR_QMD_VEC_TIMEOUT"
        else
            emit INFO C40-qmd-vec "HIMMEL_DOCTOR_QMD_VEC_TIMEOUT='$HIMMEL_DOCTOR_QMD_VEC_TIMEOUT' is not a positive integer (0 would disable curl's timeout) -- using the default ${vec_timeout}s"
        fi
    fi
    local body rc start elapsed
    start=$SECONDS
    body="$("$curl_bin" ${qd_auth[@]+"${qd_auth[@]}"} -s -m "$vec_timeout" -X POST -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' -d "$vec_payload" "$url" 2>/dev/null < <(printf 'header = "Authorization: Bearer %s"\n' "$qd_tok" 2>/dev/null))"; rc=$?
    elapsed=$((SECONDS - start))
    if [ "$rc" -eq 28 ]; then
        emit WARN C40-qmd-vec "qmd server is up but a vector query timed out after ${vec_timeout}s -- vec search is silently down (keyword search may still work); the embedding backend is hung or cannot load its model" \
            "$remedy"
        return
    fi
    if [ "$rc" -ne 0 ]; then
        emit WARN C40-qmd-vec "qmd server dropped or cut off the vector probe (curl rc=$rc) -- vec search is not being served" "$remedy"
        return
    fi
    local body_json cls kind reason
    body_json="$(printf '%s\n' "$body" | sed -n 's/^data:[[:space:]]*//p')"
    [ -n "$body_json" ] || body_json="$body"
    cls="$(printf '%s' "$body_json" | jq -r '
        def oneline: gsub("\\s+"; " ");
        if type != "object" then "bad"
        elif (.error | type) == "object" then "rpcerr\t\(.error.message // "" | tostring | oneline)"
        elif (.result | type) == "object" and (.result.content | type) == "array" then
            if .result.isError == true then "toolerr\t\([.result.content[] | objects | .text? | strings] | first // "" | oneline)"
            elif .result.structuredContent.embedSkipped == true then "embedskip"
            else "ok" end
        else "bad" end' 2>/dev/null)" || cls=bad
    kind="${cls%%$'\t'*}"
    reason="${cls#*$'\t'}"
    case "$kind" in
    toolerr)
        emit WARN C40-qmd-vec "qmd vector query returned an error: ${reason:-unreadable tool error} -- vec search is not being served" "$remedy"
        return
        ;;
    embedskip)
        emit WARN C40-qmd-vec "qmd answered the vector probe without searching by meaning (embedSkipped): the embedder did not answer in time or is down -- vec search is not being served" "$remedy"
        return
        ;;
    rpcerr)
        emit WARN C40-qmd-vec "qmd vector query failed (JSON-RPC error): ${reason:-unreadable error} -- vec search is not being served" "$remedy"
        return
        ;;
    ok) ;;
    *)
        emit WARN C40-qmd-vec "qmd vector probe returned an unparseable reply (not a complete JSON-RPC result) -- vec search health could not be confirmed" "$remedy"
        return
        ;;
    esac
    emit OK C40-qmd-vec "qmd vector search served a probe query in ${elapsed}s ($url)"
    local pending
    pending="$(printf '%s' "$instr" | sed -n 's/.*Note: \([0-9][0-9]*\) documents need embedding.*/\1/p' | head -1)"
    if [ -n "$pending" ]; then
        local floor="${HIMMEL_DOCTOR_QMD_PENDING_WARN:-50}"
        [[ "$floor" =~ ^[1-9][0-9]*$ ]] || floor=50
        if [ "$((10#$pending))" -ge "$floor" ]; then
            emit WARN C40-qmd-vec "$pending docs not embedded, invisible to vec search" "bash scripts/luna/qmd-reindex.sh   # update + embed + cleanup"
        else
            emit INFO C40-qmd-vec "$pending documents are not yet embedded -- invisible to vec queries until embedded" "qmd embed"
        fi
    fi
}

_c45_rss_row() {
    local pidfile="${HIMMEL_DOCTOR_QMD_PIDFILE:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/mcp.pid}"
    local ps_bin="${HIMMEL_DOCTOR_QMD_PS:-ps}"
    local ceiling="${QMD_RSS_CEILING_MB:-4096}" pid row rss_kb etime rss_mb
    case "$ceiling" in ''|*[!0-9]*) ceiling=0 ;; esac
    ceiling=$((10#$ceiling))
    [ -f "$pidfile" ] || return 0
    pid="$(head -1 "$pidfile" 2>/dev/null | tr -d '[:space:]')"
    case "$pid" in ''|*[!0-9]*) return 0 ;; esac
    row="$("$ps_bin" -o rss= -o etime= -o args= -p "$pid" 2>/dev/null)" || return 0
    case "$row" in *qmd*mcp*) ;; *) return 0 ;; esac
    _C45_LIVE=1
    read -r rss_kb etime _ <<< "$row"
    case "$rss_kb" in ''|*[!0-9]*) return 0 ;; esac
    rss_mb=$((rss_kb / 1024))
    if [ "$ceiling" -gt 0 ] && [ "$rss_kb" -gt $((ceiling * 1024)) ]; then
        local fix="the qmd plugin's SessionStart hook recycles it on the next session start (log: ~/.cache/qmd/recycle.log); QMD_RSS_CEILING_MB tunes the ceiling"
        emit WARN C45-qmd-daemon "qmd daemon pid $pid: RSS $rss_mb MB, up $etime -- over the recycle ceiling $ceiling MB (vec queries degrade as it grows)" "$fix"  # t13b-ok: doctor report text, starts nothing
    else
        emit OK C45-qmd-daemon "qmd daemon pid $pid: RSS $rss_mb MB, up $etime (ceiling $ceiling MB)"  # t13b-ok: doctor report text, starts nothing
    fi
}

_c45_boot_unit() {
    local off="${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}"  # t13b-ok: names the qmd off flag only, starts nothing
    local sc="${HIMMEL_DOCTOR_QMD_SYSTEMCTL:-${QMD_SYSTEMCTL:-systemctl}}"
    local unit="qmd-daemon.service" out rc=0  # t13b-ok: names the boot unit only, starts nothing
    local fix
    fix="bash $(printf '%q' "${STATION_ROOT:-$REPO_ROOT}/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh") --install-boot-unit"  # t13b-ok: doctor remedy text naming the existing script, starts nothing
    if [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "$off" ]; then  # t13b-ok: reads the qmd off switch only, starts nothing
        emit OK C45-qmd-boot-unit "qmd is switched off by the operator (qmd-daemon.off) -- no boot unit wanted"  # t13b-ok: report text only, starts nothing
        return 0
    fi
    [ "${_C45_LIVE:-0}" = 1 ] || return 0
    [ "$(uname -s 2>/dev/null)" = Linux ] || return 0
    command -v "$sc" >/dev/null 2>&1 || { emit INFO C45-qmd-boot-unit "no systemctl on PATH -- boot unit $unit not checked"; return 0; }
    out="$("$sc" --user is-enabled "$unit" 2>&1)" || rc=$?
    if [ "$rc" -eq 0 ] && [ "$out" = enabled ]; then
        emit OK C45-qmd-boot-unit "$unit is enabled -- qmd comes back at login"
        return 0
    fi
    case "$out" in
        *"Failed to connect"*|*"not been booted"*|*"No medium found"*)
            emit INFO C45-qmd-boot-unit "the systemd user manager is not reachable -- boot unit $unit not checked"
            return 0 ;;
    esac
    emit WARN C45-qmd-boot-unit "qmd is running but $unit is not enabled for every boot (state: ${out:-unknown}) -- it will not start after a reboot or login" "$fix"
}

_c45_refresh() {
    _qmd_switched_off C45-qmd-refresh "age" && return 0
    [ "$_C45_LIVE" = 1 ] || return 0
    local idx="${HIMMEL_DOCTOR_QMD_INDEX:-${QMD_INDEX_PATH:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}}"
    [ -f "$idx" ] || return 0
    local ref="${QMD_REFRESH_STAMP:-$(dirname "$idx")/refresh-stamp}" mt status
    if [ ! -f "$ref" ] || [ "$idx" -nt "$ref" ]; then ref="$idx"; fi
    if [ -s "$idx-wal" ] && [ "$idx-wal" -nt "$ref" ]; then ref="$idx-wal"; fi
    mt="$(stat -L -c %Y "$ref" 2>/dev/null || stat -L -f %m "$ref" 2>/dev/null)" || return 0
    [ "$(($(date +%s) - mt))" -gt 172800 ] || return 0
    status="$(bash "$SELF_DIR/luna/qmd-cadence.sh" status 2>/dev/null)" || status=""
    if grep -Eq '^not armed[[:space:]]+HIMMEL-Qmd-Reindex([[:space:]]|$)' <<< "$status"; then
        emit WARN C45-qmd-refresh "the local qmd index is over two days old and no refresh is scheduled on this computer" \
            "bash scripts/luna/qmd-cadence.sh arm"
    elif grep -Eq '^ARMED[[:space:]]+HIMMEL-Qmd-Reindex([[:space:]]|$)' <<< "$status"; then
        emit OK C45-qmd-refresh "qmd refresh is scheduled on this computer"
    else
        emit INFO C45-qmd-refresh "could not read the qmd refresh schedule" "bash scripts/luna/qmd-cadence.sh status"
    fi
}

check_c45_qmd_daemon() {  # t13b-ok: doctor row that reads ps and systemctl is-enabled only, starts nothing
    _C45_LIVE=0
    _c45_rss_row
    _c45_boot_unit
    _c45_refresh
}

# While the operator has the notes search switched off, a check of it says so and judges nothing.
_qmd_switched_off() { # <check> <what is not judged>
    [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}" ] || return 1  # t13b-ok: reads the operator off flag, starts nothing
    emit INFO "$1" "the notes search is switched off on purpose, so its $2 is not judged"
}

check_c49_qmd_embed_model() {
    _qmd_switched_off C49-qmd-embed-model "embedding model" && return 0
    local idx="${HIMMEL_DOCTOR_QMD_INDEX:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}"
    local tool out rc=0 want have
    tool="$(dirname "${BASH_SOURCE[0]}")/luna/qmd-embed-model.sh"
    [ -f "$idx" ] && [ -f "$tool" ] || return 0
    out="$(bash "$tool" check --index "$idx" 2>&1)" || rc=$?
    case "$rc" in
        0) emit OK C49-qmd-embed-model "${out#qmd-embed-model: }" ;;
        3)
            want="$(printf '%s\n' "$out" | sed -n 's/^ *configured : //p')"
            have="$(printf '%s\n' "$out" | sed -n 's/^ *index has  : *//p')"
            emit WARN C49-qmd-embed-model "qmd index vectors come from '$have' but the configured embed model is '$want' -- vector search returns errors or garbage" \
                "bash scripts/luna/qmd-embed-model.sh check   # then reembed + swap, or set the config back (docs/internals/qmd-embed-model.md)" ;;
        *) emit INFO C49-qmd-embed-model "could not verify the qmd index's embed model (rc $rc) -- check skipped" ;;
    esac
}

check_c56_qmd_orphans() {
    _qmd_switched_off C56-qmd-orphans "orphan count" && return 0
    local idx="${HIMMEL_DOCTOR_QMD_INDEX:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}"
    local out line n pct rc=0
    local c56_secs="${HIMMEL_DOCTOR_QMD_TIMEOUT:-15}"
    case "$c56_secs" in ''|*[!0-9]*) c56_secs=15 ;; esac
    c56_secs=$((10#$c56_secs)); [ "$c56_secs" -gt 0 ] || c56_secs=15
    [ -f "$idx" ] || return 0
    if [ -n "${HIMMEL_DOCTOR_QMD_STATUS:-}" ]; then
        # shellcheck disable=SC1090,SC1091
        out="$( . "$REPO_ROOT/scripts/lib/qmd-bounded.sh" >/dev/null 2>&1 && QMD_KILL_GRACE_SECS=2 qmd_bounded "$c56_secs" "$HIMMEL_DOCTOR_QMD_STATUS" 2>/dev/null)" || rc=$?
    else
        # shellcheck disable=SC1090,SC1091
        out="$( . "$REPO_ROOT/scripts/lib/qmd-bin.sh" >/dev/null 2>&1 && QMD_TIMEOUT_SECS="$c56_secs" QMD_KILL_GRACE_SECS=2 qmd_cmd status 2>/dev/null)" || rc=$?
    fi
    if [ "$rc" -eq 124 ]; then
        emit WARN C56-qmd-orphans "qmd status did not answer within ${c56_secs}s -- orphan check skipped" \
            "bash scripts/lib/qmd-bounded.sh status   # a busy or wedged index; HIMMEL_DOCTOR_QMD_TIMEOUT=<secs> raises the bound"
        return 0
    fi
    [ "$rc" -eq 0 ] || return 0
    line="$(printf '%s\n' "$out" | grep -E '^ *Orphaned:' | head -1)"
    [ -n "$out" ] || return 0
    if [ -z "$line" ]; then
        emit OK C56-qmd-orphans "no orphaned embedding chunks"
        return 0
    fi
    n="$(printf '%s' "$line" | sed -n 's/^ *Orphaned: *\([0-9][0-9]*\) .*/\1/p')"
    pct="$(printf '%s' "$line" | sed -n 's/.*(\([0-9][0-9]*\)%).*/\1/p')"
    if [ -z "$n" ] || [ -z "$pct" ]; then
        emit INFO C56-qmd-orphans "could not parse qmd status's Orphaned line -- check skipped"
        return 0
    fi
    if [ "$((10#$pct))" -ge 5 ]; then
        emit WARN C56-qmd-orphans "$n orphaned embedding chunks ($pct %), cleanup missed" "bash scripts/luna/qmd-reindex.sh   # runs qmd cleanup"
    else
        emit INFO C56-qmd-orphans "$n orphaned embedding chunks ($pct %) -- below the 5 % WARN threshold"
    fi
}

check_c83_qmd_embed_backlog() {
    _qmd_switched_off C83-qmd-embed-backlog "backlog" && return 0
    local idx="${HIMMEL_DOCTOR_QMD_INDEX:-${QMD_INDEX_PATH:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}}"
    local f="${HIMMEL_DOCTOR_QMD_REINDEX_STATE:-$(dirname "$idx")/reindex-state}"
    local rc remaining err ts
    [ -f "$f" ] || return 0
    rc="$(sed -n 's/^rc=//p' "$f" | head -1)"
    remaining="$(sed -n 's/^remaining=//p' "$f" | head -1)"
    err="$(sed -n 's/^last_error=//p' "$f" | head -1)"
    ts="$(sed -n 's/^ts=//p' "$f" | head -1)"
    if [ "$rc" = 0 ]; then
        emit OK C83-qmd-embed-backlog "the last qmd reindex${ts:+ ($ts)} embedded every content hash"
        return 0
    fi
    case "$remaining" in
        ''|*[!0-9]*) remaining="remaining hash count unknown" ;;
        *) remaining="$remaining unique hashes still lack vectors" ;;
    esac
    emit WARN C83-qmd-embed-backlog "the last qmd reindex${ts:+ ($ts)} ended with its embed incomplete: $remaining; last provider error: ${err:-none}" \
        "bash scripts/luna/qmd-reindex.sh   # resumes the embed; the cause is in ~/.claude/qmd-cadence/qmd-reindex.log"
}

_c84_release_state() {
    local rel="$1" cli json="" rc=0 pk node_bin out
    command -v jq >/dev/null 2>&1 || return 0
    if [ -n "${HIMMEL_DOCTOR_RM_STATE_PROBE:-}" ]; then
        json="$(bash "$HIMMEL_DOCTOR_RM_STATE_PROBE" "$rel" --json 2>/dev/null)" || rc=$?  # swallow-ok: rc is read below
    else
        load_dotenv --root "$REPO_ROOT" JIRA_PROJECT_KEY >/dev/null 2>&1 || true
        pk="${JIRA_PROJECT_KEY:-}"
        cli="$REPO_ROOT/scripts/jira/dist/index.js"
        [ -f "$cli" ] || cli="$STATION_ROOT/scripts/jira/dist/index.js"
        node_bin="$(resolve_node 2>/dev/null)" || return 0
        { [ -n "$pk" ] && [ -f "$cli" ]; } || return 0
        json="$(JIRA_PROJECT_KEY="$pk" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} "$node_bin" "$cli" release state "$rel" --json 2>/dev/null)" || rc=$?  # swallow-ok: rc is read below
    fi
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then
        printf 'UNREADABLE\tjira release state exited %s\n' "$rc"
        return 0
    fi
    out="$(jq -r '"\(.status // "UNKNOWN")\t\((.integrity // [])[0] // "")"' <<< "$json" 2>/dev/null)" || out=""  # swallow-ok: an empty result reads as UNREADABLE below
    if [ -n "$out" ]; then printf '%s\n' "$out"; else printf 'UNREADABLE\tjira release state printed no readable JSON\n'; fi
}

_c84_unplaced() {
    local rel="$1" json="" rc=0 pk node_bin cli sf out
    if [ -n "${HIMMEL_DOCTOR_RM_STATE_PROBE:-}" ]; then
        json="$(bash "$HIMMEL_DOCTOR_RM_STATE_PROBE" "$rel" --json 2>/dev/null)" || rc=$?  # swallow-ok: a failed read leaves the count unknown, and nothing is warned
    else
        load_dotenv --root "$REPO_ROOT" JIRA_PROJECT_KEY >/dev/null 2>&1 || true
        pk="${JIRA_PROJECT_KEY:-}"
        cli="$REPO_ROOT/scripts/jira/dist/index.js"
        [ -f "$cli" ] || cli="$STATION_ROOT/scripts/jira/dist/index.js"
        node_bin="$(resolve_node 2>/dev/null)" || return 0
        { [ -n "$pk" ] && [ -f "$cli" ]; } || return 0
        json="$(JIRA_PROJECT_KEY="$pk" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} "$node_bin" "$cli" release state "$rel" --json 2>/dev/null)" || rc=$?  # swallow-ok: a failed read leaves the count unknown, and nothing is warned
    fi
    { [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]; } && [ -n "$json" ] || return 0
    sf="$(mktemp "${TMPDIR:-/tmp}/doctor-unplaced.XXXXXX" 2>/dev/null)" || return 0  # swallow-ok: no file leaves the count unknown
    printf '%s' "$json" > "$sf"
    out="$(JIRA_PROJECT_KEY="${JIRA_PROJECT_KEY:-}" bash "$SELF_DIR/handover/chief-kit/intake-backfill.sh" --unplaced --state "$sf" --since-door 2>/dev/null)" || out=""  # swallow-ok: an unreadable mirror leaves the count unknown
    rm -f "$sf"
    out="${out%%$'\n'*}"
    case "$out" in '' | *[!0-9]*) return 0 ;; esac
    printf '%s\n' "$out"
}

check_c84_release_queue() {
    local roots="" root hroot f cdir doc rel declared bad="" any=0 none=0 sep="" st note unread=0 unp=0 n
    if [ -z "${HIMMEL_RELEASE_STATE_DIR:-}" ]; then
        load_dotenv --root "$REPO_ROOT" USER_SLUG >/dev/null 2>&1 || true
        [ -n "${USER_SLUG:-}" ] || emit INFO C84-release-queue "neither USER_SLUG nor HIMMEL_RELEASE_STATE_DIR is set, so the release root cannot be resolved and the Jira CLI refuses every removal of a Fix Version" \
            "set USER_SLUG (as the launcher does) or HIMMEL_RELEASE_STATE_DIR"
    fi
    if [ -n "${HIMMEL_RELEASE_STATE_DIR:-}" ]; then
        roots="$HIMMEL_RELEASE_STATE_DIR"
    else
        load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
        hroot="$(doctor_handover_root)" || hroot=""
        [ -z "$hroot" ] || roots="$(ls -d "$hroot"/*/himmel/release 2>/dev/null)"  # swallow-ok: no release dir means no declaration to judge
    fi
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        declared=""
        for f in "$root"/*/release.json; do
            [ -e "$f" ] || continue
            f="${f%/release.json}"; declared="$declared${declared:+, }${f##*/}"
        done
        [ -n "$declared" ] || continue
        any=1
        cdir="${root%/*}"
        # shellcheck disable=SC2012  # chief doc names are plain; the newest by mtime is wanted
        doc="$(ls -t "$cdir"/*-chief.md 2>/dev/null)" || doc=""
        doc="${doc%%$'\n'*}"
        if [ -z "$doc" ]; then
            bad="$bad$sep""release $declared is declared but there is no chief doc beside $root"; sep="; "
            continue
        fi
        rel="$(sed -n 's/^release:[[:space:]]*//p' "$doc" 2>/dev/null | head -n 1 | sed 's/[[:space:]]*$//')"  # swallow-ok: an unreadable doc reads as no release: line
        case "$rel" in
            '') bad="$bad$sep${doc##*/} has no release: line for declared release $declared, so the tick shows rm-queue=off"; sep="; " ;;
            none) none=1 ;;
            *) if [ ! -s "$root/$rel/release.json" ]; then
                   bad="$bad$sep${doc##*/} names release $rel but $root/$rel/release.json is missing or empty (declared: $declared), so the tick shows rm-queue=off"; sep="; "
               else
                   st="$(_c84_release_state "$rel")"
                   case "$st" in
                       '') unread=1 ;;
                       OK$'\t'*) n="$(_c84_unplaced "$rel")"; unp=$((unp + ${n:-0})) ;;
                       *) note="${st#*$'\t'}"
                          bad="$bad${sep}release state for $rel reads ${st%%$'\t'*}${note:+ ($note)}, so the tick shows rm-queue=off"; sep="; " ;;
                   esac
               fi ;;
        esac
    done <<< "$roots"
    if [ -n "$bad" ]; then
        emit WARN C84-release-queue "the release manager cannot be woken: $bad" \
            "add 'release: <R>' to the chief doc's ## Live state (chief.sh next seeds it from a single declaration), or 'release: none' to turn the queue off on purpose"
    elif [ "$any" = 0 ]; then
        emit INFO C84-release-queue "no release declared — the release manager queue is not in use"
    elif [ "$none" = 1 ]; then
        emit INFO C84-release-queue "the chief doc says release: none — the release manager is not woken on purpose"
    elif [ "$unread" = 1 ]; then
        emit OK C84-release-queue "the chief doc names a declared release (its signed state was not read: needs the jira CLI build, JIRA_PROJECT_KEY and jq)"
    else
        emit OK C84-release-queue "the chief doc names a declared release with a verified state, so the tick can wake the release manager"
    fi
    if [ "$unp" -gt 0 ]; then
        emit WARN C84-release-queue "$unp open ticket(s) filed since the door shipped carry no version and are not in Backlog, so the door has not placed them" \
            "bash scripts/handover/chief-kit/intake-backfill.sh --unplaced --list --since-door --state <state.json>   # state.json is jira release state <R> --json; names each key, then request its placement with jira release request"
    fi
}

check_c127_pin_check() {
    local roots="" root hroot f rel keydir pk cli node_bin out rc ran=0 skip="" warn="" bad="" first
    if [ -n "${HIMMEL_RELEASE_STATE_DIR:-}" ]; then
        roots="$HIMMEL_RELEASE_STATE_DIR"
    else
        load_dotenv --root "$REPO_ROOT" HANDOVER_DIR USER_SLUG >/dev/null 2>&1 || true
        hroot="$(doctor_handover_root)" || hroot=""
        [ -z "$hroot" ] || roots="$(ls -d "$hroot"/*/himmel/release 2>/dev/null)"  # swallow-ok: no release dir means nothing to check
    fi
    keydir="${HIMMEL_RELEASE_KEY_DIR:-${HOME:-}/.config/himmel/release}"
    load_dotenv --root "$REPO_ROOT" JIRA_PROJECT_KEY >/dev/null 2>&1 || true
    pk="${JIRA_PROJECT_KEY:-}"
    cli="$REPO_ROOT/scripts/jira/dist/index.js"
    [ -f "$cli" ] || cli="$STATION_ROOT/scripts/jira/dist/index.js"
    node_bin="$(resolve_node 2>/dev/null)" || node_bin=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        for f in "$root"/*/release.json; do
            [ -s "$f" ] || continue
            rel="${f%/release.json}"; rel="${rel##*/}"
            if [ ! -f "$keydir/$rel.key" ]; then skip="$skip${skip:+, }$rel (no release key)"; continue; fi
            rc=0
            if [ -n "${HIMMEL_DOCTOR_PIN_CHECK_PROBE:-}" ]; then
                out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "${HIMMEL_DOCTOR_PIN_CHECK_DEADLINE:-20}"} bash "$HIMMEL_DOCTOR_PIN_CHECK_PROBE" "$rel" 2>&1)" || rc=$?  # swallow-ok: rc is read below
            elif [ -z "$pk" ] || [ ! -f "$cli" ] || [ -z "$node_bin" ]; then
                skip="$skip${skip:+, }$rel (needs JIRA_PROJECT_KEY, the built jira CLI and node)"; continue
            else
                out="$(JIRA_PROJECT_KEY="$pk" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "${HIMMEL_DOCTOR_PIN_CHECK_DEADLINE:-20}"} "$node_bin" "$cli" release operator pin-check "$rel" 2>&1)" || rc=$?  # swallow-ok: rc is read below
            fi
            ran=$((ran + 1))
            first="$(printf '%s\n' "$out" | grep -v ' ok ' | head -n 2 | tr '\n' ' ')"
            case "$rc" in
                0) ;;
                1) warn="$warn${warn:+; }$rel has unresolved pins (${first% })" ;;
                3) warn="$warn${warn:+; }$rel ledger is unreadable (${first% })" ;;
                124) bad="$bad${bad:+; }$rel pin-check hit its ${HIMMEL_DOCTOR_PIN_CHECK_DEADLINE:-20}s deadline" ;;
                *) bad="$bad${bad:+; }$rel pin-check exited $rc (${first% })" ;;
            esac
        done
    done <<< "$roots"
    if [ -n "$bad" ]; then
        emit FAIL C127-pin-check "pin-check did not run to a verdict: $bad" "node scripts/jira/dist/index.js release operator pin-check <release>"
    elif [ -n "$warn" ]; then
        emit WARN C127-pin-check "$warn" "node scripts/jira/dist/index.js release operator pin-check <release>   # then repin the drifted rows (release operator repin)"
    elif [ "$ran" -gt 0 ]; then
        emit OK C127-pin-check "every checked signed decision pin resolves to the bytes it was signed on${skip:+ (not checked, SKIP: $skip)}"
    else
        emit INFO C127-pin-check "SKIP: pin-check was not run for ${skip:-any release (none declared, so no release key)}"
    fi
}

check_c128_agent_faults() {
    local rf="$REPO_ROOT/scripts/handover/chief-kit/report-fault.sh" out line k n summary="" total=0 hooks=0
    [ -f "$rf" ] || return 0
    out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 10} bash "$rf" --count 2>/dev/null)" || out=""  # swallow-ok: an unreadable count reads as INFO below
    while IFS= read -r line; do
        k="${line%%=*}"; n="${line#*=}"
        case "$n" in ''|*[!0-9]*) continue ;; esac
        [ "$n" -gt 0 ] || continue
        case "$k" in hook-crash|hook-timeout) hooks=$((hooks + n)) ;; esac
        total=$((total + n)); summary="$summary${summary:+, }$k=$n"
    done <<< "$out"
    if [ -z "$out" ]; then
        emit INFO C128-agent-faults "the 24-hour agent fault count could not be read" "bash scripts/handover/chief-kit/report-fault.sh --count"
    elif [ "$hooks" -gt 2 ]; then
        emit WARN C128-agent-faults "$hooks hook crashes or timeouts in the last 24 hours ($summary)" "Check the affected hooks in the agent fault log and rerun the doctor after repair."
    elif [ "$total" -gt 0 ]; then
        emit INFO C128-agent-faults "$total agent fault(s) in the last 24 hours ($summary)" "bash scripts/handover/chief-kit/report-fault.sh --count"
    else
        emit OK C128-agent-faults "no agent faults reported in the last 24 hours"
    fi
}

c129_realpath() {
    local p="$1" n=0 t
    while [ -L "$p" ] && [ "$n" -lt 40 ]; do
        t="$(readlink "$p")" || return 1
        case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
        n=$((n + 1))
    done
    [ ! -L "$p" ] || return 1
    t="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s' "${t%/}" "$(basename "$p")"
}

c129_heal() {
    local reg="$1" out="$2" line id heal ran="" root="${HIMMEL_STATE_HEALTH_HEAL_ROOT:-$REPO_ROOT}" argv target scripts_real
    while IFS= read -r line; do
        case "$line" in "CRITICAL "*) ;; *) continue ;; esac
        id="${line#CRITICAL }"; id="${id%% *}"
        heal="$(awk -F'\t' -v id="$id" '$1 == id { print $8; exit }' "$reg")"
        case "$heal" in ''|-) continue ;; esac
        case " $ran " in *" $heal "*) continue ;; esac
        read -r -a argv <<< "$heal"
        case "${argv[0]}:${argv[1]:-}" in bash:scripts/*) ;; *) echo "  C129 --fix: refusing the heal for $id, it is not a 'bash scripts/...' command: $heal"; continue ;; esac
        case "${argv[1]}" in *..*) echo "  C129 --fix: refusing the heal for $id, its script path climbs out of scripts/: $heal"; continue ;; esac
        target="$(c129_realpath "$root/${argv[1]}")" || target=""
        scripts_real="$(c129_realpath "$root/scripts")" || scripts_real=""
        if [ ! -f "$target" ] || [ -z "$scripts_real" ]; then target=""; fi
        case "$target" in "$scripts_real"/*) ;; *) echo "  C129 --fix: refusing the heal for $id, its script does not resolve to a file under scripts/: $heal"; continue ;; esac
        ran="$ran $heal"
        echo "  C129 --fix: healing $id with: $heal"
        (cd "$root" && "${argv[@]}" >/dev/null 2>&1) || echo "  C129 --fix: the heal for $id exited non-zero"
    done <<< "$out"
}

check_c129_state_health() {
    local reg="${HIMMEL_STATE_HEALTH_REGISTRY:-$REPO_ROOT/scripts/lib/state-health-registry.tsv}" dir="${HIMMEL_STATE_HEALTH_DIR:-${HOME:-}/.himmel/state/health}" out line crit="" warn=""
    [ -e "$reg" ] || { emit INFO C129-state-health "no state-health registry at $reg"; return 0; }
    [ -r "$reg" ] || {
        emit FAIL C129-state-health "the state-health registry could not be read, so no store was judged: $reg" \
            "make the registry readable, or unset HIMMEL_STATE_HEALTH_REGISTRY"
        return 0
    }
    out="$(state_health_eval "$reg" "$dir")" || {
        emit FAIL C129-state-health "the state-health registry could not be read, so no store was judged: $reg" \
            "unset HIMMEL_STATE_HEALTH_REGISTRY, or point it under the repo root or HIMMEL_STATE_HEALTH_ALLOW_DIR"
        return 0
    }
    if [ "$DO_FIX" = 1 ]; then
        c129_heal "$reg" "$out"
        out="$(state_health_eval "$reg" "$dir")" || {
            emit FAIL C129-state-health "the state-health registry could not be read after the heal, so no store was judged: $reg" \
                "make the registry readable, or unset HIMMEL_STATE_HEALTH_REGISTRY"
            return 0
        }
    fi
    while IFS= read -r line; do
        case "$line" in
            "CRITICAL "*) crit="$crit${crit:+; }${line#CRITICAL }" ;;
            "WARN "*) warn="$warn${warn:+; }${line#WARN }" ;;
        esac
    done <<< "$out"
    if [ -n "$crit" ]; then
        emit FAIL C129-state-health "a periodic state store is stale or its writer failed: $crit" \
            "run the writer the registry $reg names for each id above; for usage that is bash scripts/handover/chief-kit/station-sync.sh, which runs the build and records its result (a direct bash scripts/usage/usage-compute.sh --budget-seconds 90 refreshes the data but does not clear a failed-writer finding); for another id, its scheduled cadence is what failed"
    elif [ -n "$warn" ]; then
        emit WARN C129-state-health "a periodic state writer is skipping: $warn" "read its ~/.himmel/state/health record"
    else
        emit OK C129-state-health "every registered periodic state store is within its limit"
    fi
}

check_c72_design_mcp_auth() {
    local cred="$CLAUDE_DIR_R/.credentials.json" have missing="" s
    [ -f "$cred" ] || return 0
    have="$(jq -r '(.mcpOAuth // {}) | to_entries[] | select((.value.accessToken // "") != "") | (.value.serverName // "") | split(":") | last' "$cred" 2>/dev/null)" || return 0
    for s in context7 agent-native-dispatch; do
        grep -qx "$s" <<< "$have" || missing="${missing:+$missing, }$s"
    done
    if [ -n "$missing" ]; then
        emit WARN C72-design-mcp-auth "design profile MCP login missing: $missing (a design worker hangs on the OAuth prompt)" "claude, then /mcp and Authenticate each; see docs/setup/new-machine.md (design profile login)"
    else
        emit OK C72-design-mcp-auth "context7 and agent-native-dispatch are logged in"
    fi
}

check_c73_bun_compiled() {
    local vfile="${HIMMEL_DOCTOR_BUN_VERSION_FILE:-$REPO_ROOT/.bun-version}" pin dirs d f emb scanned=0 stale=0 snoozed=0
    local min_kb="${HIMMEL_DOCTOR_BUN_MIN_KB:-10240}" home="${HOME:-}"
    local ack_file="${HIMMEL_DOCTOR_ACK_FILE:-${HOME:-}/.claude/himmel/doctor-ack.txt}"
    local -a dirlist=()
    pin="$(tr -d '[:space:]' < "$vfile" 2>/dev/null || true)"
    if [ -z "$pin" ]; then emit INFO C73-bun-compiled "no .bun-version at $vfile -- nothing to compare compiled binaries against"; return 0; fi
    case "$min_kb" in ''|*[!0-9]*) min_kb=10240 ;; esac
    dirs="${HIMMEL_DOCTOR_BUN_SCAN_DIRS:-$home/.local/bin:$home/.bun/bin:$home/.himmel:/usr/local/bin}"
    IFS=: read -r -a dirlist <<< "$dirs"
    for d in "${dirlist[@]}"; do
        [ -d "$d" ] || continue
        while IFS= read -r f; do
            [ -n "$f" ] && [ -x "$f" ] || continue
            emb="$(grep -ao 'bun/releases/download/bun-v[0-9]*\.[0-9]*\.[0-9]*' "$f" 2>/dev/null | sed 's/.*bun-v//' | sort -uV | tail -1)"
            [ -n "$emb" ] || continue
            scanned=$((scanned+1))
            if [ "$emb" != "$pin" ] && [ "$(printf '%s\n%s\n' "$emb" "$pin" | sort -V | head -1)" = "$emb" ]; then
                if [ -f "$ack_file" ] && grep -qxF "C73-bun-compiled $f $emb" "$ack_file" 2>/dev/null; then
                    emit INFO C73-bun-compiled "$f embeds Bun $emb, older than .bun-version $pin -- snoozed by the operator in $ack_file until a build embeds a different Bun"
                    snoozed=$((snoozed+1))
                    continue
                fi
                stale=$((stale+1))
                emit WARN C73-bun-compiled "$f embeds Bun $emb, older than .bun-version $pin (Bun advisories fixed in $pin do not reach it)" \
                    "update it from a vendor build on Bun $pin or later; do not hand-patch the binary. If the newest vendor release is still older, file an upstream issue and either keep this warning or snooze it until a new build by adding the line 'C73-bun-compiled $f $emb' to $ack_file"
            fi
        done < <(find -L "$d" -maxdepth 3 -type f -size "+${min_kb}k" 2>/dev/null)
    done
    [ "$stale" -gt 0 ] || [ "$snoozed" -gt 0 ] || emit OK C73-bun-compiled "$scanned bun-compiled binaries scanned, none embeds a Bun older than .bun-version $pin"
}

_doctor_env_file() {
    local root="${HIMMEL_REPO:-}"
    [ -n "$root" ] && [ -d "$root" ] || root="$REPO_ROOT"
    ( cd "$root" 2>/dev/null && _load_dotenv_envfile "" )
}

check_c74_config_split() {
    local dir conf pol envfile bad names key held miss="" cfg="" present="" envbad=""
    local conf_move_cmd="bash $REPO_ROOT/scripts/setup/migrate-env-config.sh"
    local env_move_cmd
    dir="$(_himmel_config_dir)"; conf="$dir/himmel.conf"; pol="$dir/config.json"
    envfile="${HIMMEL_DOCTOR_ENV_FILE:-$(_doctor_env_file)}"
    env_move_cmd="bash $REPO_ROOT/scripts/setup/migrate-env.sh --env $envfile"

    if [ -L "$conf" ] && [ ! -e "$conf" ]; then
        emit WARN C74-himmel-conf "$conf is a link to a file that does not exist" \
            "restore the vault checkout it points at, or remove the link and re-run: $conf_move_cmd --dry-run"
    elif [ ! -e "$conf" ]; then
        emit INFO C74-himmel-conf "no $conf (this install has not migrated its behaviour keys out of .env)" \
            "optional: $conf_move_cmd --dry-run, then without --dry-run (docs/internals/config-layers.md)"
    elif [ ! -f "$conf" ] || [ ! -r "$conf" ]; then
        emit WARN C74-himmel-conf "$conf is not a readable file" "fix its permissions, or replace it with a KEY=value file"
    else
        bad="$(awk '{ sub(/\r$/, "") } /^[[:space:]]*(#|$)/ { next } !/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ { print NR; exit }' "$conf")"
        if [ -n "$bad" ]; then
            emit WARN C74-himmel-conf "$conf has a line that is not KEY=value (line $bad); load_dotenv skips it" \
                "fix line $bad by hand (the file holds KEY=value lines and # comments only)"
        else
            emit OK C74-himmel-conf "$conf is present and parseable"
        fi
    fi

    if [ ! -e "$envfile" ]; then
        emit OK C74-env-keys "no .env to check"
    elif [ ! -f "$envfile" ] || [ ! -r "$envfile" ]; then
        envbad=1
        emit WARN C74-env-keys "$envfile exists but is not a readable file, so its keys were not checked (load_policy refuses an unreadable .env)" \
            "fix its permissions, then re-run the doctor"
    else
        names="$(awk '{ sub(/\r$/, "") } /^[[:space:]]*#/ { next } {
            i = index($0, "="); if (i == 0) next
            k = substr($0, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
            if (k ~ /^[A-Za-z_][A-Za-z0-9_]*$/ && !(k in seen)) { seen[k] = 1; print k }
        }' "$envfile")"
        for key in $names; do
            case "$(_himmel_key_class "$key")" in
                config) ! _himmel_env_only_key "$key" || continue; cfg="${cfg:+$cfg, }$key" ;;
                policy) present="$present $key" ;;
            esac
        done
        if [ -n "$cfg" ]; then
            emit WARN C74-env-keys ".env still holds behaviour keys that moved to himmel.conf: $cfg (they still work, with a DEPRECATED notice)" \
                "run $env_move_cmd (it prints the plan and the apply command; unattended, the operator sets ENV_MIGRATION_CONSENT=\"1\" under .policy in ~/.himmel/config.json)"
        else
            emit OK C74-env-keys ".env holds no behaviour keys"
        fi
    fi

    local had_pol="" st="${HIMMEL_CONFIG_AUDIT_DIR:-$dir/state/config-audit}" b
    for b in "$st"/backups/*/config.json; do [ -f "$b" ] && had_pol=1 && break; done
    if [ -z "$had_pol" ] && [ -f "$st/watch.json" ] && command -v node >/dev/null 2>&1 \
        && node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(s["config.json"] && s["config.json"].present ? 0 : 1)' "$st/watch.json" 2>/dev/null; then
        had_pol=1
    fi
    if [ ! -e "$pol" ]; then
        if [ -n "$had_pol" ] && [ -f "${HIMMELCTL_CACHE_DIR:-${HOME:-}/.claude/himmel}/install-profile.json" ]; then
            emit FAIL C74-policy "$pol is missing on an installed station; every gate fell back to its default" \
                "list the backups: bash $REPO_ROOT/scripts/lib/config-audit.sh list, then the operator restores one at their own prompt (or /config restore from Telegram)"
        elif [ -n "$envbad" ]; then
            emit INFO C74-policy "no $pol, and .env is unreadable so the gate keys it carries were not checked" \
                "fix the .env permissions, then re-run the doctor"
        elif [ -n "$present" ]; then
            emit WARN C74-policy "$pol is missing but .env still carries gate keys: ${present# } (gates read them with a DEPRECATED notice)" \
                "the operator moves them at their own prompt: $env_move_cmd -y"
        else
            emit INFO C74-policy "no $pol; every gate uses its safe default" \
                "only needed once the operator sets a gate key (docs/internals/config-layers.md)"
        fi
    elif ! command -v node >/dev/null 2>&1; then
        emit INFO C74-policy "node is not on PATH, so $pol was not checked" "install Node (see docs/setup/new-machine.md)"
    elif ! held="$(_himmel_policy_json "$pol" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE)"; then
        emit WARN C74-policy "$pol cannot be parsed or its .policy is malformed; gate policy fails closed (clear-cr-marker refuses)" \
            "the operator fixes the file by hand at their own prompt"
    else
        for key in $present; do
            case "
$held" in *"
$key="*) ;; *) miss="$miss $key" ;; esac
        done
        if [ -n "$miss" ]; then
            emit WARN C74-policy "$pol does not hold gate keys that .env still carries: ${miss# }" \
                "the operator moves them at their own prompt: $env_move_cmd -y"
        elif [ -n "$envbad" ]; then
            emit INFO C74-policy "$pol is parseable; .env is unreadable so its gate keys were not compared" \
                "fix the .env permissions, then re-run the doctor"
        else
            emit OK C74-policy "$pol is parseable and holds every gate key .env carries"
        fi
    fi

    local ca="$REPO_ROOT/scripts/lib/config-audit.sh" out rc line f kind keys bk lost=0
    if ! command -v node >/dev/null 2>&1 || [ ! -f "$ca" ]; then
        emit INFO C74-config-keys "the config key snapshot was not checked (no node or no $ca)" "install Node (see docs/setup/new-machine.md)"
        return
    fi
    out="$(HIMMEL_CONFIG_AUDIT_ENV_FILE="$envfile" bash "$ca" check 2>/dev/null)"; rc=$?
    local unknown=0 why path
    while IFS=$'\t' read -r line f why path _; do
        [ "$line" = UNKNOWN ] || continue
        [ "$path" != - ] || path=""
        unknown=$((unknown+1))
        emit INFO C74-config-keys "$f was not compared with the last snapshot ($why${path:+: $path}), so a lost key there would not show" \
            "set HIMMEL_REPO to the himmel checkout that holds the recorded $f, then re-run the doctor"
    done <<EOF
$out
EOF
    if [ "$rc" -eq 0 ]; then
        [ "$unknown" -gt 0 ] || emit OK C74-config-keys "no config file lost a key since the last snapshot"
    elif [ "$rc" -eq 3 ]; then
        local old_only=0 k kept
        while IFS=$'\t' read -r line f kind keys bk _; do
            [ "$line" = LOSS ] || continue
            [ "$keys" != - ] || keys=""
            if [ -n "$keys" ] && [ "$kind" = "lost keys" ]; then
                kept=""
                for k in ${keys//,/ }; do
                    case " $TELEGRAM_OLD_KEYS " in *" $k "*) ;; *) kept="${kept:+$kept,}$k" ;; esac
                done
                if [ -z "$kept" ]; then old_only=$((old_only+1)); continue; fi
                keys="$kept"
            fi
            lost=$((lost+1))
            emit WARN C74-config-keys "$f: $kind${keys:+ ($keys)}; newest good backup: $bk" \
                "bash $ca list, then the operator restores at their own prompt; a deliberate edit: bash $ca accept"
        done <<EOF
$out
EOF
        if [ "$lost" -gt 0 ]; then :
        elif [ "$old_only" -gt 0 ]; then
            [ "$unknown" -gt 0 ] || emit OK C74-config-keys "no config file lost a key since the last snapshot except old Telegram chat keys, which C117 owns"
        else
            emit INFO C74-config-keys "config-audit check reported a loss it did not name" "bash $ca check"
        fi
    else
        emit INFO C74-config-keys "config-audit check failed (rc=$rc), so the key snapshot was not compared" "bash $ca check"
    fi
    c74_config_events "$ca" "$envfile"
}

c74_config_events() {
    local ca="$1" out row a b c d e db="" age="-" missing=0 drift=0
    if ! out="$(HIMMEL_CONFIG_AUDIT_ENV_FILE="$2" bash "$ca" drift 2>/dev/null)"; then
        emit INFO C74-config-drift "config-audit drift failed, so changes without a himmel write on record were not checked" "bash $ca drift"
        return 0
    fi
    while IFS=$'\t' read -r row a b c d e; do
        case "$row" in
            DB) db="$a" ;;
            PASS) age="$a" ;;
            MISSING)
                missing=$((missing+1))
                emit FAIL C74-config-missing "$a is missing: $b" \
                    "bash $ca list, then the operator restores at their own prompt (or /config restore from Telegram); a deliberate removal: bash $ca accept" ;;
            DRIFT)
                drift=$((drift+1))
                case "$b" in
                    write-not-applied) b="a himmel write of $d was recorded and never arrived: event $a, $b, at $c ($e)" ;;
                    *) b="$d changed, no himmel write of it is on record, and nobody acknowledged it: event $a, $b, at $c ($e)" ;;
                esac
                emit WARN C74-config-drift "$b" \
                    "the operator restores it, or takes it as it is at their own prompt: bash $ca accept" ;;
        esac
    done <<EOF
$out
EOF
    [ "$missing" -gt 0 ] || emit OK C74-config-missing "no watched config file is missing"
    case "$db" in
        ok) [ "$drift" -gt 0 ] || emit OK C74-config-drift "every recorded change of a config file is a himmel write or acknowledged" ;;
        absent|disabled) ;;
        *) emit INFO C74-config-drift "the state database is ${db:-silent}, so changes without a himmel write on record were not checked" "see C131-state-db" ;;
    esac
    if [ "$age" = - ]; then
        [ "$db" != ok ] || emit WARN C74-config-watch "the config watcher has never completed a pass, so a change made by hand leaves no event" \
            "start the Telegram bridge, which runs it every 60 s, or run it once: bash $ca watch"
    elif [ "$age" -gt 300 ]; then
        [ "$db" != ok ] || emit WARN C74-config-watch "the last complete pass of the config watcher was $((age / 60)) minutes ago (limit 5), so a newer change left no event" \
            "check that the Telegram bridge runs; it runs the watcher every 60 s"
    else
        emit OK C74-config-watch "the config watcher ran $age s ago"
    fi
}

check_c75_keyring() {
    local hs="$SELF_DIR/lib/himmel-secrets" envfile state names="" key layer
    local envnames="" dot="" kr=0 other=0 unset_n=0 status_out names_failed=0
    envfile="${HIMMEL_DOCTOR_ENV_FILE:-$(_doctor_env_file)}"
    if [ ! -x "$hs" ]; then
        emit WARN C75-keyring "$hs is missing or not executable" "restore it: git checkout -- scripts/lib/himmel-secrets"
        return 0
    fi
    names=$("$hs" names --class secret 2>/dev/null) || names_failed=1
    names=$(printf '%s\n' "$names" | tr '\n' ' ')
    # shellcheck disable=SC2086 # one word per key name
    if ! status_out="$("$hs" status --no-dotenv $names 2>/dev/null)"; then
        emit WARN C75-keyring "himmel-secrets status failed, so the keyring state and the layer serving each secret are unknown" \
            "run: bash $hs status --no-dotenv"
        return 0
    fi
    state="$(printf '%s\n' "$status_out" | sed -n 's/^keyring: //p')"
    case "$state" in
        unlocked) emit OK C75-keyring "the OS keyring is unlocked and serves himmel secrets" ;;
        locked) emit WARN C75-keyring "the OS keyring is locked, so himmel secrets fall back to .env" \
            "unlock the wallet (log in to the desktop session), then re-run the doctor" ;;
        unreachable) emit WARN C75-keyring "the OS keyring did not answer within 2 s, so himmel secrets fall back to .env" \
            "check the Secret Service (busctl --user status org.freedesktop.secrets)" ;;
        off) emit INFO C75-keyring "HIMMEL_SECRETS_KEYRING=off: the keyring is skipped" ;;
        unsupported) emit INFO C75-keyring "no keyring backend on this platform yet; secrets come from .env" ;;
        *) emit INFO C75-keyring "no keyring backend (secret-tool, busctl or timeout missing); secrets come from .env" \
            "optional: install libsecret's secret-tool (Debian/Ubuntu: libsecret-tools) and a Secret Service such as gnome-keyring or KWallet" ;;
    esac
    if [ -f "$envfile" ] && [ -r "$envfile" ]; then
        envnames=" $(awk '{ sub(/\r$/, "") } /^[[:space:]]*#/ { next } {
            i = index($0, "="); if (i == 0) next
            k = substr($0, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); print k
        }' "$envfile" | tr '\n' ' ')"
    fi
    for key in $names; do
        layer="$(printf '%s\n' "$status_out" | sed -n "s/^$key: //p")"
        case "$layer" in
            keyring|keyring-project) kr=$((kr + 1)) ;;
            env|credentials) other=$((other + 1)) ;;
            *) case "$envnames" in
                   *" $key "*) dot="${dot:+$dot, }$key" ;;
                   *) unset_n=$((unset_n + 1)) ;;
               esac ;;
        esac
    done
    if [ "$names_failed" -eq 1 ]; then
        emit INFO C75-secrets "the secret key list could not be read from himmel-secrets names (its manifest is missing or damaged, or the resolver failed); secrets not checked" \
            "run: bash $hs names --class secret"
    elif [ -n "$dot" ] && [ "$state" = unlocked ]; then
        emit WARN C75-secrets "secrets still served from .env: $dot ($kr from the keyring, $other from the environment, $unset_n unset)" \
            "the operator moves them at their own prompt: bash $SELF_DIR/setup/migrate-env.sh --env $envfile -y, then bash $hs status"
    elif [ -n "$dot" ]; then
        emit INFO C75-secrets "secrets served from .env: $dot ($unset_n unset); no unlocked keyring to move them to"
    else
        emit OK C75-secrets "no secret comes from .env ($kr from the keyring, $other from the environment, $unset_n unset)"
    fi
    local pair secret setting miss="" confdir
    confdir="$(_himmel_config_dir)"
    for pair in JIRA_API_TOKEN:JIRA_BASE_URL TELEGRAM_BOT_TOKEN:TELEGRAM_CHAT_ID; do
        secret="${pair%%:*}"; setting="${pair##*:}"
        layer="$(printf '%s\n' "$status_out" | sed -n "s/^$secret: //p")"
        case "$layer" in
            keyring|keyring-project|env|credentials) ;;
            *) case "$envnames" in *" $secret "*) ;; *) continue ;; esac ;;
        esac
        [ -z "${!setting:-}" ] || continue
        case "$envnames" in *" $setting "*) continue ;; esac
        if ! _himmel_env_only_key "$setting" \
            && grep -qsE "^[[:space:]]*${setting}[[:space:]]*=[[:space:]]*[^[:space:]#]" "$confdir/himmel.conf.local" "$(_himmel_profile_conf)" "$confdir/himmel.conf"; then
            continue
        fi
        miss="${miss:+$miss, }$setting"
    done
    if [ "$names_failed" -eq 1 ]; then
        emit INFO C75-config-keys "the paired settings were not checked: the secret key list could not be read" \
            "run: bash $hs names --class secret"
    elif [ -n "$miss" ]; then
        emit WARN C75-config-keys "a credential is served but its setting resolves nowhere: $miss" \
            "add each to ~/.himmel/himmel.conf (or .local / the active station profile); the checkout .env remains a legacy fallback"
    else
        emit OK C75-config-keys "every served credential has its paired setting"
    fi
}

check_c50_qmd_fork_stamp() {
    local lib="$REPO_ROOT/scripts/lib/qmd-bin.sh" dir pin stamp head stamp_file
    [ -f "$lib" ] || return 0
    # shellcheck disable=SC1090
    dir="$( . "$lib" >/dev/null 2>&1; _qmd_fork_dir )"
    # shellcheck disable=SC1090
    pin="$( . "$lib" >/dev/null 2>&1; _qmd_fork_ref )"
    stamp_file="$dir/.himmel-build-ok"
    pin="$(git -C "$dir" rev-parse --verify --quiet "$pin^{commit}" 2>/dev/null || printf '%s' "$pin")"
    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        if [ -n "${HIMMEL_DOCTOR_QMD_BIN:-}" ]; then
            command -v "$HIMMEL_DOCTOR_QMD_BIN" >/dev/null 2>&1
        else
            # shellcheck disable=SC1090
            ( . "$lib" >/dev/null 2>&1; has_qmd )
        fi || { emit INFO C50-qmd-fork-stamp "qmd is not installed -- fork stamp check skipped (qmd is optional)"; return 0; }
        emit WARN C50-qmd-fork-stamp "no qmd fork checkout at $dir -- nothing to compare against the pin ${pin:0:8}" \
            "bash scripts/lib/qmd-bin.sh install   # builds the pinned fork"
        return 0
    fi
    head="$(git -C "$dir" rev-parse HEAD 2>/dev/null)"
    stamp="$(head -n1 "$stamp_file" 2>/dev/null)"
    if [ -z "$stamp" ]; then
        emit WARN C50-qmd-fork-stamp "qmd fork at $dir has no build stamp (.himmel-build-ok) -- HEAD ${head:0:8} was never confirmed built" \
            "bash scripts/lib/qmd-bin.sh install   # rebuilds and re-stamps"
    elif [ "$stamp" != "$head" ]; then
        emit WARN C50-qmd-fork-stamp "qmd fork stale build: stamp ${stamp:0:8} but HEAD is ${head:0:8} -- the running qmd is not the checked-out code" \
            "bash scripts/lib/qmd-bin.sh install   # rebuilds and re-stamps"
    elif [ "$head" = "$pin" ]; then
        emit OK C50-qmd-fork-stamp "qmd fork stamp, HEAD and pin all ${pin:0:8}"
    elif git -C "$dir" merge-base --is-ancestor "$pin" "$head" 2>/dev/null; then
        emit WARN C50-qmd-fork-stamp "qmd fork HEAD is ahead of the pin: HEAD ${head:0:8}, QMD_FORK_REF ${pin:0:8} -- the next update rolls the fork back" \
            "bump QMD_FORK_REF in scripts/lib/qmd-bin.sh to ${head:0:8} (reviewed PR), or reset the fork to the pin"
    elif git -C "$dir" merge-base --is-ancestor "$head" "$pin" 2>/dev/null; then
        emit WARN C50-qmd-fork-stamp "qmd fork pin is ahead of HEAD: HEAD ${head:0:8}, QMD_FORK_REF ${pin:0:8} -- the deployed fork is behind" \
            "bash scripts/lib/qmd-bin.sh install   # moves the fork to the pin"
    else
        emit WARN C50-qmd-fork-stamp "qmd fork HEAD ${head:0:8} and QMD_FORK_REF ${pin:0:8} differ and are not ancestors of each other (or the pin is not in the local clone)" \
            "bash scripts/lib/qmd-bin.sh install   # converges the fork on the pin"
    fi
}

check_c89_qmd_rerank() {
    local qbin="${HIMMEL_DOCTOR_QMD_BIN:-qmd}" models qcfg rerank_env have_qmd=0
    models="${HIMMEL_DOCTOR_QMD_MODELS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/models}"
    qcfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml"
    if [ "${QMD_DAEMON_DISABLED:-}" = "1" ] || [ -e "${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}" ]; then  # t13b-ok: reads the operator off flag, starts nothing
        emit INFO C89-qmd-rerank "qmd off by operator (the qmd off flag) -- rerank check skipped"
        return 0
    fi
    if [ -n "${HIMMEL_DOCTOR_QMD_BIN:-}" ]; then
        command -v "$qbin" >/dev/null 2>&1 && have_qmd=1
    elif [ -f "$REPO_ROOT/scripts/lib/qmd-bin.sh" ]; then
        # shellcheck disable=SC1090,SC1091
        ( . "$REPO_ROOT/scripts/lib/qmd-bin.sh" >/dev/null 2>&1; has_qmd ) && have_qmd=1
    else
        command -v qmd >/dev/null 2>&1 && have_qmd=1
    fi
    if [ "$have_qmd" -eq 0 ]; then
        emit INFO C89-qmd-rerank "qmd is not installed -- rerank check skipped (qmd is optional)"
        return 0
    fi
    rerank_env="$(printf '%s' "${QMD_RERANK:-}" | tr '[:upper:]' '[:lower:]')"
    case "$rerank_env" in
        off|0|false)
            emit WARN C89-qmd-rerank "QMD_RERANK=${QMD_RERANK} turns qmd's reranker off for every search -- results come back in keyword/vector order" \
                "unset QMD_RERANK   # in the shell or service that starts qmd, then restart the qmd server"
            return 0 ;;
    esac
    case "$(printf '%s' "${QMD_RERANK_MODEL:-}" | tr '[:upper:]' '[:lower:]')" in
        openai:*) emit OK C89-qmd-rerank "qmd reranks with a remote reranker (QMD_RERANK_MODEL)"; return 0 ;;
    esac
    if grep -Eqis "^[[:space:]]*rerank:[[:space:]]*[\"']?openai:" "$qcfg" 2>/dev/null; then
        emit OK C89-qmd-rerank "qmd reranks with the remote reranker set in $qcfg"
        return 0
    fi
    if compgen -G "$models/*reranker*.gguf" >/dev/null 2>&1; then
        emit OK C89-qmd-rerank "qmd reranks with its local reranker model (pass rerank:true on the MCP query tool, see the qmd skill)"
    else
        emit WARN C89-qmd-rerank "qmd has no reranker: none configured and no local reranker model under $models -- searches are unreranked" \
            "qmd pull   # downloads the local embedding and reranker models (about 2.1 GB)"
    fi
}

check_c90_effort_pin() {
    command -v jq >/dev/null 2>&1 || { emit INFO C90-effort-pin "jq not on PATH -- settings effort pin scan skipped"; return 0; }
    local f v pins=""
    for f in "$SETTINGS" "$CLAUDE_DIR_R/settings.local.json" "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/.claude/settings.local.json"; do
        [ -r "$f" ] || continue
        v="$(jq -r '(.env // {}) | if type == "object" and has("CLAUDE_CODE_EFFORT_LEVEL") then (.CLAUDE_CODE_EFFORT_LEVEL | tostring) else empty end' "$f" 2>/dev/null)" || continue
        [ -n "$v" ] && pins="${pins:+$pins, }$f ($v)"
    done
    if [ -z "$pins" ]; then
        emit OK C90-effort-pin "no settings env block pins CLAUDE_CODE_EFFORT_LEVEL, so a worker runs at the effort its launcher asks for"
        return 0
    fi
    emit WARN C90-effort-pin "a settings env block pins CLAUDE_CODE_EFFORT_LEVEL: $pins -- it overrides the launcher's asked effort, so every worker runs at the pinned effort" \
        "remove CLAUDE_CODE_EFFORT_LEVEL from the env block of each file named above (set the effort per session with /effort or --effort instead)"
}

check_c91_api_policy_refusals() {
    command -v jq >/dev/null 2>&1 || { emit INFO C91-api-policy-refusals "jq not on PATH -- API lane policy refusal record not checked"; return 0; }
    # shellcheck source=lib/llm-backend.sh
    . "$SELF_DIR/lib/llm-backend.sh"
    local dir rec rows="" recent kind n repo
    dir="${HIMMEL_API_ALERT_DIR:-${HOME:-/tmp}/.himmel/state/api-lane-alerts}"
    local und="$dir/undelivered.jsonl" lost
    if [ -e "$und" ] || [ -L "$und" ]; then
        if [ ! -f "$und" ] || [ ! -r "$und" ] || ! lost="$(jq -Rr --argjson now "$(date +%s)" 'fromjson? | select(type == "object" and (.ts | type) == "number" and .ts >= ($now - 604800) and .ts <= $now)
            | (.why // "") | tostring | gsub("[\r\n]+"; " ") | if . == "" then "unknown" else . end' "$und" 2>/dev/null)"; then
            emit INFO C91-api-alert-undelivered "the undelivered paid-account warning record cannot be read ($und) -- not checked"
        elif [ -n "$lost" ]; then
            emit WARN C91-api-alert-undelivered "$(grep -c . <<<"$lost") paid-account warning(s) not delivered in the last 7 days, latest: $(tail -n 1 <<<"$lost")" \
                "check the Telegram sender, then move $und aside (records older than 7 days stop counting on their own)"
        fi
    fi
    rec="$dir/policy-refusals.jsonl"
    if [ -e "$rec" ] || [ -L "$rec" ]; then
        if [ ! -f "$rec" ] || [ ! -r "$rec" ]; then
            emit INFO C91-api-policy-refusals "the API lane policy refusal record exists but cannot be read as a file ($rec) -- not checked"
            return 0
        fi
        recent="$(jq -Rr --argjson now "$(date +%s)" 'fromjson? | select(type == "object" and (.ts | type) == "number" and .ts >= ($now - 172800))
            | [((.kind // "unknown") | tostring), ((.repo // "none") | tostring)] | @tsv' "$rec" 2>/dev/null)" || {
            emit INFO C91-api-policy-refusals "jq failed reading the API lane policy refusal record ($rec) -- not checked"
            return 0
        }
        if [ -n "$recent" ]; then
            rows="$(printf '%s\n' "$recent" | awk -F'\t' '{ p = $1 SUBSEP $2; if (!(p in c)) { order[++k] = p; kind[p] = $1; repo[p] = $2 }; c[p]++ }
                END { for (i = 1; i <= k; i++) printf "%d|%s|%s\n", c[order[i]], kind[order[i]], repo[order[i]] }')"
        fi
    fi
    if [ -z "$rows" ]; then
        emit OK C91-api-policy-refusals "no API lane policy refusal in the last 48 h"
        return 0
    fi
    while IFS='|' read -r n kind repo; do
        emit WARN C91-api-policy-refusals "kind $kind: $n refused in the last 48 h by the API lane's auto-routing policy and not run (repo $repo)" \
            "name HIMMEL_API_ACCOUNT=$LLM_API_ACCOUNTS_TEXT in that caller; the record is policy-refusals.jsonl in the alert directory ($dir)"
    done <<EOF
$rows
EOF
}

check_c92_graph_key() {
    local out tags unknown role route runners pinned walk="" walk_rc=0 l key gc="$SELF_DIR/himmelctl/lib/graph-choices.js"
    out="$(node "$SELF_DIR/lib/api-credit-state.mjs" accounts 2>/dev/null)" || out=""
    case "$out" in
        '['*) ;;
        *) if [ -e "${HIMMEL_API_CREDIT_CONFIG:-${HOME:-}/.himmel/state/api-credit/config.json}" ]; then
               emit INFO C92-graph-key "the API account roster cannot be read -- rejected keys not checked"
           else
               emit OK C92-graph-key "no API account is configured, so no key can be rejected"
           fi
           return 0 ;;
    esac
    # shellcheck source=lib/llm-backend.sh
    . "$SELF_DIR/lib/llm-backend.sh"
    tags="$(printf '%s' "$out" | tr '{' '\n' | sed -n "s/^\"account\":\"\\(${LLM_API_ACCOUNT_CLASS}\\)\",.*\"tag\":\"key rejected\".*/\\1/p" | tr '\n' ' ')"
    unknown="$(printf '%s' "$out" | tr '{' '\n' | sed -n "s/^\"account\":\"\\(${LLM_API_ACCOUNT_CLASS}\\)\",.*\"tag\":\"unknown\".*/\\1/p" | tr '\n' ' ')"
    [ -z "${unknown// /}" ] || emit INFO C92-graph-key "account(s) ${unknown% }: the credit ledger cannot be read, so a rejected key there is not checked"
    if [ -z "${tags// /}" ]; then
        [ -n "${unknown// /}" ] || emit OK C92-graph-key "no API account carries a rejected key"
        return 0
    fi
    role="$(node "$gc" role 2>/dev/null)" || role=""
    runners="$(node "$gc" lane-runners 2>/dev/null)" || runners=""
    pinned="$(printf '%s\n' "$runners" | awk 'NF == 2 && $2 ~ /^[A-Z]$/ { printf "%s,", $2 }')"
    if [ "$role" = adopter ]; then
        route="$(node "$gc" route 2>/dev/null)" || route=""
        case "$route" in *'"order":['*) ;; *) emit INFO C92-graph-key "the graph route cannot be read -- rejected keys (${tags% }) not judged"; return 0 ;; esac
        walk="$(printf '%s' "$route" | sed -n 's/.*"order":\[\([^]]*\)\].*/\1/p' | tr -d '"')"
    elif [ "$role" = unreadable ] && ! grep -q '^graphmap-publish-himmel.sh' <<< "$runners"; then
        walk=""
    else
        walk="$(node "$SELF_DIR/lib/api-roles.mjs" walk graphify 2>/dev/null)" || walk_rc=$?
        if [ "$walk_rc" -ne 0 ] && [ "$walk_rc" -ne 3 ]; then
            emit INFO C92-graph-key "the graph walk cannot be read (api-roles.mjs walk graphify exit $walk_rc) -- rejected keys (${tags% }) not judged"
            return 0
        fi
        [ "$walk_rc" -eq 0 ] || walk=""
    fi
    for l in $tags; do
        key="$(printf '%s' "$out" | tr '{' '\n' | sed -n "s/^\"account\":\"$l\",.*\"key\":\"\\([^\"]*\\)\".*/\\1/p")"
        case "$key" in ...?|...??|...???|...????) key="key $key" ;; *) key="key: none" ;; esac
        case ",$walk,$pinned" in
            *",$l,"*) emit WARN "C92-graph-key-$l" "account $l's API key ($key) was rejected by the provider (tag: key rejected), and the graph walk reaches $l" \
                "rotate ~/.himmel/state/api-credit/key-$l.env, or remove $l from the route or the graphify role" ;;
            *) if [ "$walk_rc" -eq 3 ]; then
                   emit OK "C92-graph-key-$l" "account $l carries a rejected key, but the graph role map is broken, so the graph pass refuses and sends nothing (see C93)"
               else
                   emit OK "C92-graph-key-$l" "account $l carries a rejected key, but no graph walk reaches it"
               fi ;;
        esac
    done
}

check_c93_graph_role() {
    local out line state errors warn walk_rc=0 roles="${HIMMEL_API_CREDIT_CONFIG:+$(dirname "$HIMMEL_API_CREDIT_CONFIG")/roles.json}"
    roles="${roles:-~/.himmel/state/api-credit/roles.json}"
    out="$(node "$SELF_DIR/lib/api-roles.mjs" check 2>/dev/null)" || out=""
    line="$(printf '%s' "$out" | node -e 'let s="";process.stdin.on("data",(d)=>{s+=d}).on("end",()=>{try{const j=JSON.parse(s);const w=j.warnings.filter((x)=>x==="no-configured-account:graphify");console.log([j.roleMap.state,j.roleMap.errors.join(", "),w.join(", ")].join("|"))}catch{}})' 2>/dev/null)"
    if [ -z "$line" ]; then
        emit INFO C93-graph-role "api-roles.mjs check gave no answer -- the role map was not checked"
        return 0
    fi
    IFS='|' read -r state errors warn <<EOF
$line
EOF
    node "$SELF_DIR/lib/api-roles.mjs" walk graphify >/dev/null 2>&1 || walk_rc=$?
    if [ "$walk_rc" -eq 3 ]; then
        emit WARN C93-graph-role "the API role map is $state (${errors}): the graph pass refuses on auto until it is fixed" \
            "fix the graphify entry on the API roles card, or remove $roles"
    elif [ "$state" = partial ] || [ -n "$warn" ]; then
        emit WARN C93-graph-role "the API role map is $state (${errors:+$errors}${errors:+${warn:+, }}${warn}): the graph pass still runs on the letters the map keeps" \
            "fix the entries named above on the API roles card, or remove $roles"
    else
        emit OK C93-graph-role "the API role map is $state"
    fi
}

check_c94_graph_config() {
    local gc="$SELF_DIR/himmelctl/lib/graph-choices.js" role chk head fix rest
    role="$(node "$gc" role 2>/dev/null)" || role=""
    case "$role" in
        publisher|adopter) emit OK C94-graph-config "the graph config reads (this station is the $role)"; return 0 ;;
        unreadable) ;;
        *) emit INFO C94-graph-config "graph-choices.js gave no answer -- the graph config was not checked"; return 0 ;;
    esac
    chk="$(node "$gc" check 2>/dev/null)" || chk=""
    head="$(printf '%s\n' "$chk" | grep -m 1 '^graph config unreadable')" || head=""
    fix="$(printf '%s\n' "$chk" | awk '/^fix-line: / { sub(/^fix-line: /, ""); print; exit }')"
    rest="$(printf '%s\n' "$chk" | awk '/^(role=|cause=|linked=|footprint=|graph config unreadable|fix=|fix-line: )/ { next } { printf "%s%s", (n++ ? "; " : ""), $0 }')"
    emit WARN C94-graph-config "${head:-the graph config cannot be read}: no new semantic spend starts until it reads again" \
        "${fix:-run node scripts/himmelctl/lib/graph-choices.js check}${rest:+; $rest}"
}

c95_repo_gone() {
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 1 "$(( $3 < 10 ? $3 : 10 ))"} python3 -I "$1" repo-gone --repo "$2" </dev/null >/dev/null 2>&1
}

check_c95_barrier_off() {
    local holds="${HOME:-/tmp}/.himmel/state/holds" py="$REPO_ROOT/scripts/handover/chief-kit/holds.py"
    local name repo rows rc err marker age live bad offline off_sentinel_rx started left warned=0 off="$holds/OFF" main main_name gone=0
    local -a regs
    if [ -e "$off" ] || [ -L "$off" ]; then
        warned=1
        [ -f "$off" ] && offline="$(head -n 1 "$off" 2>/dev/null | cut -c1-300)" || offline=""
        off_sentinel_rx='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z'"$(printf '\t')"
        if [ -f "$off" ] && grep -qE "$off_sentinel_rx" <<< "$offline"; then
            emit INFO C95-barrier-off "the single-writer barrier is OFF for every repo: $off exists ($(printf '%s' "$offline" | tr '\t' ' '))" \
                "when the reason is over, the chief runs: python3 -I $py on"
        else
            emit WARN C95-barrier-off "the single-writer barrier is OFF for every repo: $off exists but is not a holds.py off sentinel ($([ -f "$off" ] || printf 'not a regular file; ')$(printf '%s' "$offline" | tr '\t' ' '))" \
                "the chief runs python3 -I $py on, or removes the file if it is stray"
        fi
    fi
    if [ ! -d "$holds" ]; then
        [ "$warned" = 1 ] || emit OK C95-barrier-off "no holds register on this station, so no repo has a barrier-off marker to see"
        return 0
    fi
    if [ ! -r "$holds" ] || [ ! -x "$holds" ]; then
        emit WARN C95-barrier-off "cannot list the holds register $holds (no read or search permission) -- a barrier-off repo would not show" \
            "check the permissions of $holds"
        return 0
    fi
    command -v python3 >/dev/null 2>&1 || { emit WARN C95-barrier-off "python3 not on PATH -- the holds register was not read, so a barrier-off repo would not show"; return 0; }
    [ -f "$py" ] || { emit WARN C95-barrier-off "$py not found -- the holds register was not read"; return 0; }
    started=$SECONDS
    main="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || main=""
    main="${main%/.git}"; [ -n "$main" ] || main="$REPO_ROOT"
    main_name="$holds/$(printf '%s' "$main" | sed -e 's/%/%25/g' -e 's/\//%2F/g')"
    regs=()
    { [ -e "$main_name" ] || [ -L "$main_name" ]; } && regs+=("$main_name")
    for name in "$holds"/%2F*; do [ "$name" = "$main_name" ] || regs+=("$name"); done
    for name in "${regs[@]}"; do
        [ -e "$name" ] || [ -L "$name" ] || continue
        repo="$(printf '%s' "${name##*/}" | sed -e 's/%2F/\//g' -e 's/%25/%/g')"
        left=$(( ${HIMMEL_DOCTOR_HOLDS_T:-33} - (SECONDS - started) ))
        if { [ -z "$_TIMEOUT_BIN" ] || [ "$left" -ge 1 ]; } && c95_repo_gone "$py" "$repo" "$left"; then gone=$((gone + 1)); continue; fi
        left=$(( ${HIMMEL_DOCTOR_HOLDS_T:-33} - (SECONDS - started) ))
        if [ -n "$_TIMEOUT_BIN" ] && [ "$left" -lt 1 ]; then
            warned=1
            emit WARN C95-barrier-off "holds read NOT ATTEMPTED for $repo: the ${HIMMEL_DOCTOR_HOLDS_T:-33} s budget for all repos was spent first -- its barrier state is UNKNOWN, this is not a barrier-off finding" \
                "run python3 -I $py gc --repo $repo (it prunes dead rows), then python3 -I $py read --repo $repo by hand"
            continue
        fi
        err="$(mktemp "${TMPDIR:-/tmp}/c95.XXXXXX" 2>/dev/null)" || { emit WARN C95-barrier-off "mktemp failed -- the holds register was not read"; return 0; }
        rows="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$left"} python3 -I "$py" read --repo "$repo" 2>"$err")"; rc=$?
        if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
            warned=1
            emit WARN C95-barrier-off "holds read TIMED OUT after ${left}s for $repo -- its barrier state is UNKNOWN, this is not a barrier-off finding" \
                "run python3 -I $py gc --repo $repo (it prunes dead rows), then python3 -I $py read --repo $repo by hand"
            rm -f "$err"; continue
        fi
        if [ "$rc" -ne 0 ]; then
            warned=1
            emit WARN C95-barrier-off "cannot read the holds register of $repo (holds.py read exit $rc: $(head -c 200 "$err" | tr '\n\t' '  ')) -- its barrier state is UNKNOWN, this is not a barrier-off finding" \
                "check the permissions of $name"
            rm -f "$err"; continue
        fi
        rm -f "$err"
        bad="$(printf '%s\n' "$rows" | awk -F'\t' '$6 == "unparseable" { n++ } END { print n + 0 }')"
        if [ "$bad" -gt 0 ]; then
            warned=1
            emit WARN C95-barrier-off "$bad row(s) in the holds register of $repo are unparseable -- holds.py counts them unknown, so a live worker there may not show" \
                "inspect $name and remove the damaged row file(s)"
        fi
        marker="$repo/.single-writer"
        [ -f "$marker" ] || continue
        live="$(printf '%s\n' "$rows" | awk -F'\t' '$6 == "alive" { n++ } END { print n + 0 }')"
        if [ "$live" -gt 0 ]; then
            warned=1
            age=$(( ($(date +%s) - $(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null || date +%s)) / 60 )) # gnu-ok: the BSD stat -f is the fallback on this line
            emit WARN C95-barrier-off "the single-writer barrier is OFF for $repo: $marker exists (marker age $age min) and $live live worker row(s) are registered there -- no write is guarded" \
                "remove $marker once the workers there are done (a marker in a linked worktree never disables the barrier)"
        fi
    done
    [ "$warned" = 1 ] || emit OK C95-barrier-off "no repo has its single-writer barrier off with a live worker row, and the register reads clean$([ "$gone" -eq 0 ] || printf ' (%d register%s of a removed repo not read)' "$gone" "$([ "$gone" -eq 1 ] || echo s)")"
}

check_c96_jira_test_project() {
    local lib="$REPO_ROOT/scripts/lib/project-mode.sh" tracker="" cli node_bin json="" rc=0 tp problem
    command -v jq >/dev/null 2>&1 || { emit INFO C96-jira-test-project "jq not on PATH -- the Jira test project was not checked"; return 0; }
    # shellcheck disable=SC1090  # the judged checkout's resolver
    [ -f "$lib" ] && tracker="$( { cd "$REPO_ROOT" && load_dotenv --root "$REPO_ROOT" JIRA_PROJECT_KEY JIRA_BASE_URL >/dev/null 2>&1; . "$lib" && tracker="$(project_mode_tracker)" && if [ "$tracker" = jira ] && [[ "${JIRA_BASE_URL:-}" == *'<your-'* ]]; then tracker=jira-template; fi; printf '%s\n' "$tracker"; } 2>/dev/null)"
    if [ "$tracker" = jira-template ]; then
        emit INFO C96-jira-test-project "Jira is not configured (JIRA_BASE_URL is still the setup template placeholder) -- no Jira test project is needed"
        return 0
    fi
    if [ "$tracker" != jira ]; then
        emit INFO C96-jira-test-project "the tracker is ${tracker:-unresolved (see C55)}, not Jira -- no Jira test project is needed"
        return 0
    fi
    if [ -n "${HIMMEL_DOCTOR_LIVE_TEST_PROBE:-}" ]; then
        json="$(bash "$HIMMEL_DOCTOR_LIVE_TEST_PROBE" --json 2>/dev/null)" || rc=$?  # swallow-ok: rc is read below
    else
        cli="$REPO_ROOT/scripts/jira/dist/index.js"
        [ -f "$cli" ] || cli="$STATION_ROOT/scripts/jira/dist/index.js"
        if [ ! -s "$cli" ]; then
            emit INFO C96-jira-test-project "the jira CLI is not built ($REPO_ROOT/scripts/jira/dist/index.js) -- the Jira test project was not checked" \
                "build it: npm --prefix $REPO_ROOT/scripts/jira run build"
            return 0
        fi
        node_bin="$(resolve_node 2>/dev/null)" || { emit INFO C96-jira-test-project "node not found -- the Jira test project was not checked"; return 0; }
        json="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} "$node_bin" "$cli" live-test --json 2>/dev/null)" || rc=$?  # swallow-ok: rc is read below
    fi
    tp="$(jq -r 'if type == "object" and has("test_project") then (.test_project // "") else error end' <<< "$json" 2>/dev/null)" || json=""
    if [ "$rc" -ne 0 ] || [ -z "$json" ]; then
        emit INFO C96-jira-test-project "jira live-test --json gave no readable answer (exit $rc) -- the Jira test project was not checked" \
            "run: node $REPO_ROOT/scripts/jira/dist/index.js live-test --json"
        return 0
    fi
    if [ -n "$tp" ]; then
        emit OK C96-jira-test-project "JIRA_TEST_PROJECT=$tp: live-test Jira writes go only there"
        return 0
    fi
    problem="$(jq -r '.problem // ""' <<< "$json" 2>/dev/null)" || problem=""
    case "$problem" in
        ''|"no JIRA_TEST_PROJECT is set"*)
            emit WARN C96-jira-test-project "no Jira test project is configured, so a live-test brief cannot be generated and a live Jira write is refused" \
                "himmelctl config set jira.testProject <KEY>" ;;
        *)
            emit WARN C96-jira-test-project "the Jira test project is not valid: $problem -- a live-test brief cannot be generated and a live Jira write is refused" \
                "himmelctl config set jira.testProject <KEY> (a project that is not a work project)" ;;
    esac
}

check_c41_mcp_argv_key() {
    if ! command -v jq >/dev/null 2>&1; then
        emit INFO C41-mcp-argv-key "jq not found -- MCP argv-credential scan skipped"
        return
    fi
    local root="${HIMMEL_DOCTOR_MCP_ROOT:-$REPO_ROOT}" f shown out rc name what n=0 hits=0 bad=0 acked=0
    local ack_file="${HIMMEL_DOCTOR_ACK_FILE:-${HOME:-}/.claude/himmel/doctor-ack.txt}"
    local remedy="move the key into the server's env block (mcpServers.<name>.env) or a file the server reads, never an args element; then rotate the exposed key. Do NOT swap in \${VAR} inside args: the expanded value is still on the child's argv, and Claude Code documents expansion for .mcp.json only. Use the server's env field (mcpServers.<name>.env, \${VAR} expands there), if the server reads the key from its environment; the key you put there must be the one the server was signed in with (a sign-in key and a .env key may differ -- never assume they match). To accept the exposure, add the line 'C41-mcp-argv-key <server>' to $ack_file"
    # shellcheck disable=SC2016
    local program='
        def toks: sub("^-+"; "") | gsub("(?<lo>[a-z0-9])(?<up>[A-Z])"; "\(.lo)-\(.up)") | ascii_downcase | split("[-_]"; null);
        def bareflag: test("^-{1,2}[A-Za-z][A-Za-z0-9_-]*$");
        def credflag: toks as $t
            | ($t | any(.[]; IN("key","apikey","token","secret","password","passwd","credential","credentials")))
              and (($t | last) | IN("file","path","env","name","dir","var","id") | not);
        def generic: test("^[A-Za-z0-9]{32,}$") and test("[0-9]") and test("[A-Za-z]");
        def keyval: test("^(sk-[A-Za-z0-9_-]{20,}|fc-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[A-Za-z0-9_-]{30,}|eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}(\\.[A-Za-z0-9_-]*)?)$") or generic;
        def urlcred: test("[?&][A-Za-z_-]*(key|token|secret|password|passwd|credential)[A-Za-z_-]*=[^&]+"; "i");
        def hits: . as $a
            | range(0; length) as $i
            | $a[$i] as $x
            | (if $i > 0 then $a[$i - 1] else null end) as $p
            | (($p | type) == "string" and ($p | bareflag) and ($p | credflag)) as $afterflag
            | if ($x | type) != "string" then empty
              elif ($x | test("^-{0,2}[A-Za-z][A-Za-z0-9_-]*=.+$")) then
                  ($x | capture("^(?<f>-{0,2}[A-Za-z][A-Za-z0-9_-]*)=(?<v>.+)$")) as $c
                  | if ($c.f | credflag) then "flag \($c.f)"
                    elif ($c.v | keyval) then "key-shaped argument args[\($i)]"
                    elif ($c.v | urlcred) then "URL argument args[\($i)] carrying a credential query parameter"
                    else empty end
              elif ($x | bareflag) then
                  if ($x | credflag) and (($a[$i + 1] | type) == "string") and (($a[$i + 1] | startswith("-")) | not) and ($a[$i + 1] != "")
                  then "flag \($x)" else empty end
              elif ($afterflag | not) and ($x | keyval) then "key-shaped argument args[\($i)]"
              elif ($x | urlcred) then "URL argument args[\($i)] carrying a credential query parameter"
              else empty end;
        [ (.mcpServers | objects | to_entries[]),
          (.projects | objects | .[] | objects | .mcpServers | objects | to_entries[]) ]
        | .[] | select(.value | type == "object") | .key as $n
        | [ .value.args | arrays | hits ] | unique
        | select(length > 0)
        | [$n, join(", ")] | @tsv'
    for f in "${HOME:-}/.claude.json" "$root/.mcp.json" "$root"/.claude/mcp-profiles/local.*.json "$root"/marketplace/plugins/*/.mcp.json; do
        [ -f "$f" ] || continue
        shown="$f"
        case "$f" in
            "$root"/*) shown="${f#"$root"/}" ;;
            "${HOME:-/nonexistent}"/*) shown="~${f#"$HOME"}" ;;
        esac
        out="$(jq -r "$program" "$f" 2>/dev/null)"; rc=$?
        if [ "$rc" -ne 0 ]; then
            bad=$((bad+1))
            emit INFO C41-mcp-argv-key "could not parse $shown -- MCP argv-credential scan skipped for it"
            continue
        fi
        n=$((n+1))
        while IFS=$'\t' read -r name what; do
            [ -n "$name" ] || continue
            if [ -f "$ack_file" ] && grep -qxF "C41-mcp-argv-key $name" "$ack_file" 2>/dev/null; then
                acked=$((acked+1))
                emit INFO C41-mcp-argv-key "MCP server '$name' ($shown) passes a credential on its command line ($what) -- acknowledged by the operator in $ack_file"
                continue
            fi
            hits=$((hits+1))
            emit WARN C41-mcp-argv-key "MCP server '$name' ($shown) passes a credential on its command line ($what) -- readable by any local user via ps and /proc/<pid>/cmdline" "$remedy"
        done <<< "$out"
    done
    if [ "$hits" -gt 0 ] || [ "$bad" -gt 0 ] || [ "$acked" -gt 0 ]; then
        return
    fi
    if [ "$n" -eq 0 ]; then
        emit OK C41-mcp-argv-key "no MCP server config found to scan"
    else
        emit OK C41-mcp-argv-key "scanned $n MCP config file(s); no credential passed on a server command line"
    fi
}

check_c42_sweep_health() {
    local script="${DOCTOR_SWEEP_HEALTH_SCRIPT:-$REPO_ROOT/scripts/worktree.sh}"
    [ -f "$script" ] || { emit OK C42-sweep-health "sweep-health script not found (skipped)"; return; }
    local out rc n=0 line remedy kc_noted=0
    out="$(cd "$REPO_ROOT" 2>/dev/null && bash "$script" prune --health 2>/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        emit INFO C42-sweep-health "sweep health check could not run (exit $rc)" "bash scripts/worktree.sh prune --health   # investigate directly"
        return
    fi
    if [ -z "$out" ]; then
        if [ "$rc" -ne 0 ]; then
            emit INFO C42-sweep-health "sweep health check exited $rc with no alarm lines" "bash scripts/worktree.sh prune --health   # investigate directly"
        else
            emit OK C42-sweep-health "sweep healthy (no lost commits, stuck deletions or sweep errors)"
        fi
        return
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        n=$((n+1))
        case "$line" in
            LOST-COMMITS*) remedy="git log <branch> --not origin/main   # then open a PR or cherry-pick the commits" ;;
            STUCK*)        remedy="bash scripts/worktree.sh prune --dry-run   # fix the named reason, then re-run /clean" ;;
            *)             remedy="bash scripts/unlanded-work.sh --health   # investigate directly" ;;
        esac
        case "$line" in
            "SWEEP-ERROR (forge)"*)
                if [ "$kc_noted" = 1 ] || forge_keychain_locked; then
                    [ "$kc_noted" = 1 ] || emit INFO C42-sweep-health "unverified: Keychain locked in this session (PR listing needs gh's token)" "for unattended runs set GH_TOKEN — see docs/setup/new-machine.md macOS section"
                    kc_noted=1
                    continue
                fi ;;
        esac
        emit WARN C42-sweep-health "$line" "$remedy"
    done <<< "$out"
}

check_c43_rtk_bare_hook() {
    [ -f "$SETTINGS" ] || { emit OK C43-rtk-hook "no settings.json (nothing to check)"; return; }
    command -v jq >/dev/null 2>&1 || { emit INFO C43-rtk-hook "jq not found -- bare rtk hook scan skipped"; return; }
    # shellcheck source=scripts/lib/reconcile-rtk-hook.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/reconcile-rtk-hook.sh"
    local n rc
    n="$(jq -r --arg re "$BARE_RTK_RE" '[(.hooks.PreToolUse[]?.hooks[]? | select((.command // "") | test($re)))] | length' "$SETTINGS" 2>/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ]; then
        emit INFO C43-rtk-hook "could not parse $SETTINGS -- bare rtk hook scan skipped"
    elif [ "$n" -gt 0 ] 2>/dev/null; then
        emit WARN C43-rtk-hook "bare 'rtk hook claude' PreToolUse entry present ($n) -- it bypasses rtk-hook-guard.sh, so rtk find silently mishandles -not/-exec/-o/-a/-delete/!/(...)/-prune again and luna runbook clip scans break" "bash scripts/lib/reconcile-rtk-hook.sh ~/.claude/settings.json <himmel-path>  # do NOT re-run rtk init -g -- it just re-adds the bare entry the reconcile removes"
    else
        emit OK C43-rtk-hook "no bare rtk hook entry (guard-wrapped or absent)"
    fi
}

check_c44_skill_index() {
    local qmd_probe="${HIMMEL_DOCTOR_SKILL_INDEX_QMD:-}"
    local list_out
    if [ -n "$qmd_probe" ]; then
        if [ ! -x "$qmd_probe" ]; then
            emit INFO C44-skill-index "qmd not resolvable on this machine -- /skill-find check skipped (qmd is optional)"
            return
        fi
        list_out="$("$qmd_probe" collection list 2>/dev/null)"
    else
        # shellcheck source=scripts/lib/qmd-bin.sh
        # shellcheck disable=SC1091
        . "$REPO_ROOT/scripts/lib/qmd-bin.sh"
        if ! has_qmd; then
            emit INFO C44-skill-index "qmd not resolvable on this machine -- /skill-find check skipped (qmd is optional)"
            return
        fi
        list_out="$(qmd_cmd collection list 2>/dev/null)"
    fi
    local files_line count
    files_line="$(printf '%s\n' "$list_out" | grep -A2 '^skills (' | grep 'Files:')"
    count="$(printf '%s' "$files_line" | grep -oE '[0-9]+' || true)"
    if [ -z "$count" ] || [ "$count" -eq 0 ]; then
        local sj="" node_bin="" qmd_wanted=""
        if [ -n "${DOCTOR_STATUS_JSON:-}" ]; then
            sj="$(cat "$DOCTOR_STATUS_JSON" 2>/dev/null)"
        elif node_bin="$(resolve_node 2>/dev/null)" && [ -f "$REPO_ROOT/scripts/himmelctl/bin.js" ]; then
            sj="$("$node_bin" "$REPO_ROOT/scripts/himmelctl/bin.js" status --json 2>/dev/null)"
        fi
        if [ -n "$sj" ] && command -v jq >/dev/null 2>&1; then
            qmd_wanted="$(printf '%s' "$sj" | jq -er '.items | arrays | [.[] | select(.id == "qmd-index")] | if length == 0 then empty elif any(.[]; .desired == true) then "1" elif all(.[]; .desired == false) then "0" else empty end' 2>/dev/null)" || qmd_wanted=""
        fi
        if [ "$qmd_wanted" = 0 ]; then
            emit INFO C44-skill-index "qmd-index not wanted on this install (himmelctl status) -- /skill-find index not checked"
            return
        fi
        emit FAIL C44-skill-index \
            "the 'skills' qmd collection is missing or empty -- /skill-find silently reverts to guessing skill/command names" \
            "bash scripts/skill-index/ensure-skill-index.sh   (or: himmelctl ensure)"
        return
    fi
    emit OK C44-skill-index "'skills' qmd collection present ($count files)"
}

check_c46_plugin_enabled_missing() {
    local proj_dir="${HIMMEL_DOCTOR_PROJECT_CLAUDE_DIR:-$REPO_ROOT/.claude}"
    local bin="${HIMMEL_DOCTOR_CLAUDE_BIN:-claude}"
    if [ "$bin" = claude ]; then bin="$(command -v claude 2>/dev/null || true)"; fi
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        emit INFO C46-plugin-enabled-missing "claude not resolvable -- enabled-but-not-installed plugin scan skipped"
        return
    fi
    command -v jq >/dev/null 2>&1 || { emit INFO C46-plugin-enabled-missing "jq not found -- enabled-but-not-installed plugin scan skipped"; return; }
    local list_json installed
    if ! list_json="$("$bin" plugin list --json 2>/dev/null)" || [ -z "$list_json" ] || ! installed="$(printf '%s' "$list_json" | jq -r --arg root "$REPO_ROOT" 'if type == "array" then .[] | select((.projectPath // null) == null or .projectPath == $root) | .id // empty else error("not an array") end' 2>/dev/null | sort -u)"; then
        emit INFO C46-plugin-enabled-missing "'claude plugin list --json' failed or was not a JSON array -- scan skipped"
        return
    fi
    local f id ids n=0 detail="" bad=""
    for f in "$SETTINGS" "$CLAUDE_DIR_R/settings.local.json" "$proj_dir/settings.json" "$proj_dir/settings.local.json"; do
        [ -f "$f" ] || continue
        if ! ids="$(jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$f" 2>/dev/null)"; then
            bad="$bad $f;"; continue
        fi
        while IFS= read -r id; do
            [ -n "$id" ] || continue
            case $'\n'"$installed"$'\n' in *$'\n'"$id"$'\n'*) continue ;; esac
            n=$((n+1)); detail="$detail $id ($f);"
        done <<< "$ids"
    done
    if [ "$n" -gt 0 ]; then
        [ -z "$bad" ] || detail="$detail (unparseable, not scanned:$bad)"
        emit WARN C46-plugin-enabled-missing "$n plugin(s) enabled but not installed:$detail" "set them false in the named file (or 'claude plugin install <id>'); /plugin Errors tab reports the same"
    elif [ -n "$bad" ]; then
        emit INFO C46-plugin-enabled-missing "could not parse enabledPlugins in:$bad scan incomplete"
    else
        emit OK C46-plugin-enabled-missing "every enabledPlugins=true entry is installed"
    fi
}

c76_path_gone() {
    local p="$1"
    if [ -e "$p" ] || [ -L "$p" ]; then return 1; fi
    p="$(dirname "$p")"
    while [ "$p" != "/" ] && [ "$p" != "." ]; do
        if [ -d "$p" ]; then [ -x "$p" ] && return 0; return 1; fi
        if [ -L "$p" ]; then return 1; fi
        p="$(dirname "$p")"
    done
    return 0
}

check_c76_duplicate_plugin_installs() {
    local max="${HIMMEL_DOCTOR_DUP_PLUGIN_MAX:-5}"
    local bin="${HIMMEL_DOCTOR_CLAUDE_BIN:-claude}"
    if [ "$bin" = claude ]; then bin="$(command -v claude 2>/dev/null || true)"; fi
    if [ -z "$bin" ] || [ ! -x "$bin" ]; then
        emit INFO C76-duplicate-plugin-installs "claude not resolvable -- duplicate plugin install scan skipped"
        return
    fi
    command -v jq >/dev/null 2>&1 || { emit INFO C76-duplicate-plugin-installs "jq not found -- duplicate plugin install scan skipped"; return; }
    local list_json rows
    if ! list_json="$("$bin" plugin list --json 2>/dev/null)" || [ -z "$list_json" ] || ! rows="$(printf '%s' "$list_json" | jq -r 'if type == "array" then .[] | select((.scope == "project" or .scope == "local") and ((.projectPath // "") | type == "string" and startswith("/"))) | [.id, .projectPath] | @tsv else error("not an array") end' 2>/dev/null)"; then
        emit INFO C76-duplicate-plugin-installs "'claude plugin list --json' failed or was not a JSON array -- scan skipped"
        return
    fi
    local id ppath gone_ids="" live_ids=""
    while IFS=$'\t' read -r id ppath; do
        [ -n "$id" ] || continue
        ppath="${ppath//\\\\/\\}"
        if c76_path_gone "$ppath"; then gone_ids="${gone_ids}${id}"$'\n'; else live_ids="${live_ids}${id}"$'\n'; fi
    done <<< "$rows"
    local gone live worst sev=WARN
    gone="$(printf '%s' "$gone_ids" | sort | uniq -c | awk '$1 >= 2 { c = $1; $1 = ""; sub(/^ /, ""); printf "%s x%d\n", $0, c }')"
    live="$(printf '%s' "$live_ids" | sort | uniq -c | awk '{ c = $1; $1 = ""; sub(/^ /, ""); printf "%s x%d\n", $0, c }')"
    [ -z "$live" ] || emit INFO C76-duplicate-plugin-installs "project/local entries for folders that exist (not stale: live workers, or folders the prune cannot judge), per plugin: $(printf '%s' "$live" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
    if [ -z "$gone" ]; then
        emit OK C76-duplicate-plugin-installs "no plugin has 2 or more project/local entries for a folder that is gone"
        return
    fi
    worst="$(printf '%s\n' "$gone" | sed 's/.* x//' | sort -n | tail -n 1)"
    [ "$worst" -le "$max" ] || sev=FAIL
    emit "$sev" C76-duplicate-plugin-installs "plugin(s) with project/local installs for folders that no longer exist (limit $max): $(printf '%s' "$gone" | tr '\n' ',' | sed 's/,$//; s/,/, /g')" \
        "each copy loads and costs startup time and context; dry-run, then add --apply: bash \"$REPO_ROOT/scripts/setup/dedupe-plugin-installs.sh\" --prune-gone"
}

check_c47_runaway_procs() {  # t13b-ok: doctor row that reads ps only, kills nothing
    local ps_bin="${HIMMEL_DOCTOR_RUNAWAY_PS:-ps}"
    local min_age="${HIMMEL_DOCTOR_RUNAWAY_MIN_AGE_MIN:-30}" cpu_min="${HIMMEL_DOCTOR_RUNAWAY_CPU_PCT:-90}"
    local rows pid etime pcpu args secs d hms found=0 shown=0
    case "$min_age" in ''|*[!0-9]*) min_age=30 ;; esac
    case "$cpu_min" in ''|*[!0-9]*) cpu_min=90 ;; esac
    min_age=$((10#$min_age)); cpu_min=$((10#$cpu_min))
    command -v "$ps_bin" >/dev/null 2>&1 || return 0
    rows="$("$ps_bin" -U "$(id -un)" -o pid= -o etime= -o pcpu= -o args= 2>/dev/null)" || return 0
    while read -r pid etime pcpu args; do
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        case "$args" in *qmd*|*hook.sh*|*"bash scripts/"*) ;; *) continue ;; esac
        d=0; hms="$etime"
        case "$etime" in *-*) d="${etime%%-*}"; hms="${etime#*-}" ;; esac
        case "$hms" in *:*:*) ;; *) hms="0:$hms" ;; esac
        secs=$(( 10#$d * 86400 + 10#${hms%%:*} * 3600 + 10#$(echo "$hms" | cut -d: -f2) * 60 + 10#${hms##*:} ))
        [ "$secs" -ge $((min_age * 60)) ] || continue
        case "${pcpu%%.*}" in ''|*[!0-9]*) continue ;; esac
        [ "$((10#${pcpu%%.*}))" -ge "$cpu_min" ] || continue
        found=$((found+1))
        [ "$shown" -lt 5 ] || continue
        shown=$((shown+1))
        emit WARN C47-runaway-procs "pid $pid up $etime at ${pcpu}% CPU: ${args:0:160}" "report only, nothing is killed; inspect it and kill it yourself if it is stuck (thresholds: HIMMEL_DOCTOR_RUNAWAY_MIN_AGE_MIN=$min_age, HIMMEL_DOCTOR_RUNAWAY_CPU_PCT=$cpu_min)"  # t13b-ok: doctor report text, kills nothing
    done <<< "$rows"
    if [ "$found" -eq 0 ]; then
        emit OK C47-runaway-procs "no himmel-shaped process older than ${min_age}m is pegging a core (>= ${cpu_min}% CPU)"
    elif [ "$found" -gt "$shown" ]; then
        emit INFO C47-runaway-procs "$((found - shown)) more runaway process(es) not listed"
    fi
}

check_c54_hook_copy_reaper() {  # t13b-ok: doctor row that runs the reaper report-only, kills nothing
    local reaper="${HIMMEL_DOCTOR_HOOK_REAPER:-$REPO_ROOT/scripts/handover/chief-kit/hook-copy-reaper.sh}"
    local out rc line found=0 shown=0
    [ -f "$reaper" ] || return 0
    out="$(bash "$reaper" 2>&1)"; rc=$?
    case "$rc" in
        0) emit OK C54-hook-copy-reaper "no orphaned hook copy is spinning a core" ;;
        1)
            while IFS= read -r line; do
                case "$line" in pid=*) ;; *) continue ;; esac
                found=$((found+1))
                [ "$shown" -lt 5 ] || continue
                shown=$((shown+1))
                emit WARN C54-hook-copy-reaper "orphaned hook copy: ${line:0:200}" "report only, nothing is killed; inspect it, then: bash $REPO_ROOT/scripts/handover/chief-kit/hook-copy-reaper.sh --kill"  # t13b-ok: doctor report text, kills nothing
            done <<< "$out"
            [ "$found" -le "$shown" ] || emit INFO C54-hook-copy-reaper "$((found - shown)) more orphaned hook copy(ies) not listed"
            [ "$found" -gt 0 ] || emit WARN C54-hook-copy-reaper "hook-copy-reaper.sh exited rc=1 but printed no pid= rows: ${out:0:160}"
            ;;
        *) emit WARN C54-hook-copy-reaper "hook-copy-reaper.sh failed rc=$rc: ${out:0:160}" "run it by hand: bash $REPO_ROOT/scripts/handover/chief-kit/hook-copy-reaper.sh" ;;
    esac
}

check_c55_project_mode() {
    local lib="$REPO_ROOT/scripts/lib/project-mode.sh" out rc=0 tracker forge req
    [ -f "$lib" ] || return 0
    # shellcheck disable=SC1090  # the judged checkout's resolver
    out=$( { cd "$REPO_ROOT" && . "$lib" && t=$(project_mode_tracker) && f=$(project_mode_forge --quiet) \
        && r=$(project_mode_id_required) && printf '%s %s %s\n' "$t" "$f" "$r"; } 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        emit WARN C55-project-mode "tracker/forge unresolved: $(printf '%s' "$out" | tail -n 1)" \
            "fix TRACKER / FORGE or git config himmel.tracker / himmel.forge (docs/configuration.md#tracker-and-forge)"
        return
    fi
    read -r tracker forge req <<< "$out"
    if [ "$req" = 0 ]; then req="ticket ID not required"; else req="ticket ID required"; fi
    emit OK C55-project-mode "tracker=$tracker forge=$forge ($req)"
}

check_c58_mcp_sdk_v1() {
    local lint="$REPO_ROOT/scripts/lint/check-mcp-sdk-v1.sh" out rc=0
    [ -f "$lint" ] || return 0
    out="$(bash "$lint" "$REPO_ROOT" 2>&1)" || rc=$?
    case "$rc" in
        0) emit OK C58-mcp-sdk-v1 "no @modelcontextprotocol/sdk (v1) dependency or import" ;;
        1) emit WARN C58-mcp-sdk-v1 "v1 MCP SDK in tracked files: $(printf '%s' "$out" | grep -v '^NOTE' | head -n 3 | tr '\n' ';')" \
               "migrate to @modelcontextprotocol/server 2.3.1 (docs/internals/mcp-servers.md), then: bash $REPO_ROOT/scripts/lint/check-mcp-sdk-v1.sh" ;;
        *) emit WARN C58-mcp-sdk-v1 "check-mcp-sdk-v1.sh could not evaluate rc=$rc: ${out:0:160}" ;;
    esac
}

check_c48_tmp_usage() {
    local df_bin="${HIMMEL_DOCTOR_TMP_DF:-df}" stat_bin="${HIMMEL_DOCTOR_TMP_STAT:-stat}" pct type over=80 limit="(warn at 80%)"
    command -v "$df_bin" >/dev/null 2>&1 || return 0
    pct="$("$df_bin" -P /tmp 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')"
    case "$pct" in ''|*[!0-9]*) return 0 ;; esac
    type="$("$stat_bin" -f -c %T /tmp 2>/dev/null)" || type=""
    case "$type" in
        tmpfs|ramfs) over=51 limit="(warn above 50%); it is a RAM disk ($type), so these files use memory" ;;
    esac
    if [ "$((10#$pct))" -ge "$over" ]; then
        emit WARN C48-tmp-usage "/tmp is ${pct}% full $limit" "run: bash $REPO_ROOT/scripts/tmp-reap.sh (dry-run lists what it would archive and reap), then re-run it with --apply"
    else
        emit OK C48-tmp-usage "/tmp is ${pct}% full $limit"
    fi
}

check_c51_firecrawl_parked() {
    local f="${HIMMEL_FIRECRAWL_PARKED:-}" now
    if [ -z "$f" ] && ! f="$(ledger_registry_path firecrawl-parked)"; then
        emit INFO C51-firecrawl-parked "ledger registry unreadable - cannot locate the Firecrawl-parked state"
        return 0
    fi
    if [ ! -f "$f" ] || ! command -v jq >/dev/null 2>&1; then
        emit OK C51-firecrawl-parked "no Firecrawl-parked items"
        return 0
    fi
    local parked status reason reset n=0 vault item site
    parked="$(jq -rRs '
        [split("\n")[] | (try fromjson catch empty) | select(type == "object")] as $rows
        | reduce $rows[] as $r ({items: {}, st: null};
            if   $r.kind == "parked"      then .items[(($r.vault // "") + "\u0000" + ($r.item // ""))] = $r
            elif $r.kind == "resolved"    then del(.items[(($r.vault // "") + "\u0000" + ($r.item // ""))])
            elif $r.kind == "unavailable" then .st = $r
            elif $r.kind == "available"   then .st = null | .items |= with_entries(select(.value.call_site != "follow-web"))
            else . end)
        | (.items | to_entries[] | .value | [(.call_site // ""), (.vault // ""), (.item // "")] | @tsv),
          "STATUS\t" + (.st.reason // "") + "\t" + (.st.reset // "")
    ' "$f" 2>/dev/null)"
    status="$(printf '%s\n' "$parked" | awk -F'\t' '$1=="STATUS" {print $2 "\t" $3}' | tail -1)"
    reason="${status%%$'\t'*}"; reset="${status#*$'\t'}"
    while IFS=$'\t' read -r site vault item; do
        if [ -z "$site" ] || [ "$site" = STATUS ]; then continue; fi
        if [ "$site" = follow-web ] || [ -f "$vault/$item" ]; then n=$((n+1)); fi
    done <<< "$parked"
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [ "$n" -eq 0 ]; then
        if [ -n "$reason" ] && [ -n "$reset" ] && [[ "$reset" > "$now" ]]; then
            emit WARN C51-firecrawl-parked "Firecrawl unavailable ($reason), no items parked yet" "credits return around ${reset%%T*}; harvests skip Firecrawl until then"
        else
            emit OK C51-firecrawl-parked "no Firecrawl-parked items"
        fi
        return 0
    fi
    local rd="${reset%%T*}"
    emit WARN C51-firecrawl-parked "$n item(s) parked: Firecrawl unavailable (${reason:-unknown})" "parked items retry automatically on the next harvest once credits return (reset ${rd:-unknown})"
}

# billed-exempt: read-only diagnostic; it sources the llm-backend.sh resolver to name a backend and makes no model call
check_c52_graphify_ollama() {
    local backend
    # shellcheck source=lib/llm-backend.sh
    . "$SELF_DIR/lib/llm-backend.sh"
    if ! backend="$(llm_backend_resolve "${GRAPH_CADENCE_SEMANTIC_BACKEND:-claude-cli}")"; then
        emit WARN C52-graphify-ollama "GRAPH_CADENCE_SEMANTIC_BACKEND='${GRAPH_CADENCE_SEMANTIC_BACKEND}' is not accepted -- graph-cadence will refuse it" "set GRAPH_CADENCE_SEMANTIC_BACKEND to claude-cli or claude-api (local Ollama is not used)"
        return 0
    fi
    if [ "$backend" != ollama ]; then
        emit OK C52-graphify-ollama "graph-cadence semantic backend is $backend -- Graphify is NOT using local Ollama"
        return 0
    fi
    emit WARN C52-graphify-ollama "GRAPH_CADENCE_SEMANTIC_BACKEND=ollama -- graph-cadence's semantic step would use local Ollama, which himmel does not use" "unset GRAPH_CADENCE_SEMANTIC_BACKEND (default claude-cli) or set it to claude-api or claude-cli"
}

check_c53_vm_mode() {
    # shellcheck source=lib/vm-mode.sh
    . "$SELF_DIR/lib/vm-mode.sh"
    vm_mode_load
    if [ -n "$VM_MODE_NOTE" ]; then
        emit WARN C53-vm-mode "vm.mode resolves to none because $VM_MODE_NOTE — every VM-proof hold stays HELD" \
            "set vm.mode to local, remote (with vm.remote.ssh) or none in ~/.himmel/config.json (docs/setup/vm-mode.md)"
        return
    fi
    if [ "$VM_MODE" = none ]; then
        emit INFO C53-vm-mode "vm.mode=none — no VM proof; a VM-proof hold needs an operator ack plus a rollback point and is never auto-released" \
            "docs/setup/vm-mode.md"
        return
    fi
    local host="${VM_MODE_HOST#*@}" port="$VM_MODE_PORT" probe="${HIMMEL_DOCTOR_VM_PROBE:-}" rc=0 timeout_bin="" t g k v via="" unresolved=""
    for t in ${HIMMEL_DOCTOR_TIMEOUT_BINS:-timeout gtimeout}; do
        timeout_bin="$(command -v "$t" 2>/dev/null)" && break
        timeout_bin=""
    done
    if [ "$VM_MODE" = remote ] && [ -n "$timeout_bin" ] && command -v ssh >/dev/null 2>&1; then
        g="$("$timeout_bin" 5 ssh -G -p "$VM_MODE_PORT" "$VM_MODE_HOST" 2>/dev/null)" \
            || { g=""; unresolved="; ssh -G failed, probed the configured host as written"; }
        while read -r k v; do
            case "$k" in
                hostname) [ -n "$v" ] && host="$v" ;;
                port) case "$v" in '' | *[!0-9]*) ;; *) port="$v" ;; esac ;;
                proxyjump | proxycommand) [ -n "$v" ] && [ "$v" != none ] && via="$k" ;;
            esac
        done <<EOF
$g
EOF
    fi
    if [ -n "$via" ]; then
        emit INFO C53-vm-mode "vm.mode=remote ($VM_MODE_HOST:$VM_MODE_PORT) is reached through an ssh $via — reachability not probed (a TCP probe cannot follow it)" \
            "check it with: ssh -p $VM_MODE_PORT $VM_MODE_HOST true"
        return
    fi
    local resolved=""
    [ "$host:$port" = "${VM_MODE_HOST#*@}:$VM_MODE_PORT" ] || resolved=" (ssh config: $host:$port)"
    if [ -n "$probe" ]; then
        if [ ! -x "$probe" ]; then
            emit OK C53-vm-mode "vm.mode=$VM_MODE ($VM_MODE_HOST:$VM_MODE_PORT; reachability not probed)"
            return
        fi
        "$probe" "$host" "$port" >/dev/null 2>&1 || rc=$?
    else
        if [ -n "$timeout_bin" ]; then
            # shellcheck disable=SC2016  # $1 $2 expand in the child shell
            "$timeout_bin" 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" >/dev/null 2>&1 || rc=$?
        else
            emit INFO C53-vm-mode "vm.mode=$VM_MODE ($VM_MODE_HOST:$VM_MODE_PORT), reachability not probed: no timeout binary" \
                "install coreutils timeout to enable the probe"
            return
        fi
    fi
    if [ "$rc" -eq 0 ]; then
        emit OK C53-vm-mode "vm.mode=$VM_MODE, VM ssh port reachable at $VM_MODE_HOST:$VM_MODE_PORT$resolved$unresolved"
    elif [ -n "$unresolved" ]; then
        emit INFO C53-vm-mode "vm.mode=remote, remote VM not reachable at $VM_MODE_HOST:$VM_MODE_PORT$unresolved" \
            "check the target with: ssh -G -p $VM_MODE_PORT $VM_MODE_HOST, then: ssh -p $VM_MODE_PORT $VM_MODE_HOST true"
    elif [ "$VM_MODE" = local ]; then
        emit INFO C53-vm-mode "vm.mode=local, local test VM not reachable at $VM_MODE_HOST:$VM_MODE_PORT (it is started on demand)" \
            "start it with the himmel-ops:vm skill before a VM-proof step"
    else
        emit WARN C53-vm-mode "vm.mode=remote, remote VM not reachable at $VM_MODE_HOST:$VM_MODE_PORT$resolved — VM-proof holds cannot be lifted" \
            "check vm.remote in ~/.himmel/config.json and that the VM is up (docs/setup/vm-mode.md)"
    fi
}

check_c57_dotenv_allowlists() {
    local audit="$REPO_ROOT/scripts/lib/dotenv-audit.mjs" rows sev msg node_bin
    if [ ! -f "$audit" ]; then
        emit WARN C57-dotenv-allowlists "dotenv consumer audit is missing" "run himmel-update"
        return
    fi
    if ! node_bin="$(resolve_node 2>/dev/null)" || ! rows="$("$node_bin" "$audit" "$REPO_ROOT" 2>/dev/null)"; then
        emit WARN C57-dotenv-allowlists "could not audit .env consumer allowlists" "check the Node runtime and scripts/lib/dotenv-audit.mjs"
        return
    fi
    while IFS=$'\t' read -r sev msg; do
        [ -n "$sev" ] || continue
        emit "$sev" C57-dotenv-allowlists "$msg" "each loader must name its consumed keys; unused names can be intentional (for example a future API lane)"
    done <<< "$rows"
}

check_c59_codex_quota_cache() {
    local cache="${CODEX_USAGE_CACHE:-${HOME:-}/.himmel/cache/codex-bank.json}"
    local ttl=21600 cmd="bun $REPO_ROOT/scripts/lanes/codex-usage-probe.ts"
    local at captured now age
    case "${CODEX_USAGE_CACHE_TTL_SECONDS:-}" in
        '' | *[!0-9]*) ;;
        *) if [ "$((10#$CODEX_USAGE_CACHE_TTL_SECONDS))" -gt 0 ]; then ttl="$CODEX_USAGE_CACHE_TTL_SECONDS"; fi ;;
    esac
    case "$ttl" in '' | *[!0-9]*) ttl=21600 ;; *) ttl=$((10#$ttl)) ;; esac
    if [ ! -f "$cache" ]; then
        emit INFO C59-codex-quota-cache "no codex quota cache at $cache — the codex lane reads unmeasurable until the probe has run once" "run: $cmd"
        return
    fi
    command -v jq >/dev/null 2>&1 || { emit INFO C59-codex-quota-cache "jq not on PATH — codex quota cache age not checked"; return; }
    at="$(jq -r '.capturedAt // empty' "$cache" 2>/dev/null)" || at=""
    captured=""
    if [ -n "$at" ]; then
        at="${at%%.*}"; at="${at%Z}"
        captured="$(date -u -d "${at}Z" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%S' "$at" +%s 2>/dev/null)" || captured=""
    fi
    if [ -z "$captured" ]; then
        emit WARN C59-codex-quota-cache "codex quota cache at $cache has no usable capturedAt — bank-status reads codex as unmeasurable" "run: $cmd"
        return
    fi
    now="$(date +%s)"
    age=$((now - captured))
    if [ "$age" -gt "$ttl" ]; then
        emit WARN C59-codex-quota-cache "codex quota cache is $((age / 3600))h old (TTL $((ttl / 3600))h) — bank-status reports codex=? (unmeasurable)" "run: $cmd"
    else
        emit OK C59-codex-quota-cache "codex quota cache is $((age / 60))min old (TTL $((ttl / 3600))h)"
    fi
}

check_c68_konsole_dbus() {
    local rc="${XDG_CONFIG_HOME:-${HOME:-}/.config}/konsolerc"
    if ! command -v "${DOCTOR_KONSOLE:-konsole}" >/dev/null 2>&1; then
        emit INFO C68-konsole-dbus "konsole not installed — bus-idle-waker's sendText wake is not used here"
        return
    fi
    if [ -f "$rc" ] && awk '/^\[/ { in_win = ($0 == "[KonsoleWindow]") } in_win && /^EnableSecuritySensitiveDBusAPI[ \t]*=/ { on = ($0 ~ /=[ \t]*true[ \t]*$/) } END { exit !on }' "$rc" 2>/dev/null; then
        emit OK C68-konsole-dbus "konsolerc sets EnableSecuritySensitiveDBusAPI=true ($rc)"
        return
    fi
    emit WARN C68-konsole-dbus "$rc lacks EnableSecuritySensitiveDBusAPI=true under [KonsoleWindow] — konsole refuses sendText, so bus-idle-waker cannot wake an idle chief (rc 3)" \
        "add 'EnableSecuritySensitiveDBusAPI=true' under [KonsoleWindow] in $rc, then restart konsole"
}

check_c71_verdict_scratch() {
    local dir="${HIMMEL_DOCTOR_VERDICT_CACHE:-${HOME:-}/.cache/himmel/verdicts}"
    local limit_kb="${HIMMEL_DOCTOR_VERDICT_CACHE_KB:-5242880}" kb
    case "$limit_kb" in ''|*[!0-9]*) limit_kb=5242880 ;; esac
    limit_kb=$((10#$limit_kb))
    if [ ! -d "$dir" ]; then
        emit OK C71-verdict-scratch "no judge scratch cache at $dir"
        return 0
    fi
    kb="$(du -sk "$dir" 2>/dev/null | awk '{print $1}')"
    case "$kb" in ''|*[!0-9]*) emit INFO C71-verdict-scratch "could not size $dir"; return 0 ;; esac
    if [ "$kb" -gt "$limit_kb" ]; then
        emit WARN C71-verdict-scratch "judge scratch at $dir is $((kb / 1024)) MB (warn above $((limit_kb / 1024)) MB)" \
            "run: bash $REPO_ROOT/scripts/handover/chief-kit/verdict-retention.sh prune --unproven-older-than 14 (dry run lists what it would remove and why; plain prune frees only scratch whose PR is provably closed), then re-run it with --apply"
    else
        emit OK C71-verdict-scratch "judge scratch at $dir is $((kb / 1024)) MB (warn above $((limit_kb / 1024)) MB)"
    fi
}

check_c70_graph_semantic() {
    local out="${HIMMEL_DOCTOR_GRAPH_OUT:-$REPO_ROOT/graphify-out}"
    local check="${HIMMEL_DOCTOR_GRAPH_CHECK:-$SELF_DIR/graphify/check-graph-freshness.sh}"
    local slug cadence_out station_last cadence_last role remedy gc="$SELF_DIR/himmelctl/lib/graph-choices.js"
    role="$(node "$gc" role 2>/dev/null)" || role=""
    if [ "$role" != publisher ]; then
        remedy="$(node "$gc" remedy 2>/dev/null)" || remedy=""
        emit OK C70-graph-semantic "this station is not the graph publisher, so its himmel graph's semantic layer is not built here: ${remedy:-the himmel graph comes from us with each update}"
        return 0
    fi
    graph_semantic_station_verdict
    graph_data_station_verdict
    slug="$(printf '%s' "$(basename "$REPO_ROOT")" | tr -c 'A-Za-z0-9._-' '-')"
    cadence_out="${HIMMEL_DOCTOR_CADENCE_OUT:-$HOME/.claude/graph-cadence/$slug/graphify-out}"
    [ "$cadence_out" != "$out" ] && [ -f "$cadence_out/semantic-runs.jsonl" ] && [ -f "$out/semantic-runs.jsonl" ] || return 0
    station_last="$(bash "$check" --out "$out" 2>&1 | sed -n 's/^graph-freshness: semantic last=\([^ ]*\).*/\1/p' | head -1)" || true
    cadence_last="$(bash "$check" --out "$cadence_out" 2>&1 | sed -n 's/^graph-freshness: semantic last=\([^ ]*\).*/\1/p' | head -1)" || true
    if [ -n "$station_last" ] && [ -n "$cadence_last" ] && [ "$station_last" != "?" ] && [ "$cadence_last" != "?" ] && [[ "$cadence_last" > "$station_last" ]]; then
        emit WARN C70-graph-semantic "the cadence graph at $cadence_out last merged semantic at last=$cadence_last, but the station graph $out stops at last=$station_last: the cadence never promotes its graph to the station graph, so workers read a frozen semantic layer" \
            "nothing to run here: until the cadence promotes its graph, the station graph only gets structural (AST) refreshes"
    fi
}

graph_data_station_verdict() {
    local out="${HIMMEL_DOCTOR_GRAPH_OUT:-$REPO_ROOT/graphify-out}"
    local status="${HIMMEL_DOCTOR_GRAPH_DATA_STATUS:-$SELF_DIR/graphify/graph-data-status.sh}"
    local line rc=0
    line="$(bash "$status" --repo "$REPO_ROOT" --out "$out" --remote origin \
        --pause-marker "${GRAPHMAP_BAT_DIR:-$HOME/.claude/graphmap-cadence}/semantic.paused" 2>/dev/null)" || rc=$?
    line="${line%%$'\n'*}"
    case "$rc" in
        1) emit WARN C70-graph-data "$line" "bash scripts/graphify/graph-cadence.sh   # publishes the live graph to graph-data with no model call" ;;
        0|4) emit OK C70-graph-data "$line" ;;
        *) emit INFO C70-graph-data "${line:-graph-data status unavailable (exit $rc)}" ;;
    esac
}

graph_semantic_station_verdict() {
    local out="${HIMMEL_DOCTOR_GRAPH_OUT:-$REPO_ROOT/graphify-out}"
    local check="${HIMMEL_DOCTOR_GRAPH_CHECK:-$SELF_DIR/graphify/check-graph-freshness.sh}"
    local res rc=0 line fail_line stuck_line stale_line
    if [ ! -d "$out" ]; then
        emit OK C70-graph-semantic "no graphify-out at $out -- semantic freshness check skipped"
        return 0
    fi
    if [ ! -f "$out/semantic-runs.jsonl" ]; then
        emit OK C70-graph-semantic "no semantic-runs.jsonl in $out -- no semantic run recorded, check skipped"
        return 0
    fi
    res="$(bash "$check" --out "$out" 2>&1)" || rc=$?
    line="$(printf '%s\n' "$res" | grep -m1 '^graph-freshness: semantic ')" || true
    fail_line="$(printf '%s\n' "$res" | sed -n 's/^graph-freshness: FAIL //p' | head -1)"
    stuck_line="$(printf '%s\n' "$res" | sed -n 's/^graph-freshness: STUCK //p' | head -1)"
    stale_line="$(printf '%s\n' "$res" | sed -n 's/^graph-freshness: \(SEMANTIC-STALE .*\)/\1/p' | head -1)"
    if { [ "$rc" -eq 3 ] || [ "$rc" -eq 1 ]; } && [ -n "$stuck_line" ]; then
        emit WARN C70-graph-semantic "${line:-semantic line unavailable}; $stuck_line${stale_line:+; $stale_line}" \
            "python3 $(printf '%q' "$SELF_DIR")/graphify/semantic-merge.py unstick --out $(printf '%q' "$out")   # then read bash scripts/handover/chief-kit/graph-pass-detached.sh status first (a series running or 'resumable, continuing' needs no second start) and run bash scripts/handover/chief-kit/graph-pass-detached.sh start only on none or any 'finished' (promoted, exhausted or failed); bash scripts/graphify/check-graph-freshness.sh --out $out names the stuck files"
    elif { [ "$rc" -eq 3 ] || [ "$rc" -eq 1 ]; } && [ -n "$stale_line" ]; then
        emit WARN C70-graph-semantic "${line:-semantic line unavailable}; $stale_line" \
            "bash scripts/handover/chief-kit/graph-pass-detached.sh status   # run this first: a series running or reading 'resumable, continuing' (a capped pass, exit 4, resumes itself) needs no second start; only on none or any 'finished' (promoted, exhausted or failed) run bash scripts/handover/chief-kit/graph-pass-detached.sh start (the station's semantic pass series, detached so it outlives your window); bash scripts/graphify/check-graph-freshness.sh --out $out shows the bounds"
    elif [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        emit INFO C70-graph-semantic "graph-freshness check exited $rc, semantic freshness not judged: ${fail_line:-$(printf '%s\n' "$res" | head -1)}" \
            "bash scripts/graphify/check-graph-freshness.sh --out $out"
    elif [ -n "$line" ]; then
        emit OK C70-graph-semantic "$line"
    else
        emit OK C70-graph-semantic "no semantic merge row in $out/semantic-runs.jsonl yet -- check skipped"
    fi
}

_c69_probe_key() {  # t13b-ok: reads the key file and asks the provider, starts nothing
    local cfg="$1" lib="$2" curl_bin="$3" url="$4" rc=0 sess_key code=""
    set +x
    # shellcheck disable=SC1090
    . "$lib"  # t13b-ok: sources the key loader, starts nothing
    sess_key="${QMD_OPENAI_API_KEY:-}"
    qmd_daemon_key_load "$cfg" || rc=$?  # t13b-ok: calls the key loader, starts nothing
    set +x
    case "$rc" in
        10) echo "readable-by-others:$QMD_KEY_FILE_PATH"; return 0 ;;
        11)
            if [ -n "$sess_key" ]; then QMD_OPENAI_API_KEY="$sess_key"; else echo "missing:$QMD_KEY_FILE_PATH"; return 0; fi ;;
    esac
    if ! command -v "$curl_bin" >/dev/null 2>&1; then echo "no-curl"; return 0; fi
    code="$(printf 'header = "Authorization: Bearer %s"\n' "$QMD_OPENAI_API_KEY" | "$curl_bin" -K - -s -o /dev/null -m 10 -w '%{http_code}' "$url" 2>/dev/null)" || true
    echo "code:${code:-000}"
}

_c69_probe_cli() {  # t13b-ok: one bounded read-only vsearch through the bare CLI, never a search path for an agent
    local lib="$REPO_ROOT/scripts/lib/qmd-bounded.sh" qbin="${HIMMEL_DOCTOR_QMD_BIN:-qmd}" secs="${HIMMEL_DOCTOR_QMD_CLI_SECS:-60}" out="" rc=0
    command -v "$qbin" >/dev/null 2>&1 || { echo "no-qmd"; return 0; }
    [ -f "$lib" ] || { echo "no-qmd"; return 0; }
    # shellcheck disable=SC1090
    . "$lib"  # t13b-ok: sources the group-deadline helper, starts nothing
    out="$( unset QMD_OPENAI_API_KEY; qmd_bounded "$secs" "$qbin" vsearch -n 1 himmel-doctor-probe 2>&1 >/dev/null )" || rc=$?
    if [ "$rc" -eq 124 ]; then echo "timeout"
    elif [ "$rc" -eq 0 ]; then echo "ok"
    elif grep -qE 'answered 401|No cookie auth credentials' <<< "$out"; then echo "refused"
    else echo "other:$rc"; fi
}

check_c69_qmd_cli_key() {  # t13b-ok: doctor row that reads the key file and asks the provider, starts nothing
    _qmd_switched_off C69-qmd-cli-key "key" && return 0
    local cfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml"
    local curl_bin="${HIMMEL_DOCTOR_QMD_CURL:-curl}"
    local url="${HIMMEL_DOCTOR_QMD_KEY_URL:-https://openrouter.ai/api/v1/auth/key}"
    local lib="$REPO_ROOT/scripts/lib/qmd-daemon-env.sh" out="" code=""
    local cli=""
    case "${QMD_OPENAI_BASE_URL:-}" in
        *openrouter.ai*) ;;
        *) grep -qs '^[^#]*openrouter\.ai' "$cfg" || return 0 ;;
    esac
    if [ ! -f "$lib" ]; then
        emit INFO C69-qmd-cli-key "qmd-daemon-env.sh not found -- key check skipped"
        return
    fi
    out="$(_c69_probe_key "$cfg" "$lib" "$curl_bin" "$url")"
    case "$out" in
        readable-by-others:*)
            emit FAIL C69-qmd-cli-key "the qmd provider key file ${out#*:} is readable by others -- qmd refuses to use it, every CLI vec query fails" \
                "chmod 600 ${out#*:}" ;;
        missing:*)
            emit FAIL C69-qmd-cli-key "an OpenRouter qmd config but no QMD_OPENAI_API_KEY line in ${out#*:} -- every CLI generate and embed answers 401" \
                "put a QMD_OPENAI_API_KEY=... line (mode 0600) in ${out#*:}, then restart the qmd daemon" ;;
        no-curl) emit INFO C69-qmd-cli-key "curl not found -- qmd provider key not checked" ;;
        code:200)
            cli="$(_c69_probe_cli)"
            case "$cli" in
                refused)
                    emit WARN C69-qmd-cli-key "the bare qmd CLI, run with no QMD_OPENAI_API_KEY in its environment, answers 401 although the key file is valid -- a shell that does not export the key cannot embed or vsearch" \
                        "this stays WARN until the installed qmd launcher loads the qmd provider key file; meanwhile bash scripts/lib/qmd-bounded.sh loads it, and so does a shell that exports QMD_OPENAI_API_KEY from that file" ;;
                no-qmd) emit INFO C69-qmd-cli-key "the qmd key is accepted but qmd is not installed -- the bare CLI path was not checked" ;;
                timeout) emit INFO C69-qmd-cli-key "the bare qmd CLI did not answer within its bound -- not a credential verdict" ;;
                other:*) emit INFO C69-qmd-cli-key "the bare qmd CLI exited ${cli#other:} without a 401 -- not a credential verdict" ;;
                *) emit OK C69-qmd-cli-key "the qmd provider key is present, OpenRouter accepts it, and the bare qmd CLI is not refused" ;;
            esac ;;
        code:401|code:403)
            code="${out#code:}"
            emit FAIL C69-qmd-cli-key "OpenRouter answered HTTP $code for the qmd provider key -- every CLI generate and embed fails" \
                "replace the QMD_OPENAI_API_KEY (the line in the qmd daemon env file, mode 0600, or your session's value), then restart the qmd daemon" ;;
        *) emit INFO C69-qmd-cli-key "could not verify the qmd provider key with OpenRouter (${out#code:}) -- not a credential verdict" ;;
    esac
}

_chain_on_old_harness() {
    local id="$1" harness="$2" bin="$3" f rc=0
    shift 3
    chain_floor_check "$harness" "$bin" || rc=$?
    case "$rc" in 1|2) ;; *) return 0 ;; esac
    for f in "$@"; do
        grep -qs -e ' --each ' "$f" || continue
        emit FAIL "$id" "$(chain_floor_message "$harness")" "update it, restart it, then run /himmel-ops:himmel-update"
        return 0
    done
}

check_c61_codex_cli() {
    local bin="${DOCTOR_CODEX_BIN:-codex}" cur latest older timeout_bin="" t
    if ! command -v "$bin" >/dev/null 2>&1; then
        emit INFO C61-codex-cli "codex CLI not installed — version not checked"
        return
    fi
    _chain_on_old_harness C61-codex-cli codex "$bin" "${CODEX_HOME:-$HOME/.codex}"/plugins/cache/himmel/himmel-ops/*/hooks/hooks.json
    cur="$("$bin" --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)"
    latest="${DOCTOR_CODEX_LATEST:-}"
    if [ -z "$latest" ] && command -v npm >/dev/null 2>&1; then
        for t in ${HIMMEL_DOCTOR_TIMEOUT_BINS:-timeout gtimeout}; do
            timeout_bin="$(command -v "$t" 2>/dev/null)" && break
            timeout_bin=""
        done
        if [ -n "$timeout_bin" ]; then
            latest="$("$timeout_bin" 10 npm view @openai/codex version 2>/dev/null | grep -oE '^[0-9]+(\.[0-9]+)+$' | head -1)"
        fi
    fi
    if [ -z "$cur" ] || [ -z "$latest" ]; then
        emit INFO C61-codex-cli "could not read the codex CLI version or the latest release — not checked"
        return
    fi
    older="$(awk -v cur="$cur" -v latest="$latest" 'BEGIN {
        n=split(cur, c, "."); m=split(latest, l, ".")
        for (i=1; i<=n || i<=m; i++) {
            if (c[i]+0 < l[i]+0) { print 1; exit }
            if (c[i]+0 > l[i]+0) { print 0; exit }
        }
        print 0
    }')"
    if [ "$older" = 1 ]; then
        emit WARN C61-codex-cli "codex CLI $cur is older than the latest release $latest" "npm install -g @openai/codex@latest"
    else
        emit OK C61-codex-cli "codex CLI $cur is current (latest $latest)"
    fi
}

check_c62_oxlint_runner() {
    local bunx_bin="${HIMMEL_DOCTOR_BUNX:-bunx}" bun_bin="${HIMMEL_DOCTOR_BUN:-bun}"
    if command -v "$bunx_bin" >/dev/null 2>&1; then
        emit OK C62-oxlint-runner "oxlint gates run via bunx"
    elif command -v "$bun_bin" >/dev/null 2>&1; then
        emit OK C62-oxlint-runner "oxlint gates run via 'bun x' (bunx not on PATH)"
    else
        emit WARN C62-oxlint-runner "neither bunx nor bun on PATH — the oxlint complexity and hardening commit gates fail open (skipped on every commit)" \
            "install bun (curl -fsSL https://bun.sh/install | bash) and put ~/.bun/bin on PATH"
    fi
}

check_c63_claude_cli() {
    local bin="${DOCTOR_CLAUDE_BIN:-claude}" rc=0
    claude_floor_check "$bin" || rc=$?
    case "$rc" in
        0) emit OK C63-claude-cli "Claude Code $CLAUDE_FLOOR_INSTALLED meets the chief-launch minimum $CLAUDE_MIN_VERSION" ;;
        1) emit WARN C63-claude-cli "Claude Code $CLAUDE_FLOOR_INSTALLED is below the minimum $CLAUDE_MIN_VERSION that chief and worker launches need" "claude update  (or /himmel-ops:himmel-update)" ;;
        *) emit INFO C63-claude-cli "claude CLI not found or its version unreadable — floor not checked" ;;
    esac
    _chain_on_old_harness C63-claude-cli claude "$bin" "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json" "$CLAUDE_DIR_R"/plugins/cache/himmel/himmel-ops/*/hooks/hooks.json # launch-profile-ok: version check, not a launch; launch-guard-ok: version check, not a launch
}

check_c64_vm_runner() {
    local runner="${DOCTOR_VM_RUNNER:-$REPO_ROOT/scripts/handover/chief-kit/vm-runner.sh}" rows sev id msg
    if [ ! -f "$runner" ]; then
        emit INFO C64-vm-runner "vm-runner.sh not found — not checked"
        return
    fi
    local tbin
    tbin="$(command -v timeout 2>/dev/null)" || tbin=""
    rows="$(${tbin:+"$tbin" -k 2 "${DOCTOR_VM_RUNNER_TIMEOUT:-90}"} bash "$runner" doctor 2>/dev/null)" || true
    if [ -z "$rows" ]; then
        emit INFO C64-vm-runner "vm-runner.sh doctor printed nothing — not checked"
        return
    fi
    while IFS="$(printf '\t')" read -r sev id msg; do
        case "$sev" in
            OK|INFO) emit "$sev" C64-vm-runner "$msg" ;;
            WARN) emit WARN C64-vm-runner "$msg" "bash scripts/handover/chief-kit/vm-runner.sh status" ;;
            FAIL) emit FAIL C64-vm-runner "$msg" "bash scripts/handover/chief-kit/vm-runner.sh off, then fix and re-run on" ;;
        esac
    done <<EOF_ROWS
$rows
EOF_ROWS
}

c65_native_hook() {
    local file="$1" hook="$2" gate gates g
    case "$hook" in
        commit-msg) gate="check-commit-msg.sh"; gates="$gate" ;;
        pre-commit) gate="check-worktree-isolation.sh"; gates="$gate" ;;
        pre-push) gate="check-push-target.sh"; gates="$gate check-no-force-push.sh" ;;
    esac
    grep -qxF '# native invariant gate; lint hooks require pre-commit.' "$file" 2>/dev/null || return 1
    grep -qxF "gate=\"\$root/scripts/hooks/$gate\"" "$file" || return 1
    ! sed -e '/^[[:space:]]*#/d' -e "/^[^\"'\\\\]*[[:space:]]#/s/[[:space:]]#.*\$//" "$file" | grep -oE '(^|[;&|(){]|[[:space:]](then|else|do))[[:space:]]*exit([[:space:]]+[^[:space:];&|]+)?' | grep -qvE 'exit 1$' || return 1
    grep -q "^bash \"\\\$gate\" \"\\\$@\"" "$file" || return 1
    grep -qxF "[ \"\$gate_rc\" -eq 0 ] && [ \"\$backup_rc\" -eq 0 ]" "$file" || return 1
    if [ "$hook" = pre-push ]; then
        grep -qxF "  bash \"\$fp_gate\" \"\$@\" < \"\$reffile\" || gate_rc=1" "$file" || return 1
    fi
    for g in $gates; do
        [ -f "$REPO_ROOT/scripts/hooks/$g" ] || [ -f "${file%/*}/himmel-payload/scripts/hooks/$g" ] || return 1
    done
}

c65_pack_version_advisory() {
    local deployed="" current="" payload="$1/himmel-payload" common
    if [ ! -f "$payload/VERSION" ]; then
        common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
        [ -n "$common" ] || return 0
        payload="$common/himmel-payload"
    fi
    [ -f "$payload/VERSION" ] || return 0
    [ -f "$SELF_DIR/precommit-packs/VERSION" ] || return 0
    deployed="$(sed -n 's/^packs=//p' "$payload/VERSION" | head -n 1 | tr -d ' \r')"
    current="$(tr -d ' \r\n' < "$SELF_DIR/precommit-packs/VERSION")"
    [ -n "$deployed" ] && [ "$deployed" != "$current" ] || return 0
    emit WARN C65-pack-version "adopted pre-commit packs are v$deployed, this himmel ships v$current ($payload)" \
        "bash \"$SELF_DIR/adopt.sh\" --only-hooks --target \"$REPO_ROOT\""
}

check_c65_git_gates() {
    local gh_bin="${HIMMEL_DOCTOR_GH:-gh}" hooks_dir missing="" foreign="" native="" h hp_out url nwo out rc n gh_to=""
    command -v timeout >/dev/null 2>&1 && gh_to="timeout 20"
    if ! git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
        emit INFO C65-git-hooks "not inside a git repo — nothing to check"
        return
    fi
    if [ "${DOCTOR_C65_SKIP:-0}" = 1 ]; then
        emit INFO C65-git-hooks "skipped (DOCTOR_C65_SKIP=1)"
        return
    fi
    if [ -n "${CI:-}" ]; then
        emit INFO C65-git-hooks "CI checkout — dev git hooks and branch protection are not checked here"
        return
    fi
    if ! command -v "${HIMMEL_DOCTOR_JQ:-jq}" >/dev/null 2>&1; then
        emit WARN C65-gate-deps "jq not on PATH — the template-version, template-himmel-plugins and hook-file-parse gates exit 0 without checking" "install jq (scripts/install/deps.json lists it)"
    fi
    if hp_out="$(cd "$REPO_ROOT" && bash "$SELF_DIR/hooks/check-hookspath.sh" 2>&1)"; then :; else
        rc=$?
        if [ "$rc" -eq 1 ]; then
            emit FAIL C65-git-hooks "core.hooksPath points outside this repo, so git never runs its hooks: $(printf '%s' "$hp_out" | head -1 | cut -c1-160)" \
                "git config --unset core.hooksPath, then: pre-commit install --hook-type pre-commit --hook-type commit-msg --hook-type pre-push"
            return
        fi
        emit WARN C65-git-hooks "check-hookspath.sh exited $rc (expected 0 or 1) — core.hooksPath UNVERIFIED: $(printf '%s' "$hp_out" | head -1 | cut -c1-120)"
    fi
    hooks_dir="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-path hooks 2>/dev/null)" || hooks_dir=""
    case "$hooks_dir" in /*) ;; *) hooks_dir="$(git -C "$REPO_ROOT" rev-parse --git-path hooks 2>/dev/null)"; hooks_dir="$REPO_ROOT/$hooks_dir" ;; esac
    c65_pack_version_advisory "$hooks_dir"
    for h in pre-commit commit-msg pre-push; do
        if [ ! -f "$hooks_dir/$h" ] || [ ! -x "$hooks_dir/$h" ]; then missing="$missing${missing:+, }$h"
        elif grep -q 'File generated by pre-commit' "$hooks_dir/$h" 2>/dev/null && grep -q -- "--hook-type=$h" "$hooks_dir/$h" 2>/dev/null; then :
        elif c65_native_hook "$hooks_dir/$h" "$h"; then native="$native${native:+, }$h"
        else foreign="$foreign${foreign:+, }$h"; fi
    done
    if [ -n "$foreign" ] && [ -z "$missing" ]; then
        emit FAIL C65-git-hooks "foreign/stub git hook(s) in $hooks_dir (not generated by pre-commit for that hook type): $foreign — the gates never run" \
            "pre-commit install --overwrite --hook-type pre-commit --hook-type commit-msg --hook-type pre-push"
    elif [ -n "$missing" ]; then
        emit FAIL C65-git-hooks "git gate hook(s) not installed or not executable in $hooks_dir: $missing — every commit/push skips those gates" \
            "pre-commit install --hook-type pre-commit --hook-type commit-msg --hook-type pre-push   # or: bash $REPO_ROOT/scripts/setup-hooks.sh"
    elif [ -n "$native" ] && [[ ", $native, " == *", pre-commit, "* ]] && ! grep -qF 'himmel-payload/packs/run.sh' "$hooks_dir/pre-commit"; then
        emit WARN C65-git-hooks "himmel native gate(s) in $hooks_dir: $native — placed without the pre-commit framework, so its lint and secret-scan hooks do not run" \
            "bash $SELF_DIR/adopt.sh --only-hooks --target $REPO_ROOT   # adds the staged secret scan, needs gitleaks"
    elif [ -n "$native" ]; then
        emit WARN C65-git-hooks "himmel native gate(s) in $hooks_dir: $native — placed without the pre-commit framework, so its lint hooks do not run" \
            "install uv (https://astral.sh/uv) or pipx, then: uv tool install pre-commit (or pipx install pre-commit) && pre-commit install --hook-type pre-commit --hook-type commit-msg --hook-type pre-push   # keeps the current hooks running as *.legacy"
    else
        emit OK C65-git-hooks "pre-commit, commit-msg and pre-push gates installed ($hooks_dir)"
    fi

    url="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null)" || url=""
    case "$url" in
        *github.com[:/]*) nwo="${url#*github.com[:/]}"; nwo="${nwo%.git}" ;;
        *) emit INFO C65-branch-protection "origin is not a GitHub remote — branch protection not checked"; return ;;
    esac
    if ! command -v "$gh_bin" >/dev/null 2>&1; then
        emit WARN C65-branch-protection "gh not found — cannot verify branch protection on $nwo main (UNVERIFIED)" "install gh and run: gh auth login"
        return
    fi
    out="$($gh_to "$gh_bin" api "repos/$nwo/branches/main/protection" \
        --jq '[(.required_status_checks.contexts // [] | length), (.required_status_checks.checks // [] | length)] | max' 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && [ "${out:-0}" -gt 0 ] 2>/dev/null; then
        emit OK C65-branch-protection "branch protection on $nwo main requires $out status check(s)"
        return
    fi
    if [ "$rc" -ne 0 ]; then
        case "$out" in
            *"Upgrade to GitHub Pro"*) emit INFO C65-branch-protection "$nwo is a private repo on a plan without branch protection (HTTP 403) — nothing to check"; return ;;
            *"Branch not protected"*|*"HTTP 404"*) ;;
            *) if forge_keychain_locked; then
                   emit INFO C65-branch-protection "unverified: Keychain locked in this session (gh cannot read its token outside the desktop session)" "for unattended runs set GH_TOKEN (gh token file or env) — see docs/setup/new-machine.md macOS section"
               else
                   emit WARN C65-branch-protection "could not read branch protection on $nwo main (UNVERIFIED): $(printf '%s' "$out" | head -1 | cut -c1-120)" "gh auth status"
               fi
               return ;;
        esac
    fi
    n="$($gh_to "$gh_bin" api "repos/$nwo/rules/branches/main" --jq '[.[] | select(.type == "required_status_checks") | (.parameters.required_status_checks // [] | length)] | add // 0' 2>&1)" || {
        emit WARN C65-branch-protection "could not read rulesets on $nwo main (UNVERIFIED): $(printf '%s' "$n" | head -1 | cut -c1-120)" "gh auth status"
        return
    }
    case "$n" in ''|*[!0-9]*)
        emit WARN C65-branch-protection "unexpected ruleset answer on $nwo main (UNVERIFIED): $(printf '%s' "$n" | head -1 | cut -c1-120)" "gh auth status"
        return ;;
    esac
    if [ "$n" -gt 0 ]; then
        emit OK C65-branch-protection "a ruleset on $nwo main requires status checks"
    else
        emit FAIL C65-branch-protection "neither branch protection nor a ruleset on $nwo main requires status checks (protection may exist without them) — a red PR can merge" \
            "require the CI checks in the protect-main ruleset / branch protection (Settings → Branches)"
    fi
}

_c77_fmt() {
    date -d "@$1" '+%F %H:%M' 2>/dev/null || date -r "$1" '+%F %H:%M' 2>/dev/null  # gnu-ok: BSD date -r follows on this same line
}

check_c77_bridge_stale() {
    local systemctl_bin="${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}" unit="telegram-bridge.service"
    local started started_ts commit_ts subject started_fmt commit_fmt
    command -v "$systemctl_bin" >/dev/null 2>&1 || return 0
    [ "$(_systemd_user_unit_state "$systemctl_bin" "$unit")" = enabled ] || return 0
    started="$("$systemctl_bin" --user show "$unit" -p ActiveEnterTimestamp --value 2>/dev/null)" || return 0
    [ -n "$started" ] || return 0
    local fix_owed="" rec="" rec_mono="" mono rc
    case "$(cat "$HOME/.himmel/state/station-sync.state" 2>/dev/null)" in # swallow-ok: no state means nothing is known to be owed
        *bridge_restart-*) fix_owed="a restart is owed (station-sync: bridge_restart marker) and the next station sync retries it; " ;;
    esac
    { IFS= read -r rec; IFS= read -r rec_mono; } 2>/dev/null < "$HOME/.himmel/state/bridge-restart.sha"
    mono="$("$systemctl_bin" --user show "$unit" -p ActiveEnterTimestampMonotonic --value 2>/dev/null)" || mono=""
    if [ -n "$rec" ] && [ -n "$rec_mono" ] && [ "$rec_mono" != 0 ] && [ "$mono" = "$rec_mono" ]; then
        git -C "$REPO_ROOT" diff --quiet "$rec" HEAD -- scripts/telegram scripts/lanes scripts/lib 2>/dev/null; rc=$?
        case "$rc" in
            0)  emit OK C77-bridge-stale "$unit runs the checkout's scripts/telegram, scripts/lanes and scripts/lib (started by station-sync on ${rec:0:9})"
                return 0 ;;
            1)  subject="$(git -C "$REPO_ROOT" log -1 --format=%s -- scripts/telegram scripts/lanes scripts/lib 2>/dev/null)"
                emit WARN C77-bridge-stale "$unit was started on ${rec:0:9}; scripts/telegram, scripts/lanes or scripts/lib differ in the checkout since (newest: $subject) — the poller runs stale code" \
                    "${fix_owed}the restart is automatic after station-sync; if it stays stale: bash scripts/handover/chief-kit/restart-telegram-bridge.sh   # this check never restarts it"
                return 0 ;;
        esac
    fi
    case "$started" in
        @[0-9]*) started_ts="${started#@}" ;;
        *) started_ts="$(date -d "$started" +%s 2>/dev/null)" ;;  # gnu-ok: systemd on Linux prints a local-time stamp; BSD date cannot parse it, so the unreadable branch below covers it
    esac
    case "$started_ts" in
        ''|*[!0-9]*)
            emit INFO C77-bridge-stale "$unit start time '$started' is unreadable — bridge staleness undetermined" \
                "verify manually: $systemctl_bin --user show $unit -p ActiveEnterTimestamp --value"
            return 0 ;;
    esac
    commit_ts="$(git -C "$REPO_ROOT" log -1 --format=%ct -- scripts/telegram scripts/lanes scripts/lib 2>/dev/null)" || return 0
    [ -n "$commit_ts" ] || return 0
    if [ "$commit_ts" -gt "$started_ts" ]; then
        subject="$(git -C "$REPO_ROOT" log -1 --format=%s -- scripts/telegram scripts/lanes scripts/lib 2>/dev/null)"
        started_fmt="$(_c77_fmt "$started_ts")"
        commit_fmt="$(_c77_fmt "$commit_ts")"
        local stamp last_fmt="never"
        stamp="$(cat "$HOME/.himmel/state/bridge-restart.ts" 2>/dev/null)"
        case "$stamp" in ''|*[!0-9]*) ;; *) last_fmt="$(_c77_fmt "$stamp" || echo never)" ;; esac
        emit WARN C77-bridge-stale "$unit started $started_fmt before the newest commit to scripts/telegram, scripts/lanes or scripts/lib ($commit_fmt: $subject) — the poller runs stale code" \
            "${fix_owed}the restart is automatic after station-sync (last restart: $last_fmt); if it stays stale: bash scripts/handover/chief-kit/restart-telegram-bridge.sh   # this check never restarts it"
        return 0
    fi
    emit OK C77-bridge-stale "$unit started after the newest commit to scripts/telegram, scripts/lanes and scripts/lib"
}

check_c78_shfmt() {
    local shfmt_bin="${HIMMEL_DOCTOR_SHFMT:-shfmt}"
    if command -v "$shfmt_bin" >/dev/null 2>&1; then
        emit OK C78-shfmt "shfmt on PATH (the Bash guards can parse commands)"
        return
    fi
    local hint
    case "$(uname -s 2>/dev/null || echo x)" in
        Darwin) hint="brew install shfmt" ;;
        *) hint="sudo apt-get install -y shfmt (or pacman -S shfmt)" ;;
    esac
    emit WARN C78-shfmt "shfmt not on PATH — the Bash guards that parse commands with it deny any command that names a stash, ref-plumbing or graphify verb" \
        "$hint (see docs/setup/new-machine.md)"
}

check_c79_plugin_cache_drift() {
    local manifest="$REPO_ROOT/marketplace/.claude-plugin/marketplace.json"
    local installed="$CLAUDE_DIR_R/plugins/installed_plugins.json"
    command -v jq >/dev/null 2>&1 || return 0
    [ -r "$manifest" ] && [ -r "$installed" ] || return 0
    local lib="$REPO_ROOT/scripts/lib/plugin-cache-drift.sh"
    [ -f "$lib" ] || lib="$SELF_DIR/lib/plugin-cache-drift.sh"
    if [ ! -f "$lib" ]; then
        emit WARN C79-plugin-cache-drift "plugin-cache-drift.sh missing, so installed plugin caches were not compared" \
            "bash scripts/himmel-update.sh (restores the checkout), then re-run the doctor"
        return 0
    fi
    # shellcheck source=lib/plugin-cache-drift.sh
    # shellcheck disable=SC1090,SC1091
    . "$lib"
    local name src scope proj have path want tree out drift="" drifted="" behind="" n=0 compared
    while IFS=' ' read -r name src; do
        [ -n "$name" ] || continue
        tree="$REPO_ROOT/marketplace/$src"
        want="$(jq -r '.version // empty' "$tree/.claude-plugin/plugin.json" 2>/dev/null)" || want=""
        [ -n "$want" ] || continue
        compared=$'\n'
        while IFS='|' read -r scope have path proj; do
            [ -n "$have" ] && [ -n "$path" ] && [ -d "$path" ] || continue
            if [ "$scope" = user ]; then
                [ "$(jq -r --arg k "$name@himmel" '.enabledPlugins[$k] // false' "$SETTINGS" 2>/dev/null)" = "true" ] || continue
            else
                [ -n "$proj" ] && [ -d "$proj" ] || continue
            fi
            if [ "$want" != "$have" ]; then
                behind="$behind${behind:+; }$name@himmel $have (checkout $want, $scope${proj:+ $proj})"
                continue
            fi
            n=$((n + 1))
            case "$compared" in *$'\n'"$path"$'\n'*) continue ;; esac
            compared="$compared$path"$'\n'
            if ! out="$(plugin_cache_drift "$tree" "$path")"; then
                drifted="$drifted${drifted:+; }$name@himmel: cannot compare"
                continue
            fi
            drift="$(printf '%s' "$out" | cut -c3- | paste -sd, - | sed 's/,/, /g')"
            [ -z "$drift" ] || drifted="$drifted${drifted:+; }$name@himmel $have: $drift"
        done <<EOF_ROWS
$(jq -r --arg k "$name@himmel" '.plugins[$k][]? | "\(.scope // "user")|\(.version // "")|\(.installPath // "")|\(.projectPath // "")"' "$installed" 2>/dev/null)
EOF_ROWS
    done <<EOF_PLUGINS
$(jq -r '.plugins[]? | select(.source | type == "string") | "\(.name) \(.source)"' "$manifest" 2>/dev/null)
EOF_PLUGINS
    if [ -n "$behind" ]; then
        emit WARN C79-plugin-cache-drift "installed @himmel plugin(s) behind the checkout's plugin.json version — $behind" \
            "bash scripts/himmel-update.sh --only plugin-refresh (reinstalls the cache), then restart Claude sessions"
    fi
    if [ -n "$drifted" ]; then
        emit WARN C79-plugin-cache-drift "installed plugin cache differs from the checkout at the same version, so the merged plugin files are not the ones running — $drifted" \
            "bash scripts/himmel-update.sh --only plugin-refresh (reinstalls the cache), then restart Claude sessions"
        return 0
    fi
    [ -z "$behind" ] || return 0
    [ "$n" -gt 0 ] || return 0
    emit OK C79-plugin-cache-drift "$n installed @himmel plugin cache(s) match the checkout at the same version"
}

c130_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

c130_newest_file() {
    local f best=""
    while IFS= read -r f; do
        if [ -z "$best" ] || [ "$f" -nt "$best" ]; then best="$f"; fi
    done <<EOF_FILES
$(find "$@" -type f ! -path '*/node_modules/*' ! -name '*.test.*' ! -name '*.map' 2>/dev/null)
EOF_FILES
    printf '%s' "$best"
}

c130_built_stale() {
    local dist="$1" built newer
    shift
    [ -d "$dist" ] || return 1
    built="$(c130_newest_file "$dist")"
    if [ -z "$built" ]; then C130_WHY="is empty (a failed build)"; return 0; fi
    newer="$(find "$@" -type f ! -path '*/node_modules/*' ! -name '*.test.*' -newer "$built" 2>/dev/null | head -n 1)"
    [ -n "$newer" ] && C130_WHY="is older than ${newer#"$REPO_ROOT"/}"
}

c130_unit_script_mtime() {
    local file="$1" line tok best=0 m
    while IFS= read -r line; do
        for tok in ${line#ExecStart=}; do
            tok="${tok//\"/}"; tok="${tok//%h/${HOME:-}}"
            case "$tok" in
                /*.py|/*.js|/*.ts|/*.mjs|/*.sh)
                    [ -f "$tok" ] || continue
                    m="$(c130_mtime "$tok")" || continue
                    [ "$m" -le "$best" ] || best="$m"
                    ;;
            esac
        done
    done <<EOF_EXEC
$(grep '^ExecStart=' "$file" 2>/dev/null)
EOF_EXEC
    printf '%s' "$best"
}

check_c130_component_freshness() {
    [ "${HIMMEL_DOCTOR_FRESHNESS_SKIP:-0}" = 1 ] && return 0
    local stale="" checked=0 pair dist src f w0="$n_warn"
    for pair in "scripts/config-ui/agui-web/dist:scripts/config-ui/agui-web/src scripts/config-ui/agui-web/index.html scripts/config-ui/agui-web/package.json" \
                "scripts/jira/dist:scripts/jira/src scripts/jira/package.json"; do
        dist="$REPO_ROOT/${pair%%:*}"
        [ -d "$dist" ] || continue
        checked=$((checked + 1))
        src=()
        for f in ${pair#*:}; do if [ -e "$REPO_ROOT/$f" ]; then src+=("$REPO_ROOT/$f"); fi; done
        [ "${#src[@]}" -gt 0 ] || continue
        C130_WHY=""
        if c130_built_stale "$dist" "${src[@]}"; then
            stale="$stale${stale:+; }${pair%%:*} $C130_WHY"
        fi
    done
    if [ -n "$stale" ]; then
        emit WARN C130-dist "built output is older than its sources, so the running build is not the merged code — $stale" \
            "rebuild it (bun run build in the component dir, or bash scripts/himmel-update.sh), then restart its service"
    fi

    local ucfg="${XDG_CONFIG_HOME:-${HOME:-}/.config}/systemd/user" systemctl_bin="${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}"
    local unit file pid start mt lag=""
    if command -v "$systemctl_bin" >/dev/null 2>&1; then
        for unit in himmel-ui himmel-status-page himmel-mcp-measurements telegram-bridge; do
            file="$ucfg/$unit.service"
            [ -f "$file" ] || continue
            [ "$("$systemctl_bin" --user is-active "$unit.service" 2>/dev/null)" = active ] || continue
            checked=$((checked + 1))
            pid="$("$systemctl_bin" --user show -p MainPID --value "$unit.service" 2>/dev/null)"
            case "$pid" in ''|0|*[!0-9]*) continue ;; esac
            start="$(c130_mtime "${HIMMEL_DOCTOR_PROC:-/proc}/$pid")" || continue
            mt="$(c130_unit_script_mtime "$file")"
            if [ "${mt:-0}" -gt "$start" ]; then lag="$lag${lag:+; }$unit"; fi
        done
    fi
    if [ -n "$lag" ]; then
        emit WARN C130-service "user service(s) started before their script changed, so they still run the old code — $lag" \
            "systemctl --user restart <unit> for each (units live in ${ucfg})"
    fi

    local bindir="${HIMMELCTL_BIN_DIR:-${HOME:-}/.local/bin}" launcher target fallback
    launcher="$bindir/himmelctl.js"
    if [ -f "$launcher" ]; then
        checked=$((checked + 1))
        target="$(sed -n 's/^const t = "\(.*\)";$/\1/p' "$launcher" | head -n 1)"
        fallback="$(sed -n 's/^const f = "\(.*\)";$/\1/p' "$launcher" | head -n 1)"
        if [ -n "$target" ] && [ ! -f "$target" ]; then
            emit WARN C130-himmelctl "the himmelctl launcher points at $target, which is gone, so it runs the standalone fallback" \
                "node scripts/himmelctl/bin.js install (rewrites the launcher)"
        elif [ -n "$fallback" ] && [ -f "$fallback" ] && [ -f "$REPO_ROOT/scripts/himmelctl/standalone.js" ] \
            && [ "$REPO_ROOT/scripts/himmelctl/standalone.js" -nt "$fallback" ]; then
            emit WARN C130-himmelctl "the installed himmelctl standalone bundle $fallback is older than scripts/himmelctl/standalone.js" \
                "node scripts/himmelctl/bin.js install (refreshes the bundle)"
        fi
    fi

    local state="${SS_STATE:-${HOME:-}/.himmel/state/station-sync.state}" max="${HIMMEL_DOCTOR_STATION_SYNC_MAX_AGE:-172800}" now age
    case "$max" in ''|*[!0-9]*) max=172800 ;; esac
    max=$((10#$max))
    if [ -f "$state" ]; then
        checked=$((checked + 1))
        mt="$(c130_mtime "$state")" || mt=""
        now="$(date +%s)"
        if [ -n "$mt" ] && [ $((now - mt)) -gt "$max" ]; then
            age=$(((now - mt) / 3600))
            emit WARN C130-station-sync "station-sync.state has not been written for ${age}h (bound $((max / 3600))h) — the sync tick is stuck or its timer is off" \
                "bash scripts/handover/chief-kit/station-sync.sh, then check its timer"
        fi
    fi

    if [ "$checked" -gt 0 ] && [ "$w0" = "$n_warn" ]; then
        emit OK C130-freshness "$checked installed component(s) are not older than their sources"
    fi
    c130_station_heal "$state"
}

c130_station_heal() {
    local heal since="" behind="" rest t on="himmelctl config set station.heal on"
    heal="$(bash "$SELF_DIR/observability/station-state-pulse.sh" heal-setting 2>/dev/null)" || heal="the setting could not be asked"
    case "$heal" in
        on) return 0 ;;
        off) ;;
        *) emit WARN C130-station-heal "the station is not healed: $heal (setting station.heal)" "$on"; return 0 ;;
    esac
    since="$(cat "${PULSE_STATE_DIR:-${HOME:-}/.himmel/state}/station-heal-off-since" 2>/dev/null)" || since=""
    case "$since" in
        ''|*[!0-9]*) since=" (no pulse has skipped a heal since)" ;;
        *) since=" since $(LC_ALL=C date -d "@$since" '+%d %b %H:%M' 2>/dev/null || LC_ALL=C date -r "$since" '+%d %b %H:%M' 2>/dev/null)" ;;
    esac
    rest="$(cat "$1" 2>/dev/null)" || rest=""
    case "$rest" in
        BEHIND:*) rest="${rest#BEHIND:}"
            for t in ${rest//,/ }; do case "$t" in *_stale) ;; *) behind="${behind:+$behind, }$t" ;; esac; done
            ;;
    esac
    emit INFO C130-station-heal "Healing the station is switched off$since (setting station.heal)${behind:+; it stays behind on: $behind}; switch it on: $on"
}

check_c80_status_drift() {
    command -v jq >/dev/null 2>&1 || return 0
    local file="${HIMMEL_DOCTOR_FOCUS_DRIFT:-}" root s hm sd real known trans checkers parts rows_word node_bin
    node_bin="$(resolve_node 2>/dev/null)" || return 0
    if [ -z "$file" ]; then
        load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
        if root="$(doctor_handover_root)" && [ -n "$root" ]; then
            # shellcheck disable=SC2012  # the paths are <slug>/himmel/focus-drift.txt under the handover root
            file="$(ls -t "$root"/*/himmel/focus-drift.txt 2>/dev/null | head -n 1)" || file=""
        fi
    fi
    if [ -z "$file" ] || [ ! -f "$file" ]; then
        emit INFO C80-status-drift "no focus-drift.txt yet"
        return 0
    fi
    s="$("$node_bin" "$SELF_DIR/handover/chief-kit/drift-summary.mjs" --json --drift "$file" 2>/dev/null)" || s=""
    [ -n "$s" ] || { emit WARN C80-status-drift "drift-summary.mjs could not read $file"; return 0; }
    hm="$(jq -r '.file.writtenHm' <<< "$s")"; sd="$(jq -r '.sdrift // ""' <<< "$s")"; sd="${sd%%:*}"
    real="$(jq -r '.counts.real' <<< "$s")"; known="$(jq -r '.counts.known' <<< "$s")"; trans="$(jq -r '.counts.transient' <<< "$s")"
    checkers="$(jq -r '.checkers | join(", ")' <<< "$s")"
    local refresh="re-run the focus refresh: bash scripts/handover/chief-kit/focus-refresh.sh --doc <chief doc>"
    if [ "$(jq -r '.unknown' <<< "$s")" = true ]; then
        local why fix
        why="$(jq -r '[.real[] | select(.class == "HEALTH") | .line | sub("^HEALTH +[^ ]+ +"; "") | split(" | ")[0]] | join("; ")' <<< "$s")"
        fix="$(jq -r '[.real[] | select(.class == "HEALTH") | .line | split(" | ")[] | select(startswith("fix=")) | ltrimstr("fix=") | select(. != "-" and . != "")][0] // ""' <<< "$s")"
        if [ -n "$why" ]; then
            emit WARN C80-status-drift "sdrift=unknown: the drift pass did not finish: $why" "${fix:-$refresh}"
        else
            emit WARN C80-status-drift "sdrift=unknown: the check could not read Jira or the PRs" "$refresh"
        fi
        return 0
    fi
    if [ "$(jq -r '.stale' <<< "$s")" = true ]; then
        emit WARN C80-status-drift "file $hm is stale: older than one focus refresh" "$refresh"
        return 0
    fi
    parts=""
    [ "$known" -eq 0 ] || parts="$known known-bug $checkers"
    [ "$trans" -eq 0 ] || parts="$parts${parts:+, }$trans transient"
    rows_word=rows; [ "$real" -ne 1 ] || rows_word=row
    if [ "$real" -gt 0 ] && [ "$(jq -r '.mode' <<< "$s")" = team ]; then
        emit INFO C80-status-drift "team mode: $real real $rows_word → Tidy up"
    elif [ "$real" -gt 0 ]; then
        emit WARN C80-status-drift "$real real $rows_word, single-user, file $hm (sdrift=$sd${parts:+; }$parts) → #/board?tab=tidy"
    elif [ -n "$parts" ]; then
        emit INFO C80-status-drift "0 real rows, file $hm ($parts)"
    else
        emit INFO C80-status-drift "0 rows, file $hm (sdrift=$sd)"
    fi
}

check_c81_hook_layers() {
    command -v jq >/dev/null 2>&1 || { emit INFO C81-hook-layers "jq not on PATH -- hook layer scan skipped"; return 0; }
    local rows="" name f c dups
    _c81_rows() {
        [ -r "$2" ] || return 0
        jq -r --arg layer "$1" '(.hooks // {}) | to_entries[] | .key as $ev | (.value // [])[]? | (.hooks // [])[]? | (.command // "")
            | select((contains("guardrail-skip-in-himmel") or contains("CLAUDE_PROJECT_DIR/.claude/settings.json")) | not)
            | (if test("^bash \"[^\"]*translate-tool-call[.]sh\" --himmel-skip ") then "skip:" + $layer else $layer end) as $l
            | [scan("hooks/[A-Za-z0-9_-]+\\.sh") | ltrimstr("hooks/")] | unique[] | [$l, $ev, .] | @tsv' "$2" 2>/dev/null
    }
    local c81_quiet_plugin_hooks="redirect-webfetch-walled-hosts.sh"
    _c81_drop_quiet() {
        local l e s
        while IFS=$'\t' read -r l e s; do
            [ -n "$s" ] || continue
            if [[ " $c81_quiet_plugin_hooks " == *" $s "* ]] \
                && grep -qxF "project"$'\t'"$e"$'\t'"$s" <<<"$rows"; then
                continue
            fi
            printf '%s\t%s\t%s\n' "$l" "$e" "$s"
        done
    }
    local local_file="$REPO_ROOT/.claude/settings.local.json" enabled
    rows="$(_c81_rows user "$SETTINGS"; _c81_rows project "$REPO_ROOT/.claude/settings.json"; _c81_rows local "$local_file")"
    enabled="$(for f in "$SETTINGS" "$REPO_ROOT/.claude/settings.json" "$local_file"; do
            if [ -r "$f" ]; then jq -c '.enabledPlugins | if type == "object" then . else {} end' "$f" 2>/dev/null; fi
        done | jq -rs '(add // {}) | to_entries[] | select(.value == true) | .key | split("@")[0]' 2>/dev/null)"
    if [ -n "$enabled" ]; then
        for name in $enabled; do
            f=""
            for c in "$CLAUDE_DIR_R"/plugins/cache/*/"$name"/*/hooks/hooks.json; do [ -f "$c" ] && f="$c"; done
            [ -n "$f" ] || f="$REPO_ROOT/marketplace/plugins/$name/hooks/hooks.json"
            rows="$rows
$(_c81_rows "plugin:$name" "$f" | _c81_drop_quiet "${f%/hooks.json}")"
        done
    fi
    dups="$(printf '%s\n' "$rows" | awk -F'\t' 'NF == 3 { r[++m] = $0; if ($1 == "project" || $1 == "plugin:himmel-ops") other[$2 "\t" $3] = 1 }
        END { for (i = 1; i <= m; i++) { split(r[i], f, "\t"); layer = f[1]; k = f[2] "\t" f[3]
                if (sub(/^skip:/, "", layer) && (k in other)) continue
                if (!((k SUBSEP layer) in seen)) { seen[k SUBSEP layer] = 1; n[k]++; l[k] = (k in l ? l[k] "+" : "") layer } }
            for (k in n) if (n[k] > 1) { split(k, p, "\t"); print p[2] " on " p[1] " (" l[k] ")" } }' | sort | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
    if [ -z "$dups" ]; then
        emit OK C81-hook-layers "no hook script is wired from more than one layer (user, project and local settings, enabled plugins)"
        return 0
    fi
    emit WARN C81-hook-layers "hook script(s) wired from more than one layer, so they run twice per matching call: $dups" \
        "keep one owner per hook (docs/setup/install.md#hook-owner). A raw user entry: running twice is slower but harmless, so leave it until the given-scopes migration removes it; unwiring it by hand first leaves projects without it. A plugin entry: disable the plugin"
}

check_c132_given_scopes() {
    local id=C132-given-scopes node_bin out line sev msg remedy n_bad=0
    command -v jq >/dev/null 2>&1 || { emit INFO "$id" "jq not on PATH -- given-scopes scan skipped"; return 0; }
    node_bin="$(resolve_node 2>/dev/null)" || { emit INFO "$id" "no node -- given-scopes scan skipped"; return 0; }
    [ -f "$REPO_ROOT/scripts/himmelctl/lib/candidates.js" ] || { emit INFO "$id" "this checkout has no candidates.js -- given-scopes scan skipped"; return 0; }
    out="$("$node_bin" "$REPO_ROOT/scripts/himmelctl/lib/candidates.js" findings "$REPO_ROOT" "$PWD" 2>/dev/null)" \
        || { emit WARN "$id" "the given-scopes scan failed" "run: node \"$REPO_ROOT/scripts/himmelctl/lib/candidates.js\" findings \"$REPO_ROOT\" \"$PWD\""; return 0; }
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        sev="$(printf '%s' "$line" | jq -r .sev)"
        msg="$(printf '%s' "$line" | jq -r .msg)"
        remedy="$(printf '%s' "$line" | jq -r .remedy)"
        case "$sev" in FAIL|WARN) n_bad=$((n_bad+1)) ;; esac
        emit "$sev" "$id" "$msg" "$remedy"
    done <<<"$out"
    [ "$n_bad" -gt 0 ] || emit OK "$id" "given scopes agree with what is on disk"
}

check_c133_user_residue() {
    local id=C133-user-residue node_bin rows keys k
    command -v jq >/dev/null 2>&1 || { emit INFO "$id" "jq not on PATH -- user residue scan skipped"; return 0; }
    node_bin="$(resolve_node 2>/dev/null)" || { emit INFO "$id" "no node -- user residue scan skipped"; return 0; }
    [ -r "$SETTINGS" ] || { emit OK "$id" "no user settings file"; return 0; }
    # shellcheck disable=SC2016
    rows="$("$node_bin" -e '
        const { runUnwire } = require(process.argv[1]);
        for (const r of runUnwire({ repoRoot: process.argv[2], userFile: process.argv[3] }, { list: true })) console.log(`${r.item}: ${r.kind} ${r.key}`);
    ' "$REPO_ROOT/scripts/himmelctl/lib/install-engine.js" "$REPO_ROOT" "$SETTINGS" 2>/dev/null)" \
        || { emit WARN "$id" "could not list himmel's entries in $SETTINGS"; return 0; }
    keys="$(jq -r '(.env // {}) | keys[] | select(. == "ARMAUTOMERGE" or . == "CR_PROFILE" or . == "HIMMEL_INITIATIVE" or . == "HIMMEL_WHERE_ARE_WE")' "$SETTINGS" 2>/dev/null)"
    if [ -n "$keys" ]; then
        k="$(printf '%s' "$keys" | sed 's/^ARMAUTOMERGE$/ARMAUTOMERGE (live: merge-on-green reads it)/' | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
        emit INFO "$id" "operator-set keys in the user env, which himmel never moves: $k"
    fi
    if [ -z "$rows" ]; then
        emit OK "$id" "no himmel entry in the user settings file"
        return 0
    fi
    while IFS= read -r k; do
        emit WARN "$id" "himmel entry at user scope: $k" \
            "leave it until the given-scopes migration removes it; unwiring it by hand first leaves projects without it"
    done <<<"$rows"
}

check_c86_morning_report() {
    local root newest="" m now age cron runner rm_
    load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
    if ! root="$(doctor_handover_root)" || [ -z "$root" ] || [ ! -d "$root" ]; then
        emit INFO C86-morning-report "no handover root resolved -- morning report age not checked"
        return 0
    fi
    # shellcheck disable=SC2012  # names are morning-report-YYYY-MM-DD.md only
    newest="$(ls "$root"/morning-report-????-??-??.md 2>/dev/null | sort | tail -n 1)"
    now="$(date +%s)"
    if [ -n "$newest" ]; then
        m="$(stat -c %Y "$newest" 2>/dev/null || stat -f %m "$newest" 2>/dev/null)" || m=""
        case "$m" in ''|*[!0-9]*) emit INFO C86-morning-report "cannot read the mtime of $newest"; return 0 ;; esac
        age=$(( (now - m) / 3600 ))
        if [ "$age" -gt 36 ]; then
            emit WARN C86-morning-report "the newest morning report ($(basename "$newest")) is ${age} h old, over 36 h, so no report is being written" \
                "bash scripts/handover/morning-report-cadence.sh status  (arm: bash scripts/handover/morning-report-cadence.sh arm)"
        else
            emit OK C86-morning-report "the newest morning report ($(basename "$newest")) is ${age} h old"
        fi
        return 0
    fi
    cron="$(LC_ALL=C "${MORNINGREPORT_CRONTAB:-crontab}" -l 2>/dev/null | grep -F '# HIMMEL-MorningReport')" || cron=""
    if [ -z "$cron" ]; then
        emit INFO C86-morning-report "no morning report under $root and the cadence is not armed" \
            "bash scripts/handover/morning-report-cadence.sh arm  (himmel-update arms it)"
        return 0
    fi
    runner="${MORNINGREPORT_RUNNER_DIR:-$HOME/.claude/morning-report-cadence}/morning-report-cadence.sh"
    rm_="$(stat -c %Y "$runner" 2>/dev/null || stat -f %m "$runner" 2>/dev/null)" || rm_=""
    case "$rm_" in
        ''|*[!0-9]*)
            emit WARN C86-morning-report "the morning-report cadence is armed but its runner is missing or unreadable ($runner), so no report can be written" \
                "bash scripts/handover/morning-report-cadence.sh arm --force"
            return 0 ;;
    esac
    if [ $(( (now - rm_) / 3600 )) -gt 36 ]; then
        emit WARN C86-morning-report "the morning-report cadence is armed but no report exists under $root" \
            "cat ~/.claude/morning-report-cadence/morning-report-cadence.log"
    else
        emit INFO C86-morning-report "the morning-report cadence was armed under 36 h ago; no report yet"
    fi
}

check_c88_graph_api_optin() {
    local envfile keys="" lanes="" role state drop gc="$SELF_DIR/himmelctl/lib/graph-choices.js"
    envfile="${HIMMEL_DOCTOR_ENV_FILE:-$(_doctor_env_file)}"
    role="$(node "$gc" role 2>/dev/null)" || role=""
    state="$(node "$gc" check 2>/dev/null | awk '/^(role=|fix=|fix-line: |backup=|consent |restore |.* will also be rolled back$)/ { next } { printf "%s%s", (n++ ? "; " : ""), $0 }')" || state=""
    if [ -f "$envfile" ] && [ -r "$envfile" ]; then
        # shellcheck source=lib/llm-backend.sh
        . "$SELF_DIR/lib/llm-backend.sh"
        keys="$(awk -v cls="$LLM_API_ACCOUNT_CLASS" '{ sub(/\r$/, "") } /^[[:space:]]*#/ { next } {
            i = index($0, "="); if (i == 0) next
            k = substr($0, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); sub(/^export[[:space:]]+/, "", k)
            v = substr($0, i + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); gsub("\"", "", v); gsub("\047", "", v)
            if (v != "" && !(k in seen) && (k == "ANTHROPIC_API_KEY" || k ~ ("^ANTHROPIC_ORG_" cls "_KEY$"))) { seen[k] = 1; printf "%s%s", (n++ ? ", " : ""), k }
        }' "$envfile")"
    fi
    lanes="$(node "$gc" lane-runners 2>/dev/null | awk '{ printf "%s%s", (n++ ? ", " : ""), $1 }')" || lanes=""
    if [ "$role" = unreadable ]; then
        drop="see C94-graph-config for the repair; to drop the lane on purpose: bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed --leave-publisher"
    else
        drop="bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed  (drops the lane)"
    fi
    if [ "$role" = publisher ]; then
        emit OK C88-graph-api-optin "the graph cadence's API lane is opted in: this station builds and publishes the himmel graph (graphify.semantic_api_ok is true in ~/.himmel/config.json); to leave the role: remove the key, run bash scripts/lib/config-audit.sh accept, then bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed --leave-publisher"
    elif [ -n "$lanes" ] && [ -n "$keys" ] && [ "$role" = unreadable ]; then
        emit WARN C88-graph-api-optin "the graph config cannot be read and $keys is in $envfile; an armed runner still bakes HIMMEL_API_LANE=on ($lanes), but semantic-update.sh refuses the API lane while the config is unreadable${state:+; graph state: $state}" \
            "$drop"
    elif [ -n "$lanes" ] && [ -n "$keys" ]; then
        emit WARN C88-graph-api-optin "the API lane is not opted in, but $keys is in $envfile and an armed runner still bakes HIMMEL_API_LANE=on ($lanes): the cadence draws that key without an opt-in until it is re-rendered${state:+; graph state: $state}" \
            "$drop"
    elif [ -n "$lanes" ]; then
        emit INFO C88-graph-api-optin "the API lane is not opted in and an armed runner bakes HIMMEL_API_LANE=on ($lanes), but .env holds no API key, so the cadence draws no key from .env (a key in the runner's own environment is not checked)${state:+; graph state: $state}" \
            "$drop"
    elif [ "$role" != adopter ]; then
        emit WARN C88-graph-api-optin "the graph config cannot be read, so no semantic pass runs on this station: ${state:-graph-choices.js gave no state}" \
            "fix ~/.himmel/config.json as the line above says, then bash scripts/lib/config-audit.sh accept (see C94-graph-config)"
    else
        emit OK C88-graph-api-optin "the API lane is not opted in (this station is not the graph publisher) and no armed runner carries it${keys:+; $keys in .env is never drawn by the cadence}${state:+; graph state: $state}"
    fi
}

check_c102_lane_grants() {
    local out line lanes="" fix
    fix="edit lane_grants in ~/.himmel/config.json by hand; see docs/internals/enforcement.md#lane-capability-grants"
    out="$(
        for lib in lib/load-dotenv.sh lib/nwo.sh guardrails/lib.sh lib/lane-grants.sh; do
            # shellcheck disable=SC1090
            . "$SELF_DIR/$lib" || exit 1
        done
        lane_grants_report "$(primary_checkout_root "$REPO_ROOT")"
    )" || { emit WARN C102-lane-grants "the lane-grants report did not run" "$fix"; return; }
    while IFS= read -r line; do
        case "$line" in
            'problem: '*) emit WARN C102-lane-grants "${line#problem: }" "$fix" ;;
            'info: '*) emit INFO C102-lane-grants "${line#info: }" ;;
            'antigravity: '*|'codex: '*|'antigravity hosts: '*|'codex hosts: '*) lanes="${lanes:+$lanes; }$line" ;;
        esac
    done <<EOF
$out
EOF
    [ -z "$lanes" ] || emit INFO C102-lane-grants "$lanes"
}

check_c87_stub_handover_state() {
    local stub="$REPO_ROOT/handovers" root new n names baseline baseline_word
    baseline="${HIMMEL_DOCTOR_STUB_BASELINE:-${HOME:-}/.himmel/state/stub-handover-baseline}"
    baseline_word="(none yet)"; [ ! -f "$baseline" ] || baseline_word="$baseline"
    load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
    if [ -z "${HANDOVER_DIR:-}" ]; then
        emit INFO C87-stub-handover-state "HANDOVER_DIR is not configured -- the stub folder is the handover root, no split to check"
        return 0
    fi
    if ! root="$(doctor_handover_root 2>/dev/null)" || [ -z "$root" ]; then
        emit INFO C87-stub-handover-state "HANDOVER_DIR is set but is not a directory -- stub folder not checked"
        return 0
    fi
    if [ ! -d "$stub" ]; then
        emit OK C87-stub-handover-state "no stub folder $stub"
        return 0
    fi
    if [ "$(cd "$stub" && pwd -P)" = "$(cd "$root" && pwd -P)" ]; then
        emit INFO C87-stub-handover-state "HANDOVER_DIR is the stub folder itself -- no split root"
        return 0
    fi
    if [ -f "$baseline" ]; then
        new="$(find -H "$stub" -type f -newer "$baseline" 2>/dev/null)" || new="unreadable"
    else
        new="$(find -H "$stub" -type f 2>/dev/null)" || new="unreadable"
    fi
    if [ "$new" = unreadable ]; then
        emit INFO C87-stub-handover-state "the stub folder $stub could not be fully read -- not judged clean"
        return 0
    fi
    new="$(printf '%s\n' "$new" | sort)"
    if [ -z "$new" ]; then
        emit OK C87-stub-handover-state "nothing under $stub is newer than the baseline"
        return 0
    fi
    n="$(printf '%s\n' "$new" | wc -l | tr -d ' ')"
    names="$(printf '%s\n' "$new" | head -n 3 | sed "s|^$stub/||" | paste -sd, - | sed 's/,/, /g')"
    emit WARN C87-stub-handover-state "$n file(s) under the stub folder $stub are newer than the baseline ${baseline_word} ($names), state a script wrote without the configured root $root" \
        "move what you need under $root, make the script load HANDOVER_DIR (load_dotenv --root <primary checkout> HANDOVER_DIR, as focus-refresh.sh does), then touch $baseline"
}

check_c82_mcp_sources() {
    command -v jq >/dev/null 2>&1 || { emit INFO C82-mcp-sources "jq not on PATH -- MCP source listing skipped"; return 0; }
    local rows="" enabled="" key name mkt f n pin
    _c82_keys() {
        local out
        [ -e "$2" ] || [ -L "$2" ] || return 0
        out="$(jq -r --arg l "$1" "($3 // {}) | keys[] | . + \" [\" + \$l + \"]\"" "$2" 2>/dev/null)" \
            || { printf 'unreadable JSON [%s]\n' "$1"; return 0; }
        [ -z "$out" ] || printf '%s\n' "$out"
    }
    rows="$(_c82_keys "user config" "${HOME:-}/.claude.json" .mcpServers)
$(C82_PROJ="$REPO_ROOT" _c82_keys "local project config" "${HOME:-}/.claude.json" '.projects[env.C82_PROJ].mcpServers')
$(_c82_keys "project .mcp.json" "$REPO_ROOT/.mcp.json" .mcpServers)"
    if [ -e "$SETTINGS" ] || [ -L "$SETTINGS" ]; then
        enabled="$(jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$SETTINGS" 2>/dev/null)" \
            || rows="$rows
unreadable JSON [settings enabledPlugins]"
        for key in $enabled; do
            name="${key%%@*}"; mkt="${key#*@}"
            pin=""
            if [ -e "$CLAUDE_DIR_R/plugins/installed_plugins.json" ] || [ -L "$CLAUDE_DIR_R/plugins/installed_plugins.json" ]; then
                pin="$(jq -r --arg k "$key" '.plugins[$k][0].installPath // empty' "$CLAUDE_DIR_R/plugins/installed_plugins.json" 2>/dev/null)" \
                    || { [[ "$rows" == *"[plugin index]"* ]] || rows="$rows
unreadable JSON [plugin index]"; continue; }
            fi
            if [ -n "$pin" ]; then
                f="$pin/.mcp.json"
            else
                f="$(printf '%s\n' "$CLAUDE_DIR_R"/plugins/cache/"$mkt"/"$name"/*/ | sort -V | tail -n 1).mcp.json"
            fi
            [ -f "$f" ] || { [ "$mkt" = himmel ] && f="$REPO_ROOT/marketplace/plugins/$name/.mcp.json"; }
            rows="$rows
$(_c82_keys "plugin $name" "$f" '(.mcpServers // .)')"
        done
    fi
    rows="$rows
$(_c82_keys "himmel lane catalog" "$REPO_ROOT/scripts/lanes/plugin-profiles.json" .mcpCatalog)
easel [runtime: built-in cc-plugin-easel plugin of the Claude Code binary]
plugin-authoring [runtime: built-in cc-plugin-plugin-authoring plugin of the Claude Code binary]"
    rows="$(printf '%s\n' "$rows" | sed '/^$/d')"
    n="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
    if [[ "$rows" == *"unreadable JSON ["* ]]; then
        emit WARN C82-mcp-sources "an MCP config file is not valid JSON or not readable, so its servers are missing from the listing: $(printf '%s\n' "$rows" | tr '\n' ',' | sed 's/,$//; s/,/, /g')" \
            "fix the file named by the layer in brackets (user config is ~/.claude.json, project is .mcp.json)"
        return 0
    fi
    emit OK C82-mcp-sources "$n MCP server entries by source layer (runtime built-ins are the sources a server can come from; whether one is active depends on platform, feature flag and org policy): $(printf '%s\n' "$rows" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
}

check_c101_guard_refusals() {
    command -v jq >/dev/null 2>&1 || { emit INFO C101-guard-refusals "jq not on PATH -- guard refusal rows not read"; return 0; }
    local file="${HIMMEL_GUARD_REFUSALS_LOG:-}" rows classes mirror guard rule inst count found unowned=0 total=0
    [ -n "$file" ] || file="$(ledger_registry_path guard-refusals)" \
        || { emit INFO C101-guard-refusals "ledger registry unreadable -- guard-refusals path unknown"; return 0; }
    if [ ! -e "$file" ]; then
        emit OK C101-guard-refusals "no guard refusal rows ($file is not there)"
        return 0
    fi
    if [ ! -f "$file" ] || ! rows="$(jq -rR '
        def token: if type != "string" then "non-token" elif . == "" then "-" elif test("\\A[A-Za-z0-9_.,:-]{1,120}\\z") then . else "non-token" end;
        fromjson? | objects | select(.kind == "refusal" and has("guard") and has("rule"))
        | .rule |= (if type == "string" then sub(" \\((env|session-db)\\)\\z"; "") else . end)
        | [(.guard | token), (.rule | token), (.instance // "" | token)] | @tsv' "$file" 2>/dev/null)"; then
        emit INFO C101-guard-refusals "$file could not be read -- not judged"
        return 0
    fi
    if [ -z "$rows" ]; then
        emit OK C101-guard-refusals "no guard refusal rows in $file"
        return 0
    fi
    mirror="$(. "$SELF_DIR/lib/jira-project.sh" 2>/dev/null && jira_mirror_dir 2>/dev/null)" || mirror=""
    if [ -z "$mirror" ] || ! compgen -G "$mirror/*.md" >/dev/null; then
        emit INFO C101-guard-refusals "no Jira mirror to look owners up in -- refusal classes not judged" \
            "build the mirror (docs/internals/jira-plugin.md), then re-run"
        return 0
    fi
    classes="$(printf '%s\n' "$rows" | LC_ALL=C sort | uniq -c | awk '{ n = $1; sub(/^ *[0-9]+ /, ""); print $0 "\t" n }')"
    while IFS=$'\t' read -r guard rule inst count; do
        total=$((total + 1))
        _c101_owned "$mirror" "$guard" "$rule"; found=$?
        if [ "$found" = 2 ]; then
            emit INFO C101-guard-refusals "the Jira mirror $mirror could not be fully read -- refusal classes not judged"
            return 0
        fi
        [ "$found" = 0 ] && continue
        unowned=$((unowned + 1))
        emit WARN C101-guard-refusals "guard refusal class with no owning open ticket: guard=$guard rule=$rule instance=$inst count=$count" \
            "find the open ticket that owns it and name this guard and rule in its text, or file one"
    done <<< "$classes"
    [ "$unowned" -gt 0 ] || emit OK C101-guard-refusals "every guard refusal class ($total) is named by an open ticket"
}

_c101_word() {
    printf '%s' "(^|[^A-Za-z0-9_.:-]|(^|[^A-Za-z0-9_-])[.:])${1//./\\.}(\$|[^A-Za-z0-9_.:-]|[.:](\$|[^A-Za-z0-9_-]))"
}

_c101_owned() {
    local files f r rc all
    case "$2" in -|non-token) return 1 ;; esac
    case ",$3," in *,-,*|*,non-token,*|*,,*) return 1 ;; esac
    files="$(grep -rlE --include='*.md' -- "$(_c101_word "$2")" "$1" 2>/dev/null)"; rc=$?
    [ "$rc" -le 1 ] || return 2
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        grep -q '^statusCategory: "Done"' "$f" && continue
        all=1
        for r in ${3//,/ }; do
            grep -qE -- "$(_c101_word "$r")" "$f" || { all=0; break; }
        done
        [ "$all" = 1 ] && return 0
    done <<< "$files"
    return 1
}

_c103_field() { printf '%s\n' "$2" | sed -n "s/^$1: //p" | head -n 1; }

_c103_systemctl() { "$tb" -k 2 "$secs" "${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}" "$@"; }

_c103_manager_blind() {
    local state tb="$1" secs="$2"
    if [ "${BYPASSD_SERVICE_OS:-$(uname -s)}" = Darwin ]; then
        "$tb" -k 2 "$secs" "${HIMMEL_DOCTOR_LAUNCHCTL:-launchctl}" print "gui/$(id -u)" >/dev/null 2>&1 </dev/null || printf 'no answer from the launchd GUI session'
    else
        state="$(_systemd_user_unit_state _c103_systemctl himmel-bypass-launchd.service --reason)"
        case "$state" in unknown*) printf '%s' "${state#unknown: }" ;; esac
    fi
}

check_c103_bypass_launcher() {
    local tb="" t secs out rc why unit status_cmd blind
    for t in ${HIMMEL_DOCTOR_TIMEOUT_BINS:-timeout gtimeout}; do
        tb="$(command -v "$t" 2>/dev/null)" && break
        tb=""
    done
    if [ -z "$tb" ]; then
        emit INFO C103-bypass-launcher "launcher state not read: no timeout or gtimeout to bound the call"
        return 0
    fi
    secs="${HIMMEL_DOCTOR_BYPASS_TIMEOUT:-20}"
    case "$secs" in ''|*[!0-9]*) secs=20 ;; esac
    secs=$((10#$secs)); [ "$secs" -gt 0 ] || secs=20
    if [ -n "${HIMMEL_DOCTOR_BYPASS_STATUS:-}" ]; then status_cmd=("$HIMMEL_DOCTOR_BYPASS_STATUS")
    else status_cmd=(bash "$REPO_ROOT/scripts/station-ops/bypass-service.sh"); fi
    out="$("$tb" -k 2 "$secs" "${status_cmd[@]}" status 2>&1 </dev/null)"; rc=$?
    why=""
    case "$rc" in
        0|1) [ -n "$(_c103_field enabled "$out")" ] || why="rc $rc: ${out%%$'\n'*}" ;;
        124|137) why="timeout" ;;
        *) why="rc $rc: ${out%%$'\n'*}" ;;
    esac
    if [ -n "$why" ]; then
        emit INFO C103-bypass-launcher "launcher state unreadable: $why"
        return 0
    fi
    unit="$(_c103_field unit "$out")"
    if [ "$(_c103_field bucket "$out")" = none ]; then
        emit INFO C103-bypass-launcher "not installed as a service (optional)"
    elif [ "$(_c103_field enabled "$out")" = no ]; then
        blind="$(_c103_manager_blind "$tb" "$secs")"
        if [ -n "$blind" ]; then emit WARN C103-bypass-launcher "launcher state unreadable: $blind"
        else emit INFO C103-bypass-launcher "off; from your own shell: himmelctl bypass on"; fi
    elif [ "$(_c103_field 'stop file' "$out")" = yes ]; then
        emit WARN C103-bypass-launcher "enabled, but a stop file keeps it off; from your own shell: himmelctl bypass on"
    elif [ "$(_c103_field active "$out")" = no ]; then
        emit WARN C103-bypass-launcher "enabled but not running (failed or stopped); from your own shell: himmelctl bypass restart"
    elif [ "${unit#STALE}" != "$unit" ]; then
        emit WARN C103-bypass-launcher "unit: $unit, from your own shell"
    elif [ "$(_c103_field code "$out")" = STALE ]; then
        emit WARN C103-bypass-launcher "runs older code than the checkout; now: bash $REPO_ROOT/scripts/himmel-update.sh --only bypass_daemon; on a Linux chief station, the next handled merge's sync also restarts it" # t13b-ok: names the himmel-update step that restarts the bypass launcher
    elif [ "$(_c103_field linger "$out")" = no ] && [ "${BYPASSD_SERVICE_OS:-$(uname -s)}" != Darwin ]; then
        emit WARN C103-bypass-launcher "does not come back after a reboot; once, from your own shell: loginctl enable-linger $(id -un)"
    else
        emit OK C103-bypass-launcher "pid $(_c103_field pid "$out"), since $(_c103_field since "$out"), heartbeat $(_c103_field heartbeat "$out")"
    fi
}

check_c104_agy_profiles() {
    local prog="${HIMMEL_DOCTOR_AGY_PROFILES:-$REPO_ROOT/scripts/t3/antigravity-profiles.sh}"
    local err names rc p out first reason
    [ -f "$prog" ] || return 0
    err="$(mktemp "${TMPDIR:-/tmp}/c104.XXXXXX" 2>/dev/null)" || { emit WARN C104-agy-profiles "mktemp failed -- the Antigravity profiles were not read"; return 0; }
    names="$(bash "$prog" --list 2>"$err")"; rc=$?
    if [ "$rc" -ne 0 ]; then
        emit WARN C104-agy-profiles "antigravity-profiles.sh --list failed rc=$rc: $(head -n 1 "$err")" "run it to see why: bash $prog --list"
        rm -f "$err"
        return 0
    fi
    for p in $names; do
        out="$(bash "$prog" --check --profile "$p" 2>"$err")"; rc=$?
        first="${out%%$'\n'*}"
        case "$rc" in
            0) emit OK C104-agy-profiles "antigravity_$p: profile home current" ;;
            1)
                reason="${first#"NOT OK antigravity_$p; "}"
                if [ "$reason" != "$first" ] && [ "${reason%%;*}" = "home missing" ]; then
                    emit INFO C104-agy-profiles "antigravity_$p: not set up on this station" "/himmel-ops:himmel-update with the agy_design_profile flag on, if you use Gemini design threads"
                else
                    emit WARN C104-agy-profiles "$first" "bash scripts/t3/antigravity-profiles.sh --apply --profile $p (operator) or /himmel-ops:himmel-update"
                fi
                ;;
            *) emit WARN C104-agy-profiles "antigravity_$p: --check exited rc=$rc: $(head -n 1 "$err")" "run: bash $prog --check --profile $p" ;;
        esac
    done
    rm -f "$err"
}

check_c107_codex_profiles() {
    local prog="${HIMMEL_DOCTOR_CODEX_PROFILES:-$REPO_ROOT/scripts/codex/codex-profiles.sh}"
    local root="${HIMMEL_CODEX_PROFILE_ROOT:-$HOME/.himmel/codex-profiles}"
    local base="${CODEX_HOME:-$HOME/.codex}" settings="${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json"
    local names entries rc p out first shared=no
    [ -f "$prog" ] || return 0
    if [ -e "$base/skills/himmel-roles" ] || [ -L "$base/skills/himmel-roles" ] ||
        { [ -f "$base/config.toml" ] && [ ! -L "$base/config.toml" ] &&
            grep -qF '# BEGIN HIMMEL CODEX ROLE SKILLS' "$base/config.toml" 2>/dev/null; }; then
        shared=yes
    fi
    entries='{}'
    if [ -e "$settings" ] || [ -L "$settings" ]; then
        if [ ! -f "$settings" ] || ! entries="$(jq -ces 'select(length == 1) | .[0] | objects | [.providerInstances // {} | to_entries[] |
            select(.value.driver == "codex" and (.key | startswith("codex_"))) |
            {key, value: ([.value.config.homePath, .value.config.shadowHomePath] |
                any(type == "string" and length > 0))}] | from_entries' "$settings" 2>/dev/null)"; then
            emit WARN C107-codex-profiles "cannot read or parse T3 settings: $settings"
            return 0
        fi
    fi
    [ "$shared" = yes ] || [ "$entries" != '{}' ] || [ -d "$root" ] || return 0
    names="$(bash "$prog" --list 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ]; then
        emit WARN C107-codex-profiles "codex-profiles.sh --list failed rc=$rc: ${names%%$'\n'*}" "run it to see why: bash $prog --list"
        return 0
    fi
    for p in $names; do
        case "$(jq -r --arg id "codex_$p" '.[$id]' <<< "$entries")" in
            true) emit INFO C107-codex-profiles "codex_$p uses the old form with its own Codex home"; continue ;;
            false) ;;
            *)
                if [ -d "$root/$p" ]; then
                    emit INFO C107-codex-profiles "codex_$p has an old profile home at $root/$p"
                fi
                [ "$shared" = yes ] || continue ;;
        esac
        out="$(bash "$prog" --check --profile "$p" 2>&1)"; rc=$?
        first="$(awk '/^NOT OK codex_/ { print; exit }' <<<"$out")"
        first="${first:-${out%%$'\n'*}}"
        case "$rc" in
            0) emit OK C107-codex-profiles "codex_$p: shared role skills current" ;;
            1) emit WARN C107-codex-profiles "$first" "bash scripts/codex/codex-profiles.sh --apply (operator) or /himmel-ops:himmel-update" ;;
            *) emit WARN C107-codex-profiles "codex_$p: --check exited rc=$rc: $first" "run: bash $prog --check --profile $p" ;;
        esac
    done
}

check_c140_profile_e2e() {
    local prog="${HIMMEL_DOCTOR_PROFILE_E2E:-$SELF_DIR/t3/profile-e2e.sh}" out rc line n=0
    [ -f "$prog" ] || return 0
    [ -d "$HOME/.claude/plugins" ] || { emit INFO C140-profile-e2e "no Claude plugin cache on this station: the profiles' declared skills were not checked"; return 0; }
    out="$(bash "$prog" --quiet 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then
        emit OK C140-profile-e2e "every shipped Claude, Antigravity and Codex profile resolves its declared skills: ${out##*$'\n'}"
        return 0
    fi
    while IFS= read -r line; do
        case "$line" in
            "FAIL "*) n=$((n+1)); emit WARN C140-profile-e2e "${line#FAIL }" "run: bash $prog" ;;
        esac
    done <<< "$out"
    [ "$n" -gt 0 ] || emit WARN C140-profile-e2e "profile-e2e.sh exited rc=$rc: ${out%%$'\n'*}" "run: bash $prog"
}

check_c105_memory_truth() {
    local script="$SELF_DIR/memory/check-memory-truth.sh" out rc n=0 unchecked="" failed="" lists="" lanes="" store stores=("") vault="" vdir first why own
    if [ ! -f "$script" ]; then
        emit INFO C105-memory-truth "check not run: $script is missing"
        return 0
    fi
    # shellcheck source=lib/resolve-user-home.sh
    vdir="$(exec 2>/dev/null; . "$SELF_DIR/lib/resolve-user-home.sh" && default_vault)"
    if [ -d "$vdir" ]; then
        vault="$(exec 2>/dev/null; cd "$vdir" && . "$SELF_DIR/lib/memory-slug.sh" && memory_resolve_memdir)" \
            || failed="the vault's memory folder was not found: $vdir cannot be read or is no git checkout"
    fi
    first="${MEMDIR:-$(cd "$REPO_ROOT" && . "$SELF_DIR/lib/memory-slug.sh" && memory_resolve_memdir 2>/dev/null)}"
    [ ! -d "$vault" ] || [ "$vault" -ef "$first" ] || stores+=("$vault")
    for store in "${stores[@]}"; do
        own=""
        if [ -n "$vault" ] && [ "${store:-$first}" -ef "$vault" ]; then own="$(cd "$vdir" && pwd)"; fi
        out="$(cd "$REPO_ROOT" && { [ -z "$store" ] || export MEMDIR="$store"; [ -z "$own" ] || export MEMORY_TRUTH_OWN="$own"; MEMORY_TRUTH_REPO="${MEMORY_TRUTH_REPO:-$REPO_ROOT}" bash "$script" 2>&1; })"; rc=$?
        if grep -q '^memory-truth: removed lanes were not fully checked' <<< "$out"; then
            lanes="; removed lanes were not fully checked (lane registry gone, or its history shallow or broken)"
        fi
        case "$rc" in
            0) ;;
            1)
                n=$((n + $(printf '%s\n' "$out" | grep -cE '^[a-z]+(-[a-z]+)+ .+:[0-9]+ ')))
                lists="${lists:+$lists and }${own:+MEMORY_TRUTH_OWN=$(printf '%q' "$own") }${store:+MEMDIR=$(printf '%q' "$store") }bash $(printf '%q' "$script")"
                if grep -q '^memory-truth: Jira mirror missing or unreadable' <<< "$out"; then
                    unchecked="; the waited-on tickets were not checked (Jira mirror missing or unreadable)"
                fi ;;
            *)
                why="$(grep -m1 '^memory-truth: Jira mirror' <<< "$out")"
                failed="${failed:-${why:-${out%%$'\n'*}}}" ;;
        esac
    done
    if [ "$n" -gt 0 ]; then
        emit WARN C105-memory-truth "$n memory note finding(s): a repo path missing on main, a wait on a ticket the Jira mirror shows Done, a model name no longer current, a line the correction ledger records as wrong, a script flag that does not exist, or a lane gone from the lane registry$unchecked$lanes${failed:+; one memory folder was not checked: $failed}" \
            "$lists lists them; correct each note against main and set its verified: date (docs/operator-conventions.md, Memory & CLAUDE.md hygiene)"
    elif [ -n "$failed" ]; then
        emit INFO C105-memory-truth "check not run: $failed"
    elif [ -n "$lanes" ]; then
        emit INFO C105-memory-truth "nothing found${lanes}"
    else
        emit OK C105-memory-truth "no memory note names a repo path missing on main or waits on a closed ticket"
    fi
}

check_c150_proofs_night() {
    local id=C150-proofs-night gh_bin="${HIMMEL_DOCTOR_GH:-gh}" age hours fork to=""
    if [ ! -f "$REPO_ROOT/.github/workflows/proofs-nightly.yml" ]; then
        emit INFO "$id" "check not run: this checkout has no proofs-nightly workflow"
        return 0
    fi
    command -v timeout >/dev/null 2>&1 && to="timeout 20"
    if ! age="$(cd "$REPO_ROOT" && $to "$gh_bin" run list --workflow proofs-nightly.yml --branch main --status success --limit 1 --json updatedAt --jq '.[0].updatedAt // empty | (now - fromdate) | floor' 2>/dev/null)"; then
        emit INFO "$id" "not checked: gh could not list the proofs-nightly runs" "gh auth status"
        return 0
    fi
    case "$age" in
        ''|*[!0-9]*)
            if ! fork="$(cd "$REPO_ROOT" && $to "$gh_bin" repo view --json isFork --jq .isFork 2>/dev/null)"; then
                emit INFO "$id" "could not determine whether this repository is a fork"
            elif [ "$fork" = true ]; then
                emit INFO "$id" "the nightly run of the old proofs has not run in this fork"
            else
                emit WARN "$id" "the nightly run of the old proofs has never succeeded on main" "gh workflow run proofs-nightly.yml, then read its list"
            fi ;;
        *)
            hours=$((10#$age / 3600))
            if [ "$age" -gt 108000 ]; then
                emit WARN "$id" "the nightly run of the old proofs last succeeded $hours hours ago" "gh run list --workflow proofs-nightly.yml; then: gh workflow run proofs-nightly.yml"
            else
                emit OK "$id" "the nightly run of the old proofs succeeded $hours hours ago"
            fi ;;
    esac
}

check_c139_memory_structure() {
    local script="$SELF_DIR/memory/audit-memory-capture.sh" out rc kinds="" spec n why fix skipped
    if [ ! -f "$script" ]; then
        emit INFO C139-memory-structure "check not run: $script is missing"
        return 0
    fi
    out="$(cd "$REPO_ROOT" && bash "$script" --structure 2>&1)"; rc=$?
    fix="cd $REPO_ROOT && bash $script --structure"
    for spec in 'UNREACHABLE:unreachable notes' 'DEAD LINK:dead links' 'DEAD WIKILINK:dead wikilinks' \
        'TOPIC CAP:over-cap topic files' 'LOAD LIMIT:index load limits'; do
        n="$(grep -c "^${spec%%:*}: " <<< "$out")"
        [ "$n" -eq 0 ] || kinds="$kinds, ${spec#*:} $n"
    done
    n="$(sed -n 's/^LINE DISCIPLINE: \([0-9][0-9]*\) .*/\1/p' <<< "$out")"
    [ -z "$n" ] || kinds="$kinds, over-length index lines $n"
    kinds="${kinds#, }"
    n="$(sed -n 's/^structure: .* skipped-sensitive=\([1-9][0-9]*\)$/\1/p' <<< "$out")"
    skipped="${n:+; $n secret-named note(s) not opened}"
    if [ "$rc" -eq 0 ] && grep -qx 'memory-capture audit: clean' <<< "$out"; then
        emit OK C139-memory-structure "the memory store's index, links and file sizes are within limits$skipped"
    elif [ "$rc" -eq 1 ] && [ -n "$kinds" ]; then
        emit WARN C139-memory-structure "memory structure finding(s): $kinds$skipped" "$fix lists them"
    else
        why="$(grep -m1 -E '^memory(-capture audit)?: ' <<< "$out")"
        emit WARN C139-memory-structure "setup error, the structure check could not finish (rc=$rc): ${why:-no message}${kinds:+; found before it stopped: $kinds}" "$fix"
    fi
}

c141_human_kb() {
    awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1fG", k / 1048576; else if (k >= 1024) printf "%.1fM", k / 1024; else printf "%dK", k }'
}

c141_cwds() {
    local proc="${HIMMEL_DOCTOR_PROC:-/proc}" l
    if [ -r "$proc/self/cwd" ]; then
        for l in "$proc"/[0-9]*/cwd; do readlink "$l" 2>/dev/null; done
    elif command -v lsof >/dev/null 2>&1; then
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 1 10} lsof -nP -a -d cwd -Fn 2>/dev/null </dev/null | sed -n 's/^n//p'
    fi
    return 0
}

check_c141_unlisted_t3_worktrees() {
    local base="${HOME:-}/.t3/worktrees" common primary name dir dirp shown list line p q e n out kb left
    local budget="${HIMMEL_DOCTOR_T3_SCAN_BUDGET:-20}" t0="$SECONDS" listed="" names="" sizes="" count=0 sized=0 total=0 capped=0
    local top="" live="" nlive=0 tab=$'\t' lead msg
    case "$budget" in ''|*[!0-9]*) budget=20 ;; esac
    budget=$((10#$budget))
    [ -n "${HOME:-}" ] || return 0
    common="$(cd "$REPO_ROOT" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)" || common=""
    if [ -z "$common" ] || ! list="$(git -C "$REPO_ROOT" worktree list --porcelain 2>/dev/null)"; then
        emit INFO C141-unlisted-t3-worktrees "the T3 worktree folders were not checked: git cannot list this checkout's worktrees" "git -C $REPO_ROOT worktree list --porcelain"
        return 0
    fi
    case "${common##*/}" in .git) primary="${common%/*}" ;; *) primary="$common" ;; esac
    name="${primary##*/}"; name="${name%.git}"
    dir="$base/$name"
    # shellcheck disable=SC2088  # the display form, never expanded
    shown="~/.t3/worktrees/$name"
    if [ ! -d "$dir" ]; then
        emit OK C141-unlisted-t3-worktrees "no T3 worktrees folder for $name ($shown)"
        return 0
    fi
    dirp="$(cd "$dir" 2>/dev/null && pwd -P)" || dirp="$dir"
    while IFS= read -r line; do
        case "$line" in
            "worktree "*)
                p="${line#worktree }"
                listed="$listed$p"$'\n'
                q="$(cd "$p" 2>/dev/null && pwd -P)" && listed="$listed$q"$'\n'
                ;;
        esac
    done <<< "$list"
    for e in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -L "$e" ] && continue
        [ -d "$e" ] || continue
        n="${e##*/}"
        grep -Fxq -- "$dir/$n" <<< "$listed" && continue
        grep -Fxq -- "$dirp/$n" <<< "$listed" && continue
        case $'\n'"$listed" in *$'\n'"$dir/$n/"* | *$'\n'"$dirp/$n/"*) continue ;; esac
        count=$((count+1))
        names="$names$n"$'\n'
        left=$((budget - (SECONDS - t0)))
        if [ "$left" -le 0 ]; then capped=1; continue; fi
        out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 1 "$left"} du -sk -- "$e" 2>/dev/null </dev/null)" || true
        kb="${out%%[[:space:]]*}"
        case "$kb" in ''|*[!0-9]*) capped=1; continue ;; esac
        sized=$((sized+1)); total=$((total+kb))
        sizes="$sizes$kb$tab$n"$'\n'
    done
    if [ "$count" -eq 0 ]; then
        emit OK C141-unlisted-t3-worktrees "every folder under $shown is a worktree git lists"
        return 0
    fi
    if [ -n "$sizes" ]; then
        while IFS="$tab" read -r kb n; do
            [ -n "$n" ] || continue
            top="$top${top:+, }$n ($(c141_human_kb "$kb"))"
        done <<< "$(printf '%s' "$sizes" | LC_ALL=C sort -t "$tab" -k1,1nr | sed -n 1,5p)"
        lead="largest: $top"
    else
        lead="first: $(printf '%s' "$names" | LC_ALL=C sort | sed -n 1,5p | paste -sd, - | sed 's/,/, /g')"
    fi
    out="$(c141_cwds | awk -v a="$dir/" -v b="$dirp/" '
        index($0, a) == 1 { r = substr($0, length(a) + 1) }
        index($0, b) == 1 { r = substr($0, length(b) + 1) }
        r != "" { sub(/\/.*/, "", r); print r; r = "" }' | LC_ALL=C sort -u)"
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        grep -Fxq -- "$n" <<< "$names" || continue
        nlive=$((nlive+1)); live="$live${live:+, }$n"
    done <<< "$out"
    msg="$count folders under $shown are not listed by git worktree: $(c141_human_kb "$total") in total; $lead"
    [ "$capped" -eq 0 ] || msg="$msg; size scan capped at ${budget}s, $sized of $count sized, so the total is a lower bound"
    [ "$nlive" -eq 0 ] || msg="$msg; live process inside: $live"
    emit WARN C141-unlisted-t3-worktrees "$msg" "compare each folder with its branch (git branch -a, then git -C <folder> status) before removing it: git cannot say whether one holds unsaved work, so do not delete blindly"
}

c143_scan() {
    local out="$1" deadline="$2" pid
    shift 2
    : > "$out"
    find "$@" -type f -exec du -k {} + >"$out" 2>/dev/null </dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ]; then
            pkill -P "$pid" 2>/dev/null
            kill "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            return 1
        fi
        sleep 0.1
    done
    wait "$pid" 2>/dev/null || return 2
    return 0
}

c143_real() { (cd -P "$1" >/dev/null 2>&1 && pwd) || printf '%s\n' "$1"; }

check_c143_agent_store_sizes() {
    local budget="${HIMMEL_DOCTOR_STORE_SCAN_BUDGET:-15}" scratch="" f="" label dir lim kb n state row db home n_homes
    local codex="${CODEX_HOME:-}" t3="${T3CODE_HOME:-}"
    local over="" parts="" absent="" partial="" unread="" rc roots
    case "$budget" in ''|*[!0-9]*) budget=15 ;; esac
    budget=$((10#$budget))
    local deadline=$((SECONDS + budget))
    [ -n "${HOME:-}" ] || return 0
    [ -n "$codex" ] || codex="$HOME/.codex"
    [ -n "$t3" ] || t3="$HOME/.t3"
    # shellcheck source=lib/prim.sh
    . "$SELF_DIR/lib/prim.sh" && scratch="$(tmpdir)"
    if [ -z "$scratch" ]; then
        emit INFO C143-agent-store-sizes "the store sizes were not checked: no scratch folder"
        return 0
    fi
    for row in \
        "Codex sessions|$codex/sessions|${HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB:-5120}" \
        "Codex archived sessions|$codex/archived_sessions|${HIMMEL_DOCTOR_CODEX_ARCHIVED_MAX_MB:-5120}" \
        "Codex thread database|$codex|${HIMMEL_DOCTOR_CODEX_DB_MAX_MB:-1024}" \
        "Antigravity provider homes|$t3/userdata/providers/antigravity|${HIMMEL_DOCTOR_AGY_MAX_MB:-10240}"; do
        label="${row%%|*}"; dir="${row#*|}"; lim="${dir##*|}"; dir="${dir%|*}"
        case "$lim" in ''|*[!0-9]*) lim=0 ;; esac
        lim=$((10#$lim))
        n=""; state=""
        if [ "$label" = "Codex thread database" ]; then
            f=""
            for db in "$dir"/state_*.sqlite "$dir"/state_*.sqlite-wal "$dir"/state_*.sqlite-shm; do
                if [ -f "$db" ]; then f="$f$db"$'\n'; fi
            done
            if [ -z "$f" ]; then absent="$absent${absent:+, }$label"; continue; fi
            kb=0
            while IFS= read -r db; do
                [ -n "$db" ] || continue
                n="$(du -kL "$db" 2>/dev/null | awk '{print $1; exit}')"
                [ -n "$n" ] || state="incomplete"
                kb=$((kb + ${n:-0}))
            done <<< "$f"
            n=""
        else
            if [ ! -d "$dir" ]; then absent="$absent${absent:+, }$label"; continue; fi
            roots=("$(c143_real "$dir")/")
            n_homes=0
            if [ "$label" = "Antigravity provider homes" ]; then
                for home in "$dir"/*/; do
                    [ -d "$home" ] || continue
                    n_homes=$((n_homes+1))
                    if [ -L "${home%/}" ]; then roots+=("$(c143_real "$home")/"); fi
                done
            fi
            rc=0
            c143_scan "$scratch/out" "$deadline" "${roots[@]}" || rc=$?
            case "$rc" in 1) state="partial" ;; 2) state="incomplete" ;; esac
            kb="$(awk '{ k = $1; sub(/^[^\t]*\t/, "") } !seen[$0]++ { s += k; c++ } END { printf "%d %d", s, c }' "$scratch/out")"
            n="${kb#* } files"; kb="${kb% *}"
            if [ "$label" = "Antigravity provider homes" ]; then n="$n_homes homes, $n"; fi
        fi
        parts="$parts${parts:+; }$label $(c141_human_kb "$kb")${state:+ ($state)}${n:+ ($n)}"
        case "$state" in
            partial) partial="$partial${partial:+, }$label" ;;
            incomplete) unread="$unread${unread:+, }$label" ;;
        esac
        if [ "$lim" -gt 0 ] && [ "$kb" -gt $((lim * 1024)) ]; then
            over="$over${over:+, }$label $(c141_human_kb "$kb") is over its $(c141_human_kb $((lim * 1024))) limit"
        fi
    done
    rm -rf "$scratch"
    [ -z "$absent" ] || parts="$parts${parts:+; }not present: $absent"
    [ -z "$partial" ] || parts="$parts; the ${budget}s scan time cap stopped the scan, so the size is partial for: $partial"
    [ -z "$unread" ] || parts="$parts; some files could not be read for: $unread"
    if [ -n "$over" ]; then
        emit WARN C143-agent-store-sizes "$over; $parts" "copy the history out first: copy the session files elsewhere and check the copy, leaving out credential files (auth.json, OAuth tokens), with Codex stopped for its database (docs/setup/session-history.md covers Claude Code only), then trim with your retention job; this check reads sizes only and deletes nothing. Limits (MB): HIMMEL_DOCTOR_CODEX_SESSIONS_MAX_MB, HIMMEL_DOCTOR_CODEX_ARCHIVED_MAX_MB, HIMMEL_DOCTOR_CODEX_DB_MAX_MB, HIMMEL_DOCTOR_AGY_MAX_MB"
    elif [ -n "$partial$unread" ]; then
        emit INFO C143-agent-store-sizes "$parts; a short size is a lower bound, so its limit was not judged"
    else
        emit OK C143-agent-store-sizes "$parts"
    fi
}

check_c146_cronie_compat() {
    local systemctl_bin="${HIMMEL_DOCTOR_SYSTEMCTL:-systemctl}" show load mdwe ptmp pproc why="" dir=/etc/systemd/system/cronie.service.d fix
    if [ -n "${HIMMEL_DOCTOR_CRONIE_FIXTURE:-}" ]; then
        show="$(cat "$HIMMEL_DOCTOR_CRONIE_FIXTURE" 2>/dev/null)" || show=""  # swallow-ok: an unreadable fixture reads as INFO below; read-sink-ok: operator-set test fixture, only four unit properties are parsed from it and it is never executed
    elif [ "$(uname -s 2>/dev/null)" != Linux ] || ! command -v "$systemctl_bin" >/dev/null 2>&1; then
        emit OK C146-cronie-compat "no systemd on this host, so no cronie.service to check"
        return 0
    else
        show="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 1 10} "$systemctl_bin" show cronie.service -p LoadState -p MemoryDenyWriteExecute -p PrivateTmp -p ProtectProc 2>/dev/null </dev/null)" || show=""  # swallow-ok: an unreadable unit reads as INFO below
    fi
    load="$(sed -n 's/^LoadState=//p' <<< "$show")"
    mdwe="$(sed -n 's/^MemoryDenyWriteExecute=//p' <<< "$show")"
    ptmp="$(sed -n 's/^PrivateTmp=//p' <<< "$show")"
    pproc="$(sed -n 's/^ProtectProc=//p' <<< "$show")"
    if [ -n "$load" ] && [ "$load" != loaded ]; then
        emit OK C146-cronie-compat "cronie.service is not loaded on this host (LoadState=$load)"
        return 0
    fi
    fix="as root, add the drop-in and restart cronie (the doctor never does): sudo mkdir -p $dir && printf '[Service]\\nMemoryDenyWriteExecute=no\\nPrivateTmp=no\\nProtectProc=default\\n' | sudo tee $dir/10-himmel-compat.conf && sudo systemctl daemon-reload && sudo systemctl restart cronie.service"
    case "$mdwe:$ptmp:$pproc" in
        yes:*) emit FAIL C146-cronie-compat "cronie.service runs with MemoryDenyWriteExecute=yes, so every Node cron job crashes with SIGTRAP as V8 starts (PrivateTmp=${ptmp:-unknown}, ProtectProc=${pproc:-unknown})" "$fix" ;;
        no:no:default) emit OK C146-cronie-compat "cronie.service lets Node cron jobs run (MemoryDenyWriteExecute=no, PrivateTmp=no and ProtectProc=default)" ;;
        no:yes:* | no:no:?*)
            [ "$ptmp" = yes ] && why="PrivateTmp=yes, so cron jobs get a private temporary folder and share no file there with your sessions"
            [ -n "$pproc" ] && [ "$pproc" != default ] && why="${why:+$why; and with }ProtectProc=$pproc, so cron jobs cannot see or read other users' processes and himmel's process-ancestry check refuses them"
            emit WARN C146-cronie-compat "cronie.service runs with $why" "$fix" ;;
        *) emit INFO C146-cronie-compat "the sandbox settings of cronie.service could not be read, so they were not judged" "systemctl show cronie.service -p LoadState -p MemoryDenyWriteExecute -p PrivateTmp -p ProtectProc" ;;
    esac
}

check_c106_untracked_agent_files() {
    local files n list prefix root_q
    if ! prefix="$(git -C "$REPO_ROOT" rev-parse --show-prefix 2>/dev/null)" || [ -n "$prefix" ]; then
        emit INFO C106-untracked-agent-files "check not run: $REPO_ROOT is not the top of a git checkout"
        return 0
    fi
    if ! files="$(git -C "$REPO_ROOT" ls-files --others -- .agents/skills .agents/rules .agents/workflows .codex/agents .codex/skills 2>/dev/null)"; then
        emit INFO C106-untracked-agent-files "check not run: git could not list the untracked files under $REPO_ROOT"
        return 0
    fi
    if [ -z "$files" ]; then
        emit OK C106-untracked-agent-files "no untracked file under .agents/skills, .agents/rules, .agents/workflows, .codex/agents or .codex/skills"
        return 0
    fi
    n="$(printf '%s\n' "$files" | grep -c .)"
    list="$(printf '%s\n' "$files" | head -8 | paste -sd ' ' -)"
    [ "$n" -le 8 ] || list="$list ... (+$((n - 8)) more)"
    root_q=$(printf '%q' "$REPO_ROOT")
    emit WARN C106-untracked-agent-files "$n untracked file(s) in a folder Codex or Antigravity loads from, so no review has seen them: $list" \
        "git -C $root_q ls-files --others -- .agents/skills .agents/rules .agents/workflows .codex/agents .codex/skills lists them all; read each, delete only the ones that are stale copies or point at a missing script, and keep one you wrote on purpose by tracking it in a PR (the doctor never edits them)"
}

check_c117_telegram_old_keys() {
    local confdir key set="" envfile
    confdir="$(_himmel_config_dir)"
    envfile="${HIMMEL_DOCTOR_BRIDGE_ENV:-$HOME/.claude/channels/telegram/.env}"
    for key in $TELEGRAM_OLD_KEYS; do
        if grep -qsE "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=[[:space:]]*[^[:space:]#]" "$confdir/himmel.conf.local" "$(_himmel_profile_conf)" "$confdir/himmel.conf" "$envfile"; then
            set="${set:+$set, }$key"
        fi
    done
    if [ -n "$set" ]; then
        emit WARN C117-telegram-old-keys "old Telegram chat keys are still set: $set; the telegram section of ~/.himmel/config.json now picks every chat" \
            "run bun scripts/telegram/routes.ts show, move each chat into telegram.chats in ~/.himmel/config.json, then remove the old keys (TELEGRAM_ALERTS_CHAT_ID fills errors and TELEGRAM_STATUS_CHAT_ID fills needs-you only until then)"
    else
        emit OK C117-telegram-old-keys "no old Telegram chat key is set"
    fi
}

check_c118_sudo_chat() {
    local cfg="${HIMMEL_DOCTOR_AFK_CONFIG:-/etc/himmel/afk-sudo.json}" helper="${HIMMEL_DOCTOR_AFK_HELPER:-/usr/local/libexec/himmel/afk-sudo}" chat out n jq_rc
    if [ -e "$cfg" ]; then
        command -v jq >/dev/null 2>&1 || { emit INFO C118-sudo-chat "jq not on PATH — the sudo config $cfg was not read, so the sudo chat is unverified"; return 0; }
        chat=$(jq -r 'if type != "object" then error("not an object") else .notice_chat_id | if . == null then "0" elif type == "number" and . == floor then floor | tostring else "bad" end end' "$cfg" 2>/dev/null)
        jq_rc=$?
        [ "$jq_rc" -eq 0 ] && [ -n "$chat" ] || {
            emit WARN C118-sudo-chat "cannot read or parse the sudo config $cfg, so the sudo chat is unverified" "check the file is readable and valid JSON: sudoedit $cfg"
            return 0
        }
    else
        chat=0
    fi
    case "$chat" in
        0) emit INFO C118-sudo-chat "no sudo chat is set (notice_chat_id in $cfg): the sudo facts card goes to your private chat"; return 0 ;;
    esac
    if ! [[ $chat =~ ^-[1-9][0-9]{0,15}$ ]] || [ "$chat" -lt -1000000000000000 ]; then
        emit WARN C118-sudo-chat "notice_chat_id in $cfg is not a JSON integer like -5333001590, so it is treated as unset and the sudo facts card goes to your private chat" "write it as a bare negative number, not a string: sudoedit $cfg"
        return 0
    fi
    if [ ! -x "$helper" ]; then
        emit WARN C118-sudo-chat "the sudo chat is set but the afk-sudo helper is not installed, so its members cannot be counted" "re-install afk-sudo as root: sudo bash scripts/lib/afk-sudo/install.sh $(id -un)"
        return 0
    fi
    if [ -n "${HIMMEL_DOCTOR_AFK_HELPER:-}" ]; then out=$("$helper" notice-chat-members 2>/dev/null)
    else out=$(sudo -n "$helper" notice-chat-members 2>/dev/null); fi
    n=$(printf '%s\n' "$out" | sed -n 's/^result=members .*count=\([0-9][0-9]*\)$/\1/p' | head -n 1)
    if [ -z "$n" ]; then
        emit WARN C118-sudo-chat "the sudo chat's member count could not be read (${out:-no answer from the helper})" "re-install afk-sudo as root so the helper has notice-chat-members: sudo bash scripts/lib/afk-sudo/install.sh $(id -un)"
    elif [ "$n" -eq 3 ] && [[ $out != *$'\n'* ]] && [[ $out == "result=members chat="*" operator=yes sudo_bot=yes bridge_bot=yes count=3" ]]; then
        emit OK C118-sudo-chat "the sudo chat has 3 members (you, the sudo bot and the bridge bot)"
    elif [ "$n" -le 2 ] && [[ $out == *" operator="* && $out != *" operator=yes "* ]]; then
        emit FAIL C118-sudo-chat "the sudo chat $chat has $n members and Telegram does not confirm you as one of them, so who can read a nonce there is not known" "open the sudo asks group with your own account and remove everyone but yourself, the sudo bot and this station's bridge bot. If you are in it, make the sudo bot an administrator of the group, so Telegram answers for the other members"
    elif [ "$n" -eq 2 ] && [[ $out == *" sudo_bot="* && $out != *" sudo_bot=yes "* ]]; then
        emit FAIL C118-sudo-chat "the sudo chat $chat has 2 members and Telegram does not confirm the sudo bot as one of them" "open the sudo asks group with your own account, remove everyone but yourself, the sudo bot and this station's bridge bot, and add the sudo bot if it is missing"
    elif [ "$n" -gt 2 ]; then
        emit FAIL C118-sudo-chat "the sudo chat $chat has $n members, not confirmed as only you, the sudo bot and this station's bridge bot: anyone else there can read a nonce" "remove every other member from the sudo asks group. For the bridge bot to stay, set bridge_bot_id in $cfg to its numeric id and re-install afk-sudo: sudo bash scripts/lib/afk-sudo/install.sh $(id -un). If this still fails, make the sudo bot an administrator of the group, so Telegram answers for the other members"
    else
        emit OK C118-sudo-chat "the sudo chat has $n members (you and the sudo bot)"
    fi
}

_c119_no_spec() {
    local out="" rc=0 pk cli node_bin mirror k
    if [ -n "${HIMMEL_DOCTOR_SPEC_CHECK_PROBE:-}" ]; then
        out="$(bash "$HIMMEL_DOCTOR_SPEC_CHECK_PROBE" "$@" 2>/dev/null)" || rc=$?  # swallow-ok: a failed read prints UNREAD below, never a clean answer
    else
        load_dotenv --root "$REPO_ROOT" JIRA_PROJECT_KEY >/dev/null 2>&1 || true
        pk="${JIRA_PROJECT_KEY:-}"
        cli="$REPO_ROOT/scripts/jira/dist/index.js"
        [ -f "$cli" ] || cli="$STATION_ROOT/scripts/jira/dist/index.js"
        node_bin="$(resolve_node 2>/dev/null)" || { echo "UNREAD node was not found"; return 1; }
        { [ -n "$pk" ] && [ -f "$cli" ]; } || { echo "UNREAD needs JIRA_PROJECT_KEY and the built jira CLI"; return 1; }
        mirror="$(. "$SELF_DIR/lib/jira-project.sh" 2>/dev/null && jira_mirror_dir 2>/dev/null)" || mirror=""  # swallow-ok: no mirror path leaves the CLI's own default
        out="$(JIRA_PROJECT_KEY="$pk" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 30} "$node_bin" "$cli" release spec-check ${mirror:+--mirror "$mirror"} "$@" 2>/dev/null)" || rc=$?  # swallow-ok: a failed read prints UNREAD below, never a clean answer
    fi
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then echo "UNREAD spec-check exited $rc"; return 1; fi
    for k in "$@"; do
        grep -qE "^(SPEC ok|SPEC-STALE|NO-SPEC|SPEC-NEEDS-OPERATOR|SPEC-SIGNER-UNKNOWN) $k( |\$)" <<< "$out" \
            || { echo "UNREAD spec-check printed no line for $k"; return 1; }
    done
    printf '%s\n' "$out" | sed -n 's/^NO-SPEC \([A-Z][A-Z0-9]*-[0-9][0-9]*\)\( .*\)\{0,1\}$/\1/p'
}

_c119_report() {
    local id="$1" what="$2" pairs="$3" remedy="$4" n list
    n="$(printf '%s\n' "$pairs" | grep -c .)"
    list="$(printf '%s\n' "$pairs" | head -20 | awk -F'\t' '{ printf "%s%s (%s)", (NR > 1 ? "; " : ""), $1, $2 }')"
    [ "$n" -le 20 ] || list="$list; +$((n - 20)) more"
    emit WARN "$id" "$n $what: $list" "$remedy"
}

check_c119_unsigned_ready() {
    local root buckets="" b rows="" out rc pairs="" nokey=0 unread=0 line stem k any=0 f sl="$SELF_DIR/handover/chief-kit/sign-launch.sh"
    if [ -n "${HIMMEL_BUCKET_DIR:-}" ]; then
        buckets="$HIMMEL_BUCKET_DIR"
    else
        load_dotenv --root "$REPO_ROOT" HANDOVER_DIR >/dev/null 2>&1 || true
        root="$(doctor_handover_root 2>/dev/null)" || root=""
        [ -z "$root" ] || buckets="$(ls -d "$root"/*/himmel 2>/dev/null)"  # swallow-ok: no bucket reads as nothing to judge
    fi
    if [ -z "$buckets" ]; then
        emit INFO C119-unsigned-ready "no handover bucket resolved -- READY-TO-SIGN bullets not checked"
        return 0
    fi
    while IFS= read -r b; do
        [ -d "$b" ] || continue
        for f in "$b"/*.md; do
            case "${f##*/}" in *-chief.md | *.triage.md) continue ;; esac
            ! grep -qs 'READY-TO-SIGN' "$f" || any=1
        done
        out="$(bash "$sl" list --bucket "$b" 2>&1)"; rc=$?
        if [ "$rc" -ne 0 ]; then
            emit INFO C119-unsigned-ready "READY-TO-SIGN bullets found but not judged: ${out#*UNREAD }"
            return 0
        fi
        [ -z "$out" ] || rows="$rows$out"$'\n'
    done <<< "$buckets"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            NOKEY\ *) nokey=$((nokey + 1)) ;;
            UNREAD\ *) unread=$((unread + 1)) ;;
            CONFLICT\ *)
                k="${line#* }"; stem="${k#* }"; stem="${stem%% *}"; stem="${stem##*/}"; stem="${stem%.md}"
                pairs="$pairs${k%% *}"$'\t'"its documents disagree ($stem and another)"$'\n' ;;
            STALE\ *) pairs="$pairs${line#STALE }"$'\t'"its sign record is stale"$'\n' ;;
            REVIEW\ * | NOFILES\ *)
                k="${line#* }"; stem="${k#* }"; stem="${stem##*/}"; stem="${stem%.md}"
                pairs="$pairs${k%% *}"$'\t'"$stem"$'\n' ;;
            MULTI\ *)
                k="${line#* }"; stem="${k#* }"; stem="${stem##*/}"; stem="${stem%.md}"
                for k in $(printf '%s' "${k%% *}" | tr ',' ' '); do pairs="$pairs$k"$'\t'"$stem"$'\n'; done ;;
            *)
                k="${line%%$'\t'*}"; stem="${line#*$'\t'}"; stem="${stem%%$'\t'*}"; stem="${stem##*/}"; stem="${stem%.md}"
                pairs="$pairs$k"$'\t'"$stem"$'\n' ;;
        esac
    done <<< "$rows"
    pairs="$(printf '%s' "$pairs" | LC_ALL=C sort -u)"
    [ "$nokey" -eq 0 ] || emit INFO C119-unsigned-ready "$nokey READY-TO-SIGN bullet(s) name no valid ticket key (in a keys= field or the document name) -- not judged"
    [ "$unread" -eq 0 ] || emit INFO C119-unsigned-ready "$unread worker document(s) could not be read -- not judged"
    if [ -z "$pairs" ]; then
        [ "$nokey" -gt 0 ] || [ "$unread" -gt 0 ] && return 0
        if [ "$any" = 1 ]; then
            emit OK C119-unsigned-ready "every design marked READY-TO-SIGN has a sign record"
        else
            emit OK C119-unsigned-ready "no worker document holds a READY-TO-SIGN bullet"
        fi
        return 0
    fi
    _c119_report C119-unsigned-ready "design(s) marked READY-TO-SIGN have no sign record (spec-check NO-SPEC)" "$pairs" \
        "run bash scripts/handover/chief-kit/sign-launch.sh launch --chief <doc> --manifest <file>; bash scripts/himmel-doctor.sh --only C119 lists them again"
}

check_c120_build_unsigned() {
    local mirror f labels cat key pairs="" allkeys res rc nospec="" k
    mirror="$(. "$SELF_DIR/lib/jira-project.sh" 2>/dev/null && jira_mirror_dir 2>/dev/null)" || mirror=""  # swallow-ok: no mirror path reads as no mirror below
    if [ -z "$mirror" ] || [ ! -d "$mirror" ] || ! compgen -G "$mirror/*.md" >/dev/null; then
        emit INFO C120-build-unsigned "no Jira mirror to read phase:build tickets from -- not judged" \
            "build the mirror (docs/internals/jira-plugin.md), then re-run"
        return 0
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        labels="$(sed -n '2,/^---[[:space:]]*$/p' "$f" | sed -n 's/^labels:[[:space:]]*//p' | head -n 1)"
        cat="$(sed -n '2,/^---[[:space:]]*$/p' "$f" | sed -n 's/^statusCategory:[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -n 1)"
        case "$labels" in *'"phase:build"'*'"core"'* | *'"core"'*'"phase:build"'*) ;; *) continue ;; esac
        [ "$cat" != Done ] || continue
        key="$(sed -n '2,/^---[[:space:]]*$/p' "$f" | sed -n 's/^key:[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -n 1)"
        [[ $key =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || continue
        pairs="$pairs$key"$'\n'
    done < <(grep -rlE --include='*.md' '^labels: \[.*"phase:build"' "$mirror" 2>/dev/null)  # swallow-ok: no match reads as no build ticket
    pairs="$(printf '%s' "$pairs" | LC_ALL=C sort -u)"
    if [ -z "$pairs" ]; then
        emit OK C120-build-unsigned "no open core ticket is in phase:build"
        return 0
    fi
    allkeys="$(printf '%s\n' "$pairs" | tr '\n' ' ')"
    # shellcheck disable=SC2086  # the keys are validated words
    res="$(_c119_no_spec $allkeys)"; rc=$?
    if [ "$rc" -ne 0 ]; then
        emit INFO C120-build-unsigned "core phase:build tickets found but not judged: ${res#UNREAD }"
        return 0
    fi
    while IFS= read -r k; do
        [ -n "$k" ] || continue
        nospec="$nospec$k"$'\t'"phase:build, core"$'\n'
    done <<< "$res"
    nospec="${nospec%$'\n'}"
    if [ -z "$nospec" ]; then
        emit OK C120-build-unsigned "every open core ticket in phase:build has a sign record"
        return 0
    fi
    _c119_report C120-build-unsigned "core ticket(s) in phase:build have no sign record (spec-check NO-SPEC), so the build may rest on a claim nobody signed" "$nospec" \
        "read each ticket's sign claim, then get the design signed (SIGN-REQUEST to the live signing chief, else the main chief) or move the ticket back to phase:design"
}

check_c121_reviewer_effort() {
    command -v jq >/dev/null 2>&1 || { emit INFO C121-reviewer-effort "jq not on PATH -- reviewer effort not checked"; return 0; }
    local reg ledger common rows slug model effort last seen bad="" good=""
    if [ -n "${HIMMEL_DOCTOR_CRITICS_JSON:-}" ]; then
        reg="$(cat "$HIMMEL_DOCTOR_CRITICS_JSON" 2>/dev/null)" || reg=""  # read-sink-ok: operator-set override of the registry path; the file is only parsed by jq and never executed
    else
        reg="$( . "$SELF_DIR/lib/critics-config.sh" 2>/dev/null && critics_config_resolve "$REPO_ROOT/scripts/cr" 2>/dev/null )" || reg=""
        [ -n "$reg" ] || reg="$(cat "$REPO_ROOT/scripts/cr/critics.json" 2>/dev/null)" || reg=""
    fi
    rows="$(printf '%s' "$reg" | jq -r '.panel[]? | select(type == "object" and ((.drop // false) | not) and ((.provider // "") | test("^(github-app|claude|api$|subscription$)") | not)) | [(.slug // "-"), (.model | if type == "string" and . != "" then . else "-" end), (if has("effort") then (.effort | if type == "string" then . else "?" end) else "-" end)] | @tsv' 2>/dev/null)" || rows=""
    if [ -z "$rows" ]; then
        emit INFO C121-reviewer-effort "no dispatched reviewer row could be read from the registry -- reviewer effort not checked"
        return 0
    fi
    ledger="${HIMMEL_DOCTOR_CR_LEDGER:-}"
    if [ -z "$ledger" ]; then
        common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
        [ -z "$common" ] || ledger="$common/cr-critic-scores.jsonl"
    fi
    while IFS=$'\t' read -r slug model effort; do
        [ -n "$slug" ] || continue
        if [ "$model" = "-" ]; then
            bad="${bad:+$bad; }reviewer row '$slug' names no model in the registry"
            continue
        fi
        case "$effort" in
            none|minimal|low|medium|high|xhigh|max|ultra) ;;
            *) bad="${bad:+$bad; }reviewer row '$slug' has no effort level in the registry (found '${effort/#-/nothing}')"; continue ;;
        esac
        last=""
        seen=""
        if [ -n "$ledger" ] && [ -f "$ledger" ]; then
            seen="$(jq -Rrn --arg s "$slug" '[inputs | fromjson? | select(type == "object" and .kind == "score" and .model == $s) | (if has("effort") then (.effort | tostring | if test("^[a-z]+$") then . else "?" end) else "-" end)] | if length == 0 then "" else .[-1] + (if any(. as $e | ["none","minimal","low","medium","high","xhigh","max","ultra"] | index($e)) then " earlier" else "" end) end' "$ledger" 2>/dev/null)" || seen="!"
            last="${seen%% *}"
        fi
        if [ "$seen" = "!" ]; then
            bad="${bad:+$bad; }reviewer row '$slug': the score ledger exists but could not be read, so its last run was not checked"
        elif [ -z "$last" ]; then
            good="${good:+$good, }$slug $effort (no run has recorded an effort yet)"
        elif [ "$seen" = "- earlier" ]; then
            bad="${bad:+$bad; }reviewer row '$slug' says effort $effort but its last recorded run recorded none, though an earlier run did"
        elif [ "$last" = "-" ]; then
            good="${good:+$good, }$slug $effort (its last run recorded no effort)"
        elif [ "$last" != "$effort" ]; then
            bad="${bad:+$bad; }reviewer row '$slug' says effort $effort but its last recorded run used $last"
        else
            good="${good:+$good, }$slug $effort (last run matches)"
        fi
    done <<EOF
$rows
EOF
    if [ -n "$bad" ]; then
        emit WARN C121-reviewer-effort "$bad" \
            "name the model and the effort in the row (scripts/cr/critics.json or the critics.local.json overlay); where the last run differs from the row, re-run the panel and read the new score row, and if it still differs a launch path is not passing the row's effort"
        return 0
    fi
    emit OK C121-reviewer-effort "every dispatched reviewer row names an effort: $good"
}

check_c122_user_scope() {
    command -v node >/dev/null 2>&1 || { emit INFO C122-user-scope "node not on PATH -- user scope not checked"; return 0; }
    local filter="$REPO_ROOT/scripts/lib/user-scope-filter.cjs" home_r="${HOME:-}" bad="" out kind item where dir n=0
    [ -f "$filter" ] && [ -f "$REPO_ROOT/scripts/lib/approved-user-scope.json" ] || { emit INFO C122-user-scope "approved user-scope list not in this checkout -- user scope not checked"; return 0; }
    for dir in "$CLAUDE_DIR_R" "$home_r/.claude-codex" "$home_r/.claude-openrouter" "$home_r/.claude-deepseek" "$home_r/.claude-graphify"; do
        [ -f "$dir/settings.json" ] || [ "$dir" = "$CLAUDE_DIR_R" ] || continue
        if [ "$dir" = "$CLAUDE_DIR_R" ]; then
            out="$(node "$filter" check "$dir/settings.json" "$REPO_ROOT" --skills "$dir/skills" 2>&1)" || { emit WARN C122-user-scope "$dir/settings.json could not be read: ${out%%$'\n'*}" "repair or remove the file"; return 0; }
        else
            local skills=()
            [ "$dir" = "$home_r/.claude-graphify" ] || skills=(--skills "$dir/skills")
            out="$(node "$filter" check "$dir/settings.json" "$REPO_ROOT" --no-hooks ${skills[@]+"${skills[@]}"} 2>&1)" || { emit WARN C122-user-scope "$dir/settings.json could not be read: ${out%%$'\n'*}" "re-run the lane launcher to reseed the profile"; return 0; }
        fi
        where="${dir/#$home_r/\~}"
        while IFS=$'\t' read -r kind item; do
            [ -n "$kind" ] || continue
            n=$((n + 1))
            [ "$n" -gt 6 ] || bad="${bad:+$bad; }$where $kind '$item'"
        done <<EOF
$out
EOF
    done
    if [ "$n" -gt 0 ]; then
        [ "$n" -le 6 ] || bad="$bad; and $((n - 6)) more"
        emit WARN C122-user-scope "$n user-scope item(s) are not on scripts/lib/approved-user-scope.json: $bad" \
            "run bash $REPO_ROOT/scripts/setup/remove-user-scope-wide-rules.sh (it backs up first) for the wide rules decision 1912 removed; remove any other item from that settings.json or skills dir (a lane profile heals on the next launch of its launcher), or add it to scripts/lib/approved-user-scope.json in a PR if it is meant to stay"
        return 0
    fi
    emit OK C122-user-scope "user-scope hooks, allow rules, env and skills are all on scripts/lib/approved-user-scope.json"
}

_c123_rules_scan() (
    local lib="$REPO_ROOT/scripts/lib" tpl="$REPO_ROOT/docs/setup/user-scope-claude-md-template.md" f ledger rc=0 file out state
    local default_texts="add4c97c3709ed9f7f8d87b5c7cfd7c98a54c0b2f2259e1c602463d5eeb41619 df2b2294f5f52bdaf322b57e495b338d7e0349d29779824c976498c42d5f5b45"
    command -v jq >/dev/null 2>&1 || { printf 'jq'; exit 1; }
    for f in "$lib/canon-path.sh" "$lib/provenance.sh" "$lib/user-claude-md.sh" "$lib/unwire-user-claude-md.sh" "$REPO_ROOT/scripts/t3/harness-setup.sh" "$tpl"; do
        [ -f "$f" ] || { printf '%s' "${f#"$REPO_ROOT/"}"; exit 1; }
    done
    # shellcheck source=scripts/lib/provenance.sh
    . "$lib/provenance.sh" || { printf 'scripts/lib/provenance.sh'; exit 1; }
    # shellcheck source=scripts/lib/user-claude-md.sh
    . "$lib/user-claude-md.sh" || { printf 'scripts/lib/user-claude-md.sh'; exit 1; }
    # shellcheck source=scripts/t3/harness-setup.sh
    . "$REPO_ROOT/scripts/t3/harness-setup.sh" || { printf 'scripts/t3/harness-setup.sh'; exit 1; }
    ledger="$(prov_ledger_path)" || ledger=""
    if [ -z "$ledger" ]; then
        printf 'choice\tunread\n'
    elif [ ! -e "$ledger" ]; then
        printf 'choice\tnone\n'
    elif [ ! -f "$ledger" ] || [ ! -r "$ledger" ]; then
        printf 'choice\tunread\n'
    else
        jq -R -s -e --arg defaults "$default_texts" '
            [split("\n")[] | fromjson? | objects] as $rows
            | if ($rows | length) == 0 then error("no rows") else . end
            | ([$rows | to_entries[] | select(.value.op == "uninstall-begin") | .key] | max // -1) as $cut
            | any($rows[$cut + 1:][]; .op == "insert" and .kind == "block" and .unit == "himmel-working-principles"
                and ((.post.sha // "") as $sha | $sha != "" and ($defaults | contains($sha) | not)))
        ' "$ledger" >/dev/null 2>&1 || rc=$?
        case "$rc" in
            0) printf 'choice\tchosen\n' ;;
            1) printf 'choice\tnone\n' ;;
            *) printf 'choice\tunread\n' ;;
        esac
    fi
    export DRY_RUN=1
    for file in .claude/CLAUDE.md .codex/AGENTS.md .gemini/GEMINI.md; do
        rc=0
        case "$file" in
            .gemini/*) out="$(wire_user_gemini_md "$tpl" 2>&1)" || rc=$? ;;
            *)
                f="${file%%/*}"
                harness_setup "${f#.}" || continue
                out="$(wire_user_claude_md "$tpl" "$HOME/$file" 2>&1)" || rc=$? ;;
        esac
        [ "$rc" -eq 0 ] || out="unread"
        case "$out" in
            "") continue ;;
            unread) state=unread ;;
            "DRY: "*) state=lacks ;;
            *"block already present"*) state=has ;;
            *"kept the existing block"*) state=changed ;;
            *"stated by hand"*) state=hand ;;
            *"regular file"*) state=linked ;;
            *"kept read-only"*) state=locked ;;
            *"block already exists in"*) state=elsewhere ;;
            *) state=unclear ;;
        esac
        printf '%s\t%s\n' "$state" "$file"
    done
)

_c123_rules() {
    local scan state file choice="" lacks="" has="" note="" unsure="" add="" tpl="docs/setup/user-scope-claude-md-template.md"
    if ! scan="$(_c123_rules_scan 2>/dev/null)"; then
        emit INFO C123-harness-sources "rules: not checked, because ${scan:-a part of this check} is missing or could not be loaded"
        return 0
    fi
    while IFS=$'\t' read -r state file; do
        [ "$state" = choice ] || file='~'"/$file"
        case "$state" in
            choice) choice="$file" ;;
            lacks)
                lacks="${lacks:+$lacks, }$file"
                case "$file" in
                    *GEMINI.md) add="$add && wire_user_gemini_md $tpl" ;;
                    *) add="$add && wire_user_claude_md $tpl $file" ;;
                esac ;;
            has) has="${has:+$has, }$file" ;;
            changed) has="${has:+$has, }$file"; note="${note:+$note; }the block in $file differs from the current text and is kept" ;;
            hand) unsure=1; note="${note:+$note; }$file states the principles by hand" ;;
            linked) unsure=1; note="${note:+$note; }$file is a link, sits in a linked folder or is not a regular file" ;;
            locked) unsure=1; note="${note:+$note; }$file is read-only and has no block" ;;
            elsewhere) note="${note:+$note; }the block is in ~/.gemini/AGENTS.md instead of $file" ;;
            unread) unsure=1; note="${note:+$note; }$file could not be read" ;;
            *) unsure=1; note="${note:+$note; }the block markers in $file are unclear" ;;
        esac
    done <<EOF
$scan
EOF
    if [ -n "$lacks" ] && [ "$choice" = chosen ]; then
        emit WARN C123-harness-sources "rules: the working-principles block was chosen on this computer but is missing from $lacks" \
            "cd $(printf %q "$REPO_ROOT") && DRY_RUN=0 bash -c '. scripts/lib/provenance.sh && . scripts/lib/user-claude-md.sh$add'   # adds only the block"
    elif [ -n "$lacks" ] && [ "$choice" = unread ]; then
        note="the install record could not be read, so it is unknown whether the block missing from $lacks was chosen${note:+; $note}"
    elif [ -n "$lacks" ]; then
        note="no install record says that the optional working-principles block was chosen; ${has:+it is in $has and }not in $lacks${note:+; $note}"
    elif [ -n "$has" ] && [ -n "$unsure" ]; then
        note="the working-principles block is in $has; $note"
    elif [ -n "$has" ]; then
        emit OK C123-harness-sources "rules: no set-up home lacks the working-principles block; it is in $has"
    elif [ -z "$note" ]; then
        note="no harness home is set up"
    fi
    [ -z "$note" ] || emit INFO C123-harness-sources "rules: $note"
}

check_c123_harness_sources() {
    _c123_rules
    local facts remedy_facts="Review the station facts and run bash scripts/station-facts.sh --install"
    if [ -f "$REPO_ROOT/scripts/lib/station-facts-block.sh" ]; then
        facts=$(bash "$REPO_ROOT/scripts/lib/station-facts-block.sh" --doctor 2>&1) ||
            remedy_facts="Repair the reported file first. Compare any edited block with its last known good copy."
        [ -z "$facts" ] || emit WARN C123-harness-sources "$facts" "$remedy_facts"
    fi
    local prog="${HIMMEL_DOCTOR_HARNESS_LINKS:-$REPO_ROOT/scripts/t3/harness-links.sh}"
    local out body err err_line="" rc=0 emitted_warn=0 line sev rest remedy
    if [ ! -f "$prog" ]; then
        emit INFO C123-harness-sources "check not run: $prog is missing"
        return 0
    fi
    out="$(
        {
            err="$(bash "$prog" --check 2>&1 1>&3)"
            rc=$?
            if [ "$rc" -ne 0 ]; then
                printf '\037%s' "${err%%$'\n'*}" >&3
            fi
            exit "$rc"
        } 3>&1
    )" || rc=$?
    body="$out"
    if [ "$rc" -ne 0 ]; then
        body="${out%%$'\037'*}"
        err_line="${out#*$'\037'}"
    fi
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 1 ]; then
        emit WARN C123-harness-sources "harness-links.sh --check exited rc=$rc: ${err_line:-no diagnostic emitted}" "run: bash $prog --check"
        return 0
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        sev="${line%% *}"
        rest="${line#* }"
        case "$sev" in
            OK) emit OK C123-harness-sources "$rest" ;;
            INFO) emit INFO C123-harness-sources "$rest" ;;
            WARN)
                emitted_warn=1
                case "$rest" in
                    *NEEDS-APPROVAL*) remedy="add approved skill names to scripts/lib/approved-user-scope.json in a PR, or remove unvetted skills from ~/.agents/skills" ;;
                    *"SPARE="*) remedy="keep ~/.agents/skills at or below the SPARE skill slot limit, then run bash scripts/himmel-update.sh --only harness_links" ;;
                    *dangling*|*"target missing"*|*"missing skills target"*) remedy="restore the missing skill target or remove the broken symlink (or run bash scripts/himmel-update.sh --only harness_links for registry-owned links)" ;;
                    *) remedy="bash scripts/himmel-update.sh --only harness_links (or /himmel-ops:himmel-update)" ;;
                esac
                emit WARN C123-harness-sources "$rest" "$remedy"
                ;;
            *)
                emitted_warn=1
                emit WARN C123-harness-sources "$line" "run: bash $prog --check"
                ;;
        esac
    done <<EOF
$body
EOF
    if [ "$rc" -eq 1 ] && [ "$emitted_warn" -eq 0 ]; then
        emit WARN C123-harness-sources "harness-links.sh --check exited rc=1: ${err_line:-no WARN row emitted}" "run: bash $prog --check"
    fi
}

doctor_wants() {
    [ -z "$ONLY" ] && return 0
    case "$ONLY" in *",$1,"*) return 0 ;; esac
    return 1
}
HEAVY_T="${HIMMEL_DOCTOR_HEAVY_TIMEOUT:-35}"
case "$HEAVY_T" in ''|*[!0-9]*) HEAVY_T=35 ;; esac
HEAVY_T=$((10#$HEAVY_T)); [ "$HEAVY_T" -gt 0 ] || HEAVY_T=35
HEAVY_DIR=""; HEAVY_JOBS=""; _TIMEOUT_BIN=""; HEAVY_INCOMPLETE=0
if [ -f "$REPO_ROOT/scripts/lib/timeout-bin.sh" ]; then
    # shellcheck source=lib/timeout-bin.sh
    # shellcheck disable=SC1091
    { . "$REPO_ROOT/scripts/lib/timeout-bin.sh"; } 2>/dev/null || _TIMEOUT_BIN=""
fi
trap 'rm -f "$BODY" "$KEYS"; [ -z "$HEAVY_DIR" ] || rm -rf "$HEAVY_DIR"' EXIT

run_check() { doctor_wants "$1" || return 0; "$2"; }

run_heavy() {
    local id="$1" fn="$2" label="$3" rows
    doctor_wants "$id" || return 0
    if [ -n "$ONLY" ] || [ "${HIMMEL_DOCTOR_PARALLEL:-1}" = 0 ] || [ -z "$_TIMEOUT_BIN" ] \
        || ! command -v jq >/dev/null 2>&1; then
        "$fn"; return
    fi
    if [ -z "$HEAVY_DIR" ]; then
        # shellcheck source=lib/prim.sh
        { . "$SELF_DIR/lib/prim.sh" && HEAVY_DIR="$(tmpdir)"; } || { HEAVY_DIR=""; "$fn"; return; }
    fi
    rows="$HEAVY_DIR/$id.rows"
    local -a budget=()
    case "$id" in C23|C42) budget=(env "UNLANDED_BUDGET_SECS=$((HEAVY_T * 2 / 3))") ;; esac
    ${budget[@]+"${budget[@]}"} "$_TIMEOUT_BIN" -k 2 "$HEAVY_T" bash "$SELF_DIR/$(basename "${BASH_SOURCE[0]:-$0}")" \
        --only "$id" --json --no-color --root "$REPO_ROOT" >"$rows" 2>/dev/null </dev/null &
    HEAVY_JOBS="$HEAVY_JOBS$!|$id|$label|$rows"$'\n'
}

heavy_join() {
    local pid id label rows rc row n
    while IFS='|' read -r pid id label rows; do
        [ -n "$pid" ] || continue
        wait "$pid"; rc=$?
        n=0
        while IFS= read -r row; do
            [ -n "$row" ] || continue
            n=$((n+1))
            case "$row" in *"not judged healthy: looked at "*|*"SWEEP-ERROR (sweep) partial"*) HEAVY_INCOMPLETE=1 ;; esac
            emit "$(jq -r '.sev' <<< "$row")" "$(jq -r '.id' <<< "$row")" "$(jq -r '.msg' <<< "$row")" "$(jq -r '.remedy' <<< "$row")"
        done < "$rows"
        if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
            HEAVY_INCOMPLETE=1; emit WARN "$label" "TIMEOUT: check $id hung past its ${HEAVY_T}s bound -- skipped, not judged healthy" \
                "bash scripts/himmel-doctor.sh --only $id   # run it alone; HIMMEL_DOCTOR_HEAVY_TIMEOUT=<secs> raises the bound"
        elif [ "$n" -eq 0 ] || [ "$rc" -gt 1 ]; then
            HEAVY_INCOMPLETE=1; emit INFO "$label" "check did not complete (child exit $rc, $n rows) -- not judged healthy" "bash scripts/himmel-doctor.sh --only $id   # run it alone"
        fi
    done <<EOF_JOBS
$HEAVY_JOBS
EOF_JOBS
}

# shellcheck source=lib/doctor-statechart-checks.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/doctor-statechart-checks.sh"
check_c147_statechart_renderer() { statechart_check_renderer; }
check_c148_codex_hook_trust() {
    local id=C148-codex-hook-trust node_bin out rc=0 kind a b c d e rows=0
    local fix="open codex in ${STATION_ROOT:-$REPO_ROOT} (the primary checkout), run /hooks, review and approve; then: bash scripts/himmel-doctor.sh --only C148"
    node_bin="$(resolve_node 2>/dev/null)" || { emit INFO "$id" "not checked: node not found" "install node, then re-run himmel-doctor"; return; }
    out="$(HIMMEL_CODEX_BIN="${DOCTOR_CODEX_BIN:-codex}" "$node_bin" "$REPO_ROOT/scripts/codex/hook-trust-probe.mjs" "$REPO_ROOT" 2>/dev/null)" || rc=$?
    case "$rc" in 0|3|10) ;; *) out="" ;; esac
    while IFS=$'\t' read -r kind a b c d e; do
        case "$kind" in
            off)
                if [ "$a" = project ]; then
                    emit FAIL "$id" "Codex skips project guard entry $c ($b, matcher $d): $e" "$fix"
                else
                    emit WARN "$id" "Codex skips himmel plugin entry $c ($b, matcher $d): $e" "$fix"
                fi ;;
            unchecked|note) emit INFO "$id" "not checked: $a" "fix that, then: bash scripts/himmel-doctor.sh --only C148" ;;
            trusted) [ "$rc" -eq 0 ] || continue; emit OK "$id" "Codex has all $a himmel hook entries approved" ;;
            *) continue ;;
        esac
        rows=$((rows+1))
    done <<< "$out"
    [ "$rows" -gt 0 ] || emit INFO "$id" "not checked: the hook approval probe gave no result (exit $rc)" "run: node scripts/codex/hook-trust-probe.mjs ."
}

check_c151_codex_qmd_signin() {
    local id=C151-codex-qmd-signin cfg="${CODEX_HOME:-${HOME:-}/.codex}/config.toml" keys have script file fix
    fix="bash $(printf '%q' "${STATION_ROOT:-$REPO_ROOT}/scripts/codex/install-himmel-codex.sh"), then restart Codex and whatever starts it (T3 Code)"
    # shellcheck source=scripts/lib/codex-qmd-signin.sh
    . "$SELF_DIR/lib/codex-qmd-signin.sh"
    keys="$(codex_qmd_keys "$cfg")"
    grep -qx url <<< "$keys" || { emit INFO "$id" "no qmd server entry in $cfg -- nothing to sign in to"; return 0; }
    have="$(codex_qmd_helper "$cfg")"
    if grep -qx bearer_token_env_var <<< "$keys"; then
        emit WARN "$id" "Codex can sign in to the qmd server only if the variable named in its entry reaches it, and a T3 Code started from the desktop does not pass it on" "$fix"
    elif [ -z "$have" ]; then
        if grep -qE '^((env_)?http_headers($|\.)|http_headers_helper$)' <<< "$keys"; then
            emit INFO "$id" "the qmd entry in $cfg signs in its own way -- not checked"
        else
            emit WARN "$id" "Codex cannot sign in to the qmd server: its entry in $cfg sends no sign-in" "$fix"
        fi
    else
        script="${have%%$'\n'*}"
        file="${have#"$script"}"; file="${file#$'\n'}"
        [ -n "$file" ] || file="$(codex_qmd_token_file_default)"
        if [ ! -f "$script" ]; then
            emit WARN "$id" "Codex cannot sign in to the qmd server: the headers script in its entry is gone ($script)" "$fix"
        elif codex_qmd_can_sign "$script" "$file"; then
            emit OK "$id" "Codex reads the qmd sign-in from $file when it connects"
        else
            emit WARN "$id" "Codex cannot sign in to the qmd server: no sign-in from $script with $file (token missing, its mode is not 600, or the script fails)" \
                "start a Claude Code session with the qmd plugin once, so that the qmd server writes the token file"
        fi
    fi
}

check_c152_tmp_reap_cadence() {
    local id=C152-tmp-reap script="$REPO_ROOT/scripts/luna/tmp-reap-cadence.sh" out rc=0 dead fix
    fix="bash $(printf '%q' "${STATION_ROOT:-$REPO_ROOT}/scripts/luna/tmp-reap-cadence.sh") arm"
    [ -f "$script" ] || { emit OK C152-tmp-reap "scripts/luna/tmp-reap-cadence.sh not found (skipped)"; return; }
    command -v "${TMP_REAP_CADENCE_CRONTAB:-crontab}" >/dev/null 2>&1 \
        || { emit INFO C152-tmp-reap "no crontab program -- the hourly temp clean-up is not checked"; return; }
    out="$(bash "$script" status 2>/dev/null)" || rc=$?
    case "$rc:$out" in
        "0:paused"*)
            emit WARN C152-tmp-reap "the hourly clean-up of the temp folder is commented out in the crontab, so it does not run (himmel-update leaves it that way)" "${fix% arm} disarm && $fix" ;;
        "0:not armed"*)
            emit WARN C152-tmp-reap "the hourly clean-up of the temp folder is not in the crontab (if you disarmed it on purpose, the next full himmel-update arms it again)" "$fix" ;;
        0:ARMED*)
            dead="$(_c24_dead_cron_paths | sed -n 's/^HIMMEL-TmpReap: //p' | sort -u | tr '\n' ' ')"
            if [ -n "$dead" ]; then
                emit WARN C152-tmp-reap "the hourly clean-up of the temp folder runs a file that no longer exists: ${dead% }" "$fix"
            elif "${TMP_REAP_CADENCE_CRONTAB:-crontab}" -l 2>/dev/null | grep '^[^#]*\\ .*# HIMMEL-TmpReap$' >/dev/null; then
                emit INFO "$id" "the hourly clean-up of the temp folder is in the crontab; a path in it holds a space, so whether its files exist is not checked" "crontab -l"
            else
                emit OK C152-tmp-reap "the hourly clean-up of the temp folder is in the crontab"
            fi ;;
        *) emit INFO "$id" "not checked: tmp-reap-cadence.sh status could not read the crontab (exit $rc)" "bash scripts/luna/tmp-reap-cadence.sh status" ;;
    esac
}

echo "himmel-doctor — $(uname -s 2>/dev/null || echo ?) — checkout: $REPO_ROOT"
echo
if ! doctor_wants C1; then :; elif [ "$DO_FIX" = 1 ]; then fix_c1_guardrail; else check_c1_guardrail; fi
run_check C3 check_c3
run_check C4 check_c4
run_check C5 check_c5
run_check C6 check_c6
run_heavy C7 check_c7 C7-shipped
run_check C8 check_c8
run_check C9 check_c9
run_check C12 check_c12
run_check C13 check_c13
run_check C14 check_c14
run_check C15 check_c15
run_check C16 check_c16
run_check C17 check_c17
run_check C19 check_c19
run_check C20 check_c20
run_heavy C23 check_c23 C23-unlanded
run_check C24 check_c24
run_check C25 check_c25
run_check C26 check_c26
run_check C27 check_c27
run_check C29 check_c29
run_check C30 check_c30
run_check C32 check_c32
run_check C33 check_c33_graph_stale
run_check C34 check_c34
run_check C35 check_c35
run_check C36 check_c36_stray_tmp_git
run_check C37 check_c37_vendored_skill_dupes
run_check C38 check_c38_uv
run_check C39 check_c39_gtimeout_darwin
run_heavy C40 check_c40_qmd_vec C40-qmd-vec
run_check C41 check_c41_mcp_argv_key
run_heavy C42 check_c42_sweep_health C42-sweep-health
run_check C43 check_c43_rtk_bare_hook
run_check C44 check_c44_skill_index
run_check C45 check_c45_qmd_daemon  # t13b-ok: doctor row that reads ps only, starts nothing
run_check C46 check_c46_plugin_enabled_missing
run_check C47 check_c47_runaway_procs  # t13b-ok: doctor row that reads ps only, kills nothing
run_check C48 check_c48_tmp_usage
run_check C49 check_c49_qmd_embed_model
run_check C56 check_c56_qmd_orphans
run_check C50 check_c50_qmd_fork_stamp
run_check C51 check_c51_firecrawl_parked
run_check C52 check_c52_graphify_ollama
run_check C53 check_c53_vm_mode
run_check C54 check_c54_hook_copy_reaper
run_check C55 check_c55_project_mode
run_check C57 check_c57_dotenv_allowlists
run_check C58 check_c58_mcp_sdk_v1
run_check C59 check_c59_codex_quota_cache
run_check C61 check_c61_codex_cli
run_check C62 check_c62_oxlint_runner
run_check C63 check_c63_claude_cli
run_check C64 check_c64_vm_runner
run_check C65 check_c65_git_gates
run_check C68 check_c68_konsole_dbus
run_check C69 check_c69_qmd_cli_key
run_check C70 check_c70_graph_semantic
run_heavy C71 check_c71_verdict_scratch C71-verdict-scratch
run_check C72 check_c72_design_mcp_auth
run_check C73 check_c73_bun_compiled
run_check C74 check_c74_config_split
run_check C75 check_c75_keyring
run_check C76 check_c76_duplicate_plugin_installs
run_check C77 check_c77_bridge_stale
run_check C78 check_c78_shfmt
run_check C79 check_c79_plugin_cache_drift
run_check C80 check_c80_status_drift
run_check C81 check_c81_hook_layers
run_check C82 check_c82_mcp_sources
run_check C83 check_c83_qmd_embed_backlog
run_check C84 check_c84_release_queue
run_check C86 check_c86_morning_report
run_check C88 check_c88_graph_api_optin
run_check C87 check_c87_stub_handover_state
run_check C89 check_c89_qmd_rerank
run_check C90 check_c90_effort_pin
run_check C91 check_c91_api_policy_refusals
run_check C92 check_c92_graph_key
run_check C93 check_c93_graph_role
run_check C94 check_c94_graph_config
run_heavy C95 check_c95_barrier_off C95-barrier-off
run_check C96 check_c96_jira_test_project
run_check C97 check_c97_codex_mcp_literal_key
run_check C98 check_c98_wrapped_window
run_check C99 check_c99_gemini_local
run_check C100 check_c100_fleet
run_check C101 check_c101_guard_refusals
run_check C102 check_c102_lane_grants
run_check C103 check_c103_bypass_launcher
run_check C104 check_c104_agy_profiles
run_check C105 check_c105_memory_truth
run_check C106 check_c106_untracked_agent_files
run_check C107 check_c107_codex_profiles
run_check C117 check_c117_telegram_old_keys
run_check C118 check_c118_sudo_chat
run_check C119 check_c119_unsigned_ready
run_check C120 check_c120_build_unsigned
run_check C121 check_c121_reviewer_effort
run_check C122 check_c122_user_scope
run_check C123 check_c123_harness_sources
run_check C124 check_c124_vm_orphan
run_check C126 check_c126_worktree_ceiling
run_check C127 check_c127_pin_check
run_check C128 check_c128_agent_faults
run_check C129 check_c129_state_health
run_check C130 check_c130_component_freshness
run_check C131 check_c131_state_ledger
run_heavy C132 check_c132_given_scopes C132-given-scopes
run_check C133 check_c133_user_residue
run_check C134 check_c134_luna_heartbeats
run_check C135 check_c135_luna_clip_relevance
run_check C136 check_c136_luna_enrichment_sla
run_check C137 check_c137_luna_qmd_freshness
run_check C138 check_c138_himmel_index_freshness
run_check C139 check_c139_memory_structure
run_check C140 check_c140_profile_e2e
run_heavy C141 check_c141_unlisted_t3_worktrees C141-unlisted-t3-worktrees
run_heavy C143 check_c143_agent_store_sizes C143-agent-store-sizes
run_check C144 check_c144_cgroup_thrash_and_semaphore
run_check C146 check_c146_cronie_compat
run_check C147 check_c147_statechart_renderer
run_check C148 check_c148_codex_hook_trust
run_check C149 check_c149_history_copy_schedule
run_check C150 check_c150_proofs_night
run_check C151 check_c151_codex_qmd_signin
run_check C152 check_c152_tmp_reap_cadence
run_check C153 statechart_check_models
heavy_join
echo
printf 'Summary: %s%d FAIL%s  %s%d WARN%s  %s%d INFO%s\n' "$C_RED" "$n_fail" "$C_0" "$C_YEL" "$n_warn" "$C_0" "$C_DIM" "$n_info" "$C_0"

if [ "$REPO_ROOT" = "$STATION_ROOT" ] && [ "${DOCTOR_OBSERVABILITY_SKIP:-0}" != 1 ] && [ "${DOCTOR_ORPHAN_SCAN_SKIP:-0}" != 1 ] && [ -z "$ONLY" ] && [ "$HEAVY_INCOMPLETE" = 0 ]; then
    # shellcheck source=doctor-counts.sh
    . "$SELF_DIR/doctor-counts.sh"
    doctor_state_publish "${HIMMEL_DOCTOR_STATE_DIR:-${HOME:-}/.himmel/state/doctor-cadence}" "$KEYS" "$n_fail" "$n_warn" || true
fi

if [ "$DO_FILE" = 1 ] && [ $((n_fail+n_warn+n_info)) -gt 0 ]; then
    echo; echo "Filing a consolidated GitHub issue:"; file_issue
elif [ $((n_fail+n_warn)) -gt 0 ] && [ "$DO_JSON" = 0 ] && [ -t 1 ]; then
    echo; printf 'File a consolidated GitHub issue? [y/N] '; read -r ans
    case "$ans" in y|Y|yes) file_issue ;; *) echo "  (skipped — re-run with --file-issue to file)";; esac
fi

[ "$n_fail" -eq 0 ]

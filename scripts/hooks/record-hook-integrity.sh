#!/usr/bin/env bash
# SessionStart hook. Pins every
# $CLAUDE_PROJECT_DIR-relative guard script (scripts/hooks/*.sh,
# scripts/guardrails/*.sh) to its git-committed blob hash at HEAD, keyed by
# this session's session_id, in a location outside every worker's
# Edit(<worktree>) grant ($HIMMEL_HOOK_INTEGRITY_DIR, default
# ~/.claude/himmel/hook-integrity).
#
# run-hook-with-bash.js's verifyProjectHookIntegrity() compares each script's
# ON-DISK content against this pin before running it — see that file's header
# comment for the full mechanism. This hook only needs to run BEFORE any tool
# call in the session, which SessionStart guarantees; it does not need to be
# fast relative to a PreToolUse hook, and it never blocks anything itself.
#
# SCHEMA v2: on top of the v1 {session_id, recorded_at, pins}
# shape, a resolvable record also carries:
#   anchor_ref — e.g. "refs/remotes/origin/main", the default branch's
#     remote-tracking ref, resolved ONCE via resolve_default_branch() below
#     (a deliberate inline copy of guardrails/lib.sh's default_branch(); see
#     that function's comment for why this hook must not source it).
#   anchor     — the commit anchor_ref pointed at when this was written.
#   git_dir    — the ABSOLUTE, canonicalized --git-common-dir. The JS
#     launcher runs `git --git-dir=<record.git_dir>` for its own checks, so a
#     rewritten worktree .git pointer file cannot redirect verification to a
#     decoy repo, and a pruned worktree still verifies.
# A record missing anchor_ref is LEGACY (the exact v1 shape) — kept as a
# single clean predicate for the launcher, and it is exactly what this hook
# always wrote before the record lock existed. See "ALL-OR-NOTHING v2" and "IDEMPOTENT
# MERGE" below for when each shape is written.
#
# One further OPTIONAL key, on either shape:
#   lock_unverified — true, and present at all, only when the record was
#     published WITHOUT the per-session lock because this hook could not vouch
#     for its lock lib (see "REFUSING TO SOURCE MUST NOT MEAN REFUSING TO
#     RECORD"). It marks a record that may be the product of an unserialized
#     read-merge-publish, and it is sticky once set. A healthy record does not
#     carry the key at all.
#
# HONEST RESIDUAL: the pin directory is an ordinary user-
# writable path, and a dispatched worker whose envelope grants unrestricted
# Bash (Bash(node *)/Bash(bash *), WORKER_BASH_ALLOW) runs as the SAME OS user
# this hook does — nothing at the filesystem level stops
# `bash -c 'echo ... > $out_dir/$session_id.json'` from forging a pin to match
# a tampered guard. block-worker-write-fence.sh's pin-dir write-fence class
# now denies that Bash/PowerShell shape for EVERY dispatched worker lane (GLM
# or native, keyed on the general HIMMEL_WORKER marker, not just GLM), closing
# the class of attack this comment used to warn was fully open. It remains a
# command-TEXT fence, not a filesystem permission boundary: an OS-user-level
# attacker (chmod the pin file writable first, a second process, a path built
# from characters/bytes never spelled out as the pin-dir string) is still out
# of scope — see that hook's own header for the full residual. The chmod/attrib
# read-only step below stays a cheap deterrent against ACCIDENTAL overwrite on
# top of that fence, not a substitute for it.
#
# Best-effort and ADVISORY like every SessionStart hook: every early exit below
# is `exit 0` with no pin file written (or left as-is, once a record already
# exists). run-hook-with-bash.js reads a missing pin file as "cannot verify"
# and fails OPEN — see its header for why that direction is the safe rollout
# default — but only for an exit BEFORE the done marker below, or one that
# did not end in a verified publish (marker `failed`/`started`);
# once this hook has marked itself `done`, a missing record denies. The lock (below) shares that posture: if it cannot
# be acquired, this hook exits 0 without touching the record — the JS
# launcher's own write path is the one side of this protocol that DENIES on a
# lock timeout, since it is advancing an existing pin mid-session rather than
# doing this hook's best-effort initial record.
#
# The ONE thing that fail-open posture must not be stretched to cover is
# failing to vouch for this hook's own lock lib. Exiting there would make a
# missing record — and so a session with hook verification switched off —
# something an attacker can cause on demand. That case drops the LOCK and keeps
# the RECORD; see "REFUSING TO SOURCE MUST NOT MEAN REFUSING TO RECORD".
set -uo pipefail

CLAUDE_PROJECT_DIR="${CLAUDE_PROJECT_DIR:-}"
[ -n "$CLAUDE_PROJECT_DIR" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

payload="$(cat)"
session_id="$(printf '%s' "$payload" | HOME=/dev/null jq -r '.session_id // empty' 2>/dev/null)"
[ -n "$session_id" ] || exit 0
case "$session_id" in
    *[!A-Za-z0-9_-]*) exit 0 ;;
esac

git -C "$CLAUDE_PROJECT_DIR" rev-parse --git-dir >/dev/null 2>&1 || exit 0

out_dir="${HIMMEL_HOOK_INTEGRITY_DIR:-$HOME/.claude/himmel/hook-integrity}"
mkdir -p "$out_dir" 2>/dev/null || exit 0

dest="$out_dir/$session_id.json"
marker="$out_dir/$session_id.recorder"
printf 'started\n' > "$marker" 2>/dev/null
# shellcheck disable=SC2317,SC2329  # reached only through the EXIT trap
mark_done() {
    local state=failed
    if HOME=/dev/null jq -e '(.pins | type) == "object"' "$dest" >/dev/null 2>&1; then
        state="done"
    fi
    printf '%s\n' "$state" > "$marker" 2>/dev/null
    return 0
}
trap mark_done EXIT

pins_at() {
  local rev="$1" dir
  for dir in scripts/hooks scripts/guardrails scripts/lib scripts/handover scripts/lanes/lib marketplace/plugins/himmel-ops/hooks marketplace/plugins/himmel-bus/lib scripts/harnesses scripts/himmelctl/lib; do
    git -C "$CLAUDE_PROJECT_DIR" ls-tree -r "$rev" -- "$dir" 2>/dev/null
  done | HOME=/dev/null jq -Rn '[inputs | select(if test("\\tscripts/(harnesses|himmelctl)/") then test("\\tscripts/(harnesses/([^/]+\\.json|registry\\.jq)|himmelctl/lib/(bypass-flags|config-keys)\\.json)$") else (test("\\tscripts/(guardrails/guards\\.json|lib/(policy\\.mjs|policy-home\\.cjs|flags\\.tsv))$") or test("\\.sh$") or test("\\tmarketplace/plugins/himmel-bus/lib/[^/]+\\.mjs$") or test("\\tscripts/hooks/lib/harness-tool-map\\.json$") or test("\\tscripts/(hooks|guardrails|lib|handover|lanes/lib)/.*\\.([cm]?js|py)$") or test("\\tscripts/lib/test-run-guard$") or test("\\tmarketplace/plugins/himmel-ops/hooks/[^/]+\\.mjs$")) end) | split("\t") | select(length >= 2)
                  | {key: (.[1:] | join("\t")), value: (.[0] | split(" ") | .[2] // "")}
                  | select(.key != "" and .value != "")] | from_entries'
}
pins_fresh="$(pins_at HEAD)"
HOME=/dev/null jq -e . >/dev/null 2>&1 <<<"$pins_fresh" || pins_fresh='{}'

resolve_default_branch() {
    local dir="$1" ref b has_main=0 has_master=0
    if ref=$(git -C "$dir" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null); then
        b="${ref#origin/}"
        [ -n "$b" ] && { printf '%s' "$b"; return 0; }
    fi
    if git -C "$dir" rev-parse --verify --quiet refs/heads/main   >/dev/null 2>&1; then has_main=1; fi
    if git -C "$dir" rev-parse --verify --quiet refs/heads/master >/dev/null 2>&1; then has_master=1; fi
    if [ "$has_main" = 1 ];   then printf 'main';   return 0; fi
    if [ "$has_master" = 1 ]; then printf 'master'; return 0; fi
    b=$(git -C "$dir" config init.defaultBranch 2>/dev/null)
    [ -n "$b" ] && { printf '%s' "$b"; return 0; }
    printf 'main'
}

v2_ok=1
anchor_ref=""
anchor=""
git_dir=""
default_branch_name="$(resolve_default_branch "$CLAUDE_PROJECT_DIR" 2>/dev/null)"
if [ -n "$default_branch_name" ]; then
    anchor_ref="refs/remotes/origin/$default_branch_name"
    anchor="$(git -C "$CLAUDE_PROJECT_DIR" rev-parse --verify --quiet "$anchor_ref" 2>/dev/null)"
fi
[ -n "$anchor" ] || v2_ok=0
if [ "$v2_ok" -eq 1 ]; then
    common_dir_raw="$(git -C "$CLAUDE_PROJECT_DIR" rev-parse --git-common-dir 2>/dev/null)"
    if [ -n "$common_dir_raw" ]; then
        git_dir="$(cd "$CLAUDE_PROJECT_DIR" 2>/dev/null && cd "$common_dir_raw" 2>/dev/null && pwd)"
    fi
    [ -n "$git_dir" ] || v2_ok=0
fi

hooks_dir="$(cd "$(dirname "$0")" && pwd)"
lock_lib="$hooks_dir/hook-integrity-lock.sh"
lock_lib_want=""
lock_lib_have=""
if [ -n "$anchor_ref" ]; then
    lock_lib_want="$(git -C "$CLAUDE_PROJECT_DIR" rev-parse --verify --quiet \
        "$anchor_ref:scripts/hooks/hook-integrity-lock.sh" 2>/dev/null)"
fi
if [ -f "$lock_lib" ]; then
    lock_lib_have="$(git -C "$CLAUDE_PROJECT_DIR" hash-object \
        --no-filters -- "$lock_lib" 2>/dev/null)"
fi
lock_verified=0
if [ -n "$lock_lib_want" ] && [ "$lock_lib_want" = "$lock_lib_have" ]; then
    lock_verified=1
fi

lock_held=0
tmp=""
pf_file=""
pa_file=""

# shellcheck disable=SC2317,SC2329
cleanup() {
    [ -n "$tmp" ] && rm -f "$tmp"
    [ -n "$pf_file" ] && rm -f "$pf_file"
    [ -n "$pa_file" ] && rm -f "$pa_file"
    [ "$lock_held" -eq 1 ] && hil_lock_release "$dest"
    mark_done
}
trap cleanup EXIT

if [ "$lock_verified" -eq 1 ]; then
    # shellcheck source=/dev/null
    . "$lock_lib" || exit 0
    hil_lock_acquire "$dest" || { trap - EXIT; exit 0; }
    lock_held=1
fi

existing_json=""
if [ -e "$dest" ]; then
    existing_json="$(HOME=/dev/null jq -e '.' "$dest" 2>/dev/null)" || existing_json=""
fi
existing_shape="none"
if [ -n "$existing_json" ]; then
    existing_anchor_ref_probe="$(printf '%s' "$existing_json" | HOME=/dev/null jq -r '.anchor_ref // empty' 2>/dev/null)"
    if [ -n "$existing_anchor_ref_probe" ]; then
        existing_shape="v2"
    else
        existing_shape="legacy"
    fi
fi

recorded_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

if [ "$lock_verified" -eq 1 ]; then lock_unverified_json=false; else lock_unverified_json=true; fi

pf_file="$(mktemp "$out_dir/.pins.XXXXXX" 2>/dev/null)" || exit 0 # swallow-ok: a failed mktemp exits before publish
printf '%s\n' "$pins_fresh" > "$pf_file" 2>/dev/null || exit 0

if [ "$existing_shape" = "v2" ]; then
    existing_anchor_ref="$(printf '%s' "$existing_json" | HOME=/dev/null jq -r '.anchor_ref')"
    existing_anchor="$(printf '%s' "$existing_json" | HOME=/dev/null jq -r '.anchor // empty')"
    existing_git_dir="$(printf '%s' "$existing_json" | HOME=/dev/null jq -r '.git_dir // empty')"

    chosen_anchor="$existing_anchor"
    if [ -n "$existing_git_dir" ]; then
        candidate_anchor="$(git -C "$CLAUDE_PROJECT_DIR" rev-parse --verify --quiet "$existing_anchor_ref" 2>/dev/null)"
        if [ -n "$candidate_anchor" ] && [ "$candidate_anchor" != "$existing_anchor" ]; then
            if git --git-dir="$existing_git_dir" merge-base --is-ancestor "$existing_anchor" "$candidate_anchor" 2>/dev/null; then
                chosen_anchor="$candidate_anchor"
            fi
        fi
    fi

    pins_anchor="$(pins_at "$chosen_anchor")"
    HOME=/dev/null jq -e . >/dev/null 2>&1 <<<"$pins_anchor" || pins_anchor='{}'

    pa_file="$(mktemp "$out_dir/.pins.XXXXXX" 2>/dev/null)" || exit 0 # swallow-ok: a failed mktemp exits before publish
    printf '%s\n' "$pins_anchor" > "$pa_file" 2>/dev/null || exit 0

    record="$(printf '%s' "$existing_json" | HOME=/dev/null jq -c \
        --arg sid "$session_id" \
        --arg ts "$recorded_at" \
        --arg anchor "$chosen_anchor" \
        --slurpfile pf "$pf_file" \
        --slurpfile pa "$pa_file" \
        --argjson lu "$lock_unverified_json" \
        'if ($pf | length) != 1 or ($pf[0] | type) != "object" or ($pa | length) != 1 or ($pa[0] | type) != "object"
         then error("invalid pin map") else . end
         | .session_id = $sid
         | .recorded_at = $ts
         | .anchor = $anchor
         | .pins = ((.pins // {}) as $old
                    | ($pf[0] | with_entries(select(.key as $k | ($old | has($k)) or $pa[0][$k] == .value))) * $old)
         | (if ($lu or (.lock_unverified == true))
            then .lock_unverified = true else . end)')"
else
    if [ "$v2_ok" -eq 1 ]; then
        start_branch="$(git -C "$CLAUDE_PROJECT_DIR" symbolic-ref --quiet HEAD 2>/dev/null)" # swallow-ok: a detached HEAD has no start branch and writes no field
        case "$start_branch" in
            refs/heads/*) start_branch="${start_branch#refs/heads/}" ;;
            *) start_branch="" ;;
        esac
        git check-ref-format --branch "$start_branch" >/dev/null 2>&1 || start_branch=""
        record="$(HOME=/dev/null jq -nc \
            --arg sid "$session_id" \
            --arg ts "$recorded_at" \
            --arg anchor_ref "$anchor_ref" \
            --arg anchor "$anchor" \
            --arg git_dir "$git_dir" \
            --arg sb "$start_branch" \
            --slurpfile pins "$pf_file" \
            --argjson lu "$lock_unverified_json" \
            'if ($pins | length) != 1 or ($pins[0] | type) != "object" then error("invalid pin map") else . end
             | {session_id: $sid, recorded_at: $ts, anchor_ref: $anchor_ref, anchor: $anchor, git_dir: $git_dir, pins: $pins[0]}
                + (if $sb == "" then {} else {start_branch: $sb} end)
                + (if $lu then {lock_unverified: true} else {} end)')"
    else
        record="$(HOME=/dev/null jq -nc \
            --arg sid "$session_id" \
            --arg ts "$recorded_at" \
            --slurpfile pins "$pf_file" \
            --argjson lu "$lock_unverified_json" \
            'if ($pins | length) != 1 or ($pins[0] | type) != "object" then error("invalid pin map") else . end
             | {session_id: $sid, recorded_at: $ts, pins: $pins[0]}
                + (if $lu then {lock_unverified: true} else {} end)')"
    fi
fi

printf '%s' "$record" | HOME=/dev/null jq -e 'type == "object" and (.pins | type) == "object"' >/dev/null 2>&1 || exit 0

tmp="$(mktemp "$out_dir/.hook-integrity.XXXXXX" 2>/dev/null)" || exit 0

printf '%s\n' "$record" > "$tmp" 2>/dev/null || exit 0

HOME=/dev/null jq -e 'type == "object" and (.pins | type) == "object"' "$tmp" >/dev/null 2>&1 || exit 0

if [ -e "$dest" ]; then
    chmod 600 "$dest" 2>/dev/null || true
fi
# prim-ok: the pin writer publishes a jq-validated same-directory temp after a chmod-before-rename, and must not depend on sourcing prim.sh
mv -f "$tmp" "$dest" 2>/dev/null || exit 0
chmod 400 "$dest" 2>/dev/null || true

HOME=/dev/null jq -e 'type == "object" and (.pins | type) == "object"' "$dest" >/dev/null 2>&1 || exit 0
exit 0

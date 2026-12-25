#!/usr/bin/env bash
# auto-action.sh <op> <arg> <time>. Privileged remote auto-action executor (B2): the trusted bridge invokes it directly after parsing a structured `/arm` command; the spawned claude agent is never in the trust path.
# Resolves a ticket|path to a resume handover and wakes the chief's T3 thread onto it with t3-send.sh, at once (a clock time is refused). Exit: 0 sent, 1 bad input, 2 unknown op, 3 no handover or path outside handover_root, 4 ambiguous, 5 already sent, 6 wake failed.
# merge-public is a separate flow that relays merge-public-on-green.sh's own exit code (0 merged / 1 bad usage / 10-19 refusals). Seams: AUTO_ACTION_SEND_CMD, AUTO_ACTION_THREAD_CMD, AUTO_ACTION_MERGE_PUBLIC_CMD.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || exit 6

OP="${1:-}"; ARG="${2:-}"; TIME="${3:-}"
if [ -z "$OP" ] || [ -z "$ARG" ] || [ -z "$TIME" ]; then
    echo "ERR auto-action: usage: auto-action.sh <op> <arg> <time>" >&2
    exit 1
fi

case "$OP" in
    arm-resume|merge-public|launch-bypass-worker|cr-grant-delta) ;;
    station-status|revert-main|repin-hooks|launch-worker|cr-reset|close-wrapped|relaunch-chief|restart-bridge|allow-rule)
        TELEGRAM_BOT_TOKEN="" TELEGRAM_OWN_POLLER="" bash "$SCRIPT_DIR/break-glass.sh" "$OP" "$ARG" "$TIME"
        exit $?
        ;;
    *) echo "ERR auto-action: unknown op: $OP" >&2; exit 2 ;;
esac

if [ "$OP" = "merge-public" ]; then
    PR="$ARG"; SHA="$TIME"
    case "$PR" in
        ''|*[!0-9]*) echo "ERR auto-action: bad PR number: '$PR'" >&2; exit 1 ;;
    esac
    case "$SHA" in
        *[!0-9a-f]*) echo "ERR auto-action: bad SHA (non-hex or multi-line): '$SHA'" >&2; exit 1 ;;
    esac
    if [ "${#SHA}" -lt 12 ] || [ "${#SHA}" -gt 40 ]; then
        echo "ERR auto-action: bad SHA (expected 12-40 lowercase hex chars): '$SHA'" >&2
        exit 1
    fi
    MERGE_CMD="${AUTO_ACTION_MERGE_PUBLIC_CMD:-bash $SCRIPT_DIR/../merge-public-on-green.sh}"
    # shellcheck disable=SC2086
    out=$(TELEGRAM_BOT_TOKEN="" TELEGRAM_OWN_POLLER="" $MERGE_CMD "$PR" "$SHA" 2>&1)
    rc=$?
    printf '%s\n' "$out"
    exit "$rc"
fi

if [ "$OP" = "launch-bypass-worker" ]; then
    echo "ERR auto-action: Telegram hook-bypass launch refused; start hook workers at the station" >&2
    exit 19
fi

if [ "$OP" = "cr-grant-delta" ]; then
    case "$ARG" in ''|*[!0-9]*) echo "ERR auto-action: bad PR number" >&2; exit 1 ;; esac
    case "$TIME" in ''|*[!0-9a-f]*) echo "ERR auto-action: bad reviewed SHA" >&2; exit 1 ;; esac
    [ "${#TIME}" -eq 40 ] || { echo "ERR auto-action: full reviewed SHA required" >&2; exit 1; }
    if [ -n "${CLAUDECODE:-}" ]; then
        echo "ERR auto-action: agent session cannot authorize cr-grant-delta" >&2
        exit 19
    fi
    PR_JSON=$(gh pr view "$ARG" --json headRefOid,headRefName,isCrossRepository 2>/dev/null) || exit 13
    PR_HEAD=$(printf '%s' "$PR_JSON" | jq -er '.headRefOid | select(type == "string")') || exit 13
    BRANCH=$(printf '%s' "$PR_JSON" | jq -er '.headRefName | select(type == "string")') || exit 13
    [ "$(printf '%s' "$PR_JSON" | jq -r '.isCrossRepository')" = "false" ] || exit 13
    git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || exit 1
    case "$PR_HEAD" in ''|*[!0-9a-f]*) exit 13 ;; esac
    [ "${#PR_HEAD}" -eq 40 ] || exit 13
    if [ "$TIME" = "$PR_HEAD" ]; then
        LOCAL_TIP=$(git rev-parse --verify -q "refs/heads/$BRANCH^{commit}" 2>/dev/null) || LOCAL_TIP=""
        if [ -z "$LOCAL_TIP" ] || [ "$LOCAL_TIP" = "$TIME" ] || ! git merge-base --is-ancestor "$TIME" "$LOCAL_TIP" 2>/dev/null; then
            echo "ERR auto-action: reviewed SHA is the PR head and no unpushed local tip of $BRANCH descends from it" >&2
            exit 15
        fi
    elif ! git merge-base --is-ancestor "$TIME" "$PR_HEAD" 2>/dev/null; then
        echo "ERR auto-action: reviewed SHA is not a prior ancestor of the PR head" >&2
        exit 15
    fi
    COMMON=$(git rev-parse --path-format=absolute --git-common-dir) || exit 3
    COMMON=$(canon_path "$COMMON") || exit 3
    STATE="$COMMON/cr-review-rounds/$BRANCH"
    LOCK_LIB="$SCRIPT_DIR/../lib/shared-branch-lock.sh"
    SHARED_BRANCH_LOCK_NS=himmel-cr-review-round SHARED_BRANCH_LOCK_HOLDER_PID=$$ \
        bash "$LOCK_LIB" acquire-wait . "$BRANCH" telegram-cr-grant 10 300 >&2 || exit 6
    LOCK_OWNER=$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status . "$BRANCH" || true)
    case "$LOCK_OWNER" in '{"pid":'*) ;; *) echo "ERR auto-action: unreadable counter lock owner" >&2; exit 6 ;; esac
    # shellcheck disable=SC2317,SC2329 # invoked by the EXIT trap
    release_grant_lock() {
        SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" release-if-owner . "$BRANCH" "$LOCK_OWNER" >/dev/null 2>&1
    }
    trap release_grant_lock EXIT
    for SUFFIX in round head delta; do
        FILE="$STATE.$SUFFIX"
        if [ -e "$FILE" ] || [ -L "$FILE" ]; then
            [ -f "$FILE" ] && [ "$(realpath "$FILE")" = "$FILE" ] || exit 3  # prim-ok: a leaf symlink must be refused, and canon_path takes a directory only
        elif [ "$SUFFIX" != "delta" ]; then
            echo "ERR auto-action: missing branch .$SUFFIX state" >&2
            exit 3
        fi
    done
    if ! node - "$COMMON/cr-critic-scores.jsonl" "$BRANCH" "$TIME" "$STATE.delta" <<'NODE'
const fs = require("fs");
const [file, branch, head, deltaFile] = process.argv.slice(2);
let deltaTo = "";
if (fs.existsSync(deltaFile)) {
  try {
    const pair = fs.readFileSync(deltaFile, "utf8").trim().split(/\s+/);
    if (pair.length < 3 || !pair.slice(0, 2).every(h => /^[0-9a-f]{40}$/.test(h))) process.exit(1);
    deltaTo = pair[1];
  } catch { process.exit(1); }
}
let lines;
try { lines = fs.readFileSync(file, "utf8").split("\n"); } catch { process.exit(1); }
// Exact 40-hex only: a short prefix row is not a review of this sha.
const exact = (h, sha) => typeof h === "string" && /^[0-9a-f]{40}$/.test(h) && h === sha;
const at = (h) => exact(h, head);
const critic = (m) => typeof m === "string" && !["claude", "claude-floor", "codex-adv"].includes(m);
const key = (o) => [String(o.finding_id), o.artifact || "diff", o.perspective || "off"].join("\u001f");
const verdicts = new Map(), settled = new Set();
let reviewed = false, spent = deltaTo === "";
const note = (id, v) => { verdicts.set(id, v); if (["deferred", "disproved"].includes(v)) settled.add(id); };
for (const line of lines) {
  let o; try { o = JSON.parse(line); } catch { continue; }
  // Legacy branchless amendments apply to every branch; the current sole
  // writer always stamps a branch, so scoped amendments follow the legacy rows.
  if (!o || (o.branch !== branch && !(o.kind === "amend" && !o.branch))) continue;
  if (o.kind === "avail" && o.status === "ok" && critic(o.model)) {
    if (at(o.head)) reviewed = true;
    if (exact(o.head, deltaTo)) spent = true;
  }
  if (o.kind === "finding" && critic(o.model) && at(o.head)) note(key(o), String(o.verdict || ""));
  if (o.kind === "amend" && at(o.target_head) && verdicts.has(key(o)) && typeof o.set?.verdict === "string") note(key(o), o.set.verdict);
}
process.exit(spent && reviewed && [...verdicts].some(([id, v]) => v === "fixed" && !settled.has(id)) ? 0 : 1);
NODE
    then
        echo "ERR auto-action: no critic-reviewed head with a fixed finding on this branch" >&2
        exit 4
    fi
    FRESH=$(gh pr view "$ARG" --json headRefOid,headRefName,isCrossRepository 2>/dev/null) || exit 13
    [ "$FRESH" = "$PR_JSON" ] || { echo "ERR auto-action: PR head moved" >&2; exit 15; }
    STAMP="$(date +%Y%m%dT%H%M%S).$$"
    for SUFFIX in head delta; do
        FILE="$STATE.$SUFFIX"
        if [ -e "$FILE" ]; then
            BACKUP="$FILE.$STAMP"
            (set -C; cat "$FILE" > "$BACKUP") || exit 6
            echo "backup=$BACKUP"
        fi
    done
    CURRENT_OWNER=$(SHARED_BRANCH_LOCK_NS=himmel-cr-review-round bash "$LOCK_LIB" status . "$BRANCH" || true)
    [ "$CURRENT_OWNER" = "$LOCK_OWNER" ] || { echo "ERR auto-action: counter lock changed owner" >&2; exit 6; }
    printf '%s\n' "$TIME" | atomic_write "$STATE.head" || exit 6
    if [ -e "$STATE.delta" ]; then rm "$STATE.delta" || exit 6; fi
    echo "reviewed=$TIME"
    exit 0
fi

case "$TIME" in
    smart|auto) ;;
    *)
        if grep -Eq '^([01][0-9]|2[0-3]):[0-5][0-9]$' <<<"$TIME"; then
            echo "ERR auto-action: /arm sends to the chief at once and cannot wait for $TIME; send it again without a time" >&2
        else
            echo "ERR auto-action: bad time '$TIME' (expected 'auto' or 'smart')" >&2
        fi
        exit 1
        ;;
esac

# shellcheck disable=SC1091
if . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"
if ! ROOT=$(handover_root); then
    echo "ERR auto-action: handover_root unresolved (set HANDOVER_DIR or create handovers/)" >&2
    exit 3
fi
ROOT=$(canon_path "$ROOT" 2>/dev/null) || ROOT=$(cd "$ROOT" && pwd)

RESOLVED=""
if printf '%s' "$ARG" | grep -Eq '^[A-Z][A-Z0-9]+-[0-9]+$'; then
    _matches=()
    while IFS= read -r _f; do
        [ -n "$_f" ] && _matches+=("$_f")
    done < <(find "$ROOT" -type f -iname "*$ARG*.md" 2>/dev/null | grep -v '/specs/' | sort)
    if [ "${#_matches[@]}" -eq 0 ]; then
        echo "ERR auto-action: no resume handover for $ARG" >&2
        exit 3
    fi
    _preferred=()
    for _f in "${_matches[@]}"; do
        if head -20 "$_f" 2>/dev/null | grep -qiE '^type:[[:space:]]*handover[[:space:]]*$'; then
            _preferred+=("$_f")
        fi
    done
    _pool=("${_matches[@]}")
    [ "${#_preferred[@]}" -gt 0 ] && _pool=("${_preferred[@]}")
    if [ "${#_pool[@]}" -gt 1 ]; then
        _list=""
        for _f in "${_pool[@]}"; do _list="${_list:+$_list, }$(basename "$_f")"; done
        echo "$_list" >&2
        exit 4
    fi
    RESOLVED="${_pool[0]}"
else
    if [ ! -e "$ARG" ]; then
        echo "ERR auto-action: path not found: $ARG" >&2
        exit 3
    fi
    if ! _real=$(realpath "$ARG" 2>/dev/null) || [ -z "$_real" ]; then  # prim-ok: ARG may be a file whose leaf symlink must resolve for containment; canon_path takes a directory only
        echo "ERR auto-action: could not canonicalize path (containment unverifiable): $ARG" >&2
        exit 3
    fi
    case "$_real" in
        "$ROOT"/*) RESOLVED="$_real" ;;
        *) echo "ERR auto-action: path outside handover_root: $ARG" >&2; exit 3 ;;
    esac
fi

echo "resolved=$(basename "$RESOLVED")"

SEND_CMD="${AUTO_ACTION_SEND_CMD:-bash $SCRIPT_DIR/../t3/t3-send.sh}"
THREAD_CMD="${AUTO_ACTION_THREAD_CMD:-bash $SCRIPT_DIR/../t3/chief-thread.sh}"
# shellcheck disable=SC2086
LOOKUP_ERR="$(mktemp "${TMPDIR:-/tmp}/auto-action-lookup.XXXXXX")" || exit 6
lookup_rc=0
THREAD="$($THREAD_CMD --doc "$RESOLVED" 2>"$LOOKUP_ERR")" || lookup_rc=$?
if [ "$lookup_rc" -ne 0 ]; then
    if grep -q 'more than one' "$LOOKUP_ERR"; then
        rm -f "$LOOKUP_ERR"
        echo "ERR auto-action: two chiefs are registered for $(basename "$RESOLVED"); nothing sent. Retire one registration, then send /arm again" >&2
        exit 6
    fi
    if [ "$lookup_rc" -ne 3 ]; then
        rm -f "$LOOKUP_ERR"
        echo "ERR auto-action: the chief registry is unreadable; nothing sent" >&2
        exit 6
    fi
    THREAD="$($THREAD_CMD 2>/dev/null)" || THREAD=""
fi
rm -f "$LOOKUP_ERR"
[ -n "$THREAD" ] || { echo "ERR auto-action: no active T3 chief thread to wake for $(basename "$RESOLVED")" >&2; exit 6; }
MSG="$(mktemp "${TMPDIR:-/tmp}/auto-action-msg.XXXXXX")" || exit 6
printf 'Operator /arm: load the handover %s and continue.\n' "$RESOLVED" > "$MSG" || { echo "ERR auto-action: cannot write the message; nothing sent" >&2; rm -f "$MSG"; exit 6; }
# shellcheck disable=SC2086
out=$(TELEGRAM_BOT_TOKEN="" TELEGRAM_OWN_POLLER="" $SEND_CMD --refuse-settled "$THREAD" "$MSG" 2>&1)
send_rc=$?
rm -f "$MSG"

case "$send_rc:$out" in
    0:ALREADY_SENT*) echo "ERR auto-action: already sent for $(basename "$RESOLVED")" >&2; exit 5 ;;
    0:*) case $'\n'$out in *$'\n'"sent $THREAD "*) exit 0 ;; esac
         echo "ERR auto-action: the sender gave no confirmation; the message may have been sent, look at the chief thread before you repeat" >&2; exit 6 ;;
    6:*) echo "ERR auto-action: the chief thread is settled; nothing sent. Unsettle it in T3 Code or register a new chief thread, then send /arm again" >&2; exit 6 ;;
    12[4-9]:*|1[3-9][0-9]:*|*"WRITE_STATE: unknown"*) echo "ERR auto-action: the message may have been sent; look at the chief thread before you repeat" >&2; exit 6 ;;
    *) echo "ERR auto-action: nothing sent (rc=$send_rc): $(printf '%s' "$out" | tail -1)" >&2; exit 6 ;;
esac

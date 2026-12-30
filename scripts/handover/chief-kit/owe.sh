#!/usr/bin/env bash
# scripts/handover/chief-kit/owe.sh - the owed ledger: what a chief owes after a shift
# (a ticket to file, a proof to run, a ruling to ask for, a step a partial merge left owed), kept in <bucket>/owed.jsonl so
# the tick can age it, the HANDOFF carries it and the queue fold never moves it.
set -u

usage() {
    echo "usage: owe.sh add --bucket <dir> --chief <name> --kind ticket|proof|ruling|step --text <text> [--key <KEY>] [--identity <sha256>] [--metadata <JSON> | --metadata-stdin]" >&2
    echo "       owe.sh close --bucket <dir> --id <oN> --key <key|sha|decision id> [--merged] [--proof-result PASS|FAIL --proof-artifact <path|doc:line> [--ticket <KEY>]]" >&2
    echo "       owe.sh close --bucket <dir> --id <oN> --key <key|sha|decision id> --chief <who ruled> --proof-result OVERTAKEN --ruling <one line> [--ticket <KEY>]" >&2
    echo "       owe.sh close --bucket <dir> --id <oN> --superseded-by <oM>" >&2
    echo "       owe.sh correct --bucket <dir> --id <oN> --field key --value <key|sha|decision id> --reason <text>" >&2
    echo "       owe.sh close-confirm --bucket <dir> --id <oN>" >&2
    echo "       owe.sh replace --bucket <dir> --id <oN> --chief <name> --text <text> [--metadata <JSON> | --metadata-stdin]" >&2
    echo "       owe.sh rewake --bucket <dir> --id <oN> --wake <now|date:YYYY-MM-DD> --reason <text> [--since-sha <sha> --since-ts <iso>] [--expect-text-sha <sha>] [--fix-sha <commit>]" >&2
    echo "       owe.sh list --bucket <dir> [--all] [--json]" >&2
    exit 2
}

[ "$#" -ge 1 ] || usage
OWE_ARGV=("$@")
CMD="$1"; shift
BUCKET=""; CHIEF=""; KIND=""; TEXT=""; KEY=""; ID=""; ALL=0; HAVE_TEXT=0; HAVE_KEY=0; HAVE_PROOF_FLAG=0; HAVE_KIND=0; HAVE_IDENTITY=0
IDENTITY=""; METADATA='{}'; JSON=0; METADATA_STDIN=0; HAVE_METADATA=0
PROOF_RESULT=""; PROOF_ARTIFACT=""; TICKET=""; RULING=""; HAVE_RULING=0; HAVE_ARTIFACT=0
FIELD=""; VALUE=""; REASON=""; SUPERSEDED_BY=""; HAVE_SUP=0
WAKE=""; SINCE_SHA=""; SINCE_TS=""; EXPECT_SHA=""; FIX_SHA=""; MERGED=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bucket) [ "$#" -ge 2 ] || usage; BUCKET="$2"; shift 2 ;;
        --chief) [ "$#" -ge 2 ] || usage; CHIEF="$2"; shift 2 ;;
        --kind) [ "$#" -ge 2 ] || usage; KIND="$2"; HAVE_KIND=1; shift 2 ;;
        --text) [ "$#" -ge 2 ] || usage; TEXT="$2"; HAVE_TEXT=1; shift 2 ;;
        --key) [ "$#" -ge 2 ] || usage; KEY="$2"; HAVE_KEY=1; shift 2 ;;
        --id) [ "$#" -ge 2 ] || usage; ID="$2"; shift 2 ;;
        --proof-result) [ "$#" -ge 2 ] || usage; PROOF_RESULT="$2"; HAVE_PROOF_FLAG=1; shift 2 ;;
        --proof-artifact) [ "$#" -ge 2 ] || usage; PROOF_ARTIFACT="$2"; HAVE_PROOF_FLAG=1; HAVE_ARTIFACT=1; shift 2 ;;
        --ruling) [ "$#" -ge 2 ] || usage; RULING="$2"; HAVE_RULING=1; HAVE_PROOF_FLAG=1; shift 2 ;;
        --ticket) [ "$#" -ge 2 ] || usage; TICKET="$2"; HAVE_PROOF_FLAG=1; shift 2 ;;
        --superseded-by) [ "$#" -ge 2 ] || usage; SUPERSEDED_BY="$2"; HAVE_SUP=1; shift 2 ;;
        --field) [ "$#" -ge 2 ] || usage; FIELD="$2"; shift 2 ;;
        --value) [ "$#" -ge 2 ] || usage; VALUE="$2"; shift 2 ;;
        --reason) [ "$#" -ge 2 ] || usage; REASON="$2"; shift 2 ;;
        --wake) [ "$#" -ge 2 ] || usage; WAKE="$2"; shift 2 ;;
        --since-sha) [ "$#" -ge 2 ] || usage; SINCE_SHA="$2"; shift 2 ;;
        --since-ts) [ "$#" -ge 2 ] || usage; SINCE_TS="$2"; shift 2 ;;
        --expect-text-sha) [ "$#" -ge 2 ] || usage; EXPECT_SHA="$2"; shift 2 ;;
        --fix-sha) [ "$#" -ge 2 ] || usage; FIX_SHA="$2"; shift 2 ;;
        --merged) MERGED=1; shift ;;
        --all) ALL=1; shift ;;
        --json) JSON=1; shift ;;
        --identity) [ "$#" -ge 2 ] || usage; IDENTITY="$2"; HAVE_IDENTITY=1; shift 2 ;;
        --metadata) [ "$#" -ge 2 ] || usage; METADATA="$2"; HAVE_METADATA=1; shift 2 ;;
        --metadata-stdin) [ "$METADATA_STDIN" -eq 0 ] || usage; METADATA_STDIN=1; shift ;;
        *) usage ;;
    esac
done
[ "$MERGED" -eq 0 ] || [ "$CMD" = close ] || usage
if [ "$METADATA_STDIN" -eq 1 ]; then
    { [ "$CMD" = add ] || [ "$CMD" = close ] || [ "$CMD" = replace ]; } && [ "$HAVE_METADATA" -eq 0 ] || usage
    if ! METADATA=$(python3 -c 'import json,sys
raw=sys.stdin.buffer.read(1048577)
if len(raw)>1048576: raise ValueError("metadata exceeds 1 MiB")
value=json.dumps(json.loads(raw), ensure_ascii=True, separators=(",",":"))
if len(value.encode())>1048576: raise ValueError("encoded metadata exceeds 1 MiB")
print(value)'); then
        echo 'owe: invalid or oversize metadata stdin' >&2
        exit 2
    fi
    METADATA_RAW="$METADATA"
fi

[ -n "$BUCKET" ] || usage
[ -d "$BUCKET" ] || { echo "owe: bucket directory '$BUCKET' does not exist" >&2; exit 3; }
F="$BUCKET/owed.jsonl"
KIT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/prim.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../../lib/prim.sh" || { echo "owe: cannot load primitives" >&2; exit 4; }
# shellcheck source=../../lib/git-clean.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../../lib/git-clean.sh" || { echo "owe: cannot load git-clean" >&2; exit 4; }

NOW="${OWE_NOW_EPOCH:-}"
case "$NOW" in ''|*[!0-9]*) NOW="$(date +%s)" ;; esac

lock_ledger() {
    if command -v flock >/dev/null 2>&1; then
        exec 9>>"$F" || exit 4
        flock 9 || exit 4  # prim-ok: flock on the ledger itself leaves no lock file in the state bucket; with_lock below is the fallback
        return 0
    fi
    [ -z "${OWE_LEDGER_LOCKED:-}" ] || return 0
    : >>"$F" || exit 4  # prim-ok: creates the ledger so the locked child finds it; the flock branch does this through its fd, with_lock below holds the lock
    local rc
    if [ "$METADATA_STDIN" -eq 1 ]; then
        printf '%s' "$METADATA_RAW" | OWE_LEDGER_LOCKED=1 with_lock "$F.lock" bash "$0" "${OWE_ARGV[@]}"
        rc=$?
    else
        OWE_LEDGER_LOCKED=1 with_lock "$F.lock" bash "$0" "${OWE_ARGV[@]}"
        rc=$?
    fi
    if [ "$CMD" = replace ]; then case "$rc" in 1) rc=4 ;; 11) rc=1 ;; esac; fi
    exit "$rc"
}

ledger_ok() { [ ! -s "$F" ] || jq -e -s 'all(.[]; type == "object" and (.op == "add" or .op == "close" or .op == "correct"))' "$F" >/dev/null 2>&1; }
not_a_commit() {
    [[ $1 =~ ^[0-9a-fA-F]{7,40}$ ]] || return 1
    local dir key id n=0 kind=""
    dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    key="$(printf '%s' "$1" | tr 'A-F' 'a-f')"
    while read -r id; do
        n=$((n + 1))
        kind="$(git_clean -C "$dir" cat-file -t "$id" 2>/dev/null)"  # swallow-ok: a failed lookup leaves no kind, so the key is refused
    done < <(git_clean -C "$dir" rev-parse --disambiguate="$key" 2>/dev/null)
    [ "$n" -eq 1 ] && [ "$kind" = commit ] && return 1
    return 0
}
refuse_not_a_commit() {
    echo "owe: '$1' looks like a commit id but is no commit in this checkout (or the prefix matches more than one object: use a longer one); pass the real sha (git log), a ticket key or a decision id" >&2
    exit 2
}
on_origin_main() {
    local key id
    [[ $1 =~ ^[0-9a-fA-F]{7,40}$ ]] || return 1
    key="$(printf '%s' "$1" | tr 'A-F' 'a-f')"
    id="$(git_clean -C "$KIT" rev-parse --disambiguate="$key" 2>/dev/null)"  # swallow-ok: a failed lookup leaves no id, so the key is refused
    git_clean -C "$KIT" show-ref --verify --quiet refs/remotes/origin/main || return 1
    git_clean -C "$KIT" merge-base --is-ancestor "$id" refs/remotes/origin/main 2>/dev/null  # swallow-ok: not on main, or no such ref, refuses the key
}
mirror_status() {
    local dir="${OWE_JIRA_MIRROR:-${HOME:-}/.himmel/state/jira-mirror/${1%%-*}}"
    sed -n 's/^status: "\(.*\)"$/\1/p' "$dir/$1.md" 2>/dev/null | head -n 1  # swallow-ok: an unreadable mirror means the ticket is not known to be Done
}
fix_newer_on_main() {
    local repo="${OWE_MAIN_REPO:-$KIT}" ref="${OWE_MAIN_REF:-origin/main}" ct
    [[ $1 =~ ^[0-9a-fA-F]{7,40}$ ]] || return 1
    [ "$(git_clean -C "$repo" cat-file -t "$1" 2>/dev/null)" = commit ] || return 1  # swallow-ok: a failed lookup refuses the sha
    git_clean -C "$repo" merge-base --is-ancestor "$1" "$ref" 2>/dev/null || return 1  # swallow-ok: not on main refuses the sha
    ct="$(git_clean -C "$repo" show -s --format=%ct "$1" 2>/dev/null)" || return 1  # swallow-ok: no commit time refuses the sha
    [ "$ct" -gt "$2" ]
}
append_close() {
    local notices
    notices="$(jq -cs --arg id "$ID" --argjson e "$NOW" --arg chief "${CHIEF:-}" '([.[] | select(.op == "close") | .ref]) as $c
        | .[] | select(.op == "add" and .action == "notify" and .source_id == $id and .id != $id)
        | select(.id as $n | $c | index($n) | not)
        | {op: "close", ref: .id, ts: ($e | todate), epoch: $e, chief: $chief, key: ("source-closed:" + $id)}' "$F")" || exit 4
    [ -z "$notices" ] || row="$row"$'\n'"$notices"
    printf '%s\n' "$row" >> "$F" || exit 4
}
persist() {
    python3 -c 'import os,sys
for p in sys.argv[1:]:
    d = os.open(p, os.O_RDONLY); os.fsync(d); os.close(d)' "$F" "$BUCKET" || exit 4
}

check_chief() {
    [ -n "$CHIEF" ] || { echo "owe: $CMD needs --chief" >&2; exit 2; }
    case "$CHIEF" in *$'\t'*|*$'\n'*|*$'\037'*) echo "owe: --chief must not hold a tab, newline or unit separator" >&2; exit 2 ;; esac
}
check_text() {
    [ "$HAVE_TEXT" -eq 1 ] && [ -n "$TEXT" ] || { echo "owe: $CMD needs a non-empty --text" >&2; exit 2; }
    case "$TEXT" in *$'\n'*|*$'\037'*) echo "owe: --text must be one line with no unit separator" >&2; exit 2 ;; esac
}
check_metadata() {
    printf '%s' "$METADATA" | jq -e -s --arg kind "$KIND" '
              length == 1 and (.[0] | type == "object" and all(to_entries[];
                . as $e | if (["evidence_path","source_doc","source_label","next_action","wake","capability","source_id","actual_status","answers"] | index($e.key)) then ($e.value | type == "string")
                elif $e.key == "event" then (["step-due","step-due-invalid","proof-wake","readiness-d24h","operator-digest","proof-staged","proof-wake-expired","proof-launch-failed","proof-wake-read-failed"] | index($e.value)) != null
                elif $e.key == "source_pr" then ($e.value | type == "number" and . >= 1 and floor == .)
                elif $e.key == "rewake_of" then ($e.value | type == "string" and test("^o[1-9][0-9]*$"))
                elif $e.key == "due" then ($e.value | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))
                elif (["issues","proof_rows"] | index($e.key)) then ($e.value | type == "array" and all(.[]; type == "string"))
                elif (["owed_refs","scoped_rows"] | index($e.key)) then ($e.value | type == "array" and all(.[]; type == "string" and test("^o[1-9][0-9]*$")))
                elif $e.key == "evidence_records" then ($e.value | type == "array" and all(.[];
                  type == "object" and (keys - ["path","sha256"] | length) == 0 and (.path | type == "string")
                  and (if has("sha256") then (.sha256 | type == "string" and test("^[0-9a-f]{64}$")) else true end)))
                elif (["executed_shas","required_shas"] | index($e.key)) then ($e.value | type == "array" and all(.[]; type == "object" and (keys | sort) == ["basis","sha"] and (.basis == "main" or .basis == "station") and (.sha | type == "string" and test("^[0-9a-f]{7,40}$"))))
                elif $e.key == "observation_counts" then ($e.value | type == "object" and all(to_entries[];
                  (.key as $k | ["issues","proof_rows","executed_shas","required_shas","next_action","wake"] | index($k)) != null
                  and (.value | type == "object" and (keys | sort) == ["omitted","total","truncated_chars"]
                    and all(.[]; type == "number" and . >= 0 and . <= 9007199254740990 and floor == .)
                    and .omitted <= .total)))
                elif $e.key == "actor" then ($e.value == "chief" or ($kind != "proof" and (["operator","proof","worker"] | index($e.value)) != null))
                elif $e.key == "action" then ($e.value == "validate-proof" and $kind == "proof") or
                    ((["next-step","version-reconciliation","requirements-reconciliation"] | index($e.value)) != null and $kind == "step") or ($e.value == "notify" and $kind == "ruling")
                elif $e.key == "validation" then $e.value == "pending"
                elif $e.key == "recommendation" then (["CLOSE","KEEP","unknown"] | index($e.value)) != null
                elif $e.key == "binding" then (["matched","unknown","mismatch"] | index($e.value)) != null
                elif (["evidence_hash","requirements_digest","original_requirements_digest","decision_hash"] | index($e.key)) then ($e.value | type == "string" and test("^[0-9a-f]{64}$"))
                elif $e.key == "ticket" then ($e.value | type == "string" and test("^[A-Za-z][A-Za-z0-9]*-[0-9]+$"))
                elif $e.key == "head" then ($e.value |
                  if type == "string" then test("^[0-9a-f]{7,40}$")
                  else type == "object" and keys == ["path","sha256"] and (.path | type == "string" and test("^/"))
                    and (.sha256 | type == "string" and test("^[0-9a-f]{64}$")) end)
                elif $e.key == "waits_for" then ($e.value | type == "string" and test("^(merged:[A-Z][A-Z0-9]*-[0-9]+|(ended|word):[^[:space:]]+)$"))
                elif $e.key == "taker" then ($e.value | type == "string" and test("^$|^(thread|mcp):[^[:space:]]+$|^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"))
                else false end)
                and ([has("ticket","head","waits_for","taker")] | (any | not) or (all and $kind == "step")))' >/dev/null 2>&1 || { echo "owe: refused metadata field or value" >&2; exit 2; }
}
check_op_route() {
    local route_ops actor field line words i k cand after cfg ops enable cfgv op
    route_ops=()
    actor="$(printf '%s' "$METADATA" | jq -r '.actor // ""')"
    if [ "$actor" = operator ]; then
        for field in text next_action; do
            while IFS= read -r line; do
                words=()
                read -r -a words <<< "$(printf '%s' "$line" | sed 's/[][()`'"'"'",;:&|]/ ; /g')"
                for ((i = 0; i < ${#words[@]}; i++)); do
                    [ "${words[i]}" = op-request ] || continue
                    k=$((i + 1))
                    while [ "$k" -lt "${#words[@]}" ]; do
                        case "${words[k]}" in
                            --) k=$((k + 1)); break ;;
                            --session|--ticket) k=$((k + 2)) ;;
                            -*) k=$((k + 1)) ;;
                            *) break ;;
                        esac
                    done
                    cand="${words[k]:-}"; after="${words[k+1]:-}"
                    if [[ $cand =~ ^[a-z][a-z0-9-]{0,30}$ ]] && { [ -z "$after" ] || [ "$after" = ';' ] || [[ $after == *=* ]]; }; then route_ops+=("$cand"); fi
                done
            done <<< "$(if [ "$field" = text ]; then printf '%s' "$TEXT"; else printf '%s' "$METADATA" | jq -r '.next_action // ""'; fi)"
        done
    fi
    [ "${#route_ops[@]}" -gt 0 ] || return 0
    cfg="${OWE_AFKSUDO_ROOT:-}/etc/himmel/afk-sudo.json"
    ops="${OWE_AFKSUDO_ROOT:-}/usr/local/libexec/himmel/ops"
    enable="run sudoedit /etc/himmel/afk-sudo.json, set helper_update.repo, helper_update.checkout and helper_update.enabled (docs/internals/afk-sudo.md), then send /op helper-update commit=<sha> to install the op"
    if ! cfgv=$(jq -c '[(.ops.enabled == true), (.helper_update.enabled == true)]' "$cfg") || [ -z "$cfgv" ]; then
        echo "owe: afk-sudo route unknown: cannot read $cfg; the owed row for op '${route_ops[0]}' was not filed" >&2
        exit 2
    fi
    if [ "$cfgv" = '[false,false]' ] || [ "$cfgv" = '[false,true]' ]; then
        echo "owe: ops is not enabled in the config; the owed row for op '${route_ops[0]}' was not filed; to unblock: set ops.enabled to true with sudoedit /etc/himmel/afk-sudo.json" >&2
        exit 2
    fi
    for op in "${route_ops[@]}"; do
        if [ "$op" = helper-update ] && [ "$cfgv" = '[true,false]' ]; then
            echo "owe: helper_update is not enabled in the config; op 'helper-update' cannot run, so no approval code can reach the operator; the row was not filed; to unblock: $enable" >&2
            exit 2
        fi
        if [ ! -e "$ops/$op.sh" ]; then
            if [ "$cfgv" = '[true,false]' ]; then
                echo "owe: helper_update is not enabled in the config; op '$op' is not installed, so no approval code can reach the operator; the row was not filed; to unblock: $enable" >&2
            else
                echo "owe: op '$op' is not installed under $ops; the row was not filed; to unblock: send /op helper-update commit=<sha> for the main sha that ships it" >&2
            fi
            exit 2
        fi
    done
}
next_row_number() {
    local count
    count="$(jq -s '[.[] | select(.op == "add")] | length' "$F")" && [[ $count =~ ^[0-9]+$ ]] \
        || { echo "owe: cannot count the rows of $F; nothing written" >&2; return 1; }
    echo "$((count + 1))"
}
new_ledger_row() {
    printf '%s' "$METADATA" | jq -c --arg id "$1" --argjson e "$NOW" --arg chief "$CHIEF" --arg kind "$KIND" --arg text "$TEXT" --arg key "$KEY" --arg identity "$IDENTITY" \
        '{op: "add", id: $id, ts: ($e | todate), epoch: $e, chief: $chief, kind: $kind, text: $text} + (if $key == "" then {} else {key: $key} end) + (if $identity == "" then {} else {identity: $identity} end) + .'
}

case "$CMD" in
    add)
        check_chief
        case "$KIND" in ticket|proof|ruling|step) ;; *) echo "owe: --kind must be ticket, proof, ruling or step" >&2; exit 2 ;; esac
        check_text
        if [ "$HAVE_KEY" -eq 1 ]; then
            case "$KEY" in ''|*[[:space:]]*|*$'\037'*) echo "owe: --key must be one word" >&2; exit 2 ;; esac
        fi
        if [ -n "$IDENTITY" ] && ! [[ $IDENTITY =~ ^[0-9a-f]{64}$ ]]; then
            echo "owe: --identity must be a full sha256" >&2; exit 2
        fi
        check_metadata
        new_row="$(printf '%s' "$METADATA" | jq -c --arg kind "$KIND" '. + {kind: $kind}')" || { echo "owe: cannot read the metadata" >&2; exit 2; }
        answer="$(printf '%s' "$new_row" | "${PROOF_WAKE_PYTHON:-python3}" "$KIT/proof_wake.py" is-proof-row)"; prc=$?
        case "$prc:$answer" in
            0:proof)
                METADATA="$(printf '%s' "$METADATA" | jq -c --argjson e "$NOW" --arg key "$KEY" '
                    del(.due)
                    | if .source_pr == null and ($key | test("^[A-Za-z][A-Za-z0-9]*-[0-9]+$")) then
                        .proof_wake = {kind: "now", reason: "a keyed proof runs now", attempt: 1, origin_ts: ($e | todate)}
                      else . end')" || { echo "owe: cannot prepare the proof row" >&2; exit 4; } ;;
            1:not-proof) ;;
            *) echo "owe: cannot decide whether this is a proof row (proof_wake.py exit $prc); nothing written" >&2; exit 4 ;;
        esac
        lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        if [ -n "$IDENTITY" ]; then
            existing=$(jq -r -s --arg identity "$IDENTITY" --arg key "$KEY" --arg kind "$KIND" \
                '[.[] | select(.op == "add" and .identity == $identity)] | if length == 0 then "" elif length == 1 and (.[0].key // "") == $key and .[0].kind == $kind then .[0].id else error("identity conflict") end' "$F") || exit 4
            if [ -n "$existing" ]; then persist; printf '%s\n' "$existing"; exit 0; fi
        fi
        check_op_route
        n="$(next_row_number)" || exit 4
        row="$(new_ledger_row "o$n")" || exit 4
        printf '%s\n' "$row" >> "$F" || exit 4
        persist
        printf 'o%s\n' "$n"
        ;;
    replace)
        [ -n "$ID" ] || usage
        check_chief
        check_text
        [ "$HAVE_KEY$HAVE_KIND$HAVE_IDENTITY$HAVE_PROOF_FLAG$HAVE_SUP" = 00000 ] \
            || { echo "owe: replace takes no --key, --kind, --identity, --superseded-by, --proof-result, --proof-artifact or --ticket" >&2; exit 2; }
        printf '%s' "$METADATA" | jq -e -s 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 || { echo "owe: refused metadata field or value" >&2; exit 2; }
        no_row=1; [ -z "${OWE_LEDGER_LOCKED:-}" ] || no_row=11
        [[ $ID =~ ^o[1-9][0-9]*$ ]] || { echo "owe: no open row '$ID'" >&2; exit 1; }
        [ -e "$F" ] || [ -L "$F" ] || { echo "owe: no open row '$ID'" >&2; exit 1; }
        [ -f "$F" ] && [ -r "$F" ] || { echo "owe: $F is unreadable" >&2; exit 4; }
        lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        old="$(jq -cs --arg id "$ID" '([.[] | select(.op == "close") | .ref]) as $c
            | [.[] | select(.op == "add" and .id == $id and ($c | index($id) | not))] | .[0] // empty' "$F")" || { echo "owe: $F is unreadable" >&2; exit 4; }
        if [ -z "$old" ]; then
            succ="$(jq -rs --arg id "$ID" '[.[] | select(.op == "close" and .ref == $id) | .superseded_by // empty] | .[0] // ""' "$F")" || exit 4
            echo "owe: no open row '$ID'${succ:+; it was replaced by $succ}" >&2
            exit "$no_row"
        fi
        KIND="$(printf '%s' "$old" | jq -r '.kind // ""')" || exit 4
        KEY="$(printf '%s' "$old" | jq -r '.key // ""')" || exit 4
        METADATA="$(printf '%s\n%s' "$old" "$METADATA" | jq -cs '(.[0] | del(.op, .id, .ts, .epoch, .chief, .kind, .text, .key, .identity)) + .[1] | with_entries(select(.value != null))')" || exit 4
        new_row="$(printf '%s' "$METADATA" | jq -c --arg kind "$KIND" '. + {kind: $kind}')" || exit 4
        for candidate in "$old" "$new_row"; do
            answer="$(printf '%s' "$candidate" | "${PROOF_WAKE_PYTHON:-python3}" "$KIT/proof_wake.py" is-proof-row)"; prc=$?
            case "$prc:$answer" in
                0:proof) echo "owe: row $ID is, or would become, a proof row; a proof row keeps its id: use rewake or close --superseded-by" >&2; exit 2 ;;
                1:not-proof) ;;
                *) echo "owe: cannot decide whether this is a proof row (proof_wake.py exit $prc); nothing written" >&2; exit 4 ;;
            esac
        done
        [ "$(printf '%s' "$METADATA" | jq -r '.actor // ""')" != proof ] || { echo "owe: replace never makes actor proof: that is a proof row" >&2; exit 2; }
        printf '%s\n%s' "$old" "$new_row" | jq -e -s '.[0] as $o | .[1] as $n
            | ($o.action == null or $o.action == "next-step")
              and ($n.action == $o.action or ($o.kind == "step" and $o.action == null and $n.action == "next-step"))' >/dev/null \
            || { echo "owe: replace keeps the action of row $ID; only a step row with none may get next-step, and a row with any other action is not replaced" >&2; exit 2; }
        check_metadata
        check_op_route
        n="$(next_row_number)" || exit 4
        row="$(new_ledger_row "o$n")" || exit 4
        closing="$(jq -nc --arg ref "$ID" --argjson e "$NOW" --arg chief "$CHIEF" --arg key "${KEY:-o$n}" --arg sup "o$n" \
            '{op: "close", ref: $ref, ts: ($e | todate), epoch: $e, chief: $chief, key: $key, superseded_by: $sup}')" || exit 4
        row="$row"$'\n'"$closing"
        append_close
        persist
        printf 'o%s\n' "$n"
        ;;
    close)
        printf '%s' "$METADATA" | jq -e -s '
            length == 1 and (.[0] | type == "object" and (keys - ["outcome"] | length) == 0 and
            (if has("outcome") then .outcome | type == "object" and
              (keys | sort) == ["decision_hash","decision_json","identity","rationale","status","verdict","version_pending"] and
              (.identity | test("^[0-9a-f]{64}$")) and (.decision_hash | test("^[0-9a-f]{64}$")) and
              (.verdict == "CLOSE" or .verdict == "KEEP") and (.status | type == "string") and
              (.rationale | type == "string") and (.decision_json | type == "string") and (.version_pending | type == "boolean") else true end))
        ' >/dev/null 2>&1 || { echo 'owe: refused close metadata' >&2; exit 2; }
        [ -n "$ID" ] || usage
        if [ "$HAVE_SUP" -eq 1 ]; then
            [[ $SUPERSEDED_BY =~ ^o[1-9][0-9]*$ ]] || { echo "owe: --superseded-by needs a row id like o12" >&2; exit 2; }
            [ "$SUPERSEDED_BY" != "$ID" ] || { echo "owe: row $ID cannot supersede itself" >&2; exit 2; }
            [[ $ID =~ ^o[1-9][0-9]*$ ]] || { echo "owe: no open row '$ID'" >&2; exit 1; }
            [ "${SUPERSEDED_BY#o}" -gt "${ID#o}" ] || { echo "owe: row $SUPERSEDED_BY is older than $ID; only a newer row can supersede it" >&2; exit 2; }
            [ "$HAVE_KEY$HAVE_PROOF_FLAG$MERGED" = 000 ] || { echo "owe: --superseded-by takes no --key, --merged, --proof-result, --proof-artifact or --ticket" >&2; exit 2; }
            [ -e "$F" ] || { echo "owe: no open row '$ID'" >&2; exit 1; }
            lock_ledger
            ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
            pair="$(jq -rs --arg id "$ID" --arg sup "$SUPERSEDED_BY" '([.[] | select(.op == "close") | .ref]) as $c
                | ([.[] | select(.op == "add" and .id == $id and ($c | index($id) | not))] | .[0]) as $old
                | ([.[] | select(.op == "add" and .id == $sup and ($c | index($sup) | not))] | .[0]) as $new
                | [($old != null), ($new != null), (($old.key // "") == ($new.key // "") and $old.kind == $new.kind and ($old.actor // "") == ($new.actor // "") and ($old.action // "") == ($new.action // "")), ($old.key // "")] | map(tostring) | join("\u001f")' "$F")" || { echo "owe: $F is unreadable" >&2; exit 4; }
            IFS=$'\037' read -r have_old have_new same skey <<< "$pair"
            [ "$have_old" = true ] || { echo "owe: no open row '$ID'" >&2; exit 1; }
            [ "$have_new" = true ] || { echo "owe: superseding row '$SUPERSEDED_BY' is not an open row" >&2; exit 1; }
            [ "$same" = true ] || { echo "owe: row $SUPERSEDED_BY has another key, kind, actor or action than $ID; only a newer row of the same role can supersede it" >&2; exit 2; }
            [ -n "$skey" ] || skey="$SUPERSEDED_BY"
            row="$(printf '%s' "$METADATA" | jq -c --arg ref "$ID" --argjson e "$NOW" --arg chief "${CHIEF:-}" --arg key "$skey" --arg sup "$SUPERSEDED_BY" \
                '{op: "close", ref: $ref, ts: ($e | todate), epoch: $e, chief: $chief, key: $key, superseded_by: $sup} + .')" || exit 4
            append_close
            persist
            exit 0
        fi
        case "$KEY" in ''|*[[:space:]]*|*$'\037'*) echo "owe: close needs --key (a ticket key, sha or decision id), one word" >&2; exit 2 ;; esac
        if [ "$MERGED" -eq 1 ] && ! on_origin_main "$KEY"; then
            echo "owe: --merged claims a merge, but '$KEY' is not a commit reachable from origin/main in this checkout; run git fetch origin (a single-branch checkout needs the longer form in chief-sections/owed.md) and pass the full sha the merge put on main (a squash merge has its own sha)" >&2
            exit 2
        fi
        ! not_a_commit "$KEY" || refuse_not_a_commit "$KEY"
        case "$KEY" in rewake:*) echo "owe: a 'rewake:' key is written only by owe.sh rewake" >&2; exit 2 ;; esac
        prow=""; is_proof=0
        if [ -s "$F" ]; then
            ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
            prow="$(jq -cs --arg id "$ID" '([.[] | select(.op == "close") | .ref]) as $c
                | [.[] | select(.op == "add" and .id == $id and ($c | index($id) | not))] | .[0] // empty' "$F")" || { echo "owe: $F is unreadable" >&2; exit 4; }
        fi
        if [ -n "$prow" ]; then
            pkey="$(printf '%s' "$prow" | jq -r '.key // ""')"
            answer="$(printf '%s' "$prow" | "${PROOF_WAKE_PYTHON:-python3}" "$KIT/proof_wake.py" is-proof-row)"; prc=$?
            case "$prc:$answer" in
                0:proof) is_proof=1 ;;
                1:not-proof) ;;
                *) echo "owe: cannot decide whether row $ID is a proof row (proof_wake.py exit $prc); nothing written" >&2; exit 4 ;;
            esac
            needs=0
            if [ "$is_proof" -eq 1 ]; then
                if printf '%s' "$METADATA" | jq -e 'has("outcome")' >/dev/null 2>&1; then
                    echo "owe: proof row $ID takes no outcome metadata: only the validate-proof row does" >&2; exit 2
                fi
                case "$KEY" in
                    validated:o[1-9]*) ;;
                    *) needs=1 ;;
                esac
                if [ -s "$F" ]; then
                    succ="$(jq -rs --arg id "$ID" '[.[] | select(.op == "add" and .rewake_of == $id and (.proof_wake | type == "object"))] | .[0].id // ""' "$F")" || exit 4
                    [ -z "$succ" ] || { echo "owe: row $ID already has the rewake successor $succ; settle that row instead" >&2; exit 1; }
                fi
            fi
            if [ "$PROOF_RESULT" = OVERTAKEN ]; then
                [ "$is_proof" -eq 1 ] || { echo "owe: only a proof row closes as OVERTAKEN, and $ID is none" >&2; exit 2; }
                RULING="${RULING%"${RULING##*[! ]}"}"
                CHIEF="${CHIEF%"${CHIEF##*[! ]}"}"
                case "$KEY" in validated:*) echo "owe: a validated: key does not go with --proof-result OVERTAKEN: nothing was validated" >&2; exit 2 ;; esac
                [[ $RULING =~ [^[:space:]] ]] || { echo "owe: closing row $ID as OVERTAKEN needs --ruling <the ruling text>" >&2; exit 2; }
                case "$RULING" in *[[:cntrl:]]*) echo "owe: --ruling must be one line with no control character" >&2; exit 2 ;; esac
                check_chief
                [ "$HAVE_ARTIFACT" -eq 0 ] || { echo "owe: --proof-result OVERTAKEN takes no --proof-artifact: nothing was run" >&2; exit 2; }
            elif [ "$HAVE_RULING" -eq 1 ]; then
                echo "owe: --ruling goes only with --proof-result OVERTAKEN" >&2; exit 2
            fi
            if [ "$needs" -eq 1 ] || [ -n "$PROOF_RESULT$PROOF_ARTIFACT$TICKET" ]; then
                if [ "$PROOF_RESULT" != OVERTAKEN ] && { [ -z "$PROOF_RESULT" ] || [ -z "$PROOF_ARTIFACT" ]; }; then
                    echo "owe: closing proof row $ID needs --proof-result PASS|FAIL and --proof-artifact <path|doc:line>; the close writes the ticket comment 'PROOF <row-id> PASS|FAIL <YYYY-MM-DD> <artifact>' itself (a row that a ruling made pointless: --proof-result OVERTAKEN --ruling <text> --chief <who ruled>)" >&2
                    exit 2
                fi
                ticket="${TICKET:-$pkey}"
                [ -n "$ticket" ] || { echo "owe: proof row $ID has no ticket key; pass --ticket <KEY> to say where its PROOF line goes" >&2; exit 2; }
                day="$(jq -nr --argjson e "$NOW" '$e | todate | .[0:10]')"
                if [ "$PROOF_RESULT" = OVERTAKEN ]; then tail_args=("$CHIEF" "$RULING"); else tail_args=("$PROOF_ARTIFACT"); fi
                bash "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../../lib/proof-comment.sh" "$ticket" "$ID" "$PROOF_RESULT" "$day" "${tail_args[@]}" || exit "$?"
            fi
        fi
        [ ! -e "$F" ] || lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        [ -s "$F" ] || { echo "owe: no open row '$ID'" >&2; exit 1; }
        open="$(jq -s --arg id "$ID" '([.[] | select(.op == "close") | .ref]) as $c | [.[] | select(.op == "add" and .id == $id and ($c | index($id) | not))] | length' "$F")"
        [ "$open" = 1 ] || { echo "owe: no open row '$ID'" >&2; exit 1; }
        if [ "$is_proof" -eq 1 ]; then
            succ="$(jq -rs --arg id "$ID" '[.[] | select(.op == "add" and .rewake_of == $id and (.proof_wake | type == "object"))] | .[0].id // ""' "$F")" || exit 4
            [ -z "$succ" ] || { echo "owe: row $ID already has the rewake successor $succ; settle that row instead" >&2; exit 1; }
            case "$KEY" in
                validated:o[1-9]*)
                    jq -e -s --arg vid "${KEY#validated:}" --arg id "$ID" '[.[] | select(.op == "add" and .id == $vid and .action == "validate-proof" and ((.owed_refs // []) | index($id)))] | length == 1' "$F" >/dev/null \
                        || { echo "owe: ${KEY#validated:} is no validate-proof row that names $ID in its owed_refs" >&2; exit 2; } ;;
            esac
        fi
        row="$(printf '%s' "$METADATA" | jq -c --arg ref "$ID" --argjson e "$NOW" --arg chief "${CHIEF:-}" --arg key "$KEY" \
            '{op: "close", ref: $ref, ts: ($e | todate), epoch: $e, chief: $chief, key: $key} + .')" || exit 4
        if [ "$PROOF_RESULT" = OVERTAKEN ]; then
            row="$(printf '%s' "$row" | jq -c --arg ruling "$RULING" --arg by "$CHIEF" '. + {proof_result: "OVERTAKEN", ruling: $ruling, ruled_by: $by}')" || exit 4
        fi
        if [ "$PROOF_RESULT" = FAIL ]; then
            fticket="${TICKET:-$pkey}"
            if [ -n "$fticket" ] && [ "$(mirror_status "$fticket")" = Done ]; then
                n="$(next_row_number)" || exit 4
                guard_row="$(jq -nc --arg id "o$n" --argjson e "$NOW" --arg chief "${CHIEF:-}" --arg key "$fticket" --arg src "$ID" \
                    '{op: "add", id: $id, ts: ($e | todate), epoch: $e, chief: $chief, kind: "step", key: $key,
                      text: ("proof " + $src + " FAILED on " + $key + " while it is Done: reopen the ticket or file a fix ticket; a proof row of it is not rewoken without a newer fix commit"),
                      actor: "chief", action: "proof-failed-on-done", source_id: $src, capability: "reopen or fix ticket",
                      wake: "ticket reopened or fix ticket filed", due: ($e | todate | .[0:10])}')" || exit 4
                row="$row"$'\n'"$guard_row"
            fi
        fi
        append_close
        persist
        ;;
    rewake)
        [ -n "$ID" ] && [ -n "$WAKE" ] || usage
        [ -f "$F" ] || { echo "owe: no row '$ID'" >&2; exit 1; }
        lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        failed_at="$(jq -rs --arg id "$ID" '([.[] | select(.op == "add" and .id == $id)] | .[0].key // "") as $k
            | if $k == "" then "" else ([.[] | select(.op == "add" and .action == "proof-failed-on-done" and .key == $k) | .epoch] | max // "") end' "$F")" || exit 4
        if [ -n "$failed_at" ] && { [ -z "$FIX_SHA" ] || ! fix_newer_on_main "$FIX_SHA" "$failed_at"; }; then
            echo "owe: a proof of this ticket failed on Done at epoch $failed_at; row $ID is not rewoken without --fix-sha <a commit on main newer than the FAIL>; reopen the ticket or file a fix ticket instead" >&2
            exit 2
        fi
        plan="$(python3 "$KIT/proof_wake.py" rewake-plan --ledger "$F" --id "$ID" --wake "$WAKE" --reason "$REASON" --now "$NOW" \
            --since-sha "$SINCE_SHA" --since-ts "$SINCE_TS" --expect-text-sha "$EXPECT_SHA")"; prc=$?
        case "$prc" in
            0) ;;
            1|2) exit "$prc" ;;
            *) exit 4 ;;
        esac
        new_id="${plan%%$'\n'*}"
        case "$plan" in
            *$'\n'*) printf '%s\n' "${plan#*$'\n'}" >> "$F" || exit 4 ;;
        esac
        persist
        printf '%s\n' "$new_id"
        ;;
    correct)
        [ -n "$ID" ] || usage
        [ "$FIELD" = key ] || { echo "owe: correct changes only the close row's --field key" >&2; exit 2; }
        case "$VALUE" in ''|*[[:space:]]*|*$'\037'*) echo "owe: correct needs --value (a ticket key, sha or decision id), one word" >&2; exit 2 ;; esac
        case "$REASON" in ''|*$'\n'*|*$'\037'*) echo "owe: correct needs --reason, one non-empty line" >&2; exit 2 ;; esac
        ! not_a_commit "$VALUE" || refuse_not_a_commit "$VALUE"
        [ -f "$F" ] || { echo "owe: no closed row '$ID'" >&2; exit 1; }
        lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        closed="$(jq -s --arg id "$ID" '[.[] | select(.op == "close" and .ref == $id)] | length' "$F")" || exit 4
        [ "$closed" -ge 1 ] || { echo "owe: no closed row '$ID'" >&2; exit 1; }
        row="$(jq -nc --arg ref "$ID" --argjson e "$NOW" --arg chief "${CHIEF:-}" --arg value "$VALUE" --arg reason "$REASON" \
            '{op: "correct", ref: $ref, ts: ($e | todate), epoch: $e, chief: $chief, field: "key", value: $value, reason: $reason}')" || exit 4
        printf '%s\n' "$row" >> "$F" || exit 4
        persist
        ;;
    close-confirm)
        [ -n "$ID" ] || usage
        [ -f "$F" ] || { echo "owe: no closed row '$ID'" >&2; exit 1; }
        lock_ledger
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        closed="$(jq -s --arg id "$ID" '[.[] | select(.op == "close" and .ref == $id)] | length' "$F")" || exit 4
        [ "$closed" -ge 1 ] || { echo "owe: no closed row '$ID'" >&2; exit 1; }
        persist
        ;;
    list)
        if [ ! -e "$F" ] && [ ! -L "$F" ]; then
            if [ "$JSON" -eq 1 ]; then echo '[]'; fi
            exit 0
        fi
        [ -f "$F" ] && [ -r "$F" ] || { echo "owe: $F is unreadable" >&2; exit 4; }
        ledger_ok || { echo "owe: $F is unreadable" >&2; exit 4; }
        if [ "$JSON" -eq 1 ]; then
            jq -s --argjson all "$ALL" '
                (reduce (.[] | select(.op == "close")) as $c ({}; .[$c.ref] = $c)) as $closed
                | [.[] | select(.op == "add") | .id as $id | . + {closed: ($closed | has($id))}
                   + (if $closed[$id].outcome then {outcome: $closed[$id].outcome} else {} end)
                   + (if $closed[$id].superseded_by then {superseded_by: $closed[$id].superseded_by} else {} end)
                   | select($all == 1 or (.closed | not))]' "$F"
            exit $?
        fi
        jq -rs --argjson all "$ALL" '
            (reduce (.[] | select(.op == "close")) as $c ({}; .[$c.ref] = $c.key)) as $closed0
            | (reduce (.[] | select(.op == "correct" and .field == "key")) as $c ($closed0; if has($c.ref) then .[$c.ref] = $c.value else . end)) as $closed
            | .[] | select(.op == "add")
            | select($all == 1 or ($closed[.id] == null))
            | [.id, .kind, .epoch, (if $closed[.id] != null then $closed[.id] else (.key // "") end), .chief, (.text | gsub("[\t\n]"; " "))]
            | map(tostring) | join("\t")' "$F"
        ;;
    *) usage ;;
esac

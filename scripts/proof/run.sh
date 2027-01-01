#!/usr/bin/env bash
# run.sh — run the merged check script of every ticket with an open proof
# obligation and record the result. Called by himmel-update.sh at the end of a
# successful update and by doctor-cadence.sh once a day. It starts no Claude
set -uo pipefail
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/../lib"
# shellcheck source=../lib/jira-cli-path.sh
. "$LIB/jira-cli-path.sh"
# shellcheck source=../lib/git-clean.sh
. "$LIB/git-clean.sh"
# shellcheck source=../lib/prim.sh
. "$LIB/prim.sh"

say() { printf 'proof: %s\n' "$*"; }

ROOT="$(himmel_primary_root)" || { say "no git checkout, no check run"; exit 0; }
CHECKS=scripts/proof/checks
COMMIT="$(git_clean -C "$ROOT" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)" || { say "no commit, no check run"; exit 0; }
[ -n "$(git_clean -C "$ROOT" ls-tree --name-only "$COMMIT" -- "$CHECKS/" 2>/dev/null)" ] || exit 0
git_clean -C "$ROOT" merge-base --is-ancestor "$COMMIT" refs/remotes/origin/main 2>/dev/null \
    || { say "the station checkout is not on merged main, no check run"; exit 0; }

BUCKET="${HIMMEL_BUCKET_DIR:-}"
if [ -z "$BUCKET" ]; then
    # shellcheck source=../lib/load-dotenv.sh
    . "$LIB/load-dotenv.sh"
    # shellcheck source=../lib/user-slug.sh
    . "$LIB/user-slug.sh"
    # shellcheck source=../lib/handover-path.sh
    . "$LIB/handover-path.sh"
    load_dotenv --root "$ROOT" HANDOVER_DIR USER_SLUG
    if hroot="$(cd "$ROOT" && handover_root 2>/dev/null)" && slug="$(cd "$ROOT" && user_slug 2>/dev/null)"; then
        BUCKET="$hroot/$slug/${ROOT##*/}"
    fi
fi
[ -n "$BUCKET" ] && [ -f "$BUCKET/owed.jsonl" ] || { say "no owed ledger on this station, no check run"; exit 0; }

OWE="$ROOT/scripts/handover/chief-kit/owe.sh"
STATE="${HIMMEL_PROOF_STATE_DIR:-$HOME/.himmel/state/proof}"
LIMIT="${PROOF_CHECK_TIMEOUT:-60}"
[[ $LIMIT =~ ^[1-9][0-9]*$ ]] || LIMIT=60
NOW="${OWE_NOW_EPOCH:-}"
case "$NOW" in ''|*[!0-9]*) NOW="$(date +%s)" ;; esac
TODAY="$(jq -nr --argjson e "$NOW" '$e | todate | .[0:10]')" || exit 1
YESTERDAY="$(jq -nr --argjson e "$NOW" '$e - 86400 | todate | .[0:10]')" || exit 1
mkdir -p "$STATE/runs" || exit 1

header() { sed -n "s/^# $2: *\([^ ]*\) *\$/\1/p" "$1" | head -n 1; }

identity() {
    printf '%s' "$*" | python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'
}

recorded() { jq -e --arg i "$1" 'any(.[]; .identity == $i)' >/dev/null <<< "$ROWS"; }

chief_row() {
    bash "$OWE" add --bucket "$BUCKET" --chief proof-runner --kind step --key "$1" --identity "$2" --text "$3" \
        --metadata "$(jq -nc --arg d "$YESTERDAY" --arg a "$4" '{actor: "chief", due: $d, evidence_path: $a}')" >/dev/null
}

record_pass() {
    local key="$1" art="$2" row
    shift 2
    for row in "$@"; do
        bash "$OWE" close --bucket "$BUCKET" --chief proof-runner --id "${row%%:*}" --key "$key" \
            --proof-result PASS --proof-artifact "$art" --ticket "$key" >/dev/null || return 1
    done
}

run_ticket() {
    local key="$1" entry blob tmp rc path
    shift
    path="$CHECKS/$(printf '%s' "${key%-*}" | tr '[:upper:]' '[:lower:]')/${key##*-}.sh"
    entry="$(git_clean -C "$ROOT" ls-tree "$COMMIT" -- "$path")" || return 1
    [ -n "$entry" ] || return 0
    read -r _ _ blob _ <<< "$entry"
    tmp="$(TMPDIR="$STATE" tmpdir)" || return 1
    run_check "$key" "$blob" "$tmp" "$@"
    rc=$?
    rm -rf "$tmp"
    return "$rc"
}

run_check() {
    local key="$1" blob="$2" tmp="$3" file="$3/check.sh" latest="$STATE/runs/$1-latest.log" expires needs rc art id
    shift 3
    git_clean -C "$ROOT" cat-file blob "$blob" > "$file" || return 1
    expires="$(header "$file" expires)"
    needs="$(header "$file" needs)"
    if ! [[ $expires =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || [ -z "$needs" ]; then
        say "$key skipped: the check needs an expires and a needs line"
        return 0
    fi
    [ "$needs" = station ] || { say "$key skipped: needs $needs"; return 0; }

    exec 4<>/dev/null 8> "$latest" || { say "$key not run: its output cannot be kept"; return 1; }
    (cd "$ROOT" || exit 125
        exec bash "$LIB/look-timeout.sh" --name "$key" --log "$latest" --report "$STATE/run.look" --limit "$LIMIT" --most $((LIMIT * 5)) --grace 5 -- \
            env -i PATH="$PATH" HOME="$HOME" LANG=C TMPDIR="$tmp" PROOF_BUCKET="$BUCKET" bash "$file" <&4 >&8 2>&8 3<&- 4<&- 8>&-)
    rc=$?
    exec 4<&- 8>&-
    cat "$STATE/run.look" >> "$latest"
    art="$STATE/runs/$key-${1%%:*}-$TODAY-$(printf '%s' "$blob" | cut -c1-8)"
    case "$rc" in
        0)
            art="$art-PASS.log"
            cp "$latest" "$art" || return 1
            record_pass "$key" "$art" "$@" || { say "$key PASS could not be recorded"; return 1; }
            say "$key PASS: $# row(s) closed, output $art"
            ;;
        1)
            id="$(identity proof-fail "$key" "${1%%:*}" "$blob")" || return 1
            if recorded "$id"; then say "$key FAIL: already reported"; return 0; fi
            art="$art-FAIL.log"
            cp "$latest" "$art" || return 1
            if ! bash "$ROOT/scripts/lib/proof-comment.sh" "$key" "${1%%:*}" FAIL "$TODAY" "$art" >/dev/null \
                || ! chief_row "$key" "$id" "$key proof check FAIL: read $art, then fix the cause or re-aim the check" "$art"; then
                say "$key FAIL could not be recorded"
                return 1
            fi
            say "$key FAIL: reported, output $art"
            ;;
        *)
            [[ $TODAY > $expires ]] || { say "$key not yet (exit $rc)"; return 0; }
            id="$(identity proof-expired "$key" "$blob")" || return 1
            if recorded "$id"; then say "$key expired: already reported"; return 0; fi
            art="$art-expired.log"
            cp "$latest" "$art" || return 1
            chief_row "$key" "$id" "$key proof check is past its expires date and has no result (exit $rc): induce the event, re-aim the check or drop it by ruling" "$art" \
                || { say "$key expired could not be recorded"; return 1; }
            say "$key expired: reported, output $art"
            ;;
    esac
}

run_all() {
    local tickets failed=0
    local -a ticket
    ROWS="$(bash "$OWE" list --bucket "$BUCKET" --all --json)" || return 1
    tickets="$(jq -r '[.[] | select((.closed | not) and ((.key // "") | test("^[A-Z][A-Z0-9]*-[0-9]+$"))
            and ((.kind == "proof" and (.action // "") == "") or (.kind == "step" and .actor == "proof")))]
        | group_by(.key)[] | [.[0].key, (map(select(.kind == "proof")) + map(select(.kind != "proof")) | map(.id + ":" + .kind) | join(" "))]
        | join(" ")' <<< "$ROWS")" || return 1
    [ -n "$tickets" ] || return 0
    while read -r -a ticket <&3; do
        run_ticket "${ticket[@]}" || failed=1
    done 3<<< "$tickets"
    return "$failed"
}

with_lock "$STATE/run.lock" run_all

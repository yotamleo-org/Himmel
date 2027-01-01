#!/usr/bin/env bash
set -uo pipefail

HERE="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(CDPATH='' cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh"
# shellcheck source=../lib/jira-cli-path.sh
. "$REPO/scripts/lib/jira-cli-path.sh"
# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh"
# shellcheck source=../lib/resolve-node.sh
. "$REPO/scripts/lib/resolve-node.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""

KEY_RE='^[A-Z][A-Z0-9]*-[0-9]+$'
SPEC_LINE_RE='(SPEC ok|SPEC-STALE|NO-SPEC|SPEC-NEEDS-OPERATOR|SPEC-SIGNER-UNKNOWN)'

usage() {
    cat <<'USAGE'
usage: sign-launch.sh list   [--bucket <dir>]
USAGE
}
bad_usage() { usage >&2; exit 2; }

run_bash() { local f="$1"; shift; bash "$f" "$@" 9>&-; }
jira() {
    local key="$1"
    shift
    if [ -n "${SIGN_LAUNCH_JIRA:-}" ]; then run_bash "$SIGN_LAUNCH_JIRA" "$@"; else jira_cli_run "$key" "$@" 9>&-; fi
}


mirror_dir() {
    (. "$REPO/scripts/lib/jira-project.sh" 2>/dev/null && jira_mirror_dir 2>/dev/null) || true  # swallow-ok: no mirror path means no closed-key filter
}


spec_check_cli() {
    local key="$1" cli node_bin mirror cmd
    cli="$(jira_cli_path)" || return 1
    case "$cli" in
        *.js) node_bin="$(resolve_node)" || return 1; cmd=("$node_bin" "$cli") ;;
        *) cmd=("$cli") ;;
    esac
    mirror="$(mirror_dir)"
    JIRA_PROJECT_KEY="${key%%-*}" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "${SIGN_LAUNCH_SPEC_TIMEOUT:-30}"} "${cmd[@]}" release spec-check ${mirror:+--mirror "$mirror"} "$@" 9>&-
}

spec_check() {
    local probe="${SIGN_LAUNCH_SPEC_CHECK:-${HIMMEL_DOCTOR_SPEC_CHECK_PROBE:-}}"
    if [ -n "$probe" ]; then run_bash "$probe" "$@"; return; fi
    if [ -z "${SIGN_LAUNCH_JIRA:-}" ]; then spec_check_cli "$@"; return; fi
    jira "$1" release spec-check "$@"
}


key_closed() {
    local st
    [ -n "$2" ] && [ -r "$2/$1.md" ] || return 1
    st="$(sed -n '2,/^---[[:space:]]*$/p' "$2/$1.md" | sed -n 's/^status:[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -n 1)"
    case "$st" in Done | Closed | "wont do" | "Won't Do") return 0 ;; esac
    return 1
}

bullets_of() {
    awk '
        /^ ? ? ?(```|~~~)/ {
            d = $0; sub(/^ +/, "", d); c = substr(d, 1, 1); n = 0
            while (substr(d, n + 1, 1) == c) n++
            if (fence == "") { if (c != "`" || index(substr(d, n + 1), "`") == 0) { fence = c; flen = n } }
            else if (c == fence && n >= flen && substr(d, n + 1) ~ /^[ \t]*$/) fence = ""
            next
        }
        fence != "" { next }
        /^## / { r = ($0 ~ /^## Results([^A-Za-z0-9]|$)/); next }
        r && /^- ([0-9][0-9]?:[0-9][0-9][ \t]+)?(\*\*)?(WRAPPED|HALTED)([^A-Za-z0-9]|$)/ { pend = "" }
        r && /^- ([0-9][0-9]?:[0-9][0-9][ \t]+)?(\*\*)?(LIVE|WRAPPED|FINDING)(\*\*)?[ \t]+—[ \t]+(\*\*)?READY-TO-SIGN/ { pend = pend $0 "\n" }
        END { printf "%s", pend }' "$1" 2>/dev/null
}

field_of() { sed -nE "s/.*(^|[[:space:]])$1=([^[:space:]]+).*/\\2/p" <<<"$2" | head -n 1; }

scan_bucket() {
    local b="$1" out="$2" doc stem bl keys k valid
    : > "$out"
    while IFS= read -r doc; do
        case "${doc##*/}" in *-chief.md | *.triage.md) continue ;; esac
        [ -r "$doc" ] || { printf 'UNREAD\t%s\t-\t-\n' "$doc" >> "$out"; continue; }
        stem="${doc##*/}"; stem="${stem%.md}"
        while IFS= read -r bl; do
            [ -n "$bl" ] || continue
            keys="$(sed -nE 's/.*(^|[[:space:]])keys=([^[:space:]]+).*/\2/p' <<<"$bl")"
            if [ -z "$keys" ] && [[ $stem =~ ^([A-Z][A-Z0-9]*-[0-9]+)- ]]; then keys="${BASH_REMATCH[1]}"; fi
            valid=""
            for k in $(printf '%s' "$keys" | tr ',' ' '); do
                [[ $k =~ $KEY_RE ]] && valid="${valid:+$valid,}$k"
            done
            if [ -z "$valid" ]; then printf 'NOKEY\t%s\t-\t-\n' "$doc" >> "$out"; continue; fi
            for k in $(printf '%s' "$valid" | tr ',' ' '); do
                printf '%s\t%s\t%s\t%s\n' "$k" "$doc" "$valid" "$bl" >> "$out"
            done
        done <<<"$(bullets_of "$doc")"
    done < <(LC_ALL=C ls "$b"/*.md 2>/dev/null)
}

list_bucket() {
    local b="$1" w mirror="" k doc keys bl spec plan sr pr ss ps line n multi_seen=" " sub nokey owned open_rows
    local unread=""
    [ -d "$b" ] || { echo "sign-launch: no bucket $b" >&2; return 2; }
    w="$(tmpdir)" || return 1
    mirror="$(mirror_dir)"
    scan_bucket "$b" "$w/all"
    LC_ALL=C awk -F'\t' '
        function pay(s,   i, m, o) { for (i = 1; i <= NP; i++) { o = o "|"; if (match(s, "(^|[ \t])" nm[i] "=[^ \t]+")) { m = substr(s, RSTART, RLENGTH); sub(/^[ \t]/, "", m); o = o m } } return o }
        BEGIN { NP = split("spec plan spec-return plan-return spec-sha plan-sha route", nm, " ") }
        $1 == "NOKEY" || $1 == "UNREAD" { next }
        { k = $1; d = $2; if (!((k, d) in p)) { nd[k]++; dl[k, nd[k]] = d }
          p[k, d] = pay(substr($0, length($1 $2 $3) + 4)); r[k, d] = $0; if (!(k in seen)) { seen[k] = 1; order[++nk] = k } }
        END { for (i = 1; i <= nk; i++) { k = order[i]; bad = 0
                  for (j = 2; j <= nd[k]; j++) if (p[k, dl[k, j]] != p[k, dl[k, 1]]) bad = 1
                  if (!bad) { print r[k, dl[k, 1]]; continue }
                  ds = ""; for (j = 1; j <= nd[k]; j++) ds = ds (j > 1 ? " " : "") dl[k, j]
                  printf "%s\t-\t-\tCONFLICT:%s\n", k, ds } }' "$w/all" \
        | LC_ALL=C sort -s -t "$(printf '\t')" -k1,1 > "$w/kept"
    : > "$w/open"
    while IFS="$(printf '\t')" read -r k doc keys bl; do
        key_closed "$k" "$mirror" || printf '%s\t%s\t%s\t%s\n' "$k" "$doc" "$keys" "$bl" >> "$w/open"
    done < "$w/kept"
    if [ -s "$w/open" ]; then
        # shellcheck disable=SC2046  # the keys are validated words
        spec_check $(cut -f1 "$w/open" | LC_ALL=C sort -u) > "$w/sc" 2>/dev/null
        [ "$?" -le 1 ] || unread="spec-check could not be run"
        while IFS= read -r k; do
            grep -qE "^$SPEC_LINE_RE $k( |\$)" "$w/sc" 2>/dev/null || unread="spec-check printed no line for $k"
        done < <(cut -f1 "$w/open" | LC_ALL=C sort -u)
        if [ -n "$unread" ]; then echo "sign-launch: UNREAD $unread" >&2; rm -rf "$w"; return 1; fi
    fi
    open_rows="$(cat "$w/open")"
    while [ -n "$open_rows" ] && IFS="$(printf '\t')" read -r k doc keys bl; do
        line="$(grep -E "^$SPEC_LINE_RE $k( |\$)" "$w/sc" | head -n 1)"
        case "$line" in
            "SPEC-STALE "*) printf 'STALE %s\n' "$k"; continue ;;
            "NO-SPEC "*) ;;
            *) continue ;;
        esac
        case "$bl" in CONFLICT:*) printf 'CONFLICT %s %s\n' "$k" "${bl#CONFLICT:}"; continue ;; esac
        case "$keys" in
            *,*)
                case "$multi_seen" in *" $doc|$keys "*) continue ;; esac
                multi_seen="$multi_seen$doc|$keys "
                sub=""
                owned="$(D="$doc" K="$keys" awk -F'\t' '$2 == ENVIRON["D"] && $3 == ENVIRON["K"] { print $1 }' <<<"$open_rows")"
                for n in $(printf '%s' "$keys" | tr ',' ' '); do
                    if grep -qxF "$n" <<<"$owned" && grep -qE "^NO-SPEC $n( |\$)" "$w/sc"; then sub="${sub:+$sub,}$n"; fi
                done
                printf 'MULTI %s %s\n' "$sub" "$doc"
                continue ;;
        esac
        case "$(field_of route "$bl")" in spec-review) printf 'REVIEW %s %s\n' "$k" "$doc"; continue ;; esac
        spec="$(field_of spec "$bl")"; plan="$(field_of plan "$bl")"; sr="$(field_of spec-return "$bl")"
        pr="$(field_of plan-return "$bl")"; ss="$(field_of spec-sha "$bl")"; ps="$(field_of plan-sha "$bl")"
        if [ -z "$spec" ] || [ -z "$plan" ] || [ -z "$sr" ] || [ -z "$pr" ] || [ -z "$ss" ] || [ -z "$ps" ]; then
            printf 'NOFILES %s %s\n' "$k" "$doc"; continue
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tspec\n' "$k" "$doc" "$spec" "$plan" "$sr" "$pr" "$ss" "$ps"
    done <<<"$open_rows"
    nokey="$(awk -F'\t' '$1 == "NOKEY" || $1 == "UNREAD" { print $1 " " $2 }' "$w/all")"
    [ -z "$nokey" ] || printf '%s\n' "$nokey"
    rm -rf "$w"
}

cmd_list() {
    local bucket="" root b rc=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --bucket) [ "$#" -ge 2 ] || bad_usage; bucket="$2"; shift 2 ;;
            *) bad_usage ;;
        esac
    done
    [ -z "$bucket" ] || { list_bucket "$bucket"; return $?; }
    [ -z "${HIMMEL_BUCKET_DIR:-}" ] || { list_bucket "$HIMMEL_BUCKET_DIR"; return $?; }
    root="$(handover_root)" || { echo "sign-launch: no handover root" >&2; return 2; }
    for b in "$root"/*/himmel; do
        [ -d "$b" ] || continue
        list_bucket "$b" || rc=$?
    done
    return "$rc"
}

verb="${1:-}"
[ "$#" -eq 0 ] || shift
case "$verb" in
    list) cmd_list "$@"; exit $? ;;
    *) bad_usage ;;
esac

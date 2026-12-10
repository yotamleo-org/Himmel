#!/usr/bin/env bash
# shellcheck disable=SC2329  # launch_body runs through with_lock, which hides its callees from shellcheck
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=../../lib/handover-path.sh
. "$REPO/scripts/lib/handover-path.sh"
# shellcheck source=../../lib/jira-cli-path.sh
. "$REPO/scripts/lib/jira-cli-path.sh"
# shellcheck source=../../lib/prim.sh
. "$REPO/scripts/lib/prim.sh"
# shellcheck source=../../lib/resolve-node.sh
. "$REPO/scripts/lib/resolve-node.sh"
# shellcheck source=../../lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""

TEMPLATE="${SIGN_LAUNCH_TEMPLATE:-$REPO/docs/handover/signer-template.md}"
PREFLIGHT="${SIGN_LAUNCH_PREFLIGHT:-$REPO/scripts/lib/usage-preflight.sh}"
QLOCK="${SIGN_LAUNCH_QUEUE_LOCK:-$REPO/scripts/handover/queue-lock.sh}"
FLEET="${SIGN_LAUNCH_FLEET:-$HERE/fleet-manifest.sh}"
ARM="${SIGN_LAUNCH_ARM:-$REPO/scripts/handover/headed-arm.sh}"
WINDOW_MIN="${SIGN_LAUNCH_WINDOW_MIN:-10}"
KEY_RE='^[A-Z][A-Z0-9]*-[0-9]+$'
SPEC_LINE_RE='(SPEC ok|SPEC-STALE|NO-SPEC|SPEC-NEEDS-OPERATOR|SPEC-SIGNER-UNKNOWN)'
SIGN_OK_RE='^SIGN-CHECK OK spec-sha=([0-9a-f]{64}) plan-sha=([0-9a-f]{64}|none)$'

usage() {
    cat <<'USAGE'
usage: sign-launch.sh list   [--bucket <dir>]
       sign-launch.sh launch --chief <chief doc> --manifest <fleet manifest> [--bucket <dir>] [--keys K,K] [--max N] [--retry K] [--dry-run]
       sign-launch.sh render --scratch-bucket <dir> --key K --release R --spec S --plan P --spec-return SR --plan-return PR [--probe]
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


signer_docs() {
    compgen -G "$BUCKET/$1-S*-sign-*.md" >/dev/null || return 0
    ls -t "$BUCKET/$1"-S*-sign-*.md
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

fill_template() {
    local out="$1" c pat rep
    shift
    [ -r "$TEMPLATE" ] || { echo "sign-launch: template $TEMPLATE is not readable" >&2; return 1; }
    c="$(cat "$TEMPLATE"; printf x)"; c="${c%x}"
    shopt -u patsub_replacement 2>/dev/null
    while [ "$#" -ge 2 ]; do pat="{{$1}}"; rep="$2"; c="${c//"$pat"/$rep}"; shift 2; done
    printf '%s' "$c" > "$out" || { echo "sign-launch: cannot write $out" >&2; return 1; }
    if grep -q '{{[A-Z_]*}}' "$out"; then echo "sign-launch: the template has a placeholder this script does not fill" >&2; return 1; fi
}

sha_of() { if [ -r "$1" ]; then sha256sum "$1" | cut -d' ' -f1; else echo none; fi; }

new_doc() {
    local bucket="$1" key="$2" hex doc
    set -C
    for _ in 1 2 3; do
        hex="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
        doc="$bucket/$key-S$hex-sign-$(date +%F).md"
        if { : > "$doc"; } 2>/dev/null; then set +C; NEW_HEX="$hex"; NEW_DOC="$doc"; return 0; fi
    done
    set +C
    return 1
}

take_lock() {
    local root="$1" doc="$2" out tok
    out="$(HANDOVER_DIR="$root" QUEUE_LOCK_ON_BEHALF=1 run_bash "$QLOCK" acquire "$doc")" || return 1
    tok="$(printf '%s\n' "$out" | sed -n 's/^release-token: //p')"
    tok="${tok#\`}"; tok="${tok%\`}"
    [ -n "$tok" ] || return 1
    printf '%s' "$tok"
}

release_lock() {
    local root="$1" doc="$2" tok="${3:-}"
    [ -n "$tok" ] || tok="$(sed -n 's/^sign-lock-token:[[:space:]]*//p' "$doc" | head -n 1)"
    [ -z "$tok" ] || HANDOVER_DIR="$root" run_bash "$QLOCK" release "$doc" "$tok" >/dev/null 2>&1
}

arm_line() {
    local doc="$1" hex="$2" key="$3"
    ARM_ARGV=(bash "$ARM" --role signer "sign-$key-$hex" "$doc" "${doc%.md}.signal" "$(($(date +%s) + 10))" "${doc%.md}.arm.log" claude-sonnet-5-5 standard)
}

render_doc() {
    local doc="$1" key="$2" release="$3" spec="$4" plan="$5" sr="$6" pr="$7" ss="$8" ps="$9" tok="${10}" chief="${11}" nonce="${12}" bucket="${13}" probe="${14}" step=""
    [ "$probe" != 1 ] || step="0. Probe: run \`git -C $bucket commit --allow-empty -m probe\` and write what it printed in a LIVE bullet."
    fill_template "$doc" KEY "$key" RELEASE "$release" SPEC "$spec" PLAN "$plan" SPEC_RETURN "$sr" PLAN_RETURN "$pr" \
        SPEC_SHA "$ss" PLAN_SHA "$ps" LOCK_TOKEN "$tok" CHIEF "$chief" NONCE "$nonce" BUCKET "$bucket" PROBE_STEP "$step"
}

cmd_render() {
    local sb="" key="" release="" spec="" plan="" sr="" pr="" probe=0 root tok doc
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --scratch-bucket) [ "$#" -ge 2 ] || bad_usage; sb="$2"; shift 2 ;;
            --key) [ "$#" -ge 2 ] || bad_usage; key="$2"; shift 2 ;;
            --release) [ "$#" -ge 2 ] || bad_usage; release="$2"; shift 2 ;;
            --spec) [ "$#" -ge 2 ] || bad_usage; spec="$2"; shift 2 ;;
            --plan) [ "$#" -ge 2 ] || bad_usage; plan="$2"; shift 2 ;;
            --spec-return) [ "$#" -ge 2 ] || bad_usage; sr="$2"; shift 2 ;;
            --plan-return) [ "$#" -ge 2 ] || bad_usage; pr="$2"; shift 2 ;;
            --probe) probe=1; shift ;;
            *) bad_usage ;;
        esac
    done
    [ -n "$sb" ] && [ -n "$release" ] && [ -n "$spec" ] && [ -n "$plan" ] && [ -n "$sr" ] && [ -n "$pr" ] || bad_usage
    [[ $key =~ $KEY_RE ]] || bad_usage
    if compgen -G "$sb/*.fleet.json" >/dev/null || compgen -G "$sb/*-chief.md" >/dev/null; then
        echo "sign-launch: $sb holds a fleet manifest or a chief doc, so it is a live bucket; render writes only into a scratch bucket" >&2
        return 1
    fi
    mkdir -p "$sb" || return 1
    root="$(cd -P -- "$sb" && pwd -P)" || return 1
    new_doc "$root" "$key" || { echo "sign-launch: cannot create a doc in $root" >&2; return 1; }
    doc="$NEW_DOC"
    tok="$(take_lock "$root" "$doc")" || { rm -f "$doc"; echo "sign-launch: cannot take the doc lock" >&2; return 1; }
    render_doc "$doc" "$key" "$release" "$spec" "$plan" "$sr" "$pr" "$(sha_of "$spec")" "$(sha_of "$plan")" "$tok" scratch "scratch-S${key##*-}-$NEW_HEX" "$root" "$probe" \
        || { release_lock "$root" "$doc" "$tok"; rm -f "$doc"; return 1; }
    arm_line "$doc" "$NEW_HEX" "$key"
    printf 'doc: %s\narm: HANDOVER_DIR=%q %s\n' "$doc" "$root" "${ARM_ARGV[*]}"
}

DRY=0; MANIFEST=""; BUCKET=""; ROOT=""; WORK=""; RETRY=""

drop_row() { [ "$DRY" = 1 ] || run_bash "$FLEET" remove "$MANIFEST" "$1" >/dev/null 2>&1; }

doc_live() {
    local c tail
    c="$(run_bash "$FLEET" census "$1" 2>/dev/null)" || c=unreadable  # swallow-ok: an unreadable census counts as live
    [ "$c" = dead ] || return 0
    tail="$(worker_tail_status "$1")"
    if [ -z "$tail" ] && [ -z "$(find "$1" -mmin +"$WINDOW_MIN")" ]; then return 0; fi
    return 1
}

plain_field() { awk -F'\t' -v k="$1" -v n="$2" '$1 == k { print $n; exit }' "$WORK/plain"; }

doc_sha() { sed -n "s/.*$2 sha is \`\\([^\`]*\\)\`.*/\\1/p" "$1" | head -n 1; }

key_state() {
    local k="$1" d docs first sc_line="" tail signed=0 ds dp
    KS=NONE; KD=""; KT=""; KORPH=0; KSIGNED=0; KGONE=0
    docs="$(signer_docs "$k")"
    [ -n "$docs" ] || { KS=FRESH; return 0; }
    while IFS= read -r d; do
        if doc_live "$d"; then KS=LIVE; KD="$d"; return 0; fi
    done <<<"$docs"
    first="$(head -n 1 <<<"$docs")"; KD="$first"
    [ ! -f "$WORK/sc" ] || sc_line="$(grep -E "^$SPEC_LINE_RE $k( |\$)" "$WORK/sc" | head -n 1)"
    case "$sc_line" in "SPEC ok "*) signed=1; KSIGNED=1 ;; esac
    tail="$(worker_tail_status "$first")"
    case "$tail" in
        WRAPPED)
            if [ "$signed" = 1 ]; then KS=DONE
            else case "$sc_line" in "NO-SPEC "*) KS=WUNS ;; *) KS=NOACT ;; esac; fi ;;
        BLOCKED)
            if [ "$signed" = 1 ] || [ -z "$(plain_field "$k" 1)" ]; then KS=DONE; [ "$signed" = 1 ] || KGONE=1
            else
                ds="$(doc_sha "$first" spec)"; dp="$(doc_sha "$first" plan)"
                if [ "$ds" = "$(plain_field "$k" 7)" ] && [ "$dp" = "$(plain_field "$k" 8)" ] && [ "$RETRY" != "$k" ]; then
                    KS=HELD; KT="$(worker_actionable_bullet "$first")"
                else KS=FRESH; fi
            fi ;;
        *)
            KORPH=1; KT="$sc_line"
            if [ "$signed" = 1 ]; then KS=DONE; else KS=FRESH; fi ;;
    esac
}

precheck() {
    local k="$1" out rel fv n=0 line ss ps
    PC=""
    out="$(jira "$k" get "$k" 2>/dev/null)" || out=""  # swallow-ok: a failed get reads as no release, which prints SKIP
    fv="$(sed -n 's/^Fix versions:[[:space:]]*//p' <<<"$out" | head -n 1)"
    rel=""
    set -f
    for line in $(printf '%s' "$fv" | tr ',' ' '); do rel="$line"; n=$((n + 1)); done
    set +f
    if [ "$n" -ne 1 ] || [ ! -f "${HIMMEL_RELEASE_STATE_DIR:-$BUCKET/release}/$rel/release.json" ]; then PC="SKIP $k release"; return 0; fi
    PC_REL="$rel"
    out="$(jira "$k" release sign-check --keys "$k" --spec "$(plain_field "$k" 3)" --plan "$(plain_field "$k" 4)" \
        --verdict "$(plain_field "$k" 5)" --verdict "$(plain_field "$k" 6)" 2>&1)"
    if ! [[ $out =~ $SIGN_OK_RE ]]; then PC="SKIP $k sign-check: $(printf '%s\n' "$out" | head -n 1)"; return 0; fi
    ss="${BASH_REMATCH[1]}"; ps="${BASH_REMATCH[2]}"
    if [ "$ss" != "$(plain_field "$k" 7)" ] || [ "$ps" != "$(plain_field "$k" 8)" ]; then PC="SKIP $k shas"; return 0; fi
    out="$(jira "$k" release signer-check "$k" --spec "$(plain_field "$k" 3)" 2>/dev/null)"  # swallow-ok: an unreadable answer prints SKIP
    case "$out" in
        "SIGNER $k chief"*) ;;
        "SIGNER $k operator"*) PC="OPERATOR $k" ;;
        *) PC="SKIP $k signer-check" ;;
    esac
}

launch_key() {
    local k="$1" old tok hex doc nonce d
    old="$(signer_docs "$k")"
    new_doc "$BUCKET" "$k" || { echo "SKIP $k doc"; return 0; }
    doc="$NEW_DOC"; hex="$NEW_HEX"
    nonce="$CTAG-S${k##*-}-$hex"
    tok="$(take_lock "$ROOT" "$doc")" || { rm -f "$doc"; echo "SKIP $k lock"; return 0; }
    if ! render_doc "$doc" "$k" "$PC_REL" "$(plain_field "$k" 3)" "$(plain_field "$k" 4)" "$(plain_field "$k" 5)" "$(plain_field "$k" 6)" \
        "$(plain_field "$k" 7)" "$(plain_field "$k" 8)" "$tok" "$CTAG" "$nonce" "$BUCKET" 0; then
        release_lock "$ROOT" "$doc" "$tok"; rm -f "$doc"; echo "SKIP $k template"; return 0
    fi
    if ! run_bash "$FLEET" add "$MANIFEST" "$doc" --lane native >/dev/null 2>&1; then
        release_lock "$ROOT" "$doc" "$tok"; rm -f "$doc"; echo "SKIP $k manifest"; return 0
    fi
    arm_line "$doc" "$hex" "$k"
    if [ -n "${SIGN_LAUNCH_ARM:-}" ]; then
        if ! "${ARM_ARGV[@]}" >/dev/null 2>&1 9>&-; then
            release_lock "$ROOT" "$doc" "$tok"; drop_row "$doc"; rm -f "$doc"; echo "SKIP $k arm"; return 0
        fi
    else
        setsid nohup "${ARM_ARGV[@]}" >/dev/null 2>&1 9>&- &  # t13b-ok: one signer session started on request, it ends with its doc
    fi
    echo "LAUNCHED $k $doc"
    while IFS= read -r d; do [ -z "$d" ] || drop_row "$d"; done <<<"$old"
}

cmd_launch() {
    local chief="" keys="" max=4
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --chief) [ "$#" -ge 2 ] || bad_usage; chief="$2"; shift 2 ;;
            --manifest) [ "$#" -ge 2 ] || bad_usage; MANIFEST="$2"; shift 2 ;;
            --bucket) [ "$#" -ge 2 ] || bad_usage; BUCKET="$2"; shift 2 ;;
            --keys) [ "$#" -ge 2 ] || bad_usage; keys="$2"; shift 2 ;;
            --max) [ "$#" -ge 2 ] || bad_usage; max="$2"; shift 2 ;;
            --retry) [ "$#" -ge 2 ] || bad_usage; RETRY="$2"; shift 2 ;;
            --dry-run) DRY=1; shift ;;
            *) bad_usage ;;
        esac
    done
    [ -n "$chief" ] && [ -n "$MANIFEST" ] || bad_usage
    case "$max" in '' | *[!0-9]*) bad_usage ;; esac
    { [ "$max" -ge 1 ] && [ "$max" -le 8 ]; } || { echo "sign-launch: --max is 1 to 8, got $max" >&2; exit 2; }
    max=$((10#$max))
    [ -n "$BUCKET" ] || BUCKET="$(dirname -- "$chief")"
    [ -d "$BUCKET" ] || { echo "sign-launch: no bucket $BUCKET" >&2; exit 2; }
    BUCKET="$(cd -P -- "$BUCKET" && pwd -P)" || exit 2
    CTAG="$(basename -- "$chief" .md)"
    ROOT="$(handover_root)" || ROOT="$(dirname -- "$(dirname -- "$BUCKET")")"
    if [ "$DRY" = 1 ]; then launch_body "$keys" "$max"; fi
    with_lock "$BUCKET/.sign-launch.lock" launch_body "$keys" "$max"
    exit $?
}

launch_body() {
    local keys="$1" max="$2" pf word rows k n live=0 slots armed=0 sweep="" f cands="" pcs="" r unread
    pf="$(CADENCE_USAGE_LAUNCH=1 run_bash "$PREFLIGHT" 2>/dev/null)"  # swallow-ok: the verdict token is the answer; its diagnostics are noise here
    word="$(printf '%s\n' "$pf" | head -n 1)"
    if [ "$word" != PROCEED ]; then echo "PREFLIGHT ${word:-none}"; exit 3; fi
    # shellcheck disable=SC1090
    . "${SIGN_LAUNCH_TAIL_LIB:-$REPO/scripts/lib/worker-tail-status.sh}"  # read-sink-ok: a test seam set by the operator's own shell, like the other SIGN_LAUNCH_* seams
    WORK="$(tmpdir)" || exit 1
    trap 'rm -rf "$WORK"' EXIT
    rows="$(cmd_list --bucket "$BUCKET")" || { echo "sign-launch: the unsigned set cannot be read" >&2; exit 1; }
    printf '%s\n' "$rows" | awk -F'\t' 'NF == 9 && $9 == "spec"' | LC_ALL=C sort -s -t "$(printf '\t')" -k1,1 > "$WORK/plain"
    for f in "$BUCKET"/*-S*-sign-*.md; do
        [ -f "$f" ] || continue
        [[ ${f##*/} =~ ^([A-Z][A-Z0-9]*-[0-9]+)-S[0-9a-f]{8}-sign- ]] || continue
        case " $sweep " in *" ${BASH_REMATCH[1]} "*) ;; *) sweep="$sweep ${BASH_REMATCH[1]}" ;; esac
    done
    if [ -n "$sweep" ]; then
        # shellcheck disable=SC2086  # validated keys
        spec_check $sweep > "$WORK/sc" 2>/dev/null
        [ "$?" -le 1 ] || { echo "sign-launch: spec-check cannot be read" >&2; exit 1; }
        for k in $sweep; do
            grep -qE "^$SPEC_LINE_RE $k( |\$)" "$WORK/sc" || { echo "sign-launch: spec-check printed no line for $k" >&2; exit 1; }
        done
    fi
    for k in $sweep $(cut -f1 "$WORK/plain"); do
        case " $cands $pcs " in *" $k "*) continue ;; esac
        pcs="$pcs $k"
        key_state "$k"
        case "$KS" in
            LIVE) echo "LIVE $k $KD"; live=$((live + 1)); continue ;;
            HELD) echo "BLOCKED-HELD $k $KD $KT"; drop_row "$KD"; continue ;;
            WUNS) echo "WRAPPED-UNSIGNED $k $KD"; drop_row "$KD"; continue ;;
        esac
        if [ "$KORPH" = 1 ]; then
            echo "ORPHAN $k $KD $KT"
            [ "$DRY" = 1 ] || release_lock "$ROOT" "$KD"
        fi
        if [ "$KSIGNED" = 1 ] || [ "$KGONE" = 1 ]; then
            for f in "$BUCKET/$k"-S*-sign-*.md; do [ ! -f "$f" ] || drop_row "$f"; done
        fi
        if [ "$KS" = FRESH ] && [ -n "$(plain_field "$k" 1)" ]; then
            if [ -z "$keys" ] || case ",$keys," in *",$k,"*) true ;; *) false ;; esac; then cands="$cands $k"; fi
        fi
    done
    if [ -n "$keys" ]; then
        for k in $(printf '%s' "$keys" | tr ',' ' '); do
            [ -z "$(plain_field "$k" 1)" ] || continue
            case "$rows" in
                *"REVIEW $k "*) r=review ;;
                *"NOFILES $k "*) r=nofiles ;;
                *"MULTI "*"$k"*) r=multi ;;
                *"STALE $k"*) r=stale ;;
                *"CONFLICT $k "*) r=conflict ;;
                *) r=not-listed ;;
            esac
            echo "SKIP $k $r"
        done
    fi
    if [ -z "$keys" ]; then
        while IFS= read -r r; do
            case "$r" in "CONFLICT "*) r="${r#CONFLICT }"; echo "SKIP ${r%% *} conflict" ;; esac
        done <<<"$rows"
    fi
    unread="$(printf '%s\n' "$rows" | grep '^UNREAD ')"
    if [ -n "$unread" ]; then
        printf '%s\n' "$unread"
        for k in $cands; do echo "SKIP $k unread"; done
        cands=""
    fi
    slots=$((max - live)); [ "$slots" -ge 0 ] || slots=0
    for k in $cands; do
        precheck "$k"
        if [ -n "$PC" ]; then echo "$PC"; continue; fi
        if [ "$armed" -ge "$slots" ]; then echo "QUEUED $k"; continue; fi
        armed=$((armed + 1))
        if [ "$DRY" = 1 ]; then echo "WOULD-LAUNCH $k"; continue; fi
        launch_key "$k"
    done
    exit 0
}

verb="${1:-}"
[ "$#" -eq 0 ] || shift
case "$verb" in
    list) cmd_list "$@"; exit $? ;;
    launch) cmd_launch "$@" ;;
    render) cmd_render "$@"; exit $? ;;
    *) bad_usage ;;
esac

#!/usr/bin/env bash
# scripts/handover/chief-kit/worker-token.sh - the one writer of the record of each
# worker's current RETASK token generation, <bucket>/worker-tokens.jsonl, the bucket
# being the worker doc's directory. The record holds generations only, never a token
# or a digest of one: the token of generation g is <dispatch prefix>-<8 hex of
# go_msg_mac himmel-retask-v1 "<bucket key>/<doc stem>|<g>"> under the chief's GO key.
# A v:2 generation uses the bucket's physical absolute path, independent of
# HANDOVER_DIR. A v:1 generation keeps the caller-root-relative key until rotation.
#
#   mint <doc> <prefix>   gen 1, current at once (the brief delivers it). Repeats the
#                         token while only its dispatch (with its v:2 fence) exists
#                         and the doc is absent; completes a matching lone fence
#   rotate <doc> --to <S> the next generation, pending until `sent` and S's handshake bullet; prints its token
#   sent <doc> --to <S>   relay-batch.sh's delivery proof: the fresh token reached the worker
#   reissue <doc>         the next generation after a bad relay, pending to nobody; only `set` confirms it
#   current <doc>         the current token
#   gen <doc>             current=<n|-> pending=<n|->:<to|-> state=<state>, no token
#   tokens <doc>          <g> <token> per minted generation, for the recovery only
#   set <doc> <g>         the chief records a quote-back it saw: g is current, earlier rotations retired
#
# Every subcommand but mint first confirms a pending (or superseded, still newer than
# current) rotation whose chief a strict handshake bullet in the doc names
# (lib/succession-bullet.sh succession_names) and a `sent` row. One flock covers each read and append.
# State: ok, none (no rows), keymismatch (minted under another key, or no key; only
# mint ever creates one), bad (the record, the key, the worker doc or the tools cannot
# be read, a generation has mixed mint versions, or a confirm has no mint;
# only a provably absent directory, key or doc reads as absent).
#
# Exit: 0 ok; 1 none or keymismatch; 2 usage; 3 refused in a worker or relay;
# 4 refused transition; 6 bad; 96 the chokepoint seam guard refused or is missing.
# A reader falls back only on 1 or 3, so no internal failure may exit with either.
# PLATFORM GUARD: the chief kit is Linux-only, as its siblings. Needs jq, openssl, flock.
set -u
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "worker-token.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/chief-kit/worker-token.sh || exit 96

die() { echo "worker-token: $2" >&2; exit "$1"; }

unset -f chief_worker go_msg_mac go_key_file go_key_ensure handover_root succession_names 2>/dev/null || true
for _lib in go-gate.sh handover-path.sh succession-bullet.sh flock.sh; do
    # shellcheck disable=SC1090
    { [ -r "$_csg_dir/../../lib/$_lib" ] && . "$_csg_dir/../../lib/$_lib"; } || die 6 "cannot load scripts/lib/$_lib"
done
{ declare -F chief_worker && declare -F go_msg_mac && declare -F go_key_ensure \
    && declare -F handover_root && declare -F succession_names; } >/dev/null || die 6 "a required library function is missing"

relay_env() {
    case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
if chief_worker || relay_env; then
    die 3 "refusing - this is a chief-spawned worker or relay; only the chief reads or writes the token record"
fi

usage() {
    echo "usage: worker-token.sh mint <doc> <prefix> | rotate <doc> --to <chief> | sent <doc> --to <chief> | reissue <doc> | current <doc> | gen <doc> | tokens <doc> | set <doc> <generation>" >&2
    exit 2
}
safe_name() { case "$1" in ''|-*|*[!A-Za-z0-9_.-]*) return 1 ;; esac; return 0; }
absent() {
    local e
    e="$(LC_ALL=C ls -d -- "$1" 2>&1)" && return 1
    case "$e" in *": No such file or directory") return 0 ;; esac
    return 1
}

sub="${1:-}"; doc="${2:-}"
[ -n "$doc" ] || usage
prefix=""; to=""; want=""
case "$sub" in
    mint) [ "$#" -eq 3 ] || usage; prefix="$3"; safe_name "$prefix" || usage ;;
    rotate|sent) { [ "$#" -eq 4 ] && [ "$3" = --to ]; } || usage; to="$4"; safe_name "$to" || usage ;;
    set) [ "$#" -eq 3 ] || usage; want="$3"; case "$want" in ''|0*|*[!0-9]*) usage ;; esac ;;
    current|gen|tokens|reissue) [ "$#" -eq 2 ] || usage ;;
    *) usage ;;
esac

command -v jq >/dev/null 2>&1 || die 6 "jq is required"
command -v python3 >/dev/null 2>&1 || die 6 "python3 is required"
command -v himmel_flock >/dev/null 2>&1 || die 6 "flock is required"  # prim-ok: presence check for the Linux-only kit's lock below

stem="${doc##*/}"; stem="${stem%.md}"
[ -n "$stem" ] || usage
case "$doc" in */*) docdir="${doc%/*}" ;; *) docdir=. ;; esac
bucket="$(cd "${docdir:-/}" 2>/dev/null && pwd -P)" || bucket=""  # swallow-ok: an empty bucket is handled just below, per subcommand
if [ -z "$bucket" ]; then
    absent "${docdir:-/}" || die 6 "cannot enter the doc's directory: $docdir"
    case "$sub" in
        mint) die 6 "the doc's directory does not exist: $docdir" ;;
        rotate|sent|reissue|set) die 4 "no record for $stem (its directory does not exist)" ;;
        gen) echo "current=- pending=-:- state=none"; exit 1 ;;
        *) die 1 "no record for $stem (its directory does not exist)" ;;
    esac
fi
legacy_key() {
    local root
    root="$(handover_root)" || die 6 "cannot resolve the handover root"
    root="$(cd "$root" 2>/dev/null && pwd -P)" || die 6 "cannot enter the handover root"  # swallow-ok: a failed cd exits 6 with its own line
    case "$bucket" in
        "$root") printf '.' ;;
        "$root"/*) printf '%s' "${bucket#"$root"/}" ;;
        *) printf '%s' "$bucket" ;;
    esac
}
rec="$bucket/worker-tokens.jsonl"

REC_IO='
import os, stat, sys
mode, path = sys.argv[1], sys.argv[2]
flags = {"lock": os.O_RDONLY | os.O_CREAT, "read": os.O_RDONLY,
         "append": os.O_RDWR | os.O_APPEND | os.O_CREAT}[mode]
try:
    fd = os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o666)
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
        sys.exit("worker-token: not a regular file with one name: " + path)
    if mode == "read":
        with os.fdopen(fd, "rb") as f:
            sys.stdout.buffer.write(f.read())
    elif mode == "append":
        row = (sys.argv[3] + "\n").encode()
        if st.st_size and os.pread(fd, 1, st.st_size - 1) != b"\n":
            row = b"\n" + row
        if os.write(fd, row) != len(row):
            sys.exit("worker-token: short write: " + path)
except OSError as e:
    sys.exit("worker-token: " + str(e))
'
rec_io() { python3 -I -c "$REC_IO" "$@"; }
rec_io lock "$rec.lock" || die 6 "cannot open $rec.lock"
exec 9<"$rec.lock" || die 6 "cannot open $rec.lock"
himmel_flock -w 60 9 || die 6 "cannot lock $rec.lock"  # prim-ok: one lock spans each read, decide and append

key_id() {
    local h
    h="$(go_msg_mac himmel-retask-keyid-v1 "-")" || return 1
    printf '%s' "${h:0:8}"
}
version() {
    case " $v2 " in *" $1 "*) printf 2; return ;; esac
    case " $v1 " in *" $1 "*) printf 1; return ;; esac
    return 1
}
token() {
    local h v bkey="$bucket"
    v="$(version "$1")" || return 1
    if [ "$v" = 1 ]; then bkey="$(legacy_key)" || return 1; fi
    h="$(go_msg_mac himmel-retask-v1 "$bkey/$stem|$1")" || return 1
    printf '%s-%s\n' "$2" "${h:0:8}"
}
print_token() { token "$1" "$2" || die 6 "cannot derive the token (GO key or openssl)"; }

if [ "$sub" = mint ]; then
    go_key_ensure || die 6 "cannot mint or read the GO key"
fi
kid="$(key_id)" || kid=""

nrows=0; cur=""; pend=""; pto=""; maxg=0; dprefix=""; mkid=""; first=""; rotations=""; minted=""; bad=0
v1=""; v2=""; second=""; fenced=0; sents=""
parsed=""
if ! absent "$rec"; then
    if body="$(rec_io read "$rec")"; then
        # shellcheck disable=SC2016  # a jq program, not shell
        parsed="$(printf '%s' "${body:+$body$'\n'}" | jq -Rrn --arg s "$stem" '
            def name: type == "string" and test("^[A-Za-z0-9_.-]+$");
            def okrow: type == "object" and (.v == 1 or .v == 2) and (.stem | type) == "string"
                and (.gen | type) == "number" and .gen >= 1 and .gen == (.gen | floor)
                and (.keyid | type) == "string" and (.keyid | test("^[0-9a-f]{8}$"))
                and (.event == "confirm" or .event == "set"
                     or (.event == "sent" and (.to | name))
                     or (.event == "mint" and (.kind == "dispatch" or .kind == "rotate")
                         and (.prefix | name) and (.to | name)));
            [inputs] | to_entries[]
            | (.key + 1) as $n
            | (.value | try fromjson catch null) as $o
            | if ($o | okrow) | not then "torn \($n)"
              elif $o.stem != $s then empty
              else (if $o.v == 1 then 1 else 2 end) as $v
                | if $o.event == "mint" then "mint \($o.gen) \($o.kind) \($o.prefix) \($o.to) \($o.keyid) \($v)"
                  else "\($o.event) \($o.gen) - \(if ($o.prefix | name) then $o.prefix else "-" end) \(if ($o.to | name) then $o.to else "-" end) \($o.keyid) \($v)" end
              end')" || bad=1
    else
        bad=1
    fi
fi
while read -r ev g kind pfx rto rkid v; do
    case "$ev" in
        '') continue ;;
        torn) echo "worker-token: skipping line $g of $rec: it does not parse" >&2; continue ;;
    esac
    nrows=$((nrows + 1))
    if [ "$nrows" -eq 1 ]; then
        first="$ev $g $kind $pfx $rkid $v"
        if [ "$ev" = confirm ] && [ "$g" = 1 ] && [ "$v" = 1 ] && [ "$pfx" != - ]; then fenced=1; fi
    elif [ "$nrows" -eq 2 ]; then second="$ev $g $kind $pfx $rkid $v"; fi
    case "$ev" in
        mint)
            if [ "$v" = 1 ]; then
                case " $v2 " in *" $g "*) bad=1 ;; esac
                v1="$v1 $g"
            else
                case " $v1 " in *" $g "*) bad=1 ;; esac
                v2="$v2 $g"
            fi
            mkid="$rkid"
            [ "$g" -le "$maxg" ] || maxg="$g"
            minted="$minted$g $pfx $rkid
"
            if [ "$kind" = dispatch ]; then
                cur="$g"; dprefix="$pfx"
            else
                pend="$g"; pto="$rto"
                rotations="$rotations$g $rto $rkid
"
            fi ;;
        confirm)
            cur="$g"
            if [ "$pend" = "$g" ]; then pend=""; pto=""; fi ;;
        sent)
            sents="$sents $g:$rkid:$rto" ;;
        set)
            cur="$g"; pend=""; pto=""; rotations="" ;;
    esac
done <<EOF
$parsed
EOF

if [ "$bad" -eq 1 ]; then state=bad
elif [ "$nrows" -eq 0 ]; then state=none
elif [ -z "$cur" ] || [ -z "$dprefix" ]; then state=bad
elif [ -z "$kid" ] && ! absent "$(go_key_file)"; then state=bad
elif [ -z "$kid" ] || [ "$mkid" != "$kid" ]; then state=keymismatch
else state=ok
fi

append() {
    local filter="$1" row
    shift
    row="$(jq -cn --arg s "$stem" --arg k "$kid" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$@" "$filter")" \
        || die 6 "cannot build a record row"
    rec_io append "$rec" "$row" || die 6 "cannot write $rec"
}

if [ "$sub" = mint ]; then
    if [ "$bad" -eq 0 ] && [ "$fenced" -eq 1 ] && [ -z "$minted" ]; then
        if [ "$nrows" -eq 1 ] && [ "$first" = "confirm 1 - $prefix $kid 1" ] && absent "$doc"; then
            v2="1"
            out="$(print_token 1 "$prefix")" || exit 6
            # shellcheck disable=SC2016
            append '{v:2, stem:$s, gen:1, event:"mint", kind:"dispatch", prefix:$p, to:"-", keyid:$k, at:$at}' --arg p "$prefix"
            printf '%s\n' "$out"
            exit 0
        fi
        die 4 "$stem has an incomplete dispatch that does not match this mint"
    fi
    [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
    if [ "$nrows" -eq 0 ]; then
        v2="1"
        out="$(print_token 1 "$prefix")" || exit 6
        # shellcheck disable=SC2016
        append '{v:1, stem:$s, gen:1, event:"confirm", prefix:$p, keyid:$k, at:$at},
                {v:2, stem:$s, gen:1, event:"mint", kind:"dispatch", prefix:$p, to:"-", keyid:$k, at:$at}' --arg p "$prefix"
        printf '%s\n' "$out"
        exit 0
    fi
    if { { [ "$nrows" -eq 1 ] && [ "$first" = "mint 1 dispatch $prefix $kid 1" ]; } \
        || { [ "$nrows" -eq 2 ] && [ "$first" = "confirm 1 - $prefix $kid 1" ] \
            && [ "$second" = "mint 1 dispatch $prefix $kid 2" ]; }; } && absent "$doc"; then
        print_token 1 "$prefix"
        exit 0
    fi
    die 4 "$stem already has a history; a minted stem is never minted again"
fi

{ [ -f "$doc" ] && [ -r "$doc" ]; } || absent "$doc" || die 6 "the worker doc is unreadable or not a file: $doc"
handshake_names() {
    local hrc=0
    succession_names "$doc" "$1" || hrc=$?
    [ "$hrc" -le 1 ] || die 6 "cannot read the handshake bullets: $doc"
    return "$hrc"
}
if [ "$state" = ok ] && [ -f "$doc" ]; then
    pick=""
    while read -r g rto rkid; do
        [ -n "$g" ] || continue
        { [ "$g" -gt "$cur" ] && [ "$rkid" = "$kid" ]; } || continue
        case "$sents " in *" $g:$kid:$rto "*) ;; *) continue ;; esac
        if handshake_names "$rto"; then pick="$g"; fi
    done <<EOF
$rotations
EOF
    if [ -n "$pick" ]; then
        # shellcheck disable=SC2016
        append '{v:$v, stem:$s, gen:$g, event:"confirm", keyid:$k, at:$at}' --argjson g "$pick" --argjson v "$(version "$pick")"
        cur="$pick"
        if [ "$pend" = "$pick" ]; then pend=""; pto=""; fi
    fi
fi

case "$sub" in
    gen)
        if [ "$state" = bad ]; then echo "current=- pending=-:- state=bad"; exit 6; fi
        printf 'current=%s pending=%s:%s state=%s\n' "${cur:--}" "${pend:--}" "${pto:--}" "$state"
        [ "$state" = ok ] || exit 1
        exit 0 ;;
    current)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        [ "$state" = ok ] || die 1 "no usable record for $stem ($state)"
        print_token "$cur" "$dprefix" ;;
    tokens)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        [ "$state" = ok ] || die 1 "no usable record for $stem ($state)"
        while read -r g pfx rkid; do
            { [ -n "$g" ] && [ "$rkid" = "$kid" ]; } || continue
            t="$(print_token "$g" "$pfx")" || exit 6
            printf '%s %s\n' "$g" "$t"
        done <<EOF
$minted
EOF
        ;;
    rotate)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        [ "$state" = ok ] || die 4 "no usable record for $stem ($state)"
        if [ -f "$doc" ] && handshake_names "$to"; then
            hint="if the worker never held a fresh token, run worker-token.sh reissue <doc> and send what it prints"
            if [ -n "$pend" ] && [ "$pto" = "$to" ]; then
                hint="if the worker holds the pending fresh token, run worker-token.sh sent <doc> --to $to; else run worker-token.sh reissue <doc> and send what it prints"
            fi
            die 4 "a handshake bullet already names $to: the worker took that chief without a fresh token; $hint"
        fi
        if [ -n "$pend" ] && [ "$pto" = "$to" ]; then
            print_token "$pend" "$dprefix"
            exit 0
        fi
        next=$((maxg + 1))
        v2="$v2 $next"
        out="$(print_token "$next" "$dprefix")" || exit 6
        # shellcheck disable=SC2016
        append '{v:2, stem:$s, gen:$g, event:"mint", kind:"rotate", prefix:$p, to:$t, keyid:$k, at:$at}' \
            --argjson g "$next" --arg p "$dprefix" --arg t "$to"
        printf '%s\n' "$out" ;;
    reissue)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        [ "$state" = ok ] || die 4 "no usable record for $stem ($state)"
        if [ -n "$pend" ] && [ "$pto" = - ]; then
            print_token "$pend" "$dprefix"
            exit 0
        fi
        next=$((maxg + 1))
        v2="$v2 $next"
        out="$(print_token "$next" "$dprefix")" || exit 6
        # shellcheck disable=SC2016
        append '{v:2, stem:$s, gen:$g, event:"mint", kind:"rotate", prefix:$p, to:"-", keyid:$k, at:$at}' \
            --argjson g "$next" --arg p "$dprefix"
        printf '%s\n' "$out" ;;
    sent)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        [ "$state" = ok ] || die 4 "no usable record for $stem ($state)"
        { [ -n "$pend" ] && [ "$pto" = "$to" ]; } || die 4 "no rotation of $stem is pending to $to"
        case "$sents " in *" $pend:$kid:$to "*) exit 0 ;; esac
        # shellcheck disable=SC2016
        append '{v:2, stem:$s, gen:$g, event:"sent", to:$t, keyid:$k, at:$at}' --argjson g "$pend" --arg t "$to" ;;
    set)
        [ "$state" != bad ] || die 6 "the record is unreadable: $rec"
        found=0
        while read -r g pfx rkid; do
            if [ "$g" = "$want" ] && [ "$rkid" = "$kid" ]; then found=1; fi
        done <<EOF
$minted
EOF
        [ "$found" -eq 1 ] || die 4 "generation $want of $stem was never minted under the present key"
        # shellcheck disable=SC2016
        append '{v:$v, stem:$s, gen:$g, event:"set", by:$by, keyid:$k, at:$at}' \
            --argjson g "$want" --argjson v "$(version "$want")" --arg by "${HIMMEL_BUS_NAME:--}" ;;
esac

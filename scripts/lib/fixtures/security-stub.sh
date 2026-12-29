# shellcheck shell=bash
SBIN="$TMP/sbin"
mkdir -p "$SBIN"
unset SSTUB_LOCKED
export SSTUB_STORE="$TMP/keychain.tsv" SSTUB_LOG="$TMP/keychain.log" SSTUB_LOCKED=false
printf '#!/bin/sh\necho Darwin\n' >"$SBIN/uname"
cat >"$SBIN/security" <<'STUB'
#!/usr/bin/env bash
printf 'security %s\n' "$*" >>"$SSTUB_LOG"
verb="${1:-}"
[ "$verb" = -i ] && { verb=interactive; }
find_item() {
    local svc="" acct="" want_w=0
    shift
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -s) svc="$2"; shift 2 ;;
            -a) acct="$2"; shift 2 ;;
            -w) want_w=1; shift ;;
            *) shift ;;
        esac
    done
    while IFS="$(printf '\t')" read -r s a v; do
        if [ "$s" = "$svc" ] && [ "$a" = "$acct" ]; then
            [ "$want_w" = 0 ] || printf '%s\n' "$v"
            return 0
        fi
    done <"$SSTUB_STORE"
    echo 'security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.' >&2
    return 44
}
case "$verb" in
    show-keychain-info)
        [ "$SSTUB_LOCKED" = true ] || exit 0
        echo 'security: SecKeychainCopySettings: User interaction is not allowed.' >&2
        exit 36 ;;
    find-generic-password)
        [ "$SSTUB_LOCKED" != true ] || exit 36
        find_item "$@"; exit $? ;;
    delete-generic-password)
        [ "$SSTUB_LOCKED" != true ] || exit 36
        find_item "$@" || exit $?
        svc="" acct=""
        shift
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -s) svc="$2"; shift 2 ;;
                -a) acct="$2"; shift 2 ;;
                *) shift ;;
            esac
        done
        grep -v "^$svc	$acct	" "$SSTUB_STORE" >"$SSTUB_STORE.n"
        mv "$SSTUB_STORE.n" "$SSTUB_STORE"
        exit 0 ;;
    dump-keychain)
        while IFS="$(printf '\t')" read -r s a v; do
            printf 'class: "genp"\nattributes:\n    "acct"<blob>="%s"\n    "svce"<blob>="%s"\n' "$a" "$s"
        done <"$SSTUB_STORE"
        exit 0 ;;
    interactive)
        [ "$SSTUB_LOCKED" != true ] || { echo 'security: User interaction is not allowed.' >&2; exit 0; }
        while IFS= read -r line; do
            eval "set -- $line"
            [ "$1" = add-generic-password ] || { echo "security: unknown command $1" >&2; continue; }
            shift
            svc="" acct="" hex=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -s) svc="$2"; shift 2 ;;
                    -a) acct="$2"; shift 2 ;;
                    -X) hex="$2"; shift 2 ;;
                    -w) echo 'security: value on argv' >&2; exit 0 ;;
                    -U) shift ;;
                    -l) shift 2 ;;
                    *) shift ;;
                esac
            done
            val=$(printf '%s' "$hex" | perl -ne 'print pack("H*", $_)')
            printf 'security -i add-generic-password %s %s\n' "$svc" "$acct" >>"$SSTUB_LOG"
            grep -v "^$svc	$acct	" "$SSTUB_STORE" >"$SSTUB_STORE.n" 2>/dev/null
            printf '%s\t%s\t%s\n' "$svc" "$acct" "$val" >>"$SSTUB_STORE.n"
            mv "$SSTUB_STORE.n" "$SSTUB_STORE"
        done
        exit 0 ;;
esac
exit 1
STUB
chmod +x "$SBIN/uname" "$SBIN/security"
sreset() { : >"$SSTUB_STORE"; : >"$SSTUB_LOG"; SSTUB_LOCKED=false; export SSTUB_LOCKED; }

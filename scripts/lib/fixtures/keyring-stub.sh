# shellcheck shell=bash
# Shared stub keyring for suites that run the real scripts/lib/himmel-secrets.
# Source it after setting $TMP (a private temp dir the suite removes): it puts a
# `secret-tool` and a `busctl` stub first on PATH and points the session bus at a dead path.

KBIN="$TMP/kbin"
mkdir -p "$KBIN"
unset KSTUB_LOCKED KSTUB_LOOKUP_FAIL KSTUB_LOOKUP_RC KSTUB_SEARCH_FAIL KSTUB_DROP_STORE KSTUB_STORE_SLEEP KSTUB_FAIL_STORE_N KSTUB_CLEAR_FAIL_N KSTUB_CLEAR_SLEEP
export KSTUB_STORE="$TMP/keyring.tsv" KSTUB_LOG="$TMP/keyring.log" KSTUB_LOCKED=false
cat >"$KBIN/secret-tool" <<'STUB'
#!/usr/bin/env bash
printf 'secret-tool %s\n' "$*" >>"$KSTUB_LOG"
verb="$1"; shift
[ "${1:-}" = --all ] && shift
if [ "$verb" = store ]; then shift 2; fi
q=""
while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done
case "$verb" in
    clear)
        [ -z "${KSTUB_CLEAR_SLEEP:-}" ] || exec sleep "$KSTUB_CLEAR_SLEEP"
        [ "$(grep -c '^secret-tool clear' "$KSTUB_LOG")" != "${KSTUB_CLEAR_FAIL_N:-}" ] || { echo 'secret-tool: stub failure' >&2; exit 1; }
        KSTUB_ATTRS="${q# }" awk -F'\t' '$1 != ENVIRON["KSTUB_ATTRS"]' "$KSTUB_STORE" >"$KSTUB_STORE.new" || exit 2
        rc=1
        cmp -s "$KSTUB_STORE" "$KSTUB_STORE.new" || rc=0
        mv "$KSTUB_STORE.new" "$KSTUB_STORE"
        exit "$rc" ;;
    store)
        IFS= read -r val || true
        [ -z "${KSTUB_STORE_SLEEP:-}" ] || sleep "$KSTUB_STORE_SLEEP"
        [ -n "${KSTUB_DROP_STORE:-}" ] && exit 0
        [ "$(grep -c '^secret-tool store' "$KSTUB_LOG")" != "${KSTUB_FAIL_STORE_N:-}" ] || exit 1
        # As libsecret: a store replaces the item with the same attributes.
        if [ -f "$KSTUB_STORE" ]; then
            KSTUB_ATTRS="${q# }" awk -F'\t' '$1 != ENVIRON["KSTUB_ATTRS"]' "$KSTUB_STORE" >"$KSTUB_STORE.new" && mv "$KSTUB_STORE.new" "$KSTUB_STORE" || exit 1
        fi
        printf '%s\t%s\n' "${q# }" "$val" >>"$KSTUB_STORE"; exit 0 ;;
    lookup)
        [ -z "${KSTUB_LOOKUP_FAIL:-}" ] || exit 1
        [ -z "${KSTUB_LOOKUP_RC:-}" ] || exit "$KSTUB_LOOKUP_RC" ;;
    search) [ -z "${KSTUB_SEARCH_FAIL:-}" ] || { echo 'secret-tool: stub failure' >&2; exit 1; } ;;
esac
rc=1
while IFS="$(printf '\t')" read -r attrs val; do
    m=1
    for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done
    [ "$m" = 1 ] || continue
    case "$verb" in
        lookup) printf '%s' "$val"; exit 0 ;;
        # As libsecret's secret-tool.c: the item lines and the secret go to
        # stdout (g_print), the attribute lines to stderr (g_printerr).
        search)
            printf '[/stub]\nlabel = stub\nsecret = %s\n' "$val"
            for p in $attrs; do printf 'attribute.%s = %s\n' "${p%%=*}" "${p#*=}" >&2; done
            rc=0 ;;
    esac
done <"$KSTUB_STORE"
# A search that matches nothing exits 0, as libsecret's does.
[ "$verb" = search ] && exit 0
exit "$rc"
STUB
cat >"$KBIN/busctl" <<'STUB'
#!/usr/bin/env bash
printf 'busctl %s\n' "$*" >>"$KSTUB_LOG"
case "$*" in *" Locked") echo "b ${KSTUB_LOCKED:-false}" ;; esac
STUB
chmod +x "$KBIN/secret-tool" "$KBIN/busctl"
export PATH="$KBIN:$PATH"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$TMP/stub-bus"
unset CREDENTIALS_DIRECTORY HIMMEL_SECRETS_KEYRING
kreset() { : >"$KSTUB_STORE"; : >"$KSTUB_LOG"; }

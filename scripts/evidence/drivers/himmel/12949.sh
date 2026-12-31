#!/usr/bin/env bash
# evidence: t3-send.sh caps its first thread lookup and its send at 20 s by default with or without GNU timeout, and normalises a padded or junk T3_SEND_TIMEOUT.
# not-shown: a live T3 server (https://github.com/yotamleo-org/Himmel), which a stub stands in; the thread list query, merged earlier
# verify: fix
# mutate: scripts/t3/t3-send.sh::case "$SEND_TIMEOUT" in ''|*[!0-9]*) SEND_TIMEOUT=20 ;; *) SEND_TIMEOUT=$((10#$SEND_TIMEOUT)) ;; esac
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
REPO="$PWD"
SEND="$REPO/scripts/t3/t3-send.sh"

. "$REPO/scripts/lib/prim.sh" || fail "no scripts/lib/prim.sh"
W="$(tmpdir)" || fail "no scratch"
trap 'rm -rf "$W"' EXIT
REAL_TIMEOUT="$(command -v timeout)" || fail "no timeout binary"

cat > "$W/t3" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "thread list") [ -z "${LIST_SLEEP:-}" ] || exec sleep "$LIST_SLEEP"
        printf '[{"threadId":"id-a","title":"alpha","status":"idle","settled":false}]\n' ;;
    "thread show") printf '{"thread":{"threadId":"id-a","title":"alpha","status":"idle","settled":false},"messages":[]}\n' ;;
    "thread send") cat > /dev/null; echo sent >> "$SENDS"
        [ -z "${SEND_SLEEP:-}" ] || exec sleep "$SEND_SLEEP" ;;
esac
EOF
mkdir -p "$W/capbin" "$W/nobin" "$W/t3home/userdata"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = --version ] || echo "$*" >> "$CAPLOG"\nexec "%s" "$@"\n' "$REAL_TIMEOUT" > "$W/capbin/timeout"
printf '#!/bin/sh\nexit 1\n' > "$W/nobin/timeout"
cp "$W/nobin/timeout" "$W/nobin/gtimeout"
chmod +x "$W/t3" "$W/capbin/timeout" "$W/nobin/timeout" "$W/nobin/gtimeout"
printf '{"providerInstances":{}}\n' > "$W/t3home/userdata/settings.json"
printf 'wake\n' > "$W/msg"

send() {
    local name="$1" bin="$2"; shift 2
    : > "$W/$name.sends"
    env -u T3_SEND_TIMEOUT -u T3M_DB PATH="$W/$bin:$PATH" T3_SEND_BIN="$W/t3" T3_SEND_PROJECT="$W" T3CODE_HOME="$W/t3home" \
        T3_SEND_LEDGER="$W/$name.ledger" T3_SEND_LOCKDIR="$W/$name.locks" T3_SEND_DB="$W/none.sqlite" SENDS="$W/$name.sends" CAPLOG="$W/$name.caps" \
        "$@" bash "$SEND" id-a "$W/msg" > "$W/$name.out" 2>&1
}
stuck() {
    local name="$1" bin="$2" var="$3" start=$SECONDS rc
    send "$name" "$bin" T3_SEND_TIMEOUT=1 "$var=12"
    rc=$?
    echo "$rc $((SECONDS - start))" > "$W/$name.res"
}

send cap capbin &
send cap05 capbin T3_SEND_TIMEOUT=05 &
send capjunk capbin T3_SEND_TIMEOUT=junk &
stuck s-send nobin SEND_SLEEP &
stuck s-look-gnu capbin LIST_SLEEP &
stuck s-look-bare nobin LIST_SLEEP &
wait

cap_of() { sed -nE 's/^-k 5 ([^ ]+) .* thread (list|send) .*/\2=\1s/p' "$W/$1.caps" 2>/dev/null | head -n 2 | tr '\n' ' '; }
caps="$(cap_of cap)"
echo "1. default caps: ${caps:-none}"
[ "$caps" = "list=20s send=20s " ] || fail "the lookup and the send are not both capped at 20 s by default"
for v in cap05:5 capjunk:20; do
    got="$(cap_of "${v%:*}")"
    echo "1. ${v%:*} probe caps: ${got:-none}"
    [ "$got" = "list=${v#*:}s send=${v#*:}s " ] || fail "a ${v%:*} timeout is not normalised"
done

for name in s-send s-look-gnu s-look-bare; do
    read -r rc secs < "$W/$name.res" || fail "no result for $name"
    n="$(grep -c sent "$W/$name.sends")"
    echo "2. stuck call $name: exit $rc after ${secs}s, $n send"
    [ "$rc" -eq 1 ] && [ "$secs" -lt 9 ] || fail "$name was not capped"
    case "$name" in s-look-*) [ "$n" -eq 0 ] || fail "$name sent after a stuck lookup" ;; esac
done

echo "EVIDENCE-CLAIM holds"

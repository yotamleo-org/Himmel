#!/usr/bin/env bash
# evidence: himmelctl t3-compact vacuum refuses while the database is held open, and after a doctor run that damages it, restarts nothing and prints restore commands that bring quick_check back to ok.
# not-shown: the real T3 Code doctor, which the leased-clone drill in scripts/verify/t3code-on-vm.sh covers
# not-shown: a normal login session, where unreadable same-uid /proc entries make the probe refuse
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12724.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT
export HOME="$w/home"
unset T3CODE_HOME
db="$HOME/.t3/userdata/statev2.sqlite"
mkdir -p "$HOME/.t3/userdata" "$HOME/.t3/bin" "$w/bin"
sqlite3 "$db" 'CREATE TABLE t(x); INSERT INTO t VALUES (1),(2),(3);' || fail "setup: database"
cat >"$HOME/.t3/bin/t3" <<'EOF'
#!/bin/sh
case "$*" in
    *--dry-run*) echo "Would compact the database." ;;
    *) printf damaged | dd of="$3/userdata/statev2.sqlite" conv=notrunc status=none; echo "doctor died"; exit 1 ;;
esac
EOF
printf '#!/bin/sh\necho "$*" >>"%s"\ncase "$*" in *show*) echo active ;; esac\n' "$w/units.log" >"$w/bin/systemctl"
chmod +x "$HOME/.t3/bin/t3" "$w/bin/systemctl"
export PATH="$w/bin:$PATH"
show() { sed -e "s#$w#<w>#g" -e "s#statev2-[0-9][0-9TZ-]*#statev2-<ts>#g"; }
vacuum() { printf 'y\n' | node "$src/scripts/himmelctl/bin.js" t3-compact vacuum 2>&1; }

echo "== 1. a sqlite3 -readonly process holds the database"
mkfifo "$w/fifo"
sqlite3 -readonly "$db" <"$w/fifo" >/dev/null &
holder=$!
exec 9>"$w/fifo"
sleep 1
held="$(vacuum)"
held_rc=$?
exec 9>&-
wait "$holder"
holder=""
printf '%s\n' "$held" | show
echo "   exit $held_rc"

echo
echo "== 2. no holder, and t3 doctor --fix damages the database and dies"
: >"$w/units.log"
out="$(vacuum)"
rc=$?
printf '%s\n' "$out" | show
echo "   exit $rc"
started="$(grep -c ' start ' "$w/units.log")"
echo "   units started again: $started"

echo
echo "== 3. the printed restore commands, run as printed"
commands="$(printf '%s\n' "$out" | grep -E '^  (cp|rm|sqlite3) ')"
restored=""
[ "$(sqlite3 -readonly "$db" 'PRAGMA quick_check;' 2>&1)" != ok ] || commands=""
[ -z "$commands" ] || restored="$(sh -ec "$commands" 2>&1)"
count="$(sqlite3 -readonly "$db" 'SELECT count(*) FROM t;' 2>&1)"
echo "   quick_check: $restored"
echo "   rows: $count"

bad=""
case "$held_rc:$held" in 1:*"the database is open in pid"*) ;; *) bad="$bad holder-not-refused" ;; esac
[ "$rc" -eq 1 ] || bad="$bad failed-doctor-not-reported"
[ "$started" -eq 0 ] || bad="$bad units-restarted-after-failure"
[ "$restored" = ok ] && [ "$count" = 3 ] || bad="$bad restore-failed"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

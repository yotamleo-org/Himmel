#!/usr/bin/env bash
# evidence: The station pulse tells the running T3 chief about an unsigned design once: one message names the ticket and the document, and the next run sends none.
# verify: feature
# mutate: scripts/observability/station-state-pulse.sh::[ "$send_rc" -ne 0 ] || state=sent
# not-shown: the real doctor, the real T3 server and the installed timer, since the doctor and the sender are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
pulse="$repo/scripts/observability/station-state-pulse.sh"
[ -f "$pulse" ] || fail "no station pulse at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-11555.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/state/cp"
: > "$w/chief.md"
printf '{"v":1,"chiefs":{"c":{"state":"active","mode":"t3","threadId":"thread-1","doc":"%s"}}}\n' "$w/chief.md" > "$w/state/cp/chief-target.json"
cat > "$w/doctor" <<'EOF'
#!/usr/bin/env bash
echo '{"sev":"WARN","id":"C119-unsigned-ready","msg":"1 design(s) marked READY-TO-SIGN have no sign record (spec-check NO-SPEC): key-1 (w-alpha)"}'
echo '{"sev":"OK","id":"C120-build-unsigned","msg":"every open core ticket in phase:build has a sign record"}'
EOF
cat > "$w/send" <<'EOF'
#!/usr/bin/env bash
cat >> "$EV_SENT"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/noop"
chmod +x "$w/doctor" "$w/send" "$w/noop"

run() {
    HOME="$w/home" EV_SENT="$w/sent" HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" \
    PULSE_REPO="$repo" PULSE_STATE_DIR="$w/state" PULSE_DOCTOR="$w/doctor" PULSE_SEND="$w/send" \
    PULSE_GIT="$w/noop" PULSE_SYNC="$w/noop" PULSE_OWED="$w/noop" PULSE_SWEEP="$w/noop" PULSE_USAGE="$w/noop" \
    PULSE_CHIEF_LOAD="$w/noop" PULSE_BRANCHES="$w/noop" PULSE_BOARD="$w/noop" PULSE_ALERT="$w/noop" \
    bash "$pulse" run > "$w/out" 2>&1
}

echo "1. a first run with one unsigned design"
run
[ -s "$w/sent" ] || fail "no message was sent to the chief"
sed 's/^/   /' "$w/sent" | sed "s|$repo|<repo>|"
grep -q '^key-1: w-alpha$' "$w/sent" || fail "the message does not name the ticket and the document"

echo "2. a second run, the design still unsigned"
: > "$w/sent"
run
[ ! -s "$w/sent" ] || fail "the same design was told a second time"
echo "   no message"
echo "EVIDENCE-CLAIM holds"

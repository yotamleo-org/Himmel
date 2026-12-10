#!/usr/bin/env bash
# shellcheck disable=SC2012,SC2015,SC2016,SC2034  # A && B || C is the check idiom; single-quoted stub bodies expand at run time
# Promise: list and doctor C119 agree on the unsigned READY-TO-SIGN set, and a stubbed launch never double-arms a key, re-arms a held BLOCKED or leaves a signer row behind.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SL="$HERE/sign-launch.sh"
if ! command -v flock >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "skip - test-sign-launch.sh: needs flock and jq (the chief kit is Linux-only)"
    exit 0
fi
. "$REPO/scripts/lib/prim.sh"
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
tmp="$(tmpdir)" || { echo "FAIL: tmpdir" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
cnt() { [ -f "$1" ] || { echo 0; return; }; grep -c -- "$2" "$1" || true; }
tmp="$(cd "$tmp" && pwd)"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); }; }
has() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] not in [$2]"; fails=$((fails + 1)) ;; esac; }
hasnt() { case "$2" in *"$3"*) echo "FAIL - $1: [$3] is in [$2]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac; }

SHA_S=$(printf 'a%.0s' $(seq 64)); SHA_P=$(printf 'b%.0s' $(seq 64))
E="$tmp/e"; B="$E/b"; S="$E/s"; W="$E/w"
MAN="$B/FIXT-chief.fleet.json"; CHIEF="$B/FIXT-chief.md"

write_stubs() {
    mkdir -p "$W"
    cat > "$W/jira" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_STATE/jira.calls"
case "$1 $2" in
"release spec-check")
    shift 2; any=0
    for k; do
        if [ -f "$STUB_STATE/sc-$k" ]; then cat "$STUB_STATE/sc-$k"; else echo "NO-SPEC $k"; fi
        [ -f "$STUB_STATE/sc-$k" ] || any=1
    done
    [ -f "$STUB_STATE/sc-rc" ] && exit "$(cat "$STUB_STATE/sc-rc")"
    exit "$any" ;;
"release sign-check")
    k="$4"
    if [ -f "$STUB_STATE/sign-$k" ]; then cat "$STUB_STATE/sign-$k"; exit "$(cat "$STUB_STATE/sign-$k.rc" 2>/dev/null || echo 0)"; fi
    echo "SIGN-CHECK OK spec-sha=$SHA_S plan-sha=$SHA_P" ;;
"release signer-check")
    [ "$4" = --spec ] || { echo "signer-check without --spec" >> "$STUB_STATE/jira.bad"; exit 9; }
    if [ -f "$STUB_STATE/op-$3" ]; then echo "SIGNER $3 operator 1486"; else echo "SIGNER $3 chief default"; fi ;;
esac
case "$1" in
get)
    echo "$2	Story	To Do	title"
    fv="$(cat "$STUB_STATE/fv-$2" 2>/dev/null || echo R1)"
    [ "$fv" = NONE ] || echo "Fix versions: $fv" ;;
esac
exit 0
EOF
    cat > "$W/preflight" <<'EOF'
#!/usr/bin/env bash
echo "CADENCE_USAGE_LAUNCH=${CADENCE_USAGE_LAUNCH:-}" >> "$STUB_STATE/pf.calls"
cat "$STUB_STATE/pf" 2>/dev/null || echo PROCEED
EOF
    cat > "$W/qlock" <<'EOF'
#!/usr/bin/env bash
echo "$HANDOVER_DIR $*" >> "$STUB_STATE/ql.calls"
[ "$1" = acquire ] && echo "release-token: \`tok$(wc -l < "$STUB_STATE/ql.calls" | tr -d ' ')\`"
exit 0
EOF
    cat > "$W/fm" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_STATE/fm.calls"
if [ "$1" = census ]; then cat "$STUB_STATE/census-$(basename "$2")" 2>/dev/null || echo dead; fi
exit 0
EOF
    cat > "$W/arm" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_STATE/arm.calls"
exit 0
EOF
    cat > "$W/taillib.sh" <<EOF
. "$REPO/scripts/lib/worker-tail-status.sh"
eval "\$(declare -f worker_tail_status | sed '1s/.*/_real_wts ()/')"
worker_tail_status() { echo "worker_tail_status \$1" >> "\$STUB_STATE/tail.calls"; _real_wts "\$@"; }
EOF
    cat > "$W/probe" <<'EOF'
#!/usr/bin/env bash
exec "$STUB_JIRA" release spec-check "$@"
EOF
    cat > "$W/template.md" <<'EOF'
# Signer for {{KEY}} (chief {{CHIEF}})
sign-key: {{KEY}}
sign-release: {{RELEASE}}
sign-spec: {{SPEC}}
sign-plan: {{PLAN}}
sign-spec-return: {{SPEC_RETURN}}
sign-plan-return: {{PLAN_RETURN}}
sign-lock-token: {{LOCK_TOKEN}}

Bucket `{{BUCKET}}`. The spec sha is `{{SPEC_SHA}}`, the plan sha is `{{PLAN_SHA}}`. RETASK nonce: `{{NONCE}}`.
{{PROBE_STEP}}
1. adopt the lock.
EOF
    chmod +x "$W"/jira "$W"/preflight "$W"/qlock "$W"/fm "$W"/arm "$W"/probe
}

fresh() {
    rm -rf "$E"; mkdir -p "$B" "$S" "$E/rel/R1" "$B/specs" "$E/mirror"
    echo '{}' > "$E/rel/R1/release.json"
    write_stubs
    printf '# chief\n' > "$CHIEF"
    printf '{"schema":1,"workers":[]}\n' > "$MAN"
    export STUB_STATE="$S" SHA_S SHA_P STUB_JIRA="$W/jira" HIMMEL_RELEASE_STATE_DIR="$E/rel" HANDOVER_DIR="$E" HIMMEL_JIRA_MIRROR="$E/mirror"
    export SIGN_LAUNCH_TEMPLATE="$W/template.md" SIGN_LAUNCH_JIRA="$W/jira" SIGN_LAUNCH_PREFLIGHT="$W/preflight"
    export SIGN_LAUNCH_QUEUE_LOCK="$W/qlock" SIGN_LAUNCH_FLEET="$W/fm" SIGN_LAUNCH_ARM="$W/arm" SIGN_LAUNCH_TAIL_LIB="$W/taillib.sh"
    unset HIMMEL_DOCTOR_SPEC_CHECK_PROBE SIGN_LAUNCH_SPEC_CHECK HIMMEL_BUCKET_DIR
}

wdoc() {
    local key="$1" extra="${2:-}" f="$B/$1-N1-design-2026-12-09.md"
    printf '# T — design — worker N1\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE — READY-TO-SIGN spec=%s/specs/%s-spec.md plan=%s/specs/%s-plan.md spec-return=/s/r1 plan-return=/s/r2 keys=%s spec-sha=%s plan-sha=%s%s\n' \
        "$B" "$key" "$B" "$key" "$key" "$SHA_S" "$SHA_P" "$extra" > "$f"
    : > "$B/specs/$key-spec.md"; : > "$B/specs/$key-plan.md"
}

sdoc() {
    local key="$1" hex="$2" tail="${3:-}" age="${4:-0}" ss="${5:-$SHA_S}" f="$B/$1-S$2-sign-2026-12-09.md"
    printf '# Signer for %s (chief x)\nsign-key: %s\nsign-release: R1\nsign-spec: /s/a\nsign-plan: /s/b\nsign-spec-return: /s/r1\nsign-plan-return: /s/r2\nsign-lock-token: tok0\n\nBucket `%s`. The spec sha is `%s`, the plan sha is `%s`. RETASK nonce: `n`.\n' \
        "$key" "$key" "$B" "$ss" "$SHA_P" > "$f"
    [ -z "$tail" ] || printf '\n## Results\n\n- 10:01 %s\n' "$tail" >> "$f"
    touch -d "$age minutes ago" "$f"
    printf '%s' "$f"
}

lrun() { bash "$SL" launch --chief "$CHIEF" --manifest "$MAN" "$@" 2>&1; }

echo "== T6: list =="
fresh
wdoc FIXT-101
printf '# T\n\n## Results\n\n- 09:00 LIVE — READY-TO-SIGN spec=/old/spec.md plan=/old/plan.md spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-110 spec-sha=%s plan-sha=%s\n- 10:00 LIVE — READY-TO-SIGN spec=/new/spec.md plan=/new/plan.md spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-110 spec-sha=%s plan-sha=%s\n' "$SHA_P" "$SHA_P" "$SHA_S" "$SHA_P" > "$B/FIXT-110-N2-design-2026-12-09.md"
wdoc FIXT-102; echo "SPEC ok FIXT-102 /s O-R1-1" > "$S/sc-FIXT-102"
wdoc FIXT-103; echo "SPEC-STALE FIXT-103 x" > "$S/sc-FIXT-103"
wdoc FIXT-104 ' route=spec-review'
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN keys=FIXT-105\n' > "$B/FIXT-105-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a plan=/s/b spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-106,FIXT-107 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-106-N1-design-2026-12-09.md"
out="$(bash "$SL" list --bucket "$B" 2>&1)"; rc=$?
check 'T6 list returns rc 0' 0 "$rc"
has 'T6 the newer of two bullets for a key is used' "$out" "$(printf 'FIXT-110\t%s/FIXT-110-N2-design-2026-12-09.md\t/new/spec.md\t/new/plan.md\t/s/r1\t/s/r2\t%s\t%s\tspec' "$B" "$SHA_S" "$SHA_P")"
hasnt 'T6 the older bullet is not listed' "$out" '/old/spec.md'
has 'T6 a plain row is tab-separated and ends in spec' "$out" "$(printf 'FIXT-101\t%s/FIXT-101-N1-design-2026-12-09.md\t%s/specs/FIXT-101-spec.md' "$B" "$B")"
hasnt 'T6 a key with SPEC ok is dropped' "$out" 'FIXT-102'
has 'T6 a SPEC-STALE key prints STALE' "$out" 'STALE FIXT-103'
has 'T6 a route=spec-review bullet prints REVIEW' "$out" "REVIEW FIXT-104 $B/FIXT-104-N1-design-2026-12-09.md"
has 'T6 a legacy bullet with no fields prints NOFILES' "$out" "NOFILES FIXT-105 $B/FIXT-105-N1-design-2026-12-09.md"
has 'T6 a keys=K1,K2 bullet prints MULTI' "$out" "MULTI FIXT-106,FIXT-107 $B/FIXT-106-N1-design-2026-12-09.md"
check 'T6 REVIEW, NOFILES, MULTI and STALE rows are not plain' 0 "$(printf '%s\n' "$out" | grep -E '^(REVIEW|NOFILES|MULTI|STALE) ' | grep -c "$(printf '\t')")"
echo 3 > "$S/sc-rc"; bash "$SL" list --bucket "$B" >/dev/null 2>&1; rc=$?
check 'T6 list returns rc 1 when spec-check cannot be read' 1 "$rc"
rm -f "$S/sc-rc"
bash "$SL" list --bucket "$E/no-such-bucket" >/dev/null 2>&1; rc=$?
check 'T6 list returns rc 2 for a bucket that does not exist' 2 "$rc"
fresh
printf '# T\n\n## Results\n\n- 09:00 LIVE — READY-TO-SIGN spec=/s/a\\b plan=/s/b spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-121,FIXT-122 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-121-N1-design-2026-12-08.md"
touch -d '2 days ago' "$B/FIXT-121-N1-design-2026-12-08.md"
wdoc FIXT-121
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/c plan=/s/d spec-return=/s/r1 plan-return=/s/r2 keys=NOKEY-123 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/NOKEY-123-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a\n' > "$B/scratch-note.md"
out="$(bash "$SL" list --bucket "$B" 2>&1)"
has 'T6 a multi-key row names only the keys its bullet still owns' "$out" "MULTI FIXT-122 $B/FIXT-121-N1-design-2026-12-08.md"
hasnt 'T6 a key a newer bullet took over is not in the older multi-key row' "$out" 'MULTI FIXT-121'
has 'T6 a real ticket key that starts with NOKEY is a plain row' "$out" "$(printf 'NOKEY-123\t%s/NOKEY-123-N1-design-2026-12-09.md' "$B")"
has 'T6 a bullet that names no key prints NOKEY' "$out" "NOKEY $B/scratch-note.md"
chmod 000 "$B/scratch-note.md"; out="$(bash "$SL" list --bucket "$B" 2>&1)"; rc=$?
chmod 644 "$B/scratch-note.md"
check 'T6 list returns rc 0 beside a worker document it cannot read' 0 "$rc"
has 'T6 a worker document it cannot read prints UNREAD' "$out" "UNREAD $B/scratch-note.md"
has 'T6 the readable documents are still listed beside it' "$out" 'MULTI FIXT-122'


echo "== T6: the same key in two documents, keyless bullets, a bounded spec-check =="
fresh
wdoc FIXT-131
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/other/spec.md plan=/other/plan.md spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-131 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-131-N2-design-2026-12-10.md"
touch -d '3 days ago' "$B/FIXT-131-N2-design-2026-12-10.md"
wdoc FIXT-132; cp "$B/FIXT-132-N1-design-2026-12-09.md" "$B/FIXT-132-N2-design-2026-12-10.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a\n- 10:05 LIVE — READY-TO-SIGN spec=/s/b\n' > "$B/scratch-two.md"
out="$(bash "$SL" list --bucket "$B" 2>&1)"
has 'T6 documents that disagree on a key print CONFLICT, whatever their file times' "$out" "CONFLICT FIXT-131 $B/FIXT-131-N1-design-2026-12-09.md $B/FIXT-131-N2-design-2026-12-10.md"
hasnt 'T6 a conflicted key has no plain row' "$out" "$(printf 'FIXT-131\t')"
touch -d '3 days ago' "$B/FIXT-131-N1-design-2026-12-09.md"; touch "$B/FIXT-131-N2-design-2026-12-10.md"
check 'T6 the CONFLICT row does not depend on file times' "$(printf '%s\n' "$out" | grep '^CONFLICT')" "$(bash "$SL" list --bucket "$B" 2>&1 | grep '^CONFLICT')"
has 'T6 documents that agree on a key list it once, from the first document by name' "$out" "$(printf 'FIXT-132\t%s/FIXT-132-N1-design-2026-12-09.md' "$B")"
hasnt 'T6 documents that agree on a key print no CONFLICT' "$out" 'CONFLICT FIXT-132'
check 'T6 two keyless bullets in one document print two NOKEY rows' 2 "$(printf '%s\n' "$out" | grep -c "^NOKEY $B/scratch-two.md")"
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    fresh
    wdoc FIXT-141
    mkfifo "$W/never"
    printf '#!/usr/bin/env bash\nread -t 20 -r _ <> "%s/never"\necho "NO-SPEC FIXT-141"\n' "$W" > "$W/slowcli"; chmod +x "$W/slowcli"
    out="$(env -u SIGN_LAUNCH_JIRA OWE_JIRA_CLI="$W/slowcli" SIGN_LAUNCH_SPEC_TIMEOUT=1 "$_TIMEOUT_BIN" 15 bash "$SL" list --bucket "$B" 2>&1)"; rc=$?
    check 'T6 a spec-check that never answers is UNREAD (rc 1), not a hang' 1 "$rc"
    has 'T6 the bounded spec-check names the cause' "$out" 'UNREAD'
else
    echo "skip - T6 bounded spec-check: no timeout binary"
fi
fresh
wdoc FIXT-151
nb="$E/nonode"; mkdir -p "$nb" "$E/nd"
for c in awk basename bash cat cut date dirname env grep head ls mkdir mktemp od rm sed sort tr touch; do ln -s "$(command -v "$c")" "$nb/$c"; done
printf '#!/usr/bin/env bash\necho "NO-SPEC FIXT-151"\n' > "$E/nd/node"; chmod +x "$E/nd/node"
: > "$W/cli.js"
out="$(env -u SIGN_LAUNCH_JIRA PATH="$nb" OWE_JIRA_CLI="$W/cli.js" RESOLVE_NODE_PROBE_DIRS="$E/nd" "$BASH" "$SL" list --bucket "$B" 2>&1)"
has 'T6 a node that is off PATH is found by the spec-check call' "$out" "$(printf 'FIXT-151\t')"

echo "== T7: launch pre-check, release, cap =="
fresh
wdoc FIXT-201; wdoc FIXT-202; wdoc FIXT-203; wdoc FIXT-204
printf 'SIGN-CHECK REFUSED: broken seal\n' > "$S/sign-FIXT-201"; echo 1 > "$S/sign-FIXT-201.rc"
: > "$S/op-FIXT-202"
printf 'SIGN-CHECK OK spec-sha=%s plan-sha=%s\n' "$SHA_P" "$SHA_P" > "$S/sign-FIXT-204"
out="$(lrun)"; rc=$?
check 'T7 launch returns rc 0' 0 "$rc"
has 'T7 a sign-check refusal prints SKIP' "$out" 'SKIP FIXT-201'
has 'T7 an operator signer prints OPERATOR' "$out" 'OPERATOR FIXT-202'
has 'T7 differing shas print SKIP <KEY> shas' "$out" 'SKIP FIXT-204 shas'
has 'T7 a clean key is LAUNCHED' "$out" 'LAUNCHED FIXT-203'
check 'T7 only the clean key is armed' 1 "$(cnt "$S/arm.calls" '')"
check 'T7 signer-check is never called without --spec' 0 "$(cnt "$S/jira.bad" '')"
has 'T7 signer-check is called with --spec' "$(cat "$S/jira.calls")" 'release signer-check FIXT-203 --spec'
has 'T7 preflight runs with CADENCE_USAGE_LAUNCH=1' "$(cat "$S/pf.calls")" 'CADENCE_USAGE_LAUNCH=1'
has 'T7 the arm is the signer role on sonnet at standard context' "$(cat "$S/arm.calls")" '--role signer'
has 'T7 the arm names the model' "$(cat "$S/arm.calls")" 'claude-sonnet-5-5 standard'
has 'T7 the manifest row is added on the native lane' "$(cat "$S/fm.calls")" '--lane native'
sd="$(ls "$B"/FIXT-203-S*-sign-*.md)"
has 'T7 the doc carries the signer header' "$(cat "$sd")" 'sign-key: FIXT-203'
has 'T7 the doc carries the release from the fixVersion' "$(cat "$sd")" 'sign-release: R1'
has 'T7 the doc carries the lock token the launcher took' "$(cat "$sd")" 'sign-lock-token: tok'
has 'T7 the doc carries the spec sha' "$(cat "$sd")" "spec sha is \`$SHA_S\`"
hasnt 'T7 no placeholder is left in the doc' "$(cat "$sd")" '{{'
has 'T7 the lock is taken on the signer doc' "$(cat "$S/ql.calls")" "acquire $sd"

echo "== T7: release from fixVersion =="
fresh
wdoc FIXT-211; wdoc FIXT-212; wdoc FIXT-213
echo NONE > "$S/fv-FIXT-211"; echo 'R1, R2' > "$S/fv-FIXT-212"; echo R9 > "$S/fv-FIXT-213"
out="$(lrun)"
has 'T7 a key with no fixVersion prints SKIP <KEY> release' "$out" 'SKIP FIXT-211 release'
has 'T7 a key with two fixVersions prints SKIP <KEY> release' "$out" 'SKIP FIXT-212 release'
has 'T7 a key whose release has no release.json prints SKIP <KEY> release' "$out" 'SKIP FIXT-213 release'
check 'T7 none of them is armed' 0 "$(cnt "$S/arm.calls" '')"

echo "== T7: preflight, max, dry run =="
fresh
wdoc FIXT-221
echo SKIPPED-BANK > "$S/pf"
out="$(lrun)"; rc=$?
check 'T7 SKIPPED-BANK exits 3' 3 "$rc"
check 'T7 SKIPPED-BANK arms nothing' 0 "$(cnt "$S/arm.calls" '')"
rm -f "$S/pf"
out="$(lrun --max 9)"; rc=$?
check 'T7 --max 9 is refused (rc 2)' 2 "$rc"
check 'T7 a refused --max arms nothing' 0 "$(cnt "$S/arm.calls" '')"
before="$(find "$B" -type f | sort | xargs md5sum | md5sum)"
out="$(lrun --dry-run)"; rc=$?
after="$(find "$B" -type f | sort | xargs md5sum | md5sum)"
check 'T7 --dry-run returns rc 0' 0 "$rc"
has 'T7 --dry-run prints WOULD-LAUNCH' "$out" 'WOULD-LAUNCH FIXT-221'
check 'T7 --dry-run leaves the bucket and manifest unchanged' "$before" "$after"
check 'T7 --dry-run arms nothing and writes no manifest row' 00 "$(cnt "$S/arm.calls" '')$(cnt "$S/fm.calls" '^add')"
fresh
wdoc FIXT-283
lrun --dry-run >/dev/null
check 'T7 --dry-run takes no lock file in the bucket' 0 "$([ -e "$B/.sign-launch.lock" ] && echo 1 || echo 0)"

echo "== T7: an unreadable worker document stops every launch =="
unread_fixture() {
    fresh
    wdoc FIXT-601; wdoc FIXT-602
    printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/c plan=/s/d spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-601 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-601-N2-design-2026-12-10.md"
    chmod 000 "$B/FIXT-601-N2-design-2026-12-10.md"
}
unread_fixture
out="$(lrun)"; rc=$?
chmod 644 "$B/FIXT-601-N2-design-2026-12-10.md"
check 'T7 launch beside an unreadable worker document returns rc 0, like the other SKIP rows' 0 "$rc"
has 'T7 launch prints UNREAD for the document it cannot read' "$out" "UNREAD $B/FIXT-601-N2-design-2026-12-10.md"
has 'T7 the key the unreadable document may share prints SKIP <KEY> unread' "$out" 'SKIP FIXT-601 unread'
has 'T7 an unrelated candidate key prints SKIP <KEY> unread too' "$out" 'SKIP FIXT-602 unread'
hasnt 'T7 nothing is LAUNCHED while a worker document is unreadable' "$out" 'LAUNCHED'
check 'T7 an unreadable worker document arms nothing, takes no doc lock and adds no manifest row' 000 "$(cnt "$S/arm.calls" '')$(cnt "$S/ql.calls" '')$(cnt "$S/fm.calls" '^add')"
check 'T7 an unreadable worker document leaves no signer doc' 0 "$(ls "$B"/*-S*-sign-*.md 2>/dev/null | wc -l | tr -d ' ')"
unread_fixture
before="$(find "$B" -type f | sort | xargs md5sum | md5sum)"
out="$(lrun --dry-run)"; rc=$?
after="$(find "$B" -type f | sort | xargs md5sum | md5sum)"
chmod 644 "$B/FIXT-601-N2-design-2026-12-10.md"
check 'T7 --dry-run beside an unreadable worker document returns rc 0' 0 "$rc"
has 'T7 --dry-run prints UNREAD' "$out" "UNREAD $B/FIXT-601-N2-design-2026-12-10.md"
has 'T7 --dry-run prints SKIP <KEY> unread for the shared key' "$out" 'SKIP FIXT-601 unread'
has 'T7 --dry-run prints SKIP <KEY> unread for the unrelated key' "$out" 'SKIP FIXT-602 unread'
hasnt 'T7 --dry-run prints no WOULD-LAUNCH while a worker document is unreadable' "$out" 'WOULD-LAUNCH'
check 'T7 --dry-run beside an unreadable document leaves the bucket unchanged' "$before" "$after"
check 'T7 --dry-run beside an unreadable document takes no lock file' 0 "$([ -e "$B/.sign-launch.lock" ] && echo 1 || echo 0)"
fresh
wdoc FIXT-611; wdoc FIXT-612
out="$(lrun)"
has 'T7 control: every document readable still launches the first key' "$out" 'LAUNCHED FIXT-611'
has 'T7 control: every document readable still launches the second key' "$out" 'LAUNCHED FIXT-612'
hasnt 'T7 control: no UNREAD row when every document is readable' "$out" 'UNREAD'
hasnt 'T7 control: no unread SKIP when every document is readable' "$out" 'unread'
fresh
wdoc FIXT-281
out="$(lrun --max 08)"; rc=$?
has 'T7 --max 08 reads as decimal and launches' "$out" 'LAUNCHED FIXT-281'
fresh
wdoc FIXT-282
out="$(cd "$E" && bash "$SL" launch --chief "$CHIEF" --manifest "$MAN" --bucket b 2>&1)"
has 'T7 a relative --bucket launches with an absolute doc path' "$out" "LAUNCHED FIXT-282 $B/"
fresh
for n in 231 232 233 234 235 236; do wdoc FIXT-$n; done
out="$(lrun --max 4)"
check 'T7 six keys with --max 4 arm four' 4 "$(cnt "$S/arm.calls" '')"
check 'T7 six keys with --max 4 print four LAUNCHED' 4 "$(printf '%s\n' "$out" | grep -c '^LAUNCHED')"
check 'T7 six keys with --max 4 print two QUEUED' 2 "$(printf '%s\n' "$out" | grep -c '^QUEUED')"

echo "== T7: liveness =="
fresh
wdoc FIXT-241
d="$(sdoc FIXT-241 aaaaaaaa 'LIVE adopted' 30)"; echo live > "$S/census-$(basename "$d")"
out="$(lrun)"
has 'T7 a doc a live process carries prints LIVE' "$out" "LIVE FIXT-241 $d"
check 'T7 a LIVE key is not armed' 0 "$(cnt "$S/arm.calls" '')"
echo unreadable > "$S/census-$(basename "$d")"
out="$(lrun)"
has 'T7 an unreadable census counts as live' "$out" 'LIVE FIXT-241'
fresh
wdoc FIXT-242
out1="$(lrun)"; out2="$(lrun)"
has 'T7 the first run arms the key' "$out1" 'LAUNCHED FIXT-242'
has 'T7 the second run inside the arm window prints LIVE' "$out2" 'LIVE FIXT-242'
check 'T7 two back-to-back runs arm the key once' 1 "$(cnt "$S/arm.calls" '')"
fresh
wdoc FIXT-243
d="$(sdoc FIXT-243 bbbbbbbb '' 20)"
out="$(lrun)"
has 'T7 a never-adopted doc older than 10 minutes prints ORPHAN' "$out" "ORPHAN FIXT-243 $d"
has 'T7 its lock is released' "$(cat "$S/ql.calls")" "release $d tok0"
has 'T7 the same run starts a fresh signer' "$out" 'LAUNCHED FIXT-243'
fresh
wdoc FIXT-244; echo "SPEC ok FIXT-244 /s O-R1-2" > "$S/sc-FIXT-244"
d="$(sdoc FIXT-244 cccccccc 'LIVE adopted' 30)"
out="$(lrun)"
has 'T7 a doc whose process died after the signature prints ORPHAN carrying SPEC ok' "$out" "ORPHAN FIXT-244 $d SPEC ok FIXT-244"
check 'T7 a signed orphan arms nothing' 0 "$(cnt "$S/arm.calls" '')"
has 'T7 the marker is read through worker_tail_status' "$(cat "$S/tail.calls")" "worker_tail_status $d"

echo "== T7: BLOCKED-HELD, retry, WRAPPED-UNSIGNED =="
fresh
wdoc FIXT-251
d="$(sdoc FIXT-251 dddddddd 'BLOCKED — NEEDS-OPERATOR spend-grant spec.md:12' 30)"
out1="$(lrun)"; out2="$(lrun)"
has 'T7 a BLOCKED doc with unchanged shas prints BLOCKED-HELD' "$out1" "BLOCKED-HELD FIXT-251 $d"
has 'T7 BLOCKED-HELD shows the bullet text' "$out1" 'NEEDS-OPERATOR spend-grant spec.md:12'
has 'T7 BLOCKED-HELD holds on a second run' "$out2" 'BLOCKED-HELD FIXT-251'
check 'T7 BLOCKED-HELD arms nothing on two runs' 0 "$(cnt "$S/arm.calls" '')"
out="$(lrun --retry FIXT-251)"
has 'T7 --retry arms the held key' "$out" 'LAUNCHED FIXT-251'
check 'T7 --retry arms once' 1 "$(cnt "$S/arm.calls" '')"
fresh
wdoc FIXT-252
d="$(sdoc FIXT-252 eeeeeeee 'BLOCKED — NEEDS-OPERATOR x y:1' 30 "$SHA_P")"
out="$(lrun)"
has 'T7 changed shas arm a BLOCKED key' "$out" 'LAUNCHED FIXT-252'
check 'T7 changed shas arm once' 1 "$(cnt "$S/arm.calls" '')"
fresh
wdoc FIXT-253
d="$(sdoc FIXT-253 ffffffff 'WRAPPED — done' 30)"
out="$(lrun)"
has 'T7 a WRAPPED doc whose key reads NO-SPEC prints WRAPPED-UNSIGNED' "$out" "WRAPPED-UNSIGNED FIXT-253 $d"
check 'T7 WRAPPED-UNSIGNED arms nothing' 0 "$(cnt "$S/arm.calls" '')"

echo "== T7: the four manifest-row removals =="
fresh
wdoc FIXT-261; echo "SPEC ok FIXT-261 /s O-R1-3" > "$S/sc-FIXT-261"
d="$(sdoc FIXT-261 11111111 'WRAPPED — SIGNED FIXT-261' 30)"
lrun >/dev/null
has 'T7 row removal 1: a signed key drops its row' "$(cat "$S/fm.calls")" "remove $MAN $d"
fresh
wdoc FIXT-262
d="$(sdoc FIXT-262 22222222 'BLOCKED — NEEDS-OPERATOR x y:1' 30)"
lrun >/dev/null
has 'T7 row removal 2: BLOCKED-HELD drops its row' "$(cat "$S/fm.calls")" "remove $MAN $d"
fresh
wdoc FIXT-263
d="$(sdoc FIXT-263 33333333 'WRAPPED — done' 30)"
lrun >/dev/null
has 'T7 row removal 3: WRAPPED-UNSIGNED drops its row' "$(cat "$S/fm.calls")" "remove $MAN $d"
fresh
wdoc FIXT-264
d="$(sdoc FIXT-264 44444444 'BLOCKED — NEEDS-OPERATOR x y:1' 30 "$SHA_P")"
lrun >/dev/null
has 'T7 row removal 4: a newer armed doc drops the older doc row' "$(cat "$S/fm.calls")" "remove $MAN $d"
fresh
wdoc FIXT-265
d="$(sdoc FIXT-265 55555555 'LIVE adopted' 30)"; echo live > "$S/census-$(basename "$d")"
lrun >/dev/null
hasnt 'T7 a live doc keeps its row' "$(cat "$S/fm.calls" 2>/dev/null)" "remove $MAN $d"
fresh
wdoc FIXT-266; echo "SPEC ok FIXT-266 /s O-R1-4" > "$S/sc-FIXT-266"
d="$(sdoc FIXT-266 66666666 'WRAPPED — SIGNED FIXT-266' 30)"
export SIGN_LAUNCH_FLEET="$HERE/fleet-manifest.sh"
bash "$HERE/fleet-manifest.sh" add "$MAN" "$d" --lane native >/dev/null 2>&1
check 'T7 the real manifest holds the signer row first' 1 "$(jq '.workers | length' "$MAN")"
lrun >/dev/null
check 'T7 the real manifest drops the signer row' 0 "$(jq '.workers | length' "$MAN")"
fresh; wdoc FIXT-268; export SIGN_LAUNCH_FLEET="$HERE/fleet-manifest.sh"
out="$(lrun)"
check 'T7 the real manifest gets the launched signer row' 1 "$(jq '.workers | length' "$MAN")"
check 'T7 the signer row is on the native lane' native "$(jq -r '.workers[0].lane' "$MAN")"

echo "== T7: a conflicted key =="
fresh
wdoc FIXT-271
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/other/spec.md plan=/other/plan.md spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-271 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-271-N2-design-2026-12-10.md"
out="$(lrun --keys FIXT-271)"
has 'T7 a key whose documents disagree prints SKIP <KEY> conflict' "$out" 'SKIP FIXT-271 conflict'
check 'T7 a conflicted key arms nothing' 0 "$(cnt "$S/arm.calls" '')"
out="$(lrun)"
has 'T7 a launch without --keys prints SKIP <KEY> conflict' "$out" 'SKIP FIXT-271 conflict'
fresh
d="$(sdoc FIXT-272 77777777 'BLOCKED — NEEDS-OPERATOR x y:1' 30)"
lrun >/dev/null
has 'T7 a BLOCKED signer whose key left the unsigned list drops its row' "$(cat "$S/fm.calls")" "remove $MAN $d"

echo "== render =="
fresh
SC="$E/scratch"; mkdir -p "$SC"
out="$(bash "$SL" render --scratch-bucket "$SC" --key FIXT-301 --release R1 --spec "$B/specs/a-spec.md" --plan "$B/specs/a-plan.md" --spec-return /s/r1 --plan-return /s/r2 2>&1)"; rc=$?
check 'render returns rc 0 in a scratch bucket' 0 "$rc"
rd="$(ls "$SC"/FIXT-301-S*-sign-*.md 2>/dev/null | head -n 1)"
check 'render writes one doc' 1 "$(ls "$SC"/FIXT-301-S*-sign-*.md 2>/dev/null | wc -l | tr -d ' ')"
has 'render prints the doc path' "$out" "$rd"
has 'render prints the headed-arm signer line' "$out" '--role signer'
has 'render prints the lock root the arm must adopt under' "$out" "HANDOVER_DIR=$SC"
has 'render takes the doc lock in the scratch bucket' "$(cat "$S/ql.calls")" "$SC acquire $rd"
hasnt 'render leaves no placeholder' "$(cat "$rd")" '{{'
hasnt 'render without --probe leaves the probe step empty' "$(cat "$rd")" 'commit --allow-empty'
printf '{"schema":1,"workers":[]}\n' > "$SC/x.fleet.json"
bash "$SL" render --scratch-bucket "$SC" --key FIXT-302 --release R1 --spec /s/a --plan /s/b --spec-return /s/r1 --plan-return /s/r2 >/dev/null 2>&1; rc=$?
check 'render refuses a bucket holding a fleet manifest' 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check 'render writes nothing into the refused bucket' 0 "$(ls "$SC"/FIXT-302-* 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$SC/x.fleet.json"
bash "$SL" render --scratch-bucket "$B" --key FIXT-303 --release R1 --spec /s/a --plan /s/b --spec-return /s/r1 --plan-return /s/r2 >/dev/null 2>&1; rc=$?
check 'render refuses the live bucket (a chief doc and a fleet manifest)' 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check 'render writes no doc into the live bucket' 0 "$(ls "$B"/FIXT-303-* 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$MAN"; bash "$SL" render --scratch-bucket "$B" --key FIXT-304 --release R1 --spec /s/a --plan /s/b --spec-return /s/r1 --plan-return /s/r2 >/dev/null 2>&1; rc=$?
check 'render refuses a bucket holding only a chief doc' 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
out="$(bash "$SL" render --scratch-bucket "$SC" --key FIXT-305 --release R1 --spec /s/a --plan /s/b --spec-return /s/r1 --plan-return /s/r2 --probe 2>&1)"
has 'render --probe fills the probe step' "$(cat "$(ls "$SC"/FIXT-305-S*-sign-*.md)")" 'commit --allow-empty -m probe'
fresh
SC="$E/scratch"; mkdir -p "$SC"
printf 'sign-lock-token: {{LOCK_TOKEN}}\n{{BOGUS}}\n' > "$W/bad-template.md"
SIGN_LAUNCH_TEMPLATE="$W/bad-template.md" bash "$SL" render --scratch-bucket "$SC" --key FIXT-306 --release R1 --spec /s/a --plan /s/b --spec-return /s/r1 --plan-return /s/r2 >/dev/null 2>&1; rc=$?
check 'render fails on a template placeholder it does not fill' 1 "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check 'render leaves no doc after a failed fill' 0 "$(ls "$SC"/FIXT-306-* 2>/dev/null | wc -l | tr -d ' ')"
check 'render releases the doc lock after a failed fill, with the token it took' 1 "$(grep -cE ' release .*FIXT-306-S[0-9a-f]+-sign-.*\.md tok[0-9]+$' "$S/ql.calls")"

echo "== the name-list cross-check =="
unset SIGN_LAUNCH_TEMPLATE
TPL="$REPO/docs/handover/signer-template.md"
names="$(head -n 30 "$TPL" | sed -nE 's/^sign-([a-z-]+):.*/\1/p')"
check 'the real template has the seven header lines' 7 "$(printf '%s\n' "$names" | grep -c .)"
harm="$(sed -n 's/.*for _h in \(.*\); do.*/\1/p' "$REPO/scripts/handover/headed-arm.sh" | head -n 1)"
for h in $names; do
    case " $harm " in *" $h "*) echo "ok - headed-arm.sh reads sign-$h" ;; *) echo "FAIL - headed-arm.sh does not read sign-$h"; fails=$((fails + 1)) ;; esac
    [ "$h" = lock-token ] && continue
    mapped="HIMMEL_SIGN_$(printf '%s' "${h//-/_}" | tr '[:lower:]' '[:upper:]')"
    for g in "$REPO/scripts/hooks/guard-rm-writes.sh" "$REPO/marketplace/plugins/himmel-ops/hooks/guard-rm-writes.sh"; do
        grep -q "$mapped" "$g" && echo "ok - ${g#"$REPO"/} names $mapped" || { echo "FAIL - ${g#"$REPO"/} lacks $mapped"; fails=$((fails + 1)); }
    done
done
fresh; unset SIGN_LAUNCH_TEMPLATE
out="$(bash "$SL" render --scratch-bucket "$E/sc2" --key FIXT-306 --release R1 --spec "$B/specs/a-spec.md" --plan "$B/specs/a-plan.md" --spec-return /s/r1 --plan-return /s/r2 2>&1)"; rc=$?
check 'render fills the real template' 0 "$rc"
rd="$(ls "$E"/sc2/FIXT-306-S*-sign-*.md 2>/dev/null | head -n 1)"
hasnt 'the real template renders with no placeholder left' "$(cat "$rd" 2>/dev/null)" '{{'
check 'the real template renders under 4 KB' 1 "$([ "$(wc -c < "$rd" 2>/dev/null || echo 99999)" -le 4096 ] && echo 1 || echo 0)"
has 'the real template carries the sha sentence launch reads' "$(cat "$rd" 2>/dev/null)" 'The spec sha is `'

echo "== T8: doctor C119 parity =="
fresh
wdoc FIXT-401; wdoc FIXT-402; echo "SPEC ok FIXT-402 /s O-R1-5" > "$S/sc-FIXT-402"
wdoc FIXT-403; echo "SPEC-STALE FIXT-403 x" > "$S/sc-FIXT-403"
wdoc FIXT-404 ' route=spec-review'
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN keys=FIXT-405\n' > "$B/FIXT-405-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a plan=/s/b spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-406,FIXT-407 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-406-N1-design-2026-12-09.md"
mkdir -p "$E/home" "$E/claude" "$E/mirror"
export HIMMEL_DOCTOR_SPEC_CHECK_PROBE="$W/probe"
rows="$(bash "$SL" list --bucket "$B" 2>/dev/null)"
doc="$(HIMMEL_BUCKET_DIR="$B" HIMMEL_JIRA_MIRROR="$E/mirror" HOME="$E/home" CLAUDE_DIR="$E/claude" bash "$REPO/scripts/himmel-doctor.sh" --root "$REPO" --no-color --only C119 2>&1)"
has 'T8 the doctor WARNs on the unsigned set' "$doc" 'WARN C119-unsigned-ready'
for k in FIXT-401 FIXT-403 FIXT-404 FIXT-405 FIXT-406 FIXT-407; do has "T8 doctor shows $k like list" "$doc" "$k"; done
hasnt 'T8 doctor drops the signed key like list' "$doc" 'FIXT-402'
for stem in FIXT-401-N1-design-2026-12-09 FIXT-404-N1-design-2026-12-09 FIXT-405-N1-design-2026-12-09 FIXT-406-N1-design-2026-12-09; do has "T8 doctor shows the document $stem" "$doc" "$stem"; done
has 'T8 the remedy names sign-launch.sh launch' "$doc" 'sign-launch.sh launch --chief'

has 'T8 list prints a plain row for FIXT-401 (control)' "$rows" "$(printf 'FIXT-401\t%s/FIXT-401-N1-design-2026-12-09.md' "$B")"
list_keys="$(printf '%s\n' "$rows" | grep -oE 'FIXT-[0-9]+' | sort -u | tr '\n' ' ')"
doc_keys="$(printf '%s\n' "$doc" | grep -oE 'FIXT-[0-9]+' | sort -u | tr '\n' ' ')"
check 'T8 the doctor reports exactly the keys list reports' "$list_keys" "$doc_keys"
drun() { HIMMEL_BUCKET_DIR="$1" HIMMEL_JIRA_MIRROR="$E/mirror" HOME="$E/home" CLAUDE_DIR="$E/claude" bash "$REPO/scripts/himmel-doctor.sh" --root "$REPO" --no-color --only C119 2>&1; }
check 'T8 the dead _c119_key_closed is gone from the doctor' 0 "$(grep -c '_c119_key_closed' "$REPO/scripts/himmel-doctor.sh" || true)"
B2="$E/chiefprose"; mkdir -p "$B2"
printf '# CH — CHIEF\n\n## Results\n\n- 09:00 LIVE — FIXT-410 is READY-TO-SIGN keys=FIXT-410\n' > "$B2/HIMMEL-nextleg-chief.md"
has 'T8 a bucket whose only READY-TO-SIGN text is chief prose says no worker document holds one' "$(drun "$B2")" 'OK   C119-unsigned-ready: no worker document holds a READY-TO-SIGN bullet'
B3="$E/twokeyless"; mkdir -p "$B3"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a\n- 10:05 LIVE — READY-TO-SIGN spec=/s/b\n' > "$B3/scratch-two.md"
has 'T8 two keyless bullets in one document are counted as two' "$(drun "$B3")" 'INFO C119-unsigned-ready: 2 READY-TO-SIGN bullet(s) name no valid ticket key'
B4="$E/unreadable"; mkdir -p "$B4"
wdoc FIXT-501; mv "$B/FIXT-501-N1-design-2026-12-09.md" "$B4/"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN keys=FIXT-502\n' > "$B4/FIXT-502-N1-design-2026-12-09.md"; chmod 000 "$B4/FIXT-502-N1-design-2026-12-09.md"
out="$(drun "$B4")"; chmod 644 "$B4/FIXT-502-N1-design-2026-12-09.md"
has 'T8 one unreadable worker document does not stop the others being judged' "$out" 'WARN C119-unsigned-ready'
has 'T8 the judged document names its key' "$out" 'FIXT-501'
has 'T8 the unreadable document is reported as not judged' "$out" 'INFO C119-unsigned-ready: 1 worker document(s) could not be read'
B5="$E/conflict"; mkdir -p "$B5"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a plan=/s/b spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-511 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B5/FIXT-511-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/c plan=/s/d spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-511 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B5/FIXT-511-N2-design-2026-12-10.md"
out="$(drun "$B5")"
has 'T8 documents that disagree on a key are reported, not dropped' "$out" 'FIXT-511'
if [ "$fails" -eq 0 ]; then echo "PASS - test-sign-launch.sh"; exit 0; fi
echo "FAIL - test-sign-launch.sh ($fails failure(s))"
exit 1

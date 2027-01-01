#!/usr/bin/env bash
# shellcheck disable=SC2012,SC2015,SC2016,SC2034  # A && B || C is the check idiom; single-quoted stub bodies expand at run time
# Promise: list and doctor C119 agree on the unsigned READY-TO-SIGN set.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../lib/portable-time.sh
. "$HERE/../../lib/portable-time.sh" || exit 1
REPO="$(cd "$HERE/../../.." && pwd)"
SL="$REPO/scripts/handover/sign-launch.sh"
OLD_SL="$HERE/sign-launch.sh"
if ! command -v flock >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "skip - test-sign-launch.sh: needs flock and jq (the chief kit is Linux-only)"
    exit 0
fi
. "$REPO/scripts/lib/prim.sh"
. "$REPO/scripts/lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
tmp="$(tmpdir)" || { echo "FAIL: tmpdir" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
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
esac
exit 0
EOF
    cat > "$W/probe" <<'EOF'
#!/usr/bin/env bash
exec "$STUB_JIRA" release spec-check "$@"
EOF
    chmod +x "$W"/jira "$W"/probe
}

fresh() {
    rm -rf "$E"; mkdir -p "$B" "$S" "$E/rel/R1" "$B/specs" "$E/mirror"
    echo '{}' > "$E/rel/R1/release.json"
    write_stubs
    printf '# chief\n' > "$CHIEF"
    printf '{"schema":1,"workers":[]}\n' > "$MAN"
    export STUB_STATE="$S" SHA_S SHA_P STUB_JIRA="$W/jira" HIMMEL_RELEASE_STATE_DIR="$E/rel" HANDOVER_DIR="$E" HIMMEL_JIRA_MIRROR="$E/mirror"
    export SIGN_LAUNCH_JIRA="$W/jira"
    unset HIMMEL_DOCTOR_SPEC_CHECK_PROBE SIGN_LAUNCH_SPEC_CHECK HIMMEL_BUCKET_DIR
}

wdoc() {
    local key="$1" extra="${2:-}" f="$B/$1-N1-design-2026-12-09.md"
    printf '# T — design — worker N1\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE — READY-TO-SIGN spec=%s/specs/%s-spec.md plan=%s/specs/%s-plan.md spec-return=/s/r1 plan-return=/s/r2 keys=%s spec-sha=%s plan-sha=%s%s\n' \
        "$B" "$key" "$B" "$key" "$key" "$SHA_S" "$SHA_P" "$extra" > "$f"
    : > "$B/specs/$key-spec.md"; : > "$B/specs/$key-plan.md"
}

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
portable_touch_ago 2880 "$B/FIXT-121-N1-design-2026-12-08.md"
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
portable_touch_ago 4320 "$B/FIXT-131-N2-design-2026-12-10.md"
wdoc FIXT-132; cp "$B/FIXT-132-N1-design-2026-12-09.md" "$B/FIXT-132-N2-design-2026-12-10.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a\n- 10:05 LIVE — READY-TO-SIGN spec=/s/b\n' > "$B/scratch-two.md"
out="$(bash "$SL" list --bucket "$B" 2>&1)"
has 'T6 documents that disagree on a key print CONFLICT, whatever their file times' "$out" "CONFLICT FIXT-131 $B/FIXT-131-N1-design-2026-12-09.md $B/FIXT-131-N2-design-2026-12-10.md"
hasnt 'T6 a conflicted key has no plain row' "$out" "$(printf 'FIXT-131\t')"
portable_touch_ago 4320 "$B/FIXT-131-N1-design-2026-12-09.md"; touch "$B/FIXT-131-N2-design-2026-12-10.md"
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

echo "== the name-list cross-check =="
unset SIGN_LAUNCH_TEMPLATE
TPL="$REPO/docs/handover/signer-template.md"
names="$(head -n 30 "$TPL" | sed -nE 's/^sign-([a-z-]+):.*/\1/p')"
check 'the real template has the seven header lines' 7 "$(printf '%s\n' "$names" | grep -c .)"
for h in $names; do
    [ "$h" = lock-token ] && continue
    mapped="HIMMEL_SIGN_$(printf '%s' "${h//-/_}" | tr '[:lower:]' '[:upper:]')"
    for g in "$REPO/scripts/hooks/guard-rm-writes.sh" "$REPO/marketplace/plugins/himmel-ops/hooks/guard-rm-writes.sh"; do
        grep -q "$mapped" "$g" && echo "ok - ${g#"$REPO"/} names $mapped" || { echo "FAIL - ${g#"$REPO"/} lacks $mapped"; fails=$((fails + 1)); }
    done
done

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
has 'T8 the remedy names sign-launch.sh list' "$doc" 'sign-launch.sh list'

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

echo "== T9: old chief-kit forwarder and symlinked dir =="
fresh
wdoc FIXT-601
out_new="$(bash "$SL" list --bucket "$B" 2>&1)"; rc_new=$?
out_old="$(bash "$OLD_SL" list --bucket "$B" 2>&1)"; rc_old=$?
check 'T9 old path exits 0' 0 "$rc_old"
check 'T9 old path matches new path output' "$out_new" "$out_old"
mkdir -p "$tmp/fwd/real/scripts/handover/chief-kit"
cp "$OLD_SL" "$tmp/fwd/real/scripts/handover/chief-kit/sign-launch.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "sentinel-forwarded:%s\n" "$*"' 'exit 17' > "$tmp/fwd/real/scripts/handover/sign-launch.sh"
chmod +x "$tmp/fwd/real/scripts/handover/sign-launch.sh"
out="$(bash "$tmp/fwd/real/scripts/handover/chief-kit/sign-launch.sh" list --probe one 2>&1)"; rc=$?
check 'T9 old path forwards exit code to ../sign-launch.sh' 17 "$rc"
has 'T9 old path forwards arguments to ../sign-launch.sh' "$out" 'sentinel-forwarded:list --probe one'
ln -s "$tmp/fwd/real/scripts/handover/chief-kit" "$tmp/fwd/linked-kit"
out="$(bash "$tmp/fwd/linked-kit/sign-launch.sh" list --sym two 2>&1)"; rc=$?
check 'T9 symlinked chief-kit forwards exit code' 17 "$rc"
has 'T9 symlinked chief-kit forwards arguments' "$out" 'sentinel-forwarded:list --sym two'

if [ "$fails" -eq 0 ]; then echo "PASS - test-sign-launch.sh"; exit 0; fi
echo "FAIL - test-sign-launch.sh ($fails failure(s))"
exit 1

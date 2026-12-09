#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2034  # A && B || C is the check idiom; single-quoted stub bodies expand at run time
# Promise: sign-launch.sh list and doctor C119 agree on the unsigned READY-TO-SIGN set, from the newest bullet per key.
# test-sign-launch.sh: suite for sign-launch.sh (list) and doctor C119 parity.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SL="$HERE/sign-launch.sh"
if ! command -v flock >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "skip - test-sign-launch.sh: needs flock and jq (the chief kit is Linux-only)"
    exit 0
fi
. "$REPO/scripts/lib/prim.sh"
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
    cat > "$W/probe" <<'EOF'
#!/usr/bin/env bash
exec "$STUB_JIRA" release spec-check "$@"
EOF
    chmod +x "$W"/jira "$W"/probe
}

fresh() {
    rm -rf "$E"; mkdir -p "$B" "$S" "$B/specs"
    write_stubs
    mkdir -p "$E/mirror"
    export STUB_STATE="$S" SHA_S SHA_P STUB_JIRA="$W/jira" SIGN_LAUNCH_JIRA="$W/jira" HIMMEL_JIRA_MIRROR="$E/mirror"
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
touch -d '2 days ago' "$B/FIXT-121-N1-design-2026-12-08.md"
wdoc FIXT-121
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/c plan=/s/d spec-return=/s/r1 plan-return=/s/r2 keys=NOKEY-123 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/NOKEY-123-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a\n' > "$B/scratch-note.md"
out="$(bash "$SL" list --bucket "$B" 2>&1)"
has 'T6 a multi-key row names only the keys its bullet still owns' "$out" "MULTI FIXT-122 $B/FIXT-121-N1-design-2026-12-08.md"
hasnt 'T6 a key a newer bullet took over is not in the older multi-key row' "$out" 'MULTI FIXT-121'
has 'T6 a real ticket key that starts with NOKEY is a plain row' "$out" "$(printf 'NOKEY-123\t%s/NOKEY-123-N1-design-2026-12-09.md' "$B")"
has 'T6 a bullet that names no key prints NOKEY' "$out" "NOKEY $B/scratch-note.md"
chmod 000 "$B/scratch-note.md"; bash "$SL" list --bucket "$B" >/dev/null 2>&1; rc=$?
chmod 644 "$B/scratch-note.md"
check 'T6 list returns rc 1 for a worker document it cannot read' 1 "$rc"


echo "== T8: doctor C119 parity =="
fresh
wdoc FIXT-401; wdoc FIXT-402; echo "SPEC ok FIXT-402 /s O-R1-5" > "$S/sc-FIXT-402"
wdoc FIXT-403; echo "SPEC-STALE FIXT-403 x" > "$S/sc-FIXT-403"
wdoc FIXT-404 ' route=spec-review'
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN keys=FIXT-405\n' > "$B/FIXT-405-N1-design-2026-12-09.md"
printf '# T\n\n## Results\n\n- 10:00 LIVE — READY-TO-SIGN spec=/s/a plan=/s/b spec-return=/s/r1 plan-return=/s/r2 keys=FIXT-406,FIXT-407 spec-sha=%s plan-sha=%s\n' "$SHA_S" "$SHA_P" > "$B/FIXT-406-N1-design-2026-12-09.md"
mkdir -p "$E/home" "$E/claude" "$E/mirror"
export HIMMEL_DOCTOR_SPEC_CHECK_PROBE="$W/probe"
rows="$(bash "$SL" list --bucket "$B" 2>&1)"
doc="$(HIMMEL_BUCKET_DIR="$B" HIMMEL_JIRA_MIRROR="$E/mirror" HOME="$E/home" CLAUDE_DIR="$E/claude" bash "$REPO/scripts/himmel-doctor.sh" --root "$REPO" --no-color --only C119 2>&1)"
has 'T8 the doctor WARNs on the unsigned set' "$doc" 'WARN C119-unsigned-ready'
for k in FIXT-401 FIXT-403 FIXT-404 FIXT-405 FIXT-406 FIXT-407; do has "T8 doctor shows $k like list" "$doc" "$k"; done
hasnt 'T8 doctor drops the signed key like list' "$doc" 'FIXT-402'
for stem in FIXT-401-N1-design-2026-12-09 FIXT-404-N1-design-2026-12-09 FIXT-405-N1-design-2026-12-09 FIXT-406-N1-design-2026-12-09; do has "T8 doctor shows the document $stem" "$doc" "$stem"; done
has 'T8 the remedy keeps its text' "$doc" 'route each key to the live signing chief with a SIGN-REQUEST'

check 'T8 list rows are non-empty (control)' 1 "$([ -n "$rows" ] && echo 1 || echo 0)"
list_keys="$(printf '%s\n' "$rows" | grep -oE 'FIXT-[0-9]+' | sort -u | tr '\n' ' ')"
doc_keys="$(printf '%s\n' "$doc" | grep -oE 'FIXT-[0-9]+' | sort -u | tr '\n' ' ')"
check 'T8 the doctor reports exactly the keys list reports' "$list_keys" "$doc_keys"
if [ "$fails" -eq 0 ]; then echo "PASS - test-sign-launch.sh"; exit 0; fi
echo "FAIL - test-sign-launch.sh ($fails failure(s))"
exit 1

#!/usr/bin/env bash
# evidence: the tmp-path lint passes the guest-VM and atime-probe lines T0c adds and still refuses an unlisted one, and the station driver and host spike proofs still hold.
# verify: fix
# mutate: scripts/lint/no-tmp-literal-allow.tsv:64
set -u
# not-shown: no real GCP call and no VM; gcloud, the VMM and the image tools are fakes, so the live first-up, the guest boot over hybrid vsock (https://man7.org/linux/man-pages/man7/vsock.7.html) and the POC phases are unproven here.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"

echo "0. the tmp-path lint on T0c's lines"
t='/t''mp' shm='/dev/s''hm'
mkdir -p "$HIMMEL_TMP_ROOT" || fail "no scratch root"
F=$(mktemp -d "$HIMMEL_TMP_ROOT/ev13039lint.XXXXXX") || fail "no scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$F"' EXIT
g() { git -C "$F" -c user.name=ev -c user.email=ev@example.invalid -c commit.gpgsign=false "$@"; }
mkdir -p "$F/scripts/lint" "$F/scripts/vm/microvm/image" || fail "no fixture"
cp scripts/lint/check-no-tmp-literal.sh scripts/lint/no-tmp-literal-allow.tsv "$F/scripts/lint/" || fail "no lint"
{ g init -q --template= && g add -A && g commit -qm base; } || fail "no fixture repo"
printf 'x=%s/or-atime.1\n' "$shm" > "$F/scripts/test-claude-openrouter.sh"
printf '%s\n' "cp a $t/result.bundle" "echo 1 > $t/w" "touch $t/marker" "grep -rqF -f - $t" "echo 1 > $t/other" > "$F/scripts/vm/microvm/poc.sh"
printf 'mount -t tmpfs tmpfs %s\n' "$t" > "$F/scripts/vm/microvm/image/guest-agent.sh"
echo "d=\$(mktemp $t/run.XXXXXX)" >"$F/scripts/vm/microvm/image/guest-dispatch.sh"
printf 'sed "s|%s/|x/|" a\n' "$t" > "$F/scripts/vm/microvm/test-poc-station.sh"
printf 'touch %s/marker\n' "$t" > "$F/scripts/vm/microvm/other.sh"
{ g add -A && g commit -qm lines; } || fail "no fixture commit"
found=$(cd "$F" && bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 2>/dev/null | cut -d: -f1,2)
[ "$found" = "$(printf '%s\n' scripts/vm/microvm/other.sh:1 scripts/vm/microvm/poc.sh:5)" ] \
    || fail "the lint refused: $(tr '\n' ' ' <<< "$found")"
echo "   the eight T0c lines pass; an unlisted line and an unlisted file are refused"

echo "1. a nested create renders the lifetime flags"
out=$(env -u GCP_WORKER_PROJECT bash scripts/station-ops/gcp-worker.sh --dry-run --nested --machine n2-standard-4 up 2>&1) || fail "gcp-worker has no nested up: $(head -n 1 <<< "$out")"
for flag in --enable-nested-virtualization --max-run-duration=12h --instance-termination-action=DELETE; do
    grep -qF -- "$flag" <<< "$out" || fail "the create lacks $flag"
done
echo "   nested virtualization, a 12h run limit and delete on expiry: all present"

echo "2. the station driver against a fake gcloud"
[ -f scripts/vm/microvm/test-poc-station.sh ] || fail "no station driver"
log=$(bash scripts/vm/microvm/test-poc-station.sh 2>&1) || { grep '^FAIL' <<< "$log" | head -n 5; fail "the station driver suite failed"; }
grep -E '^ok - .*(teardown|foreign|interrupt|SIGTERM)' <<< "$log"

echo "3. the host spike"
for line in "a passing spike prints HOST-REV" "a checksum mismatch is refused" "a missing /dev/kvm is refused" "a silent guest times out" "the host gets the driver checkout's revision"; do
    grep -m1 "^ok - $line" <<< "$log" || fail "the spike does not show: $line"
done

echo "EVIDENCE-CLAIM holds"

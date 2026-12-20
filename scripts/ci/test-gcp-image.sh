#!/usr/bin/env bash
# scripts/ci/test-gcp-image.sh -- regression suite for scripts/ci/gcp-image.sh and the Check 25 tool installer
# scripts/vm/ci-runner/check25-tools.sh. gcloud is a stub on $GCLOUD; no live call is made.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/ci/gcp-image.sh"
TOOLS="$ROOT/scripts/vm/ci-runner/check25-tools.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

T="$(mktemp -d -t gcp-image-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT

cat > "$T/gcloud" <<'STUB'
#!/usr/bin/env bash
printf 'GCLOUD %s\n' "$*" >> "$STUB_LOG"
for a in "$@"; do
    case "$a" in
        --metadata-from-file=*)
            IFS=, read -ra kv <<< "${a#--metadata-from-file=}"
            for p in "${kv[@]}"; do
                printf 'FILE %s <<\n' "${p%%=*}" >> "$STUB_LOG"
                cat "${p#*=}" >> "$STUB_LOG"
                printf '\n>>\n' >> "$STUB_LOG"
            done ;;
    esac
done
case "$*" in
    *"instances create"*) [ "${STUB_FAIL:-}" = create ] && exit 1 ;;
    *"instances describe"*) echo "${STUB_STATUS:-TERMINATED}" ;;
    *"get-serial-port-output"*) [ "${STUB_FAIL:-}" = nobake ] || { echo "GCP-IMAGE-BAKE-OK"; [ -z "${STUB_BIGLOG:-}" ] || head -c 300000 /dev/zero | tr '\0' 'x'; echo; } ;;
    *"images create"*) [ "${STUB_FAIL:-}" = image ] && exit 1 ;;
esac
exit 0
STUB
chmod +x "$T/gcloud"
mkdir "$T/tmp" && export TMPDIR="$T/tmp"
export GCLOUD="$T/gcloud" STUB_LOG="$T/log" GCP_IMAGE_BAKE_POLL=1 GCP_IMAGE_BAKE_WAIT=2
run() { : > "$STUB_LOG"; bash "$SUT" "$@" > "$T/out" 2>&1; echo $?; }

rc="$(run bake --dry-run --name himmel-ci-test)"
if [ "$rc" -eq 0 ] && ! grep -q '^GCLOUD ' "$STUB_LOG"; then ok "bake --dry-run makes no gcloud call"; else bad "bake --dry-run: rc=$rc"; cat "$T/out" >&2; fi
for f in 'instances create himmel-ci-bake-' '--no-address' '--no-service-account' '--no-scopes' '--no-boot-disk-auto-delete' \
         '--network=himmel-ci-net' '--subnet=himmel-ci-net' 'check25-tools=' \
         'images create himmel-ci-test' '--family=himmel-ci-runner' 'instances delete himmel-ci-bake-' 'disks delete himmel-ci-bake-'; do
    if grep -qF -- "$f" "$T/out"; then ok "dry-run prints $f"; else bad "dry-run is missing $f"; fi
done
stray="$(grep -v '^DRY-RUN\|^gcp-image:' "$T/out")"
if grep -q '^DRY-RUN' "$T/out" && [ -z "$stray" ]; then ok "dry-run output is all DRY-RUN lines"; else bad "dry-run output has a stray line"; fi

rc="$(run bake --name himmel-ci-test)"
if [ "$rc" -eq 0 ] && grep -q 'baked himmel-ci-test' "$T/out"; then ok "a stubbed bake completes"; else bad "stubbed bake: rc=$rc"; cat "$T/out" >&2; fi
total="$(grep -c '^GCLOUD ' "$STUB_LOG")"
imp="$(grep '^GCLOUD ' "$STUB_LOG" | grep -c -- '--impersonate-service-account=himmel-ci-runner@himmel-ci.iam.gserviceaccount.com')"
if [ "$total" -gt 0 ] && [ "$total" -eq "$imp" ]; then ok "all $total gcloud calls impersonate the runner SA"; else bad "impersonated $imp of $total"; fi
if grep -q '^FILE startup-script <<' "$STUB_LOG" && grep -q 'check25-tools.sh --verify' "$STUB_LOG" && grep -q 'GCP-IMAGE-BAKE-OK' "$STUB_LOG"; then ok "the build VM runs the installer, verifies it and reports on the serial port"; else bad "bake startup script is incomplete"; fi
if grep -q '^FILE check25-tools <<' "$STUB_LOG" && grep -q 'loginctl enable-linger runner' "$STUB_LOG"; then ok "the installer rides along as the check25-tools metadata file"; else bad "check25-tools metadata missing"; fi
ic="$(grep -n 'images create' "$STUB_LOG" | head -1 | cut -d: -f1)"; vd="$(grep -n 'instances delete' "$STUB_LOG" | head -1 | cut -d: -f1)"
if [ -n "$ic" ] && [ -n "$vd" ] && [ "$ic" -lt "$vd" ]; then ok "the image is created before the build VM is deleted"; else bad "image/delete order ic=$ic vd=$vd"; fi

export STUB_BIGLOG=1; rc="$(run bake)"; unset STUB_BIGLOG
if [ "$rc" -eq 0 ] && grep -q 'images create' "$STUB_LOG"; then ok "a large serial log with BAKE-OK early still yields the image (no SIGPIPE false negative)"; else bad "large serial log failed the bake: rc=$rc"; fi
export STUB_FAIL=nobake; rc="$(run bake)"; unset STUB_FAIL
if [ "$rc" -ne 0 ] && ! grep -q 'images create' "$STUB_LOG" && grep -q 'instances delete' "$STUB_LOG" && grep -q 'disks delete himmel-ci-bake-' "$STUB_LOG"; then ok "no BAKE-OK on the serial port: no image, build VM and disk deleted"; else bad "unverified bake produced an image: rc=$rc"; fi
export STUB_STATUS=RUNNING; rc="$(run bake)"; unset STUB_STATUS
if [ "$rc" -ne 0 ] && ! grep -q 'images create' "$STUB_LOG" && grep -q 'instances delete' "$STUB_LOG"; then ok "a build VM that never powers off is deleted without an image"; else bad "hung bake: rc=$rc"; fi
rc="$(run bake --name 'Bad_Name')"; if [ "$rc" -eq 2 ]; then ok "an invalid image name is refused"; else bad "bad name: rc=$rc"; fi
for nm in 1abc "abc-" "$(printf 'a%.0s' $(seq 1 64))"; do
    rc="$(run bake --name "$nm")"; if [ "$rc" -eq 2 ]; then ok "image name '${nm:0:8}' is refused before any VM is built"; else bad "image name '${nm:0:8}' accepted: rc=$rc"; fi
done
rc="$(run frobnicate)"; if [ "$rc" -eq 2 ]; then ok "unknown subcommand is refused"; else bad "unknown subcommand: rc=$rc"; fi

out="$(bash "$TOOLS" --dry-run 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "check25-tools --dry-run exits 0 as non-root"; else bad "check25-tools --dry-run rc=$rc"; fi
for f in 'chrome-headless-shell-linux*/chrome-headless-shell' gitleaks_8 'node-v' 'bun-v' bubblewrap ffmpeg shellcheck 'chromium-headless-shell' 'loginctl enable-linger runner' 'sha256sum -c'; do
    if grep -qF -- "$f" <<< "$out"; then ok "installer covers $f"; else bad "installer lacks $f"; fi
done
if [ "$(grep -vc '^DRY-RUN' <<< "$out")" -eq 0 ]; then ok "installer --dry-run executes nothing"; else bad "installer --dry-run printed a non-DRY-RUN line"; fi
pins="$(grep -c '_SHA256=[0-9a-f]\{64\}$' "$TOOLS")"
if [ "$pins" -eq 3 ]; then ok "node, bun and gitleaks are each pinned to a sha256"; else bad "sha256 pins: $pins of 3"; fi
for k in NODE BUN GITLEAKS; do
    v="$(sed -n "s/^${k}_VERSION=//p" "$TOOLS")"
    if grep -qE "ARG ${k}_VERSION=$v\$" "$ROOT/.github/ci-image/Dockerfile"; then ok "$k pin matches the hosted CI image ($v)"; else bad "$k pin $v drifted from .github/ci-image/Dockerfile"; fi
done
vout="$(PATH=/nonexistent "$BASH" "$TOOLS" --verify 2>&1)"; rc=$?
if [ "$rc" -eq 1 ]; then ok "--verify fails when tools are absent"; else bad "--verify rc=$rc on an empty PATH"; fi
for f in ffmpeg ffprobe gitleaks chromium bwrap shellcheck bun "node-v$(sed -n 's/^NODE_VERSION=//p' "$TOOLS")" linger; do
    if grep -qF -- "$f" <<< "$vout"; then ok "--verify checks $f"; else bad "--verify does not check $f"; fi
done
bash "$TOOLS" --bogus > /dev/null 2>&1; rc=$?; if [ "$rc" -eq 2 ]; then ok "an unknown installer flag is refused"; else bad "unknown flag rc=$rc"; fi
if [ "$(id -u)" != 0 ]; then
    bash "$TOOLS" > /dev/null 2>&1; rc=$?
    if [ "$rc" -eq 3 ]; then ok "the installer refuses to run for real as a non-root user"; else bad "non-root install rc=$rc"; fi
fi

if grep -q 'check25-tools.sh"$' "$ROOT/scripts/vm/ci-runner/guest-provision.sh" && grep -q 'check25-tools.sh" --verify' "$ROOT/scripts/vm/ci-runner/guest-provision.sh"; then ok "guest-provision.sh runs and verifies the installer"; else bad "guest-provision.sh does not call check25-tools.sh"; fi
if grep -q '^md check25-tools > ' "$ROOT/scripts/ci/gcp-runner-startup.sh" && grep -q 'check25-tools.sh --verify' "$ROOT/scripts/ci/gcp-runner-startup.sh"; then ok "the boot startup script fetches and verifies the installer"; else bad "gcp-runner-startup.sh does not check the installer"; fi

mkdir -p "$T/root"
block="$(sed -n '/^md check25-tools > /,/^rm -f \/root\/check25-tools.sh$/p' "$ROOT/scripts/ci/gcp-runner-startup.sh")"
# shellcheck disable=SC2016  # the stub installer body expands at its own run time
md_stub='md() { printf "%s\n" "echo \"ran:\${1:-install}\" >> \"$T/calls\"; exit \"\$STUB_VERIFY_RC\""; }'
for want in 1 0; do
    : > "$T/calls"
    out="$(export T STUB_VERIFY_RC="$want"; bash -c "set -uo pipefail; $md_stub; ${block//\/root\//$T/root/}; echo REACHED" 2>&1)"; rc=$?
    if [ -n "$block" ] && [ "$rc" -eq 0 ] && grep -q REACHED <<< "$out" && [ "$(cat "$T/calls")" = "ran:--verify" ]; then
        ok "boot (verify rc=$want): no cold install, the runner still starts"
    else
        bad "boot (verify rc=$want): rc=$rc calls=$(tr '\n' ' ' < "$T/calls")"
    fi
    if [ "$want" -eq 1 ]; then
        if grep -q 'not baked' <<< "$out"; then ok "a stock image says it lacks the Check 25 tools"; else bad "a stock image boots silently without the tools"; fi
    fi
done
# shellcheck disable=SC2016  # the literal source text, not an expansion
if grep -qF 'check25-tools=$HERE/../vm/ci-runner/check25-tools.sh' "$ROOT/scripts/ci/gcp-runners.sh"; then ok "gcp-runners.sh up ships the installer as metadata"; else bad "up does not ship check25-tools"; fi

if [ "$fails" -eq 0 ]; then echo "PASS: $0"; exit 0; fi
echo "FAILED: $fails case(s)" >&2
exit 1
